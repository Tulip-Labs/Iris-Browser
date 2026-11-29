// The window of Iris: no tab strip and no address bar. A rail on the left
// (spaces, tabs, chats), and on the right the conversation, or a page in a
// bubble of its own: a small header (back, forward, reload, the shield) and
// the page under it. The one input is the composer at the bottom: what you
// type there is run by command.odin, a command, an address or words.
//
// The design is Swiss: twelve columns, a margin and a gutter on an eight
// pixel unit; type flush left and ragged right in one grotesque (Inter); a
// label column and a content column; rules instead of boxes; one red for
// what you can press. The Greek in it is small and means something: the
// letters that number the steps and the sections, and the meander rule.
package iris

import "core:fmt"
import "core:math"
import "core:strings"
import "core:image"
import "core:image/png"

RAIL_W :: f32(240)
TOP_H :: f32(56)
COMPOSER_H :: f32(60)
SLIM_H :: f32(52)
HEAD_Y :: f32(60)
HEAD_H :: f32(44)

/// which of the two the window shows: the chat, or the current tab's page
shell: struct {
	chat: bool,
}

/// the chat is in front: always on a new tab, and when you chose it on a page
shell_chat_front :: proc() -> bool {
	return b.current == nil || tab_is_start(b.current) || shell.chat
}

shell_set_chat :: proc(on: bool) {
	shell.chat = on
	if t := b.current; t != nil && t.page != nil && !tab_is_start(t) {
		page_set_visible(t.page, !on)
		page_focus(t.page, !on && !b.chrome_focus)
	}
	browser_layout()
	chrome_push()
}

shell_rail_w :: proc(w: f32) -> f32 { return w >= 820 ? RAIL_W : 0 }

/// where a page goes: under its header, above the slim composer
shell_page_rect :: proc(w, h: f32) -> [4]f32 {
	rw := shell_rail_w(w)
	y := HEAD_Y + HEAD_H + 8
	return {rw + 18, y, max(0, w - rw - 36), max(0, h - y - 82)}
}

// ---------------------------------------------------------------- the grid

MARGIN :: f32(40)
GUTTER :: f32(16)

Grid :: struct { x0, cw: f32 } // the left edge of the first column; a column's width

@(private="file") grid_of :: proc(mx, mw: f32) -> Grid {
	return {mx + MARGIN, (mw - 2 * MARGIN - 11 * GUTTER) / 12}
}
@(private="file") gx :: proc(g: Grid, k: int) -> f32 { return g.x0 + f32(k) * (g.cw + GUTTER) }
@(private="file") gw :: proc(g: Grid, n: int) -> f32 { return f32(n) * g.cw + f32(n - 1) * GUTTER }

/// the conversation's two columns: a label (YOU, IRIS) and its content
Col :: struct { x, cx, w: f32 }

GREEK := [?]string{"Α", "Β", "Γ", "Δ", "Ε", "Ζ", "Η", "Θ"}

// ---------------------------------------------------------------- pictures
// The portrait and the mark are PNGs built into the binary (resources/), decoded once.

@(private="file") HERO_PNG := #load("../resources/iris-hero.png")
@(private="file") MARK_PNG := #load("../resources/iris-mark.png")
@(private="file") HERO_LIGHT_PNG := #load("../resources/iris-hero-light.png")

ASCII_COLS :: 80
ASCII_ROWS :: 40
@(private="file") ASCII := #load("../resources/ascii.txt", string)

@(private="file") Art :: struct { tex: Texture, tried: bool }
@(private="file") art_hero, art_mark, art_hero_light: Art

@(private="file") art_ready :: proc(a: ^Art, data: []u8) -> bool {
	if a.tex.id != 0 do return true
	if a.tried do return false
	a.tried = true
	img, err := png.load_from_bytes(data, {.alpha_add_if_missing}, context.allocator)
	if err != nil || img == nil || img.channels != 4 || img.depth != 8 do return false
	defer png.destroy(img)
	n := img.width * img.height
	px := make([]u8, n * 4)
	defer delete(px)
	src := img.pixels[:]
	for i in 0 ..< n { // RGBA to the BGRA the renderer takes
		px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3] = src[i * 4 + 2], src[i * 4 + 1], src[i * 4], src[i * 4 + 3]
	}
	texture_upload(&a.tex, raw_data(px), i32(img.width), i32(img.height), i32(img.width * 4))
	return true
}

@(private="file") draw_art :: proc(a: ^Art, data: []u8, x, y, w, h: f32) {
	if art_ready(a, data) do draw_texture(a.tex, x, y, w, h, 0)
}

