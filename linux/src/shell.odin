// The window of Iris: no tab strip and no address bar. A rail on the left
// (spaces, tabs, chats), and on the right the conversation, or a page in a
// bubble of its own: a small header (back, forward, reload, the shield) and
// the page under it. The one input is the composer at the bottom: what you
// type there is run by command.odin, a command, an address or words.
//
// The design is paper: one accent hue makes the ground, the ink and every
// step (tokens.odin); cards are drawn with an ink outline and a hard
// offset shadow in a lighter step, never a soft glow.
package iris

import "core:fmt"
import "core:math"
import "core:strings"

RAIL_W :: f32(264)
TOP_H :: f32(56)
COMPOSER_H :: f32(60)
SLIM_H :: f32(52)
HEAD_Y :: f32(60)
HEAD_H :: f32(44)
NODE_H :: f32(62)
NODE_GAP :: f32(22)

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

// ---------------------------------------------------------------- small drawing

@(private="file") cf :: proc(x, y, w, h, r: f32, top: [4]f32, bottom: Maybe([4]f32) = nil, soft: f32 = 0) {
	draw_fill(x, y, w, h, r, top, bottom, soft)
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

/// a card as drawn on paper: an outline in ink, a hard shadow in a lighter step
@(private="file") ch_card :: proc(x, y, w, h, r: f32, fill_c: [4]f32, shadow: [4]f32, off: f32 = 3) {
	if off > 0 do cf(x + off, y + off, w, h, r, shadow)
	cf(x, y, w, h, r, tk.edge)
	cf(x + 1.5, y + 1.5, w - 3, h - 3, max(r - 1.5, 0), fill_c)
}

/// a thin outline, no shadow
@(private="file") ch_box :: proc(x, y, w, h, r: f32, fill_c, line_c: [4]f32) {
	cf(x, y, w, h, r, line_c)
	cf(x + 1, y + 1, w - 2, h - 2, max(r - 1, 0), fill_c)
}

@(private="file") ch_disc :: proc(cx, cy, d: f32, c: [4]f32) {
	cf(cx - d / 2, cy - d / 2, d, d, d / 2, c)
}

/// Iris's mark: the iris of an eye, a disc in the accent round a dark pupil,
/// with a catch of light
@(private="file") ch_mark :: proc(x, y, d: f32) {
	ch_disc(x + d / 2, y + d / 2, d, tk.edge)
	ch_disc(x + d / 2, y + d / 2, d - 3, tk.a500)
	ch_disc(x + d / 2, y + d / 2, d * 0.62, tk.a700)
	ch_disc(x + d / 2, y + d / 2, d * 0.30, hex(0x0B0708))
	ch_disc(x + d * 0.40, y + d * 0.38, d * 0.13, tk.gold)
}

// Iris herself: a pen drawing made by code (tools/art/iris.py), built into the
// binary as raw pixels and drawn as a plate on the empty chat.
@(private="file") HERO_BGRA := #load("../resources/iris-hero.bgra")
HERO_W :: 560
HERO_H :: 700
@(private="file") hero_tex: Texture

@(private="file") draw_hero :: proc(x, y, w: f32) {
	if len(HERO_BGRA) < HERO_W * HERO_H * 4 do return
	if hero_tex.id == 0 do texture_upload(&hero_tex, raw_data(HERO_BGRA), HERO_W, HERO_H, HERO_W * 4)
	h := w * HERO_H / HERO_W
	cf(x + 6, y + 6, w, h, 6, tk.a300)
	cf(x - 1.5, y - 1.5, w + 3, h + 3, 7, tk.edge)
	draw_texture(hero_tex, x, y, w, h, 5)
}

/// a loading mark: the rainbow, drawn in three arcs that sweep round and
/// are rubbed out again (the same three colours as the plate)
@(private="file") draw_arcs :: proc(cx, cy, r, t: f32) {
	cols := [3][4]f32{tk.a500, tk.gold, tk.a700}
	for k in 0 ..< 3 {
		rr := r - f32(k) * 3.4
		phase := math.mod(t * 0.9 + f32(k) * 0.16, 1.0)
		// out and back: the arc grows from its start, then its start catches up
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
			d := f32(2.6) - f32(k) * 0.2
			ch_disc(cx + rr * math.cos(ang), cy + rr * math.sin(ang), d, cols[k])
		}
	}
}

