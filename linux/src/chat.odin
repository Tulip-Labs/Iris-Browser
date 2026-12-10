// The chat: Iris's front door, and the page a new tab opens on. A
// conversation: what you type goes down as a line, what Iris does comes back
// as steps (what it recalled, what it planned, what it checked, what it did)
// and then words or a card. Spaces hold chats and tabs; the chat you are in
// decides which space a page opens in. Every message has its time.
//
// Pure Odin, drawn by Iris's own renderer (shell.odin). What you say is
// understood by the harness (harness.odin): the local model when it is there,
// the rules always, and every plan checked before anything runs.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:slice"
import "core:strings"

Node_State :: enum u8 { Pending, Running, Done, Failed }

/// one step of what Iris did: an icon, what it is doing, with what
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
	tab:    int, // an open tab it is about (it resumes), 0 for none
}

/// Day is from older versions (a date written into the chat); dates are
/// now each message's own `at`, and the line between days is drawn from them
Msg_Kind :: enum u8 { Day, User, Said, Nodes, Result }

Chat_Msg :: struct {
	kind:   Msg_Kind,
	text:   string,
	nodes:  []Chat_Node,
	result: Result_Card,
	at:     i64, // unix seconds; 0 in chats from before there were dates
}

/// a conversation in a space; kept in the library (iris.db), or in chats.json
/// if that file cannot be opened
Chat :: struct {
	msgs:  [dynamic]Chat_Msg,
	id:    i64, // its row in the library; 0 until it has been kept
	space: string, // the space it belongs to ("" is Home)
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
	anchor:   [4]f32, // where "+" (new space) is, for its panel
	card:     [4]f32, // the chat's place in the window
	open:     bool, // a space's list is open above the strip
	open_id:  string, // which one
	list_x:   int, // the column its list starts at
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
	for &c in chats.chats do chat_drop_days(&c)
	if len(chats.chats) == 0 do append(&chats.chats, Chat{})
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
}

/// the Day lines older versions wrote into a chat go; the day is drawn from the times
@(private="file") chat_drop_days :: proc(c: ^Chat) {
	for i := 0; i < len(c.msgs); {
		if c.msgs[i].kind == .Day { ordered_remove(&c.msgs, i) } else { i += 1 }
	}
}

LAST_CHATS :: 40 // the chats the rail lists; older ones stay in the library and in search
/// the messages of a chat the conversation draws (the newest); every message
/// stays in the chat, in the library and in search
CHAT_VIEW_MSGS :: 200

