// iris --ui-shots DIR: the chrome drawn without a window (Mesa's surfaceless
// EGL, software GL in CI) into pictures, and what it costs, measured.
//
//   <theme>-start, -page, -go, -settings   the eight themes at 1280 x 800
//   <theme>-about                          the About group with the goddess
//   dawn-<scene>-800x600, -480x640         three window sizes (wide list,
//                                          strip, and no list at all)
//   dawn-go-busy-*                         glass over a hard page, three modes
//
// It also checks what the design promises: the sheet of grid paper is made
// once for a size and a theme and not again; the blur is made once for a pane
// over a page and not again until the page has a new frame (no work when
// idle); glass off makes none; and the whole frame costs no more than the first
// glass did (same run, same scene, the old backdrop and no caustic against
// the new). The times are of this machine's GL: in CI that is Mesa's software
// renderer (llvmpipe), so they are an upper bound for any real GPU, and they
// say so.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "vendor:egl"
import gl "vendor:OpenGL"

@(private="file") now_ms :: proc() -> f64 { return f64(time.tick_now()._nsec) / 1e6 }

@(private="file") Target :: struct {
	fbo, tex: u32,
	w, h:     i32,
	scale:    f32,
}

@(private="file") target_make :: proc(w, h: i32, scale: f32) -> (t: Target) {
	t = {w = w, h = h, scale = scale}
	gl.GenTextures(1, &t.tex)
	gl.BindTexture(gl.TEXTURE_2D, t.tex)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.GenFramebuffers(1, &t.fbo)
	gl.BindFramebuffer(gl.FRAMEBUFFER, t.fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t.tex, 0)
	return
}

/// a calm page: white, a heading, lines of text, a picture
@(private="file") draw_calm_page :: proc(card: [4]f32) {
	clip_push(card)
	defer clip_pop()
	draw_fill(card.x, card.y, card.z, card.w, 0, {1, 1, 1, 1})
	draw_fill(card.x + 40, card.y + 30, min(420, card.z * 0.5), 28, 0, {0.10, 0.11, 0.13, 0.9})
	for i in 0 ..< 14 {
		y := card.y + 80 + f32(i) * 22
		w := card.z * 0.55 - f32((i * 37) % 160)
		draw_fill(card.x + 40, y, w, 9, 0, {0.10, 0.11, 0.13, 0.30})
	}
	colors := [4][4]f32{{0.20, 0.62, 0.42, 1}, {0.22, 0.74, 0.97, 1}, {0.98, 0.55, 0.36, 1}, {0.99, 0.80, 0.30, 1}}
	for c, i in colors do draw_fill(card.x + card.z * 0.62 + f32(i % 2) * 120, card.y + 40 + f32(i / 2) * 110, 100, 90, 0, c)
}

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
	for i in 0 ..< 70 {
		x := card.x + rnd_f(&seed) * card.z
		y := card.y + rnd_f(&seed) * card.w
		w := 40 + rnd_f(&seed) * 220
		h := 30 + rnd_f(&seed) * 160
		draw_fill(x, y, w, h, 0, {rnd_f(&seed), rnd_f(&seed), rnd_f(&seed), 1})
	}
	for i in 0 ..< 40 {
		y := card.y + f32(i) * 24
		draw_fill(card.x, y, card.z, 12, 0, i % 2 == 0 ? [4]f32{0, 0, 0, 0.85} : [4]f32{1, 1, 1, 0.85})
	}
	for i in 0 ..< 28 {
		y := card.y + 30 + f32(i) * 31
		c := i % 3 == 0 ? [4]f32{1, 1, 1, 1} : [4]f32{0.05, 0.05, 0.08, 1}
		draw_text("The quick brown fox jumps over the lazy dog 0123456789", card.x + 24 + f32(i % 5) * 70, y, 14 + f32(i % 4) * 3, c)
	}
	for i in 0 ..< 30 {
		draw_fill(card.x + f32(i) * 48, card.y, 2, card.w, 0, {0.9, 0.2, 0.1, 0.8})
	}
}

@(private="file") problems: int

@(private="file") expect :: proc(ok: bool, what: string) {
	if !ok {
		fmt.eprintln("ui shots:", what)
		problems += 1
	}
}

