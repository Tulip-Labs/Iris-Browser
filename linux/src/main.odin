// Iris for Linux: Odin, Wayland, EGL/GLES, with Firefox (or Zen) as its page
// engine, hidden in a private compositor. No GTK, no X11.
//
// One loop runs everything: GLib's (the engine's sockets are sources of it). The compositor's
// socket and the key-repeat timer are two of its sources, and just before
// GLib sleeps, Iris reads what the compositor already sent and sends what
// it has written (its poll function wraps GLib's).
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

/// GLib is about to wait: what the compositor sent is handled, and what
/// Iris wrote goes out
@(private="file") poll_with_wayland :: proc "c" (fds: [^]GPollFD, n: u32, timeout: i32) -> i32 {
	context = main_context
	// a turn of the loop is over: what it made for the moment goes
	free_all(context.temp_allocator)
	w := &b.win
	if w.display != nil {
		for wl.display_prepare_read(w.display) != 0 {
			if wl.display_dispatch_pending(w.display) < 0 do break
		}
		wl.display_cancel_read(w.display)
		wl.display_flush(w.display)
	}
	return g_poll(fds, n, timeout)
}

USAGE :: `Iris: a browser you talk to (build %s).

  iris [ADDRESS...]                open Iris (with these pages)
  iris --perf                      every 5 s on stderr: frames/s, GPU or CPU path, CPU use
  iris --version
  iris --chromium-fetch            fetch the web engine (Chromium) as the first start does, then print its path
  iris --chromium-update           ask now whether a newer Stable is out and fetch it for the next start
  iris --chromium-status           the engine versions on disk (current, previous, next)
`

main :: proc() {
	main_context = context
	// the engine runs this same binary as the guardian of its processes: it stops here
	if code, sub := engine_subprocess(); sub do os.exit(code)
	args := os.args[1:]
	if len(args) > 0 {
		switch args[0] {
		case "--version", "-v":
			fmt.println("Iris", BUILD_VERSION)
			return
		case "--help", "-h":
			fmt.printf(USAGE, BUILD_VERSION)
			return
		case "--chromium-fetch", "--chromium-update", "--chromium-status":
			os.exit(chromium_fetch_cli(args[0]))
		case "--render-check":
			os.exit(render_check(len(args) > 1 ? args[1] : "iris-render.ppm"))
		}
	}
	// the window's app_id and the Flatpak portal's name for this program
	g_set_prgname(APP_ID)
	g_set_application_name("Iris")
	main_loop = g_main_loop_new(nil, 0)
	g_main_context_set_poll_func(g_main_context_default(), poll_with_wayland)

	// an Iris is already running: it opens the addresses as tabs, this one goes
	{
		cwd0, _ := os.get_working_directory(context.temp_allocator)
		if instance_forward(cwd0, args) {
			fmt.println("Iris is already open: opened there.")
			return
		}
	}
	// "forget everything on close": what sites kept last time goes first
	lib_open() // chats, history, bookmarks, search (iris.db)
	embed_install() // recall by meaning too, when the model is in the data folder (embed.odin)
	clear_on_start()
	containers_ensure()
	if !engine_start() {
		fmt.eprintln("Iris could not start its page engine (", engine_name(), ")", sep = "")
		diag_exit("the page engine did not start")
		os.exit(1)
	}

	if !browser_start() {
		fmt.eprintln("Iris needs a Wayland session (WAYLAND_DISPLAY), with EGL and OpenGL ES 3.")
		diag_exit("no Wayland session, EGL or OpenGL ES 3")
		os.exit(1)
	}
	// Google and YouTube's names looked up while the first page loads
	warm_for_search()
	w := &b.win
	display_fd, repeat_fd := plat.fds(w)
	g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(display_fd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, d: rawptr) -> gboolean {
		context = main_context
		if !plat.pump(&b.win) || b.win.closed {
			if !b.win.closed do diag_exit("the Wayland connection ended (the compositor closed it or went away)")
			g_main_loop_quit(main_loop)
			return 0
		}
		return 1
	}, nil, nil)
	if repeat_fd >= 0 {
		g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(repeat_fd), G_IO_IN, proc "c" (fd: i32, cond: u32, d: rawptr) -> gboolean {
			context = main_context
			plat.repeat_fired(&b.win)
			return 1
		}, nil, nil)
	}

	browser_restore()
	cwd, _ := os.get_working_directory(context.temp_allocator)
	for a in args {
		if strings.has_prefix(a, "-") do continue
		u := resolve_arg(a, cwd, context.temp_allocator)
		if len(u) > 0 do browser_new_tab({url = u, select = true})
	}
	if len(b.tabs) == 0 do browser_new_tab({select = true})
	instance_listen()
	after(3000, proc(_: rawptr) { updates_check() }, nil)

	g_main_loop_run(main_loop)
	diag_exit("the main loop ended")
	instance_close()
	browser_save_session()
	lib_close()
	engine_stop()
	plat.close_window(w)
}

G_IO_HUP :: u32(16)
G_IO_ERR :: u32(8)
