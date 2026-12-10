// A grammar (llama.cpp's GBNF) written from the tool table, so that the model
// can only write a call of a tool that exists, with the parameters of that
// tool, in the right type: a name from the table, a choice from its options,
// an address, or a line of text. Decoding under it makes an unparseable or
// unknown call impossible (it does not make a call right: the checks of
// check_plan and the grounding still stand).
//
// Three modes, because what llama.cpp lets a grammar match is read from the
// run, not assumed:
//   .Literal  the markers (<start_function_call>, <escape>) are in the grammar
//             as text; the tokens that spell them are the model's own
//   .Prefill  the prompt already ends with "<start_function_call>call:", the
//             grammar starts at the tool's name; one call only
//   .None     no grammar (the baseline)
package iris

import "core:fmt"
import "core:strings"
import "core:testing"

Fg_Grammar_Mode :: enum u8 { None, Literal, Prefill }

/// the stand-in tool that means "this is not for a tool": chat, a thanks, what Iris cannot do
FG_NO_ACTION :: "no_action"

fg_no_action_def :: proc() -> Tool_Def {
	return Tool_Def{name = FG_NO_ACTION, desc = "Use when the request is chat, a question, or something Iris cannot do.", params = nil, effect = .Read, icon = .Chat, title = "Nothing to do"}
}

@(private="file") rule_name :: proc(tool: string) -> string {
	return strings.concatenate({"t-", strings.to_lower(strings.join(strings.split(tool, "_", context.temp_allocator), "-", context.temp_allocator), context.temp_allocator)}, context.temp_allocator)
}

@(private="file") TEXT_RULE :: "text ::= [^<\\n]+\n"
@(private="file") URL_RULE :: "url ::= [A-Za-z0-9] [A-Za-z0-9._~:/?#@!$&'()*+,;=%-]*\n"

/// the grammar for these tools (and no_action); "" for .None
fg_grammar :: proc(tools: []Tool_Def, mode: Fg_Grammar_Mode, max_calls := 3) -> string {
	if mode == .None do return ""
	b := strings.builder_make(context.temp_allocator)
	list := make([dynamic]Tool_Def, context.temp_allocator)
	append(&list, ..tools)
	append(&list, fg_no_action_def())
	// the root
	if mode == .Literal {
		strings.write_string(&b, "root ::= call")
		for _ in 1 ..< max_calls do strings.write_string(&b, " call?")
		strings.write_string(&b, "\ncall ::= \"<start_function_call>call:\" tool \"<end_function_call>\"\n")
	} else {
		strings.write_string(&b, "root ::= tool \"<end_function_call>\"\n")
	}
	strings.write_string(&b, "tool ::= ")
	for t, i in list {
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, rule_name(t.name))
	}
	strings.write_string(&b, "\n")
	need_text, need_url := false, false
	for t in list {
		fmt.sbprintf(&b, "%s ::= \"%s{{\"", rule_name(t.name), t.name)
		// parameters, in the table's order; an optional one may be left out
		for p in t.params {
			inner := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&inner, "\"%s:<escape>\" ", p.name)
			switch p.kind {
			case .Choice:
				strings.write_string(&inner, "(")
				for o, k in param_options(t.name, p.name) {
					if k > 0 do strings.write_string(&inner, " | ")
					fmt.sbprintf(&inner, "\"%s\"", o)
				}
				strings.write_string(&inner, ")")
			case .Url:
				strings.write_string(&inner, "url")
				need_url = true
			case .Text, .Tab, .Space, .Name:
				strings.write_string(&inner, "text")
				need_text = true
			}
			strings.write_string(&inner, " \"<escape>\"")
			if p.required {
				fmt.sbprintf(&b, " %s", strings.to_string(inner))
			} else {
				fmt.sbprintf(&b, " (%s)?", strings.to_string(inner))
			}
		}
		strings.write_string(&b, " \"}\"\n")
	}
	if need_text do strings.write_string(&b, TEXT_RULE)
	if need_url do strings.write_string(&b, URL_RULE)
	return strings.to_string(b)
}

@(test) test_fg_grammar :: proc(t: ^testing.T) {
	g := fg_grammar(TOOLS[:], .Literal)
	// every rule that is used is defined, and the names are the ones GBNF allows
	defined := make(map[string]bool, allocator = context.temp_allocator)
	lines := strings.split_lines(g, context.temp_allocator)
	for l in lines {
		if len(l) == 0 do continue
		i := strings.index(l, " ::= ")
		testing.expectf(t, i > 0, "a rule: %q", l)
		if i <= 0 do continue
		name := l[:i]
		defined[name] = true
		for c in name do testing.expectf(t, (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-', "rule name %q", name)
	}
	for tool in TOOLS do testing.expectf(t, defined[rule_name(tool.name)], "no rule for %s", tool.name)
	testing.expect(t, defined[rule_name(FG_NO_ACTION)] && defined["root"] && defined["call"] && defined["text"] && defined["url"])
	// the choices are the options of the table, a tool with none has braces and nothing in them
	testing.expect(t, strings.contains(g, "t-set-zoom ::= \"set_zoom{\" \"direction:<escape>\" (\"in\" | \"out\" | \"reset\") \"<escape>\" \"}\""), g)
	testing.expect(t, strings.contains(g, "t-go-back ::= \"go_back{\" \"}\""))
	// an optional parameter may be left out
	testing.expect(t, strings.contains(g, "t-finish-tab ::= \"finish_tab{\" (\"tab:<escape>\" text \"<escape>\")? \"}\""), g)
	testing.expect(t, strings.contains(g, "t-open-url ::= \"open_url{\" \"url:<escape>\" url \"<escape>\" \"}\""))
	// a rule used is defined: every word of the right-hand sides that is a name is a rule
	for l in lines {
		i := strings.index(l, " ::= ")
		if i <= 0 do continue
		for w in strings.fields(l[i + 5:], context.temp_allocator) {
			w2 := strings.trim(w, "()?*+")
			if len(w2) == 0 || w2[0] == '"' || w2[0] == '[' || w2 == "|" do continue
			testing.expectf(t, defined[w2], "%q uses %q, which is not defined", l[:i], w2)
		}
	}
	// the prefill form: no markers around the call, one call
	p := fg_grammar(TOOLS[:3], .Prefill)
	testing.expect(t, strings.has_prefix(p, "root ::= tool \"<end_function_call>\"\n") && !strings.contains(p, "<start_function_call>"), p)
	testing.expect_value(t, fg_grammar(TOOLS[:], .None), "")
	// at most three calls
	testing.expect(t, strings.has_prefix(g, "root ::= call call? call?\n"), g)
}

@(test) test_fg_grammar_dump :: proc(t: ^testing.T) {
	path := env("IRIS_FG_GRAMMAR_DUMP")
	if len(path) == 0 do return
	tools := make([]Tool_Def, 3, context.temp_allocator)
	copy(tools, TOOLS[:])
	tools[2] = TOOLS[15]
	fmt.println(fg_grammar(tools, .Literal))
}
