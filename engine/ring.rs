//! ring.rs: a shared-memory single-producer single-consumer ring of frames.
//! The layout is in engine/RING.md; this file and the other readers and writers
//! (Mojo, Nim, Odin) all follow that document.
//!
//! The producer copies a frame into the ring once. The consumer gets a slice of
//! the mapping and reads it in place: no copy, no syscall per frame. The positions
//! `head` (written by the producer) and `tail` (written by the consumer) only
//! grow; each sits alone in its own cache line.
//!
//! Frames never wrap: when one does not fit before the end, the producer writes a
//! pad frame that fills the rest and starts the real frame at offset 0. So a
//! frame is always one contiguous slice, which is what an in-place tokenizer needs.
#![allow(unsafe_code)]

use std::ffi::CString;
use std::io;
use std::ptr;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::time::{Duration, Instant};

pub const MAGIC: u64 = u64::from_le_bytes(*b"IRISRING");
pub const VERSION: u32 = 1;
pub const HEADER: usize = 4096;
pub const OFF_MAGIC: usize = 0;
pub const OFF_VERSION: usize = 8;
pub const OFF_HEADER: usize = 12;
pub const OFF_CAPACITY: usize = 16;
pub const OFF_HEAD: usize = 64;
pub const OFF_TAIL: usize = 128;
pub const OFF_CLOSED: usize = 192;
pub const FRAME_HEADER: usize = 8;
pub const TAG_DATA: u32 = 0;
pub const TAG_PAD: u32 = 1;

#[derive(Debug, PartialEq, Eq)]
pub enum RingError {
    /// not enough room right now (the consumer is behind)
    Full,
    /// the frame can never fit (more than half the capacity)
    TooLarge,
    /// the other side did not come in time
    Timeout,
}

fn align8(n: usize) -> usize {
    (n + 7) & !7
}

/// The mapping. Both sides hold one.
pub struct Map {
    base: *mut u8,
    len: usize,
    cap: usize,
    fd: i32,
}

// SAFETY: the mapping is plain shared memory; the types built on it keep one
// owner per role (one producer, one consumer)
unsafe impl Send for Map {}

fn last_err() -> io::Error {
    io::Error::last_os_error()
}

