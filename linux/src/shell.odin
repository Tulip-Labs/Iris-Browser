// The window of Iris, drawn in characters. Everything you see is text on a
// grid of cells (DejaVu Sans Mono, built in): rules are ─ and │, boxes are
// ┌ ┐ └ ┘, buttons are filled or boxed cells, the portrait and the mark are
// ASCII art, and the banner is made of █. The grid is Swiss: a 4 cell margin,
// a 2 cell gutter, twelve columns; a label column (YOU, IRIS, ACTION, FOUND)
// beside a content column; flush left, ragged right; hairline rules and no
// ornament but the Greek: the letters that number sections and steps, and
// the key (meander) under the banner.
//
// Layout is in cells (col, row); a hit is the pixel rectangle of its cells.
// The window is the conversation, or a page in a frame of its own, full width.
// At the bottom, from the top: the spaces (each one a list of its tabs and its
// chats, opened above the strip), then the one input with the mic, the speaker
// (voice.odin), the palette and the downloads beside it. There is no side bar: what you type is run by the
// harness (harness.odin).
package iris

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "core:testing"

/// one cell: DejaVu Sans Mono at SIZE is 0.602 em wide and 1.164 em high, so
/// the box-drawing characters of consecutive rows meet
SIZE :: f32(15.46)
CW :: f32(9.3077)
CH :: f32(18)
BASE :: f32(14.35) // from the top of a row to its baseline

TOP_H :: f32(3) * CH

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

/// where a page goes: inside its frame, between the header and the strip
shell_page_rect :: proc(w, h: f32) -> [4]f32 {
	nc, nr := int(w / CW), int(h / CH)
	sc := side_cols(nc) // the tab sidebar, left of the frame (sidebar.odin)
	return {f32(2 + sc) * CW, 5 * CH, f32(max(0, nc - 4 - sc)) * CW, f32(max(0, nr - 12)) * CH}
}

GREEK := [?]string{"Α", "Β", "Γ", "Δ", "Ε", "Ζ", "Η", "Θ"}

// ---------------------------------------------------------------- the art
// ASCII made from the engraving (tools: see the 3.4.0 notes): her face by day
// (dark characters on cream) and by night (light characters on dark), and her eye.

@(private="file") HERO_TXT := [2]string{#load("../resources/ascii-hero-light.txt", string), #load("../resources/ascii-hero-dark.txt", string)}
@(private="file") HERO_CLS := [2]string{#load("../resources/ascii-hero-light.map", string), #load("../resources/ascii-hero-dark.map", string)}
@(private="file") HERO_PAL := [2]string{#load("../resources/ascii-hero-light.pal", string), #load("../resources/ascii-hero-dark.pal", string)}
/// the whole artwork in characters: 230 by 124 cells, each with a density
/// (the character) and one of eight colours (the artwork's own)
HERO_COLS :: 230
HERO_ROWS :: 124

@(private="file") Hero_Run :: struct { s: Shaped, k: int }
@(private="file") Hero_Cache :: struct {
	size:  f32,
	pal:   [8][4]f32,
	rows:  [HERO_ROWS][dynamic]Hero_Run,
}
@(private="file") hero_cache: [2]Hero_Cache

/// the hero, shaped once per size: one run of text for each colour on each row
@(private="file") hero_build :: proc(which: int, size: f32) {
	hc := &hero_cache[which]
	for &row in hc.rows {
		for r in row do delete(r.s.glyphs)
		clear(&row)
	}
	hc.size = size
	i := 0
	for w in strings.fields_iterator(&HERO_PAL[which]) { // the palette: eight hex colours
		if i >= 8 do break
		v: u32
		for ch in w {
			d: u32
			switch ch {
			case '0' ..= '9': d = u32(ch - '0')
			case 'a' ..= 'f': d = u32(ch - 'a' + 10)
			}
			v = v * 16 + d
		}
		hc.pal[i] = hex(v)
		i += 1
	}
	txt, cls := HERO_TXT[which], HERO_CLS[which]
	y := 0
	for line in strings.split_lines_iterator(&txt) {
		c, _ := strings.split_lines_iterator(&cls)
		if y >= HERO_ROWS do break
		buf := make([]u8, len(line), context.temp_allocator)
		for k in 0 ..< 8 {
			any := false
			for x in 0 ..< len(line) {
				ck := x < len(c) ? int(c[x] >= 'a' ? c[x] - 'a' + 10 : c[x] - '0') : 0
				if ck == k && line[x] != ' ' {
					buf[x] = line[x]
					any = true
				} else do buf[x] = ' '
			}
			if any do append(&hc.rows[y], Hero_Run{s = shape(string(buf), size, .Regular, context.allocator, .Mono), k = k})
		}
		y += 1
	}
}

draw_hero :: proc(x, y, s: f32) {
	which := theme.dark ? 1 : 0
	size := SIZE * s
	if hero_cache[which].size != size do hero_build(which, size)
	hc := &hero_cache[which]
	for row, r in hc.rows {
		for run in row do draw_shaped(run.s, x, y + f32(r) * CH * s + BASE * s, hc.pal[run.k])
	}
}

/// the banner's letters: five rows of █
@(private="file") block_glyph :: proc(r: rune) -> [5]string {
	switch r {
	case 'W': return {"█   █", "█   █", "█ █ █", "██ ██", "█   █"}
	case 'H': return {"█   █", "█   █", "█████", "█   █", "█   █"}
	case 'E': return {"█████", "█    ", "████ ", "█    ", "█████"}
	case 'R': return {"████ ", "█   █", "████ ", "█  █ ", "█   █"}
	case 'T': return {"█████", "  █  ", "  █  ", "  █  ", "  █  "}
	case 'O': return {" ███ ", "█   █", "█   █", "█   █", " ███ "}
	case '?': return {" ███ ", "█   █", "   █ ", "     ", "  █  "}
	case 'I': return {"█████", "  █  ", "  █  ", "  █  ", "█████"}
	case 'S': return {" ████", "█    ", " ███ ", "    █", "████ "}
	}
	return {"   ", "   ", "   ", "   ", "   "}
}

// ---------------------------------------------------------------- cells

@(private="file") cells :: proc(s: string) -> int { return utf8.rune_count_in_string(s) }

@(private="file") put :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE, SIZE, c, .Regular, -1, .Mono)
}
/// a little lower than its row (the line under the large site name: the two must not touch)
@(private="file") put_low :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE + 2, SIZE, c, .Regular, -1, .Mono)
}
/// bold: the same text struck twice, a little apart
@(private="file") putb :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE, SIZE, c, .Regular, -1, .Mono)
	draw_text(s, f32(col) * CW + 0.7, f32(row) * CH + BASE, SIZE, c, .Regular, -1, .Mono)
}
/// text ending at col (exclusive)
@(private="file") put_r :: proc(end, row: int, s: string, c: [4]f32) { put(end - cells(s), row, s, c) }

