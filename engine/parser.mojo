# parser.mojo: a zero-copy tokenizer for Marionette frames.
#
# A frame is `<len>:<json>`; a response is the JSON array [1, id, error, result].
# The tokenizer reads bytes through a Span (a pointer and a length, no copy) and
# writes tokens, which are offsets into that buffer: nothing is copied or
# unescaped, no string is made. A token is five numbers in five reused lists:
#
#   kind   0 object, 1 array, 2 string, 3 number, 4 true, 5 false, 6 null
#   start  strings: the first byte after the quote; others: the first byte
#   end    one past the last byte (strings: the closing quote's offset)
#   size   containers: children (object: keys); strings: 1 if they hold a backslash
#   sub    tokens in the subtree, itself included: the next sibling is i + sub[i]
#
# It checks what JSON requires (grammar, escapes, control characters, UTF-8,
# numbers), is iterative (no recursion, so nesting cannot overflow the stack)
# and refuses nesting deeper than MAX_DEPTH.
#
# Mojo has no C ABI export, so the engine uses it as a worker process: the Nim
# controller writes frames to the worker's stdin and reads one text line per
# frame back (see README.md). The same file holds the tests, a benchmark and a
# fuzzer:
#
#   mojo build engine/parser.mojo -o engine-parser
#   engine-parser worker | test | bench [MB] | fuzz [SECONDS]
from std.sys import argv, exit
from std.time import perf_counter_ns
from std.ffi import external_call
from std.memory import UnsafePointer
from std.atomic import Atomic

comptime MAX_DEPTH = 256
comptime MAX_TOKENS = 4_000_000

comptime K_OBJECT = 0
comptime K_ARRAY = 1
comptime K_STRING = 2
comptime K_NUMBER = 3
comptime K_TRUE = 4
comptime K_FALSE = 5
comptime K_NULL = 6

# error codes (negative)
comptime E_SYNTAX = -1
comptime E_DEPTH = -2
comptime E_TRUNCATED = -3
comptime E_UTF8 = -4
comptime E_ESCAPE = -5
comptime E_TOKENS = -6
comptime E_HEADER = -7
comptime E_TRAILING = -8

# phases of the container on top of the stack
comptime A_START = 1
comptime A_VALUE = 2
comptime A_AFTER = 3
comptime O_START = 4
comptime O_KEY = 5
comptime O_COLON = 6
comptime O_VALUE = 7
comptime O_AFTER = 8


struct Tokens(Movable):
    var kind: List[Int]
    var start: List[Int]
    var end: List[Int]
    var size: List[Int]
    var sub: List[Int]
    var stack: List[Int]
    var phase: List[Int]

    def __init__(out self):
        self.kind = List[Int]()
        self.start = List[Int]()
        self.end = List[Int]()
        self.size = List[Int]()
        self.sub = List[Int]()
        self.stack = List[Int]()
        self.phase = List[Int]()

    def clear(mut self):
        self.kind.clear()
        self.start.clear()
        self.end.clear()
        self.size.clear()
        self.sub.clear()
        self.stack.clear()
        self.phase.clear()

    def count(self) -> Int:
        return len(self.kind)

    def push(mut self, k: Int, s: Int, e: Int, z: Int):
        self.kind.append(k)
        self.start.append(s)
        self.end.append(e)
        self.size.append(z)
        self.sub.append(1)


@always_inline
def is_ws(c: UInt8) -> Bool:
    return c == 32 or c == 10 or c == 13 or c == 9


@always_inline
def is_digit(c: UInt8) -> Bool:
    return c >= 48 and c <= 57


@always_inline
def is_hex(c: UInt8) -> Bool:
    return (c >= 48 and c <= 57) or (c >= 65 and c <= 70) or (c >= 97 and c <= 102)


# A string whose opening quote is at i-1. Returns the index of the closing
# quote, or a negative error. esc is set when there is a backslash.
def scan_string(data: Span[UInt8, _], i0: Int, limit: Int, mut esc: Int) -> Int:
    var i = i0
    while i < limit:
        var c = data[i]
        if c == 34:
            return i
        if c < 32:
            return E_SYNTAX
        if c == 92:
            esc = 1
            i += 1
            if i >= limit:
                return E_TRUNCATED
            var e = data[i]
            if e == 117:
                if i + 4 >= limit:
                    return E_TRUNCATED
                for k in range(1, 5):
                    if not is_hex(data[i + k]):
                        return E_ESCAPE
                i += 5
            elif e == 34 or e == 92 or e == 47 or e == 98 or e == 102 or e == 110 or e == 114 or e == 116:
                i += 1
            else:
                return E_ESCAPE
            continue
        if c < 128:
            i += 1
            continue
        # UTF-8: a lead byte and its continuation bytes
        var need = 0
        var lo: UInt8 = 128
        var hi: UInt8 = 191
        if c >= 194 and c <= 223:
            need = 1
        elif c == 224:
            need = 2
            lo = 160
        elif c == 237:
            need = 2
            hi = 159
        elif c >= 225 and c <= 239:
            need = 2
        elif c == 240:
            need = 3
            lo = 144
        elif c >= 241 and c <= 243:
            need = 3
        elif c == 244:
            need = 3
            hi = 143
        else:
            return E_UTF8
        if i + need >= limit:
            return E_TRUNCATED
        var b1 = data[i + 1]
        if b1 < lo or b1 > hi:
            return E_UTF8
        for k in range(2, need + 1):
            var b = data[i + k]
            if b < 128 or b > 191:
                return E_UTF8
        i += need + 1
    return E_TRUNCATED


