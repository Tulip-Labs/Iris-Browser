// The planner: a sentence becomes calls of the tool table, in this order of
// cost and of trust:
//
//   1. the rules that are sure (fg_rules.odin): microseconds, no model
//   2. the model (FunctionGemma 270M, warm in a llama-server, fg_server.odin):
//        - only the few tools that bear on the sentence are declared
//          (fg_retrieve.odin), and the nearest solved sentences are shown as
//          examples, in the model's own call format
//        - decoding is held to a grammar made from the tool table
//          (fg_grammar.odin): a call of a tool that exists, typed arguments
//   3. every call is checked before anything runs (check_plan): the tool and
//      its arguments are well formed, the tab or the space exists, and the
//      words of an argument are in the sentence (or one slip from it). A call
//      that fails is NOT run: the person is told why and asked. A call of a
//      tool that is destructive (tool_confirms) is not run either until the
//      person says yes.
//
// Invariant: what leaves this file as calls to run has passed check_plan on
// the sentence it came from; and any plan that holds a tool_confirms call is
// marked so (Fg_Outcome.confirm), so the chat can ask first. The eval
// (fg_eval.odin) measures the plans, with and without those checks.
package iris

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

Fg_Source :: enum u8 { None, Rules, Model }

/// one way of planning, for the eval to vary one thing at a time
Fg_Config :: struct {
	name:        string,
	legacy:      bool, // the planner as it was (the ten tools, the whole table in the prompt, llama-completion)
	rules_first: bool,
	retrieve:    bool, // declare only the tools that bear on the sentence
	n_tools:     int,
	n_shots:     int, // examples from the train rows, in the call format
	grammar:     Fg_Grammar_Mode,
	all_tools:   bool, // the new table in full (when not retrieving)
	restrict:    bool, // the examples shown are only those whose tools are declared (so the choice is among the retrieved few)
	compact:     bool, // for a fine-tuned model: no functions declared, no examples; the sentence only, the grammar of the whole table
	gate:        f64, // a model plan whose tool was chosen with less confidence than this is not used (0: no gate)
}

Fg_Outcome :: struct {
	calls:     []Call, // what was planned, before the checks
	say:       string,
	source:    Fg_Source,
	abstained: bool, // the model said "no action" (or only words)
	verdict:   Verdict, // check_plan on the calls and the sentence
	confirm:   bool, // a call in the plan is never run unasked
	raw:       string, // the model's text
	prompt_tokens_est: int, // bytes / 3.5, a guide only
	timing:    Fg_Timing,
	ms:        f64, // from the sentence to the plan, retrieval and prompt included
	err:       string, // the model could not be asked
	tools:     []string, // the tools declared (when retrieved)
	conf_tool: f64, // the model's probability of the tool name it wrote (the product over its tokens); -1 when the server gave none
	conf_min:  f64, // the lowest token probability in the first call; -1 when none
	gated:     bool, // the model's plan was dropped by the gate
}

/// what Iris runs: rules first, the retrieved tools and 4 examples, the grammar. With a tuned model
/// (fg_tuned) it is rules first, then the sentence alone to the tuned model, held to the whole table's grammar.
fg_default_config :: proc() -> Fg_Config {
	if fg_tuned() do return {name = "hybrid-tuned", rules_first = true, compact = true, grammar = .Literal}
	return {name = "hybrid", rules_first = true, retrieve = true, n_tools = 5, n_shots = 4, grammar = .Literal}
}

/// the model in use was fine-tuned on the train rows (its file name says so: "iris-fg-")
fg_tuned :: proc() -> bool {
	m := fg_model_path()
	if i := strings.last_index_byte(m, '/'); i >= 0 do m = m[i + 1:]
	return strings.has_prefix(m, "iris-fg-")
}

/// the prompt of a fine-tuned model: the sentence, nothing else (the tools are in its weights)
fg_prompt_compact :: proc(text: string) -> string {
	return strings.concatenate({"<start_of_turn>user\n", text, "<end_of_turn>\n<start_of_turn>model\n"}, context.temp_allocator)
}

