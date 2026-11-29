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
import "core:os"
import "core:strconv"
import "core:slice"
import "core:strings"
import "core:time"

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

/// a conversation; kept in the library (iris.db), or in chats.json where
/// there is no core (the WPE build)
Chat :: struct {
	msgs: [dynamic]Chat_Msg,
	id:   i64, // its row in the library; 0 until it has been kept
}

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
	if lib_open() {
		chat_load_library()
	} else if data, ok := read_file(data_path("chats.json")); ok {
		defer delete(data)
		if json.unmarshal(data, &chats) != nil do chats = {}
	}
	if len(chats.chats) == 0 do append(&chats.chats, Chat{})
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
}

LAST_CHATS :: 40 // the chats the rail lists; older ones stay in the library and in search

@(private="file") chat_load_library :: proc() {
	rows := lib_chats(LAST_CHATS)
	if len(rows) == 0 do chat_migrate_json()
	if len(chats.chats) == 0 {
		rows = lib_chats(LAST_CHATS)
		for r in rows {
			c := Chat{id = r.id}
			if json.unmarshal(transmute([]u8)lib_chat_load(r.id), &c.msgs) != nil do continue
			append(&chats.chats, c)
		}
	}
	// the chat that was open last time
	want, _ := strconv.parse_i64(lib_meta_get("cur"))
	chats.cur = len(chats.chats) - 1
	for c, i in chats.chats do if c.id == want && want != 0 do chats.cur = i
}

/// the chats a version before the library kept in chats.json: moved into it
/// once, and the file renamed so it is not read again
@(private="file") chat_migrate_json :: proc() {
	path := data_path("chats.json")
	data, ok := read_file(path)
	if !ok do return
	defer delete(data)
	old: Chats_File
	if json.unmarshal(data, &old) != nil do return
	for &c in old.chats do if len(c.msgs) > 0 {
		c.id = lib_chat_new()
		if c.id == 0 do return
		lib_chat_save(c.id, chat_title(&c), chat_json(&c))
		append(&chats.chats, c)
	}
	os.rename(path, data_path("chats.json.migrated"))
}

@(private="file") chat_json :: proc(c: ^Chat) -> string {
	data, err := json.marshal(c.msgs[:], {use_enum_names = true}, context.temp_allocator)
	return err == nil ? string(data) : "[]"
}

/// keeps chat i in the library (a chat with no messages is not kept)
@(private="file") chat_persist :: proc(i: int) {
	if i < 0 || i >= len(chats.chats) do return
	c := &chats.chats[i]
	if len(c.msgs) == 0 do return
	if c.id == 0 do c.id = lib_chat_new()
	if c.id == 0 do return
	lib_chat_save(c.id, chat_title(c), chat_json(c))
}

