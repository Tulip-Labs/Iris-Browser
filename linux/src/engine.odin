// The page engine: iris-engine, Falkon's engine (falkon/), run hidden in a
// private compositor and shown by Iris.
//
// Iris starts, and owns:
//   - a private nested Wayland compositor (headless sway), exactly the size
//     of the page area in device pixels at Iris's own scale;
//   - iris-engine in it, an ordinary Wayland client with one full-screen
//     window (its stage) that shows the page, or the two of split view;
// and shows the compositor's output in the page area (nested.odin: capture,
// damage by damage), with the pointer and the keyboard forwarded to it as a
// virtual pointer and keyboard. Everything else goes over one socket, a line
// of JSON per message (falkon/iris/protocol.md): tabs, addresses, what the
// pages ask, Shields, downloads. Iris draws every tab, bar and menu itself.
package iris

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:sys/linux"
import plat "../plat"

/// the stage on screen: the engine's frames go into its texture
Page :: struct {
	tex:      Texture,
	full:     bool,
	on_frame: proc(p: ^Page),
	/// where it is in Iris's window (logical pixels), and the window's scale
	x, y, w, h: f64,
	scale:    f64,
	pointer:  [2]f64,
	cursor:   plat.Cursor_Shape,
}

Engine_State :: enum { Off, Compositor, Engine, Ready, Failed, Stopped }

Engine :: struct {
	state:      Engine_State,
	t_state:    f64,
	dir:        string, // the private runtime folder
	sway_bin, engine_bin: string,
	sway_pid, engine_pid: i32,
	socket:     string, // the nested compositor's
	ipc:        string, // sway's control socket
	fd:         linux.Fd, // Iris's end of the engine's socket
	fd_src:     u32,
	inbuf:      [dynamic]u8,
	queue:      [dynamic]string, // what waits for the engine to be ready
	tick:       u32,
	page:       Page,
	out_w, out_h: i32,
	out_scale:  f64,
	out_timer:  u32,
	out_applied: [3]f64,
	out_asked:  [3]f64,
	log_fd:     linux.Fd,
	t0:         f64,
	last_layout: string,
	last_copy:  string,
}

eng: Engine

engine_log :: proc(format: string, args: ..any) {
	if eng.log_fd <= 0 && env("IRIS_ENGINE_DEBUG") != "1" do return
	line := fmt.tprintf("[%.3f] %s\n", mono_s() - eng.t0, fmt.tprintf(format, ..args))
	if eng.log_fd > 0 do linux.write(eng.log_fd, transmute([]u8)line)
	if env("IRIS_ENGINE_DEBUG") == "1" do fmt.eprint(line)
}

@(private="file") which :: proc(name: string) -> string {
	for d in strings.split(env("PATH"), ":", context.temp_allocator) {
		if len(d) == 0 do continue
		p := join({d, name}, context.temp_allocator)
		if os.exists(p) && !os.is_dir(p) do return strings.clone(p)
	}
	return ""
}

/// iris-engine: IRIS_ENGINE_BIN, beside Iris, in the Flatpak, or on the PATH
@(private="file") find_engine :: proc() -> string {
	if v := env("IRIS_ENGINE_BIN"); len(v) > 0 do return strings.clone(v)
	if exe, err := os.get_executable_path(context.temp_allocator); err == nil {
		for c in ([?]string{"iris-engine", "../libexec/iris/iris-engine", "../falkon/build/bin/iris-engine"}) {
			p, _ := filepath.clean(join({filepath.dir(exe), c}, context.temp_allocator), context.temp_allocator)
			if os.exists(p) do return strings.clone(p)
		}
	}
	if os.exists("/app/libexec/iris/iris-engine") do return "/app/libexec/iris/iris-engine"
	return which("iris-engine")
}

/// no GPU to draw with: the compositor and the engine draw on the CPU
engine_software :: proc() -> bool {
	@(static) cached: int
	if cached == 0 {
		switch env("IRIS_SOFTWARE") {
		case "1": cached = 1
		case "0": cached = 2
		case:
			cached = 1
			for i in 128 ..< 144 do if os.exists(fmt.tprintf("/dev/dri/renderD%d", i)) do cached = 2
		}
	}
	return cached == 1
}

engine_subprocess :: proc() -> (code: int, is_sub: bool) {
	if len(os.args) > 1 && os.args[1] == "--engine-guard" {
		guard_main()
		return 0, true
	}
	return 0, false
}

