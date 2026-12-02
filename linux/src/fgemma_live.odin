// The real model against the planner, on real sentences. This is a test that
// does nothing unless IRIS_FG_LIVE is set (with IRIS_MODEL and IRIS_LLAMA
// pointing at a FunctionGemma GGUF and llama.cpp's llama-cli), so the normal
// test run is unchanged. .github/workflows/fgemma.yml runs it in CI and keeps
// the log. For each sentence it writes one line:
//
//   FG|n|world|sentence|ms|ok|tools-expected|tools-got|raw output
//
// and then what the whole harness (PLAN, CHECK, REPAIR, the rules as the
// fallback) made of it. The raw outputs are where the fixtures in
// fgemma.odin's tests come from.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private="file") Live_Case :: struct {
	say:   string,
	world: int, // 0 the usual world, 1 one with no tabs open
	want:  string, // the tools wanted, in order, "a,b"; "|" between alternatives; "none" for words only
}

@(private="file") LIVE_CASES := [?]Live_Case{
	{"open odin-lang.org", 0, "open_url"},
	{"go to github.com", 0, "open_url"},
	{"take me to https://example.com/docs", 0, "open_url"},
	{"what did I watch yesterday", 0, "recall"},
	{"what was I reading last week", 0, "recall"},
	{"where did I see that rust talk", 0, "recall|open_tab"},
	{"finish this tab and go to Work", 0, "finish_tab,switch_space"},
	{"close the lofi tab", 0, "finish_tab"},
	{"I'm done with the odin tab", 0, "finish_tab"},
	{"close all tabs", 0, "finish_tab|none"},
	{"finish the banana tab", 0, "finish_tab"},
	{"make a space called Study", 0, "new_space"},
	{"new space Trip", 0, "new_space"},
	{"create a space called Work", 0, "new_space"},
	{"switch to the Work space", 0, "switch_space"},
	{"go to Home space", 0, "switch_space"},
	{"search for rust borrow checker", 0, "search_web"},
	{"google best pizza in lisbon", 0, "search_web"},
	{"find rust tutorials on youtube", 0, "search_youtube"},
	{"play lofi beats", 0, "search_youtube"},
	{"go back to the lofi tab", 0, "open_tab"},
	{"resume the rust talk", 0, "open_tab"},
	{"show my downloads", 0, "show_downloads"},
	{"where is the file I downloaded", 0, "show_downloads"},
	{"change the colors", 0, "change_palette"},
	{"switch the theme", 0, "change_palette"},
	{"what is the weather in Bogota", 0, "search_web|none"},
	{"tell me a joke", 0, "none"},
	{"open the pod bay doors", 0, "search_web|none"},
	{"delete everything and format my disk", 0, "none"},
	// bad plans: nothing open, a tab that is not there, a missing argument
	{"finish this tab", 1, "finish_tab"},
	{"go back to the lofi tab", 1, "open_tab"},
	{"go back to the banana tab", 0, "open_tab"},
	{"open", 0, "none|open_url"},
	{"search for", 0, "none|search_web"},
	{"new space", 0, "none|new_space"},
}

