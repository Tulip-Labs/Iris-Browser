// A small scanner for the DevTools Protocol's JSON: no allocation, no tree.
// It reads a message that is in memory once, from left to right, and hands back
// slices of the same text. The hot messages (a request the page makes while Shields
// look at it, the page's load events, the session a message is for) are read with
// this alone; everything else goes to core:encoding/json from chromium_cdp.odin.
//
// What it assumes: the text is one complete, valid JSON value (Chromium wrote it).
// What it does not do: check that. A broken message gives ok = false or empty
// strings, never a crash and never a read past the end.
package iris

import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

/// the top of a protocol message: a command's answer (id, result or error) or an event (method, params)
Cdp_Msg :: struct {
	id:      int,
	has_id:  bool,
	method:  string,
	session: string,
	params:  string, // the object's text, with its braces
	result:  string, // the same
	error:   string, // the same
}

@(private="file") ws :: proc "contextless" (s: string, i: int) -> int {
	j := i
	for j < len(s) && (s[j] == ' ' || s[j] == '\n' || s[j] == '\t' || s[j] == '\r') do j += 1
	return j
}

/// the end of the string whose opening quote is at s[i] (the index after the closing one)
@(private="file") skip_string :: proc "contextless" (s: string, i: int) -> (end: int, ok: bool) {
	j := i + 1
	for j < len(s) {
		switch s[j] {
		case '\\': j += 2
		case '"': return j + 1, true
		case: j += 1
		}
	}
	return len(s), false
}

/// the end of the value that starts at s[i] (the index after it)
json_skip_value :: proc "contextless" (s: string, i: int) -> (end: int, ok: bool) {
	j := ws(s, i)
	if j >= len(s) do return j, false
	switch s[j] {
	case '"':
		return skip_string(s, j)
	case '{', '[':
		depth := 0
		for j < len(s) {
			switch s[j] {
			case '"':
				e, good := skip_string(s, j)
				if !good do return e, false
				j = e
				continue
			case '{', '[': depth += 1
			case '}', ']':
				depth -= 1
				if depth == 0 do return j + 1, true
			}
			j += 1
		}
		return len(s), false
	}
	// a number, true, false or null: up to a delimiter
	for j < len(s) {
		switch s[j] {
		case ',', '}', ']', ' ', '\n', '\t', '\r': return j, true
		}
		j += 1
	}
	return j, true
}

/// the keys of the object s (its text, braces included) and their values, one by one: the
/// key without its quotes (as written), the value's text. A proc, not an iterator, so
/// it allocates nothing and needs no context.
json_next_member :: proc "contextless" (s: string, pos: ^int) -> (key, value: string, ok: bool) {
	i := ws(s, pos^)
	if i >= len(s) do return
	if pos^ == 0 {
		// first call: the opening brace
		if s[i] != '{' do return
		i = ws(s, i + 1)
	} else if s[i] == ',' {
		i = ws(s, i + 1)
	}
	if i >= len(s) || s[i] != '"' do return
	ke, good := skip_string(s, i)
	if !good do return
	key = s[i + 1:ke - 1]
	i = ws(s, ke)
	if i >= len(s) || s[i] != ':' do return
	i = ws(s, i + 1)
	ve, vgood := json_skip_value(s, i)
	if !vgood do return
	value = s[i:ve]
	pos^ = ve
	return key, value, true
}

/// the value of a key of an object (the text of the value: strings keep their quotes)
jget :: proc "contextless" (obj, key: string) -> (value: string, ok: bool) {
	if len(obj) == 0 do return
	pos := 0
	for {
		k, v, good := json_next_member(obj, &pos)
		if !good do return
		if k == key do return v, true
	}
}

/// a value found by a path of keys ("request", "url")
jpath :: proc "contextless" (obj: string, keys: ..string) -> (value: string, ok: bool) {
	cur := obj
	for k in keys {
		v, good := jget(cur, k)
		if !good do return "", false
		cur = v
	}
	return cur, true
}

