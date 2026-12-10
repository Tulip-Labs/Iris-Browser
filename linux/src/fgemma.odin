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
import "core:sync"
import "core:sys/linux"
import "core:testing"
import "core:thread"
import "core:time"

FG_ESC :: "<escape>"
@(private="file") ESC :: FG_ESC

// ---------------------------------------------------------------- the prompt

fg_declarations :: proc(b: ^strings.Builder, tools: []Tool_Def = nil) {
	list := len(tools) > 0 ? tools : TOOLS[:FG_TOOLS_V1]
	for t in list {
		fmt.sbprintf(b, "<start_function_declaration>declaration:%s{{description:%s%s%s,parameters:{{properties:{{", t.name, ESC, t.desc, ESC)
		for p, i in t.params {
			if i > 0 do strings.write_string(b, ",")
			if opts := param_options(t.name, p.name); len(opts) > 0 {
				fmt.sbprintf(b, "%s:{{description:%s%s%s,enum:[", p.name, ESC, p.desc, ESC)
				for o, k in opts {
					if k > 0 do strings.write_string(b, ",")
					fmt.sbprintf(b, "%s%s%s", ESC, o, ESC)
				}
				fmt.sbprintf(b, "],type:%sSTRING%s}}", ESC, ESC)
			} else {
				fmt.sbprintf(b, "%s:{{description:%s%s%s,type:%sSTRING%s}}", p.name, ESC, p.desc, ESC, ESC, ESC)
			}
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
	say, _ = strings.replace_all(say, "[end of text]", "", context.temp_allocator) // llama.cpp's own mark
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

/// the model may be used: not turned off (the setting "localModelOff", or IRIS_NO_MODEL in the environment)
fg_enabled :: proc() -> bool {
	return len(env("IRIS_NO_MODEL")) == 0 && !settings().localModelOff
}

/// the model file is there and the model is on (the program is looked for when it runs)
fg_available :: proc() -> bool {
	return fg_enabled() && os.exists(fg_model_path())
}

/// llama.cpp adds the start of text itself (the prompt has none); --no-escape
/// keeps a backslash in a sentence a backslash; stdin is closed, so nothing
/// waits for a person. The model ends its call with <start_function_response>,
/// which llama.cpp neither stops at nor prints unless asked (--special): not
/// stopping at it, the model goes on inventing calls.
fg_command :: proc(program, model, prompt: string, tokens := 96, extra: []string = nil) -> []string {
	argv := make([dynamic]string, context.temp_allocator)
	append(&argv, program, "-m", model, "-p", prompt, "-n", fmt.tprintf("%d", tokens), "--temp", "0", "--no-display-prompt", "-no-cnv", "--no-escape", "--no-warmup")
	// a context the prompt fits in: llama.cpp otherwise sizes it from the
	// model (32k tokens for this one) and sets aside memory for all of it
	append(&argv, "-c", fmt.tprintf("%d", FG_CONTEXT))
	append(&argv, "--special", "-r", "<start_function_response>")
	append(&argv, ..extra)
	return argv[:]
}

/// The context the model runs in, in tokens: the functions are about 600, a
/// sentence (at most FG_MAX_SAY bytes) and a reason for a retry a few hundred,
/// the answer at most 96.
FG_CONTEXT :: 2048

/// a sentence longer than this is not a command for a 270M model: the rules plan it
FG_MAX_SAY :: 1000

/// How long one run of the model may take, and how much it may write, before
/// it is ended. Iris waits for the plan, so a program that hangs or runs on
/// must not hold the window: the rules plan instead.
FG_TIME_LIMIT_MS :: 15_000
FG_MAX_OUT :: 64 * 1024

@(private="file") Fg_Watch :: struct {
	pid:      int,
	limit_ms: int,
	done:     bool, // the output was read to its end (or cut): the watch ends
	killed:   bool, // the time ran out and the program was ended
}

/// ends the program when its time is up, unless it is done first
@(private="file") fg_watch_main :: proc(wt: ^Fg_Watch) {
	t0 := time.tick_now()
	for !sync.atomic_load(&wt.done) {
		if time.duration_milliseconds(time.tick_since(t0)) >= f64(wt.limit_ms) {
			sync.atomic_store(&wt.killed, true)
			linux.kill(linux.Pid(wt.pid), .SIGKILL)
			return
		}
		time.sleep(10 * time.Millisecond)
	}
}

/// the program's output, read as it comes. (os.process_exec polls the pipes in
/// a loop that never sleeps: it kept one core busy and made the model's own
/// threads wait, a second or more on a CI runner.) A program that takes longer
/// than limit_ms, or writes more than FG_MAX_OUT, is ended and its run fails.
@(private="file") fg_exec :: proc(argv: []string, limit_ms := FG_TIME_LIMIT_MS) -> (out: []byte, ok, cut: bool) {
	r, w, perr := os.pipe()
	if perr != nil do return
	defer os.close(r)
	proc_, serr := os.process_start(os.Process_Desc{command = argv, stdout = w})
	os.close(w)
	if serr != nil do return
	// the watch is joined before the program is waited for, so its pid cannot
	// belong to another process when the watch sends the kill
	wt := new(Fg_Watch, context.temp_allocator)
	wt.pid, wt.limit_ms = proc_.pid, limit_ms
	watcher := thread.create_and_start_with_poly_data(wt, fg_watch_main)
	buf := make([dynamic]byte, context.temp_allocator)
	chunk: [4096]u8
	too_much := false
	for {
		n, rerr := os.read(r, chunk[:])
		if n > 0 do append(&buf, ..chunk[:n])
		if len(buf) > FG_MAX_OUT {
			too_much = true
			linux.kill(linux.Pid(proc_.pid), .SIGKILL)
			break
		}
		if rerr != nil || n <= 0 do break
	}
	sync.atomic_store(&wt.done, true)
	thread.destroy(watcher) // joins it
	state, werr := os.process_wait(proc_)
	if too_much || sync.atomic_load(&wt.killed) do return nil, false, true
	if werr != nil || !state.exited || state.exit_code != 0 do return nil, false, false
	return buf[:], true, false
}

/// the model's text for a prompt; false if it could not run
fg_run :: proc(prompt: string, tokens := 96, extra: []string = nil) -> (string, bool) {
	// the program that is not there, or does not know these options (an
	// llama-cli that chats), fails: the next one
	for program in fg_programs() {
		out, ok, cut := fg_exec(fg_command(program, fg_model_path(), prompt, tokens, extra))
		if ok do return string(out), true
		// it ran and was ended (too slow, or writing on): another program would wait as long
		if cut do break
	}
	return "", false
}

/// llama.cpp keeps what it worked out for the functions (the start of every
/// prompt: about 600 of its 700 tokens) in a file, and reads it back instead of
/// working it out again: 2.3 s to 1.0 s on a slow CI runner. The file is named
/// for the model and the text it holds, so a changed tool table or model makes
/// a new one; it is made by the first plan and only read after that.
@(private="file") fg_cache_file :: proc(prompt: string) -> (file: string, have: bool) {
	cut := strings.index(prompt, "<start_of_turn>user\n")
	if cut < 0 do return
	size := i64(0)
	if fi, err := os.stat(fg_model_path(), context.temp_allocator); err == nil do size = fi.size
	key := hash.fnv64a(transmute([]byte)fmt.tprintf("%s|%d|c%d|%s", fg_model_path(), size, FG_CONTEXT, prompt[:cut]))
	dir := join({cache_dir(), "fgemma"}, context.temp_allocator)
	_ = os.make_directory_all(dir)
	file = join({dir, fmt.tprintf("%016x.cache", key)}, context.temp_allocator)
	have = os.exists(file)
	// a new one is about to be made: the ones for an older tool table or
	// model (several MB each) are not read again
	if !have do fg_cache_prune(dir, file)
	return
}

/// removes the cache files in dir other than keep
@(private="file") fg_cache_prune :: proc(dir, keep: string) {
	d, err := os.open(dir)
	if err != nil do return
	defer os.close(d)
	fis, _ := os.read_dir(d, -1, context.temp_allocator)
	for fi in fis {
		if fi.type != .Regular || !strings.has_suffix(fi.name, ".cache") do continue
		p := join({dir, fi.name}, context.temp_allocator)
		if p != keep do os.remove(p)
	}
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
	// a pasted page is not a command, and would not fit the model's context
	if len(req.text) > FG_MAX_SAY do return
	// "what Iris remembers" is left out of the prompt: with it a 270M model
	// answers with the tabs it was shown (open_tab "Odin Programming Language")
	// where the request was to search or open something else
	wanted := fg_clauses(req.text)
	// one thing asked for: stop at the end of the first call, the rest is invention
	prompt := fg_prompt(req.text, nil, req.world.now, req.feedback)
	extra := make([dynamic]string, context.temp_allocator)
	if wanted == 1 do append(&extra, "-r", "<end_function_call>")
	cache, have := fg_cache_file(prompt)
	if len(cache) > 0 {
		append(&extra, "--prompt-cache", cache)
		if have do append(&extra, "--prompt-cache-ro")
	}
	out, ran := fg_run(prompt, 96, extra[:])
	if !ran {
		// a run that failed or was ended may have left the file half written,
		// and a bad one would fail every run after it: the next run makes it again
		if len(cache) > 0 do os.remove(cache)
		return
	}
	reply, ok = fg_read(req.text, out)
	return reply, out, ok
}

/// what the model wrote as a plan: its calls, no more of them than the
/// request has parts, cleaned (fg_tidy); false if it wrote nothing
fg_read :: proc(text, out: string) -> (Plan_Reply, bool) {
	calls, say := fg_parse(out)
	if len(calls) == 0 && len(say) == 0 do return {}, false
	if wanted := fg_clauses(text); len(calls) > wanted do calls = calls[:wanted]
	return {calls = fg_tidy(calls), say = say}, true
}

/// the planner as it was in Iris 4.0.5: one run of llama-completion with the ten tools (the baseline of the eval)
fg_plan_legacy :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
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

// ---------------------------------------------------------------- what the real model wrote
// Each string below is the model's own output, copied from CI (the FunctionGemma
// workflow runs it: functiongemma-270m-it-Q8_0.gguf from unsloth, llama.cpp
// b12909 and after, the command fg_command writes). Where it differs from what
// the card says it writes, the parser and fg_tidy are what read it anyway.

@(private="file") Real :: struct {
	say:     string, // the request
	replies: []string, // what the model wrote, by try (the last again if it is asked more often)
	world:   int, // 0 the usual world, 1 one with no tabs open
}

@(private="file") REAL := [?]Real{
	{"open odin-lang.org", {"<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call>\n\n"}, 0},
	// the model copies the declaration's own words into a call
	{"show my downloads", {"<start_function_call>call:show_downloads{required:[],required:[],type:<escape>OBJECT<escape>}<end_function_call>\n\n"}, 0},
	{"switch the theme", {"<start_function_call>call:change_palette{required:[],}<end_function_call>\n\n"}, 0},
	{"finish this tab and go to Work", {"<start_function_call>call:finish_tab{}<end_function_call><start_function_call>call:switch_space{space:<escape>Work<escape>}<end_function_call><start_function_response>\n\n"}, 0},
	// a space for an address, three times
	{"go to github.com", {"<start_function_call>call:switch_space{space:<escape>github.com<escape>}<end_function_call>\n\n"}, 0},
	// a call with the argument the model was shown in the tool's example, and one of its own
	{"open", {"<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call>\n\n"}, 0},
	{"search for", {"<start_function_call>call:search_web{query:<escape>search for mobile<escape>}<end_function_call>\n\n"}, 0},
	// the tab named in the request is left out
	{"finish the banana tab", {"<start_function_call>call:finish_tab{}<end_function_call>\n\n"}, 0},
	// no argument; told it needs one, it writes the words of the parameter's description
	{"close all tabs", {
		"<start_function_call>call:open_tab{}<end_function_call>\n\n",
		"<start_function_call>call:open_tab{tab:<escape>Which tab: its title, site or number<escape>}<end_function_call>\n\n",
	}, 0},
	// nothing open to finish
	{"finish this tab", {"<start_function_call>call:finish_tab{}<end_function_call>\n\n"}, 1},
	// words, and llama.cpp's own end mark
	{"tell me a joke", {"I'm sorry, I cannot generate jokes. My current capabilities are focused on managing website operations and tab management. I cannot assist with creating or generating creative content.<end_of_turn> [end of text]\n\n\n"}, 0},
	// well formed, grounded, and not what was asked: only a person sees that
	{"close the lofi tab", {"<start_function_call>call:open_tab{tab:<escape>lofi tab<escape>}<end_function_call>\n\n"}, 0},
}

@(private="file") replay_plan :: proc(req: ^Plan_Request) -> (Plan_Reply, bool) {
	for r in REAL do if r.say == req.text {
		return fg_read(req.text, r.replies[min(req.attempt, len(r.replies) - 1)])
	}
	return {}, false
}

@(private="file") real_outcome :: proc(say: string) -> (o: Outcome, plan: string) {
	date_zone_override = 0
	w: World
	for r in REAL do if r.say == say do w = fg_test_world(r.world)
	o = harness_think(&w, say, {{"FunctionGemma", replay_plan}, {"rules", rules_plan}})
	b := strings.builder_make(context.temp_allocator)
	for c, i in o.calls {
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, c.tool)
		for a in c.args do fmt.sbprintf(&b, " %s=%s", a.key, a.val)
	}
	return o, strings.to_string(b)
}

@(test) test_fg_real_plans_pass :: proc(t: ^testing.T) {
	defer date_zone_override = nil
	cases := [?]struct{ say, planner, plan: string }{
		// the address as the model writes it is opened as https
		{"open odin-lang.org", "FunctionGemma", "open_url url=https://odin-lang.org"},
		// what it copied from the declaration is dropped
		{"show my downloads", "FunctionGemma", "show_downloads"},
		{"switch the theme", "FunctionGemma", "change_palette"},
		// two things asked, two calls, and the response mark ends the text
		{"finish this tab and go to Work", "FunctionGemma", "finish_tab | switch_space space=Work"},
	}
	for c in cases {
		o, plan := real_outcome(c.say)
		testing.expectf(t, o.planner == c.planner && plan == c.plan, "%q: %s %q, want %s %q", c.say, o.planner, plan, c.planner, c.plan)
	}
	// words only: the answer, without the marks
	o, _ := real_outcome("tell me a joke")
	testing.expect(t, o.planner == "FunctionGemma" && len(o.calls) == 0 && strings.has_prefix(o.say, "I'm sorry, I cannot generate jokes."), o.say)
	testing.expect(t, !strings.contains(o.say, "end of text") && !strings.contains(o.say, "<end_of_turn>"), o.say)
}

@(test) test_fg_real_plans_are_caught :: proc(t: ^testing.T) {
	defer date_zone_override = nil
	// a space that is not there: told so, the model says it again, and the rules take over
	o, plan := real_outcome("go to github.com")
	testing.expectf(t, o.planner == "rules" && plan == "open_url url=https://github.com", "%s %q", o.planner, plan)
	rejected, same := 0, false
	for tr in o.trace {
		if tr.stage == .Check && !tr.ok do rejected += 1
		if tr.stage == .Repair && strings.contains(tr.detail, "said the same again") do same = true
	}
	testing.expect(t, rejected == 1 && same, "one rejection, then the same answer again")
	// the example from the tool's own description, and a word the person did not say: well formed, not said
	for say in ([?]string{"open", "search for"}) {
		o, plan = real_outcome(say)
		testing.expectf(t, o.planner == "rules" && len(o.calls) == 0, "%q: %s %q", say, o.planner, plan)
		saw := false
		for tr in o.trace do if tr.stage == .Check && strings.contains(tr.detail, "grounded") do saw = true
		testing.expectf(t, saw, "%q: the check says the request does not say it", say)
	}
	// a tab named, none in the call: it would finish the one in front
	o, plan = real_outcome("finish the banana tab")
	testing.expect(t, o.planner == "rules" && len(o.calls) == 0 && strings.contains(o.say, "banana"), o.say)
	// nothing in front to finish
	o, plan = real_outcome("finish this tab")
	testing.expect(t, o.planner == "rules" && len(o.calls) == 0 && strings.contains(o.say, "No open tab"), o.say)
	// no argument, then the description's words for one: neither is a plan; the rules will not finish all
	o, plan = real_outcome("close all tabs")
	testing.expect(t, o.planner == "rules" && len(o.calls) == 0 && strings.contains(o.say, "Name the tab"), o.say)
	schema, grounded_no := false, false
	for tr in o.trace do if tr.stage == .Check && !tr.ok {
		if strings.contains(tr.detail, "schema") do schema = true
		if strings.contains(tr.detail, "grounded") || strings.contains(tr.detail, "exists") do grounded_no = true
	}
	testing.expect(t, schema && grounded_no, "first no tab, then words that name none")
}

@(test) test_fg_real_known_wrong :: proc(t: ^testing.T) {
	defer date_zone_override = nil
	// valid, said, and not what was asked: the check cannot see this; the person's eyes can
	o, plan := real_outcome("close the lofi tab")
	testing.expectf(t, o.planner == "FunctionGemma" && plan == "open_tab tab=lofi tab", "%s %q", o.planner, plan)
}

@(test) test_fg_run_on :: proc(t: ^testing.T) {
	// after a good call the model goes on: calls with and without the start mark, and a cut-off one
	calls, _ := fg_parse("<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call>call:show_downloads{}<end_function_call>call:change_palette{}<end_function_call>call:open_tab{tab:<escape> Odin Programming Language<escape>}<end_function_call>call:search_web{query:<escape>Iris<escape>}<end_function_call>call:recall{query:<")
	testing.expect(t, len(calls) == 1 && calls[0].tool == "open_url", "only the call that has a start mark")
	// with --special the response mark is there: it ends the plan, and what follows it is not read
	calls, _ = fg_parse("<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call><start_function_call>call:show_downloads{}<end_function_call><start_function_response>call:change_palette{}<end_function_call>")
	testing.expect_value(t, len(calls), 2)
	// one thing asked for: one call, whatever else the model wrote
	reply, _ := fg_read("open odin-lang.org", "<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call><start_function_call>call:show_downloads{}<end_function_call><start_function_response>")
	testing.expect_value(t, len(reply.calls), 1)
	reply, _ = fg_read("open odin-lang.org and show my downloads", "<start_function_call>call:open_url{url:<escape>odin-lang.org<escape>}<end_function_call><start_function_call>call:show_downloads{}<end_function_call><start_function_response>")
	testing.expect_value(t, len(reply.calls), 2)
}

@(test) test_fg_clauses_and_command :: proc(t: ^testing.T) {
	testing.expect_value(t, fg_clauses("open odin-lang.org"), 1)
	testing.expect_value(t, fg_clauses("Finish this tab and go to Work"), 2)
	testing.expect_value(t, fg_clauses("open a, and then close b then c"), 3)
	// what llama-completion is run with: no start of text (it adds one), no chat, the response mark as the end
	argv := fg_command("llama-completion", "m.gguf", "p", 96, {"-r", "<end_function_call>"})
	joined := strings.join(argv, " ", context.temp_allocator)
	testing.expect(t, strings.contains(joined, "-no-cnv") && strings.contains(joined, "--special -r <start_function_response>") && strings.has_suffix(joined, "-r <end_function_call>"), joined)
	testing.expect(t, !strings.contains(joined, "--log-disable"), "with the log off llama.cpp prints no answer either")
}

@(test) test_fg_exec_limits :: proc(t: ^testing.T) {
	// a run that ends by itself: its output
	out, ok, cut := fg_exec({"/bin/sh", "-c", "printf 'call:x{}'"})
	testing.expect(t, ok && !cut && string(out) == "call:x{}", string(out))
	// a run that fails: no output, not cut (the next program may be tried)
	_, ok, cut = fg_exec({"/bin/sh", "-c", "exit 3"})
	testing.expect(t, !ok && !cut)
	// a program that hangs is ended when its time is up, and the window is not held
	t0 := time.tick_now()
	_, ok, cut = fg_exec({"/bin/sh", "-c", "exec sleep 30"}, 300)
	ms := time.duration_milliseconds(time.tick_since(t0))
	testing.expectf(t, !ok && cut && ms < 5000, "a hung run: ok %v cut %v after %.0f ms", ok, cut, ms)
	// a program that writes on and on is ended at FG_MAX_OUT
	_, ok, cut = fg_exec({"/bin/sh", "-c", "exec yes call"}, 10_000)
	testing.expect(t, !ok && cut, "endless output is cut")
	// a sentence too long for the model is not given to it
	testing.expect(t, FG_MAX_SAY < FG_CONTEXT, "the longest sentence fits the context")
	argv := strings.join(fg_command("llama-completion", "m.gguf", "p"), " ", context.temp_allocator)
	testing.expect(t, strings.contains(argv, fmt.tprintf("-c %d", FG_CONTEXT)), argv)
}

@(test) test_fg_cache_prune :: proc(t: ^testing.T) {
	tmp := os.get_env("TMPDIR", context.temp_allocator)
	dir := join({len(tmp) > 0 ? tmp : "/tmp", fmt.tprintf("iris-fg-cache-%d", os.get_pid())}, context.temp_allocator)
	_ = os.make_directory_all(dir)
	defer os.remove_all(dir)
	for name in ([?]string{"0000000000000001.cache", "0000000000000002.cache", "keep.cache", "notes.txt"}) {
		_ = os.write_entire_file(join({dir, name}, context.temp_allocator), transmute([]byte)string("x"))
	}
	keep := join({dir, "keep.cache"}, context.temp_allocator)
	fg_cache_prune(dir, keep)
	testing.expect(t, os.exists(keep), "the cache in use is kept")
	testing.expect(t, os.exists(join({dir, "notes.txt"}, context.temp_allocator)), "only cache files are removed")
	testing.expect(t, !os.exists(join({dir, "0000000000000001.cache"}, context.temp_allocator)) && !os.exists(join({dir, "0000000000000002.cache"}, context.temp_allocator)), "old caches are removed")
}

@(test) test_grounded :: proc(t: ^testing.T) {
	cases := [?]struct{ c: Call, said: string, ok: bool }{
		{{"open_url", {{"url", "https://odin-lang.org"}}}, "open odin-lang.org", true},
		{{"open_url", {{"url", "https://odin-lang.org"}}}, "open", false},
		{{"search_web", {{"query", "best pizza in Lisbon"}}}, "google best pizza in lisbon", true},
		{{"search_web", {{"query", "search for mobile"}}}, "search for", false},
		{{"finish_tab", {}}, "finish this tab", true},
		{{"finish_tab", {}}, "finish the banana tab", false},
		{{"finish_tab", {{"tab", "banana"}}}, "finish the banana tab", true},
		{{"show_downloads", {}}, "show my downloads", true},
	}
	for k in cases {
		v := grounded(k.c, k.said)
		testing.expectf(t, v.ok == k.ok, "%s %v for %q: %v", k.c.tool, k.c.args, k.said, v)
	}
}
