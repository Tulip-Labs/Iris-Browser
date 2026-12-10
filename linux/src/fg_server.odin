// The model, kept warm: one llama-server child process on a unix socket, started
// at the first plan, answering every plan after it from the same loaded weights
// and the same key-value cache (the start of the prompt is not worked out
// again), and ended when it has had nothing to do for FG_IDLE_S seconds.
//
// Invariants, each with the thing that keeps it:
//   * no process is left behind. The child asks the kernel to kill it when
//     its parent thread dies (PR_SET_PDEATHSIG), which holds for kill -9 of
//     Iris; and the thread that forks it is one that lives as long as Iris
//     (the owner thread below), because the signal follows the forking
//     THREAD, not the process.
//   * nothing runs when idle. An idle server waits in poll(); Iris's owner
//     thread sleeps on a condition (a 5 second timeout while a server is up,
//     none when it is not).
//   * nothing loads until first use, and it is unloaded after idle.
//   * every wait ends: starting (FG_START_MS), a request (FG_REQUEST_MS),
//     stopping (SIGTERM, then SIGKILL).
package iris

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:testing"
import "core:thread"
import "core:time"

FG_START_MS :: 40_000.0
FG_REQUEST_MS :: 20_000.0
FG_IDLE_S_DEFAULT :: 120

Fg_State :: enum u8 { Off, Starting, Ready, Stopping, Failed }

@(private="file") srv: struct {
	mu:        sync.Mutex,
	cond:      sync.Cond, // the owner waits on it
	ready:     sync.Cond, // requests wait on it for the server
	req:       sync.Mutex, // one request at a time (the server has one slot)
	state:     Fg_State,
	pid:       linux.Pid,
	sock:      string,
	err:       string,
	failed_at: f64, // when it failed (ms), so it is not retried at once
	last_use:  f64,
	want_stop: bool,
	owner:     ^thread.Thread,
	started:   bool, // the owner thread exists
	starts:    int,
}

ms_mono :: proc() -> f64 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return f64(ts.time_sec) * 1000 + f64(ts.time_nsec) / 1e6
}

fg_idle_seconds :: proc() -> int {
	if v := env("IRIS_FG_IDLE_S"); len(v) > 0 {
		n := 0
		for c in v do if c >= '0' && c <= '9' do n = n * 10 + int(c - '0')
		if n > 0 do return n
	}
	return FG_IDLE_S_DEFAULT
}

/// where llama-server is: IRIS_LLAMA_SERVER, else the one the installer put in the data folder, else PATH
fg_server_bin :: proc() -> string {
	if p := env("IRIS_LLAMA_SERVER"); len(p) > 0 do return p
	if p := fg_llama_dir(); len(p) > 0 {
		f := join({p, "llama-server"}, context.temp_allocator)
		if os.exists(f) do return f
	}
	for dir in strings.split(env("PATH"), ":", context.temp_allocator) {
		if len(dir) == 0 do continue
		f := join({dir, "llama-server"}, context.temp_allocator)
		if os.exists(f) do return f
	}
	return ""
}

/// the folder the installer unpacks llama.cpp into: $DATA/models/llama.cpp/<tag>/, found through the "current" file
fg_llama_dir :: proc() -> string {
	root := join({data_dir(), "models", "llama.cpp"}, context.temp_allocator)
	if tag, ok := read_file(join({root, "current"}, context.temp_allocator), context.temp_allocator); ok {
		t := strings.trim_space(string(tag))
		if len(t) > 0 && !strings.contains(t, "/") && !strings.contains(t, "..") do return join({root, t}, context.temp_allocator)
	}
	return ""
}

/// the program is a file we can run
@(private="file") runnable :: proc(path: string) -> bool {
	return len(path) > 0 && os.exists(path)
}

@(private="file") sock_path :: proc() -> string {
	run := env("XDG_RUNTIME_DIR")
	if len(run) == 0 || !os.exists(run) do run = "/tmp"
	return fmt.aprintf("%s/iris-fg-%d-%d.sock", run, int(linux.getuid()), int(linux.getpid()))
}

@(private="file") log_path :: proc() -> string {
	dir := join({cache_dir(), "fgemma"}, context.temp_allocator)
	_ = os.make_directory_all(dir)
	return join({dir, "server.log"}, context.temp_allocator)
}

@(private="file") tail_of_log :: proc() -> string {
	data, ok := read_file(log_path(), context.temp_allocator)
	if !ok do return ""
	s := strings.trim_space(string(data))
	if len(s) > 400 do s = s[len(s) - 400:]
	return s
}

