//! network_gateway.rs: the engine's network gateway.
//!
//! A non-blocking (tokio) TCP client for Marionette, Firefox's remote control
//! server. Marionette frames a message as `<length>:<json>`, the length being
//! the number of bytes of the JSON. The server speaks first (a hello frame:
//! `{"applicationType":"gecko","marionetteProtocol":3}`); the client answers
//! with commands `[0, id, "WebDriver:Navigate", {...}]` and reads responses
//! `[1, id, error, result]`.
//!
//! * `framing`: the byte-level frame splitter. No I/O, no unsafe. It reads into
//!   one reused buffer and hands out frames as ranges of it; the buffer only
//!   grows when one frame is bigger than the buffer, never per frame.
//! * `Client`: connect with backoff, send, next_frame with timeouts. async.
//! * `Gateway`: a `Client` plus a tokio runtime, blocking calls for callers
//!   that are not async (the C ABI).
//! * `ffi`: the C ABI (`gw_*`), the only module with unsafe code.
//!
//! Frames are handed out as (ptr, len) of the whole frame, `<len>:` prefix
//! included, valid until the next call on the same handle. The Mojo parser
//! reads the prefix itself.
#![deny(unsafe_code)]

use std::io::Write;
use std::time::{Duration, Instant};

/// The shared-memory ring (engine/RING.md): a frame is written once, read in place.
#[path = "ring.rs"]
pub mod ring;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;

pub mod framing {
    //! Splitting a byte stream into `<len>:<payload>` frames.

    /// A frame is at most this many digits of length (10 digits: up to 9_999_999_999).
    pub const MAX_HEADER_DIGITS: usize = 10;

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum FrameError {
        /// the stream does not start with `digits:`
        BadHeader,
        /// the length is over the limit
        TooLarge,
    }

