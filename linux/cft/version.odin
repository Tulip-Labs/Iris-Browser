package cft

import "core:strconv"
import "core:strings"

/// a Chrome version, "158.0.8127.107": exactly four numbers (each of at most nine digits)
version_parse :: proc(s: string) -> (v: [4]u32, ok: bool) {
	parts := strings.split(s, ".", context.temp_allocator)
	if len(parts) != 4 do return
	for p, i in parts {
		if len(p) == 0 || len(p) > 9 do return
		for c in transmute([]u8)p do if c < '0' || c > '9' do return
		n, k := strconv.parse_int(p)
		if !k do return
		v[i] = u32(n)
	}
	return v, true
}

version_valid :: proc(s: string) -> bool {
	_, ok := version_parse(s)
	return ok
}

/// -1, 0 or 1; a version that is none is older than any
version_cmp :: proc(a, b: string) -> int {
	va, oa := version_parse(a)
	vb, ob := version_parse(b)
	if !oa || !ob do return oa == ob ? 0 : (oa ? 1 : -1)
	for i in 0 ..< 4 {
		if va[i] != vb[i] do return va[i] > vb[i] ? 1 : -1
	}
	return 0
}

version_newer :: proc(a, b: string) -> bool {
	return version_cmp(a, b) > 0
}
