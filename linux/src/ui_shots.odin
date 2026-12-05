// iris --ui-shots DIR: the new chrome drawn without a window (Mesa's surfaceless
// EGL, software GL in CI) into pictures, and what the glass costs, measured:
//
//   sidebar-wide, sidebar-narrow          the tab list at two widths
//   go-yt, go-intent                      the Go box for "yt" and for a sentence
//   glass-frost, glass-dusk, glass-ink    glass over a busy page, three themes
//   glass-off, glass-full                 the other two glass modes
//   settings, settings-search             the settings, and the filter at work
//
// It also checks what the design promises: the blur is made once for a pane over
// a page and not again until the page has a new frame (no work when idle), glass
// off makes none, and the tab strip is not drawn. The times are of this machine's
// GL: in CI that is Mesa's software renderer (llvmpipe), so they are an upper
// bound for any real GPU, and they say so.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "vendor:egl"
import gl "vendor:OpenGL"

@(private="file") now_ms :: proc() -> f64 { return f64(time.tick_now()._nsec) / 1e6 }

/// a page that is as hard on a blur as pages get: stripes, blocks of every
/// colour, black and white text at several sizes, and a ruled grid
@(private="file") draw_busy_page :: proc(card: [4]f32) {
	clip_push(card)
	defer clip_pop()
	draw_fill(card.x, card.y, card.z, card.w, 0, {1, 1, 1, 1})
	seed := u32(7)
	rnd_f :: proc(s: ^u32) -> f32 {
		s^ = s^ * 1664525 + 1013904223
		return f32(s^ >> 8) / f32(1 << 24)
	}
	// blocks of colour
	for i in 0 ..< 70 {
		x := card.x + rnd_f(&seed) * card.z
		y := card.y + rnd_f(&seed) * card.w
		w := 40 + rnd_f(&seed) * 220
		h := 30 + rnd_f(&seed) * 160
		draw_fill(x, y, w, h, 0, {rnd_f(&seed), rnd_f(&seed), rnd_f(&seed), 1})
	}
	// black and white stripes (the worst case for dark and for light ink)
	for i in 0 ..< 40 {
		y := card.y + f32(i) * 24
		draw_fill(card.x, y, card.z, 12, 0, i % 2 == 0 ? [4]f32{0, 0, 0, 0.85} : [4]f32{1, 1, 1, 0.85})
	}
	// text
	for i in 0 ..< 28 {
		y := card.y + 30 + f32(i) * 31
		c := i % 3 == 0 ? [4]f32{1, 1, 1, 1} : [4]f32{0.05, 0.05, 0.08, 1}
		draw_text("The quick brown fox jumps over the lazy dog 0123456789", card.x + 24 + f32(i % 5) * 70, y, 14 + f32(i % 4) * 3, c)
	}
	// a ruled grid
	for i in 0 ..< 30 {
		draw_fill(card.x + f32(i) * 48, card.y, 2, card.w, 0, {0.9, 0.2, 0.1, 0.8})
	}
}