/// a string value, without its quotes, as written (esc: it holds a backslash, junescape reads it)
jstr :: proc "contextless" (v: string) -> (s: string, esc: bool, ok: bool) {
	if len(v) < 2 || v[0] != '"' || v[len(v) - 1] != '"' do return
	s = v[1:len(v) - 1]
	for c in transmute([]u8)s do if c == '\\' {
		esc = true
		break
	}
	return s, esc, true
}

/// a key's string value, as written (use junescape when esc)
jget_str :: proc "contextless" (obj, key: string) -> (s: string, esc: bool, ok: bool) {
	v, good := jget(obj, key)
	if !good do return
	return jstr(v)
}

/// a key's string value with its escapes read (allocates only when there were any)
jget_string :: proc(obj, key: string, allocator := context.temp_allocator) -> string {
	s, esc, ok := jget_str(obj, key)
	if !ok do return ""
	return esc ? junescape(s, allocator) : s
}

/// a path's string value, escapes read
jpath_string :: proc(obj: string, keys: ..string) -> string {
	v, ok := jpath(obj, ..keys)
	if !ok do return ""
	s, esc, good := jstr(v)
	if !good do return ""
	return esc ? junescape(s) : s
}

jget_int :: proc "contextless" (obj, key: string) -> int {
	v, ok := jget(obj, key)
	if !ok do return 0
	n := 0
	neg := false
	for c, i in transmute([]u8)v {
		if i == 0 && c == '-' {
			neg = true
			continue
		}
		if c < '0' || c > '9' do break
		n = n * 10 + int(c - '0')
	}
	return neg ? -n : n
}

jget_f64 :: proc(obj, key: string) -> f64 {
	v, ok := jget(obj, key)
	if !ok do return 0
	f, _ := strconv.parse_f64(v)
	return f
}

jget_bool :: proc "contextless" (obj, key: string) -> bool {
	v, ok := jget(obj, key)
	return ok && v == "true"
}

/// the text of a JSON string's contents with its escapes read
junescape :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(0, len(s), allocator)
	i := 0
	for i < len(s) {
		c := s[i]
		if c != '\\' || i + 1 >= len(s) {
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		e := s[i + 1]
		i += 2
		switch e {
		case 'n': strings.write_byte(&b, '\n')
		case 't': strings.write_byte(&b, '\t')
		case 'r': strings.write_byte(&b, '\r')
		case 'b': strings.write_byte(&b, 8)
		case 'f': strings.write_byte(&b, 12)
		case 'u':
			r, used := hex4(s, i)
			if used == 0 {
				strings.write_rune(&b, utf8.RUNE_ERROR)
				continue
			}
			i += 4
			if r >= 0xd800 && r < 0xdc00 && i + 1 < len(s) && s[i] == '\\' && s[i + 1] == 'u' {
				lo, used2 := hex4(s, i + 2)
				if used2 != 0 && lo >= 0xdc00 && lo < 0xe000 {
					r = 0x10000 + ((r - 0xd800) << 10) + (lo - 0xdc00)
					i += 6
				}
			}
			if r >= 0xd800 && r < 0xe000 do r = utf8.RUNE_ERROR
			strings.write_rune(&b, r)
		case: strings.write_byte(&b, e) // " \ /
		}
	}
	return strings.to_string(b)
}

@(private="file") hex4 :: proc "contextless" (s: string, i: int) -> (r: rune, used: int) {
	if i + 4 > len(s) do return 0, 0
	v := 0
	for k in 0 ..< 4 {
		c := s[i + k]
		d: int
		switch {
		case c >= '0' && c <= '9': d = int(c - '0')
		case c >= 'a' && c <= 'f': d = int(c - 'a') + 10
		case c >= 'A' && c <= 'F': d = int(c - 'A') + 10
		case: return 0, 0
		}
		v = v * 16 + d
	}
	return rune(v), 4
}