    /// A frame in the buffer: `start..end` is the whole frame (prefix and
    /// payload), the payload begins at `payload`.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct Span {
        pub start: usize,
        pub end: usize,
        pub payload: usize,
    }

    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
    pub struct Stats {
        /// times the buffer was reallocated bigger (or smaller again)
        pub growths: u64,
        /// times the unread bytes were moved to the front (a memmove, no allocation)
        pub compactions: u64,
        pub frames: u64,
        pub bytes: u64,
    }

    pub struct FrameBuf {
        buf: Vec<u8>,
        start: usize,
        end: usize,
        initial: usize,
        max_frame: usize,
        stats: Stats,
    }

    impl FrameBuf {
        pub fn new(initial: usize, max_frame: usize) -> FrameBuf {
            let initial = initial.max(64);
            FrameBuf { buf: vec![0; initial], start: 0, end: 0, initial, max_frame, stats: Stats::default() }
        }

        pub fn capacity(&self) -> usize {
            self.buf.len()
        }

        pub fn stats(&self) -> Stats {
            self.stats
        }

        /// bytes read but not yet consumed
        pub fn pending(&self) -> usize {
            self.end - self.start
        }

        /// drop everything (after a failed connection or a bad stream)
        pub fn reset(&mut self) {
            self.start = 0;
            self.end = 0;
            if self.buf.len() > self.initial {
                self.buf = vec![0; self.initial];
                self.stats.growths += 1;
            }
        }

        /// Parse the header at the front: Ok(Some((header_len_with_colon, payload_len))),
        /// Ok(None) if more bytes are needed to tell.
        fn header(&self) -> Result<Option<(usize, usize)>, FrameError> {
            let data = &self.buf[self.start..self.end];
            let mut n: u64 = 0;
            let mut i = 0;
            while i < data.len() {
                let b = data[i];
                if b.is_ascii_digit() {
                    if i >= MAX_HEADER_DIGITS {
                        return Err(FrameError::BadHeader);
                    }
                    n = n * 10 + u64::from(b - b'0');
                    i += 1;
                } else if b == b':' {
                    if i == 0 {
                        return Err(FrameError::BadHeader);
                    }
                    if n > self.max_frame as u64 {
                        return Err(FrameError::TooLarge);
                    }
                    return Ok(Some((i + 1, n as usize)));
                } else {
                    return Err(FrameError::BadHeader);
                }
            }
            Ok(None)
        }

        /// Is a whole frame at the front? Does not consume it.
        pub fn peek(&self) -> Result<Option<Span>, FrameError> {
            match self.header()? {
                Some((h, len)) if self.pending() >= h + len => {
                    Ok(Some(Span { start: self.start, end: self.start + h + len, payload: self.start + h }))
                }
                _ => Ok(None),
            }
        }

        /// the bytes of a frame found by peek
        pub fn bytes(&self, s: Span) -> &[u8] {
            &self.buf[s.start..s.end]
        }

        /// done with the frame (it must be the one at the front)
        pub fn consume(&mut self, s: Span) {
            debug_assert_eq!(s.start, self.start);
            self.start = s.end;
            self.stats.frames += 1;
            self.stats.bytes += (s.end - s.start) as u64;
            if self.start == self.end {
                self.start = 0;
                self.end = 0;
            }
        }

        /// Room to read into. Moves the unread bytes to the front if the tail is
        /// short (no allocation), and grows the buffer only when the frame being
        /// read does not fit in it at all.
        pub fn spare(&mut self) -> &mut [u8] {
            // how much the frame in progress needs in total (header known), else a little more
            let want = match self.header() {
                Ok(Some((h, len))) => h + len,
                _ => self.pending() + 1,
            };
            if self.start == self.end {
                self.start = 0;
                self.end = 0;
            }
            // the frame must fit from `start`; if not, first try to slide it to the front
            if self.start + want > self.buf.len() || self.end == self.buf.len() {
                if self.start > 0 {
                    self.buf.copy_within(self.start..self.end, 0);
                    self.end -= self.start;
                    self.start = 0;
                    self.stats.compactions += 1;
                }
                if want > self.buf.len() {
                    let new_len = want.next_power_of_two().max(self.buf.len() * 2);
                    self.buf.resize(new_len, 0);
                    self.stats.growths += 1;
                } else if self.end == self.buf.len() {
                    // cannot happen (a header is at most 11 bytes), but never hand out an empty slice
                    let new_len = self.buf.len() * 2;
                    self.buf.resize(new_len, 0);
                    self.stats.growths += 1;
                }
            }
            &mut self.buf[self.end..]
        }

        /// n bytes were written into the slice spare() gave
        pub fn filled(&mut self, n: usize) {
            self.end += n;
            debug_assert!(self.end <= self.buf.len());
        }

        /// give a huge buffer back once it is empty
        pub fn trim(&mut self, keep: usize) {
            if self.start == self.end && self.buf.len() > keep.max(self.initial) {
                self.buf = vec![0; self.initial];
                self.start = 0;
                self.end = 0;
                self.stats.growths += 1;
            }
        }
    }
}

pub use framing::{FrameError, Span};
use framing::FrameBuf;

/// What can go wrong. `code()` is what the C ABI returns.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    InvalidArg,
    ConnectFailed,
    Timeout,
    Closed,
    Io,
    TooLarge,
    BadHeader,
    NotConnected,
    Panic,
    RingFull,
}

impl Error {
    pub fn code(self) -> i32 {
        match self {
            Error::InvalidArg => -1,
            Error::ConnectFailed => -2,
            Error::Timeout => -3,
            Error::Closed => -4,
            Error::Io => -5,
            Error::TooLarge => -6,
            Error::BadHeader => -7,
            Error::NotConnected => -8,
            Error::Panic => -9,
            Error::RingFull => -10,
        }
    }

    pub fn text(code: i32) -> &'static str {
        match code {
            0 => "ok\0",
            -1 => "invalid argument\0",
            -2 => "could not connect\0",
            -3 => "timeout\0",
            -4 => "connection closed\0",
            -5 => "i/o error\0",
            -6 => "frame too large\0",
            -7 => "bad frame header\0",
            -8 => "not connected\0",
            -9 => "internal panic\0",
            -10 => "ring full or ring error\0",
            _ => "unknown\0",
        }
    }
}

