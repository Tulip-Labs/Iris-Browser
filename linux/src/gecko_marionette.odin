// A Marionette client: the control plane to Firefox or Zen.
//
// Marionette is Gecko's remote control (the protocol behind geckodriver):
// TCP on 127.0.0.1, each message is `<length>:<JSON>`, a command is
// `[0, id, "Name", {params}]` and its answer `[1, id, error, result]`. The
// server sends `{"applicationType":"gecko","marionetteProtocol":3}` first.
// Iris runs scripts in the browser's own (chrome) context, where gBrowser
// is: that lists, opens, selects and closes tabs, navigates, finds, zooms,
// reads downloads. Nothing here blocks: the socket is a GLib source and a
// command's answer comes to its callback.
//
// Marionette has no events: Iris asks (gecko_engine.odin's poll) how the
// tabs are, quickly while something is loading and rarely when nothing is.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sys/linux"


Mn_Reply :: struct {
	ok:      bool,
	/// the answer's "result" (nil on an error); valid inside the callback only
	result:  json.Value,
	error:   string, // e.g. "javascript error"
	message: string,
}

Mn_Done :: proc(r: ^Mn_Reply, data: rawptr)

Mn_Pending :: struct {
	done: Mn_Done,
	data: rawptr,
	name: string, // for the log
	t0:   f64,
}

Marionette :: struct {
	fd:       linux.Fd,
	open:     bool, // greeted
	connected: bool,
	rbuf:     [dynamic]u8,
	wbuf:     [dynamic]u8,
	next_id:  int,
	pending:  map[int]Mn_Pending,
	source:   u32,
	/// Iris's own account of the traffic (CI prints it)
	sent, received: int,
	/// longest and total round trip of a poll-free command (ms)
	on_close: proc(),
	/// one more for each connection: a callback that reconnected is told apart
	generation: int,
}

/// the largest message Iris takes from the browser (a tab list, a page's text)
MN_FRAME_MAX :: 64 << 20

mn: Marionette

/// connects to 127.0.0.1:port; true when the socket is connected (the greeting
/// follows, and mn.open says so)
mn_connect :: proc(port: int) -> bool {
	if mn.connected do return true
	fd, err := linux.socket(.INET, .STREAM, {.CLOEXEC}, .TCP)
	if err != nil do return false
	addr := linux.Sock_Addr_In{sin_family = .INET, sin_port = u16be(port), sin_addr = {127, 0, 0, 1}}
	if linux.connect(fd, &addr) != nil {
		linux.close(fd)
		return false
	}
	// small messages both ways: no waiting for more before sending
	one := i32(1)
	linux.setsockopt(fd, linux.SOL_TCP, .NODELAY, &one)
	linux.fcntl_setfl(fd, .SETFL, {.NONBLOCK})
	mn.fd = fd
	mn.generation += 1
	mn.connected = true
	mn.open = false
	clear(&mn.rbuf)
	clear(&mn.wbuf)
	mn.source = g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(fd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
		context = main_context
		m := ui_busy_start()
		r := mn_readable(cond)
		ui_busy_stop(.Marionette, m)
		return r ? 1 : 0
	}, nil, nil)
	return true
}

mn_close :: proc() {
	if !mn.connected do return
	g_source_remove(mn.source)
	linux.close(mn.fd)
	mn.connected, mn.open = false, false
	// whoever waits is told: no answer is coming
	ids := make([dynamic]int, context.temp_allocator)
	for id in mn.pending do append(&ids, id)
	for id in ids {
		p := mn.pending[id]
		delete_key(&mn.pending, id)
		if p.done != nil do p.done(&Mn_Reply{error = "closed", message = "the connection to the browser ended"}, p.data)
	}
}

@(private="file") mn_readable :: proc(cond: u32) -> bool {
	buf: [65536]u8
	for {
		n, err := linux.read(mn.fd, buf[:])
		if err == .EAGAIN do break
		if err == .EINTR do continue
		if err != nil || n <= 0 {
			// the browser went away
			mn_close()
			if mn.on_close != nil do mn.on_close()
			return false
		}
		append(&mn.rbuf, ..buf[:n])
		if n < len(buf) do break
	}
	mn_parse()
	return mn.connected
}

@(private="file") mn_parse :: proc() {
	for {
		data := mn.rbuf[:]
		colon := -1
		for c, i in data {
			if c == ':' {
				colon = i
				break
			}
			if c < '0' || c > '9' || i > 12 {
				colon = -2 // not a frame: the stream is lost
				break
			}
		}
		if colon == -2 {
			mn_close()
			return
		}
		if colon < 0 do return
		n := 0
		for c in data[:colon] do n = n * 10 + int(c - '0')
		if n > MN_FRAME_MAX {
			// no answer of Iris's is this large: the stream is lost, and waiting for
			// the rest would only grow the buffer
			gecko_log("marionette: a frame of %d bytes, the connection is dropped", n)
			mn_close()
			if mn.on_close != nil do mn.on_close()
			return
		}
		if len(data) < colon + 1 + n do return
		body := data[colon + 1:colon + 1 + n]
		gen := mn.generation
		mn_message(body)
		// an answer's callback may have closed the connection, or opened a new one
		// (whose buffer is new): this frame is no longer in the buffer then
		if !mn.connected || mn.generation != gen do return
		remove_range(&mn.rbuf, 0, colon + 1 + n)
	}
}

