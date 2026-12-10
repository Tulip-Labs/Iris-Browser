// What keeps it light. Iris, the compositor and Chromium should cost nothing while nothing
// changes, and tabs you are not looking at should cost little.
//
//   frozen      a tab out of sight for freeze_after_s seconds is frozen
//               (Page.setWebLifecycleState): its scripts, timers and animations stop, so it
//               uses no CPU; it wakes, where it was, when it is shown again. Never a tab that
//               plays sound or is loading.
//   discarded   a tab out of sight for discard_after_s seconds is closed in Chromium and kept
//               as its address and scroll position: its renderer's memory is freed
//               completely. Showing it loads the address again (what the page held in
//               memory, a half-typed form, is gone; a page that was the result of a form's
//               POST loads as a GET). Never a tab that plays sound, is loading, has a dialog
//               or a question open, or is a pop-up that talks to its opener.
//   idle        no input, no frame, no event for IDLE_S seconds: Chromium is asked to give
//               back what it can (Memory.simulatePressureNotification), once. Nothing runs
//               on a timer while the engine is quiet: there is one deadline timer for the
//               tabs (armed for the nearest deadline only, none when there is none), and one
//               one-shot for the idle moment.
//
// The numbers (freeze 60 s, discard 30 min, renderer limit and V8 heap by the machine's
// memory) are the options' (options.odin: Memory_Policy); CI measures what they do.
package iris

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

foreign import libc_heap "system:c"
@(default_calling_convention = "c")
foreign libc_heap {
	malloc_trim :: proc(pad: uint) -> i32 ---
	mallopt :: proc(param: i32, value: i32) -> i32 ---
}

/// Iris's own heap stays small: at most two malloc arenas (a worker thread that builds the Shields
/// engine otherwise keeps an arena of its own, tens of MB, for the rest of the run), and what the
/// allocator holds free goes back to the system when a big piece of work is done and when idle.
/// Measured on the CI runner (software GL, first run, Shields lists compiled): Iris 330 MB at start
/// against 230 MB with the lists cached, the difference being freed heap that was never returned.
lite_heap_init :: proc() {
	M_ARENA_MAX :: i32(-8)
	mallopt(M_ARENA_MAX, 2)
}

lite_heap_trim :: proc() {
	malloc_trim(0)
}

/// a moment after a big allocation burst (the Shields engine was made): the free heap goes back
lite_heap_trim_soon :: proc() {
	after(3000, proc(_: rawptr) { lite_heap_trim() }, nil)
}

/// seconds without anything happening before Chromium is asked to give memory back
IDLE_S :: 20.0

Lite :: struct {
	timer:      u32,
	due:        f64,
	idle_timer: u32,
	last:       f64,
	trimmed:    bool,
	frozen_n, discarded_n, restored_n, trims_n: int,
}

lite: Lite

/// the machine's memory, in MB (0 when unknown)
machine_mb :: proc() -> int {
	data, err := os.read_entire_file("/proc/meminfo", context.temp_allocator)
	if err != nil do return 0
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if strings.has_prefix(line, "MemTotal:") {
			f := strings.fields(line, context.temp_allocator)
			if len(f) >= 2 {
				kb, _ := strconv.parse_int(f[1])
				return kb / 1024
			}
		}
	}
	return 0
}

/// the policy as it is applied: the options' numbers, and where they say 0 ("by the machine")
/// numbers chosen by its memory: a small machine gets a limit on renderers and on V8's heap, a
/// large one none (site isolation keeps a process for each site, which is the safer thing)
memory_policy :: proc() -> Memory_Policy {
	m := engine_opts.memory
	mb := machine_mb()
	if m.renderer_limit == 0 && mb > 0 {
		switch {
		case mb <= 4096: m.renderer_limit = 8
		case mb <= 8192: m.renderer_limit = 16
		}
	}
	if m.js_heap_mb == 0 && mb > 0 {
		switch {
		case mb <= 4096: m.js_heap_mb = 768
		case mb <= 8192: m.js_heap_mb = 1536
		}
	}
	// for measuring: IRIS_ENGINE_LOW_END=1 or 0 says so, whatever the options
	switch env("IRIS_ENGINE_LOW_END") {
	case "1": m.low_end_mode = true
	case "0": m.low_end_mode = false
	}
	if v := env("IRIS_ENGINE_FREEZE_S"); len(v) > 0 { if n, ok := strconv.parse_int(v); ok do m.freeze_after_s = n }
	if v := env("IRIS_ENGINE_DISCARD_S"); len(v) > 0 { if n, ok := strconv.parse_int(v); ok do m.discard_after_s = n }
	return m
}

