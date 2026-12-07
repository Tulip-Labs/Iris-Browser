// The Gecko engine: Firefox or Zen, run hidden, shown by Iris.
//
// Gecko has no embedding API, so this engine remote-controls a whole browser. Iris starts, and owns:
//   - a private nested Wayland compositor (headless sway), at the size and
//     scale of Iris's page rectangle;
//   - Firefox (or Zen) in it, as an ordinary Wayland client, kiosk mode,
//     with a profile that hides the whole browser chrome;
// and then it shows the compositor's output in the page's rectangle
// (gecko_view.odin: ext-image-copy-capture, damage by damage), forwards the
// pointer and keyboard to it as a virtual pointer and keyboard, and runs the
// tabs through Marionette (gecko_marionette.odin): one Firefox tab for each
// Iris tab, the one on screen selected. Iris draws its own tabs and spaces.
//
// engine_api.odin lists what this file provides.
// Processes: gecko_session.odin.
package iris

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:testing"
import plat "../plat"
import ring "../gecko/ring"


// ---------------------------------------------------------------- types the rest of Iris holds

/// the engine's part of a tab (engine_api.odin: Tab_View)
Tab_View :: struct {
	gv: ^Gecko_Tab,
}

/// one Iris tab's counterpart in Firefox
Gecko_Tab :: struct {
	tab:         ^Tab,
	/// Firefox has the tab (the add-tab command went out, or it was adopted)
	created:     bool,
	/// the command's number: a poll sent after it has seen the tab
	created_cmd: int,
	closing:     bool,
	pending_url: string,
	ff_url:      string,
	bc:          string, // its browsing context id
	wh:          string, // Marionette's handle of its window (bc where none was read)
	busy:        bool,
	icon:        string,
	had_real:    bool,
	seen:        bool, // a poll after its creation listed it
}

/// the page on screen (engine_api.odin: Page)
Page :: struct {
	tex:           Texture,
	cursor:        plat.Cursor_Shape,
	user:          rawptr, // the Tab
	on_frame:      proc(p: ^Page),
	on_cursor:     proc(p: ^Page),
	on_fullscreen: proc(p: ^Page, on: bool),
	/// where it is in the window (logical pixels) and the window's scale
	x, y, w, h:    f64,
	scale:         f64,
	visible:       bool,
	/// the texture needs the whole output again (another tab was on screen)
	full:          bool,
	/// Iris has told it where it is
	placed:        bool,
	/// seconds into a video (0: tabs do not sleep)
	restore_time:  f64,
	pointer:       [2]f64, // device pixels in the page
}

/// what pages ask for (dialogs, permissions): Firefox shows its own, in the
/// nested compositor, so nothing is held here
Browser_Asks :: struct {}

Download_Engine :: struct {
	/// Firefox's key for it: source address and start time
	key: string,
}

// ---------------------------------------------------------------- state

Gecko_State :: enum { Off, Compositor, Browser, Session, Ready, Failed, Stopped }

Gecko :: struct {
	state:       Gecko_State,
	t_state:     f64,
	dir:         string, // the private runtime folder
	profile:     string,
	bin, sway_bin: string,
	ff_name:     string, // "zen" or "firefox": what the binary calls itself
	sway_pid, ff_pid: i32,
	socket:      string, // the nested compositor's, absolute
	ipc:         string, // sway's control socket
	port:        int, // Marionette, in the browser
	// the bridge (core/src/bin/ipc_bridge.rs): Marionette relay, content filter
	bridge_pid:  i32,
	bridge_port: int, // what Iris connects to (0: no bridge, Marionette directly)
	events:      ring.Ring, // the bridge's blocked-request events, a shared-memory ring
	events_on:   bool,
	events_timer: u32,
	filter_blocked: int,
	filter_urls: [dynamic]string,
	tick:        u32,

	/// the tab on screen (its page gets the frames)
	shown:       ^Tab,
	// the output's size follows the page's rectangle
	out_w, out_h: i32,
	out_scale:   f64,
	out_timer:   u32,
	out_applied: [3]f64,
	out_asked:   [3]f64,

	// the tabs
	initial_pending: bool, // Firefox's own first tab goes when Iris has its own
	adopt_ok:    bool,
	ff_selected: int, // the key of Firefox's selected tab, from the last poll
	sel_inflight: bool,

	// asking how the tabs are
	poll_timer:  u32,
	poll_due:    f64,
	poll_busy:   bool,
	poll_cmd:    int,
	polls:       int,
	active_until: f64, // input lately: poll faster
	dl_known:    map[string]^Download,
	/// the addresses private tabs showed: out of the browser's history when private ends
	private_seen: [dynamic]string,

	// hover (cursor shape and link under the pointer)
	hover_busy:  bool,
	hover_lost:  bool, // the switch to the shown tab failed: its answer is not its
	hover_dirty: bool,
	hover_at:    f64,
	hover_link:  string,

	// keys held back while a paste's clipboard goes in
	defer_keys:  bool,
	deferred:    [dynamic][2]u32,
	last_copy:   string,

	// logging and numbers
	log_fd:      linux.Fd,
	debug:       bool,
	stats_timer: u32,
	stats_last:  [4]int,
	t0:          f64,
}

gk: Gecko

// ---------------------------------------------------------------- logging

gecko_log :: proc(format: string, args: ..any) {
	if gk.log_fd == 0 && !gk.debug do return
	line := fmt.tprintf("[%8.3f] ", mono_s() - gk.t0)
	text := fmt.tprintf(format, ..args)
	msg := strings.concatenate({line, text, "\n"}, context.temp_allocator)
	if gk.debug do fmt.eprint("gecko: ", msg)
	if gk.log_fd > 0 do linux.write(gk.log_fd, transmute([]u8)msg)
}

/// a line for people to read (the log of this engine)
diag_log :: proc(format: string, args: ..any) {
	gecko_log(format, ..args)
}

diag_exit :: proc(reason: string) {
	gecko_log("Iris ends: %s", reason)
}

engine_name :: proc() -> string {
	return "Gecko"
}

// ---------------------------------------------------------------- the engine's start and end

engine_subprocess :: proc() -> (code: int, is_sub: bool) {
	if len(os.args) > 1 && os.args[1] == "--gecko-guard" {
		gecko_guard_main()
		return 0, true
	}
	return 0, false
}

@(private="file") which :: proc(name: string) -> string {
	path := env("PATH")
	for d in strings.split(path, ":", context.temp_allocator) {
		if len(d) == 0 do continue
		p := join({d, name}, context.temp_allocator)
		if os.exists(p) && !os.is_dir(p) do return strings.clone(p)
	}
	return ""
}

/// no GPU to draw with: the private compositor and the browser draw on the CPU.
/// IRIS_GECKO_SOFTWARE=1 or 0 says so; otherwise it is whether the machine has a
/// render node (a virtual machine or a container often has none, and a
/// compositor that wants one would not start)
gecko_software :: proc() -> bool {
	@(static) cached: int // 0 not asked, 1 software, 2 GPU
	if cached == 0 {
		switch env("IRIS_GECKO_SOFTWARE") {
		case "1": cached = 1
		case "0": cached = 2
		case:
			cached = 1
			for i in 128 ..< 144 do if os.exists(fmt.tprintf("/dev/dri/renderD%d", i)) do cached = 2
		}
	}
	return cached == 1
}

/// the browser to run: IRIS_GECKO_BIN, else Zen or Firefox in Iris's data
/// folder (gecko/zen, gecko/firefox), else on the PATH
@(private="file") find_browser :: proc() -> string {
	if v := env("IRIS_GECKO_BIN"); len(v) > 0 do return strings.clone(v)
	for c in ([?]string{"gecko/zen/zen", "gecko/firefox/firefox"}) {
		if p := data_path(c); os.exists(p) do return strings.clone(p)
	}
	for n in ([?]string{"zen", "zen-browser", "firefox"}) {
		if p := which(n); len(p) > 0 do return p
	}
	return ""
}

engine_start :: proc() -> bool {
	gk.t0 = mono_s()
	gk.debug = env("IRIS_GECKO_DEBUG") == "1"
	if v, ok := strconv.parse_int(env("IRIS_GECKO_POLL_MS")); ok do env_poll_ms = v
	if p := env("IRIS_GECKO_LOG"); len(p) > 0 {
		fd, err := linux.open(strings.clone_to_cstring(p, context.temp_allocator), {.WRONLY, .CREAT, .APPEND, .CLOEXEC}, {.IRUSR, .IWUSR})
		if err == nil do gk.log_fd = fd
	}
	gk.bin = find_browser()
	if len(gk.bin) == 0 {
		fmt.eprintln("Iris (Gecko) needs Zen or Firefox: put it on the PATH or set IRIS_GECKO_BIN")
		return false
	}
	gk.sway_bin = len(env("IRIS_GECKO_SWAY")) > 0 ? strings.clone(env("IRIS_GECKO_SWAY")) : which("sway")
	if len(gk.sway_bin) == 0 {
		fmt.eprintln("Iris (Gecko) needs sway for its private compositor: put it on the PATH or set IRIS_GECKO_SWAY")
		return false
	}
	gk.ff_name = strings.to_lower(filepath.base(gk.bin))
	gecko_log("engine: %s, compositor %s", gk.bin, gk.sway_bin)
	if !gecko_guard_start() {
		fmt.eprintln("Iris (Gecko) could not start its guardian process")
		return false
	}
	// the private folder: the compositor's sockets live in it
	run := env("XDG_RUNTIME_DIR")
	base := len(run) > 0 ? run : "/tmp"
	gk.dir = fmt.aprintf("%s/iris-gecko-%d", base, os.get_pid())
	os.make_directory_all(gk.dir, {.Read_User, .Write_User, .Execute_User})
	gecko_guard_tell('d', gk.dir)

	gk.out_w, gk.out_h, gk.out_scale = 1280, 800, 1
	conf := fmt.tprintf("%s/sway.conf", gk.dir)
	write_file(conf, transmute([]u8)sway_config())
	software := gecko_software()
	env_add := make([dynamic]string, context.temp_allocator)
	append(&env_add, fmt.tprintf("XDG_RUNTIME_DIR=%s", gk.dir), "WLR_BACKENDS=headless", "WLR_LIBINPUT_NO_DEVICES=1", "WLR_HEADLESS_OUTPUTS=1")
	if wr := env("IRIS_GECKO_WLR_RENDERER"); len(wr) > 0 {
		// a try of another renderer (gles2 may be able to hand out DMA-BUFs); software GL needs the allowance
		append(&env_add, fmt.tprintf("WLR_RENDERER=%s", wr), "WLR_RENDERER_ALLOW_SOFTWARE=1")
	} else if software do append(&env_add, "WLR_RENDERER=pixman")
	pid, ok := spawn_process({gk.sway_bin, "-c", conf}, gecko_env(env_add[:]), fmt.tprintf("%s/sway.log", gk.dir), {guard_fd = -1, new_group = true, die_with_parent = true})
	if !ok {
		fmt.eprintln("Iris (Gecko) could not start sway")
		return false
	}
	gk.sway_pid = pid
	gecko_guard_tell('g', fmt.tprintf("%d", pid))
	gk.ipc = fmt.aprintf("%s/sway-ipc.%d.%d.sock", gk.dir, linux.getuid(), pid)
	gk.socket = "" // found when sway has made it: it takes the first free name (wayland-0, or wayland-1...)
	gecko_state(.Compositor)
	gk.tick = g_timeout_add_full(G_PRIORITY_DEFAULT, 40, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		m := ui_busy_start()
		r := gecko_tick()
		ui_busy_stop(.Tick, m)
		return r ? 1 : 0
	}, nil, nil)
	if env("IRIS_GECKO_STATS") == "1" do gecko_stats_start()
	return true
}

