// Retrieval: what the user did or saw before, found again by topic and by when.
//
// The sources are the chats (every message, with its date) and the tabs
// (title, site, class of site, when last in front). A query goes through four
// steps, each of which can be read and tested alone:
//
//   1. when:     "yesterday", "last week", "on monday", "3 days ago" become a
//                window of calendar days, and are taken out of the words
//   2. expand:   a class word ("video") also asks for its kin ("youtube")
//                (the ontology, world.odin)
//   3. rank:     BM25 over the words; and, when an embedder is installed
//                (embed.odin), a second ranking by meaning, joined to the first
//                by reciprocal rank fusion
//   4. ground:   one hit per chat or tab, each with the words that matched and
//                the date, so an answer can say where it came from
//
// Privacy is an axiom, not a filter bolted on after: nothing from a private
// space is indexed unless the conversation is in that space.
package iris

import "core:fmt"
import "core:math"
import "core:slice"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

Doc_Kind :: enum u8 { Chat, Tab }

Doc :: struct {
	kind:  Doc_Kind,
	text:  string, // what is searched
	title: string, // what is shown
	at:    i64,
	space: string,
	chat:  int, // index in chats.chats (Chat)
	chat_id: i64, // the chat's id in the library (Chat): its vectors are kept under it
	tab:   int, // tab id (Tab)
	url:   string, // the page, for a tab or a result card
}

Recall_Hit :: struct {
	doc:   Doc,
	score: f32,
	why:   string, // the words that matched, or "close in meaning"
}

/// a window of calendar days (ordinals, see dates.odin), if the query had one
When :: struct {
	from, to: int,
	label:    string,
	ok:       bool,
}

/// installed when a model for meaning is loaded (embed.odin); nil otherwise
Embedder :: struct {
	name:  string,
	dim:   int,
	embed: proc(text: string, out: []f32) -> bool,
}
embedder: Maybe(Embedder)

// ---------------------------------------------------------------- words

@(private="file") STOP := [?]string{"a", "an", "the", "of", "to", "in", "on", "at", "and", "or", "for", "with", "my", "me", "i", "it", "is", "was", "were", "that", "this", "what", "which", "did", "do", "about", "from", "by", "be", "you", "your", "some", "any", "show", "find", "tell", "remember", "again", "earlier", "before", "ago", "last", "when", "where", "how"}

@(private="file") stem :: proc(w: string) -> string {
	n := len(w)
	switch {
	case n > 5 && strings.has_suffix(w, "ing"): return w[:n - 3]
	case n > 4 && strings.has_suffix(w, "ies"): return w[:n - 3]
	case n > 4 && strings.has_suffix(w, "ed"): return w[:n - 2]
	case n > 4 && strings.has_suffix(w, "es"): return w[:n - 2]
	case n > 3 && strings.has_suffix(w, "s") && !strings.has_suffix(w, "ss"): return w[:n - 1]
	}
	return w
}

/// the words of a text, lower case, stemmed, without the common ones
words_of :: proc(text: string, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	start := -1
	lower := strings.to_lower(text, context.temp_allocator)
	flush :: proc(out: ^[dynamic]string, lower: string, a, b: int) {
		w := lower[a:b]
		for s in STOP do if s == w do return
		if len(w) < 2 do return
		append(out, stem(w))
	}
	for i in 0 ..< len(lower) {
		c := lower[i]
		alnum := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c >= 0x80
		if alnum {
			if start < 0 do start = i
		} else if start >= 0 {
			flush(&out, lower, start, i)
			start = -1
		}
	}
	if start >= 0 do flush(&out, lower, start, len(lower))
	return out[:]
}

// ---------------------------------------------------------------- 1. when

@(private="file") WEEKDAY_NAMES := [7]string{"sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"}