impl From<FrameError> for Error {
    fn from(e: FrameError) -> Error {
        match e {
            FrameError::BadHeader => Error::BadHeader,
            FrameError::TooLarge => Error::TooLarge,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Config {
    /// one connection attempt may take this long
    pub connect_timeout: Duration,
    /// the pause after a failed attempt, doubled each time up to the maximum
    pub backoff_initial: Duration,
    pub backoff_max: Duration,
    /// the read buffer at the start
    pub initial_buf: usize,
    /// a frame longer than this is an error
    pub max_frame: usize,
}

impl Default for Config {
    fn default() -> Config {
        Config {
            connect_timeout: Duration::from_millis(500),
            backoff_initial: Duration::from_millis(20),
            backoff_max: Duration::from_millis(400),
            initial_buf: 64 * 1024,
            max_frame: 256 * 1024 * 1024,
        }
    }
}

#[derive(Debug, Clone, Copy, Default)]
pub struct ClientStats {
    pub frames: u64,
    pub bytes: u64,
    pub growths: u64,
    pub compactions: u64,
    pub capacity: u64,
    pub connects: u64,
}

pub struct Client {
    addr: String,
    cfg: Config,
    stream: Option<TcpStream>,
    rx: FrameBuf,
    tx: Vec<u8>,
    last: Option<Span>,
    connects: u64,
}

impl Client {
    pub fn new(addr: &str, cfg: Config) -> Client {
        let rx = FrameBuf::new(cfg.initial_buf, cfg.max_frame);
        Client { addr: addr.to_string(), cfg, stream: None, rx, tx: Vec::with_capacity(4096), last: None, connects: 0 }
    }

    pub fn is_connected(&self) -> bool {
        self.stream.is_some()
    }

    /// Connect, retrying with exponential backoff until `total` has passed.
    /// Returns the number of attempts it took. Any earlier connection and
    /// unread bytes are dropped.
    pub async fn connect(&mut self, total: Duration) -> Result<u32, Error> {
        self.close();
        let deadline = Instant::now() + total;
        let mut backoff = self.cfg.backoff_initial;
        let mut attempts = 0u32;
        loop {
            attempts += 1;
            let remaining = deadline.saturating_duration_since(Instant::now());
            let per = self.cfg.connect_timeout.min(remaining).max(Duration::from_millis(1));
            if let Ok(Ok(s)) = tokio::time::timeout(per, TcpStream::connect(self.addr.as_str())).await {
                // small request/response messages: do not wait for Nagle
                let _ = s.set_nodelay(true);
                self.stream = Some(s);
                self.connects += 1;
                return Ok(attempts);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining <= backoff {
                return Err(Error::ConnectFailed);
            }
            tokio::time::sleep(backoff).await;
            backoff = (backoff * 2).min(self.cfg.backoff_max);
        }
    }

    /// Drop the connection and the unread bytes.
    pub fn close(&mut self) {
        self.stream = None;
        self.last = None;
        self.rx.reset();
    }

    /// The next whole frame. Waits at most `timeout`; if it runs out the bytes
    /// read so far are kept, and the next call goes on where this one stopped.
    pub async fn next_frame(&mut self, timeout: Duration) -> Result<Span, Error> {
        if let Some(s) = self.last.take() {
            self.rx.consume(s);
            self.rx.trim(8 * 1024 * 1024);
        }
        let deadline = Instant::now() + timeout;
        loop {
            match self.rx.peek() {
                Ok(Some(s)) => {
                    self.last = Some(s);
                    return Ok(s);
                }
                Ok(None) => {}
                Err(e) => {
                    self.close();
                    return Err(e.into());
                }
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return Err(Error::Timeout);
            }
            let stream = match self.stream.as_mut() {
                Some(s) => s,
                None => return Err(Error::NotConnected),
            };
            let spare = self.rx.spare();
            match tokio::time::timeout(remaining, stream.read(spare)).await {
                Err(_) => return Err(Error::Timeout),
                Ok(Ok(0)) => {
                    self.stream = None;
                    return Err(Error::Closed);
                }
                Ok(Ok(n)) => self.rx.filled(n),
                Ok(Err(_)) => {
                    self.stream = None;
                    return Err(Error::Io);
                }
            }
        }
    }

    /// the bytes of a frame next_frame returned (valid until the next call)
    pub fn frame(&self, s: Span) -> &[u8] {
        self.rx.bytes(s)
    }

    /// Send one message: `<len>:` and the payload, in one write.
    pub async fn send(&mut self, payload: &[u8], timeout: Duration) -> Result<(), Error> {
        let stream = match self.stream.as_mut() {
            Some(s) => s,
            None => return Err(Error::NotConnected),
        };
        self.tx.clear();
        // writing to a Vec cannot fail
        let _ = write!(self.tx, "{}:", payload.len());
        self.tx.extend_from_slice(payload);
        match tokio::time::timeout(timeout, stream.write_all(&self.tx)).await {
            Ok(Ok(())) => Ok(()),
            Ok(Err(_)) => {
                self.stream = None;
                Err(Error::Io)
            }
            Err(_) => {
                // a half written message: the stream is no good any more
                self.stream = None;
                Err(Error::Timeout)
            }
        }
    }

    pub fn stats(&self) -> ClientStats {
        let s = self.rx.stats();
        ClientStats {
            frames: s.frames,
            bytes: s.bytes,
            growths: s.growths,
            compactions: s.compactions,
            capacity: self.rx.capacity() as u64,
            connects: self.connects,
        }
    }
}

/// A `Client` with a runtime of its own, for blocking callers.
pub struct Gateway {
    rt: tokio::runtime::Runtime,
    client: Client,
}

impl Gateway {
    pub fn new(addr: &str, cfg: Config) -> std::io::Result<Gateway> {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
        Ok(Gateway { rt, client: Client::new(addr, cfg) })
    }

    pub fn connect(&mut self, total: Duration) -> Result<u32, Error> {
        self.rt.block_on(self.client.connect(total))
    }

    pub fn next_frame(&mut self, timeout: Duration) -> Result<Span, Error> {
        self.rt.block_on(self.client.next_frame(timeout))
    }

    pub fn frame(&self, s: Span) -> &[u8] {
        self.client.frame(s)
    }

    pub fn send(&mut self, payload: &[u8], timeout: Duration) -> Result<(), Error> {
        self.rt.block_on(self.client.send(payload, timeout))
    }

    pub fn close(&mut self) {
        self.client.close();
    }

    pub fn stats(&self) -> ClientStats {
        self.client.stats()
    }
}

/// The C ABI. The functions that take pointers are `unsafe`: the caller (C, Nim)
/// promises they are valid. Return values: 0 or a count on success, a negative `Error::code()`
/// on failure. A handle is used by one thread at a time (calls are serialised
/// with a lock, but the pointer next_frame returns is only good until the next
/// call on that handle).
#[allow(unsafe_code, clippy::missing_safety_doc)]
pub mod ffi {
    use super::*;
    use std::ffi::{c_char, CStr};
    use std::panic::{catch_unwind, AssertUnwindSafe};
    use std::sync::Mutex;

    pub struct Handle {
        inner: Mutex<Gateway>,
    }

    fn guard<F: FnOnce() -> i32>(f: F) -> i32 {
        catch_unwind(AssertUnwindSafe(f)).unwrap_or(Error::Panic.code())
    }

    fn with<F: FnOnce(&mut Gateway) -> i32>(h: *mut Handle, f: F) -> i32 {
        if h.is_null() {
            return Error::InvalidArg.code();
        }
        guard(|| {
            // SAFETY: h came from gw_open and has not been passed to gw_free
            let handle = unsafe { &*h };
            let mut g = match handle.inner.lock() {
                Ok(g) => g,
                Err(p) => p.into_inner(),
            };
            f(&mut g)
        })
    }

    fn ms(v: u32) -> Duration {
        Duration::from_millis(u64::from(v))
    }

    /// Make a handle for "host:port". Nothing is connected yet. NULL on a bad argument.
    /// max_frame 0 means the default.
    #[no_mangle]
    pub unsafe extern "C" fn gw_open(addr: *const c_char, connect_timeout_ms: u32, max_frame: u64) -> *mut Handle {
        if addr.is_null() {
            return std::ptr::null_mut();
        }
        let r = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: the caller passes a NUL-terminated string
            let a = unsafe { CStr::from_ptr(addr) }.to_str().ok()?.to_string();
            let mut cfg = Config::default();
            if connect_timeout_ms > 0 {
                cfg.connect_timeout = ms(connect_timeout_ms);
            }
            if max_frame > 0 {
                cfg.max_frame = max_frame as usize;
            }
            let g = Gateway::new(&a, cfg).ok()?;
            Some(Box::into_raw(Box::new(Handle { inner: Mutex::new(g) })))
        }));
        match r {
            Ok(Some(p)) => p,
            _ => std::ptr::null_mut(),
        }
    }

    /// Connect, retrying with backoff for up to total_ms. Returns the number of attempts.
    #[no_mangle]
    pub extern "C" fn gw_connect(h: *mut Handle, total_ms: u32) -> i32 {
        with(h, |g| match g.connect(ms(total_ms)) {
            Ok(n) => n as i32,
            Err(e) => e.code(),
        })
    }

    /// Wait up to timeout_ms for the next whole frame. On 0, *out_ptr and *out_len
    /// are the frame (prefix included) and *out_payload the offset of the payload
    /// in it. Valid until the next call on this handle.
    #[no_mangle]
    pub unsafe extern "C" fn gw_next_frame(
        h: *mut Handle,
        timeout_ms: u32,
        out_ptr: *mut *const u8,
        out_len: *mut usize,
        out_payload: *mut usize,
    ) -> i32 {
        if out_ptr.is_null() || out_len.is_null() || out_payload.is_null() {
            return Error::InvalidArg.code();
        }
        with(h, |g| match g.next_frame(ms(timeout_ms)) {
            Ok(span) => {
                let b = g.frame(span);
                // SAFETY: the three pointers were checked, and the caller owns what they point to
                unsafe {
                    *out_ptr = b.as_ptr();
                    *out_len = b.len();
                    *out_payload = span.payload - span.start;
                }
                0
            }
            Err(e) => e.code(),
        })
    }

    /// Send one message (the gateway adds the `<len>:` prefix).
    #[no_mangle]
    pub unsafe extern "C" fn gw_send(h: *mut Handle, ptr: *const u8, len: usize, timeout_ms: u32) -> i32 {
        if ptr.is_null() && len > 0 {
            return Error::InvalidArg.code();
        }
        with(h, |g| {
            let data: &[u8] = if len == 0 {
                &[]
            } else {
                // SAFETY: the caller passes len readable bytes
                unsafe { std::slice::from_raw_parts(ptr, len) }
            };
            match g.send(data, ms(timeout_ms)) {
                Ok(()) => 0,
                Err(e) => e.code(),
            }
        })
    }

    /// Drop the connection (the handle stays; gw_connect opens a new one).
    #[no_mangle]
    pub extern "C" fn gw_close(h: *mut Handle) -> i32 {
        with(h, |g| {
            g.close();
            0
        })
    }

    /// Fill out[0..6] with: frames, bytes, buffer growths, compactions, capacity, connects.
    #[no_mangle]
    pub unsafe extern "C" fn gw_stats(h: *mut Handle, out: *mut u64) -> i32 {
        if out.is_null() {
            return Error::InvalidArg.code();
        }
        with(h, |g| {
            let s = g.stats();
            let v = [s.frames, s.bytes, s.growths, s.compactions, s.capacity, s.connects];
            // SAFETY: the caller passes room for six u64
            unsafe { std::ptr::copy_nonoverlapping(v.as_ptr(), out, 6) };
            0
        })
    }

    /// Free the handle (and close the connection).
    #[no_mangle]
    pub unsafe extern "C" fn gw_free(h: *mut Handle) {
        if !h.is_null() {
            let _ = catch_unwind(AssertUnwindSafe(|| {
                // SAFETY: h came from gw_open; the caller does not use it again
                drop(unsafe { Box::from_raw(h) });
            }));
        }
    }

    /// A ring producer for the C side.
    pub struct RingHandle {
        inner: Mutex<ring::Producer>,
    }

    fn with_ring<F: FnOnce(&mut ring::Producer) -> i32>(r: *mut RingHandle, f: F) -> i32 {
        if r.is_null() {
            return Error::InvalidArg.code();
        }
        guard(|| {
            // SAFETY: r came from gw_ring_create and has not been passed to gw_ring_free
            let handle = unsafe { &*r };
            let mut g = match handle.inner.lock() {
                Ok(g) => g,
                Err(p) => p.into_inner(),
            };
            f(&mut g)
        })
    }

    fn ring_code(e: ring::RingError) -> i32 {
        match e {
            ring::RingError::TooLarge => Error::TooLarge.code(),
            ring::RingError::Timeout | ring::RingError::Full => Error::RingFull.code(),
        }
    }

    /// Create the ring file (path on a tmpfs such as /dev/shm/NAME, capacity a power of two
    /// of at least 4096). NULL on an error.
    #[no_mangle]
    pub unsafe extern "C" fn gw_ring_create(path: *const c_char, capacity: u64) -> *mut RingHandle {
        if path.is_null() {
            return std::ptr::null_mut();
        }
        let r = catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: the caller passes a NUL-terminated string
            let p = unsafe { CStr::from_ptr(path) }.to_str().ok()?.to_string();
            let prod = ring::Producer::create(&p, capacity as usize).ok()?;
            Some(Box::into_raw(Box::new(RingHandle { inner: Mutex::new(prod) })))
        }));
        match r {
            Ok(Some(p)) => p,
            _ => std::ptr::null_mut(),
        }
    }

    /// Write one frame into the ring (one copy), waiting up to timeout_ms for room.
    #[no_mangle]
    pub unsafe extern "C" fn gw_ring_push(r: *mut RingHandle, ptr: *const u8, len: usize, timeout_ms: u32) -> i32 {
        if ptr.is_null() && len > 0 {
            return Error::InvalidArg.code();
        }
        with_ring(r, |p| {
            let data: &[u8] = if len == 0 {
                &[]
            } else {
                // SAFETY: the caller passes len readable bytes
                unsafe { std::slice::from_raw_parts(ptr, len) }
            };
            match p.push(data, ms(timeout_ms)) {
                Ok(()) => 0,
                Err(e) => ring_code(e),
            }
        })
    }

    /// Take the next whole frame from the socket and write it into the ring, `<len>:` prefix
    /// included: the frame is copied once, from the gateway's read buffer into the ring.
    /// Returns 0, or an error code (-3 when no frame came in time).
    #[no_mangle]
    pub unsafe extern "C" fn gw_next_frame_to_ring(h: *mut Handle, r: *mut RingHandle, timeout_ms: u32, ring_wait_ms: u32) -> i32 {
        if h.is_null() || r.is_null() {
            return Error::InvalidArg.code();
        }
        with(h, |g| match g.next_frame(ms(timeout_ms)) {
            Ok(span) => {
                let b = g.frame(span);
                with_ring(r, |p| match p.push(b, ms(ring_wait_ms)) {
                    Ok(()) => 0,
                    Err(e) => ring_code(e),
                })
            }
            Err(e) => e.code(),
        })
    }

    /// The producer is done: the consumer sees `closed` once it has read everything.
    #[no_mangle]
    pub extern "C" fn gw_ring_close(r: *mut RingHandle) -> i32 {
        with_ring(r, |p| {
            p.close();
            0
        })
    }

    /// Fill out[0..5] with: frames, payload bytes, bytes copied, waits for room, pad frames.
    #[no_mangle]
    pub unsafe extern "C" fn gw_ring_stats(r: *mut RingHandle, out: *mut u64) -> i32 {
        if out.is_null() {
            return Error::InvalidArg.code();
        }
        with_ring(r, |p| {
            let s = p.stats;
            let v = [s.frames, s.payload_bytes, s.bytes_copied, s.full_waits, s.pads];
            // SAFETY: the caller passes room for five u64
            unsafe { std::ptr::copy_nonoverlapping(v.as_ptr(), out, 5) };
            0
        })
    }

    #[no_mangle]
    pub unsafe extern "C" fn gw_ring_free(r: *mut RingHandle) {
        if !r.is_null() {
            let _ = catch_unwind(AssertUnwindSafe(|| {
                // SAFETY: r came from gw_ring_create; the caller does not use it again
                drop(unsafe { Box::from_raw(r) });
            }));
        }
    }

    /// A static NUL-terminated text for a return code.
    #[no_mangle]
    pub extern "C" fn gw_strerror(code: i32) -> *const c_char {
        Error::text(code).as_ptr() as *const c_char
    }
}