# A number at i. Returns the index after it, or a negative error.
def scan_number(data: Span[UInt8, _], i0: Int, limit: Int) -> Int:
    var i = i0
    if data[i] == 45:
        i += 1
    if i >= limit:
        return E_TRUNCATED
    if data[i] == 48:
        i += 1
    elif data[i] >= 49 and data[i] <= 57:
        while i < limit and is_digit(data[i]):
            i += 1
    else:
        return E_SYNTAX
    if i < limit and data[i] == 46:
        i += 1
        if i >= limit:
            return E_TRUNCATED
        if not is_digit(data[i]):
            return E_SYNTAX
        while i < limit and is_digit(data[i]):
            i += 1
    if i < limit and (data[i] == 101 or data[i] == 69):
        i += 1
        if i < limit and (data[i] == 43 or data[i] == 45):
            i += 1
        if i >= limit:
            return E_TRUNCATED
        if not is_digit(data[i]):
            return E_SYNTAX
        while i < limit and is_digit(data[i]):
            i += 1
    return i


def literal(data: Span[UInt8, _], i: Int, limit: Int, w0: UInt8, w1: UInt8, w2: UInt8, w3: UInt8, w4: UInt8, n: Int) -> Int:
    # n is 4 (true, null) or 5 (false); w4 is only read for 5
    if i + n > limit:
        return E_TRUNCATED
    if data[i] != w0 or data[i + 1] != w1 or data[i + 2] != w2 or data[i + 3] != w3:
        return E_SYNTAX
    if n == 5 and data[i + 4] != w4:
        return E_SYNTAX
    return i + n


# Tokenize data[base:limit] (one JSON value). Returns 0, or a negative error.
def tokenize(data: Span[UInt8, _], base: Int, limit: Int, mut t: Tokens) -> Int:
    t.clear()
    var i = base
    var depth = 0
    var done = False
    while i < limit:
        var c = data[i]
        if is_ws(c):
            i += 1
            continue
        var ph = 0
        if depth == 0:
            if done:
                return E_TRAILING
        else:
            ph = t.phase[depth - 1]
            if c == 44:
                if ph == A_AFTER:
                    t.phase[depth - 1] = A_VALUE
                elif ph == O_AFTER:
                    t.phase[depth - 1] = O_KEY
                else:
                    return E_SYNTAX
                i += 1
                continue
            if c == 58:
                if ph != O_COLON:
                    return E_SYNTAX
                t.phase[depth - 1] = O_VALUE
                i += 1
                continue
            if c == 93 or c == 125:
                var ok = False
                if c == 93:
                    ok = ph == A_START or ph == A_AFTER
                else:
                    ok = ph == O_START or ph == O_AFTER
                if not ok:
                    return E_SYNTAX
                var ti = t.stack[depth - 1]
                t.end[ti] = i + 1
                t.sub[ti] = len(t.kind) - ti
                _ = t.stack.pop()
                _ = t.phase.pop()
                depth -= 1
                if depth == 0:
                    done = True
                else:
                    var pp = t.phase[depth - 1]
                    if pp == A_START or pp == A_VALUE:
                        t.phase[depth - 1] = A_AFTER
                    else:
                        t.phase[depth - 1] = O_AFTER
                i += 1
                continue
            if ph == O_START or ph == O_KEY:
                # a key
                if c != 34:
                    return E_SYNTAX
                if len(t.kind) >= MAX_TOKENS:
                    return E_TOKENS
                var esc0 = 0
                var q = scan_string(data, i + 1, limit, esc0)
                if q < 0:
                    return q
                t.push(K_STRING, i + 1, q, esc0)
                t.size[t.stack[depth - 1]] += 1
                t.phase[depth - 1] = O_COLON
                i = q + 1
                continue
            if ph == A_AFTER or ph == O_AFTER or ph == O_COLON:
                return E_SYNTAX
            if ph == A_START or ph == A_VALUE:
                t.size[t.stack[depth - 1]] += 1
        # a value
        if len(t.kind) >= MAX_TOKENS:
            return E_TOKENS
        var next = i
        if c == 123 or c == 91:
            if depth >= MAX_DEPTH:
                return E_DEPTH
            t.stack.append(len(t.kind))
            if c == 123:
                t.push(K_OBJECT, i, i, 0)
                t.phase.append(O_START)
            else:
                t.push(K_ARRAY, i, i, 0)
                t.phase.append(A_START)
            depth += 1
            i += 1
            continue
        elif c == 34:
            var esc = 0
            var q = scan_string(data, i + 1, limit, esc)
            if q < 0:
                return q
            t.push(K_STRING, i + 1, q, esc)
            next = q + 1
        elif c == 45 or is_digit(c):
            var e = scan_number(data, i, limit)
            if e < 0:
                return e
            t.push(K_NUMBER, i, e, 0)
            next = e
        elif c == 116:
            var e = literal(data, i, limit, 116, 114, 117, 101, 0, 4)
            if e < 0:
                return e
            t.push(K_TRUE, i, e, 0)
            next = e
        elif c == 102:
            var e = literal(data, i, limit, 102, 97, 108, 115, 101, 5)
            if e < 0:
                return e
            t.push(K_FALSE, i, e, 0)
            next = e
        elif c == 110:
            var e = literal(data, i, limit, 110, 117, 108, 108, 0, 4)
            if e < 0:
                return e
            t.push(K_NULL, i, e, 0)
            next = e
        else:
            return E_SYNTAX
        # a scalar value is complete
        if depth == 0:
            done = True
        else:
            var pp = t.phase[depth - 1]
            if pp == A_START or pp == A_VALUE:
                t.phase[depth - 1] = A_AFTER
            else:
                t.phase[depth - 1] = O_AFTER
        i = next
    if depth > 0 or not done:
        return E_TRUNCATED
    return 0


