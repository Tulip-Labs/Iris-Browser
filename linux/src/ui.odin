// Iris's interface, drawn every frame in Odin: the tab strip (or tabs down
// the side), the toolbar and address field, the page in its frame, Iris's own
// new-tab page, and over them the menus, the find bar, what pages ask and the
// toasts. Monochrome and light, one accent for what is active and moving,
// the containers in their colours.
//
// Immediate mode: every frame lays out and draws everything and records
// where each thing that can be clicked is (ui.hits); the pointer is matched
// against the last frame's. Hover and presses fade (ui_anim).
package iris

import "core:fmt"
import "core:math"
import "core:strings"
import plat "../plat"

Hit_Kind :: enum u8 {
	None, Tab, Tab_Close, New_Tab, New_Tab_Menu, Back, Forward, Reload, Address, Shield, Container_Chip,
	Split, Downloads, Menu, Win_Min, Win_Max, Win_Close, Strip, Page, Divider, Menu_Item,
	Dialog_Ok, Dialog_Cancel, Dialog_Always, Dialog_Input, Dialog_Pass, Suggestion, Start_Search, Start_Tile,
	Find_Prev, Find_Next, Find_Close, Find_Field, Swatch, Option, Toggle, Download_Row, Download_Open,
	Download_Cancel, Update, Popover, Sidebar_Scroll, Toast,
}

Hit :: struct {
	kind:   Hit_Kind,
	a:      int,
	s:      string,
	r:      [4]f32,
	cursor: plat.Cursor_Shape,
}

Focus :: enum u8 { None, Address, Find, Dialog, Start, Name }

Menu_Kind :: enum u8 { None, Context, Tab, New_Tab, Shields, Settings, Downloads, Containers, Split_Pick }

Menu_Action :: enum u8 {
	None, Sep, Header,
	Link_New_Tab, Link_Container, Link_Temporary, Link_Private, Link_Copy, Link_Save,
	Image_Open, Image_Copy, Image_Copy_Url, Image_Save, Media_Copy, Media_Save,
	Copy, Cut, Paste, Select_All, Search_Selection,
	Back, Forward, Reload, Save_Page, View_Source,
	Tab_Reload, Tab_Duplicate, Tab_Mute, Tab_Close, Tab_Close_Others, Tab_Container, Tab_Split, Tab_Unsplit,
	New_In_Container, New_Temporary, New_Private, New_Container,
	Delete_Container, Split_With,
}

Menu_Item :: struct {
	label:    string,
	action:   Menu_Action,
	a:        int,
	s:        string,
	icon:     Maybe(Icon),
	dot:      Maybe([4]f32),
	hint:     string,
	disabled: bool,
}

Toast :: struct {
	text: string,
	at:   f64,
}

Anim :: struct {
	v, target: f32,
	t:         f64,
}

UI :: struct {
	hits:        [dynamic]Hit,
	hover:       int, // index in hits, or -1
	hover_kind:  Hit_Kind,
	hover_a:     int,
	hover_s:     string,
	press_kind:  Hit_Kind,
	press_a:     int,
	pointer:     [2]f32,
	pointer_in:  bool,
	focus:       Focus,
	address:     Line,
	address_edited: bool,
	suggestions: [dynamic]Suggestion,
	suggest_sel: int,
	suggest_moved: bool,
	find:        Line,
	find_open:   bool,
	find_matches, find_active: int,
	name:        Line, // a new container's name
	menu:        Menu_Kind,
	menu_items:  [dynamic]Menu_Item,
	menu_at:     [2]f32,
	menu_opened: f64,
	menu_sel:    int,
	menu_sub:    int, // which tab or container the menu is about
	anims:       map[u64]Anim,
	animating:   bool,
	toasts:      [dynamic]Toast,
	dl_pulse:    f64,
	dragging_divider: bool,
	page_rect:   [4]f32,
	page_grab:   bool, // a press in the page: the page has the pointer until release
	last_click:  f64,
	tab_scroll:  f32,
	cursor:      plat.Cursor_Shape,
	page_cursor: plat.Cursor_Shape,
}

ui: UI

TAB_STRIP_H :: f32(42)
TOOLBAR_H :: f32(46)
SIDEBAR_W :: f32(248)
PAGE_INSET :: f32(8)

ui_dirty :: proc() { plat.invalidate(&app.win) }

ui_toast :: proc(text: string) {
	append(&ui.toasts, Toast{text = strings.clone(text), at = now_s()})
	ui_dirty()
}

ui_downloads_pulse :: proc() {
	ui.dl_pulse = now_s()
	ui_dirty()
}

ui_page_cursor :: proc(c: plat.Cursor_Shape) {
	ui.page_cursor = c
	if ui.hover >= 0 && ui.hover < len(ui.hits) && ui.hits[ui.hover].kind == .Page do plat.set_cursor(&app.win, c)
}

