// The agent, first part: a sentence becomes a plan, the plan runs as steps
// the chat shows as cards (pending, running, done, failed).
//
// The planner is code (rules over plain English). It is the place the small
// local model (FunctionGemma, with potion-base to choose the tool) plugs in:
// it will return the same []Step, and nothing after it changes. The model is
// not installed yet, so Summarize says so instead of pretending.
package iris

import "core:fmt"
import "core:testing"
import "core:strings"

Tool :: enum u8 { Open_Page, Web_Search, Youtube_Search, Reader, Summarize }

Step :: struct {
	tool: Tool,
	arg:  string,
}

@(private="file") TOOL_ICON := [Tool]Icon{.Open_Page = .Globe, .Web_Search = .Search, .Youtube_Search = .Play, .Reader = .Reader, .Summarize = .Eye}
@(private="file") TOOL_TITLE := [Tool]string{.Open_Page = "Open the page", .Web_Search = "Search the web", .Youtube_Search = "Search YouTube", .Reader = "Read the page", .Summarize = "Write the summary"}

// ---------------------------------------------------------------- the planner

@(private="file") FILLER := [?]string{"please", "can you", "could you", "would you", "i want to", "i would like to", "i'd like to", "hey iris", "iris"}
@(private="file") OPEN_WORDS := [?]string{"open", "go to", "visit", "take me to", "navigate to", "load"}
@(private="file") SEARCH_WORDS := [?]string{"search for", "search", "find", "look up", "google", "look for"}
@(private="file") PLAY_WORDS := [?]string{"play", "watch", "show me videos of", "videos of", "videos about"}

@(private="file") strip_filler :: proc(s: string) -> string {
	out := strings.trim_space(s)
	for changed := true; changed; {
		changed = false
		for w in FILLER {
			if rest, ok := strip_prefix_ci(out, {w}); ok { out, changed = rest, true }
		}
		out = strings.trim(out, " ,.")
	}
	return out
}

@(private="file") strip_prefix_ci :: proc(s: string, words: []string) -> (rest: string, ok: bool) {
	for w in words {
		if len(s) > len(w) && strings.equal_fold(s[:len(w)], w) && s[len(w)] == ' ' {
			return strings.trim_space(s[len(w):]), true
		}
	}
	return s, false
}

/// the clauses of a sentence: "open x and then read it" is two
@(private="file") clauses :: proc(text: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	rest := text
	SEPS := [?]string{" and then ", " then ", ", then ", " and "}
	for len(rest) > 0 {
		best, bw := -1, 0
		for sp in SEPS {
			i := strings.index(strings.to_lower(rest, context.temp_allocator), sp)
			if i > 0 && (best < 0 || i < best) { best, bw = i, len(sp) }
		}
		if best < 0 { append(&out, rest); break }
		// "and" joins two actions only when an action follows ("find x and y" is one search)
		after := strings.trim_space(rest[best + bw:])
		if !starts_with_action(after) {
			append(&out, rest)
			break
		}
		append(&out, strings.trim_space(rest[:best]))
		rest = after
	}
	return out[:]
}

@(private="file") starts_with_action :: proc(s: string) -> bool {
	for list in ([?][]string{OPEN_WORDS[:], SEARCH_WORDS[:], PLAY_WORDS[:], {"read", "summarize", "summarise", "summary", "tl;dr"}}) {
		for w in list do if len(s) >= len(w) && strings.equal_fold(s[:len(w)], w) && (len(s) == len(w) || s[len(w)] == ' ') do return true
	}
	return false
}

