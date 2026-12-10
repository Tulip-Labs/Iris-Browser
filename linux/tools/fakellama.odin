// A stand-in for llama-server, to test how Iris starts, uses and ends it
// (linux/src/fg_server.odin) without the model: it takes the same options,
// listens on the unix socket named by --host, answers GET /health, and
// answers POST /completion with a fixed call (or, if the prompt asks to
// "slow", after a delay). Not shipped; the tests build it.
package main

import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:time"

main :: proc() {
	sock := ""
	for i in 1 ..< len(os.args) do if os.args[i] == "--host" && i + 1 < len(os.args) do sock = os.args[i + 1]
	if len(sock) == 0 do os.exit(2)
	fd, err := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, {})
	if err != .NONE do os.exit(3)
	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	copy(addr.sun_path[:], sock)
	if linux.bind(fd, &addr) != .NONE do os.exit(4)
	if linux.listen(fd, 8) != .NONE do os.exit(5)
	// like the real one, a moment to load before it answers /health
	time.sleep(200 * time.Millisecond)
	for {
		c, aerr := linux.accept(fd, (^linux.Sock_Addr_Un)(nil))
		if aerr != .NONE do continue
		buf: [65536]u8
		got := 0
		for {
			n, rerr := linux.recv(c, buf[got:], {})
			if rerr != .NONE || n <= 0 do break
			got += n
			s := string(buf[:got])
			if h := strings.index(s, "\r\n\r\n"); h >= 0 {
				// the body is there when its length is
				want := 0
				if i := strings.index(s[:h], "Content-Length: "); i >= 0 {
					for ch in s[i + 16:h] {
						if ch < '0' || ch > '9' do break
						want = want * 10 + int(ch - '0')
					}
				}
				if got >= h + 4 + want do break
			}
		}
		req := string(buf[:got])
		reply: string
		switch {
		case strings.has_prefix(req, "GET /health"):
			reply = "{\"status\":\"ok\"}"
		case strings.contains(req, "slow"):
			time.sleep(30 * time.Second)
			reply = "{}"
		case:
			reply = "{\"content\":\"<start_function_call>call:reload_page{}<end_function_call>\",\"timings\":{\"prompt_n\":10,\"cache_n\":5,\"prompt_ms\":1.5,\"predicted_n\":4,\"predicted_ms\":2.5}}"
		}
		out := strings.concatenate({"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ", itoa(len(reply)), "\r\nConnection: close\r\n\r\n", reply})
		linux.send(c, transmute([]u8)out, {.NOSIGNAL})
		linux.close(c)
	}
}

itoa :: proc(n: int) -> string {
	if n == 0 do return "0"
	b: [20]u8
	i := len(b)
	x := n
	for x > 0 {
		i -= 1
		b[i] = u8('0' + x % 10)
		x /= 10
	}
	return strings.clone(string(b[i:]))
}