/// the portrait for the theme: red on cream by day, black and gold by night
@(private="file") draw_hero :: proc(x, y, w, h: f32) {
	if theme.dark do draw_art(&art_hero, HERO_PNG, x, y, w, h)
	else do draw_art(&art_hero_light, HERO_LIGHT_PNG, x, y, w, h)
}
/// her eye: the app icon, the same by day and by night
@(private="file") draw_mark :: proc(x, y, s: f32) {
	draw_art(&art_mark, MARK_PNG, x, y, s, s)
}

// ---------------------------------------------------------------- small drawing

@(private="file") cf :: proc(x, y, w, h, r: f32, top: [4]f32, bottom: Maybe([4]f32) = nil) {
	draw_fill(x, y, w, h, r, top, bottom)
}
@(private="file") ct :: proc(text: string, x, y, size: f32, color: [4]f32, w: Weight = .Regular, max_w: f32 = -1, fam: Family = .Sans) -> f32 {
	return draw_text(text, x, y, size, color, w, max_w, fam)
}
@(private="file") ci :: proc(ic: Icon, x, y, size: f32, color: [4]f32) { draw_icon(ic, x, y, size, color) }

/// something to click (the last one drawn wins)
@(private="file") chit :: proc(k: Wid, i: int, r: [4]f32, a: Action = {}) {
	hit(id(k, i), r, a, .Pointer)
}

@(private="file") act_of :: proc(op: Chat_Op, n := 0, s := "") -> Action {
	return {op = .Chat, n = int(op), n2 = n, s = len(s) > 0 ? keep(s) : ""}
}

/// a flat surface with a hairline round it
@(private="file") ch_box :: proc(x, y, w, h, r: f32, fill_c, line_c: [4]f32) {
	cf(x, y, w, h, 0, line_c)
	cf(x + 1, y + 1, w - 2, h - 2, 0, fill_c)
}

@(private="file") ch_disc :: proc(cx, cy, d: f32, c: [4]f32) {
	draw_fill(cx - d / 2, cy - d / 2, d, d, d / 2, c)
}

/// a hairline across
@(private="file") rule :: proc(x, y, w: f32, c := tk.line) { cf(x, y, w, 1, 0, c) }

/// the Greek key: one continuous line, a base and a hook, s the unit of its cell (4s wide)
@(private="file") draw_meander :: proc(x, y, w, s: f32, c: [4]f32) {
	t := f32(1)
	cells := int(w / (4 * s))
	for k in 0 ..< cells {
		ox := x + f32(k) * 4 * s
		cf(ox, y + 4 * s - t, 4 * s, t, 0, c)            // the base
		cf(ox, y, t, 4 * s, 0, c)                         // up the left
		cf(ox, y, 4 * s, t, 0, c)                         // along the top
		cf(ox + 4 * s - t, y, t, 3 * s, 0, c)             // down the right
		cf(ox + s, y + 3 * s - t, 3 * s, t, 0, c)         // back along
		cf(ox + s, y + s, t, 2 * s, 0, c)                 // up
		cf(ox + s, y + s, 2 * s, t, 0, c)                 // across
		cf(ox + 3 * s - t, y + s, t, s + t, 0, c)         // down
		cf(ox + 2 * s, y + 2 * s - t, s, t, 0, c)         // into the middle
	}
}

/// a loading mark: the rainbow, in three arcs that sweep round and are rubbed out
@(private="file") draw_arcs :: proc(cx, cy, r, t: f32) {
	cols := [3][4]f32{tk.a500, tk.gold, tk.a700}
	for k in 0 ..< 3 {
		rr := r - f32(k) * 3.4
		phase := math.mod(t * 0.9 + f32(k) * 0.16, 1.0)
		a0, a1: f32
		if phase < 0.5 {
			a0, a1 = 0, phase * 2
		} else {
			a0, a1 = (phase - 0.5) * 2, 1
		}
		start := math.PI * 1.0 + f32(k) * 0.35
		n := 18
		for i in 0 ..< n {
			u := a0 + (a1 - a0) * f32(i) / f32(n - 1)
			ang := start + u * math.PI * 1.15
			ch_disc(cx + rr * math.cos(ang), cy + rr * math.sin(ang), f32(2.6) - f32(k) * 0.2, cols[k])
		}
	}
}

/// a line of text in which a leading /command is the accent
@(private="file") ch_rich :: proc(line: string, x, y, size: f32) {
	if strings.has_prefix(line, "/") {
		sp := strings.index_byte(line, ' ')
		if sp < 0 {
			ct(line, x, y, size, tk.a700, .Semibold)
			return
		}
		w := ct(line[:sp], x, y, size, tk.a700, .Semibold)
		ct(line[sp:], x + w, y, size, tk.ink, .Medium)
		return
	}
	ct(line, x, y, size, tk.ink, .Medium)
}

