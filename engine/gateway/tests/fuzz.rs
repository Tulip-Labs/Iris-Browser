//! Fuzzing the frame splitter without a socket: random streams, cut at random
//! places, truncated, corrupted, with huge lengths. It must never panic, and
//! the frames it finds must not depend on where the stream was cut.
//! FUZZ_SECONDS sets the time budget (default 3).
use std::time::{Duration, Instant};

use gateway::framing::{FrameBuf, FrameError};

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
}

/// decode a whole stream, feeding it in pieces of the given sizes
fn decode(data: &[u8], rng: &mut Rng, max_chunk: usize, max_frame: usize) -> (Vec<Vec<u8>>, Option<FrameError>) {
    let mut fb = FrameBuf::new(64, max_frame);
    let mut out = Vec::new();
    let mut off = 0;
    loop {
        loop {
            match fb.peek() {
                Ok(Some(s)) => {
                    out.push(fb.bytes(s).to_vec());
                    fb.consume(s);
                }
                Ok(None) => break,
                Err(e) => return (out, Some(e)),
            }
        }
        if off >= data.len() {
            return (out, None);
        }
        let want = 1 + rng.below(max_chunk);
        let sp = fb.spare();
        assert!(!sp.is_empty());
        let n = sp.len().min(want).min(data.len() - off);
        sp[..n].copy_from_slice(&data[off..off + n]);
        fb.filled(n);
        off += n;
    }
}

fn random_stream(rng: &mut Rng) -> Vec<u8> {
    let mut v = Vec::new();
    for _ in 0..rng.below(20) {
        let len = match rng.below(10) {
            0 => 0,
            1 => rng.below(70_000),
            _ => rng.below(200),
        };
        v.extend_from_slice(format!("{len}:").as_bytes());
        for _ in 0..len {
            v.push(rng.next() as u8);
        }
    }
    v
}

#[test]
fn chunking_never_changes_the_frames() {
    let secs: u64 = std::env::var("FUZZ_SECONDS").ok().and_then(|s| s.parse().ok()).unwrap_or(3);
    let end = Instant::now() + Duration::from_secs(secs);
    let mut rng = Rng(0x9E3779B97F4A7C15);
    let mut runs = 0u64;
    while Instant::now() < end {
        let mut data = random_stream(&mut rng);
        // sometimes truncate, sometimes corrupt a few bytes, sometimes insert a giant length
        match rng.below(4) {
            0 if !data.is_empty() => {
                let cut = rng.below(data.len());
                data.truncate(cut);
            }
            1 if !data.is_empty() => {
                for _ in 0..1 + rng.below(4) {
                    let i = rng.below(data.len());
                    data[i] = rng.next() as u8;
                }
            }
            2 => {
                let at = rng.below(data.len() + 1);
                let junk: &[u8] = [&b"99999999999:"[..], b"4294967296:", b":", b"0000000005:abcde", b"-3:"][rng.below(5)];
                data.splice(at..at, junk.iter().copied());
            }
            _ => {}
        }
        let (whole, e1) = decode(&data, &mut rng, usize::MAX / 2, 1 << 20);
        let (bytes, e2) = decode(&data, &mut rng, 1, 1 << 20);
        let (odd, e3) = decode(&data, &mut rng, 97, 1 << 20);
        assert_eq!(whole, bytes);
        assert_eq!(whole, odd);
        assert_eq!(e1, e2);
        assert_eq!(e1, e3);
        runs += 1;
    }
    eprintln!("fuzz: {runs} streams in {secs} s");
    assert!(runs > 100);
}

#[test]
fn huge_lengths_are_refused_without_allocating() {
    let mut fb = FrameBuf::new(64, 1 << 20);
    for b in b"4000000000:" {
        let sp = fb.spare();
        sp[0] = *b;
        fb.filled(1);
    }
    assert_eq!(fb.peek(), Err(FrameError::TooLarge));
    assert!(fb.capacity() <= 128);
}