@(private="file") cr :: proc(col, row, w, h: int) -> [4]f32 {
	return {f32(col) * CW, f32(row) * CH, f32(w) * CW, f32(h) * CH}
}
@(private="file") fillc :: proc(col, row, w, h: int, c: [4]f32) {
	r := cr(col, row, w, h)
	draw_fill(r.x, r.y, r.z, r.w, 0, c)
}
@(private="file") rep :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	return strings.repeat(s, n, context.temp_allocator)
}
@(private="file") hline :: proc(col, row, n: int, c: [4]f32, ch := "─") { put(col, row, rep(ch, n), c) }

/// the text cut to n cells, with … when it was longer
@(private="file") fit :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	if cells(s) <= n do return s
	i, k := 0, 0
	for k < n - 1 {
		_, w := utf8.decode_rune_in_string(s[i:])
		i += w
		k += 1
	}
	return strings.concatenate({s[:i], "…"}, context.temp_allocator)
}
@(private="file") upper :: proc(s: string) -> string { return strings.to_upper(s, context.temp_allocator) }

/// a box of cells: single lines, or double when heavy
@(private="file") box :: proc(col, row, w, h: int, c: [4]f32, heavy := false) {
	if w < 2 || h < 2 do return
	tl, tr, bl, br, hz, vt := "┌", "┐", "└", "┘", "─", "│"
	if heavy do tl, tr, bl, br, hz, vt = "╔", "╗", "╚", "╝", "═", "║"
	put(col, row, strings.concatenate({tl, rep(hz, w - 2), tr}, context.temp_allocator), c)
	for r in 1 ..< h - 1 {
		put(col, row + r, vt, c)
		put(col + w - 1, row + r, vt, c)
	}
	put(col, row + h - 1, strings.concatenate({bl, rep(hz, w - 2), br}, context.temp_allocator), c)
}

/// the Greek key: two rows of hooks, n cells wide. The top line has to run on without a
/// gap (a unit that ends in a corner next to one that starts with a corner leaves half
/// a cell of nothing, and each hook then reads as a stray bracket), so a unit begins and
/// ends in a tee that carries the line through
MEANDER_TOP :: "┬──┬"
MEANDER_LOW :: "│ ┌┘"
@(private="file") meander :: proc(col, row, n: int, c: [4]f32) {
	put(col, row, rep(MEANDER_TOP, n / 4), c)
	put(col, row + 1, rep(MEANDER_LOW, n / 4), c)
	poster.key_col, poster.key_row, poster.key_cols = col, row, n / 4 * 4
}

/// where the poster put its parts in the last frame (the check reads it; 5 ints, no cost)
Poster_Layout :: struct {
	banner_big:                  bool,
	banner_row, key_col, key_row, key_cols: int,
}
poster: Poster_Layout

/// the banner, in █: returns its width in cells
@(private="file") banner :: proc(col, row: int, text: string, c: [4]f32) -> int {
	x := col
	for r in text {
		if r == ' ' {
			x += 3
			continue
		}
		g := block_glyph(r)
		for line, i in g do put(x, row + i, line, c)
		x += 6
	}
	return x - col - 1
}

/// the art's lines, drawn from (col, row) at a scale (1 is the grid itself)
@(private="file") draw_art :: proc(art: string, x, y, scale: f32, c: [4]f32) {
	a := art
	n := 0
	for line in strings.split_lines_iterator(&a) {
		if len(line) > 0 do draw_text(line, x, y + f32(n) * CH * scale + BASE * scale, SIZE * scale, c, .Regular, -1, .Mono)
		n += 1
	}
}

/// something to click (the last one drawn wins)
@(private="file") chit :: proc(k: Wid, i: int, r: [4]f32, a: Action = {}) {
	hit(id(k, i), r, a, .Pointer)
}
@(private="file") hot :: proc(k: Wid, i := 0) -> bool { return ui.hot == id(k, i) }

@(private="file") act_of :: proc(op: Chat_Op, n := 0, s := "") -> Action {
	return {op = .Chat, n = int(op), n2 = n, s = len(s) > 0 ? keep(s) : ""}
}

/// the width of a text in cells, for wrapping
@(private="file") wrap :: proc(s: string, n: int) -> []string {
	return wrap_text(s, SIZE, f32(n) * CW + 0.5, .Regular, .Mono)
}

// ---------------------------------------------------------------- the conversation
// Each block is a row of the grid: a rule, a label on the left, the words on the
// content column, the time on the right. Each takes the columns and the row it
// starts at, and returns its height in rows; with draw = false it only measures.

Lay :: struct { lx, cx, w: int, stack: bool } // the label's column, the content's column, the content's width; stack: on a narrow window the label sits above its content

@(private="file") spin := [4]string{"|", "/", "─", "\\"}