chat_save :: proc() {
	// the view keeps the last 40 chats and 200 messages each
	for len(chats.chats) > LAST_CHATS do ordered_remove(&chats.chats, 0)
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
	if lib_open() {
		chat_persist(chats.cur)
		if a := agent_chat(); a != chats.cur do chat_persist(a)
		if id := chats.chats[chats.cur].id; id != 0 do lib_meta_set("cur", fmt.tprintf("%d", id))
		return
	}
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

push :: proc(c: ^Chat, m: Chat_Msg) { append(&c.msgs, m) }
chat_push :: push
chat_say :: proc(c: ^Chat, text: string) { say(c, text) }

say :: proc(c: ^Chat, text: string) {
	push(c, {kind = .Said, text = strings.clone(text)})
}

nodes_of :: proc(n: ..Chat_Node) -> []Chat_Node {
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
	// kept in the chat: its own copy, never the frame's
	return len(s) > n ? fmt.aprintf("%s…", s[:n]) : strings.clone(s)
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
		shell_set_chat(false)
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
	case .Find:
		if len(in_.arg) == 0 {
			say(c, "Add words to look for, like /find borrow checker.")
			break
		}
		push(c, {kind = .Nodes, nodes = nodes_of({.Search, "Search your library", in_.arg, "", .Done})})
		hits := lib_search(in_.arg, 8)
		if len(hits) == 0 {
			say(c, "Nothing in your chats, history or bookmarks matches that.")
			break
		}
		// a page that is both visited and saved is one match, shown as saved
		keep := make([dynamic]Lib_Found, context.temp_allocator)
		for h in hits {
			if h.kind == "history" && lib_is_bookmarked(strings.trim_prefix(h.ref, "history:")) do continue
			append(&keep, h)
		}
		say(c, fmt.tprintf("%d %s.", len(keep), len(keep) == 1 ? "match" : "matches"))
		for h in keep {
			switch h.kind {
			case "chat": say(c, fmt.tprintf("In a chat, %s: %s", short_tmp(h.title, 40), h.snippet))
			case "history": push_page(c, "VISITED", h.title, strings.trim_prefix(h.ref, "history:"))
			case "bookmark": push_page(c, "SAVED", h.title, strings.trim_prefix(h.ref, "bookmark:"))
			}
		}
	case .History:
		push(c, {kind = .Nodes, nodes = nodes_of({.Globe, "Pages you visited", "", "", .Done})})
		visits := lib_history(8)
		if len(visits) == 0 {
			say(c, "Nothing yet. Pages you open show up here, apart from private tabs.")
			break
		}
		say(c, "The latest pages you visited.")
		for v in visits do push_page(c, "VISITED", v.title, v.url)
	case .Bookmarks:
		push(c, {kind = .Nodes, nodes = nodes_of({.Bookmark, "Pages you saved", "", "", .Done})})
		marks := lib_bookmarks()
		if len(marks) == 0 {
			say(c, "Nothing saved yet. Type /bookmark while a page is open.")
			break
		}
		say(c, fmt.tprintf("%d saved.", len(marks)))
		for m in marks[:min(len(marks), 12)] do push_page(c, "SAVED", m.title, m.url)
	case .Bookmark:
		url, title := bookmark_target()
		if len(url) == 0 {
			say(c, "Open a page first, then type /bookmark.")
			break
		}
		if lib_is_bookmarked(url) {
			lib_bookmark_set(url, "", false)
			say(c, fmt.tprintf("Removed %s from your bookmarks.", short_tmp(len(title) > 0 ? title : url, 50)))
		} else if lib_bookmark_set(url, title, true) {
			say(c, fmt.tprintf("Saved %s. /bookmarks lists them.", short_tmp(len(title) > 0 ? title : url, 50)))
		} else {
			say(c, "I could not save it.")
		}
	case .Agent:
		if len(in_.arg) == 0 {
			say(c, "Tell me what to do, like /agent open odin-lang.org and read it.")
			break
		}
		chat_save()
		agent_run(in_.arg)
	case .Unknown_Command:
		say(c, fmt.tprintf("I do not know %s. The chips below show what I can do.", in_.arg))
	case .Empty:
	}
	if len(c.msgs) > 200 do ordered_remove_range(&c.msgs, 0, len(c.msgs) - 200)
	chat_save()
	chrome_push()
}

/// a page of the library as a card: what it is, its title, its address
@(private="file") push_page :: proc(c: ^Chat, label, title, url: string) {
	host, _ := host_of(url, context.temp_allocator)
	push(c, {kind = .Result, result = {thumb = strings.clone(label), title = short(len(title) > 0 ? title : url, 60), source = strings.clone(host), blurb = short(url, 80), url = strings.clone(url)}})
}

@(private="file") short_tmp :: proc(s: string, n: int) -> string {
	return len(s) > n ? fmt.tprintf("%s…", clip(s, n)) : s
}

/// the page /bookmark means: the one open in this tab behind the chat, or
/// else the last one you visited
@(private="file") bookmark_target :: proc() -> (url, title: string) {
	if t := b.current; t != nil && !tab_is_start(t) && strings.has_prefix(t.url, "http") do return t.url, t.title
	if v := lib_history(1); len(v) > 0 do return v[0].url, v[0].title
	return
}

ordered_remove_range :: proc(a: ^[dynamic]Chat_Msg, from, to: int) {
	copy(a[from:], a[to:])
	resize(a, len(a) - (to - from))
}

// ---------------------------------------------------------------- what a click does

Chat_Op :: enum u8 { Pin, New_Space, Chip, Send, Peek, Open_Tab, Row, New_Chat, Palette, Search, Tab, New_Tab, To_Chat, Close_Page }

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
		shell_set_chat(false)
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
		// Sanguine by day, Sanguine by night, then the others
		n, _ := palette_by_name(settings().palette)
		if n == .Sanguine && !theme.dark {
			settings().theme = "dark"
		} else {
			n = n == .Sanguine ? .Mulberry : Palette_Name((int(n) + 1) % len(Palette_Name))
			settings().theme = "light"
			settings().palette = PALETTE_NAMES[n]
		}
		settings_save()
		theme.dark = settings().theme == "dark"
		palette_apply()
		engine_theme_changed()
	case .Search: palette_open()
	case .Tab:
		if t := tab_by_id(a.n2); t != nil {
			browser_select(t)
			shell_set_chat(tab_is_start(t))
		}
	case .New_Tab:
		act({op = .New_Tab})
	case .To_Chat: shell_set_chat(true)
	case .Close_Page:
		if t := b.current; t != nil do browser_close(t)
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