ui_find_result :: proc(matches, active: int) {
	ui.find_matches, ui.find_active = matches, active
	ui_dirty()
}

// ---------------------------------------------------------------- animation

@(private="file") anim_key :: proc(kind: Hit_Kind, a: int, salt: u64 = 0) -> u64 {
	return u64(kind) << 56 ~ u64(a) * 0x9E3779B97F4A7C15 ~ salt
}

/// a value that moves to target over `secs` (ease out)
ui_anim :: proc(key: u64, target: f32, secs: f64 = MOTION_FAST) -> f32 {
	now := now_s()
	a, ok := ui.anims[key]
	if !ok {
		ui.anims[key] = Anim{v = target, target = target, t = now}
		return target
	}
	if theme.reduce_motion {
		a.v, a.target = target, target
		ui.anims[key] = a
		return target
	}
	dt := f32(now - a.t)
	a.t = now
	k := 1 - math.exp(-dt / f32(secs) * 3)
	a.v += (target - a.v) * k
	if abs(a.v - target) < 0.002 do a.v = target
	else do ui.animating = true
	a.target = target
	ui.anims[key] = a
	return a.v
}

hovered :: proc(kind: Hit_Kind, a: int = 0) -> bool { return ui.hover_kind == kind && ui.hover_a == a }
pressed :: proc(kind: Hit_Kind, a: int = 0) -> bool { return ui.press_kind == kind && ui.press_a == a }

hover_amount :: proc(kind: Hit_Kind, a: int = 0) -> f32 {
	return ui_anim(anim_key(kind, a), hovered(kind, a) ? 1 : 0)
}

hit :: proc(kind: Hit_Kind, r: [4]f32, a: int = 0, s := "", cursor := plat.Cursor_Shape.Default) {
	append(&ui.hits, Hit{kind = kind, a = a, s = s, r = r, cursor = cursor})
}

inside :: proc(p: [2]f32, r: [4]f32) -> bool {
	return p.x >= r[0] && p.y >= r[1] && p.x < r[0] + r[2] && p.y < r[1] + r[3]
}

// ---------------------------------------------------------------- widgets

/// a round icon button: a soft fill when hovered, the accent when on
icon_button :: proc(kind: Hit_Kind, x, y: f32, ic: Icon, a: int = 0, on := false, disabled := false, size: f32 = 32) {
	h := disabled ? 0 : hover_amount(kind, a)
	p := pressed(kind, a) && hovered(kind, a)
	if h > 0 do draw_fill(x, y, size, size, RADIUS_BUTTON, with_alpha(TOKENS.strong, 0.06 * h + (p ? 0.05 : 0)))
	col := disabled ? with_alpha(TOKENS.faint, 0.6) : mix(ink(2), ink(0), h)
	if on do col = accent().base
	is := f32(18)
	draw_icon(ic, x + (size - is) / 2, y + (size - is) / 2, is, col)
	if !disabled do hit(kind, {x, y, size, size}, a)
}

/// a container's mark: a dot in its colour; a dashed ring for a temporary
/// one; the mask for the private one
container_mark :: proc(c: ^Container, x, y, d: f32) {
	switch c.kind {
	case .Default:
	case .Named:
		draw_fill(x, y, d, d, d / 2, c.color)
	case .Temporary:
		for i in 0 ..< 8 {
			ang := f32(i) * math.TAU / 8
			cx, cy := x + d / 2 + math.cos(ang) * d * 0.4, y + d / 2 + math.sin(ang) * d * 0.4
			draw_fill(cx - d * 0.12, cy - d * 0.12, d * 0.24, d * 0.24, d, c.color)
		}
	case .Private:
		draw_icon(.Mask, x - 2, y - 2, d + 4, c.color)
	}
}

/// one line of editable text in a field; the placeholder when empty
draw_line_field :: proc(l: ^Line, x, y, w, h, size: f32, focused: bool, placeholder: string, color := TOKENS.strong) {
	base := y + h / 2 + size * 0.36
	text := line_string(l)
	clip_push({x, y, w, h})
	defer clip_pop()
	if len(text) == 0 {
		draw_text(placeholder, x, base, size, TOKENS.faint)
	}
	// keep the cursor in view
	cx := text_width(text[:l.cursor], size)
	if cx - l.scroll > w - 4 do l.scroll = cx - w + 4
	if cx - l.scroll < 0 do l.scroll = cx
	if !focused do l.scroll = 0
	ox := x - l.scroll
	if focused && line_has_selection(l) {
		lo, hi := line_selection(l)
		x0 := ox + text_width(text[:lo], size)
		x1 := ox + text_width(text[:hi], size)
		draw_fill(x0, y + h / 2 - size * 0.7, x1 - x0, size * 1.4, 3, with_alpha(accent().base, 0.22))
	}
	if len(text) > 0 do draw_text(text, ox, base, size, color)
	if focused {
		blink := f32(math.cos((now_s() - l.blink) * 3.4) * 0.5 + 0.5)
		if now_s() - l.blink < 0.6 do blink = 1
		draw_fill(ox + cx, y + h / 2 - size * 0.65, 1.6, size * 1.3, 1, with_alpha(accent().base, blink))
		ui.animating = true
	}
}

