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
	tick:  int `json:"-"`, // names the chat while a plan is being made for it (not kept)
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

/// a line the user sent: understood, checked, run, answered. The rules that are sure answer at once;
/// the model (when it is installed) is asked off the typing path and answers when it is ready; with no
/// model the rules that guess plan, as they always did. Whatever plans, nothing runs unchecked, and a
/// call that is never run unasked (closing every tab, forgetting the data) waits for a yes.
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
	if chat_confirm_step(c, text, asked) do return
	if chat_meta(c, text) {
		chat_save()
		chrome_push()
		return
	}
	w := world_now()
	if fg_available() {
		if o, ok := fg_plan_now(&w, text); ok {
			chat_run_outcome(c, text, fg_as_outcome(o, "rules"), asked)
			return
		}
		chat_think(c, text, &w, asked)
		return
	}
	o := harness_think(&w, text)
	chat_run_outcome(c, text, o, asked)
	if _, sure := fg_plan_now(&w, text); !sure do chat_offer_model(c)
}

/// a plan of the model or the sure rules as the harness's Outcome (what chat_run_outcome runs)
@(private="file") fg_as_outcome :: proc(o: Fg_Outcome, planner: string) -> Outcome {
	out := Outcome{planner = planner}
	tr := make([dynamic]Trace, context.temp_allocator)
	names := make([dynamic]string, context.temp_allocator)
	for c in o.calls do append(&names, c.tool)
	switch {
	case o.abstained && len(o.calls) == 0:
		append(&tr, Trace{.Plan, "Plan", fmt.tprintf("%s: nothing to do", planner), true})
		// no calls and no words: chat_run_outcome says it in the sentence's language
	case len(o.calls) > 0 && !o.verdict.ok:
		// refused by the checks: nothing runs; the person is told why and can say more
		append(&tr, Trace{.Plan, "Plan", fmt.tprintf("%s: %s", planner, strings.join(names[:], ", ", context.temp_allocator)), true})
		append(&tr, Trace{.Check, "Check", fmt.tprintf("%s: %s", o.verdict.rule, o.verdict.why), false})
		out.say = o.verdict.why
	case len(o.calls) > 0:
		append(&tr, Trace{.Plan, "Plan", fmt.tprintf("%s: %s", planner, strings.join(names[:], ", ", context.temp_allocator)), true})
		append(&tr, Trace{.Check, "Check", fmt.tprintf("%d %s agree with what is open", len(o.calls), len(o.calls) == 1 ? "step" : "steps"), true})
		out.calls = o.calls
	}
	out.trace = tr[:]
	return out
}

// ---------------------------------------------------------------- asking before a destructive call

@(private="file") Confirm_Wait :: struct {
	calls: []Call,
	text:  string,
	until: i64,
	tick:  int,
}
@(private="file") confirm_wait: Confirm_Wait

@(private="file") YES_WORDS := [?]string{"yes", "y", "yeah", "yep", "ok", "okay", "sure", "confirm", "do it", "go ahead", "si", "dale", "claro", "listo", "confirmo", "hagale", "hazlo"}
@(private="file") NO_WORDS := [?]string{"no", "nope", "cancel", "stop", "never mind", "nevermind", "cancela", "cancelar", "mejor no", "nel", "para"}

@(private="file") is_word_in :: proc(f: string, list: []string) -> bool {
	for w in list do if f == w do return true
	return false
}

@(private="file") calls_clone :: proc(calls: []Call) -> []Call {
	out := make([]Call, len(calls))
	for c, i in calls {
		out[i].tool = strings.clone(c.tool)
		out[i].args = make([]Arg, len(c.args))
		for a, k in c.args do out[i].args[k] = {strings.clone(a.key), strings.clone(a.val)}
	}
	return out
}

/// what the sentence asks the person to confirm, in words
@(private="file") confirm_question :: proc(calls: []Call, text: string) -> string {
	es := fg_lang(text) == "es"
	parts := make([dynamic]string, context.temp_allocator)
	for c in calls do switch c.tool {
	case "close_all_tabs": append(&parts, es ? "cerrar todas las pestanas (las fijadas se quedan)" : "close every tab (pinned ones stay)")
	case "clear_data": append(&parts, es ? "borrar las pestanas cerradas, el informe de privacidad y los datos de los sitios al cerrar Iris" : "forget the closed tabs, the privacy report and, when Iris closes, the site data")
	}
	what := strings.join(parts[:], es ? " y " : " and ", context.temp_allocator)
	if es do return fmt.tprintf("Eso va a %s. Di si para hacerlo, o cualquier otra cosa para dejarlo.", what)
	return fmt.tprintf("That will %s. Say yes to do it, or anything else to leave it.", what)
}