engine_name :: proc() -> string { return "iris-engine (Falkon)" }

engine_start :: proc() -> bool {
	eng.t0 = mono_s()
	eng.page = {w = 800, h = 600, scale = 1, full = true}
	eng.page.on_frame = proc(p: ^Page) { ui_dirty() }
	if p := env("IRIS_ENGINE_LOG"); len(p) > 0 {
		fd, err := linux.open(strings.clone_to_cstring(p, context.temp_allocator), {.WRONLY, .CREAT, .APPEND, .CLOEXEC}, {.IRUSR, .IWUSR})
		if err == nil do eng.log_fd = fd
	}
	eng.engine_bin = find_engine()
	if len(eng.engine_bin) == 0 {
		fmt.eprintln("Iris needs iris-engine (Falkon's engine): build falkon/ or set IRIS_ENGINE_BIN")
		return false
	}
	eng.sway_bin = len(env("IRIS_SWAY")) > 0 ? strings.clone(env("IRIS_SWAY")) : which("sway")
	if len(eng.sway_bin) == 0 {
		fmt.eprintln("Iris needs sway for its private compositor: put it on the PATH or set IRIS_SWAY")
		return false
	}
	engine_log("engine: %s, compositor %s", eng.engine_bin, eng.sway_bin)
	if !guard_start() {
		fmt.eprintln("Iris could not start its guardian process")
		return false
	}
	run := env("XDG_RUNTIME_DIR")
	base := len(run) > 0 ? run : "/tmp"
	eng.dir = fmt.aprintf("%s/iris-engine-%d", base, os.get_pid())
	os.make_directory_all(eng.dir, {.Read_User, .Write_User, .Execute_User})
	guard_tell('d', eng.dir)

	eng.out_w, eng.out_h, eng.out_scale = 1280, 800, 1
	conf := fmt.tprintf("%s/sway.conf", eng.dir)
	write_file(conf, transmute([]u8)sway_config())
	add := make([dynamic]string, context.temp_allocator)
	append(&add, fmt.tprintf("XDG_RUNTIME_DIR=%s", eng.dir), "WLR_BACKENDS=headless", "WLR_LIBINPUT_NO_DEVICES=1", "WLR_HEADLESS_OUTPUTS=1")
	// the private compositor only shows one surface the engine drew: software is enough, and a GPU
	// renderer there brought it down on some drivers (a Flatpak on NixOS)
	append(&add, "WLR_RENDERER=pixman")
	pid, ok := spawn_process({eng.sway_bin, "-c", conf}, child_env(add[:]), fmt.tprintf("%s/sway.log", eng.dir), {guard_fd = -1, new_group = true, die_with_parent = true})
	if !ok {
		fmt.eprintln("Iris could not start sway")
		return false
	}
	eng.sway_pid = pid
	guard_tell('g', fmt.tprintf("%d", pid))
	eng.ipc = fmt.aprintf("%s/sway-ipc.%d.%d.sock", eng.dir, linux.getuid(), pid)
	engine_state(.Compositor)
	eng.tick = g_timeout_add_full(G_PRIORITY_DEFAULT, 40, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		return engine_tick() ? 1 : 0
	}, nil, nil)
	return true
}

@(private="file") sway_config :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "default_border none\ndefault_floating_border none\ntitlebar_border_thickness 0\ntitlebar_padding 0\n")
	strings.write_string(&b, "focus_follows_mouse no\nmouse_warping none\nxwayland disable\n")
	strings.write_string(&b, "seat * hide_cursor 1\n")
	fmt.sbprintf(&b, "output * resolution %dx%d scale %v\n", eng.out_w, eng.out_h, eng.out_scale)
	fmt.sbprintf(&b, "output * background %s solid_color\n", color_hex(TOKENS.page))
	// the stage fills the output; a page's own pop-ups (a <select>, a date picker) float over it
	strings.write_string(&b, "for_window [title=\"Iris engine\"] fullscreen enable\n")
	return strings.to_string(b)
}

@(private="file") engine_state :: proc(s: Engine_State) {
	eng.state = s
	eng.t_state = mono_s()
	engine_log("state: %v", s)
}