lite_start :: proc() {
	lite.last = mono_s()
	lite_schedule()
	engine_activity()
}

lite_stop :: proc() {
	for s in ([?]^u32{&lite.timer, &lite.idle_timer}) {
		if s^ != 0 {
			g_source_remove(s^)
			s^ = 0
		}
	}
}

// ---------------------------------------------------------------- idle

/// something happened (input, a frame, an event): the idle moment is later. Costs a store;
/// the timer is armed only if it is not
engine_activity :: proc() {
	lite.last = mono_s()
	lite.trimmed = false
	if lite.idle_timer == 0 && ce.state == .Ready do lite_arm_idle(IDLE_S)
}

@(private="file") lite_arm_idle :: proc(s: f64) {
	lite.idle_timer = after(u32(s * 1000) + 50, proc(_: rawptr) {
		lite.idle_timer = 0
		if ce.state != .Ready do return
		left := lite.last + IDLE_S - mono_s()
		if left > 0.1 {
			lite_arm_idle(left)
			return
		}
		lite_trim()
	}, nil)
}

/// quiet for IDLE_S: Chromium gives back what it can, once until something happens again
@(private="file") lite_trim :: proc() {
	if lite.trimmed || env("IRIS_ENGINE_TRIM") == "0" do return
	lite.trimmed = true
	lite.trims_n += 1
	cdp_fire("", "Memory.simulatePressureNotification", `{"level":"moderate"}`)
	lite_heap_trim()
	engine_log("idle: Chromium was asked to give memory back, and Iris's own free heap was returned")
}

// ---------------------------------------------------------------- freezing and discarding

/// whether a tab may be frozen or discarded at all
@(private="file") lite_spared :: proc(g: ^Cr_Tab) -> bool {
	t := g.tab
	if t == nil || !g.attached || g.closing do return true
	if t == ce.shown || g.bg_since == 0 do return true
	if t.audio || g.busy || t.loading || t.held do return true
	for _, a in b.open do if a.tab_id == t.id do return true
	return false
}

/// the time each background tab's next step is due; the nearest one arms the one timer
lite_schedule :: proc() {
	if lite.timer != 0 {
		g_source_remove(lite.timer)
		lite.timer = 0
	}
	if ce.state != .Ready do return
	m := memory_policy()
	next := f64(0)
	for t in b.tabs {
		g := t.cv
		if g == nil || lite_spared(g) do continue
		due := f64(0)
		switch g.life {
		case .Live:
			if m.freeze_after_s > 0 {
				due = g.bg_since + f64(m.freeze_after_s)
			} else if m.discard_after_s > 0 {
				due = g.bg_since + f64(m.discard_after_s)
			}
		case .Frozen:
			if m.discard_after_s > 0 do due = g.bg_since + f64(m.discard_after_s)
		case .Discarded:
		}
		if due > 0 && (next == 0 || due < next) do next = due
	}
	if next == 0 do return
	wait := max(next - now_s(), 0)
	lite.due = next
	lite.timer = after(u32(wait * 1000) + 20, proc(_: rawptr) {
		lite.timer = 0
		lite_step()
		lite_schedule()
	}, nil)
}

/// every tab whose time has come takes its step
@(private="file") lite_step :: proc() {
	m := memory_policy()
	now := now_s()
	for t in b.tabs {
		g := t.cv
		if g == nil || lite_spared(g) do continue
		idle := now - g.bg_since
		switch g.life {
		case .Live:
			if m.discard_after_s > 0 && idle >= f64(m.discard_after_s) && m.freeze_after_s == 0 {
				lite_discard(g)
			} else if m.freeze_after_s > 0 && idle >= f64(m.freeze_after_s) {
				lite_freeze(g)
			}
		case .Frozen:
			if m.discard_after_s > 0 && idle >= f64(m.discard_after_s) do lite_discard(g)
		case .Discarded:
		}
	}
}

@(private="file") lite_freeze :: proc(g: ^Cr_Tab) {
	t := g.tab
	// where it was, for a discard later (a frozen page runs no script to ask)
	tab_run_in(g, "window.scrollY", false, proc(t: ^Tab, result: string) {
		g := t.cv
		if g == nil || g.life != .Live || lite_spared(g) do return
		if f, ok := strconv.parse_f64(result); ok do g.discard_scroll = f
		g.life = .Frozen
		lite.frozen_n += 1
		cdp_fire(g.session, "Page.setWebLifecycleState", `{"state":"frozen"}`)
		// (not Memory.forciblyPurgeJavaScriptMemory here: it simulates Chromium's out-of-memory
		// intervention, which stops the page for good: after the wake no timer ran and no script
		// could be evaluated ("Cannot find default execution context"), measured on the CI runner)
		engine_log("tab %d frozen (out of sight)", t.id)
	}, t)
}