@(private="file") block_day :: proc(label: string, l: Lay, y: int, draw: bool) -> int {
	if draw {
		put(l.lx, y + 1, label, tk.ink3)
		hline(l.lx + cells(label) + 2, y + 1, l.cx + l.w - (l.lx + cells(label) + 2), tk.line, "┄")
	}
	return 3
}

@(private="file") stamp :: proc(m: Chat_Msg, l: Lay, y: int) {
	if t := clock_label(m.at); len(t) > 0 do put_r(l.cx + l.w, y + 1, t, tk.ink3)
}

@(private="file") block_user :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool) -> int {
	lines := wrap(m.text, l.w - 6)
	tp := l.stack ? 1 : 0
	if draw {
		hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
		putb(l.lx, y + 1, "YOU", tk.ink3)
		stamp(m, l, y)
		for ln, i in lines do put(l.cx, y + 1 + tp + i, ln, tk.ink)
	}
	return len(lines) + 2 + tp
}

@(private="file") block_said :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool) -> int {
	lines := wrap(m.text, l.w - 6)
	tp := l.stack ? 1 : 0
	if draw {
		hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
		putb(l.lx, y + 1, "IRIS", tk.a700)
		stamp(m, l, y)
		for ln, i in lines do put(l.cx, y + 1 + tp + i, ln, tk.ink)
	}
	return len(lines) + 2 + tp
}

@(private="file") block_nodes :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool, t: f32) -> int {
	n := len(m.nodes)
	if n == 0 do return 0
	tp := l.stack ? 1 : 0
	if !draw do return 1 + tp + n * 3
	hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
	putb(l.lx, y + 1, "STEPS", tk.ink3)
	for nd, i in m.nodes {
		ry := y + 1 + tp + i * 3
		if i > 0 do hline(l.cx, ry - 1, l.w, tk.line, "┄")
		pend := nd.state == .Pending
		putb(l.cx, ry, GREEK[i % len(GREEK)], pend ? tk.ink3 : tk.gold)
		status, sc := "DONE", tk.a700
		switch nd.state {
		case .Running: status, sc = strings.concatenate({spin[int(t * 8) % 4], " RUNNING"}, context.temp_allocator), tk.gold
		case .Pending: status, sc = "WAITING", tk.ink3
		case .Failed: status, sc = "NO", tk.coral
		case .Done:
		}
		put_r(l.cx + l.w, ry, status, sc)
		tw := l.w - 4 - cells(status) - 2
		put(l.cx + 4, ry, fit(upper(nd.title), tw), pend ? tk.ink2 : tk.ink)
		put(l.cx + 4, ry + 1, fit(nd.detail, l.w - 4), tk.ink2)
	}
	return 1 + tp + n * 3
}

@(private="file") block_result :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool, live: bool, ix: int) -> int {
	title := wrap(m.result.title, l.w - 2)
	nt := min(len(title), 2)
	blurb := wrap(m.result.blurb, l.w)
	nb := min(len(blurb), 2)
	h := 1 + 1 + nt + nb + 1 + 3 + 1
	if !draw do return h
	hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
	putb(l.lx, y + 1, "FOUND", tk.ink3)
	put(l.stack ? l.lx + 8 : l.cx, y + 1, upper(m.result.source), tk.ink3)
	stamp(m, l, y)
	yy := y + 2
	for ln, i in title[:nt] {
		put(l.cx, yy + i, "▌", tk.a500)
		putb(l.cx + 2, yy + i, ln, tk.ink)
	}
	yy += nt
	for ln, i in blurb[:nb] do put(l.cx, yy + i, ln, tk.ink2)
	yy += nb + 1
	// the one button, red and filled: a tab that rests is resumed, a page is opened
	label := m.result.tab != 0 ? "RESUME" : "OPEN"
	w1 := cells(label) + 4
	hv := live && hot(.Chat_Open, ix)
	fillc(l.cx, yy, w1, 3, hv ? tk.a700 : tk.a500)
	putb(l.cx + 2, yy + 1, label, ON_RED)
	if live do chit(.Chat_Open, ix, cr(l.cx, yy, w1, 3), m.result.tab != 0 ? act_of(.Open_Tab, m.result.tab) : act_of(.Open_Url, 0, m.result.url))
	return h
}

/// every block, from row y; returns the total height. With draw = false only
/// measures. A line with the day sits between messages of different days.
@(private="file") conversation :: proc(c: ^Chat, l: Lay, y0: int, draw: bool, t: f32, live: bool) -> int {
	y := y0
	prev := i64(0)
	// a long chat draws its newest messages; i stays the message's own index
	first := max(0, len(c.msgs) - CHAT_VIEW_MSGS)
	for m, j in c.msgs[first:] {
		i := first + j
		h: int
		if day_changed(prev, m.at) do y += block_day(day_label(m.at, now_seconds()), l, y, draw)
		if m.at > 0 do prev = m.at
		switch m.kind {
		case .Day: h = 0
		case .User: h = block_user(m, l, y, draw)
		case .Said: h = block_said(m, l, y, draw)
		case .Nodes: h = block_nodes(m, l, y, draw, t)
		case .Result: h = block_result(m, l, y, draw, live, i)
		}
		y += h
	}
	return y - y0
}

// ---------------------------------------------------------------- what the window lists

Shell_Tab :: struct {
	id:      int,
	title:   string,
	state:   Tab_State,
	site:    Site_Class,
	seen:    i64,
	at_time: int,
	active:  bool,
}

Shell_Chat :: struct {
	index:   int, // its place in chats.chats
	title:   string,
	updated: i64,
	active:  bool,
}

Shell_Space :: struct {
	id:      string, // "" is Home
	name:    string,
	color:   [4]f32,
	private: bool,
	active:  bool,
	tabs:    []Shell_Tab,
	chats:   []Shell_Chat,
}