/// a line of text in which a leading /command is the accent's dark
@(private="file") ch_rich :: proc(line: string, x, y, size: f32) {
	if strings.has_prefix(line, "/") {
		sp := strings.index_byte(line, ' ')
		if sp < 0 {
			ct(line, x, y, size, tk.a700, .Semibold)
			return
		}
		w := ct(line[:sp], x, y, size, tk.a700, .Semibold)
		ct(line[sp:], x + w, y, size, tk.ink)
		return
	}
	ct(line, x, y, size, tk.ink)
}

// ---------------------------------------------------------------- blocks of the conversation
// Each takes the column and the y it starts at, and returns its height;
// with draw = false it only measures.

Col :: struct { x, w: f32 }

@(private="file") block_day :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	if draw {
		w := text_width(m.text, 12, .Semibold)
		mid := c.x + c.w / 2
		cf(c.x, y + 9, mid - w / 2 - 14 - c.x, 1, 0, tk.line)
		cf(mid + w / 2 + 14, y + 9, c.x + c.w - (mid + w / 2 + 14), 1, 0, tk.line)
		ct(m.text, mid - w / 2, y + 14, 12, tk.ink3, .Semibold)
	}
	return 20
}

@(private="file") block_user :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	max_w := min(c.w * 0.74, 500)
	lines := wrap_text(m.text, 15, max_w - 36)
	lw: f32
	for l in lines do lw = max(lw, text_width(l, 15, .Semibold))
	bw := lw + 36
	bh := f32(len(lines)) * 22 + 22
	if draw {
		x := c.x + c.w - bw
		ch_card(x, y, bw, bh, 12, tk.a200, tk.a300, 0)
		for l, i in lines do ch_rich(l, x + 18, y + 11 + f32(i) * 22 + 16, 15)
	}
	return bh
}

@(private="file") block_said :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, avatar: bool) -> f32 {
	x := c.x + 44
	lines := wrap_text(m.text, 20, min(c.w - 44, 560), fam = .Serif)
	if draw {
		if avatar do ch_mark(c.x, y, 30)
		for l, i in lines do ct(l, x, y + 20 + f32(i) * 28, 20, tk.ink, fam = .Serif)
	}
	return max(f32(len(lines)) * 28, 30)
}

@(private="file") node_icon_tile :: proc(n: Chat_Node, x, y: f32) {
	tile, glyph := tk.a100, tk.a700
	switch n.state {
	case .Running: tile = tk.a200
	case .Pending: tile, glyph = tk.paper, tk.ink3
	case .Failed: tile, glyph = mix(tk.card, tk.coral, 0.22), tk.coral
	case .Done:
	}
	ch_box(x, y, 40, 40, 9, tile, tk.line)
	ci(n.icon, x + 10, y + 10, 20, glyph)
}

