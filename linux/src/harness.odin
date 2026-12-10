// The harness: how a sentence becomes things done, in steps that can each be
// read, tested and shown to the person.
//
//   RECALL  what Iris remembers that bears on the request (rag.odin)
//   PLAN    a planner turns the sentence into calls of the tool table: the local
//           model (fgemma.odin) when it is installed, the rules otherwise
//   CHECK   the plan runs on a copy of the world (tools.odin check_plan): every
//           call must be well formed, name things that exist, say what it
//           means, and agree with the calls before it
//   REPAIR  a plan that fails is not run: the planner is told which rule said
//           no and why, and tries again (twice, unless it says the same again);
//           then the next planner tries
//
// So a model that guesses badly cannot open a tab that is not there or finish
// the wrong one: what reaches the browser has passed the same rules whoever
// wrote it. The result is an Outcome, plain data; running the calls is the
// chat's (chat.odin), so all of this works, and is tested, with no window.
package iris

import "core:fmt"
import "core:strings"
import "core:testing"

Stage :: enum u8 { Recall, Plan, Check, Repair }

Trace :: struct {
	stage:  Stage,
	title:  string,
	detail: string,
	ok:     bool,
}

Plan_Request :: struct {
	text:     string,
	world:    ^World,
	sources:  []Recall_Hit,
	span:     When,
	attempt:  int, // 0 the first try
	feedback: string, // why the last try was rejected
	rejected: Verdict,
	last:     []Call, // what that try was
	at:       int, // which call of it failed
}

Plan_Reply :: struct {
	calls: []Call,
	say:   string, // something to tell instead, or beside
}

/// a way to plan: false when it cannot (not installed, would not run)
Planner :: struct {
	name: string,
	plan: proc(req: ^Plan_Request) -> (Plan_Reply, bool),
}

Outcome :: struct {
	calls:   []Call,
	say:     string,
	trace:   []Trace,
	sources: []Recall_Hit,
	span:    When,
	planner: string,
}

MAX_TRIES :: 3

/// the planners, best first; the rules are last and always plan
harness_planners :: proc() -> []Planner {
	list := make([dynamic]Planner, context.temp_allocator)
	if fg_available() do append(&list, Planner{"FunctionGemma", fg_plan})
	append(&list, Planner{"rules", rules_plan})
	return list[:]
}

harness_think :: proc(w: ^World, text: string, planners: []Planner = nil) -> Outcome {
	out: Outcome
	tr := make([dynamic]Trace, context.temp_allocator)
	req := Plan_Request{text = strings.trim_space(text), world = w}

	// RECALL
	req.sources, req.span = rag_retrieve(w, text)
	out.sources, out.span = req.sources, req.span
	if len(req.sources) > 0 || req.span.ok {
		detail := fmt.tprintf("%d %s", len(req.sources), len(req.sources) == 1 ? "source" : "sources")
		if req.span.ok do detail = fmt.tprintf("%s, %s", detail, req.span.label)
		append(&tr, Trace{.Recall, "Recall", detail, true})
	}

	// PLAN, CHECK, REPAIR
	use := planners
	if len(use) == 0 do use = harness_planners()
	last_why := ""
	for pl in use {
		req.attempt, req.feedback, req.rejected, req.last, req.at = 0, "", {}, nil, 0
		for req.attempt < MAX_TRIES {
			reply, ok := pl.plan(&req)
			if !ok {
				append(&tr, Trace{.Plan, "Plan", fmt.tprintf("%s is not available", pl.name), false})
				break
			}
			append(&tr, Trace{.Plan, "Plan", fmt.tprintf("%s: %s", pl.name, describe_calls(reply.calls, reply.say)), true})
			if req.attempt > 0 && same_calls(reply.calls, req.last) {
				// told why and it said the same: asking again costs a model run and gets the same
				append(&tr, Trace{.Repair, "Repair", fmt.tprintf("%s said the same again", pl.name), false})
				break
			}
			if len(reply.calls) == 0 {
				// nothing to run: whatever it said is the answer
				out.say, out.planner, out.trace = reply.say, pl.name, tr[:]
				return out
			}
			v, at := check_plan(w, reply.calls, req.text)
			if v.ok {
				append(&tr, Trace{.Check, "Check", fmt.tprintf("%d %s agree with what is open", len(reply.calls), len(reply.calls) == 1 ? "step" : "steps"), true})
				out.calls, out.say, out.planner, out.trace = reply.calls, reply.say, pl.name, tr[:]
				return out
			}
			append(&tr, Trace{.Check, "Check", fmt.tprintf("%s: %s", v.rule, v.why), false})
			last_why = v.why
			req.attempt += 1
			req.feedback, req.rejected, req.last, req.at = v.why, v, reply.calls, at
			if req.attempt < MAX_TRIES do append(&tr, Trace{.Repair, "Repair", "trying again with the reason", true})
		}
	}
	out.say = len(last_why) > 0 ? last_why : "I did not understand that. Try saying where to go, or what to look up."
	out.trace = tr[:]
	return out
}

