//! The ring's Rust writer for the cross-language test: makes a ring, prints
//! "RING /proc/PID/fd/N", waits for a reader, writes the test stream (see
//! linux/gecko/ringtest) and "DONE". The Odin reader checks it.
//!   ring_write FRAMES
use iris_core::ring::Ring;
use std::time::Instant;

fn main() {
    let frames: u64 = std::env::args().nth(1).and_then(|a| a.parse().ok()).expect("usage: ring_write FRAMES");
    let mut r = Ring::create(1 << 16).expect("ring");
    println!("RING /proc/{}/fd/{}", std::process::id(), r.fd);
    // the reader sets 'ready' (offset 16)
    while !r.is_ready() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    let t0 = Instant::now();
    let mut buf = [0u8; 512];
    for seq in 1..=frames {
        let n = 1 + (seq * 37 % 300) as usize;
        for i in 0..n {
            buf[i] = (seq * 131 + i as u64 * 7) as u8;
        }
        while !r.push(&buf[..n]) {
            std::thread::yield_now();
        }
    }
    while !r.push(b"DONE") {
        std::thread::yield_now();
    }
    println!("WROTE frames={frames} full_waits={} seconds={:.3}", r.full, t0.elapsed().as_secs_f64());
    while r.used() > 0 {
        std::thread::sleep(std::time::Duration::from_millis(2));
    }
    std::thread::sleep(std::time::Duration::from_millis(50));
}
