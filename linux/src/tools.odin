// The tools the assistant can call, as data: a name, what it does, its
// parameters, and what kind of effect it has. The same table is shown to the
// model (fgemma.odin writes it as FunctionGemma declarations), checks every
// call (a known tool, its arguments present and well formed), and runs it
// (tools_exec.odin). Whatever plans (a model or the rules) can only say what
// is in this table.
//
// check_call applies the rules over the World (world.odin): a call must name
// things that exist, say what it will do to them, and not contradict itself
// or the calls before it. A rejected call comes back with the rule and a
// reason the planner can use to try again.
package iris

import "core:fmt"
import "core:strings"
import "core:testing"

Arg :: struct { key, val: string }

Call :: struct {
	tool: string,
	args: []Arg,
}

call_arg :: proc(c: Call, key: string) -> string {
	for a in c.args do if a.key == key do return a.val
	return ""
}

Param_Kind :: enum u8 { Text, Url, Tab, Space, Name, Choice }

Param :: struct {
	name:     string,
	kind:     Param_Kind,
	desc:     string,
	required: bool,
}

/// what a tool does to the world: read only, go somewhere, make something, end something, change a setting
Effect :: enum u8 { Read, Navigate, Create, Destroy, Setting }

Tool_Def :: struct {
	name:   string,
	desc:   string,
	params: []Param,
	effect: Effect,
	icon:   Icon,
	title:  string, // the step's name in the chat
}

TOOLS := [?]Tool_Def{
	{"open_url", "Open a website. Use when the user gives an address like odin-lang.org, or says open, go to or visit.", {{"url", .Url, "The address, like odin-lang.org", true}}, .Navigate, .Globe, "Open the page"},
	{"search_web", "Search the web. Use when the user wants to search for or look up a topic.", {{"query", .Text, "What to search for", true}}, .Navigate, .Search, "Search the web"},
	{"search_youtube", "Search YouTube. Use when the user wants videos or music, or says play or watch.", {{"query", .Text, "What to search for", true}}, .Navigate, .Play, "Search YouTube"},
	{"open_tab", "Switch back to a tab that is already open. Use for go back to, resume or switch to a tab.", {{"tab", .Tab, "Which tab: its title, site or number", true}}, .Navigate, .Globe, "Resume the tab"},
	{"finish_tab", "Close a tab for good. Use when the user says finish, close or done with a tab.", {{"tab", .Tab, "Which tab: its title, site or number; this tab if none", false}}, .Destroy, .Close, "Finish the tab"},
	{"new_space", "Make a new space, a named group of tabs. Use when the user says new space or make a space.", {{"name", .Name, "The space's name", true}}, .Create, .Plus, "Make the space"},
	{"switch_space", "Go to a space that exists. Use when the user says go to or switch to a space.", {{"space", .Space, "The space's name", true}}, .Navigate, .Globe, "Go to the space"},
	{"recall", "Find what the user did or saw before, by topic and by when. Use for questions like what did I read, where did I see.", {{"query", .Text, "What to look for, with when if said (yesterday, last week)", true}}, .Read, .Search, "Look it up"},
	{"show_downloads", "Show the downloaded files. Use for downloads.", {}, .Read, .Download, "Show downloads"},
	{"change_palette", "Change the colour theme of Iris. Use for colors, theme or palette.", {}, .Setting, .Eye, "Change the colours"},
	{"close_all_tabs", "Close every open tab. Use when the user says close all tabs.", {}, .Destroy, .Trash, "Finish every tab"},
	{"new_tab", "Open a new empty tab.", {}, .Create, .Plus, "Open a new tab"},
	{"new_private_tab", "Open a new private tab, which keeps nothing.", {}, .Create, .Mask, "Open a private tab"},
	{"reopen_tab", "Bring back the tab that was closed last.", {}, .Create, .History, "Bring the tab back"},
	{"set_theme", "Make Iris dark or light.", {{"mode", .Choice, "dark or light", true}}, .Setting, .Eye, "Set the theme"},
	{"set_zoom", "Zoom the page in, out, or back to its normal size.", {{"direction", .Choice, "in, out or reset", true}}, .Setting, .Search, "Zoom the page"},
	{"toggle_mute", "Mute or unmute the sound of the tab in front.", {}, .Setting, .Speaker_Off, "Mute the tab"},
	{"go_back", "Go back one page in the tab in front.", {}, .Navigate, .Back, "Go back"},
	{"go_forward", "Go forward one page in the tab in front.", {}, .Navigate, .Forward, "Go forward"},
	{"reload_page", "Reload the page in front.", {}, .Navigate, .Reload, "Reload the page"},
	{"read_page", "Show the page in front in the clean reader view. Use to read or summarize the page.", {}, .Navigate, .Reader, "Open the reader"},
	{"find_in_page", "Find a word or phrase on the page in front.", {{"text", .Text, "The word or phrase to find", true}}, .Read, .Search, "Find on the page"},
	{"save_page", "Remember the page in front, like a bookmark, so it can be recalled later.", {}, .Create, .Bookmark, "Remember the page"},
	{"set_shields", "Turn Shields, the ad and tracker blocker, on or off for the site in front.", {{"state", .Choice, "on or off", true}}, .Setting, .Shield, "Set Shields"},
	{"clear_data", "Forget the browsing data: closed tabs, the privacy report and site data.", {}, .Destroy, .Trash, "Forget my data"},
}