@(private="file") same_calls :: proc(a, b: []Call) -> bool {
	if len(a) != len(b) do return false
	for c, i in a {
		if c.tool != b[i].tool || len(c.args) != len(b[i].args) do return false
		for x, j in c.args do if x != b[i].args[j] do return false
	}
	return true
}

@(private="file") describe_calls :: proc(calls: []Call, say: string) -> string {
	if len(calls) == 0 do return len(say) > 0 ? "answers in words" : "nothing"
	b := strings.builder_make(context.temp_allocator)
	for c, i in calls {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, c.tool)
	}
	return strings.to_string(b)
}

// ---------------------------------------------------------------- addresses

/// text is a single word that is an address: has a scheme, or name.tld, or localhost
looks_like_url :: proc(s: string) -> bool {
	if len(s) == 0 || strings.contains_any(s, " \t") do return false
	if strings.has_prefix(s, "http://") || strings.has_prefix(s, "https://") || strings.has_prefix(s, "file://") || strings.has_prefix(s, "about:") do return true
	host := s
	if i := strings.index_any(host, "/?#"); i >= 0 do host = host[:i]
	if i := strings.last_index_byte(host, ':'); i >= 0 do host = host[:i]
	if host == "localhost" do return true
	dot := strings.last_index_byte(host, '.')
	if dot <= 0 || dot >= len(host) - 2 do return false // needs name.tld, tld of 2+ letters
	for c in host[dot + 1:] do if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) do return false
	return true
}

/// an address as the browser loads it: https:// unless it says otherwise
normalize_url :: proc(s: string, allocator := context.temp_allocator) -> string {
	if strings.contains(s, "://") || strings.has_prefix(s, "about:") do return s
	scheme := (strings.has_prefix(s, "localhost") || strings.has_prefix(s, "127.")) ? "http://" : "https://"
	return strings.concatenate({scheme, s}, allocator)
}

// ---------------------------------------------------------------- the rules planner
// Plain English by patterns: always there, free, and the same every time.
// What it cannot place is a web search, never a guess.

@(private="file") FILLER := [?]string{"please", "can you", "could you", "would you", "i want to", "i would like to", "i'd like to", "hey iris", "iris", "let's", "lets"}
@(private="file") OPEN_WORDS := [?]string{"open", "go to", "visit", "take me to", "navigate to", "load"}
@(private="file") SEARCH_WORDS := [?]string{"search for", "search", "find", "look up", "google", "look for"}
@(private="file") PLAY_WORDS := [?]string{"play", "watch", "show me videos of", "videos of", "videos about"}
@(private="file") FINISH_WORDS := [?]string{"finish", "close", "end", "i'm done with", "im done with", "done with", "kill"}
@(private="file") RESUME_WORDS := [?]string{"go back to", "back to", "resume", "switch to", "return to", "continue"}
@(private="file") RECALL_OPENERS := [?]string{"what did i", "what was i", "what have i", "where did i", "when did i", "did i", "remember", "recall", "which tab", "what tabs", "what was that", "what's that"}

@(private="file") strip_prefix_ci :: proc(s: string, words: []string) -> (rest: string, ok: bool) {
	for w in words {
		if len(s) > len(w) && strings.equal_fold(s[:len(w)], w) && s[len(w)] == ' ' {
			return strings.trim_space(s[len(w):]), true
		}
		if len(s) == len(w) && strings.equal_fold(s, w) do return "", true
	}
	return s, false
}