/// forks the server; the caller is the owner thread. Returns the child's pid.
@(private="file") spawn_server :: proc(bin, model, sock: string) -> (pid: linux.Pid, ok: bool) {
	threads := 4
	if v := env("IRIS_FG_THREADS"); len(v) > 0 {
		n := 0
		for c in v do if c >= '0' && c <= '9' do n = n * 10 + int(c - '0')
		if n > 0 do threads = n
	}
	// the micro-batch sets the size of the work buffers (the 262k-token output layer makes them large)
	ub := "128"
	if v := env("IRIS_FG_UB"); len(v) > 0 do ub = v
	args := [?]string{bin, "-m", model, "--host", sock, "--port", "0", "-c", "2048", "-np", "1", "-b", "512", "-ub", ub, "-t", fmt.tprintf("%d", threads), "--special", "--no-webui"}
	argv := make([dynamic]cstring, context.temp_allocator)
	for a in args do append(&argv, strings.clone_to_cstring(a, context.temp_allocator))
	// extra arguments for the server, for the speed experiments (IRIS_FG_ARGS="--no-repack")
	for a in strings.fields(env("IRIS_FG_ARGS"), context.temp_allocator) do append(&argv, strings.clone_to_cstring(a, context.temp_allocator))
	append(&argv, nil)
	envp := make([dynamic]cstring, context.temp_allocator)
	vars, _ := os.environ(context.temp_allocator)
	libdir := fg_llama_dir()
	for v in vars {
		if strings.has_prefix(v, "LD_LIBRARY_PATH=") do continue
		append(&envp, strings.clone_to_cstring(v, context.temp_allocator))
	}
	// the release's own shared libraries sit beside the program
	dir := bin
	if i := strings.last_index_byte(bin, '/'); i >= 0 do dir = bin[:i]
	if len(libdir) > 0 do dir = libdir
	append(&envp, strings.clone_to_cstring(fmt.tprintf("LD_LIBRARY_PATH=%s", dir), context.temp_allocator))
	append(&envp, nil)
	log_c := strings.clone_to_cstring(log_path(), context.temp_allocator)
	bin_c := strings.clone_to_cstring(bin, context.temp_allocator)
	logfd, lerr := linux.open(log_c, {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, {.IRUSR, .IWUSR})
	if lerr != .NONE do logfd = -1
	null_fd, _ := linux.open("/dev/null", {.RDWR, .CLOEXEC}, {})
	parent := linux.getpid()
	child, ferr := linux.fork()
	if ferr != .NONE do return 0, false
	if child == 0 {
		// the child: system calls only, until exec
		_ = linux.prctl(1, 9, 0, 0, 0) // PR_SET_PDEATHSIG, SIGKILL (all four arguments: the wrapper indexes them)
		if linux.getppid() != parent do linux.exit_group(1) // the parent died before the call took effect
		_ = linux.setpriority(.PROCESS, 0, 5)
		_, _ = linux.dup2(null_fd, 0)
		out := logfd >= 0 ? logfd : null_fd
		_, _ = linux.dup2(out, 1)
		_, _ = linux.dup2(out, 2)
		_ = linux.execve(bin_c, raw_data(argv), raw_data(envp))
		linux.exit_group(127)
	}
	if logfd >= 0 do linux.close(logfd)
	linux.close(null_fd)
	return child, true
}

/// the child has ended (and is reaped)
@(private="file") child_gone :: proc(pid: linux.Pid) -> bool {
	status: u32
	r, err := linux.wait4(pid, &status, {.WNOHANG}, nil)
	return err != .NONE || r == pid
}

/// ends the child: SIGTERM, a moment to leave, then SIGKILL; the socket file goes
@(private="file") kill_server :: proc(pid: linux.Pid, sock: string) {
	if pid > 0 {
		_ = linux.kill(pid, .SIGTERM)
		t0 := ms_mono()
		for ms_mono() - t0 < 1500 {
			if child_gone(pid) do break
			time.sleep(20 * time.Millisecond)
		}
		if !child_gone(pid) {
			_ = linux.kill(pid, .SIGKILL)
			status: u32
			_, _ = linux.wait4(pid, &status, {}, nil)
		}
	}
	if len(sock) > 0 do _ = linux.unlink(strings.clone_to_cstring(sock, context.temp_allocator))
}

/// the owner thread: starts the server on request, ends it after idle or on stop
@(private="file") owner_main :: proc() {
	for {
		defer free_all(context.temp_allocator)
		sync.mutex_lock(&srv.mu)
		for srv.state != .Starting && !srv.want_stop {
			if srv.state == .Ready {
				// a server is up: look at it every 5 seconds (or half the idle time, if that is less), no more
				sync.cond_wait_with_timeout(&srv.cond, &srv.mu, time.Duration(clamp(fg_idle_seconds() / 2, 1, 5)) * time.Second)
				if srv.state == .Ready {
					idle := ms_mono() - srv.last_use
					if idle > f64(fg_idle_seconds()) * 1000 || child_gone(srv.pid) do break
				}
			} else {
				sync.cond_wait(&srv.cond, &srv.mu)
			}
		}
		starting, stopping := srv.state == .Starting, srv.want_stop || srv.state == .Ready
		sync.mutex_unlock(&srv.mu)
		if starting {
			start_now()
			continue
		}
		if stopping {
			sync.mutex_lock(&srv.mu)
			pid, sock := srv.pid, srv.sock
			srv.state = .Stopping // requests wait: the server is going, and the next one starts a new one
			sync.mutex_unlock(&srv.mu)
			kill_server(pid, sock)
			sync.mutex_lock(&srv.mu)
			srv.pid, srv.sock, srv.state, srv.want_stop = 0, "", .Off, false
			sync.cond_broadcast(&srv.ready)
			sync.mutex_unlock(&srv.mu)
		}
	}
}

@(private="file") fail :: proc(why: string) {
	sync.mutex_lock(&srv.mu)
	srv.state, srv.err, srv.failed_at = .Failed, strings.clone(why), ms_mono()
	sync.cond_broadcast(&srv.ready)
	sync.mutex_unlock(&srv.mu)
}

@(private="file") start_now :: proc() {
	bin, model := fg_server_bin(), fg_model_path()
	if !runnable(bin) {
		fail("llama-server is not installed")
		return
	}
	if !os.exists(model) {
		fail("the model file is not there")
		return
	}
	sock := sock_path()
	_ = linux.unlink(strings.clone_to_cstring(sock, context.temp_allocator))
	pid, ok := spawn_server(bin, model, sock)
	if !ok {
		fail("could not start llama-server")
		return
	}
	ep := Fg_Endpoint{path = sock}
	t0 := ms_mono()
	for ms_mono() - t0 < FG_START_MS {
		if child_gone(pid) {
			kill_server(0, sock)
			fail(fmt.tprintf("llama-server ended while starting: %s", tail_of_log()))
			return
		}
		if r, up := fg_http(ep, "GET", "/health", "", 1000); up && r.status == 200 {
			sync.mutex_lock(&srv.mu)
			srv.pid, srv.sock, srv.state, srv.last_use = pid, sock, .Ready, ms_mono()
			srv.starts += 1
			sync.cond_broadcast(&srv.ready)
			sync.mutex_unlock(&srv.mu)
			return
		}
		time.sleep(40 * time.Millisecond)
	}
	kill_server(pid, sock)
	fail("llama-server did not come up in time")
}

/// the server is up (starting it if it is not); an empty error means it is
@(private="file") ensure_up :: proc() -> (ep: Fg_Endpoint, err: string) {
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	if !srv.started {
		srv.started = true
		// the owner lives as long as the process: its record is not a test's to track
		context.allocator = runtime.heap_allocator()
		srv.owner = thread.create_and_start(owner_main, runtime.default_context())
	}
	t0 := ms_mono()
	for {
		// a failure is not tried again for 30 seconds
		if srv.state == .Failed {
			if ms_mono() - srv.failed_at < 30_000 do return {}, srv.err
			srv.state = .Off
		}
		if srv.state == .Off {
			srv.state = .Starting
			sync.cond_broadcast(&srv.cond)
		}
		if srv.state == .Ready do break
		left := FG_START_MS + 2000 - (ms_mono() - t0)
		if left <= 0 do return {}, "the model server did not start in time"
		sync.cond_wait_with_timeout(&srv.ready, &srv.mu, time.Duration(left) * time.Millisecond)
	}
	if srv.state != .Ready do return {}, srv.err
	srv.last_use = ms_mono()
	return Fg_Endpoint{path = srv.sock}, ""
}

Fg_Timing :: struct {
	total_ms:     f64, // the request, from here
	prompt_n:     int, // prompt tokens worked out
	cache_n:      int, // prompt tokens found in the cache
	prompt_ms:    f64,
	predicted_n:  int,
	predicted_ms: f64,
	conf_tool:    f64, // probability of the tool name written (product over its tokens); -1 when not given
	conf_min:     f64, // lowest token probability of the first call; -1 when not given
}

@(private="file") Completion_Request :: struct {
	prompt:       string,
	n_predict:    int,
	temperature:  f64,
	top_k:        int,
	cache_prompt: bool,
	n_probs:      int,
	stop:         []string,
	grammar:      string `json:",omitempty"`,
}

// the model ends its answer where a call ends or a turn does: what it would write after is not read
@(private="file") FG_STOPS := [?]string{"<start_function_response>", "<end_of_turn>"}

/// the confidence of the first call from the server's per-token probabilities: the product over the
/// tokens from "call" to the opening brace (the tool name), and the lowest probability in the call.
/// Both formats the server has used are read: {token, logprob} and {content, probs: [{prob}]}.
fg_read_confidence :: proc(v: json.Value) -> (tool, lowest: f64) {
	tool, lowest = -1, -1
	arr, ok := v.(json.Array)
	if !ok do return
	in_name, done_name := false, false
	prod := 1.0
	low := 1.0
	seen := false
	for e in arr {
		o, is_o := e.(json.Object)
		if !is_o do continue
		tok := ""
		if x, has := o["token"]; has do if s, is_s := x.(json.String); is_s do tok = string(s)
		if x, has := o["content"]; has && len(tok) == 0 do if s, is_s := x.(json.String); is_s do tok = string(s)
		p := -1.0
		if x, has := o["logprob"]; has {
			#partial switch n in x {
			case json.Float: p = math.exp(f64(n))
			case json.Integer: p = math.exp(f64(n))
			}
		} else if x, has := o["probs"]; has {
			if pa, is_a := x.(json.Array); is_a && len(pa) > 0 do if po, is_po := pa[0].(json.Object); is_po do if y, has2 := po["prob"]; has2 {
				#partial switch n in y {
				case json.Float: p = f64(n)
				case json.Integer: p = f64(n)
				}
			}
		}
		if p < 0 do continue
		if strings.contains(tok, "<end_function_call>") do break
		seen = true
		low = min(low, p)
		if !done_name {
			if !in_name && strings.contains(tok, "call") && !strings.contains(tok, "<start_function_call>") do in_name = true
			else if in_name {
				if strings.contains(tok, "{") || strings.contains(tok, "<end_function_call>") {
					done_name = true
				} else if !strings.contains(tok, ":") {
					prod *= p
				}
			}
		}
	}
	if !seen do return
	return done_name || in_name ? prod : -1, low
}