/// the tools Iris had before the model planner learned the rest: the first
/// ten of the table (the baseline of the eval runs the model with only these)
FG_TOOLS_V1 :: 10

/// the values a Choice parameter may have
param_options :: proc(tool, param: string) -> []string {
	@(static) dark_light := [?]string{"dark", "light"}
	@(static) zoom := [?]string{"in", "out", "reset"}
	@(static) on_off := [?]string{"on", "off"}
	switch {
	case tool == "set_theme" && param == "mode": return dark_light[:]
	case tool == "set_zoom" && param == "direction": return zoom[:]
	case tool == "set_shields" && param == "state": return on_off[:]
	}
	return nil
}

/// a tool that is never run on a guess: the person is asked first, always
tool_confirms :: proc(name: string) -> bool {
	return name == "close_all_tabs" || name == "clear_data"
}

tool_by_name :: proc(name: string) -> (^Tool_Def, bool) {
	for &t in TOOLS do if t.name == name do return &t, true
	return nil, false
}

// ---------------------------------------------------------------- the rules

Verdict :: struct {
	ok:   bool,
	rule: string, // which rule said no: "schema", "exists", "url", "unique", "clear", "grounded"
	why:  string, // in words the user and the planner can use
}

pass :: Verdict{ok = true}

@(private="file") no :: proc(rule, why: string) -> Verdict { return {false, rule, why} }

/// the address is something Iris may open: a web address, never one of the engine's own pages
url_openable :: proc(u: string) -> bool {
	if !url_plausible(u) do return false
	if internal_url(u) do return false
	return strings.has_prefix(u, "http://") || strings.has_prefix(u, "https://")
}

/// is what the call carries what the person said? A small model fills in
/// what was not asked (the example from the tool's own description, a word of
/// its own) and an argument left out where the person named a tab: the plan
/// that results is well formed and wrong. Each word of an argument must be in
/// the request, and a call that finishes a tab with none named needs the
/// request to mean the one in front (this, current, it).
grounded :: proc(c: Call, said0: string) -> Verdict {
	said := fg_fold(said0)
	said_words := fg_words(said)
	def, known := tool_by_name(c.tool)
	if !known do return pass
	for p in def.params {
		// a choice (in, out, dark, on) is the model's reading of the request, not a word the person said
		if p.kind == .Choice do continue
		val := fg_fold(strings.trim_space(call_arg(c, p.name)))
		if len(val) == 0 do continue
		if p.kind == .Url {
			u := strings.trim_prefix(strings.trim_prefix(val, "https://"), "http://")
			u = strings.trim_suffix(strings.trim_prefix(u, "www."), "/")
			if !strings.contains(said, u) {
				// a slip of the person's own ("youtbe.com") is not the model's invention
				near := false
				for w in said_words do if len(w) >= 5 && fg_one_slip(w, u) do near = true
				if !near do return no("grounded", fmt.tprintf("The request does not say %q.", val))
			}
			continue
		}
		for word in fg_words(val) {
			if len(word) < 2 || strings.contains(said, word) do continue
			near := false
			for sw in said_words do if len(word) >= 4 && fg_one_slip(sw, word) do near = true
			if !near do return no("grounded", fmt.tprintf("The request does not say %q.", word))
		}
	}
	if c.tool == "finish_tab" && len(strings.trim_space(call_arg(c, "tab"))) == 0 {
		this := false
		for w in said_words {
			switch w {
			case "this", "current", "it", "here", "that", "esta", "este", "actual", "esa", "ese", "ella", "ciérrala", "cierrala", "la":
				this = true
			}
		}
		if !this do return no("clear", "Which tab? The request names one, and the call finishes the one in front.")
	}
	return pass
}

