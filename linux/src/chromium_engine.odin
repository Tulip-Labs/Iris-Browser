// The Chromium engine: Chrome (for Testing, fetched on first run) run hidden in
// a private compositor, shown by Iris.
//
// Iris starts, and owns:
//   - a private nested Wayland compositor (headless sway), at the size and
//     scale of Iris's page rectangle;
//   - Chromium in it, as an ordinary Wayland client (--ozone-platform=wayland,
//     --kiosk: no browser chrome), with a profile of its own;
// then it shows the compositor's output in the page's rectangle (remote_view.odin:
// ext-image-copy-capture, damage by damage), forwards the pointer and keyboard to
// it as a virtual pointer and keyboard, and runs the tabs through the DevTools
// Protocol (chromium_cdp.odin) over a pair of pipes: one Chromium tab (a target) for
// each Iris tab, the one on screen activated. Iris draws its own tabs and spaces.
//
// No CEF, no Electron, no embedding, no offscreen rendering, no chromedriver, no
// Node: the browser is a binary Iris starts and a protocol Iris speaks itself.
//
// The files:
//   chromium_engine.odin    the engine's start and end, the flags, the sandbox
//   chromium_tabs.odin      Iris's tabs as targets, navigation, what a page reports
//   chromium_page.odin      the page on screen: frames, pointer, keys, clipboard
//   chromium_features.odin  dialogs, permissions, certificates, downloads, Shields
//   chromium_lite.odin      what keeps it light: freezing, discarding, idle
//   chromium_options.odin   the options (options.odin) applied; profile preferences
//   remote_view.odin, remote_session.odin   the compositor, capture, input, processes
// engine_api.odin lists what the rest of Iris calls.
package iris

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:testing"
import plat "../plat"

// ---------------------------------------------------------------- types the rest of Iris holds

/// the engine's part of a tab (engine_api.odin: Tab_View)
Tab_View :: struct {
	cv: ^Cr_Tab,
}

Cr_Life :: enum u8 { Live, Frozen, Discarded }