@(private="file") block_nodes :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, avatar: bool, t: f32) -> f32 {
	n := len(m.nodes)
	if n == 0 do return 0
	h := f32(n) * NODE_H + f32(n - 1) * NODE_GAP
	if !draw do return h
	x := c.x + 44
	w := min(c.w - 44, 520)
	if avatar do ch_mark(c.x, y + 16, 30)
	line := tk.edge
	for nd, i in m.nodes {
		ny := y + f32(i) * (NODE_H + NODE_GAP)
		fillc := nd.state == .Pending ? tk.paper : tk.card
		ch_card(x, ny, w, NODE_H, 12, fillc, tk.a200, nd.state == .Pending ? 0 : 3)
		node_icon_tile(nd, x + 12, ny + 11)
		right := x + w - 52
		ct(nd.title, x + 66, ny + 27, 14.5, nd.state == .Pending ? tk.ink2 : tk.ink, .Semibold, right - (x + 66) - 8)
		ct(nd.detail, x + 66, ny + 46, 12.5, tk.ink2, max_w = right - (x + 66) - 8)
		if len(nd.meta) > 0 {
			mw := text_width(nd.meta, 12)
			ct(nd.meta, right - mw, ny + 36, 12, tk.ink3)
		}
		sx, sy := x + w - 30, ny + NODE_H / 2
		switch nd.state {
		case .Done:
			ch_disc(sx, sy, 20, tk.a500)
			ci(.Check, sx - 6, sy - 6, 12, WHITE)
		case .Running:
			ch_disc(sx, sy, 22, tk.a100)
			draw_arcs(sx, sy + 3, 8, t)
		case .Pending:
			ch_disc(sx, sy, 20, tk.ink3)
			ch_disc(sx, sy, 17, fillc)
		case .Failed:
			ch_disc(sx, sy, 20, tk.coral)
			ci(.Close, sx - 6, sy - 6, 12, WHITE)
		}
		// the line to the next node, with a port at each end
		px := x + 32
		if i > 0 {
			cf(px - 1, ny - NODE_GAP + 5, 2, NODE_GAP - 8, 0, line)
			ch_disc(px, ny, 9, line)
			ch_disc(px, ny, 5, tk.card)
		}
		if i < n - 1 {
			ch_disc(px, ny + NODE_H, 9, line)
			ch_disc(px, ny + NODE_H, 5, tk.card)
		}
	}
	return h
}

RESULT_THUMB_H :: f32(140)

@(private="file") block_result :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, live: bool) -> f32 {
	x := c.x + 44
	w := min(c.w - 44, 520)
	blurb := wrap_text(m.result.blurb, 13, w - 32)
	nb := min(len(blurb), 2)
	h := 14 + RESULT_THUMB_H + 16 + 28 + 22 + f32(nb) * 20 + 16 + 40 + 16
	if !draw do return h
	ch_card(x, y, w, h, 14, tk.card, tk.a300, 4)
	// the plate: the words of the search on graph paper, and a play button
	tx, ty, tw := x + 14, y + 14, w - 28
	cf(tx, ty, tw, RESULT_THUMB_H, 8, tk.a200)
	draw_dots(tx, ty, tw, RESULT_THUMB_H, 14, 0.9, {tk.ink.r, tk.ink.g, tk.ink.b, 0.22})
	cf(tx, ty, tw, 1.5, 0, tk.edge)
	cf(tx, ty + RESULT_THUMB_H - 1.5, tw, 1.5, 0, tk.edge)
	clip_push({tx, ty, tw, RESULT_THUMB_H})
	ct(m.result.thumb, tx + 18, ty + RESULT_THUMB_H - 22, 30, tk.ink, max_w = tw - 110, fam = .Serif)
	clip_pop()
	ch_disc(tx + tw - 46, ty + RESULT_THUMB_H / 2, 50, tk.ink)
	ci(.Play, tx + tw - 46 - 10, ty + RESULT_THUMB_H / 2 - 10, 20, tk.card)
	if live do chit(.Chat_Peek, 0, {tx, ty, tw, RESULT_THUMB_H}, act_of(.Peek, 0, m.result.url))
	cy := ty + RESULT_THUMB_H + 16
	ct(m.result.title, tx + 2, cy + 22, 22, tk.ink, max_w = tw - 4, fam = .Serif)
	ct(m.result.source, tx + 2, cy + 44, 13, tk.ink2, .Medium, tw - 4)
	for l, i in blurb[:nb] do ct(l, tx + 2, cy + 66 + f32(i) * 20, 13, tk.ink2)
	by := cy + 22 + 22 + f32(nb) * 20 + 14
	l1 := "Open in peek"
	w1 := text_width(l1, 13.5, .Semibold) + 52
	ch_card(tx, by, w1, 40, 10, tk.a500, tk.a300, 0)
	ci(.Open, tx + 16, by + 12, 16, WHITE)
	ct(l1, tx + 38, by + 25, 13.5, WHITE, .Semibold)
	if live do chit(.Chat_Peek, 1, {tx, by, w1, 40}, act_of(.Peek, 0, m.result.url))
	l2 := "Open in this tab"
	w2 := text_width(l2, 13.5, .Semibold) + 52
	ch_card(tx + w1 + 10, by, w2, 40, 10, tk.card, tk.a300, 0)
	ci(.Globe, tx + w1 + 10 + 16, by + 12, 16, tk.a700)
	ct(l2, tx + w1 + 10 + 38, by + 25, 13.5, tk.ink, .Semibold)
	if live do chit(.Chat_Open, 0, {tx + w1 + 10, by, w2, 40}, act_of(.Open_Tab, 0, m.result.url))
	return h
}

