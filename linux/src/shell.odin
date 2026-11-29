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
// The rail is on the left (spaces, tabs, chats); on the right the
// conversation, or a page in a frame of its own. The one input is the
// composer: what you type there is run by command.odin.
package iris

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

/// one cell: DejaVu Sans Mono at SIZE is 0.602 em wide and 1.164 em high, so
/// the box-drawing characters of consecutive rows meet
SIZE :: f32(15.46)
CW :: f32(9.3077)
CH :: f32(18)
BASE :: f32(14.35) // from the top of a row to its baseline

RAIL_C :: 30 // the rail's width in cells
RAIL_W :: f32(RAIL_C) * CW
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

shell_rail_w :: proc(w: f32) -> f32 { return w >= 820 ? RAIL_W : 0 }

/// where a page goes: inside its frame, between the header and the slim composer
shell_page_rect :: proc(w, h: f32) -> [4]f32 {
	rc := w >= 820 ? RAIL_C : 0
	nc, nr := int(w / CW), int(h / CH)
	return {f32(rc + 1) * CW, 5 * CH, f32(max(0, nc - rc - 2)) * CW, f32(max(0, nr - 5 - 6)) * CH}
}

GREEK := [?]string{"Α", "Β", "Γ", "Δ", "Ε", "Ζ", "Η", "Θ"}

// ---------------------------------------------------------------- the art
// ASCII made from the engraving (tools: see the 3.4.0 notes): her face by day
// (dark characters on cream) and by night (light characters on dark), and her eye.