@(private="file") sway_config :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "default_border none\ndefault_floating_border none\ntitlebar_border_thickness 0\ntitlebar_padding 0\n")
	strings.write_string(&b, "focus_follows_mouse no\nmouse_warping none\nxwayland disable\n")
	strings.write_string(&b, "seat * hide_cursor 1\n")
	fmt.sbprintf(&b, "output * resolution %dx%d scale %v\n", gk.out_w, gk.out_h, gk.out_scale)
	strings.write_string(&b, "output * background #ffffff solid_color\n")
	// whatever the browser opens fills the output: the page, or a dialog over it
	strings.write_string(&b, "for_window [app_id=\".*\"] fullscreen enable\n")
	return strings.to_string(b)
}

@(private="file") gecko_state :: proc(s: Gecko_State) {
	gk.state = s
	gk.t_state = mono_s()
	gecko_log("state: %v", s)
}

/// the engine's start-up, step by step, on a timer that ends when it is ready
@(private="file") gecko_tick :: proc() -> bool {
	elapsed := mono_s() - gk.t_state
	switch gk.state {
	case .Compositor:
		if !gecko_alive(gk.sway_pid) {
			gecko_fail("sway (the private compositor) ended: see its log")
			return false
		}
		if elapsed > 20 {
			gecko_fail("the private compositor did not come up in 20 seconds")
			return false
		}
		if len(gk.socket) == 0 {
			for i in 0 ..< 8 {
				if p := fmt.tprintf("%s/wayland-%d", gk.dir, i); os.exists(p) {
					gk.socket = strings.clone(p)
					gecko_log("compositor socket: %s", p)
					break
				}
			}
		}
		if len(gk.socket) == 0 || !os.exists(gk.ipc) do return true
		if !gecko_wl_connect(gk.socket) {
			if gw.display != nil do gecko_fail("the private compositor lacks what Iris needs")
			return true
		}
		gecko_start_browser()
	case .Browser:
		if !gecko_alive(gk.ff_pid) {
			gecko_fail("the browser ended before it could be controlled: see its log")
			return false
		}
		if elapsed > 60 {
			gecko_fail("the browser did not answer on Marionette in 60 seconds")
			return false
		}
		if !mn.connected {
			// the port opens when the browser has started: asked every 40 ms until then
			if !mn_connect(gk.bridge_port != 0 ? gk.bridge_port : gk.port) do return true
			mn.on_close = gecko_marionette_closed
			gecko_state(.Session)
		}
	case .Session:
		// through the bridge the greeting waits for the browser's own start
		if elapsed > (gk.bridge_port != 0 ? 90 : 30) {
			gecko_fail("Marionette did not start a session in 30 seconds")
			return false
		}
	case .Ready, .Failed, .Stopped, .Off:
		gk.tick = 0
		return false
	}
	return true
}

@(private="file") gecko_fail :: proc(reason: string) {
	gecko_log("FAILED: %s", reason)
	gecko_state(.Failed)
	gk.tick = 0
	text := strings.concatenate({"The page engine failed: ", reason}, context.temp_allocator)
	fmt.eprintln(text)
	browser_toast(text)
}

gecko_nested_gone :: proc(why: string) {
	if gk.state == .Stopped do return
	gecko_fail(why)
}

@(private="file") gecko_marionette_closed :: proc() {
	if gk.state == .Stopped || gk.state == .Failed do return
	gecko_fail("the browser closed")
}

/// the free TCP port Marionette will listen on (the kernel's pick)
@(private="file") free_port :: proc() -> int {
	fd, err := linux.socket(.INET, .STREAM, {.CLOEXEC}, .TCP)
	if err != nil do return 2828
	defer linux.close(fd)
	addr := linux.Sock_Addr_In{sin_family = .INET, sin_port = 0, sin_addr = {127, 0, 0, 1}}
	if linux.bind(fd, &addr) != nil do return 2828
	got: linux.Sock_Addr_Any
	if linux.getsockname(fd, &got) != nil do return 2828
	return int(got.ipv4.sin_port)
}

@(private="file") gecko_start_browser :: proc() {
	gk.port = free_port()
	// the profile: one for Iris, kept (sign-ins, cookies), prefs rewritten each start
	gk.profile = len(env("IRIS_GECKO_PROFILE")) > 0 ? strings.clone(env("IRIS_GECKO_PROFILE")) : strings.clone(data_path("gecko/profile"))
	make_dirs(join({gk.profile, "chrome"}, context.temp_allocator))
	gecko_forget_session_files()
	write_file(join({gk.profile, "user.js"}, context.temp_allocator), transmute([]u8)gecko_prefs())
	write_file(join({gk.profile, "chrome", "userChrome.css"}, context.temp_allocator), transmute([]u8)string(GECKO_USER_CHROME))
	env_add := make([dynamic]string, context.temp_allocator)
	append(&env_add, fmt.tprintf("WAYLAND_DISPLAY=%s", gk.socket), "MOZ_ENABLE_WAYLAND=1", "GDK_BACKEND=wayland", "MOZ_CRASHREPORTER_DISABLE=1", "MOZ_CRASHREPORTER_NO_REPORT=1", "MOZ_DBUS_REMOTE=0", "MOZ_NO_REMOTE=1", "MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1")
	if gecko_software() do append(&env_add, "LIBGL_ALWAYS_SOFTWARE=1", "MOZ_WEBRENDER=0")
	if env("IRIS_GECKO_NOSANDBOX") == "1" do append(&env_add, "MOZ_DISABLE_CONTENT_SANDBOX=1", "MOZ_DISABLE_GMP_SANDBOX=1", "MOZ_DISABLE_RDD_SANDBOX=1", "MOZ_DISABLE_SOCKET_PROCESS_SANDBOX=1", "MOZ_DISABLE_UTILITY_SANDBOX=1")
	gecko_start_bridge()
	argv := []string{gk.bin, "--no-remote", "--profile", gk.profile, "--marionette", "--remote-allow-system-access", "--kiosk", "about:blank"}
	pid, ok := spawn_process(argv, gecko_env(env_add[:]), fmt.tprintf("%s/browser.log", gk.dir), {guard_fd = -1, group = gk.sway_pid, die_with_parent = true})
	if !ok {
		gecko_fail("the browser could not be started")
		return
	}
	gk.ff_pid = pid
	gecko_guard_tell('p', fmt.tprintf("%d", pid))
	gecko_state(.Browser)
}

/// the bridge: a process that holds the connection to Marionette (Iris talks to it
/// as if it were Marionette), serves the content filter to the add-on it installs,
/// and reports blocked requests through a shared-memory ring. Without the binary
/// Iris talks to Marionette itself and there is no filter.
@(private="file") gecko_start_bridge :: proc() {
	bin := env("IRIS_GECKO_BRIDGE")
	if len(bin) == 0 {
		if exe, err := os.get_executable_path(context.temp_allocator); err == nil {
			c := join({filepath.dir(exe), "ipc_bridge"}, context.temp_allocator)
			if os.exists(c) do bin = c
		}
	}
	if len(bin) == 0 {
		if p := which("ipc_bridge"); len(p) > 0 do bin = p
	}
	if len(bin) == 0 || env("IRIS_GECKO_NOBRIDGE") == "1" {
		gecko_log("bridge: none (Iris talks to Marionette itself, no content filter)")
		return
	}
	gk.bridge_port = free_port()
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, bin, "--listen", fmt.tprintf("%d", gk.bridge_port), "--marionette", fmt.tprintf("%d", gk.port), "--exit-on-close")
	append(&argv, "--ext-dir", fmt.tprintf("%s/filter-addon", gk.dir))
	// the ring: Iris owns the memory, the bridge maps it by /proc/PID/fd/N
	if r, ok := ring.create(1 << 18); ok {
		gk.events, gk.events_on = r, true
		append(&argv, "--ring", fmt.tprintf("/proc/%d/fd/%d", os.get_pid(), int(r.fd)))
	}
	lists := make([dynamic]string, context.temp_allocator)
	for l in strings.split(env("IRIS_GECKO_FILTERS"), ":", context.temp_allocator) {
		if len(l) > 0 && os.exists(l) do append(&lists, l)
	}
	if p := data_path("gecko/filters/list.txt"); os.exists(p) do append(&lists, p)
	if len(lists) > 0 {
		append(&argv, "--filters")
		for l in lists do append(&argv, l)
	}
	pid, ok := spawn_process(argv[:], gecko_env({}), fmt.tprintf("%s/bridge.log", gk.dir), {guard_fd = -1, group = gk.sway_pid, die_with_parent = true})
	if !ok {
		gecko_log("bridge: could not be started: Iris talks to Marionette itself")
		gk.bridge_port = 0
		return
	}
	gk.bridge_pid = pid
	gecko_log("bridge: %s (port %d, %d filter lists, ring %v)", bin, gk.bridge_port, len(lists), gk.events_on)
	if gk.events_on {
		gk.events_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, 250, proc "c" (d: rawptr) -> gboolean {
			context = main_context
			m := ui_busy_start()
			gecko_events_drain()
			ui_busy_stop(.Events, m)
			return 1
		}, nil, nil)
	}
}

/// the bridge's events, from the ring (a timer: 4 times a second, not a busy loop)
@(private="file") gecko_events_drain :: proc() {
	buf: [2048]u8
	for {
		n, _, ok, _ := ring.pop(&gk.events, buf[:])
		if !ok do break
		if n > 2 && buf[0] == 'B' {
			gk.filter_blocked += 1
			if gk.filter_blocked <= 20 do gecko_log("filter blocked: %s", string(buf[2:n]))
		}
	}
}

/// the preferences: Marionette, no first-run pages or prompts, the chrome's
/// own style sheets, containers, and the nested compositor's scale
@(private="file") GECKO_USER_JS :: #load("../gecko/user.js", string)
@(private="file") GECKO_USER_SOFTWARE_JS :: #load("../gecko/user_software.js", string)

