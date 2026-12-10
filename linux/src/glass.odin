// Iris's glass: panes of translucent tint over the live page, flat and square.
// A pane is a rectangle of cells. Behind it the page is blurred (render.odin:
// blur_scene, dual Kawase on small copies of the scene), over it goes the
// theme's tint, a one cell high soft highlight on the top edge, and a one cell
// border of characters (grid style). No corner is rounded, anywhere.
//
// What it costs, by design: the blur is made only when a pane is on the screen
// over a page, and only when the page has a new frame, a pane moved or the
// window changed size: "low" at most ten times a second, "full" with every page
// frame. Nothing is made when nothing changes (Iris draws no frames then), when
// the chat is in front (no page behind), or with glass = off (a flat tint).
// Text stays readable: after each blur the darkest and lightest pixel behind a
// pane are read back (a few hundred bytes, from the smallest copy) and the tint
// is raised until the ink has WCAG AA contrast against both (glass_math.odin).
package iris

import "core:math"

/// the parts of the look that came after the first glass (a check turns them off, one at a time)
Look_Part :: enum u8 { Paper, Caustic, Icons }

Pane_Key :: struct {
	rect:        [4]f32,
	blur_serial: u64,
	mode:        Glass_Mode,
	pal:         Palette_Name,
	visible:     bool,
}

Pane_Cache :: struct {
	key:   Pane_Key,
	alpha: f32,
}

Anim_State :: struct {
	t0: f64,
	on: bool,
}

glass: struct {
	mode:         Glass_Mode,
	/// pages' frames seen: a new one means the blur is old
	serial:       u64,
	blur_serial:  u64,
	blur_size:    [2]i32,
	blur_mode:    Glass_Mode,
	blur_reach:   f32,
	blur_valid:   bool,
	blur_at:      f64,
	/// how many blurs were made, and the time the last took (CPU side, GL calls)
	blur_count:   u64,
	blur_us:      f64,
	/// a page is behind the chrome this frame
	page_visible: bool,
	/// a pane was drawn in the last frame the chrome was drawn
	panes_this:   bool,
	redraw_wait:  bool,
	cache:        map[u64]Pane_Cache,
	anims:        map[u64]Anim_State,
	/// reads of the backdrop made (a check: none while idle)
	reads:        u64,
	/// a check's switch: leave parts of the look out, to measure what each costs
	old:          bit_set[Look_Part],
} = {mode = .Low}

/// the ink of text on glass is this theme's
@(private="file") ink3 :: proc() -> [3]f32 { return {tk.ink.r, tk.ink.g, tk.ink.b} }

glass_set_mode :: proc(m: Glass_Mode) {
	if glass.mode == m do return
	glass.mode = m
	glass.blur_valid = false
	chrome_push()
}

/// a page has a new frame (the engine says so): the blur behind the panes is old
glass_page_frame :: proc() {
	glass.serial += 1
}

/// the chrome is drawn again: what it lays over the page starts from nothing
glass_begin_frame :: proc(page_visible: bool) {
	glass.page_visible = page_visible
	glass.panes_this = false
}

/// the chrome's layer must be drawn again: a pane lies over a page that has a
/// newer frame than the blur it was drawn with (low: not more than ten times a
/// second; the next try is queued)
glass_stale :: proc() -> bool {
	if glass.mode == .Off || !glass.panes_this || !glass.page_visible do return false
	if glass.serial == glass.blur_serial && glass.blur_valid do return false
	if glass.mode == .Low && glass.blur_valid {
		wait := 0.1 - (now_s() - glass.blur_at)
		if wait > 0 {
			if !glass.redraw_wait {
				glass.redraw_wait = true
				after(u32(wait * 1000) + 1, proc(_: rawptr) {
					glass.redraw_wait = false
					chrome_push()
				}, nil)
			}
			return false
		}
	}
	return true
}

/// the blur behind the panes is made if it is old (and a page is behind them)
glass_ensure_blur :: proc() -> bool {
	if glass.mode == .Off || !glass.page_visible do return false
	size := [2]i32{rnd.sw, rnd.sh}
	look := GLASS_LOOK[palette_cur]
	if glass.blur_valid && glass.serial == glass.blur_serial && glass.blur_size == size && glass.blur_mode == glass.mode && glass.blur_reach == look.blur do return true
	// low keeps to ten a second even when something else asked for a frame
	if glass.mode == .Low && glass.blur_valid && glass.blur_size == size && glass.blur_mode == glass.mode && glass.blur_reach == look.blur && now_s() - glass.blur_at < 0.1 do return true
	t0 := now_s()
	blur_scene(glass.mode, look.blur)
	glass.blur_us = (now_s() - t0) * 1e6
	glass.blur_count += 1
	glass.blur_serial, glass.blur_size, glass.blur_mode, glass.blur_reach = glass.serial, size, glass.mode, look.blur
	glass.blur_valid = true
	glass.blur_at = now_s()
	return true
}

