//! The shared-memory ring, Rust side. The layout is documented once, in
//! linux/gecko/ring/ring.odin (the Odin side); this follows it exactly:
//! one producer, one consumer, lock-free, 256 bytes of header, frames of
//! `u32 length, u32 seq, payload` padded to 8, PAD frames at the end of the area.

use std::ffi::{c_char, c_void};
use std::fs::OpenOptions;
use std::os::fd::AsRawFd;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};

extern "C" {
    fn mmap(addr: *mut c_void, len: usize, prot: i32, flags: i32, fd: i32, off: i64) -> *mut c_void;
    fn munmap(addr: *mut c_void, len: usize) -> i32;
    fn memfd_create(name: *const c_char, flags: u32) -> i32;
    fn ftruncate(fd: i32, len: i64) -> i32;
}

const PROT_RW: i32 = 3;
const MAP_SHARED: i32 = 1;
pub const MAGIC: u64 = 0x474e4952_53495249;
pub const HEADER: usize = 256;
const HEAD_AT: usize = 64;
const TAIL_AT: usize = 128;
const READY_AT: usize = 16;
pub const PAD: u32 = 0xFFFF_FFFF;

pub struct Ring {
    base: *mut u8,
    cap: u64,
    mask: u64,
    total: usize,
    seq: u32,
    /// frames refused because the ring was full
    pub full: u64,
    /// keeps a descriptor opened by `attach` alive as long as the mapping
    _fd: Option<std::fs::File>,
    pub fd: i32,
}

// the producer and the consumer are each one thread at a time; the ring is
// moved to that thread
unsafe impl Send for Ring {}

fn round8(n: u64) -> u64 {
    (n + 7) & !7
}

impl Ring {
    /// a new ring of `capacity` bytes (a power of two) in a memfd
    pub fn create(capacity: u32) -> Option<Ring> {
        if capacity < 64 || capacity & (capacity - 1) != 0 {
            return None;
        }
        let total = HEADER + capacity as usize;
        unsafe {
            let fd = memfd_create(c"iris-ring".as_ptr(), 0);
            if fd < 0 || ftruncate(fd, total as i64) != 0 {
                return None;
            }
            let m = mmap(std::ptr::null_mut(), total, PROT_RW, MAP_SHARED, fd, 0);
            if m as isize == -1 {
                return None;
            }
            let base = m as *mut u8;
            (base as *mut u64).write(MAGIC);
            (base.add(8) as *mut u32).write(1);
            (base.add(12) as *mut u32).write(capacity);
            Some(Ring { base, cap: capacity as u64, mask: capacity as u64 - 1, total, seq: 0, full: 0, _fd: None, fd })
        }
    }

    /// maps a ring by a path (/proc/PID/fd/N, or a file of a tmpfs)
    pub fn attach(path: &str) -> Option<Ring> {
        let f = OpenOptions::new().read(true).write(true).open(path).ok()?;
        let total = f.metadata().ok()?.len() as usize;
        if total <= HEADER {
            return None;
        }
        unsafe {
            let m = mmap(std::ptr::null_mut(), total, PROT_RW, MAP_SHARED, f.as_raw_fd(), 0);
            if m as isize == -1 {
                return None;
            }
            let base = m as *mut u8;
            let cap = (base.add(12) as *const u32).read();
            if (base as *const u64).read() != MAGIC || (base.add(8) as *const u32).read() != 1 || cap as usize + HEADER != total || cap & (cap - 1) != 0 {
                munmap(m, total);
                return None;
            }
            let fd = f.as_raw_fd();
            Some(Ring { base, cap: cap as u64, mask: cap as u64 - 1, total, seq: 0, full: 0, _fd: Some(f), fd })
        }
    }

    /// tells a waiting writer that a reader is here (used by the tests)
    pub fn set_ready(&self) {
        unsafe { (&*(self.base.add(READY_AT) as *const AtomicU32)).store(1, Ordering::Release) }
    }

    /// a reader has said it is here
    pub fn is_ready(&self) -> bool {
        unsafe { (&*(self.base.add(READY_AT) as *const AtomicU32)).load(Ordering::Acquire) != 0 }
    }

    fn head(&self) -> &AtomicU64 {
        unsafe { &*(self.base.add(HEAD_AT) as *const AtomicU64) }
    }
    fn tail(&self) -> &AtomicU64 {
        unsafe { &*(self.base.add(TAIL_AT) as *const AtomicU64) }
    }

    /// appends a frame; false when it does not fit now
    pub fn push(&mut self, payload: &[u8]) -> bool {
        let n = payload.len() as u64;
        if n > self.cap / 2 {
            return false;
        }
        let size = 8 + round8(n);
        let mut head = self.head().load(Ordering::Relaxed);
        let tail = self.tail().load(Ordering::Acquire);
        let mut at = head & self.mask;
        let room = self.cap - at;
        let mut need = size;
        let mut pad = 0;
        if size > room {
            pad = room;
            need = size + pad;
        }
        if self.cap - (head - tail) < need {
            self.full += 1;
            return false;
        }
        unsafe {
            if pad > 0 {
                (self.base.add(HEADER + at as usize) as *mut u32).write(PAD);
                head += pad;
                at = 0;
            }
            self.seq = self.seq.wrapping_add(1);
            if self.seq == 0 {
                self.seq = 1;
            }
            let p = self.base.add(HEADER + at as usize);
            (p as *mut u32).write(n as u32);
            (p.add(4) as *mut u32).write(self.seq);
            std::ptr::copy_nonoverlapping(payload.as_ptr(), p.add(8), n as usize);
        }
        self.head().store(head + size, Ordering::Release);
        true
    }

    /// the next frame into `buf`: (length, seq); None when the ring is empty
    /// or the frame does not fit in `buf` (then it stays)
    pub fn pop(&mut self, buf: &mut [u8]) -> Option<(usize, u32)> {
        loop {
            let tail = self.tail().load(Ordering::Relaxed);
            let head = self.head().load(Ordering::Acquire);
            if tail == head {
                return None;
            }
            let at = tail & self.mask;
            unsafe {
                let p = self.base.add(HEADER + at as usize);
                let length = (p as *const u32).read();
                if length == PAD {
                    self.tail().store(tail + (self.cap - at), Ordering::Release);
                    continue;
                }
                if length as usize > buf.len() {
                    return None;
                }
                let seq = (p.add(4) as *const u32).read();
                std::ptr::copy_nonoverlapping(p.add(8), buf.as_mut_ptr(), length as usize);
                self.tail().store(tail + 8 + round8(length as u64), Ordering::Release);
                return Some((length as usize, seq));
            }
        }
    }

    /// bytes waiting
    pub fn used(&self) -> u64 {
        self.head().load(Ordering::Acquire) - self.tail().load(Ordering::Acquire)
    }
}

impl Drop for Ring {
    fn drop(&mut self) {
        unsafe {
            munmap(self.base as *mut c_void, self.total);
        }
    }
}