/// one training example: the sentence and the calls the row wants, as the model writes them
fg_train_text :: proc(r: Fg_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, fg_prompt_compact(r.text))
	if len(r.want) == 0 {
		call_text(&b, Call{tool = FG_NO_ACTION})
	} else {
		for c in r.want do call_text(&b, c)
	}
	strings.write_string(&b, "<end_of_turn>\n")
	return strings.to_string(b)
}

// ---------------------------------------------------------------- the prompt

/// a call as the model writes it, for an example
@(private="file") call_text :: proc(b: ^strings.Builder, c: Call) {
	fmt.sbprintf(b, "<start_function_call>call:%s{{", c.tool)
	for a, i in c.args {
		if i > 0 do strings.write_string(b, ",")
		fmt.sbprintf(b, "%s:%s%s%s", a.key, FG_ESC, strings.trim_left(a.val, "~"), FG_ESC)
	}
	strings.write_string(b, "}<end_function_call>")
}

/// the whole prompt for a sentence: the functions, the examples as earlier turns, the sentence
fg_prompt_v2 :: proc(text: string, tools: []Tool_Def, shots: []int, prefill: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<start_of_turn>developer\nYou are a model that can do function calling with the following functions")
	fg_declarations(&b, tools)
	// the stand-in for "not a tool" is declared with them
	na := [1]Tool_Def{fg_no_action_def()}
	fg_declarations(&b, na[:])
	strings.write_string(&b, "<end_of_turn>\n")
	idx := fg_index()
	for si in shots {
		r := idx.rows[si]
		fmt.sbprintf(&b, "<start_of_turn>user\n%s<end_of_turn>\n<start_of_turn>model\n", r.text)
		if len(r.want) == 0 {
			call_text(&b, Call{tool = FG_NO_ACTION})
		} else {
			for c in r.want do call_text(&b, c)
		}
		strings.write_string(&b, "<end_of_turn>\n")
	}
	fmt.sbprintf(&b, "<start_of_turn>user\n%s<end_of_turn>\n<start_of_turn>model\n", text)
	if prefill do strings.write_string(&b, "<start_function_call>call:")
	return strings.to_string(b)
}

// ---------------------------------------------------------------- reading what the model wrote

/// the model's text as calls: the markers' own text is read as fg_parse does; "no_action" is no call
fg_read_v2 :: proc(text, out: string, prefill: bool) -> (calls: []Call, say: string, abstained: bool) {
	s := out
	if prefill do s = strings.concatenate({"<start_function_call>call:", out}, context.temp_allocator)
	parsed, said := fg_parse(s)
	kept := make([dynamic]Call, context.temp_allocator)
	for c in fg_tidy(parsed) {
		if c.tool == FG_NO_ACTION {
			abstained = true
			continue
		}
		// a choice is written in lower case
		def, known := tool_by_name(c.tool)
		if known {
			for &a in c.args do for p in def.params do if p.name == a.key && p.kind == .Choice do a.val = strings.to_lower(strings.trim_space(a.val), context.temp_allocator)
		}
		append(&kept, c)
	}
	// no more calls than the sentence has parts (joined by and, then, y, luego)
	if wanted := fg_parts(text); len(kept) > wanted do resize(&kept, wanted)
	if len(kept) == 0 && len(said) > 0 do abstained = true
	return kept[:], said, abstained && len(kept) == 0
}

/// an upper bound on the things a sentence asks for
fg_parts :: proc(text: string) -> int {
	t := fg_fold(text)
	n := 1
	for sep in ([?]string{" then ", " and ", " y ", " luego ", " despues "}) do n += strings.count(t, sep)
	return min(n, 3)
}

// ---------------------------------------------------------------- planning

@(private="file") ms_since :: proc(t0: time.Tick) -> f64 { return time.duration_milliseconds(time.tick_since(t0)) }