/// how much tint a pane needs for its ink to read, for what is behind it now
@(private="file") pane_alpha :: proc(id: u64, r: [4]f32, blurred: bool) -> f32 {
	look := GLASS_LOOK[palette_cur]
	key := Pane_Key{r, blurred ? glass.blur_serial : 0, glass.mode, palette_cur, glass.page_visible}
	if c, ok := glass.cache[id]; ok && c.key == key do return c.alpha
	tint := glass_tint_rgb(look)
	alpha: f32
	switch {
	case !glass.page_visible:
		// nothing but the sheet behind: its wash, from white to the hue
		alpha, _ = glass_alpha_for(ink3(), tint, {tk.wash[2].r, tk.wash[2].g, tk.wash[2].b}, {tk.wash[0].r, tk.wash[0].g, tk.wash[0].b}, look.alpha)
	case blurred:
		dark, light, ok := backdrop_extremes(r)
		if !ok {
			dark, light = {0, 0, 0}, {1, 1, 1}
		}
		alpha, _ = glass_alpha_for(ink3(), tint, dark, light, look.alpha)
		glass.reads += 1
	case:
		// no blur: the page shows as it is, so anything from black to white
		alpha, _ = glass_flat_alpha(palette_cur)
	}
	glass.cache[id] = {key, alpha}
	return alpha
}

/// the pane's ground: the backdrop (blurred, or the page as it is) under the tint
glass_ground :: proc(r: [4]f32, id: u64, a: f32 = 1) {
	if r.z < 1 || r.w < 1 do return
	glass.panes_this = true
	look := GLASS_LOOK[palette_cur]
	blurred := glass_ensure_blur()
	alpha := pane_alpha(id, r, blurred)
	t := glass_tint_rgb(look)
	draw_pane_gl(r.x, r.y, r.z, r.w, {t.r, t.g, t.b, alpha}, blurred, a)
}

@(private="file") gput :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE, SIZE, c, .Regular, -1, .Mono)
}

/// a glass pane of cells (col, row, w, h): the ground, a soft highlight along
/// its top cell row, and a one cell border in the theme's characters. a is how
/// far it has come in (0..1: the fade of a pane that is opening)
glass_cells :: proc(col, row, w, h: int, id: u64, a: f32 = 1) {
	if w < 2 || h < 2 || a <= 0 do return
	r := [4]f32{f32(col) * CW, f32(row) * CH, f32(w) * CW, f32(h) * CH}
	glass_ground(r, id, a)
	look := GLASS_LOOK[palette_cur]
	// the light on the top edge: one cell high, strongest at the very top
	hi := [4]f32{1, 1, 1, look.shine * a}
	draw_fill(r.x, r.y, r.z, CH, 0, hi, {1, 1, 1, 0})
	glass_caustic(r, a)
	glass_border(col, row, w, h, a)
}

/// a faint lower caustic: the theme's light gathered along the last cell row
@(private="file") glass_caustic :: proc(r: [4]f32, a: f32) {
	if .Caustic in glass.old do return
	c := tk.a300
	draw_fill(r.x, r.y + r.w - 2 * CH, r.z, 2 * CH, 0, {c.r, c.g, c.b, 0}, {c.r, c.g, c.b, 0.20 * a})
}

/// a pane that stands beside the page, not over it (the tab list): the same
/// tint, light and border, over the plain paper. It asks nothing of the blur, so
/// a playing video does not make the chrome recompute anything for it.
glass_beside :: proc(col, row, w, h: int, a: f32 = 1) {
	if w < 2 || h < 2 || a <= 0 do return
	r := [4]f32{f32(col) * CW, f32(row) * CH, f32(w) * CW, f32(h) * CH}
	look := GLASS_LOOK[palette_cur]
	alpha, _ := glass_alpha_for(ink3(), glass_tint_rgb(look), {tk.wash[2].r, tk.wash[2].g, tk.wash[2].b}, {tk.wash[0].r, tk.wash[0].g, tk.wash[0].b}, look.alpha)
	t := glass_tint_rgb(look)
	draw_fill(r.x, r.y, r.z, r.w, 0, {t.r, t.g, t.b, alpha * a})
	draw_fill(r.x, r.y, r.z, CH, 0, {1, 1, 1, look.shine * a}, {1, 1, 1, 0})
	glass_caustic(r, a)
	glass_border(col, row, w, h, a)
}

