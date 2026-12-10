// The vertical tab sidebar, as Zen has one, drawn in the grid of characters
// like the rest of Iris (shell.odin). It stands left of the page's frame:
//
//   wide window   an expanded list: the space's name and a button to fold the
//                 list, the pinned tabs, the other tabs (one row each: the
//                 state, the site's letter, the title, a pin and a close),
//                 and a row to open a new tab.
//   narrow window a strip of 6 cells: the letter of each tab, one row each.
//
// The window decides: from 100 cells (about 930 px) the list is expanded,
// below it is the strip, and the fold button flips that for the window (a
// second press gives the choice back to the width). The spaces stay what they
// are: the chips above the input, each opening its list. This is only on in
// at least 56 cells wide.
package iris

import "core:fmt"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"


SIDE_WIDE :: 26 // the width the settings call "normal" (settings_ui.odin: side_wide_cols)
SIDE_ID :: u64(0x51DE_0001)
SIDE_STRIP :: 6
SIDE_AUTO_COLS :: 100
SIDE_MIN_COLS :: 56 // narrower than this the page needs the room

Side_Mode :: enum u8 { Off, Strip, Wide }

side: struct {
	force: u8, // 0: the width decides, 1: expanded, 2: strip
	last:  string, // what was last said in the log
}

/// the mode for a window nc cells wide
side_mode :: proc(nc: int) -> Side_Mode {
	if nc < SIDE_MIN_COLS || b.page_fullscreen || b.fullscreen do return .Off
	wide := nc >= SIDE_AUTO_COLS
	if side.force == 1 do wide = true
	if side.force == 2 do wide = false
	return wide ? .Wide : .Strip
}

side_cols :: proc(nc: int) -> int {
	switch side_mode(nc) {
	case .Off: return 0
	case .Strip: return SIDE_STRIP
	case .Wide: return side_wide_cols()
	}
	return 0
}

/// the fold button: the other mode for this window; the one the width
/// would pick is the same as no choice
side_toggle :: proc() {
	nc := int(f32(b.win.width) / CW)
	auto := Side_Mode.Strip
	if nc >= SIDE_AUTO_COLS do auto = .Wide
	want := side_mode(nc) == .Wide ? Side_Mode.Strip : Side_Mode.Wide
	if want == auto {
		side.force = 0
	} else {
		side.force = want == .Wide ? 1 : 2
	}
	browser_layout()
	chrome_push()
}

// ---------------------------------------------------------------- cells

// how far the list has come in (it fades in when it appears)
@(private="file") side_k: f32 = 1

@(private="file") fade :: proc(c: [4]f32) -> [4]f32 {
	d := c
	d.a *= side_k
	return d
}
@(private="file") sput :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE, SIZE, fade(c), .Regular, -1, .Mono)
}
@(private="file") sputb :: proc(col, row: int, s: string, c: [4]f32) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE, SIZE, fade(c), .Regular, -1, .Mono)
	draw_text(s, f32(col) * CW + 0.7, f32(row) * CH + BASE, SIZE, fade(c), .Regular, -1, .Mono)
}
@(private="file") scr :: proc(col, row, w, h: int) -> [4]f32 {
	return {f32(col) * CW, f32(row) * CH, f32(w) * CW, f32(h) * CH}
}
@(private="file") sfill :: proc(col, row, w, h: int, c: [4]f32) {
	r := scr(col, row, w, h)
	draw_fill(r.x, r.y, r.z, r.w, 0, fade(c))
}
@(private="file") srep :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	return strings.repeat(s, n, context.temp_allocator)
}
@(private="file") scells :: proc(s: string) -> int { return utf8.rune_count_in_string(s) }
@(private="file") sfit :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	if scells(s) <= n do return s
	i, k := 0, 0
	for k < n - 1 {
		_, w := utf8.decode_rune_in_string(s[i:])
		i += w
		k += 1
	}
	return strings.concatenate({s[:i], "…"}, context.temp_allocator)
}
@(private="file") over :: proc(k: Wid, i: int) -> bool { return ui.hot == id(k, i) }

/// the letter that stands for a tab's site
side_letter :: proc(t: ^Tab) -> string {
	host, _ := host_of(t.url, context.temp_allocator)
	h := strings.trim_prefix(host, "www.")
	// an address of numbers (127.0.0.1) has no letter to give: the title does
	if len(h) > 0 && strings.trim_left(h, "0123456789.:[]") == "" do h = ""
	for r in h do if unicode.is_letter(r) || unicode.is_digit(r) do return strings.to_upper(utf8.runes_to_string([]rune{r}, context.temp_allocator), context.temp_allocator)
	for r in t.title do if unicode.is_letter(r) || unicode.is_digit(r) do return strings.to_upper(utf8.runes_to_string([]rune{r}, context.temp_allocator), context.temp_allocator)
	return "·"
}

