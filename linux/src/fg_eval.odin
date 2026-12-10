// The planner measured on sentences it has not been tuned on.
//
// The cases are linux/testdata/fg_eval.jsonl (fg_data.odin): TRAIN rows (the
// examples the model is shown; a quarter of them, "dev", are the ones that
// choices are made on, each kept out of its own examples), and TEST rows,
// written apart and never shown to the model, a rule or a prompt. This file
// scores a plan against a case and runs the planner configurations over a
// split; the numbers it prints are the ones the CI summary shows.
//
// Scoring (a plan is the calls the planner made, in order):
//   exact          the same calls as wanted, each with the same arguments, compared as
//                  normalised text (lower case, accents folded, a web address without its
//                  scheme, "www." and trailing slash, small words dropped, order of words
//                  ignored for free text; a wanted "~a b" means "has a and b")
//   tool           the same tools in the same order (arguments not looked at)
//   wrong action   a plan that has a call and is not exact: it would do something other than asked,
//                  or something when nothing was asked. The worst failure.
//   abstain        no call where one was wanted: it does nothing, or asks
//   parse valid    what the model wrote is a call of a tool of the table with its parameters
//                  (or plain words); the grammar's whole point
// each reported for the plan as the model made it ("raw") and for the plan as it would run
// ("checked": a plan the checks refuse is no plan: it asks instead; a plan with a call that is
// never run unasked is held for the person's yes).
package iris

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "core:testing"

// ---------------------------------------------------------------- matching

@(private="file") SMALL := [?]string{"the", "a", "an", "la", "el", "los", "las", "un", "una", "de", "del", "of", "tab", "page", "pestana", "pagina", "my", "mi", "this", "esta", "este", "to", "for", "in", "on", "en", "para", "por", "sobre", "about"}

@(private="file") is_small :: proc(w: string) -> bool {
	for s in SMALL do if s == w do return true
	return false
}

/// the words of free text that count
@(private="file") key_words :: proc(s: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for w in fg_words(fg_fold(s)) do if !is_small(w) do append(&out, w)
	slice.sort(out[:])
	return out[:]
}

@(private="file") norm_url :: proc(s: string) -> string {
	u := strings.to_lower(strings.trim_space(s), context.temp_allocator)
	u = strings.trim_prefix(strings.trim_prefix(u, "https://"), "http://")
	u = strings.trim_prefix(u, "www.")
	return strings.trim_right(u, "/")
}

/// the argument a call has is the one wanted
fg_arg_match :: proc(tool, key, want, got: string) -> bool {
	kind := Param_Kind.Text
	if def, ok := tool_by_name(tool); ok do for p in def.params do if p.name == key do kind = p.kind
	switch kind {
	case .Url: return norm_url(want) == norm_url(got)
	case .Choice: return strings.equal_fold(strings.trim_space(want), strings.trim_space(got))
	case .Text, .Tab, .Space, .Name:
		wk := key_words(strings.trim_left(want, "~"))
		gk := key_words(got)
		if strings.has_prefix(want, "~") {
			// all of the wanted words are in what was written
			for w in wk {
				found := false
				for g in gk do if g == w do found = true
				if !found do return false
			}
			return true
		}
		if len(wk) != len(gk) do return false
		for w, i in wk do if w != gk[i] do return false
		return true
	}
	return false
}

fg_call_match :: proc(want, got: Call) -> bool {
	if want.tool != got.tool do return false
	if len(want.args) != len(got.args) do return false
	for a in want.args {
		found := false
		for g in got.args do if g.key == a.key && fg_arg_match(want.tool, a.key, a.val, g.val) do found = true
		if !found do return false
	}
	return true
}

fg_plan_exact :: proc(want, got: []Call) -> bool {
	if len(want) != len(got) do return false
	for w, i in want do if !fg_call_match(w, got[i]) do return false
	return true
}

fg_plan_tools :: proc(want, got: []Call) -> bool {
	if len(want) != len(got) do return false
	for w, i in want do if w.tool != got[i].tool do return false
	return true
}

/// every call is of a tool of the table with its parameters and nothing else (what the grammar guarantees)
fg_schema_valid :: proc(calls: []Call) -> bool {
	w := World{}
	for c in calls {
		def, ok := tool_by_name(c.tool)
		if !ok do return false
		for a in c.args {
			known := false
			for p in def.params do if p.name == a.key do known = true
			if !known do return false
		}
		for p in def.params {
			v := strings.trim_space(call_arg(c, p.name))
			if p.required && len(v) == 0 do return false
			if p.kind == .Choice && len(v) > 0 {
				found := false
				for o in param_options(c.tool, p.name) do if o == v do found = true
				if !found do return false
			}
		}
	}
	_ = w
	return true
}