// ---------------------------------------------------------------- blocks of the conversation
// Each is a row: a rule across, a label on the left, the words on the grid.
// Each takes the columns and the y it starts at, and returns its height;
// with draw = false it only measures.

LINE_H :: f32(26)

@(private="file") tag :: proc(text: string, c: Col, y: f32, color: [4]f32) {
	ct(text, c.x, y + 36, 11, color, .Semibold)
}

@(private="file") block_day :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	if draw do ct(m.text, c.x, y + 30, 11, tk.ink3, .Semibold)
	return 44
}

@(private="file") block_user :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	lines := wrap_text(m.text, 17, c.w, .Medium)
	h := 18 + f32(len(lines)) * LINE_H + 16
	if draw {
		rule(c.x, y, c.cx + c.w - c.x)
		tag("YOU", c, y, tk.ink3)
		for l, i in lines do ch_rich(l, c.cx, y + 36 + f32(i) * LINE_H, 17)
	}
	return h
}

@(private="file") block_said :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	lines := wrap_text(m.text, 17, c.w)
	h := 18 + f32(len(lines)) * LINE_H + 16
	if draw {
		rule(c.x, y, c.cx + c.w - c.x)
		tag("IRIS", c, y, tk.a700)
		for l, i in lines do ct(l, c.cx, y + 36 + f32(i) * LINE_H, 17, tk.ink)
	}
	return h
}

NODE_ROW :: f32(60)

@(private="file") block_nodes :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, t: f32) -> f32 {
	n := len(m.nodes)
	if n == 0 do return 0
	h := f32(n) * NODE_ROW + 8
	if !draw do return h
	rule(c.x, y, c.cx + c.w - c.x)
	tag("ACTION", c, y, tk.ink3)
	for nd, i in m.nodes {
		ny := y + f32(i) * NODE_ROW
		if i > 0 do rule(c.cx, ny, c.w)
		// a Greek letter numbers the step
		ct(GREEK[i % len(GREEK)], c.cx, ny + 34, 15, nd.state == .Pending ? tk.ink3 : tk.gold, .Semibold)
		status, sc := "DONE", tk.a700
		switch nd.state {
		case .Running: status, sc = "RUNNING", tk.gold
		case .Pending: status, sc = "WAITING", tk.ink3
		case .Failed: status, sc = "FAILED", tk.coral
		case .Done:
		}
		sw := text_width(status, 11, .Semibold)
		right := c.cx + c.w
		ct(status, right - sw, ny + 34, 11, sc, .Semibold)
		if nd.state == .Running do draw_arcs(right - sw - 20, ny + 33, 8, t)
		tx := c.cx + 32
		maxw := right - sw - 44 - tx
		ct(nd.title, tx, ny + 32, 15, nd.state == .Pending ? tk.ink2 : tk.ink, .Semibold, maxw)
		ct(nd.detail, tx, ny + 50, 13, tk.ink2, max_w = maxw)
	}
	return h
}

@(private="file") block_result :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, live: bool) -> f32 {
	title := wrap_text(m.result.title, 26, c.w, .Semibold)
	nt := min(len(title), 2)
	blurb := wrap_text(m.result.blurb, 14, c.w)
	nb := min(len(blurb), 2)
	h := 44 + f32(nt) * 32 + 8 + f32(nb) * 22 + 20 + 40 + 24
	if !draw do return h
	rule(c.x, y, c.cx + c.w - c.x)
	tag("FOUND", c, y, tk.ink3)
	ct(strings.to_upper(m.result.source, context.temp_allocator), c.cx, y + 36, 11, tk.ink3, .Semibold)
	yy := y + 44
	for l, i in title[:nt] do ct(l, c.cx, yy + 28 + f32(i) * 32, 26, tk.ink, .Semibold)
	yy += f32(nt) * 32 + 8
	for l, i in blurb[:nb] do ct(l, c.cx, yy + 16 + f32(i) * 22, 14, tk.ink2)
	by := yy + f32(nb) * 22 + 20
	l1 := "OPEN IN PEEK"
	w1 := text_width(l1, 12, .Medium) + 40
	cf(c.cx, by, w1, 40, 0, tk.a500)
	ct(l1, c.cx + 20, by + 24, 12, ON_RED, .Medium)
	if live do chit(.Chat_Peek, 1, {c.cx, by, w1, 40}, act_of(.Peek, 0, m.result.url))
	l2 := "OPEN IN THIS TAB"
	w2 := text_width(l2, 12, .Medium) + 40
	ch_box(c.cx + w1 + 8, by, w2, 40, 0, tk.paper, tk.edge)
	ct(l2, c.cx + w1 + 8 + 20, by + 24, 12, tk.ink, .Medium)
	if live do chit(.Chat_Open, 0, {c.cx + w1 + 8, by, w2, 40}, act_of(.Open_Tab, 0, m.result.url))
	return h
}

