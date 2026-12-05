package cft

// A streaming inflate (RFC 1951), for the zip of the engine: the compressed
// bytes are read as they are needed and the output goes to a sink in chunks
// of up to OUT_CAP bytes, so a 300 MB file never sits in memory (a window of
// 32 KB and one output buffer are all it keeps). Written for this one job:
// Odin's core:compress/zlib only inflates into a memory buffer.

Inflate_Error :: enum u8 {
	None,
	Truncated,    // the compressed data ended inside a block
	Bad_Block,    // a block type, a stored length or a code table that cannot be
	Bad_Code,     // a bit pattern that is no code of its table
	Bad_Distance, // a copy from before the start of the output
	Sink_Failed,  // the sink said stop (a full disk, a closed file)
}

/// where the compressed bytes come from: fill puts up to len(buf) bytes in buf and
/// returns how many (0 at the end)
Source :: struct {
	fill: proc(user: rawptr, buf: []u8) -> int,
	user: rawptr,
}

/// where the output goes; false stops the inflate
Sink :: proc(user: rawptr, data: []u8) -> bool

FAST_BITS :: 10
FAST_MASK :: (1 << FAST_BITS) - 1
WINDOW :: 32768
OUT_CAP :: 256 * 1024
IN_CAP :: 64 * 1024

@(private) Huffman :: struct {
	count:  [16]u16,
	symbol: [288]u16,
	fast:   [1 << FAST_BITS]u16, // len << 12 | symbol, 0 for a code longer than FAST_BITS
}

Inflater :: struct {
	src:      Source,
	sink:     Sink,
	sink_ud:  rawptr,
	in_buf:   []u8,
	ii, in_n: int,
	eof:      bool,
	acc:      u64,
	nbits:    uint,
	padded:   int, // zero bytes added after the end of the input
	out:      []u8,
	pos:      int, // next output byte in out
	flushed:  int, // out[:flushed] went to the sink already
	total:    u64,
	crc:      u32,
	lit, dst: Huffman,
}

inflater_make :: proc(allocator := context.allocator) -> ^Inflater {
	z := new(Inflater, allocator)
	z.in_buf = make([]u8, IN_CAP, allocator)
	z.out = make([]u8, OUT_CAP, allocator)
	return z
}

inflater_destroy :: proc(z: ^Inflater, allocator := context.allocator) {
	delete(z.in_buf, allocator)
	delete(z.out, allocator)
	free(z, allocator)
}

LEN_BASE := [29]u16{3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258}
LEN_EXTRA := [29]u8{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0}
DIST_BASE := [30]u16{1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577}
DIST_EXTRA := [30]u8{0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13}
CL_ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}

@(private) huff_build :: proc(h: ^Huffman, lengths: []u8) -> bool {
	h.count = {}
	h.fast = {}
	for l in lengths do h.count[l] += 1
	if int(h.count[0]) == len(lengths) do return true // no codes at all: fine until one is needed
	left := 1
	for l in 1 ..= 15 {
		left <<= 1
		left -= int(h.count[l])
		if left < 0 do return false // over-subscribed
	}
	offs: [16]u16
	for l in 1 ..< 15 do offs[l + 1] = offs[l] + h.count[l]
	for sym in 0 ..< len(lengths) {
		l := lengths[sym]
		if l != 0 {
			h.symbol[offs[l]] = u16(sym)
			offs[l] += 1
		}
	}
	// the fast table: symbols in code order are the symbol array in order
	code := 0
	idx := 0
	for l in 1 ..= FAST_BITS {
		code <<= 1
		for _ in 0 ..< int(h.count[l]) {
			rev := 0
			for b in 0 ..< l do rev |= ((code >> uint(b)) & 1) << uint(l - 1 - b)
			e := u16(l << 12) | h.symbol[idx]
			for fill := rev; fill < (1 << FAST_BITS); fill += (1 << uint(l)) do h.fast[fill] = e
			code += 1
			idx += 1
		}
	}
	return true
}

