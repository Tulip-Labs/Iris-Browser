// Iris for Linux: a browser with Falkon's engine (falkon/) and an interface
// of its own in Odin, on Wayland with EGL and OpenGL ES. No GTK, no X11.
//
// One loop runs everything: GLib's. The compositor's socket, the key-repeat
// timer, the engine's socket and its private compositor are its sources;
// just before GLib sleeps, Iris reads what the compositor sent and sends what
// it wrote (its poll function wraps GLib's).
package iris

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import plat "../plat"
import wl "../wl"

foreign import glib "system:glib-2.0"

main_context: runtime.Context
main_loop: ^GMainLoop

GPollFD :: struct {
	fd:      i32,
	events:  u16,
	revents: u16,
}
GPollFunc :: proc "c" (fds: [^]GPollFD, n: u32, timeout: i32) -> i32

@(default_calling_convention = "c")
foreign glib {
	g_main_context_default :: proc() -> ^GMainContext ---
	g_main_context_set_poll_func :: proc(ctx: ^GMainContext, f: GPollFunc) ---
	g_poll :: proc(fds: [^]GPollFD, n: u32, timeout: i32) -> i32 ---
}

G_IO_HUP :: u32(16)
G_IO_ERR :: u32(8)

@(private="file") poll_with_wayland :: proc "c" (fds: [^]GPollFD, n: u32, timeout: i32) -> i32 {
	context = main_context
	free_all(context.temp_allocator)
	w := &app.win
	if w.display != nil {
		for wl.display_prepare_read(w.display) != 0 {
			if wl.display_dispatch_pending(w.display) < 0 do break
		}
		wl.display_cancel_read(w.display)
		wl.display_flush(w.display)
	}
	return g_poll(fds, n, timeout)
}

USAGE :: `Iris: a browser on Falkon's engine (build %s).

  iris [ADDRESS...]      open Iris (with these pages)
  iris --version
`

main :: proc() {
	main_context = context
	// the guardian of the engine's processes is this binary too
	if code, sub := engine_subprocess(); sub do os.exit(code)
	ignore_sigpipe()
	args := os.args[1:]
	if len(args) > 0 {
		switch args[0] {
		case "--version", "-v":
			fmt.println("Iris", BUILD_VERSION)
			return
		case "--help", "-h":
			fmt.printf(USAGE, BUILD_VERSION)
			return
		}
	}
	theme.reduce_motion = env("IRIS_REDUCE_MOTION") == "1"
	g_set_prgname(APP_ID)
	g_set_application_name("Iris")
	main_loop = g_main_loop_new(nil, 0)
	g_main_context_set_poll_func(g_main_context_default(), poll_with_wayland)

	{
		cwd0, _ := os.get_working_directory(context.temp_allocator)
		if instance_forward(cwd0, args) {
			fmt.println("Iris is already open: opened there.")
			return
		}
	}
	store_open()
	settings_load()
	containers_load()
	shields_reload_list()
	if !engine_start() {
		fmt.eprintln("Iris could not start its page engine (", engine_name(), ")", sep = "")
		os.exit(1)
	}
	if !window_open() {
		fmt.eprintln("Iris needs a Wayland session (WAYLAND_DISPLAY), with EGL and OpenGL ES 3.")
		os.exit(1)
	}
	w := &app.win
	display_fd, repeat_fd := plat.fds(w)
	g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(display_fd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, d: rawptr) -> gboolean {
		context = main_context
		if !plat.pump(&app.win) || app.win.closed {
			g_main_loop_quit(main_loop)
			return 0
		}
		return 1
	}, nil, nil)
	if repeat_fd >= 0 {
		g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(repeat_fd), G_IO_IN, proc "c" (fd: i32, cond: u32, d: rawptr) -> gboolean {
			context = main_context
			plat.repeat_fired(&app.win)
			return 1
		}, nil, nil)
	}

	opened := false
	cwd, _ := os.get_working_directory(context.temp_allocator)
	for a in args {
		if strings.has_prefix(a, "-") do continue
		u := resolve_arg(a, cwd)
		if len(u) > 0 {
			tab_new({url = u, select = true})
			opened = true
		}
	}
	if !session_restore() && !opened do tab_new({select = true})
	if len(app.tabs) == 0 do tab_new({select = true})
	if t := app.current; t != nil && len(t.url) == 0 do ui_focus_new_tab()
	instance_listen()
	// the session is kept as it changes (a crash loses little)
	every(15000, proc(_: rawptr) -> bool { session_save(); return true }, nil)

	g_main_loop_run(main_loop)
	instance_close()
	session_save()
	settings_save()
	engine_stop()
	store_close()
	plat.close_window(w)
}

/// an argument: an address, or a file (relative to where Iris was started)
resolve_arg :: proc(a, cwd: string) -> string {
	if strings.contains(a, "://") do return a
	if os.exists(a) {
		p := a
		if !strings.has_prefix(p, "/") do p = join({cwd, a}, context.temp_allocator)
		return strings.concatenate({"file://", p}, context.temp_allocator)
	}
	return resolve_input(a, context.temp_allocator)
}


window_open :: proc() -> bool {
	w := &app.win
	w.draw = proc(w: ^plat.Window) {
		ui_draw(w)
		engine_presented()
	}
	w.resized = proc(w: ^plat.Window) { ui_dirty() }
	w.pointer = ui_pointer
	w.key = ui_key
	w.keymap = proc(w: ^plat.Window, format: u32, fd: i32, size: u32) { engine_keymap(format, fd, size) }
	w.modifiers = proc(w: ^plat.Window, a, b, c, d: u32) { engine_modifiers(a, b, c, d) }
	w.focus = proc(w: ^plat.Window, on: bool) { ui_dirty() }
	w.close = proc(w: ^plat.Window) { g_main_loop_quit(main_loop) }
	if !plat.open(w, {app_id = APP_ID, title = "Iris", width = 1280, height = 820, min_width = 520, min_height = 380}) do return false
	renderer_init(w.egl_display)
	text_init()
	clipboard_init(w)
	ui.hover = -1
	plat.set_title(w, "Iris")
	return true
}