/// one call against the schema, then against the world as it is, then (when
/// the request is given) against what was said
check_call :: proc(w: ^World, c: Call, said := "") -> Verdict {
	def, known := tool_by_name(c.tool)
	if !known do return no("schema", fmt.tprintf("There is no tool called %s.", c.tool))
	// the schema: every argument is a parameter of the tool, every required one is there, none empty
	for a in c.args {
		found := false
		for p in def.params do if p.name == a.key do found = true
		if !found do return no("schema", fmt.tprintf("%s has no parameter %s.", c.tool, a.key))
	}
	for p in def.params {
		v := strings.trim_space(call_arg(c, p.name))
		if p.required && len(v) == 0 do return no("schema", fmt.tprintf("%s needs %s: %s.", c.tool, p.name, p.desc))
		if len(v) > 2000 do return no("schema", fmt.tprintf("%s is too long.", p.name))
		if p.kind == .Choice && len(v) > 0 {
			ok := false
			for o in param_options(c.tool, p.name) do if strings.equal_fold(o, v) do ok = true
			if !ok do return no("schema", fmt.tprintf("%s must be one of: %s.", p.name, strings.join(param_options(c.tool, p.name), ", ", context.temp_allocator)))
		}
	}
	switch c.tool {
	case "open_url":
		u := call_arg(c, "url")
		if !url_openable(u) do return no("url", fmt.tprintf("%s is not an address Iris can open: it needs to be a web address.", u))
	case "open_tab":
		_, how, others := resolve_tab(w, call_arg(c, "tab"))
		switch how {
		case .None: return no("exists", fmt.tprintf("No open tab matches %q.", call_arg(c, "tab")))
		case .Ambiguous: return no("clear", fmt.tprintf("%q fits %d tabs; say which.", call_arg(c, "tab"), len(others)))
		case .Found:
		}
	case "finish_tab":
		ref := call_arg(c, "tab")
		lr := strings.to_lower(strings.trim_space(ref), context.temp_allocator)
		if lr == "all" || lr == "every" || lr == "everything" || lr == "all tabs" || lr == "all of them" {
			return no("clear", "Finishing many tabs at once is not something I do on a guess. Name the tab.")
		}
		id, how, others := resolve_tab(w, ref)
		switch how {
		case .None: return no("exists", len(ref) == 0 ? "There is no tab in front to finish." : fmt.tprintf("No open tab matches %q.", ref))
		case .Ambiguous: return no("clear", fmt.tprintf("%q fits %d tabs; say which.", ref, len(others)))
		case .Found:
			if t, ok := world_tab(w, id); ok && t.state == .Start do return no("exists", "That is the start page, not a tab with a page.")
		}
	case "close_all_tabs":
		any_tab := false
		for t in w.tabs do if t.state != .Start do any_tab = true
		if !any_tab do return no("exists", "There is no tab to finish.")
	case "go_back", "go_forward", "reload_page", "read_page", "find_in_page", "save_page", "toggle_mute", "set_zoom", "set_shields":
		// these act on the page in front
		front, ok := world_tab(w, w.cur_tab)
		if !ok || front.state == .Start do return no("exists", "There is no page in front to do that to.")
	case "new_space":
		name := strings.trim_space(call_arg(c, "name"))
		if len(name) > 40 do return no("schema", "A space's name is at most 40 characters.")
		if s, ok := world_space_named(w, name); ok do return no("unique", fmt.tprintf("A space called %s already exists.", s.name))
	case "switch_space":
		_, how := resolve_space(w, call_arg(c, "space"))
		switch how {
		case .None: return no("exists", fmt.tprintf("There is no space called %q.", call_arg(c, "space")))
		case .Ambiguous: return no("clear", fmt.tprintf("%q fits more than one space; say which.", call_arg(c, "space")))
		case .Found:
		}
	}
	if len(said) > 0 do return grounded(c, said)
	return pass
}

