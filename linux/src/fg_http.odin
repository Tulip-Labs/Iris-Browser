// A small HTTP/1.1 client for the model's own server (llama-server), over a
// unix socket (or 127.0.0.1): one request, one response, the connection
// closed. No library: sockets by system call, and the parts that read the
// response are plain functions on bytes so they are tested without a socket.
//
// Every wait has a timeout (poll), every read is bounded (FG_HTTP_MAX), so a
// server that hangs or writes on and on costs at most the time limit.
package iris

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:testing"

/// the most a response may hold: a planner answer is a line or two
FG_HTTP_MAX :: 256 * 1024

Fg_Endpoint :: struct {
	path: string, // a unix socket's path; "" for TCP
	port: u16, // 127.0.0.1:port when path is empty
}

Fg_Http_Response :: struct {
	status: int,
	body:   string,
}

@(private="file") ms_now :: proc() -> f64 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return f64(ts.time_sec) * 1000 + f64(ts.time_nsec) / 1e6
}

@(private="file") connect_to :: proc(ep: Fg_Endpoint) -> (fd: linux.Fd, ok: bool) {
	if len(ep.path) > 0 {
		if len(ep.path) >= 107 do return
		s, err := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, {})
		if err != .NONE do return
		addr := linux.Sock_Addr_Un{sun_family = .UNIX}
		copy(addr.sun_path[:], ep.path)
		if linux.connect(s, &addr) != .NONE {
			linux.close(s)
			return
		}
		return s, true
	}
	s, err := linux.socket(.INET, .STREAM, {.CLOEXEC}, {})
	if err != .NONE do return
	addr := linux.Sock_Addr_In{sin_family = .INET, sin_port = u16be(ep.port), sin_addr = {127, 0, 0, 1}}
	if linux.connect(s, &addr) != .NONE {
		linux.close(s)
		return
	}
	return s, true
}

/// waits until the socket can be read or written (or the time is up)
@(private="file") wait_fd :: proc(fd: linux.Fd, events: linux.Fd_Poll_Events, ms: f64) -> bool {
	if ms <= 0 do return false
	p := [1]linux.Poll_Fd{{fd = fd, events = events}}
	n, err := linux.poll(p[:], i32(ms))
	return err == .NONE && n > 0
}

/// one request; false if it could not be sent, or no whole response came before the time limit
fg_http :: proc(ep: Fg_Endpoint, method, path, body: string, limit_ms: f64) -> (r: Fg_Http_Response, ok: bool) {
	t0 := ms_now()
	fd, connected := connect_to(ep)
	if !connected do return
	defer linux.close(fd)
	req := fmt.tprintf("%s %s HTTP/1.1\r\nHost: iris\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", method, path, len(body), body)
	data := transmute([]u8)req
	for len(data) > 0 {
		if !wait_fd(fd, {.OUT}, limit_ms - (ms_now() - t0)) do return
		n, err := linux.send(fd, data, {.NOSIGNAL})
		if err != .NONE || n <= 0 do return
		data = data[n:]
	}
	buf := make([dynamic]u8, context.temp_allocator)
	chunk: [8192]u8
	for {
		if _, done := fg_http_parse(buf[:]); done do break
		if !wait_fd(fd, {.IN}, limit_ms - (ms_now() - t0)) do return
		n, err := linux.recv(fd, chunk[:], {})
		if err != .NONE do return
		if n == 0 do break // the server closed: what came is all of it
		append(&buf, ..chunk[:n])
		if len(buf) > FG_HTTP_MAX do return
	}
	resp, whole := fg_http_parse(buf[:], true)
	return resp, whole
}

/// the response in the bytes so far: its status and body, and whether it is whole
/// (content-length reached, or the last chunk read; at_eof says the connection ended)
fg_http_parse :: proc(b: []u8, at_eof := false) -> (r: Fg_Http_Response, whole: bool) {
	s := string(b)
	end := strings.index(s, "\r\n\r\n")
	if end < 0 do return
	head := s[:end]
	rest := s[end + 4:]
	line_end := strings.index(head, "\r\n")
	first := line_end >= 0 ? head[:line_end] : head
	parts := strings.split(first, " ", context.temp_allocator)
	if len(parts) < 2 do return
	code, _ := strconv.parse_int(parts[1])
	r.status = code
	lh := strings.to_lower(head, context.temp_allocator)
	if strings.contains(lh, "transfer-encoding: chunked") {
		body, done := fg_chunked(rest)
		r.body = body
		return r, done
	}
	if i := strings.index(lh, "content-length:"); i >= 0 {
		v := lh[i + len("content-length:"):]
		if e := strings.index(v, "\r\n"); e >= 0 do v = v[:e]
		n, ok := strconv.parse_int(strings.trim_space(v))
		if !ok || n < 0 do return
		if len(rest) >= n {
			r.body = rest[:n]
			return r, true
		}
		r.body = rest
		return r, false
	}
	// no length: the body runs to the end of the connection
	r.body = rest
	return r, at_eof
}