/// the spaces with what is in each: Home, your spaces, and Private while it has anything
shell_spaces :: proc() -> []Shell_Space {
	chat_load()
	cur_space := chat_cur().space
	if !shell_chat_front() && b.current != nil do cur_space = b.current.container
	out := make([dynamic]Shell_Space, context.temp_allocator)
	build :: proc(id, name: string, color: [4]f32, private: bool, active: bool) -> Shell_Space {
		s := Shell_Space{id = id, name = name, color = color, private = private, active = active}
		tabs := make([dynamic]Shell_Tab, context.temp_allocator)
		for t in b.tabs {
			if t.container != id || tab_is_start(t) do continue
			host, _ := host_of(t.url, context.temp_allocator)
			title := len(t.title) > 0 ? t.title : display_url(t.url, context.temp_allocator)
			at_time := t.page != nil ? int(t.page.restore_time) : 0
			append(&tabs, Shell_Tab{id = t.id, title = title, state = tab_state_of(t), site = site_class(host), seen = t.seen, at_time = at_time, active = t == b.current && !shell_chat_front()})
		}
		slice.sort_by(tabs[:], proc(a, b: Shell_Tab) -> bool { return a.seen > b.seen })
		s.tabs = tabs[:]
		rows := make([dynamic]Shell_Chat, context.temp_allocator)
		for &c, i in chats.chats {
			if c.space != id || (len(c.msgs) == 0 && i != chats.cur) do continue
			append(&rows, Shell_Chat{index = i, title = chat_title(&c), updated = chat_updated(&c), active = i == chats.cur && shell_chat_front()})
		}
		slice.sort_by(rows[:], proc(a, b: Shell_Chat) -> bool { return a.updated > b.updated })
		s.chats = rows[:]
		return s
	}
	append(&out, build("", "Home", tk.a500, false, cur_space == ""))
	for k in containers do append(&out, build(k.id, k.name, space_color(k.color), false, cur_space == k.id))
	has_private := cur_space == PRIVATE_ID
	for t in b.tabs do if t.container == PRIVATE_ID do has_private = true
	for c in chats.chats do if c.space == PRIVATE_ID && len(c.msgs) > 0 do has_private = true
	if has_private do append(&out, build(PRIVATE_ID, "Private", tk.ink2, true, cur_space == PRIVATE_ID))
	return out[:]
}

// ---------------------------------------------------------------- the screen

/// the window: its top, the conversation or the page's frame, the spaces and
/// the input. live: it takes clicks and the composer's keys; not live, it is
/// only drawn (the check)
draw_shell :: proc(W, H: f32, c: ^Chat, spaces: []Shell_Space, t: f32, dt: f32, live := true, page: ^Tab = nil) {
	nc, nr := int(W / CW), int(H / CH)
	front := page == nil
	if live do chat_ui.card = front ? [4]f32{0, 0, W, H} : [4]f32{}
	// (the sheet of grid paper and its wash are the scene's own: nothing is painted over them)

	// ---- the top: where you are, and the window's own buttons
	m := nc >= 80 ? 4 : 2
	if live do hit(id(.Drag), cr(0, 0, nc, 3))
	if front {
		sname := "HOME"
		for s in spaces do if s.active do sname = upper(s.name)
		putb(m, 1, sname, tk.a700)
		put(m + cells(sname) + 1, 1, "/", tk.ink3)
		put(m + cells(sname) + 3, 1, fit(chat_title(c), nc - m - 30 - cells(sname)), tk.ink)
		hline(0, 2, nc, tk.edge)
		draw_conversation(nc, nr, c, t, dt, live)
		// the window's own buttons stand on a chip of glass, drawn after the conversation: the art (or the words) never runs under them
		fx := nc - m - 10 - (b.win.server_frame ? 0 : 13)
		glass_cells(fx - 2, 0, 14, 3, 0x5E_0000_0003)
		nav(.Set_Button, fx + 5, 1, "[SET]", {op = .Set, n = int(Set_Op.Open)}, true, sx.open ? tk.a700 : tk.ink)
		nav(.Go_Button, fx, 1, "[GO]", {op = .Focus_Address}, true, go.open ? tk.a700 : tk.ink)
	} else {
		draw_page_frame(nc, nr, page, dt, live)
	}
	if live && !b.win.server_frame {
		glyph := [3]string{"[_]", b.win.maximized ? "[▣]" : "[□]", "[×]"}
		ops := [3]Op{.Minimize, .Maximize, .Close_Window}
		ks := [3]Wid{.Frame_Min, .Frame_Max, .Frame_Close}
		for i in 0 ..< 3 {
			col := nc - 13 + i * 4
			if hot(ks[i]) do fillc(col, 1, 3, 1, tk.a50)
			put(col, 1, glyph[i], hot(ks[i]) ? tk.a700 : tk.ink2)
			chit(ks[i], 0, cr(col, 1, 3, 1), {op = ops[i]})
		}
	}

	// ---- the bottom: a click away from an open list closes it; the strip and
	// the input are drawn after, so they still answer
	if live && chat_ui.open do chit(.Scrim, 77, cr(0, 0, nc, nr), act_of(.Space, 0, chat_ui.open_id))
	if front do glass_cells(m - 1, nr - 6, nc - 2 * m + 2, 5, 0x5E_0000_0002) // the strip and the input stand on a pane of glass (its border above the strip): the art does not run under them
	draw_strip(nc, nr, spaces, live)
	draw_voice_line(m, nc - 2 * m, nr - 6, front)
	draw_composer(m, nr - 4, nc - 2 * m, front ? "Say where to go, or what you want to find" : "Say where to go next, or what to look up", live, dt)
	if chat_ui.open {
		draw_list(nc, nr, spaces, live)
	} else if live || len(go.comp) > 0 {
		// the names the words in the input mean, above it (go.odin)
		go_comp_draw(nc, nr, m, nc - 2 * m, nr - 5, live)
	}
}