@(private="file") strip_filler :: proc(s: string) -> string {
	out := strings.trim_space(s)
	for changed := true; changed; {
		changed = false
		for w in FILLER {
			if rest, ok := strip_prefix_ci(out, {w}); ok && len(rest) < len(out) { out, changed = rest, true }
		}
		out = strings.trim(out, " ,.!?")
	}
	return out
}

@(private="file") starts_with_action :: proc(s: string) -> bool {
	for list in ([?][]string{OPEN_WORDS[:], SEARCH_WORDS[:], PLAY_WORDS[:], FINISH_WORDS[:], RESUME_WORDS[:]}) {
		for w in list do if len(s) >= len(w) && strings.equal_fold(s[:len(w)], w) && (len(s) == len(w) || s[len(w)] == ' ') do return true
	}
	return false
}

/// the clauses of a sentence: "open x and then finish the lofi tab" is two
@(private="file") clauses :: proc(text: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	rest := text
	SEPS := [?]string{" and then ", " then ", ", then ", " and "}
	for len(rest) > 0 {
		best, bw := -1, 0
		// found in the text itself, never in a lower-cased copy: lower-casing
		// can change a character's length (and a pasted invalid byte becomes
		// three), and a place found in the copy would cut the text elsewhere,
		// or past its end
		for sp in SEPS {
			i := index_ascii_fold(rest, sp)
			if i > 0 && (best < 0 || i < best) { best, bw = i, len(sp) }
		}
		if best < 0 {
			append(&out, rest)
			break
		}
		// "and" joins two actions only when an action follows ("find x and y" is one search)
		after := strings.trim_space(rest[best + bw:])
		if !starts_with_action(after) {
			append(&out, rest)
			break
		}
		append(&out, strings.trim_space(rest[:best]))
		rest = after
		// a pasted wall of "open x and open y and ..." is not split into
		// thousands of steps: past MAX_CALLS the plan is refused (check_plan)
		if len(out) == MAX_CALLS {
			append(&out, rest)
			break
		}
	}
	return out[:]
}

/// where sub (ASCII) first is in s, letters of either case alike; -1 if not
index_ascii_fold :: proc(s, sub: string) -> int {
	if len(sub) == 0 do return 0
	lower :: proc(c: u8) -> u8 { return c >= 'A' && c <= 'Z' ? c + 32 : c }
	outer: for i := 0; i + len(sub) <= len(s); i += 1 {
		for j in 0 ..< len(sub) do if lower(s[i + j]) != lower(sub[j]) do continue outer
		return i
	}
	return -1
}

@(private="file") call1 :: proc(tool, key, val: string) -> Call {
	args := make([]Arg, 1, context.temp_allocator)
	args[0] = {key, strings.clone(val, context.temp_allocator)}
	return {tool = tool, args = args}
}
@(private="file") one :: proc(c: Call) -> []Call {
	out := make([]Call, 1, context.temp_allocator)
	out[0] = c
	return out
}
@(private="file") call0 :: proc(tool: string) -> Call { return {tool = tool} }

/// the new space's name in "new space trip", "make a space called trip"
@(private="file") space_name_in :: proc(c: string) -> (name: string, ok: bool) {
	lc := strings.to_lower(c, context.temp_allocator)
	for lead in ([?]string{"new space ", "create a new space ", "create a space ", "create space ", "make a new space ", "make a space ", "make space ", "add a space ", "add a new space ", "add space ", "start a space ", "start a new space "}) {
		if strings.has_prefix(lc, lead) {
			n := strings.trim_space(c[len(lead):])
			for w in ([?]string{"called ", "named "}) do if strings.has_prefix(strings.to_lower(n, context.temp_allocator), w) do n = strings.trim_space(n[len(w):])
			return strings.trim(n, " \"'"), len(n) > 0
		}
	}
	return
}