// ---------------------------------------------------------------- the frame

ui_draw :: proc(w: ^plat.Window) {
	ui.animating = false
	clear(&ui.hits)
	W, H := f32(w.width), f32(w.height)
	frame_begin(w.pixel_w, w.pixel_h, w.scale)
	rnd.pointer = ui.pointer_in ? ui.pointer : {-1, -1}

	fs := app.fullscreen_tab != 0
	// the window: translucent where the desktop blurs behind it
	draw_fill(0, 0, W, H, 0, window_color())

	page := [4]f32{}
	if fs {
		page = {0, 0, W, H}
	} else if app.settings.vertical_tabs {
		draw_sidebar(0, 0, SIDEBAR_W, H)
		draw_toolbar(SIDEBAR_W, 0, W - SIDEBAR_W, true)
		page = {SIDEBAR_W, TOOLBAR_H, W - SIDEBAR_W - PAGE_INSET, H - TOOLBAR_H - PAGE_INSET}
	} else {
		draw_tab_strip(0, 0, W)
		draw_toolbar(0, TAB_STRIP_H, W, false)
		page = {PAGE_INSET, TAB_STRIP_H + TOOLBAR_H, W - 2 * PAGE_INSET, H - TAB_STRIP_H - TOOLBAR_H - PAGE_INSET}
	}
	ui.page_rect = page
	draw_page(page, fs)

	frame_scene_done(true)
	// over the page: frosted
	if ui.find_open do draw_find_bar(page)
	if (ui.focus == .Address || ui.focus == .Start) && len(ui.suggestions) > 0 do draw_suggestions()
	draw_menu()
	draw_dialog(page)
	draw_toasts(W, H)

	if ui.animating do ui_dirty()
	ui_dump()
	// the desktop blurs behind the window (all of it: the page covers its part)
	if mica() {
		rects := [1][4]i32{{0, 0, i32(W), i32(H)}}
		plat.set_blur(w, rects[:])
	}
}

/// for tests: IRIS_UI_DUMP names a file that gets, after each frame, where
/// everything that can be clicked is (kind, number, x, y, w, h per line)
@(private="file") ui_dump :: proc() {
	path := env("IRIS_UI_DUMP")
	if len(path) == 0 do return
	b := strings.builder_make(context.temp_allocator)
	for h in ui.hits do fmt.sbprintf(&b, "%v %d %.0f %.0f %.0f %.0f %s\n", h.kind, h.a, h.r[0], h.r[1], h.r[2], h.r[3], h.s)
	write_file(path, transmute([]u8)strings.to_string(b))
}

// ---------------------------------------------------------------- the tab strip (tabs on top)

@(private="file") window_buttons :: proc(x, y: f32) -> f32 {
	if app.win.server_frame do return 0
	bx := x - 3 * 30 - 6
	for kind, i in ([3]Hit_Kind{.Win_Min, .Win_Max, .Win_Close}) {
		ic := [3]Icon{.Min, app.win.maximized ? .Restore : .Max, .Close}[i]
		cx := bx + f32(i) * 30
		h := hover_amount(kind)
		col := mix(ink(2), ink(0), h)
		if kind == .Win_Close && h > 0 {
			draw_fill(cx + 3, y + 3, 24, 24, 12, with_alpha(hex_color("#ef4444"), h))
			col = mix(ink(2), {1, 1, 1, 1}, h)
		} else if h > 0 {
			draw_fill(cx + 3, y + 3, 24, 24, 12, with_alpha(TOKENS.strong, 0.07 * h))
		}
		draw_icon(ic, cx + 8, y + 8, 14, col)
		hit(kind, {cx + 3, y + 3, 24, 24})
	}
	return 3 * 30 + 12
}

draw_tab_strip :: proc(x, y, w: f32) {
	hit(.Strip, {x, y, w, TAB_STRIP_H})
	right := window_buttons(x + w, y + 6)
	n := len(app.tabs)
	left := x + 10
	avail := w - right - 20 - 36
	tw := clamp(avail / f32(max(n, 1)), 64, 232)
	cx := left
	for t in app.tabs {
		k := ui_anim(anim_key(.Tab, t.id, 7), 1, MOTION_NORMAL)
		if now_s() - t.opened_at < 0.02 do k = ui_anim(anim_key(.Tab, t.id, 7), 1, MOTION_NORMAL)
		tw_k := tw * k
		draw_tab(t, cx, y + 6, tw_k - 4, TAB_STRIP_H - 10)
		cx += tw_k
		if cx > left + avail do break
	}
	// new tab (right click: in a container)
	icon_button(.New_Tab, cx + 2, y + 6, .Plus)
	hit(.New_Tab_Menu, {}, 0)
}