/// a sentence as steps. Words it does not know are a web search, never a guess.
agent_plan :: proc(text: string) -> []Step {
	out := make([dynamic]Step, context.temp_allocator)
	for raw in clauses(strip_filler(text)) {
		c := strip_filler(raw)
		if len(c) == 0 do continue
		lc := strings.to_lower(c, context.temp_allocator)
		switch {
		case strings.has_prefix(lc, "summar") || strings.has_prefix(lc, "tl;dr"):
			append(&out, Step{.Summarize, ""})
		case strings.has_prefix(lc, "read"):
			append(&out, Step{.Reader, ""})
		case:
			if rest, ok := strip_prefix_ci(c, OPEN_WORDS[:]); ok {
				if looks_like_url(rest) {
					append(&out, Step{.Open_Page, normalize_url(rest)})
				} else {
					append(&out, Step{.Web_Search, rest})
				}
				continue
			}
			yt := strings.contains(lc, "youtube")
			q := c
			if rest, ok := strip_prefix_ci(q, PLAY_WORDS[:]); ok { q, yt = rest, true }
			if rest, ok := strip_prefix_ci(q, SEARCH_WORDS[:]); ok do q = rest
			for suf in ([?]string{" on youtube", " in youtube", " from youtube", " youtube"}) {
				if strings.has_suffix(strings.to_lower(q, context.temp_allocator), suf) do q = strings.trim_space(q[:len(q) - len(suf)])
			}
			if strings.has_prefix(strings.to_lower(q, context.temp_allocator), "youtube for ") do q = q[len("youtube for "):]
			if len(q) == 0 do continue
			append(&out, Step{yt ? .Youtube_Search : .Web_Search, q})
		}
	}
	return out[:]
}

// ---------------------------------------------------------------- the runner

@(private="file") run: struct {
	active:  bool,
	chat:    int, // which chat, and which message holds the nodes
	msg:     int,
	steps:   []Step, // owned (heap)
	i:       int,
	waited:  int, // polls spent on the step in hand
	seen_load: bool,
}

agent_busy :: proc() -> bool { return run.active }

@(private="file") node :: proc() -> ^Chat_Node {
	c := &chats.chats[run.chat]
	return &c.msgs[run.msg].nodes[run.i]
}

@(private="file") set_node :: proc(st: Node_State, detail := "") {
	n := node()
	n.state = st
	if len(detail) > 0 {
		delete(n.detail)
		n.detail = strings.clone(detail)
	}
	chat_save()
	chrome_push()
}

/// starts a plan in the current chat. The steps appear at once as pending
/// cards; each one runs, and shows how it went.
agent_run :: proc(text: string) {
	steps := agent_plan(text)
	c := chat_cur()
	if len(steps) == 0 {
		chat_say(c, "I could not find an action in that. Try: open odin-lang.org, or find rust borrow checker on youtube.")
		return
	}
	if run.active {
		chat_say(c, "I am still working on the last request. It will take this one when it is done.")
		return
	}
	nodes := make([]Chat_Node, len(steps))
	for s, i in steps {
		detail := len(s.arg) > 0 ? s.arg : (s.tool == .Reader ? "in the page you are on" : "the page you are on")
		nodes[i] = Chat_Node{icon = TOOL_ICON[s.tool], title = strings.clone(TOOL_TITLE[s.tool]), detail = strings.clone(detail), meta = "", state = .Pending}
	}
	chat_push(c, {kind = .Nodes, nodes = nodes})
	run = {active = true, chat = chats.cur, msg = len(c.msgs) - 1, steps = make([]Step, len(steps))}
	for s, i in steps do run.steps[i] = Step{s.tool, strings.clone(s.arg)}
	chat_save()
	after(30, agent_tick, nil)
}

@(private="file") finish :: proc() {
	c := &chats.chats[run.chat]
	failed := false
	for n in c.msgs[run.msg].nodes do if n.state == .Failed do failed = true
	chat_say(c, failed ? "Some steps did not run; the cards above say why." : "Done.")
	for s in run.steps do delete(s.arg)
	delete(run.steps)
	run = {}
	chat_save()
	chrome_push()
}

@(private="file") next :: proc() {
	run.i += 1
	run.waited, run.seen_load = 0, false
	if run.i >= len(run.steps) do finish()
	else do after(30, agent_tick, nil)
}

