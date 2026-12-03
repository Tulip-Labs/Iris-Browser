// The Gecko engine's processes: a private nested compositor (headless sway)
// that Iris owns, Firefox or Zen as a Wayland client inside it, and a
// guardian that ends both whenever Iris does, however it ends.
//
//   Iris -+- guardian   (iris --gecko-guard FD: waits on a pipe Iris holds
//         |              the write end of; at its end, SIGKILL to the groups)
//         +- sway       (own process group, PDEATHSIG SIGKILL)
//         +- firefox    (in sway's group, PDEATHSIG SIGKILL; its own
//                        children are in the group too)
//
// A pipe whose far end closes with the process, for any reason (exit,
// crash, kill -9, the OOM killer), is the one signal that cannot be missed;
// PDEATHSIG is the second, quicker one for the processes Iris started.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"

when ENGINE_GECKO {

Spawn_Setup :: struct {
	log_fd:     i32, // onto stdout and stderr (-1: as Iris's)
	guard_fd:   i32, // onto fd 3 (-1: none)
	new_group:  bool,
	group:      i32, // join this process group (0: stay)
	die_with_parent: bool,
}

/// runs in the child between fork and exec (GLib calls it): raw system
/// calls only, nothing that allocates
@(private="file") spawn_setup :: proc "c" (data: rawptr) {
	s := cast(^Spawn_Setup)data
	if s.log_fd >= 0 {
		linux.dup2(linux.Fd(s.log_fd), linux.Fd(1))
		linux.dup2(linux.Fd(s.log_fd), linux.Fd(2))
	}
	first_free := linux.Fd(3)
	if s.guard_fd >= 0 {
		if s.guard_fd != 3 do linux.dup2(linux.Fd(s.guard_fd), linux.Fd(3))
		first_free = 4
	}
	// nothing else of Iris's stays open in a child
	linux.close_range(first_free, linux.Fd(0x7fffffff), {})
	if s.new_group {
		linux.setpgid(0, 0)
	} else if s.group > 0 {
		linux.setpgid(0, linux.Pid(s.group))
	}
	if s.die_with_parent do linux.prctl(1, 9, 0, 0, 0) // PR_SET_PDEATHSIG, SIGKILL
}

/// starts a program: its pid (reaped by gecko_wait, not by GLib)
spawn_process :: proc(argv: []string, env: []string, log_path: string, setup: Spawn_Setup) -> (pid: i32, ok: bool) {
	cargv := make([]cstring, len(argv) + 1, context.temp_allocator)
	for a, i in argv do cargv[i] = strings.clone_to_cstring(a, context.temp_allocator)
	cenv := make([]cstring, len(env) + 1, context.temp_allocator)
	for e, i in env do cenv[i] = strings.clone_to_cstring(e, context.temp_allocator)
	s := setup
	s.log_fd = -1
	if len(log_path) > 0 {
		fd, err := linux.open(strings.clone_to_cstring(log_path, context.temp_allocator), {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR})
		if err == nil do s.log_fd = i32(fd)
	}
	defer if s.log_fd >= 0 do linux.close(linux.Fd(s.log_fd))
	gerr: ^GError
	// G_SPAWN_DO_NOT_REAP_CHILD | G_SPAWN_LEAVE_DESCRIPTORS_OPEN (spawn_setup closes them)
	if g_spawn_async(nil, raw_data(cargv), raw_data(cenv), 1 | 2, rawptr(spawn_setup), &s, &pid, &gerr) == 0 {
		if gerr != nil {
			gecko_log("spawn %s failed: %s", argv[0], gerr.message)
			g_error_free(gerr)
		}
		return 0, false
	}
	return pid, true
}

/// Iris's environment without what would make a child join Iris's own
/// session, and with these added
gecko_env :: proc(add: []string) -> []string {
	all, _ := os.environ(context.temp_allocator)
	out := make([dynamic]string, 0, len(all) + len(add), context.temp_allocator)
	outer: for e in all {
		for drop in ([?]string{"WAYLAND_DISPLAY=", "WAYLAND_SOCKET=", "DISPLAY=", "SWAYSOCK=", "I3SOCK=", "NIRI_SOCKET=", "XDG_SEAT=", "WLR_BACKENDS=", "WLR_RENDERER_ALLOW_SOFTWARE="}) {
			if strings.has_prefix(e, drop) do continue outer
		}
		append(&out, e)
	}
	for a in add {
		// an added variable replaces one of the same name
		name := a[:strings.index_byte(a, '=') + 1]
		for i := len(out) - 1; i >= 0; i -= 1 {
			if strings.has_prefix(out[i], name) do ordered_remove(&out, i)
		}
		append(&out, a)
	}
	return out[:]
}

// ---------------------------------------------------------------- the guardian

/// Iris's end of the guardian's pipe
@(private="file") guard_write: linux.Fd = -1

/// the guardian: iris --gecko-guard. Reads lines from fd 3 until the pipe
/// closes (Iris is gone, one way or another), then SIGKILLs every group
/// (g PGID) and process (p PID) it was told of and removes the folders
/// (d PATH). A line "x" says Iris ended them itself: nothing is killed.
gecko_guard_main :: proc() {
	linux.prctl(1, 0, 0, 0, 0) // (PR_SET_PDEATHSIG off: this one outlives Iris on purpose)
	groups: [dynamic]i32
	pids: [dynamic]i32
	dirs: [dynamic]string
	clean := false
	buf: [4096]u8
	line: [dynamic]u8
	for {
		n, err := linux.read(linux.Fd(3), buf[:])
		if err == .EINTR do continue
		if err != nil || n <= 0 do break
		for c in buf[:n] {
			if c != '\n' {
				append(&line, c)
				continue
			}
			s := string(line[:])
			if len(s) >= 1 {
				arg := len(s) > 2 ? s[2:] : ""
				switch s[0] {
				case 'g': if v, ok := parse_i32(arg); ok do append(&groups, v)
				case 'p': if v, ok := parse_i32(arg); ok do append(&pids, v)
				case 'd': append(&dirs, strings.clone(arg))
				case 'x': clean = true
				}
			}
			clear(&line)
		}
	}
	if !clean {
		for g in groups do linux.kill(linux.Pid(-g), .SIGKILL)
		for p in pids do linux.kill(linux.Pid(p), .SIGKILL)
	}
	// let the dying finish before the folders go
	linux.nanosleep(&linux.Time_Spec{time_sec = 0, time_nsec = 200_000_000}, nil)
	for d in dirs do os.remove_all(d)
}

@(private="file") parse_i32 :: proc(s: string) -> (v: i32, ok: bool) {
	if len(s) == 0 do return
	neg := false
	str := s
	if str[0] == '-' {
		neg = true
		str = str[1:]
	}
	for c in transmute([]u8)str {
		if c < '0' || c > '9' do return
		v = v * 10 + i32(c - '0')
	}
	return neg ? -v : v, true
}

/// the guardian starts (once, before anything it must end)
gecko_guard_start :: proc() -> bool {
	if guard_write >= 0 do return true
	fds: [2]linux.Fd
	if linux.pipe2(&fds, {}) != nil do return false
	// Iris's end is never inherited: only its closing can end the guardian's wait
	linux.fcntl_setfd(fds[1], .SETFD, linux.Fd(1)) // FD_CLOEXEC
	exe := "/proc/self/exe"
	// its own process group: a terminal hanging up does not reach it
	pid, ok := spawn_process({exe, "--gecko-guard"}, gecko_env({}), "", {log_fd = -1, guard_fd = i32(fds[0]), new_group = true})
	linux.close(fds[0])
	if !ok {
		linux.close(fds[1])
		return false
	}
	_ = pid
	guard_write = fds[1]
	return true
}

/// tells the guardian what to end when Iris is gone
gecko_guard_tell :: proc(what: u8, arg: string) {
	if guard_write < 0 do return
	line := fmt.tprintf("%c %s\n", what, arg)
	b := transmute([]u8)line
	for len(b) > 0 {
		n, err := linux.write(guard_write, b)
		if err == .EINTR do continue
		if err != nil || n <= 0 do break
		b = b[n:]
	}
}

/// Iris ends them itself: the guardian only cleans up
gecko_guard_release :: proc() {
	if guard_write < 0 do return
	gecko_guard_tell('x', "")
	linux.close(guard_write)
	guard_write = -1
}

// ---------------------------------------------------------------- ending a process

/// SIGTERM (or SIGKILL), then reap: no zombie is left behind
gecko_kill_wait :: proc(pid: i32, hard := false) {
	if pid <= 0 do return
	linux.kill(linux.Pid(pid), hard ? .SIGKILL : .SIGTERM)
	for i in 0 ..< 200 { // 2 seconds
		st: u32
		r, _ := linux.wait4(linux.Pid(pid), &st, {.WNOHANG}, nil)
		if r == linux.Pid(pid) || r < 0 do return
		linux.nanosleep(&linux.Time_Spec{time_sec = 0, time_nsec = 10_000_000}, nil)
	}
	linux.kill(linux.Pid(pid), .SIGKILL)
	st: u32
	linux.wait4(linux.Pid(pid), &st, {}, nil)
}

/// a group of processes (Firefox's content processes are in sway's)
gecko_kill_group :: proc(pgid: i32) {
	if pgid > 1 do linux.kill(linux.Pid(-pgid), .SIGKILL)
}

/// true while the process has not ended (and reaps it when it has)
gecko_alive :: proc(pid: i32) -> bool {
	if pid <= 0 do return false
	st: u32
	r, err := linux.wait4(linux.Pid(pid), &st, {.WNOHANG}, nil)
	if err != nil do return false
	return r == 0
}

} // when ENGINE_GECKO
