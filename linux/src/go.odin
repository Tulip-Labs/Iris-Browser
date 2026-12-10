// The Go box: say which site, by its name. Ctrl+L, Ctrl+K, F6 or the name in the
// header open it; the chat's input shows the same list above it while you type.
// Each result is a site with a tile (its letter in a box), its name in large
// letters and its domain small and dim beneath. Where they come from, in order
// (sites.odin): open tabs, pages seen before, Iris's built-in directory, what the
// words mean (embeddings, when the model is installed), and FunctionGemma
// (optional, off the typing path: its answer is added when it arrives).
// Enter opens the one chosen; an address typed opens the address; words that
// name no site search with the engine chosen in the settings. Nothing is
// fetched to fill the list.
package iris

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:thread"
import "core:unicode/utf8"
import plat "../plat"

GO_ID :: u64(0x60_0000_0001)

Go_State :: struct {
	open:       bool,
	line:       Line,
	items:      [dynamic]Go_Item,
	sel:        int,
	seq:        int, // each change of the text: an answer for an older one is dropped
	model_busy: bool,
	model_q:    string, // what the model was last asked
	// the chat's input: the same list above it, while it holds text
	comp:       [dynamic]Go_Item,
	comp_sel:   int,
	comp_q:     string,
}

go: Go_State

// ---------------------------------------------------------------- cells (shared by the screens drawn here)

ck_cells :: proc(s: string) -> int { return utf8.rune_count_in_string(s) }

ck_put :: proc(col, row: int, s: string, c: [4]f32, size_k: f32 = 1) {
	draw_text(s, f32(col) * CW, f32(row) * CH + BASE * size_k + (size_k > 1 ? 2 : 0), SIZE * size_k, c, .Regular, -1, .Mono)
}
ck_putb :: proc(col, row: int, s: string, c: [4]f32, size_k: f32 = 1) {
	ck_put(col, row, s, c, size_k)
	draw_text(s, f32(col) * CW + 0.7, f32(row) * CH + BASE * size_k + (size_k > 1 ? 2 : 0), SIZE * size_k, c, .Regular, -1, .Mono)
}
/// the wash under a row: the selected one is lit, a hovered one fills in with the
/// liquid ease (glass.odin) and a pressed one is a step deeper
ck_wash :: proc(col, row, w, h: int, key: u64, selected, hovered: bool) {
	k := liquid(key, hovered && !selected)
	pressed := hovered && ui.pressed != 0
	if selected {
		ck_fill(col, row, w, h, tk.a100)
	} else if k > 0 {
		c := pressed ? tk.a200 : tk.a100
		ck_fill(col, row, w, h, {c.r, c.g, c.b, 0.7 * k})
	}
}
ck_rect :: proc(col, row, w, h: int) -> [4]f32 { return {f32(col) * CW, f32(row) * CH, f32(w) * CW, f32(h) * CH} }
ck_fill :: proc(col, row, w, h: int, c: [4]f32) {
	r := ck_rect(col, row, w, h)
	draw_fill(r.x, r.y, r.z, r.w, 0, c)
}
ck_rep :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	return strings.repeat(s, n, context.temp_allocator)
}
/// the text cut to n cells, with ... when it was longer
ck_fit :: proc(s: string, n: int) -> string {
	if n <= 0 do return ""
	if ck_cells(s) <= n do return s
	i, k := 0, 0
	for k < n - 1 {
		_, w := utf8.decode_rune_in_string(s[i:])
		i += w
		k += 1
	}
	return strings.concatenate({s[:i], "…"}, context.temp_allocator)
}
/// the first part of a text, as far as a motion that has come k of the way has typed it
ck_reveal :: proc(s: string, k: f32) -> string {
	if k >= 1 do return s
	n := int(f32(ck_cells(s)) * clamp(k, 0, 1) + 0.5)
	i := 0
	for _ in 0 ..< n {
		if i >= len(s) do break
		_, w := utf8.decode_rune_in_string(s[i:])
		i += w
	}
	return s[:i]
}
ck_hit :: proc(k: Wid, i: int, r: [4]f32, a: Action = {}, cursor := plat.Cursor_Shape.Pointer) {
	hit(id(k, i), r, a, cursor)
}

// ---------------------------------------------------------------- the list

@(private="file") items_free :: proc(l: ^[dynamic]Go_Item) {
	for it in l {
		delete(it.name)
		delete(it.host)
		delete(it.url)
		delete(it.category)
		delete(it.why)
	}
	clear(l)
}