/// every block, from y; returns the total height. With draw = false only measures.
@(private="file") conversation :: proc(c: ^Chat, col: Col, y0: f32, draw: bool, t: f32, live: bool) -> f32 {
	y := y0
	for m in c.msgs {
		h: f32
		switch m.kind {
		case .Day: h = block_day(m, col, y, draw)
		case .User: h = block_user(m, col, y, draw)
		case .Said: h = block_said(m, col, y, draw)
		case .Nodes: h = block_nodes(m, col, y, draw, t)
		case .Result: h = block_result(m, col, y, draw, live)
		}
		y += h
	}
	return y - y0
}

// ---------------------------------------------------------------- what the rail lists

Rail_Pin :: struct {
	id:      string, // the container ("" is Home)
	name:    string,
	color:   [4]f32,
	tabs:    int,
	private: bool,
	active:  bool,
}

Rail_Chat :: struct {
	index:  int, // the chat's place in chats.chats
	title:  string,
	ago:    string,
	active: bool,
}

Rail_Tab :: struct {
	id:      int,
	title:   string,
	color:   [4]f32,
	has_color, private, pinned, active: bool,
}

/// the rail's spaces: Home and the containers
chat_pins :: proc() -> []Rail_Pin {
	out := make([dynamic]Rail_Pin, context.temp_allocator)
	cur := b.current != nil ? b.current.container : ""
	count :: proc(id: string) -> int {
		n := 0
		for t in b.tabs do if t.container == id do n += 1
		return n
	}
	append(&out, Rail_Pin{id = "", name = "Home", color = tk.a500, tabs = count(""), active = cur == ""})
	for k in containers {
		append(&out, Rail_Pin{id = k.id, name = k.name, color = space_color(k.color), tabs = count(k.id), private = k.icon == "private", active = cur == k.id})
	}
	return out[:]
}

chat_rows :: proc() -> []Rail_Chat {
	chat_load()
	out := make([dynamic]Rail_Chat, context.temp_allocator)
	#reverse for &c, i in chats.chats {
		if len(c.msgs) == 0 && i != chats.cur do continue
		append(&out, Rail_Chat{index = i, title = chat_title(&c), ago = i == chats.cur ? "now" : "", active = i == chats.cur})
	}
	return out[:]
}

/// the open tabs of the workspace you are in
chat_tabs :: proc() -> []Rail_Tab {
	out := make([dynamic]Rail_Tab, context.temp_allocator)
	for t in visible_tabs() {
		title := len(t.title) > 0 ? t.title : (tab_is_start(t) ? "New tab" : display_url(t.url, context.temp_allocator))
		r := Rail_Tab{id = t.id, title = title, pinned = t.pinned, active = t == b.current && !shell_chat_front() || (t == b.current && tab_is_start(t))}
		if k, has := container_get(t.container); has {
			r.color, r.has_color = space_color(k.color), true
		}
		r.private = tab_is_private(t)
		append(&out, r)
	}
	return out[:]
}

@(private="file") label :: proc(letter, text: string, x, y: f32) {
	w := ct(letter, x, y, 11, tk.gold, .Semibold)
	ct(text, x + w + 10, y, 11, tk.ink3, .Semibold)
}

// ---------------------------------------------------------------- the screen