@(private="file") frames :: proc(n: int, t: Target, busy := false, serial_up := true) {
	lw, lh := f32(t.w) / t.scale, f32(t.h) / t.scale
	for _ in 0 ..< n {
		if serial_up do glass_page_frame()
		frame_begin(t.w, t.h, f64(t.scale))
		draw_dawn()
		if !shell_chat_front() {
			if busy { draw_busy_page(b.card) } else { draw_calm_page(b.card) }
		}
		frame_scene_done()
		chrome_draw(lw, lh)
		free_all(context.temp_allocator)
	}
}

@(private="file") use :: proc(t: Target) {
	rnd.target_fbo = t.fbo
	lw, lh := f32(t.w) / t.scale, f32(t.h) / t.scale
	b.win.width, b.win.height, b.win.scale = i32(lw), i32(lh), f64(t.scale)
	b.card = chrome_card(lw, lh)
}

@(private="file") shot :: proc(t: Target, dir, name: string) -> bool {
	return save_frame(t.fbo, t.w, t.h, strings.concatenate({dir, "/", name, ".ppm"}, context.temp_allocator), 60)
}

@(private="file") set_theme :: proc(n: Palette_Name) {
	settings().palette = THEMES[n].name
	palette_apply()
}

@(private="file") Scene :: enum { Start, Page, Go, Settings, About }

@(private="file") SCENE_NAMES := [Scene]string{.Start = "start", .Page = "page", .Go = "go", .Settings = "settings", .About = "about"}

@(private="file") gh_tab: ^Tab
@(private="file") start_tab: ^Tab

/// one scene: what is on the screen for it, shot, and put away
@(private="file") scene :: proc(t: Target, s: Scene, name0, dir: string) -> bool {
	// (invariant: nothing that lives across frames is on the temp allocator: every
	// frame frees it, which is how a name once became garbage. The name is copied.)
	name := strings.clone(name0)
	defer delete(name)
	use(t)
	switch s {
	case .Start:
		b.current = start_tab
		chrome_start_shown()
		before := iris_art_drawn
		frames(6, t)
		// (the artwork needs 0.26 of its full scale, about 33 rows by 85 columns of grid: a smaller window keeps the page for the words, by design)
		if t.w >= 1000 && t.h >= 700 do expect(iris_art_drawn > before, fmt.tprintf("%s: the start page drew no goddess (chat has %d messages)", name, len(chat_cur().msgs)))
		if iris_art_drawn > before {
			// invariant: she is whole, under the header and above the bottom pane, inside the window
			bx := iris_art_box
			lw, lh := f32(t.w) / t.scale, f32(t.h) / t.scale
			floor := f32(int(lh / CH) - 6) * CH
			fmt.printfln("ui shots: %s: the goddess is at x %.0f y %.0f, %.0f by %.0f (room from y %.0f to %.0f)", name, bx.x, bx.y, bx.z, bx.w, 3 * CH, floor)
			expect(bx.x >= 0 && bx.x + bx.z <= lw + 0.5 && bx.y >= 3 * CH - 0.5 && bx.y + bx.w <= floor + 0.5, fmt.tprintf("%s: the goddess leaves her room", name))
		}
		check_poster(t, name)
	case .Page:
		frames(6, t)
	case .Go:
		go_open()
		line_set(&go.line, "yt")
		go_refresh()
		frames(14, t, busy = true)
	case .Settings:
		settings_open()
		sx.group = .Appearance
		frames(14, t, busy = true)
	case .About:
		settings_open()
		sx.group = .About
		before := iris_art_drawn
		frames(14, t, busy = true)
		expect(iris_art_drawn > before, fmt.tprintf("%s: About drew no goddess", name))
	}
	ok := shot(t, dir, name)
	go_close()
	settings_close()
	if s == .Start do chrome_leave_start()
	b.current = gh_tab
	frames(2, t)
	return ok
}

/// the median and the spread (min, max) of some timings
@(private="file") stats :: proc(xs: []f64) -> (med, lo, hi: f64) {
	v := make([]f64, len(xs), context.temp_allocator)
	copy(v, xs)
	for i in 1 ..< len(v) {
		for j := i; j > 0 && v[j - 1] > v[j]; j -= 1 do v[j - 1], v[j] = v[j], v[j - 1]
	}
	return v[len(v) / 2], v[0], v[len(v) - 1]
}

@(private="file") SAMPLES :: 5

