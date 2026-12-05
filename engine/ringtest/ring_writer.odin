// ring_writer.odin: an Odin producer of the frame ring (layout: engine/RING.md).
//
//   ring_writer PATH FRAMES [CAPACITY]
//
// Creates the ring file, writes FRAMES Marionette-shaped frames of different sizes
// (`<len>:[1,SEQ,null,{"t":0,"v":"aaa..."}]`, SEQ counting up from 1_000_000_000) and closes
// the ring. The readers (Rust, Mojo, Nim) check the order, the lengths and the filler: a torn
// frame shows as a bad count. A small capacity makes the ring wrap and fill many times.
package ring_writer

import "base:intrinsics"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sync"

foreign import libc "system:c"

@(default_calling_convention = "c")
foreign libc {
	open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	close :: proc(fd: c.int) -> c.int ---
	ftruncate :: proc(fd: c.int, length: c.long) -> c.int ---
	mmap :: proc(addr: rawptr, length: c.size_t, prot: c.int, flags: c.int, fd: c.int, offset: c.long) -> rawptr ---
	sched_yield :: proc() -> c.int ---
	usleep :: proc(us: c.uint) -> c.int ---
}

O_RDWR :: 2
O_CREAT :: 0o100
O_TRUNC :: 0o1000
O_CLOEXEC :: 0o2000000
PROT_RW :: 3
MAP_SHARED :: 1

HEADER :: 4096
OFF_HEAD :: 64
OFF_TAIL :: 128
OFF_CLOSED :: 192
MAGIC :: u64(0x474E495253495249) // "IRISRING"
SEQ_BASE :: 1_000_000_000
T_BASE :: 1_000_000_000_000_000_000

align8 :: proc(n: int) -> int {
	return (n + 7) &~ 7
}

main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("usage: ring_writer PATH FRAMES [CAPACITY]")
		os.exit(2)
	}
	path := strings_clone_cstring(os.args[1])
	frames, _ := strconv.parse_int(os.args[2])
	capacity := 1 << 20
	if len(os.args) > 3 {
		capacity, _ = strconv.parse_int(os.args[3])
	}
	if capacity < 4096 || capacity & (capacity - 1) != 0 {
		fmt.eprintln("capacity must be a power of two, at least 4096")
		os.exit(2)
	}

	fd := open(path, O_CREAT | O_RDWR | O_TRUNC | O_CLOEXEC, 0o600)
	if fd < 0 {
		fmt.eprintln("open failed")
		os.exit(1)
	}
	size := HEADER + capacity
	if ftruncate(fd, c.long(size)) != 0 {
		fmt.eprintln("ftruncate failed")
		os.exit(1)
	}
	base := cast([^]u8)mmap(nil, c.size_t(size), PROT_RW, MAP_SHARED, fd, 0)
	if uintptr(base) == ~uintptr(0) {
		fmt.eprintln("mmap failed")
		os.exit(1)
	}
	(cast(^u32)(base[8:]))^ = 1
	(cast(^u32)(base[12:]))^ = HEADER
	(cast(^u64)(base[16:]))^ = u64(capacity)
	sync.atomic_store_explicit(cast(^u64)base, MAGIC, .Release)

	head_p := cast(^u64)(base[OFF_HEAD:])
	tail_p := cast(^u64)(base[OFF_TAIL:])
	closed_p := cast(^u32)(base[OFF_CLOSED:])
	data := base[HEADER:]
	mask := u64(capacity - 1)

	head: u64 = 0
	tail_cache: u64 = 0
	cap := u64(capacity)
	pbuf: [8]u8
	body: [4096]u8
	waits := 0

	for seq in 0 ..< frames {
		// the payload: [1,SEQ,null,{"t":T,"v":"aaa..."}]
		n := 60 + int((u64(seq) * 2654435761) % 1400)
		hl := write_head(body[:], seq)
		for hl + 3 < n {
			body[hl] = 'a'
			hl += 1
		}
		body[hl] = '"'
		body[hl + 1] = '}'
		body[hl + 2] = ']'
		hl += 3
		plen := len(fmt.bprintf(pbuf[:], "%d:", hl))
		flen := plen + hl // the frame: prefix and payload

		total := u64(8 + align8(flen))
		off := head & mask
		rem := cap - off
		need := total if total <= rem else rem + total
		spins := 0
		for cap - (head - tail_cache) < need {
			tail_cache = sync.atomic_load_explicit(tail_p, .Acquire)
			if cap - (head - tail_cache) >= need {
				break
			}
			if spins == 0 {
				waits += 1
			}
			spins += 1
			if spins < 200 {
				intrinsics.cpu_relax()
			} else if spins < 2000 {
				sched_yield()
			} else {
				usleep(50)
			}
		}
		pos := head
		if total > rem {
			p := data[off:]
			(cast(^u32)p)^ = u32(rem - 8)
			(cast(^u32)(p[4:]))^ = 1 // pad
			pos += rem
		}
		p := data[pos & mask:]
		(cast(^u32)p)^ = u32(flen)
		(cast(^u32)(p[4:]))^ = 0
		intrinsics.mem_copy_non_overlapping(&p[8], &pbuf[0], plen)
		intrinsics.mem_copy_non_overlapping(&p[8 + plen], &body[0], hl)
		pos += total
		head = pos
		sync.atomic_store_explicit(head_p, head, .Release)
	}
	sync.atomic_store_explicit(closed_p, 1, .Release)
	fmt.printfln(`{{"writer":"odin","frames":%d,"full_waits":%d}}`, frames, waits)
}

// `[1,SEQ,null,{"t":T,"v":"` into b; returns its length
write_head :: proc(b: []u8, seq: int) -> int {
	s := "[1,"
	n := 0
	for ch in transmute([]u8)s {
		b[n] = ch
		n += 1
	}
	n += put_digits(b[n:], u64(SEQ_BASE + seq), 10)
	t := ",null,{\"t\":"
	for ch in transmute([]u8)t {
		b[n] = ch
		n += 1
	}
	n += put_digits(b[n:], u64(T_BASE), 19)
	v := ",\"v\":\""
	for ch in transmute([]u8)v {
		b[n] = ch
		n += 1
	}
	return n
}

put_digits :: proc(b: []u8, v: u64, width: int) -> int {
	x := v
	for i := width - 1; i >= 0; i -= 1 {
		b[i] = u8('0' + x % 10)
		x /= 10
	}
	return width
}

strings_clone_cstring :: proc(s: string) -> cstring {
	buf := make([]u8, len(s) + 1)
	copy(buf, s)
	buf[len(s)] = 0
	return cstring(raw_data(buf))
}
