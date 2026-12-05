// The engine's supply: Iris downloads the latest Stable of Chrome for Testing
// when it has no Chromium, keeps it current in the background, and runs it
// apart from everything else (the logic is in ../cft; this file is Iris's
// side of it: HTTPS through libsoup on a worker thread, toasts, the data folder).
//
// What the engine agent calls:
//   chromium_ensure() -> (binary_path, version, ok)   blocks: call it on a thread
//       (chromium_ensure_async runs it on one and calls back on the main loop).
//       The program to run, from <data>/chromium/current; the first start
//       downloads it. Never swaps a running browser: a staged update takes over here, at start.
//   chromium_update_check_async()                      at most daily, after startup; downloads a
//       newer Stable into next/, which chromium_ensure switches to at the next start
//   chromium_update_now_async()                        the manual command (ignores the day limit)
//   chromium_rollback() -> (version, ok)               the engine could not run the current one:
//       the version before it is current again, and the bad one is not fetched again
//   chromium_status() / chromium_first_run_lines()     what a first-run screen shows (ASCII)
//   IRIS_CHROMIUM_BIN=/path/to/chrome skips all of it (CI, a Chromium you built).
//
// Integrity, plainly: Chrome for Testing publishes no checksums or signatures.
// The download is protected by HTTPS to storage.googleapis.com and nothing more
// (the zip's CRC-32s catch damage, not tampering). Iris never redistributes Chromium.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "base:runtime"
import "../cft"

foreign import soup_fetch "system:soup-3.0"
foreign import gio_fetch "system:gio-2.0"

GInputStream :: struct {}

@(default_calling_convention = "c")
foreign soup_fetch {
	soup_session_send :: proc(session: ^SoupSession, msg: ^SoupMessage, cancellable: ^GCancellable, error: ^^GError) -> ^GInputStream ---
	soup_session_set_timeout :: proc(session: ^SoupSession, timeout: u32) ---
	soup_session_set_idle_timeout :: proc(session: ^SoupSession, timeout: u32) ---
	soup_message_get_response_headers :: proc(msg: ^SoupMessage) -> ^SoupMessageHeaders ---
	soup_message_headers_get_one :: proc(hdrs: ^SoupMessageHeaders, name: cstring) -> cstring ---
	soup_message_headers_get_content_length :: proc(hdrs: ^SoupMessageHeaders) -> i64 ---
	soup_message_headers_get_content_range :: proc(hdrs: ^SoupMessageHeaders, start: ^i64, end: ^i64, total_length: ^i64) -> gboolean ---
}

@(default_calling_convention = "c")
foreign gio_fetch {
	g_input_stream_read :: proc(stream: ^GInputStream, buffer: rawptr, count: uint, cancellable: ^GCancellable, error: ^^GError) -> int ---
	g_input_stream_close :: proc(stream: ^GInputStream, cancellable: ^GCancellable, error: ^^GError) -> gboolean ---
}

CHROMIUM_IO_TIMEOUT_S :: 30