ui_shots :: proc(dir: string) -> int {
	EGL_PLATFORM_SURFACELESS_MESA :: 0x31DD
	d := egl.GetPlatformDisplay(egl.Platform(EGL_PLATFORM_SURFACELESS_MESA), nil, nil)
	major, minor: i32
	if d == nil || !egl.Initialize(d, &major, &minor) {
		fmt.eprintln("ui shots: no surfaceless EGL display (Mesa)")
		return 1
	}
	egl.BindAPI(egl.OPENGL_ES_API)
	attrs := [?]i32{egl.SURFACE_TYPE, egl.PBUFFER_BIT, egl.RENDERABLE_TYPE, egl.OPENGL_ES3_BIT, egl.NONE}
	config: egl.Config
	n: i32
	if !egl.ChooseConfig(d, &attrs[0], &config, 1, &n) || n < 1 {
		fmt.eprintln("ui shots: no OpenGL ES 3 config")
		return 1
	}
	cattrs := [?]i32{egl.CONTEXT_MAJOR_VERSION, 3, egl.NONE}
	ctx := egl.CreateContext(d, config, egl.NO_CONTEXT, &cattrs[0])
	if ctx == nil || !egl.MakeCurrent(d, egl.NO_SURFACE, egl.NO_SURFACE, ctx) {
		fmt.eprintln("ui shots: no OpenGL ES 3 context")
		return 1
	}
	gl.load_gles_up_to(3, 0, egl.gl_set_proc_address)
	renderer_init(d)

	SCALE :: 1.25
	W, H :: i32(1600), i32(1000)
	lw, lh := f32(W) / SCALE, f32(H) / SCALE
	tex, fbo: u32
	gl.GenTextures(1, &tex)
	gl.BindTexture(gl.TEXTURE_2D, tex)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, W, H, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.GenFramebuffers(1, &fbo)
	gl.BindFramebuffer(gl.FRAMEBUFFER, fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0)
	rnd.target_fbo = fbo
	rnd.pointer = {lw * 0.42, 70}
	text_init()
	make_dirs(dir)

	os.set_env("XDG_DATA_HOME", "/tmp/iris-ui-shots")
	os.set_env("XDG_CACHE_HOME", "/tmp/iris-ui-shots")
	containers_ensure()
	b.win.width, b.win.height, b.win.scale = i32(lw), i32(lh), SCALE
	b.win.server_frame = true // as KDE gives one; the GNOME case is drawn by render-check
	mk :: proc(title, url: string) -> ^Tab {
		t := tab_new("")
		t.title = title
		t.url = url
		append(&b.tabs, t)
		return t
	}
	mk("YouTube", "https://www.youtube.com/")
	gh := mk("Tulip-Labs/Iris-Browser: a browser you talk to", "https://github.com/Tulip-Labs/Iris-Browser")
	mk("Rust (programming language) - Wikipedia", "https://en.wikipedia.org/wiki/Rust_(programming_language)")
	mk("Google Maps", "https://www.google.com/maps")
	mk("example.com", "http://example.com/")
	b.current = gh
	chrome_start()
	shell.chat = false
	ui_test_dt = 1.0 / 30

	problems := 0
	expect :: proc(ok: bool, what: string, problems: ^int) {
		if !ok {
			fmt.eprintln("ui shots:", what)
			problems^ += 1
		}
	}
	// frames with a page behind: serial_up says the page has a new frame in each
	frames :: proc(n: int, W, H: i32, lw, lh: f32, serial_up: bool) {
		for _ in 0 ..< n {
			if serial_up do glass_page_frame()
			frame_begin(W, H, SCALE)
			draw_dawn()
			if !shell_chat_front() do draw_busy_page(b.card)
			frame_scene_done()
			chrome_draw(lw, lh)
			free_all(context.temp_allocator)
		}
	}
	path :: proc(dir, name: string) -> string {
		return strings.concatenate({dir, "/", name, ".ppm"}, context.temp_allocator)
	}
	b.card = chrome_card(lw, lh)

	// ---- the tab list, wide and narrow
	glass_set_mode(.Low)
	frames(14, W, H, lw, lh, true)
	expect(button_rect_for_check(.Side_Tab).z > 0, "the sidebar lists no tabs", &problems)
	expect(button_rect_for_check(.Address).z == 0, "an address bar is drawn", &problems)
	if !save_frame(fbo, W, H, path(dir, "sidebar-wide")) do return 1
	lw2 := f32(700)
	b.win.width = i32(lw2)
	b.card = chrome_card(lw2, lh)
	frames(14, W, H, lw2, lh, true)
	expect(button_rect_for_check(.Side_Tab).z > 0, "the narrow window has no tab strip", &problems)
	if !save_frame(fbo, W, H, path(dir, "sidebar-narrow")) do return 1
	b.win.width = i32(lw)
	b.card = chrome_card(lw, lh)

	// ---- the Go box: "yt", and a sentence
	go_open()
	line_set(&go.line, "yt")
	go_refresh()
	frames(14, W, H, lw, lh, true)
	expect(len(go.items) > 0 && go.items[0].name == "YouTube", fmt.tprintf("\"yt\" did not give YouTube first: %d items", len(go.items)), &problems)
	expect(button_rect_for_check(.Go_Item).z > 0, "the Go box shows no result to click", &problems)
	if !save_frame(fbo, W, H, path(dir, "go-yt")) do return 1

	// what the glass costs: the blur is made once for the pane over this page,
	// and not again while the page shows the same frame. (Low keeps to ten a
	// second: the last page frame of the run above is caught up first.)
	time.sleep(150 * time.Millisecond)
	frames(3, W, H, lw, lh, false)
	c0 := glass.blur_count
	r0 := glass.reads
	expect(c0 >= 1, "no blur was made behind the Go box", &problems)
	frames(30, W, H, lw, lh, false)
	expect(glass.blur_count == c0, fmt.tprintf("the blur was made %d more times with no new page frame", glass.blur_count - c0), &problems)
	expect(glass.reads == r0, "the backdrop was read again with nothing changed", &problems)
	expect(!glass_stale() && !ui.animating, "the chrome still asks for frames when nothing changes", &problems)
	// a new frame of the page: one more (low: at most ten a second, so wait the gap)
	time.sleep(120 * time.Millisecond)
	frames(1, W, H, lw, lh, true)
	expect(glass.blur_count == c0 + 1, fmt.tprintf("a new page frame made %d blurs, not one", glass.blur_count - c0), &problems)
	fmt.printfln("ui shots: idle check: %d blur(s) up to the first settled frame, none in 30 frames without a page frame, exactly 1 for the next page frame", c0)

	line_set(&go.line, "open the site where I watch lectures")
	go_refresh()
	frames(14, W, H, lw, lh, true)
	names := make([dynamic]string, context.temp_allocator)
	for it in go.items do append(&names, it.name)
	joined := strings.join(names[:], ", ", context.temp_allocator)
	expect(strings.contains(joined, "YouTube"), fmt.tprintf("the sentence did not name YouTube: %s", joined), &problems)
	if !save_frame(fbo, W, H, path(dir, "go-intent")) do return 1

	// ---- glass over the busy page, in three themes
	line_set(&go.line, "gh")
	go_refresh()
	for pal in ([?]Palette_Name{.Frost, .Dusk, .Ink}) {
		settings().palette = PALETTE_NAMES[pal]
		theme.dark = pal != .Frost
		palette_apply()
		frames(14, W, H, lw, lh, true)
		expect(len(go.items) > 0 && go.items[0].name == "GitHub", fmt.tprintf("\"gh\" did not give GitHub first (%s)", PALETTE_NAMES[pal]), &problems)
		if !save_frame(fbo, W, H, path(dir, strings.concatenate({"glass-", PALETTE_NAMES[pal]}, context.temp_allocator))) do return 1
	}
	// the other two modes, in the last theme
	glass_set_mode(.Full)
	frames(14, W, H, lw, lh, true)
	if !save_frame(fbo, W, H, path(dir, "glass-full")) do return 1
	cb := glass.blur_count
	glass_set_mode(.Off)
	frames(14, W, H, lw, lh, true)
	expect(glass.blur_count == cb, "glass off still made a blur", &problems)
	if !save_frame(fbo, W, H, path(dir, "glass-off")) do return 1

	// ---- what a frame and a blur cost, per mode (software GL in CI: an upper bound)
	fmt.println("ui shots: cost per mode, this machine's GL (CI: Mesa software rendering, so an UPPER BOUND, not a GPU's time)")
	for m in ([?]Glass_Mode{.Off, .Low, .Full}) {
		glass_set_mode(m)
		frames(4, W, H, lw, lh, true)
		RUNS :: 20
		gl.Finish()
		t0 := now_ms()
		for _ in 0 ..< RUNS {
			glass_page_frame()
			glass.blur_at = 0 // (low's ten a second cap does not apply to a timing run)
			frame_begin(W, H, SCALE)
			draw_dawn()
			draw_busy_page(b.card)
			frame_scene_done()
			chrome_draw(lw, lh)
			free_all(context.temp_allocator)
		}
		gl.Finish()
		per := (now_ms() - t0) / RUNS
		fmt.printfln("ui shots: glass %-4v whole frame (page + chrome with the Go box open, a new page frame each): %.2f ms; last blur's GL calls: %.0f us", GLASS_MODE_NAMES[m], per, glass.blur_us)
		if m != .Off {
			gl.Finish()
			t1 := now_ms()
			for _ in 0 ..< RUNS do blur_scene(m, GLASS_LOOK[palette_cur].blur)
			gl.Finish()
			fmt.printfln("ui shots: glass %-4v the blur alone, %dx%d scene: %.2f ms", GLASS_MODE_NAMES[m], rnd.sw, rnd.sh, (now_ms() - t1) / RUNS)
		}
	}
	glass_set_mode(.Low)
	go_close()

	// ---- the settings
	settings().palette = ""
	theme.dark = false
	palette_apply()
	settings_open()
	sx.group = .Appearance
	frames(14, W, H, lw, lh, true)
	expect(button_rect_for_check(.Set_Row).z > 0, "the settings show no rows", &problems)
	expect(button_rect_for_check(.Set_Group).z > 0, "the settings show no groups", &problems)
	if !save_frame(fbo, W, H, path(dir, "settings")) do return 1
	line_set(&sx.search, "cookie")
	sx.sel = 0
	rows := settings_rows()
	expect(len(rows) >= 1 && strings.contains(strings.to_lower(rows[0].label), "cookie"), "the filter \"cookie\" did not find the cookie option", &problems)
	frames(8, W, H, lw, lh, true)
	if !save_frame(fbo, W, H, path(dir, "settings-search")) do return 1
	line_set(&sx.search, "")
	for g in Group do expect(settings_group_count(g) > 0, fmt.tprintf("the group %v has no rows", g), &problems)
	settings_close()

	// ---- the options file in the folder, and the engine search
	ui_opt.search = "duckduckgo"
	expect(strings.has_prefix(search_url("a b"), "https://duckduckgo.com/?q=a%20b"), "the chosen search engine is not used", &problems)
	ui_opt.search = ""
	expect(strings.has_prefix(search_url("a b"), GOOGLE), "Google is not the default search", &problems)
	_ = gh

	if problems > 0 {
		fmt.eprintfln("ui shots: %d problem(s)", problems)
		return 1
	}
	fmt.println("ui shots: ok")
	return 0
}

/// how many rows a group has (for the check that none is empty)
@(private="file") settings_group_count :: proc(g: Group) -> int {
	n := 0
	for o in Opt do if OPTS[o].group == g do n += 1
	if g == .Shortcuts do n += len(SHORTCUTS)
	return n
}
