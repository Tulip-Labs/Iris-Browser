//! The gateway against a fake Marionette server on a local port: partial
//! frames, a split length prefix, big frames, a burst of 10k frames, timeouts,
//! a dropped connection, reconnect with backoff, and the C ABI.
use std::ffi::CString;
use std::time::{Duration, Instant};

use gateway::{ffi, Client, Config, Error};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

const T: Duration = Duration::from_secs(10);

fn frame(payload: &[u8]) -> Vec<u8> {
    let mut v = format!("{}:", payload.len()).into_bytes();
    v.extend_from_slice(payload);
    v
}

fn response(id: u32) -> Vec<u8> {
    frame(format!("[1,{id},null,{{\"value\":{id}}}]").as_bytes())
}

async fn listener() -> (TcpListener, String) {
    let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = l.local_addr().unwrap().to_string();
    (l, addr)
}

/// accept one client, run `f` on the socket
async fn serve_one<F, Fut>(l: TcpListener, f: F)
where
    F: FnOnce(tokio::net::TcpStream) -> Fut,
    Fut: std::future::Future<Output = ()>,
{
    let (s, _) = l.accept().await.unwrap();
    s.set_nodelay(true).unwrap();
    f(s).await;
}

const HELLO: &[u8] = b"{\"applicationType\":\"gecko\",\"marionetteProtocol\":3}";

#[tokio::test]
async fn hello_and_a_round_trip() {
    let (l, addr) = listener().await;
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        s.write_all(&frame(HELLO)).await.unwrap();
        // read one command: "<len>:<json>"
        let mut buf = vec![0u8; 256];
        let n = s.read(&mut buf).await.unwrap();
        let text = String::from_utf8_lossy(&buf[..n]).to_string();
        assert!(text.ends_with("[0,1,\"WebDriver:NewSession\",{}]"), "{text}");
        assert!(text.starts_with("30:"), "{text}");
        s.write_all(&response(1)).await.unwrap();
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(&c.frame(f)[f.payload - f.start..], HELLO);
    c.send(b"[0,1,\"WebDriver:NewSession\",{}]", T).await.unwrap();
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(&c.frame(f)[f.payload - f.start..], b"[1,1,null,{\"value\":1}]");
    srv.await.unwrap();
}

#[tokio::test]
async fn partial_frames_one_byte_at_a_time() {
    let (l, addr) = listener().await;
    let msg = response(7);
    let m2 = msg.clone();
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        for b in m2.iter() {
            s.write_all(&[*b]).await.unwrap();
            s.flush().await.unwrap();
            tokio::time::sleep(Duration::from_micros(200)).await;
        }
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(c.frame(f), &msg[..]);
    srv.await.unwrap();
}

#[tokio::test]
async fn split_length_prefix() {
    let (l, addr) = listener().await;
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        let payload = vec![b'y'; 123];
        for part in [&b"1"[..], b"2", b"3:"] {
            s.write_all(part).await.unwrap();
            s.flush().await.unwrap();
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
        s.write_all(&payload).await.unwrap();
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(c.frame(f).len(), 4 + 123);
    assert_eq!(&c.frame(f)[..4], b"123:");
    srv.await.unwrap();
}

async fn big(size: usize) {
    let (l, addr) = listener().await;
    let payload: Vec<u8> = (0..size).map(|i| b'a' + (i % 26) as u8).collect();
    let p2 = payload.clone();
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        s.write_all(&frame(&p2)).await.unwrap();
        s.write_all(&response(9)).await.unwrap(); // a small one behind it
        s.flush().await.unwrap();
        // keep the socket open until the client is done
        let mut b = [0u8; 1];
        let _ = s.read(&mut b).await;
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    let f = c.next_frame(Duration::from_secs(30)).await.unwrap();
    assert_eq!(&c.frame(f)[f.payload - f.start..], &payload[..]);
    let growths = c.stats().growths;
    assert!(growths <= 2, "growths {growths}");
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(c.frame(f), &response(9)[..]);
    c.close();
    srv.await.unwrap();
}

#[tokio::test]
async fn big_frame_8_mib() {
    big(8 * 1024 * 1024).await;
}

#[tokio::test]
async fn big_frame_64_mib() {
    big(64 * 1024 * 1024).await;
}

#[tokio::test]
async fn burst_of_10k_frames_in_odd_chunks() {
    let (l, addr) = listener().await;
    let n = 10_000u32;
    let mut all = Vec::new();
    for i in 0..n {
        all.extend_from_slice(&response(i));
    }
    let a2 = all.clone();
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        let mut rng = 0x2545F4914F6CDD1Du64;
        let mut off = 0;
        while off < a2.len() {
            rng ^= rng << 13;
            rng ^= rng >> 7;
            rng ^= rng << 17;
            let take = 1 + (rng % 9000) as usize;
            let end = (off + take).min(a2.len());
            s.write_all(&a2[off..end]).await.unwrap();
            off = end;
        }
        let mut b = [0u8; 1];
        let _ = s.read(&mut b).await;
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    let start = Instant::now();
    for i in 0..n {
        let f = c.next_frame(T).await.unwrap();
        assert_eq!(c.frame(f), &response(i)[..], "frame {i}");
    }
    let secs = start.elapsed().as_secs_f64();
    let st = c.stats();
    eprintln!("burst: {} frames, {} bytes, {:.0} frames/s, {:.1} MB/s, growths {}, compactions {}", st.frames, all.len(), n as f64 / secs, all.len() as f64 / secs / 1e6, st.growths, st.compactions);
    // 10k small frames cost no reallocation of the buffer
    assert_eq!(st.growths, 0);
    c.close();
    srv.await.unwrap();
}

#[tokio::test]
async fn timeout_keeps_the_partial_frame() {
    let (l, addr) = listener().await;
    let msg = response(3);
    let m2 = msg.clone();
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        s.write_all(&m2[..7]).await.unwrap();
        s.flush().await.unwrap();
        tokio::time::sleep(Duration::from_millis(400)).await;
        s.write_all(&m2[7..]).await.unwrap();
        let mut b = [0u8; 1];
        let _ = s.read(&mut b).await;
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    assert_eq!(c.next_frame(Duration::from_millis(100)).await.unwrap_err(), Error::Timeout);
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(c.frame(f), &msg[..]);
    c.close();
    srv.await.unwrap();
}

#[tokio::test]
async fn closed_in_the_middle_of_a_frame() {
    let (l, addr) = listener().await;
    let srv = tokio::spawn(serve_one(l, |mut s| async move {
        s.write_all(b"50:[1,2").await.unwrap();
        s.shutdown().await.unwrap();
    }));
    let mut c = Client::new(&addr, Config::default());
    c.connect(T).await.unwrap();
    assert_eq!(c.next_frame(T).await.unwrap_err(), Error::Closed);
    assert_eq!(c.next_frame(T).await.unwrap_err(), Error::NotConnected);
    srv.await.unwrap();
}

#[tokio::test]
async fn bad_header_and_too_large() {
    for (bytes, want) in [(&b"zz:1"[..], Error::BadHeader), (b"999999:", Error::TooLarge)] {
        let (l, addr) = listener().await;
        let b = bytes.to_vec();
        let srv = tokio::spawn(serve_one(l, |mut s| async move {
            s.write_all(&b).await.unwrap();
            let mut x = [0u8; 1];
            let _ = s.read(&mut x).await;
        }));
        let cfg = Config { max_frame: 1000, ..Config::default() };
        let mut c = Client::new(&addr, cfg);
        c.connect(T).await.unwrap();
        assert_eq!(c.next_frame(T).await.unwrap_err(), want);
        srv.abort();
    }
}

#[tokio::test]
async fn connect_retries_with_backoff() {
    // find a free port, leave it closed, open it after 400 ms
    let (l, addr) = listener().await;
    drop(l);
    let a2 = addr.clone();
    let srv = tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(400)).await;
        let l = TcpListener::bind(a2).await.unwrap();
        let (mut s, _) = l.accept().await.unwrap();
        s.write_all(&frame(HELLO)).await.unwrap();
        let mut b = [0u8; 1];
        let _ = s.read(&mut b).await;
    });
    let mut c = Client::new(&addr, Config::default());
    let t = Instant::now();
    let attempts = c.connect(Duration::from_secs(5)).await.unwrap();
    assert!(attempts >= 3, "attempts {attempts}");
    assert!(t.elapsed() >= Duration::from_millis(350));
    let f = c.next_frame(T).await.unwrap();
    assert_eq!(&c.frame(f)[f.payload - f.start..], HELLO);
    c.close();
    srv.abort();
}