/// the model's text for a prompt, from the warm server (started if need be). A grammar, if given,
/// is what the text must be written in.
fg_complete :: proc(prompt, grammar: string, n_predict: int) -> (text: string, t: Fg_Timing, err: string) {
	t0 := ms_mono()
	ep, e := ensure_up()
	if len(e) > 0 do return "", {}, e
	sync.mutex_lock(&srv.req)
	defer sync.mutex_unlock(&srv.req)
	body, merr := json.marshal(Completion_Request{prompt = prompt, n_predict = n_predict, temperature = 0, top_k = 1, cache_prompt = true, n_probs = 1, stop = FG_STOPS[:], grammar = grammar}, {}, context.temp_allocator)
	if merr != nil do return "", {}, "could not write the request"
	r, ok := fg_http(ep, "POST", "/completion", string(body), FG_REQUEST_MS)
	if !ok {
		// the server may be gone (killed, crashed): the next call starts it again
		sync.mutex_lock(&srv.mu)
		if srv.state == .Ready && child_gone(srv.pid) {
			srv.state = .Off
			srv.pid = 0
		}
		sync.mutex_unlock(&srv.mu)
		return "", {}, "the model server did not answer"
	}
	sync.mutex_lock(&srv.mu)
	srv.last_use = ms_mono()
	sync.mutex_unlock(&srv.mu)
	if r.status != 200 do return "", {}, fmt.tprintf("the model server said %d: %s", r.status, clip_str(r.body, 200))
	v, perr := json.parse(transmute([]u8)r.body, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if perr != nil do return "", {}, "the model server's answer was not JSON"
	obj, is_obj := v.(json.Object)
	if !is_obj do return "", {}, "the model server's answer was not an object"
	if c, has := obj["content"]; has do if s, is_s := c.(json.String); is_s do text = strings.clone(string(s), context.temp_allocator)
	if tm, has := obj["timings"]; has do if to, is_o := tm.(json.Object); is_o {
		num :: proc(o: json.Object, k: string) -> f64 {
			if x, ok := o[k]; ok {
				#partial switch n in x {
				case json.Float: return f64(n)
				case json.Integer: return f64(n)
				}
			}
			return 0
		}
		t = {prompt_n = int(num(to, "prompt_n")), cache_n = int(num(to, "cache_n")), prompt_ms = num(to, "prompt_ms"), predicted_n = int(num(to, "predicted_n")), predicted_ms = num(to, "predicted_ms")}
	}
	t.conf_tool, t.conf_min = -1, -1
	if cp, has := obj["completion_probabilities"]; has do t.conf_tool, t.conf_min = fg_read_confidence(cp)
	t.total_ms = ms_mono() - t0
	return text, t, ""
}

