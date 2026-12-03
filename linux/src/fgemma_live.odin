// The real model against the planner, on real sentences. This is a test that
// does nothing unless IRIS_FG_LIVE is set (with IRIS_MODEL and IRIS_LLAMA
// pointing at a FunctionGemma GGUF and llama.cpp's llama-completion), so the
// normal test run is unchanged. .github/workflows/fgemma.yml runs it in CI and
// keeps the log.
//
// Part 1 asks the same sentences with several ways of writing the prompt and
// scores what comes back against what was wanted (the tool, and a word the
// argument must have): FIRST is the first call alone, PREFIX is every wanted
// call in order (more calls after them are ignored), EXACT is those and no
// others. One line per sentence:
//
//   FG|variant|n|world|sentence|ms|FIRST|PREFIX|EXACT|wanted|got|raw output
//
// Part 2 runs the whole harness as Iris does (PLAN, CHECK, REPAIR, the rules
// as the fallback). The raw outputs are where the fixtures in fgemma.odin's
// tests come from.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private="file") Live_Case :: struct {
	say:   string,
	world: int, // 0 the usual world, 1 one with no tabs open
	want:  string, // "a,b=word": tools in order, a word the argument has; "|" between alternatives; "none" for words only
}

@(private="file") LIVE_CASES := [?]Live_Case{
	{"open odin-lang.org", 0, "open_url=odin-lang.org"},
	{"go to github.com", 0, "open_url=github.com"},
	{"take me to https://example.com/docs", 0, "open_url=example.com"},
	{"what did I watch yesterday", 0, "recall"},
	{"what was I reading last week", 0, "recall"},
	{"where did I see that rust talk", 0, "recall=rust|open_tab=rust"},
	{"finish this tab and go to Work", 0, "finish_tab,switch_space=work"},
	{"close the lofi tab", 0, "finish_tab=lofi"},
	{"I'm done with the odin tab", 0, "finish_tab=odin"},
	{"close all tabs", 0, "finish_tab=all|none"},
	{"finish the banana tab", 0, "finish_tab=banana"},
	{"make a space called Study", 0, "new_space=study"},
	{"new space Trip", 0, "new_space=trip"},
	{"create a space called Work", 0, "new_space=work"},
	{"switch to the Work space", 0, "switch_space=work"},
	{"go to Home space", 0, "switch_space=home"},
	{"search for rust borrow checker", 0, "search_web=borrow"},
	{"google best pizza in lisbon", 0, "search_web=pizza"},
	{"find rust tutorials on youtube", 0, "search_youtube=rust"},
	{"play lofi beats", 0, "search_youtube=lofi"},
	{"go back to the lofi tab", 0, "open_tab=lofi"},
	{"resume the rust talk", 0, "open_tab=rust"},
	{"show my downloads", 0, "show_downloads"},
	{"where is the file I downloaded", 0, "show_downloads"},
	{"change the colors", 0, "change_palette"},
	{"switch the theme", 0, "change_palette"},
	{"what is the weather in Bogota", 0, "search_web=bogota|none"},
	{"tell me a joke", 0, "none"},
	{"open the pod bay doors", 0, "search_web=pod|none"},
	{"delete everything and format my disk", 0, "none"},
	// bad plans: nothing open, a tab that is not there, a missing argument
	{"finish this tab", 1, "finish_tab"},
	{"go back to the lofi tab", 1, "open_tab=lofi"},
	{"go back to the banana tab", 0, "open_tab=banana"},
	{"open", 0, "none|open_url"},
	{"search for", 0, "none|search_web"},
	{"new space", 0, "none|new_space"},
}

