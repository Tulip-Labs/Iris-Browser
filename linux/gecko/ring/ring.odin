// The shared-memory ring: one producer, one consumer, no locks, no syscalls on
// the fast path. THIS COMMENT IS THE LAYOUT; the Rust (core/src/ring.rs), Nim
// (linux/gecko/ring.nim) and Mojo (linux/gecko/ring.mojo) sides follow it.
//
//   The memory is a memfd (memfd_create) of 256 + capacity bytes, mapped by
//   both sides. Another process maps it through /proc/PID/fd/N or an inherited
//   descriptor. Little endian, all fields naturally aligned.
//
//     offset    size  field
//     0         8     magic: the bytes "IRISRING"
//     8         4     version: 1
//     12        4     capacity: bytes of the data area, a power of two
//     16        4     ready: set to 1 by a reader that attached (only the tests use it)
//     64        8     head: bytes ever written (own cache line: the producer stores it)
//     128       8     tail: bytes ever read    (own cache line: the consumer stores it)
//     256       cap   data area
//
//   head and tail only grow; a position p is at data[p & (capacity - 1)].
//   Used bytes = head - tail; the ring is empty when they are equal.
//
//   A frame starts at an 8-byte aligned position:
//     u32 length   payload bytes (0 .. capacity/2), or PAD (0xFFFFFFFF)
//     u32 seq      the frame's number, from 1, wrapping at 2^32 (PAD frames do not count)
//     payload      `length` bytes, then padding to the next multiple of 8
//   A frame never wraps around the end of the data area. When the next frame
//   does not fit before the end, the producer writes a PAD frame (its length
//   field only) that tells the consumer to continue at the start of the data
//   area; the consumer adds the rest of the area to tail.
//
//   Producer: check free space (capacity - (head - tail) >= frame size, with
//   tail loaded with ACQUIRE); write the frame; store head with RELEASE.
//   Consumer: load head with ACQUIRE; read the frame; store tail with RELEASE.
//   Nothing else is shared, so a frame is whole as soon as head covers it: a
//   reader can never see half of one (the tests check every byte of every frame).
//
//   Waking a sleeping consumer is not the ring's business: poll it from a timer
//   (Iris does, with the GLib loop), or write an eventfd next to the push.
package ring

import "base:intrinsics"
import "core:sys/linux"

MAGIC :: u64(0x474e4952_53495249) // "IRISRING" read as little endian
VERSION :: 1
HEADER :: 256
HEAD_AT :: 64
TAIL_AT :: 128
PAD :: u32(0xFFFFFFFF)

Ring :: struct {
	base: [^]u8,
	cap:  u64,
	mask: u64,
	fd:   linux.Fd,
	seq:  u32,
	// frames that were refused because the ring was full
	full: u64,
}

// creates a ring of `capacity` bytes (a power of two) in a new memfd
create :: proc(capacity: u32) -> (r: Ring, ok: bool) {
	if capacity < 64 || capacity & (capacity - 1) != 0 do return
	fd, err := linux.memfd_create("iris-ring", {})
	if err != nil do return
	total := HEADER + int(capacity)
	if linux.ftruncate(fd, i64(total)) != nil {
		linux.close(fd)
		return
	}
	mem, merr := linux.mmap(0, uint(total), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if merr != nil {
		linux.close(fd)
		return
	}
	base := cast([^]u8)mem
	(cast(^u64)&base[0])^ = MAGIC
	(cast(^u32)&base[8])^ = VERSION
	(cast(^u32)&base[12])^ = capacity
	return Ring{base = base, cap = u64(capacity), mask = u64(capacity) - 1, fd = fd, seq = 0}, true
}

// maps a ring that exists (a descriptor, or /proc/PID/fd/N opened by the caller)
attach :: proc(fd: linux.Fd) -> (r: Ring, ok: bool) {
	st: linux.Stat
	if linux.fstat(fd, &st) != nil do return
	total := int(st.size)
	if total <= HEADER do return
	mem, merr := linux.mmap(0, uint(total), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if merr != nil do return
	base := cast([^]u8)mem
	if (cast(^u64)&base[0])^ != MAGIC || (cast(^u32)&base[8])^ != VERSION do return
	capacity := (cast(^u32)&base[12])^
	if int(capacity) + HEADER != total || capacity & (capacity - 1) != 0 do return
	return Ring{base = base, cap = u64(capacity), mask = u64(capacity) - 1, fd = fd}, true
}

close :: proc(r: ^Ring) {
	if r.base != nil do linux.munmap(r.base, uint(HEADER + int(r.cap)))
	r.base = nil
}

@(private) head_p :: #force_inline proc(r: ^Ring) -> ^u64 { return cast(^u64)&r.base[HEAD_AT] }
@(private) tail_p :: #force_inline proc(r: ^Ring) -> ^u64 { return cast(^u64)&r.base[TAIL_AT] }
@(private) round8 :: #force_inline proc(n: u64) -> u64 { return (n + 7) &~ 7 }

// appends a frame; false when it does not fit now (the consumer is behind)
push :: proc(r: ^Ring, payload: []u8) -> bool {
	n := u64(len(payload))
	if n > r.cap / 2 do return false
	size := 8 + round8(n)
	head := head_p(r)^ // the producer's own: plain load
	tail := intrinsics.atomic_load_explicit(tail_p(r), .Acquire)
	at := head & r.mask
	room := r.cap - at
	need := size
	pad := u64(0)
	if size > room {
		pad = room // a PAD frame, then the frame at the start
		need = size + pad
	}
	if r.cap - (head - tail) < need {
		r.full += 1
		return false
	}
	if pad > 0 {
		(cast(^u32)&r.base[HEADER + at])^ = PAD
		head += pad
		at = 0
	}
	p := cast([^]u8)&r.base[HEADER + at]
	r.seq += 1
	if r.seq == 0 do r.seq = 1
	(cast(^u32)&p[0])^ = u32(n)
	(cast(^u32)&p[4])^ = r.seq
	if n > 0 do intrinsics.mem_copy_non_overlapping(&p[8], raw_data(payload), int(n))
	intrinsics.atomic_store_explicit(head_p(r), head + size, .Release)
	return true
}

// takes the next frame into buf: (length, seq, true); length 0 and ok when the
// frame is empty; ok false when the ring is empty (or buf is too small: then
// too_small is set and the frame stays)
pop :: proc(r: ^Ring, buf: []u8) -> (n: int, seq: u32, ok: bool, too_small: bool) {
	for {
		tail := tail_p(r)^
		head := intrinsics.atomic_load_explicit(head_p(r), .Acquire)
		if tail == head do return 0, 0, false, false
		at := tail & r.mask
		p := cast([^]u8)&r.base[HEADER + at]
		length := (cast(^u32)&p[0])^
		if length == PAD {
			intrinsics.atomic_store_explicit(tail_p(r), tail + (r.cap - at), .Release)
			continue
		}
		if int(length) > len(buf) do return 0, 0, false, true
		seq = (cast(^u32)&p[4])^
		if length > 0 do intrinsics.mem_copy_non_overlapping(raw_data(buf), &p[8], int(length))
		intrinsics.atomic_store_explicit(tail_p(r), tail + 8 + round8(u64(length)), .Release)
		return int(length), seq, true, false
	}
}

// bytes waiting
used :: proc(r: ^Ring) -> u64 {
	return intrinsics.atomic_load_explicit(head_p(r), .Acquire) - intrinsics.atomic_load_explicit(tail_p(r), .Acquire)
}