// ---------------------------------------------------------------- one case, scored

Fg_Score :: struct {
	exact_raw, exact_checked:     bool,
	tool_raw:                     bool,
	wrong_raw, wrong_checked:     bool, // a plan that is not the one wanted
	abstain_raw, abstain_checked: bool, // no plan where one was wanted
	held:                         bool, // the plan has a call that is never run unasked
	valid:                        bool,
}

fg_score :: proc(want: []Call, o: Fg_Outcome) -> (s: Fg_Score) {
	plan := o.calls
	s.exact_raw = fg_plan_exact(want, plan)
	s.tool_raw = fg_plan_tools(want, plan)
	s.wrong_raw = len(plan) > 0 && !s.exact_raw
	s.abstain_raw = len(plan) == 0 && len(want) > 0
	// what would run: a plan the checks refuse asks instead
	checked := plan
	if len(plan) > 0 && !o.verdict.ok do checked = nil
	s.held = o.confirm
	s.exact_checked = fg_plan_exact(want, checked)
	// a plan held for a yes is not an action done: a wrong one is asked about, not run
	s.wrong_checked = len(checked) > 0 && !s.exact_checked && !s.held
	s.abstain_checked = len(checked) == 0 && len(want) > 0
	s.valid = o.source == .Rules || len(o.err) > 0 || fg_schema_valid(plan) && !(len(plan) == 0 && strings.contains(o.raw, "call:") && !o.abstained)
	return
}

// ---------------------------------------------------------------- a table of results

Fg_Tally :: struct {
	n:                                     int,
	exact_raw, exact_checked, tool_raw:    int,
	wrong_raw, wrong_checked:              int,
	abstain_raw, abstain_checked:          int,
	held, valid:                           int,
	direct, held_right, held_wrong:        int, // right and run without a question; asked about and right; asked about and wrong
	rules, asked:                          int, // answered by the rules; the model was asked
	errs:                                  int,
	es_n, es_ok, en_n, en_ok:              int, // exact (checked) by language
	times:                                 [dynamic]f64, // ms of the plans that asked the model
}

fg_tally_add :: proc(t: ^Fg_Tally, r: Fg_Row, o: Fg_Outcome, s: Fg_Score) {
	t.n += 1
	if s.exact_raw do t.exact_raw += 1
	if s.exact_checked do t.exact_checked += 1
	if s.tool_raw do t.tool_raw += 1
	if s.wrong_raw do t.wrong_raw += 1
	if s.wrong_checked do t.wrong_checked += 1
	if s.abstain_raw do t.abstain_raw += 1
	if s.abstain_checked do t.abstain_checked += 1
	if s.held do t.held += 1
	if s.exact_checked && !s.held do t.direct += 1
	if s.held && s.exact_checked do t.held_right += 1
	if s.held && !s.exact_checked && len(o.calls) > 0 do t.held_wrong += 1
	if s.valid do t.valid += 1
	if o.source == .Rules do t.rules += 1
	if len(o.err) > 0 do t.errs += 1
	if o.source == .Model {
		t.asked += 1
		append(&t.times, o.ms)
	}
	if r.lang == "es" || r.lang == "mix" {
		t.es_n += 1
		if s.exact_checked do t.es_ok += 1
	} else {
		t.en_n += 1
		if s.exact_checked do t.en_ok += 1
	}
}

/// the Wilson 95% interval of k of n, in percent
fg_wilson :: proc(k, n: int) -> (lo, hi: f64) {
	if n == 0 do return 0, 0
	z := 1.96
	p := f64(k) / f64(n)
	d := 1 + z * z / f64(n)
	c := p + z * z / (2 * f64(n))
	m := z * math.sqrt(p * (1 - p) / f64(n) + z * z / (4 * f64(n) * f64(n)))
	return 100 * (c - m) / d, 100 * (c + m) / d
}

fg_percentile :: proc(xs: []f64, p: f64) -> f64 {
	if len(xs) == 0 do return 0
	s := slice.clone(xs, context.temp_allocator)
	slice.sort(s)
	return s[min(len(s) - 1, int(p * f64(len(s))))]
}

@(private="file") pct :: proc(k, n: int) -> string {
	if n == 0 do return "-"
	return fmt.tprintf("%.1f%%", 100 * f64(k) / f64(n))
}

fg_table_header :: proc() -> string {
	return "| step | split | n | exact (raw) | exact (checked) [95% CI] | exact without a question | tool | wrong action raw | wrong action checked | abstain | asked first (right / wrong) | parse valid | by rules | model p50 / p95 ms | es exact | en exact |\n|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"
}

