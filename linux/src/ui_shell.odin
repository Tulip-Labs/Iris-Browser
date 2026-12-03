// ui_shell: the window shell of the Gecko build, as the owner's spec names it.
//
// The window, the renderer (GLES, text, the Swiss ASCII style), back, forward,
// the address field, the tabs and spaces are Iris's own (browser.odin, chrome.odin,
// render.odin, layout.odin): this build does not replace them with Raylib or SDL3,
// because Iris already owns the Wayland window, EGL, the layer-shell, text-input
// and clipboard code, and those would have to be written again for no gain.
// What the Gecko build adds around them is here:
//
//   - the viewport is the page rect that gecko_view.odin fills with the nested
//     compositor's frames (not an embedded window: Wayland cannot reparent another
//     client's toplevel, and Gecko has no embedding API, so the browser runs as a
//     client of a compositor Iris owns, and Iris shows that compositor's output);
//   - the browser is a child that cannot outlive Iris: gecko_session.odin (a
//     guardian on a pipe, PDEATHSIG, SIGKILL to the process group);
//   - typing an address never blocks the window: the Marionette connection is a
//     non-blocking socket in the GLib loop, and with the bridge (ipc_bridge.rs) it
//     is another process altogether. The probe below measures that claim.
//
// The probe: a 4 ms timer notes how late it fires. A window thread that waits
// on the network or on the browser fires it late; one that is free does not.
// It runs only while the file PROBE exists in the engine's private folder (the
// CI creates it for the slow-navigation test), because a 4 ms wake-up is not
// free and an idle Iris must not do it.
package iris

import "core:fmt"
import "core:os"

when ENGINE_GECKO {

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
	want := os.exists(fmt.tprintf("%s/PROBE", gk.dir))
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

}