/// the calendar window a query names, and the query without it
parse_when :: proc(q: string, now: i64) -> (w: When, rest: string) {
	lq := strings.to_lower(q, context.temp_allocator)
	today := civil_of(now)
	cut :: proc(s, phrase: string) -> string {
		i := strings.index(s, phrase)
		if i < 0 do return s
		return strings.concatenate({s[:i], " ", s[i + len(phrase):]}, context.temp_allocator)
	}
	set :: proc(w: ^When, from, to: int, label: string) {
		w.from, w.to, w.label, w.ok = from, to, label, true
	}
	rest = lq
	switch {
	case strings.contains(lq, "day before yesterday"):
		set(&w, today.ordinal - 2, today.ordinal - 2, "the day before yesterday")
		rest = cut(lq, "day before yesterday")
	case strings.contains(lq, "yesterday"):
		set(&w, today.ordinal - 1, today.ordinal - 1, "yesterday")
		rest = cut(lq, "yesterday")
	case strings.contains(lq, "last night"):
		set(&w, today.ordinal - 1, today.ordinal, "last night")
		rest = cut(lq, "last night")
	case strings.contains(lq, "today") || strings.contains(lq, "this morning") || strings.contains(lq, "this afternoon"):
		set(&w, today.ordinal, today.ordinal, "today")
		for p in ([?]string{"today", "this morning", "this afternoon"}) do rest = cut(rest, p)
	case strings.contains(lq, "last week"):
		// the seven days before the last seven: a week ago, not this one
		set(&w, today.ordinal - 13, today.ordinal - 7, "last week")
		rest = cut(lq, "last week")
	case strings.contains(lq, "this week"):
		set(&w, today.ordinal - 6, today.ordinal, "this week")
		rest = cut(lq, "this week")
	case strings.contains(lq, "last month"):
		set(&w, today.ordinal - 60, today.ordinal - 30, "last month")
		rest = cut(lq, "last month")
	case strings.contains(lq, "this month"):
		set(&w, today.ordinal - 29, today.ordinal, "this month")
		rest = cut(lq, "this month")
	}
	if !w.ok {
		// "3 days ago", "2 weeks ago"
		fields := strings.fields(lq, context.temp_allocator)
		for i in 0 ..< len(fields) - 2 {
			n := 0
			digits := len(fields[i]) > 0
			for c in fields[i] {
				// past a hundred thousand years is no date (and never wraps round)
				if c < '0' || c > '9' || n > 5_000_000 {
					digits = false
					break
				}
				n = n * 10 + int(c - '0')
			}
			if !digits || fields[i + 2] != "ago" do continue
			unit := fields[i + 1]
			days := 0
			switch unit {
			case "day", "days": days = n
			case "week", "weeks": days = n * 7
			}
			if days > 0 {
				set(&w, today.ordinal - days, today.ordinal - days, fmt.tprintf("%d %s ago", n, unit))
				rest = cut(cut(cut(lq, fields[i]), fields[i + 1]), "ago")
			}
			break
		}
	}
	if !w.ok {
		// a weekday: the last one that is not today
		for name, wd in WEEKDAY_NAMES do if strings.contains(lq, name) {
			back := (today.weekday - wd + 7) % 7
			if back == 0 do back = 7
			set(&w, today.ordinal - back, today.ordinal - back, name)
			rest = cut(lq, name)
			break
		}
	}
	return
}

// ---------------------------------------------------------------- 2. expand

@(private="file") expand :: proc(ws: []string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	append(&out, ..ws)
	for c in Site_Class do for kw in class_words(c) {
		for w in ws do if w == stem(kw) || w == kw {
			for k in class_words(c) do append(&out, stem(k))
			break
		}
	}
	return out[:]
}

// ---------------------------------------------------------------- the sources

/// everything that can be recalled from this world: its chats, message by
/// message, and its tabs. Private spaces are left out unless this is one.
rag_docs :: proc(w: ^World) -> []Doc {
	out := make([dynamic]Doc, context.temp_allocator)
	private_of :: proc(w: ^World, id: string) -> bool {
		s, ok := world_space(w, id)
		return ok && s.private
	}
	visible :: proc(w: ^World, space: string) -> bool {
		return !private_of(w, space) || space == w.space
	}
	for c in w.chats {
		if !visible(w, c.space) do continue
		for m in c.msgs {
			text: string
			switch m.kind {
			case .User, .Said: text = m.text
			case .Result: text = strings.concatenate({m.result.title, " ", m.result.blurb}, context.temp_allocator)
			case .Nodes, .Day: continue
			}
			if len(strings.trim_space(text)) == 0 do continue
			append(&out, Doc{kind = .Chat, text = text, title = c.title, at = m.at > 0 ? m.at : c.updated, space = c.space, chat = c.index, chat_id = c.id, url = m.kind == .Result ? m.result.url : ""})
		}
	}
	for t in w.tabs {
		if t.state == .Start || !visible(w, t.space) do continue
		text := strings.concatenate({t.title, " ", t.host, " ", strings.join(class_words(t.site), " ", context.temp_allocator)}, context.temp_allocator)
		append(&out, Doc{kind = .Tab, text = text, title = len(t.title) > 0 ? t.title : t.host, at = t.seen, space = t.space, tab = t.id, url = t.url})
	}
	return out[:]
}

