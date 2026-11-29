// The chat: Iris's front door. A conversation on a dotted canvas (the grid
// of a flow editor): what you type goes on the right, what Iris does
// comes back as a chain of nodes, small cards joined by a line, and what
// it found as a card. Pins on the left are the containers; below them,
// the other conversations. Pure Odin, drawn by Iris's own renderer, with
// the paper design (tokens.odin): solid pastel fills, thin lines, a serif
// for Iris's own voice, a sans for the rest.
package iris

import "core:math"
import "core:slice"
import "core:strings"

Node_State :: enum u8 { Pending, Running, Done, Failed }

/// one step of what Iris did: an icon, what it is doing, with what, how long
Chat_Node :: struct {
	icon:   Icon,
	title:  string,
	detail: string,
	meta:   string,
	state:  Node_State,
}

/// something found, shown as a card: its picture's words, title, source, blurb
Result_Card :: struct {
	thumb:  string,
	title:  string,
	source: string,
	blurb:  string,
}

Msg_Kind :: enum u8 { Day, User, Said, Nodes, Result }

Chat_Msg :: struct {
	kind:   Msg_Kind,
	text:   string,
	nodes:  []Chat_Node,
	result: Result_Card,
}

Chat :: struct {
	title:     string,
	container: string,
	msgs:      [dynamic]Chat_Msg,
	draft:     string,
	new_space: bool, // the sheet for making a space is open
	scroll:    f32, // logical pixels the conversation is moved up from the bottom
}

Rail_Pin :: struct {
	name:    string,
	mix:     f32, // how much of the accent its dot has
	private: bool,
	active:  bool,
}

Rail_Chat :: struct {
	title:  string,
	ago:    string,
	active: bool,
}

RAIL_W :: f32(264)
TOP_H :: f32(68)
COMPOSER_H :: f32(60)
NODE_H :: f32(62)
NODE_GAP :: f32(22)

// ---------------------------------------------------------------- small drawing

/// a panel with a thin line round it
@(private="file") ch_box :: proc(x, y, w, h, r: f32, fill_c, line_c: [4]f32) {
	draw_fill(x, y, w, h, r, line_c)
	draw_fill(x + 1, y + 1, w - 2, h - 2, max(r - 1, 0), fill_c)
}

@(private="file") ch_shadow :: proc(x, y, w, h, r, alpha: f32, soft: f32 = 7) {
	draw_fill(x, y + 2, w, h, r, {tk.ink.r, tk.ink.g, tk.ink.b, alpha}, soft = soft)
}

@(private="file") ch_disc :: proc(cx, cy, d: f32, c: [4]f32) {
	draw_fill(cx - d / 2, cy - d / 2, d, d, d / 2, c)
}

/// Iris's mark: an iris (the eye), a disc of the accent with a dark pupil
/// and a catch of light
@(private="file") ch_mark :: proc(x, y, d: f32) {
	ch_disc(x + d / 2, y + d / 2, d, tk.a300)
	ch_disc(x + d / 2, y + d / 2, d * 0.74, tk.a500)
	ch_disc(x + d / 2, y + d / 2, d * 0.36, tk.ink)
	ch_disc(x + d * 0.38, y + d * 0.36, d * 0.13, tk.card)
}

/// a line of text in which a leading /command is the accent's dark
@(private="file") ch_rich :: proc(line: string, x, y, size: f32) {
	if strings.has_prefix(line, "/") {
		sp := strings.index_byte(line, ' ')
		if sp < 0 {
			draw_text(line, x, y, size, tk.a700, .Semibold)
			return
		}
		w := draw_text(line[:sp], x, y, size, tk.a700, .Semibold)
		draw_text(line[sp:], x + w, y, size, tk.ink)
		return
	}
	draw_text(line, x, y, size, tk.ink)
}

// ---------------------------------------------------------------- blocks of the conversation
// Each takes the column (x, width) and the y it starts at, and returns its
// height; with draw = false it only measures.

Col :: struct { x, w: f32 }

@(private="file") block_day :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
	if draw {
		w := text_width(m.text, 12, .Semibold)
		mid := c.x + c.w / 2
		draw_fill(c.x, y + 9, mid - w / 2 - 14 - c.x, 1, 0, tk.line)
		draw_fill(mid + w / 2 + 14, y + 9, c.x + c.w - (mid + w / 2 + 14), 1, 0, tk.line)
		draw_text(m.text, mid - w / 2, y + 14, 12, tk.ink3, .Semibold)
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
		draw_fill(x, y, bw, bh, 18, tk.a200)
		for l, i in lines do ch_rich(l, x + 18, y + 11 + f32(i) * 22 + 16, 15)
	}
	return bh
}

