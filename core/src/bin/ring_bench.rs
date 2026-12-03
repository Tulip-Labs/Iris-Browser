//! The ring against a unix socket and a loopback TCP socket, between two threads:
//! messages per second (one way, fixed size) and the latency of a ping-pong
//! (half of the round trip: p50 and p99). The ring is measured with a spinning
//! consumer (it burns a core while it waits: the fastest case, and not what Iris
//! does) and with an eventfd wake (the consumer sleeps in the kernel until the
//! producer writes the eventfd: one syscall each side).
//!
//!   ring_bench [MESSAGES]
use iris_core::ring::Ring;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::fd::FromRawFd;
use std::os::unix::net::UnixStream;
use std::time::Instant;

extern "C" {
    fn eventfd(init: u32, flags: i32) -> i32;
}

struct Efd(std::fs::File);
impl Efd {
    fn new() -> Efd {
        Efd(unsafe { std::fs::File::from_raw_fd(eventfd(0, 0)) })
    }
    fn signal(&self) {
        let _ = (&self.0).write_all(&1u64.to_ne_bytes());
    }
    fn wait(&self) {
        let mut b = [0u8; 8];
        let _ = (&self.0).read_exact(&mut b);
    }
}

fn pct(v: &mut Vec<f64>, p: f64) -> f64 {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[((v.len() as f64 - 1.0) * p) as usize]
}

fn report(name: &str, size: usize, msgs: usize, secs: f64, lat: &mut Vec<f64>) {
    println!(
        "BENCH transport={name} msg_bytes={size} msgs_per_s={:.0} half_rtt_p50_us={:.2} half_rtt_p99_us={:.2}",
        msgs as f64 / secs,
        pct(lat, 0.5) / 2000.0,
        pct(lat, 0.99) / 2000.0
    );
}

const PINGS: usize = 20000;

fn ring_pair(cap: u32) -> (Ring, Ring) {
    let a = Ring::create(cap).unwrap();
    let b = Ring::attach(&format!("/proc/{}/fd/{}", std::process::id(), a.fd)).unwrap();
    (a, b)
}

fn bench_ring(size: usize, n: usize, wake: bool) {
    // throughput: producer thread pushes, this thread pops
    let (mut p, mut c) = ring_pair(1 << 20);
    let efd = std::sync::Arc::new(Efd::new());
    let e2 = efd.clone();
    let t0 = Instant::now();
    let th = std::thread::spawn(move || {
        let msg = vec![7u8; size];
        for _ in 0..n {
            while !p.push(&msg) {
                std::thread::yield_now();
            }
            if wake {
                e2.signal();
            }
        }
    });
    let mut buf = vec![0u8; size.max(8)];
    let mut got = 0;
    while got < n {
        match c.pop(&mut buf) {
            Some(_) => got += 1,
            None => {
                if wake {
                    efd.wait()
                } else {
                    std::hint::spin_loop()
                }
            }
        }
    }
    let secs = t0.elapsed().as_secs_f64();
    th.join().unwrap();

    // latency: ping-pong over two rings
    let (mut a_tx, mut a_rx) = ring_pair(1 << 16);
    let (mut b_tx, mut b_rx) = ring_pair(1 << 16);
    let ea = std::sync::Arc::new(Efd::new());
    let eb = std::sync::Arc::new(Efd::new());
    let (ea2, eb2) = (ea.clone(), eb.clone());
    let echo = std::thread::spawn(move || {
        let mut buf = vec![0u8; size.max(8)];
        for _ in 0..PINGS {
            loop {
                if a_rx.pop(&mut buf).is_some() {
                    break;
                }
                if wake {
                    ea2.wait()
                } else {
                    std::hint::spin_loop()
                }
            }
            while !b_tx.push(&buf[..size]) {}
            if wake {
                eb2.signal();
            }
        }
    });
    let msg = vec![1u8; size];
    let mut buf = vec![0u8; size.max(8)];
    let mut lat = Vec::with_capacity(PINGS);
    for _ in 0..PINGS {
        let t = Instant::now();
        while !a_tx.push(&msg) {}
        if wake {
            ea.signal();
        }
        loop {
            if b_rx.pop(&mut buf).is_some() {
                break;
            }
            if wake {
                eb.wait()
            } else {
                std::hint::spin_loop()
            }
        }
        lat.push(t.elapsed().as_nanos() as f64);
    }
    echo.join().unwrap();
    report(if wake { "ring+eventfd" } else { "ring-spin" }, size, n, secs, &mut lat);
}

fn bench_stream<S: Read + Write + Send + 'static>(name: &str, size: usize, n: usize, mk: impl Fn() -> (S, S)) {
    let (mut tx, mut rx) = mk();
    let t0 = Instant::now();
    let th = std::thread::spawn(move || {
        let msg = vec![7u8; size];
        for _ in 0..n {
            tx.write_all(&msg).unwrap();
        }
    });
    let mut buf = vec![0u8; size];
    for _ in 0..n {
        rx.read_exact(&mut buf).unwrap();
    }
    let secs = t0.elapsed().as_secs_f64();
    th.join().unwrap();

    let (mut a, mut b) = mk();
    let echo = std::thread::spawn(move || {
        let mut buf = vec![0u8; size];
        for _ in 0..PINGS {
            b.read_exact(&mut buf).unwrap();
            b.write_all(&buf).unwrap();
        }
    });
    let msg = vec![1u8; size];
    let mut buf = vec![0u8; size];
    let mut lat = Vec::with_capacity(PINGS);
    for _ in 0..PINGS {
        let t = Instant::now();
        a.write_all(&msg).unwrap();
        a.read_exact(&mut buf).unwrap();
        lat.push(t.elapsed().as_nanos() as f64);
    }
    echo.join().unwrap();
    report(name, size, n, secs, &mut lat);
}

fn main() {
    let n: usize = std::env::args().nth(1).and_then(|a| a.parse().ok()).unwrap_or(500_000);
    println!("# per message: ring-spin 2 copies, 0 syscalls; ring+eventfd 2 copies, 2 syscalls; sockets 2 copies (user to kernel to user), 2 syscalls");
    for size in [64usize, 1024] {
        bench_ring(size, n, false);
        bench_ring(size, n, true);
        bench_stream("unix-socket", size, n, || {
            let (a, b) = UnixStream::pair().unwrap();
            (a, b)
        });
        bench_stream("tcp-loopback", size, n, || {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let a = TcpStream::connect(l.local_addr().unwrap()).unwrap();
            let (b, _) = l.accept().unwrap();
            a.set_nodelay(true).unwrap();
            b.set_nodelay(true).unwrap();
            (a, b)
        });
    }
}