@(private="file") clause_plan :: proc(w: ^World, c: string, out: ^[dynamic]Call, say: ^string) {
	lc := strings.to_lower(c, context.temp_allocator)
	switch {
	case strings.contains(lc, "download") && !starts_with_action_not_download(lc):
		append(out, call0("show_downloads"))
		return
	case strings.contains(lc, "palette") || strings.contains(lc, "theme") || strings.contains(lc, "colours") || strings.contains(lc, "colors"):
		if strings.contains(lc, "change") || strings.contains(lc, "next") || strings.contains(lc, "switch") {
			append(out, call0("change_palette"))
			return
		}
	}
	if name, ok := space_name_in(c); ok {
		append(out, call1("new_space", "name", name))
		return
	}
	// a space to go to: "go to the work space", "switch to space work"
	for lead in ([?]string{"switch to space ", "go to space ", "open space ", "go to the ", "switch to the "}) {
		if strings.has_prefix(lc, lead) {
			rest := strings.trim_space(c[len(lead):])
			if strings.has_suffix(strings.to_lower(rest, context.temp_allocator), " space") || strings.has_prefix(lc, "switch to space ") || strings.has_prefix(lc, "go to space ") || strings.has_prefix(lc, "open space ") {
				append(out, call1("switch_space", "space", rest))
				return
			}
		}
	}
	if rest, ok := strip_prefix_ci(c, FINISH_WORDS[:]); ok {
		append(out, call1("finish_tab", "tab", rest))
		return
	}
	// the question is about the past: look it up
	_, when_rest := parse_when(c, w.now)
	span := when_rest != strings.to_lower(c, context.temp_allocator)
	for op in RECALL_OPENERS do if strings.has_prefix(lc, op) || strings.contains(lc, strings.concatenate({" ", op, " "}, context.temp_allocator)) do span = true
	if span {
		append(out, call1("recall", "query", c))
		return
	}
	// a tab that is already open: "go back to the odin tab"
	if rest, ok := strip_prefix_ci(c, RESUME_WORDS[:]); ok {
		if _, how, _ := resolve_tab(w, rest); how != .None {
			append(out, call1("open_tab", "tab", rest))
			return
		}
		if looks_like_url(rest) {
			append(out, call1("open_url", "url", normalize_url(rest)))
			return
		}
	}
	if looks_like_url(c) {
		append(out, call1("open_url", "url", normalize_url(c)))
		return
	}
	if rest, ok := strip_prefix_ci(c, OPEN_WORDS[:]); ok {
		switch {
		case looks_like_url(rest):
			append(out, call1("open_url", "url", normalize_url(rest)))
		case true:
			// a tab already open by that name comes first; else it is a search
			if _, how, _ := resolve_tab(w, rest); how == .Found || how == .Ambiguous && strings.has_suffix(strings.to_lower(rest, context.temp_allocator), " tab") {
				append(out, call1("open_tab", "tab", rest))
			} else {
				append(out, call1("search_web", "query", rest))
			}
		}
		return
	}
	yt := strings.contains(lc, "youtube")
	q := c
	if rest, ok := strip_prefix_ci(q, PLAY_WORDS[:]); ok { q, yt = rest, true }
	if rest, ok := strip_prefix_ci(q, SEARCH_WORDS[:]); ok do q = rest
	for suf in ([?]string{" on youtube", " in youtube", " from youtube", " youtube"}) {
		if strings.has_suffix(strings.to_lower(q, context.temp_allocator), suf) do q = strings.trim_space(q[:len(q) - len(suf)])
	}
	if strings.has_prefix(strings.to_lower(q, context.temp_allocator), "youtube for ") do q = q[len("youtube for "):]
	if strings.has_prefix(strings.to_lower(q, context.temp_allocator), "youtube ") do q = q[len("youtube "):]
	if len(q) == 0 do return
	append(out, call1(yt ? "search_youtube" : "search_web", "query", q))
}

@(private="file") starts_with_action_not_download :: proc(lc: string) -> bool {
	// "search for download managers" is a search, not the downloads panel
	for w in SEARCH_WORDS do if strings.has_prefix(lc, w) do return true
	return false
}