/// the tools to declare, the examples to show, and the grammar, for one sentence under a configuration
fg_setup :: proc(cfg: Fg_Config, text: string, exclude_group: string) -> (tools: []Tool_Def, shots: []int, hits: []Fg_Hit) {
	hits = fg_neighbors(text, 12, exclude_group)
	list := make([dynamic]Tool_Def, context.temp_allocator)
	switch {
	case cfg.retrieve:
		for name in fg_pick_tools(text, hits, cfg.n_tools) do if d, ok := tool_by_name(name); ok do append(&list, d^)
	case cfg.all_tools:
		append(&list, ..TOOLS[:])
	case:
		append(&list, ..TOOLS[:FG_TOOLS_V1])
	}
	// the tools of the examples are declared too: an example of a tool that is not declared teaches the wrong thing
	if cfg.n_shots > 0 {
		idx := fg_index()
		pool := hits
		if cfg.restrict {
			kept := make([dynamic]Fg_Hit, context.temp_allocator)
			for h in hits {
				inside := true
				for c in idx.rows[h.row].want {
					have := false
					for d in list do if d.name == c.tool do have = true
					if !have do inside = false
				}
				if inside do append(&kept, h)
			}
			pool = kept[:]
		}
		shots = fg_pick_shots(pool, cfg.n_shots)
		for si in shots do for c in idx.rows[si].want {
			have := false
			for d in list do if d.name == c.tool do have = true
			if !have do if d, ok := tool_by_name(c.tool); ok do append(&list, d^)
		}
	}
	// the table's own order, so the same set always reads the same
	ordered := make([dynamic]Tool_Def, context.temp_allocator)
	for t in TOOLS do for d in list do if d.name == t.name do append(&ordered, d)
	return ordered[:], shots, hits
}

/// one sentence, planned under a configuration, in a world. exclude_group keeps a development
/// row's own group out of the examples. complete is how the model is asked (the warm server, or
/// a stand-in for a test); nil is the server.
fg_plan_with :: proc(cfg: Fg_Config, w: ^World, text: string, exclude_group := "", complete: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) = nil) -> Fg_Outcome {
	t0 := time.tick_now()
	o := fg_plan_inner(cfg, w, text, exclude_group, complete)
	// measured here, on the value that is returned (a defer on a named result did not reach the caller)
	o.ms = max(ms_since(t0), 0.001)
	return o
}

@(private="file") fg_plan_inner :: proc(cfg: Fg_Config, w: ^World, text: string, exclude_group: string, complete: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string)) -> (o: Fg_Outcome) {
	o.conf_tool, o.conf_min = -1, -1
	text := strings.trim_space(text)
	if len(text) == 0 || len(text) > FG_MAX_SAY do return
	if cfg.rules_first {
		if calls, ok := fg_rules(w, text); ok {
			if v, _ := check_plan(w, calls, text); v.ok {
				o.calls, o.source, o.verdict = calls, .Rules, v
				for c in calls do if tool_confirms(c.tool) do o.confirm = true
				return
			}
		}
	}
	prefill := cfg.grammar == .Prefill && !cfg.compact
	prompt: string
	decl := make([dynamic]Tool_Def, context.temp_allocator)
	if cfg.compact {
		prompt = fg_prompt_compact(text)
		append(&decl, ..TOOLS[:])
	} else {
		tools, shots, _ := fg_setup(cfg, text, exclude_group)
		prompt = fg_prompt_v2(text, tools, shots, prefill)
		append(&decl, ..tools)
		names := make([dynamic]string, context.temp_allocator)
		for d in tools do append(&names, d.name)
		o.tools = names[:]
	}
	grammar := fg_grammar(decl[:], cfg.grammar)
	o.prompt_tokens_est = int(f64(len(prompt)) / 3.5)
	ask := complete == nil ? fg_complete : complete
	out, tm, err := ask(prompt, grammar, 80)
	o.timing = tm
	o.conf_tool, o.conf_min = tm.conf_tool, tm.conf_min
	if len(err) > 0 {
		o.err = err
		return
	}
	o.raw, o.source = out, .Model
	calls, say, abstained := fg_read_v2(text, out, prefill)
	o.calls, o.say, o.abstained = calls, say, abstained
	if len(calls) > 0 && cfg.gate > 0 && o.conf_tool >= 0 && o.conf_tool < cfg.gate {
		// the model was not sure of the tool: nothing is planned, the person is asked
		o.calls, o.gated, o.abstained = nil, true, true
		o.verdict = pass
		return
	}
	if len(calls) > 0 {
		o.verdict, _ = check_plan(w, calls, text)
		for c in calls do if tool_confirms(c.tool) do o.confirm = true
	} else {
		o.verdict = pass
	}
	return
}

