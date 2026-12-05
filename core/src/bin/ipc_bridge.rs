//! ipc_bridge: the gateway between Iris (Odin), the browser's Marionette and the
//! content filter. A separate process, so nothing here can block Iris's window
//! thread and a crash here cannot take the window down.
//!
//!   ipc_bridge --listen PORT --marionette PORT [--http PORT] [--ext-dir DIR]
//!              [--ring PATH] [--filters FILE...] [--exit-on-close]
//!
//! Three jobs, each on its own threads (std only: no async runtime, so no new
//! dependency and the lock file stays as it is):
//!
//! 1. Marionette relay. Iris connects to --listen as if it were Marionette
//!    (length-prefixed JSON, `<len>:<json>`; this stays TCP, it is Firefox's
//!    protocol). The bridge holds the one connection to the browser, hands out
//!    its own request ids so that the commands it sends itself never collide
//!    with Iris's, and sends what Iris sends. When the session starts it
//!    installs the filter add-on with `Addon:Install`.
//! 2. The filter service, on 127.0.0.1:--http. The add-on (generated into
//!    --ext-dir) asks `/f?u=URL&s=SOURCE&t=TYPE` for each request in
//!    webRequest.onBeforeRequest and cancels the ones that answer 1; `/c?u=URL`
//!    gives the cosmetic CSS of a page. The matcher is adblock-rust (Brave's),
//!    the engine of core/src/adblock_ffi.rs.
//! 3. The event ring: every blocked request is written as a frame ("B\tURL")
//!    to the shared-memory ring at --ring (linux/gecko/ring/ring.odin has the
//!    layout), which Iris reads from a timer.
use iris_core::adblock_ffi::*;
use iris_core::ring::Ring;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::CString;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const OWN_ID: u64 = 1_000_000;

struct Engine(*mut IrisAdblock);
// built once, immutable, asked from any thread (core/src/adblock_ffi.rs asserts it)
unsafe impl Send for Engine {}
unsafe impl Sync for Engine {}

struct State {
    engine: Engine,
    ring: Mutex<Option<Ring>>,
    asked: AtomicU64,
    blocked: AtomicU64,
    up: Mutex<Option<TcpStream>>,
    client: Mutex<Option<TcpStream>>,
    /// our id -> (the client's id, the command's name)
    pending: Mutex<HashMap<u64, (Value, String)>>,
    next: AtomicU64,
    ext_dir: String,
    exit_on_close: bool,
}

fn log(s: &str) {
    eprintln!("[bridge] {s}");
}

fn read_frame<R: Read>(r: &mut R) -> std::io::Result<Vec<u8>> {
    let bad = |m: &str| std::io::Error::new(std::io::ErrorKind::InvalidData, m.to_string());
    let mut len = 0usize;
    let mut b = [0u8; 1];
    loop {
        r.read_exact(&mut b)?;
        if b[0] == b':' {
            break;
        }
        if !b[0].is_ascii_digit() || len > 1 << 28 {
            return Err(bad("not a Marionette frame"));
        }
        len = len * 10 + (b[0] - b'0') as usize;
    }
    let mut v = vec![0u8; len];
    r.read_exact(&mut v)?;
    Ok(v)
}

fn write_frame(w: &mut TcpStream, body: &[u8]) -> std::io::Result<()> {
    let mut out = format!("{}:", body.len()).into_bytes();
    out.extend_from_slice(body);
    w.write_all(&out)
}

fn send_up(st: &State, v: &Value) {
    let body = v.to_string();
    if let Some(up) = st.up.lock().unwrap().as_mut() {
        let _ = write_frame(up, body.as_bytes());
    }
}

fn send_client(st: &State, body: &[u8]) {
    if let Some(c) = st.client.lock().unwrap().as_mut() {
        let _ = write_frame(c, body);
    }
}