draw_tab :: proc(t: ^Tab, x, y, w, h: f32) {
	if w < 12 do return
	cur := t == app.current || t.id == app.split_a && split_on() || t.id == app.split_b && split_on()
	hv := hover_amount(.Tab, t.id)
	sel := ui_anim(anim_key(.Tab, t.id, 1), cur ? 1 : 0, MOTION_FAST)
	c := container_of(t.container)
	r := RADIUS_TAB
	if sel > 0.01 {
		shadow(x, y, w, h, r, sel)
		draw_fill(x, y, w, h, r, with_alpha(TOKENS.card, sel))
	}
	if hv > 0 && !cur do draw_fill(x, y, w, h, r, with_alpha(TOKENS.strong, 0.045 * hv))
	// the container: a line of its colour along the bottom
	if c.kind != .Default {
		lw := w - 2 * r
		draw_fill(x + r, y + h - 2.5, lw, 2, 1, with_alpha(c.color, c.kind == .Temporary ? 0.6 : 0.95))
	}
	ix := x + 10
	iy := y + (h - 16) / 2
	if t.loading {
		draw_spinner(ix + 8, iy + 8, 6.5, accent().base)
	} else if t.has_icon {
		draw_texture(t.icon, ix, iy, 16, 16, 3)
	} else if c.kind == .Private || c.kind == .Temporary {
		container_mark(c, ix + 2, iy + 2, 12)
	} else {
		draw_icon(.Globe, ix, iy, 16, ink(2))
	}
	tx := ix + 24
	close_w := (cur || hv > 0.3) ? f32(24) : 0
	maxw := w - (tx - x) - 8 - close_w
	if t.audio || t.muted {
		draw_icon(t.muted ? .Speaker_Off : .Speaker, x + w - 8 - close_w - 16, iy, 16, t.muted ? ink(3) : accent().base)
		maxw -= 20
	}
	draw_text(tab_title(t), tx, y + h / 2 + 4.5, FONT_UI, cur ? ink(0) : ink(1), cur ? .Medium : .Regular, maxw)
	hit(.Tab, {x, y, w, h}, t.id)
	if close_w > 0 {
		bx := x + w - 28
		ch := hover_amount(.Tab_Close, t.id)
		if ch > 0 do draw_fill(bx + 2, y + (h - 20) / 2, 20, 20, 10, with_alpha(TOKENS.strong, 0.08 * ch))
		draw_icon(.Close, bx + 6, y + (h - 12) / 2, 12, mix(ink(2), ink(0), ch))
		hit(.Tab_Close, {bx + 2, y + (h - 20) / 2, 20, 20}, t.id)
	}
}

split_on :: proc() -> bool {
	_, _, ok := split_active()
	return ok
}

draw_spinner :: proc(cx, cy, r: f32, col: [4]f32) {
	t := f32(now_s())
	for i in 0 ..< 8 {
		ang := f32(i) * math.TAU / 8 + t * 5
		fade := (f32(i) + 1) / 8
		px, py := cx + math.cos(ang) * r, cy + math.sin(ang) * r
		draw_fill(px - 1.3, py - 1.3, 2.6, 2.6, 2, with_alpha(col, fade))
	}
	ui.animating = true
}

// ---------------------------------------------------------------- tabs down the side

draw_sidebar :: proc(x, y, w, h: f32) {
	hit(.Strip, {x, y, w, TOOLBAR_H})
	// the window's buttons are in the toolbar; the top here is a handle
	draw_text("Iris", x + 18, y + 28, 15, ink(0), .Semibold)
	icon_button(.New_Tab, x + w - 44, y + 7, .Plus)
	ty := y + TOOLBAR_H + 2
	row := f32(36)
	clip_push({x, y + TOOLBAR_H, w, h - TOOLBAR_H})
	for t in app.tabs {
		cur := t == app.current || (split_on() && (t.id == app.split_a || t.id == app.split_b))
		hv := hover_amount(.Tab, t.id)
		sel := ui_anim(anim_key(.Tab, t.id, 1), cur ? 1 : 0)
		rx, rw := x + 8, w - 16
		if sel > 0.01 {
			shadow(rx, ty, rw, row - 4, RADIUS_TAB, sel * 0.8)
			draw_fill(rx, ty, rw, row - 4, RADIUS_TAB, with_alpha(TOKENS.card, sel))
		}
		if hv > 0 && !cur do draw_fill(rx, ty, rw, row - 4, RADIUS_TAB, with_alpha(TOKENS.strong, 0.045 * hv))
		c := container_of(t.container)
		if c.kind != .Default do draw_fill(rx + 3, ty + 8, 3, row - 20, 2, c.color)
		ix := rx + 12
		iy := ty + (row - 4 - 16) / 2
		if t.loading {
			draw_spinner(ix + 8, iy + 8, 6.5, accent().base)
		} else if t.has_icon {
			draw_texture(t.icon, ix, iy, 16, 16, 3)
		} else {
			draw_icon(c.kind == .Private ? .Mask : .Globe, ix, iy, 16, ink(2))
		}
		close_w := (cur || hv > 0.3) ? f32(24) : 0
		draw_text(tab_title(t), ix + 24, ty + (row - 4) / 2 + 4.5, FONT_UI, cur ? ink(0) : ink(1), cur ? .Medium : .Regular, rw - 48 - close_w)
		hit(.Tab, {rx, ty, rw, row - 4}, t.id)
		if close_w > 0 {
			bx := rx + rw - 28
			ch := hover_amount(.Tab_Close, t.id)
			if ch > 0 do draw_fill(bx + 2, ty + (row - 4 - 20) / 2, 20, 20, 10, with_alpha(TOKENS.strong, 0.08 * ch))
			draw_icon(.Close, bx + 6, ty + (row - 4 - 12) / 2, 12, mix(ink(2), ink(0), ch))
			hit(.Tab_Close, {bx + 2, ty + (row - 4 - 20) / 2, 20, 20}, t.id)
		}
		ty += row
	}
	clip_pop()
}