fg_table_row :: proc(step, split: string, t: Fg_Tally) -> string {
	lo, hi := fg_wilson(t.exact_checked, t.n)
	return fmt.tprintf("| %s | %s | %d | %s | %s [%.0f-%.0f] | %s | %s | %s | %s | %s | %d / %d | %s | %d | %.0f / %.0f | %s | %s |",
		step, split, t.n, pct(t.exact_raw, t.n), pct(t.exact_checked, t.n), lo, hi, pct(t.direct, t.n), pct(t.tool_raw, t.n), pct(t.wrong_raw, t.n), pct(t.wrong_checked, t.n),
		pct(t.abstain_checked, t.n), t.held_right, t.held_wrong, pct(t.valid, t.n), t.rules, fg_percentile(t.times[:], 0.5), fg_percentile(t.times[:], 0.95), pct(t.es_ok, t.es_n), pct(t.en_ok, t.en_n))
}

// ---------------------------------------------------------------- the configurations

@(private="file") STEP_NAMES := [?]string{"rules-legacy", "rules-sure", "base", "base+harness", "m-all", "m-all+g", "m-ret+g", "m-ret+g+s", "m-ret+s", "m-ret+g+s+prefill", "hybrid", "h-t5r", "h-t3r", "h-t2r", "h-t1r", "default", "h-s8", "h-s8t3r", "ft", "ft+hybrid"}

@(private="file") config_of :: proc(name: string) -> (Fg_Config, bool) {
	switch name {
	case "m-all": return {name = name, all_tools = true}, true
	case "m-all+g": return {name = name, all_tools = true, grammar = .Literal}, true
	case "m-ret+g": return {name = name, retrieve = true, n_tools = 5, grammar = .Literal}, true
	case "m-ret+g+s": return {name = name, retrieve = true, n_tools = 5, n_shots = 4, grammar = .Literal}, true
	case "m-ret+s": return {name = name, retrieve = true, n_tools = 5, n_shots = 4}, true
	case "m-ret+g+s+prefill": return {name = name, retrieve = true, n_tools = 5, n_shots = 4, grammar = .Prefill}, true
	case "hybrid": return {name = name, rules_first = true, retrieve = true, n_tools = 5, n_shots = 4, grammar = .Literal}, true
	// one variable: how many tools are declared (and only their examples shown)
	case "default": return fg_default_config(), true
	case "h-t5r": return {name = name, rules_first = true, retrieve = true, n_tools = 5, n_shots = 4, grammar = .Literal, restrict = true}, true
	case "h-t3r": return {name = name, rules_first = true, retrieve = true, n_tools = 3, n_shots = 4, grammar = .Literal, restrict = true}, true
	case "h-t2r": return {name = name, rules_first = true, retrieve = true, n_tools = 2, n_shots = 4, grammar = .Literal, restrict = true}, true
	case "h-t1r": return {name = name, rules_first = true, retrieve = true, n_tools = 1, n_shots = 4, grammar = .Literal, restrict = true}, true
	// one variable: how many examples are shown
	case "h-s8": return {name = name, rules_first = true, retrieve = true, n_tools = 5, n_shots = 8, grammar = .Literal}, true
	case "h-s8t3r": return {name = name, rules_first = true, retrieve = true, n_tools = 3, n_shots = 8, grammar = .Literal, restrict = true}, true
	// for a fine-tuned model: the sentence alone, the grammar of the whole table; with the rules first
	case "ft": return {name = name, compact = true, grammar = .Literal}, true
	case "ft+hybrid": return {name = name, rules_first = true, compact = true, grammar = .Literal}, true
	}
	return {}, false
}

/// a plan from the rules that guess (harness.odin), the control that needs no model
@(private="file") legacy_rules :: proc(w: ^World, text: string) -> Fg_Outcome {
	o := harness_think(w, text, []Planner{{"rules", rules_plan}})
	return Fg_Outcome{calls = o.calls, say = o.say, source = .Rules, verdict = pass}
}

@(private="file") run_step :: proc(name: string, r: Fg_Row, w: ^World, exclude_group: string) -> Fg_Outcome {
	switch name {
	case "rules-legacy":
		o := legacy_rules(w, r.text)
		if len(o.calls) > 0 do o.verdict, _ = check_plan(w, o.calls, r.text)
		return o
	case "rules-sure":
		o := Fg_Outcome{}
		if calls, ok := fg_rules_ready(w, r.text); ok {
			o.calls, o.source = calls, .Rules
			o.verdict, _ = check_plan(w, calls, r.text)
			for c in calls do if tool_confirms(c.tool) do o.confirm = true
		}
		return o
	case "base":
		req := Plan_Request{text = r.text, world = w}
		reply, raw, ok := fg_plan_raw(&req)
		o := Fg_Outcome{calls = reply.calls, say = reply.say, raw = raw, source = .Model}
		if !ok do o.err = "no answer"
		if len(o.calls) > 0 do o.verdict, _ = check_plan(w, o.calls, r.text)
		else do o.verdict = pass
		for c in o.calls do if tool_confirms(c.tool) do o.confirm = true
		return o
	case "base+harness":
		// as Iris 4.0.5 runs it: the model, told why it was refused, then the rules
		out := harness_think(w, r.text, []Planner{{"FunctionGemma", fg_plan_legacy}, {"rules", rules_plan}})
		o := Fg_Outcome{calls = out.calls, say = out.say, source = out.planner == "rules" ? .Rules : .Model, verdict = pass}
		for c in o.calls do if tool_confirms(c.tool) do o.confirm = true
		return o
	}
	cfg, _ := config_of(name)
	return fg_plan_with(cfg, w, r.text, exclude_group)
}