/// the rules: a sentence as calls. On a second try it uses what the checker
/// said: a space that exists is gone to, not made; an address that cannot be
/// opened is searched for; a tab that is not there is looked for in the past.
rules_plan :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	if req.attempt > 0 && len(req.last) > 0 {
		bad := req.last[req.at]
		out := make([dynamic]Call, context.temp_allocator)
		append(&out, ..req.last[:req.at])
		switch {
		case req.rejected.rule == "unique" && bad.tool == "new_space":
			append(&out, call1("switch_space", "space", call_arg(bad, "name")))
		case req.rejected.rule == "url" && bad.tool == "open_url":
			append(&out, call1("search_web", "query", req.text))
		case req.rejected.rule == "exists" && bad.tool == "open_tab":
			append(&out, call1("recall", "query", call_arg(bad, "tab")))
		case:
			// it needs the person: say why, run nothing
			return {say = req.rejected.why}, true
		}
		append(&out, ..req.last[req.at + 1:])
		return {calls = out[:]}, true
	}
	out := make([dynamic]Call, context.temp_allocator)
	say: string
	for raw in clauses(strip_filler(req.text)) {
		c := strip_filler(raw)
		if len(c) > 0 do clause_plan(req.world, c, &out, &say)
	}
	if len(out) == 0 do return {say = "Tell me where to go, or what to look for."}, true
	return {calls = out[:]}, true
}

// ---------------------------------------------------------------- tests

@(private="file") test_world2 :: proc() -> World {
	tabs := make([]W_Tab, 3, context.temp_allocator)
	tabs[0] = {id = 1, title = "Odin Programming Language", host = "odin-lang.org", url = "https://odin-lang.org/", state = .Live, site = .Reference, current = true}
	tabs[1] = {id = 2, title = "lofi beats - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=1", state = .Resting, site = .Video}
	tabs[2] = {id = 3, title = "Rust talk - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=2", state = .Resting, site = .Video}
	spaces := make([]W_Space, 2, context.temp_allocator)
	spaces[0], spaces[1] = {id = "", name = "Home"}, {id = "w", name = "Work"}
	return World{tabs = tabs, spaces = spaces, cur_tab = 1, now = 1796133900}
}

@(private="file") summary :: proc(o: Outcome) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c, i in o.calls {
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, c.tool)
		for a in c.args do fmt.sbprintf(&b, " %s=%s", a.key, a.val)
	}
	if len(o.calls) == 0 do fmt.sbprintf(&b, "SAY %s", o.say)
	return strings.to_string(b)
}

@(test) test_think_rules :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world2()
	cases := [?]struct{ line, want: string }{
		{"open odin-lang.org", "open_url url=https://odin-lang.org"},
		{"odin-lang.org", "open_url url=https://odin-lang.org"},
		{"please open example.com and then finish the lofi tab", "open_url url=https://example.com | finish_tab tab=the lofi tab"},
		{"find rust borrow checker on youtube", "search_youtube query=rust borrow checker"},
		{"play lofi beats", "search_youtube query=lofi beats"},
		{"search the odin docs", "search_web query=the odin docs"},
		{"find salt and pepper recipes", "search_web query=salt and pepper recipes"},
		{"what is the capital of france", "search_web query=what is the capital of france"},
		{"open the pod bay doors", "search_web query=the pod bay doors"},
		{"go back to the lofi tab", "open_tab tab=the lofi tab"},
		{"resume the odin tab", "open_tab tab=the odin tab"},
		{"finish this tab", "finish_tab tab=this tab"},
		{"i'm done with the lofi tab", "finish_tab tab=the lofi tab"},
		{"new space Trip", "new_space name=Trip"},
		{"make a space called Study", "new_space name=Study"},
		{"go to the work space", "switch_space space=work space"},
		{"show my downloads", "show_downloads"},
		{"change the colors", "change_palette"},
		{"what did I watch yesterday", "recall query=what did I watch yesterday"},
		{"search for download managers", "search_web query=download managers"},
	}
	for c in cases {
		got := summary(harness_think(&w, c.line))
		testing.expectf(t, got == c.want, "%q: got %q, want %q", c.line, got, c.want)
	}
}

