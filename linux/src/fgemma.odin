// The local model, FunctionGemma (270M parameters), as a planner.
//
// FunctionGemma is trained to answer a request with a function call in a
// fixed text format. This file writes the prompt from the tool table
// (tools.odin), runs the model, and reads the calls back. Nothing it says is
// trusted: the calls go through check_plan like any other planner's.
//
// The model runs as a child process (llama.cpp's command line tool) on a
// GGUF file, so Iris links no inference code and a llama.cpp update cannot
// break the build. Where to look, in this order:
//   IRIS_MODEL   the .gguf file (default: models/functiongemma-270m-it-Q8_0.gguf
//                in Iris's data folder)
//   IRIS_LLAMA   the program (default: llama-completion, else llama-cli, found on PATH)
// With either missing the model planner says it is not there and the rules
// plan instead; nothing else changes.
//
// The format (from the model's card): a developer turn lists the functions as
//   <start_function_declaration>declaration:NAME{description:<escape>..<escape>,
//     parameters:{properties:{p:{description:<escape>..<escape>,type:<escape>STRING<escape>}},
//     required:[<escape>p<escape>],type:<escape>OBJECT<escape>}}<end_function_declaration>
// and the model answers
//   <start_function_call>call:NAME{key:<escape>value<escape>}<end_function_call>
package iris

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"

@(private="file") ESC :: "<escape>"

// ---------------------------------------------------------------- the prompt

fg_declarations :: proc(b: ^strings.Builder, tools: []Tool_Def = nil) {
	list := len(tools) > 0 ? tools : TOOLS[:]
	for t in list {
		fmt.sbprintf(b, "<start_function_declaration>declaration:%s{{description:%s%s%s,parameters:{{properties:{{", t.name, ESC, t.desc, ESC)
		for p, i in t.params {
			if i > 0 do strings.write_string(b, ",")
			fmt.sbprintf(b, "%s:{{description:%s%s%s,type:%sSTRING%s}}", p.name, ESC, p.desc, ESC, ESC, ESC)
		}
		strings.write_string(b, "},required:[")
		first := true
		for p in t.params do if p.required {
			if !first do strings.write_string(b, ",")
			first = false
			fmt.sbprintf(b, "%s%s%s", ESC, p.name, ESC)
		}
		fmt.sbprintf(b, "],type:%sOBJECT%s}}}}<end_function_declaration>", ESC, ESC)
	}
}

/// the whole prompt: the functions, what Iris knows that bears on
/// the request (with when), the request, and, after a rejected try, why
fg_prompt :: proc(text: string, sources: []Recall_Hit, now: i64, feedback := "", tools: []Tool_Def = nil) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<start_of_turn>developer\nYou are a model that can do function calling with the following functions")
	fg_declarations(&b, tools)
	strings.write_string(&b, "<end_of_turn>\n")
	strings.write_string(&b, "<start_of_turn>user\n")
	if len(sources) > 0 {
		strings.write_string(&b, "What Iris remembers that may help:\n")
		for h in sources {
			fmt.sbprintf(&b, "- %s %s: %s\n", day_label(h.doc.at, now), h.doc.kind == .Tab ? "(open tab)" : "(chat)", h.doc.title)
		}
	}
	if len(feedback) > 0 do fmt.sbprintf(&b, "Your last call was rejected: %s Call again, correctly.\n", feedback)
	strings.write_string(&b, text)
	strings.write_string(&b, "<end_of_turn>\n<start_of_turn>model\n")
	return strings.to_string(b)
}

// ---------------------------------------------------------------- reading the answer

/// the calls in the model's text, in order; anything else it wrote is the say
fg_parse :: proc(out: string) -> (calls: []Call, say: string) {
	text := out
	if i := strings.last_index(text, "<start_of_turn>model"); i >= 0 do text = text[i + len("<start_of_turn>model"):]
	// the model ends its call with <start_function_response>, where the answer of the function would go
	if i := strings.index(text, "<start_function_response>"); i >= 0 do text = text[:i]
	list := make([dynamic]Call, context.temp_allocator)
	say_b := strings.builder_make(context.temp_allocator)
	rest := text
	for {
		s := strings.index(rest, "<start_function_call>")
		if s < 0 {
			strings.write_string(&say_b, rest)
			break
		}
		strings.write_string(&say_b, rest[:s])
		body := rest[s + len("<start_function_call>"):]
		e := strings.index(body, "<end_function_call>")
		if e < 0 do e = len(body)
		if c, ok := fg_call(body[:e]); ok do append(&list, c)
		rest = body[min(len(body), e + len("<end_function_call>")):]
		// a call with no <start_function_call> before it is the model running on, not a plan
		if strings.has_prefix(strings.trim_left_space(rest), "call:") do break
	}
	say = strings.trim_space(strings.join(strings.split(strings.to_string(say_b), "<end_of_turn>", context.temp_allocator), "", context.temp_allocator))
	say, _ = strings.replace_all(say, "<eos>", "", context.temp_allocator)
	return list[:], strings.trim_space(say)
}