// ---------------------------------------------------------------- the toolbar

draw_toolbar :: proc(x, y, w: f32, side: bool) {
	t := focused_tab()
	bx := x + (side ? 4 : 8)
	by := y + 7
	icon_button(.Back, bx, by, .Back, disabled = t == nil || !t.can_back)
	icon_button(.Forward, bx + 34, by, .Forward, disabled = t == nil || !t.can_fwd)
	icon_button(.Reload, bx + 68, by, (t != nil && t.loading) ? .Stop : .Reload, disabled = t == nil || len(t.url) == 0)
	// the right side: split, downloads (while there are any), menu; the window's buttons with tabs at the side
	rx := x + w - 8
	if side do rx -= window_buttons(x + w, y + 7)
	rx -= 32
	icon_button(.Menu, rx, by, .Settings, on = ui.menu == .Settings)
	if len(app.downloads) > 0 {
		rx -= 34
		active := downloads_active()
		icon_button(.Downloads, rx, by, .Download, on = active > 0 || ui.menu == .Downloads)
		if active > 0 {
			// a ring of progress around it
			frac := downloads_fraction()
			draw_fill(rx + 6, by + 28, 20 * frac, 2, 1, accent().base)
		}
		pulse := f32(now_s() - ui.dl_pulse)
		if pulse < 0.8 {
			k := 1 - pulse / 0.8
			draw_fill(rx - 4 * (1 - k), by - 4 * (1 - k), 32 + 8 * (1 - k), 32 + 8 * (1 - k), 16, with_alpha(accent().base, 0.25 * k))
			ui.animating = true
		}
	}
	rx -= 34
	icon_button(.Split, rx, by, .Split, on = split_on())
	if len(app.update_tag) > 0 {
		label := "Update"
		lw := text_width(label, FONT_SMALL, .Medium) + 20
		rx -= lw + 6
		hv := hover_amount(.Update)
		draw_fill(rx, by + 5, lw, 22, 11, mix(accent().soft, accent().base, hv * 0.15))
		draw_text(label, rx + 10, by + 20, FONT_SMALL, accent().strong, .Medium)
		hit(.Update, {rx, by + 5, lw, 22})
	}
	// the address field, between them
	ax := bx + 108
	aw := rx - ax - 8
	draw_address(ax, y + 6, aw, 34, t)
}

downloads_fraction :: proc() -> f32 {
	got, total: f64
	for d in app.downloads do if d.state == "progress" && d.total > 0 {
		got += d.received
		total += d.total
	}
	if total <= 0 do return 0.5
	return f32(got / total)
}