@(private="file") items_keep :: proc(dst: ^[dynamic]Go_Item, src: []Go_Item) {
	items_free(dst)
	for it in src {
		x := it
		x.name, x.host, x.url, x.category, x.why = strings.clone(it.name), strings.clone(it.host), strings.clone(it.url), strings.clone(it.category), strings.clone(it.why)
		append(dst, x)
	}
}

/// what Iris knows of: the open tabs, and the pages the chat showed (a private
/// tab's, only while a private tab is in front)
go_sources :: proc() -> (tabs, seen: []Go_Src) {
	private := b.current != nil && tab_is_private(b.current)
	t := make([dynamic]Go_Src, context.temp_allocator)
	for x in b.tabs {
		if tab_is_start(x) || x.held || len(x.url) == 0 do continue
		if tab_is_private(x) && !private do continue
		append(&t, Go_Src{title = x.title, url = x.url, tab = x.id})
	}
	s := make([dynamic]Go_Src, context.temp_allocator)
	if !private {
		chat_load()
		for c in chats.chats {
			if c.space == PRIVATE_ID do continue
			for m in c.msgs do if m.kind == .Result && len(m.result.url) > 0 && len(s) < 300 {
				append(&s, Go_Src{title = m.result.title, url = m.result.url})
			}
		}
	}
	return t[:], s[:]
}

/// the list for a text, from the cheap sources: names, tabs, pages seen,
/// the directory; an address first; a search last
go_list :: proc(q0: string) -> []Go_Item {
	q := strings.trim_space(q0)
	tabs, seen := go_sources()
	out := make([dynamic]Go_Item, context.temp_allocator)
	if len(q) > 0 && is_url_like(q) {
		u := resolve(q, context.temp_allocator)
		append(&out, Go_Item{kind = .Url, name = site_name_of(u, ""), host = site_domain_of(u), url = u, why = "address", score = 1000})
	}
	append(&out, ..go_match(q, tabs, seen, 7))
	if len(q) > 0 {
		append(&out, Go_Item{kind = .Search, name = q, host = engine_search_name(), url = engine_search_url(q, context.temp_allocator), why = "search", score = 0})
	}
	return out[:]
}

go_refresh :: proc() {
	q := line_string(&go.line)
	go.seq += 1
	items_keep(&go.items, go_list(q))
	go.sel = 0
	if len(strings.trim_space(q)) > 0 do after(300, go_later, rawptr(uintptr(go.seq)))
	chrome_push()
}

/// 300 ms after the last key: what the words mean, then the model
@(private="file") go_later :: proc(d: rawptr) {
	seq := int(uintptr(d))
	if !go.open || seq != go.seq do return
	q := strings.trim_space(line_string(&go.line))
	if len(q) < 6 do return
	if e, ok := embedder.?; ok && len(strings.fields(q, context.temp_allocator)) >= 2 {
		tabs, seen := go_sources()
		all := make([dynamic]Go_Src, context.temp_allocator)
		append(&all, ..tabs)
		append(&all, ..seen)
		found := go_meaning(q, all[:], e.embed, e.dim, 3)
		if len(found) > 0 do go_add(found, seq)
	}
	go_model_ask(q, seq)
}

/// results that came later go in after the address and the names it is sure of
@(private="file") go_add :: proc(found: []Go_Item, seq: int) {
	if seq != go.seq || len(found) == 0 do return
	at := 0
	for it, i in go.items {
		if it.kind == .Url || it.kind == .Tab do at = i + 1
	}
	list := make([dynamic]Go_Item, context.temp_allocator)
	for it, i in go.items {
		if i == at do for f in found {
			dup := false
			for x in go.items do if x.url == f.url do dup = true
			if !dup do append(&list, f)
		}
		append(&list, it)
	}
	if at >= len(go.items) do for f in found {
		dup := false
		for x in go.items do if x.url == f.url do dup = true
		if !dup do append(&list, f)
	}
	// (the items hold strings of their own: the list is copied, then the old ones go)
	cur := go.sel
	items_keep(&go.items, list[:])
	go.sel = clamp(cur, 0, max(0, len(go.items) - 1))
	chrome_push()
}

// ---------------------------------------------------------------- FunctionGemma, off the typing path

@(private="file") Model_Job :: struct {
	q:   string,
	seq: int,
}

