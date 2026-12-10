// The engine's processes: a private nested compositor (headless sway) that
// Iris owns, the browser (Chromium) as a Wayland client inside it, and a
// guardian that ends both whenever Iris does, however it ends.
//
//   Iris -+- guardian   (iris --engine-guard FD: waits on a pipe Iris holds
//         |              the write end of; at its end, SIGKILL to the groups)
//         +- sway       (own process group, PDEATHSIG SIGKILL)
//         +- chromium   (in sway's group, PDEATHSIG SIGKILL; its own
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
import "core:testing"


Spawn_Setup :: struct {
	log_fd:     i32, // onto stdout and stderr (-1: as Iris's)
	guard_fd:   i32, // onto fd 3 (-1: none)
	new_group:  bool,
	group:      i32, // join this process group (0: stay)
	die_with_parent: bool,
	/// onto fds 3 and 4 of the child (0 or less: none): Chromium's DevTools pipe,
	/// which it reads on 3 and writes on 4 (--remote-debugging-pipe)
	pipe_in, pipe_out: i32,
}

/// a write to a reader that went away (the browser, a pasting app, the
/// guardian) is an error to handle, not the end of Iris: SIGPIPE is ignored
ignore_sigpipe :: proc() {
	act: linux.Sig_Action
	act.special = .SIG_IGN
	linux.rt_sigaction(.SIGPIPE, &act, nil)
}

/// in a child between fork and exec: SIGPIPE as a program expects it (an
/// ignored signal stays ignored across exec)
default_sigpipe :: proc "c" (_: rawptr) {
	act: linux.Sig_Action
	act.special = .SIG_DFL
	linux.rt_sigaction(.SIGPIPE, &act, nil)
}

/// runs in the child between fork and exec (GLib calls it): raw system
/// calls only, nothing that allocates
@(private="file") spawn_setup :: proc "c" (data: rawptr) {
	default_sigpipe(nil)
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
	if s.pipe_in > 0 && s.pipe_out > 0 {
		// out of the way first (a pipe end may already be 3 or 4), then onto 3 and 4
		pi, _ := linux.fcntl_dupfd(linux.Fd(s.pipe_in), linux.F_DUPFD, linux.Fd(16))
		po, _ := linux.fcntl_dupfd(linux.Fd(s.pipe_out), linux.F_DUPFD, linux.Fd(16))
		linux.dup2(pi, linux.Fd(3))
		linux.dup2(po, linux.Fd(4))
		first_free = 5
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

/// starts a program: its pid (reaped by remote_alive and remote_kill_wait, not by GLib)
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
			engine_log("spawn %s failed: %s", argv[0], gerr.message)
			g_error_free(gerr)
		}
		return 0, false
	}
	return pid, true
}

/// what of the host desktop's session a child of Iris must not see: Iris's own
/// compositor and display (the engine's private ones replace them), the other
/// compositors' sockets, the variables KDE, GNOME, XFCE and the like set so that
/// programs behave as the desktop's own (a toolkit picks the desktop's portal, file
/// dialog, wallet or settings service by them), the session bus, the accessibility
/// bus and the X11 session. Chromium in the private compositor must be the same
/// program on GNOME, KDE Plasma, niri or sway, and must reach nothing of the
/// host's session services except through Iris's own handlers.
HOST_SESSION_VARS :: [?]string{
	"WAYLAND_DISPLAY=", "WAYLAND_SOCKET=", "DISPLAY=", "XAUTHORITY=", "SWAYSOCK=", "I3SOCK=", "NIRI_SOCKET=", "HYPRLAND_INSTANCE_SIGNATURE=",
	"XDG_SEAT=", "XDG_SEAT_PATH=", "XDG_SESSION_PATH=", "XDG_SESSION_ID=", "XDG_VTNR=", "WLR_BACKENDS=", "WLR_RENDERER_ALLOW_SOFTWARE=",
	"XDG_CURRENT_DESKTOP=", "XDG_SESSION_DESKTOP=", "XDG_SESSION_TYPE=", "DESKTOP_SESSION=", "XDG_MENU_PREFIX=",
	"KDE_FULL_SESSION=", "KDE_SESSION_VERSION=", "KDE_SESSION_UID=", "KDE_APPLICATIONS_AS_SCOPE=", "KDE_WM_CAPABILITIES=",
	"GNOME_DESKTOP_SESSION_ID=", "GDMSESSION=", "GNOME_SETUP_DISPLAY=", "GNOME_TERMINAL_SCREEN=", "GNOME_TERMINAL_SERVICE=",
	"GTK_MODULES=", "GTK_THEME=", "GTK2_RC_FILES=", "GTK_PATH=", "GTK_IM_MODULE=", "GTK_USE_PORTAL=", "GTK_A11Y=",
	"QT_QPA_PLATFORM=", "QT_QPA_PLATFORMTHEME=", "QT_STYLE_OVERRIDE=", "QT_IM_MODULE=", "QT_WAYLAND_DECORATION=", "QT_SCALE_FACTOR=", "QT_AUTO_SCREEN_SCALE_FACTOR=",
	"DBUS_SESSION_BUS_ADDRESS=", "DBUS_STARTER_ADDRESS=", "DBUS_STARTER_BUS_TYPE=", "AT_SPI_BUS_ADDRESS=", "SESSION_MANAGER=", "DESKTOP_STARTUP_ID=", "XDG_ACTIVATION_TOKEN=",
	"SSH_AUTH_SOCK=", "GPG_AGENT_INFO=", "GNOME_KEYRING_CONTROL=", "GNOME_KEYRING_PID=", "KWALLET_ENABLED=",
	"GSETTINGS_BACKEND=", "GIO_USE_VFS=", "GIO_EXTRA_MODULES=", "GDK_BACKEND=", "GDK_SCALE=", "GDK_DPI_SCALE=", "GDK_DEBUG=",
	"MOZ_ENABLE_WAYLAND=", "ELECTRON_OZONE_PLATFORM_HINT=", "CHROME_DESKTOP=", "CHROME_VERSION_EXTRA=",
}