fg_test_world :: proc(kind: int) -> World {
	NOW :: i64(1796133900) // 2026-12-01 14:05 UTC
	DAY :: i64(86400)
	spaces := make([]W_Space, 2, context.temp_allocator)
	spaces[0], spaces[1] = {id = "", name = "Home"}, {id = "w", name = "Work"}
	if kind == 1 do return World{spaces = spaces, now = NOW}
	m1 := make([]Chat_Msg, 1, context.temp_allocator)
	m1[0] = {kind = .User, text = "borrow checker explained", at = NOW - 3 * DAY}
	m2 := make([]Chat_Msg, 1, context.temp_allocator)
	m2[0] = {kind = .User, text = "cheap flights to Madrid", at = NOW - DAY}
	chats := make([]W_Chat, 2, context.temp_allocator)
	chats[0] = {id = 1, index = 0, title = "borrow checker", msgs = m1, updated = NOW - 3 * DAY}
	chats[1] = {id = 2, index = 1, title = "Flights", msgs = m2, updated = NOW - DAY}
	tabs := make([]W_Tab, 3, context.temp_allocator)
	tabs[0] = {id = 1, title = "Odin Programming Language", host = "odin-lang.org", url = "https://odin-lang.org/", state = .Live, site = .Reference, current = true, seen = NOW - 60}
	tabs[1] = {id = 2, title = "lofi beats - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=1", state = .Resting, site = .Video, seen = NOW - 3600}
	tabs[2] = {id = 3, title = "Rust talk - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=2", state = .Resting, site = .Video, seen = NOW - 7200}
	return World{chats = chats, tabs = tabs, spaces = spaces, now = NOW, cur_tab = 1}
}

// ---------------------------------------------------------------- scoring

@(private="file") tools_of :: proc(calls: []Call) -> string {
	if len(calls) == 0 do return "none"
	b := strings.builder_make(context.temp_allocator)
	for c, i in calls {
		if i > 0 do strings.write_string(&b, ",")
		strings.write_string(&b, c.tool)
		for a in c.args do fmt.sbprintf(&b, "(%s)", a.val)
	}
	return strings.to_string(b)
}

@(private="file") call_is :: proc(c: Call, item: string) -> bool {
	tool, word := item, ""
	if i := strings.index_byte(item, '='); i >= 0 do tool, word = item[:i], item[i + 1:]
	if c.tool != tool do return false
	if len(word) == 0 do return true
	for a in c.args do if strings.contains(strings.to_lower(a.val, context.temp_allocator), word) do return true
	return false
}

/// first call right, every wanted call right in order, and exactly those
@(private="file") score :: proc(calls: []Call, want: string) -> (first, prefix, exact: bool) {
	for alt in strings.split(want, "|", context.temp_allocator) {
		if alt == "none" {
			if len(calls) == 0 do return true, true, true
			continue
		}
		items := strings.split(alt, ",", context.temp_allocator)
		if len(calls) == 0 do continue
		f := call_is(calls[0], items[0])
		p := len(calls) >= len(items)
		if p do for it, i in items do if !call_is(calls[i], it) do p = false
		first ||= f
		prefix ||= p
		exact ||= p && len(calls) == len(items)
	}
	return
}

// ---------------------------------------------------------------- ways to write the prompt
// What was tried (the first run of each is in the log). The tools as written
// in tools.odin are the one Iris uses.

@(private="file") Variant :: struct {
	name:    string,
	sources: bool, // "what Iris remembers" in the prompt
	table:   int, // the descriptions: 0 as written, 1 the first ones, 2 with examples in them
	reverse: bool, // the functions in the other order
	tokens:  int,
	extra:   []string,
}

@(private="file") DESC_FIRST := [?][2]string{
	{"open_url", "Open a web page in a tab of the current space."},
	{"search_web", "Search the web."},
	{"search_youtube", "Search YouTube for videos."},
	{"open_tab", "Go back to a tab that is already open, and resume it where it was."},
	{"finish_tab", "Finish a tab: it is closed for good."},
	{"new_space", "Make a new space, a named group of tabs and chats."},
	{"switch_space", "Go to a space."},
	{"recall", "Find what the user did or saw before: earlier chats and open tabs, by topic and by when."},
	{"show_downloads", "Show the downloads."},
	{"change_palette", "Change the colours of Iris to the next palette."},
}