/// the window: its rail, its top, and the chat or the page's bubble. live: it
/// takes clicks and the composer's keys; not live, it is only drawn (the check)
draw_shell :: proc(W, H: f32, c: ^Chat, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, container: string, t: f32, dt: f32, live := true, page: ^Tab = nil) {
	rail := W >= 820
	rw := shell_rail_w(W)
	front_chat := page == nil
	if live do chat_ui.card = front_chat ? [4]f32{0, 0, W, H} : [4]f32{}
	mx, mw := rw, W - rw
	g := grid_of(mx, mw)

	// the ground (under a page, the scene's own ground shows)
	hero_w := min(H * 0.8, mw * 0.6)
	show_hero := front_chat && len(c.msgs) == 0 && mw >= 980
	if front_chat {
		cf(0, 0, W, H, 0, tk.paper_top, tk.paper_bot)
		if show_hero do draw_hero(W - hero_w, 0, hero_w, H)
	}
	if rail do draw_rail(W, H, rw, pins, rows, tabs, live, dt)

	// ---- the top: where you are, and the window's own buttons
	own := live && !b.win.server_frame
	if live do hit(id(.Drag), {mx, 0, mw, TOP_H})
	if own {
		ic := [3]Icon{.Min, b.win.maximized ? .Restore : .Max, .Close}
		ops := [3]Op{.Minimize, .Maximize, .Close_Window}
		ks := [3]Wid{.Frame_Min, .Frame_Max, .Frame_Close}
		for i in 0 ..< 3 do button(ks[i], {W - 12 - f32(3 - i) * 34, 12, 30, 30}, ic[i], {op = ops[i]}, dt)
	}
	title := chat_title(c)
	cname := "HOME"
	if k, has := container_get(container); has do cname = strings.to_upper(k.name, context.temp_allocator)
	ct(cname, gx(g, 0), 34, 11, tk.a700, .Semibold)
	ct(title, gx(g, 0) + text_width(cname, 11, .Semibold) + 16, 34, 13, tk.ink, .Semibold, mw - 340)
	if !show_hero do rule(mx, TOP_H, mw)

	if front_chat {
		draw_conversation(W, H, c, g, mx, mw, show_hero ? W - hero_w : W, t, dt, live)
	} else {
		draw_page_bubble(W, H, page, mx, mw, dt, live)
	}
}

@(private="file") draw_rail :: proc(W, H, rw: f32, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, live: bool, dt: f32) {
	cf(0, 0, rw, H, 0, tk.rail)
	cf(rw - 1, 0, 1, H, 0, tk.line)
	if live do hit(id(.Drag), {0, 0, rw, 64})
	// the mark is the portrait's own face
	draw_mark(24, 20, 40)
	ct("Iris", 76, 48, 24, tk.ink, .Bold)
	draw_meander(24, 74, rw - 48, 3.5, {tk.gold.r, tk.gold.g, tk.gold.b, 0.9})

	// the search: a line, not a box
	ci(.Search, 24, 100, 16, tk.ink3)
	ct("Search or command", 48, 113, 13, tk.ink3, max_w = rw - 48 - 70)
	kw := text_width("CTRL K", 10, .Semibold)
	ct("CTRL K", rw - 24 - kw, 113, 10, tk.ink3, .Semibold)
	rule(24, 128, rw - 48, tk.edge)
	if live do chit(.Chat_Search, 0, {16, 94, rw - 32, 38}, act_of(.Search))

	foot := H - 88
	y := f32(166)
	label("Α", "SPACES", 24, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Space, 0, {rw - 48, y - 20, 34, 28}, act_of(.New_Space))
	y += 14
	for p, i in pins {
		if i >= 5 do break
		if p.active do cf(0, y, 3, 32, 0, tk.a500)
		if p.active do cf(3, y, rw - 4, 32, 0, tk.a50)
		if p.private {
			ci(.Mask, 24, y + 8, 16, tk.ink2)
		} else {
			cf(24, y + 11, 10, 10, 0, p.color)
		}
		ct(p.name, 46, y + 21, 13.5, p.active ? tk.ink : tk.ink2, p.active ? .Semibold : .Regular, rw - 46 - 46)
		if p.tabs > 0 {
			s := fmt.tprintf("%d", p.tabs)
			ct(s, rw - 24 - text_width(s, 12, .Medium), y + 21, 12, p.active ? tk.a700 : tk.ink3, .Medium)
		}
		if live do chit(.Chat_Pin, i, {0, y, rw, 32}, act_of(.Pin, i, p.id))
		y += 34
	}
	chat_ui.anchor = {rw - 24, y, 0, 0}
	ci(.Plus, 24, y + 8, 16, tk.a700)
	ct("New space", 46, y + 21, 13.5, tk.a700, .Medium)
	if live do chit(.Chat_New_Space, 1, {0, y, rw, 32}, act_of(.New_Space))
	y += 52

	room := foot - y - 40
	n_tabs := min(len(tabs), max(1, int(room * 0.5 / 30)))
	label("Β", "TABS", 24, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Chat, 1, {rw - 48, y - 20, 34, 28}, act_of(.New_Tab))
	y += 14
	for tb, i in tabs {
		if i >= n_tabs {
			ct(fmt.tprintf("and %d more", len(tabs) - n_tabs), 24, y + 16, 12, tk.ink3)
			y += 26
			break
		}
		hv := live && (ui.hot == id(.Chat_Tab, tb.id) || ui.hot == id(.Chat_Tab_Close, tb.id))
		if tb.active do cf(0, y, 3, 28, 0, tk.a500)
		if hv && !tb.active do cf(0, y, rw - 1, 28, 0, tk.a50)
		if tb.private {
			ci(.Mask, 24, y + 6, 15, tk.ink2)
		} else if tb.has_color {
			cf(26, y + 10, 8, 8, 0, tb.color)
		} else {
			cf(26, y + 10, 8, 8, 0, tk.ink3)
		}
		show_x := tb.active || hv
		ct(tb.title, 46, y + 19, 13, tb.active ? tk.ink : tk.ink2, tb.active ? .Semibold : .Regular, rw - 46 - (show_x ? 40 : 20))
		if live {
			chit(.Chat_Tab, tb.id, {0, y, rw, 28}, act_of(.Tab, tb.id))
			if show_x {
				ci(.Close, rw - 36, y + 8, 12, hv && ui.hot == id(.Chat_Tab_Close, tb.id) ? tk.ink : tk.ink3)
				chit(.Chat_Tab_Close, tb.id, {rw - 42, y + 2, 26, 24}, {op = .Close_Tab, n = tb.id})
			}
		}
		y += 30
	}
	y += 22
	label("Γ", "CHATS", 24, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Chat, 0, {rw - 48, y - 20, 34, 28}, act_of(.New_Chat))
	y += 14
	for r in rows {
		if y + 36 > foot - 6 do break
		if r.active do cf(0, y, 3, 32, 0, tk.a500)
		ct(r.title, 24, y + 21, 13, r.active ? tk.ink : tk.ink2, r.active ? .Semibold : .Regular, rw - 48)
		if live do chit(.Chat_Row, r.index, {0, y, rw, 32}, act_of(.Row, r.index))
		y += 34
	}

	// the foot: downloads, and the palette
	dy := H - 64
	rule(24, dy - 16, rw - 48)
	ci(.Download, 24, dy + 2, 18, tk.ink2)
	if live do chit(.Downloads, 0, {16, dy - 4, 36, 34}, {op = .Toggle_Panel, n = int(Panel.Downloads)})
	n, _ := palette_by_name(settings().palette)
	pn := strings.to_upper(n == .Sanguine && theme.dark ? "Sanguine night" : palette_title(n), context.temp_allocator)
	pw := text_width(pn, 11, .Semibold)
	cf(rw - 24 - pw - 18, dy + 6, 10, 10, 0, tk.a500)
	ct(pn, rw - 24 - pw, dy + 16, 11, tk.ink2, .Semibold)
	if live do chit(.Chat_Util, 1, {rw - 24 - pw - 28, dy - 4, pw + 36, 34}, act_of(.Palette))
}