/// every block, from y; returns the total height. With draw = false only measures.
@(private="file") conversation :: proc(c: ^Chat, col: Col, y0: f32, draw: bool, t: f32, live: bool) -> f32 {
	y := y0
	prev: Msg_Kind = .Day
	for m, i in c.msgs {
		avatar := i == 0 || prev == .User || prev == .Day
		h: f32
		switch m.kind {
		case .Day: h = block_day(m, col, y, draw)
		case .User: h = block_user(m, col, y, draw)
		case .Said: h = block_said(m, col, y, draw, avatar)
		case .Nodes: h = block_nodes(m, col, y, draw, avatar && prev != .Said, t)
		case .Result: h = block_result(m, col, y, draw, live)
		}
		y += h + (m.kind == .User || prev == .User ? 24 : 16)
		prev = m.kind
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
		append(&out, Rail_Pin{id = k.id, name = k.name, color = parse_color(k.color), tabs = count(k.id), private = k.icon == "private", active = cur == k.id})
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
			r.color, r.has_color = parse_color(k.color), true
		}
		r.private = tab_is_private(t)
		append(&out, r)
	}
	return out[:]
}

@(private="file") label :: proc(text: string, x, y: f32) {
	ct(text, x, y, 11.5, tk.ink3, .Bold)
}

// ---------------------------------------------------------------- the screen

/// the window: its rail, its top, and the chat or the page's bubble. live: it
/// takes clicks and the composer's keys; not live, it is only drawn (the check)
draw_shell :: proc(W, H: f32, c: ^Chat, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, container: string, t: f32, dt: f32, live := true, page: ^Tab = nil) {
	rail := W >= 820
	rw := shell_rail_w(W)
	front_chat := page == nil
	if live do chat_ui.card = front_chat ? [4]f32{0, 0, W, H} : [4]f32{}

	// the ground, under everything the chrome draws (a page's own place stays clear)
	if front_chat {
		cf(0, 0, W, H, 0, tk.paper)
		draw_grain(rw, 0, W - rw, H, tokens_dark ? 0.10 : 0.075)
	}

	if rail do draw_rail(W, H, rw, pins, rows, tabs, live, dt)

	// ---- the top: the chat's title and the window's own buttons
	mx := rw
	mw := W - rw
	own := live && !b.win.server_frame
	if live do hit(id(.Drag), {mx, 0, mw, TOP_H})
	title := chat_title(c)
	ct(title, mx + 40, 40, 26, tk.ink, max_w = mw - 340, fam = .Serif)
	tw := min(text_width(title, 26, fam = .Serif), mw - 340)
	px := mx + 40 + tw + 16
	cname := "Home"
	cdot := tk.a500
	if k, has := container_get(container); has {
		cname = k.name
		cdot = parse_color(k.color)
	}
	pw := text_width(cname, 12.5, .Semibold) + 36
	ch_box(px, 21, pw, 26, 7, tk.card, tk.line)
	ch_disc(px + 15, 34, 9, cdot)
	ct(cname, px + 26, 39, 12.5, tk.ink2, .Semibold)
	if own {
		ic := [3]Icon{.Min, b.win.maximized ? .Restore : .Max, .Close}
		ops := [3]Op{.Minimize, .Maximize, .Close_Window}
		ks := [3]Wid{.Frame_Min, .Frame_Max, .Frame_Close}
		for i in 0 ..< 3 do button(ks[i], {W - 12 - f32(3 - i) * 34, 12, 30, 30}, ic[i], {op = ops[i]}, dt)
	}

	if front_chat {
		draw_conversation(W, H, c, mx, mw, t, dt, live)
	} else {
		draw_page_bubble(W, H, page, mx, mw, dt, live)
	}
}

