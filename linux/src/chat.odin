// The chat: Iris's front door, and the page a new tab opens on. A
// conversation on a dotted canvas (the grid of a flow editor): what you
// type goes on the right, what Iris does comes back as a chain of nodes,
// small cards joined by a line, and what it found as a card you can open
// in a peek. On the left, your containers (spaces) and your chats.
// Pure Odin, drawn by Iris's own renderer with the paper design
// (tokens.odin). The words are run by code (command.odin); no model is
// needed for anything here.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import plat "../plat"

Node_State :: enum u8 { Pending, Running, Done, Failed }

/// one step of what Iris did: an icon, what it is doing, with what, how long
Chat_Node :: struct {
	icon:   Icon,
	title:  string,
	detail: string,
	meta:   string,
	state:  Node_State,
}

/// something found, shown as a card
Result_Card :: struct {
	thumb:  string, // the words on its picture
	title:  string,
	source: string,
	blurb:  string,
	url:    string,
}

Msg_Kind :: enum u8 { Day, User, Said, Nodes, Result }

Chat_Msg :: struct {
	kind:   Msg_Kind,
	text:   string,
	nodes:  []Chat_Node,
	result: Result_Card,
}

/// a conversation; kept in chats.json
Chat :: struct {
	msgs: [dynamic]Chat_Msg,
}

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

RAIL_W :: f32(264)
TOP_H :: f32(68)
COMPOSER_H :: f32(60)
NODE_H :: f32(62)
NODE_GAP :: f32(22)

// ---------------------------------------------------------------- what is kept

Chats_File :: struct {
	cur:   int,
	chats: [dynamic]Chat,
}

chats: Chats_File
chats_loaded: bool

/// what the view keeps between frames
chat_ui: struct {
	scroll:   f32, // logical pixels the conversation is moved down from its bottom
	total:    f32, // the conversation's height, from the last frame
	viewport: f32,
	anchor:   [4]f32, // where "New space" is, for its panel
	card:     [4]f32, // the chat's place in the window
}

chat_load :: proc() {
	if chats_loaded do return
	chats_loaded = true
	if data, ok := read_file(data_path("chats.json")); ok {
		defer delete(data)
		if json.unmarshal(data, &chats) != nil do chats = {}
	}
	if len(chats.chats) == 0 do append(&chats.chats, Chat{})
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
}