// ---------------------------------------------------------------- 3. rank

BM25_K1 :: f32(1.2)
BM25_B :: f32(0.75)
RRF_K :: f32(60)

@(private="file") Ranked :: struct { i: int, s: f32, why: string }

@(private="file") bm25 :: proc(docs: []Doc, q: []string) -> []Ranked {
	n := len(docs)
	toks := make([][]string, n, context.temp_allocator)
	total := 0
	for d, i in docs {
		toks[i] = words_of(d.text)
		total += len(toks[i])
	}
	avg := f32(max(1, total)) / f32(max(1, n))
	df := make(map[string]int, 64, context.temp_allocator)
	for qw in q do if qw not_in df {
		c := 0
		for ts in toks do for t in ts do if t == qw {
			c += 1
			break
		}
		df[qw] = c
	}
	out := make([dynamic]Ranked, context.temp_allocator)
	for ts, i in toks {
		s := f32(0)
		matched := make([dynamic]string, context.temp_allocator)
		seen := make(map[string]bool, 8, context.temp_allocator)
		for qw in q {
			if seen[qw] do continue
			seen[qw] = true
			tf := 0
			for t in ts do if t == qw do tf += 1
			if tf == 0 do continue
			idf := math.ln(1 + (f32(n) - f32(df[qw]) + 0.5) / (f32(df[qw]) + 0.5))
			f := f32(tf)
			s += idf * f * (BM25_K1 + 1) / (f + BM25_K1 * (1 - BM25_B + BM25_B * f32(len(ts)) / avg))
			append(&matched, qw)
		}
		if s > 0 do append(&out, Ranked{i, s, strings.join(matched[:], ", ", context.temp_allocator)})
	}
	return out[:]
}

/// the vector of a document. A chat's are kept in the library, under the chat and
/// the model's name, so a text is embedded once and not at every question.
@(private="file") doc_vector :: proc(e: Embedder, d: Doc, out: []f32) -> bool {
	kept := d.kind == .Chat && d.chat_id > 0
	if kept && lib_vec_get(d.chat_id, e.name, d.text, out) do return true
	if !e.embed(d.text, out) do return false
	if kept do lib_vec_put(d.chat_id, e.name, d.text, out)
	return true
}

@(private="file") dense :: proc(e: Embedder, docs: []Doc, qtext: string) -> []Ranked {
	qv := make([]f32, e.dim, context.temp_allocator)
	if !e.embed(qtext, qv) do return nil
	dv := make([]f32, e.dim, context.temp_allocator)
	out := make([dynamic]Ranked, context.temp_allocator)
	for d, i in docs {
		if !doc_vector(e, d, dv) do continue
		s := f32(0)
		for k in 0 ..< e.dim do s += qv[k] * dv[k]
		if s > 0.25 do append(&out, Ranked{i, s, "close in meaning"})
	}
	return out[:]
}