/// the most calls one plan may make
MAX_CALLS :: 8

/// a whole plan: each call is checked against the world as the calls before
/// it leave it (a space made first can be switched to; a tab finished cannot
/// be resumed). Returns the first failure and the number of the call.
check_plan :: proc(w: ^World, calls: []Call, said := "") -> (v: Verdict, at: int) {
	// a sentence asks for a few things; hundreds of tabs at once is never meant
	if len(calls) > MAX_CALLS do return no("steps", fmt.tprintf("That is more than %d things at once. Ask for fewer.", MAX_CALLS)), MAX_CALLS
	sim := w^ // the plan runs on a copy; slices are replaced, never written through
	for c, i in calls {
		if v := check_call(&sim, c, said); !v.ok do return v, i
		world_apply(&sim, c)
	}
	return pass, -1
}

// ---------------------------------------------------------------- tests

@(test) test_check_call :: proc(t: ^testing.T) {
	tabs := []W_Tab{
		{id = 1, title = "Odin", host = "odin-lang.org", state = .Live, current = true},
		{id = 2, title = "lofi - YouTube", host = "youtube.com", state = .Resting, site = .Video},
	}
	w := World{tabs = tabs, spaces = {{id = "", name = "Home"}, {id = "w", name = "Work"}}, cur_tab = 1}
	cases := [?]struct{ c: Call, ok: bool, rule: string }{
		{{"open_url", {{"url", "https://odin-lang.org"}}}, true, ""},
		{{"open_url", {{"url", "javascript:alert(1)"}}}, false, "url"},
		{{"open_url", {{"url", "chrome://settings"}}}, false, "url"},
		{{"open_url", {}}, false, "schema"},
		{{"open_url", {{"url", "https://a.b"}, {"speed", "fast"}}}, false, "schema"},
		{{"fly_to_moon", {}}, false, "schema"},
		{{"search_web", {{"query", "  "}}}, false, "schema"},
		{{"finish_tab", {{"tab", "odin"}}}, true, ""},
		{{"finish_tab", {}}, true, ""},
		{{"finish_tab", {{"tab", "all"}}}, false, "clear"},
		{{"finish_tab", {{"tab", "banana"}}}, false, "exists"},
		{{"open_tab", {{"tab", "lofi"}}}, true, ""},
		{{"new_space", {{"name", "Work"}}}, false, "unique"},
		{{"new_space", {{"name", "Trip"}}}, true, ""},
		{{"switch_space", {{"space", "work"}}}, true, ""},
		{{"switch_space", {{"space", "holiday"}}}, false, "exists"},
		{{"show_downloads", {}}, true, ""},
	}
	for k in cases {
		v := check_call(&w, k.c)
		testing.expectf(t, v.ok == k.ok && (k.ok || v.rule == k.rule), "%s %v: got ok=%v rule=%s (%s)", k.c.tool, k.c.args, v.ok, v.rule, v.why)
	}
}

@(test) test_check_plan :: proc(t: ^testing.T) {
	tabs := []W_Tab{{id = 1, title = "Odin", host = "odin-lang.org", state = .Live, current = true}}
	w := World{tabs = tabs, spaces = {{id = "", name = "Home"}}, cur_tab = 1}
	// a space made first can be gone to
	v, at := check_plan(&w, {{"new_space", {{"name", "Trip"}}}, {"switch_space", {{"space", "trip"}}}})
	testing.expect(t, v.ok, v.why)
	// the same, in the wrong order, cannot
	v, at = check_plan(&w, {{"switch_space", {{"space", "trip"}}}, {"new_space", {{"name", "Trip"}}}})
	testing.expect(t, !v.ok && at == 0 && v.rule == "exists")
	// a tab finished cannot be finished again
	v, at = check_plan(&w, {{"finish_tab", {{"tab", "odin"}}}, {"finish_tab", {{"tab", "odin"}}}})
	testing.expect(t, !v.ok && at == 1, "the second finish has nothing to finish")
	// the world itself was not changed by checking
	testing.expect_value(t, len(w.tabs), 1)
	testing.expect_value(t, len(w.spaces), 1)
}