/// the one input: a field on a rule, the red square to send
@(private="file") draw_composer :: proc(x, cy, w, ch: f32, slim: bool, live: bool, dt: f32) {
	focused := live && ui.focus == .Start
	cf(x, cy, w, ch, 0, tk.card)
	cf(x, cy, w, 1, 0, tk.edge)
	cf(x, cy + ch - (focused ? 2 : 1), w, focused ? 2 : 1, 0, focused ? tk.gold : tk.edge)
	draft := live ? line_string(&ui.start) : ""
	tx := x + 20
	twd := w - 20 - ch
	if len(draft) == 0 {
		ct(slim ? "Type an address or a command" : (w < 460 ? "Ask Iris, or type /" : "Message Iris, or type / for commands"), tx, cy + ch / 2 + 6, slim ? 15 : 17, tk.ink3, max_w = twd)
	}
	if live {
		hit(id(.Start_Field), {tx - 16, cy, twd + 16, ch}, {}, .Text)
		draw_field(&ui.start, {tx, cy, twd, ch}, slim ? 15 : 17, "", dt)
	}
	bx := x + w - ch
	cf(bx, cy, ch, ch, 0, tk.a500)
	ci(.Send, bx + (ch - 20) / 2, cy + (ch - 20) / 2, 20, ON_RED)
	if live do chit(.Chat_Send, 0, {bx, cy, ch, ch}, act_of(.Send))
}