@(private="file") Model_Answer :: struct {
	seq: int,
	url: string,
}

/// asks the model, once at a time, on a thread of its own: Iris's window and
/// the keys never wait for it. Only when its file is installed.
@(private="file") go_model_ask :: proc(q: string, seq: int) {
	if !fg_available() || go.model_busy do return
	go.model_busy = true
	delete(go.model_q)
	go.model_q = strings.clone(q)
	job := new(Model_Job, runtime.heap_allocator())
	job^ = {strings.clone(q, runtime.heap_allocator()), seq}
	thread.create_and_start_with_poly_data(job, proc(job: ^Model_Job) {
		defer free_all(context.temp_allocator)
		w := World{now = now_seconds()}
		req := Plan_Request{text = job.q, world = &w}
		ans := new(Model_Answer, runtime.heap_allocator())
		ans.seq = job.seq
		if reply, ok := fg_plan(&req); ok {
			for call in reply.calls do if call.tool == "open_url" {
				ans.url = strings.clone(normalize_url(call_arg(call, "url"), context.temp_allocator), runtime.heap_allocator())
				break
			}
		}
		delete(job.q, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, proc "c" (d: rawptr) -> gboolean {
			context = main_context
			a := cast(^Model_Answer)d
			go.model_busy = false
			if len(a.url) > 0 && a.seq == go.seq && go.open && page_may_open(a.url, "") {
				it := Go_Item{kind = .Model, name = site_name_of(a.url, ""), host = site_domain_of(a.url), url = a.url, why = "FunctionGemma", score = 90}
				go_add([]Go_Item{it}, a.seq)
			}
			delete(a.url)
			free(a)
			return 0
		}, ans, nil)
	})
}

// ---------------------------------------------------------------- opening and closing

go_open :: proc() {
	close_panel()
	if sx.open do settings_close()
	line_set(&go.line, "")
	go.open = true
	go.comp_sel = -1
	focus_field(.Go)
	go_refresh()
	chrome_push()
}

go_close :: proc() {
	if !go.open do return
	go.open = false
	go.seq += 1 // an answer still on its way has no list to join
	for &it in go.items do glass_enter(go_item_anim(0, &it), false)
	for &it in go.comp do glass_enter(go_item_anim(0, &it), false)
	glass_enter(GO_ID, false)
	if ui.focus == .Go do ui.focus = .None
	chrome_set_focus(false)
	chrome_push()
}

@(private="file") go_item_anim :: proc(i: int, it: ^Go_Item) -> u64 {
	if it == nil do return GO_ID + u64(i) + 1
	return GO_ID + 100 + u64(hash.fnv64a(transmute([]u8)it.url) & 0xffffffff)
}

/// the item chosen (Enter, a click): opens it
go_pick :: proc(i: int) {
	if i < 0 || i >= len(go.items) do return
	it := go.items[i]
	go_close()
	go_run(it)
}

go_run :: proc(it: Go_Item) {
	if it.kind == .Tab {
		if t := tab_by_id(it.tab); t != nil {
			chrome_set_focus(false)
			browser_select(t)
			shell_set_chat(false)
			return
		}
	}
	if len(it.url) > 0 do chat_open(chat_cur(), strings.clone(it.url, context.temp_allocator))
}

/// a key while the box is open
go_key :: proc(e: plat.Key_Event) {
	n := len(go.items)
	switch e.sym {
	case plat.KEY_Down, plat.KEY_Tab:
		if n > 0 do go.sel = (go.sel + 1) % n
		chrome_push()
		return
	case plat.KEY_Up, plat.KEY_ISO_Left_Tab:
		if n > 0 do go.sel = (go.sel - 1 + n) % n
		chrome_push()
		return
	}
	switch line_key(&go.line, e) {
	case .Enter: go_pick(go.sel)
	case .Escape: go_close()
	case .Changed: go_refresh()
	case .Moved, .Ignored:
	}
	ui.address.blink = 0
	chrome_push()
}

// ---------------------------------------------------------------- the chat's input