@(private="file") gecko_prefs :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	pref :: proc(b: ^strings.Builder, name: string, value: string) {
		fmt.sbprintf(b, "user_pref(\"%s\", %s);\n", name, value)
	}
	// what is the same at every start: linux/gecko/user_state.nim declares it
	strings.write_string(&b, GECKO_USER_JS)
	// what is only known now
	pref(&b, "marionette.port", fmt.tprintf("%d", gk.port))
	pref(&b, "layout.css.prefers-color-scheme.content-override", theme.dark ? "0" : "1")
	pref(&b, "browser.download.dir", json_str(downloads_dir(), context.temp_allocator))
	// Zen frames the page in a card with a gap (harmless in Firefox: nothing reads it)
	pref(&b, "zen.theme.content-element-separation", "0")
	// no GPU: after the rest, so these win
	if gecko_software() do strings.write_string(&b, GECKO_USER_SOFTWARE_JS)
	return strings.to_string(b)
}

/// the browser's own chrome gone: Iris draws tabs, address, menus. (--kiosk
/// already hides the toolbars of Firefox; Zen's sidebar and the rest are
/// collapsed here.)
GECKO_USER_CHROME :: `@namespace url("http://www.mozilla.org/keymaster/gatekeeper/there.is.only.xul");
#navigator-toolbox, #nav-bar, #TabsToolbar, #PersonalToolbar, #titlebar, #sidebar-main, #sidebar-box,
#sidebar-splitter, #zen-sidebar-top-buttons, #zen-sidebar-bottom-buttons, #zen-sidebar-splitter,
#zen-appcontent-navbar-container, #zen-appcontent-wrapper > #zen-sidebar-splitter, #statuspanel,
#zen-toast-container, #urlbar, #tabbrowser-arrowscrollbox, #zen-tabs-wrapper, #zen-workspaces-button,
#appMenu-popup, #customization-container {
  visibility: collapse !important;
  min-height: 0 !important;
  min-width: 0 !important;
  height: 0 !important;
  max-height: 0 !important;
  width: 0 !important;
  max-width: 0 !important;
  margin: 0 !important;
  padding: 0 !important;
}
/* Zen frames the page (rounded, with a gap and a shadow): the page fills the output here */
:root {
  --zen-element-separation: 0px !important;
  --zen-border-radius: 0px !important;
}
#browser, #appcontent, #tabbrowser-tabbox, #tabbrowser-tabpanels, .browserSidebarContainer, .browserContainer, #zen-appcontent-wrapper {
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  border-radius: 0 !important;
  box-shadow: none !important;
}
/* the browser's own notices (a disabled sandbox in CI, updates) are not part of the page */
notification-message, .notificationbox-stack, #global-notificationbox, #tab-notification-deck, .zen-toast {
  display: none !important;
}
`

engine_stop :: proc() {
	if gk.state == .Off || gk.state == .Stopped do return
	gecko_log("engine: stopping")
	if gk.stats_timer != 0 do g_source_remove(gk.stats_timer)
	if gk.poll_timer != 0 do g_source_remove(gk.poll_timer)
	if gk.out_timer != 0 do g_source_remove(gk.out_timer)
	if gk.tick != 0 do g_source_remove(gk.tick)
	gk.stats_timer, gk.poll_timer, gk.out_timer, gk.tick = 0, 0, 0, 0
	gecko_stats_line("final")
	// the browser first, asked to quit so its profile is saved, then sway; then
	// whatever is left of the group
	if mn.connected && mn.open {
		// private browsing ends with Iris: its cookies, storage and any history it left
		// go before the browser quits (a second at most: quitting does not wait longer)
		if gk.state == .Ready {
			end_private()
			mn_wait(mn.next_id, 1500)
		}
		mn_command("Marionette:Quit", `{"flags":["eForceQuit"]}`)
		for _ in 0 ..< 100 {
			if !gecko_alive(gk.ff_pid) do break
			linux.nanosleep(&linux.Time_Spec{time_sec = 0, time_nsec = 20_000_000}, nil)
		}
	}
	mn_close()
	gecko_wl_close()
	if gecko_alive(gk.ff_pid) do gecko_kill_wait(gk.ff_pid, true)
	if gk.sway_pid > 0 {
		gecko_kill_group(gk.sway_pid)
		gecko_kill_wait(gk.sway_pid, true)
	}
	gecko_guard_release()
	gecko_state(.Stopped)
	if len(gk.dir) > 0 do os.remove_all(gk.dir)
	gecko_forget_session_files()
}

/// the browser's own session files: Iris keeps its tabs itself and never
/// restores the browser's, but Firefox writes every open tab (private ones too,
/// with their form data) there every few seconds and at its end. They go when
/// Iris ends and before the browser starts (after a crash).
gecko_forget_session_files :: proc() {
	// only in Iris's own profile: one named by IRIS_GECKO_PROFILE may be a person's Firefox
	if len(gk.profile) == 0 || len(env("IRIS_GECKO_PROFILE")) > 0 do return
	os.remove(join({gk.profile, "sessionstore.jsonlz4"}, context.temp_allocator))
	if d := join({gk.profile, "sessionstore-backups"}, context.temp_allocator); os.is_dir(d) do os.remove_all(d)
}

// ---------------------------------------------------------------- engine_api: the small calls

engine_shields_level_changed :: proc() { shields_level_changed() }
engine_shields_ready :: proc() -> bool { return true }
browser_reapply_shields :: proc() {}
tab_shields_apply :: proc(t: ^Tab, host: string) {}
end_private :: proc() {
	if gk.state != .Ready do return
	// what private tabs showed (Iris saw each address in its polls)
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "[[")
	for u, i in gk.private_seen {
		if i > 0 do strings.write_byte(&sb, ',')
		strings.write_string(&sb, json_str(u, context.temp_allocator))
		delete(u)
	}
	strings.write_string(&sb, "]]")
	clear(&gk.private_seen)
	mn_script(GECKO_END_PRIVATE_JS, strings.to_string(sb), proc(r: ^Mn_Reply, data: rawptr) {
		gecko_log("private ended: its data wiped, %s addresses out of the history", mn_string(r))
	}, async = true)
}
engine_forget_container :: proc(id: string) {
	if gk.state != .Ready do return
	mn_script(GECKO_FORGET_JS, fmt.tprintf("[%s]", json_str(id, context.temp_allocator)))
}
warm_for_search :: proc() {}
tab_warm_dns :: proc(t: ^Tab, host: string) {}
engine_answer_option :: proc(id, index: int) {}
engine_answer_permission :: proc(id: int, allow: bool) {}
engine_answer_dialog :: proc(id: int, yes: bool, text: string) {}
tab_cert_proceed :: proc(t: ^Tab, url, host: string, engine: rawptr) { tab_load(t, url) }
tab_cert_release :: proc(engine: rawptr) {}
tab_view_free :: proc(t: ^Tab) {}
tab_show_html :: proc(t: ^Tab, html, base: string) {
	browser_toast("The reader is not in this build yet")
}
tab_reader_exit :: proc(t: ^Tab) {}

engine_theme_changed :: proc() {
	if gk.state != .Ready do return
	mn_script("Services.prefs.setIntPref('layout.css.prefers-color-scheme.content-override', arguments[0]); return 1;", theme.dark ? "[0]" : "[1]")
}

/// Chrome's own pages and tools do not belong in Iris; Firefox's about:
/// pages (config, memory, support) are not part of Iris either
internal_url :: proc(u: string) -> bool {
	i := strings.index_byte(u, ':')
	if i <= 0 do return false
	scheme := strings.to_lower(strings.trim_space(u[:i]), context.temp_allocator)
	switch scheme {
	case "chrome", "resource", "moz-extension", "view-source", "devtools", "moz-src", "jar":
		return true
	case "about":
		rest := u[i + 1:]
		if j := strings.index_any(rest, "?#"); j >= 0 do rest = rest[:j]
		rest = strings.to_lower(rest, context.temp_allocator)
		return rest != "blank" && rest != "srcdoc"
	}
	return false
}

/// the scheme of an address, lower case ("" when it has none)
url_scheme :: proc(u: string) -> string {
	i := strings.index_byte(u, ':')
	if i <= 0 do return ""
	return strings.to_lower(u[:i], context.temp_allocator)
}

/// what tab_load may give the browser. Iris loads with the system principal
/// (the browser's own chrome asks), so a scheme that runs code or reaches the
/// browser's insides (javascript:, data:, blob:, chrome:, resource:) must
/// never get there, whoever asked: a page's link, a planner's call, a saved
/// session, another program. Control characters are refused outright: a URL
/// parser drops a tab or a newline ("java\tscript:") and the scheme would be
/// another than the one checked here.
engine_url_allowed :: proc(u: string) -> bool {
	if len(u) == 0 || len(u) > 1 << 20 do return false
	for i in 0 ..< len(u) {
		c := u[i]
		if c <= 0x20 && (i == 0 || c != ' ') do return false // leading space, tabs, newlines, NUL
		if c == 0x7f do return false
	}
	switch url_scheme(u) {
	case "http", "https", "file", "mailto", "tel", "sip", "sms", "magnet":
		return true
	case "about":
		return !internal_url(u)
	}
	return false
}

/// an address a tab may be opened with: printable text with a scheme of
/// the web's (never a drag's data, a script, or a garbled string)
url_plausible :: proc(u: string) -> bool {
	if len(u) == 0 || len(u) > 1 << 16 do return false
	for r in u {
		if r < 0x20 || r == 0x7f || r == 0xfffd do return false
	}
	lower := strings.to_lower(u[:min(len(u), 12)], context.temp_allocator)
	for p in ([?]string{"http://", "https://", "about:blank", "mailto:"}) do if strings.has_prefix(lower, p) do return true
	return false
}

// Shields' lists are still fetched and compiled (shields.odin) but the Gecko
// engine does not apply them: Gecko has its own tracking protection, which
// the profile turns on. These are what shields.odin calls on the engine.
engine_shields_install :: proc(m: ^Matcher) {}
engine_adblock :: proc() -> ^Adblock { return nil }
engine_adblock_install :: proc(e: ^Adblock) { if e != nil do iris_adblock_destroy(e) }
adblock_key :: proc(k: string, allocator := context.allocator) -> string { return strings.clone(k, allocator) }
adblock_cache_load :: proc(l: Level, key: string) -> ^Adblock { return nil }
adblock_cache_save :: proc(e: ^Adblock, l: Level, key: string) {}
adblock_build :: proc(paths: []string) -> ^Adblock { return nil }
adblock_resources_refresh :: proc() {}

// ---------------------------------------------------------------- a tab's view

tab_has_view :: proc(t: ^Tab) -> bool { return t.gv != nil }

tab_ensure_web :: proc(t: ^Tab, related: rawptr = nil) -> ^Gecko_Tab {
	if t.gv != nil do return t.gv
	g := new(Gecko_Tab)
	g.tab = t
	t.gv = g
	t.sandboxed = false // Firefox isolates sites itself (Fission)
	t.page = page_new(t)
	browser_attach(t)
	return g
}