@(private) fill_in :: proc(z: ^Inflater) {
	z.ii = 0
	z.in_n = 0
	if z.eof do return
	n := z.src.fill(z.src.user, z.in_buf)
	if n <= 0 {
		z.eof = true
		return
	}
	z.in_n = n
}

/// at least 56 bits in the accumulator, unless the input ended (zeros follow, counted in padded)
@(private) refill :: #force_inline proc(z: ^Inflater) {
	for z.nbits <= 56 {
		if z.ii >= z.in_n {
			fill_in(z)
			if z.in_n == 0 {
				z.padded += 1
				z.nbits += 8
				continue
			}
		}
		z.acc |= u64(z.in_buf[z.ii]) << z.nbits
		z.ii += 1
		z.nbits += 8
	}
}

@(private) take :: #force_inline proc(z: ^Inflater, n: uint) -> int {
	v := int(z.acc & ((1 << n) - 1))
	z.acc >>= n
	z.nbits -= n
	return v
}

@(private) decode :: #force_inline proc(z: ^Inflater, h: ^Huffman) -> int {
	e := h.fast[z.acc & FAST_MASK]
	if e != 0 {
		l := uint(e >> 12)
		z.acc >>= l
		z.nbits -= l
		return int(e & 0xFFF)
	}
	code, first, index := 0, 0, 0
	acc := z.acc
	for l in 1 ..= 15 {
		code |= int(acc & 1)
		acc >>= 1
		count := int(h.count[l])
		if code - count < first {
			z.acc >>= uint(l)
			z.nbits -= uint(l)
			return int(h.symbol[index + (code - first)])
		}
		index += count
		first += count
		first <<= 1
		code <<= 1
	}
	return -1
}

@(private) flush :: proc(z: ^Inflater) -> bool {
	if z.pos > z.flushed {
		chunk := z.out[z.flushed:z.pos]
		z.crc = crc32_update(z.crc, chunk)
		z.total += u64(len(chunk))
		z.flushed = z.pos
		if !z.sink(z.sink_ud, chunk) do return false
	}
	return true
}

/// room for n more output bytes: the output so far goes to the sink and the last window is kept
@(private) room :: #force_inline proc(z: ^Inflater, n: int) -> bool {
	if z.pos + n <= OUT_CAP do return true
	if !flush(z) do return false
	copy(z.out[:WINDOW], z.out[z.pos - WINDOW:z.pos])
	z.pos = WINDOW
	z.flushed = WINDOW
	return true
}

@(private) codes :: proc(z: ^Inflater) -> Inflate_Error {
	for {
		if !room(z, 258) do return .Sink_Failed
		refill(z)
		if z.padded > 16 do return .Truncated
		sym := decode(z, &z.lit)
		if sym < 0 do return .Bad_Code
		if sym < 256 {
			z.out[z.pos] = u8(sym)
			z.pos += 1
			continue
		}
		if sym == 256 do return .None
		sym -= 257
		if sym >= 29 do return .Bad_Code
		length := int(LEN_BASE[sym]) + take(z, uint(LEN_EXTRA[sym]))
		ds := decode(z, &z.dst)
		if ds < 0 || ds >= 30 do return .Bad_Code
		dist := int(DIST_BASE[ds]) + take(z, uint(DIST_EXTRA[ds]))
		if dist > z.pos do return .Bad_Distance
		src := z.pos - dist
		if dist >= length {
			copy(z.out[z.pos:z.pos + length], z.out[src:src + length])
		} else if dist == 1 {
			b := z.out[src]
			for i in 0 ..< length do z.out[z.pos + i] = b
		} else {
			for i in 0 ..< length do z.out[z.pos + i] = z.out[src + i]
		}
		z.pos += length
	}
}