# the first byte of a token's text in the buffer, and one past its last
# (a string's quotes are part of its value span)
def vstart(t: Tokens, i: Int) -> Int:
    if t.kind[i] == K_STRING:
        return t.start[i] - 1
    return t.start[i]


def vend(t: Tokens, i: Int) -> Int:
    if t.kind[i] == K_STRING:
        return t.end[i] + 1
    return t.end[i]


def parse_uint(data: Span[UInt8, _], s: Int, e: Int) -> Int:
    var v = 0
    for k in range(s, e):
        var c = data[k]
        if not is_digit(c):
            return -1
        v = v * 10 + Int(c) - 48
        if v > 9_000_000_000_000_000:
            return -1
    return v


# What a Marionette frame says. Offsets are into the buffer.
struct Frame(Movable):
    var kind: Int  # message type: 1 response, 0 command
    var id: Int
    var is_error: Int  # 1 if the error slot holds an object
    var ntok: Int
    var res_s: Int
    var res_e: Int
    var err_s: Int
    var err_e: Int
    var payload: Int
    var length: Int

    def __init__(out self):
        self.kind = -1
        self.id = -1
        self.is_error = 0
        self.ntok = 0
        self.res_s = -1
        self.res_e = -1
        self.err_s = -1
        self.err_e = -1
        self.payload = 0
        self.length = 0


# The nth child of the root array (0 based): token index
def child(t: Tokens, n: Int) -> Int:
    var c = 1
    for _ in range(n):
        c += t.sub[c]
    return c


# Parse `<len>:<json>` that starts at data[base] and is n bytes long. The JSON
# must be an array [type, id, error, result] (a command [0, id, name, params]
# is accepted too: error is then the name, result the params).
# Returns 0 or a negative error; tokens are in t, the summary in f.
def parse_frame(data: Span[UInt8, _], base: Int, n: Int, mut t: Tokens, mut f: Frame) -> Int:
    var i = base
    var stop = base + n
    var len_ = 0
    while i < stop and is_digit(data[i]):
        len_ = len_ * 10 + Int(data[i]) - 48
        i += 1
        if i - base > 10:
            return E_HEADER
    if i == base:
        return E_TRUNCATED if n == 0 else E_HEADER
    if i >= stop:
        return E_TRUNCATED
    if data[i] != 58:
        return E_HEADER
    i += 1
    if i + len_ > stop:
        return E_TRUNCATED
    if i + len_ < stop:
        return E_TRAILING
    f.payload = i
    f.length = len_
    var rc = tokenize(data, i, i + len_, t)
    if rc != 0:
        return rc
    f.ntok = t.count()
    if t.kind[0] != K_ARRAY or t.size[0] < 4:
        return E_SYNTAX
    var c1 = child(t, 0)
    var c2 = child(t, 1)
    var c3 = child(t, 2)
    var c4 = child(t, 3)
    if t.kind[c1] != K_NUMBER or t.kind[c2] != K_NUMBER:
        return E_SYNTAX
    f.kind = parse_uint(data, t.start[c1], t.end[c1])
    f.id = parse_uint(data, t.start[c2], t.end[c2])
    if f.kind < 0 or f.id < 0:
        return E_SYNTAX
    f.err_s = vstart(t, c3)
    f.err_e = vend(t, c3)
    f.res_s = vstart(t, c4)
    f.res_e = vend(t, c4)
    if t.kind[c3] == K_OBJECT:
        f.is_error = 1
    return 0


# " NK {ks ke vkind vs ve}*NK" for the top-level keys of an object token
def keys_of(t: Tokens, obj: Int) -> String:
    if t.kind[obj] != K_OBJECT:
        return String(" 0")
    var out = " " + String(t.size[obj])
    var k = obj + 1
    for _ in range(t.size[obj]):
        var v = k + 1
        out += " " + String(t.start[k]) + " " + String(t.end[k]) + " " + String(t.kind[v])
        out += " " + String(vstart(t, v)) + " " + String(vend(t, v))
        k = v + t.sub[v]
    return out


# The line the worker answers with:
#   F kind id is_error ntok res_s res_e err_s err_e  NR {ks ke vkind vs ve}*  NE {...}*
# NR: the top-level keys of the result, if it is an object; NE: those of the error.
def describe(t: Tokens, f: Frame) -> String:
    var s = "F " + String(f.kind) + " " + String(f.id) + " " + String(f.is_error) + " " + String(f.ntok)
    s += " " + String(f.res_s) + " " + String(f.res_e) + " " + String(f.err_s) + " " + String(f.err_e)
    s += keys_of(t, child(t, 3))
    s += keys_of(t, child(t, 2))
    return s


# ---------------------------------------------------------------------------
# helpers for the tests

def bytes_of(s: String) -> List[UInt8]:
    return List[UInt8](s.as_bytes())


def mkframe(json: String) -> List[UInt8]:
    var n = len(json.as_bytes())
    return bytes_of(String(n) + ":" + json)


def expect(ok: Bool, name: String) -> Int:
    if not ok:
        print("FAIL", name)
        return 1
    return 0


def tok_json(s: String, mut t: Tokens) -> Int:
    var b = bytes_of(s)
    return tokenize(Span(b), 0, len(b), t)


# Are the tokens consistent with each other and with the buffer?
def consistent(t: Tokens, base: Int, limit: Int) -> Bool:
    var n = t.count()
    for i in range(n):
        if t.start[i] < base or t.end[i] > limit or t.start[i] > t.end[i]:
            return False
        if t.sub[i] < 1 or i + t.sub[i] > n:
            return False
        var k = t.kind[i]
        if k == K_OBJECT or k == K_ARRAY:
            var j = i + 1
            var units = 0
            while j < i + t.sub[i]:
                if t.start[j] < t.start[i] or t.end[j] > t.end[i]:
                    return False
                units += 1
                j += t.sub[j]
            if j != i + t.sub[i]:
                return False
            if k == K_ARRAY and units != t.size[i]:
                return False
            if k == K_OBJECT and units != 2 * t.size[i]:
                return False
        elif t.sub[i] != 1:
            return False
    return True