/// the commands, as small boxed words on the grid
@(private="file") draw_chips :: proc(x, y, w: f32, live: bool) {
	cx := x
	for cmd, i in COMMANDS {
		cname := strings.to_upper(cmd.name, context.temp_allocator)
		nw0 := text_width(cname, 11, .Semibold)
		full := 32 + nw0 + 8 + text_width(cmd.hint, 11.5) + 14
		showh := cx + full <= x + w
		cw := showh ? full : 32 + nw0 + 14
		if cx + cw > x + w do break
		ch_box(cx, y, cw, 30, 0, tk.paper, tk.edge)
		ci(cmd.icon, cx + 11, y + 7, 16, tk.a700)
		nw := ct(cname, cx + 32, y + 19, 11, tk.ink, .Semibold)
		if showh do ct(cmd.hint, cx + 32 + nw + 8, y + 19, 11.5, tk.ink3)
		if live do chit(.Chat_Chip, i, {cx, y, cw, 30}, act_of(.Chip, i))
		cx += cw + 8
	}
}

@(private="file") draw_conversation :: proc(W, H: f32, c: ^Chat, g: Grid, mx, mw, right: f32, t, dt: f32, live: bool) {
	zone_bottom := H - 150
	if len(c.msgs) == 0 {
		// the poster: words on the left columns, the portrait on the right
		x := gx(g, 0)
		tw := min(gw(g, 4), right - x - 40)
		y := H * 0.09
		ct("ΙΡΙΣ  ΑΓΓΕΛΟΣ", x, y, 11, tk.gold, .Semibold)
		ct("Where to?", x - 3, y + 72, 72, tk.ink, .Bold)
		draw_meander(x, y + 100, min(tw, 240), 3.5, {tk.gold.r, tk.gold.g, tk.gold.b, 0.9})
		lines := wrap_text("Type an address, a command, or what you want to find. Iris carries it to the web.", 15, tw)
		for l, i in lines do ct(l, x, y + 156 + f32(i) * 22, 15, tk.ink2)
		// her, in characters: an 80 by 40 grid, as large as the space under the words allows
		top := y + 156 + f32(len(lines)) * 22 + 28
		avail := (H - 28 - 64 - 42) - 20 - top
		asc := ASCII
		size := min(avail / (ASCII_ROWS * 1.2), (right - x - 24) / (ASCII_COLS * 0.602))
		if size >= 5.5 {
			n := 0
			for row in strings.split_lines_iterator(&asc) {
				if len(row) > 0 do ct(row, x, top + size + f32(n) * size * 1.2, size, theme.dark ? tk.a700 : tk.ink, .Regular, -1, .Mono)
				n += 1
			}
		}
		draw_chips(x, H - 28 - 64 - 42, tw, live)
		draw_composer(x, H - 28 - 64, tw, 64, false, live, dt)
		return
	}
	col := Col{x = gx(g, 0), cx = gx(g, 2), w = min(gw(g, 6), mw - 2 * MARGIN - 2 * (g.cw + GUTTER))}
	total := conversation(c, col, 0, false, t, false)
	view := zone_bottom - TOP_H
	if live {
		chat_ui.total = total
		chat_ui.viewport = view
		chat_ui.scroll = clamp(chat_ui.scroll, 0, max(0, total - view))
	}
	y0 := zone_bottom - total + (live ? chat_ui.scroll : 0)
	clip_push({mx, TOP_H + 1, mw, zone_bottom - TOP_H})
	conversation(c, col, y0, true, t, live)
	clip_pop()

	cy := H - 28 - COMPOSER_H
	ct("ASK", col.x, cy + COMPOSER_H / 2 + 4, 11, tk.ink3, .Semibold)
	draw_chips(col.cx, cy - 14 - 30, col.w, live)
	draw_composer(col.cx, cy, col.w, COMPOSER_H, false, live, dt)
}