@(private="file") chat_load_library :: proc() {
	rows := lib_chats(LAST_CHATS)
	if len(rows) == 0 do chat_migrate_json()
	if len(chats.chats) == 0 {
		rows = lib_chats(LAST_CHATS)
		for r in rows {
			c := Chat{id = r.id}
			if json.unmarshal(transmute([]u8)lib_chat_load(r.id), &c.msgs) != nil do continue
			chat_drop_days(&c)
			c.space = strings.clone(lib_meta_get(fmt.tprintf("chat.%d.space", r.id)))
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
	// private keeps nothing: its chat lives in memory only
	if c.space == PRIVATE_ID do return
	if c.id == 0 do c.id = lib_chat_new()
	if c.id == 0 do return
	lib_chat_save(c.id, chat_title(c), chat_json(c))
	lib_meta_set(fmt.tprintf("chat.%d.space", c.id), c.space)
}

chat_save :: proc() {
	// the view keeps the last 40 chats; older ones stay in the library
	for len(chats.chats) > LAST_CHATS do ordered_remove(&chats.chats, 0)
	chats.cur = clamp(chats.cur, 0, len(chats.chats) - 1)
	if lib_open() {
		chat_persist(chats.cur)
		for i in 0 ..< len(chats.chats) do if i != chats.cur && chats.chats[i].id == 0 && len(chats.chats[i].msgs) > 0 do chat_persist(i)
		if id := chats.chats[chats.cur].id; id != 0 do lib_meta_set("cur", fmt.tprintf("%d", id))
		return
	}
	// the library cannot be opened: chats.json keeps them, never the private one
	data, err := json.marshal(chats_kept(), {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil do return
	write_file(data_path("chats.json"), data)
}

/// the chats as chats.json keeps them: every chat but the private one (temporary)
chats_kept :: proc() -> Chats_File {
	out := Chats_File{chats = make([dynamic]Chat, context.temp_allocator)}
	for c, i in chats.chats {
		if c.space == PRIVATE_ID do continue
		if i == chats.cur do out.cur = len(out.chats)
		append(&out.chats, c)
	}
	return out
}

chat_cur :: proc() -> ^Chat {
	chat_load()
	return &chats.chats[chats.cur]
}


/// the first thing said, as the chat's name
chat_title :: proc(c: ^Chat) -> string {
	for m in c.msgs do if m.kind == .User {
		t := m.text
		if len(t) > 34 do t = fmt.tprintf("%s…", clip(t, 33))
		return t
	}
	return "New chat"
}

/// when the chat last had a message (0 if none or from before dates)
chat_updated :: proc(c: ^Chat) -> i64 {
	#reverse for m in c.msgs do if m.at > 0 do return m.at
	return 0
}

push :: proc(c: ^Chat, m: Chat_Msg) {
	x := m
	if x.at == 0 do x.at = now_seconds()
	append(&c.msgs, x)
}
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

@(private="file") short :: proc(s: string, n: int) -> string {
	// kept in the chat: its own copy, never the frame's
	return len(s) > n ? fmt.aprintf("%s…", clip(s, n)) : strings.clone(s)
}

@(private="file") youtube_url :: proc(q: string) -> string {
	return strings.concatenate({"https://www.youtube.com/results?search_query=", escape(q, context.temp_allocator)})
}

// ---------------------------------------------------------------- the world, as the harness sees it

/// the tab's state: no page (start), a view (live), or kept without one (resting)
tab_state_of :: proc(t: ^Tab) -> Tab_State {
	if tab_is_start(t) do return .Start
	if tab_has_view(t) do return .Live
	return .Resting
}

world_now :: proc() -> World {
	chat_load()
	w: World
	w.now = now_seconds()
	w.space = chat_cur().space
	spaces := make([dynamic]W_Space, context.temp_allocator)
	append(&spaces, W_Space{id = "", name = "Home"})
	for k in containers do append(&spaces, W_Space{id = k.id, name = k.name})
	has_private := w.space == PRIVATE_ID
	for t in b.tabs do if t.container == PRIVATE_ID do has_private = true
	for c in chats.chats do if c.space == PRIVATE_ID do has_private = true
	if has_private do append(&spaces, W_Space{id = PRIVATE_ID, name = "Private", private = true})
	w.spaces = spaces[:]
	tabs := make([dynamic]W_Tab, context.temp_allocator)
	for t in b.tabs {
		host, _ := host_of(t.url, context.temp_allocator)
		st := tab_state_of(t)
		wt := W_Tab{id = t.id, title = t.title, url = t.url, host = host, space = t.container, state = st, site = site_class(host), seen = t.seen, current = t == b.current}
		if t.page != nil do wt.at_time = int(t.page.restore_time)
		append(&tabs, wt)
	}
	w.tabs = tabs[:]
	if b.current != nil && !tab_is_start(b.current) do w.cur_tab = b.current.id
	cs := make([dynamic]W_Chat, context.temp_allocator)
	for &c, i in chats.chats do append(&cs, W_Chat{id = c.id, index = i, title = chat_title(&c), space = c.space, updated = chat_updated(&c), msgs = c.msgs[:]})
	w.chats = cs[:]
	return w
}

// ---------------------------------------------------------------- what a sentence does

/// the stage's step in the chat
@(private="file") stage_node :: proc(tr: Trace) -> Chat_Node {
	icon: Icon
	switch tr.stage {
	case .Recall: icon = .History
	case .Plan: icon = .Sparkle
	case .Check: icon = .Check
	case .Repair: icon = .Reload
	}
	return {icon = icon, title = strings.clone(strings.to_upper(tr.title, context.temp_allocator)), detail = strings.clone(tr.detail), state = tr.ok ? .Done : .Failed}
}

/// a line the user sent: understood by the harness, checked, run, answered
chat_submit :: proc(text0: string) {
	text := strings.trim_space(text0)
	if len(text) == 0 do return
	// a line typed with a private tab in front belongs to the private chat: it is
	// never kept, and what it opens stays private (it went to the space's chat,
	// whose pages open in a normal tab, and was saved)
	if b.current != nil && tab_is_private(b.current) && chat_cur().space != PRIVATE_ID do chat_select_space(PRIVATE_ID)
	c := chat_cur()
	push(c, {kind = .User, text = strings.clone(text)})
	asked := len(c.msgs)
	chat_ui.scroll = 0
	w := world_now()
	o := harness_think(&w, text)

	nodes := make([dynamic]Chat_Node)
	// the thinking is shown when there is something to see in it: a recall, a
	// rejected plan, a repair; a plain open or search is just done
	interesting := len(o.sources) > 0 || o.span.ok
	for tr in o.trace do if !tr.ok || tr.stage == .Repair do interesting = true
	if interesting do for tr in o.trace do append(&nodes, stage_node(tr))
	after := make([dynamic]Chat_Msg, context.temp_allocator)
	// a space made or switched to by the plan is entered only after the reply
	// is in this chat: entering it can add a chat (the list may move in
	// memory) or drop the oldest one, and c would then point at another chat
	// or at nothing
	space := Space_Goto{id = c.space}
	for call in o.calls do tool_run(c, call, &nodes, &after, &space)
	if len(nodes) > 0 do push(c, {kind = .Nodes, nodes = nodes[:]})
	if len(o.say) > 0 do say(c, o.say)
	for m in after do push(c, m)
	voice_after_reply(c, asked) // with the speaker on, the answer is read aloud
	chat_save()
	if space.go {
		// as chat_goto_space, but a page the plan opened after it stays in front
		chat_select_space(space.id)
		chat_ui.scroll = 0
		chat_ui.open = false
		if !space.page do shell_set_chat(true)
		chat_save()
	}
	chrome_push()
}

/// where a plan leaves you: the space its pages open in, and whether it is
/// entered once the reply is written
@(private="file") Space_Goto :: struct {
	id:   string,
	go:   bool,
	/// a page was put in front after the space was chosen
	page: bool,
}

/// the tab in front, as the words "this tab" mean it
@(private="file") ref_tab :: proc(w: ^World, ref: string) -> ^Tab {
	id, how, _ := resolve_tab(w, ref)
	if how != .Found do return nil
	return tab_by_id(id)
}

/// goes to a page in a tab of the chat's space, in front (a private one when
/// a private tab is in front)
chat_open :: proc(c: ^Chat, url: string) -> ^Tab {
	return chat_open_in(c.space, url)
}

@(private="file") chat_open_in :: proc(space: string, url: string) -> ^Tab {
	cur := b.current
	container := space
	if cur != nil && tab_is_private(cur) do container = PRIVATE_ID
	nt := browser_new_tab({url = url, container = container, select = true})
	if cur != nil && nt != cur && tab_is_start(cur) do browser_close(cur)
	chrome_set_focus(false)
	shell_set_chat(false)
	return nt
}

@(private="file") tool_run :: proc(c: ^Chat, call: Call, nodes: ^[dynamic]Chat_Node, after: ^[dynamic]Chat_Msg, space: ^Space_Goto) {
	def, _ := tool_by_name(call.tool)
	w := world_now()
	node := Chat_Node{icon = def.icon, title = strings.clone(strings.to_upper(def.title, context.temp_allocator)), state = .Done}
	said :: proc(after: ^[dynamic]Chat_Msg, text: string) { append(after, Chat_Msg{kind = .Said, text = strings.clone(text), at = now_seconds()}) }
	switch call.tool {
	case "open_url":
		u := call_arg(call, "url")
		host, _ := host_of(u, context.temp_allocator)
		node.detail = strings.clone(len(host) > 0 ? host : u)
		said(after, fmt.tprintf("Opening %s.", len(host) > 0 ? host : u))
		chat_open_in(space.id, u)
		space.page = true
	case "search_web":
		q := call_arg(call, "query")
		node.detail = strings.clone(q)
		append(after, Chat_Msg{kind = .Said, text = strings.clone("Here are the web results."), at = now_seconds()})
		append(after, Chat_Msg{kind = .Result, at = now_seconds(), result = {thumb = short(q, 22), title = short(q, 60), source = "google.com", blurb = "The web results for your search.", url = strings.clone(search_url(q, context.temp_allocator))}})
	case "search_youtube":
		q := call_arg(call, "query")
		node.detail = strings.clone(q)
		append(after, Chat_Msg{kind = .Said, text = strings.clone("Here are the YouTube results."), at = now_seconds()})
		append(after, Chat_Msg{kind = .Result, at = now_seconds(), result = {thumb = short(q, 22), title = short(q, 60), source = "youtube.com", blurb = "The YouTube results for your search.", url = strings.clone(youtube_url(q))}})
	case "open_tab":
		t := ref_tab(&w, call_arg(call, "tab"))
		if t == nil {
			node.state, node.detail = .Failed, strings.clone("That tab is gone.")
			break
		}
		node.detail = strings.clone(len(t.title) > 0 ? t.title : display_url(t.url, context.temp_allocator))
		chat_leave_page_focus()
		browser_select(t)
		shell_set_chat(false)
		space.page = true
	case "finish_tab":
		t := ref_tab(&w, call_arg(call, "tab"))
		if t == nil {
			node.state, node.detail = .Failed, strings.clone("No such tab.")
			break
		}
		node.detail = strings.clone(len(t.title) > 0 ? t.title : display_url(t.url, context.temp_allocator))
		browser_close(t)
		said(after, fmt.tprintf("Finished %s.", node.detail))
	case "new_space":
		name := strings.trim_space(call_arg(call, "name"))
		k := container_add(name, "")
		node.detail = strings.clone(name)
		space^ = {id = strings.clone(k.id, context.temp_allocator), go = true}
		said(after, fmt.tprintf("Made the space %s. You are in it.", name))
	case "switch_space":
		id, _ := resolve_space(&w, call_arg(call, "space"))
		node.detail = strings.clone(space_name_of(&w, id))
		space^ = {id = strings.clone(id, context.temp_allocator), go = true}
		said(after, fmt.tprintf("You are in %s.", node.detail))
	case "recall":
		hits, span := rag_retrieve(&w, call_arg(call, "query"), 5)
		node.detail = strings.clone(span.ok ? span.label : call_arg(call, "query"))
		if len(hits) == 0 {
			said(after, span.ok ? fmt.tprintf("I find nothing from %s that matches.", span.label) : "I find nothing in your chats or tabs about that.")
			break
		}
		said(after, fmt.tprintf("%d %s%s.", len(hits), len(hits) == 1 ? "thing" : "things", span.ok ? fmt.tprintf(", from %s", span.label) : ""))
		for h in hits {
			when_s := fmt.tprintf("%s %s", day_label(h.doc.at, w.now), clock_label(h.doc.at))
			if h.doc.kind == .Tab {
				host, _ := host_of(h.doc.url, context.temp_allocator)
				append(after, Chat_Msg{kind = .Result, at = now_seconds(), result = {thumb = short(h.doc.title, 22), title = short(h.doc.title, 60), source = strings.clone(host), blurb = strings.clone(fmt.tprintf("An open tab, last seen %s.", len(when_s) > 1 ? when_s : "before")), url = strings.clone(h.doc.url), tab = h.doc.tab}})
			} else {
				said(after, fmt.tprintf("%s, in the chat %s: matches %s.", len(when_s) > 1 ? when_s : "Earlier", short_tmp(h.doc.title, 36), len(h.why) > 0 ? h.why : "it"))
			}
		}
	case "show_downloads":
		chrome_open_downloads()
	case "change_palette":
		palette_next()
		node.detail = strings.clone(palette_title(first(palette_by_name(settings().palette))))
	}
	append(nodes, node)
}

@(private="file") first :: proc(a: $T, _: $U) -> T { return a }

@(private="file") short_tmp :: proc(s: string, n: int) -> string {
	return len(s) > n ? fmt.tprintf("%s…", clip(s, n)) : s
}

@(private="file") space_name_of :: proc(w: ^World, id: string) -> string {
	for s in w.spaces do if s.id == id do return s.name
	return "Home"
}

/// the keys and the pointer go to the chat, not to a page that was in front
@(private="file") chat_leave_page_focus :: proc() { chrome_set_focus(false) }

/// next palette: Sanguine by day, Sanguine by night, then the others
palette_next :: proc() {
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
}

ordered_remove_range :: proc(a: ^[dynamic]Chat_Msg, from, to: int) {
	copy(a[from:], a[to:])
	resize(a, len(a) - (to - from))
}

// ---------------------------------------------------------------- spaces

/// into a space: its latest chat, or a new one; the chat comes to the front
chat_goto_space :: proc(id: string) {
	chat_select_space(id)
	chat_ui.scroll = 0
	chat_ui.open = false
	shell_set_chat(true)
	chat_save()
}

/// the space's latest chat (or a new one) becomes the current chat
chat_select_space :: proc(id: string) {
	chat_load()
	pick := -1
	best := i64(-1)
	for &c, i in chats.chats {
		if c.space != id do continue
		u := chat_updated(&c)
		if u >= best { best, pick = u, i }
	}
	if pick < 0 {
		append(&chats.chats, Chat{space = strings.clone(id)})
		pick = len(chats.chats) - 1
	}
	chats.cur = pick
}

/// a space removed: its chats go to Home
chat_space_removed :: proc(id: string) {
	chat_load()
	for &c in chats.chats do if c.space == id {
		delete(c.space)
		c.space = ""
	}
	if chat_ui.open_id == id do chat_ui.open = false
	chat_save()
}

// ---------------------------------------------------------------- what a click does

Chat_Op :: enum u8 { Space, Space_Add, Example, Send, Open_Url, Open_Tab, Row, New_Chat, Palette, Downloads, To_Chat, Finish_Page, Side_Toggle, Side_Close, Side_Pin, Mic, Speaker }

@(private="file") act_of :: proc(op: Chat_Op, n := 0, s := "") -> Action {
	return {op = .Chat, n = int(op), n2 = n, s = len(s) > 0 ? keep(s) : ""}
}

chat_act :: proc(a: Action) {
	switch Chat_Op(a.n) {
	case .Space:
		if chat_ui.open && chat_ui.open_id == a.s {
			chat_ui.open = false
		} else {
			delete(chat_ui.open_id)
			chat_ui.open, chat_ui.open_id = true, strings.clone(a.s)
		}
	case .Space_Add:
		ui.panel_anchor = chat_ui.anchor
		act({op = .New_Container})
	case .Example:
		line_set(&ui.start, a.s)
		focus_field(.Start)
	case .Send:
		t := strings.clone(line_string(&ui.start), context.temp_allocator)
		line_set(&ui.start, "")
		chat_ui.open = false
		chat_submit(t)
	case .Open_Url:
		chrome_set_focus(false)
		chat_open(chat_cur(), a.s)
	case .Open_Tab:
		if t := tab_by_id(a.n2); t != nil {
			chat_ui.open = false
			chrome_set_focus(false)
			browser_select(t)
			shell_set_chat(false)
		}
	case .Row:
		chats.cur = clamp(a.n2, 0, len(chats.chats) - 1)
		chat_ui.scroll = 0
		chat_ui.open = false
		shell_set_chat(true)
		chat_save()
	case .New_Chat:
		append(&chats.chats, Chat{space = strings.clone(a.s)})
		chats.cur = len(chats.chats) - 1
		chat_ui.scroll = 0
		chat_ui.open = false
		shell_set_chat(true)
		chat_save()
	case .Palette: palette_next()
	case .Downloads: chrome_open_downloads()
	case .Mic: // held, not clicked: chrome.odin presses and releases it
	case .Speaker: voice_speaker_toggle()
	case .To_Chat: shell_set_chat(true)
	case .Finish_Page:
		if t := b.current; t != nil do browser_close(t)
	case .Side_Toggle: side_toggle()
	case .Side_Close:
		if t := tab_by_id(a.n2); t != nil do browser_close(t)
	case .Side_Pin:
		if t := tab_by_id(a.n2); t != nil do tab_set_pinned(t, !t.pinned)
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

import "core:testing"

@(test)
test_chats_kept_leave_private :: proc(t: ^testing.T) {
	saved := chats
	defer chats = saved
	chats = Chats_File{cur = 2, chats = make([dynamic]Chat, context.temp_allocator)}
	append(&chats.chats, Chat{space = ""}, Chat{space = PRIVATE_ID}, Chat{space = "work"})
	k := chats_kept()
	testing.expect_value(t, len(k.chats), 2)
	testing.expect_value(t, k.cur, 1)
	for c in k.chats do testing.expect(t, c.space != PRIVATE_ID)
}