impl Map {
    /// Create the file (a tmpfs path such as /dev/shm/NAME), size it and write the header.
    pub fn create(path: &str, capacity: usize) -> io::Result<Map> {
        if !capacity.is_power_of_two() || capacity < 4096 {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "capacity must be a power of two, at least 4096"));
        }
        let c = CString::new(path).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path"))?;
        let len = HEADER + capacity;
        // SAFETY: plain syscalls on a valid C string; every result is checked
        unsafe {
            let fd = libc::open(c.as_ptr(), libc::O_CREAT | libc::O_RDWR | libc::O_TRUNC | libc::O_CLOEXEC, 0o600);
            if fd < 0 {
                return Err(last_err());
            }
            if libc::ftruncate(fd, len as libc::off_t) != 0 {
                let e = last_err();
                libc::close(fd);
                return Err(e);
            }
            let m = Map::map_fd(fd, len, capacity)?;
            let b = m.base;
            ptr::write_bytes(b, 0, HEADER);
            (b.add(OFF_VERSION) as *mut u32).write(VERSION);
            (b.add(OFF_HEADER) as *mut u32).write(HEADER as u32);
            (b.add(OFF_CAPACITY) as *mut u64).write(capacity as u64);
            // the magic goes last, with release: a reader that sees it sees the rest
            (&*(b.add(OFF_MAGIC) as *const AtomicU64)).store(MAGIC, Ordering::Release);
            Ok(m)
        }
    }

    /// Open an existing ring; waits up to `wait` for the producer to create it.
    pub fn open(path: &str, wait: Duration) -> io::Result<Map> {
        let c = CString::new(path).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path"))?;
        let t0 = Instant::now();
        loop {
            // SAFETY: plain syscalls on a valid C string; every result is checked
            unsafe {
                let fd = libc::open(c.as_ptr(), libc::O_RDWR | libc::O_CLOEXEC);
                if fd >= 0 {
                    let mut st: libc::stat = std::mem::zeroed();
                    let mut owned = false; // Map::map owns the fd once it has been called
                    if libc::fstat(fd, &mut st) == 0 && st.st_size as usize > HEADER {
                        let len = st.st_size as usize;
                        let cap = len - HEADER;
                        if cap.is_power_of_two() {
                            owned = true;
                            let m = Map::map_fd(fd, len, cap)?;
                            let magic = (&*(m.base.add(OFF_MAGIC) as *const AtomicU64)).load(Ordering::Acquire);
                            if magic == MAGIC {
                                let ver = (m.base.add(OFF_VERSION) as *const u32).read();
                                let cap_in = (m.base.add(OFF_CAPACITY) as *const u64).read() as usize;
                                if ver != VERSION || cap_in != cap {
                                    return Err(io::Error::new(io::ErrorKind::InvalidData, "ring header does not match"));
                                }
                                return Ok(m);
                            }
                            // the producer has not written the header yet: m is dropped (and the fd closed)
                        }
                    }
                    if !owned {
                        libc::close(fd);
                    }
                }
            }
            if t0.elapsed() > wait {
                return Err(io::Error::new(io::ErrorKind::TimedOut, "ring not there"));
            }
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    unsafe fn map_fd(fd: i32, len: usize, cap: usize) -> io::Result<Map> {
        let p = libc::mmap(ptr::null_mut(), len, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_SHARED, fd, 0);
        if p == libc::MAP_FAILED {
            let e = last_err();
            libc::close(fd);
            return Err(e);
        }
        Ok(Map { base: p as *mut u8, len, cap, fd })
    }

    pub fn capacity(&self) -> usize {
        self.cap
    }

    fn head(&self) -> &AtomicU64 {
        // SAFETY: the header is mapped, 8-aligned, and lives as long as self
        unsafe { &*(self.base.add(OFF_HEAD) as *const AtomicU64) }
    }

    fn tail(&self) -> &AtomicU64 {
        // SAFETY: as head()
        unsafe { &*(self.base.add(OFF_TAIL) as *const AtomicU64) }
    }

    fn closed(&self) -> &AtomicU32 {
        // SAFETY: as head()
        unsafe { &*(self.base.add(OFF_CLOSED) as *const AtomicU32) }
    }

    fn data(&self) -> *mut u8 {
        // SAFETY: HEADER is inside the mapping
        unsafe { self.base.add(HEADER) }
    }
}

impl Drop for Map {
    fn drop(&mut self) {
        // SAFETY: base/len came from mmap, fd from open; nothing uses them after this
        unsafe {
            libc::munmap(self.base as *mut libc::c_void, self.len);
            libc::close(self.fd);
        }
    }
}

#[derive(Debug, Default, Clone, Copy)]
pub struct RingStats {
    pub frames: u64,
    pub payload_bytes: u64,
    /// bytes copied by this side in user space (producer: the one copy into the ring; consumer: 0)
    pub bytes_copied: u64,
    pub full_waits: u64,
    pub pads: u64,
}

pub struct Producer {
    m: Map,
    head: u64,
    tail_cache: u64,
    pub stats: RingStats,
}

impl Producer {
    pub fn create(path: &str, capacity: usize) -> io::Result<Producer> {
        Ok(Producer { m: Map::create(path, capacity)?, head: 0, tail_cache: 0, stats: RingStats::default() })
    }

    pub fn capacity(&self) -> usize {
        self.m.cap
    }

    /// The largest payload one frame may have.
    pub fn max_payload(&self) -> usize {
        self.m.cap / 2 - FRAME_HEADER
    }

    /// Try to write one frame. Never blocks.
    pub fn try_push(&mut self, payload: &[u8]) -> Result<(), RingError> {
        let total = FRAME_HEADER + align8(payload.len());
        if payload.len() > self.max_payload() || payload.len() > u32::MAX as usize - 8 {
            return Err(RingError::TooLarge);
        }
        let cap = self.m.cap as u64;
        let mask = cap - 1;
        let off = self.head & mask;
        let rem = cap - off;
        let need = if (total as u64) <= rem { total as u64 } else { rem + total as u64 };
        if cap - (self.head - self.tail_cache) < need {
            self.tail_cache = self.m.tail().load(Ordering::Acquire);
            if cap - (self.head - self.tail_cache) < need {
                return Err(RingError::Full);
            }
        }
        let mut pos = self.head;
        let data = self.m.data();
        // SAFETY: all offsets below are < cap: off + total <= cap after the pad; the
        // consumer does not read the range [head, head + need) until head is published
        unsafe {
            if (total as u64) > rem {
                let p = data.add(off as usize);
                (p as *mut u32).write((rem as usize - FRAME_HEADER) as u32);
                (p.add(4) as *mut u32).write(TAG_PAD);
                pos += rem;
                self.stats.pads += 1;
            }
            let p = data.add((pos & mask) as usize);
            (p as *mut u32).write(payload.len() as u32);
            (p.add(4) as *mut u32).write(TAG_DATA);
            ptr::copy_nonoverlapping(payload.as_ptr(), p.add(FRAME_HEADER), payload.len());
            pos += total as u64;
        }
        self.head = pos;
        self.m.head().store(pos, Ordering::Release);
        self.stats.frames += 1;
        self.stats.payload_bytes += payload.len() as u64;
        self.stats.bytes_copied += payload.len() as u64;
        Ok(())
    }

    /// Write one frame, waiting (spin, then yield, then sleep) while the ring is full.
    pub fn push(&mut self, payload: &[u8], timeout: Duration) -> Result<(), RingError> {
        let t0 = Instant::now();
        let mut spins = 0u32;
        loop {
            match self.try_push(payload) {
                Err(RingError::Full) => {
                    if spins == 0 {
                        self.stats.full_waits += 1;
                    }
                    spins += 1;
                    if spins < 200 {
                        std::hint::spin_loop();
                    } else if spins < 2000 {
                        std::thread::yield_now();
                    } else {
                        std::thread::sleep(Duration::from_micros(50));
                    }
                    if spins.is_multiple_of(256) && t0.elapsed() > timeout {
                        return Err(RingError::Timeout);
                    }
                }
                other => return other,
            }
        }
    }

    /// Tell the consumer that no more frames come.
    pub fn close(&mut self) {
        self.m.closed().store(1, Ordering::Release);
    }
}

pub struct Consumer {
    m: Map,
    tail: u64,
    head_cache: u64,
    pub stats: RingStats,
}

impl Consumer {
    pub fn open(path: &str, wait: Duration) -> io::Result<Consumer> {
        Ok(Consumer { m: Map::open(path, wait)?, tail: 0, head_cache: 0, stats: RingStats::default() })
    }

    pub fn capacity(&self) -> usize {
        self.m.cap
    }

    pub fn is_closed(&self) -> bool {
        self.m.closed().load(Ordering::Acquire) != 0
    }

    /// Hand every frame that is there to `f`, as a slice of the mapping (no copy), then
    /// give the space back with one store. Returns the number of frames.
    pub fn poll<F: FnMut(&[u8])>(&mut self, mut f: F) -> usize {
        self.head_cache = self.m.head().load(Ordering::Acquire);
        let cap = self.m.cap as u64;
        let mask = cap - 1;
        let data = self.m.data();
        let mut n = 0;
        while self.tail < self.head_cache {
            let off = (self.tail & mask) as usize;
            // SAFETY: the producer wrote [tail, head) before its release store of head, which we
            // loaded with acquire; it does not touch that range until we publish tail
            unsafe {
                let p = data.add(off);
                let len = (p as *const u32).read() as usize;
                let tag = (p.add(4) as *const u32).read();
                if tag == TAG_PAD {
                    self.tail += (FRAME_HEADER + len) as u64;
                    continue;
                }
                let payload = std::slice::from_raw_parts(p.add(FRAME_HEADER), len);
                f(payload);
                self.stats.payload_bytes += len as u64;
                self.tail += (FRAME_HEADER + align8(len)) as u64;
            }
            n += 1;
        }
        self.stats.frames += n as u64;
        if n > 0 || self.tail != self.m.tail().load(Ordering::Relaxed) {
            self.m.tail().store(self.tail, Ordering::Release);
        }
        n
    }

    /// Wait for frames: spin, yield, then sleep. Returns 0 when the producer closed the ring
    /// and everything was read, or when `timeout` passed.
    pub fn poll_wait<F: FnMut(&[u8])>(&mut self, timeout: Duration, mut f: F) -> usize {
        let t0 = Instant::now();
        let mut spins = 0u32;
        loop {
            let n = self.poll(&mut f);
            if n > 0 {
                return n;
            }
            if self.is_closed() {
                // frames written before the close may have been missed by the poll above
                return self.poll(&mut f);
            }
            spins += 1;
            if spins < 2000 {
                std::hint::spin_loop();
            } else if spins < 20000 {
                std::thread::yield_now();
            } else {
                std::thread::sleep(Duration::from_micros(50));
            }
            if spins.is_multiple_of(256) && t0.elapsed() > timeout {
                return 0;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(name: &str) -> String {
        format!("/dev/shm/iris-ring-test-{}-{}", std::process::id(), name)
    }

    #[test]
    fn frames_in_order_and_wrap() {
        let path = tmp("wrap");
        let mut p = Producer::create(&path, 4096).unwrap();
        let mut c = Consumer::open(&path, Duration::from_secs(1)).unwrap();
        let mut seen = 0u64;
        for i in 0..5000u64 {
            let len = 1 + (i as usize * 37) % 700;
            let mut payload = vec![(i % 251) as u8; len];
            payload[0] = (i & 0xff) as u8;
            loop {
                match p.try_push(&payload) {
                    Ok(()) => break,
                    Err(RingError::Full) => {
                        c.poll(|f| {
                            assert_eq!(f[0], (seen & 0xff) as u8);
                            assert!(f[1..].iter().all(|&b| b == (seen % 251) as u8) || f.len() == 1);
                            seen += 1;
                        });
                    }
                    Err(e) => panic!("{:?}", e),
                }
            }
        }
        c.poll(|f| {
            assert_eq!(f[0], (seen & 0xff) as u8);
            seen += 1;
        });
        assert_eq!(seen, 5000);
        assert!(p.stats.pads > 0, "the test must wrap");
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn too_large_is_refused() {
        let path = tmp("large");
        let mut p = Producer::create(&path, 4096).unwrap();
        let big = vec![0u8; 3000];
        assert_eq!(p.try_push(&big), Err(RingError::TooLarge));
        assert!(p.try_push(&vec![0u8; p.max_payload()]).is_ok());
        std::fs::remove_file(&path).unwrap();
    }

    #[test]
    fn bad_capacity_and_missing_file() {
        assert!(Producer::create(&tmp("bad"), 5000).is_err());
        assert!(Consumer::open("/dev/shm/iris-ring-does-not-exist", Duration::from_millis(20)).is_err());
    }

    #[test]
    fn two_threads_no_torn_frames() {
        let path = tmp("threads");
        let mut p = Producer::create(&path, 1 << 16).unwrap();
        let mut c = Consumer::open(&path, Duration::from_secs(1)).unwrap();
        const N: u64 = 200_000;
        let t = std::thread::spawn(move || {
            let mut seq = 0u64;
            let mut buf = Vec::new();
            while seq < N {
                let len = 16 + ((seq * 2654435761) % 900) as usize;
                buf.clear();
                buf.extend_from_slice(&seq.to_le_bytes());
                buf.extend_from_slice(&(len as u64).to_le_bytes());
                buf.resize(len, (seq & 0xff) as u8);
                p.push(&buf, Duration::from_secs(20)).unwrap();
                seq += 1;
            }
            p.close();
        });
        let mut expect = 0u64;
        loop {
            let n = c.poll_wait(Duration::from_secs(20), |f| {
                let seq = u64::from_le_bytes(f[0..8].try_into().unwrap());
                let len = u64::from_le_bytes(f[8..16].try_into().unwrap()) as usize;
                assert_eq!(seq, expect, "frames out of order");
                assert_eq!(f.len(), len, "length torn");
                assert!(f[16..].iter().all(|&b| b == (seq & 0xff) as u8), "payload torn");
                expect += 1;
            });
            if n == 0 {
                break;
            }
        }
        t.join().unwrap();
        assert_eq!(expect, N);
        std::fs::remove_file(&path).unwrap();
    }
}