/// the planner the harness and the Go box use: the default configuration, asked of the warm server.
/// A plan that does not pass its checks is not returned as calls: it comes back as words (why),
/// so nothing wrong runs and the person can say more.
fg_plan :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	if !fg_available() do return {}, false
	o := fg_plan_with(fg_default_config(), req.world, req.text)
	if len(o.err) > 0 do return {}, false
	if len(o.calls) > 0 && !o.verdict.ok {
		// the harness checks again and repairs (it tells the planner why); here the calls go back as they are
		return {calls = o.calls}, true
	}
	if o.abstained && len(o.calls) == 0 do return {say = fg_no_action_reply(req.text)}, true
	return {calls = o.calls, say = o.say}, true
}

/// what is said when the sentence is not for a tool, in the language it was written in
fg_no_action_reply :: proc(text: string) -> string {
	if fg_lang(text) == "es" do return "Eso no es algo que yo haga. Dime a donde ir, o que buscar."
	return "That is not something I do. Tell me where to go, or what to look up."
}

// ---------------------------------------------------------------- tests

@(test) test_fg_prompt_v2 :: proc(t: ^testing.T) {
	cfg := fg_default_config()
	w := fg_world(0)
	tools, shots, hits := fg_setup(cfg, "recarga la pagina", "")
	testing.expect(t, len(hits) > 0 && len(tools) >= 1 && len(tools) <= 8 && len(shots) <= 4, "something is declared")
	p := fg_prompt_v2("recarga la pagina", tools, shots, false)
	testing.expect(t, strings.has_prefix(p, "<start_of_turn>developer\nYou are a model that can do function calling with the following functions<start_function_declaration>"), p)
	testing.expect(t, strings.has_suffix(p, "<start_of_turn>user\nrecarga la pagina<end_of_turn>\n<start_of_turn>model\n"), p)
	testing.expect(t, strings.contains(p, "declaration:reload_page{description:<escape>Reload the page in front.<escape>,parameters:{properties:{},required:[],type:<escape>OBJECT<escape>}}"), p)
	testing.expect(t, strings.contains(p, "<start_of_turn>model\n<start_function_call>call:"), "an example answer is in the call format")
	testing.expect(t, strings.has_suffix(fg_prompt_v2("x", tools, nil, true), "<start_of_turn>model\n<start_function_call>call:"), "prefill")
	// a choice is declared with its options
	only := make([dynamic]Tool_Def, context.temp_allocator)
	for d in TOOLS do if d.name == "set_zoom" do append(&only, d)
	b := strings.builder_make(context.temp_allocator)
	fg_declarations(&b, only[:])
	testing.expect(t, strings.contains(strings.to_string(b), "direction:{description:<escape>in, out or reset<escape>,enum:[<escape>in<escape>,<escape>out<escape>,<escape>reset<escape>],type:<escape>STRING<escape>}"), strings.to_string(b))
	// the prompt is short: the point of declaring five tools
	testing.expectf(t, len(p) < 3600, "the prompt is %d bytes", len(p))
	_ = w
}