@(private="file") draw_rail :: proc(W, H, rw: f32, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, live: bool, dt: f32) {
	cf(0, 0, rw, H, 0, tk.rail)
	draw_grain(0, 0, rw, H, tokens_dark ? 0.10 : 0.07)
	cf(rw - 1.5, 0, 1.5, H, 0, tk.edge)
	if live do hit(id(.Drag), {0, 0, rw, 64})
	ch_mark(22, 18, 34)
	ct("Iris", 66, 46, 31, tk.ink, fam = .Serif)
	ch_box(16, 70, rw - 32, 38, 9, tk.card, tk.line)
	ci(.Search, 30, 80, 18, tk.ink3)
	ct("Search or command", 56, 94, 13.5, tk.ink3, max_w = rw - 56 - 78)
	kw := text_width("Ctrl K", 11, .Semibold) + 14
	ch_box(rw - 16 - 10 - kw, 79, kw, 20, 5, tk.a100, tk.a300)
	ct("Ctrl K", rw - 16 - 10 - kw + 7, 93, 11, tk.a700, .Semibold)
	if live do chit(.Chat_Search, 0, {16, 70, rw - 32, 38}, act_of(.Search))

	// the shelf at the foot is fixed; the three lists share what is above it
	foot := H - 112
	y := f32(130)
	label("SPACES", 22, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Space, 0, {rw - 48, y - 20, 34, 28}, act_of(.New_Space))
	y += 10
	for p, i in pins {
		if i >= 5 do break
		if p.active do ch_box(12, y, rw - 24, 32, 8, tk.a100, tk.a300)
		if p.private {
			ci(.Mask, 24, y + 8, 17, tk.ink2)
		} else {
			ch_disc(32, y + 16, 11, p.color)
		}
		ct(p.name, 50, y + 21, 13.5, tk.ink, p.active ? .Semibold : .Medium, rw - 50 - 46)
		if p.tabs > 0 {
			s := fmt.tprintf("%d", p.tabs)
			ct(s, rw - 24 - text_width(s, 12, .Semibold), y + 21, 12, p.active ? tk.a700 : tk.ink3, .Semibold)
		}
		if live do chit(.Chat_Pin, i, {12, y, rw - 24, 32}, act_of(.Pin, i, p.id))
		y += 34
	}
	chat_ui.anchor = {rw - 24, y, 0, 0}
	ci(.Plus, 24, y + 8, 16, tk.a700)
	ct("New space", 50, y + 21, 13.5, tk.a700, .Semibold)
	if live do chit(.Chat_New_Space, 1, {12, y, rw - 24, 32}, act_of(.New_Space))
	y += 44

	room := foot - y - 40
	n_tabs := min(len(tabs), max(1, int(room * 0.5 / 30)))
	label("TABS", 22, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Chat, 1, {rw - 48, y - 20, 34, 28}, act_of(.New_Tab))
	y += 10
	for tb, i in tabs {
		if i >= n_tabs {
			ct(fmt.tprintf("and %d more", len(tabs) - n_tabs), 26, y + 16, 12, tk.ink3)
			y += 26
			break
		}
		hv := live && (ui.hot == id(.Chat_Tab, tb.id) || ui.hot == id(.Chat_Tab_Close, tb.id))
		if tb.active do ch_box(12, y, rw - 24, 28, 7, tk.card, tk.edge)
		else if hv do cf(12, y, rw - 24, 28, 7, tk.a50)
		if tb.private {
			ci(.Mask, 22, y + 6, 16, tk.ink2)
		} else if tb.has_color {
			ch_disc(30, y + 14, 9, tb.color)
		} else {
			ch_disc(30, y + 14, 9, tk.ink3)
		}
		show_x := tb.active || hv
		ct(tb.title, 44, y + 19, 13, tb.active ? tk.ink : tk.ink2, tb.active ? .Semibold : .Regular, rw - 44 - (show_x ? 40 : 18))
		if live {
			chit(.Chat_Tab, tb.id, {12, y, rw - 24, 28}, act_of(.Tab, tb.id))
			if show_x {
				ci(.Close, rw - 36, y + 8, 12, hv && ui.hot == id(.Chat_Tab_Close, tb.id) ? tk.ink : tk.ink3)
				chit(.Chat_Tab_Close, tb.id, {rw - 42, y + 2, 26, 24}, {op = .Close_Tab, n = tb.id})
			}
		}
		y += 30
	}
	y += 14
	label("CHATS", 22, y)
	ci(.Plus, rw - 38, y - 12, 14, tk.a700)
	if live do chit(.Chat_New_Chat, 0, {rw - 48, y - 20, 34, 28}, act_of(.New_Chat))
	y += 10
	for r in rows {
		if y + 40 > foot - 6 do break
		if r.active do ch_box(12, y, rw - 24, 36, 8, tk.card, tk.edge)
		ct(r.title, 26, y + 23, 13, tk.ink, r.active ? .Semibold : .Regular, rw - 64)
		if live do chit(.Chat_Row, r.index, {12, y, rw - 24, 36}, act_of(.Row, r.index))
		y += 38
	}

	// the foot: what has been downloaded, and the paper
	dy := H - 96
	cf(16, dy - 10, rw - 32, 1.5, 0, tk.line)
	ch_box(16, dy, 46, 36, 8, tk.card, tk.line)
	ci(.Download, 16 + 14, dy + 9, 18, tk.ink2)
	if live do chit(.Downloads, 0, {16, dy, 46, 36}, {op = .Toggle_Panel, n = int(Panel.Downloads)})
	n, _ := palette_by_name(settings().palette)
	pbx := f32(70)
	ch_box(pbx, dy, rw - 16 - pbx, 36, 8, tk.card, tk.line)
	ch_disc(pbx + 20, dy + 18, 16, tk.a500)
	ct(palette_title(n), pbx + 38, dy + 23, 13, tk.ink, .Medium)
	ct("paper", rw - 16 - 12 - text_width("paper", 12), dy + 23, 12, tk.ink3)
	if live do chit(.Chat_Util, 1, {pbx, dy, rw - 16 - pbx, 36}, act_of(.Palette))
	ct("Commands run without a model.", 22, H - 36, 11.5, tk.ink3)
}