@(private="file") agent_tick :: proc(_: rawptr) {
	if !run.active || run.chat >= len(chats.chats) do return
	c := &chats.chats[run.chat]
	s := run.steps[run.i]
	if run.waited == 0 do set_node(.Running)
	switch s.tool {
	case .Web_Search:
		url := search_url(s.arg, context.temp_allocator)
		chat_push(c, {kind = .Result, result = {thumb = shorten(s.arg, 22), title = shorten(s.arg, 60), source = "google.com", blurb = "The web results for your search.", url = strings.clone(url)}})
		set_node(.Done)
		next()
	case .Youtube_Search:
		url := strings.concatenate({"https://www.youtube.com/results?search_query=", escape(s.arg, context.temp_allocator)}, context.temp_allocator)
		chat_push(c, {kind = .Result, result = {thumb = shorten(s.arg, 22), title = shorten(s.arg, 60), source = "youtube.com", blurb = "The YouTube results for your search.", url = strings.clone(url)}})
		set_node(.Done)
		next()
	case .Open_Page:
		if run.waited == 0 {
			shell.chat = true
			browser_go(s.arg)
			shell_set_chat(true)
		}
		t := b.current
		if t != nil && t.loading do run.seen_load = true
		run.waited += 1
		switch {
		case t != nil && (run.seen_load || run.waited > 3) && !t.loading && len(t.url) > 0:
			host, _ := host_of(t.url, context.temp_allocator)
			set_node(.Done, len(host) > 0 ? host : t.url)
			chat_push(c, {kind = .Result, result = {thumb = shorten(len(t.title) > 0 ? t.title : host, 22), title = shorten(len(t.title) > 0 ? t.title : host, 60), source = host, blurb = "The page is open in this tab.", url = strings.clone(t.url)}})
			next()
		case run.waited > 200: // 30 s
			set_node(.Failed, "The page did not finish loading in 30 seconds.")
			next()
		case:
			after(150, agent_tick, nil)
		}
	case .Reader:
		t := b.current
		if t != nil && !tab_is_start(t) && (t.article || t.reader) {
			if !t.reader do reader_toggle(t)
			set_node(.Done)
		} else {
			set_node(.Failed, "This page has no article to read.")
		}
		next()
	case .Summarize:
		set_node(.Failed, "The local model is not installed yet; summaries come with it.")
		next()
	}
}

/// runs a plan to its end without waiting for the timer (for checks; a page load is not waited for)
agent_pump :: proc() {
	for n := 0; run.active && n < 50; n += 1 do agent_tick(nil)
}

@(private="file") shorten :: proc(s: string, n: int) -> string {
	return len(s) > n ? fmt.aprintf("%s…", s[:n]) : strings.clone(s)
}

// ---------------------------------------------------------------- tests

@(test) test_agent_plan :: proc(t: ^testing.T) {
	Case :: struct { line: string, steps: []Step }
	cases := [?]Case{
		{"open odin-lang.org", {{.Open_Page, "https://odin-lang.org"}}},
		{"please open odin-lang.org and then read it", {{.Open_Page, "https://odin-lang.org"}, {.Reader, ""}}},
		{"find rust borrow checker on youtube", {{.Youtube_Search, "rust borrow checker"}}},
		{"play lofi beats", {{.Youtube_Search, "lofi beats"}}},
		{"search the odin docs", {{.Web_Search, "the odin docs"}}},
		{"go to odin-lang.org and summarize it", {{.Open_Page, "https://odin-lang.org"}, {.Summarize, ""}}},
		{"find salt and pepper recipes", {{.Web_Search, "salt and pepper recipes"}}},
		{"open the odin docs", {{.Web_Search, "the odin docs"}}},
		{"what is the capital of france", {{.Web_Search, "what is the capital of france"}}},
		{"", {}},
	}
	for c in cases {
		got := agent_plan(c.line)
		ok := len(got) == len(c.steps)
		if ok do for s, i in c.steps do if got[i] != s do ok = false
		testing.expectf(t, ok, "%q planned %v, want %v", c.line, got, c.steps)
	}
}

/// the chat the running agent writes to, or -1
agent_chat :: proc() -> int { return run.active ? run.chat : -1 }
