// process_manager.odin: starts, tracks and kills the browser processes of the
// engine. Linux only (see README.md: a Windows version would use a job object
// with JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE; there is none here because it could
// not be compiled or run in CI).
//
// Every browser instance is a "slot" (0..MAX_SLOTS-1). A slot holds the
// browser's pid, its process group (the browser calls setsid, so the group is
// the whole process tree: content processes, GPU, socket and the rest), and a
// watchdog.
//
// The ways a browser must die, and what does it:
//   * normal exit, panic, assertion failure, fatal signal, TERM/INT/HUP:
//     handlers in this file send SIGKILL to every group (pm_kill_all).
//   * the engine is killed with SIGKILL (nothing runs): PR_SET_PDEATHSIG kills
//     the main browser process at once, and the watchdog (a forked process that
//     holds the read end of a pipe the engine holds the write end of) sees the
//     pipe close and sends SIGKILL to the whole group. PDEATHSIG alone is not
//     enough: it reaches the direct child only, and it fires when the THREAD
//     that forked exits, so spawn from a thread that lives as long as the
//     engine (the main thread).
//   * the controller says so (tab failure, failed batch): pm_kill / pm_kill_all.
//
// Built as a shared library (libprocman.so) with a C ABI; Nim binds to it.
//
//   odin build engine -build-mode:shared -out:libprocman.so -vet
//
// Everything that runs in a forked child before exec or exit is a plain system
// call (no allocation, no Odin runtime), because the engine has threads.
#+build linux
package procman

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:sys/posix"

foreign import libc "system:c"

foreign libc {
	prctl   :: proc(option: c.int, #c_vararg args: ..c.ulong) -> c.int ---
	pipe2   :: proc(fds: ^[2]c.int, flags: c.int) -> c.int ---
	environ: [^]cstring
}

MAX_SLOTS :: 64
PR_SET_PDEATHSIG :: 1
O_CLOEXEC :: 0o2000000
O_WRONLY :: 1
O_RDWR :: 2
O_CREAT :: 0o100
O_APPEND :: 0o2000

Slot :: struct {
	pid:      i32, // the browser (0: none)
	pgid:     i32, // its process group, read by the signal handler
	watchdog: i32, // the watchdog's pid
	life_wr:  i32, // write end of the lifeline pipe, plus 1 (0: none), so a zeroed table is valid
}

// the global runtime context: the table of browser instances
slots: [MAX_SLOTS]Slot
spawn_lock: i32
cleaned: i32
installed: i32
graceful: i32 // 1: the first TERM or INT only asks the engine to drain (pm_drain_requested)
drain_flag: i32

// ---------------------------------------------------------------------------
// the hard kill. Used from signal handlers, so: system calls only.

kill_groups_raw :: proc "contextless" () {
	for i in 0 ..< MAX_SLOTS {
		pg := intrinsics.atomic_load(&slots[i].pgid)
		if pg > 1 {
			posix.kill(posix.pid_t(-pg), .SIGKILL)
		}
		pid := intrinsics.atomic_load(&slots[i].pid)
		if pid > 1 {
			posix.kill(posix.pid_t(pid), .SIGKILL)
		}
	}
}

cleanup_once :: proc "contextless" () {
	if intrinsics.atomic_exchange(&cleaned, 1) == 1 {
		return
	}
	kill_groups_raw()
}

fatal_handler :: proc "c" (sig: posix.Signal) {
	if (sig == .SIGTERM || sig == .SIGINT) && intrinsics.atomic_load(&graceful) == 1 {
		// the first one: ask for a drain; the second one is the hard kill
		if intrinsics.atomic_exchange(&drain_flag, 1) == 0 {
			return
		}
	}
	kill_groups_raw()
	// run the default action (core dump, or the exit status 128+sig for TERM/INT/HUP)
	dfl: posix.sigaction_t
	dfl.sa_handler = cast(proc "c" (posix.Signal))nil // SIG_DFL
	posix.sigemptyset(&dfl.sa_mask)
	posix.sigaction(sig, &dfl, nil)
	posix.raise(sig)
	posix._exit(128 + c.int(sig))
}

atexit_handler :: proc "c" () {
	cleanup_once()
}

assertion_failure :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	cleanup_once()
	runtime.print_string("procman: ")
	runtime.print_string(prefix)
	runtime.print_string(": ")
	runtime.print_string(message)
	runtime.print_string("\n")
	intrinsics.trap()
}