/// a frozen tab runs again, where it was
lite_wake :: proc(g: ^Cr_Tab) {
	if g.life != .Frozen do return
	g.life = .Live
	if len(g.session) > 0 do cdp_fire(g.session, "Page.setWebLifecycleState", `{"state":"active"}`)
	engine_log("tab %d woke", g.tab != nil ? g.tab.id : 0)
	if ce.test_hooks && g.tab != nil {
		// what the page says of itself a moment after (a test run only)
		for ms in ([2]u32{1500, 4000}) do after(ms, proc(d: rawptr) {
			t := tab_by_id(int(uintptr(d)))
			if t == nil || t.cv == nil do return
			tab_run_in(t.cv, "document.visibilityState + ' focus=' + document.hasFocus() + ' t=' + Math.round(performance.now()) + ' n=' + (typeof n === 'number' ? n : '-')", false, proc(t: ^Tab, result: string) {
				engine_log("test: tab %d after waking: %s", t.id, result)
			}, t)
		}, rawptr(uintptr(g.tab.id)))
	}
}

@(private="file") lite_discard :: proc(g: ^Cr_Tab) {
	t := g.tab
	if t == nil || len(g.target_id) == 0 do return
	// the address the page is at, not the one it was asked for
	url := len(g.cr_url) > 0 && g.cr_url != "about:blank" ? g.cr_url : t.url
	if len(url) == 0 || url == "about:blank" || strings.has_prefix(url, "chrome-error:") do return
	set_str(&g.discard_url, url)
	if g.life == .Live {
		// scroll position read before the page goes (a frozen one had it read when it froze)
		tab_run_in(g, "window.scrollY", false, proc(t: ^Tab, result: string) {
			g := t.cv
			if g == nil || g.life == .Discarded || lite_spared(g) do return
			if f, ok := strconv.parse_f64(result); ok do g.discard_scroll = f
			lite_discard_now(g)
		}, t)
		return
	}
	lite_discard_now(g)
}

@(private="file") lite_discard_now :: proc(g: ^Cr_Tab) {
	t := g.tab
	if len(g.target_id) == 0 do return
	engine_log("tab %d discarded (out of sight): %s at %.0f", t.id, g.discard_url, g.discard_scroll)
	g.closing = true
	cdp_fire("", "Target.closeTarget", fmt.tprintf(`{{"targetId":"%s"}}`, g.target_id))
	delete_key(&ce.targets, g.target_id)
	if len(g.session) > 0 do delete_key(&ce.sessions, g.session)
	for c in g.children {
		delete_key(&ce.sessions, c)
		delete(c)
	}
	clear(&g.children)
	set_str(&g.target_id, "")
	set_str(&g.session, "")
	// the page made again has a main frame of its own: the old one's id would hide its loading events
	set_str(&g.main_frame, "")
	g.iso_ctx = 0
	g.created, g.attached, g.fetch_on, g.busy = false, false, false, false
	g.life = .Discarded
	lite.discarded_n += 1
	clear(&g.audio)
}

/// a discarded tab is shown: it loads again, at the scroll position it had
lite_restore :: proc(g: ^Cr_Tab) {
	t := g.tab
	if t == nil || g.life != .Discarded || ce.state != .Ready do return
	engine_log("tab %d restored: %s", t.id, g.discard_url)
	g.life = .Live
	g.closing = false
	g.bg_since = 0
	set_str(&g.pending_url, g.discard_url)
	set_str(&g.nav_url, g.discard_url)
	g.restore_scroll = g.discard_scroll
	g.discard_scroll = 0
	set_str(&g.discard_url, "")
	lite.restored_n += 1
	cr_create_target(t)
}

/// the numbers for the log
lite_stats :: proc() -> string {
	return fmt.tprintf("frozen=%d discarded=%d restored=%d trims=%d", lite.frozen_n, lite.discarded_n, lite.restored_n, lite.trims_n)
}

@(test) test_memory_policy_by_machine :: proc(t: ^testing.T) {
	// whatever the machine, a number the options chose is kept
	saved := engine_opts
	defer engine_opts = saved
	engine_opts.memory.renderer_limit = 5
	engine_opts.memory.js_heap_mb = 300
	m := memory_policy()
	testing.expect_value(t, m.renderer_limit, 5)
	testing.expect_value(t, m.js_heap_mb, 300)
}