#[cfg(test)]
mod tests {
    use super::framing::*;

    fn feed(fb: &mut FrameBuf, data: &[u8]) {
        let mut off = 0;
        while off < data.len() {
            let sp = fb.spare();
            let n = sp.len().min(data.len() - off);
            sp[..n].copy_from_slice(&data[off..off + n]);
            fb.filled(n);
            off += n;
        }
    }

    #[test]
    fn one_frame() {
        let mut fb = FrameBuf::new(64, 1 << 20);
        feed(&mut fb, b"5:hello");
        let s = fb.peek().unwrap().unwrap();
        assert_eq!(fb.bytes(s), b"5:hello");
        assert_eq!(s.payload - s.start, 2);
        fb.consume(s);
        assert_eq!(fb.peek(), Ok(None));
    }

    #[test]
    fn every_split_point() {
        let msg = b"11:[1,2,3,4,5]3:abc0:";
        for cut in 0..=msg.len() {
            let mut fb = FrameBuf::new(64, 1 << 20);
            feed(&mut fb, &msg[..cut]);
            let mut got: Vec<Vec<u8>> = vec![];
            while let Some(s) = fb.peek().unwrap() {
                got.push(fb.bytes(s).to_vec());
                fb.consume(s);
            }
            feed(&mut fb, &msg[cut..]);
            while let Some(s) = fb.peek().unwrap() {
                got.push(fb.bytes(s).to_vec());
                fb.consume(s);
            }
            assert_eq!(got, vec![b"11:[1,2,3,4,5]".to_vec(), b"3:abc".to_vec(), b"0:".to_vec()], "cut {cut}");
        }
    }