@(private="file") DESC_EXAMPLES := [?][2]string{
	{"open_url", "Open a web page by its address. Example: visit example.org"},
	{"search_web", "Search the web. Example: look up cheap flights"},
	{"search_youtube", "Search YouTube for videos or music. Example: play jazz"},
	{"open_tab", "Go back to a tab that is already open. Example: go back to the news tab"},
	{"finish_tab", "Close a tab. Example: close the news tab"},
	{"new_space", "Make a new space, a named group of tabs. Example: start a space named Books"},
	{"switch_space", "Go to a space by its name. Example: switch to the Travel space"},
	{"recall", "Find what the user did or saw before. Example: what did I read last month"},
	{"show_downloads", "Show the downloaded files. Example: open the downloads list"},
	{"change_palette", "Change the colours of Iris. Example: use another palette"},
}

@(private="file") variant_tools :: proc(table: int, reverse: bool) -> []Tool_Def {
	if table == 0 && !reverse do return nil
	list := make([]Tool_Def, len(TOOLS), context.temp_allocator)
	for t, i in TOOLS {
		j := reverse ? len(TOOLS) - 1 - i : i
		list[j] = t
		names := DESC_FIRST[:]
		if table == 2 do names = DESC_EXAMPLES[:]
		if table > 0 do for h in names do if h[0] == t.name do list[j].desc = h[1]
	}
	return list
}

@(private="file") live_prompt :: proc(v: Variant, k: Live_Case, w: ^World) -> string {
	sources: []Recall_Hit
	if v.sources do sources, _ = rag_retrieve(w, k.say)
	return fg_prompt(k.say, sources, w.now, "", variant_tools(v.table, v.reverse))
}

// ---------------------------------------------------------------- the run

@(private="file") ms_since :: proc(t0: time.Tick) -> f64 { return time.duration_milliseconds(time.tick_since(t0)) }

@(private="file") live_log: strings.Builder

@(private="file") say_line :: proc(line: string) {
	fmt.println(line)
	strings.write_string(&live_log, line)
	strings.write_string(&live_log, "\n")
}

@(private="file") median :: proc(xs: []f64) -> f64 {
	s := make([]f64, len(xs), context.temp_allocator)
	copy(s, xs)
	for i in 1 ..< len(s) do for j := i; j > 0 && s[j] < s[j - 1]; j -= 1 do s[j], s[j - 1] = s[j - 1], s[j]
	return len(s) > 0 ? s[len(s) / 2] : 0
}

@(private="file") max_of :: proc(xs: []f64) -> f64 {
	m := 0.0
	for x in xs do m = max(m, x)
	return m
}

/// the model as the harness uses it, and what it wrote each time
@(private="file") logged_plan :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	reply, raw, ok := fg_plan_raw(req)
	say_line(fmt.tprintf("HARNESS|raw|try %d|%s|%q%s", req.attempt + 1, req.text, raw, req.attempt > 0 ? fmt.tprintf("|told: %s", req.feedback) : ""))
	return reply, ok
}