@(private="file") mn_message :: proc(body: []u8) {
	mn.received += 1
	v, err := json.parse(body, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if err != .None {
		gecko_log("marionette: unreadable message (%v)", err)
		return
	}
	#partial switch x in v {
	case json.Object:
		// the greeting
		if _, ok := x["marionetteProtocol"]; ok {
			mn.open = true
			gecko_log("marionette: greeting %s", string(body))
			gecko_marionette_open()
		}
	case json.Array:
		if len(x) < 4 do return
		kind, ok1 := x[0].(json.Integer)
		id, ok2 := x[1].(json.Integer)
		if !ok1 || !ok2 || kind != 1 do return
		p, found := mn.pending[int(id)]
		if !found do return
		delete_key(&mn.pending, int(id))
		r := Mn_Reply{ok = true}
		if e, isobj := x[2].(json.Object); isobj {
			r.ok = false
			if s, k := e["error"].(json.String); k do r.error = s
			if s, k := e["message"].(json.String); k do r.message = s
		} else {
			r.result = x[3]
		}
		if !r.ok do gecko_log("marionette: %s failed: %s: %s", p.name, r.error, r.message)
		if p.done != nil do p.done(&r, p.data)
	}
}

/// a command; params is JSON text ("{}" when it has none)
mn_command :: proc(name, params: string, done: Mn_Done = nil, data: rawptr = nil) {
	if !mn.connected {
		if done != nil do done(&Mn_Reply{error = "closed", message = "no connection to the browser"}, data)
		return
	}
	mn.next_id += 1
	id := mn.next_id
	body := fmt.tprintf(`[0,%d,"%s",%s]`, id, name, params)
	frame := fmt.tprintf("%d:%s", len(body), body)
	append(&mn.wbuf, ..transmute([]u8)frame)
	mn.pending[id] = {done = done, data = data, name = name, t0 = now_s()}
	mn.sent += 1
	mn_flush()
}

@(private="file") mn_flush :: proc() {
	for len(mn.wbuf) > 0 {
		n, err := linux.write(mn.fd, mn.wbuf[:])
		if err == .EINTR do continue
		if err == .EAGAIN {
			// a full socket buffer: the rest goes a moment later
			after(10, proc(_: rawptr) { if mn.connected do mn_flush() }, nil)
			return
		}
		if err != nil || n <= 0 {
			mn_close()
			return
		}
		remove_range(&mn.wbuf, 0, n)
	}
}

/// waits up to ms for the answer to command id, reading the socket here: for
/// the moments the main loop does not run (the engine's stop). The answer's
/// callback runs as it would from the loop. False when none came in time.
mn_wait :: proc(id: int, ms: int) -> bool {
	deadline := mono_s() + f64(ms) / 1000
	for {
		if !mn.connected || id not_in mn.pending do break
		left := deadline - mono_s()
		if left <= 0 do return false
		fds := [1]linux.Poll_Fd{{fd = mn.fd, events = {.IN}}}
		n, err := linux.poll(fds[:], i32(left * 1000) + 1)
		if err == .EINTR do continue
		if err != nil do return false
		if n > 0 && !mn_readable(0) do break
	}
	return id not_in mn.pending
}

/// a script in the browser's chrome (or, after a context switch, content)
/// with arguments (JSON array text); what it returns is the reply's
/// result.value
mn_script :: proc(js: string, args: string, done: Mn_Done = nil, data: rawptr = nil, async := false) {
	params := fmt.tprintf(`{{"script":%s,"args":%s,"newSandbox":true}}`, json_str(js, context.temp_allocator), args)
	mn_command(async ? "WebDriver:ExecuteAsyncScript" : "WebDriver:ExecuteScript", params, done, data)
}

/// the value a script returned (a string, when it returned JSON.stringify)
mn_value :: proc(r: ^Mn_Reply) -> json.Value {
	if !r.ok do return nil
	if o, ok := r.result.(json.Object); ok {
		if v, has := o["value"]; has do return v
	}
	return nil
}

mn_string :: proc(r: ^Mn_Reply) -> string {
	if s, ok := mn_value(r).(json.String); ok do return s
	return ""
}

/// a JSON number or string in an object, whatever it is
jv_str :: proc(o: json.Object, key: string) -> string {
	if s, ok := o[key].(json.String); ok do return s
	return ""
}

jv_int :: proc(o: json.Object, key: string) -> int {
	#partial switch n in o[key] {
	case json.Integer: return int(n)
	case json.Float: return int(n)
	case json.String:
		v := 0
		for c in transmute([]u8)n {
			if c < '0' || c > '9' do break
			v = v * 10 + int(c - '0')
		}
		return v
	}
	return 0
}

jv_f64 :: proc(o: json.Object, key: string) -> f64 {
	#partial switch n in o[key] {
	case json.Integer: return f64(n)
	case json.Float: return n
	}
	return 0
}

jv_bool :: proc(o: json.Object, key: string) -> bool {
	#partial switch n in o[key] {
	case json.Boolean: return n
	case json.Integer: return n != 0
	}
	return false
}