@(private="file") show :: proc(calls: []Call) -> string {
	if len(calls) == 0 do return "(none)"
	b := strings.builder_make(context.temp_allocator)
	for c, i in calls {
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, c.tool)
		for a in c.args do fmt.sbprintf(&b, " %s=%s", a.key, a.val)
	}
	return strings.to_string(b)
}

/// IRIS_FG_EVAL=1 runs it; IRIS_FG_STEPS names the steps (default: all); IRIS_FG_SPLITS "dev,test" (default both);
/// IRIS_FG_OUT is the folder for the raw outputs and the summary
@(test) test_fg_eval :: proc(t: ^testing.T) {
	if len(env("IRIS_FG_EVAL")) == 0 do return
	date_zone_override = 0
	defer date_zone_override = nil
	steps := make([dynamic]string, context.temp_allocator)
	if v := env("IRIS_FG_STEPS"); len(v) > 0 {
		for s in strings.split(v, ",", context.temp_allocator) do append(&steps, strings.trim_space(s))
	} else {
		for s in STEP_NAMES do append(&steps, s)
	}
	splits := make([dynamic]string, context.temp_allocator)
	for s in strings.split(len(env("IRIS_FG_SPLITS")) > 0 ? env("IRIS_FG_SPLITS") : "dev,test", ",", context.temp_allocator) do append(&splits, s)
	out_dir := env("IRIS_FG_OUT")
	if len(out_dir) > 0 do _ = os.make_directory_all(out_dir)
	train := fg_rows("train")
	summary := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&summary)
	strings.write_string(&summary, fg_table_header())
	strings.write_string(&summary, "\n")
	for step in steps {
		entries: [2][dynamic]Fg_Entry // dev, test
		entries[0] = make([dynamic]Fg_Entry, context.temp_allocator)
		entries[1] = make([dynamic]Fg_Entry, context.temp_allocator)
		defer fg_gate_report(step, entries[:], &summary)
		for split in splits {
			rows := make([dynamic]Fg_Row, context.temp_allocator)
			if split == "test" {
				append(&rows, ..fg_rows("test"))
			} else {
				for r, i in train do if fg_is_dev(i) do append(&rows, r)
			}
			tally := Fg_Tally{}
			tally.times = make([dynamic]f64, context.temp_allocator)
			kept := &entries[split == "test" ? 1 : 0]
			lines := strings.builder_make(context.allocator)
			defer strings.builder_destroy(&lines)
			for r in rows {
				w := fg_world(r.world)
				o := run_step(step, r, &w, split == "dev" ? r.group : "")
				s := fg_score(r.want, o)
				fg_tally_add(&tally, r, o, s)
				append(kept, Fg_Entry{r, o})
				fmt.sbprintf(&lines, "%q\n", fmt.tprintf("FGROW|%s|%s|%s|%s|%s|want %s|got %s|%s%s%s%s|%.1f ms|conf %.3f %.3f|raw %s", step, split, r.id, r.lang, r.text, show(r.want), show(o.calls), s.exact_raw ? "EXACT " : "", s.wrong_raw ? "WRONG " : "", s.abstain_raw ? "ABSTAIN " : "", len(o.err) > 0 ? fmt.tprintf("ERR(%s)", o.err) : "", o.ms, o.conf_tool, o.conf_min, o.raw))
				// the failures, as they happen, for the log
				if !s.exact_raw || !s.exact_checked || len(o.err) > 0 do fmt.printfln("FGFAIL|%s|%s|%s|%q|want %s|got %s|raw %q|%s", step, split, r.id, r.text, show(r.want), show(o.calls), o.raw, len(o.err) > 0 ? o.err : o.verdict.why)
			}
			row := fg_table_row(step, split, tally)
			fmt.println(row)
			strings.write_string(&summary, row)
			strings.write_string(&summary, "\n")
			if len(out_dir) > 0 do _ = os.write_entire_file(fmt.tprintf("%s/%s_%s.txt", out_dir, step, split), transmute([]byte)strings.to_string(lines))
		}
	}
	if len(out_dir) > 0 do _ = os.write_entire_file(fmt.tprintf("%s/summary.md", out_dir), transmute([]byte)strings.to_string(summary))
}