/// one request on the calling thread (a worker's): its own session, the body in pieces
@(private="file") soup_get :: proc(user: rawptr, req: cft.Request, on_head: proc(user: rawptr, h: ^cft.Head) -> bool, on_body: proc(user: rawptr, data: []u8) -> bool, cb: rawptr) -> (cft.Net_Error, string) {
	session := soup_session_new()
	defer g_object_unref(session)
	soup_session_set_timeout(session, CHROMIUM_IO_TIMEOUT_S)
	soup_session_set_idle_timeout(session, CHROMIUM_IO_TIMEOUT_S)
	msg := soup_message_new("GET", strings.clone_to_cstring(req.url, context.temp_allocator))
	if msg == nil do return .Other, "bad address"
	defer g_object_unref(msg)
	h := soup_message_get_request_headers(msg)
	soup_message_headers_append(h, "User-Agent", USER_AGENT)
	if req.range_from > 0 {
		soup_message_headers_append(h, "Range", fmt.ctprintf("bytes=%d-", req.range_from))
		if req.if_range != "" do soup_message_headers_append(h, "If-Range", strings.clone_to_cstring(req.if_range, context.temp_allocator))
	}
	if req.if_none_match != "" do soup_message_headers_append(h, "If-None-Match", strings.clone_to_cstring(req.if_none_match, context.temp_allocator))
	gerr: ^GError
	stream := soup_session_send(session, msg, nil, &gerr)
	if stream == nil {
		text := "no answer"
		if gerr != nil {
			text = strings.clone(string(gerr.message), context.temp_allocator)
			g_error_free(gerr)
		}
		if strings.contains(text, "imed out") do return .Timeout, text
		return .Offline, text
	}
	defer {
		g_input_stream_close(stream, nil, nil)
		g_object_unref(stream)
	}
	rh := soup_message_get_response_headers(msg)
	head := cft.Head{status = int(soup_message_get_status(msg)), length = -1, range_start = -1}
	if soup_message_headers_get_one(rh, "Content-Length") != nil do head.length = soup_message_headers_get_content_length(rh)
	if e := soup_message_headers_get_one(rh, "ETag"); e != nil do head.etag = strings.clone(string(e), context.temp_allocator)
	end: i64
	if soup_message_headers_get_content_range(rh, &head.range_start, &end, &head.range_total) == 0 do head.range_start = -1
	if !on_head(cb, &head) do return .Stopped, ""
	buf := make([]u8, 64 * 1024, context.temp_allocator)
	for {
		gerr = nil
		n := g_input_stream_read(stream, raw_data(buf), uint(len(buf)), nil, &gerr)
		if n < 0 {
			text := "the connection broke"
			if gerr != nil {
				text = strings.clone(string(gerr.message), context.temp_allocator)
				g_error_free(gerr)
			}
			return .Interrupted, text
		}
		if n == 0 do break
		if !on_body(cb, buf[:n]) do return .Stopped, ""
	}
	return .None, ""
}

// ---------------------------------------------------------------- the fetcher Iris uses

@(private="file") fetch_f: cft.Fetcher
@(private="file") fetch_ready: bool
@(private="file") fetch_mu: sync.Mutex
@(private="file") fetch_busy: bool // a worker is on the fetcher (ensure or an update)
@(private="file") next_check_timer: u32

@(private="file") fetcher :: proc() -> ^cft.Fetcher {
	sync.lock(&fetch_mu)
	defer sync.unlock(&fetch_mu)
	if !fetch_ready {
		fetch_ready = true
		cft.fetcher_init(&fetch_f, strings.clone(data_path("chromium")), cft.Transport{nil, soup_get})
		// the tests' own server: on this machine only, never a list from anywhere else
		if u := env("IRIS_CHROMIUM_LKG_URL"); strings.has_prefix(u, "http://127.0.0.1:") || strings.has_prefix(u, "http://localhost:") {
			fetch_f.lkg_url = strings.clone(u)
			fetch_f.loopback = true
		}
		fetch_f.on_phase = chromium_on_phase
	}
	return &fetch_f
}

/// Tells the toast what is happening, from the worker (the loop shows it).
@(private="file") chromium_on_phase :: proc(user: rawptr, phase: cft.Phase, version: string, first_run: bool) {
	text: string
	#partial switch phase {
	case .Downloading:
		text = fmt.tprintf("Fetching Chromium %s (Chrome for Testing, Stable)%s", version, first_run ? ": needed once" : " in the background")
	case .Done:
		text = first_run ? fmt.tprintf("Chromium %s is ready", version) : fmt.tprintf("Chromium %s is ready: it takes over the next time Iris starts", version)
	}
	if len(text) > 0 do toast_from_thread(text)
}

@(private="file") toast_from_thread :: proc(text: string) {
	t := new(string)
	t^ = strings.clone(text)
	idle(proc(d: rawptr) {
		t := cast(^string)d
		defer { delete(t^); free(t) }
		if b.win.display != nil do browser_toast(t^)
	}, t)
}