/// one Iris tab's counterpart in Chromium: a target and its session
Cr_Tab :: struct {
	tab:         ^Tab,
	target_id:   string,
	session:     string, // the flat session of the target ("" until it is attached)
	/// the browser context it lives in ("" the default one)
	context_id:  string,
	/// the create command went out, or the target was adopted
	created:     bool,
	attached:    bool,
	closing:     bool,
	/// the address to go to when the target is attached
	pending_url: string,
	cr_url:      string, // the address of the page last committed
	trace:       [dynamic]string, // a test run: the Page/Runtime events of this session, in order (to say what a page that did not finish had said)
	page_events: int,    // events of the Page and Runtime domains this session has sent (a page that loads and sends none is not heard)
	reattached:  int,    // how often its session was made again because it was not heard
	shim_title:  bool,   // the page's own script reported its title (it is the truth; Chromium's target title lags and may be an address)
	main_frame:  string,
	/// an isolated world of Iris's own for this page (0: none yet), and the navigation it belongs to
	iso_ctx:     int,
	iso_nav:     int,
	nav_n:       int,
	hist_ids:    [dynamic]int,
	hist_cur:    int,
	busy:        bool,
	finished:    bool,
	had_real:    bool,
	shield_on:   bool,
	page_ignore: i32,
	life:        Cr_Life,
	/// since when the tab has not been on screen
	bg_since:    f64,
	/// a discarded tab's address and scroll position
	discard_url: string,
	discard_scroll: f64,
	restore_scroll: f64,
	/// the zoom applied to the page (CSS zoom; the script that repeats it on each new document)
	zoom_script: string,
	zoom_done:   f64,
	/// a pop-up that came with an opener, shown once it knows where it goes
	popup_from:  string,
	/// the tab the page is talking to children of (OOPIF sessions, for Shields)
	children:    [dynamic]string,
	/// the address the last navigation Iris asked for went to (a failure is matched to it)
	nav_url:     string,
	/// the reader's page, written into the blank page when it commits
	reader_html: string,
	reader_base: string,
	find_text:   string,
	icon_key:    string,
	/// an answer to a dialog or a prompt is open for this tab
	ask:         int,
	/// Fetch is on for this page (Shields look at each request)
	fetch_on:    bool,
	/// the tab is muted (the shim is told again on each new document)
	muted:       bool,
	/// the frames (by execution context) that play sound now
	audio:       map[int]bool,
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

Cr_Ask_Kind :: enum u8 { Dialog, Permission }

/// what a page asked for that waits for an answer from Iris's chrome
Cr_Ask :: struct {
	kind:     Cr_Ask_Kind,
	tab_id:   int,
	session:  string,
	/// a permission: its kind ("geolocation", "notifications", "media"), the tab's origin, the asking frame's, and the shim's request
	perm:     string,
	origin:   string,
	embedded: string,
	req:      int,
	exec_ctx: int,
	cam, mic: bool,
	/// a dialog: its type ("alert", "confirm", "prompt", "beforeunload")
	dtype:    string,
}

/// what pages ask for (dialogs, permissions), until answered
Browser_Asks :: struct {
	open: map[int]Cr_Ask,
}

Download_Engine :: struct {
	/// Chromium's name for it: the guid
	guid: string,
	/// where Chromium put it, until it is moved to its name
	tmp:  string,
	/// the browser context it runs in ("" the default one)
	ctx:  string,
}

// ---------------------------------------------------------------- state

Cr_State :: enum { Off, Compositor, Browser, Session, Ready, Failed, Stopped }

Sandbox_Mode :: enum u8 {
	/// Chromium's own sandbox (user namespaces, seccomp), the default
	Native,
	/// the packaging provides one around the whole program (IRIS_CHROMIUM_SANDBOX=packaged:NAME)
	Packaged,
	/// switched off, on purpose (IRIS_CHROMIUM_SANDBOX=off): --no-sandbox is passed, and it is said
	Off,
	/// the native sandbox cannot run here and nobody chose otherwise: the engine does not start
	Unavailable,
}

Sandbox_Status :: struct {
	mode:   Sandbox_Mode,
	reason: string,
}

Chromium :: struct {
	state:       Cr_State,
	t_state:     f64,
	dir:         string, // the private runtime folder
	profile:     string,
	bin, version, sway_bin: string,
	sandbox:     Sandbox_Status,
	sway_pid, chrome_pid: i32,
	socket:      string, // the nested compositor's, absolute
	ipc:         string, // sway's control socket
	/// Iris's ends of the pipes (Chromium's 3 and 4 are the others)
	tick:        u32,

	/// the tab on screen (its page gets the frames)
	shown:       ^Tab,
	// the output's size follows the page's rectangle
	out_w, out_h: i32,
	out_scale:   f64,
	out_timer:   u32,
	out_applied: [3]f64,
	out_asked:   [3]f64,

	// targets and sessions
	targets:     map[string]^Cr_Tab, // by target id
	sessions:    map[string]^Cr_Tab, // by session id, a tab's own and its children's
	/// page targets attached that no Iris tab claims (yet): a pop-up, or ours whose answer is coming
	unclaimed:   [dynamic]Cr_Unclaimed,
	creating:    int, // createTarget commands whose answer has not come
	parking:     string, // the target Chromium opened itself: kept, never shown (the window must not close)
	parking_session: string,
	/// browser contexts: a space's (by its id), the private one's (PRIVATE_ID)
	contexts:    map[string]string,
	making_context: map[string]bool,

	dl_known:    map[string]^Download, // by guid; a record cleared from the list while it ran stays as nil (a tombstone)
	dl_orphan:   map[string]string,    // the file a cleared, still running download goes on to make: guid -> its final path
	private_seen: [dynamic]string,

	// hover (cursor shape and link under the pointer)
	hover_busy:  bool,
	hover_dirty: bool,
	hover_at:    f64,
	hover_link:  string,

	/// the last time a click or key went to the page (a pop-up soon after it was asked for)
	last_input:  f64,
	/// the bridge's name in pages (random for each run) and the secret that answers carry
	bridge:      string,
	secret:      string,

	// logging and numbers
	log_fd:      linux.Fd,
	debug:       bool,
	stats_timer: u32,
	stats_last:  [4]int,
	t0:          f64,
	test_hooks:  bool,
	/// the options were applied once (a later change may need the engine to start again)
	applied:     bool,
	shield_blocked: int,
	shield_seen:    int,
}

ce: Chromium

/// the browser context of the sandbox (a tab you chose to see despite its certificate, interstitial.odin)
SANDBOX_ID :: "iris-sandbox"

Cr_Unclaimed :: struct {
	session, target_id, url, opener: string,
	can_access_opener: bool,
	waiting: bool,
	ctx:     string,
}

// ---------------------------------------------------------------- logging

engine_log :: proc(format: string, args: ..any) {
	if ce.log_fd == 0 && !ce.debug do return
	line := fmt.tprintf("[%8.3f] ", mono_s() - ce.t0)
	text := fmt.tprintf(format, ..args)
	msg := strings.concatenate({line, text, "\n"}, context.temp_allocator)
	if ce.debug do fmt.eprint("engine: ", msg)
	if ce.log_fd > 0 do linux.write(ce.log_fd, transmute([]u8)msg)
}

/// a line for people to read (the log of this engine)
diag_log :: proc(format: string, args: ..any) {
	engine_log(format, ..args)
}

diag_exit :: proc(reason: string) {
	engine_log("Iris ends: %s", reason)
}

engine_name :: proc() -> string {
	return "Chromium"
}

// ---------------------------------------------------------------- the engine's start and end

engine_subprocess :: proc() -> (code: int, is_sub: bool) {
	if len(os.args) > 1 && os.args[1] == "--engine-guard" {
		remote_guard_main()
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
/// IRIS_ENGINE_SOFTWARE=1 or 0 says so; otherwise it is whether the machine has a
/// render node (a virtual machine or a container often has none, and a
/// compositor that wants one would not start). The option hardware_acceleration=false also says so.
engine_software :: proc() -> bool {
	@(static) cached: int // 0 not asked, 1 software, 2 GPU
	if cached == 0 {
		switch env("IRIS_ENGINE_SOFTWARE") {
		case "1": cached = 1
		case "0": cached = 2
		case:
			cached = 1
			for i in 128 ..< 144 do if os.exists(fmt.tprintf("/dev/dri/renderD%d", i)) do cached = 2
		}
	}
	return cached == 1 || !engine_opts.hardware_acceleration
}

// ---------------------------------------------------------------- the sandbox

@(private="file") CLONE_NEWNS :: uintptr(0x00020000)
@(private="file") CLONE_NEWUSER :: uintptr(0x10000000)
@(private="file") CLONE_NEWPID :: uintptr(0x20000000)
@(private="file") CLONE_NEWNET :: uintptr(0x40000000)

/// whether a process may make the namespaces Chromium's own sandbox is made of (a user
/// namespace with a pid, mount and network namespace in it). Asked of a child that makes
/// them and ends: Iris's own namespaces stay as they are.
user_namespaces_work :: proc() -> bool {
	pid, err := linux.fork()
	if err != nil do return false
	if pid == 0 {
		r := intrinsics.syscall(linux.SYS_unshare, CLONE_NEWUSER | CLONE_NEWPID | CLONE_NEWNET | CLONE_NEWNS)
		linux.exit_group(r == 0 ? 0 : 1)
	}
	st: u32
	linux.wait4(pid, &st, {}, nil)
	// WIFEXITED and a status of 0
	return st == 0
}

/// How Chromium is sandboxed here, decided once and logged at start. The native sandbox
/// whenever it can run. When it cannot (a process of root, a system that does not let a user
/// make namespaces, a container), the engine does not start unless the person or the
/// packaging said otherwise: IRIS_CHROMIUM_SANDBOX=off (then --no-sandbox is passed, and
/// the log line and this status say the sandbox is off) or =packaged:NAME (the package
/// wraps Chromium in its own sandbox, as a Flatpak's zypak does). --no-sandbox is never
/// passed for any other reason.
chromium_sandbox_mode :: proc() -> Sandbox_Status {
	@(static) cached: Sandbox_Status
	@(static) done: bool
	if done do return cached
	done = true
	switch want := env("IRIS_CHROMIUM_SANDBOX"); {
	case want == "off":
		cached = {.Off, "switched off by IRIS_CHROMIUM_SANDBOX=off"}
	case strings.has_prefix(want, "packaged:"):
		cached = {.Packaged, strings.clone(want[len("packaged:"):])}
	case linux.geteuid() == 0:
		cached = {.Unavailable, "Iris runs as root, and Chromium does not start its sandbox as root"}
	case !user_namespaces_work():
		cached = {.Unavailable, "this system does not let a program make user namespaces (kernel.unprivileged_userns_clone, or an AppArmor rule on it)"}
	case:
		cached = {.Native, "Chromium's own sandbox"}
	}
	return cached
}

sandbox_line :: proc(s: Sandbox_Status) -> string {
	switch s.mode {
	case .Native: return fmt.tprintf("sandbox: ON (native: %s)", s.reason)
	case .Packaged: return fmt.tprintf("sandbox: ON (provided by the package: %s)", s.reason)
	case .Off: return fmt.tprintf("sandbox: OFF (%s): a page that breaks Chromium reaches everything Iris can", s.reason)
	case .Unavailable: return fmt.tprintf("sandbox: UNAVAILABLE (%s)", s.reason)
	}
	return "sandbox: unknown"
}

// ---------------------------------------------------------------- the flags

/// Every flag Chromium is started with, and why. One place, so a flag is never a surprise.
/// (Options that are not flags are the profile's Preferences: chromium_options.odin.)
chromium_flags :: proc(sandbox: Sandbox_Status) -> []string {
	f := make([dynamic]string, context.temp_allocator)
	add :: proc(f: ^[dynamic]string, s: ..string) { for x in s do append(f, x) }
	o := engine_opts

	// ---- how it is driven
	// the DevTools Protocol on fds 3 and 4: no port, no WebSocket, nothing for another program to reach
	add(&f, "--remote-debugging-pipe")
	// the Extensions domain of the protocol (loadUnpacked, uninstall, storage) answers only with this
	// flag and a pipe, and a pipe is Iris's alone (no other program can reach it)
	add(&f, "--enable-unsafe-extension-debugging")
	// a Wayland client of Iris's private compositor, never the desktop's
	add(&f, "--ozone-platform=wayland")
	// fullscreen with no browser chrome (Iris draws the tabs, the address, the menus)
	add(&f, "--kiosk")
	// Chrome for Testing puts an infobar ("controlled by automated test software") over the page
	// when it is driven over a DevTools pipe, which would push the page down by 40 px under Iris's
	// own rectangle; Chromium's own code skips that bar for a GPU test run (--test-type=gpu), a mode
	// that changes nothing else a person would see (it only quiets the warnings for unusual flags)
	add(&f, "--test-type=gpu")
	add(&f, fmt.tprintf("--user-data-dir=%s", ce.profile))
	add(&f, fmt.tprintf("--disk-cache-dir=%s", join({cache_dir(), "chromium"}, context.temp_allocator)))

	// ---- no first-run, no nagging
	add(&f, "--no-first-run", "--no-default-browser-check", "--noerrdialogs", "--disable-session-crashed-bubble", "--hide-crash-restore-bubble",
		"--disable-search-engine-choice-screen", "--disable-default-apps", "--disable-prompt-on-repost")

	// ---- no phoning home: nothing in the background that Iris did not ask for
	if o.background_services_off {
		add(&f, "--disable-background-networking", "--disable-component-update", "--disable-sync", "--disable-domain-reliability",
			"--disable-client-side-phishing-detection", "--disable-breakpad", "--disable-component-extensions-with-background-pages",
			"--metrics-recording-only", "--no-pings")
		// Translate and Media Router ask servers, OptimizationHints downloads models, Autofill's server
		// predictions send forms out, CalculateNativeWinOcclusion polls windows for nothing here
		add(&f, "--disable-features=Translate,TranslateUI,MediaRouter,OptimizationHints,OptimizationGuideModelDownloading,OptimizationHintsFetching,AutofillServerCommunication,CalculateNativeWinOcclusion,GlobalMediaControls")
	} else {
		add(&f, "--disable-features=Translate,CalculateNativeWinOcclusion")
	}
	// logins and cards are never kept in the host's wallet: the profile's own file, which Iris owns
	add(&f, "--password-store=basic")

	// ---- the same on every desktop
	// colours as the sRGB the pages mean, not a monitor profile the host happens to have
	add(&f, "--force-color-profile=srgb")
	add(&f, fmt.tprintf("--lang=%s", first_language(o.languages)))

	// ---- the GPU: a light one, or none
	if engine_software() {
		// software drawing: no GPU process work at all (the compositor has no render node to share)
		add(&f, "--disable-gpu", "--disable-gpu-compositing")
	} else {
		// the GPU process stays: with the GPU it is lighter than drawing on the CPU. No shader
		// disk cache churn, and rasterization on the GPU
		add(&f, "--enable-gpu-rasterization", "--disable-gpu-shader-disk-cache")
	}

	// ---- weight: processes and memory (the measured policy: chromium_lite.odin)
	m := memory_policy()
	if m.renderer_limit > 0 do add(&f, fmt.tprintf("--renderer-process-limit=%d", m.renderer_limit))
	if m.js_heap_mb > 0 do add(&f, fmt.tprintf("--js-flags=--max-old-space-size=%d", m.js_heap_mb))
	if m.low_end_mode do add(&f, "--enable-low-end-device-mode")

	// ---- what the options say
	switch o.perm_autoplay {
	case .User_Gesture_Required: add(&f, "--autoplay-policy=user-gesture-required")
	case .No_User_Gesture_Required: add(&f, "--autoplay-policy=no-user-gesture-required")
	case .Document_User_Activation_Required: add(&f, "--autoplay-policy=document-user-activation-required")
	}
	if !o.spellcheck do add(&f, "--disable-spell-checking")
	if o.caret_browsing do add(&f, "--enable-caret-browsing")

	// ---- the sandbox, said, never silent
	if sandbox.mode == .Off do add(&f, "--no-sandbox")

	// extra flags for tests and for the person who knows (space separated); logged with the rest
	for x in strings.fields(env("IRIS_CHROMIUM_FLAGS"), context.temp_allocator) do add(&f, x)

	// the page Chromium opens first (kept as the window's parking tab)
	add(&f, "about:blank")
	return f[:]
}

@(private="file") first_language :: proc(langs: string) -> string {
	l := langs
	if i := strings.index_any(l, ",;"); i >= 0 do l = l[:i]
	return len(l) > 0 ? l : "en-US"
}

// ---------------------------------------------------------------- start

engine_start :: proc() -> bool {
	lite_heap_init()
	ce.t0 = mono_s()
	ce.debug = env("IRIS_ENGINE_DEBUG") == "1"
	ce.test_hooks = env("IRIS_ENGINE_TEST") == "1"
	if p := env("IRIS_ENGINE_LOG"); len(p) > 0 {
		fd, err := linux.open(strings.clone_to_cstring(p, context.temp_allocator), {.WRONLY, .CREAT, .APPEND, .CLOEXEC}, {.IRUSR, .IWUSR})
		if err == nil do ce.log_fd = fd
	}
	engine_options_load()
	bin, version, ok := chromium_ensure()
	if !ok || len(bin) == 0 {
		fmt.eprintln("Iris needs Chromium (Chrome for Testing): it could not be found or fetched; IRIS_CHROMIUM_BIN names one")
		return false
	}
	ce.bin, ce.version = strings.clone(bin), strings.clone(version)
	ce.sway_bin = len(env("IRIS_ENGINE_SWAY")) > 0 ? strings.clone(env("IRIS_ENGINE_SWAY")) : which("sway")
	if len(ce.sway_bin) == 0 {
		fmt.eprintln("Iris needs sway for its private compositor: put it on the PATH or set IRIS_ENGINE_SWAY")
		return false
	}
	ce.sandbox = chromium_sandbox_mode()
	engine_log("engine: Chromium %s at %s, compositor %s", ce.version, ce.bin, ce.sway_bin)
	engine_log("%s", sandbox_line(ce.sandbox))
	if ce.sandbox.mode == .Unavailable {
		text := strings.concatenate({"Chromium's sandbox cannot run here: ", ce.sandbox.reason, ". Iris does not start Chromium without it unless you say so: set IRIS_CHROMIUM_SANDBOX=off to run it unsandboxed, knowing that a page that breaks Chromium then reaches everything you can"}, context.temp_allocator)
		fmt.eprintln(text)
		engine_log("FAILED: %s", text)
		return false
	}
	if ce.sandbox.mode == .Off do fmt.eprintln("Iris: ", sandbox_line(ce.sandbox))
	if !remote_guard_start() {
		fmt.eprintln("Iris could not start its guardian process")
		return false
	}
	// the private folder: the compositor's sockets live in it
	run := env("XDG_RUNTIME_DIR")
	base := len(run) > 0 ? run : "/tmp"
	ce.dir = fmt.aprintf("%s/iris-engine-%d", base, os.get_pid())
	os.make_directory_all(ce.dir, {.Read_User, .Write_User, .Execute_User})
	remote_guard_tell('d', ce.dir)

	ce.out_w, ce.out_h, ce.out_scale = 1280, 800, 1
	conf := fmt.tprintf("%s/sway.conf", ce.dir)
	write_file(conf, transmute([]u8)sway_config())
	env_add := make([dynamic]string, context.temp_allocator)
	append(&env_add, fmt.tprintf("XDG_RUNTIME_DIR=%s", ce.dir), "WLR_BACKENDS=headless", "WLR_LIBINPUT_NO_DEVICES=1", "WLR_HEADLESS_OUTPUTS=1")
	append(&env_add, ..remote_isolation_env(ce.dir))
	if engine_software() do append(&env_add, "WLR_RENDERER=pixman")
	pid, spawned := spawn_process({ce.sway_bin, "-c", conf}, remote_env(env_add[:]), fmt.tprintf("%s/sway.log", ce.dir), {guard_fd = -1, new_group = true, die_with_parent = true})
	if !spawned {
		fmt.eprintln("Iris could not start sway")
		return false
	}
	ce.sway_pid = pid
	remote_guard_tell('g', fmt.tprintf("%d", pid))
	ce.ipc = fmt.aprintf("%s/sway-ipc.%d.%d.sock", ce.dir, linux.getuid(), pid)
	ce.socket = "" // found when sway has made it: it takes the first free name (wayland-0, or wayland-1...)
	engine_state(.Compositor)
	ce.tick = g_timeout_add_full(G_PRIORITY_DEFAULT, 40, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		m := ui_busy_start()
		r := engine_tick()
		ui_busy_stop(.Tick, m)
		return r ? 1 : 0
	}, nil, nil)
	if env("IRIS_ENGINE_STATS") == "1" do engine_stats_start()
	// Shields: the matcher and Brave's engine, from the lists (shields.odin)
	chromium_shields_start()
	return true
}

@(private="file") sway_config :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "default_border none\ndefault_floating_border none\ntitlebar_border_thickness 0\ntitlebar_padding 0\n")
	strings.write_string(&b, "focus_follows_mouse no\nmouse_warping none\nxwayland disable\n")
	strings.write_string(&b, "seat * hide_cursor 1\n")
	fmt.sbprintf(&b, "output * resolution %dx%d scale %v\n", ce.out_w, ce.out_h, ce.out_scale)
	strings.write_string(&b, "output * background #ffffff solid_color\n")
	// whatever the browser opens fills the output: the page, or a dialog over it
	strings.write_string(&b, "for_window [app_id=\".*\"] fullscreen enable\n")
	return strings.to_string(b)
}