@(private="file") draw_composer :: proc(col: Col, cy, ch: f32, slim: bool, live: bool, dt: f32) {
	focused := live && ui.focus == .Start
	r := slim ? f32(12) : f32(16)
	ch_card(col.x, cy, col.w, ch, r, tk.card, focused ? tk.gold : tk.a300, 3)
	draft := live ? line_string(&ui.start) : ""
	tx := col.x + 22
	twd := col.w - 22 - 76
	if len(draft) == 0 {
		if slim {
			ct("Type an address or a command", tx, cy + ch / 2 + 6, 15, tk.ink3, max_w = twd)
		} else {
			ct("Message Iris, or type / for commands", tx, cy + ch / 2 + 7, 20, tk.ink3, max_w = twd, fam = .Serif)
		}
	}
	if live {
		// the start field's own: its keys, selection and cursor
		hit(id(.Start_Field), {tx - 50, cy, twd + 70, ch}, {}, .Text)
		draw_field(&ui.start, {tx, cy, twd, ch}, 16, "", dt)
	}
	bs := slim ? f32(36) : f32(40)
	bx := col.x + col.w - bs - 10
	by := cy + (ch - bs) / 2
	ch_card(bx, by, bs, bs, 9, tk.a500, tk.a500, 0)
	ci(.Send, bx + (bs - 20) / 2, by + (bs - 20) / 2, 20, WHITE)
	if live do chit(.Chat_Send, 0, {bx - 4, by - 4, bs + 8, bs + 8}, act_of(.Send))
}