/// the calls in words, for a question
@(private="file") describe_calls :: proc(calls: []Call) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	for c in calls {
		title := c.tool
		if d, ok := tool_by_name(c.tool); ok do title = d.title
		if len(c.args) == 0 {
			append(&parts, title)
		} else {
			vals := make([dynamic]string, context.temp_allocator)
			for a in c.args do append(&vals, a.val)
			append(&parts, fmt.tprintf("%s (%s)", title, strings.join(vals[:], ", ", context.temp_allocator)))
		}
	}
	return strings.join(parts[:], " + ", context.temp_allocator)
}

/// the model made a plan it is not sure of: it is said, and nothing runs until the person says yes
@(private="file") chat_ask_unsure :: proc(c: ^Chat, text: string, calls: []Call) {
	confirm_wait = {calls = calls_clone(calls), text = strings.clone(text), until = now_seconds() + 120, tick = chat_tick(c)}
	if fg_lang(text) == "es" {
		say(c, fmt.tprintf("No estoy seguro de haber entendido. Haria esto: %s. Di si para hacerlo, o cualquier otra cosa para dejarlo.", describe_calls(calls)))
	} else {
		say(c, fmt.tprintf("I am not sure I understood. I would do this: %s. Say yes to do it, or anything else to leave it.", describe_calls(calls)))
	}
	chat_save()
	chrome_push()
}

/// a line that answers a question waiting for a yes: true if it was (the plan runs, or is dropped)
@(private="file") chat_confirm_step :: proc(c: ^Chat, text: string, asked: int) -> bool {
	if len(confirm_wait.calls) == 0 do return false
	cw := confirm_wait
	confirm_wait = {}
	defer {
		for call in cw.calls do delete(call.args)
		delete(cw.calls)
		delete(cw.text)
	}
	if now_seconds() > cw.until || cw.tick != c.tick do return false
	f := fg_fold(strings.trim(strings.trim_space(text), " .!?,"))
	switch {
	case is_word_in(f, YES_WORDS[:]):
		w := world_now()
		// the world may have changed since it was asked: the checks run again
		if v, _ := check_plan(&w, cw.calls, cw.text); !v.ok {
			say(c, v.why)
			chat_save()
			chrome_push()
			return true
		}
		chat_run_outcome(c, cw.text, Outcome{calls = cw.calls, planner = "confirmed"}, asked, true)
		return true
	case is_word_in(f, NO_WORDS[:]):
		say(c, fg_lang(text) == "es" ? "Dejado como estaba." : "Left as it was.")
		chat_save()
		chrome_push()
		return true
	}
	return false
}

