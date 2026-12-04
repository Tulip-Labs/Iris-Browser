//! ringbench: the shared-memory ring against a pipe and a loopback TCP socket, for the
//! hand-off of Marionette-sized frames from the gateway to a parser process.
//!
//!   ringbench run ring|pipe|tcp FRAMES SIZE [RATE]    one measurement, one JSON line
//!   ringbench mojo ring|pipe PARSER FRAMES SIZE       the same frames into the Mojo parser
//!   ringbench table FILE                              Markdown from the JSON lines of the runs
//!   ringbench consume ...                             (internal: the child)
//!
//! RATE 0 (or none) sends as fast as the transport takes frames (throughput; latency then
//! mostly measures the queue). RATE > 0 sends that many frames a second (latency of the hand-off).
//!
//! The producer plays the gateway: it has a frame in a scratch buffer (the gateway's read
//! buffer) and hands it over. A frame is `<len>:[1,SEQ,null,{"t":NS,"v":"..."}]`; the consumer
//! checks the length prefix, the sequence and the filler (a torn frame fails the run), reads
//! every byte once (structural count, like a tokenizer would), and takes the latency from `t`.
//!
//! Copies: the ring costs one copy in user space (scratch to ring). A pipe or a socket costs two
//! copies in the kernel (write, read), and a consumer that gets a partial frame at the end of its
//! read buffer moves the tail down (a third, counted as user bytes).
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::{Command, Stdio};
use std::time::Duration;

use gateway::ring::{Consumer, Producer};

fn now_ns() -> u64 {
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: ts is a valid out pointer
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut ts) };
    ts.tv_sec as u64 * 1_000_000_000 + ts.tv_nsec as u64
}

fn cpu_ms(who: i32) -> f64 {
    // SAFETY: ru is a valid out pointer
    let mut ru: libc::rusage = unsafe { std::mem::zeroed() };
    unsafe { libc::getrusage(who, &mut ru) };
    let t = |tv: libc::timeval| tv.tv_sec as f64 * 1000.0 + tv.tv_usec as f64 / 1000.0;
    t(ru.ru_utime) + t(ru.ru_stime)
}

/// SEQ and T are written with an offset so that they are 10 and 19 digits without a leading zero
/// (a number with a leading zero is not JSON, and the Mojo parser says so)
const SEQ_BASE: u64 = 1_000_000_000;
const T_BASE: u64 = 1_000_000_000_000_000_000;
const FILL: u8 = b'a';
const T_OFF: usize = 3 + 10 + 6 + 5; // in the payload: `[1,` SEQ `,null,{"t":` -> position of the time digits
const SEQ_OFF: usize = 3;

/// A frame of `size` bytes in all (prefix included), with room for SEQ and T patched in place.
fn template(size: usize) -> Vec<u8> {
    let size = size.max(96);
    // the payload length n such that digits(n) + 1 + n is size (or the largest below it)
    let mut n = 0;
    for cand in size.saturating_sub(10)..=size {
        if cand.to_string().len() + 1 + cand <= size {
            n = cand;
        }
    }
    let head = format!("[1,{},null,{{\"t\":{},\"v\":\"", SEQ_BASE, T_BASE);
    let tail = "\"}]";
    let mut payload = head.into_bytes();
    while payload.len() + tail.len() < n {
        payload.push(FILL);
    }
    payload.extend_from_slice(tail.as_bytes());
    let mut f = format!("{}:", payload.len()).into_bytes();
    f.extend_from_slice(&payload);
    f
}

fn patch(frame: &mut [u8], prefix: usize, seq: u64, t: u64) {
    let mut put = |off: usize, width: usize, mut v: u64| {
        for i in (0..width).rev() {
            frame[prefix + off + i] = b'0' + (v % 10) as u8;
            v /= 10;
        }
    };
    put(SEQ_OFF, 10, seq + SEQ_BASE);
    put(T_OFF, 19, t + T_BASE);
}

#[derive(Default)]
struct Check {
    /// read every byte (like a tokenizer) or only the ends of the frame (the transport alone)
    full: bool,
    expect: u64,
    lat_ns: Vec<u32>,
    structural: u64,
    bytes: u64,
    bad: u64,
}