@(private="file") engine_state :: proc(s: Cr_State) {
	ce.state = s
	ce.t_state = mono_s()
	engine_log("state: %v", s)
}

/// the engine's start-up, step by step, on a timer that ends when it is ready
@(private="file") engine_tick :: proc() -> bool {
	elapsed := mono_s() - ce.t_state
	switch ce.state {
	case .Compositor:
		if !remote_alive(ce.sway_pid) {
			engine_fail("sway (the private compositor) ended: see its log")
			return false
		}
		if elapsed > 20 {
			engine_fail("the private compositor did not come up in 20 seconds")
			return false
		}
		if len(ce.socket) == 0 {
			for i in 0 ..< 8 {
				if p := fmt.tprintf("%s/wayland-%d", ce.dir, i); os.exists(p) {
					ce.socket = strings.clone(p)
					engine_log("compositor socket: %s", p)
					break
				}
			}
		}
		if len(ce.socket) == 0 || !os.exists(ce.ipc) do return true
		if !rv_connect(ce.socket) {
			if gw.display != nil do engine_fail("the private compositor lacks what Iris needs")
			return true
		}
		start_browser()
	case .Browser:
		if !remote_alive(ce.chrome_pid) {
			engine_fail("the browser ended before it could be controlled: see its log")
			return false
		}
		if elapsed > 60 {
			engine_fail("the browser did not answer on its DevTools pipe in 60 seconds")
			return false
		}
	case .Session:
		if elapsed > 30 {
			engine_fail("the browser did not set up its session in 30 seconds")
			return false
		}
	case .Ready, .Failed, .Stopped, .Off:
		ce.tick = 0
		return false
	}
	return true
}