// ---------------------------------------------------------------- the confidence gate

Fg_Entry :: struct {
	r: Fg_Row,
	o: Fg_Outcome,
}

/// the tally of a step as if its model plans were dropped where the model's confidence in the tool
/// was below tau (the person would be asked instead)
fg_gated_tally :: proc(es: []Fg_Entry, tau: f64) -> Fg_Tally {
	t := Fg_Tally{}
	t.times = make([dynamic]f64, context.temp_allocator)
	for e in es {
		o := e.o
		if o.source == .Model && len(o.calls) > 0 && o.conf_tool >= 0 && o.conf_tool < tau {
			// not sure of the tool: the plan is kept, and asked about before it runs
			o.confirm, o.gated = true, true
		}
		fg_tally_add(&t, e.r, o, fg_score(e.r.want, o))
	}
	return t
}

/// the sweep of the gate: tau is chosen on the development rows alone (the largest exact-checked minus
/// wrong-checked), and then applied to the test rows; the whole sweep is printed so the cost is seen
fg_gate_report :: proc(step: string, entries: [][dynamic]Fg_Entry, summary: ^strings.Builder) {
	dev, test := entries[0][:], entries[1][:]
	if len(dev) == 0 do return
	asked := 0
	conf_known := 0
	for e in dev do if e.o.source == .Model && len(e.o.calls) > 0 {
		asked += 1
		if e.o.conf_tool >= 0 do conf_known += 1
	}
	if asked == 0 do return
	if conf_known == 0 {
		fmt.printfln("FGGATE|%s|the server gave no token probabilities: no gate", step)
		return
	}
	grid := [?]f64{0, 0.2, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.98, 0.99, 0.995, 0.999, 0.9995, 0.9999, 0.99995}
	// the rule, fixed before the numbers: of the taus whose wrong-action rate on the development rows is at most
	// 3%, the one with the most plans right and run without a question; when none is, the strictest tau
	best, best_tau := -1000.0, grid[len(grid) - 1]
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "\n#### gate sweep, %s (tau from the development rows only: most right-without-a-question with wrong action at most 3%%)\n\n| tau | dev: right without a question | dev: asked first, right / wrong | dev: wrong action | test: right without a question | test: asked first, right / wrong | test: wrong action |\n|---|---|---|---|---|---|---|\n", step)
	for tau in grid {
		d := fg_gated_tally(dev, tau)
		if 100 * f64(d.wrong_checked) / f64(max(d.n, 1)) <= 3.0 {
			u := 100 * f64(d.direct) / f64(max(d.n, 1)) - tau * 0.001 // ties go to the lower tau
			if u > best {
				best, best_tau = u, tau
			}
		}
		if len(test) > 0 {
			x := fg_gated_tally(test, tau)
			fmt.sbprintf(&b, "| %.5f | %s | %d / %d | %s | %s | %d / %d | %s |\n", tau, pct(d.direct, d.n), d.held_right, d.held_wrong, pct(d.wrong_checked, d.n), pct(x.direct, x.n), x.held_right, x.held_wrong, pct(x.wrong_checked, x.n))
		} else {
			fmt.sbprintf(&b, "| %.5f | %s | %d / %d | %s | - | - | - |\n", tau, pct(d.direct, d.n), d.held_right, d.held_wrong, pct(d.wrong_checked, d.n))
		}
	}
	fmt.sbprintf(&b, "\nchosen tau = %.5f\n", best_tau)
	fmt.println(strings.to_string(b))
	strings.write_string(summary, strings.to_string(b))
	name := fmt.tprintf("%s+gate%.5f", step, best_tau)
	strings.write_string(summary, "\n")
	strings.write_string(summary, fg_table_row(name, "dev", fg_gated_tally(dev, best_tau)))
	strings.write_string(summary, "\n")
	if len(test) > 0 {
		strings.write_string(summary, fg_table_row(name, "test", fg_gated_tally(test, best_tau)))
		strings.write_string(summary, "\n")
	}
}

// ---------------------------------------------------------------- the training text