draw_address :: proc(x, y, w, h: f32, t: ^Tab) {
	focused := ui.focus == .Address
	hv := hover_amount(.Address)
	f := ui_anim(anim_key(.Address, 0, 3), focused ? 1 : 0)
	fill := mix(with_alpha(TOKENS.sunken, mica() ? 0.75 : 1), card_color(), max(f, hv * 0.5))
	if f > 0.01 do draw_fill(x - 2.5 * f, y - 2.5 * f, w + 5 * f, h + 5 * f, RADIUS_FIELD + 2.5 * f, with_alpha(accent().base, 0.22 * f))
	draw_fill(x, y, w, h, RADIUS_FIELD, fill)
	hit(.Address, {x, y, w, h}, 0, "", .Text)
	cx := x + 10
	// the container, when the tab is in one
	if t != nil {
		c := container_of(t.container)
		if c.kind != .Default {
			label := c.name
			lw := text_width(label, FONT_SMALL, .Medium) + 26
			ch := hover_amount(.Container_Chip)
			draw_fill(cx - 4, y + 6, lw, h - 12, (h - 12) / 2, with_alpha(c.color, 0.14 + 0.08 * ch))
			container_mark(c, cx + 2, y + h / 2 - 4, 8)
			draw_text(label, cx + 14, y + h / 2 + 4, FONT_SMALL, mix(ink(0), c.color, 0.35), .Medium)
			hit(.Container_Chip, {cx - 4, y + 6, lw, h - 12})
			cx += lw + 6
		} else if t.secure && !focused {
			draw_icon(.Lock, cx, y + (h - 14) / 2, 14, ink(2))
			cx += 20
		}
	}
	// Shields, on the right inside the field
	sw := f32(0)
	if t != nil && len(t.url) > 0 && !focused {
		on := shields_on_for(t.url)
		label := t.blocked > 0 && on ? fmt.tprintf("%d", t.blocked) : ""
		sw = 30 + (len(label) > 0 ? text_width(label, FONT_SMALL, .Semibold) + 6 : 0)
		sx := x + w - sw - 4
		sh := hover_amount(.Shield)
		if sh > 0 || ui.menu == .Shields do draw_fill(sx, y + 4, sw, h - 8, (h - 8) / 2, with_alpha(TOKENS.strong, 0.06 * max(sh, ui.menu == .Shields ? 1 : 0)))
		draw_icon(on ? .Shield_On : .Shield_Off, sx + 7, y + (h - 16) / 2, 16, on ? accent().base : ink(3))
		if len(label) > 0 do draw_text(label, sx + 26, y + h / 2 + 4, FONT_SMALL, accent().strong, .Semibold)
		hit(.Shield, {sx, y + 4, sw, h - 8})
	}
	tw := x + w - cx - sw - 12
	if focused {
		draw_line_field(&ui.address, cx, y, tw, h, FONT_UI + 0.5, true, "Search or enter an address")
	} else if t != nil && len(t.url) > 0 {
		// the host strong, the rest faint
		disp := display_url(t.url)
		host := url_host(t.url)
		hi := strings.index(disp, host)
		clip_push({cx, y, tw, h})
		base := y + h / 2 + 5
		if hi >= 0 {
			ww := draw_text(disp[:hi], cx, base, FONT_UI + 0.5, ink(3))
			ww += draw_text(host, cx + ww, base, FONT_UI + 0.5, ink(0), .Medium)
			draw_text(disp[hi + len(host):], cx + ww, base, FONT_UI + 0.5, ink(3))
		} else {
			draw_text(disp, cx, base, FONT_UI + 0.5, ink(1))
		}
		clip_pop()
	} else {
		draw_text("Search or enter an address", cx, y + h / 2 + 5, FONT_UI + 0.5, ink(3))
	}
	// loading: a thin line of the accent along the field's foot
	if t != nil && t.loading {
		p := ui_anim(anim_key(.Address, t.id, 9), max(t.progress, 0.08), MOTION_NORMAL)
		draw_fill(x + RADIUS_FIELD, y + h - 2, (w - 2 * RADIUS_FIELD) * p, 2, 1, accent().base)
		// a shimmer running along it
		s := f32(math.mod(now_s() * 1.2, 1.0))
		draw_fill(x + RADIUS_FIELD + (w - 2 * RADIUS_FIELD) * p * s - 20, y + h - 2, 40, 2, 1, with_alpha({1, 1, 1, 1}, 0.6))
		ui.animating = true
	}
}

// ---------------------------------------------------------------- the page

draw_page :: proc(r: [4]f32, fs: bool) {
	x, y, w, h := r[0], r[1], r[2], r[3]
	rad := fs ? f32(0) : RADIUS_PAGE
	engine_place(f64(x), f64(y), f64(w), f64(h), app.win.scale)
	t := app.current
	if !fs do shadow(x, y, w, h, rad, 0.8)
	a, b, sp := split_active()
	if sp {
		gap := f32(SPLIT_GAP)
		lw := math.floor((w - gap) * app.split_ratio)
		draw_pane(a, {x, y, lw, h}, {0, 0, lw / w, 1}, rad, a.id == app.split_focus)
		draw_pane(b, {x + lw + gap, y, w - lw - gap, h}, {(lw + gap) / w, 0, (w - lw - gap) / w, 1}, rad, b.id == app.split_focus)
		// the divider: drag it
		dh := hover_amount(.Divider)
		draw_fill(x + lw + gap / 2 - 1.5, y + h / 2 - 20, 3, 40, 2, mix(with_alpha(TOKENS.strong, 0.15), accent().base, max(dh, ui.dragging_divider ? 1 : 0)))
		hit(.Divider, {x + lw, y, gap, h}, 0, "", .Ew_Resize)
		return
	}
	if t == nil do return
	draw_pane(t, r, {0, 0, 1, 1}, rad, false)
}

