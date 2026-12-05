// A DevTools Protocol client of Iris's own, over Chromium's --remote-debugging-pipe.
//
// The pipe: Chromium reads Iris's messages on its file descriptor 3 and writes
// its own on 4. A message is one JSON object followed by a NUL byte. It is a pair
// of anonymous pipes between two processes: no port, nothing for another
// program of the user to connect to, no WebSocket handshake, no HTTP.
//
// One pipe drives every tab. Targets are attached with "flatten": every command
// and event of a tab carries its sessionId, so there is one reader and one
// writer however many tabs there are.
//
// Cost, on purpose small:
//   - reading is a source of GLib's loop on the pipe: the thread sleeps until
//     Chromium says something, and wakes for nothing else
//   - commands made in one turn of the loop are written with one write() (the
//     flush is an idle callback that runs once, then is gone)
//   - a message is looked at once, by the scanner (chromium_cdp_scan.odin),
//     which allocates nothing; the events that need more than their method and
//     a few fields go through core:encoding/json on the temporary allocator
//   - a command's answer reaches its callback with the result's text, which
//     the callback reads with the same scanner (cdp_result_* helpers)
package iris

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:sys/linux"

G_IO_OUT :: u32(4)

/// a command's answer
Cdp_Reply :: struct {
	ok:      bool,
	/// the result object's text (valid inside the callback only)
	result:  string,
	code:    int,
	message: string,
}

Cdp_Done :: proc(r: ^Cdp_Reply, data: rawptr)

Cdp_Pending :: struct {
	done:   Cdp_Done,
	data:   rawptr,
	method: string, // a literal of the caller's, never freed
	t0:     f64,
}

Cdp :: struct {
	rfd, wfd:   linux.Fd, // Iris reads rfd (Chromium's 4) and writes wfd (Chromium's 3)
	open:       bool,
	rbuf:       [dynamic]u8,
	wbuf:       [dynamic]u8,
	next_id:    int,
	pending:    map[int]Cdp_Pending,
	rsrc, wsrc, flush_src: u32,
	generation: int,
	/// what pages and the browser say that nobody asked for
	on_event:   proc(m: ^Cdp_Msg),
	on_close:   proc(),
	// Iris's own account of the traffic (the statistics line, CI)
	sent, received, writes, reads: int,
	bytes_out, bytes_in: int,
	rtt_sum, rtt_max:   f64,
	rtt_n:              int,
}

cdp: Cdp

/// the biggest message Iris takes from Chromium (a screenshot, a PDF, a page's text)
CDP_MESSAGE_MAX :: 256 << 20

/// Iris's ends of the pipes, nonblocking, become sources of the loop
cdp_open :: proc(rfd, wfd: linux.Fd) {
	cdp.rfd, cdp.wfd = rfd, wfd
	linux.fcntl_setfl(rfd, .SETFL, {.NONBLOCK})
	linux.fcntl_setfl(wfd, .SETFL, {.NONBLOCK})
	cdp.open = true
	cdp.generation += 1
	clear(&cdp.rbuf)
	clear(&cdp.wbuf)
	cdp.rsrc = g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(rfd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
		context = main_context
		m := ui_busy_start()
		keep := cdp_readable()
		ui_busy_stop(.Cdp, m)
		if !keep do cdp.rsrc = 0 // returning 0 removes it
		return keep ? 1 : 0
	}, nil, nil)
}

/// the pipes end; whoever waits for an answer is told none is coming
cdp_close :: proc() {
	if !cdp.open do return
	cdp.open = false
	if cdp.rsrc != 0 do g_source_remove(cdp.rsrc)
	if cdp.wsrc != 0 do g_source_remove(cdp.wsrc)
	if cdp.flush_src != 0 do g_source_remove(cdp.flush_src)
	cdp.rsrc, cdp.wsrc, cdp.flush_src = 0, 0, 0
	linux.close(cdp.rfd)
	linux.close(cdp.wfd)
	ids := make([dynamic]int, context.temp_allocator)
	for id in cdp.pending do append(&ids, id)
	for id in ids {
		p := cdp.pending[id]
		delete_key(&cdp.pending, id)
		if p.done != nil do p.done(&Cdp_Reply{message = "the connection to the browser ended"}, p.data)
	}
}