// Install the handlers: panic/assert (this library's context), SEGV, ABRT, BUS,
// FPE, ILL, TERM, INT, HUP, and atexit. Safe to call twice.
@(export, link_name = "pm_install")
pm_install :: proc "c" () -> c.int {
	if intrinsics.atomic_exchange(&installed, 1) == 1 {
		return 0
	}
	sigs := [?]posix.Signal{.SIGSEGV, .SIGABRT, .SIGBUS, .SIGFPE, .SIGILL, .SIGTERM, .SIGINT, .SIGHUP}
	fails: c.int = 0
	for s in sigs {
		sa: posix.sigaction_t
		sa.sa_handler = fatal_handler
		posix.sigemptyset(&sa.sa_mask)
		// no SA_RESTART: a blocking call returns EINTR and the caller sees it
		if posix.sigaction(s, &sa, nil) != .OK {
			fails += 1
		}
	}
	if libc_atexit(atexit_handler) != 0 {
		fails += 1
	}
	return fails
}

// With on = 1 the first SIGTERM/SIGINT sets a flag instead of killing: the engine
// finishes what it is doing and exits. The second one kills as before.
@(export, link_name = "pm_set_graceful")
pm_set_graceful :: proc "c" (on: c.int) {
	intrinsics.atomic_store(&graceful, i32(on))
}

@(export, link_name = "pm_drain_requested")
pm_drain_requested :: proc "c" () -> c.int {
	return c.int(intrinsics.atomic_load(&drain_flag))
}

foreign libc {
	@(link_name = "atexit")
	libc_atexit :: proc(f: proc "c" ()) -> c.int ---
}

// ---------------------------------------------------------------------------
// spawn

lock_spawn :: proc "contextless" () {
	for intrinsics.atomic_compare_exchange_strong(&spawn_lock, 0, 1) != 0 {
		intrinsics.cpu_relax()
	}
}

unlock_spawn :: proc "contextless" () {
	intrinsics.atomic_store(&spawn_lock, 0)
}

sleep_us :: proc "contextless" (us: i64) {
	ts := posix.timespec{tv_sec = posix.time_t(us / 1_000_000), tv_nsec = c.long((us % 1_000_000) * 1000)}
	posix.nanosleep(&ts, nil)
}