tab_release_web :: proc(t: ^Tab) {
	g := t.gv
	if g == nil do return
	browser_forget_dialog(t)
	browser_detach(t)
	if gk.shown == t do gk.shown = nil
	if g.created && !g.closing && gk.state == .Ready {
		g.closing = true
		gecko_tab_script(t, "gBrowser.removeTab(t, { animate: false }); return 1;", "[]")
	}
	delete(g.pending_url)
	delete(g.ff_url)
	delete(g.bc)
	delete(g.wh)
	delete(g.icon)
	free(g)
	t.gv = nil
	page_free(t.page)
	t.page = nil
	forget_certs(t)
}

/// a script in the browser's chrome for this tab: t is its Firefox tab, br
/// its browser (arguments[0] is the tab's key, then args)
@(private="file") GECKO_TAB_PRELUDE :: `const t = Array.from(gBrowser.tabs).find(x => x.getAttribute('iris-id') === arguments[0]); if (!t) return 'gone'; const br = t.linkedBrowser; const SYS = Services.scriptSecurityManager.getSystemPrincipal();
`

gecko_tab_script :: proc(t: ^Tab, body: string, args: string, done: Mn_Done = nil, data: rawptr = nil) {
	if gk.state != .Ready || t.gv == nil || !t.gv.created do return
	a := args
	if len(a) > 2 {
		a = strings.concatenate({"[\"", fmt.tprint(t.id), "\",", a[1:]}, context.temp_allocator)
	} else {
		a = fmt.tprintf("[\"%d\"]", t.id)
	}
	mn_script(strings.concatenate({GECKO_TAB_PRELUDE, body}, context.temp_allocator), a, done, data)
	gecko_activity()
}

tab_load :: proc(t: ^Tab, u0: string) {
	if len(u0) == 0 do return
	if internal_url(u0) {
		browser_toast("Firefox's internal pages are not part of Iris")
		return
	}
	u := shields_clean_url(https_first(t, u0))
	if !engine_url_allowed(u0) || !engine_url_allowed(u) {
		gecko_log("tab_load refused an address with scheme %q", url_scheme(u0))
		browser_toast("Iris opens web addresses and files, not this kind of link")
		return
	}
	g := tab_ensure_web(t)
	set_str(&t.url, u)
	t.dialogs_blocked, t.dialogs_n = false, 0
	if gk.state == .Ready {
		if !g.created {
			gecko_create_tab(t, u)
		} else {
			gecko_tab_script(t, GECKO_NAV_JS, fmt.tprintf("[%s]", json_str(u, context.temp_allocator)))
		}
	} else {
		set_str(&g.pending_url, u) // when the browser is ready
	}
	browser_tab_changed(t)
}

@(private="file") GECKO_HANDLE_PROBE_JS :: `let out = '';
for (const [u, n] of [['chrome://remote/content/shared/NavigableManager.sys.mjs', 'NavigableManager'], ['chrome://remote/content/shared/TabManager.sys.mjs', 'TabManager']]) {
  try { const M = ChromeUtils.importESModule(u)[n]; const f = M && M.getIdForBrowser; let names = []; try { let o = M; while (o && names.length < 60) { names = names.concat(Object.getOwnPropertyNames(o)); o = Object.getPrototypeOf(o); if (o === Object.prototype) break; } } catch (e) {} out += n + ': getIdForBrowser ' + typeof f + (f ? ' = ' + M.getIdForBrowser(gBrowser.selectedBrowser) : '') + ' [' + names.filter(x => /Id|Browser|Context/.test(x)).join(',') + ']; '; } catch (e) { out += n + ': ' + e + '; '; }
}
return out;`

@(private="file") GECKO_NAV_JS :: `const url = arguments[1]; const p = { triggeringPrincipal: SYS };
if (br.fixupAndLoadURIString) br.fixupAndLoadURIString(url, p); else if (gBrowser.fixupAndLoadURIString) gBrowser.fixupAndLoadURIString(url, p); else gBrowser.loadURI(url, p);
return 1;`

@(private="file") GECKO_NEW_TAB_JS :: `const [id, url, cid] = arguments;
let ctx = 0, cerr = '';
if (cid) {
  try {
    const S = (() => { if (typeof ContextualIdentityService !== 'undefined') return ContextualIdentityService; for (const u of ['resource://gre/modules/ContextualIdentityService.sys.mjs', 'resource:///modules/ContextualIdentityService.sys.mjs']) { try { return ChromeUtils.importESModule(u).ContextualIdentityService; } catch (e) {} } throw new Error('no ContextualIdentityService'); })();
    const nm = 'iris-' + cid;
    let ident = S.getPublicIdentities().find(i => i.name === nm);
    if (!ident) ident = S.create(nm, 'circle', 'blue');
    ctx = ident.userContextId;
  } catch (e) { ctx = 0; cerr = String(e); }
}
const SYSP = Services.scriptSecurityManager.getSystemPrincipal();
const priv = cid === 'private';
/* a private tab with no container of its own would share Home's cookies: it is not opened */
if (priv && !ctx) return 'refused: no private container' + (cerr ? ': ' + cerr : '');
/* a private tab starts blank, is kept out of the browser's history, then goes to its address */
const tab = gBrowser.addTab(priv ? 'about:blank' : (url || 'about:blank'), { triggeringPrincipal: SYSP, userContextId: ctx, skipAnimation: true });
tab.setAttribute('iris-id', String(id));
if (priv) {
  const br = tab.linkedBrowser;
  try { if (br && br.browsingContext) br.browsingContext.useGlobalHistory = false; } catch (e) {}
  if (url && url !== 'about:blank') {
    const p = { triggeringPrincipal: SYSP };
    if (br && br.fixupAndLoadURIString) br.fixupAndLoadURIString(url, p); else gBrowser.loadURI(url, p);
  }
  let g = 'no context';
  try { g = String(br.browsingContext.useGlobalHistory); } catch (e) {}
  return 'private tab: container ' + ctx + ', global history ' + g + (cerr ? ', container error: ' + cerr : '');
}
if (cid) return 'tab of space ' + cid + ': container ' + ctx + (cerr ? ', container error: ' + cerr : '');
return 1;`