fn read_num(b: &[u8]) -> u64 {
    b.iter().fold(0u64, |a, &c| a.wrapping_mul(10).wrapping_add(u64::from(c.wrapping_sub(b'0'))))
}

impl Check {
    /// look at one whole frame (prefix included)
    fn frame(&mut self, f: &[u8]) {
        let now = now_ns();
        let colon = match f.iter().take(12).position(|&c| c == b':') {
            Some(c) => c,
            None => {
                self.bad += 1;
                return;
            }
        };
        let declared = read_num(&f[..colon]) as usize;
        let body = &f[colon + 1..];
        if declared != body.len() || body.len() < T_OFF + 19 + 4 || body[0] != b'[' || body[body.len() - 1] != b']' {
            self.bad += 1;
            return;
        }
        let seq = read_num(&body[SEQ_OFF..SEQ_OFF + 10]).wrapping_sub(SEQ_BASE);
        let t = read_num(&body[T_OFF..T_OFF + 19]).wrapping_sub(T_BASE);
        if seq != self.expect {
            self.bad += 1;
        }
        self.expect = seq + 1;
        // every byte once: the structural characters of JSON, and the filler must be intact
        let mut s = 0u64;
        let mut fill_ok = true;
        let v_start = T_OFF + 19 + 6; // `,"v":"`
        if self.full {
            for (i, &c) in body.iter().enumerate() {
                s += u64::from(matches!(c, b'{' | b'}' | b'[' | b']' | b':' | b',' | b'"'));
                if i >= v_start && i + 3 < body.len() && c != FILL {
                    fill_ok = false;
                }
            }
        } else {
            // the ends and the middle: enough to catch a frame that is cut or overwritten
            let n = body.len();
            fill_ok = body[v_start] == FILL && body[n - 4] == FILL && body[(v_start + n - 4) / 2] == FILL && &body[n - 3..] == b"\"}]";
        }
        if !fill_ok {
            self.bad += 1;
        }
        self.structural += s;
        self.bytes += f.len() as u64;
        self.lat_ns.push(now.saturating_sub(t).min(u64::from(u32::MAX)) as u32);
    }
}

/// one writev of the 4-byte length and the frame: no user-space copy to join them
fn write_frame<W: Write>(w: &mut W, hdr: &[u8; 4], body: &[u8]) -> std::io::Result<u64> {
    use std::io::IoSlice;
    let (mut h, mut b) = (0usize, 0usize);
    let mut calls = 0;
    while h < 4 || b < body.len() {
        let bufs = [IoSlice::new(&hdr[h..]), IoSlice::new(&body[b..])];
        let n = w.write_vectored(&bufs)?;
        calls += 1;
        if n == 0 {
            return Err(std::io::ErrorKind::WriteZero.into());
        }
        let from_h = n.min(4 - h);
        h += from_h;
        b += n - from_h;
    }
    Ok(calls)
}

fn pct(v: &mut [u32], p: f64) -> f64 {
    if v.is_empty() {
        return 0.0;
    }
    v.sort_unstable();
    let i = ((v.len() as f64 - 1.0) * p).round() as usize;
    f64::from(v[i]) / 1000.0
}

fn lat_json(v: &mut [u32]) -> String {
    format!(
        "{{\"p50\":{:.1},\"p99\":{:.1},\"p999\":{:.1},\"max\":{:.1}}}",
        pct(v, 0.5),
        pct(v, 0.99),
        pct(v, 0.999),
        pct(v, 1.0)
    )
}

// ---- the consumer (a child process)

fn scan_full() -> bool {
    std::env::var("RINGBENCH_SCAN").map(|v| v == "full").unwrap_or(false)
}