/// IRIS_FG_TRAIN_OUT=<folder> writes train.txt: the examples a tuned model learns from, which are the
/// train rows that are not development rows (the test rows are not here, nor the development rows), in
/// an order shuffled by a fixed seed, in the prompt and call format the tuned planner uses.
@(test) test_fg_dump_train :: proc(t: ^testing.T) {
	dir := env("IRIS_FG_TRAIN_OUT")
	if len(dir) == 0 do return
	_ = os.make_directory_all(dir)
	rows := make([dynamic]Fg_Row, context.temp_allocator)
	for r, i in fg_rows("train") do if !fg_is_dev(i) do append(&rows, r)
	// a fixed shuffle (a small linear congruential generator, so the same file comes out each time)
	seed := u64(20261210)
	for i := len(rows) - 1; i > 0; i -= 1 {
		seed = seed * 6364136223846793005 + 1442695040888963407
		j := int((seed >> 33) % u64(i + 1))
		rows[i], rows[j] = rows[j], rows[i]
	}
	b := strings.builder_make(context.temp_allocator)
	for r in rows do strings.write_string(&b, fg_train_text(r))
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/train.txt", dir), transmute([]byte)strings.to_string(b)) == nil)
	fmt.printfln("FGTRAIN|%d examples, %d bytes", len(rows), len(strings.to_string(b)))
}

// ---------------------------------------------------------------- tests of the scorer (always on)

@(test) test_fg_score_match :: proc(t: ^testing.T) {
	m :: proc(tool, key, want, got: string) -> bool { return fg_arg_match(tool, key, want, got) }
	testing.expect(t, m("open_url", "url", "github.com", "https://github.com/"))
	testing.expect(t, m("open_url", "url", "https://www.Github.com", "github.com"))
	testing.expect(t, !m("open_url", "url", "github.com", "gitlab.com"))
	testing.expect(t, m("search_web", "query", "recetas de ajiaco", "Ajiaco recetas"), "word order and small words do not matter")
	testing.expect(t, !m("search_web", "query", "recetas de ajiaco", "recetas de arepas"))
	testing.expect(t, m("search_web", "query", "~weather bogota", "what is the weather in Bogota today"), "a ~ wanted means has these words")
	testing.expect(t, !m("search_web", "query", "~weather bogota", "weather in Cali"))
	testing.expect(t, m("open_tab", "tab", "gmail", "la pestaña de Gmail"))
	testing.expect(t, m("set_zoom", "direction", "in", "IN"))
	testing.expect(t, m("search_web", "query", "cómo renovar el pasaporte", "como renovar pasaporte"), "accents fold")
	// a plan
	want := []Call{{"open_url", {{"url", "github.com"}}}, {"finish_tab", {{"tab", "lofi"}}}}
	testing.expect(t, fg_plan_exact(want, []Call{{"open_url", {{"url", "https://github.com"}}}, {"finish_tab", {{"tab", "the lofi tab"}}}}))
	testing.expect(t, !fg_plan_exact(want, []Call{want[0]}))
	testing.expect(t, !fg_plan_exact(want, []Call{want[1], want[0]}))
	testing.expect(t, fg_plan_exact(nil, nil))
	testing.expect(t, !fg_plan_exact(nil, []Call{{"go_back", nil}}))
}

@(test) test_fg_score_classes :: proc(t: ^testing.T) {
	want := []Call{{"go_back", nil}}
	right := Fg_Outcome{calls = want, source = .Model, verdict = pass}
	s := fg_score(want, right)
	testing.expect(t, s.exact_raw && s.exact_checked && !s.wrong_raw && !s.abstain_raw)
	// the wrong tool: a wrong action as made; the checks may or may not catch it
	wrong := Fg_Outcome{calls = []Call{{"reload_page", nil}}, source = .Model, verdict = pass}
	s = fg_score(want, wrong)
	testing.expect(t, !s.exact_raw && s.wrong_raw && s.wrong_checked)
	// a plan the checks refuse is not run: no wrong action, an abstention
	refused := Fg_Outcome{calls = []Call{{"open_url", {{"url", "x.y"}}}}, source = .Model, verdict = Verdict{ok = false, rule = "grounded"}}
	s = fg_score(want, refused)
	testing.expect(t, s.wrong_raw && !s.wrong_checked && s.abstain_checked)
	// nothing planned where nothing was wanted is right; something planned there is a wrong action
	s = fg_score(nil, Fg_Outcome{source = .Model, abstained = true, verdict = pass})
	testing.expect(t, s.exact_raw && s.exact_checked && !s.wrong_raw)
	s = fg_score(nil, Fg_Outcome{calls = want, source = .Model, verdict = pass})
	testing.expect(t, s.wrong_raw && s.wrong_checked)
	// a wrong plan held for a yes is asked about, never run
	held := Fg_Outcome{calls = []Call{{"clear_data", nil}}, source = .Model, verdict = pass, confirm = true}
	s = fg_score(want, held)
	testing.expect(t, s.wrong_raw && !s.wrong_checked && s.held)
	// validity
	testing.expect(t, !fg_schema_valid([]Call{{"no_such_tool", nil}}))
	testing.expect(t, !fg_schema_valid([]Call{{"set_zoom", {{"direction", "sideways"}}}}))
	testing.expect(t, fg_schema_valid([]Call{{"set_zoom", {{"direction", "in"}}}}))
	testing.expect(t, !fg_schema_valid([]Call{{"open_url", nil}}))
	lo, hi := fg_wilson(50, 100)
	testing.expect(t, lo > 39 && lo < 41 && hi > 59 && hi < 61)
}