/// the hits for a question, best first; at most k, one per chat or tab
rag_retrieve :: proc(w: ^World, question: string, k := 4) -> (hits: []Recall_Hit, span: When) {
	rest: string
	span, rest = parse_when(question, w.now)
	qw := expand(words_of(rest))
	docs := rag_docs(w)
	if span.ok {
		kept := make([dynamic]Doc, context.temp_allocator)
		for d in docs {
			if d.at <= 0 do continue
			o := civil_of(d.at).ordinal
			if o >= span.from && o <= span.to do append(&kept, d)
		}
		docs = kept[:]
	}
	lex := bm25(docs, qw)
	order := lex
	if len(qw) == 0 && span.ok {
		// only a time was asked for ("what did I do yesterday"): everything in the window, newest first
		order = make([]Ranked, len(docs), context.temp_allocator)
		for d, i in docs do order[i] = {i, f32(d.at), "that day"}
	} else if e, ok := embedder.?; ok && len(qw) > 0 {
		// reciprocal rank fusion of the two rankings
		slice.sort_by(lex, proc(a, b: Ranked) -> bool { return a.s > b.s })
		sem := dense(e, docs, rest)
		slice.sort_by(sem, proc(a, b: Ranked) -> bool { return a.s > b.s })
		fused := make(map[int]Ranked, 16, context.temp_allocator)
		for r, rank in lex do fused[r.i] = {r.i, 1 / (RRF_K + f32(rank + 1)), r.why}
		for r, rank in sem {
			f := fused[r.i]
			why := f.why
			if len(why) == 0 do why = r.why
			fused[r.i] = {r.i, f.s + 1 / (RRF_K + f32(rank + 1)), why}
		}
		o := make([dynamic]Ranked, context.temp_allocator)
		for _, r in fused do append(&o, r)
		order = o[:]
	}
	// a little for the newer: it breaks ties, it does not outvote a better match
	for &r in order {
		age := f32(max(0, w.now - docs[r.i].at)) / 86400
		if !(len(qw) == 0 && span.ok) do r.s *= 1 + 0.2 / (1 + age / 14)
	}
	slice.sort_by(order, proc(a, b: Ranked) -> bool { return a.s > b.s })
	out := make([dynamic]Recall_Hit, context.temp_allocator)
	seen := make(map[string]bool, 8, context.temp_allocator)
	for r in order {
		d := docs[r.i]
		key := d.kind == .Chat ? fmt.tprintf("c%d", d.chat) : fmt.tprintf("t%d", d.tab)
		if seen[key] do continue
		seen[key] = true
		append(&out, Recall_Hit{doc = d, score = r.s, why = r.why})
		if len(out) >= k do break
	}
	return out[:], span
}

// ---------------------------------------------------------------- tests

// the embedder is one global: the tests that read or set it take turns
@(private="file") rag_test_mutex: sync.Mutex

@(private="file") keep_msgs :: proc(m: ..Chat_Msg) -> []Chat_Msg { return slice.clone(m, context.temp_allocator) }

@(private="file") test_world :: proc() -> World {
	NOW :: i64(1796133900) // 2026-12-01 14:05 UTC
	DAY :: i64(86400)
	msgs1 := keep_msgs(
		{kind = .User, text = "borrow checker explained", at = NOW - 3 * DAY},
		{kind = .Said, text = "Here is the results page for rust borrow checker.", at = NOW - 3 * DAY},
	)
	msgs2 := keep_msgs(
		{kind = .User, text = "cheap flights to Madrid", at = NOW - DAY},
		{kind = .Result, result = {title = "Flights to Madrid", blurb = "The web results", url = "https://google.com/search?q=madrid"}, at = NOW - DAY},
	)
	msgs3 := keep_msgs({kind = .User, text = "my secret plans for madrid", at = NOW - DAY})
	chats := make([]W_Chat, 3, context.temp_allocator)
	chats[0] = {id = 1, index = 0, title = "borrow checker", msgs = msgs1, updated = NOW - 3 * DAY}
	chats[1] = {id = 2, index = 1, title = "Flights", msgs = msgs2, updated = NOW - DAY}
	chats[2] = {id = 3, index = 2, title = "Private plans", space = "p", msgs = msgs3, updated = NOW - DAY}
	tabs := make([]W_Tab, 2, context.temp_allocator)
	tabs[0] = {id = 1, title = "lofi beats - YouTube", host = "youtube.com", site = .Video, state = .Resting, seen = NOW - 2 * 3600, url = "https://youtube.com/watch?v=1"}
	tabs[1] = {id = 2, title = "Odin Programming Language", host = "odin-lang.org", site = .Reference, state = .Live, seen = NOW - 600, url = "https://odin-lang.org/"}
	spaces := make([]W_Space, 2, context.temp_allocator)
	spaces[0], spaces[1] = {id = "", name = "Home"}, {id = "p", name = "Private", private = true}
	return World{chats = chats, tabs = tabs, now = NOW, spaces = spaces}
}

@(test) test_rag_topic :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world()
	hits, _ := rag_retrieve(&w, "what did I read about the borrow checker")
	testing.expect(t, len(hits) > 0 && hits[0].doc.chat == 0, "the borrow checker chat comes first")
	testing.expect(t, strings.contains(hits[0].why, "borrow"), hits[0].why)
	hits, _ = rag_retrieve(&w, "that madrid trip")
	testing.expect(t, len(hits) == 1 && hits[0].doc.chat == 1, "one hit per chat, and the private chat is not there")
}