@(private="file") draw_pane :: proc(t: ^Tab, r: [4]f32, uv: [4]f32, rad: f32, ring: bool) {
	x, y, w, h := r[0], r[1], r[2], r[3]
	draw_fill(x, y, w, h, rad, TOKENS.page)
	if len(t.url) == 0 {
		draw_start_page(t, r, rad)
	} else if eng.page.tex.id != 0 && eng.state == .Ready {
		draw_texture_part(eng.page.tex, uv, x, y, w, h, rad)
		hit(.Page, r, t.id, "", ui.page_cursor)
	} else {
		draw_text(eng.state == .Failed ? "The page engine is not running" : "Starting…", x + w / 2 - 60, y + h / 2, FONT_UI, ink(3))
	}
	if t.crashed {
		draw_fill(x, y, w, h, rad, with_alpha(TOKENS.page, 0.92))
		draw_text("This page stopped working.", x + w / 2 - 90, y + h / 2 - 6, 15, ink(0), .Medium)
		draw_text("Reload it to try again.", x + w / 2 - 70, y + h / 2 + 16, FONT_UI, ink(2))
	}
	if ring do draw_fill(x - 1, y - 1, w + 2, 2, 1, with_alpha(accent().base, 0.9))
	// where a link goes, at the foot of the page
	if len(t.hover_link) > 0 && t == focused_tab() {
		s := display_url(t.hover_link)
		tw := min(text_width(s, FONT_SMALL) + 16, w * 0.6)
		draw_frost(x + 8, y + h - 30, tw, 22, 11, with_alpha(TOKENS.card, 0.85))
		draw_text(s, x + 16, y + h - 15, FONT_SMALL, ink(1), max_w = tw - 16)
	}
}

/// Iris's own new-tab page: the search, and the sites opened most
draw_start_page :: proc(t: ^Tab, r: [4]f32, rad: f32) {
	x, y, w, h := r[0], r[1], r[2], r[3]
	hit(.Page, r, t.id)
	cx := x + w / 2
	top := y + max(h * 0.28, 60)
	c := container_of(t.container)
	// a quiet mark: the accent's soft wash behind the title
	k := ui_anim(anim_key(.Start_Search, t.id, 2), 1, MOTION_SLOW)
	draw_fill(cx - 180, top - 70, 360, 140, 70, with_alpha(accent().soft, 0.55 * k), soft = 40)
	title := c.kind == .Default ? "Where to?" : strings.concatenate({c.name, ": where to?"}, context.temp_allocator)
	tw := text_width(title, FONT_TITLE + 6, .Medium)
	draw_text(title, cx - tw / 2, top, FONT_TITLE + 6, ink(0), .Medium)
	if c.kind == .Private {
		note := "Private: nothing here is kept after its last tab closes."
		nw := text_width(note, FONT_SMALL)
		draw_text(note, cx - nw / 2, top + 24, FONT_SMALL, ink(2))
	} else if c.kind == .Temporary {
		note := "Temporary container: its cookies and storage go with its last tab."
		nw := text_width(note, FONT_SMALL)
		draw_text(note, cx - nw / 2, top + 24, FONT_SMALL, ink(2))
	}
	// the search field
	sw := min(w - 80, f32(560))
	sx, sy := cx - sw / 2, top + 46
	focused := ui.focus == .Start
	f := ui_anim(anim_key(.Start_Search, 0, 4), focused ? 1 : 0)
	shadow(sx, sy, sw, 48, 24, 1 + f)
	if f > 0.01 do draw_fill(sx - 3 * f, sy - 3 * f, sw + 6 * f, 54 * f + 48 * (1 - f), 27, with_alpha(accent().base, 0.2 * f))
	draw_fill(sx, sy, sw, 48, 24, TOKENS.card)
	draw_icon(.Search, sx + 18, sy + 15, 18, focused ? accent().base : ink(2))
	draw_line_field(&ui.address, sx + 46, sy, sw - 64, 48, 15, focused, strings.concatenate({"Search with ", SEARCH_ENGINES[app.settings.search].name, " or enter an address"}, context.temp_allocator))
	hit(.Start_Search, {sx, sy, sw, 48}, 0, "", .Text)
	// the sites opened most
	if c.kind == .Private do return
	tops := store_top(8)
	if len(tops) == 0 do return
	cols := min(len(tops), 4)
	tile := f32(124)
	gx := cx - (f32(cols) * tile + f32(cols - 1) * 12) / 2
	gy := sy + 86
	for s, i in tops {
		col, row := i % cols, i / cols
		tx, ty := gx + f32(col) * (tile + 12), gy + f32(row) * (84 + 12)
		hv := hover_amount(.Start_Tile, i)
		lift := 2 * hv
		shadow(tx, ty - lift, tile, 84, 14, 0.6 + hv)
		draw_fill(tx, ty - lift, tile, 84, 14, TOKENS.card)
		host := url_host(s.url)
		// the site's letter in a disc of a colour of its own
		letter := len(host) > 0 ? strings.to_upper(host[:1], context.temp_allocator) : "?"
		hue := CONTAINER_COLORS[int(hash_str(host) % u32(len(CONTAINER_COLORS)))]
		draw_fill(tx + tile / 2 - 16, ty - lift + 14, 32, 32, 16, with_alpha(hex_color(hue), 0.16))
		lw := text_width(letter, 15, .Semibold)
		draw_text(letter, tx + tile / 2 - lw / 2, ty - lift + 35, 15, hex_color(hue), .Semibold)
		label := len(s.title) > 0 ? s.title : host
		draw_text(label, tx + 10, ty - lift + 68, FONT_SMALL, ink(1), max_w = tile - 20)
		hit(.Start_Tile, {tx, ty - lift, tile, 84}, i, s.url)
	}
}