@(private="file") engine_tick :: proc() -> bool {
	elapsed := mono_s() - eng.t_state
	switch eng.state {
	case .Compositor:
		if !proc_alive(eng.sway_pid) {
			engine_fail("sway (the private compositor) ended: see its log")
			return false
		}
		if elapsed > 20 {
			engine_fail("the private compositor did not come up in 20 seconds")
			return false
		}
		if len(eng.socket) == 0 {
			for i in 0 ..< 8 {
				if p := fmt.tprintf("%s/wayland-%d", eng.dir, i); os.exists(p) {
					eng.socket = strings.clone(p)
					break
				}
			}
		}
		if len(eng.socket) == 0 || !os.exists(eng.ipc) do return true
		if !nested_connect(eng.socket) {
			if nest.display != nil do engine_fail("the private compositor lacks what Iris needs")
			return true
		}
		engine_spawn()
	case .Engine:
		if !proc_alive(eng.engine_pid) {
			engine_fail("iris-engine ended as it started: see its log")
			return false
		}
		if elapsed > 60 {
			engine_fail("iris-engine did not answer in 60 seconds")
			return false
		}
	case .Ready, .Failed, .Stopped, .Off:
		eng.tick = 0
		return false
	}
	return true
}

@(private="file") engine_fail :: proc(reason: string) {
	engine_log("FAILED: %s", reason)
	// what sway printed (it is that file), for a compositor that went with it
	if text, ok := read_file(fmt.tprintf("%s/sway.log", eng.dir), context.temp_allocator); ok && len(text) > 0 {
		engine_log("sway output:\n%s", text[max(0, len(text) - 4000):])
	}
	// what the engine itself printed before it went (its stderr is that file)
	if text, ok := read_file(fmt.tprintf("%s/engine.log", eng.dir), context.temp_allocator); ok && len(text) > 0 {
		engine_log("engine output:\n%s", text[max(0, len(text) - 4000):])
	}
	engine_state(.Failed)
	eng.tick = 0
	text := strings.concatenate({"The page engine failed: ", reason}, context.temp_allocator)
	fmt.eprintln(text)
	ui_toast(text)
}

engine_nested_gone :: proc(why: string) {
	if eng.state == .Stopped do return
	engine_fail(why)
}

@(private="file") engine_spawn :: proc() {
	fds: [2]linux.Fd
	if linux.socketpair(.UNIX, .STREAM, .HOPOPT, &fds) != nil {
		engine_fail("no socket for the engine")
		return
	}
	linux.fcntl_setfd(fds[0], .SETFD, linux.Fd(1)) // Iris's end stays Iris's
	add := make([dynamic]string, context.temp_allocator)
	append(&add, fmt.tprintf("WAYLAND_DISPLAY=%s", eng.socket), "QT_QPA_PLATFORM=wayland", "IRIS_ENGINE_FD=3",
	       fmt.tprintf("IRIS_DATA_DIR=%s", data_dir()), "QT_WAYLAND_DISABLE_WINDOWDECORATION=1")
	if engine_software() do append(&add, "LIBGL_ALWAYS_SOFTWARE=1", "QTWEBENGINE_CHROMIUM_FLAGS=--disable-gpu")
	if env("IRIS_NOSANDBOX") == "1" do append(&add, "QTWEBENGINE_DISABLE_SANDBOX=1")
	pid, ok := spawn_process({eng.engine_bin}, child_env(add[:]), fmt.tprintf("%s/engine.log", eng.dir),
	                         {guard_fd = -1, pass_fd = i32(fds[1]), group = eng.sway_pid, die_with_parent = true})
	linux.close(fds[1])
	if !ok {
		linux.close(fds[0])
		engine_fail("iris-engine could not be started")
		return
	}
	eng.engine_pid = pid
	eng.fd = fds[0]
	guard_tell('p', fmt.tprintf("%d", pid))
	eng.fd_src = g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(eng.fd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, d: rawptr) -> gboolean {
		context = main_context
		return engine_read(cond) ? 1 : 0
	}, nil, nil)
	engine_state(.Engine)
}