@(test) test_rag_private_axiom :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world()
	hits, _ := rag_retrieve(&w, "secret plans")
	testing.expect_value(t, len(hits), 0)
	w.space = "p" // inside the private space, its own things are there
	hits, _ = rag_retrieve(&w, "secret plans")
	testing.expect(t, len(hits) == 1 && hits[0].doc.chat == 2)
}

@(test) test_rag_when :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world()
	wh, rest := parse_when("flights from yesterday", w.now)
	testing.expect(t, wh.ok && wh.label == "yesterday")
	testing.expect(t, !strings.contains(rest, "yesterday"))
	hits, span := rag_retrieve(&w, "borrow checker yesterday")
	testing.expect(t, span.ok)
	testing.expect_value(t, len(hits), 0) // it was three days ago
	hits, _ = rag_retrieve(&w, "borrow checker 3 days ago")
	testing.expect(t, len(hits) == 1 && hits[0].doc.chat == 0)
	// only a time: everything that day, the private chat excluded
	hits, _ = rag_retrieve(&w, "what did I do yesterday")
	testing.expect(t, len(hits) == 1 && hits[0].doc.chat == 1, "yesterday has the flights chat")
	// a weekday: 2026-12-01 is a Tuesday, so "monday" is yesterday
	wh, _ = parse_when("on monday", w.now)
	testing.expect(t, wh.ok && wh.from == civil_of(w.now).ordinal - 1)
	wh, _ = parse_when("last week", w.now)
	testing.expect(t, wh.ok && wh.to - wh.from == 6)
	// a number too long for a date is none, and never wraps round to one
	wh, _ = parse_when("99999999999999999999 days ago", w.now)
	testing.expect(t, !wh.ok)
}

@(test) test_rag_class_expansion :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world()
	hits, _ := rag_retrieve(&w, "that video I had open")
	testing.expect(t, len(hits) > 0 && hits[0].doc.kind == .Tab && hits[0].doc.tab == 1, "video finds the YouTube tab through its class")
}

@(test) test_rag_fusion :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	w := test_world()
	// an embedder that thinks "airfare" and "flights" are the same thing
	embedder = Embedder{name = "fake", dim = 2, embed = proc(text: string, out: []f32) -> bool {
		l := strings.to_lower(text, context.temp_allocator)
		out[0], out[1] = 0, 0
		if strings.contains(l, "flight") || strings.contains(l, "airfare") do out[0] = 1
		if strings.contains(l, "borrow") do out[1] = 1
		return true
	}}
	defer embedder = nil
	hits, _ := rag_retrieve(&w, "airfare deals")
	testing.expect(t, len(hits) > 0 && hits[0].doc.chat == 1, "meaning finds what the words do not")
	testing.expect_value(t, hits[0].why, "close in meaning")
}

@(test) test_words :: proc(t: ^testing.T) {
	testing.expect_value(t, strings.join(words_of("The Borrowing of flights, and tabs!"), " ", context.temp_allocator), "borrow flight tab")
}

@(private="file") counted_calls: int

@(private="file") counting_embed :: proc(text: string, out: []f32) -> bool {
	counted_calls += 1
	out[0], out[1] = f32(len(text)), 1
	return true
}