@(private="file") cdp_readable :: proc() -> bool {
	buf: [65536]u8
	gen := cdp.generation
	for {
		n, err := linux.read(cdp.rfd, buf[:])
		if err == .EAGAIN do break
		if err == .EINTR do continue
		if err != nil || n <= 0 {
			// Chromium went away (it ended, or crashed)
			cdp_close()
			if cdp.on_close != nil do cdp.on_close()
			return false
		}
		cdp.reads += 1
		cdp.bytes_in += n
		append(&cdp.rbuf, ..buf[:n])
		if len(cdp.rbuf) > CDP_MESSAGE_MAX {
			engine_log("cdp: a message over %d bytes, the connection is dropped", CDP_MESSAGE_MAX)
			cdp_close()
			if cdp.on_close != nil do cdp.on_close()
			return false
		}
		if n < len(buf) do break
	}
	cdp_parse(gen)
	return cdp.open && cdp.generation == gen
}

/// every complete message in the buffer, in order; the rest stays for the next read
@(private="file") cdp_parse :: proc(gen: int) {
	start := 0
	for {
		data := cdp.rbuf[start:]
		end := -1
		for c, i in data do if c == 0 {
			end = i
			break
		}
		if end < 0 do break
		msg := string(data[:end])
		cdp_message(msg)
		// a callback may have closed the connection (or opened a new one, whose buffer is new)
		if !cdp.open || cdp.generation != gen do return
		start += end + 1
	}
	if start > 0 do remove_range(&cdp.rbuf, 0, start)
}

@(private="file") cdp_message :: proc(s: string) {
	cdp.received += 1
	m, ok := cdp_scan(s)
	if !ok {
		engine_log("cdp: a message that is not one (%d bytes)", len(s))
		return
	}
	if m.has_id {
		p, found := cdp.pending[m.id]
		if !found do return
		delete_key(&cdp.pending, m.id)
		rtt := (now_s() - p.t0) * 1000
		cdp.rtt_sum += rtt
		cdp.rtt_max = max(cdp.rtt_max, rtt)
		cdp.rtt_n += 1
		r := Cdp_Reply{ok = len(m.error) == 0, result = m.result}
		if !r.ok {
			r.code = jget_int(m.error, "code")
			r.message = jget_string(m.error, "message")
			engine_log("cdp: %s failed: %d %s", p.method, r.code, r.message)
		}
		if p.done != nil do p.done(&r, p.data)
		return
	}
	if cdp.on_event != nil do cdp.on_event(&m)
}