/// the spaces, above the input, one after the other; each opens its list
@(private="file") draw_strip :: proc(nc, nr: int, spaces: []Shell_Space, live: bool) {
	row := nr - 5
	m := nc >= 80 ? 4 : 2
	x := m
	for s, i in spaces {
		count := len(s.tabs) + len(s.chats)
		name := upper(s.name)
		open := chat_ui.open && chat_ui.open_id == s.id
		w := 2 + cells(name) + (count > 0 ? 1 + cells(fmt.tprintf("%d", count)) : 0) + 2
		if x + w + 8 > nc - m do break
		hv := live && hot(.Chat_Space, i)
		if s.active || open || hv do fillc(x - 1, row, w + 1, 1, tk.a50)
		put(x, row, s.private ? "◆" : "■", s.private ? tk.ink2 : s.color)
		if s.active do putb(x + 2, row, name, tk.ink)
		else do put(x + 2, row, name, hv ? tk.ink : tk.ink2)
		cx := x + 2 + cells(name)
		if count > 0 {
			put(cx + 1, row, fmt.tprintf("%d", count), s.active ? tk.a700 : tk.ink3)
			cx += 1 + cells(fmt.tprintf("%d", count))
		}
		put(cx + 1, row, open ? "▾" : "▴", s.active || open ? tk.a700 : tk.ink3)
		if live {
			// remember where the list belongs: under this chip's column
			if open do chat_ui.list_x = x
			chit(.Chat_Space, i, cr(x - 1, row, w + 1, 1), act_of(.Space, 0, s.id))
		}
		x += w + 2
	}
	// a space of your own: as many as you like
	hv := live && hot(.Chat_Space_Add)
	put(x, row, "+ SPACE", hv ? tk.a700 : tk.ink3)
	if live {
		chat_ui.anchor = {f32(x) * CW, f32(row) * CH, 0, 0}
		chit(.Chat_Space_Add, 0, cr(x - 1, row, 9, 1), act_of(.Space_Add))
	}
}

/// a space's list, opened above its chip: its tabs, then its chats. No tab
/// has a close here; a tab ends when you tell Iris you are done with it.
@(private="file") draw_list :: proc(nc, nr: int, spaces: []Shell_Space, live: bool) {
	sp: Shell_Space
	found := false
	for s in spaces do if s.id == chat_ui.open_id {
		sp, found = s, true
	}
	if !found do return
	// the tabs are in the sidebar when there is one beside a page; this list shows
	// them only where there is none (the chat in front, or a window too narrow)
	tabs_shown := shell_chat_front() || side_mode(nc) == .Off
	if !tabs_shown do sp.tabs = nil
	w := min(64, nc - 4)
	x := clamp(chat_ui.list_x - 1, 1, max(1, nc - w - 1))
	now := now_seconds()
	room := max(4, nr - 5 - 5)
	// rows: a header, TABS and its rows, CHATS and its rows, and the new-chat row
	nt := min(len(sp.tabs), max(1, (room - 6) / 2))
	nch := min(len(sp.chats), max(1, room - 6 - nt))
	h := 1 + (tabs_shown ? 1 + (len(sp.tabs) == 0 ? 1 : nt + (len(sp.tabs) > nt ? 1 : 0)) : 0) + 1 + (len(sp.chats) == 0 ? 0 : nch + (len(sp.chats) > nch ? 1 : 0)) + 1 + 1
	y := nr - 6 - h + 1
	glass_cells(x, y, w, h, 0x5A_CE00_0001, glass_enter(0x5A_CE00_0001, true))
	if live do chit(.Chat_Row, -1, cr(x, y, w, h)) // the list itself takes the click
	title := strings.concatenate({" ", upper(sp.name), " "}, context.temp_allocator)
	fillc(x + 1, y, cells(title) + 2, 1, tk.paper)
	putb(x + 2, y, title, tk.ink)
	yy := y + 1
	if tabs_shown {
		putb(x + 2, yy, "Α", tk.gold)
		put(x + 5, yy, "TABS", tk.ink3)
		yy += 1
		if len(sp.tabs) == 0 {
			put(x + 5, yy, "None open. Say where to go.", tk.ink3)
			yy += 1
		}
	}
	for tb, i in sp.tabs {
		if i >= nt {
			put(x + 5, yy, fmt.tprintf("and %d more", len(sp.tabs) - nt), tk.ink3)
			yy += 1
			break
		}
		hv := live && hot(.Chat_Tab, tb.id)
		if tb.active || hv do fillc(x + 1, yy, w - 2, 1, tk.a50)
		if tb.active do put(x + 1, yy, "▌", tk.a500)
		put(x + 3, yy, tb.state == .Live ? "●" : "○", tb.state == .Live ? tk.a500 : tk.ink3)
		right := tb.state == .Resting && tb.at_time > 0 ? fmt.tprintf("▶ %d:%02d", tb.at_time / 60, tb.at_time % 60) : ago_label(tb.seen, now)
		put_r(x + w - 2, yy, right, tk.ink3)
		put(x + 5, yy, fit(tb.title, w - 8 - cells(right)), tb.active ? tk.ink : tk.ink2)
		if live do chit(.Chat_Tab, tb.id, cr(x + 1, yy, w - 2, 1), act_of(.Open_Tab, tb.id))
		yy += 1
	}
	yy += 1
	putb(x + 2, yy - 1, "Β", tk.gold)
	put(x + 5, yy - 1, "CHATS", tk.ink3)
	for ch, i in sp.chats {
		if i >= nch {
			put(x + 5, yy, fmt.tprintf("and %d more", len(sp.chats) - nch), tk.ink3)
			yy += 1
			break
		}
		hv := live && hot(.Chat_Row, ch.index)
		if ch.active || hv do fillc(x + 1, yy, w - 2, 1, tk.a50)
		if ch.active do put(x + 1, yy, "▌", tk.a500)
		right := ago_label(ch.updated, now)
		put_r(x + w - 2, yy, right, tk.ink3)
		put(x + 5, yy, fit(ch.title, w - 8 - cells(right)), ch.active ? tk.ink : tk.ink2)
		if live do chit(.Chat_Row, ch.index, cr(x + 1, yy, w - 2, 1), act_of(.Row, ch.index))
		yy += 1
	}
	hv := live && hot(.Chat_New_Chat)
	put(x + 5, yy, "+ New chat in this space", hv ? tk.a700 : tk.ink2)
	if live do chit(.Chat_New_Chat, 0, cr(x + 1, yy, w - 2, 1), act_of(.New_Chat, 0, sp.id))
}