/// "call:open_url{url:<escape>odin-lang.org<escape>}"
@(private="file") fg_call :: proc(s0: string) -> (c: Call, ok: bool) {
	s := strings.trim_space(s0)
	if !strings.has_prefix(s, "call:") do return
	s = s[len("call:"):]
	br := strings.index_byte(s, '{')
	if br < 0 do return {tool = strings.trim_space(s)}, len(strings.trim_space(s)) > 0
	name := strings.trim_space(s[:br])
	if len(name) == 0 do return
	body := s[br + 1:]
	if end := strings.last_index_byte(body, '}'); end >= 0 do body = body[:end]
	args := make([dynamic]Arg, context.temp_allocator)
	for len(body) > 0 {
		body = strings.trim_left(body, " ,\n")
		colon := strings.index_byte(body, ':')
		if colon <= 0 do break
		key := strings.trim_space(body[:colon])
		body = body[colon + 1:]
		val: string
		if strings.has_prefix(body, ESC) {
			body = body[len(ESC):]
			e := strings.index(body, ESC)
			if e < 0 {
				val, body = body, ""
			} else {
				val, body = body[:e], body[e + len(ESC):]
			}
		} else {
			e := strings.index_byte(body, ',')
			if e < 0 do e = len(body)
			val, body = strings.trim_space(body[:e]), body[min(len(body), e + 1):]
		}
		append(&args, Arg{key, strings.clone(val, context.temp_allocator)})
	}
	return Call{tool = name, args = args[:]}, true
}

@(private="file") FG_SCHEMA_WORDS := [?]string{"required", "type", "properties", "description", "parameters"}

// ---------------------------------------------------------------- running it

fg_model_path :: proc() -> string {
	if p := env("IRIS_MODEL"); len(p) > 0 do return p
	return join({data_dir(), "models", "functiongemma-270m-it-Q8_0.gguf"}, context.temp_allocator)
}

@(private="file") FG_PROGRAMS := [?]string{"llama-completion", "llama-cli"}

/// the programs to try, in order: IRIS_LLAMA alone if it is set. llama.cpp's
/// llama-cli became a chat program (it has no -no-cnv now and wraps the prompt
/// in the chat template again), and the raw prompt runner is llama-completion;
/// an older llama.cpp has only llama-cli, which still does it.
fg_programs :: proc() -> []string {
	if p := env("IRIS_LLAMA"); len(p) > 0 {
		one := make([]string, 1, context.temp_allocator)
		one[0] = p
		return one
	}
	return FG_PROGRAMS[:]
}

/// the model file is there (the program is looked for when it runs)
fg_available :: proc() -> bool {
	return os.exists(fg_model_path())
}

/// llama.cpp adds the start of text itself (the prompt has none); --no-escape
/// keeps a backslash in a sentence a backslash; stdin is closed, so nothing
/// waits for a person. The model ends its call with <start_function_response>,
/// which llama.cpp neither stops at nor prints unless asked (--special): not
/// stopping at it, the model goes on inventing calls.
fg_command :: proc(program, model, prompt: string, tokens := 96, extra: []string = nil) -> []string {
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, program, "-m", model, "-p", prompt, "-n", fmt.tprintf("%d", tokens), "--temp", "0", "--no-display-prompt", "-no-cnv", "--no-escape", "--no-warmup")
	append(&argv, "--special", "-r", "<start_function_response>")
	append(&argv, ..extra)
	return argv[:]
}

/// the program's output, read as it comes. (os.process_exec polls the pipes in
/// a loop that never sleeps: it kept one core busy and made the model's own
/// threads wait, a second or more on a CI runner.)
@(private="file") fg_exec :: proc(argv: []string) -> (out: []byte, ok: bool) {
	r, w, perr := os.pipe()
	if perr != nil do return
	defer os.close(r)
	proc_, serr := os.process_start(os.Process_Desc{command = argv, stdout = w})
	os.close(w)
	if serr != nil do return
	buf := make([dynamic]byte, context.temp_allocator)
	chunk: [4096]u8
	for {
		n, rerr := os.read(r, chunk[:])
		if n > 0 do append(&buf, ..chunk[:n])
		if rerr != nil || n <= 0 do break
	}
	state, werr := os.process_wait(proc_)
	if werr != nil || !state.exited || state.exit_code != 0 do return nil, false
	return buf[:], true
}