@(private="file") clip_str :: proc(s: string, n: int) -> string { return len(s) > n ? s[:n] : s }

/// ends the server now (Iris is quitting, or the setting went off); waits until it is gone
fg_shutdown :: proc() {
	sync.mutex_lock(&srv.mu)
	if !srv.started || srv.state == .Off {
		sync.mutex_unlock(&srv.mu)
		return
	}
	// Starting: let it finish, then stop; Ready: stop
	srv.want_stop = true
	sync.cond_broadcast(&srv.cond)
	t0 := ms_mono()
	for srv.state != .Off && ms_mono() - t0 < 5000 {
		sync.cond_wait_with_timeout(&srv.ready, &srv.mu, 200 * time.Millisecond)
	}
	sync.mutex_unlock(&srv.mu)
}

/// what the server costs now: its resident memory (KB) and the CPU time it has used (clock ticks); 0, 0 when it is not up
fg_server_cost :: proc() -> (rss_kb: int, cpu_ticks: int, pid: int) {
	sync.mutex_lock(&srv.mu)
	p := srv.pid
	up := srv.state == .Ready
	sync.mutex_unlock(&srv.mu)
	if !up || p <= 0 do return
	status, ok := read_file(fmt.tprintf("/proc/%d/status", int(p)), context.temp_allocator)
	if ok {
		for line in strings.split_lines(string(status), context.temp_allocator) do if strings.has_prefix(line, "VmRSS:") {
			for c in line[6:] do if c >= '0' && c <= '9' do rss_kb = rss_kb * 10 + int(c - '0')
		}
	}
	stat, ok2 := read_file(fmt.tprintf("/proc/%d/stat", int(p)), context.temp_allocator)
	if ok2 {
		s := string(stat)
		if i := strings.last_index_byte(s, ')'); i >= 0 {
			f := strings.fields(s[i + 1:], context.temp_allocator)
			// after the name: state is field 0; utime and stime are fields 11 and 12
			if len(f) > 12 {
				num :: proc(x: string) -> int {
					n := 0
					for c in x do if c >= '0' && c <= '9' do n = n * 10 + int(c - '0')
					return n
				}
				cpu_ticks = num(f[11]) + num(f[12])
			}
		}
	}
	return rss_kb, cpu_ticks, int(p)
}