@(private="file") engine_fail :: proc(reason: string) {
	engine_log("FAILED: %s", reason)
	engine_state(.Failed)
	ce.tick = 0
	text := strings.concatenate({"The page engine failed: ", reason}, context.temp_allocator)
	fmt.eprintln(text)
	browser_toast(text)
}

remote_nested_gone :: proc(why: string) {
	if ce.state == .Stopped do return
	engine_fail(why)
}

@(private="file") engine_pipe_closed :: proc() {
	if ce.state == .Stopped || ce.state == .Failed do return
	engine_fail("the browser closed")
}

@(private="file") start_browser :: proc() {
	ce.profile = len(env("IRIS_CHROMIUM_PROFILE")) > 0 ? strings.clone(env("IRIS_CHROMIUM_PROFILE")) : strings.clone(data_path("chromium/profile"))
	make_dirs(ce.profile)
	make_dirs(join({cache_dir(), "chromium"}, context.temp_allocator))
	// a lock left by a Chromium that was killed: Iris holds the profile alone
	for l in ([?]string{"SingletonLock", "SingletonSocket", "SingletonCookie"}) do os.remove(join({ce.profile, l}, context.temp_allocator))
	chromium_write_preferences()
	ce.bridge = fmt.aprintf("__iris_%s", random_hex(6))
	ce.secret = strings.clone(random_hex(12))

	// the DevTools pipe: Iris writes one end of the first, Chromium reads the other on its fd 3;
	// Chromium writes on its fd 4, Iris reads
	to_c, from_c: [2]linux.Fd // [0] read, [1] write
	if linux.pipe2(&to_c, {.CLOEXEC}) != nil || linux.pipe2(&from_c, {.CLOEXEC}) != nil {
		engine_fail("no pipes for the browser")
		return
	}
	env_add := make([dynamic]string, context.temp_allocator)
	append(&env_add, fmt.tprintf("WAYLAND_DISPLAY=%s", ce.socket), "XDG_SESSION_TYPE=wayland", "CHROME_LOG_FILE=", "BREAKPAD_DUMP_LOCATION=/dev/null")
	append(&env_add, ..remote_isolation_env(ce.dir))
	flags := chromium_flags(ce.sandbox)
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, ce.bin)
	append(&argv, ..flags)
	engine_log("flags: %s", strings.join(flags, " ", context.temp_allocator))
	pid, ok := spawn_process(argv[:], remote_env(env_add[:]), fmt.tprintf("%s/browser.log", ce.dir), {guard_fd = -1, group = ce.sway_pid, die_with_parent = true, pipe_in = i32(to_c[0]), pipe_out = i32(from_c[1])})
	linux.close(to_c[0])
	linux.close(from_c[1])
	if !ok {
		linux.close(to_c[1])
		linux.close(from_c[0])
		engine_fail("the browser could not be started")
		return
	}
	ce.chrome_pid = pid
	remote_guard_tell('p', fmt.tprintf("%d", pid))
	cdp.on_event = cdp_event
	cdp.on_close = engine_pipe_closed
	cdp_open(from_c[0], to_c[1])
	engine_state(.Session)
	session_begin()
}