engine_stop :: proc() {
	if eng.state == .Off || eng.state == .Stopped do return
	engine_log("engine: stopping")
	if eng.out_timer != 0 do g_source_remove(eng.out_timer)
	if eng.tick != 0 do g_source_remove(eng.tick)
	if eng.state == .Ready {
		engine_send(`{"op":"quit"}`)
		for _ in 0 ..< 150 {
			if !proc_alive(eng.engine_pid) do break
			linux.nanosleep(&linux.Time_Spec{time_sec = 0, time_nsec = 20_000_000}, nil)
		}
	}
	if eng.fd_src != 0 do g_source_remove(eng.fd_src)
	if eng.fd > 0 do linux.close(eng.fd)
	nested_close()
	if proc_alive(eng.engine_pid) do kill_wait(eng.engine_pid, true)
	if eng.sway_pid > 0 {
		kill_group(eng.sway_pid)
		kill_wait(eng.sway_pid, true)
	}
	guard_release()
	engine_state(.Stopped)
	if len(eng.dir) > 0 do os.remove_all(eng.dir)
}

// ---------------------------------------------------------------- the socket

engine_send :: proc(line: string) {
	if eng.state != .Ready || eng.fd <= 0 {
		append(&eng.queue, strings.clone(line))
		return
	}
	engine_write(line)
}

@(private="file") engine_write :: proc(line: string) {
	engine_log(">> %s", line[:min(len(line), 220)])
	msg := strings.concatenate({line, "\n"}, context.temp_allocator)
	b := transmute([]u8)msg
	for len(b) > 0 {
		n, err := linux.write(eng.fd, b)
		if err == .EINTR || err == .EAGAIN do continue
		if err != nil || n <= 0 do return
		b = b[n:]
	}
}

@(private="file") engine_read :: proc(cond: u32) -> bool {
	buf: [65536]u8
	n, err := linux.read(eng.fd, buf[:])
	if err != nil || n <= 0 {
		if eng.state != .Stopped do engine_fail("iris-engine closed its socket")
		eng.fd_src = 0
		return false
	}
	append(&eng.inbuf, ..buf[:n])
	for {
		nl := -1
		for c, i in eng.inbuf do if c == '\n' { nl = i; break }
		if nl < 0 do break
		line := string(eng.inbuf[:nl])
		if len(line) > 0 do engine_event(line)
		remove_range(&eng.inbuf, 0, nl + 1)
	}
	return true
}

// ---------------------------------------------------------------- what the engine says

@(private="file") js :: proc(o: json.Object, k: string) -> string {
	if v, ok := o[k].(json.String); ok do return string(v)
	return ""
}
@(private="file") jn :: proc(o: json.Object, k: string) -> f64 {
	#partial switch v in o[k] {
	case json.Integer: return f64(v)
	case json.Float: return v
	}
	return 0
}
@(private="file") jb :: proc(o: json.Object, k: string) -> bool {
	if v, ok := o[k].(json.Boolean); ok do return bool(v)
	return false
}

@(private="file") set_str :: proc(dst: ^string, s: string) {
	if dst^ == s do return
	delete(dst^)
	dst^ = strings.clone(s)
}