/// the engine's own program: IRIS_CHROMIUM_BIN when it is set, else the build in <data>/chromium
chromium_ensure :: proc() -> (binary_path: string, version: string, ok: bool) {
	if bin := env("IRIS_CHROMIUM_BIN"); len(bin) > 0 {
		out, good := cft.smoke_run(bin, "")
		if !good {
			fmt.eprintfln("IRIS_CHROMIUM_BIN (%s) does not run: %s", bin, out)
			return "", "", false
		}
		// "Google Chrome for Testing 158.0.8127.107" -> the last word
		v := out
		if i := strings.last_index_byte(strings.trim_space(out), ' '); i >= 0 do v = strings.trim_space(out)[i + 1:]
		return strings.clone(bin), strings.clone(v), true
	}
	f := fetcher()
	sync.atomic_store(&fetch_busy, true)
	defer sync.atomic_store(&fetch_busy, false)
	bin, v, fail := cft.ensure(f)
	if fail.kind != .None {
		fmt.eprintln(fail.msg)
		return "", "", false
	}
	return bin, v, true
}

@(private="file") Ensure_Job :: struct {
	done:    proc(binary, version: string, ok: bool, data: rawptr),
	data:    rawptr,
	binary:  string,
	version: string,
	ok:      bool,
}

/// chromium_ensure on a thread of its own; done runs on the main loop (the strings are done's to keep)
chromium_ensure_async :: proc(done: proc(binary, version: string, ok: bool, data: rawptr), data: rawptr) {
	job := new(Ensure_Job)
	job.done, job.data = done, data
	thread.create_and_start_with_poly_data(job, proc(job: ^Ensure_Job) {
		job.binary, job.version, job.ok = chromium_ensure()
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		idle(proc(d: rawptr) {
			job := cast(^Ensure_Job)d
			job.done(job.binary, job.version, job.ok, job.data)
			free(job)
		}, job)
	}, init_context = main_context, self_cleanup = true)
}

/// what a first-run screen shows (temporary memory): empty when nothing is being fetched
chromium_status :: proc() -> cft.Status {
	if !fetch_ready do return {}
	return cft.fetcher_status(fetcher())
}

/// the lines of the first-run screen, plain ASCII: what Iris is doing and why
chromium_first_run_lines :: proc() -> []string {
	s := chromium_status()
	lines := make([dynamic]string, context.temp_allocator)
	if s.phase == .Failed {
		append(&lines, s.msg)
		append(&lines, "Connect to the network and start Iris again; it goes on from where it stopped.")
		return lines[:]
	}
	append(&lines, "Iris keeps its web engine apart from the app, and fetches it once.")
	append(&lines, "It is Chrome for Testing's Stable build, downloaded over HTTPS from Google.")
	append(&lines, "")
	for l in strings.split_lines(cft.status_text(s), context.temp_allocator) do append(&lines, l)
	return lines[:]
}

/// the engine could not run the current build: the one before it again
chromium_rollback :: proc() -> (version: string, ok: bool) {
	if env("IRIS_CHROMIUM_BIN") != "" do return "", false
	return cft.rollback(fetcher())
}

@(private="file") Update_Job :: struct {
	force: bool,
	res:   cft.Update_Result,
	ver:   string,
	fail:  cft.Fail_Kind,
	msg:   string,
}

/// The daily check, off the main thread; at most one worker on the fetcher at a time. Call it
/// from the main loop (a few seconds after start). It sets its own next wake-up for a day on,
/// a single timer and no polling.
chromium_update_check_async :: proc() {
	update_async(false)
}

/// the manual command: asks now, whatever the day
chromium_update_now_async :: proc() {
	update_async(true)
}