/// runs a plan the harness (or the model) made: its steps, its words, and where it leaves you
@(private="file") chat_run_outcome :: proc(c: ^Chat, text: string, o: Outcome, asked: int, confirmed := false) {
	// a call that is never run unasked: ask, and keep the plan for a yes
	if !confirmed do for call in o.calls do if tool_confirms(call.tool) {
		confirm_wait = {calls = calls_clone(o.calls), text = strings.clone(text), until = now_seconds() + 120, tick = chat_tick(c)}
		say(c, confirm_question(o.calls, text))
		chat_save()
		chrome_push()
		return
	}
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
	if len(o.say) > 0 {
		say(c, o.say)
	} else if len(o.calls) == 0 && o.planner != "" && o.planner != "rules-guess" {
		// the model said it is not for a tool: said in the language of the sentence
		say(c, fg_no_action_reply(text))
	}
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

// ---------------------------------------------------------------- the model, off the typing path

@(private="file") tick_next: int
@(private="file") chat_tick :: proc(c: ^Chat) -> int {
	if c.tick == 0 {
		tick_next += 1
		c.tick = tick_next
	}
	return c.tick
}

@(private="file") Think :: struct {
	tick:     int,
	text:     string,
	asked:    int,
	node_msg: int,
}

/// shows that the model is working, and asks it; the typing goes on
@(private="file") chat_think :: proc(c: ^Chat, text: string, w: ^World, asked: int) {
	tick := chat_tick(c)
	push(c, {kind = .Nodes, nodes = nodes_of(Chat_Node{icon = .Sparkle, title = "THINKING", detail = "FunctionGemma", state = .Running})})
	job := new(Think)
	job^ = {tick, strings.clone(text), asked, len(c.msgs) - 1}
	chat_ui.scroll = 0
	chrome_push()
	fg_plan_async(text, fg_context_of(w), job, chat_think_done)
}

/// the model's answer is in (on the main loop): the thinking line goes, the plan is run or refused
@(private="file") chat_think_done :: proc(token: rawptr, o: ^Fg_Outcome) {
	job := cast(^Think)token
	defer {
		delete(job.text)
		free(job)
	}
	idx := -1
	for &ch, i in chats.chats do if ch.tick == job.tick do idx = i
	if idx < 0 do return // the chat is gone
	c := &chats.chats[idx]
	if job.node_msg < len(c.msgs) && c.msgs[job.node_msg].kind == .Nodes && len(c.msgs[job.node_msg].nodes) > 0 && c.msgs[job.node_msg].nodes[0].title == "THINKING" {
		ordered_remove(&c.msgs, job.node_msg)
	}
	w := world_now()
	if len(o.err) > 0 {
		// the model could not be asked (not started, gone): the rules that guess, as before it was there
		out := harness_think(&w, job.text, []Planner{{"rules", rules_plan}})
		chat_run_outcome(c, job.text, out, job.asked)
		return
	}
	if o.gated && o.verdict.ok && len(o.calls) > 0 {
		chat_ask_unsure(c, job.text, o.calls)
		return
	}
	chat_run_outcome(c, job.text, fg_as_outcome(o^, "FunctionGemma"), job.asked)
}

// ---------------------------------------------------------------- the model's own settings, in the chat

@(private="file") offered_model: bool

/// said once, after a sentence only the rules that guess could plan: the model exists, and how to get it
@(private="file") chat_offer_model :: proc(c: ^Chat) {
	if offered_model || !fg_enabled() || !fg_install_needed() do return
	offered_model = true
	say(c, "Tip: Iris understands more sentences with a small model that runs on this computer (about 300 MB, downloaded once from Hugging Face and GitHub). Say \"download the model\" to get it, or \"turn off the local model\" to stop this tip.")
}

@(private="file") Install_Watch :: struct {
	tick:    int,
	msg:     int,
}

@(private="file") chat_meta :: proc(c: ^Chat, text: string) -> bool {
	f := fg_fold(strings.trim(strings.trim_space(text), " .!?,"))
	es := fg_lang(text) == "es"
	switch f {
	case "download the model", "install the model", "download model", "install model", "descarga el modelo", "instala el modelo", "baja el modelo":
		if !fg_install_needed() {
			say(c, es ? "El modelo ya esta instalado." : "The model is already installed.")
			return true
		}
		if !fg_install_start() {
			say(c, es ? "Ya se esta descargando." : "It is already downloading.")
			return true
		}
		say(c, es ? "Descargando el modelo..." : "Downloading the model...")
		settings().localModelOff = false
		settings_save()
		w := new(Install_Watch)
		w^ = {chat_tick(c), len(c.msgs) - 1}
		g_timeout_add_full(G_PRIORITY_DEFAULT, 500, proc "c" (d: rawptr) -> gboolean {
			context = main_context
			w := cast(^Install_Watch)d
			p := fg_install_progress()
			idx := -1
			for &ch, i in chats.chats do if ch.tick == w.tick do idx = i
			if idx >= 0 && w.msg < len(chats.chats[idx].msgs) {
				m := &chats.chats[idx].msgs[w.msg]
				line := fg_progress_line(p)
				if len(line) > 0 && line != m.text {
					m.text = strings.clone(line)
					chrome_push()
				}
			}
			if p.stage == .Done || p.stage == .Failed {
				if idx >= 0 do chat_save()
				free(w)
				return 0
			}
			return 1
		}, w, nil)
		return true
	case "turn off the local model", "disable the local model", "stop using the model", "apaga el modelo local", "desactiva el modelo local":
		settings().localModelOff = true
		settings_save()
		fg_shutdown()
		say(c, es ? "Modelo local apagado. Las reglas siguen." : "The local model is off. The rules still work.")
		return true
	case "turn on the local model", "enable the local model", "use the model", "enciende el modelo local", "activa el modelo local":
		settings().localModelOff = false
		settings_save()
		say(c, fg_install_needed() ? (es ? "Esta activado, pero falta descargarlo: di \"descarga el modelo\"." : "It is on, but not installed: say \"download the model\".") : (es ? "Modelo local activado." : "The local model is on."))
		return true
	}
	return false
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
	case "close_all_tabs":
		// pinned tabs stay; the rest go (a start page is made if none is left)
		doomed := make([dynamic]^Tab, context.temp_allocator)
		for t in b.tabs do if !t.pinned do append(&doomed, t)
		for t in doomed do if browser_has_tab(t) do browser_close(t)
		node.detail = strings.clone(fmt.tprintf("%d tabs", len(doomed)))
		said(after, fmt.tprintf("Finished %d %s.", len(doomed), len(doomed) == 1 ? "tab" : "tabs"))
	case "new_tab":
		browser_new_tab({container = space.id, select = true})
		shell_set_chat(true)
		said(after, "Opened a new tab.")
	case "new_private_tab":
		browser_new_tab({container = PRIVATE_ID, select = true})
		shell_set_chat(true)
		said(after, "Opened a private tab. Nothing in it is kept.")
	case "reopen_tab":
		if len(b.closed) == 0 {
			node.state, node.detail = .Failed, strings.clone("No closed tab to bring back.")
			break
		}
		browser_reopen()
		shell_set_chat(false)
		space.page = true
	case "set_theme":
		dark := call_arg(call, "mode") == "dark"
		theme_set(dark)
		node.detail = strings.clone(dark ? "dark" : "light")
		said(after, dark ? "Iris is dark now." : "Iris is light now.")
	case "set_zoom":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		switch call_arg(call, "direction") {
		case "in": browser_zoom(1)
		case "out": browser_zoom(-1)
		case "reset": browser_zoom(0)
		}
		node.detail = strings.clone(call_arg(call, "direction"))
		shell_set_chat(false)
		space.page = true
	case "toggle_mute":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		tab_toggle_mute(t)
		said(after, t.muted ? "Muted." : "Sound is on.")
	case "go_back", "go_forward", "reload_page":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		switch call.tool {
		case "go_back": tab_back(t)
		case "go_forward": tab_forward(t)
		case: tab_reload(t)
		}
		shell_set_chat(false)
		space.page = true
	case "read_page":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		reader_toggle(t)
		shell_set_chat(false)
		space.page = true
	case "find_in_page":
		t := b.current
		if t == nil || tab_is_start(t) || !tab_has_view(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		text := call_arg(call, "text")
		node.detail = strings.clone(text)
		shell_set_chat(false)
		space.page = true
		chrome_open_find()
		line_set(&ui.find, text)
		tab_find(t, text, "")
	case "save_page":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		// kept in this chat, where recall finds it ("what did I save about ...")
		title := len(t.title) > 0 ? t.title : display_url(t.url, context.temp_allocator)
		node.detail = strings.clone(title)
		said(after, fmt.tprintf("Remembered: %s (%s). Ask me what you saved, and I will find it.", title, t.url))
	case "set_shields":
		t := b.current
		if t == nil || tab_is_start(t) {
			node.state, node.detail = .Failed, strings.clone("No page in front.")
			break
		}
		host, _ := host_of(t.url, context.temp_allocator)
		want_on := call_arg(call, "state") == "on"
		node.detail = strings.clone(want_on ? "on" : "off")
		if !settings().shields {
			said(after, "Shields are off everywhere. Turn them on in the Shields panel first.")
			break
		}
		if shields_on_for(host) != want_on do act({op = .Shield_Site})
		said(after, want_on ? "Shields are on for this site." : "Shields are off for this site. The page reloads without them.")
	case "clear_data":
		closed_clear()
		privacy_forget()
		s := settings()
		s.clearOnExit = true
		settings_save()
		said(after, "Cleared the closed tabs and the privacy report. Cookies, history and site data go when Iris closes: forgetting on close is on.")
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

/// light or dark, as the theme setting says it
theme_set :: proc(dark: bool) {
	settings().theme = dark ? "dark" : "light"
	settings_save()
	theme.dark = dark
	palette_apply()
	engine_theme_changed()
}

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