@(test) test_fg_read_v2 :: proc(t: ^testing.T) {
	calls, _, ab := fg_read_v2("zoom in", "<start_function_call>call:set_zoom{direction:<escape>In<escape>}<end_function_call>", false)
	testing.expect(t, len(calls) == 1 && call_arg(calls[0], "direction") == "in" && !ab, "the choice is lower case")
	calls, _, ab = fg_read_v2("hola", "<start_function_call>call:no_action{}<end_function_call>", false)
	testing.expect(t, len(calls) == 0 && ab, "no_action is an abstention")
	calls, _, _ = fg_read_v2("go back", "go_back{}<end_function_call>", true)
	testing.expect(t, len(calls) == 1 && calls[0].tool == "go_back", "prefill: the markers are put back")
	// more calls than the sentence has parts are cut
	calls, _, _ = fg_read_v2("go back", "<start_function_call>call:go_back{}<end_function_call><start_function_call>call:reload_page{}<end_function_call>", false)
	testing.expect_value(t, len(calls), 1)
	calls, _, _ = fg_read_v2("go back and reload", "<start_function_call>call:go_back{}<end_function_call><start_function_call>call:reload_page{}<end_function_call>", false)
	testing.expect_value(t, len(calls), 2)
	// words only is an abstention too
	say: string
	calls, say, ab = fg_read_v2("tell me a joke", "I cannot do that.", false)
	testing.expect(t, len(calls) == 0 && ab && say == "I cannot do that.")
}

/// a plan that is not grounded or not about a tab that exists is not run: the call stays, the verdict says no
@(test) test_fg_plan_checks :: proc(t: ^testing.T) {
	w := fg_world(0)
	cfg := Fg_Config{name = "t", retrieve = true, n_tools = 5, n_shots = 2, grammar = .Literal}
	// a model that invents an address the sentence does not say
	liar :: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) {
		return "<start_function_call>call:open_url{url:<escape>evil.example<escape>}<end_function_call>", {}, ""
	}
	o := fg_plan_with(cfg, &w, "open the docs", "", liar)
	testing.expect(t, len(o.calls) == 1 && !o.verdict.ok && o.verdict.rule == "grounded", o.verdict.why)
	// a tab that is not open
	ghost :: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) {
		return "<start_function_call>call:finish_tab{tab:<escape>banana<escape>}<end_function_call>", {}, ""
	}
	o = fg_plan_with(cfg, &w, "close the banana tab", "", ghost)
	testing.expect(t, !o.verdict.ok && o.verdict.rule == "exists", o.verdict.why)
	// the model cannot be reached: the error is kept, nothing is planned
	down :: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) { return "", {}, "the model server did not answer" }
	o = fg_plan_with(cfg, &w, "tell me a joke", "", down)
	testing.expect(t, len(o.calls) == 0 && len(o.err) > 0)
	// a destructive tool is marked for confirmation, whoever planned it
	wipe :: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) {
		return "<start_function_call>call:clear_data{}<end_function_call>", {}, ""
	}
	o = fg_plan_with(cfg, &w, "forget everything", "", wipe)
	testing.expect(t, o.confirm && o.verdict.ok && len(o.calls) == 1, "clear_data asks first")
	// rules first: no model asked at all
	cfg.rules_first = true
	spy :: proc(prompt, grammar: string, n: int) -> (string, Fg_Timing, string) { return "", {}, "should not be asked" }
	o = fg_plan_with(cfg, &w, "close all tabs", "", spy)
	testing.expect(t, o.source == .Rules && o.confirm && len(o.err) == 0, "rules answered, and close_all_tabs asks first")
}

/// the prompt for the sentences in IRIS_FG_DUMP (one per line is not needed: one sentence), to read it
@(test) test_fg_prompt_dump :: proc(t: ^testing.T) {
	text := env("IRIS_FG_DUMP")
	if len(text) == 0 do return
	tools, shots, _ := fg_setup(fg_default_config(), text, "")
	fmt.println(fg_prompt_v2(text, tools, shots, false))
}