@(private="file") engine_event :: proc(line: string) {
	if !strings.contains(line, `"ev":"icon"`) do engine_log("<< %s", line[:min(len(line), 220)])
	v, err := json.parse_string(line, allocator = context.temp_allocator)
	if err != nil do return
	o, ok := v.(json.Object)
	if !ok do return
	id := int(jn(o, "id"))
	switch js(o, "ev") {
	case "ready":
		engine_state(.Ready)
		engine_log("engine ready: Falkon %s, Qt %s", js(o, "falkon"), js(o, "qt"))
		engine_write(fmt.tprintf(`{{"op":"hello","dark":false,"bg":%s,"data":%s}}`, json_str(color_hex(TOKENS.page)), json_str(data_dir())))
		engine_containers()
		engine_shields()
		for q in eng.queue {
			engine_write(q)
			delete(q)
		}
		clear(&eng.queue)
		eng.last_layout = ""
		engine_layout()
		after(4000, proc(_: rawptr) { engine_send(fmt.tprintf(`{{"op":"check_update","repo":%s}}`, json_str(REPO))) }, nil)
	case "tab":
		t := tab_by_id(id)
		if t == nil do return
		set_str(&t.url, js(o, "url"))
		set_str(&t.title, js(o, "title"))
		t.loading = jb(o, "loading")
		t.progress = f32(jn(o, "progress")) / 100
		t.can_back, t.can_fwd = jb(o, "back"), jb(o, "fwd")
		t.secure = jb(o, "secure")
		t.audio, t.muted = jb(o, "audio"), jb(o, "muted")
		t.zoom = int(jn(o, "zoom"))
		t.crashed = false
		if t == focused_tab() do ui_address_sync()
		ui_dirty()
	case "icon":
		t := tab_by_id(id)
		if t == nil do return
		w, h := i32(jn(o, "w")), i32(jn(o, "h"))
		px, derr := base64.decode(js(o, "rgba"), allocator = context.temp_allocator)
		if derr != nil || len(px) < int(w * h * 4) do return
		texture_upload_rgba(&t.icon, raw_data(px), w, h)
		t.has_icon = true
		ui_dirty()
	case "tab_opened":
		from := tab_by_id(int(jn(o, "from")))
		t := tab_new({id = id, container = js(o, "container"), url = js(o, "url"), select = !jb(o, "background"), after = from})
		_ = t
		engine_layout()
	case "committed":
		t := tab_by_id(id)
		if t == nil do return
		if !jb(o, "private") do store_visit(js(o, "url"), js(o, "title"))
	case "hover":
		if t := tab_by_id(id); t != nil {
			set_str(&t.hover_link, js(o, "url"))
			ui_dirty()
		}
	case "cursor":
		shape := plat.Cursor_Shape.Default
		switch js(o, "shape") {
		case "pointer": shape = .Pointer
		case "text": shape = .Text
		case "grab": shape = .Grab
		case "ew-resize": shape = .Ew_Resize
		case "ns-resize": shape = .Ns_Resize
		}
		eng.page.cursor = shape
		ui_page_cursor(shape)
	case "context":
		app.context_info = Context_Info{
			tab = id, x = f32(jn(o, "x")), y = f32(jn(o, "y")),
			link = strings.clone(js(o, "link")), link_text = strings.clone(js(o, "link_text")),
			image = strings.clone(js(o, "image")), media = strings.clone(js(o, "media")), media_url = strings.clone(js(o, "media_url")),
			selection = strings.clone(js(o, "selection")), editable = jb(o, "editable"), can_paste = jb(o, "can_paste"),
		}
		ui_open_context_menu()
	case "dialog":
		d := Dialog{req = int(jn(o, "req")), tab = id, kind = strings.clone(js(o, "kind")), text = strings.clone(js(o, "text")),
		            origin = strings.clone(js(o, "origin")), host = strings.clone(js(o, "host")), feature = strings.clone(js(o, "feature")),
		            update = jb(o, "update"), shown_at = now_s()}
		if d.kind == "prompt" do line_set(&d.input, js(o, "default"))
		append(&app.dialogs, d)
		// a page that asks is brought forward
		if t := tab_by_id(id); t != nil && t != app.current && d.kind != "permission" && d.kind != "password" do tab_select(t)
		ui_dirty()
	case "fullscreen":
		on := jb(o, "on")
		app.fullscreen_tab = on ? id : 0
		plat.set_fullscreen(&app.win, on)
		engine_layout()
		ui_dirty()
	case "blocked":
		if t := tab_by_id(id); t != nil {
			t.blocked = int(jn(o, "count"))
			t.blocked_falkon, t.blocked_brave = int(jn(o, "falkon")), int(jn(o, "brave"))
			ui_dirty()
		}
	case "find":
		ui_find_result(int(jn(o, "matches")), int(jn(o, "active")))
	case "download":
		did := int(jn(o, "id"))
		found := false
		for &d in app.downloads {
			if d.id == did {
				d.received, d.total = jn(o, "received"), jn(o, "total")
				set_str(&d.state, js(o, "state"))
				set_str(&d.name, js(o, "name"))
				set_str(&d.path, js(o, "path"))
				found = true
			}
		}
		if !found {
			append(&app.downloads, Download{id = did, name = strings.clone(js(o, "name")), path = strings.clone(js(o, "path")),
			                                received = jn(o, "received"), total = jn(o, "total"), state = strings.clone(js(o, "state")), started = now_s()})
			ui_downloads_pulse()
		}
		ui_dirty()
	case "close":
		if t := tab_by_id(id); t != nil do tab_close(t)
	case "crashed":
		if t := tab_by_id(id); t != nil {
			t.crashed = true
			ui_dirty()
		}
	case "clipboard":
		s := js(o, "text")
		if len(s) > 0 && s != eng.last_copy {
			set_str(&eng.last_copy, s)
			clipboard_offer(s)
		}
	case "update":
		tag := js(o, "tag")
		if len(tag) > 0 && version_newer(strings.trim_prefix(tag, "v"), BUILD_VERSION) {
			set_str(&app.update_tag, tag)
			set_str(&app.update_url, js(o, "url"))
			ui_dirty()
		}
	}
}