fn consume_stream<R: Read>(mut r: R, name: &str) {
    // frames are `u32 length` + frame, the protocol of the parser worker
    let mut buf = vec![0u8; 1 << 20];
    let mut have = 0usize;
    let mut chk = Check { full: scan_full(), ..Default::default() };
    let (mut reads, mut read_bytes, mut moved) = (0u64, 0u64, 0u64);
    let mut frames = 0u64;
    let mut t_first = 0u64;
    loop {
        let n = match r.read(&mut buf[have..]) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => break,
        };
        if t_first == 0 {
            t_first = now_ns();
        }
        reads += 1;
        read_bytes += n as u64;
        have += n;
        let mut at = 0usize;
        while have - at >= 4 {
            let len = u32::from_le_bytes([buf[at], buf[at + 1], buf[at + 2], buf[at + 3]]) as usize;
            if len + 4 > buf.len() {
                buf.resize(len + 4 + (1 << 16), 0);
            }
            if have - at < 4 + len {
                break;
            }
            chk.frame(&buf[at + 4..at + 4 + len]);
            frames += 1;
            at += 4 + len;
        }
        if at > 0 && at < have {
            buf.copy_within(at..have, 0);
            moved += (have - at) as u64;
        }
        have -= at;
    }
    let t_end = now_ns();
    println!(
        "{{\"consumer\":\"{}\",\"frames\":{},\"bytes\":{},\"bad\":{},\"reads\":{},\"read_bytes\":{},\"moved_bytes\":{},\"first_ns\":{},\"end_ns\":{},\"cpu_ms\":{:.1},\"lat_us\":{}}}",
        name, frames, chk.bytes, chk.bad, reads, read_bytes, moved, t_first, t_end, cpu_ms(libc::RUSAGE_SELF), lat_json(&mut chk.lat_ns)
    );
}

fn consume_ring(path: &str) {
    let mut c = match Consumer::open(path, Duration::from_secs(10)) {
        Ok(c) => c,
        Err(e) => {
            println!("{{\"error\":\"{}\"}}", e);
            return;
        }
    };
    let mut chk = Check { full: scan_full(), ..Default::default() };
    let mut t_first = 0u64;
    let mut frames = 0u64;
    loop {
        let n = c.poll_wait(Duration::from_secs(20), |f| {
            if t_first == 0 {
                t_first = now_ns();
            }
            chk.frame(f);
        });
        if n == 0 {
            break;
        }
        frames += n as u64;
    }
    let t_end = now_ns();
    println!(
        "{{\"consumer\":\"ring\",\"frames\":{},\"bytes\":{},\"bad\":{},\"reads\":0,\"read_bytes\":0,\"moved_bytes\":0,\"first_ns\":{},\"end_ns\":{},\"cpu_ms\":{:.1},\"lat_us\":{}}}",
        frames, chk.bytes, chk.bad, t_first, t_end, cpu_ms(libc::RUSAGE_SELF), lat_json(&mut chk.lat_ns)
    );
}

// ---- the producer

struct Pace {
    start: u64,
    interval_ns: f64,
}

impl Pace {
    fn wait(&self, i: u64) {
        let target = self.start + (self.interval_ns * i as f64) as u64;
        loop {
            let now = now_ns();
            if now >= target {
                return;
            }
            let left = target - now;
            if left > 200_000 {
                std::thread::sleep(Duration::from_nanos(left - 100_000));
            } else {
                std::hint::spin_loop();
            }
        }
    }
}

fn pace_for(rate: u64) -> Option<Pace> {
    if rate == 0 {
        None
    } else {
        Some(Pace { start: now_ns() + 20_000_000, interval_ns: 1e9 / rate as f64 })
    }
}

fn exe() -> std::path::PathBuf {
    std::env::current_exe().expect("current_exe")
}

fn set_pipe_size(fd: i32) {
    // F_SETPIPE_SZ = 1031: a 1 MiB pipe (the usual maximum) instead of 64 KiB
    // SAFETY: fcntl on an fd we own
    unsafe { libc::fcntl(fd, 1031, 1 << 20) };
}

fn json_field(line: &str, key: &str) -> f64 {
    let pat = format!("\"{}\":", key);
    match line.find(&pat) {
        Some(i) => {
            let rest = &line[i + pat.len()..];
            let end = rest.find(|c: char| !(c.is_ascii_digit() || c == '.' || c == '-')).unwrap_or(rest.len());
            rest[..end].parse().unwrap_or(0.0)
        }
        None => 0.0,
    }
}