/// the one input: a box with a prompt, the field, the red SEND, and beside it
/// small boxes: the mic (hold it to speak), the speaker (on reads the replies
/// aloud), the palette, and the downloads. Where each goes: composer_cols.
@(private="file") draw_composer :: proc(col, row, w: int, placeholder: string, live: bool, dt: f32) {
	focused := live && ui.focus == .Start
	cols := composer_cols(col, w)
	bw := cols.field
	box(col, row, bw, 3, focused ? tk.gold : tk.edge, focused)
	put(col + 2, row + 1, ">", tk.a700)
	draft := live ? line_string(&ui.start) : ""
	fw := bw - 6
	if len(draft) == 0 do put(col + 4, row + 1, fit(placeholder, fw), tk.ink3)
	if live {
		hit(id(.Start_Field), cr(col + 1, row, bw - 1, 3), {}, .Text)
		draw_field(&ui.start, cr(col + 4, row + 1, fw, 1), SIZE, "", dt)
	}
	hv := live && hot(.Chat_Send)
	fillc(cols.send, row, SEND_W, 3, hv ? tk.a700 : tk.a500)
	putb(cols.send + 1, row + 1, "SEND ↵", ON_RED)
	if live do chit(.Chat_Send, 0, cr(cols.send, row, SEND_W, 3), act_of(.Send))
	if cols.mic >= 0 {
		// the mic: a dot, red while it listens (and the box filled)
		listening := voice.mic == .Held || voice.mic == .Latched
		mv := live && hot(.Chat_Mic)
		if listening {
			fillc(cols.mic, row, BUTTON_W, 3, mv ? tk.a700 : tk.a500)
			putb(cols.mic + 2, row + 1, "●", ON_RED)
		} else {
			box(cols.mic, row, BUTTON_W, 3, mv ? tk.a700 : tk.edge)
			put(cols.mic + 2, row + 1, voice.mic == .Finishing ? "…" : "●", voice_hearing_ready() ? tk.ink2 : tk.line)
		}
		if live do chit(.Chat_Mic, 0, cr(cols.mic, row, BUTTON_W, 3), act_of(.Mic))
		// the speaker: a note, in the accent while the replies are read aloud
		on := voice_speaker_on()
		sv := live && hot(.Chat_Speaker)
		box(cols.speaker, row, BUTTON_W, 3, sv ? tk.a700 : (on ? tk.a500 : tk.edge), on)
		put(cols.speaker + 2, row + 1, "♪", on ? tk.a700 : tk.ink3)
		if live do chit(.Chat_Speaker, 0, cr(cols.speaker, row, BUTTON_W, 3), act_of(.Speaker))
	}
	if cols.palette >= 0 {
		pv := live && hot(.Chat_Palette)
		box(cols.palette, row, BUTTON_W, 3, pv ? tk.a700 : tk.edge)
		put(cols.palette + 2, row + 1, "■", tk.a500)
		if live do chit(.Chat_Palette, 0, cr(cols.palette, row, BUTTON_W, 3), act_of(.Palette))
		dv := live && hot(.Chat_Downloads)
		box(cols.downloads, row, BUTTON_W, 3, dv ? tk.a700 : tk.edge)
		busy := downloads_active() > 0 || b.unseen_downloads > 0
		put(cols.downloads + 2, row + 1, "↓", busy ? tk.a700 : tk.ink2)
		if live do chit(.Chat_Downloads, 0, cr(cols.downloads, row, BUTTON_W, 3), act_of(.Downloads))
	}
}

/// What voice says, in the row above the strip (the one between it and the
/// conversation): LISTENING and what is heard so far, READING, SPEAKING, or a note
/// (how to install, what was heard). One or two lines.
@(private="file") draw_voice_line :: proc(col, w, row: int, front: bool) {
	label, text := voice_line()
	if len(label) == 0 || w < 24 do return
	lines := wrap(text, w - cells(label) - 3)
	if len(lines) > (front ? 2 : 1) do lines = lines[:front ? 2 : 1]
	n := len(lines)
	if front do fillc(col - 1, row - n + 1, w + 2, n, {1, 1, 1, 0.6}) // over the end of the conversation
	putb(col, row - n + 1, label, label == "LISTENING" ? tk.a700 : tk.gold)
	for ln, i in lines do put(col + cells(label) + 2, row - n + 1 + i, ln, tk.ink2)
}

/// things to say, as bracketed sentences to start from
@(private="file") EXAMPLES := [?]string{"open odin-lang.org", "watch rust talks on youtube", "what did I read yesterday"}

@(private="file") draw_examples :: proc(col, row, w: int, live: bool) {
	x := col
	for ex, i in EXAMPLES {
		cw := cells(ex) + 2
		if x + cw > col + w do break
		hv := live && hot(.Chat_Chip, i)
		put(x, row, "[", tk.ink3)
		put(x + 1, row, ex, hv ? tk.ink : tk.a700)
		put(x + 1 + cells(ex), row, "]", tk.ink3)
		if live do chit(.Chat_Chip, i, cr(x, row, cw, 1), act_of(.Example, 0, ex))
		x += cw + 2
	}
}