/// a chunked body, decoded; whole when the zero chunk has been read
fg_chunked :: proc(s: string) -> (body: string, whole: bool) {
	out := strings.builder_make(context.temp_allocator)
	rest := s
	for {
		e := strings.index(rest, "\r\n")
		if e < 0 do return strings.to_string(out), false
		size_s := strings.trim_space(rest[:e])
		if semi := strings.index_byte(size_s, ';'); semi >= 0 do size_s = size_s[:semi]
		n, ok := strconv.parse_int(size_s, 16)
		if !ok || n < 0 do return strings.to_string(out), false
		rest = rest[e + 2:]
		if n == 0 do return strings.to_string(out), true
		if len(rest) < n + 2 do return strings.to_string(out), false
		strings.write_string(&out, rest[:n])
		rest = rest[n + 2:]
	}
}

@(test) test_fg_http_parse :: proc(t: ^testing.T) {
	r, whole := fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"))
	testing.expect(t, whole && r.status == 200 && r.body == "hello")
	// not whole until all of it came
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhel"))
	testing.expect(t, !whole && r.body == "hel")
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 503 Service Unavailable\r\nContent-Length: 2\r\n\r\n{}"))
	testing.expect(t, whole && r.status == 503)
	// chunked
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"))
	testing.expect(t, whole && r.body == "hello world")
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n wor"))
	testing.expect(t, !whole)
	// no length: whole at the end of the connection only
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\n\r\nabc"))
	testing.expect(t, !whole)
	r, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\n\r\nabc"), true)
	testing.expect(t, whole && r.body == "abc")
	// garbage and a lie of a length
	_, whole = fg_http_parse(transmute([]u8)string("nonsense"))
	testing.expect(t, !whole)
	_, whole = fg_http_parse(transmute([]u8)string("HTTP/1.1 200 OK\r\nContent-Length: -4\r\n\r\nabc"))
	testing.expect(t, !whole)
}

/// the unix socket round trip, against a server made here (a thread that answers once)
@(test) test_fg_http_round_trip :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/iris-fg-http-%d.sock", linux.getpid())
	lfd, err := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, {})
	if err != .NONE { testing.expect(t, false, "no socket"); return }
	defer linux.close(lfd)
	defer linux.unlink(strings.clone_to_cstring(path, context.temp_allocator))
	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	copy(addr.sun_path[:], path)
	testing.expect(t, linux.bind(lfd, &addr) == .NONE)
	testing.expect(t, linux.listen(lfd, 1) == .NONE)
	// a client first: the connection waits in the queue until accept
	got: Fg_Http_Response
	ok: bool
	got, ok = fg_http_pre_accept(path, lfd)
	testing.expect(t, ok && got.status == 200 && got.body == "{\"content\":\"hi\"}", got.body)
}

/// connects, then accepts on the same thread and answers (the kernel queues the connection)
@(private="file") fg_http_pre_accept :: proc(path: string, lfd: linux.Fd) -> (Fg_Http_Response, bool) {
	// the request is small: it fits the socket's buffer, so send before the server reads
	c, ok := connect_to(Fg_Endpoint{path = path})
	if !ok do return {}, false
	defer linux.close(c)
	req := "POST /completion HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}"
	linux.send(c, transmute([]u8)req, {})
	cfd, aerr := linux.accept(lfd, (^linux.Sock_Addr_Un)(nil))
	if aerr != .NONE do return {}, false
	buf: [1024]u8
	linux.recv(cfd, buf[:], {})
	reply := "HTTP/1.1 200 OK\r\nContent-Length: 16\r\n\r\n{\"content\":\"hi\"}"
	linux.send(cfd, transmute([]u8)reply, {})
	linux.close(cfd)
	data := make([dynamic]u8, context.temp_allocator)
	chunk: [512]u8
	for {
		n, rerr := linux.recv(c, chunk[:], {})
		if rerr != .NONE || n <= 0 do break
		append(&data, ..chunk[:n])
	}
	return fg_http_parse(data[:], true)
}