/// the pipe is open: what is asked of the browser itself, once
@(private="file") session_begin :: proc() {
	// every target's life, for titles and addresses (events only: nothing is asked again)
	cdp_fire("", "Target.setDiscoverTargets", `{"discover":true}`)
	// attach to every page as it is made, paused until Iris has set it up (flat sessions)
	cdp_send("", "Target.setAutoAttach", `{"autoAttach":true,"waitForDebuggerOnStart":true,"flatten":true}`, proc(r: ^Cdp_Reply, d: rawptr) {
		if !r.ok {
			engine_fail(strings.concatenate({"the browser would not attach to its pages: ", r.message}, context.temp_allocator))
			return
		}
		// the window's own first page is attached too (its event comes with this answer): the engine is ready then
		engine_ready_soon()
	})
	// downloads: into Iris's folder under the guid's name, with events (chromium_features.odin)
	downloads_setup("")
}

@(private="file") ready_soon_set: bool

@(private="file") engine_ready_soon :: proc() {
	if ready_soon_set do return
	ready_soon_set = true
	// the parking tab's attach event is in the pipe already when this answer comes; one turn of the loop later it has been seen
	idle(proc(_: rawptr) {
		if ce.state != .Session do return
		engine_state(.Ready)
		engine_log("ready: Chromium %s (pid %d)", ce.version, ce.chrome_pid)
		engine_apply_options(engine_opts)
		cdp_send("", "Browser.getVersion", "", proc(r: ^Cdp_Reply, d: rawptr) {
			engine_log("browser: %s, protocol %s", cdp_r_str(r, "product"), cdp_r_str(r, "protocolVersion"))
		})
		engine_flush_pending()
		engine_output_wanted_any()
		lite_start()
		ext_start()
		engine_test_ready()
	}, nil)
}