/// the browser's side: frames up from Marionette to Iris
fn upstream_reader(st: Arc<State>, mut r: BufReader<TcpStream>) {
    loop {
        let Ok(body) = read_frame(&mut r) else {
            log("the browser closed Marionette");
            std::process::exit(0);
        };
        let Ok(mut v) = serde_json::from_slice::<Value>(&body) else {
            send_client(&st, &body);
            continue;
        };
        if v.as_array().map(|a| a.len() >= 3).unwrap_or(false) && v.get(0).and_then(Value::as_u64) == Some(1) {
            let id = v.get(1).and_then(Value::as_u64).unwrap_or(0);
            if id >= OWN_ID {
                // an answer to a command of ours
                let name = st.pending.lock().unwrap().remove(&id).map(|p| p.1).unwrap_or_default();
                if !v[2].is_null() {
                    log(&format!("{name} failed: {}", v[2]));
                } else {
                    log(&format!("{name} ok"));
                }
                continue;
            }
            let entry = st.pending.lock().unwrap().remove(&id);
            if let Some((cid, name)) = entry {
                v[1] = cid;
                if name == "WebDriver:NewSession" && v[2].is_null() {
                    let st2 = st.clone();
                    std::thread::spawn(move || install_addon(&st2));
                }
            }
        }
        send_client(&st, v.to_string().as_bytes());
    }
}

fn install_addon(st: &State) {
    if st.ext_dir.is_empty() {
        return;
    }
    let id = OWN_ID + st.next.fetch_add(1, Ordering::Relaxed);
    st.pending.lock().unwrap().insert(id, (Value::Null, "Addon:Install".to_string()));
    send_up(st, &json!([0, id, "Addon:Install", {"path": st.ext_dir, "temporary": true}]));
}

/// Iris's side: frames down from Iris to Marionette
fn client_loop(st: Arc<State>, listener: TcpListener, greeting: Vec<u8>) {
    for conn in listener.incoming() {
        let Ok(c) = conn else { continue };
        let _ = c.set_nodelay(true);
        let Ok(mut reader) = c.try_clone().map(BufReader::new) else { continue };
        *st.client.lock().unwrap() = Some(c);
        send_client(&st, &greeting);
        loop {
            let Ok(body) = read_frame(&mut reader) else { break };
            let Ok(mut v) = serde_json::from_slice::<Value>(&body) else { continue };
            if !v.as_array().map(|a| a.len() >= 3).unwrap_or(false) {
                continue;
            }
            if v.get(0).and_then(Value::as_u64) == Some(0) {
                let cid = v[1].clone();
                let name = v[2].as_str().unwrap_or("").to_string();
                let id = st.next.fetch_add(1, Ordering::Relaxed);
                st.pending.lock().unwrap().insert(id, (cid, name));
                v[1] = json!(id);
            }
            send_up(&st, &v);
        }
        *st.client.lock().unwrap() = None;
        if st.exit_on_close {
            log("Iris closed its connection: exiting");
            std::process::exit(0);
        }
    }
}

// ---------------------------------------------------------------- the filter service

fn pct_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'%' if i + 2 < b.len() => {
                let h = std::str::from_utf8(&b[i + 1..i + 3]).ok().and_then(|x| u8::from_str_radix(x, 16).ok());
                if let Some(h) = h {
                    out.push(h);
                    i += 3;
                    continue;
                }
                out.push(b'%');
                i += 1;
            }
            b'+' => {
                out.push(b' ');
                i += 1;
            }
            c => {
                out.push(c);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn query(q: &str) -> HashMap<String, String> {
    q.split('&').filter_map(|kv| kv.split_once('=')).map(|(k, v)| (k.to_string(), pct_decode(v))).collect()
}

fn check(st: &State, url: &str, src: &str, ty: &str) -> bool {
    st.asked.fetch_add(1, Ordering::Relaxed);
    if st.engine.0.is_null() {
        return false;
    }
    let (Ok(u), Ok(s), Ok(t)) = (CString::new(url), CString::new(src), CString::new(ty)) else { return false };
    let mut v = IrisVerdict { action: 0, payload: std::ptr::null_mut() };
    let ok = unsafe { iris_adblock_check(st.engine.0, u.as_ptr(), s.as_ptr(), t.as_ptr(), &mut v) };
    let action = v.action;
    unsafe { iris_verdict_free(&mut v) };
    ok && action == IRIS_BLOCK
}

fn route(st: &State, path: &str, q: &str) -> (&'static str, String) {
    let p = query(q);
    fn get<'a>(p: &'a HashMap<String, String>, k: &str) -> &'a str {
        p.get(k).map(String::as_str).unwrap_or("")
    }
    match path {
        "/f" => {
            let hit = check(st, get(&p, "u"), get(&p, "s"), get(&p, "t"));
            if hit {
                st.blocked.fetch_add(1, Ordering::Relaxed);
                if let Some(r) = st.ring.lock().unwrap().as_mut() {
                    let mut frame = b"B\t".to_vec();
                    frame.extend_from_slice(&get(&p, "u").as_bytes()[..get(&p, "u").len().min(2000)]);
                    r.push(&frame);
                }
            }
            ("text/plain", if hit { "1".into() } else { "0".into() })
        }
        "/c" => {
            if st.engine.0.is_null() {
                return ("application/json", "{}".into());
            }
            let Ok(u) = CString::new(get(&p, "u")) else { return ("application/json", "{}".into()) };
            let out = unsafe { iris_adblock_cosmetic(st.engine.0, u.as_ptr()) };
            if out.is_null() {
                return ("application/json", "{}".into());
            }
            let s = unsafe { std::ffi::CStr::from_ptr(out) }.to_string_lossy().into_owned();
            unsafe { iris_core::iris_string_free(out) };
            ("application/json", s)
        }
        "/stats" => ("application/json", json!({"asked": st.asked.load(Ordering::Relaxed), "blocked": st.blocked.load(Ordering::Relaxed)}).to_string()),
        _ => ("text/plain", "ok".into()),
    }
}