/// the model's text for a prompt; false if it could not run
fg_run :: proc(prompt: string, tokens := 96, extra: []string = nil) -> (string, bool) {
	// the program that is not there, or does not know these options (an
	// llama-cli that chats), fails: the next one
	for program in fg_programs() {
		if out, ok := fg_exec(fg_command(program, fg_model_path(), prompt, tokens, extra)); ok do return string(out), true
	}
	return "", false
}

/// llama.cpp keeps what it worked out for the functions (the start of every
/// prompt: about 600 of its 700 tokens) in a file, and reads it back instead of
/// working it out again: 2.3 s to 1.0 s on a slow CI runner. The file is named
/// for the model and the text it holds, so a changed tool table or model makes
/// a new one; it is made by the first plan and only read after that.
@(private="file") fg_cache_args :: proc(prompt: string) -> []string {
	cut := strings.index(prompt, "<start_of_turn>user\n")
	if cut < 0 do return nil
	size := i64(0)
	if fi, err := os.stat(fg_model_path(), context.temp_allocator); err == nil do size = fi.size
	key := hash.fnv64a(transmute([]byte)fmt.tprintf("%s|%d|%s", fg_model_path(), size, prompt[:cut]))
	dir := join({cache_dir(), "fgemma"}, context.temp_allocator)
	_ = os.make_directory_all(dir)
	file := join({dir, fmt.tprintf("%016x.cache", key)}, context.temp_allocator)
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "--prompt-cache", file)
	if os.exists(file) do append(&out, "--prompt-cache-ro")
	return out[:]
}

/// how many things the sentence asks for: its parts joined by "and" or "then"
fg_clauses :: proc(text: string) -> int {
	t, _ := strings.replace_all(strings.to_lower(text, context.temp_allocator), " and then ", " then ", context.temp_allocator)
	t, _ = strings.replace_all(t, ", then ", " then ", context.temp_allocator)
	return 1 + strings.count(t, " then ") + strings.count(t, " and ")
}

/// the model as a planner: it is asked, and what it answers is read back.
/// raw is its text, for the test that shows it.
fg_plan_raw :: proc(req: ^Plan_Request) -> (reply: Plan_Reply, raw: string, ok: bool) {
	if !fg_available() do return
	// "what Iris remembers" is left out of the prompt: with it a 270M model
	// answers with the tabs it was shown (open_tab "Odin Programming Language")
	// where the request was to search or open something else
	wanted := fg_clauses(req.text)
	// one thing asked for: stop at the end of the first call, the rest is invention
	prompt := fg_prompt(req.text, nil, req.world.now, req.feedback)
	extra := make([dynamic]string, context.temp_allocator)
	if wanted == 1 do append(&extra, "-r", "<end_function_call>")
	append(&extra, ..fg_cache_args(prompt))
	out, ran := fg_run(prompt, 96, extra[:])
	if !ran do return
	calls, say := fg_parse(out)
	if len(calls) == 0 && len(say) == 0 do return
	if len(calls) > wanted do calls = calls[:wanted]
	return {calls = fg_tidy(calls), say = say}, out, true
}

fg_plan :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	reply, _, ok := fg_plan_raw(req)
	return reply, ok
}

/// what the model writes that is not a plan yet: it copies the declaration's
/// own words into a call (required:[], type:OBJECT), and writes an address the
/// way the declaration's example does, "odin-lang.org"; the browser opens
/// https://odin-lang.org
fg_tidy :: proc(calls: []Call) -> []Call {
	out := make([]Call, len(calls), context.temp_allocator)
	for &c, i in calls {
		out[i] = c
		def, known := tool_by_name(c.tool)
		if !known do continue
		kept := make([dynamic]Arg, context.temp_allocator)
		for a in c.args {
			param := false
			for p in def.params do if p.name == a.key do param = true
			noise := false
			for w in FG_SCHEMA_WORDS do if a.key == w do noise = true
			if param || !noise do append(&kept, a)
		}
		out[i].args = kept[:]
	}
	for c in out do if c.tool == "open_url" {
		for &a in c.args do if a.key == "url" {
			u := strings.trim_space(a.val)
			if looks_like_url(u) do a.val = normalize_url(u)
		}
	}
	return out
}