/// the rules that go first are right when they answer: measured on the development rows (never the test rows)
@(test) test_fg_rules_precision_on_dev :: proc(t: ^testing.T) {
	train := fg_rows("train")
	answered, right := 0, 0
	for r, i in train {
		if !fg_is_dev(i) do continue
		w := fg_world(r.world)
		calls, ok := fg_rules_ready(&w, r.text)
		if !ok do continue
		v, _ := check_plan(&w, calls, r.text)
		if !v.ok do continue
		answered += 1
		if fg_plan_exact(r.want, calls) do right += 1
		else do fmt.printfln("FG|RULES-WRONG|%s|%q|want %s|got %s", r.id, r.text, show(r.want), show(calls))
	}
	n_dev := 0
	for _, i in train do if fg_is_dev(i) do n_dev += 1
	fmt.printfln("FG|RULES|dev rows %d: the rules answered %d, right %d (%.1f%% of the answered)", n_dev, answered, right, 100 * f64(right) / f64(max(answered, 1)))
	testing.expectf(t, f64(right) / f64(max(answered, 1)) >= 0.97, "rules precision on dev fell to %d of %d", right, answered)
}

// ---------------------------------------------------------------- speed

@(private="file") median_of :: proc(xs: []f64) -> f64 { return fg_percentile(xs, 0.5) }