@(private="file") draw_conversation :: proc(nc, nr: int, c: ^Chat, t, dt: f32, live: bool) {
	if len(c.msgs) == 0 {
		// the poster: the banner and the words on the left, the whole artwork on the right
		s := min(f32(nr) * CH / (HERO_ROWS * CH), 0.66 * f32(nc) * CW / (HERO_COLS * CW), 1.0)
		show_hero := s >= 0.26
		hero_px := show_hero ? HERO_COLS * CW * s : 0
		hero_cols := int(hero_px / CW) + 1
		x := nc >= 80 ? 4 : 2
		tw := nc - x - hero_cols - 3
		if show_hero do iris_art_draw(iris_art_pose(), {f32(nc) * CW - hero_px, 0, hero_px, f32(nr) * CH}, iris_art_colours())
		poster = {}
		y := max(3, (nr - 34) / 3)
		put(x, y, "ΙΡΙΣ  ΑΓΓΕΛΟΣ", tk.gold)
		hline(x + 16, y, min(tw, 44) - 16, tk.line, "┄")
		if y + 8 < nr - 8 {
			// the banner is 50 cells wide: it needs the room up to the art (the art's left edge is a faint ring)
			poster.banner_big, poster.banner_row = tw >= 46, y + 2
			if tw >= 46 {
				banner(x, y + 2, "WHERE TO?", tk.ink)
			} else {
				putb(x, y + 3, "WHERE TO?", tk.ink)
			}
		} else do putb(x, y + 2, "WHERE TO?", tk.ink)
		if y + 11 < nr - 8 do meander(x, y + 9, max(4, min(tw, 52) / 4 * 4), tk.gold)
		if y + 15 < nr - 8 {
			for ln, i in wrap("Say it the way you would to a person. Iris opens, searches, remembers, and checks each step before it does it.", max(16, min(tw, 52))) do put(x, y + 12 + i, ln, tk.ink2)
		}
		draw_examples(x, nr - 7, max(20, min(tw, 70)), live)
		return
	}
	m := nc >= 80 ? 4 : 2
	g := max(4, (nc - 8 - 22) / 12)
	lay := Lay{lx = m, cx = m + 2 * (g + 2), w = min(6 * g + 10, nc - m - 4 - 2 * (g + 2))}
	if nc < 100 do lay = Lay{lx = m, cx = m, w = max(16, nc - 2 * m), stack = true}
	top, bottom := 3, nr - 6
	total := conversation(c, lay, 0, false, t, false)
	view := bottom - top
	srow := 0
	if live {
		chat_ui.total = f32(total) * CH
		chat_ui.viewport = f32(view) * CH
		chat_ui.scroll = clamp(chat_ui.scroll, 0, max(0, chat_ui.total - chat_ui.viewport))
		srow = int(chat_ui.scroll / CH + 0.5)
	}
	y0 := bottom - total + srow
	clip_push(cr(0, top, nc, view))
	conversation(c, lay, y0, true, t, live)
	clip_pop()
}

/// a button of the page's header: [<]
@(private="file") nav :: proc(k: Wid, col, row: int, glyph: string, a: Action, on := true, color := [4]f32{}) {
	hv := on && hot(k)
	c := !on ? tk.line : hv ? tk.a700 : (color.a > 0 ? color : tk.ink)
	put(col, row, glyph, c)
	if on do chit(k, 0, cr(col, row, cells(glyph), 1), a)
}

@(private="file") draw_page_frame :: proc(nc, nr: int, page: ^Tab, dt: f32, live: bool) {
	// the header: back, forward, reload, then where this tab is
	x := 2
	nav(.Back, x, 1, "[<]", {op = .Back}, page.can_back)
	nav(.Forward, x + 4, 1, "[>]", {op = .Forward}, page.can_forward)
	nav(.Reload, x + 8, 1, page.loading ? "[■]" : "[↻]", {op = page.loading ? .Stop : .Reload})
	// on the right: go, settings, chat, shield, reader (and done, where no tab list is). The
	// window's own buttons are at the end when the compositor draws no frame
	s := settings()
	host, _ := host_of(page.url, context.temp_allocator)
	on_here := s.shields && shields_on_for(host)
	rx := nc - 2
	if !b.win.server_frame do rx -= 14
	if side_mode(nc) == .Off {
		rx -= 6
		nav(.Chat_Util, rx, 1, "[DONE]", act_of(.Finish_Page))
		rx -= 1
	}
	rx -= 5
	nav(.Set_Button, rx, 1, "[SET]", {op = .Set, n = int(Set_Op.Open)}, true, sx.open ? tk.a700 : tk.ink)
	rx -= 5
	nav(.Go_Button, rx, 1, "[GO]", {op = .Focus_Address}, true, go.open ? tk.a700 : tk.ink)
	rx -= 7
	nav(.Chat_Util, rx, 1, "[CHAT]", act_of(.To_Chat))
	rx -= 9
	nav(.Shield, rx, 1, !s.shields ? "[SHIELD-]" : "[SHIELD+]", {op = .Toggle_Panel, n = int(Panel.Shields)}, true, on_here ? tk.ink : tk.ink3)
	if page.article || page.reader {
		rx -= 9
		nav(.Reader_Button, rx, 1, "[READER]", {op = .Command, n = int(Command.Reader)}, true, page.reader ? tk.a700 : tk.ink3)
	}
	tx := x + 13
	if page.sandboxed {
		put(tx, 1, "!", tk.coral)
		tx += 2
	} else if tab_is_private(page) {
		put(tx, 1, "◆", tk.ink2)
		tx += 2
	} else if k, has := container_get(page.container); has {
		put(tx, 1, "■", space_color(k.color))
		tx += 2
	}
	// where this tab is: the site's name large, under it the domain small and
	// the state of the connection, then the page's own title
	tmax := rx - tx - 2
	sname := site_name_of(page.url, page.title)
	if len(sname) == 0 do sname = display_url(page.url, context.temp_allocator)
	ck_putb(tx, 1, fit(sname, int(f32(max(tmax, 1)) / 1.25)), tk.ink, 1.25)
	domain := site_domain_of(page.url)
	if len(domain) == 0 do domain = host
	mark, mc := url_state_mark(page.url)
	put_low(tx, 2, fit(domain, tmax), tk.ink3)
	mx := tx + cells(domain) + 1
	if len(mark) > 0 && mx + cells(mark) < tmax + tx {
		put_low(mx, 2, mark, mc)
		mx += cells(mark) + 2
		if len(page.title) > 0 && page.title != sname && mx + 8 < tmax + tx do put_low(mx, 2, fit(page.title, tmax + tx - mx), tk.ink3)
	}
	// a rule; while the page loads, the accent runs along it
	hline(1, 3, nc - 2, tk.edge)
	if page.loading {
		n := int(f32(nc - 2) * f32(max(0.08, page.progress)))
		hline(1, 3, n, tk.a500, "━")
	}
	// the page is drawn by the scene, inside this frame (right of the tab sidebar)
	sc := side_cols(nc)
	box(1 + sc, 4, nc - 2 - sc, nr - 10, tk.edge)
	draw_sidebar(nc, nr, page, live)
}