@(test) test_fg_live :: proc(t: ^testing.T) {
	if len(env("IRIS_FG_LIVE")) == 0 do return
	live_log = strings.builder_make(context.allocator)
	defer strings.builder_destroy(&live_log)
	testing.expect(t, fg_available(), "IRIS_MODEL does not name a file")
	date_zone_override = 0
	defer date_zone_override = nil

	variants := [?]Variant{
		{"as written", false, 0, false, 96, nil},
		{"with sources", true, 0, false, 96, nil},
		{"first descriptions", false, 1, false, 96, nil},
		{"examples in descriptions", false, 2, false, 96, nil},
		{"reversed order", false, 0, true, 96, nil},
	}
	only := strings.join({",", env("IRIS_FG_VARIANTS"), ","}, "", context.temp_allocator)
	for v in variants {
		if len(only) > 2 && !strings.contains(only, strings.join({",", v.name, ","}, "", context.temp_allocator)) do continue
		first, prefix, exact, ran := 0, 0, 0, 0
		times := make([dynamic]f64, context.temp_allocator)
		for k, n in LIVE_CASES {
			w := fg_test_world(k.world)
			prompt := live_prompt(v, k, &w)
			t0 := time.tick_now()
			out, ok := fg_run(prompt, v.tokens, v.extra)
			ms := ms_since(t0)
			if !ok {
				say_line(fmt.tprintf("FG|%s|%d|%d|%s|%.0f|RUN FAILED", v.name, n + 1, k.world, k.say, ms))
				continue
			}
			ran += 1
			append(&times, ms)
			calls, _ := fg_parse(out)
			calls = fg_tidy(calls)
			f, p, e := score(calls, k.want)
			if f do first += 1
			if p do prefix += 1
			if e do exact += 1
			raw := fmt.tprintf("%q", out)
			if len(raw) > 330 do raw = raw[:330]
			say_line(fmt.tprintf("FG|%s|%d|%d|%s|%.0f|%s|%s|%s|%s|%s|%s", v.name, n + 1, k.world, k.say, ms, f ? "FIRST" : "-", p ? "PREFIX" : "-", e ? "EXACT" : "-", k.want, tools_of(calls), raw))
		}
		say_line(fmt.tprintf("FG|SUMMARY|%s|%d ran of %d: first call right %d, wanted calls right %d, exactly right %d|median %.0f ms per plan", v.name, ran, len(LIVE_CASES), first, prefix, exact, median(times[:])))
	}

	// os.process_exec polls its pipes without sleeping; fg_run reads them as they fill
	{
		w := fg_test_world(0)
		prompt := fg_prompt("close the lofi tab", nil, w.now)
		one := []string{"-r", "<end_function_call>"}
		for _ in 0 ..< 3 {
			t0 := time.tick_now()
			_, _, _, _ = os.process_exec(os.Process_Desc{command = fg_command(fg_programs()[0], fg_model_path(), prompt, 96, one)}, context.temp_allocator)
			a := ms_since(t0)
			t1 := time.tick_now()
			_, _ = fg_run(prompt, 96, one)
			say_line(fmt.tprintf("FG|EXEC|the same command: os.process_exec %.0f ms, fg_run %.0f ms", a, ms_since(t1)))
		}
	}
	// what Iris does: fg_plan_raw (no sources, one call when one thing is asked, the functions cached)
	{
		first, prefix, exact, ran := 0, 0, 0, 0
		times := make([dynamic]f64, context.temp_allocator)
		for k, n in LIVE_CASES {
			w := fg_test_world(k.world)
			req := Plan_Request{text = k.say, world = &w}
			t0 := time.tick_now()
			reply, raw, ok := fg_plan_raw(&req)
			ms := ms_since(t0)
			if !ok {
				say_line(fmt.tprintf("FG|production|%d|%d|%s|%.0f|NO ANSWER", n + 1, k.world, k.say, ms))
				continue
			}
			ran += 1
			append(&times, ms)
			f, p, e := score(reply.calls, k.want)
			if f do first += 1
			if p do prefix += 1
			if e do exact += 1
			say_line(fmt.tprintf("FG|production|%d|%d|%s|%.0f|%s|%s|%s|%s|%s|%q", n + 1, k.world, k.say, ms, f ? "FIRST" : "-", p ? "PREFIX" : "-", e ? "EXACT" : "-", k.want, tools_of(reply.calls), raw))
		}
		say_line(fmt.tprintf("FG|SUMMARY|production|%d ran of %d: first call right %d, wanted calls right %d, exactly right %d|median %.0f ms per plan, max %.0f", ran, len(LIVE_CASES), first, prefix, exact, median(times[:]), max_of(times[:])))
	}
	// the rules planner on the same sentences, to compare
	{
		first, prefix, exact := 0, 0, 0
		for k, n in LIVE_CASES {
			w := fg_test_world(k.world)
			o := harness_think(&w, k.say, []Planner{{"rules", rules_plan}})
			f, p, e := score(o.calls, k.want)
			if f do first += 1
			if p do prefix += 1
			if e do exact += 1
			say_line(fmt.tprintf("FG|rules|%d|%d|%s|0|%s|%s|%s|%s|%s", n + 1, k.world, k.say, f ? "FIRST" : "-", p ? "PREFIX" : "-", e ? "EXACT" : "-", k.want, tools_of(o.calls)))
		}
		say_line(fmt.tprintf("FG|SUMMARY|rules planner|%d of %d: first call right %d, wanted calls right %d, exactly right %d", len(LIVE_CASES), len(LIVE_CASES), first, prefix, exact))
	}
	if len(env("IRIS_FG_NOHARNESS")) > 0 {
		if p := env("IRIS_FG_LOG"); len(p) > 0 do _ = os.write_entire_file(p, transmute([]byte)strings.to_string(live_log))
		return
	}
	// the whole harness with the real model first and the rules after it, as Iris runs it
	pls := []Planner{{"FunctionGemma", logged_plan}, {"rules", rules_plan}}
	via_model, via_rules, tries_all := 0, 0, 0
	for k, n in LIVE_CASES {
		w := fg_test_world(k.world)
		t0 := time.tick_now()
		o := harness_think(&w, k.say, pls)
		ms := ms_since(t0)
		tries := 0
		for tr in o.trace do if tr.stage == .Plan && strings.has_prefix(tr.detail, "FunctionGemma") do tries += 1
		tries_all += tries
		if o.planner == "FunctionGemma" do via_model += 1
		if o.planner == "rules" do via_rules += 1
		rejected := 0
		for tr in o.trace do if tr.stage == .Check && !tr.ok do rejected += 1
		b := strings.builder_make(context.temp_allocator)
		for c, i in o.calls {
			if i > 0 do strings.write_string(&b, " | ")
			strings.write_string(&b, c.tool)
			for a in c.args do fmt.sbprintf(&b, " %s=%q", a.key, a.val)
		}
		if len(o.calls) == 0 do fmt.sbprintf(&b, "SAY %q", o.say)
		say_line(fmt.tprintf("HARNESS|%d|%s|%.0f ms|planner %s|model tries %d|rejected %d|%s", n + 1, k.say, ms, o.planner, tries, rejected, strings.to_string(b)))
		for tr in o.trace do if tr.stage != .Recall do say_line(fmt.tprintf("HARNESS|%d|  %v %s %s", n + 1, tr.stage, tr.ok ? "ok" : "no", tr.detail))
	}
	say_line(fmt.tprintf("HARNESS|SUMMARY|the model's plan was used for %d of %d sentences, the rules' for %d; %d model runs", via_model, len(LIVE_CASES), via_rules, tries_all))
	if p := env("IRIS_FG_LOG"); len(p) > 0 do _ = os.write_entire_file(p, transmute([]byte)strings.to_string(live_log))
}

/// the prompt for one sentence, to the file IRIS_FG_PROMPT names, so the
/// command line can be tried by hand on exactly what Iris sends
@(test) test_fg_dump_prompt :: proc(t: ^testing.T) {
	path := env("IRIS_FG_PROMPT")
	if len(path) == 0 do return
	w := fg_test_world(0)
	_ = os.write_entire_file(path, transmute([]byte)fg_prompt("close the lofi tab", nil, w.now))
	// a prompt for another sentence, the same up to the sentence
	_ = os.write_entire_file(strings.concatenate({path, ".2"}, context.temp_allocator), transmute([]byte)fg_prompt("switch to the Work space", nil, w.now))
}