@(private="file") gecko_create_tab :: proc(t: ^Tab, url: string) {
	g := t.gv
	g.created = true
	g.closing = false
	cid := t.container == PRIVATE_ID ? "private" : t.container
	mn_script(GECKO_NEW_TAB_JS, fmt.tprintf("[\"%d\",%s,%s]", t.id, json_str(url, context.temp_allocator), json_str(cid, context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
		said := mn_string(r)
		if len(said) > 0 do gecko_log("%s", said)
		if strings.has_prefix(said, "refused:") {
			// fail closed: a private tab that could not be kept apart goes
			id := int(uintptr(data))
			for x in b.tabs do if x.id == id {
				browser_toast("A private tab could not be kept apart from your other tabs, so it was not opened.")
				browser_close_later(x)
				break
			}
		}
		if gk.shown != nil && gk.shown.gv != nil && gk.shown.gv.created do gecko_select_shown()
		if gk.initial_pending {
			// Iris has a tab in the browser: the one it started with can go
			gk.initial_pending = false
			mn_script(GECKO_DROP_INITIAL_JS, "[]", proc(r: ^Mn_Reply, data: rawptr) {
				gk.adopt_ok = true
				gecko_poll_soon(0)
			})
		}
		gecko_poll_soon(0)
	}, rawptr(uintptr(t.id)))
	g.created_cmd = mn.next_id
	gecko_activity()
}

@(private="file") GECKO_DROP_INITIAL_JS :: `for (const t of (window.__irisInitial || [])) { if (!t.getAttribute('iris-id')) { try { gBrowser.removeTab(t, { animate: false }); } catch (e) {} } }
window.__irisInitial = []; return 1;`

tab_back :: proc(t: ^Tab) { gecko_tab_script(t, "br.goBack(); return 1;", "[]") }
tab_forward :: proc(t: ^Tab) { gecko_tab_script(t, "br.goForward(); return 1;", "[]") }
tab_reload :: proc(t: ^Tab) { gecko_tab_script(t, "br.reload(); return 1;", "[]") }
tab_reload_bypass :: proc(t: ^Tab) { gecko_tab_script(t, "br.reloadWithFlags(Ci.nsIWebNavigation.LOAD_FLAGS_BYPASS_CACHE); return 1;", "[]") }
tab_stop :: proc(t: ^Tab) { gecko_tab_script(t, "br.stop(); return 1;", "[]") }

tab_set_zoom :: proc(t: ^Tab, z: f64) {
	t.zoom = z
	gecko_tab_script(t, "ZoomManager.setZoomForBrowser(br, arguments[1]); return 1;", fmt.tprintf("[%v]", z))
}

tab_set_muted :: proc(t: ^Tab, on: bool) {
	gecko_tab_script(t, "if (!!t.muted !== !!arguments[1]) t.toggleMuteAudio(); return 1;", on ? "[true]" : "[false]")
}

tab_find :: proc(t: ^Tab, text: string, dir: string) {
	args := fmt.tprintf("[%s,%s]", json_str(text, context.temp_allocator), json_str(dir, context.temp_allocator))
	gecko_tab_script(t, `const f = br.finder; const s = arguments[1];
if (!s) { f.removeSelection(); return 1; }
if (arguments[2] === 'next' || arguments[2] === 'prev') f.findAgain(s, arguments[2] === 'prev', false, false, false); else f.fastFind(s, false, false);
return 1;`, args)
}

tab_find_stop :: proc(t: ^Tab) {
	gecko_tab_script(t, "br.finder.removeSelection(); return 1;", "[]")
}

/// edit commands: Firefox gets the key chords, as a keyboard would send them
tab_edit :: proc(t: ^Tab, cmd: string) {
	code: u32
	switch cmd {
	case EDIT_COPY: code = 54 // C
	case EDIT_CUT: code = 53 // X
	case EDIT_PASTE: code = 55 // V
	case EDIT_SELECT_ALL: code = 38 // A
	case: return
	}
	chord :: proc(code: u32) {
		gw_key(37, true) // Left Control (evdev 29, plus 8)
		gw_key(code, true)
		gw_key(code, false)
		gw_key(37, false)
	}
	if cmd == EDIT_PASTE {
		gecko_clipboard_push(proc() { chord(55) })
		return
	}
	chord(code)
	if cmd != EDIT_SELECT_ALL do gecko_copy_watch()
}

tab_download :: proc(t: ^Tab, url: string) {
	// only what is on the web: the download runs with the browser's own privileges
	if sc := url_scheme(url); sc != "http" && sc != "https" do return
	gecko_tab_script(t, `const url = arguments[1];
const { Downloads } = ChromeUtils.importESModule('resource://gre/modules/Downloads.sys.mjs');
const dir = Services.prefs.getStringPref('browser.download.dir');
/* the file's name from the address, never a folder ('..', '.') or a hidden file, never one that is there already */
let name = '';
try { name = decodeURIComponent(new URL(url).pathname.split('/').pop()); } catch (e) {}
name = name.replace(/[\/\\\x00-\x1f\x7f]/g, '_').replace(/^[.\s]+/, '').slice(0, 200) || 'download';
(async () => {
  let target = PathUtils.join(dir, name);
  const dot = name.lastIndexOf('.'), stem = dot > 0 ? name.slice(0, dot) : name, ext = dot > 0 ? name.slice(dot) : '';
  for (let k = 1; k < 1000 && await IOUtils.exists(target); k++) target = PathUtils.join(dir, stem + ' (' + k + ')' + ext);
  /* the link is fetched as the tab would: a private tab's download is private (kept off the list on disk and out of the history, and it carries no space's cookies), a space's tab uses its space's container */
  const source = { url, isPrivate: arguments[2] === 1 };
  try { if (t.userContextId) source.userContextId = t.userContextId; } catch (e) {}
  const d = await Downloads.createDownload({ source, target });
  (await Downloads.getList(Downloads.ALL)).add(d);
  d.start();
})();
return 1;`, fmt.tprintf("[%s,%d]", json_str(url, context.temp_allocator), tab_is_private(t) ? 1 : 0))
}

/// a script in the page itself (Marionette's content context, in the tab's
/// browsing context): the answer is the script's value as text
tab_run :: proc(t: ^Tab, js: string, done: proc(t: ^Tab, result: string)) {
	g := t.gv
	if g == nil || gk.state != .Ready || len(g.bc) == 0 || done == nil do return
	Run :: struct {
		id:   int,
		done: proc(t: ^Tab, result: string),
		lost: bool, // the switch to its tab failed: the script ran elsewhere
	}
	run := new(Run)
	run^ = {t.id, done, false}
	mn_command("Marionette:SetContext", `{"value":"content"}`)
	// the answers come in order: the switch's before the script's. A switch that
	// failed leaves Marionette in the tab it was in, and what the script read
	// there (another tab's selection, maybe a private one's) is not used.
	mn_command("WebDriver:SwitchToWindow", fmt.tprintf(`{{"handle":%s,"focus":false}}`, json_str(gecko_handle(g), context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
		if !r.ok do (cast(^Run)data).lost = true
	}, run)
	mn_script(`const r = eval(arguments[0]); return (r === undefined || r === null) ? '' : (typeof r === 'string' ? r : JSON.stringify(r));`, fmt.tprintf("[%s]", json_str(js, context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
		run := cast(^Run)data
		result := run.lost ? "" : mn_string(r)
		for t in b.tabs do if t.id == run.id {
			run.done(t, result)
			break
		}
		free(run)
	}, run)
	mn_command("Marionette:SetContext", `{"value":"chrome"}`)
}

/// the handle Marionette knows a tab's window by
@(private="file") gecko_handle :: proc(g: ^Gecko_Tab) -> string {
	return len(g.wh) > 0 ? g.wh : g.bc
}

tab_run_isolated :: proc(t: ^Tab, js: string, done: proc(t: ^Tab, result: string)) {
	tab_run(t, js, done)
}

// ---------------------------------------------------------------- downloads

download_release :: proc(d: ^Download) {
	// the record goes, but its key stays known (with no download): Firefox still
	// lists it, and the next poll must neither bring it back nor write into it
	if _, ok := gk.dl_known[d.key]; ok do gk.dl_known[d.key] = nil
	delete(d.key)
	d.key = ""
}

download_cancel :: proc(d: ^Download) {
	d.cancelled = true
	if gk.state != .Ready || len(d.key) == 0 do return
	mn_script(`const { Downloads } = ChromeUtils.importESModule('resource://gre/modules/Downloads.sys.mjs');
Downloads.getList(Downloads.ALL).then(l => l.getAll()).then(all => { for (const d of all) if (d.source.url + '|' + d.startTime === arguments[0]) d.cancel(); });
return 1;`, fmt.tprintf("[%s]", json_str(d.key, context.temp_allocator)))
}

// ---------------------------------------------------------------- the page on screen

page_new :: proc(t: ^Tab) -> ^Page {
	p := new(Page)
	p^ = {w = 800, h = 600, scale = 1, user = t, full = true}
	p.on_frame = proc(p: ^Page) { browser_page_frame(cast(^Tab)p.user) }
	p.on_cursor = proc(p: ^Page) { browser_page_cursor(cast(^Tab)p.user) }
	p.on_fullscreen = proc(p: ^Page, on: bool) { browser_fullscreen(on) }
	return p
}

page_free :: proc(p: ^Page) {
	if p == nil do return
	if p.tex.owned do texture_free(&p.tex)
	free(p)
}

/// the page whose texture the nested compositor's frames go into
gecko_shown_page :: proc() -> ^Page {
	t := gk.shown
	if t == nil || t.page == nil || !t.page.visible || !browser_tab_alive(t) do return nil
	return t.page
}

// the frame is uploaded as it comes
page_latch :: proc(p: ^Page) {}

/// Iris drew a frame: the capture may ask for the next
flush_rendered :: proc(p: ^Page) {
	if p == gecko_shown_page() do gw_presented()
}

page_place :: proc(p: ^Page, x, y, w, h: f64, scale: f64) {
	p.x, p.y = x, y
	p.placed = true
	// whole logical pixels: the output is exactly this
	// many device pixels, and the texture is drawn one to one
	w, h := math.floor(w), math.floor(h)
	if w > 0 && h > 0 do p.w, p.h = w, h
	p.scale = scale
	gecko_log("page rect: x=%.1f y=%.1f w=%.0f h=%.0f scale=%.3f", p.x, p.y, p.w, p.h, p.scale)
	if p == gecko_shown_page() do gecko_output_wanted(p)
}

/// the nested output follows the page: its size in device pixels at Iris's
/// scale, applied a moment after the last change (a drag-resize is one change)
@(private="file") gecko_output_wanted :: proc(p: ^Page) {
	gk.out_w = i32(math.round(p.w * p.scale))
	gk.out_h = i32(math.round(p.h * p.scale))
	gk.out_scale = p.scale
	if gk.out_timer != 0 do g_source_remove(gk.out_timer)
	delay := u32(gk.out_applied[0] == 0 ? 0 : 60)
	gk.out_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, delay, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		gk.out_timer = 0
		gecko_output_apply()
		return 0
	}, nil, nil)
}

@(private="file") gecko_output_apply :: proc() {
	if gk.state != .Ready && gk.state != .Session && gk.state != .Browser do return
	want := [3]f64{f64(gk.out_w), f64(gk.out_h), gk.out_scale}
	if want == gk.out_applied || gk.out_w < 16 || gk.out_h < 16 do return
	// sway sets the output's mode in physical pixels; logical = physical / scale
	cmd := fmt.tprintf("output * resolution %dx%d scale %v", gk.out_w, gk.out_h, gk.out_scale)
	gk.out_asked = want
	gecko_sway_command(gk.ipc, cmd, proc(ok: bool) {
		if !ok do return
		gk.out_applied = gk.out_asked
		gecko_log("output: %dx%d scale %v", int(gk.out_asked[0]), int(gk.out_asked[1]), gk.out_asked[2])
		gw_want_full()
	})
}

page_set_visible :: proc(p: ^Page, on: bool) {
	was := p.visible
	p.visible = on
	t := cast(^Tab)p.user
	if on && !was {
		gk.shown = t
		p.full = true
		if p.placed do gecko_output_wanted(p)
		gecko_select_shown()
		// the frames of the tab that was on screen are not this one's: the
		// next capture is the whole output, after Firefox has switched
		after(80, proc(_: rawptr) { gw_want_full() }, nil)
	} else if !on && was && gk.shown == t {
		// another page_set_visible(true) names the next one
		gk.shown = nil
	}
}

page_set_active :: proc(p: ^Page, on: bool) {}
page_focus :: proc(p: ^Page, on: bool) {}

/// Firefox's selected tab is the one on screen
@(private="file") gecko_select_shown :: proc() {
	t := gk.shown
	if t == nil || t.gv == nil || !t.gv.created || gk.state != .Ready do return
	gecko_tab_script(t, "gBrowser.selectedTab = t; return 1;", "[]", proc(r: ^Mn_Reply, data: rawptr) {
		gk.sel_inflight = false
		gw_want_full()
	})
	gk.sel_inflight = true
}

set_keymap :: proc(format: u32, fd: i32, size: u32) {
	gecko_set_keymap(format, fd, size)
}

set_modifiers :: proc(depressed, latched, locked, group: u32) {
	gecko_set_modifiers(depressed, latched, locked, group)
}

/// the desktop copied something: Firefox's clipboard gets it when a page pastes
clipboard_from_desktop :: proc(text: string) {
	delete(clipboard_text)
	clipboard_text = strings.clone(text)
}

// ---------------------------------------------------------------- the pointer

page_pointer :: proc(p: ^Page, e: plat.Pointer_Event) {
	if gk.state != .Ready || p != gecko_shown_page() do return
	x, y := (e.x - p.x) * p.scale, (e.y - p.y) * p.scale
	gecko_activity()
	switch e.kind {
	case .Enter, .Motion:
		p.pointer = {x, y}
		gw_pointer_to(x, y)
		gecko_hover_soon(p)
	case .Leave:
	case .Button:
		// the side buttons go back and forward, as in every browser
		if e.button == 8 || e.button == 9 {
			if e.pressed {
				t := cast(^Tab)p.user
				if e.button == 8 { tab_back(t) } else { tab_forward(t) }
			}
			return
		}
		p.pointer = {x, y}
		gw_pointer_to(x, y)
		gw_pointer_button(e.button, e.pressed)
	case .Scroll:
		gw_pointer_scroll(e.dx, e.dy, e.precise, false)
	case .Scroll_Stop:
		gw_pointer_scroll(0, 0, true, true)
	}
}

/// what is under the pointer (its cursor, its link), asked of the page when
/// the pointer stops, at most every 70 ms
@(private="file") gecko_hover_soon :: proc(p: ^Page) {
	if gk.hover_busy {
		gk.hover_dirty = true
		return
	}
	wait := 0.07 - (mono_s() - gk.hover_at)
	if wait > 0 {
		if !gk.hover_dirty {
			gk.hover_dirty = true
			after(u32(wait * 1000) + 1, proc(_: rawptr) {
				if gk.hover_dirty && !gk.hover_busy do gecko_hover_ask()
			}, nil)
		}
		return
	}
	gecko_hover_ask()
}

@(private="file") GECKO_HOVER_JS :: `const [x, y] = arguments;
const dpr = window.devicePixelRatio || 1;
const el = document.elementFromPoint(x / dpr, y / dpr);
if (!el) return 'default|';
let c = getComputedStyle(el).cursor;
const a = el.closest('a[href]');
const href = a ? a.href : '';
if (c === 'auto') {
  if (el.closest('textarea, [contenteditable=""], [contenteditable="true"], input:not([type=button]):not([type=submit]):not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color])')) c = 'text';
  else if (a || el.closest('button, select, summary, [role=button], label[for], input[type=button], input[type=submit], input[type=checkbox], input[type=radio]')) c = 'pointer';
  else { c = 'default'; for (const n of el.childNodes) if (n.nodeType === 3 && n.textContent.trim()) { c = 'text'; break; } }
}
return c + '|' + href;`

@(private="file") gecko_hover_ask :: proc() {
	t := gk.shown
	if t == nil || t.gv == nil || len(t.gv.bc) == 0 || t.page == nil do return
	gk.hover_busy, gk.hover_dirty = true, false
	gk.hover_at = mono_s()
	mn_command("Marionette:SetContext", `{"value":"content"}`)
	gk.hover_lost = false
	mn_command("WebDriver:SwitchToWindow", fmt.tprintf(`{{"handle":%s,"focus":false}}`, json_str(gecko_handle(t.gv), context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
		if !r.ok do gk.hover_lost = true
	})
	mn_script(GECKO_HOVER_JS, fmt.tprintf("[%d,%d]", int(t.page.pointer.x), int(t.page.pointer.y)), proc(r: ^Mn_Reply, data: rawptr) {
		gk.hover_busy = false
		// another tab's link is not shown as this one's
		s := gk.hover_lost ? "" : mn_string(r)
		if bar := strings.index_byte(s, '|'); bar > 0 {
			gecko_apply_hover(s[:bar], s[bar + 1:])
		}
		if gk.hover_dirty do gecko_hover_ask()
	})
	mn_command("Marionette:SetContext", `{"value":"chrome"}`)
}

@(private="file") gecko_apply_hover :: proc(css, href: string) {
	t := gk.shown
	if t == nil || t.page == nil do return
	shape := plat.Cursor_Shape.Default
	switch css {
	case "pointer": shape = .Pointer
	case "text", "vertical-text": shape = .Text
	case "grab", "grabbing", "move", "all-scroll": shape = .Grab
	case "ew-resize", "e-resize", "w-resize", "col-resize": shape = .Ew_Resize
	case "ns-resize", "n-resize", "s-resize", "row-resize": shape = .Ns_Resize
	}
	if shape != t.page.cursor {
		t.page.cursor = shape
		if t.page.on_cursor != nil do t.page.on_cursor(t.page)
	}
	if href != gk.hover_link {
		delete(gk.hover_link)
		gk.hover_link = strings.clone(href)
		browser_hover_link(t, href)
	}
}

// ---------------------------------------------------------------- the keyboard

/// the letter a Latin keysym is, as a capital (0 for any other key)
@(private="file") gecko_letter :: proc(sym: u32) -> i32 {
	if sym >= 'a' && sym <= 'z' do return i32(sym - 'a' + 'A')
	if sym >= 'A' && sym <= 'Z' do return i32(sym)
	return 0
}

page_key :: proc(p: ^Page, e: plat.Key_Event) {
	if gk.state != .Ready || p != gecko_shown_page() {
		gecko_log("page_key dropped: state=%v shown=%v", gk.state, p == gecko_shown_page())
		return
	}
	gecko_activity()
	// the compositor repeats a held key itself: Iris's repeats are not sent
	if e.repeat do return
	ctrl := .Ctrl in e.mods && !(.Alt in e.mods)
	letter := ctrl ? gecko_letter(e.sym) : 0
	if e.pressed && ctrl && letter == 'V' && len(clipboard_text) > 0 {
		// Ctrl+V: Firefox's clipboard gets the desktop's text first (it has no
		// desktop of its own), then the key; keys that follow wait for it
		code := e.code
		gecko_clipboard_push(proc() {})
		gk.defer_keys = true
		append(&gk.deferred, [2]u32{code, 1})
		return
	}
	if gk.defer_keys {
		append(&gk.deferred, [2]u32{e.code, e.pressed ? 1 : 0})
		return
	}
	gw_key(e.code, e.pressed)
	// a copy or cut: what Firefox put on its clipboard goes to the desktop's
	if !e.pressed && ctrl && (letter == 'C' || letter == 'X') do gecko_copy_watch()
}

/// a page's copy: the text Firefox holds goes to the desktop's clipboard
@(private="file") gecko_copy_watch :: proc() {
	after(120, proc(_: rawptr) {
		if gk.state != .Ready do return
		mn_script(GECKO_READ_CLIPBOARD_JS, "[]", proc(r: ^Mn_Reply, data: rawptr) {
			s := mn_string(r)
			if len(s) > 0 && s != gk.last_copy && s != clipboard_text {
				delete(gk.last_copy)
				gk.last_copy = strings.clone(s)
				clipboard_offer(s)
			}
		})
	}, nil)
}

@(private="file") GECKO_READ_CLIPBOARD_JS :: `const trans = Cc['@mozilla.org/widget/transferable;1'].createInstance(Ci.nsITransferable);
trans.init(null); trans.addDataFlavor('text/plain');
try { Services.clipboard.getData(trans, Services.clipboard.kGlobalClipboard, window.browsingContext.currentWindowContext); }
catch (e) { Services.clipboard.getData(trans, Services.clipboard.kGlobalClipboard); }
const d = {}; trans.getTransferData('text/plain', d);
return d.value ? d.value.QueryInterface(Ci.nsISupportsString).data : '';`

/// the desktop's text into Firefox's clipboard, then done, then the held keys
@(private="file") gecko_clipboard_push :: proc(done: proc()) {
	Push :: struct {
		done: proc(),
	}
	p := new(Push)
	p.done = done
	mn_script(`Cc['@mozilla.org/widget/clipboardhelper;1'].getService(Ci.nsIClipboardHelper).copyString(arguments[0]); return 1;`, fmt.tprintf("[%s]", json_str(clipboard_text, context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
		p := cast(^Push)data
		p.done()
		free(p)
		gk.defer_keys = false
		for k in gk.deferred do gw_key(k[0], k[1] != 0)
		clear(&gk.deferred)
	}, p)
}

// ---------------------------------------------------------------- Marionette is open: the session

gecko_marionette_open :: proc() {
	mn_command("WebDriver:NewSession", `{"capabilities":{"alwaysMatch":{"acceptInsecureCerts":false}}}`, proc(r: ^Mn_Reply, data: rawptr) {
		if !r.ok {
			gecko_fail(strings.concatenate({"Marionette refused a session: ", r.message}, context.temp_allocator))
			return
		}
		mn_command("Marionette:SetContext", `{"value":"chrome"}`, proc(r: ^Mn_Reply, data: rawptr) {
			if !r.ok {
				gecko_fail(strings.concatenate({"Marionette has no chrome context (is --remote-allow-system-access known to this browser?): ", r.message}, context.temp_allocator))
				return
			}
			// Firefox's own first tab is remembered: it goes when Iris has its own
			mn_script("window.__irisInitial = Array.from(gBrowser.tabs); return 1;", "[]", proc(r: ^Mn_Reply, data: rawptr) {
				gk.initial_pending = true
				gecko_state(.Ready)
				gecko_log("ready: %s", gk.bin)
				// a script of the tests (the layout of the browser's own chrome, its prefs): run in the browser's chrome
				// a few seconds in, when the page is up, and written to probe.json in the private folder
				if f := env("IRIS_GECKO_PROBE_JS"); len(f) > 0 {
					after(6000, proc(_: rawptr) {
						src, err := os.read_entire_file(env("IRIS_GECKO_PROBE_JS"), context.temp_allocator)
						if err != nil || gk.state != .Ready do return
						mn_script(string(src), fmt.tprintf("[%s]", json_str(fmt.tprintf("%s/probe.json", gk.dir), context.temp_allocator)), proc(r: ^Mn_Reply, data: rawptr) {
							gecko_log("probe script: %s", r.ok ? "done" : r.message)
						})
						// a page script reaches the tab on screen (tab_run: Ask AI's selection)
						if b.current != nil do tab_run(b.current, "location.href", proc(t: ^Tab, result: string) {
							gecko_log("page script in the shown tab: %s", result)
						})
					}, nil)
				}
				// what a private tab kept before Iris last ended without saying goodbye
				// (a crash, a kill, the browser gone first) is wiped before the tabs
				// Iris waited with are made: a new private tab must not find it
				mn_script(GECKO_END_PRIVATE_JS, "[[]]", proc(r: ^Mn_Reply, data: rawptr) {
					gecko_log("private data left from before wiped (%s)", r.ok ? "done" : r.message)
					gecko_flush_pending()
					gecko_output_wanted_any()
				}, async = true)
				gecko_output_wanted_any()
				gecko_poll_soon(300)
				// how this browser's Marionette names a tab's window (for the log)
				mn_command("WebDriver:GetWindowHandles", "{}", proc(r: ^Mn_Reply, data: rawptr) {
					if r.ok do gecko_log("window handles: %v", r.result)
					else do gecko_log("window handles: %s", r.message)
				})
				mn_script(GECKO_HANDLE_PROBE_JS, "[]", proc(r: ^Mn_Reply, data: rawptr) {
					gecko_log("tab handle: %s", r.ok ? mn_string(r) : r.message)
				})
			})
		})
	})
}

@(private="file") gecko_output_wanted_any :: proc() {
	if p := gecko_shown_page(); p != nil do gecko_output_wanted(p)
}

/// the tabs Iris had before the browser was ready
@(private="file") gecko_flush_pending :: proc() {
	for t in b.tabs {
		g := t.gv
		if g == nil || g.created || len(g.pending_url) == 0 do continue
		u := strings.clone(g.pending_url, context.temp_allocator)
		delete(g.pending_url)
		g.pending_url = ""
		gecko_create_tab(t, u)
	}
	gecko_select_shown()
}

// ---------------------------------------------------------------- asking how the tabs are

@(private="file") gecko_activity :: proc() {
	gk.active_until = mono_s() + 3
	gecko_poll_soon(120)
}

@(private="file") gecko_poll_soon :: proc(ms: u32) {
	if gk.state != .Ready do return
	due := mono_s() + f64(ms) / 1000
	if gk.poll_timer != 0 {
		if gk.poll_due <= due do return
		g_source_remove(gk.poll_timer)
	}
	gk.poll_due = due
	gk.poll_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, ms, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		gk.poll_timer = 0
		gecko_poll()
		return 0
	}, nil, nil)
}

GECKO_POLL_JS :: `const out = [];
let IDS;
const ctxName = n => { try { if (IDS === undefined) IDS = (() => { if (typeof ContextualIdentityService !== 'undefined') return ContextualIdentityService; for (const u of ['resource://gre/modules/ContextualIdentityService.sys.mjs', 'resource:///modules/ContextualIdentityService.sys.mjs']) { try { return ChromeUtils.importESModule(u).ContextualIdentityService; } catch (e) {} } throw new Error('no ContextualIdentityService'); })().getPublicIdentities(); const i = IDS.find(x => x.userContextId === n); return i ? (i.name || '') : ''; } catch (e) { IDS = []; return ''; } };
/* an icon is a data: address of several kB: its length and samples tell a change */
const iconKey = s => s.length <= 160 ? s : s.length + ':' + s.slice(0, 48) + s.slice(s.length >> 1, (s.length >> 1) + 32) + s.slice(-80);
/* Marionette's own handle of a tab: a UUID in recent browsers, not the browsing context's id */
let TM;
const handleOf = br => {
  if (TM === undefined) {
    TM = null;
    for (const [u, n] of [['chrome://remote/content/shared/NavigableManager.sys.mjs', 'NavigableManager'], ['chrome://remote/content/shared/TabManager.sys.mjs', 'TabManager']]) {
      try { const M = ChromeUtils.importESModule(u)[n]; if (M && typeof M.getIdForBrowser === 'function') { TM = M; break; } } catch (e) {}
    }
  }
  try { return TM ? String(TM.getIdForBrowser(br) || '') : ''; } catch (e) { return ''; }
};
for (const t of Array.from(gBrowser.tabs)) {
  const br = t.linkedBrowser;
  const ctx = t.userContextId | 0;
  const cn = ctx ? ctxName(ctx) : '';
  let url = '', back = false, fwd = false, bc = '', zoom = 1;
  try { url = br.currentURI ? br.currentURI.spec : ''; } catch (e) {}
  try { back = !!br.canGoBack; fwd = !!br.canGoForward; } catch (e) {}
  try { bc = br.browsingContext ? String(br.browsingContext.id) : ''; } catch (e) {}
  const wh = handleOf(br);
  try { zoom = ZoomManager.getZoomForBrowser(br); } catch (e) {}
  if (cn === 'iris-private') {
    /* a private tab (a page's pop-up too) stays out of the history; what it showed is */
    /* removed from it when private browsing ends, should the browser have kept any */
    try { const c = br.browsingContext; if (c && c.useGlobalHistory) c.useGlobalHistory = false; } catch (e) {}
  }
  out.push({ id: t.getAttribute('iris-id') || '', bc, wh, url, title: t.label || '', busy: t.hasAttribute('busy'), back, fwd, sel: !!t.selected, snd: !!t.soundPlaying, mute: !!t.muted, icon: iconKey(t.getAttribute('image') || ''), ctx, cn, pin: !!t.pinned, zoom });
}
return JSON.stringify(out);`

@(private="file") gecko_poll :: proc() {
	if gk.state != .Ready do return
	if gk.poll_busy {
		gecko_poll_soon(50)
		return
	}
	gk.poll_busy = true
	gk.polls += 1
	mn_script(GECKO_POLL_JS, "[]", gecko_poll_done)
	gk.poll_cmd = mn.next_id
	// downloads: asked every fifth time, or while one is running
	if gk.polls % 5 == 1 do gecko_downloads_poll()
}

@(private="file") gecko_poll_done :: proc(r: ^Mn_Reply, data: rawptr) {
	gk.poll_busy = false
	defer {
		// the next ask: soon while something loads or moves, rarely otherwise
		busy := false
		for t in b.tabs do if t.gv != nil && t.loading do busy = true
		ms: u32 = 1500
		if busy { ms = 200 } else if mono_s() < gk.active_until { ms = 400 }
		if env_poll_ms > 0 do ms = u32(env_poll_ms)
		gecko_poll_soon(ms)
	}
	if !r.ok do return
	text := mn_string(r)
	v, err := json.parse(transmute([]u8)text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if err != .None do return
	arr, ok := v.(json.Array)
	if !ok do return
	poll_no := gk.poll_cmd
	found := make(map[int]bool, 8, context.temp_allocator)
	adopt := make([dynamic]json.Object, context.temp_allocator)
	changed := false
	for item in arr {
		e, isobj := item.(json.Object)
		if !isobj do continue
		key := jv_int(e, "id")
		if jv_bool(e, "sel") do gk.ff_selected = key
		if key == 0 {
			url := jv_str(e, "url")
			if gk.adopt_ok && url != "about:blank" && url != "about:newtab" && url != "" do append(&adopt, e)
			continue
		}
		var_t: ^Tab
		for t in b.tabs do if t.id == key && t.gv != nil {
			var_t = t
			break
		}
		if var_t == nil do continue
		found[key] = true
		gecko_update_tab(var_t, e)
	}
	// tabs Firefox lists that Iris has not: opened by a page (a link's new tab, a pop-up)
	for e in adopt do gecko_adopt(e)
	// tabs Iris made that Firefox no longer has: closed there (window.close)
	gone := make([dynamic]^Tab, context.temp_allocator)
	for t in b.tabs {
		g := t.gv
		if g == nil || !g.created || g.closing || found[t.id] do continue
		if poll_no > g.created_cmd && g.seen do append(&gone, t)
	}
	for t in gone do browser_close(t)
	if len(gone) > 0 || len(adopt) > 0 do changed = true
	// the tab on screen is the selected one
	if t := gk.shown; t != nil && t.gv != nil && t.gv.created && !gk.sel_inflight && gk.ff_selected != t.id && found[t.id] {
		gecko_select_shown()
	}
	gecko_log_tabs()
	_ = changed
}

env_poll_ms: int

@(private="file") gecko_update_tab :: proc(t: ^Tab, e: json.Object) {
	g := t.gv
	g.seen = true
	changed := false
	set_str(&g.bc, jv_str(e, "bc"))
	set_str(&g.wh, jv_str(e, "wh"))
	url := jv_str(e, "url")
	if url != g.ff_url {
		set_str(&g.ff_url, url)
		real := url != "about:blank" && url != ""
		if real do g.had_real = true
		// a blank page keeps the address Iris showed until a real one has been
		if real || g.had_real || len(t.url) == 0 {
			if t.url != url {
				set_str(&t.url, url)
				changed = true
			}
		}
		if real do browser_page_committed(t, url)
		if real && tab_is_private(t) do gecko_private_saw(url)
	}
	title := jv_str(e, "title")
	if title != t.title && !(title == url && len(t.title) > 0 && g.busy) {
		set_str(&t.title, title)
		changed = true
	}
	busy := jv_bool(e, "busy")
	if busy != g.busy {
		g.busy = busy
		t.loading = busy
		t.progress = busy ? 0.5 : 1
		changed = true
		if !busy && len(url) > 0 && url != "about:blank" do browser_page_finished(t)
	}
	back, fwd := jv_bool(e, "back"), jv_bool(e, "fwd")
	if back != t.can_back || fwd != t.can_forward {
		t.can_back, t.can_forward = back, fwd
		changed = true
	}
	if snd := jv_bool(e, "snd"); snd != t.audio do browser_page_audio(t, snd)
	icon := jv_str(e, "icon")
	if icon != g.icon {
		set_str(&g.icon, icon)
		if len(icon) > 0 do gecko_fetch_icon(t)
	}
	if changed do browser_tab_changed(t)
}

@(private="file") GECKO_ICON_JS :: `const done = arguments[arguments.length - 1];
const tab = Array.from(gBrowser.tabs).find(x => x.getAttribute('iris-id') === arguments[0]);
const src = tab ? (tab.getAttribute('image') || '') : '';
/* this image loads in the browser's chrome, with its privileges: a data: icon */
/* (what Firefox makes of a page's), or the browser's own, never a file or a */
/* request outside the tab's container */
if (!/^(data:image\/|chrome:|moz-icon:|cached-favicon:|page-icon:|moz-remote-image:)/i.test(src)) { done(''); return; }
const NS = 'http://www.w3.org/1999/xhtml';
const img = document.createElementNS(NS, 'img');
img.onload = () => {
  try {
    const s = 32, c = document.createElementNS(NS, 'canvas'); c.width = c.height = s;
    const x = c.getContext('2d'); x.drawImage(img, 0, 0, s, s);
    const d = x.getImageData(0, 0, s, s).data; let bin = '';
    for (let i = 0; i < d.length; i++) bin += String.fromCharCode(d[i]);
    done(btoa(bin));
  } catch (e) { done(''); }
};
img.onerror = () => done('');
img.src = src;`

@(private="file") gecko_fetch_icon :: proc(t: ^Tab) {
	Icon :: struct {
		tab: int,
	}
	ic := new(Icon)
	ic.tab = t.id
	mn_script(GECKO_ICON_JS, fmt.tprintf("[\"%d\"]", t.id), proc(r: ^Mn_Reply, data: rawptr) {
		ic := cast(^Icon)data
		defer free(ic)
		s := mn_string(r)
		if len(s) == 0 do return
		raw, err := base64.decode(s, allocator = context.temp_allocator)
		if err != nil || len(raw) != 32 * 32 * 4 do return
		// RGBA straight -> BGRA premultiplied
		px := make([]u8, len(raw), context.temp_allocator)
		for i := 0; i < len(raw); i += 4 {
			a := u32(raw[i + 3])
			px[i + 0] = u8(u32(raw[i + 2]) * a / 255)
			px[i + 1] = u8(u32(raw[i + 1]) * a / 255)
			px[i + 2] = u8(u32(raw[i + 0]) * a / 255)
			px[i + 3] = u8(a)
		}
		for t in b.tabs do if t.id == ic.tab {
			delete(t.favicon_px)
			t.favicon_px = make([]u8, len(px))
			copy(t.favicon_px, px)
			t.favicon_w, t.favicon_h, t.favicon_stride = 32, 32, 128
			t.favicon_dirty = true
			browser_tab_changed(t)
			break
		}
	}, ic, async = true)
}

/// a Firefox tab a page opened: an Iris tab takes it over
@(private="file") gecko_adopt :: proc(e: json.Object) {
	url := jv_str(e, "url")
	t := browser_new_tab({url = "", select = false, container = gecko_container_of(jv_str(e, "cn"))})
	if t == nil do return
	g := tab_ensure_web(t)
	g.created, g.seen = true, true
	g.created_cmd = mn.next_id
	set_str(&t.url, url)
	set_str(&g.ff_url, url)
	set_str(&g.bc, jv_str(e, "bc"))
	set_str(&g.wh, jv_str(e, "wh"))
	// a private page's pop-up: its first address is one private browsing must
	// take back at its end (the polls only see the addresses that follow)
	priv := tab_is_private(t)
	if priv do gecko_private_saw(url)
	// the tab is Iris's now: its key goes on the Firefox tab (and a private one
	// leaves the browser's history from here on)
	mn_script(`const t = Array.from(gBrowser.tabs).find(x => String(x.linkedBrowser.browsingContext && x.linkedBrowser.browsingContext.id) === arguments[1]); if (t) { t.setAttribute('iris-id', arguments[0]); if (arguments[2]) { try { t.linkedBrowser.browsingContext.useGlobalHistory = false; } catch (e) {} } } return 1;`, fmt.tprintf("[\"%d\",%s,%s]", t.id, json_str(jv_str(e, "bc"), context.temp_allocator), priv ? "true" : "false"))
	gecko_log("adopted a tab the page opened: %s", url)
	if jv_bool(e, "sel") do browser_select(t)
	browser_tab_changed(t)
}

/// a private tab showed this address (kept until private ends, at most 5000)
gecko_private_saw :: proc(url: string) {
	sc := url_scheme(url)
	if sc != "http" && sc != "https" && sc != "file" do return
	if len(gk.private_seen) >= 5000 do return
	for u in gk.private_seen do if u == url do return
	append(&gk.private_seen, strings.clone(url))
}

/// the Iris container of a Firefox container's name ("iris-private", "iris-<id>"):
/// a tab a page opened is in its opener's container, and Iris must know it as
/// such (a private page's pop-up is private: never saved, wiped at the end)
gecko_container_of :: proc(name: string) -> string {
	if !strings.has_prefix(name, "iris-") do return ""
	id := name[len("iris-"):]
	if id == "private" do return PRIVATE_ID
	if _, ok := container_get(id); ok do return id
	return ""
}

@(private="file") gecko_log_tabs :: proc() {
	if gk.log_fd == 0 && !gk.debug do return
	@(static) last: string
	sb := strings.builder_make(context.temp_allocator)
	for t, i in b.tabs {
		if i > 0 do strings.write_string(&sb, " | ")
		sel := t == b.current ? "*" : ""
		fmt.sbprintf(&sb, "%s[%d] %q %q%s", sel, t.id, t.title, t.url, t.loading ? " loading" : "")
	}
	s := strings.to_string(sb)
	if s == last do return
	delete(last)
	last = strings.clone(s)
	gecko_log("tabs: %s", s)
}

// ---------------------------------------------------------------- downloads, as Firefox has them

@(private="file") gecko_downloads_poll :: proc() {
	mn_script(`const done = arguments[arguments.length - 1];
(async () => {
  try {
    const { Downloads } = ChromeUtils.importESModule('resource://gre/modules/Downloads.sys.mjs');
    const list = await Downloads.getList(Downloads.ALL);
    const all = await list.getAll();
    done(JSON.stringify(all.map(d => ({ key: d.source.url + '|' + d.startTime, path: d.target.path || '', ok: !!d.succeeded, err: !!d.error, cancel: !!d.canceled, cur: d.currentBytes || 0, total: d.totalBytes || 0 }))));
  } catch (e) { done('[]'); }
})();`, "[]", proc(r: ^Mn_Reply, data: rawptr) {
		text := mn_string(r)
		v, err := json.parse(transmute([]u8)text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
		if err != .None do return
		arr, ok := v.(json.Array)
		if !ok do return
		for item in arr {
			e, isobj := item.(json.Object)
			if !isobj do continue
			key := jv_str(e, "key")
			d, known := gk.dl_known[key]
			if known && d == nil do continue // cleared from the list by the person
			if d == nil {
				d = new(Download)
				d.id = next_download
				next_download += 1
				d.key = strings.clone(key)
				d.path = strings.clone(jv_str(e, "path"))
				d.name = filepath.base(d.path)
				gk.dl_known[strings.clone(key)] = d
				inject_at(&downloads, 0, d)
				gecko_log("download %d starts: %s", d.id, d.name)
			}
			cur, total := jv_f64(e, "cur"), jv_f64(e, "total")
			d.received = u64(max(cur, 0))
			if total > 0 do d.progress = cur / total
			d.done = jv_bool(e, "ok")
			d.failed = !d.done && (jv_bool(e, "err") || jv_bool(e, "cancel"))
			d.cancelled = d.cancelled || jv_bool(e, "cancel")
			if d.done do d.progress = 1
			download_changed(d)
		}
	}, nil, async = true)
}

// ---------------------------------------------------------------- numbers for CI

@(private="file") gecko_stats_start :: proc() {
	gk.stats_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, 1000, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		gecko_stats_line("1s")
		return 1
	}, nil, nil)
}

@(private="file") gecko_stats_line :: proc(what: string) {
	if gk.log_fd == 0 && !gk.debug do return
	cur := [4]int{gw.frames, gw.uploads, gw.upload_px, mn.sent}
	d := cur - gk.stats_last
	gk.stats_last = cur
	lat := ""
	if len(gw.latencies) > 0 {
		l := make([]f64, len(gw.latencies), context.temp_allocator)
		copy(l, gw.latencies[:])
		sum := 0.0
		for x in l do sum += x
		mx := 0.0
		for x in l do mx = max(mx, x)
		lat = fmt.tprintf(" latency_ms_avg=%.1f latency_ms_max=%.1f latency_n=%d", sum / f64(len(l)), mx, len(l))
		clear(&gw.latencies) // each line is its own second
	}
	ui_probe_follow()
	lat = strings.concatenate({lat, ui_probe_take(), ui_busy_take(), gecko_capture_take()}, context.temp_allocator)
	gecko_log("stat %s: capture_frames=%d uploads=%d upload_px=%d marionette_cmds=%d full_uploads=%d polls=%d filter_blocked=%d%s", what, d[0], d[1], d[2], d[3], gw.full_uploads, gk.polls, gk.filter_blocked, lat)
}

// ---------------------------------------------------------------- scripts for containers

GECKO_END_PRIVATE_JS :: `const done = arguments[arguments.length - 1];
/* downloads that private tabs made, finished or stopped: their records leave the browser's lists (the files stay where they were saved), their addresses leave the history below */
let extra = [];
const forgetDownloads = async ctx => {
  const { Downloads } = ChromeUtils.importESModule('resource://gre/modules/Downloads.sys.mjs');
  const urls = [];
  for (const kind of [Downloads.PUBLIC, Downloads.PRIVATE]) {
    const list = await Downloads.getList(kind);
    for (const d of await list.getAll()) {
      let uc = 0;
      try { uc = d.source.userContextId | 0; } catch (e) {}
      if (!d.stopped || !(d.source.isPrivate || (ctx && uc === ctx))) continue;
      urls.push(d.source.url);
      try { await list.remove(d); } catch (e) {}
    }
  }
  return urls;
};
(async () => {
  try {
    const S = (() => { if (typeof ContextualIdentityService !== 'undefined') return ContextualIdentityService; for (const u of ['resource://gre/modules/ContextualIdentityService.sys.mjs', 'resource:///modules/ContextualIdentityService.sys.mjs']) { try { return ChromeUtils.importESModule(u).ContextualIdentityService; } catch (e) {} } throw new Error('no ContextualIdentityService'); })();
    const i = S.getPublicIdentities().find(x => x.name === 'iris-private');
    try { extra = await forgetDownloads(i ? i.userContextId : 0); } catch (e) {}
    if (i) await Promise.race([new Promise(res => Services.clearData.deleteDataFromOriginAttributesPattern({ userContextId: i.userContextId }, res)), new Promise(res => setTimeout(res, 1000))]);
  } catch (e) {}
  /* what private tabs showed, out of the history and its icons, should any of it have been kept */
  const seen = (Array.isArray(arguments[0]) ? arguments[0] : []).concat(extra);
  let removed = 0;
  try {
    const { PlacesUtils } = ChromeUtils.importESModule('resource://gre/modules/PlacesUtils.sys.mjs');
    const urls = seen.filter(u => { try { new URL(u); return true; } catch (e) { return false; } });
    for (let k = 0; k < urls.length; k += 200) { await PlacesUtils.history.remove(urls.slice(k, k + 200)); removed += Math.min(200, urls.length - k); }
  } catch (e) {}
  done(String(removed));
})();`

GECKO_FORGET_JS :: `const S = (() => { if (typeof ContextualIdentityService !== 'undefined') return ContextualIdentityService; for (const u of ['resource://gre/modules/ContextualIdentityService.sys.mjs', 'resource:///modules/ContextualIdentityService.sys.mjs']) { try { return ChromeUtils.importESModule(u).ContextualIdentityService; } catch (e) {} } throw new Error('no ContextualIdentityService'); })();
const i = S.getPublicIdentities().find(x => x.name === 'iris-' + arguments[0]);
if (i) { for (const t of Array.from(gBrowser.tabs)) if (t.userContextId === i.userContextId) gBrowser.removeTab(t, { animate: false });
  Services.clearData.deleteDataFromOriginAttributesPattern({ userContextId: i.userContextId }); S.remove(i.userContextId); }
return 1;`


@(test) test_engine_url_allowed :: proc(t: ^testing.T) {
	for u in ([?]string{"https://example.com/", "http://127.0.0.1:8099/index.html", "file:///home/me/a.html", "about:blank", "mailto:a@b.c", "HTTPS://EXAMPLE.COM", "magnet:?xt=urn:btih:abc", "https://x.test/a b"}) {
		testing.expectf(t, engine_url_allowed(u), "%q must open", u)
	}
	// what would run with the browser's own privileges, or reach its insides
	for u in ([?]string{"javascript:alert(1)", "JavaScript:alert(1)", " javascript:alert(1)", "java\tscript:alert(1)", "\x01javascript:alert(1)", "data:text/html,<script>alert(1)</script>",
	                    "blob:https://evil.test/1234", "chrome://browser/content/browser.xhtml", "resource://gre/modules/x.mjs", "about:config", "about:preferences", "moz-extension://x/y",
	                    "view-source:https://x.test", "jar:file:///a.zip!/b", "", "example.com", "https://x.test/\nfoo", "vbscript:x", "ftp://x.test/"}) {
		testing.expectf(t, !engine_url_allowed(u), "%q must not open", u)
	}
	testing.expect_value(t, url_scheme("HTTPS://x"), "https")
	testing.expect_value(t, url_scheme("no scheme"), "")
}

@(test) test_gecko_containers_found_one_way :: proc(t: ^testing.T) {
	// the module's path is not where 4.0.0 looked (every space shared one
	// container): each script takes the window's service, then either path
	for s in ([?]string{GECKO_NEW_TAB_JS, GECKO_POLL_JS, GECKO_END_PRIVATE_JS, GECKO_FORGET_JS}) {
		testing.expect(t, strings.contains(s, "typeof ContextualIdentityService !== 'undefined'"))
		testing.expect(t, !strings.contains(s, "importESModule('resource://gre/modules/ContextualIdentityService.sys.mjs').ContextualIdentityService"))
	}
}

@(test) test_gecko_scripts_survive_one_line :: proc(t: ^testing.T) {
	// json_str sends a script's newlines as spaces: a // comment would swallow
	// the rest of the script (a SyntaxError in the browser, and nothing works)
	scripts := [?]string{GECKO_TAB_PRELUDE, GECKO_NAV_JS, GECKO_NEW_TAB_JS, GECKO_DROP_INITIAL_JS, GECKO_HOVER_JS, GECKO_READ_CLIPBOARD_JS, GECKO_POLL_JS, GECKO_ICON_JS, GECKO_END_PRIVATE_JS, GECKO_FORGET_JS}
	for s, i in scripts {
		for line in strings.split_lines(s, context.temp_allocator) {
			l := strings.trim_space(line)
			testing.expectf(t, !strings.has_prefix(l, "//") && !strings.contains(l, " // "), "script %d has a line comment: %s", i, l)
		}
	}
}