@(test) test_rag_vectors_are_kept :: proc(t: ^testing.T) {
	sync.mutex_lock(&lib_test_mutex)
	defer sync.mutex_unlock(&lib_test_mutex)
	dir := fmt.tprintf("/tmp/iris-rag-test-%d", os.get_pid())
	os.make_directory_all(dir)
	defer os.remove_all(dir)
	testing.expect(t, lib_open_at(fmt.tprintf("%s/iris.db", dir)))
	defer lib_close()
	id := lib_chat_new()
	e := Embedder{name = "counting", dim = 2, embed = counting_embed}
	d := Doc{kind = .Chat, text = "cheap flights to Madrid", chat_id = id}
	v := make([]f32, 2, context.temp_allocator)

	counted_calls = 0
	testing.expect(t, doc_vector(e, d, v))
	testing.expect_value(t, counted_calls, 1)
	testing.expect_value(t, v[0], f32(len(d.text)))
	v[0], v[1] = 0, 0
	testing.expect(t, doc_vector(e, d, v)) // the second time it comes from the library
	testing.expect_value(t, counted_calls, 1)
	testing.expect_value(t, v[0], f32(len(d.text)))
	// another text, another model, a tab (not kept) and a chat that is not in the library are embedded again
	d2 := d
	d2.text = "cheap flights to Lima"
	testing.expect(t, doc_vector(e, d2, v))
	testing.expect_value(t, counted_calls, 2)
	e2 := e
	e2.name = "counting-2"
	testing.expect(t, doc_vector(e2, d, v))
	testing.expect_value(t, counted_calls, 3)
	d3 := d
	d3.kind = .Tab
	testing.expect(t, doc_vector(e, d3, v) && doc_vector(e, d3, v))
	testing.expect_value(t, counted_calls, 5)
	d4 := d
	d4.chat_id = id + 99
	testing.expect(t, doc_vector(e, d4, v) && doc_vector(e, d4, v))
	testing.expect_value(t, counted_calls, 7)
	// and when the chat goes, so do its vectors
	testing.expect(t, lib_chat_delete(id))
	testing.expect(t, doc_vector(e, d, v))
	testing.expect_value(t, counted_calls, 8)
}

/// the real model (CI; IRIS_EMBED_MODEL): the meaning of "airfare" is found in a chat about flights,
/// through the harness as the chat uses it
@(test) test_rag_meaning_with_the_model :: proc(t: ^testing.T) {
	sync.mutex_lock(&rag_test_mutex)
	defer sync.mutex_unlock(&rag_test_mutex)
	date_zone_override = 0
	defer date_zone_override = nil
	if !embed_available() {
		if len(env("IRIS_EMBED_REQUIRED")) > 0 do testing.fail_now(t, "IRIS_EMBED_REQUIRED is set and the model is not there")
		fmt.eprintln("rag: the model is not installed, the meaning test is skipped")
		return
	}
	saved := embedder
	embedder = nil
	embed_install()
	testing.expect(t, embedder != nil, "the model is installed")
	defer embedder = saved
	w := test_world()
	// without the model the words alone find nothing
	{
		e := embedder
		embedder = nil
		hits, _ := rag_retrieve(&w, "airfare")
		testing.expect_value(t, len(hits), 0)
		embedder = e
	}
	hits, _ := rag_retrieve(&w, "airfare")
	for h in hits do fmt.eprintfln("rag: airfare -> chat %d %q %s %.4f", h.doc.chat, h.doc.title, h.why, h.score)
	testing.expect(t, len(hits) > 0 && hits[0].doc.chat == 1 && hits[0].doc.kind == .Chat, "airfare recalls the flights chat")
	out := harness_think(&w, "airfare", {{"rules", rules_plan}})
	testing.expect(t, len(out.sources) > 0 && out.sources[0].doc.chat == 1, "the harness recalls it too")
	// and a question about something else does not bring it first
	hits, _ = rag_retrieve(&w, "memory safety in rust")
	for h in hits do fmt.eprintfln("rag: memory safety in rust -> chat %d %q %s %.4f", h.doc.chat, h.doc.title, h.why, h.score)
	testing.expect(t, len(hits) > 0 && hits[0].doc.chat == 0, "rust memory safety recalls the borrow checker chat")
	// what the cosines look like, for the threshold in dense()
	e := embedder.?
	a, b := make([]f32, e.dim, context.temp_allocator), make([]f32, e.dim, context.temp_allocator)
	pairs := [?][2]string{
		{"airfare", "cheap flights to Madrid"},
		{"airfare", "Flights to Madrid The web results"},
		{"airfare", "borrow checker explained"},
		{"airfare", "lofi beats - YouTube youtube.com video"},
		{"memory safety in rust", "borrow checker explained"},
		{"memory safety in rust", "cheap flights to Madrid"},
		{"vuelos baratos", "cheap flights to Madrid"},
	}
	for p in pairs {
		if !e.embed(p[0], a) || !e.embed(p[1], b) do continue
		s := f32(0)
		for k in 0 ..< e.dim do s += a[k] * b[k]
		fmt.eprintfln("rag: cosine %.3f  %q ~ %q", s, p[0], p[1])
	}
}