@(test) test_think_check_and_repair :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world2()
	// the space exists: the rules are told so, and go to it instead
	o := harness_think(&w, "new space Work")
	testing.expectf(t, summary(o) == "switch_space space=Work", "got %q", summary(o))
	repaired := false
	for tr in o.trace do if tr.stage == .Repair do repaired = true
	testing.expect(t, repaired, "the trace shows the repair")
	// finishing something that is not there: a tab never opened cannot be finished, and nothing runs
	o = harness_think(&w, "finish the banana tab")
	testing.expect(t, len(o.calls) == 0 && strings.contains(o.say, "banana"), o.say)
	// ambiguous: asks
	o = harness_think(&w, "finish the youtube tab")
	testing.expect(t, len(o.calls) == 0 && strings.contains(o.say, "fits 2 tabs"), o.say)
	// everything at once is not a guess to make
	o = harness_think(&w, "close all tabs")
	testing.expect(t, len(o.calls) == 0 && strings.contains(o.say, "Name the tab"), o.say)
}

/// a planner that is wrong the way a small model is: it finishes a tab that is not there
@(test) test_think_odd_text :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world2()
	// text whose lower case is longer or shorter than itself (a pasted invalid
	// byte, letters that change length) is split where it says "and"
	for line in ([?]string{"\xe9\xe9\xe9 and open example.com", "\u023a\u023a and open example.com", "\u212a\u0130 and open example.com", "OPEN example.com AND THEN finish the lofi tab"}) {
		o := harness_think(&w, line)
		testing.expectf(t, strings.contains(summary(o), "open_url url=https://example.com"), "%q: got %q", line, summary(o))
	}
	testing.expect_value(t, index_ascii_fold("Salt AND pepper", " and "), 4)
	testing.expect_value(t, index_ascii_fold("ab", " and "), -1)
	testing.expect_value(t, index_ascii_fold("", ""), 0)
	// a pasted wall of steps is refused, not run
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 500 {
		if i > 0 do strings.write_string(&b, " and ")
		strings.write_string(&b, "open example.com")
	}
	o := harness_think(&w, strings.to_string(b))
	testing.expectf(t, len(o.calls) == 0 && strings.contains(o.say, "at once"), "%d calls, %q", len(o.calls), o.say)
	// a few steps are still fine
	o = harness_think(&w, "open a.com and open b.com and open c.com")
	testing.expect_value(t, len(o.calls), 3)
}

@(private="file") bad_model :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	if req.attempt == 0 do return {calls = one(call1("finish_tab", "tab", "tab 99"))}, true
	// told why, it tries the right thing
	return {calls = one(call1("finish_tab", "tab", "lofi"))}, true
}

@(private="file") absent_model :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) { return {}, false }

@(test) test_think_model_is_checked :: proc(t: ^testing.T) {
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world2()
	o := harness_think(&w, "finish the lofi tab", {{"bad", bad_model}, {"rules", rules_plan}})
	testing.expect_value(t, summary(o), "finish_tab tab=lofi")
	testing.expect_value(t, o.planner, "bad")
	// a planner that is absent hands over to the next
	o = harness_think(&w, "open odin-lang.org", {{"none", absent_model}, {"rules", rules_plan}})
	testing.expect_value(t, o.planner, "rules")
	// a model that never gets it right is replaced by the rules, not trusted
	stubborn :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) { return {calls = one(call1("open_url", "url", "javascript:alert(1)"))}, true }
	o = harness_think(&w, "open odin-lang.org", {{"stubborn", stubborn}, {"rules", rules_plan}})
	testing.expect_value(t, o.planner, "rules")
	testing.expect_value(t, summary(o), "open_url url=https://odin-lang.org")
}

@(test) test_looks_like_url :: proc(t: ^testing.T) {
	testing.expect(t, looks_like_url("example.com") && looks_like_url("localhost:8080/x") && looks_like_url("https://a.b/c?d=1"))
	testing.expect(t, !looks_like_url("v1.2") && !looks_like_url("the pod") && !looks_like_url(""))
	testing.expect_value(t, normalize_url("localhost:8080/x"), "http://localhost:8080/x")
	testing.expect_value(t, normalize_url("example.com"), "https://example.com")
}