// ---------------------------------------------------------------- tests

@(test) test_fg_prompt :: proc(t: ^testing.T) {
	p := fg_prompt("open odin-lang.org", nil, 0)
	testing.expect(t, strings.has_prefix(p, "<start_of_turn>developer\n"))
	testing.expect(t, strings.contains(p, "<start_function_declaration>declaration:open_url{description:<escape>Open a website. Use when the user gives an address like odin-lang.org, or says open, go to or visit.<escape>,parameters:{properties:{url:{description:<escape>The address, like odin-lang.org<escape>,type:<escape>STRING<escape>}},required:[<escape>url<escape>],type:<escape>OBJECT<escape>}}<end_function_declaration>"), p)
	testing.expect(t, strings.contains(p, "declaration:show_downloads{description:<escape>Show the downloaded files. Use for downloads.<escape>,parameters:{properties:{},required:[],type:<escape>OBJECT<escape>}}"))
	testing.expect(t, strings.has_suffix(p, "<start_of_turn>user\nopen odin-lang.org<end_of_turn>\n<start_of_turn>model\n"))
	f := fg_prompt("x", nil, 0, "No tab matches \"y\".")
	testing.expect(t, strings.contains(f, "Your last call was rejected: No tab matches"))
}

@(test) test_fg_parse :: proc(t: ^testing.T) {
	calls, say := fg_parse("<start_function_call>call:open_url{url:<escape>https://odin-lang.org<escape>}<end_function_call><end_of_turn>")
	testing.expect_value(t, len(calls), 1)
	testing.expect_value(t, calls[0].tool, "open_url")
	testing.expect_value(t, call_arg(calls[0], "url"), "https://odin-lang.org")
	testing.expect_value(t, say, "")
	// two calls, a comma inside a value, and text around them
	calls, say = fg_parse("Sure.<start_function_call>call:new_space{name:<escape>Trip, 2027<escape>}<end_function_call><start_function_call>call:switch_space{space:<escape>Trip<escape>}<end_function_call>")
	testing.expect_value(t, len(calls), 2)
	testing.expect_value(t, call_arg(calls[0], "name"), "Trip, 2027")
	testing.expect_value(t, call_arg(calls[1], "space"), "Trip")
	testing.expect_value(t, say, "Sure.")
	// a call with no arguments, and a bare number
	calls, _ = fg_parse("<start_function_call>call:show_downloads{}<end_function_call>")
	testing.expect(t, len(calls) == 1 && calls[0].tool == "show_downloads" && len(calls[0].args) == 0)
	calls, _ = fg_parse("<start_function_call>call:finish_tab{tab:3}<end_function_call>")
	testing.expect_value(t, call_arg(calls[0], "tab"), "3")
	// the model's turn only, when the prompt is echoed
	calls, _ = fg_parse("<start_of_turn>user\ncall:no{}<end_of_turn>\n<start_of_turn>model\n<start_function_call>call:recall{query:<escape>flights<escape>}<end_function_call>")
	testing.expect(t, len(calls) == 1 && calls[0].tool == "recall")
	// plain words, no call: that is the answer
	calls, say = fg_parse("I cannot do that.<end_of_turn>")
	testing.expect_value(t, len(calls), 0)
	testing.expect_value(t, say, "I cannot do that.")
	// a cut-off call is read as far as it goes
	calls, _ = fg_parse("<start_function_call>call:search_web{query:<escape>rust<escape>}")
	testing.expect(t, len(calls) == 1 && call_arg(calls[0], "query") == "rust")
}

@(test) test_fg_every_tool_round_trips :: proc(t: ^testing.T) {
	// a call written the way the model writes it, for every tool, is read back whole
	for def in TOOLS {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "<start_function_call>call:%s{{", def.name)
		for p, i in def.params {
			if i > 0 do strings.write_string(&b, ",")
			fmt.sbprintf(&b, "%s:%sx y%s", p.name, ESC, ESC)
		}
		strings.write_string(&b, "}<end_function_call>")
		calls, _ := fg_parse(strings.to_string(b))
		testing.expectf(t, len(calls) == 1 && calls[0].tool == def.name && len(calls[0].args) == len(def.params), "%s: %v", def.name, calls)
		for p in def.params do testing.expect_value(t, call_arg(calls[0], p.name), "x y")
	}
}
