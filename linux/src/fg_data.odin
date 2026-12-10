// The sentences the planner is measured on, and shown from: linux/testdata/fg_eval.jsonl,
// one case a line (the id, the split, the language, the world it is asked in,
// the sentence, and the calls it should make). Built into Iris, so the
// TRAIN rows can be shown to the model as examples (fg_retrieve.odin); the
// TEST rows are read by the eval runner only and are never an example, a
// rule's source or a prompt's: the product code asks fg_rows for "train".
package iris

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import "core:sync"
import "core:testing"

Fg_Row :: struct {
	id, split, group, lang, text: string,
	world: int,
	want:  []Call,
	tags:  []string,
}

@(private="file") FG_DATA := #load("../testdata/fg_eval.jsonl", string)

@(private="file") rows_all: []Fg_Row
@(private="file") rows_mutex: sync.Mutex

/// every case in the file, parsed once and kept for good (on the heap: not a test's to track)
fg_rows_all :: proc() -> []Fg_Row {
	sync.mutex_lock(&rows_mutex)
	defer sync.mutex_unlock(&rows_mutex)
	if rows_all != nil do return rows_all
	rows_all = fg_parse_rows(FG_DATA, runtime.heap_allocator())
	return rows_all
}

/// the cases of one split ("train", "test"); the text is the file's own
fg_rows :: proc(split: string, allocator := context.temp_allocator) -> []Fg_Row {
	out := make([dynamic]Fg_Row, allocator)
	for r in fg_rows_all() do if r.split == split do append(&out, r)
	return out[:]
}

/// a development row: one train row in four, kept out of the examples that are
/// shown for it (the others of its group too), so it can be measured on
fg_is_dev :: proc(index: int) -> bool { return index % 4 == 0 }

fg_parse_rows :: proc(data: string, allocator := context.allocator) -> []Fg_Row {
	out := make([dynamic]Fg_Row, allocator)
	s := data
	for line in strings.split_lines_iterator(&s) {
		if len(strings.trim_space(line)) == 0 do continue
		v, err := json.parse(transmute([]u8)line, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
		if err != nil do continue
		obj, is_obj := v.(json.Object)
		if !is_obj do continue
		str :: proc(o: json.Object, k: string, a: runtime.Allocator) -> string {
			if x, ok := o[k]; ok do if s, is_s := x.(json.String); is_s do return strings.clone(string(s), a)
			return ""
		}
		r := Fg_Row{id = str(obj, "id", allocator), split = str(obj, "split", allocator), group = str(obj, "group", allocator), lang = str(obj, "lang", allocator), text = str(obj, "text", allocator)}
		// a whole number comes back as an Integer, not a Float (it was read as a Float only, so every row was in world 0)
		if x, ok := obj["world"]; ok {
			#partial switch n in x {
			case json.Integer: r.world = int(n)
			case json.Float: r.world = int(n)
			}
		}
		calls := make([dynamic]Call, allocator)
		if x, ok := obj["want"]; ok do if arr, is_a := x.(json.Array); is_a do for item in arr {
			co, is_c := item.(json.Object)
			if !is_c do continue
			c := Call{tool = str(co, "tool", allocator)}
			args := make([dynamic]Arg, allocator)
			if ax, has := co["args"]; has do if ao, is_ao := ax.(json.Object); is_ao do for k, av in ao {
				if sv, is_s := av.(json.String); is_s do append(&args, Arg{strings.clone(k, allocator), strings.clone(string(sv), allocator)})
			}
			c.args = args[:]
			append(&calls, c)
		}
		r.want = calls[:]
		tags := make([dynamic]string, allocator)
		if x, ok := obj["tags"]; ok do if arr, is_a := x.(json.Array); is_a do for item in arr do if sv, is_s := item.(json.String); is_s do append(&tags, strings.clone(string(sv), allocator))
		r.tags = tags[:]
		append(&out, r)
	}
	return out[:]
}