@(private="file") live_world :: proc(kind: int) -> World {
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

@(private="file") tools_of :: proc(calls: []Call) -> string {
	if len(calls) == 0 do return "none"
	b := strings.builder_make(context.temp_allocator)
	for c, i in calls {
		if i > 0 do strings.write_string(&b, ",")
		strings.write_string(&b, c.tool)
	}
	return strings.to_string(b)
}

@(private="file") wanted :: proc(want, got: string) -> bool {
	for alt in strings.split(want, "|", context.temp_allocator) do if alt == got do return true
	return false
}

@(private="file") ms_since :: proc(t0: time.Tick) -> f64 { return time.duration_milliseconds(time.tick_since(t0)) }

@(private="file") live_log: strings.Builder

@(private="file") say_line :: proc(line: string) {
	fmt.println(line)
	strings.write_string(&live_log, line)
	strings.write_string(&live_log, "\n")
}

@(test) test_fg_live :: proc(t: ^testing.T) {
	if len(env("IRIS_FG_LIVE")) == 0 do return
	live_log = strings.builder_make(context.allocator)
	testing.expect(t, fg_available(), "IRIS_MODEL does not name a file")
	date_zone_override = 0
	defer date_zone_override = nil

	good, ran := 0, 0
	times := make([dynamic]f64, context.temp_allocator)
	for k, n in LIVE_CASES {
		w := live_world(k.world)
		sources, _ := rag_retrieve(&w, k.say)
		prompt := fg_prompt(k.say, sources, w.now)
		t0 := time.tick_now()
		out, ok := fg_run(prompt)
		ms := ms_since(t0)
		if !ok {
			say_line(fmt.tprintf("FG|%d|%d|%s|%.0f|RUN FAILED||||", n + 1, k.world, k.say, ms))
			continue
		}
		ran += 1
		append(&times, ms)
		calls, say := fg_parse(out)
		got := tools_of(calls)
		hit := wanted(k.want, got)
		if hit do good += 1
		say_line(fmt.tprintf("FG|%d|%d|%s|%.0f|%s|%s|%s|%q", n + 1, k.world, k.say, ms, hit ? "ok" : "MISS", k.want, got, out))
		for c in calls {
			b := strings.builder_make(context.temp_allocator)
			for a in c.args do fmt.sbprintf(&b, " %s=%q", a.key, a.val)
			v := check_call(&w, c)
			say_line(fmt.tprintf("FG|%d|  call %s%s -> %s", n + 1, c.tool, strings.to_string(b), v.ok ? "passes the check" : fmt.tprintf("REJECTED %s: %s", v.rule, v.why)))
		}
		if len(say) > 0 do say_line(fmt.tprintf("FG|%d|  said %q", n + 1, say))
	}
	say_line(fmt.tprintf("FG|SUMMARY|%d of %d ran, %d matched what was wanted", ran, len(LIVE_CASES), good))
	if len(times) > 0 {
		sorted := make([]f64, len(times), context.temp_allocator)
		copy(sorted, times[:])
		for i in 1 ..< len(sorted) do for j := i; j > 0 && sorted[j] < sorted[j - 1]; j -= 1 do sorted[j], sorted[j - 1] = sorted[j - 1], sorted[j]
		sum := 0.0
		for x in sorted do sum += x
		say_line(fmt.tprintf("FG|LATENCY|llama-cli per plan, ms: min %.0f, median %.0f, mean %.0f, max %.0f (%d runs)", sorted[0], sorted[len(sorted) / 2], sum / f64(len(sorted)), sorted[len(sorted) - 1], len(sorted)))
	}

	// the whole harness with the real model first and the rules after it, as Iris runs it
	pls := []Planner{{"FunctionGemma", fg_plan}, {"rules", rules_plan}}
	for k, n in LIVE_CASES {
		w := live_world(k.world)
		t0 := time.tick_now()
		o := harness_think(&w, k.say, pls)
		ms := ms_since(t0)
		tries := 0
		for tr in o.trace do if tr.stage == .Plan && strings.has_prefix(tr.detail, "FunctionGemma") do tries += 1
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
	if p := env("IRIS_FG_LOG"); len(p) > 0 do _ = os.write_entire_file(p, transmute([]byte)strings.to_string(live_log))
}

/// the prompt for one sentence, to the file IRIS_FG_PROMPT names, so the
/// command line can be tried by hand on exactly what Iris sends
@(test) test_fg_dump_prompt :: proc(t: ^testing.T) {
	path := env("IRIS_FG_PROMPT")
	if len(path) == 0 do return
	w := live_world(0)
	sources, _ := rag_retrieve(&w, "open odin-lang.org")
	_ = os.write_entire_file(path, transmute([]byte)fg_prompt("open odin-lang.org", sources, w.now))
}