// Start argv[0] (a NULL-terminated array, as for execve) in `slot`, in a session
// of its own, with the environment of the engine, stdin from /dev/null, stdout
// and stderr appended to log_path (NULL or "" for /dev/null).
// Returns the pid, or a negative errno-like value:
//   -22 bad argument, -16 slot in use, -errno from pipe/fork.
@(export, link_name = "pm_spawn")
pm_spawn :: proc "c" (slot: c.int, argv: [^]cstring, log_path: cstring) -> c.int {
	if slot < 0 || slot >= MAX_SLOTS || argv == nil || argv[0] == nil {
		return -22
	}
	lock_spawn()
	defer unlock_spawn()
	if slots[slot].pid > 0 {
		return -16
	}

	// open the log before fork, so the child needs no allocation
	logfd: posix.FD = -1
	if log_path != nil && (cast([^]u8)log_path)[0] != 0 {
		logfd = posix.open(log_path, {.WRONLY, .CREAT, .APPEND, .CLOEXEC}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
	}
	nullfd := posix.open("/dev/null", {.RDWR, .CLOEXEC})

	life: [2]c.int
	if pipe2(&life, O_CLOEXEC) != 0 {
		e := c.int(posix.errno())
		if logfd >= 0 {posix.close(logfd)}
		posix.close(nullfd)
		return -e
	}

	parent := posix.getpid()
	pid := posix.fork()
	if pid < 0 {
		e := c.int(posix.errno())
		posix.close(posix.FD(life[0]))
		posix.close(posix.FD(life[1]))
		if logfd >= 0 {posix.close(logfd)}
		posix.close(nullfd)
		return -e
	}
	if pid == 0 {
		// ---- the browser child: system calls only
		posix.setsid()
		prctl(PR_SET_PDEATHSIG, c.ulong(posix.Signal.SIGKILL))
		if posix.getppid() != parent {
			posix._exit(126) // the engine died between fork and here
		}
		set: posix.sigset_t
		posix.sigemptyset(&set)
		posix.sigprocmask(.SETMASK, &set, nil)
		out := logfd if logfd >= 0 else nullfd
		posix.dup2(nullfd, 0)
		posix.dup2(out, 1)
		posix.dup2(out, 2)
		posix.execve(argv[0], argv, environ)
		posix._exit(127)
	}

	// ---- parent
	if logfd >= 0 {posix.close(logfd)}
	posix.close(nullfd)
	// the child's setsid makes its pgid its pid; wait (briefly) until it did
	for _ in 0 ..< 2000 {
		if posix.getpgid(pid) == pid {break}
		sleep_us(100)
	}
	intrinsics.atomic_store(&slots[slot].pgid, i32(pid))
	intrinsics.atomic_store(&slots[slot].pid, i32(pid))
	slots[slot].life_wr = i32(life[1]) + 1

	wd := posix.fork()
	if wd == 0 {
		// ---- the watchdog: blocks on the pipe; EOF means the engine is gone
		posix.setsid()
		posix.close(posix.FD(life[1]))
		for i in 0 ..< MAX_SLOTS {
			if slots[i].life_wr > 0 {
				posix.close(posix.FD(slots[i].life_wr - 1))
			}
		}
		nfd := posix.open("/dev/null", {.RDWR})
		if nfd >= 0 {
			posix.dup2(nfd, 0)
			posix.dup2(nfd, 1)
			posix.dup2(nfd, 2)
		}
		for {
			b: [1]u8
			n := posix.read(posix.FD(life[0]), raw_data(b[:]), 1)
			if n < 0 && posix.errno() == .EINTR {
				continue
			}
			if n == 1 && b[0] == 'D' {
				posix._exit(0) // disarmed: the engine already killed the group
			}
			break
		}
		posix.kill(posix.pid_t(-pid), .SIGKILL)
		posix.kill(posix.pid_t(pid), .SIGKILL)
		posix._exit(0)
	}
	posix.close(posix.FD(life[0]))
	slots[slot].watchdog = i32(wd) // -1 if the fork failed: PDEATHSIG still holds
	return c.int(pid)
}

// ---------------------------------------------------------------------------
// queries

@(export, link_name = "pm_pid")
pm_pid :: proc "c" (slot: c.int) -> c.int {
	if slot < 0 || slot >= MAX_SLOTS {return 0}
	return c.int(intrinsics.atomic_load(&slots[slot].pid))
}

// 1 if the browser's main process runs (a zombie, or one that exited, is 0).
// A browser found dead is reaped and the slot freed.
@(export, link_name = "pm_alive")
pm_alive :: proc "c" (slot: c.int) -> c.int {
	if slot < 0 || slot >= MAX_SLOTS {return 0}
	lock_spawn()
	defer unlock_spawn()
	pid := slots[slot].pid
	if pid <= 0 {return 0}
	st: c.int
	r := posix.waitpid(posix.pid_t(pid), &st, {.NOHANG})
	if r == 0 {return 1}
	// exited (r == pid) or no such child: finish the slot
	finish_slot(int(slot))
	return 0
}

// the exit status of the last dead browser of the slot is not kept: the engine
// only needs "alive or not"

finish_slot :: proc "contextless" (slot: int) {
	pg := slots[slot].pgid
	if pg > 1 {
		posix.kill(posix.pid_t(-pg), .SIGKILL) // anything left of the tree
	}
	disarm(slot)
	slots[slot].pid = 0
	intrinsics.atomic_store(&slots[slot].pgid, 0)
	intrinsics.atomic_store(&slots[slot].pid, 0)
}

disarm :: proc "contextless" (slot: int) {
	if slots[slot].life_wr > 0 {
		b: [1]u8 = {'D'}
		posix.write(posix.FD(slots[slot].life_wr - 1), raw_data(b[:]), 1)
		posix.close(posix.FD(slots[slot].life_wr - 1))
		slots[slot].life_wr = 0
	}
	if slots[slot].watchdog > 0 {
		st: c.int
		posix.waitpid(posix.pid_t(slots[slot].watchdog), &st, {})
		slots[slot].watchdog = 0
	}
}

// Parse /proc/<pid>/stat: state, ppid, pgrp, rss (pages). false if unreadable.
read_stat :: proc "contextless" (pid: int, state: ^u8, pgrp: ^int, rss_pages: ^int, cpu_ticks: ^int) -> bool {
	path: [64]u8
	n := 0
	for ch in transmute([]u8)string("/proc/") {path[n] = ch; n += 1}
	digits: [20]u8
	d := 0
	v := pid
	if v == 0 {digits[0] = '0'; d = 1}
	for v > 0 {digits[d] = u8('0' + v % 10); v /= 10; d += 1}
	for i := d - 1; i >= 0; i -= 1 {path[n] = digits[i]; n += 1}
	for ch in transmute([]u8)string("/stat") {path[n] = ch; n += 1}
	path[n] = 0
	fd := posix.open(cstring(raw_data(path[:])), {})
	if fd < 0 {return false}
	buf: [1024]u8
	got := posix.read(fd, raw_data(buf[:]), len(buf))
	posix.close(fd)
	if got <= 0 {return false}
	// the command name is in parentheses and may hold spaces and parentheses: go to the last ')'
	last := -1
	for i in 0 ..< int(got) {
		if buf[i] == ')' {last = i}
	}
	if last < 0 || last + 2 >= int(got) {return false}
	i := last + 2
	state^ = buf[i]
	i += 2
	// fields after the state: ppid pgrp session tty_nr tpgid flags minflt cminflt majflt cmajflt utime stime cutime cstime priority nice num_threads itrealvalue starttime vsize rss
	field := 0
	cur := 0
	have := false
	for ; i < int(got); i += 1 {
		ch := buf[i]
		if ch >= '0' && ch <= '9' {
			cur = cur * 10 + int(ch - '0')
			have = true
		} else if ch == ' ' || ch == '\n' || ch == '-' && !have {
			if ch == '-' {
				continue
			}
			if have {
				// field 0 = ppid, 1 = pgrp, 20 = rss
				if field == 1 {pgrp^ = cur}
				if field == 10 {cpu_ticks^ = cur} // utime
				if field == 11 {cpu_ticks^ += cur} // stime
				if field == 20 {rss_pages^ = cur; return true}
				field += 1
				cur = 0
				have = false
			}
		}
	}
	return false
}

// Count the processes of the slot's group: live ones, zombies, their
// resident memory (kB, summed; shared pages are counted once per process, the
// engine measures PSS itself) and their CPU time so far. Walks /proc; returns the live count, or -1.
@(export, link_name = "pm_group_stats")
pm_group_stats :: proc "c" (slot: c.int, live: ^c.int, zombies: ^c.int, rss_kb: ^c.long, cpu_ticks: ^c.long) -> c.int {
	if slot < 0 || slot >= MAX_SLOTS {return -1}
	return group_census(slots[slot].pgid, live, zombies, rss_kb, cpu_ticks)
}

group_census :: proc "contextless" (pgid: i32, live: ^c.int, zombies: ^c.int, rss_kb: ^c.long, cpu_ticks: ^c.long) -> c.int {
	l, z: c.int
	kb, cpu: c.long
	if pgid > 1 {
		dir := posix.opendir("/proc")
		if dir == nil {return -1}
		for {
			ent := posix.readdir(dir)
			if ent == nil {break}
			pid := 0
			ok := true
			k := 0
			for k < len(ent.d_name) && ent.d_name[k] != 0 {
				ch := u8(ent.d_name[k])
				if ch < '0' || ch > '9' {ok = false; break}
				pid = pid * 10 + int(ch - '0')
				k += 1
			}
			if !ok || k == 0 {continue}
			st: u8
			pg, rss, cp: int
			if !read_stat(pid, &st, &pg, &rss, &cp) {continue}
			if pg != int(pgid) {continue}
			cpu += c.long(cp)
			if st == 'Z' {z += 1} else {l += 1; kb += c.long(rss) * 4}
		}
		posix.closedir(dir)
	}
	if live != nil {live^ = l}
	if zombies != nil {zombies^ = z}
	if rss_kb != nil {rss_kb^ = kb}
	if cpu_ticks != nil {cpu_ticks^ = cpu} // clock ticks (usually 100/s) of the live and zombie members
	return l
}

// ---------------------------------------------------------------------------
// kill

// SIGKILL the slot's whole group, reap the browser, disarm the watchdog, and
// wait (up to 2 s) until no live process of the group is left. Returns how
// many live processes of the group remain (0: clean), or -1 for a bad slot.
@(export, link_name = "pm_kill")
pm_kill :: proc "c" (slot: c.int) -> c.int {
	if slot < 0 || slot >= MAX_SLOTS {return -1}
	lock_spawn()
	defer unlock_spawn()
	return kill_slot(int(slot))
}

kill_slot :: proc "contextless" (slot: int) -> c.int {
	pg := slots[slot].pgid
	pid := slots[slot].pid
	if pid <= 0 {return 0}
	if pg > 1 {posix.kill(posix.pid_t(-pg), .SIGKILL)}
	posix.kill(posix.pid_t(pid), .SIGKILL)
	st: c.int
	for _ in 0 ..< 4000 {
		r := posix.waitpid(posix.pid_t(pid), &st, {.NOHANG})
		if r != 0 {break}
		sleep_us(500)
	}
	left: c.int
	for _ in 0 ..< 4000 {
		left = group_census(pg, nil, nil, nil, nil)
		if left <= 0 {break}
		posix.kill(posix.pid_t(-pg), .SIGKILL)
		sleep_us(500)
	}
	disarm(slot)
	intrinsics.atomic_store(&slots[slot].pgid, 0)
	intrinsics.atomic_store(&slots[slot].pid, 0)
	return max(left, 0)
}

// Kill every slot. Returns the number of live processes left over (0: clean).
@(export, link_name = "pm_kill_all")
pm_kill_all :: proc "c" () -> c.int {
	lock_spawn()
	defer unlock_spawn()
	left: c.int
	for i in 0 ..< MAX_SLOTS {
		left += kill_slot(i)
	}
	return left
}

// ---------------------------------------------------------------------------
// self tests of the fail-safe paths (the CI harness drives these through the engine)

// kind 1: panic(), 2: assert(false), 3: a null write (SIGSEGV), 4: abort()
@(export, link_name = "pm_selftest_crash")
pm_selftest_crash :: proc "c" (kind: c.int) {
	context = runtime.default_context()
	context.assertion_failure_proc = assertion_failure
	switch kind {
	case 1:
		panic("procman self test: panic")
	case 2:
		n := int(kind) - 2
		assert(n != 0, "procman self test: assert")
	case 3:
		p: ^int = nil
		intrinsics.volatile_store(p, 1)
	case 4:
		posix.abort()
	}
}

@(export, link_name = "pm_version")
pm_version :: proc "c" () -> cstring {
	return "procman 1 (linux)"
}