@(private="file") draw_conversation :: proc(W, H: f32, c: ^Chat, mx, mw, t, dt: f32, live: bool) {
	draw_dots(mx, TOP_H, mw, H - TOP_H, 24, 1.1, {tk.ink.r, tk.ink.g, tk.ink.b, tokens_dark ? 0.12 : 0.14})
	col := Col{x = mx + (mw - min(760, mw - 80)) / 2, w = min(760, mw - 80)}
	zone_bottom := H - 150
	if len(c.msgs) == 0 {
		wide := col.w >= 640
		pw := wide ? f32(236) : min(col.w * 0.5, 190)
		ph := pw * HERO_H / HERO_W
		if wide {
			px := col.x + 8
			py := TOP_H + (zone_bottom - TOP_H - ph) / 2
			draw_hero(px, py, pw)
			tx := px + pw + 44
			ct("Where to?", tx, py + 118, 64, tk.ink, fam = .Hand)
			ct("Type an address, a command,", tx, py + 164, 16, tk.ink2)
			ct("or what you want to find.", tx, py + 186, 16, tk.ink2)
			cf(tx, py + 214, 46, 3, 1.5, tk.gold)
			ct("Iris carries your message to the web.", tx, py + 244, 13, tk.ink3, fam = .Serif)
		} else {
			px := col.x + (col.w - pw) / 2
			py := TOP_H + 16
			draw_hero(px, py, pw)
			w1 := text_width("Where to?", 48, fam = .Hand)
			ct("Where to?", col.x + (col.w - w1) / 2, py + ph + 56, 48, tk.ink, fam = .Hand)
		}
	} else {
		total := conversation(c, col, 0, false, t, false)
		view := zone_bottom - TOP_H
		if live {
			chat_ui.total = total
			chat_ui.viewport = view
			chat_ui.scroll = clamp(chat_ui.scroll, 0, max(0, total - view))
		}
		y0 := zone_bottom - total + (live ? chat_ui.scroll : 0)
		clip_push({mx, TOP_H, mw, zone_bottom - TOP_H + 8})
		conversation(c, col, y0, true, t, live)
		clip_pop()
		// the conversation goes under the top edge
		cf(mx, TOP_H, mw, 24, 0, tk.paper, {tk.paper.r, tk.paper.g, tk.paper.b, 0})
	}

	cy := H - 28 - COMPOSER_H
	chip_y := cy - 14 - 34
	cx := col.x
	for cmd, i in COMMANDS {
		nw0 := text_width(cmd.name, 12.5, .Semibold)
		full := 36 + nw0 + 10 + text_width(cmd.hint, 12) + 14
		showh := cx + full <= col.x + col.w
		cw := showh ? full : 36 + nw0 + 14
		if cx + cw > col.x + col.w do break
		ch_box(cx, chip_y, cw, 34, 8, tk.card, tk.edge)
		ci(cmd.icon, cx + 13, chip_y + 9, 16, tk.a700)
		nw := ct(cmd.name, cx + 36, chip_y + 22, 12.5, tk.ink, .Semibold)
		if showh do ct(cmd.hint, cx + 36 + nw + 10, chip_y + 22, 12, tk.ink3)
		if live do chit(.Chat_Chip, i, {cx, chip_y, cw, 34}, act_of(.Chip, i))
		cx += cw + 10
	}
	draw_composer(col, cy, COMPOSER_H, false, live, dt)
}