// ---------------------------------------------------------------- a sample, for the render check

chat_demo :: proc() -> (ch: Chat, spaces: []Shell_Space) {
	DAY :: i64(86400)
	now := now_seconds()
	append(&ch.msgs, Chat_Msg{kind = .User, text = "what did I watch yesterday", at = now - DAY - 3600})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, at = now - DAY - 3600, nodes = nodes_of({.History, "RECALL", "2 sources, yesterday", "", .Done}, {.Sparkle, "PLAN", "rules: recall", "", .Done}, {.Check, "CHECK", "1 step agrees with what is open", "", .Done}, {.Search, "LOOK IT UP", "yesterday", "", .Done})})
	append(&ch.msgs, Chat_Msg{kind = .Said, text = "2 things, from yesterday.", at = now - DAY - 3600})
	append(&ch.msgs, Chat_Msg{kind = .Result, at = now - DAY - 3600, result = {thumb = "lofi beats - YouTube", title = "lofi beats - YouTube", source = "youtube.com", blurb = "An open tab, last seen YESTERDAY 21:10.", url = "https://www.youtube.com/watch?v=1", tab = 2}})
	append(&ch.msgs, Chat_Msg{kind = .User, text = "open odin-lang.org", at = now - 300})
	append(&ch.msgs, Chat_Msg{kind = .Nodes, at = now - 300, nodes = nodes_of({.Globe, "OPEN THE PAGE", "odin-lang.org", "", .Done})})
	append(&ch.msgs, Chat_Msg{kind = .Said, text = "Opening odin-lang.org.", at = now - 300})
	sp := make([]Shell_Space, 4)
	sp[0] = {id = "", name = "Home", color = tk.a500, active = true}
	sp[0].tabs = {{id = 1, title = "Odin Programming Language", state = .Live, seen = now - 300, active = false}, {id = 2, title = "lofi beats - YouTube", state = .Resting, site = .Video, seen = now - DAY, at_time = 754}, {id = 3, title = "Pull requests", state = .Resting, seen = now - 3 * 3600}}
	sp[0].chats = {{index = 0, title = "what did I watch yesterday", updated = now - 300, active = true}, {index = 1, title = "Flights to Madrid", updated = now - 2 * DAY}}
	sp[1] = {id = "w", name = "Work", color = space_colors()[3]}
	sp[1].tabs = {{id = 4, title = "Docs", state = .Live, seen = now - 60}}
	sp[2] = {id = "s", name = "Study", color = space_colors()[1]}
	sp[3] = {id = PRIVATE_ID, name = "Private", private = true}
	return ch, sp
}

// ---------------------------------------------------------------- the ornament's invariant

Arm :: enum u8 { Left, Right, Up, Down }

/// which sides of its cell a box-drawing character reaches (only the ones the ornaments use)
box_arms :: proc(r: rune) -> bit_set[Arm] {
	switch r {
	case '─': return {.Left, .Right}
	case '│': return {.Up, .Down}
	case '┌': return {.Right, .Down}
	case '┐': return {.Left, .Down}
	case '└': return {.Right, .Up}
	case '┘': return {.Left, .Up}
	case '┬': return {.Left, .Right, .Down}
	case '┴': return {.Left, .Right, .Up}
	case '├': return {.Up, .Down, .Right}
	case '┤': return {.Up, .Down, .Left}
	case '┼': return {.Left, .Right, .Up, .Down}
	}
	return {}
}

/// the invariant: the Greek key's top line is one line, however many units are laid side
/// by side. A unit that ends in a corner and a next one that starts with a corner leave
/// a cell of nothing between them, and each hook then looks like a stray bracket (what
/// the first version did). Repeating it must join: the last character of the top row
/// reaches to the right, the first reaches to the left, and the row is only line characters.
@(test) test_the_greek_key_runs_on :: proc(t: ^testing.T) {
	first, last: rune
	n := 0
	for r in MEANDER_TOP {
		if n == 0 do first = r
		last = r
		n += 1
		testing.expectf(t, card(box_arms(r)) >= 2, "the key's top row has %v, which is no line character", r)
	}
	testing.expect(t, .Right in box_arms(last), "the key's top row does not reach to the right: the next unit starts a cell late")
	testing.expect(t, .Left in box_arms(first), "the key's top row does not reach to the left: the last unit ends a cell early")
	// and the two rows are as wide as each other (a unit is a whole number of cells, equal in both)
	testing.expect_value(t, utf8.rune_count_in_string(MEANDER_TOP), utf8.rune_count_in_string(MEANDER_LOW))
}