fn http_conn(st: Arc<State>, s: TcpStream) {
    let _ = s.set_nodelay(true);
    let Ok(mut w) = s.try_clone() else { return };
    let mut r = BufReader::new(s);
    loop {
        let mut line = String::new();
        if r.read_line(&mut line).unwrap_or(0) == 0 {
            return;
        }
        loop {
            let mut h = String::new();
            if r.read_line(&mut h).unwrap_or(0) == 0 {
                return;
            }
            if h == "\r\n" || h == "\n" {
                break;
            }
        }
        let target = line.split_whitespace().nth(1).unwrap_or("/");
        let (path, q) = target.split_once('?').unwrap_or((target, ""));
        let (ty, body) = route(&st, path, q);
        let head = format!("HTTP/1.1 200 OK\r\nContent-Type: {ty}\r\nContent-Length: {}\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n\r\n", body.len());
        if w.write_all(head.as_bytes()).is_err() || w.write_all(body.as_bytes()).is_err() {
            return;
        }
    }
}

// ---------------------------------------------------------------- the add-on

fn write_extension(dir: &str, port: u16) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    std::fs::write(
        format!("{dir}/manifest.json"),
        r#"{"manifest_version":2,"name":"Iris filter","version":"1.0",
"browser_specific_settings":{"gecko":{"id":"filter@iris.local"}},
"permissions":["webRequest","webRequestBlocking","<all_urls>"],
"background":{"scripts":["background.js"]},
"content_scripts":[{"matches":["http://*/*","https://*/*"],"js":["content.js"],"run_at":"document_start","all_frames":true}]}"#,
    )?;
    std::fs::write(
        format!("{dir}/background.js"),
        format!(
            r#"const B = 'http://127.0.0.1:{port}';
const TYPES = {{main_frame:'document',sub_frame:'subdocument',script:'script',stylesheet:'stylesheet',image:'image',imageset:'image',font:'font',xmlhttprequest:'xhr',ping:'ping',media:'media',websocket:'websocket',object:'object',beacon:'ping',csp_report:'other',other:'other'}};
browser.webRequest.onBeforeRequest.addListener(async (d) => {{
  if (d.tabId < 0 || d.url.startsWith(B)) return {{}};
  const src = d.originUrl || d.documentUrl || d.url;
  try {{
    const r = await fetch(B + '/f?u=' + encodeURIComponent(d.url) + '&s=' + encodeURIComponent(src) + '&t=' + (TYPES[d.type] || 'other'), {{cache: 'no-store'}});
    if ((await r.text()) === '1') return {{cancel: true}};
  }} catch (e) {{}}
  return {{}};
}}, {{urls: ['<all_urls>']}}, ['blocking']);
browser.runtime.onMessage.addListener(async (m) => {{
  try {{ return await (await fetch(B + '/c?u=' + encodeURIComponent(m.url), {{cache: 'no-store'}})).json(); }} catch (e) {{ return {{}}; }}
}});
"#
        ),
    )?;
    std::fs::write(
        format!("{dir}/content.js"),
        r#"browser.runtime.sendMessage({url: location.href}).then((r) => {
  if (r && r.css) {
    const s = document.createElement('style');
    s.textContent = r.css;
    (document.head || document.documentElement).appendChild(s);
  }
}).catch(() => {});
"#,
    )?;
    Ok(())
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut listen = 0u16;
    let mut mport = 0u16;
    let mut http = 0u16;
    let (mut ext_dir, mut ring_path) = (String::new(), String::new());
    let mut filters: Vec<String> = vec![];
    let mut exit_on_close = false;
    let mut i = 0;
    while i < args.len() {
        let next = |i: usize| args.get(i + 1).cloned().unwrap_or_default();
        match args[i].as_str() {
            "--listen" => { listen = next(i).parse().unwrap_or(0); i += 1; }
            "--marionette" => { mport = next(i).parse().unwrap_or(0); i += 1; }
            "--http" => { http = next(i).parse().unwrap_or(0); i += 1; }
            "--ext-dir" => { ext_dir = next(i); i += 1; }
            "--ring" => { ring_path = next(i); i += 1; }
            "--exit-on-close" => exit_on_close = true,
            "--filters" => {
                while args.get(i + 1).map(|a| !a.starts_with("--")).unwrap_or(false) {
                    filters.push(args[i + 1].clone());
                    i += 1;
                }
            }
            a => {
                eprintln!("ipc_bridge: unknown argument {a}");
                std::process::exit(2);
            }
        }
        i += 1;
    }
    if listen == 0 || mport == 0 {
        eprintln!("usage: ipc_bridge --listen PORT --marionette PORT [--http PORT] [--ext-dir DIR] [--ring PATH] [--filters FILE...] [--exit-on-close]");
        std::process::exit(2);
    }

    // the engine
    let mut engine = std::ptr::null_mut();
    if !filters.is_empty() {
        unsafe {
            let b = iris_adblock_builder_create();
            for f in &filters {
                match std::fs::read(f) {
                    Ok(t) => {
                        iris_adblock_builder_add_list(b, t.as_ptr(), t.len());
                    }
                    Err(e) => log(&format!("cannot read {f}: {e}")),
                }
            }
            engine = iris_adblock_build(b);
            iris_adblock_builder_destroy(b);
        }
        log(&format!("filter engine: {}", if engine.is_null() { "none (no list)" } else { "built" }));
    }
    let ring = if ring_path.is_empty() { None } else { Ring::attach(&ring_path) };
    if !ring_path.is_empty() && ring.is_none() {
        log(&format!("cannot attach the ring {ring_path}"));
    }

    // the filter service first (the add-on needs its port)
    let hl = TcpListener::bind(("127.0.0.1", http)).expect("filter service port");
    let hport = hl.local_addr().unwrap().port();
    if !ext_dir.is_empty() {
        if let Err(e) = write_extension(&ext_dir, hport) {
            log(&format!("cannot write the add-on: {e}"));
            ext_dir.clear();
        }
    }
    let st = Arc::new(State {
        engine: Engine(engine),
        ring: Mutex::new(ring),
        asked: AtomicU64::new(0),
        blocked: AtomicU64::new(0),
        up: Mutex::new(None),
        client: Mutex::new(None),
        pending: Mutex::new(HashMap::new()),
        next: AtomicU64::new(1),
        ext_dir,
        exit_on_close,
    });
    {
        let st = st.clone();
        std::thread::spawn(move || {
            for c in hl.incoming().flatten() {
                let st = st.clone();
                std::thread::spawn(move || http_conn(st, c));
            }
        });
    }
    let ll = TcpListener::bind(("127.0.0.1", listen)).expect("listen port");
    log(&format!("listening for Iris on {listen}, filter service on {hport}, browser on {mport}"));

    // the browser: Marionette opens its port late
    let t0 = Instant::now();
    let up = loop {
        if let Ok(s) = TcpStream::connect(("127.0.0.1", mport)) {
            break s;
        }
        if t0.elapsed() > Duration::from_secs(120) {
            log("Marionette never came up");
            std::process::exit(1);
        }
        std::thread::sleep(Duration::from_millis(40));
    };
    let _ = up.set_nodelay(true);
    let mut reader = BufReader::new(up.try_clone().unwrap());
    let greeting = match read_frame(&mut reader) {
        Ok(g) => g,
        Err(e) => {
            log(&format!("no greeting from Marionette: {e}"));
            std::process::exit(1);
        }
    };
    *st.up.lock().unwrap() = Some(up);
    log("Marionette is up");
    {
        let st = st.clone();
        std::thread::spawn(move || upstream_reader(st, reader));
    }
    client_loop(st, ll, greeting);
}
