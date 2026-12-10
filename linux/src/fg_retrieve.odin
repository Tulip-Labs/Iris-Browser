// Which tools and which examples to show the model for a sentence.
//
// A 270M model reads a short prompt better than a long one, and it is faster:
// of the 25 tools only the few that bear on the sentence are declared, and the
// examples shown are the nearest sentences of the TRAIN rows (fg_data.odin),
// each with the call it was answered by. "Nearest" is the cosine of two sparse
// vectors of hashed words and letter triples, idf weighted: it needs no model
// (the embedding model, embed.odin, is English only and is added only where the
// eval says it helps), it holds up against typos ("rleoad" shares most of its
// triples with "reload") and it is the same for Spanish and English.
//
// Cost: one pass over the ~550 train vectors per sentence (about 30 terms
// each): well under a millisecond. The index is built on first use.
package iris

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"

Fg_Vec :: struct {
	ids: []u32, // sorted
	w:   []f32,
}

Fg_Index :: struct {
	rows: []Fg_Row,
	vecs: []Fg_Vec,
	idf:  map[u32]f32,
	idf_max: f32,
}

Fg_Hit :: struct {
	row: int, // index into the index's rows
	sim: f32,
}

@(private="file") index_mutex: sync.Mutex
@(private="file") index_value: ^Fg_Index

@(private="file") term :: proc(prefix: byte, s: string) -> u32 {
	h := hash.fnv32a(transmute([]byte)s)
	return (h ~ u32(prefix) * 0x9e3779b1)
}

/// the terms of a sentence: its words (weight 1) and the letter triples of each word, with its ends marked (0.5)
@(private="file") terms_of :: proc(text: string, ids: ^[dynamic]u32, ws: ^[dynamic]f32) {
	for w in fg_words(fg_fold(text)) {
		append(ids, term('w', w))
		append(ws, 1.0)
		padded := strings.concatenate({"^", w, "$"}, context.temp_allocator)
		if len(padded) >= 4 {
			for i in 0 ..= len(padded) - 3 {
				append(ids, term('t', padded[i:i + 3]))
				append(ws, 0.5)
			}
		}
	}
}

@(private="file") build_vec :: proc(text: string, idx: ^Fg_Index) -> Fg_Vec {
	ids := make([dynamic]u32, context.temp_allocator)
	ws := make([dynamic]f32, context.temp_allocator)
	terms_of(text, &ids, &ws)
	sum := make(map[u32]f32, allocator = context.temp_allocator)
	for id, i in ids do sum[id] += ws[i]
	keys := make([dynamic]u32, context.temp_allocator)
	for k in sum do append(&keys, k)
	slice.sort(keys[:])
	v := Fg_Vec{ids = make([]u32, len(keys)), w = make([]f32, len(keys))}
	norm: f32 = 0
	for k, i in keys {
		weight := sum[k]
		if idx != nil {
			f, known := idx.idf[k]
			weight *= known ? f : idx.idf_max
		}
		v.ids[i], v.w[i] = k, weight
		norm += weight * weight
	}
	if norm > 0 {
		inv := 1.0 / math.sqrt(norm)
		for &x in v.w do x *= inv
	}
	return v
}

@(private="file") dot :: proc(a, b: Fg_Vec) -> f32 {
	i, j := 0, 0
	s: f32 = 0
	for i < len(a.ids) && j < len(b.ids) {
		switch {
		case a.ids[i] == b.ids[j]:
			s += a.w[i] * b.w[j]
			i += 1
			j += 1
		case a.ids[i] < b.ids[j]: i += 1
		case: j += 1
		}
	}
	return s
}

/// the index of the train rows, built the first time it is asked for
fg_index :: proc() -> ^Fg_Index {
	sync.mutex_lock(&index_mutex)
	defer sync.mutex_unlock(&index_mutex)
	if index_value != nil do return index_value
	// kept for good: on the heap, not in the allocator of whichever test or thread asked first
	context.allocator = runtime.heap_allocator()
	idx := new(Fg_Index)
	// the rows of the whole file are parsed once and kept for good; the train ones are the index
	rows := make([dynamic]Fg_Row)
	for r in fg_rows_all() do if r.split == "train" do append(&rows, r)
	idx.rows = rows[:]
	// document frequencies
	df := make(map[u32]int, allocator = context.temp_allocator)
	for r in idx.rows {
		ids := make([dynamic]u32, context.temp_allocator)
		ws := make([dynamic]f32, context.temp_allocator)
		terms_of(r.text, &ids, &ws)
		slice.sort(ids[:])
		last := u32(0)
		for id, i in ids {
			if i > 0 && id == last do continue
			last = id
			df[id] += 1
		}
	}
	n := f32(len(idx.rows))
	idx.idf = make(map[u32]f32)
	for k, c in df do idx.idf[k] = math.ln((n + 1) / (f32(c) + 1)) + 1
	idx.idf_max = math.ln(n + 1) + 1
	idx.vecs = make([]Fg_Vec, len(idx.rows))
	for r, i in idx.rows do idx.vecs[i] = build_vec(r.text, idx)
	index_value = idx
	return idx
}