/// the state, for the log and the settings page
fg_server_state :: proc() -> (Fg_State, string) {
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	return srv.state, srv.err
}

/// how many times the server was started (a test reads it: idle unload and a restart)
fg_server_starts :: proc() -> int {
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	return srv.starts
}

// ---------------------------------------------------------------- tests (with a stand-in server)

/// IRIS_FAKE_LLAMA names the stand-in (linux/tools/fakellama.odin, built by the test job); without it these do nothing
@(private="file") fake_env :: proc() -> bool {
	fake := env("IRIS_FAKE_LLAMA")
	if len(fake) == 0 do return false
	_ = os.set_env("IRIS_LLAMA_SERVER", fake)
	model := fmt.tprintf("/tmp/iris-fg-fake-%d.gguf", int(linux.getpid()))
	_ = os.write_entire_file(model, transmute([]byte)string("x"))
	_ = os.set_env("IRIS_MODEL", model)
	return true
}

@(private="file") alive :: proc(pid: int) -> bool {
	// /proc/<pid>/stat says Z for a zombie: a process that has ended and waits to be reaped is gone
	data, ok := read_file(fmt.tprintf("/proc/%d/stat", pid), context.temp_allocator)
	if !ok do return false
	s := string(data)
	if i := strings.last_index_byte(s, ')'); i >= 0 && i + 2 < len(s) do return s[i + 2] != 'Z'
	return true
}