random_hex :: proc(n: int) -> string {
	b := make([]u8, n, context.temp_allocator)
	linux.getrandom(b, {})
	sb := strings.builder_make(context.temp_allocator)
	for x in b do fmt.sbprintf(&sb, "%02x", x)
	return strings.to_string(sb)
}

engine_stop :: proc() {
	if ce.state == .Off || ce.state == .Stopped do return
	engine_log("engine: stopping")
	for s in ([?]^u32{&ce.stats_timer, &ce.out_timer, &ce.tick}) {
		if s^ != 0 do g_source_remove(s^)
		s^ = 0
	}
	engine_stats_line("final")
	lite_stop()
	// the browser first, asked to close so its profile is saved, then sway; then whatever is left of the group
	if cdp.open {
		// private browsing ends with Iris: its cookies and storage go with its context (a second at most)
		if ce.state == .Ready {
			end_private()
			cdp_wait(cdp.next_id, 1500)
		}
		cdp_send("", "Browser.close", "")
		cdp_flush()
		for _ in 0 ..< 100 {
			if !remote_alive(ce.chrome_pid) do break
			linux.nanosleep(&linux.Time_Spec{time_sec = 0, time_nsec = 20_000_000}, nil)
		}
	}
	cdp_close()
	rv_close()
	if remote_alive(ce.chrome_pid) do remote_kill_wait(ce.chrome_pid, true)
	if ce.sway_pid > 0 {
		remote_kill_group(ce.sway_pid)
		remote_kill_wait(ce.sway_pid, true)
	}
	remote_guard_release()
	engine_state(.Stopped)
	if len(ce.dir) > 0 do os.remove_all(ce.dir)
}