@(private="file") draw_page_bubble :: proc(W, H: f32, page: ^Tab, mx, mw, dt: f32, live: bool) {
	x0, w0 := mx + 18, mw - 36
	// the header: where this tab is, and what it can do
	ch_card(x0, HEAD_Y, w0, HEAD_H, 12, tk.card, tk.a300, 3)
	by := HEAD_Y + 5
	hv := live
	button(.Back, {x0 + 8, by, 34, 34}, .Back, {op = .Back}, dt, page.can_back)
	button(.Forward, {x0 + 44, by, 34, 34}, .Forward, {op = .Forward}, dt, page.can_forward)
	button(.Reload, {x0 + 80, by, 34, 34}, page.loading ? .Stop : .Reload, {op = page.loading ? .Stop : .Reload}, dt)
	// from the right: close this tab, back to the chat, downloads, the shield, the reader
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
	// the tab's name and address
	tx := x0 + 124
	if page.sandboxed {
		ci(.Warn, tx, HEAD_Y + 14, 16, WARN)
		tx += 22
	} else if tab_is_private(page) {
		ci(.Mask, tx, HEAD_Y + 14, 16, tk.ink2)
		tx += 22
	} else if k, has := container_get(page.container); has {
		ch_disc(tx + 6, HEAD_Y + 22, 11, parse_color(k.color))
		tx += 20
	}
	tmax := rx - tx - 8
	title := len(page.title) > 0 ? page.title : display_url(page.url, context.temp_allocator)
	ct(title, tx, HEAD_Y + 20, 13.5, tk.ink, .Semibold, tmax)
	ct(host, tx, HEAD_Y + 36, 11.5, tk.ink3, max_w = tmax)
	if page.loading {
		pw := (w0 - 28) * f32(max(0.08, page.progress))
		cf(x0 + 14, HEAD_Y + HEAD_H - 5, pw, 2.5, 1, tk.gold)
	}
	// the page is drawn by the scene, in its own rectangle; its frame
	p := shell_page_rect(W, H)
	cf(p.x - 1.5, p.y - 1.5, p.z + 3, 1.5, 0, tk.edge)
	cf(p.x - 1.5, p.y + p.w, p.z + 3, 1.5, 0, tk.edge)
	cf(p.x - 1.5, p.y, 1.5, p.w, 0, tk.edge)
	cf(p.x + p.z, p.y, 1.5, p.w, 0, tk.edge)
	cf(p.x + 4, p.y + p.w + 1.5, p.z, 4, 0, tk.a300)
	_ = hv

	// the composer, slim, under the page
	col := Col{x = x0, w = w0}
	draw_composer(col, H - 18 - SLIM_H, SLIM_H, true, live, dt)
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
	pp[1] = {name = "Work", color = hex(0xC0485A), tabs = 2}
	pp[2] = {name = "Study", color = hex(0x2E8B7A), tabs = 1}
	pp[3] = {name = "Private", private = true}
	rr := make([]Rail_Chat, 3)
	rr[0] = {2, "RAG explained in 7 minutes", "now", true}
	rr[1] = {1, "Flights to Madrid", "", false}
	rr[2] = {0, "odin-lang.org", "", false}
	tt := make([]Rail_Tab, 3)
	tt[0] = {id = 1, title = "Odin Programming Language", has_color = false, active = true}
	tt[1] = {id = 2, title = "Pull requests", has_color = true, color = hex(0xC0485A)}
	tt[2] = {id = 3, title = "New tab"}
	return ch, pp, rr, tt
}