/// the one cell border alone
glass_border :: proc(col, row, w, h: int, a: f32 = 1) {
	set := BORDERS[GLASS_LOOK[palette_cur].border]
	c := tk.edge
	c.a = max(c.a, 0.5) * a
	gput(col, row, repeat_cells(set.tl, set.h, set.tr, w), c)
	for y in 1 ..< h - 1 {
		gput(col, row + y, set.v, c)
		gput(col + w - 1, row + y, set.v, c)
	}
	gput(col, row + h - 1, repeat_cells(set.bl, set.h, set.br, w), c)
}

@(private="file") repeat_cells :: proc(l, mid, r: string, w: int) -> string {
	n := max(0, w - 2)
	b := make([dynamic]u8, 0, len(l) + len(r) + len(mid) * n, context.temp_allocator)
	append(&b, l)
	for _ in 0 ..< n do append(&b, mid)
	append(&b, r)
	return string(b[:])
}

/// a pane of pixels from a place that is not on the grid (a menu, a note): the
/// rectangle is taken out to whole cells (so its border stands on the grid, and
/// outside what it holds, which keeps 14 px of padding), and drawn as a pane.
/// Kind 2 (a selected row) and 3 (a hovered button) are only a flat tint.
glass_px :: proc(x, y, w, h: f32, g: Glass) {
	// (glass_style says how far the glass is in with its tint's alpha)
	a := clamp(g.tint.a, 0, 1)
	switch g.kind {
	case 2:
		draw_fill(x, y, w, h, 0, {tk.a500.r, tk.a500.g, tk.a500.b, 0.22 * a})
		return
	case 3:
		draw_fill(x, y, w, h, 0, {tk.a500.r, tk.a500.g, tk.a500.b, 0.16 * a})
		return
	}
	col0 := int(math.floor(x / CW))
	row0 := int(math.floor(y / CH))
	col1 := int(math.ceil((x + w) / CW))
	row1 := int(math.ceil((y + h) / CH))
	id := u64(col0 + 1) << 40 | u64(row0 + 1) << 20 | u64(col1 - col0) << 8 | u64(row1 - row0 + 1) & 0xff
	glass_cells(col0, row0, col1 - col0, row1 - row0, id | u64(g.kind) << 62, a)
}

// ---------------------------------------------------------------- motion

/// how far (0..1) a pane that was opened has come: an ease out over 180 ms,
/// from the moment it is first asked for with open set (its own, by id); 1 at
/// once with reduced motion. A pane that closes forgets, so it opens again.
glass_enter :: proc(id: u64, open: bool, delay: f64 = 0) -> f32 {
	st := glass.anims[id]
	if !open {
		if st.on do delete_key(&glass.anims, id)
		return 0
	}
	if !st.on {
		st = {t0 = ui.clock, on = true}
		glass.anims[id] = st
	}
	if theme.reduce_motion do return 1
	x := f32((ui.clock - st.t0 - delay) / 0.18)
	if x >= 1 do return 1
	ui.animating = true
	if x <= 0 do return 0
	k := 1 - x
	return 1 - k * k * k
}

// ---------------------------------------------------------------- the liquid ease

Liquid_State :: struct {
	v: f32,
	t: f64,
}

@(private="file") liquid_states: map[u64]Liquid_State

/// 0..1: how far a hover (or a press) has come. It eases like a liquid finding
/// its level: quick at first, settling in about 140 ms, no bounce; it asks for
/// frames only while it moves, so a screen nobody touches costs nothing. With
/// reduce motion it is there at once.
liquid :: proc(key: u64, on: bool) -> f32 {
	target: f32 = on ? 1 : 0
	st, ok := liquid_states[key]
	if !ok {
		if !on do return 0
		st = {v = 0, t = ui.clock}
	}
	if theme.reduce_motion {
		if on {
			liquid_states[key] = {1, ui.clock}
		} else {
			delete_key(&liquid_states, key)
		}
		return target
	}
	dt := f32(max(ui.clock - st.t, 0))
	st.t = ui.clock
	if st.v != target {
		// critically damped approach: no overshoot
		k := 1 - math.exp(-dt / 0.045)
		st.v += (target - st.v) * k
		if abs(target - st.v) < 0.01 do st.v = target
		if st.v != target do ui.animating = true
	}
	if st.v == 0 && !on {
		delete_key(&liquid_states, key)
		return 0
	}
	liquid_states[key] = st
	return st.v
}

/// the cells a pane that slides in is still short of its place (0 when it is there)
slide_cells :: proc(k: f32, cells: int) -> int {
	return int(math.round(f32(cells) * (1 - k)))
}