/// the picture of a tab: its kind of site (the directory's category), else a tab
tab_icon :: proc(t: ^Tab) -> Icon {
	if t.sandboxed do return .Sh_Warn
	if site, ok := site_lookup(t.url); ok do return category_icon(site.category)
	return .Tab_Tab
}

/// the tabs the sidebar lists: this tab's space, not the start page's
side_tabs :: proc(page: ^Tab) -> []^Tab {
	out := make([dynamic]^Tab, context.temp_allocator)
	for t in b.tabs {
		if t.container != page.container || tab_is_start(t) || t.held do continue
		append(&out, t)
	}
	return out[:]
}

@(private="file") Side_Row :: struct {
	tab:   ^Tab, // nil: a label
	label: string,
	gap:   bool, // a rule between groups (the strip)
}

@(private="file") side_spin := [4]string{"|", "/", "─", "\\"}

/// what the sidebar says about its layout, once each time it changes: the
/// tests click by it
@(private="file") side_say :: proc(mode: Side_Mode, sc, first, new_row, close_col, fold_col, n: int) {
	s := fmt.tprintf("mode=%v cols=%d first_row=%d new_row=%d close_col=%d fold_col=%d tabs=%d", mode, sc, first, new_row, close_col, fold_col, n)
	if s == side.last do return
	delete(side.last)
	side.last = strings.clone(s)
	gecko_log("sidebar: %s", s)
}