/// what a child gets in their place: the same answer on every desktop. No session bus
/// (the address names a socket that is not there, so a connection fails at once),
/// no desktop name, settings kept in memory rather than the host's dconf, local
/// files only (no GVfs), no accessibility bus, no host input method.
remote_isolation_env :: proc(dir: string) -> []string {
	out := make([]string, 8, context.temp_allocator)
	out[0] = fmt.tprintf("DBUS_SESSION_BUS_ADDRESS=unix:path=%s/no-session-bus", dir)
	out[1] = "GSETTINGS_BACKEND=memory"
	out[2] = "GIO_USE_VFS=local"
	out[3] = "NO_AT_BRIDGE=1"
	out[4] = "GTK_USE_PORTAL=0"
	out[5] = "XDG_CURRENT_DESKTOP=Iris"
	out[6] = "GDK_BACKEND=wayland"
	out[7] = "GTK_A11Y=none"
	return out
}

/// Iris's environment without what would make a child join Iris's own
/// session or the host desktop's (HOST_SESSION_VARS), and with these added
remote_env :: proc(add: []string) -> []string {
	all, _ := os.environ(context.temp_allocator)
	out := make([dynamic]string, 0, len(all) + len(add), context.temp_allocator)
	outer: for e in all {
		for drop in HOST_SESSION_VARS {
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

/// the guardian: iris --engine-guard. Reads lines from fd 3 until the pipe
/// closes (Iris is gone, one way or another), then SIGKILLs every group
/// (g PGID) and process (p PID) it was told of and removes the folders
/// (d PATH). A line "x" says Iris ended them itself: nothing is killed.
remote_guard_main :: proc() {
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
				case 'g': if v, ok := parse_i32(arg); ok && guard_target_ok(v) do append(&groups, v)
				case 'p': if v, ok := parse_i32(arg); ok && guard_target_ok(v) do append(&pids, v)
				case 'd': if guard_dir_ok(arg) do append(&dirs, strings.clone(arg))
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

/// a process or group the guardian may end: never 0 (its own group), 1 (init)
/// or a negative number (kill(-1) is every process of the user), whatever the
/// line said
guard_target_ok :: proc(id: i32) -> bool {
	return id > 1
}

/// a folder the guardian may remove: only Iris's own private folder
/// (an absolute path ending in iris-engine-PID), never a parent or the home
guard_dir_ok :: proc(d: string) -> bool {
	if len(d) < 2 || d[0] != '/' do return false
	if strings.contains(d, "/../") || strings.has_suffix(d, "/..") || strings.contains(d, "/./") do return false
	base := d[strings.last_index_byte(d, '/') + 1:]
	if !strings.has_prefix(base, "iris-engine-") do return false
	pid := base[len("iris-engine-"):]
	if len(pid) == 0 do return false
	for c in transmute([]u8)pid do if c < '0' || c > '9' do return false
	return true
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
remote_guard_start :: proc() -> bool {
	if guard_write >= 0 do return true
	fds: [2]linux.Fd
	if linux.pipe2(&fds, {}) != nil do return false
	// Iris's end is never inherited: only its closing can end the guardian's wait
	linux.fcntl_setfd(fds[1], .SETFD, linux.Fd(1)) // FD_CLOEXEC
	exe := "/proc/self/exe"
	// its own process group: a terminal hanging up does not reach it
	pid, ok := spawn_process({exe, "--engine-guard"}, remote_env({}), "", {log_fd = -1, guard_fd = i32(fds[0]), new_group = true})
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
remote_guard_tell :: proc(what: u8, arg: string) {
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
remote_guard_release :: proc() {
	if guard_write < 0 do return
	remote_guard_tell('x', "")
	linux.close(guard_write)
	guard_write = -1
}

// ---------------------------------------------------------------- ending a process

/// SIGTERM (or SIGKILL), then reap: no zombie is left behind
remote_kill_wait :: proc(pid: i32, hard := false) {
	if !guard_target_ok(pid) do return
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

/// a group of processes (Chromium's helper processes are in sway's)
remote_kill_group :: proc(pgid: i32) {
	if pgid > 1 do linux.kill(linux.Pid(-pgid), .SIGKILL)
}

/// true while the process has not ended (and reaps it when it has)
remote_alive :: proc(pid: i32) -> bool {
	if !guard_target_ok(pid) do return false
	st: u32
	r, err := linux.wait4(linux.Pid(pid), &st, {.WNOHANG}, nil)
	if err != nil do return false
	return r == 0
}


@(test) test_guard_targets :: proc(t: ^testing.T) {
	// a line that went wrong must never reach init, the guardian's own group or every process
	for bad in ([?]i32{-1, 0, 1, -42}) do testing.expect(t, !guard_target_ok(bad))
	testing.expect(t, guard_target_ok(2) && guard_target_ok(43210))
	testing.expect(t, guard_dir_ok("/run/user/1000/iris-engine-4242"))
	testing.expect(t, guard_dir_ok("/tmp/iris-engine-1"))
	for bad in ([?]string{"", "/", "/home/me", "iris-engine-12", "/tmp/iris-engine-", "/tmp/iris-engine-12/..", "/tmp/iris-engine-x", "/run/user/1000/iris-engine-1/../../..", "/home/me/iris-engine-12abc"}) {
		testing.expectf(t, !guard_dir_ok(bad), "%q must not be removed", bad)
	}
}