def repeat_byte(b: UInt8, n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    out.reserve(n)
    for _ in range(n):
        out.append(b)
    return out^


def run_tests() raises -> Int:
    var fails = 0
    var t = Tokens()
    var f = Frame()

    # a golden response, field by field
    var gold = '[1,5,null,{"value":"hi","n":[1,2,{"a":true}],"u":null}]'
    var fr = mkframe(gold)
    var rc = parse_frame(Span(fr), 0, len(fr), t, f)
    fails += expect(rc == 0, "golden parses")
    fails += expect(f.kind == 1 and f.id == 5 and f.is_error == 0, "golden type and id")
    fails += expect(f.payload == 3 or f.payload == 4, "golden payload offset")
    fails += expect(consistent(t, f.payload, f.payload + f.length), "golden consistent")
    fails += expect(t.kind[child(t, 3)] == K_OBJECT and t.size[child(t, 3)] == 3, "golden result has 3 keys")
    fails += expect(t.kind[child(t, 2)] == K_NULL, "golden error is null")
    # the result's raw text is a slice of the buffer
    var raw = String(unsafe_from_utf8=List[UInt8](fr[f.res_s:f.res_e]))
    fails += expect(raw == '{"value":"hi","n":[1,2,{"a":true}],"u":null}', "golden result text: " + raw)
    var line = describe(t, f)
    fails += expect(line.startswith("F 1 5 0 "), "describe: " + line)

    # an error response
    var ef = mkframe('[1,3,{"error":"no such window","message":"gone","stacktrace":""},null]')
    rc = parse_frame(Span(ef), 0, len(ef), t, f)
    fails += expect(rc == 0 and f.is_error == 1 and f.id == 3, "error frame")
    fails += expect(t.size[child(t, 2)] == 3, "error object has 3 keys")
    var errtext = String(unsafe_from_utf8=List[UInt8](ef[f.err_s:f.err_e]))
    fails += expect(errtext.startswith('{"error":"no such window"'), "error text")

    # a command (what the engine sends)
    var cf = mkframe('[0,12,"WebDriver:Navigate",{"url":"http://127.0.0.1:8000/"}]')
    rc = parse_frame(Span(cf), 0, len(cf), t, f)
    fails += expect(rc == 0 and f.kind == 0 and f.id == 12, "command frame")

    # Marionette's hello is an object, not an array: tokenize accepts it, parse_frame says no
    var hello = mkframe('{"applicationType":"gecko","marionetteProtocol":3}')
    rc = parse_frame(Span(hello), 0, len(hello), t, f)
    fails += expect(rc == E_SYNTAX, "hello is not a response")
    fails += expect(t.kind[0] == K_OBJECT and t.size[0] == 2, "hello tokens")

    # escapes
    var good_strings = List[String]()
    good_strings.append('"plain"')
    good_strings.append('"a\\"b"')
    good_strings.append('"tab\\tnl\\n\\r\\b\\f\\/ \\\\"')
    good_strings.append('"\\u00e9\\ud83d\\ude00\\uABCD"')
    good_strings.append('""')
    for s in good_strings:
        fails += expect(tok_json(s, t) == 0, "good string " + s)
    var bad_strings = List[String]()
    bad_strings.append('"\\q"')
    bad_strings.append('"\\u12g4"')
    bad_strings.append('"\\u12"')
    bad_strings.append('"abc')
    bad_strings.append('"abc\\')
    for s in bad_strings:
        fails += expect(tok_json(s, t) != 0, "bad string " + s)
    # a raw control character in a string
    var ctl = bytes_of('"a')
    ctl.append(10)
    ctl.append(34)
    fails += expect(tokenize(Span(ctl), 0, len(ctl), t) == E_SYNTAX, "control character in string")
    # the escape flag, and no copy: the token covers the raw bytes
    rc = tok_json('"a\\nb"', t)
    fails += expect(rc == 0 and t.size[0] == 1 and t.end[0] - t.start[0] == 4, "escape flag and raw span")

    # unicode
    rc = tok_json('["h\\u00e9llo \\u65e5\\u672c\\u8a9e \\U0001F600", "héllo 日本語 😀"]', t)
    fails += expect(rc != 0, "a backslash-U is not an escape")
    rc = tok_json('["héllo 日本語 😀 ñ", {"ключ": "значение"}]', t)
    fails += expect(rc == 0 and t.count() == 5, "raw unicode")
    var u = bytes_of('["x')
    u.append(0xC0)
    u.append(0xAF)
    u.append(34)
    u.append(93)
    fails += expect(tokenize(Span(u), 0, len(u), t) == E_UTF8, "overlong utf-8")
    var u2 = bytes_of('["')
    u2.append(0xED)
    u2.append(0xA0)
    u2.append(0x80)
    u2.append(34)
    u2.append(93)
    fails += expect(tokenize(Span(u2), 0, len(u2), t) == E_UTF8, "utf-8 surrogate")
    var u3 = bytes_of('["')
    u3.append(0xFF)
    u3.append(34)
    u3.append(93)
    fails += expect(tokenize(Span(u3), 0, len(u3), t) == E_UTF8, "0xFF")
    var u4 = bytes_of('["')
    u4.append(0xE6)
    u4.append(0x97)
    fails += expect(tokenize(Span(u4), 0, len(u4), t) != 0, "utf-8 cut short")

    # numbers
    var good_nums = List[String]()
    good_nums.append("0")
    good_nums.append("-0")
    good_nums.append("12")
    good_nums.append("1.5")
    good_nums.append("1e5")
    good_nums.append("-0.5E+3")
    good_nums.append("10e-2")
    for s in good_nums:
        fails += expect(tok_json("[" + s + "]", t) == 0, "good number " + s)
    var bad_nums = List[String]()
    bad_nums.append("01")
    bad_nums.append("-")
    bad_nums.append("1.")
    bad_nums.append("+1")
    bad_nums.append(".5")
    bad_nums.append("1e")
    bad_nums.append("1e+")
    bad_nums.append("--1")
    bad_nums.append("0x1")
    for s in bad_nums:
        fails += expect(tok_json("[" + s + "]", t) != 0, "bad number " + s)

    # structure
    var bad = List[String]()
    bad.append("[1,]")
    bad.append("[,1]")
    bad.append('{"a"}')
    bad.append('{"a":}')
    bad.append("{1:2}")
    bad.append("[1 2]")
    bad.append('{"a":1,}')
    bad.append("]")
    bad.append("[}")
    bad.append("")
    bad.append("   ")
    bad.append("nul")
    bad.append("[1]]")
    bad.append("[1] x")
    bad.append("tru")
    bad.append('{"a":1 "b":2}')
    bad.append("[[[[")
    bad.append('{"a":[1,2}')
    for s in bad:
        fails += expect(tok_json(s, t) != 0, "bad structure [" + s + "]")
    var ok = List[String]()
    ok.append("[]")
    ok.append("{}")
    ok.append(" [ 1 , 2 ] ")
    ok.append('{"a":{"b":{"c":[[],[{}],{"d":null}]}}}')
    ok.append("true")
    ok.append("null")
    ok.append("false")
    ok.append('"s"')
    ok.append("[true,false,null,1,-2.5e3,\"x\"]")
    for s in ok:
        var r = tok_json(s, t)
        fails += expect(r == 0 and consistent(t, 0, len(s.as_bytes())), "good structure [" + s + "] rc " + String(r))

    # nested
    rc = tok_json('{"a":{"b":{"c":[[],[{}],{"d":null}]}}}', t)
    fails += expect(rc == 0 and t.count() == 13 and t.sub[0] == 13, "nested token count " + String(t.count()))

    # a truncated frame, cut at every byte: always an error, never a crash
    var all_cut = True
    for k in range(len(fr)):
        if parse_frame(Span(fr), 0, k, t, f) == 0:
            all_cut = False
    fails += expect(all_cut, "every truncation of a frame is an error")
    # a frame with bytes after it
    var extra = fr.copy()
    extra.append(32)
    fails += expect(parse_frame(Span(extra), 0, len(extra), t, f) == E_TRAILING, "trailing bytes")
    # headers
    var hdrs = List[String]()
    hdrs.append("x:[1,1,null,null]")
    hdrs.append(":[1,1,null,null]")
    hdrs.append("99999999999:[]")
    hdrs.append("5[1,1,null,null]")
    for s in hdrs:
        var hb = bytes_of(s)
        fails += expect(parse_frame(Span(hb), 0, len(hb), t, f) != 0, "bad header " + s)

    # malicious nesting: no stack overflow, a clean error
    var depth_ok = repeat_byte(91, MAX_DEPTH)
    for _ in range(MAX_DEPTH):
        depth_ok.append(93)
    fails += expect(tokenize(Span(depth_ok), 0, len(depth_ok), t) == 0, "nesting at the limit is fine")
    var too_deep = repeat_byte(91, MAX_DEPTH + 1)
    for _ in range(MAX_DEPTH + 1):
        too_deep.append(93)
    fails += expect(tokenize(Span(too_deep), 0, len(too_deep), t) == E_DEPTH, "nesting past the limit")
    var bomb = repeat_byte(91, 2_000_000)
    fails += expect(tokenize(Span(bomb), 0, len(bomb), t) == E_DEPTH, "2 million open brackets")
    var obj_bomb = List[UInt8]()
    for _ in range(300_000):
        obj_bomb.append(123)
        obj_bomb.append(34)
        obj_bomb.append(97)
        obj_bomb.append(34)
        obj_bomb.append(58)
    fails += expect(tokenize(Span(obj_bomb), 0, len(obj_bomb), t) == E_DEPTH, "object nesting bomb")

    # a 1 MB frame: a string of 1 MiB inside a response
    var big = bytes_of('[1,9,null,{"value":"')
    big.extend(repeat_byte(120, 1024 * 1024))
    big.extend(bytes_of('"}]'))
    var bigf = bytes_of(String(len(big)) + ":")
    var hl = len(bigf)
    bigf.extend(big.copy())
    rc = parse_frame(Span(bigf), 0, len(bigf), t, f)
    fails += expect(rc == 0 and f.id == 9 and f.length == len(big), "1 MiB frame parses")
    fails += expect(t.count() == 7, "1 MiB frame has 7 tokens")
    fails += expect(f.res_e - f.res_s == 1024 * 1024 + 12, "1 MiB frame result span")
    fails += expect(hl + len(big) == len(bigf), "1 MiB frame size")
    # 1 MB of small values: token heavy
    var many = bytes_of("[1,1,null,[")
    for _ in range(150_000):
        many.extend(bytes_of('1,"ab",'))
    many.extend(bytes_of("null]]"))
    var manyf = bytes_of(String(len(many)) + ":")
    manyf.extend(many.copy())
    rc = parse_frame(Span(manyf), 0, len(manyf), t, f)
    fails += expect(rc == 0 and t.count() == 4 + 1 + 300_001 + 0, "token heavy frame: " + String(t.count()) + " rc " + String(rc))
    fails += expect(consistent(t, f.payload, f.payload + f.length), "token heavy consistent")
    return fails


# ---------------------------------------------------------------------------
# throughput

def now_ns() -> Int:
    return Int(perf_counter_ns())


def report(name: String, bytes: Int, frames: Int, tokens: Int, ns: Int):
    var secs = Float64(ns) / 1e9
    var mbs = Float64(bytes) / 1e6 / secs
    var fps = Float64(frames) / secs
    var tps = Float64(tokens) / secs / 1e6
    print("BENCH", name, "| MB/s", mbs, "| frames/s", fps, "| Mtokens/s", tps, "| secs", secs)


def run_bench(mb: Int) raises -> Int:
    var t = Tokens()
    var f = Frame()
    var fails = 0

    # 1: the usual Marionette traffic, small frames
    var corpus = List[UInt8]()
    var offs = List[Int]()
    var lens = List[Int]()
    var k = 0
    for i in range(4000):
        var js: String
        var m = i % 4
        if m == 0:
            js = '[1,' + String(i) + ',null,{"value":null}]'
        elif m == 1:
            js = '[1,' + String(i) + ',null,{"value":{"element-6066-11e4-a52e-4f735466cecf":"0b1f2a9c-7a4e-4b8e-9d0a-5d5d1b9f6c11"}}]'
        elif m == 2:
            js = '[1,' + String(i) + ',{"error":"no such window","message":"Browsing context has been discarded","stacktrace":"RemoteError@chrome://remote/content/shared/RemoteError.sys.mjs:8:8\\nWebDriverError@chrome://remote/content/shared/webdriver/Errors.sys.mjs:193:5"},null]'
        else:
            js = '[1,' + String(i) + ',null,{"value":"<html><head><title>Test page</title></head><body><h1>Hello</h1><p>some text, some more text</p></body></html>"}]'
        var fb = mkframe(js)
        offs.append(len(corpus))
        lens.append(len(fb))
        corpus.extend(fb.copy())
    var total_bytes = 0
    var total_frames = 0
    var total_tokens = 0
    var reps = max(1, (mb * 1024 * 1024) // len(corpus))
    var t0 = now_ns()
    for _ in range(reps):
        for j in range(len(offs)):
            var rc = parse_frame(Span(corpus), offs[j], lens[j], t, f)
            if rc != 0:
                fails += 1
            total_tokens += t.count()
        total_bytes += len(corpus)
        total_frames += len(offs)
    var t1 = now_ns()
    report("small frames", total_bytes, total_frames, total_tokens, t1 - t0)

    # 2: one big page source (a long string with escapes)
    var page = bytes_of('[1,1,null,{"value":"')
    var piece = bytes_of('<div class=\\"a\\">caf\\u00e9 \\n\\t日本語 text text text text</div>')
    var cnt = (mb * 1024 * 1024) // len(piece)
    for _ in range(cnt):
        page.extend(piece.copy())
    page.extend(bytes_of('"}]'))
    var pagef = bytes_of(String(len(page)) + ":")
    pagef.extend(page.copy())
    t0 = now_ns()
    var rc2 = 0
    for _ in range(4):
        rc2 = parse_frame(Span(pagef), 0, len(pagef), t, f)
        if rc2 != 0:
            fails += 1
    t1 = now_ns()
    report("one big string", 4 * len(pagef), 4, 0, t1 - t0)

    # 3: many tokens (a result that is a big array of objects)
    var arr = bytes_of('[1,1,null,{"value":[')
    var item = bytes_of('{"id":12345,"name":"element","visible":true,"x":1.5e2,"tags":["a","b",null]},')
    var n_items = (min(mb, 8) * 1024 * 1024) // len(item)  # 8 MB is about 1.4 M tokens; the limit is 4 M
    for _ in range(n_items):
        arr.extend(item.copy())
    arr.extend(bytes_of('null]}]'))
    var arrf = bytes_of(String(len(arr)) + ":")
    arrf.extend(arr.copy())
    t0 = now_ns()
    var tk = 0
    for _ in range(4):
        rc2 = parse_frame(Span(arrf), 0, len(arrf), t, f)
        if rc2 != 0:
            fails += 1
        tk += t.count()
    t1 = now_ns()
    report("many tokens", 4 * len(arrf), 4, tk, t1 - t0)
    return fails


# ---------------------------------------------------------------------------
# fuzzing: random, mutated, truncated and nested input for a time budget

struct Rng(Movable):
    var x: UInt64

    def __init__(out self, seed: UInt64):
        self.x = seed

    def next(mut self) -> Int:
        self.x ^= self.x << 13
        self.x ^= self.x >> 7
        self.x ^= self.x << 17
        return Int(self.x >> 1)

    def below(mut self, n: Int) -> Int:
        if n <= 1:
            return 0
        return self.next() % n


def run_fuzz(seconds: Int) raises -> Int:
    var rng = Rng(0x9E3779B97F4A7C15)
    var t = Tokens()
    var f = Frame()
    var fails = 0
    var seeds = List[List[UInt8]]()
    seeds.append(bytes_of('[1,5,null,{"value":"hi","n":[1,2,{"a":true}],"u":null}]'))
    seeds.append(bytes_of('[1,3,{"error":"no such window","message":"gone","stacktrace":""},null]'))
    seeds.append(bytes_of('{"applicationType":"gecko","marionetteProtocol":3}'))
    seeds.append(bytes_of('["h\\u00e9llo \\ud83d\\ude00", "héllo 日本語 😀", -1.5e-3, true, false, null, [], {}]'))
    seeds.append(bytes_of('[0,12,"WebDriver:ExecuteScript",{"script":"return 1","args":[],"sandbox":null}]'))
    var runs = 0
    var accepted = 0
    var rejected = 0
    var deadline = now_ns() + seconds * 1_000_000_000
    while now_ns() < deadline:
        for _ in range(200):
            var s = seeds[rng.below(len(seeds))].copy()
            var kind = rng.below(7)
            if kind == 0 and len(s) > 0:
                # flip some bytes
                for _ in range(1 + rng.below(4)):
                    s[rng.below(len(s))] = UInt8(rng.below(256))
            elif kind == 1 and len(s) > 0:
                s.resize(rng.below(len(s)), 0)  # truncate
            elif kind == 2:
                # insert random bytes
                var at = rng.below(len(s) + 1)
                for _ in range(1 + rng.below(6)):
                    s.insert(at, UInt8(rng.below(256)))
            elif kind == 3:
                # nest it
                var d = 1 + rng.below(400)
                var w = repeat_byte(91, d)
                w.extend(s.copy())
                for _ in range(d):
                    w.append(93)
                s = w^
            elif kind == 4:
                # pure noise
                var n = rng.below(300)
                s = List[UInt8]()
                for _ in range(n):
                    s.append(UInt8(rng.below(256)))
            elif kind == 5:
                # structural characters only
                var n = rng.below(200)
                s = List[UInt8]()
                var alphabet = bytes_of('[]{}:,"\\ 0-1e.tfnu')
                for _ in range(n):
                    s.append(alphabet[rng.below(len(alphabet))])
            else:
                # duplicate a chunk
                if len(s) > 2:
                    var a = rng.below(len(s))
                    var b = a + rng.below(len(s) - a)
                    var chunk = List[UInt8](s[a:b])
                    s.extend(chunk.copy())
            var rc = tokenize(Span(s), 0, len(s), t)
            if rc == 0:
                accepted += 1
                if not consistent(t, 0, len(s)):
                    print("FAIL inconsistent tokens for an accepted input of", len(s), "bytes")
                    fails += 1
            else:
                rejected += 1
            # and as a frame, with a right and a wrong length
            var fb = bytes_of(String(len(s)) + ":")
            fb.extend(s.copy())
            var rc2 = parse_frame(Span(fb), 0, len(fb), t, f)
            if rc2 == 0 and not consistent(t, f.payload, f.payload + f.length):
                print("FAIL inconsistent frame tokens")
                fails += 1
            var wrong = bytes_of(String(len(s) + 1 + rng.below(5)) + ":")
            wrong.extend(s.copy())
            if parse_frame(Span(wrong), 0, len(wrong), t, f) == 0:
                print("FAIL a frame with a wrong length was accepted")
                fails += 1
            runs += 1
    # huge input once: 16 MB of a flat array, then the same cut short
    var huge = bytes_of("[")
    for _ in range(2_000_000):
        huge.extend(bytes_of("1234567,"))
    huge.extend(bytes_of("0]"))
    var h0 = now_ns()
    var hrc = tokenize(Span(huge), 0, len(huge), t)
    var h1 = now_ns()
    print("fuzz huge: ", len(huge), "bytes, rc", hrc, "tokens", t.count(), "ms", (h1 - h0) // 1_000_000)
    # the token limit: more than MAX_TOKENS values is refused cleanly
    if hrc != 0 and hrc != E_TOKENS:
        fails += 1
    huge.resize(len(huge) - 5, 0)
    if tokenize(Span(huge), 0, len(huge), t) == 0:
        print("FAIL a truncated huge input was accepted")
        fails += 1
    print("fuzz:", runs, "inputs,", accepted, "accepted,", rejected, "rejected, seconds", seconds)
    return fails


# ---------------------------------------------------------------------------
# the worker: records on stdin, one answer line per record on stdout
#   in:  4 bytes little endian length N, then N bytes: one whole frame (`<len>:<json>`)
#   out: "F ..." (see describe) or "X <error code>"; stdout is flushed per line

def run_worker() raises -> Int:
    var inp = open("/dev/stdin", "r")
    var t = Tokens()
    while True:
        var hdr = inp.read_bytes(4)
        if len(hdr) < 4:
            break
        var n = Int(hdr[0]) | (Int(hdr[1]) << 8) | (Int(hdr[2]) << 16) | (Int(hdr[3]) << 24)
        var body = inp.read_bytes(n)
        if len(body) < n:
            break
        var f = Frame()
        var rc = parse_frame(Span(body), 0, n, t, f)
        if rc != 0:
            print("X " + String(rc), flush=True)
        else:
            print(describe(t, f), flush=True)
    return 0


# ---------------------------------------------------------------------------
# frames from a shared-memory ring, tokenized in place (layout: engine/RING.md)
#   ring PATH    the Rust gateway is the producer; nothing is copied here: the Span points into the mapping
#   pipe         the same frames as `u32 length` + frame on stdin (the best case of a pipe reader:
#                one big buffer, no allocation per frame), for the comparison
# Both print one summary line: "RING frames=N bytes=B tokens=T errors=E ns=NS".

comptime RING_HEADER = 4096
comptime RING_MAGIC = 0x474E495253495249  # "IRISRING", little endian


def addr_ptr(addr: Int) -> UnsafePointer[UInt8, MutAnyOrigin]:
    return UnsafePointer[UInt8, MutAnyOrigin](unsafe_from_address=addr)


def usleep(us: Int):
    _ = external_call["usleep", Int32](Int32(us))


def run_ring(path: String) raises -> Int:
    var fd = Int32(-1)
    var size = 0
    for _ in range(10000):
        fd = external_call["openat", Int32](Int32(-100), path.unsafe_ptr(), Int32(2))
        if fd >= 0:
            size = Int(external_call["lseek64", Int](fd, Int(0), Int32(2)))
            if size > RING_HEADER:
                break
            fd = Int32(-1)
        usleep(1000)
    if fd < 0:
        print("RING error: no ring file at", path)
        return 1
    var cap = size - RING_HEADER
    var addr = external_call["mmap64", Int](Int(0), size, Int32(3), Int32(1), fd, Int(0))
    if addr == -1:
        print("RING error: mmap failed")
        return 1
    var base = addr_ptr(addr)
    var magic_p = base.bitcast[UInt64]()
    var head_p = (base + 64).bitcast[UInt64]()
    var tail_p = (base + 128).bitcast[UInt64]()
    var closed_p = (base + 192).bitcast[UInt32]()
    var waited = 0
    while Atomic.load(magic_p) != UInt64(RING_MAGIC) and waited < 10000:
        usleep(1000)
        waited += 1
    if Atomic.load(magic_p) != UInt64(RING_MAGIC):
        print("RING error: no magic")
        return 1
    var mask = cap - 1
    var data = addr + RING_HEADER
    var tail = 0
    var frames = 0
    var bytes = 0
    var tokens = 0
    var errors = 0
    var expect = -1
    var idle = 0
    var t = Tokens()
    var t0 = now_ns()
    while True:
        var head = Int(Atomic.load(head_p))
        if tail == head:
            if Int(Atomic.load(closed_p)) != 0:
                # the producer closed: one more look at head, frames written before the close
                head = Int(Atomic.load(head_p))
                if tail == head:
                    break
            else:
                idle += 1
                if idle > 20000:
                    usleep(50)
                elif idle > 2000:
                    _ = external_call["sched_yield", Int32]()
                continue
        idle = 0
        while tail < head:
            var p = addr_ptr(data + (tail & mask))
            var length = Int(p.bitcast[UInt32]().load())
            var tag = Int((p + 4).bitcast[UInt32]().load())
            if tag == 1:
                tail += 8 + length
                continue
            var span = Span[UInt8, MutAnyOrigin](unsafe_ptr=p + 8, length=length)
            var f = Frame()
            var rc = parse_frame(span, 0, length, t, f)
            if rc != 0 or (expect >= 0 and f.id != expect):
                errors += 1
            expect = f.id + 1
            frames += 1
            bytes += length
            tokens += t.count()
            tail += 8 + ((length + 7) // 8) * 8
        Atomic.store(tail_p, UInt64(tail))
    var ns = now_ns() - t0
    print("RING frames=" + String(frames) + " bytes=" + String(bytes) + " tokens=" + String(tokens) + " errors=" + String(errors) + " ns=" + String(ns))
    return 0


def anon_map(size: Int) -> Int:
    # private anonymous memory (PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS)
    return external_call["mmap64", Int](Int(0), size, Int32(3), Int32(0x22), Int32(-1), Int(0))


def copy_bytes(dst: Int, src: Int, n: Int):
    # forward copy; dst is below src when the ranges overlap
    var d = addr_ptr(dst)
    var s = addr_ptr(src)
    for i in range(n):
        d[i] = s[i]


def run_pipe() raises -> Int:
    var capb = 1 << 20
    var addr = anon_map(capb)
    var have = 0
    var frames = 0
    var bytes = 0
    var tokens = 0
    var errors = 0
    var expect = -1
    var moved = 0
    var t = Tokens()
    var t0 = now_ns()
    while True:
        var n = Int(external_call["__read", Int](Int32(0), addr_ptr(addr + have), capb - have))
        if n <= 0:
            break
        have += n
        var at = 0
        while have - at >= 4:
            var q = addr_ptr(addr + at)
            var flen = Int(q[0]) | (Int(q[1]) << 8) | (Int(q[2]) << 16) | (Int(q[3]) << 24)
            if flen + 4 > capb:
                var bigger = anon_map(flen + 4 + 65536)
                copy_bytes(bigger, addr, have)
                addr = bigger
                capb = flen + 4 + 65536
                break
            if have - at < 4 + flen:
                break
            var span = Span[UInt8, MutAnyOrigin](unsafe_ptr=addr_ptr(addr + at + 4), length=flen)
            var f = Frame()
            var rc = parse_frame(span, 0, flen, t, f)
            if rc != 0 or (expect >= 0 and f.id != expect):
                errors += 1
            expect = f.id + 1
            frames += 1
            bytes += flen
            tokens += t.count()
            at += 4 + flen
        if at > 0 and at < have:
            copy_bytes(addr, addr + at, have - at)
            moved += have - at
        have -= at
    var ns = now_ns() - t0
    print("PIPE frames=" + String(frames) + " bytes=" + String(bytes) + " tokens=" + String(tokens) + " errors=" + String(errors) + " moved=" + String(moved) + " ns=" + String(ns))
    return 0


def main() raises:
    var args = argv()
    var mode = String("test")
    if len(args) > 1:
        mode = String(args[1])
    var arg2 = 0
    if len(args) > 2 and (mode == "bench" or mode == "fuzz"):
        arg2 = Int(String(args[2]))
    var fails = 0
    if mode == "worker":
        fails = run_worker()
    elif mode == "test":
        fails = run_tests()
        if fails == 0:
            print("parser tests: all passed")
        else:
            print("parser tests:", fails, "failed")
    elif mode == "bench":
        fails = run_bench(arg2 if arg2 > 0 else 32)
    elif mode == "fuzz":
        fails = run_fuzz(arg2 if arg2 > 0 else 5)
    elif mode == "ring" and len(args) > 2:
        fails = run_ring(String(args[2]))
    elif mode == "pipe":
        fails = run_pipe()
    else:
        print("usage: engine-parser worker | test | bench [MB] | fuzz [SECONDS] | ring PATH | pipe")
        fails = 2
    if fails > 0:
        exit(1)
