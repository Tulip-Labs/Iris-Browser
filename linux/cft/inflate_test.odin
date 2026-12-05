package cft

import "core:testing"

@(private="file") Mem :: struct { data: []u8, at: int, chunk: int }

@(private="file") mem_fill :: proc(user: rawptr, buf: []u8) -> int {
	m := cast(^Mem)user
	n := min(len(buf), len(m.data) - m.at, m.chunk)
	copy(buf[:n], m.data[m.at:m.at + n])
	m.at += n
	return n
}

@(private="file") Collect :: struct { out: [dynamic]u8, fail_after: int }

@(private="file") collect :: proc(user: rawptr, data: []u8) -> bool {
	c := cast(^Collect)user
	if c.fail_after > 0 && len(c.out) + len(data) > c.fail_after do return false
	append(&c.out, ..data)
	return true
}

run :: proc(raw: []u8, chunk := 1 << 20) -> (out: []u8, crc: u32, err: Inflate_Error) {
	z := inflater_make()
	defer inflater_destroy(z)
	m := Mem{raw, 0, chunk}
	c: Collect
	_, crc, err = inflate(z, Source{mem_fill, &m}, collect, &c)
	return c.out[:], crc, err
}

// raw deflate streams made with zlib: "hello hello hello hello\n" (fixed Huffman) and a stored block
FIXED_HELLO := [?]u8{0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0xc8, 0x40, 0x27, 0xb9, 0x00}
STORED_ABC := [?]u8{0x01, 0x03, 0x00, 0xfc, 0xff, 'a', 'b', 'c'}

@(test)
test_inflate_fixed_and_stored :: proc(t: ^testing.T) {
	out, crc, err := run(FIXED_HELLO[:])
	defer delete(out)
	testing.expect_value(t, err, Inflate_Error.None)
	testing.expect_value(t, string(out), "hello hello hello hello\n")
	testing.expect_value(t, crc, crc32_update(0, out))
	out2, _, err2 := run(STORED_ABC[:], 1) // one input byte at a time
	defer delete(out2)
	testing.expect_value(t, err2, Inflate_Error.None)
	testing.expect_value(t, string(out2), "abc")
}

@(test)
test_inflate_errors :: proc(t: ^testing.T) {
	// cut short
	out, _, err := run(FIXED_HELLO[:5])
	delete(out)
	testing.expect_value(t, err, Inflate_Error.Truncated)
	// a stored block whose length and complement disagree
	bad := [?]u8{0x01, 0x03, 0x00, 0x00, 0x00, 'a', 'b', 'c'}
	out, _, err = run(bad[:])
	delete(out)
	testing.expect_value(t, err, Inflate_Error.Bad_Block)
	// block type 3
	b3 := [?]u8{0x07, 0x00}
	out, _, err = run(b3[:])
	delete(out)
	testing.expect_value(t, err, Inflate_Error.Bad_Block)
	// a sink that stops
	z := inflater_make()
	defer inflater_destroy(z)
	m := Mem{FIXED_HELLO[:], 0, 100}
	c := Collect{fail_after = 3}
	defer delete(c.out)
	_, _, e := inflate(z, Source{mem_fill, &m}, collect, &c)
	testing.expect_value(t, e, Inflate_Error.Sink_Failed)
}