@(private="file") update_async :: proc(force: bool) {
	if env("IRIS_NO_UPDATE_CHECK") == "1" || env("IRIS_CHROMIUM_BIN") != "" do return
	if sync.atomic_exchange(&fetch_busy, true) {
		if force do browser_toast("Iris is already fetching Chromium")
		return
	}
	f := fetcher()
	job := new(Update_Job)
	job.force = force
	thread.create_and_start_with_poly_data(job, proc(job: ^Update_Job) {
		f := fetcher()
		res, ver, fail := cft.update_check(f, job.force)
		job.res, job.ver, job.fail = res, strings.clone(ver), fail.kind
		job.msg = strings.clone(fail.msg)
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		idle(proc(d: rawptr) {
			job := cast(^Update_Job)d
			defer { delete(job.ver); delete(job.msg); free(job) }
			sync.atomic_store(&fetch_busy, false)
			// the next look: a day on (the one timer; a failed one tries again at the next start too)
			if next_check_timer != 0 do g_source_remove(next_check_timer)
			next_check_timer = after(86_400_000 + 60_000, proc(_: rawptr) {
				next_check_timer = 0
				chromium_update_check_async()
			}, nil)
			switch job.res {
			case .Staged: // chromium_on_phase said it
			case .Up_To_Date: if job.force do browser_toast(fmt.tprintf("Chromium %s is the latest Stable", job.ver))
			case .Already_Staged: if job.force do browser_toast(fmt.tprintf("Chromium %s is ready: it takes over the next time Iris starts", job.ver))
			case .Skipped_Bad: if job.force do browser_toast(fmt.tprintf("Chromium %s did not run here; Iris keeps the one it has", job.ver))
			case .Skipped_Recent, .Busy:
			case .Failed:
				// asked by hand, or an engine that is not working: say so; a day-to-day network trouble stays quiet
				if job.force || job.fail != .Offline do browser_toast(job.msg)
			}
		}, job)
	}, init_context = main_context, self_cleanup = true)
	_ = f
}

// ---------------------------------------------------------------- a command line to try it

/// iris --chromium-fetch: what the first start does, on the terminal (also what CI runs);
/// iris --chromium-update: the manual check; iris --chromium-status: what is installed
chromium_fetch_cli :: proc(cmd: string) -> int {
	f := fetcher()
	f.on_phase = nil
	// progress on stderr, a line a second at most
	@(static) started: time.Time
	started = time.now()
	thread.create_and_start_with_poly_data(&started, proc(t0: ^time.Time) {
		last := ""
		for {
			s := cft.fetcher_status(fetcher())
			line := cft.status_text(s)
			// a line when the words change, not at every percent more of the same step
			tenth := s.total > 0 ? int(s.got * 10 / s.total) : 0
			key := fmt.tprintf("%v %s %d", s.phase, s.version, tenth)
			if key != last && s.phase != .Idle {
				fmt.eprintfln("[%5.1f s] %s", time.duration_seconds(time.since(t0^)), line)
				last = strings.clone(key, context.allocator)
			}
			cft.sleep_ms_default(250)
		}
	}, init_context = main_context, self_cleanup = true)
	switch cmd {
	case "--chromium-fetch":
		bin, v, ok := chromium_ensure() // says why on stderr when it cannot
		if !ok do return 1
		fmt.printfln("chromium %s", v)
		fmt.printfln("binary %s", bin)
		return 0
	case "--chromium-update":
		res, v, fail := cft.update_check(f, true)
		if fail.kind != .None {
			fmt.eprintln(fail.msg)
			return 1
		}
		fmt.printfln("update %v %s", res, v)
		return 0
	case "--chromium-status":
		cur, prev, nxt := cft.link_version(f, "current"), cft.link_version(f, "previous"), cft.link_version(f, "next")
		fmt.printfln("current %s", cur)
		fmt.printfln("previous %s", prev)
		fmt.printfln("next %s", nxt)
		if len(cur) > 0 do fmt.printfln("binary %s", cft.binary_path(f, cur))
		return 0
	}
	return 2
}

_ :: os