// ---------------------------------------------------------------- engine_api: the small calls

engine_shields_level_changed :: proc() { shields_level_changed() }

/// Chromium opens no pages of its own that Iris would show: its internal pages are not Iris's
/// (chrome://, devtools://, the extensions' pages); about:blank and srcdoc are the page's own
internal_url :: proc(u: string) -> bool {
	i := strings.index_byte(u, ':')
	if i <= 0 do return false
	scheme := strings.to_lower(strings.trim_space(u[:i]), context.temp_allocator)
	switch scheme {
	case "chrome", "chrome-untrusted", "chrome-error", "chrome-search", "chrome-extension", "chrome-devtools", "devtools", "isolated-app", "edge", "brave", "view-source":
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

/// what tab_load may give the browser. A scheme that runs code or reaches the
/// browser's insides (javascript:, data:, blob:, chrome:, filesystem:) must never get there, whoever
/// asked: a page's link, a planner's call, a saved session, another program. Control
/// characters are refused outright: a URL parser drops a tab or a newline
/// ("java\tscript:") and the scheme would be another than the one checked here.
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
	case "view-source":
		// the source of a web page (Chromium shows it itself), never of anything else
		rest := strings.to_lower(u[len("view-source:"):], context.temp_allocator)
		return strings.has_prefix(rest, "http://") || strings.has_prefix(rest, "https://")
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

warm_for_search :: proc() {}

/// a name looked up ahead: Chromium does it itself (its own predictor), from the page's links
tab_warm_dns :: proc(t: ^Tab, host: string) {}

// ---------------------------------------------------------------- the nested output follows the page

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
remote_shown_page :: proc() -> ^Page {
	t := ce.shown
	if t == nil || t.page == nil || !t.page.visible || !browser_tab_alive(t) do return nil
	return t.page
}

// the frame is uploaded as it comes
page_latch :: proc(p: ^Page) {}

/// Iris drew a frame: the capture may ask for the next
flush_rendered :: proc(p: ^Page) {
	if p == remote_shown_page() do gw_presented()
}

page_place :: proc(p: ^Page, x, y, w, h: f64, scale: f64) {
	p.x, p.y = x, y
	p.placed = true
	// whole logical pixels: the output is exactly this
	// many device pixels, and the texture is drawn one to one
	w, h := math.floor(w), math.floor(h)
	if w > 0 && h > 0 do p.w, p.h = w, h
	p.scale = scale
	engine_log("page rect: x=%.1f y=%.1f w=%.0f h=%.0f scale=%.3f", p.x, p.y, p.w, p.h, p.scale)
	if p == remote_shown_page() do engine_output_wanted(p)
}

/// the nested output follows the page: its size in device pixels at Iris's
/// scale, applied a moment after the last change (a drag-resize is one change)
engine_output_wanted :: proc(p: ^Page) {
	ce.out_w = i32(math.round(p.w * p.scale))
	ce.out_h = i32(math.round(p.h * p.scale))
	ce.out_scale = p.scale
	if ce.out_timer != 0 do g_source_remove(ce.out_timer)
	delay := u32(ce.out_applied[0] == 0 ? 0 : 60)
	ce.out_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, delay, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		ce.out_timer = 0
		engine_output_apply()
		return 0
	}, nil, nil)
}