/// draws the sidebar and its hit areas for a window of nc x nr cells, left of
/// the page's frame (which is at rows 4 .. nr - 7)
draw_sidebar :: proc(nc, nr: int, page: ^Tab, live: bool) {
	mode := side_mode(nc)
	if mode == .Off {
		glass_enter(SIDE_ID + u64(Side_Mode.Wide), false)
		glass_enter(SIDE_ID + u64(Side_Mode.Strip), false)
		return
	}
	sc := side_cols(nc)
	wide := mode == .Wide
	y0, h := 4, nr - 10
	if h < 6 do return
	// it stands beside the page: glass over the paper, fading in when it appears
	k := glass_enter(SIDE_ID + u64(mode), true)
	glass_enter(SIDE_ID + u64(mode == .Wide ? Side_Mode.Strip : Side_Mode.Wide), false)
	glass_beside(1, y0, sc, h, k)
	side_k = k

	tabs := side_tabs(page)
	pinned := 0
	for t in tabs do if t.pinned do pinned += 1

	// the rows: labels and tabs
	rows := make([dynamic]Side_Row, context.temp_allocator)
	if wide {
		if pinned > 0 do append(&rows, Side_Row{label = "PINNED"})
		for t in tabs do if t.pinned do append(&rows, Side_Row{tab = t})
		if pinned > 0 && pinned < len(tabs) do append(&rows, Side_Row{label = "OPEN"})
		for t in tabs do if !t.pinned do append(&rows, Side_Row{tab = t})
	} else {
		for t in tabs do if t.pinned do append(&rows, Side_Row{tab = t})
		if pinned > 0 && pinned < len(tabs) do append(&rows, Side_Row{gap = true})
		for t in tabs do if !t.pinned do append(&rows, Side_Row{tab = t})
	}

	// the header: the space and the fold button
	hr := y0 + 1
	inner := sc - 2 // cells inside the box (columns 2 .. sc - 1)
	fold_col := wide ? sc - 4 : 3
	if wide {
		name := "HOME"
		if page.container == PRIVATE_ID do name = "PRIVATE"
		else if k, has := container_get(page.container); has do name = strings.to_upper(k.name, context.temp_allocator)
		sputb(3, hr, sfit(name, inner - 7), tk.a700)
	}
	fh := live && over(.Side_Toggle, 0)
	if fh do sfill(fold_col - (wide ? 0 : 1), hr, wide ? 3 : 2, 1, tk.a50)
	sput(fold_col, hr, wide ? "[«]" : "»", fh ? tk.a700 : tk.ink2)
	if live do hit(id(.Side_Toggle, 0), scr(fold_col - (wide ? 0 : 1), hr, wide ? 3 : 2, 1), {op = .Chat, n = int(Chat_Op.Side_Toggle)}, .Pointer)
	sput(2, hr + 1, srep("─", inner), tk.edge)

	list_top := hr + 2
	new_row := y0 + h - 2
	list_bot := new_row - 2
	// under the list, what the tab in front is: its domain, small, and whether
	// the connection is encrypted (the rows hold the names; this holds the rest)
	detail := wide && h >= 16
	if detail do list_bot = new_row - 5
	cap := list_bot - list_top + 1
	// the active tab stays in view
	first := 0
	if cap > 0 && len(rows) > cap {
		act := 0
		for r, i in rows do if r.tab != nil && r.tab == b.current do act = i
		first = clamp(act - cap + 1, 0, len(rows) - cap)
		if act < first do first = act
	}

	first_tab_row := -1
	close_col := sc - 3
	now := f32(ui.clock)
	for i := first; i < len(rows) && i - first < cap; i += 1 {
		r := rows[i]
		y := list_top + (i - first)
		if r.gap {
			sput(2, y, srep("┄", inner), tk.edge)
			continue
		}
		if r.tab == nil {
			sput(3, y, r.label, tk.ink3)
			continue
		}
		t := r.tab
		if first_tab_row < 0 do first_tab_row = y
		active := t == b.current && !shell_chat_front()
		hv := live && over(.Side_Tab, t.id)
		if active {
			sfill(2, y, inner, 1, tk.a100)
		} else if k := liquid(SIDE_ID + 100 + u64(t.id), hv); k > 0 {
			c := tk.a100
			sfill(2, y, inner, 1, {c.r, c.g, c.b, 0.7 * k})
		}
		if active do sput(2, y, "▌", tk.a500)
		icon := tab_icon(t)
		ic_col := active ? tk.a700 : tk.ink2
		ic_col.a *= side_k
		if wide {
			if t.loading do sput(3, y, side_spin[int(now * 8) % 4], tk.a700)
			else do sput(3, y, "●", active ? tk.a500 : tk.ink3)
			draw_icon(icon, f32(5) * CW - 2, f32(y) * CH + 2, 14, ic_col)
			show_ctl := active || hv || t.pinned
			// the site's name, not the page's title: the domain is below
			title := site_name_of(t.url, t.title)
			if len(title) == 0 do title = display_url(t.url, context.temp_allocator)
			room := (show_ctl ? close_col - 4 : close_col + 2) - 7
			insecure := strings.has_prefix(t.url, "http://")
			if insecure {
				sput(7, y, "!", tk.coral)
				sput(9, y, sfit(title, max(1, room - 2)), active ? tk.ink : tk.ink2)
			} else {
				sput(7, y, sfit(title, max(1, room)), active ? tk.ink : tk.ink2)
			}
			if live do hit(id(.Side_Tab, t.id), scr(2, y, inner, 1), {op = .Chat, n = int(Chat_Op.Open_Tab), n2 = t.id}, .Pointer)
			if show_ctl {
				ph := live && over(.Side_Pin, t.id)
				sput(close_col - 2, y, "^", t.pinned ? tk.a700 : (ph ? tk.a700 : tk.ink3))
				ch := live && over(.Side_Close, t.id)
				sput(close_col, y, "×", ch ? tk.coral : tk.ink3)
				if live {
					hit(id(.Side_Pin, t.id), scr(close_col - 3, y, 2, 1), {op = .Chat, n = int(Chat_Op.Side_Pin), n2 = t.id}, .Pointer)
					hit(id(.Side_Close, t.id), scr(close_col - 1, y, 3, 1), {op = .Chat, n = int(Chat_Op.Side_Close), n2 = t.id}, .Pointer)
				}
			}
		} else {
			draw_icon(icon, f32(3) * CW - 1, f32(y) * CH + 2, 14, ic_col)
			if t.loading do sput(4, y, side_spin[int(now * 8) % 4], tk.a700)
			else if t.pinned do sput(4, y, "^", tk.ink3)
			if live do hit(id(.Side_Tab, t.id), scr(2, y, inner, 1), {op = .Chat, n = int(Chat_Op.Open_Tab), n2 = t.id}, .Pointer)
		}
	}
	if cap > 0 && first + cap < len(rows) {
		sput(wide ? 3 : 3, list_bot, wide ? fmt.tprintf("and %d more", len(rows) - first - cap + 1) : "…", tk.ink3)
	}

	if detail {
		sput(2, new_row - 4, srep("─", inner), tk.edge)
		if t := b.current; t != nil && !shell_chat_front() && !tab_is_start(t) {
			sput(3, new_row - 3, sfit(site_domain_of(t.url), inner - 3), tk.ink3)
			mark, mc := url_state_mark(t.url)
			sput(3, new_row - 2, mark, mc)
		} else {
			sput(3, new_row - 3, "no page in front", tk.ink3)
		}
	}

	// a new tab
	sput(2, new_row - 1, srep("─", inner), tk.edge)
	nh := live && over(.Side_New, 0)
	if nh do sfill(2, new_row, inner, 1, tk.a50)
	sput(wide ? 3 : 3, new_row, wide ? "+ NEW TAB" : "+", nh ? tk.a700 : tk.ink2)
	if live do hit(id(.Side_New, 0), scr(2, new_row, inner, 1), {op = .New_Tab}, .Pointer)

	if live do side_say(mode, sc, first_tab_row, new_row, close_col, fold_col, len(tabs))
}
