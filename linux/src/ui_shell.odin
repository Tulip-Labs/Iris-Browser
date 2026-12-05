// ui_shell: the window shell of the remote-view build, as the owner's spec names it.
//
// The window, the renderer (GLES, text, the Swiss ASCII style), back, forward,
// the address field, the tabs and spaces are Iris's own (browser.odin, chrome.odin,
// render.odin, layout.odin): this build does not replace them with Raylib or SDL3,
// because Iris already owns the Wayland window, EGL, the layer-shell, text-input
// and clipboard code, and those would have to be written again for no gain.
// What the remote-view build adds around them is here:
//
//   - the viewport is the page rect that remote_view.odin fills with the nested
//     compositor's frames (not an embedded window: Wayland cannot reparent another
//     client's toplevel, and Chromium has no embedding API of the kind Iris wants (no CEF, no Electron), so the browser runs as a
//     client of a compositor Iris owns, and Iris shows that compositor's output);
//   - the browser is a child that cannot outlive Iris: remote_session.odin (a
//     guardian on a pipe, PDEATHSIG, SIGKILL to the process group);
//   - typing an address never blocks the window: the DevTools connection is a
//     pair of non-blocking pipes in the GLib loop, answered from the loop, never waited for.
//     The probe below measures that claim.
//
// The probe: a 4 ms timer notes how late it fires. A window thread that waits
// on the network or on the browser fires it late; one that is free does not.
// It runs only while the file PROBE exists in the engine's private folder (the
// CI creates it for the slow-navigation test), because a 4 ms wake-up is not
// free and an idle Iris must not do it.
package iris

import "core:fmt"
import "core:os"
import "core:sys/linux"
import gl "vendor:OpenGL"


Ui_Probe :: struct {
	timer:   u32,
	last:    f64,
	max_ms:  f64,
	late16:  int,
	ticks:   int,
}

ui_probe: Ui_Probe

UI_PROBE_MS :: 4

/// called each second (by the statistics line): follows the PROBE file
ui_probe_follow :: proc() {
	want := os.exists(fmt.tprintf("%s/PROBE", ce.dir))
	if want && ui_probe.timer == 0 {
		ui_probe = {}
		ui_probe.last = mono_s()
		ui_probe.timer = g_timeout_add_full(G_PRIORITY_DEFAULT, UI_PROBE_MS, proc "c" (d: rawptr) -> gboolean {
			context = main_context
			now := mono_s()
			late := (now - ui_probe.last) * 1000 - UI_PROBE_MS
			ui_probe.last = now
			ui_probe.ticks += 1
			if late > ui_probe.max_ms do ui_probe.max_ms = late
			if late > 16 do ui_probe.late16 += 1
			return 1
		}, nil, nil)
	} else if !want && ui_probe.timer != 0 {
		g_source_remove(ui_probe.timer)
		ui_probe.timer = 0
	}
}

/// what the probe saw since the last call, as a piece of the statistics line
ui_probe_take :: proc() -> string {
	if ui_probe.timer == 0 do return ""
	s := fmt.tprintf(" ui_stall_ms_max=%.1f ui_stalls_over_16ms=%d ui_ticks=%d", ui_probe.max_ms, ui_probe.late16, ui_probe.ticks)
	ui_probe.max_ms, ui_probe.late16, ui_probe.ticks = 0, 0, 0
	return s
}

// ---------------------------------------------------------------- what keeps the thread busy
// Every piece of work the window thread does (a draw, the capture's wayland
// events with their upload, the browser's answers, the bridge's events, the
// 40 ms tick) is timed in wall time and in the thread's own CPU time. A
// stall with wall far above cpu is the thread not being scheduled (the machine
// is busy); a stall with cpu near wall is the thread's own work. The longest
// of each kind goes into the statistics line, so a late timer can be pinned
// on something.

Ui_Kind :: enum { Draw, Capture, Cdp, Events, Tick }

Ui_Busy :: struct {
	n:                int,
	sum_ms:           f64,
	max_ms, max_cpu:  f64,
}

ui_busy: [Ui_Kind]Ui_Busy

Ui_Mark :: struct { wall, cpu: f64 }

@(private="file") thread_cpu_s :: proc() -> f64 {
	ts, _ := linux.clock_gettime(.THREAD_CPUTIME_ID)
	return f64(ts.time_sec) + f64(ts.time_nsec) / 1e9
}

ui_busy_start :: proc() -> Ui_Mark {
	return {mono_s(), thread_cpu_s()}
}

ui_busy_stop :: proc(k: Ui_Kind, m: Ui_Mark) {
	w := (mono_s() - m.wall) * 1000
	c := (thread_cpu_s() - m.cpu) * 1000
	e := &ui_busy[k]
	e.n += 1
	e.sum_ms += w
	if w > e.max_ms do e.max_ms = w
	if c > e.max_cpu do e.max_cpu = c
}

/// a draw is over: while measuring, wait for the GL work too, so a software
/// renderer's drawing is in the number
ui_draw_done :: proc(m: Ui_Mark) {
	if ce.stats_timer != 0 do gl.Finish()
	ui_busy_stop(.Draw, m)
}

/// the second's busy times, as a piece of the statistics line
ui_busy_take :: proc() -> string {
	s := ""
	names := [Ui_Kind]string{.Draw = "draw", .Capture = "capture", .Cdp = "cdp", .Events = "events", .Tick = "tick"}
	for k in Ui_Kind {
		e := ui_busy[k]
		if e.n == 0 do continue
		s = fmt.tprintf("%s busy_%s_n=%d busy_%s_ms_avg=%.1f busy_%s_ms_max=%.1f busy_%s_cpu_ms_max=%.1f", s, names[k], e.n, names[k], e.sum_ms / f64(e.n), names[k], e.max_ms, names[k], e.max_cpu)
		ui_busy[k] = {}
	}
	return s
}