@(private="file") engine_output_apply :: proc() {
	if ce.state != .Ready && ce.state != .Session && ce.state != .Browser do return
	want := [3]f64{f64(ce.out_w), f64(ce.out_h), ce.out_scale}
	if want == ce.out_applied || ce.out_w < 16 || ce.out_h < 16 do return
	// sway sets the output's mode in physical pixels; logical = physical / scale
	cmd := fmt.tprintf("output * resolution %dx%d scale %v", ce.out_w, ce.out_h, ce.out_scale)
	ce.out_asked = want
	rv_sway_command(ce.ipc, cmd, proc(ok: bool) {
		if !ok do return
		ce.out_applied = ce.out_asked
		engine_log("output: %dx%d scale %v", int(ce.out_asked[0]), int(ce.out_asked[1]), ce.out_asked[2])
		gw_want_full()
	})
}

engine_output_wanted_any :: proc() {
	if p := remote_shown_page(); p != nil do engine_output_wanted(p)
}

// ---------------------------------------------------------------- numbers for CI

@(private="file") engine_stats_start :: proc() {
	ce.stats_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, 1000, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		engine_stats_line("1s")
		return 1
	}, nil, nil)
}

@(private="file") engine_stats_line :: proc(what: string) {
	if ce.log_fd == 0 && !ce.debug do return
	cur := [4]int{gw.frames, gw.uploads, gw.upload_px, cdp.sent}
	d := cur - ce.stats_last
	ce.stats_last = cur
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
	lat = strings.concatenate({lat, ui_probe_take(), ui_busy_take(), rv_capture_take(), cdp_take()}, context.temp_allocator)
	engine_log("stat %s: capture_frames=%d uploads=%d upload_px=%d cdp_total=%d full_uploads=%d shield_seen=%d shield_blocked=%d%s", what, d[0], d[1], d[2], d[3], gw.full_uploads, ce.shield_seen, ce.shield_blocked, lat)
}

// ---------------------------------------------------------------- tests

@(test) test_engine_url_allowed :: proc(t: ^testing.T) {
	for u in ([?]string{"https://example.com/", "http://127.0.0.1:8099/index.html", "file:///home/me/a.html", "about:blank", "mailto:a@b.c", "HTTPS://EXAMPLE.COM", "magnet:?xt=urn:btih:abc", "https://x.test/a b", "view-source:https://example.com/"}) {
		testing.expectf(t, engine_url_allowed(u), "%q must open", u)
	}
	// what would run with the browser's own privileges, or reach its insides
	for u in ([?]string{"javascript:alert(1)", "JavaScript:alert(1)", " javascript:alert(1)", "java\tscript:alert(1)", "\x01javascript:alert(1)", "data:text/html,<script>alert(1)</script>",
	                    "blob:https://evil.test/1234", "chrome://settings", "chrome://inspect", "devtools://devtools/bundled/inspector.html", "about:config", "about:preferences", "chrome-extension://x/y",
	                    "view-source:file:///etc/passwd", "view-source:chrome://settings", "filesystem:https://x.test/temporary/a", "", "example.com", "https://x.test/\nfoo", "vbscript:x", "ftp://x.test/"}) {
		testing.expectf(t, !engine_url_allowed(u), "%q must not open", u)
	}
	testing.expect_value(t, url_scheme("HTTPS://x"), "https")
	testing.expect_value(t, url_scheme("no scheme"), "")
}

@(test) test_internal_urls :: proc(t: ^testing.T) {
	for u in ([?]string{"chrome://version", "CHROME://gpu", "devtools://x", "about:version", "about:config", "chrome-error://chromewebdata/", "view-source:https://a.test"}) {
		testing.expectf(t, internal_url(u), "%q is Chromium's own", u)
	}
	for u in ([?]string{"https://a.test/", "about:blank", "about:srcdoc", "about:blank#x", "file:///a"}) {
		testing.expectf(t, !internal_url(u), "%q is not", u)
	}
}

@(test) test_flags_are_one_place :: proc(t: ^testing.T) {
	engine_opts = engine_options_default()
	ce.profile = "/tmp/p"
	f := chromium_flags({.Native, "test"})
	all := strings.join(f, " ", context.temp_allocator)
	for must in ([?]string{"--remote-debugging-pipe", "--ozone-platform=wayland", "--password-store=basic", "--disable-background-networking", "--disable-component-update", "--disable-sync", "--no-first-run", "--no-default-browser-check", "MediaRouter", "OptimizationHints", "Translate", "AutofillServerCommunication", "CalculateNativeWinOcclusion"}) {
		testing.expectf(t, strings.contains(all, must), "the flags must hold %s", must)
	}
	// never silently unsandboxed
	testing.expect(t, !strings.contains(all, "--no-sandbox"))
	testing.expect(t, !strings.contains(all, "--remote-debugging-port"))
	off := strings.join(chromium_flags({.Off, "test"}), " ", context.temp_allocator)
	testing.expect(t, strings.contains(off, "--no-sandbox"))
	testing.expect(t, strings.contains(sandbox_line({.Off, "test"}), "OFF"))
}