@(test) test_fg_server_lifecycle :: proc(t: ^testing.T) {
	if !fake_env() do return
	_ = os.set_env("IRIS_FG_IDLE_S", "2")
	defer _ = os.unset_env("IRIS_FG_IDLE_S")
	testing.expect_value(t, fg_server_cost_pid(), 0) // nothing is loaded before the first plan
	text, tm, err := fg_complete("hello", "", 16)
	testing.expectf(t, len(err) == 0 && strings.contains(text, "call:reload_page"), "%q %q", text, err)
	testing.expect_value(t, tm.cache_n, 5)
	_, _, pid := fg_server_cost()
	testing.expect(t, pid > 0 && alive(pid), "the server is up")
	// a second request uses the same process
	_, _, err = fg_complete("again", "", 16)
	testing.expect_value(t, err, "")
	_, _, pid2 := fg_server_cost()
	testing.expect_value(t, pid2, pid)
	testing.expect_value(t, fg_server_starts(), 1)
	// idle: it goes (idle 2 s, looked at every second)
	t0 := ms_mono()
	for alive(pid) && ms_mono() - t0 < 8000 do time.sleep(100 * time.Millisecond)
	testing.expectf(t, !alive(pid), "the idle server was ended after %.0f ms", ms_mono() - t0)
	st, _ := fg_server_state()
	for st != .Off && ms_mono() - t0 < 12000 {
		time.sleep(50 * time.Millisecond)
		st, _ = fg_server_state()
	}
	testing.expect_value(t, st, Fg_State.Off)
	// and the next plan starts it again
	_, _, err = fg_complete("third", "", 16)
	testing.expect_value(t, err, "")
	testing.expect_value(t, fg_server_starts(), 2)
	_, _, pid3 := fg_server_cost()
	fg_shutdown()
	testing.expect(t, !alive(pid3), "shutdown ends the server")
	st, _ = fg_server_state()
	testing.expect_value(t, st, Fg_State.Off)
}

@(private="file") fg_server_cost_pid :: proc() -> int {
	_, _, p := fg_server_cost()
	return p
}

/// the server of a driver that is killed with SIGKILL goes with it: the CI job runs this test as a
/// process (IRIS_FG_DRIVER names a file to write the server's pid to), kills it, and looks
@(test) test_fg_server_driver :: proc(t: ^testing.T) {
	out := env("IRIS_FG_DRIVER")
	if len(out) == 0 || !fake_env() do return
	_, _, err := fg_complete("hello", "", 16)
	testing.expect_value(t, err, "")
	_, _, pid := fg_server_cost()
	_ = os.write_entire_file(out, transmute([]byte)fmt.tprintf("%d", pid))
	time.sleep(120 * time.Second)
}

@(test) test_fg_read_confidence :: proc(t: ^testing.T) {
	// the format with logprob: tokens of "<start_function_call>call:go_back{}"
	src := `[{"token":"<start_function_call>","logprob":-0.01},{"token":"call","logprob":-0.01},{"token":":","logprob":0.0},{"token":"go","logprob":-0.693147},{"token":"_","logprob":0.0},{"token":"back","logprob":-0.693147},{"token":"{","logprob":0.0},{"token":"}","logprob":-2.302585},{"token":"<end_function_call>","logprob":-0.1}]`
	v, err := json.parse(transmute([]u8)src, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	testing.expect(t, err == nil)
	tool, low := fg_read_confidence(v)
	testing.expectf(t, math.abs(tool - 0.25) < 0.001, "the tool name is 0.5 x 0.5, got %f", tool)
	testing.expectf(t, math.abs(low - 0.1) < 0.001, "the lowest is the closing brace, got %f", low)
	// the older format
	old := `[{"content":"call","probs":[{"tok_str":"call","prob":0.9}]},{"content":"go","probs":[{"tok_str":"go","prob":0.5}]},{"content":"{","probs":[{"tok_str":"{","prob":1.0}]}]`
	v2, _ := json.parse(transmute([]u8)old, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	tool2, _ := fg_read_confidence(v2)
	testing.expectf(t, math.abs(tool2 - 0.5) < 0.001, "got %f", tool2)
	// nothing given
	none, _ := json.parse(transmute([]u8)string("[]"), json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	a, b := fg_read_confidence(none)
	testing.expect(t, a < 0 && b < 0)
}
