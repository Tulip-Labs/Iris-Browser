//! The ring's Rust reader for the cross-language test (linux/gecko/ringtest in
//! Odin writes). Every frame is checked: frame seq has 1 + seq * 37 % 300
//! bytes, byte i is (seq * 131 + i * 7) & 255, the last frame is "DONE".
//!   ring_read PATH
use iris_core::ring::Ring;
use std::time::Instant;

fn main() {
    let path = std::env::args().nth(1).expect("usage: ring_read PATH");
    let Some(mut r) = Ring::attach(&path) else {
        eprintln!("not a ring: {path}");
        std::process::exit(1);
    };
    r.set_ready();
    let t0 = Instant::now();
    let mut buf = [0u8; 1024];
    let (mut next, mut frames, mut bytes, mut errors) = (1u32, 0u64, 0u64, 0u64);
    loop {
        let Some((n, seq)) = r.pop(&mut buf) else {
            std::thread::yield_now();
            continue;
        };
        if &buf[..n] == b"DONE" {
            break;
        }
        if seq != next || n != 1 + (seq as u64 * 37 % 300) as usize {
            errors += 1;
            next = seq;
        }
        for i in 0..n {
            if buf[i] != (seq as u64 * 131 + i as u64 * 7) as u8 {
                errors += 1;
                break;
            }
        }
        next = next.wrapping_add(1);
        frames += 1;
        bytes += n as u64;
    }
    let s = t0.elapsed().as_secs_f64();
    println!("READ lang=rust frames={frames} bytes={bytes} errors={errors} seconds={s:.3} frames_per_s={:.0}", frames as f64 / s);
    if errors > 0 {
        std::process::exit(1);
    }
}