/// the train rows nearest to the sentence, best first; the rows of exclude_group (a development row's own) are not among them
fg_neighbors :: proc(text: string, k: int, exclude_group := "") -> []Fg_Hit {
	idx := fg_index()
	q := build_vec(text, idx)
	hits := make([dynamic]Fg_Hit, context.temp_allocator)
	for v, i in idx.vecs {
		if len(exclude_group) > 0 && idx.rows[i].group == exclude_group do continue
		s := dot(q, v)
		if s > 0.05 do append(&hits, Fg_Hit{i, s})
	}
	slice.sort_by(hits[:], proc(a, b: Fg_Hit) -> bool { return a.sim > b.sim })
	if len(hits) > k do resize(&hits, k)
	return hits[:]
}

// words that point at a tool, in both languages: a small prior beside the neighbours' votes
@(private="file") Tool_Word :: struct { tool: string, words: []string }
@(private="file") TOOL_WORDS := [?]Tool_Word{
	{"open_url", {"open", "visit", "abre", "abrir", "entra", "visita", "navigate"}},
	{"search_web", {"search", "google", "busca", "buscar", "look", "investiga"}},
	{"search_youtube", {"youtube", "play", "watch", "videos", "pon", "ponme", "reproduce", "musica", "music"}},
	{"open_tab", {"tab", "pestana", "resume", "switch", "vuelve"}},
	{"finish_tab", {"close", "finish", "done", "kill", "cierra", "termina", "tab", "pestana"}},
	{"close_all_tabs", {"all", "every", "todas", "todo", "tabs", "pestanas"}},
	{"new_tab", {"new", "nueva", "nuevo", "tab", "pestana", "blank"}},
	{"new_private_tab", {"private", "incognito", "privada", "privado"}},
	{"reopen_tab", {"reopen", "reabre", "restore", "undo", "recupera", "closed", "cerrada"}},
	{"new_space", {"space", "espacio", "create", "crea", "new", "nuevo"}},
	{"switch_space", {"space", "espacio", "switch", "cambia", "ve"}},
	{"recall", {"remember", "yesterday", "ayer", "read", "lei", "vi", "saw", "semana", "week", "did"}},
	{"show_downloads", {"download", "downloads", "descargas", "descargue", "descargado", "downloaded"}},
	{"change_palette", {"palette", "paleta", "colors", "colours", "colores"}},
	{"set_theme", {"dark", "light", "oscuro", "claro", "theme", "tema", "modo", "mode", "night", "noche"}},
	{"set_zoom", {"zoom", "bigger", "smaller", "letra", "agranda", "larger", "aumenta", "acerca"}},
	{"toggle_mute", {"mute", "silencia", "sonido", "sound", "audio", "unmute", "volume", "volumen"}},
	{"go_back", {"back", "atras", "previous", "anterior", "volver"}},
	{"go_forward", {"forward", "adelante", "next", "siguiente", "avanza"}},
	{"reload_page", {"reload", "refresh", "recarga", "actualiza", "refresca"}},
	{"read_page", {"reader", "summarize", "resume", "lectura", "simplify", "read", "lee"}},
	{"find_in_page", {"find", "ctrl", "encuentra", "page", "pagina", "palabra", "word"}},
	{"save_page", {"bookmark", "save", "guarda", "favoritos", "remember", "recuerda"}},
	{"set_shields", {"shields", "shield", "escudos", "escudo", "ads", "anuncios", "blocker"}},
	{"clear_data", {"clear", "history", "historial", "cookies", "borra", "delete", "forget", "wipe", "erase", "limpia", "datos"}},
}