/// a command. session is a target's flat session ("" for the browser itself); params is
/// the JSON of the parameters object ("" for none). done, when given, gets the answer.
/// Returns the command's number. Nothing is written yet: the flush follows this turn.
cdp_send :: proc(session, method, params: string, done: Cdp_Done = nil, data: rawptr = nil) -> int {
	if !cdp.open {
		if done != nil do done(&Cdp_Reply{message = "no connection to the browser"}, data)
		return 0
	}
	cdp.next_id += 1
	id := cdp.next_id
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"id":%d,"method":"%s"`, id, method)
	if len(params) > 0 do fmt.sbprintf(&b, `,"params":%s`, params)
	if len(session) > 0 do fmt.sbprintf(&b, `,"sessionId":"%s"`, session)
	strings.write_string(&b, "}")
	append(&cdp.wbuf, ..transmute([]u8)strings.to_string(b))
	append(&cdp.wbuf, 0)
	cdp.pending[id] = {done = done, data = data, method = method, t0 = now_s()}
	cdp.sent += 1
	cdp_flush_soon()
	return id
}

/// a command nobody waits for the answer to (an error is logged all the same)
cdp_fire :: proc(session, method, params: string) {
	cdp_send(session, method, params)
}

@(private="file") cdp_flush_soon :: proc() {
	if cdp.flush_src != 0 || cdp.wsrc != 0 do return
	cdp.flush_src = g_idle_add_full(G_PRIORITY_DEFAULT, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		cdp.flush_src = 0
		cdp_flush()
		return 0
	}, nil, nil)
}

/// everything queued, in one write when the pipe takes it; the rest when it can
cdp_flush :: proc() {
	for cdp.open && len(cdp.wbuf) > 0 {
		n, err := linux.write(cdp.wfd, cdp.wbuf[:])
		if err == .EINTR do continue
		if err == .EAGAIN {
			// a full pipe (a big message, a slow Chromium): the loop says when it can take more
			if cdp.wsrc == 0 {
				cdp.wsrc = g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(cdp.wfd), G_IO_OUT | G_IO_ERR | G_IO_HUP, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
					context = main_context
					cdp.wsrc = 0
					cdp_flush()
					return 0
				}, nil, nil)
			}
			return
		}
		if err != nil || n <= 0 {
			cdp_close()
			if cdp.on_close != nil do cdp.on_close()
			return
		}
		cdp.writes += 1
		cdp.bytes_out += n
		remove_range(&cdp.wbuf, 0, n)
	}
}

/// waits up to ms for the answer to command id, reading the pipe here: for the
/// moments the loop does not run (the engine's stop). The answer's callback runs
/// as it would from the loop. False when none came in time.
cdp_wait :: proc(id: int, ms: int) -> bool {
	cdp_flush()
	deadline := mono_s() + f64(ms) / 1000
	for {
		if !cdp.open || id not_in cdp.pending do break
		left := deadline - mono_s()
		if left <= 0 do return false
		fds := [1]linux.Poll_Fd{{fd = cdp.rfd, events = {.IN}}}
		n, err := linux.poll(fds[:], i32(left * 1000) + 1)
		if err == .EINTR do continue
		if err != nil do return false
		if n > 0 && !cdp_readable() do break
	}
	return id not_in cdp.pending
}

// ---------------------------------------------------------------- reading what the answers hold

cdp_r_str :: proc(r: ^Cdp_Reply, key: string) -> string {
	return jget_string(r.result, key)
}

cdp_r_int :: proc(r: ^Cdp_Reply, key: string) -> int {
	return jget_int(r.result, key)
}

cdp_r_bool :: proc(r: ^Cdp_Reply, key: string) -> bool {
	return jget_bool(r.result, key)
}

/// the answer as a tree (for the ones that are not a few fields: a list of targets)
cdp_r_tree :: proc(r: ^Cdp_Reply) -> json.Value {
	if len(r.result) == 0 do return nil
	v, err := json.parse(transmute([]u8)r.result, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if err != .None do return nil
	return v
}

/// a JSON number or string in an object of a tree
jv_str :: proc(o: json.Object, key: string) -> string {
	if s, ok := o[key].(json.String); ok do return s
	return ""
}

jv_int :: proc(o: json.Object, key: string) -> int {
	#partial switch n in o[key] {
	case json.Integer: return int(n)
	case json.Float: return int(n)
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

/// for the statistics line: what the pipe cost in the second, then forgotten
cdp_take :: proc() -> string {
	s := fmt.tprintf(" cdp_cmds=%d cdp_events_in=%d cdp_writes=%d cdp_reads=%d cdp_kb_out=%d cdp_kb_in=%d cdp_rtt_ms_avg=%.2f cdp_rtt_ms_max=%.1f",
		cdp.sent, cdp.received, cdp.writes, cdp.reads, cdp.bytes_out >> 10, cdp.bytes_in >> 10, cdp.rtt_n > 0 ? cdp.rtt_sum / f64(cdp.rtt_n) : 0, cdp.rtt_max)
	cdp.sent, cdp.received, cdp.writes, cdp.reads, cdp.bytes_out, cdp.bytes_in = 0, 0, 0, 0, 0, 0
	cdp.rtt_sum, cdp.rtt_max, cdp.rtt_n = 0, 0, 0
	return s
}