fn run(transport: &str, frames: u64, size: usize, rate: u64) -> i32 {
    let mut scratch = template(size);
    let prefix = scratch.iter().position(|&c| c == b':').unwrap() + 1;
    let flen = scratch.len();
    let pace = pace_for(rate);
    let mut copied_user = 0u64;
    let mut syscall_bytes = 0u64;
    let mut syscalls = 0u64;
    let mut ring_waits = 0u64;
    let t0;
    let mut child;
    match transport {
        "ring" => {
            let path = format!("/dev/shm/iris-ringbench-{}", std::process::id());
            let mut p = match Producer::create(&path, 4 << 20) {
                Ok(p) => p,
                Err(e) => {
                    eprintln!("ring: {}", e);
                    return 2;
                }
            };
            child = Command::new(exe()).args(["consume", "ring", &path]).stdout(Stdio::piped()).spawn().expect("spawn");
            std::thread::sleep(Duration::from_millis(100));
            t0 = now_ns();
            for i in 0..frames {
                if let Some(pc) = &pace {
                    pc.wait(i);
                }
                patch(&mut scratch, prefix, i, now_ns());
                if p.push(&scratch, Duration::from_secs(30)).is_err() {
                    eprintln!("ring push failed at {}", i);
                    return 3;
                }
            }
            p.close();
            copied_user = p.stats.bytes_copied;
            ring_waits = p.stats.full_waits;
            let _ = std::fs::remove_file(&path);
        }
        "pipe" | "tcp" => {
            let mut writer: Box<dyn Write>;
            if transport == "pipe" {
                child = Command::new(exe()).args(["consume", "pipe"]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().expect("spawn");
                let stdin = child.stdin.take().unwrap();
                {
                    use std::os::fd::AsRawFd;
                    set_pipe_size(stdin.as_raw_fd());
                }
                writer = Box::new(stdin);
            } else {
                let l = TcpListener::bind("127.0.0.1:0").unwrap();
                let port = l.local_addr().unwrap().port().to_string();
                child = Command::new(exe()).args(["consume", "tcp", &port]).stdout(Stdio::piped()).spawn().expect("spawn");
                let (s, _) = l.accept().unwrap();
                s.set_nodelay(true).unwrap();
                writer = Box::new(s);
            }
            let hdr = (flen as u32).to_le_bytes();
            std::thread::sleep(Duration::from_millis(100));
            t0 = now_ns();
            for i in 0..frames {
                if let Some(pc) = &pace {
                    pc.wait(i);
                }
                patch(&mut scratch, prefix, i, now_ns());
                // the gateway's buffer is the scratch: the length and the frame go out in one writev
                match write_frame(&mut writer, &hdr, &scratch) {
                    Ok(calls) => syscalls += calls,
                    Err(_) => {
                        eprintln!("write failed at {}", i);
                        return 3;
                    }
                }
                syscall_bytes += 4 + flen as u64;
            }
            drop(writer);
        }
        _ => {
            eprintln!("transport: ring|pipe|tcp");
            return 2;
        }
    }
    let t_sent = now_ns();
    let mut out = String::new();
    child.stdout.take().unwrap().read_to_string(&mut out).ok();
    let _ = child.wait();
    let line = out.lines().last().unwrap_or("").to_string();
    let first = json_field(&line, "first_ns");
    let end = json_field(&line, "end_ns");
    let secs = ((end - t0 as f64).max(1.0)) / 1e9;
    let got = json_field(&line, "frames");
    let bytes = json_field(&line, "bytes");
    let bad = json_field(&line, "bad");
    let read_bytes = json_field(&line, "read_bytes");
    let moved = json_field(&line, "moved_bytes");
    let reads = json_field(&line, "reads");
    let lat = line.find("\"lat_us\":").map(|i| line[i + 9..].trim_end_matches('}').to_string() + "}").unwrap_or_default();
    let payload_total = frames as f64 * flen as f64;
    let user_copy = copied_user as f64 + moved;
    let kernel_copy = syscall_bytes as f64 + read_bytes;
    let ok = got as u64 == frames && bad == 0.0;
    println!(
        "{{\"transport\":\"{}\",\"mode\":\"{}\",\"frame_bytes\":{},\"frames\":{},\"received\":{},\"bad\":{},\"ok\":{},\"secs\":{:.3},\"send_secs\":{:.3},\"frames_per_s\":{:.0},\"mb_per_s\":{:.1},\"lat_us\":{},\"user_copy_bytes\":{:.0},\"kernel_copy_bytes\":{:.0},\"copies_per_byte\":{:.2},\"write_calls\":{},\"read_calls\":{},\"ring_full_waits\":{},\"cpu_ms_producer\":{:.1},\"cpu_ms_consumer\":{:.1},\"first_lag_ms\":{:.2}}}",
        transport,
        if rate == 0 { "saturated" } else { "paced" },
        flen,
        frames,
        got as u64,
        bad as u64,
        ok,
        secs,
        (t_sent - t0) as f64 / 1e9,
        frames as f64 / secs,
        bytes / secs / 1e6,
        if lat.is_empty() { "{}".to_string() } else { lat },
        user_copy,
        kernel_copy,
        (user_copy + kernel_copy) / payload_total.max(1.0),
        syscalls,
        reads as u64,
        ring_waits,
        cpu_ms(libc::RUSAGE_SELF),
        json_field(&line, "cpu_ms"),
        (first - t0 as f64) / 1e6
    );
    if ok {
        0
    } else {
        1
    }
}

// ---- the same frames into the Mojo parser

fn mojo(kind: &str, parser: &str, frames: u64, size: usize) -> i32 {
    let mut scratch = template(size);
    let prefix = scratch.iter().position(|&c| c == b':').unwrap() + 1;
    let flen = scratch.len();
    let t0;
    let mut child;
    let mut copied = 0u64;
    if kind == "ring" {
        let path = format!("/dev/shm/iris-ringbench-mojo-{}", std::process::id());
        let mut p = Producer::create(&path, 4 << 20).expect("ring");
        child = Command::new(parser).args(["ring", &path]).stdout(Stdio::piped()).spawn().expect("spawn parser");
        std::thread::sleep(Duration::from_millis(300));
        t0 = now_ns();
        for i in 0..frames {
            patch(&mut scratch, prefix, i, now_ns());
            if p.push(&scratch, Duration::from_secs(60)).is_err() {
                eprintln!("ring push failed");
                return 3;
            }
        }
        p.close();
        copied = p.stats.bytes_copied;
        let _ = std::fs::remove_file(&path);
    } else {
        child = Command::new(parser).args(["pipe"]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().expect("spawn parser");
        let mut stdin = child.stdin.take().unwrap();
        {
            use std::os::fd::AsRawFd;
            set_pipe_size(stdin.as_raw_fd());
        }
        let hdr = (flen as u32).to_le_bytes();
        std::thread::sleep(Duration::from_millis(300));
        t0 = now_ns();
        for i in 0..frames {
            patch(&mut scratch, prefix, i, now_ns());
            if write_frame(&mut stdin, &hdr, &scratch).is_err() {
                eprintln!("write failed");
                return 3;
            }
        }
        drop(stdin);
    }
    let mut out = String::new();
    child.stdout.take().unwrap().read_to_string(&mut out).ok();
    let _ = child.wait();
    let t1 = now_ns();
    let secs = (t1 - t0) as f64 / 1e9;
    let line = out.lines().last().unwrap_or("").replace('"', "'");
    // the ring: one copy in user space. the pipe: written by the kernel and read back (2 copies of the
    // length and the frame), plus what the parser moved down in its buffer
    let moved = line.find("moved=").map(|i| json_field(&format!("\"moved\":{}", &line[i + 6..]), "moved")).unwrap_or(0.0);
    let payload = frames as f64 * flen as f64;
    let copies = if kind == "ring" { copied as f64 / payload } else { (2.0 * (payload + 4.0 * frames as f64) + moved) / payload };
    println!(
        "{{\"mojo\":\"{}\",\"frame_bytes\":{},\"frames\":{},\"secs\":{:.3},\"frames_per_s\":{:.0},\"mb_per_s\":{:.1},\"copies_per_byte\":{:.2},\"parser_said\":\"{}\"}}",
        kind,
        flen,
        frames,
        secs,
        frames as f64 / secs,
        payload / secs / 1e6,
        copies,
        line
    );
    if line.contains(&format!("frames={} ", frames)) && line.contains("errors=0 ") {
        0
    } else {
        1
    }
}

fn text_field(line: &str, key: &str) -> String {
    let pat = format!("\"{}\":\"", key);
    match line.find(&pat) {
        Some(i) => {
            let rest = &line[i + pat.len()..];
            rest[..rest.find('"').unwrap_or(rest.len())].to_string()
        }
        None => String::new(),
    }
}

fn size_name(b: f64) -> String {
    if b >= 1048576.0 {
        format!("{} MiB", b / 1048576.0)
    } else if b >= 1024.0 {
        format!("{} KiB", b / 1024.0)
    } else {
        format!("{} B", b)
    }
}

/// Markdown tables from the JSON lines of the runs
fn table(path: &str) -> i32 {
    let text = std::fs::read_to_string(path).unwrap_or_default();
    println!("| transport | frame | mode | frames/s | MB/s | p50 us | p99 us | copies per payload byte | CPU ms (producer + consumer) | ok |");
    println!("|---|---|---|---|---|---|---|---|---|---|");
    for l in text.lines().filter(|l| l.starts_with("{\"transport\"")) {
        println!(
            "| {} | {} | {} | {:.0} | {:.0} | {:.1} | {:.1} | {:.2} | {:.0} + {:.0} | {} |",
            text_field(l, "transport"),
            size_name(json_field(l, "frame_bytes")),
            text_field(l, "mode"),
            json_field(l, "frames_per_s"),
            json_field(l, "mb_per_s"),
            json_field(l, "p50"),
            json_field(l, "p99"),
            json_field(l, "copies_per_byte"),
            json_field(l, "cpu_ms_producer"),
            json_field(l, "cpu_ms_consumer"),
            if l.contains("\"ok\":true") { "yes" } else { "NO" }
        );
    }
    println!();
    println!("| into the Mojo parser | frame | frames/s | MB/s | copies per payload byte | the parser said |");
    println!("|---|---|---|---|---|---|");
    for l in text.lines().filter(|l| l.starts_with("{\"mojo\"")) {
        println!(
            "| {} | {} | {:.0} | {:.0} | {:.2} | {} |",
            text_field(l, "mojo"),
            size_name(json_field(l, "frame_bytes")),
            json_field(l, "frames_per_s"),
            json_field(l, "mb_per_s"),
            json_field(l, "copies_per_byte"),
            text_field(l, "parser_said").replace('\'', "")
        );
    }
    0
}

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let arg = |i: usize| a.get(i).cloned().unwrap_or_default();
    let num = |i: usize, d: u64| a.get(i).and_then(|s| s.parse().ok()).unwrap_or(d);
    let code = match arg(1).as_str() {
        "run" => run(&arg(2), num(3, 100_000), num(4, 256) as usize, num(5, 0)),
        "mojo" => mojo(&arg(2), &arg(3), num(4, 100_000), num(5, 256) as usize),
        "table" => table(&arg(2)),
        "consume" => {
            match arg(2).as_str() {
                "ring" => consume_ring(&arg(3)),
                "pipe" => consume_stream(std::io::stdin().lock(), "pipe"),
                "tcp" => {
                    let s = TcpStream::connect(format!("127.0.0.1:{}", arg(3))).expect("connect");
                    s.set_nodelay(true).ok();
                    consume_stream(s, "tcp");
                }
                _ => {}
            }
            0
        }
        _ => {
            eprintln!("usage: ringbench run ring|pipe|tcp FRAMES SIZE [RATE] | mojo ring|pipe PARSER FRAMES SIZE");
            2
        }
    };
    std::process::exit(code);
}