    #[test]
    fn bad_headers() {
        for bad in [&b":x"[..], b"a:b", b"1x:", b"12345678901:", b"-1:a"] {
            let mut fb = FrameBuf::new(64, 1 << 30);
            feed(&mut fb, bad);
            assert_eq!(fb.peek(), Err(FrameError::BadHeader), "{:?}", bad);
        }
    }

    #[test]
    fn too_large() {
        let mut fb = FrameBuf::new(64, 100);
        feed(&mut fb, b"101:");
        assert_eq!(fb.peek(), Err(FrameError::TooLarge));
    }

    #[test]
    fn grows_only_for_a_big_frame() {
        let mut fb = FrameBuf::new(64, 1 << 20);
        let payload = vec![b'x'; 1000];
        let mut msg = b"1000:".to_vec();
        msg.extend_from_slice(&payload);
        feed(&mut fb, &msg);
        assert_eq!(fb.stats().growths, 1);
        let s = fb.peek().unwrap().unwrap();
        assert_eq!(s.end - s.start, 1005);
        fb.consume(s);
        // small frames afterwards: no more growth
        for _ in 0..1000 {
            feed(&mut fb, b"2:ab");
            let s = fb.peek().unwrap().unwrap();
            fb.consume(s);
        }
        assert_eq!(fb.stats().growths, 1);
    }
}