@(private="file") draw_page_bubble :: proc(W, H: f32, page: ^Tab, mx, mw, dt: f32, live: bool) {
	x0, w0 := mx + 18, mw - 36
	// the header: where this tab is, and what it can do
	cf(x0, HEAD_Y, w0, HEAD_H, 0, tk.card)
	cf(x0, HEAD_Y, w0, 1, 0, tk.edge)
	by := HEAD_Y + 5
	button(.Back, {x0 + 8, by, 34, 34}, .Back, {op = .Back}, dt, page.can_back)
	button(.Forward, {x0 + 44, by, 34, 34}, .Forward, {op = .Forward}, dt, page.can_forward)
	button(.Reload, {x0 + 80, by, 34, 34}, page.loading ? .Stop : .Reload, {op = page.loading ? .Stop : .Reload}, dt)
	rx := x0 + w0 - 8
	button(.Chat_Util, {rx - 34, by, 34, 34}, .Close, act_of(.Close_Page), dt, n = 8)
	rx -= 36
	button(.Chat_Util, {rx - 34, by, 34, 34}, .Chat, act_of(.To_Chat), dt, n = 7)
	rx -= 36
	if downloads_active() > 0 || b.unseen_downloads > 0 || ui.panel == .Downloads {
		button(.Downloads, {rx - 34, by, 34, 34}, .Download, {op = .Toggle_Panel, n = int(Panel.Downloads)}, dt)
		rx -= 36
	}
	s := settings()
	host, _ := host_of(page.url, context.temp_allocator)
	on_here := s.shields && shields_on_for(host)
	button(.Shield, {rx - 34, by, 34, 34}, !s.shields ? .Shield_Off : on_here ? .Shield_On : .Shield, {op = .Toggle_Panel, n = int(Panel.Shields)}, dt, color = on_here ? INK : DIM)
	rx -= 36
	if page.article || page.reader {
		button(.Reader_Button, {rx - 34, by, 34, 34}, .Reader, {op = .Command, n = int(Command.Reader)}, dt, color = page.reader ? ACCENT : DIM)
		rx -= 36
	}
	tx := x0 + 124
	if page.sandboxed {
		ci(.Warn, tx, HEAD_Y + 14, 16, WARN)
		tx += 22
	} else if tab_is_private(page) {
		ci(.Mask, tx, HEAD_Y + 14, 16, tk.ink2)
		tx += 22
	} else if k, has := container_get(page.container); has {
		cf(tx, HEAD_Y + 17, 9, 9, 0, space_color(k.color))
		tx += 20
	}
	tmax := rx - tx - 8
	title := len(page.title) > 0 ? page.title : display_url(page.url, context.temp_allocator)
	ct(title, tx, HEAD_Y + 20, 13.5, tk.ink, .Semibold, tmax)
	ct(strings.to_upper(host, context.temp_allocator), tx, HEAD_Y + 36, 10.5, tk.ink3, .Medium, tmax)
	if page.loading {
		pw := w0 * f32(max(0.08, page.progress))
		cf(x0, HEAD_Y + HEAD_H - 2, pw, 2, 0, tk.a500)
	}
	// the page is drawn by the scene, in its own rectangle
	p := shell_page_rect(W, H)
	cf(p.x - 1, p.y - 1, p.z + 2, 1, 0, tk.edge)
	cf(p.x - 1, p.y + p.w, p.z + 2, 1, 0, tk.edge)
	cf(p.x - 1, p.y, 1, p.w, 0, tk.edge)
	cf(p.x + p.z, p.y, 1, p.w, 0, tk.edge)
	// the composer, slim, under the page
	draw_composer(x0, H - 18 - SLIM_H, w0, SLIM_H, true, live, dt)
}

// ---------------------------------------------------------------- a sample, for the render check

chat_demo :: proc() -> (ch: Chat, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab) {
	append(&ch.msgs, Chat_Msg{kind = .Day, text = "NOV 29"})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "/searchyoutube RAG explained in 7 minutes"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of({.Search, "Search YouTube", "RAG explained in 7 minutes", "", .Done})})
	append(&ch.msgs, Chat_Msg{kind = .Said, text = "Here is the results page. Open it over this chat in a peek, or in this tab."})
	append(&ch.msgs, Chat_Msg{kind = .Result, result = {thumb = "RAG explained in 7 minutes", title = "RAG explained in 7 minutes", source = "youtube.com", blurb = "The YouTube results for your search."}})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "open odin-lang.org"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of({.Globe, "Open the page", "odin-lang.org", "", .Done}, {.Reader, "Read the page", "reading the title and text", "", .Running}, {.Eye, "Write the summary", "with the sources it used", "", .Pending})})
	pp := make([]Rail_Pin, 4)
	pp[0] = {name = "Home", color = tk.a500, tabs = 3, active = true}
	pp[1] = {name = "Work", color = space_colors()[3], tabs = 2}
	pp[2] = {name = "Study", color = space_colors()[1], tabs = 1}
	pp[3] = {name = "Private", private = true}
	rr := make([]Rail_Chat, 3)
	rr[0] = {2, "RAG explained in 7 minutes", "now", true}
	rr[1] = {1, "Flights to Madrid", "", false}
	rr[2] = {0, "odin-lang.org", "", false}
	tt := make([]Rail_Tab, 3)
	tt[0] = {id = 1, title = "Odin Programming Language", has_color = false, active = true}
	tt[1] = {id = 2, title = "Pull requests", has_color = true, color = space_colors()[3]}
	tt[2] = {id = 3, title = "New tab"}
	return ch, pp, rr, tt
}