@(private) stored :: proc(z: ^Inflater) -> Inflate_Error {
	drop := z.nbits & 7
	z.acc >>= drop
	z.nbits -= drop
	refill(z)
	if z.padded > 0 && z.nbits < 32 + uint(z.padded) * 8 do return .Truncated
	n := take(z, 16)
	nn := take(z, 16)
	if n != (~nn & 0xFFFF) do return .Bad_Block
	for n > 0 {
		if !room(z, 1) do return .Sink_Failed
		if z.nbits >= 8 {
			if z.padded > 0 && z.nbits <= uint(z.padded) * 8 do return .Truncated
			z.out[z.pos] = u8(take(z, 8))
			z.pos += 1
			n -= 1
			continue
		}
		if z.ii >= z.in_n {
			fill_in(z)
			if z.in_n == 0 do return .Truncated
		}
		k := min(n, z.in_n - z.ii, OUT_CAP - z.pos)
		copy(z.out[z.pos:z.pos + k], z.in_buf[z.ii:z.ii + k])
		z.ii += k
		z.pos += k
		n -= k
	}
	return .None
}

@(private) fixed_tables :: proc(z: ^Inflater) {
	l: [288]u8
	for i in 0 ..< 144 do l[i] = 8
	for i in 144 ..< 256 do l[i] = 9
	for i in 256 ..< 280 do l[i] = 7
	for i in 280 ..< 288 do l[i] = 8
	huff_build(&z.lit, l[:])
	d: [30]u8
	for i in 0 ..< 30 do d[i] = 5
	huff_build(&z.dst, d[:])
}

@(private) dynamic_tables :: proc(z: ^Inflater) -> Inflate_Error {
	refill(z)
	nlen := take(z, 5) + 257
	ndist := take(z, 5) + 1
	ncode := take(z, 4) + 4
	if nlen > 286 || ndist > 30 do return .Bad_Block
	lens: [320]u8
	for i in 0 ..< ncode {
		refill(z)
		lens[CL_ORDER[i]] = u8(take(z, 3))
	}
	cl: Huffman
	if !huff_build(&cl, lens[:19]) do return .Bad_Block
	lens = {}
	idx := 0
	for idx < nlen + ndist {
		refill(z)
		if z.padded > 16 do return .Truncated
		sym := decode(z, &cl)
		if sym < 0 do return .Bad_Code
		if sym < 16 {
			lens[idx] = u8(sym)
			idx += 1
			continue
		}
		prev: u8
		rep: int
		switch sym {
		case 16:
			if idx == 0 do return .Bad_Block
			prev = lens[idx - 1]
			rep = 3 + take(z, 2)
		case 17: rep = 3 + take(z, 3)
		case: rep = 11 + take(z, 7)
		}
		if idx + rep > nlen + ndist do return .Bad_Block
		for _ in 0 ..< rep {
			lens[idx] = prev
			idx += 1
		}
	}
	if lens[256] == 0 do return .Bad_Block // no end-of-block code
	if !huff_build(&z.lit, lens[:nlen]) do return .Bad_Block
	if !huff_build(&z.dst, lens[nlen:nlen + ndist]) do return .Bad_Block
	return .None
}

/// Inflates a raw deflate stream (as in a zip entry) from src into sink.
/// Returns the bytes written to the sink and their CRC-32.
inflate :: proc(z: ^Inflater, src: Source, sink: Sink, sink_user: rawptr) -> (n: u64, crc: u32, err: Inflate_Error) {
	z.src, z.sink, z.sink_ud = src, sink, sink_user
	z.ii, z.in_n, z.eof, z.acc, z.nbits, z.padded = 0, 0, false, 0, 0, 0
	z.pos, z.flushed, z.total, z.crc = 0, 0, 0, 0
	for {
		refill(z)
		if z.padded > 16 do return z.total, z.crc, .Truncated
		final := take(z, 1) == 1
		kind := take(z, 2)
		e: Inflate_Error
		switch kind {
		case 0: e = stored(z)
		case 1:
			fixed_tables(z)
			e = codes(z)
		case 2:
			e = dynamic_tables(z)
			if e == .None do e = codes(z)
		case: e = .Bad_Block
		}
		if e != .None {
			flush(z)
			return z.total, z.crc, e
		}
		if final do break
	}
	// the zero bytes added past the end must still be unread
	if z.padded > 0 && z.nbits < uint(z.padded) * 8 do return z.total, z.crc, .Truncated
	if !flush(z) do return z.total, z.crc, .Sink_Failed
	return z.total, z.crc, .None
}