@(private="file") HERO_TXT := [2]string{#load("../resources/ascii-hero-light.txt", string), #load("../resources/ascii-hero-dark.txt", string)}
@(private="file") HERO_CLS := [2]string{#load("../resources/ascii-hero-light.cls", string), #load("../resources/ascii-hero-dark.cls", string)}
@(private="file") HERO_PAL := [2]string{#load("../resources/ascii-hero-light.pal", string), #load("../resources/ascii-hero-dark.pal", string)}
@(private="file") EYE := #load("../resources/ascii-eye.txt", string)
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

@(private="file") draw_hero :: proc(x, y, s: f32) {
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

/// the Greek key: two rows of hooks, n cells wide
@(private="file") meander :: proc(col, row, n: int, c: [4]f32) {
	a := rep("┌──┐", n / 4)
	d := rep("│ ┌┘", n / 4)
	put(col, row, a, c)
	put(col, row + 1, d, c)
}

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

/// a line of text in which a leading /command is the accent
@(private="file") rich :: proc(line: string, col, row: int) {
	if strings.has_prefix(line, "/") {
		sp := strings.index_byte(line, ' ')
		if sp < 0 {
			putb(col, row, line, tk.a700)
			return
		}
		putb(col, row, line[:sp], tk.a700)
		put(col + cells(line[:sp]), row, line[sp:], tk.ink)
		return
	}
	put(col, row, line, tk.ink)
}

/// the width of a text in cells, for wrapping
@(private="file") wrap :: proc(s: string, n: int) -> []string {
	return wrap_text(s, SIZE, f32(n) * CW + 0.5, .Regular, .Mono)
}

// ---------------------------------------------------------------- the conversation
// Each block is a row of the grid: a rule, a label on the left, the words on the
// content column. Each takes the columns and the row it starts at, and returns
// its height in rows; with draw = false it only measures.

Lay :: struct { lx, cx, w: int, stack: bool } // the label's column, the content's column, the content's width; stack: on a narrow window the label sits above its content

@(private="file") spin := [4]string{"|", "/", "─", "\\"}

@(private="file") block_day :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool) -> int {
	if draw {
		put(l.lx, y + 1, upper(m.text), tk.ink3)
		hline(l.lx + cells(m.text) + 2, y + 1, l.cx + l.w - (l.lx + cells(m.text) + 2), tk.line, "┄")
	}
	return 3
}

@(private="file") block_user :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool) -> int {
	lines := wrap(m.text, l.w)
	tp := l.stack ? 1 : 0
	if draw {
		hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
		putb(l.lx, y + 1, "YOU", tk.ink3)
		for ln, i in lines do rich(ln, l.cx, y + 1 + tp + i)
	}
	return len(lines) + 2 + tp
}

@(private="file") block_said :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool) -> int {
	lines := wrap(m.text, l.w)
	tp := l.stack ? 1 : 0
	if draw {
		hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
		putb(l.lx, y + 1, "IRIS", tk.a700)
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
	putb(l.lx, y + 1, "ACTION", tk.ink3)
	for nd, i in m.nodes {
		ry := y + 1 + tp + i * 3
		if i > 0 do hline(l.cx, ry - 1, l.w, tk.line, "┄")
		pend := nd.state == .Pending
		putb(l.cx, ry, GREEK[i % len(GREEK)], pend ? tk.ink3 : tk.gold)
		status, sc := "DONE", tk.a700
		switch nd.state {
		case .Running: status, sc = strings.concatenate({spin[int(t * 8) % 4], " RUNNING"}, context.temp_allocator), tk.gold
		case .Pending: status, sc = "WAITING", tk.ink3
		case .Failed: status, sc = "FAILED", tk.coral
		case .Done:
		}
		put_r(l.cx + l.w, ry, status, sc)
		tw := l.w - 4 - cells(status) - 2
		put(l.cx + 4, ry, fit(upper(nd.title), tw), pend ? tk.ink2 : tk.ink)
		put(l.cx + 4, ry + 1, fit(nd.detail, l.w - 4), tk.ink2)
	}
	return 1 + tp + n * 3
}

@(private="file") block_result :: proc(m: Chat_Msg, l: Lay, y: int, draw: bool, live: bool) -> int {
	title := wrap(m.result.title, l.w - 2)
	nt := min(len(title), 2)
	blurb := wrap(m.result.blurb, l.w)
	nb := min(len(blurb), 2)
	w1 := cells("OPEN IN PEEK") + 4
	w2 := cells("OPEN IN THIS TAB") + 4
	below := w1 + 2 + w2 > l.w // two buttons side by side, or one over the other
	h := 1 + 1 + nt + nb + 1 + 3 + 1 + (below ? 3 : 0)
	if !draw do return h
	hline(l.lx, y, l.cx + l.w - l.lx, tk.edge)
	putb(l.lx, y + 1, "FOUND", tk.ink3)
	put(l.stack ? l.lx + 8 : l.cx, y + 1, upper(m.result.source), tk.ink3)
	yy := y + 2
	for ln, i in title[:nt] {
		put(l.cx, yy + i, "▌", tk.a500)
		putb(l.cx + 2, yy + i, ln, tk.ink)
	}
	yy += nt
	for ln, i in blurb[:nb] do put(l.cx, yy + i, ln, tk.ink2)
	yy += nb + 1
	// two buttons: the red one filled, the other boxed
	l1 := "OPEN IN PEEK"
	fillc(l.cx, yy, w1, 3, tk.a500)
	putb(l.cx + 2, yy + 1, l1, ON_RED)
	if live do chit(.Chat_Peek, 1, cr(l.cx, yy, w1, 3), act_of(.Peek, 0, m.result.url))
	l2 := "OPEN IN THIS TAB"
	x2, y2 := l.cx + w1 + 2, yy
	if below do x2, y2 = l.cx, yy + 3
	if live && hot(.Chat_Open) do fillc(x2, y2, w2, 3, tk.a50)
	box(x2, y2, w2, 3, tk.ink)
	putb(x2 + 2, y2 + 1, l2, tk.ink)
	if live do chit(.Chat_Open, 0, cr(x2, y2, w2, 3), act_of(.Open_Tab, 0, m.result.url))
	return h
}

/// every block, from row y; returns the total height. With draw = false only measures.
@(private="file") conversation :: proc(c: ^Chat, l: Lay, y0: int, draw: bool, t: f32, live: bool) -> int {
	y := y0
	for m in c.msgs {
		h: int
		switch m.kind {
		case .Day: h = block_day(m, l, y, draw)
		case .User: h = block_user(m, l, y, draw)
		case .Said: h = block_said(m, l, y, draw)
		case .Nodes: h = block_nodes(m, l, y, draw, t)
		case .Result: h = block_result(m, l, y, draw, live)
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


// ---------------------------------------------------------------- the screen

/// the window: its rail, its top, and the chat or the page's frame. live: it
/// takes clicks and the composer's keys; not live, it is only drawn (the check)
draw_shell :: proc(W, H: f32, c: ^Chat, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, container: string, t: f32, dt: f32, live := true, page: ^Tab = nil) {
	nc, nr := int(W / CW), int(H / CH)
	rail := W >= 820
	rc := rail ? RAIL_C : 0
	front := page == nil
	if live do chat_ui.card = front ? [4]f32{0, 0, W, H} : [4]f32{}
	if front do fillc(0, 0, nc + 1, nr + 1, tk.paper) // under a page, the scene's own ground shows
	if rail do draw_rail(nc, nr, pins, rows, tabs, live)

	// ---- the top: where you are, and the window's own buttons
	m := rc + 4
	if live do hit(id(.Drag), cr(rc, 0, nc - rc, 3))
	if front {
		cname := "HOME"
		if k, has := container_get(container); has do cname = upper(k.name)
		putb(m, 1, cname, tk.a700)
		put(m + cells(cname) + 1, 1, "/", tk.ink3)
		put(m + cells(cname) + 3, 1, fit(chat_title(c), nc - m - 18 - cells(cname)), tk.ink)
		hline(rc, 2, nc - rc, tk.edge)
		draw_conversation(nc, nr, rc, c, t, dt, live)
	} else {
		draw_page_frame(nc, nr, rc, page, dt, live)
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
}

@(private="file") section :: proc(col, row: int, letter, title: string, w: int, plus: Wid, plus_i: int, a: Action, live: bool) {
	putb(col, row, letter, tk.gold)
	put(col + 3, row, title, tk.ink3)
	hl := live && hot(plus, plus_i)
	put(col + w - 3, row, "[+]", hl ? tk.ink : tk.a700)
	if live do chit(plus, plus_i, cr(col + w - 4, row, 5, 1), a)
}

@(private="file") draw_rail :: proc(nc, nr: int, pins: []Rail_Pin, rows: []Rail_Chat, tabs: []Rail_Tab, live: bool) {
	rc := RAIL_C
	fillc(0, 0, rc, nr + 1, tk.rail)
	for r in 0 ..< nr do put(rc - 1, r, "│", tk.edge)
	if live do hit(id(.Drag), cr(0, 0, rc - 1, 7))
	// the brand: her eye, and the name
	draw_art(EYE, 2 * CW, 1 * CH, 1, tk.a500)
	putb(18, 2, "I R I S", tk.ink)
	put(18, 3, "ΑΓΓΕΛΟΣ", tk.gold)
	put(18, 4, fmt.tprintf("v%s", BUILD_VERSION), tk.ink3)
	meander(2, 8, 24, tk.gold)

	// the search: a line, not a box
	put(2, 11, "/", tk.a700)
	put(4, 11, "Search or command", tk.ink3)
	put_r(rc - 2, 11, "^K", tk.ink3)
	hline(2, 12, rc - 5, tk.edge)
	if live do chit(.Chat_Search, 0, cr(1, 10, rc - 3, 3), act_of(.Search))

	foot := nr - (extensions_enabled() ? 6 : 5)
	y := 14
	section(2, y, "Α", "SPACES", rc - 3, .Chat_New_Space, 0, act_of(.New_Space), live)
	y += 1
	for p, i in pins {
		if i >= 5 do break
		if p.active {
			fillc(0, y, rc - 1, 1, tk.a50)
			put(0, y, "▌", tk.a500)
		}
		put(2, y, p.private ? "◆" : "■", p.private ? tk.ink2 : p.color)
		put(4, y, fit(p.name, rc - 11), p.active ? tk.ink : tk.ink2)
		if p.active do put(4, y, fit(p.name, rc - 11), tk.ink)
		if p.tabs > 0 do put_r(rc - 2, y, fmt.tprintf("%d", p.tabs), p.active ? tk.a700 : tk.ink3)
		if live do chit(.Chat_Pin, i, cr(0, y, rc - 1, 1), act_of(.Pin, i, p.id))
		y += 1
	}
	chat_ui.anchor = {f32(rc) * CW - 24, f32(y) * CH, 0, 0}
	put(2, y, "+", tk.a700)
	put(4, y, "New space", tk.a700)
	if live do chit(.Chat_New_Space, 1, cr(0, y, rc - 1, 1), act_of(.New_Space))
	y += 2

	room := foot - y - 4
	n_tabs := min(len(tabs), max(1, room / 2))
	section(2, y, "Β", "TABS", rc - 3, .Chat_New_Chat, 1, act_of(.New_Tab), live)
	y += 1
	for tb, i in tabs {
		if i >= n_tabs {
			put(4, y, fmt.tprintf("and %d more", len(tabs) - n_tabs), tk.ink3)
			y += 1
			break
		}
		hv := live && (hot(.Chat_Tab, tb.id) || hot(.Chat_Tab_Close, tb.id))
		if tb.active {
			fillc(0, y, rc - 1, 1, tk.a50)
			put(0, y, "▌", tk.a500)
		} else if hv do fillc(0, y, rc - 1, 1, tk.a50)
		dot := tb.private ? "◆" : tb.has_color ? "■" : "□"
		put(2, y, dot, tb.private ? tk.ink2 : tb.has_color ? tb.color : tk.ink3)
		show_x := tb.active || hv
		put(4, y, fit(tb.title, rc - 4 - (show_x ? 6 : 3)), tb.active ? tk.ink : tk.ink2)
		if live {
			chit(.Chat_Tab, tb.id, cr(0, y, rc - 1, 1), act_of(.Tab, tb.id))
			if show_x {
				put(rc - 4, y, "×", hot(.Chat_Tab_Close, tb.id) ? tk.a700 : tk.ink3)
				chit(.Chat_Tab_Close, tb.id, cr(rc - 5, y, 3, 1), {op = .Close_Tab, n = tb.id})
			}
		}
		y += 1
	}
	y += 1
	section(2, y, "Γ", "CHATS", rc - 3, .Chat_New_Chat, 0, act_of(.New_Chat), live)
	y += 1
	for r in rows {
		if y + 1 > foot - 1 do break
		if r.active {
			fillc(0, y, rc - 1, 1, tk.a50)
			put(0, y, "▌", tk.a500)
		}
		put(2, y, fit(r.title, rc - 5), r.active ? tk.ink : tk.ink2)
		if live do chit(.Chat_Row, r.index, cr(0, y, rc - 1, 1), act_of(.Row, r.index))
		y += 1
	}

	// the foot: downloads, and the palette
	hline(2, foot, rc - 5, tk.edge)
	fy := foot + 1
	if extensions_enabled() {
		put(2, fy, "+ ADD-ONS", hot(.Addons) ? tk.a700 : tk.ink2)
		if live do chit(.Addons, 0, cr(1, fy, rc - 3, 1), {op = .Toggle_Panel, n = int(Panel.Addons)})
		fy += 1
	}
	put(2, fy, "↓ DOWNLOADS", hot(.Downloads) ? tk.a700 : tk.ink2)
	if live do chit(.Downloads, 0, cr(1, fy, rc - 3, 1), {op = .Toggle_Panel, n = int(Panel.Downloads)})
	n, _ := palette_by_name(settings().palette)
	pn := upper(n == .Sanguine && theme.dark ? "Sanguine night" : palette_title(n))
	put(2, fy + 1, "■", tk.a500)
	put(4, fy + 1, fit(pn, rc - 7), hot(.Chat_Util, 1) ? tk.a700 : tk.ink2)
	if live do chit(.Chat_Util, 1, cr(1, fy + 1, rc - 3, 1), act_of(.Palette))
}

/// the one input: a box with a prompt, the field, and the red SEND
@(private="file") draw_composer :: proc(col, row, w: int, placeholder: string, live: bool, dt: f32) {
	focused := live && ui.focus == .Start
	bw := w - 8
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
	fillc(col + bw, row, 8, 3, hv ? tk.a700 : tk.a500)
	putb(col + bw + 1, row + 1, "SEND ↵", ON_RED)
	if live do chit(.Chat_Send, 0, cr(col + bw, row, 8, 3), act_of(.Send))
}

/// the commands, as bracketed words
@(private="file") draw_chips :: proc(col, row, w: int, live: bool) {
	x := col
	for cmd, i in COMMANDS {
		name := cmd.name
		full := cells(name) + 3 + cells(cmd.hint) + 1
		showh := x + full <= col + w
		cw := showh ? full : cells(name) + 2
		if x + cw > col + w do break
		hv := live && hot(.Chat_Chip, i)
		put(x, row, "[", tk.ink3)
		putb(x + 1, row, name, hv ? tk.ink : tk.a700)
		put(x + 1 + cells(name), row, "]", tk.ink3)
		if showh do put(x + cells(name) + 3, row, cmd.hint, tk.ink3)
		if live do chit(.Chat_Chip, i, cr(x, row, cw, 1), act_of(.Chip, i))
		x += cw + 2
	}
}

@(private="file") draw_conversation :: proc(nc, nr, rc: int, c: ^Chat, t, dt: f32, live: bool) {
	if len(c.msgs) == 0 {
		// the poster: the banner and the words on the left, the whole artwork on the right
		s := min(f32(nr) * CH / (HERO_ROWS * CH), 0.66 * f32(nc - rc) * CW / (HERO_COLS * CW), 1.0)
		show_hero := s >= 0.26
		hero_px := show_hero ? HERO_COLS * CW * s : 0
		hero_cols := int(hero_px / CW) + 1
		x := rc + (nc - rc >= 80 ? 4 : 2)
		tw := nc - x - hero_cols - 3
		if show_hero do draw_hero(f32(nc) * CW - hero_px, (f32(nr) * CH - HERO_ROWS * CH * s) / 2, s)
		y := max(2, (nr - 34) / 3)
		put(x, y, "ΙΡΙΣ  ΑΓΓΕΛΟΣ", tk.gold)
		hline(x + 16, y, min(tw, 44) - 16, tk.line, "┄")
		if y + 8 < nr - 8 {
			if tw >= 51 {
				banner(x, y + 2, "WHERE TO?", tk.ink)
			} else {
				putb(x, y + 3, "WHERE TO?", tk.ink)
			}
		} else do putb(x, y + 2, "WHERE TO?", tk.ink)
		if y + 11 < nr - 8 do meander(x, y + 9, max(4, min(tw, 52) / 4 * 4), tk.gold)
		if y + 15 < nr - 8 {
			for ln, i in wrap("Type an address, a command, or what you want to find. Iris carries it to the web.", max(16, min(tw, 52))) do put(x, y + 12 + i, ln, tk.ink2)
		}
		w := max(20, min(tw, 56))
		draw_chips(x, nr - 7, w, live)
		draw_composer(x, nr - 5, w, "Ask Iris, or type /", live, dt)
		return
	}
	m := rc + (nc - rc >= 80 ? 4 : 2)
	g := max(4, (nc - rc - 8 - 22) / 12)
	lay := Lay{lx = m, cx = m + 2 * (g + 2), w = min(6 * g + 10, nc - m - 4 - 2 * (g + 2))}
	if nc - rc < 100 do lay = Lay{lx = m, cx = m, w = max(16, nc - 2 * m), stack = true}
	top, bottom := 3, nr - 9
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
	clip_push(cr(rc, top, nc - rc, view))
	conversation(c, lay, y0, true, t, live)
	clip_pop()
	if !lay.stack do put(lay.lx, nr - 4, "ASK", tk.ink3)
	draw_chips(lay.cx, nr - 7, lay.w, live)
	draw_composer(lay.cx, nr - 5, lay.w, "Message Iris, or type / for commands", live, dt)
}

/// a button of the page's header: [<]
@(private="file") nav :: proc(k: Wid, col, row: int, glyph: string, a: Action, on := true, color := [4]f32{}) {
	hv := on && hot(k)
	c := !on ? tk.line : hv ? tk.a700 : (color.a > 0 ? color : tk.ink)
	put(col, row, glyph, c)
	if on do chit(k, 0, cr(col, row, cells(glyph), 1), a)
}

@(private="file") draw_page_frame :: proc(nc, nr, rc: int, page: ^Tab, dt: f32, live: bool) {
	// the header: back, forward, reload, then where this tab is
	x := rc + 2
	nav(.Back, x, 1, "[<]", {op = .Back}, page.can_back)
	nav(.Forward, x + 4, 1, "[>]", {op = .Forward}, page.can_forward)
	nav(.Reload, x + 8, 1, page.loading ? "[■]" : "[↻]", {op = page.loading ? .Stop : .Reload})
	// on the right: shield, reader, chat, close
	s := settings()
	host, _ := host_of(page.url, context.temp_allocator)
	on_here := s.shields && shields_on_for(host)
	rx := nc - 2
	rx -= 3
	nav(.Chat_Util, rx, 1, "[×]", act_of(.Close_Page))
	rx -= 7
	nav(.Chat_Util, rx, 1, "[CHAT]", act_of(.To_Chat))
	if downloads_active() > 0 || b.unseen_downloads > 0 || ui.panel == .Downloads {
		rx -= 4
		nav(.Downloads, rx, 1, "[↓]", {op = .Toggle_Panel, n = int(Panel.Downloads)})
	}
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
	tmax := rx - tx - 2
	title := len(page.title) > 0 ? page.title : display_url(page.url, context.temp_allocator)
	putb(tx, 1, fit(title, tmax), tk.ink)
	put(tx, 2, fit(upper(host), tmax), tk.ink3)
	// a rule; while the page loads, the accent runs along it
	hline(rc + 1, 3, nc - rc - 2, tk.edge)
	if page.loading {
		n := int(f32(nc - rc - 2) * f32(max(0.08, page.progress)))
		hline(rc + 1, 3, n, tk.a500, "━")
	}
	// the page is drawn by the scene, inside this frame
	box(rc + 1, 4, nc - rc - 2, nr - 9, tk.edge)
	draw_composer(rc + 2, nr - 4, nc - rc - 4, "Type an address or a command", live, dt)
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