hash_str :: proc(s: string) -> u32 {
	h := u32(2166136261)
	for c in transmute([]u8)s {
		h ~= u32(c)
		h *= 16777619
	}
	return h
}

// ---------------------------------------------------------------- the find bar

draw_find_bar :: proc(page: [4]f32) {
	w := f32(340)
	x := page[0] + page[2] - w - 14
	y := page[1] + 12
	shadow(x, y, w, 42, 12, 1.2)
	draw_frost(x, y, w, 42, 12, with_alpha(TOKENS.card, 0.88))
	draw_icon(.Search, x + 12, y + 13, 16, ink(2))
	draw_line_field(&ui.find, x + 36, y, w - 160, 42, FONT_UI, ui.focus == .Find, "Find in page")
	hit(.Find_Field, {x + 36, y, w - 160, 42}, 0, "", .Text)
	if len(line_string(&ui.find)) > 0 {
		s := ui.find_matches > 0 ? fmt.tprintf("%d of %d", ui.find_active, ui.find_matches) : "None"
		draw_text(s, x + w - 118, y + 26, FONT_SMALL, ui.find_matches > 0 ? ink(2) : hex_color("#dc2626"))
	}
	icon_button(.Find_Prev, x + w - 104 + 30, y + 5, .Up)
	icon_button(.Find_Next, x + w - 74 + 30, y + 5, .Down)
	icon_button(.Find_Close, x + w - 44 + 30 - 26, y + 5, .Close)
}

// ---------------------------------------------------------------- suggestions under the address

draw_suggestions :: proc() {
	if ui.focus != .Address && ui.focus != .Start do return
	r := address_rect()
	n := len(ui.suggestions)
	h := f32(n) * 38 + 12
	x, y, w := r[0] - 4, r[1] + r[3] + 6, r[2] + 8
	shadow(x, y, w, h, RADIUS_MENU, 1.5)
	draw_frost(x, y, w, h, RADIUS_MENU, with_alpha(TOKENS.card, 0.9))
	hit(.Popover, {x, y, w, h})
	for s, i in ui.suggestions {
		ry := y + 6 + f32(i) * 38
		sel := i == ui.suggest_sel
		hv := hover_amount(.Suggestion, i)
		if sel || hv > 0 do draw_fill(x + 6, ry, w - 12, 36, 8, sel ? with_alpha(accent().base, 0.12) : with_alpha(TOKENS.strong, 0.05 * hv))
		is_search := strings.has_prefix(s.url, SEARCH_ENGINES[app.settings.search].url)
		draw_icon(is_search ? .Search : .History, x + 18, ry + 10, 16, sel ? accent().base : ink(2))
		draw_text(len(s.title) > 0 ? s.title : display_url(s.url), x + 44, ry + 23, FONT_UI, ink(0), max_w = w * 0.55)
		if !is_search do draw_text(display_url(s.url), x + 44 + min(text_width(s.title, FONT_UI), w * 0.55) + 12, ry + 23, FONT_SMALL, ink(3), max_w = w * 0.3)
		hit(.Suggestion, {x + 6, ry, w - 12, 36}, i, s.url)
	}
}

address_rect :: proc() -> [4]f32 {
	want := ui.focus == .Start ? Hit_Kind.Start_Search : Hit_Kind.Address
	for h in ui.hits do if h.kind == want do return h.r
	return {}
}

// ---------------------------------------------------------------- toasts

draw_toasts :: proc(W, H: f32) {
	now := now_s()
	y := H - 24
	for i := len(ui.toasts) - 1; i >= 0; i -= 1 {
		t := ui.toasts[i]
		age := f32(now - t.at)
		if age > 4.5 {
			delete(t.text)
			ordered_remove(&ui.toasts, i)
			continue
		}
		k := min(age / 0.2, 1) * min((4.5 - age) / 0.4, 1)
		tw := text_width(t.text, FONT_UI) + 32
		x := W / 2 - tw / 2
		yy := y - 40 - 8 * (1 - k)
		shadow(x, yy, tw, 38, 19, k)
		draw_fill(x, yy, tw, 38, 19, with_alpha(TOKENS.strong, 0.92 * k))
		draw_text(t.text, x + 16, yy + 24, FONT_UI, with_alpha({1, 1, 1, 1}, k))
		y -= 46
		ui.animating = true
	}
}