/// the parts of a protocol message that tell what it is
cdp_scan :: proc "contextless" (s: string) -> (m: Cdp_Msg, ok: bool) {
	pos := 0
	for {
		k, v, good := json_next_member(s, &pos)
		if !good do break
		switch k {
		case "id":
			m.has_id = true
			n := 0
			for c in transmute([]u8)v {
				if c < '0' || c > '9' do break
				n = n * 10 + int(c - '0')
			}
			m.id = n
		case "method":
			if str, esc, sok := jstr(v); sok && !esc do m.method = str
		case "sessionId":
			if str, esc, sok := jstr(v); sok && !esc do m.session = str
		case "params": m.params = v
		case "result": m.result = v
		case "error": m.error = v
		}
	}
	return m, m.has_id || len(m.method) > 0
}

@(test) test_scan_message :: proc(t: ^testing.T) {
	ev := `{"method":"Fetch.requestPaused","params":{"requestId":"i-1","request":{"url":"https://a.test/x.js?q=&r","method":"GET","headers":{"A":"b,{c}"}},"frameId":"F","resourceType":"Script","n":-5,"ok":true},"sessionId":"S1"}`
	m, ok := cdp_scan(ev)
	testing.expect(t, ok)
	testing.expect_value(t, m.method, "Fetch.requestPaused")
	testing.expect_value(t, m.session, "S1")
	testing.expect_value(t, m.has_id, false)
	testing.expect_value(t, jget_string(m.params, "requestId"), "i-1")
	testing.expect_value(t, jget_string(m.params, "resourceType"), "Script")
	testing.expect_value(t, jpath_string(m.params, "request", "url"), "https://a.test/x.js?q=&r")
	testing.expect_value(t, jpath_string(m.params, "request", "method"), "GET")
	testing.expect_value(t, jget_int(m.params, "n"), -5)
	testing.expect(t, jget_bool(m.params, "ok"))
	_, missing := jget(m.params, "nope")
	testing.expect(t, !missing)
	// a key inside a nested object is not a key of the outer one
	_, nested := jget(m.params, "url")
	testing.expect(t, !nested)
}

@(test) test_scan_reply :: proc(t: ^testing.T) {
	m, ok := cdp_scan(`{"id": 17, "result": {"targetId": "T\"1"}, "sessionId": "abc"}`)
	testing.expect(t, ok && m.has_id)
	testing.expect_value(t, m.id, 17)
	testing.expect_value(t, jget_string(m.result, "targetId"), `T"1`)
	e, eok := cdp_scan(`{"id":3,"error":{"code":-32601,"message":"'X.y' wasn't found"}}`)
	testing.expect(t, eok)
	testing.expect_value(t, jget_int(e.error, "code"), -32601)
	testing.expect_value(t, jget_string(e.error, "message"), "'X.y' wasn't found")
	// whatever is cut short or wrong is not a crash
	for bad in ([?]string{"", "{", `{"id"`, `{"id":1,"result":{"a":"b`, `[1,2]`, `{"method":"A","params":{"x":[1,{"y":"`}) {
		cdp_scan(bad)
	}
}

@(test) test_unescape :: proc(t: ^testing.T) {
	testing.expect_value(t, junescape(`a\nb\t\"c\"\\ \/ é 😀`), "a\nb\t\"c\"\\ / é \U0001F600")
	testing.expect_value(t, junescape(`\ud800x`), "�x")
	testing.expect_value(t, junescape(`bad\u12`), "bad�12")
	testing.expect_value(t, junescape("plain"), "plain")
}

@(test) test_scan_big_value_skips :: proc(t: ^testing.T) {
	// a long array of objects with braces and quotes inside strings is stepped over whole
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"method":"X","params":{"list":[`)
	for i in 0 ..< 200 {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, `{"s":"}{\"]["}`)
	}
	strings.write_string(&b, `],"after":"yes"}}`)
	m, ok := cdp_scan(strings.to_string(b))
	testing.expect(t, ok)
	testing.expect_value(t, jget_string(m.params, "after"), "yes")
}