/// the world a row is asked in: 0 the usual, 1 none open, 2 Spanish names
fg_world :: proc(kind: int) -> World {
	NOW :: i64(1796133900) // 2026-12-01 14:05 UTC
	DAY :: i64(86400)
	switch kind {
	case 1:
		spaces := make([]W_Space, 2, context.temp_allocator)
		spaces[0], spaces[1] = {id = "", name = "Home"}, {id = "w", name = "Work"}
		return World{spaces = spaces, now = NOW}
	case 2:
		spaces := make([]W_Space, 3, context.temp_allocator)
		spaces[0], spaces[1], spaces[2] = {id = "", name = "Home"}, {id = "t", name = "Trabajo"}, {id = "u", name = "Universidad"}
		tabs := make([]W_Tab, 4, context.temp_allocator)
		tabs[0] = {id = 1, title = "Receta de arepas de choclo - Cocina Colombiana", host = "recetasgratis.net", url = "https://recetasgratis.net/arepas", state = .Resting, seen = NOW - 7200}
		tabs[1] = {id = 2, title = "Bandeja de entrada - Gmail", host = "mail.google.com", url = "https://mail.google.com/", state = .Live, current = true, seen = NOW - 60}
		tabs[2] = {id = 3, title = "El Tiempo - Noticias de Colombia", host = "eltiempo.com", url = "https://eltiempo.com/", state = .Resting, seen = NOW - 3600}
		tabs[3] = {id = 4, title = "GitHub - tulip-labs/iris-browser", host = "github.com", url = "https://github.com/tulip-labs/iris-browser", state = .Resting, site = .Reference, seen = NOW - 5400}
		return World{tabs = tabs, spaces = spaces, now = NOW, cur_tab = 2}
	}
	spaces := make([]W_Space, 2, context.temp_allocator)
	spaces[0], spaces[1] = {id = "", name = "Home"}, {id = "w", name = "Work"}
	tabs := make([]W_Tab, 3, context.temp_allocator)
	tabs[0] = {id = 1, title = "Odin Programming Language", host = "odin-lang.org", url = "https://odin-lang.org/", state = .Live, site = .Reference, current = true, seen = NOW - 60}
	tabs[1] = {id = 2, title = "lofi beats - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=1", state = .Resting, site = .Video, seen = NOW - 3600}
	tabs[2] = {id = 3, title = "Rust talk - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=2", state = .Resting, site = .Video, seen = NOW - 7200}
	return World{tabs = tabs, spaces = spaces, now = NOW, cur_tab = 1}
}

@(test) test_fg_data :: proc(t: ^testing.T) {
	train, test_rows := fg_rows("train"), fg_rows("test")
	testing.expectf(t, len(train) + len(test_rows) >= 200, "%d cases", len(train) + len(test_rows))
	testing.expectf(t, len(test_rows) >= 80, "%d test cases", len(test_rows))
	es, en := 0, 0
	for r in test_rows {
		if r.lang == "es" do es += 1
		if r.lang == "en" do en += 1
		testing.expect(t, !strings.contains(r.text, "\u2014"), "no em-dash")
	}
	// the worlds are read (a row of world 2 was once asked in world 0)
	w1, w2 := 0, 0
	for r in train do if r.world == 2 do w2 += 1
	for r in test_rows do if r.world == 2 do w2 += 1
	for r in train do if r.world == 1 do w1 += 1
	testing.expectf(t, w2 >= 50, "%d rows of world 2", w2)
	_ = w1
	testing.expect(t, es * 100 / len(test_rows) >= 40 && en * 100 / len(test_rows) >= 40, "about half Spanish, half English")
	// no sentence is in both splits (the test is not an example)
	seen := make(map[string]bool, allocator = context.temp_allocator)
	for r in train do seen[strings.to_lower(r.text, context.temp_allocator)] = true
	for r in test_rows do testing.expectf(t, !seen[strings.to_lower(r.text, context.temp_allocator)], "%q is in both splits", r.text)
	// every wanted call is of a tool in the table, with its parameters
	for r in train {
		for c in r.want {
			def, ok := tool_by_name(c.tool)
			testing.expectf(t, ok, "%s: no tool %s", r.id, c.tool)
			if ok do for a in c.args {
				known := false
				for p in def.params do if p.name == a.key do known = true
				testing.expectf(t, known, "%s: %s has no %s", r.id, c.tool, a.key)
			}
		}
	}
}