/// the chat's input changed: the list above it is made again (names only: it is a hint)
go_comp_changed :: proc() {
	q := strings.trim_space(line_string(&ui.start))
	if q == go.comp_q do return
	delete(go.comp_q)
	go.comp_q = strings.clone(q)
	go.comp_sel = -1
	if len(q) < 2 {
		items_free(&go.comp)
		return
	}
	tabs, seen := go_sources()
	items_keep(&go.comp, go_match(q, tabs, seen, 4))
	// only what is sure enough to be worth the room
	for i := len(go.comp) - 1; i >= 0; i -= 1 {
		if go.comp[i].score < 55 {
			delete(go.comp[i].name)
			delete(go.comp[i].host)
			delete(go.comp[i].url)
			delete(go.comp[i].category)
			delete(go.comp[i].why)
			ordered_remove(&go.comp, i)
		}
	}
}

go_comp_clear :: proc() {
	items_free(&go.comp)
	delete(go.comp_q)
	go.comp_q = ""
	go.comp_sel = -1
}

/// a key for the chat's input that the list takes (the arrows and Enter on a chosen name); true when used
go_comp_key :: proc(e: plat.Key_Event) -> bool {
	n := len(go.comp)
	if n == 0 do return false
	switch e.sym {
	case plat.KEY_Down:
		go.comp_sel = go.comp_sel < 0 ? 0 : (go.comp_sel + 1) % n
		chrome_push()
		return true
	case plat.KEY_Up:
		if go.comp_sel < 0 do return false
		go.comp_sel -= 1
		chrome_push()
		return true
	case plat.KEY_Return, plat.KEY_KP_Enter:
		if go.comp_sel >= 0 && go.comp_sel < n {
			it := go.comp[go.comp_sel]
			// (copied: opening clears the list)
			cp := Go_Item{kind = it.kind, url = strings.clone(it.url, context.temp_allocator), tab = it.tab}
			line_set(&ui.start, "")
			go_comp_clear()
			go_run(cp)
			return true
		}
	case plat.KEY_Escape:
		if go.comp_sel >= 0 {
			go.comp_sel = -1
			chrome_push()
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------- drawing

@(private="file") tile_color :: proc(category: string) -> [4]f32 {
	h := hash.fnv64a(transmute([]u8)category)
	return space_colors()[int(h % 8)]
}

/// the picture of a result's tile: its kind of site, or what it is
@(private="file") go_icon :: proc(it: Go_Item) -> Icon {
	#partial switch it.kind {
	case .Search: return .Cat_Search
	case .Url: return .Cat_General
	case .Tab:
		if len(it.category) == 0 do return .Tab_Tab
	}
	return category_icon(it.category)
}

/// one result, three rows: a tile with the letter, the name in large letters,
/// the domain small beneath, and where it came from at the right edge. k is how
/// far it has come in: the letters are typed out as it does.
go_draw_item :: proc(it: Go_Item, col, row, w: int, selected, hovered: bool, k: f32, live: bool, index: int, wid: Wid) {
	if k <= 0 do return
	ck_wash(col + 1, row, w - 2, 3, GO_ID + 500 + u64(index) + (wid == .Go_Item && !live ? 100 : 0), selected, hovered)
	if selected do ck_put(col + 1, row + 1, "▌", tk.a500)
	ink := tk.ink
	ink.a = min(1, k * 1.5)
	dim := tk.ink3
	dim.a = min(1, k * 1.5)
	tc := tile_color(it.category)
	tc.a = min(1, k * 1.5)
	x := col + 3
	if w >= 40 {
		ck_put(x, row, "┌───┐", tc)
		ck_put(x, row + 1, "│", tc)
		draw_icon(go_icon(it), f32(x + 2) * CW + CW / 2 - 7, f32(row + 1) * CH + CH / 2 - 7, 14, tc)
		ck_put(x + 4, row + 1, "│", tc)
		ck_put(x, row + 2, "└───┘", tc)
		x += 7
	}
	tag := strings.to_upper(it.why, context.temp_allocator)
	tagw := ck_cells(tag) + 2
	room := col + w - 2 - x - tagw
	// the name in large letters: one and a quarter of a cell, two strokes
	big := f32(1.25)
	name_cells := int(f32(max(room, 1)) / big)
	name := ck_reveal(ck_fit(it.name, name_cells), k)
	ck_putb(x, row, name, ink, big)
	sub := it.host
	if it.kind == .Search do sub = strings.concatenate({"search with ", it.host}, context.temp_allocator)
	ck_put(x, row + 2, ck_reveal(ck_fit(sub, max(room, 1)), k * 1.3), dim)
	if tagw > 2 && k >= 1 {
		ck_put(col + w - 2 - ck_cells(tag), row + 1, tag, it.kind == .Model || it.kind == .Meaning ? tk.gold : dim)
		if it.kind == .Url || it.kind == .Tab || it.kind == .Seen || it.kind == .Site || it.kind == .Meaning || it.kind == .Model {
			mark, mc := url_state_mark(it.url)
			ck_put(col + w - 2 - ck_cells(mark), row, mark, mc)
		}
	}
	if live do ck_hit(wid, index, ck_rect(col + 1, row, w - 2, 3), {op = .Go_Pick, n = index})
}

/// the lock of an address, in a few ASCII characters and a colour: [HTTPS], or
/// [HTTP!] where nothing is encrypted
url_state_mark :: proc(url: string) -> (string, [4]f32) {
	switch {
	case strings.has_prefix(url, "https://"): return "[HTTPS]", tk.a700
	case strings.has_prefix(url, "http://"): return "[HTTP!]", tk.coral
	case strings.has_prefix(url, "file://"): return "[FILE]", tk.ink3
	case strings.has_prefix(url, "about:"): return "[IRIS]", tk.ink3
	}
	return "", tk.ink3
}

/// the box, over everything: an input and the list under it
go_draw :: proc(W, H, dt: f32) {
	if !go.open do return
	nc, nr := int(W / CW), int(H / CH)
	w := min(78, nc - 4)
	if w < 24 do return
	x := (nc - w) / 2
	maxn := clamp((nr - 12) / 3, 1, 8)
	n := min(len(go.items), maxn)
	h := 6 + 3 * max(n, 1) // (a blank row between the last name and the hint)
	k := glass_enter(GO_ID, true)
	y := 3 - slide_cells(k, 3)
	// a click away from the box closes it
	ck_hit(.Scrim, 88, ck_rect(0, 0, nc, nr), {op = .Go_Close}, .Default)
	glass_cells(x, y, w, h, GO_ID, k)
	title := " GO "
	ck_fill(x + 1, y, ck_cells(title) + 2, 1, {tk.paper.r, tk.paper.g, tk.paper.b, 0.9})
	ck_putb(x + 2, y, title, tk.a700)
	hit(id(.Panel, 120), ck_rect(x, y, w, h))
	// the input
	ck_putb(x + 2, y + 1, ">", tk.a700)
	fr := ck_rect(x + 4, y + 1, w - 8, 1)
	draw_field(&go.line, fr, SIZE, "a site's name, or what you want", dt)
	hit(id(.Go_Field), fr, {}, .Text)
	ck_put(x + 1, y + 2, ck_rep("─", w - 2), tk.line)
	ry := y + 3
	if n == 0 {
		ck_put(x + 4, ry + 1, "Type a name: yt, github, maps, wiki. No domain needed.", tk.ink3)
	}
	for i in 0 ..< n {
		it := go.items[i]
		ik := glass_enter(go_item_anim(i, &it), true, f64(i) * 0.04)
		go_draw_item(it, x, ry + i * 3, w, i == go.sel, ui.hot == id(.Go_Item, i), ik, true, i, .Go_Item)
	}
	hint := "ENTER open   UP DOWN choose   ESC close"
	if len(go.items) > n do hint = fmt.tprintf("%d more   %s", len(go.items) - n, hint)
	ck_put(x + 2, y + h - 2, ck_fit(hint, w - 4), tk.ink3)
	if !theme.reduce_motion && k < 1 do ui.animating = true
}

/// the list over the chat's input: what the words in it name, 3 rows each
go_comp_draw :: proc(nc, nr, col, w, bottom: int, live: bool) {
	n := len(go.comp)
	if n == 0 || w < 30 do return
	h := 2 + 3 * n
	y := bottom - h
	if y < 4 do return
	k := glass_enter(GO_ID + 50, true)
	glass_cells(col, y, w, h, GO_ID + 50, k)
	for i in 0 ..< n {
		it := go.comp[i]
		ik := glass_enter(go_item_anim(i + 20, &it), true, f64(i) * 0.04)
		go_draw_item(it, col, y + 1 + i * 3, w, i == go.comp_sel, live && ui.hot == id(.Go_Item, 100 + i), ik, false, i, .Go_Item)
	}
	if live do for i in 0 ..< n {
		// (a click on a name of the chat's list)
		ck_hit(.Go_Item, 100 + i, ck_rect(col + 1, y + 1 + i * 3, w - 2, 3), {op = .Go_Comp, n = i})
	}
}