@(private="file") frame_cost :: proc(t: Target, old: bit_set[Look_Part], runs: int) -> f64 {
	glass.old = old
	defer glass.old = {}
	lw, lh := f32(t.w) / t.scale, f32(t.h) / t.scale
	gl.Finish()
	t0 := now_ms()
	for _ in 0 ..< runs {
		glass_page_frame()
		glass.blur_at = 0 // (low's ten a second cap does not apply to a timing run)
		frame_begin(t.w, t.h, f64(t.scale))
		draw_dawn()
		draw_busy_page(b.card)
		frame_scene_done()
		chrome_draw(lw, lh)
		free_all(context.temp_allocator)
	}
	gl.Finish()
	return (now_ms() - t0) / f64(runs)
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
	text_init()
	make_dirs(dir)

	os.set_env("XDG_DATA_HOME", "/tmp/iris-ui-shots")
	os.set_env("XDG_CACHE_HOME", "/tmp/iris-ui-shots")
	containers_ensure()
	b.win.server_frame = true // as KDE gives one; the GNOME case is drawn by render-check
	mk :: proc(title, url: string) -> ^Tab {
		t := tab_new("")
		t.title = title
		t.url = url
		append(&b.tabs, t)
		return t
	}
	mk("YouTube", "https://www.youtube.com/")
	gh_tab = mk("Tulip-Labs/Iris-Browser: a browser you talk to", "https://github.com/Tulip-Labs/Iris-Browser")
	mk("Rust (programming language) - Wikipedia", "https://en.wikipedia.org/wiki/Rust_(programming_language)")
	mk("Google Maps", "https://www.google.com/maps")
	mk("example.com", "http://example.com/")
	start_tab = tab_new("")
	append(&b.tabs, start_tab)
	// a new profile: the chat is empty, so the start page shows the goddess
	lib_reset_for_check()
	chats = {}
	chats_loaded = false
	b.current = gh_tab
	rnd.pointer = {-1, -1}
	chrome_start()
	shell.chat = false
	ui_test_dt = 1.0 / 30

	big := target_make(1280, 800, 1)
	mid := target_make(800, 600, 1)
	small := target_make(480, 640, 1)
	glass_set_mode(.Low)
	use(big)
	frames(2, big)

	// ---- the eight themes
	for pal in Palette_Name {
		set_theme(pal)
		nm := THEMES[pal].name
		for sc in ([?]Scene{.Start, .Page, .Go, .Settings, .About}) {
			if !scene(big, sc, strings.concatenate({nm, "-", SCENE_NAMES[sc]}, context.temp_allocator), dir) do return 1
			if sc == .Page {
				expect(button_rect_for_check(.Side_Tab).z > 0, fmt.tprintf("%s: the tab list shows no tabs", nm))
				expect(button_rect_for_check(.Address).z == 0, fmt.tprintf("%s: an address bar is drawn", nm))
			}
		}
	}
	// ---- three window sizes (the default theme)
	set_theme(.Dawn)
	for sz, i in ([2]Target{mid, small}) {
		nm := i == 0 ? "800x600" : "480x640"
		for sc in ([?]Scene{.Start, .Page, .Go, .Settings}) {
			if !scene(sz, sc, strings.concatenate({"dawn-", SCENE_NAMES[sc], "-", nm}, context.temp_allocator), dir) do return 1
		}
	}
	// the list is expanded when wide, a strip in between, and gone when the window is too narrow
	expect(side_mode(int(f32(big.w) / CW)) == .Wide, "a 1280 px window has no expanded tab list")
	expect(side_mode(int(f32(mid.w) / CW)) == .Strip, "an 800 px window has no tab strip")
	expect(side_mode(int(f32(small.w) / CW)) == .Off, "a 480 px window still has a tab list")

	// ---- the paper is made once, and the blur once per page frame
	use(big)
	set_theme(.Dawn)
	go_open()
	line_set(&go.line, "yt")
	go_refresh()
	frames(14, big, busy = true)
	expect(button_rect_for_check(.Go_Item).z > 0, "the Go box shows no result to click")
	time.sleep(150 * time.Millisecond)
	frames(3, big, busy = true, serial_up = false)
	c0, r0, p0 := glass.blur_count, glass.reads, paper_made()
	expect(c0 >= 1, "no blur was made behind the Go box")
	frames(30, big, busy = true, serial_up = false)
	expect(glass.blur_count == c0, fmt.tprintf("the blur was made %d more times with no new page frame", glass.blur_count - c0))
	expect(glass.reads == r0, "the backdrop was read again with nothing changed")
	expect(paper_made() == p0, "the sheet of paper was made again with nothing changed")
	expect(!glass_stale() && !ui.animating, "the chrome still asks for frames when nothing changes")
	time.sleep(120 * time.Millisecond)
	frames(1, big, busy = true)
	expect(glass.blur_count == c0 + 1, fmt.tprintf("a new page frame made %d blurs, not one", glass.blur_count - c0))
	fmt.printfln("ui shots: idle check: %d blur(s) up to the first settled frame, none and no new paper in 30 frames without a page frame, exactly 1 blur for the next page frame", c0)
	// a hover eases in (not at once) and settles, and then asks for no more frames
	first := liquid(0xABCD, true)
	expect(first < 1, "a hover is there at once (it should ease)")
	for _ in 0 ..< 12 {
		ui.clock += 1.0 / 30
		ui.animating = false
		liquid(0xABCD, true)
	}
	ui.animating = false
	expect(liquid(0xABCD, true) == 1 && !ui.animating, "a hover does not settle")
	for _ in 0 ..< 12 {
		ui.clock += 1.0 / 30
		liquid(0xABCD, false)
	}
	ui.animating = false

	// the sentence in the Go box
	line_set(&go.line, "open the site where I watch lectures")
	go_refresh()
	frames(14, big, busy = true)
	names := make([dynamic]string, context.temp_allocator)
	for it in go.items do append(&names, it.name)
	joined := strings.join(names[:], ", ", context.temp_allocator)
	expect(strings.contains(joined, "YouTube"), fmt.tprintf("the sentence did not name YouTube: %s", joined))
	if !shot(big, dir, "dawn-go-intent") do return 1
	line_set(&go.line, "yt")
	go_refresh()
	expect(len(go.items) > 0 && go.items[0].name == "YouTube", fmt.tprintf("\"yt\" did not give YouTube first: %d items", len(go.items)))

	// glass over the hard page, in the three modes
	for m in ([?]Glass_Mode{.Full, .Off, .Low}) {
		cb := glass.blur_count
		glass_set_mode(m)
		frames(14, big, busy = true)
		if m == .Off do expect(glass.blur_count == cb, "glass off still made a blur")
		if !shot(big, dir, strings.concatenate({"dawn-go-busy-", GLASS_MODE_NAMES[m]}, context.temp_allocator)) do return 1
	}

	// ---- what a frame and a blur cost (software GL in CI: an upper bound)
	fmt.println("ui shots: cost per mode, this machine's GL (CI: Mesa software rendering, so an UPPER BOUND, not a GPU's time)")
	RUNS :: 20
	for m in ([?]Glass_Mode{.Off, .Low, .Full}) {
		glass_set_mode(m)
		frames(4, big, busy = true)
		per: [SAMPLES]f64
		for i in 0 ..< SAMPLES do per[i] = frame_cost(big, {}, RUNS)
		med, lo, hi := stats(per[:])
		fmt.printfln("ui shots: glass %-4v whole frame (page + chrome with the Go box open, a new page frame each): median %.2f ms, spread %.2f to %.2f (%d samples of %d frames)", GLASS_MODE_NAMES[m], med, lo, hi, SAMPLES, RUNS)
		if m != .Off {
			bl: [SAMPLES]f64
			for i in 0 ..< SAMPLES {
				gl.Finish()
				t1 := now_ms()
				for _ in 0 ..< RUNS do blur_scene(m, GLASS_LOOK[palette_cur].blur)
				gl.Finish()
				bl[i] = (now_ms() - t1) / RUNS
			}
			bm, blo, bhi := stats(bl[:])
			fmt.printfln("ui shots: glass %-4v the blur alone, %dx%d scene: median %.2f ms, spread %.2f to %.2f", GLASS_MODE_NAMES[m], rnd.sw, rnd.sh, bm, blo, bhi)
		}
	}
	// the budget: with glass low, the new look (the sheet, the caustic, the
	// icons) against the first glass (a plain backdrop, no caustic), taken in
	// turns so the machine's drift cancels, medians of five
	glass_set_mode(.Low)
	frames(4, big, busy = true)
	// (one part at a time: the sheet, the caustic, the icons; and all three)
	Variant :: struct { name: string, old: bit_set[Look_Part] }
	variants := [?]Variant{{"new look", {}}, {"old sheet only", {.Paper}}, {"no caustic only", {.Caustic}}, {"no icons only", {.Icons}}, {"first glass's look (all three old)", {.Paper, .Caustic, .Icons}}}
	samples: [len(variants)][SAMPLES]f64
	for i in 0 ..< SAMPLES {
		for v, k in variants do samples[k][i] = frame_cost(big, v.old, RUNS)
	}
	meds: [len(variants)]f64
	for v, k in variants {
		med, lo, hi := stats(samples[k][:])
		meds[k] = med
		fmt.printfln("ui shots: BUDGET glass low, whole frame, %-34s median %.2f ms (spread %.2f to %.2f)", v.name, med, lo, hi)
	}
	fmt.printfln("ui shots: BUDGET the new look costs %.2f ms more than the first glass's look (%.1f%%); same run, same scene, 5 interleaved samples of %d frames", meds[0] - meds[4], 100 * (meds[0] - meds[4]) / meds[4], RUNS)
	expect(meds[0] <= meds[4] * 1.25 + 0.75, fmt.tprintf("the new look costs %.2f ms against %.2f ms: over the budget", meds[0], meds[4]))
	go_close()

	// ---- the settings, and the engine search
	set_theme(.Dawn)
	settings_open()
	line_set(&sx.search, "cookie")
	sx.sel = 0
	rows := settings_rows()
	expect(len(rows) >= 1 && strings.contains(strings.to_lower(rows[0].label), "cookie"), "the filter \"cookie\" did not find the cookie option")
	line_set(&sx.search, "")
	for g in Group do expect(settings_group_count(g) > 0, fmt.tprintf("the group %v has no rows", g))
	settings_close()
	ui_opt.search = "duckduckgo"
	expect(strings.has_prefix(search_url("a b"), "https://duckduckgo.com/?q=a%20b"), "the chosen search engine is not used")
	ui_opt.search = ""
	expect(strings.has_prefix(search_url("a b"), GOOGLE), "Google is not the default search")
	expect(!theme.dark, "Iris went dark")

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

/// the poster's ornaments, looked at in the frame itself (not in the strings that made it):
/// invariant, the Greek key's top line runs on without a gap (a row of separate brackets, or
/// boxes for glyphs the font lacks, leaves holes), and where the banner has room it is the
/// big one, not the small bold line. Costs one read of the frame, per shot only.
@(private="file") check_poster :: proc(t: Target, name: string) {
	if poster.key_cols < 8 do return // a window too small to have the ornament
	x0, x1 := int(f32(poster.key_col) * CW * t.scale), int(f32(poster.key_col + poster.key_cols) * CW * t.scale)
	ya, yb := int(f32(poster.key_row) * CH * t.scale), int(f32(poster.key_row + 1) * CH * t.scale)
	px := make([]u8, int(t.w * t.h * 4))
	defer delete(px)
	gl.BindFramebuffer(gl.FRAMEBUFFER, t.fbo)
	gl.ReadPixels(0, 0, t.w, t.h, gl.RGBA, gl.UNSIGNED_BYTE, &px[0])
	covered, run, longest := 0, 0, 0 // (a seam where two cells meet at a fractional pixel is a pixel or two wide: not a gap)
	for x in x0 ..< x1 {
		hit := false
		for y in ya ..< yb {
			i := ((int(t.h) - 1 - y) * int(t.w) + x) * 4 // (GL counts rows from the bottom)
			l := rel_lum({f32(px[i]) / 255, f32(px[i + 1]) / 255, f32(px[i + 2]) / 255})
			if l < 0.45 do hit = true // the ornament (gold, about 0.23) is darker than any theme's wash (the darkest is about 0.58)
		}
		if hit {
			covered += 1
			run = 0
		} else {
			run += 1
			longest = max(longest, run)
		}
	}
	frac := f32(covered) / f32(max(1, x1 - x0))
	fmt.printfln("ui shots: %s: the Greek key's top line covers %.3f of its width, longest hole %d px", name, frac, longest)
	// (the broken pattern had a hole of one cell, about 9 px, in every unit)
	expect(longest <= 3 && frac >= 0.9, fmt.tprintf("%s: the Greek key has gaps (longest hole %d px, covers %.3f; 3 px and 0.9 allowed)", name, longest, frac))
	if t.w >= 1000 && t.h >= 700 do expect(poster.banner_big, fmt.tprintf("%s: the banner fell back to the small line though the window is %dx%d", name, t.w, t.h))
}
