package cft

import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"

SMOKE_LIMIT_MS :: 20_000

@(private) Watch :: struct {
	pid:      int,
	limit_ms: int,
	done:     bool,
	killed:   bool,
}

@(private) watch_main :: proc(w: ^Watch) {
	waited := 0
	for waited < w.limit_ms {
		if sync.atomic_load(&w.done) do return
		time.sleep(20 * time.Millisecond)
		waited += 20
	}
	if !sync.atomic_load(&w.done) {
		sync.atomic_store(&w.killed, true)
		linux.kill(linux.Pid(w.pid), .SIGKILL)
	}
}

/// Runs `bin --version` and says what it printed. ok is true when it exited
/// with 0 and its output names version: the program starts here, with the
/// libraries this machine has, and is the one that was asked for.
smoke_run :: proc(bin, version: string) -> (output: string, ok: bool) {
	r, w, perr := os.pipe()
	if perr != nil do return "the test could not be started", false
	defer os.close(r)
	proc_, serr := os.process_start(os.Process_Desc{command = {bin, "--version"}, stdout = w, stderr = w})
	os.close(w)
	if serr != nil do return "the program could not be started", false
	wt := new(Watch, context.temp_allocator)
	wt.pid, wt.limit_ms = proc_.pid, SMOKE_LIMIT_MS
	watcher := thread.create_and_start_with_poly_data(wt, watch_main)
	buf := make([dynamic]u8, context.temp_allocator)
	chunk: [2048]u8
	for len(buf) < 16384 {
		n, e := os.read(r, chunk[:])
		if n > 0 do append(&buf, ..chunk[:n])
		if e != nil || n <= 0 do break
	}
	sync.atomic_store(&wt.done, true)
	thread.destroy(watcher)
	state, werr := os.process_wait(proc_)
	text := strings.trim_space(string(buf[:]))
	if len(text) > 300 do text = text[:300]
	if sync.atomic_load(&wt.killed) do return "it did not answer in time", false
	if werr != nil || !state.exited || state.exit_code != 0 do return len(text) > 0 ? text : "it exited with an error", false
	if !strings.contains(text, version) do return len(text) > 0 ? text : "it printed nothing", false
	return text, true
}