// ---------------------------------------------------------------- telling the engine

engine_tab_new :: proc(t: ^Tab, url: string, sel: bool) {
	t.in_engine = true
	engine_send(fmt.tprintf(`{{"op":"tab_new","id":%d,"container":%s,"url":%s,"select":%v}}`, t.id, json_str(t.container), json_str(url), sel))
}

engine_tab_close :: proc(t: ^Tab) {
	engine_send(fmt.tprintf(`{{"op":"tab_close","id":%d}}`, t.id))
}

engine_nav :: proc(t: ^Tab, what: string) {
	if t == nil || !t.in_engine do return
	engine_send(fmt.tprintf(`{{"op":"nav","id":%d,"do":%s}}`, t.id, json_str(what)))
}

engine_op :: proc(t: ^Tab, op: string, extra := "") {
	if t == nil || !t.in_engine do return
	engine_send(fmt.tprintf(`{{"op":%s,"id":%d%s}}`, json_str(op), t.id, extra))
}

engine_answer :: proc(req: int, ok: bool, text := "", user := "", pass := "", always := false, never := false) {
	engine_send(fmt.tprintf(`{{"op":"answer","req":%d,"ok":%v,"text":%s,"user":%s,"pass":%s,"always":%v,"never":%v}}`,
	                        req, ok, json_str(text), json_str(user), json_str(pass), always, never))
}