/// IRIS_FG_SPEED=1: how long a plan takes (cold, warm, five passes: median and spread), what the
/// server holds in memory, and what it costs while it waits. Lines start with FGSPEED|
@(test) test_fg_speed :: proc(t: ^testing.T) {
	if len(env("IRIS_FG_SPEED")) == 0 do return
	date_zone_override = 0
	defer date_zone_override = nil
	rows := make([dynamic]Fg_Row, context.temp_allocator)
	for r in fg_rows("test") {
		w := fg_world(r.world)
		if _, ok := fg_rules_ready(&w, r.text); !ok do append(&rows, r)
	}
	if len(rows) > 40 do resize(&rows, 40)
	fmt.printfln("FGSPEED|%d test sentences the rules leave to the model (a sample of at most 40)", len(rows))
	configs := [?]Fg_Config{
		{name = "all tools, grammar (the whole table is the cached start of the prompt)", all_tools = true, grammar = .Literal},
		{name = "default: 1 tool beside not-a-tool, 4 examples, grammar", retrieve = true, n_tools = 1, n_shots = 4, grammar = .Literal, restrict = true},
		{name = "5 retrieved tools, 4 examples, grammar", retrieve = true, n_tools = 5, n_shots = 4, grammar = .Literal},
		{name = "3 retrieved tools, 3 examples, grammar", retrieve = true, n_tools = 3, n_shots = 3, grammar = .Literal},
	}
	cfgs := make([dynamic]Fg_Config, context.temp_allocator)
	if len(env("IRIS_FG_SPEED_COMPACT")) > 0 {
		// a fine-tuned model: the sentence alone
		append(&cfgs, Fg_Config{name = "tuned model: the sentence alone, grammar of the whole table", compact = true, grammar = .Literal})
	} else if len(env("IRIS_FG_SPEED_ONLY")) > 0 {
		append(&cfgs, configs[1])
	} else {
		append(&cfgs, ..configs[:])
	}
	for cfg, ci in cfgs {
		t0 := ms_mono()
		first := rows[0]
		w0 := fg_world(first.world)
		o0 := fg_plan_with(cfg, &w0, first.text)
		cold := ms_mono() - t0
		if len(o0.err) > 0 {
			fmt.printfln("FGSPEED|%s: the model could not be asked: %s", cfg.name, o0.err)
			continue
		}
		if ci == 0 do fmt.printfln("FGSPEED|cold: the server started and the first plan answered in %.0f ms (start counted)", cold)
		pass_medians := make([dynamic]f64, context.temp_allocator)
		all := make([dynamic]f64, context.temp_allocator)
		sum_prompt_n, sum_cache_n, sum_pred_n := 0, 0, 0
		sum_prompt_ms, sum_pred_ms := 0.0, 0.0
		for _ in 0 ..< 5 {
			times := make([dynamic]f64, context.temp_allocator)
			for r in rows {
				w := fg_world(r.world)
				ts := ms_mono()
				o := fg_plan_with(cfg, &w, r.text)
				wall := ms_mono() - ts // from the call to the parsed plan, on this clock
				if len(o.err) > 0 do continue
				if wall <= 0 do fmt.printfln("FGSPEED|WARNING a zero wall time for %q", r.text)
				append(&times, wall)
				append(&all, wall)
				sum_prompt_n += o.timing.prompt_n
				sum_cache_n += o.timing.cache_n
				sum_pred_n += o.timing.predicted_n
				sum_prompt_ms += o.timing.prompt_ms
				sum_pred_ms += o.timing.predicted_ms
			}
			append(&pass_medians, median_of(times[:]))
			fmt.printfln("FGSPEED|  pass %d: median %.0f ms, p95 %.0f ms, min %.0f, max %.0f (%d plans)", len(pass_medians), median_of(times[:]), fg_percentile(times[:], 0.95), fg_percentile(times[:], 0), fg_percentile(times[:], 1.0), len(times))
		}
		n := f64(max(len(all), 1))
		mn, mx := pass_medians[0], pass_medians[0]
		for m in pass_medians {
			mn, mx = min(mn, m), max(mx, m)
		}
		fmt.printfln("FGSPEED|%s: warm median %.0f ms over 5 passes (pass medians %.0f to %.0f), p95 %.0f ms, max %.0f; per plan %.0f prompt tokens worked out, %.0f from the cache (%.0f ms), %.1f tokens written (%.0f ms)",
			cfg.name, median_of(all[:]), mn, mx, fg_percentile(all[:], 0.95), fg_percentile(all[:], 1.0), f64(sum_prompt_n) / n, f64(sum_cache_n) / n, sum_prompt_ms / n, f64(sum_pred_n) / n, sum_pred_ms / n)
	}
	// what the server said about its memory when it loaded
	if data, ok := read_file(fmt.tprintf("%s/fgemma/server.log", cache_dir()), context.temp_allocator); ok {
		if out := env("IRIS_FG_OUT"); len(out) > 0 do _ = os.write_entire_file(fmt.tprintf("%s/server-%s.log", out, len(env("IRIS_FG_TAG")) > 0 ? env("IRIS_FG_TAG") : "x"), data)
		for line in strings.split_lines(string(data), context.temp_allocator) {
			if strings.contains(line, "buffer size") || strings.contains(line, "KV self") || strings.contains(line, "model size") || strings.contains(line, "n_ctx") || strings.contains(line, "n_threads") {
				fmt.printfln("FGSPEED|  server log: %s", strings.trim_space(line))
			}
		}
	}
	rss, ticks0, pid := fg_server_cost()
	fmt.printfln("FGSPEED|the server (pid %d) holds %d MB resident after the plans", pid, rss / 1024)
	// idle: the CPU it uses while nothing is asked, 10 seconds
	t0 := ms_mono()
	time.sleep(10 * time.Second)
	_, ticks1, _ := fg_server_cost()
	secs := (ms_mono() - t0) / 1000
	fmt.printfln("FGSPEED|idle for %.1f s: %d clock ticks of CPU (%.2f%% of one core)", secs, ticks1 - ticks0, 100 * f64(ticks1 - ticks0) / 100 / secs)
	fg_shutdown()
	st, _ := fg_server_state()
	fmt.printfln("FGSPEED|after fg_shutdown the server is %v", st)
}

/// A control that needs no model: of the development rows the sure rules leave over, how often is the
/// wanted first tool the one the neighbours vote for (top 1), or among the top 2 and top 3. The model's own
/// number on the same rows is the one to beat (read from the eval's table).
@(test) test_fg_knn_control :: proc(t: ^testing.T) {
	train := fg_rows("train")
	n, want_n, top1, top2, top3, top5 := 0, 0, 0, 0, 0, 0
	for r, i in train {
		if !fg_is_dev(i) do continue
		w := fg_world(r.world)
		if _, ok := fg_rules(&w, r.text); ok do continue
		n += 1
		if len(r.want) == 0 do continue
		want_n += 1
		hits := fg_neighbors(r.text, 12, r.group)
		for k in ([?]int{1, 2, 3, 5}) {
			picked := fg_pick_tools(r.text, hits, k)
			for p in picked do if p == r.want[0].tool {
				switch k {
				case 1: top1 += 1
				case 2: top2 += 1
				case 3: top3 += 1
				case 5: top5 += 1
				}
				break
			}
		}
	}
	fmt.printfln("FG|KNN|dev rows left to the model %d (of them %d want a tool): the first tool is the top-1 vote %d (%s), in the top 2 %d (%s), top 3 %d (%s), top 5 %d (%s)", n, want_n,
		top1, pct(top1, want_n), top2, pct(top2, want_n), top3, pct(top3, want_n), top5, pct(top5, want_n))
	testing.expect(t, n > 0)
}