/// the tools to declare for a sentence: the best n by the neighbours' votes and the words, in the table's order
fg_pick_tools :: proc(text: string, hits: []Fg_Hit, n: int) -> []string {
	idx := fg_index()
	score := make(map[string]f32, allocator = context.temp_allocator)
	for h, rank in hits {
		if rank >= 8 do break
		for c in idx.rows[h.row].want do score[c.tool] += h.sim * h.sim
	}
	words := fg_words(fg_fold(text))
	for tw in TOOL_WORDS {
		for kw in tw.words {
			for w in words do if w == kw || len(w) >= 5 && len(kw) >= 5 && fg_one_slip(w, kw) {
				score[tw.tool] += 0.08
				break
			}
		}
	}
	order := make([dynamic]string, context.temp_allocator)
	for t in TOOLS do append(&order, t.name)
	// by score, ties in the table's order
	pairs := make([dynamic]Tool_Score, context.temp_allocator)
	for name, i in order do append(&pairs, Tool_Score{name, score[name], i})
	slice.sort_by(pairs[:], proc(a, b: Tool_Score) -> bool {
		if a.score != b.score do return a.score > b.score
		return a.at < b.at
	})
	chosen := make([dynamic]string, context.temp_allocator)
	for p in pairs {
		if len(chosen) >= n || p.score <= 0 do break
		append(&chosen, p.name)
	}
	// the table's order, so the same set always reads the same
	out := make([dynamic]string, context.temp_allocator)
	for t in TOOLS do for c in chosen do if c == t.name do append(&out, c)
	return out[:]
}

@(private="file") Tool_Score :: struct { name: string, score: f32, at: int }

/// the examples to show: the nearest sentences, one per group, the nearest LAST (next to the sentence)
fg_pick_shots :: proc(hits: []Fg_Hit, k: int) -> []int {
	idx := fg_index()
	groups := make(map[string]bool, allocator = context.temp_allocator)
	picked := make([dynamic]int, context.temp_allocator)
	for h in hits {
		if len(picked) >= k do break
		g := idx.rows[h.row].group
		if groups[g] do continue
		groups[g] = true
		append(&picked, h.row)
	}
	slice.reverse(picked[:])
	return picked[:]
}

// ---------------------------------------------------------------- tests

@(test) test_fg_retrieval_typo :: proc(t: ^testing.T) {
	h := fg_neighbors("rleoad the page", 3)
	testing.expect(t, len(h) > 0, "something is near")
	if len(h) > 0 {
		r := fg_index().rows[h[0].row]
		testing.expectf(t, len(r.want) == 1 && r.want[0].tool == "reload_page", "nearest to a typo: %q wants %v", r.text, r.want)
	}
	tools := fg_pick_tools("bajale el zoom", fg_neighbors("bajale el zoom", 8), 5)
	found := false
	for n in tools do if n == "set_zoom" do found = true
	testing.expectf(t, found, "zoom is among %v", tools)
}

/// how often the right tool is among the n declared, on the development rows (train rows kept out of their own examples)
@(test) test_fg_retrieval_recall_on_dev :: proc(t: ^testing.T) {
	idx := fg_index()
	total, hit1, hit5, shots_ok, n_rows := 0, 0, 0, 0, 0
	for r, i in idx.rows {
		if !fg_is_dev(i) || len(r.want) == 0 do continue
		n_rows += 1
		hits := fg_neighbors(r.text, 12, r.group)
		picked := fg_pick_tools(r.text, hits, 5)
		for c in r.want {
			total += 1
			for p, k in picked do if p == c.tool {
				hit5 += 1
				if k == 0 do hit1 += 1
				break
			}
		}
		if len(hits) > 0 {
			top := idx.rows[hits[0].row]
			if len(top.want) > 0 && top.want[0].tool == r.want[0].tool do shots_ok += 1
		}
	}
	// the numbers are printed so a change to the index can be read in the log
	fmt.printfln("FG|RETRIEVAL|dev rows %d, wanted calls %d: tool in top5 %d (%.1f%%), nearest example has the tool %d of %d (%.1f%%)", n_rows, total, hit5, 100 * f32(hit5) / f32(total), shots_ok, n_rows, 100 * f32(shots_ok) / f32(n_rows))
	testing.expectf(t, f32(hit5) / f32(total) >= 0.90, "tool recall at 5 fell to %.1f%%", 100 * f32(hit5) / f32(total))
}