#[tokio::test]
async fn connect_gives_up() {
    let (l, addr) = listener().await;
    drop(l);
    let mut c = Client::new(&addr, Config::default());
    let t = Instant::now();
    assert_eq!(c.connect(Duration::from_millis(300)).await.unwrap_err(), Error::ConnectFailed);
    assert!(t.elapsed() < Duration::from_secs(3));
}

#[test]
fn the_c_abi() {
    unsafe {
    let rt = tokio::runtime::Runtime::new().unwrap();
    let (l, addr) = rt.block_on(listener());
    rt.spawn(serve_one(l, |mut s| async move {
        s.write_all(&frame(HELLO)).await.unwrap();
        let mut buf = vec![0u8; 64];
        let n = s.read(&mut buf).await.unwrap();
        assert_eq!(&buf[..n], b"2:[]");
        s.write_all(&response(5)).await.unwrap();
        let mut b = [0u8; 1];
        let _ = s.read(&mut b).await;
    }));
    let caddr = CString::new(addr).unwrap();
    let h = ffi::gw_open(caddr.as_ptr(), 500, 0);
    assert!(!h.is_null());
    assert!(ffi::gw_connect(h, 5000) >= 1);
    let (mut p, mut len, mut off): (*const u8, usize, usize) = (std::ptr::null(), 0, 0);
    assert_eq!(ffi::gw_next_frame(h, 5000, &mut p, &mut len, &mut off), 0);
    let got = unsafe { std::slice::from_raw_parts(p, len) };
    assert_eq!(&got[off..], HELLO);
    assert_eq!(ffi::gw_send(h, b"[]".as_ptr(), 2, 5000), 0);
    assert_eq!(ffi::gw_next_frame(h, 5000, &mut p, &mut len, &mut off), 0);
    let got = unsafe { std::slice::from_raw_parts(p, len) };
    assert_eq!(got, &response(5)[..]);
    // nothing more is coming: a timeout, not a hang
    assert_eq!(ffi::gw_next_frame(h, 100, &mut p, &mut len, &mut off), Error::Timeout.code());
    let mut st = [0u64; 6];
    assert_eq!(ffi::gw_stats(h, st.as_mut_ptr()), 0);
    assert_eq!(st[0], 2); // hello and the response are consumed by the calls after them
    assert_eq!(ffi::gw_next_frame(std::ptr::null_mut(), 1, &mut p, &mut len, &mut off), Error::InvalidArg.code());
    assert_eq!(ffi::gw_close(h), 0);
    assert_eq!(ffi::gw_next_frame(h, 10, &mut p, &mut len, &mut off), Error::NotConnected.code());
    ffi::gw_free(h);
    assert!(ffi::gw_open(std::ptr::null(), 1, 0).is_null());
    }
}