chat_save :: proc() {
	// only the last 40 chats and 200 messages each are kept
	for len(chats.chats) > 40 do ordered_remove(&chats.chats, 0)
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
	data, err := json.marshal(chats, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil do return
	write_file(data_path("chats.json"), data)
}

chat_cur :: proc() -> ^Chat {
	chat_load()
	return &chats.chats[chats.cur]
}

chat_title :: proc(c: ^Chat) -> string {
	for m in c.msgs do if m.kind == .User {
		t := m.text
		// the words after a command, if it had some
		if in_ := command_parse(t); (in_.kind == .Search || in_.kind == .Search_Youtube || in_.kind == .Agent) && len(in_.arg) > 0 do t = in_.arg
		if len(t) > 34 do t = fmt.tprintf("%s…", t[:34])
		return t
	}
	return "New chat"
}

@(private="file") MONTHS := [12]string{"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"}

@(private="file") today_label :: proc() -> string {
	y, m, d := time.date(time.now())
	_ = y
	return fmt.aprintf("%s %d", MONTHS[int(m) - 1], d)
}

@(private="file") push :: proc(c: ^Chat, m: Chat_Msg) { append(&c.msgs, m) }

@(private="file") say :: proc(c: ^Chat, text: string) {
	push(c, {kind = .Said, text = strings.clone(text)})
}

@(private="file") nodes_of :: proc(n: ..Chat_Node) -> []Chat_Node {
	out := slice.clone(n)
	for &x in out {
		x.title = strings.clone(x.title)
		x.detail = strings.clone(x.detail)
		x.meta = strings.clone(x.meta)
	}
	return out
}

@(private="file") youtube_url :: proc(q: string) -> string {
	return strings.concatenate({"https://www.youtube.com/results?search_query=", escape(q, context.temp_allocator)})
}

@(private="file") short :: proc(s: string, n: int) -> string {
	return len(s) > n ? fmt.tprintf("%s…", s[:n]) : s
}

/// a line the user sent: parsed by code, run, and answered in the chat
chat_submit :: proc(text: string) {
	in_ := command_parse(text)
	if in_.kind == .Empty do return
	c := chat_cur()
	if len(c.msgs) == 0 do push(c, {kind = .Day, text = today_label()})
	push(c, {kind = .User, text = strings.clone(strings.trim_space(text))})
	chat_ui.scroll = 0
	url: string
	switch in_.kind {
	case .Open_Url:
		host, _ := host_of(in_.arg, context.temp_allocator)
		push(c, {kind = .Nodes, nodes = nodes_of({.Globe, "Open the page", len(host) > 0 ? host : in_.arg, "", .Done})})
		say(c, fmt.tprintf("Opening %s.", len(host) > 0 ? host : in_.arg))
		url = in_.arg
		chat_save()
		chrome_set_focus(false)
		browser_go(url)
		return
	case .Search_Youtube:
		if len(in_.arg) == 0 {
			say(c, "Add what to look for, like /searchyoutube lofi beats.")
			break
		}
		url = youtube_url(in_.arg)
		push(c, {kind = .Nodes, nodes = nodes_of({.Search, "Search YouTube", in_.arg, "", .Done})})
		say(c, "Here is the results page. Open it over this chat in a peek, or in this tab.")
		push(c, {kind = .Result, result = {thumb = short(in_.arg, 22), title = short(in_.arg, 60), source = "youtube.com", blurb = "The YouTube results for your search.", url = strings.clone(url)}})
	case .Search, .Free:
		if len(in_.arg) == 0 {
			say(c, "Add what to look for, like /search rust borrow checker.")
			break
		}
		url = search_url(in_.arg, context.temp_allocator)
		push(c, {kind = .Nodes, nodes = nodes_of({.Search, "Search the web", in_.arg, "", .Done})})
		say(c, "Here is the results page. Open it over this chat in a peek, or in this tab.")
		push(c, {kind = .Result, result = {thumb = short(in_.arg, 22), title = short(in_.arg, 60), source = "google.com", blurb = "The web results for your search.", url = strings.clone(url)}})
	case .Agent:
		say(c, "The assistant is not in this version yet. /search, /searchyoutube and /open already work, and plain words are a search.")
	case .Unknown_Command:
		say(c, fmt.tprintf("I do not know %s. The chips below show what I can do.", in_.arg))
	case .Empty:
	}
	if len(c.msgs) > 200 do ordered_remove_range(&c.msgs, 0, len(c.msgs) - 200)
	chat_save()
	chrome_push()
}

ordered_remove_range :: proc(a: ^[dynamic]Chat_Msg, from, to: int) {
	copy(a[from:], a[to:])
	resize(a, len(a) - (to - from))
}

// ---------------------------------------------------------------- what a click does

Chat_Op :: enum u8 { Pin, New_Space, Chip, Send, Peek, Open_Tab, Row, New_Chat, Palette, Search, Downloads, Privacy }

@(private="file") act_of :: proc(op: Chat_Op, n := 0, s := "") -> Action {
	return {op = .Chat, n = int(op), n2 = n, s = len(s) > 0 ? keep(s) : ""}
}

chat_act :: proc(a: Action) {
	switch Chat_Op(a.n) {
	case .Pin:
		cur := b.current
		nt := browser_new_tab({container = a.s, select = true})
		if cur != nil && nt != cur && tab_is_start(cur) do browser_close(cur)
	case .New_Space:
		ui.panel_anchor = chat_ui.anchor
		act({op = .New_Container})
	case .Chip:
		if a.n2 >= 0 && a.n2 < len(COMMANDS) {
			line_set(&ui.start, strings.concatenate({COMMANDS[a.n2].name, " "}, context.temp_allocator))
			focus_field(.Start)
		}
	case .Send:
		t := strings.clone(line_string(&ui.start), context.temp_allocator)
		line_set(&ui.start, "")
		chat_submit(t)
	case .Peek: peek_open(b.current, a.s)
	case .Open_Tab:
		chrome_set_focus(false)
		browser_go(a.s)
	case .Row:
		chats.cur = clamp(a.n2, 0, len(chats.chats) - 1)
		chat_ui.scroll = 0
		chat_save()
	case .New_Chat:
		if len(chat_cur().msgs) > 0 do append(&chats.chats, Chat{})
		chats.cur = len(chats.chats) - 1
		chat_ui.scroll = 0
		chat_save()
	case .Palette:
		n, _ := palette_by_name(settings().palette)
		n = Palette_Name((int(n) + 1) % len(Palette_Name))
		settings().palette = PALETTE_NAMES[n]
		settings_save()
		palette_apply()
	case .Search: palette_open()
	case .Downloads: act({op = .Toggle_Panel, n = int(Panel.Downloads)})
	case .Privacy: act({op = .Toggle_Panel, n = int(Panel.Shields)})
	}
	chrome_push()
}

/// the wheel over the chat
chat_scroll :: proc(p: [2]f32, dy: f32) -> bool {
	c := chat_ui.card
	if c.z <= 0 || !(p.x >= c.x && p.x < c.x + c.z && p.y >= c.y && p.y < c.y + c.w) do return false
	max_up := max(0, chat_ui.total - chat_ui.viewport)
	chat_ui.scroll = clamp(chat_ui.scroll - dy, 0, max_up)
	chrome_push()
	return true
}

// ---------------------------------------------------------------- small drawing
// Everything below draws inside the chat's place in the window: these
// four put the chat's corner at (ox, oy).

@(private="file") ox, oy: f32

@(private="file") cf :: proc(x, y, w, h, r: f32, top: [4]f32, bottom: Maybe([4]f32) = nil, soft: f32 = 0) {
	draw_fill(x + ox, y + oy, w, h, r, top, bottom, soft)
}
@(private="file") ct :: proc(text: string, x, y, size: f32, color: [4]f32, w: Weight = .Regular, max_w: f32 = -1, fam: Family = .Sans) -> f32 {
	return draw_text(text, x + ox, y + oy, size, color, w, max_w, fam)
}
@(private="file") ci :: proc(ic: Icon, x, y, size: f32, color: [4]f32) { draw_icon(ic, x + ox, y + oy, size, color) }
@(private="file") cclip :: proc(r: [4]f32) { clip_push({r.x + ox, r.y + oy, r.z, r.w}) }

/// something to click, in the chat's own coordinates (the last one drawn wins)
@(private="file") chit :: proc(k: Wid, i: int, r: [4]f32, a: Action = {}) {
	hit(id(k, i), {r.x + ox, r.y + oy, r.z, r.w}, a, .Pointer)
}

/// a panel with a thin line round it
@(private="file") ch_box :: proc(x, y, w, h, r: f32, fill_c, line_c: [4]f32) {
	cf(x, y, w, h, r, line_c)
	cf(x + 1, y + 1, w - 2, h - 2, max(r - 1, 0), fill_c)
}

@(private="file") ch_shadow :: proc(x, y, w, h, r, alpha: f32, soft: f32 = 7) {
	cf(x, y + 2, w, h, r, {tk.ink.r, tk.ink.g, tk.ink.b, tokens_dark ? alpha * 2.2 : alpha}, soft = soft)
}

@(private="file") ch_disc :: proc(cx, cy, d: f32, c: [4]f32) {
	cf(cx - d / 2, cy - d / 2, d, d, d / 2, c)
}

/// Iris's mark: an iris (the eye), a disc of the accent with a dark pupil
/// and a catch of light
@(private="file") ch_mark :: proc(x, y, d: f32) {
	ch_disc(x + d / 2, y + d / 2, d, tk.a300)
	ch_disc(x + d / 2, y + d / 2, d * 0.74, tk.a500)
	ch_disc(x + d / 2, y + d / 2, d * 0.36, tokens_dark ? tk.paper : tk.ink)
	ch_disc(x + d * 0.38, y + d * 0.36, d * 0.13, tk.card)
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
		cf(x, y, bw, bh, 18, tk.a200)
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
	case .Pending: tile, glyph = mix(tk.paper, tk.card, 0.5), tk.ink3
	case .Failed: tile, glyph = mix(tk.card, tk.coral, 0.22), tk.coral
	case .Done:
	}
	cf(x, y, 40, 40, 12, tile)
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
	line := mix(tk.paper, tk.ink3, 0.8)
	for nd, i in m.nodes {
		ny := y + f32(i) * (NODE_H + NODE_GAP)
		running := nd.state == .Running
		ch_shadow(x, ny, w, NODE_H, 16, running ? 0.10 : 0.06)
		fillc := nd.state == .Pending ? mix(tk.paper, tk.card, 0.6) : tk.card
		if running {
			cf(x - 1, ny - 1, w + 2, NODE_H + 2, 17, tk.a300)
			cf(x + 1, ny + 1, w - 2, NODE_H - 2, 15, fillc)
		} else {
			ch_box(x, ny, w, NODE_H, 16, fillc, tk.line)
		}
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
			ci(.Check, sx - 6, sy - 6, 12, tk.card)
		case .Running:
			pulse := 0.5 + 0.5 * math.sin(t * 5)
			ch_disc(sx, sy, 20 + 2 * pulse, tk.a200)
			ch_disc(sx, sy, 8, tk.a500)
		case .Pending:
			ch_disc(sx, sy, 20, mix(tk.paper, tk.ink3, 0.55))
			ch_disc(sx, sy, 16, fillc)
		case .Failed:
			ch_disc(sx, sy, 20, tk.coral)
			ci(.Close, sx - 6, sy - 6, 12, tk.card)
		}
		// the line to the next node, with a port at each end
		px := x + 32
		if i > 0 {
			cf(px - 1, ny - NODE_GAP + 4, 2, NODE_GAP - 8, 1, line)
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

RESULT_THUMB_H :: f32(150)

@(private="file") block_result :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, live: bool) -> f32 {
	x := c.x + 44
	w := min(c.w - 44, 520)
	blurb := wrap_text(m.result.blurb, 13, w - 32)
	nb := min(len(blurb), 2)
	h := 14 + RESULT_THUMB_H + 16 + 28 + 22 + f32(nb) * 20 + 16 + 40 + 16
	if !draw do return h
	ch_shadow(x, y, w, h, 20, 0.07, 9)
	ch_box(x, y, w, h, 20, tk.card, tk.line)
	// the picture: flat shapes in the accent's steps, the words on it, a play button
	tx, ty, tw := x + 14, y + 14, w - 28
	cf(tx, ty, tw, RESULT_THUMB_H, 14, tk.a200)
	cclip({tx, ty, tw, RESULT_THUMB_H})
	ch_disc(tx + tw - 46, ty + RESULT_THUMB_H + 6, 190, tk.a300)
	cf(tx - 20, ty + RESULT_THUMB_H - 70, 120, 120, 28, tk.a100)
	ch_disc(tx + 40, ty + 34, 58, tk.a500)
	ct(m.result.thumb, tx + 22, ty + 128, 34, tokens_dark ? tk.paper : tk.ink, max_w = tw - 110, fam = .Serif)
	clip_pop()
	ch_disc(tx + tw - 50, ty + RESULT_THUMB_H / 2, 54, tokens_dark ? tk.paper : tk.ink)
	ci(.Play, tx + tw - 50 - 11, ty + RESULT_THUMB_H / 2 - 11, 22, tk.card)
	if live do chit(.Chat_Peek, 0, {tx, ty, tw, RESULT_THUMB_H}, act_of(.Peek, 0, m.result.url))
	cy := ty + RESULT_THUMB_H + 16
	ct(m.result.title, tx + 2, cy + 22, 22, tk.ink, max_w = tw - 4, fam = .Serif)
	ct(m.result.source, tx + 2, cy + 44, 13, tk.ink2, .Medium, tw - 4)
	for l, i in blurb[:nb] do ct(l, tx + 2, cy + 66 + f32(i) * 20, 13, tk.ink2)
	by := cy + 22 + 22 + f32(nb) * 20 + 14
	l1 := "Open in peek"
	w1 := text_width(l1, 13.5, .Semibold) + 52
	cf(tx, by, w1, 40, 20, tk.a500)
	ci(.Open, tx + 16, by + 12, 16, WHITE)
	ct(l1, tx + 38, by + 25, 13.5, WHITE, .Semibold)
	if live do chit(.Chat_Peek, 1, {tx, by, w1, 40}, act_of(.Peek, 0, m.result.url))
	l2 := "Open in this tab"
	w2 := text_width(l2, 13.5, .Semibold) + 52
	ch_box(tx + w1 + 10, by, w2, 40, 20, tk.card, tk.line)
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

// ---------------------------------------------------------------- the screen

@(private="file") label :: proc(text: string, x, y: f32) {
	ct(text, x, y, 11.5, tk.ink3, .Bold)
}

/// the rail's spaces: the containers, and Home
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

/// the chat, filling card (a place in the window). live: it takes clicks and
/// the start field's keys; not live, it is only drawn (the render check)
draw_chat :: proc(card: [4]f32, c: ^Chat, pins: []Rail_Pin, rows: []Rail_Chat, container: string, t: f32, dt: f32, live := true) {
	ox, oy = card.x, card.y
	W, H := card.z, card.w
	if live do chat_ui.card = card
	rail := W >= 820
	rw := rail ? RAIL_W : 0
	cclip({0, 0, W, H})
	defer clip_pop()
	cf(0, 0, W, H, 14, tk.paper)

	if rail {
		cf(0, 0, RAIL_W, H, 14, tk.rail)
		cf(RAIL_W - 16, 0, 16, H, 0, tk.rail)
		cf(RAIL_W - 1, 0, 1, H, 0, tk.line)
		ch_mark(22, 20, 34)
		ct("Iris", 66, 47, 31, tk.ink, fam = .Serif)
		ch_box(16, 74, RAIL_W - 32, 40, 14, tk.card, tk.line)
		ci(.Search, 30, 85, 18, tk.ink3)
		ct("Search or command", 56, 99, 13.5, tk.ink3, max_w = RAIL_W - 56 - 78)
		kw := text_width("Ctrl K", 11, .Semibold) + 14
		cf(RAIL_W - 16 - 10 - kw, 84, kw, 20, 7, tk.a100)
		ct("Ctrl K", RAIL_W - 16 - 10 - kw + 7, 98, 11, tk.a700, .Semibold)
		if live do chit(.Chat_Search, 0, {16, 74, RAIL_W - 32, 40}, act_of(.Search))

		y := f32(140)
		label("SPACES", 22, y)
		ci(.Plus, RAIL_W - 36, y - 11, 14, tk.a700)
		if live do chit(.Chat_New_Space, 0, {RAIL_W - 44, y - 18, 30, 26}, act_of(.New_Space))
		y += 12
		maxp := int(max(1, (H - 460) / 42))
		for p, i in pins {
			if i >= maxp do break
			if p.active do cf(12, y, RAIL_W - 24, 38, 12, tk.a100)
			if p.private {
				ci(.Mask, 24, y + 10, 18, tk.ink2)
			} else {
				ch_disc(33, y + 19, 12, p.color)
			}
			ct(p.name, 52, y + 24, 14, tk.ink, p.active ? .Semibold : .Medium, RAIL_W - 52 - 50)
			if p.tabs > 0 {
				s := fmt.tprintf("%d", p.tabs)
				ct(s, RAIL_W - 24 - text_width(s, 12, .Semibold), y + 24, 12, p.active ? tk.a700 : tk.ink3, .Semibold)
			}
			if live do chit(.Chat_Pin, i, {12, y, RAIL_W - 24, 38}, act_of(.Pin, i, p.id))
			y += 42
		}
		// make a space: a quiet row, in the accent
		chat_ui.anchor = {card.x + RAIL_W - 24, card.y + y, 0, 0}
		cf(12, y, RAIL_W - 24, 38, 12, mix(tk.rail, tk.line, 0.8))
		cf(13, y + 1, RAIL_W - 26, 36, 11, tk.rail)
		ci(.Plus, 24, y + 11, 16, tk.a700)
		ct("New space", 52, y + 24, 14, tk.a700, .Semibold)
		if live do chit(.Chat_New_Space, 1, {12, y, RAIL_W - 24, 38}, act_of(.New_Space))
		y += 52
		label("CHATS", 22, y)
		ci(.Plus, RAIL_W - 36, y - 11, 14, tk.a700)
		if live do chit(.Chat_New_Chat, 0, {RAIL_W - 44, y - 18, 30, 26}, act_of(.New_Chat))
		y += 12
		for r, i in rows {
			if y + 54 > H - 190 do break
			if r.active {
				ch_shadow(12, y, RAIL_W - 24, 50, 14, 0.05, 5)
				ch_box(12, y, RAIL_W - 24, 50, 14, tk.card, tk.line)
			}
			ct(r.title, 26, y + 22, 13.5, tk.ink, r.active ? .Semibold : .Regular, RAIL_W - 64)
			if len(r.ago) > 0 do ct(r.ago, 26, y + 40, 11.5, tk.ink3)
			if live do chit(.Chat_Row, i, {12, y, RAIL_W - 24, 50}, act_of(.Row, r.index))
			y += 54
		}
		// the shelves, and what the assistant is
		uy := H - 168
		items := [?]struct{ ic: Icon, op: Chat_Op }{{.Download, .Downloads}, {.Shield, .Privacy}, {.Settings, .Palette}}
		for it, i in items {
			bx := 16 + f32(i) * 56
			ch_box(bx, uy, 46, 40, 13, tk.card, tk.line)
			ci(it.ic, bx + 14, uy + 11, 18, tk.ink2)
			if live do chit(.Chat_Util, i, {bx, uy, 46, 40}, act_of(it.op))
		}
		ay := H - 112
		ch_box(16, ay, RAIL_W - 32, 84, 18, tk.a50, mix(tk.paper, tk.a300, 0.7))
		cf(30, ay + 14, 38, 38, 12, tk.a200)
		ci(.Sparkle, 39, ay + 23, 20, tk.a700)
		ct("Iris Assistant", 80, ay + 31, 14, tk.ink, .Semibold)
		ch_disc(85, ay + 44, 8, tk.ink3)
		ct("Not installed yet", 96, ay + 48, 12, tk.ink2)
		ct("Commands work without it.", 30, ay + 70, 12, tk.ink2)
	}

	// ---- the main column: top bar, canvas, conversation, composer
	mx := rw
	mw := W - rw
	title := chat_title(c)
	ct(title, mx + 40, 44, 27, tk.ink, max_w = mw - 330, fam = .Serif)
	tw := min(text_width(title, 27, fam = .Serif), mw - 330)
	px := mx + 40 + tw + 16
	cname := "Home"
	cdot := tk.a500
	if k, has := container_get(container); has {
		cname = k.name
		cdot = parse_color(k.color)
	}
	pw := text_width(cname, 12.5, .Semibold) + 38
	ch_box(px, 26, pw, 26, 13, tk.card, tk.line)
	ch_disc(px + 15, 39, 9, cdot)
	ct(cname, px + 27, 44, 12.5, tk.ink2, .Semibold)
	// the accent, one click to the next
	cf(W - 74, 26, 34, 34, 17, tk.a100)
	ch_disc(W - 57, 43, 14, tk.a500)
	if live do chit(.Chat_Util, 9, {W - 74, 26, 34, 34}, act_of(.Palette))

	draw_dots(mx + ox, TOP_H + oy, mw, H - TOP_H, 24, 1.1, {tk.ink.r, tk.ink.g, tk.ink.b, tokens_dark ? 0.12 : 0.15})

	col := Col{x = mx + (mw - min(760, mw - 80)) / 2, w = min(760, mw - 80)}
	zone_bottom := H - 150
	empty := len(c.msgs) == 0
	if empty {
		cx := col.x + col.w / 2
		ch_mark(cx - 29, zone_bottom - 250, 58)
		w1 := text_width("Where to?", 44, fam = .Serif)
		ct("Where to?", cx - w1 / 2, zone_bottom - 150, 44, tk.ink, fam = .Serif)
		line2 := "Type a command, an address, or just ask."
		w2 := text_width(line2, 15)
		ct(line2, cx - w2 / 2, zone_bottom - 112, 15, tk.ink2)
	} else {
		total := conversation(c, col, 0, false, t, false)
		view := zone_bottom - TOP_H
		if live {
			chat_ui.total = total
			chat_ui.viewport = view
			chat_ui.scroll = clamp(chat_ui.scroll, 0, max(0, total - view))
		}
		y0 := zone_bottom - total + (live ? chat_ui.scroll : 0)
		cclip({mx, TOP_H, mw, zone_bottom - TOP_H + 8})
		conversation(c, col, y0, true, t, live)
		clip_pop()
		// the conversation fades out under the bar
		cf(mx, TOP_H, mw, 26, 0, tk.paper, {tk.paper.r, tk.paper.g, tk.paper.b, 0})
	}

	// the commands, then the composer
	cy := H - 28 - COMPOSER_H
	chip_y := cy - 14 - 34
	cx := col.x
	for cmd, i in COMMANDS {
		nw0 := text_width(cmd.name, 12.5, .Semibold)
		full := 36 + nw0 + 10 + text_width(cmd.hint, 12) + 14
		showh := cx + full <= col.x + col.w
		cw := showh ? full : 36 + nw0 + 14
		if cx + cw > col.x + col.w do break
		ch_box(cx, chip_y, cw, 34, 17, tk.card, tk.line)
		ci(cmd.icon, cx + 13, chip_y + 9, 16, tk.a700)
		nw := ct(cmd.name, cx + 36, chip_y + 22, 12.5, tk.ink, .Semibold)
		if showh do ct(cmd.hint, cx + 36 + nw + 10, chip_y + 22, 12, tk.ink3)
		if live do chit(.Chat_Chip, i, {cx, chip_y, cw, 34}, act_of(.Chip, i))
		cx += cw + 10
	}
	focused := ui.focus == .Start
	ch_shadow(col.x, cy, col.w, COMPOSER_H, 30, 0.09, 10)
	ch_box(col.x, cy, col.w, COMPOSER_H, 30, tk.card, focused ? tk.a300 : tk.line)
	if focused do cf(col.x + 1, cy + 1, col.w - 2, COMPOSER_H - 2, 29, tk.card)
	draft := live ? line_string(&ui.start) : ""
	tx := col.x + 26
	twd := col.w - 26 - 86
	if len(draft) == 0 {
		ct("Message Iris, or type / for commands", tx, cy + 38, 20, tk.ink3, max_w = twd, fam = .Serif)
	}
	if live {
		// the start field's own: its keys, selection and cursor
		r := [4]f32{tx - 50 + ox, cy + oy, twd + 70, COMPOSER_H}
		hit(id(.Start_Field), r, {}, .Text)
		draw_field(&ui.start, {tx + ox, cy + oy, twd, COMPOSER_H}, 16, "", dt)
	}
	ch_disc(col.x + col.w - 36, cy + 30, 40, tk.a500)
	ci(.Send, col.x + col.w - 36 - 10, cy + 20, 20, WHITE)
	if live do chit(.Chat_Send, 0, {col.x + col.w - 58, cy + 8, 44, 44}, act_of(.Send))
}

// ---------------------------------------------------------------- a sample, for the render check

chat_demo :: proc() -> (ch: Chat, pins: []Rail_Pin, rows: []Rail_Chat) {
	append(&ch.msgs, Chat_Msg{kind = .Day, text = "NOV 28"})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "/searchyoutube RAG explained in 7 minutes"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of({.Search, "Search YouTube", "RAG explained in 7 minutes", "", .Done})})
	append(&ch.msgs, Chat_Msg{kind = .Said, text = "Here is the results page. Open it over this chat in a peek, or in this tab."})
	append(&ch.msgs, Chat_Msg{kind = .Result, result = {thumb = "RAG explained in 7 minutes", title = "RAG explained in 7 minutes", source = "youtube.com", blurb = "The YouTube results for your search."}})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "open odin-lang.org"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of({.Globe, "Open the page", "odin-lang.org", "", .Done}, {.Reader, "Read the page", "reading the title and text", "", .Running}, {.Sparkle, "Write the summary", "with the sources it used", "", .Pending})})
	pp := make([]Rail_Pin, 4)
	pp[0] = {name = "Home", color = tk.a500, tabs = 3, active = true}
	pp[1] = {name = "Work", color = hex(0xD9788F), tabs = 2}
	pp[2] = {name = "Study", color = hex(0x7FA27A), tabs = 1}
	pp[3] = {name = "Private", private = true}
	rr := make([]Rail_Chat, 3)
	rr[0] = {2, "RAG explained in 7 minutes", "now", true}
	rr[1] = {1, "Flights to Madrid", "", false}
	rr[2] = {0, "odin-lang.org", "", false}
	return ch, pp, rr
}