@(private="file") block_said :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool, avatar: bool) -> f32 {
	x := c.x + 44
	lines := wrap_text(m.text, 20, min(c.w - 44, 560), fam = .Serif)
	if draw {
		if avatar do ch_mark(c.x, y, 30)
		for l, i in lines do draw_text(l, x, y + 20 + f32(i) * 28, 20, tk.ink, fam = .Serif)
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
	draw_fill(x, y, 40, 40, 12, tile)
	draw_icon(n.icon, x + 10, y + 10, 20, glyph)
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
		border := running ? tk.a300 : tk.line
		fillc := nd.state == .Pending ? mix(tk.paper, tk.card, 0.6) : tk.card
		if running {
			draw_fill(x - 1, y + f32(i) * (NODE_H + NODE_GAP) - 1, w + 2, NODE_H + 2, 17, tk.a300)
			draw_fill(x + 1, ny + 1, w - 2, NODE_H - 2, 15, fillc)
		} else {
			ch_box(x, ny, w, NODE_H, 16, fillc, border)
		}
		node_icon_tile(nd, x + 12, ny + 11)
		right := x + w - 52
		draw_text(nd.title, x + 66, ny + 27, 14.5, nd.state == .Pending ? tk.ink2 : tk.ink, .Semibold, right - (x + 66) - 8)
		draw_text(nd.detail, x + 66, ny + 46, 12.5, tk.ink2, max_w = right - (x + 66) - 8)
		if len(nd.meta) > 0 {
			mw := text_width(nd.meta, 12)
			draw_text(nd.meta, right - mw, ny + 36, 12, tk.ink3)
		}
		// its state, at the right
		sx, sy := x + w - 30, ny + NODE_H / 2
		switch nd.state {
		case .Done:
			ch_disc(sx, sy, 20, tk.a500)
			draw_icon(.Check, sx - 6, sy - 6, 12, tk.card)
		case .Running:
			pulse := 0.5 + 0.5 * math.sin(t * 5)
			ch_disc(sx, sy, 20 + 2 * pulse, tk.a200)
			ch_disc(sx, sy, 8, tk.a500)
		case .Pending:
			ch_disc(sx, sy, 20, mix(tk.paper, tk.ink3, 0.55))
			ch_disc(sx, sy, 16, fillc)
		case .Failed:
			ch_disc(sx, sy, 20, tk.coral)
			draw_icon(.Close, sx - 6, sy - 6, 12, tk.card)
		}
		// the line to the next node, with a port at each end
		px := x + 32
		if i > 0 {
			draw_fill(px - 1, ny - NODE_GAP + 4, 2, NODE_GAP - 8, 1, line)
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

@(private="file") block_result :: proc(m: Chat_Msg, c: Col, y: f32, draw: bool) -> f32 {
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
	draw_fill(tx, ty, tw, RESULT_THUMB_H, 14, tk.a200)
	clip_push({tx, ty, tw, RESULT_THUMB_H})
	ch_disc(tx + tw - 46, ty + RESULT_THUMB_H + 6, 190, tk.a300)
	draw_fill(tx - 20, ty + RESULT_THUMB_H - 70, 120, 120, 28, tk.a100)
	ch_disc(tx + 40, ty + 34, 58, tk.a500)
	draw_text(m.result.thumb, tx + 22, ty + 128, 40, tk.ink, fam = .Serif)
	clip_pop()
	ch_disc(tx + tw - 50, ty + RESULT_THUMB_H / 2, 54, tk.ink)
	draw_icon(.Play, tx + tw - 50 - 11, ty + RESULT_THUMB_H / 2 - 11, 22, tk.card)
	cy := ty + RESULT_THUMB_H + 16
	draw_text(m.result.title, tx + 2, cy + 22, 22, tk.ink, max_w = tw - 4, fam = .Serif)
	draw_text(m.result.source, tx + 2, cy + 44, 13, tk.ink2, .Medium, tw - 4)
	for l, i in blurb[:nb] do draw_text(l, tx + 2, cy + 66 + f32(i) * 20, 13, tk.ink2)
	by := cy + 22 + 22 + f32(nb) * 20 + 14
	// the two actions
	l1 := "Open in peek"
	w1 := text_width(l1, 13.5, .Semibold) + 52
	draw_fill(tx, by, w1, 40, 20, tk.a500)
	draw_icon(.Open, tx + 16, by + 12, 16, tk.card)
	draw_text(l1, tx + 38, by + 25, 13.5, tk.card, .Semibold)
	l2 := "Add to playlist"
	w2 := text_width(l2, 13.5, .Semibold) + 52
	ch_box(tx + w1 + 10, by, w2, 40, 20, tk.card, tk.line)
	draw_icon(.Playlist, tx + w1 + 10 + 16, by + 12, 16, tk.a700)
	draw_text(l2, tx + w1 + 10 + 38, by + 25, 13.5, tk.ink, .Semibold)
	return h
}

/// every block, from y; returns the total height. With draw = false only measures.
@(private="file") conversation :: proc(ch: ^Chat, col: Col, y0: f32, draw: bool, t: f32) -> f32 {
	y := y0
	prev: Msg_Kind = .Day
	for m, i in ch.msgs {
		avatar := i == 0 || prev == .User || prev == .Day
		h: f32
		switch m.kind {
		case .Day: h = block_day(m, col, y, draw)
		case .User: h = block_user(m, col, y, draw)
		case .Said: h = block_said(m, col, y, draw, avatar)
		case .Nodes: h = block_nodes(m, col, y, draw, avatar && prev != .Said, t)
		case .Result: h = block_result(m, col, y, draw)
		}
		y += h + (m.kind == .User || prev == .User ? 24 : 16)
		prev = m.kind
	}
	return y - y0
}

// ---------------------------------------------------------------- the screen

@(private="file") label :: proc(text: string, x, y: f32) {
	draw_text(text, x, y, 11.5, tk.ink3, .Bold)
}

draw_chat :: proc(W, H: f32, ch: ^Chat, pins: []Rail_Pin, chats: []Rail_Chat, t: f32) {
	draw_fill(0, 0, W, H, 0, tk.paper)

	// ---- the rail
	draw_fill(0, 0, RAIL_W, H, 0, tk.rail)
	draw_fill(RAIL_W - 1, 0, 1, H, 0, tk.line)
	ch_mark(22, 20, 34)
	draw_text("Iris", 66, 47, 31, tk.ink, fam = .Serif)
	ch_box(16, 74, RAIL_W - 32, 40, 14, tk.card, tk.line)
	draw_icon(.Search, 30, 85, 18, tk.ink3)
	draw_text("Search or command", 56, 99, 13.5, tk.ink3, max_w = RAIL_W - 56 - 78)
	kw := text_width("Ctrl K", 11, .Semibold) + 14
	draw_fill(RAIL_W - 16 - 10 - kw, 84, kw, 20, 7, tk.a100)
	draw_text("Ctrl K", RAIL_W - 16 - 10 - kw + 7, 98, 11, tk.a700, .Semibold)

	y := f32(140)
	label("SPACES", 22, y)
	draw_icon(.Plus, RAIL_W - 36, y - 11, 14, tk.a700)
	y += 12
	for p in pins {
		if p.active do draw_fill(12, y, RAIL_W - 24, 38, 12, tk.a100)
		if p.private {
			draw_icon(.Mask, 24, y + 10, 18, tk.ink2)
		} else {
			ch_disc(33, y + 19, 12, mix(tk.a200, tk.a500, p.mix))
		}
		draw_text(p.name, 52, y + 24, 14, tk.ink, p.active ? .Semibold : .Medium)
		draw_icon(.Pin, RAIL_W - 42, y + 11, 16, p.active ? tk.a700 : tk.ink3)
		y += 42
	}
	// make a space: a quiet row, in the accent
	ns_y := y
		draw_fill(12, y, RAIL_W - 24, 38, 12, mix(tk.rail, tk.line, 0.8))
	draw_fill(13, y + 1, RAIL_W - 26, 36, 11, ch.new_space ? tk.a100 : tk.rail)
	draw_icon(.Plus, 24, y + 11, 16, tk.a700)
	draw_text("New space", 52, y + 24, 14, tk.a700, .Semibold)
	y += 52
	label("CHATS", 22, y)
	y += 12
	for c in chats {
		if c.active {
			ch_shadow(12, y, RAIL_W - 24, 50, 14, 0.05, 5)
			ch_box(12, y, RAIL_W - 24, 50, 14, tk.card, tk.line)
		}
		draw_text(c.title, 26, y + 22, 13.5, tk.ink, c.active ? .Semibold : .Regular, RAIL_W - 64)
		draw_text(c.ago, 26, y + 40, 11.5, tk.ink3)
		y += 54
	}
	// the shelves, and the assistant
	uy := H - 168
	items := [?]Icon{.Download, .Bookmark, .History, .Settings}
	for ic, i in items {
		bx := 16 + f32(i) * 56
		ch_box(bx, uy, 46, 40, 13, tk.card, tk.line)
		draw_icon(ic, bx + 14, uy + 11, 18, tk.ink2)
	}
	ay := H - 112
	draw_fill(16, ay, RAIL_W - 32, 84, 18, tk.a50)
	ch_box(16, ay, RAIL_W - 32, 84, 18, tk.a50, mix(tk.paper, tk.a300, 0.7))
	draw_fill(30, ay + 14, 38, 38, 12, tk.a200)
	draw_icon(.Sparkle, 39, ay + 23, 20, tk.a700)
	draw_text("Iris Assistant", 80, ay + 31, 14, tk.ink, .Semibold)
	ch_disc(85, ay + 44, 8, tk.a500)
	draw_text("Ready, on this device", 96, ay + 48, 12, tk.ink2)
	draw_text("Search, open, play, ask.", 30, ay + 70, 12, tk.ink2)

	// ---- the main column: top bar, canvas, conversation, composer
	mx := RAIL_W
	mw := W - RAIL_W
	draw_text(ch.title, mx + 40, 44, 27, tk.ink, max_w = mw - 320, fam = .Serif)
	tw := min(text_width(ch.title, 27, fam = .Serif), mw - 320)
	px := mx + 40 + tw + 16
	pw := text_width(ch.container, 12.5, .Semibold) + 38
	ch_box(px, 26, pw, 26, 13, tk.card, tk.line)
	ch_disc(px + 15, 39, 9, tk.a500)
	draw_text(ch.container, px + 27, 44, 12.5, tk.ink2, .Semibold)
	top_icons := [?]Icon{.Search, .Speaker, .Settings}
	for ic, i in top_icons do draw_icon(ic, W - 34 - f32(len(top_icons) - i) * 38, 30, 20, tk.ink2)

	draw_dots(mx, TOP_H, mw, H - TOP_H, 24, 1.1, {tk.ink.r, tk.ink.g, tk.ink.b, 0.15})

	col := Col{x = mx + (mw - min(760, mw - 80)) / 2, w = min(760, mw - 80)}
	zone_bottom := H - 150
	total := conversation(ch, col, 0, false, t)
	y0 := zone_bottom - total + ch.scroll
	clip_push({mx, TOP_H, mw, zone_bottom - TOP_H + 8})
	conversation(ch, col, y0, true, t)
	clip_pop()
	// the conversation fades out under the bar
	draw_fill(mx, TOP_H, mw, 26, 0, tk.paper, {tk.paper.r, tk.paper.g, tk.paper.b, 0})

	// the commands, then the composer
	cy := H - 28 - COMPOSER_H
	chip_y := cy - 14 - 34
	cx := col.x
	for cmd in COMMANDS {
		nw0 := text_width(cmd.name, 12.5, .Semibold)
		hint := 10 + text_width(cmd.hint, 12)
		full := 36 + nw0 + hint + 14
		showh := cx + full <= col.x + col.w
		cw := showh ? full : 36 + nw0 + 14
		if cx + cw > col.x + col.w do break
		ch_box(cx, chip_y, cw, 34, 17, tk.card, tk.line)
		draw_icon(cmd.icon, cx + 13, chip_y + 9, 16, tk.a700)
		nw := draw_text(cmd.name, cx + 36, chip_y + 22, 12.5, tk.ink, .Semibold)
		if showh do draw_text(cmd.hint, cx + 36 + nw + 10, chip_y + 22, 12, tk.ink3)
		cx += cw + 10
	}
	ch_shadow(col.x, cy, col.w, COMPOSER_H, 30, 0.09, 10)
	ch_box(col.x, cy, col.w, COMPOSER_H, 30, tk.card, tk.line)
	if len(ch.draft) > 0 {
		ch_rich(ch.draft, col.x + 26, cy + 37, 17)
	} else {
		draw_text("Message Iris, or type / for commands", col.x + 26, cy + 38, 20, tk.ink3, fam = .Serif)
	}
	ch_box(col.x + col.w - 112, cy + 10, 40, 40, 20, tk.paper, tk.line)
	draw_icon(.Mic, col.x + col.w - 112 + 10, cy + 20, 20, tk.ink2)
	ch_disc(col.x + col.w - 36, cy + 30, 40, tk.a500)
	draw_icon(.Send, col.x + col.w - 36 - 10, cy + 20, 20, tk.card)

	if ch.new_space do draw_new_space(RAIL_W + 8, ns_y - 6)
}

/// the sheet for a new space: a name, a colour (one per palette), private or not
draw_new_space :: proc(x, y: f32) {
	w, h := f32(318), f32(238)
	ch_shadow(x, y, w, h, 22, 0.14, 16)
	ch_box(x, y, w, h, 22, tk.card, tk.line)
	draw_text("New space", x + 22, y + 38, 24, tk.ink, fam = .Serif)
	draw_text("A space keeps its tabs, cookies and history apart.", x + 22, y + 60, 12, tk.ink2, max_w = w - 44)
	// the name
	ch_box(x + 22, y + 74, w - 44, 40, 13, tk.paper, tk.a300)
	draw_text("Studies", x + 36, y + 99, 14.5, tk.ink)
	draw_fill(x + 36 + text_width("Studies", 14.5), y + 85, 1.5, 18, 0, tk.a500)
	// the colour: five dots, one per palette
	draw_text("COLOUR", x + 22, y + 140, 11, tk.ink3, .Bold)
	for n in Palette_Name {
		i := f32(n)
		c := hex(PALETTE_ACCENT[n])
		cx := x + 34 + i * 40
		if n == .Moss {
			ch_disc(cx, y + 166, 34, c)
			ch_disc(cx, y + 166, 28, tk.card)
		}
		ch_disc(cx, y + 166, 22, c)
		if n == .Moss do draw_icon(.Check, cx - 6, y + 160, 12, tk.card)
	}
	// private, and the two actions
	ch_box(x + 22, y + 192, 70, 32, 16, tk.card, tk.line)
	draw_text("Cancel", x + 22 + 17, y + 213, 13, tk.ink, .Semibold)
	draw_fill(x + w - 22 - 96, y + 192, 96, 32, 16, tk.a500)
	draw_text("Create", x + w - 22 - 96 + 29, y + 213, 13, tk.card, .Semibold)
	draw_icon(.Mask, x + 108, y + 200, 16, tk.ink3)
	draw_text("Private", x + 130, y + 213, 13, tk.ink2, .Medium)
}

// ---------------------------------------------------------------- a sample, for the render check

/// the nodes on the heap (a literal slice would die with the proc that made it)
nodes_of :: proc(n: ..Chat_Node) -> []Chat_Node {
	return slice.clone(n)
}

chat_sample :: proc() -> (ch: Chat, pins: [dynamic]Rail_Pin, chats: [dynamic]Rail_Chat) {
	ch.title = "Explainers on RAG"
	ch.container = "Work"
	append(&ch.msgs, Chat_Msg{kind = .Day, text = "TODAY"})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "/searchyoutube RAG explained in 7 minutes"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of(
		{.Search, "Search YouTube", "RAG explained in 7 minutes", "0.4 s", .Done},
		{.Play, "Pick the best match", "short, recent, clear title", "0.1 s", .Done},
	)})
	append(&ch.msgs, Chat_Msg{kind = .Said, text = "Found one that fits. It plays in a small window; open it to fill the chat."})
	append(&ch.msgs, Chat_Msg{kind = .Result, result = {thumb = "RAG in 7 min", title = "RAG Explained in 7 Minutes", source = "youtube.com  ·  7:12", blurb = "A simple, clear walk through retrieval-augmented generation: what it retrieves, why, and how the answer is built."}})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "/agent find the best AI tools for developers"})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, nodes = nodes_of(
		{.Sparkle, "Plan", "search the web, read a few pages, summarize", "0.2 s", .Done},
		{.Search, "Search the web", "best AI tools for developers 2026", "0.7 s", .Done},
		{.Globe, "Read 3 pages", "reading the top results", "", .Running},
		{.Reader, "Write the summary", "with the sources it used", "", .Pending},
	)})
	append(&pins, Rail_Pin{name = "Work", mix = 1, active = true}, Rail_Pin{name = "Personal", mix = 0.45}, Rail_Pin{name = "Private", private = true})
	append(&chats, Rail_Chat{"Explainers on RAG", "now", true}, Rail_Chat{"Flights to Madrid", "yesterday", false}, Rail_Chat{"Linear algebra notes", "Monday", false}, Rail_Chat{"Odin and Wayland", "last week", false})
	return
}