engine_containers :: proc() {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"op":"containers","list":[`)
	first := true
	for c in app.containers {
		if c.kind != .Named do continue
		if !first do strings.write_byte(&b, ',')
		first = false
		fmt.sbprintf(&b, `{{"id":%s,"name":%s,"color":%s,"kind":"named"}}`, json_str(c.id), json_str(c.name), json_str(c.hex))
	}
	strings.write_string(&b, "]}")
	engine_send(strings.to_string(b))
}

engine_shields :: proc() {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, `{{"op":"shields","level":%s,"off_sites":[`, json_str(shields_level_name(app.settings.shields)))
	for s, i in app.shields_off {
		if i > 0 do strings.write_byte(&b, ',')
		strings.write_string(&b, json_str(s))
	}
	strings.write_string(&b, "]}")
	engine_send(strings.to_string(b))
}

engine_forget_container :: proc(id: string) {
	engine_send(fmt.tprintf(`{{"op":"forget_container","container":%s}}`, json_str(id)))
}

engine_clipboard :: proc(text: string) {
	engine_send(fmt.tprintf(`{{"op":"clipboard","text":%s}}`, json_str(text)))
}

/// which tabs show where on the stage: one, or the two of split view (a
/// tab with no address shows Iris's own new-tab page, so nothing of the engine)
engine_layout :: proc() {
	p := &eng.page
	w, h := int(math.floor(p.w)), int(math.floor(p.h))
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"op":"layout","panes":[`)
	focus := 0
	if a, bb, ok := split_active(); ok {
		gap := int(SPLIT_GAP)
		lw := int(f32(w - gap) * app.split_ratio)
		n := 0
		for pair in ([2]struct{ t: ^Tab, x, w: int }{{a, 0, lw}, {bb, lw + gap, w - lw - gap}}) {
			if !pair.t.in_engine do continue
			if n > 0 do strings.write_byte(&b, ',')
			fmt.sbprintf(&b, `{{"id":%d,"x":%d,"y":0,"w":%d,"h":%d}}`, pair.t.id, pair.x, pair.w, h)
			n += 1
		}
		focus = focused_tab().id
	} else if t := app.current; t != nil && t.in_engine {
		fmt.sbprintf(&b, `{{"id":%d,"x":0,"y":0,"w":%d,"h":%d}}`, t.id, w, h)
		focus = t.id
	}
	fmt.sbprintf(&b, `],"focus":%d,"gap_color":%s}}`, focus, json_str(color_hex(TOKENS.window)))
	s := strings.to_string(b)
	if s == eng.last_layout do return
	delete(eng.last_layout)
	eng.last_layout = strings.clone(s)
	engine_send(s)
	nest_want_full()
}

SPLIT_GAP :: f64(10)

// ---------------------------------------------------------------- the stage on screen

engine_shown_page :: proc() -> ^Page {
	if eng.state != .Ready do return nil
	return &eng.page
}

/// the page area moved or changed size: the nested output follows (a moment
/// after the last change: a drag-resize is one change)
engine_place :: proc(x, y, w, h: f64, scale: f64) {
	p := &eng.page
	p.x, p.y = x, y
	nw, nh := math.floor(w), math.floor(h)
	changed := nw != p.w || nh != p.h || scale != p.scale
	if nw > 0 && nh > 0 do p.w, p.h = nw, nh
	p.scale = scale
	if !changed do return
	eng.out_w = i32(math.round(p.w * p.scale))
	eng.out_h = i32(math.round(p.h * p.scale))
	eng.out_scale = p.scale
	if eng.out_timer != 0 do g_source_remove(eng.out_timer)
	delay := u32(eng.out_applied[0] == 0 ? 0 : 60)
	eng.out_timer = g_timeout_add_full(G_PRIORITY_DEFAULT, delay, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		eng.out_timer = 0
		engine_output_apply()
		return 0
	}, nil, nil)
}

@(private="file") engine_output_apply :: proc() {
	if eng.state != .Ready && eng.state != .Engine do return
	want := [3]f64{f64(eng.out_w), f64(eng.out_h), eng.out_scale}
	if want == eng.out_applied || eng.out_w < 16 || eng.out_h < 16 do return
	cmd := fmt.tprintf("output * resolution %dx%d scale %v", eng.out_w, eng.out_h, eng.out_scale)
	eng.out_asked = want
	sway_command(eng.ipc, cmd, proc(ok: bool) {
		if !ok do return
		eng.out_applied = eng.out_asked
		eng.last_layout = ""
		engine_layout()
		nest_want_full()
	})
}

/// Iris drew a frame: the capture may ask for the next
engine_presented :: proc() {
	if engine_shown_page() != nil do nest_presented()
}

engine_pointer :: proc(e: plat.Pointer_Event) {
	p := engine_shown_page()
	if p == nil do return
	x, y := (e.x - p.x) * p.scale, (e.y - p.y) * p.scale
	switch e.kind {
	case .Enter, .Motion:
		p.pointer = {x, y}
		nest_pointer_to(x, y)
	case .Leave:
	case .Button:
		if e.button == 8 || e.button == 9 {
			if e.pressed do engine_nav(focused_tab(), e.button == 8 ? "back" : "forward")
			return
		}
		p.pointer = {x, y}
		nest_pointer_to(x, y)
		nest_pointer_button(e.button, e.pressed)
	case .Scroll:
		nest_pointer_scroll(e.dx, e.dy, e.precise, false)
	case .Scroll_Stop:
		nest_pointer_scroll(0, 0, true, true)
	}
}

engine_key :: proc(e: plat.Key_Event) {
	if engine_shown_page() == nil do return
	// the nested compositor repeats a held key itself
	if e.repeat do return
	nest_key(e.code, e.pressed)
}

engine_keymap :: proc(format: u32, fd: i32, size: u32) { nested_set_keymap(format, fd, size) }
engine_modifiers :: proc(depressed, latched, locked, group: u32) { nested_set_modifiers(depressed, latched, locked, group) }

/// a favicon, premultiplied RGBA bytes, into a texture
texture_upload_rgba :: proc(t: ^Texture, data: rawptr, w, h: i32) {
	texture_upload(t, data, w, h, w * 4)
	t.premultiplied = true
	t.bgra = false
}

/// a is a later version than b (1.10.0 after 1.9.3)
version_newer :: proc(a, b: string) -> bool {
	pa := strings.split(a, ".", context.temp_allocator)
	pb := strings.split(b, ".", context.temp_allocator)
	for i in 0 ..< max(len(pa), len(pb)) {
		x, y := 0, 0
		if i < len(pa) do x, _ = strconv.parse_int(pa[i])
		if i < len(pb) do y, _ = strconv.parse_int(pb[i])
		if x != y do return x > y
	}
	return false
}

@(test) test_version_newer :: proc(t: ^testing.T) {
	testing.expect(t, version_newer("5.0.1", "5.0.0"))
	testing.expect(t, version_newer("5.10.0", "5.9.3"))
	testing.expect(t, !version_newer("4.0.5", "5.0.0"))
	testing.expect(t, !version_newer("5.0.0", "5.0.0"))
}
