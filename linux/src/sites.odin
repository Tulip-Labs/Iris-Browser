// Sites by name. Nobody knows every domain: the Go box lists sites, each with
// its name, and the address stays small beneath. Where the names come from,
// best first: the tabs that are open, pages Iris has seen (the chat's result
// cards: Iris keeps no page history and no bookmarks), a directory of well
// known sites built into the binary (resources/sites.txt, read from memory:
// nothing is fetched), what the words mean (the embedding model, when it is
// installed), and FunctionGemma (go.odin, later and optional).
//
// This file has no window in it: the matcher is plain functions of text, run
// by the tests.
package iris

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

SITES_TXT :: #load("../resources/sites.txt", string)

Cand :: struct {
	text: string, // folded
	w:    f32, // how much a match on it is worth (a whole name 1, one word of it less)
}

Site :: struct {
	name, domain, host, path, category: string,
	cands:   []Cand,
	order:   int, // its place in the directory: better known first
}

@(private="file") sites_cache: []Site

/// the folded form of a text: lower case, letters and digits only
fold :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := make([dynamic]u8, 0, len(s), allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		switch {
		case c >= 'A' && c <= 'Z': append(&b, c + 32)
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c >= 0x80: append(&b, c)
		}
	}
	return string(b[:])
}

/// the directory, read once (on the heap: it lives as long as Iris)
sites_all :: proc() -> []Site {
	if sites_cache != nil do return sites_cache
	a := runtime.heap_allocator() // for good: not a test's to track
	out := make([dynamic]Site, 0, 512, a)
	text := SITES_TXT
	order := 0
	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_space(line)
		if len(l) == 0 || l[0] == '#' do continue
		parts := strings.split(l, "|", context.temp_allocator)
		if len(parts) != 4 do continue
		s := Site{name = strings.clone(parts[0], a), domain = strings.clone(parts[2], a), category = strings.clone(parts[3], a), order = order}
		order += 1
		s.host = s.domain
		if i := strings.index_byte(s.domain, '/'); i >= 0 {
			s.host, s.path = s.domain[:i], s.domain[i:]
		}
		cands := make([dynamic]Cand, 0, 8, a)
		append(&cands, Cand{fold(s.name, a), 1})
		// each word of the name, a little less
		words := strings.fields(s.name, context.temp_allocator)
		if len(words) > 1 do for w in words {
			f := fold(w, a)
			if len(f) >= 2 do append(&cands, Cand{f, 0.9})
		}
		// the first letters of its words (Hacker News: hn)
		if len(words) > 1 {
			ini := make([dynamic]u8, 0, 4, context.temp_allocator)
			for w in words do for ch in w do if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') {
				append(&ini, u8(ch) | (ch >= 'A' && ch <= 'Z' ? 32 : 0))
				break
			}
			if len(ini) >= 2 do append(&cands, Cand{strings.clone(string(ini[:]), a), 0.95})
		}
		for al in strings.split(parts[1], ",", context.temp_allocator) {
			f := fold(al, a)
			if len(f) >= 1 do append(&cands, Cand{f, 1})
		}
		append(&cands, Cand{fold(host_stem(s.host), a), 0.97})
		s.cands = cands[:]
		append(&out, s)
	}
	sites_cache = out[:]
	return sites_cache
}

/// an address in three parts: "https://", the host, and the rest
split_url :: proc(url: string) -> (scheme, host, rest: string) {
	i := strings.index(url, "://")
	if i <= 0 do return "", "", url
	after := url[i + 3:]
	end := strings.index_any(after, "/?#")
	if end < 0 do end = len(after)
	return url[:i + 3], after[:end], after[end:]
}

/// the part of a host that names the site: "docs.google.com" is google
host_stem :: proc(host0: string) -> string {
	host := strings.trim_prefix(host0, "www.")
	labels := strings.split(host, ".", context.temp_allocator)
	n := len(labels)
	if n <= 1 do return host
	// co.uk, com.co and the like: the label before them
	k := n - 2
	if n >= 3 && len(labels[n - 2]) <= 3 && len(labels[n - 1]) == 2 do k = n - 3
	return labels[k]
}

/// the site in the directory that an address is, if any: the longest match
/// of its host (and path, for an entry that has one)
site_lookup :: proc(url: string) -> (site: Site, ok: bool) {
	_, host0, rest := split_url(url)
	host := strings.to_lower(strings.trim_prefix(host0, "www."), context.temp_allocator)
	if colon := strings.index_byte(host, ':'); colon >= 0 do host = host[:colon]
	if len(host) == 0 do return {}, false
	best, best_spec := -1, -1
	for s, i in sites_all() {
		if !(host == s.host || (strings.has_suffix(host, s.host) && host[len(host) - len(s.host) - 1] == '.')) do continue
		if len(s.path) > 0 && !strings.has_prefix(rest, s.path) do continue
		spec := len(s.host) * 4 + len(s.path) * 4 + (host == s.host ? 2 : 0)
		if spec > best_spec do best, best_spec = i, spec
	}
	if best < 0 do return {}, false
	return sites_all()[best], true
}

/// the name to show for a page: the directory's, else its title when that is
/// short enough to be a name, else the host's name made into words
site_name_of :: proc(url, title: string) -> string {
	if s, ok := site_lookup(url); ok do return s.name
	_, host, _ := split_url(url)
	h := strings.trim_prefix(host, "www.")
	t := strings.trim_space(title)
	// "Pull requests - Tulip-Labs/Iris-Browser" is a page's title, not the site's name: a name is short
	if len(t) > 0 && len(t) <= 26 && utf8.rune_count_in_string(t) <= 26 do return t
	if len(h) == 0 do return len(t) > 0 ? t : url
	stem := host_stem(h)
	if len(stem) == 0 do return h
	return strings.concatenate({strings.to_upper(stem[:1], context.temp_allocator), stem[1:]}, context.temp_allocator)
}

/// the host of an address without www. and without a port (the small text under a name)
site_domain_of :: proc(url: string) -> string {
	_, host, _ := split_url(url)
	h := strings.trim_prefix(host, "www.")
	if colon := strings.index_byte(h, ':'); colon >= 0 && !strings.has_prefix(h, "[") do h = h[:colon]
	return h
}

/// the one mark of a site's tile: the first letter or digit of its name, capital
site_mark :: proc(name: string) -> string {
	for r in name {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
			return strings.to_upper(utf8.runes_to_string([]rune{r}, context.temp_allocator), context.temp_allocator)
		}
	}
	for r in name do if r > 0x7f do return utf8.runes_to_string([]rune{r}, context.temp_allocator)
	return "#"
}

// ---------------------------------------------------------------- scoring one text against another

/// the distance between two short texts by insertions, deletions, changes and
/// swapping two next to each other (the optimal string alignment distance)
edit_distance :: proc(a, b: string) -> int {
	n, m := min(len(a), 40), min(len(b), 40)
	d: [41][41]u8
	for i in 0 ..= n do d[i][0] = u8(i)
	for j in 0 ..= m do d[0][j] = u8(j)
	for i in 1 ..= n {
		for j in 1 ..= m {
			cost := a[i - 1] == b[j - 1] ? 0 : 1
			v := min(int(d[i - 1][j]) + 1, int(d[i][j - 1]) + 1, int(d[i - 1][j - 1]) + cost)
			if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] do v = min(v, int(d[i - 2][j - 2]) + 1)
			d[i][j] = u8(v)
		}
	}
	return int(d[n][m])
}

/// how well a folded query matches a folded text, 0 for not at all:
/// 100 the same, 80+ it begins with it, 40+ it holds it, about 25 its letters
/// come in order ("yt" in youtube), 40 down to 30 a slip of a letter ("gogle")
text_score :: proc(q, c: string) -> f32 {
	if len(q) == 0 || len(c) == 0 do return 0
	if q == c do return 100
	if strings.has_prefix(c, q) do return 80 + 15 * f32(len(q)) / f32(len(c))
	// (one or two letters inside a word mean nothing: only their start does)
	if len(q) >= 3 && strings.contains(c, q) do return 40 + 10 * f32(len(q)) / f32(len(c))
	best := f32(0)
	if len(q) >= 3 {
		// the letters in order
		first, last, at := -1, -1, 0
		for i in 0 ..< len(c) {
			if at < len(q) && c[i] == q[at] {
				if first < 0 do first = i
				last = i
				at += 1
			}
		}
		if at == len(q) {
			span := last - first + 1
			best = 20 + 10 * f32(len(q)) / f32(span) + (first == 0 ? 5 : 0)
		}
	}
	if len(q) >= 4 {
		allowed := len(q) >= 8 ? 2 : 1
		d := min(edit_distance(q, c), edit_distance(q, c[:min(len(c), len(q))]))
		if d <= allowed do best = max(best, 50 - 10 * f32(d))
	}
	return best
}

// ---------------------------------------------------------------- the list

Go_Kind :: enum u8 { Tab, Seen, Site, Meaning, Model, Url, Search }

Go_Item :: struct {
	kind:     Go_Kind,
	name:     string, // what to read
	host:     string, // the small text beneath (the domain)
	url:      string, // where it goes
	category: string,
	why:      string, // where it came from, in a word or two
	tab:      int, // the tab it is (Tab)
	score:    f32,
}

/// a page Iris knows of: an open tab, or one it has seen
Go_Src :: struct {
	title, url: string,
	tab:        int,
	seen_at:    i64,
}

@(private="file") FILLER := [?]string{"a", "an", "the", "that", "this", "those", "site", "sites", "website", "page", "article", "where", "which", "i", "me", "my", "to", "go", "open", "visit", "show", "find", "take", "about", "of", "for", "on", "in", "please", "want", "can", "you", "is", "was", "read", "saw", "looked", "looking", "one", "with", "and", "or", "some", "do", "does", "did", "have", "has", "had", "it", "its"}

/// the words of a sentence that say what is wanted: the filler out
intent_words :: proc(q: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	lower := strings.to_lower(q, context.temp_allocator)
	for w in strings.fields_iterator(&lower) {
		x := strings.trim(w, ".,;:!?\"'()")
		if len(x) < 2 do continue
		skip := false
		for f in FILLER do if f == x {
			skip = true
			break
		}
		if !skip do append(&out, x)
	}
	return out[:]
}

/// what a word of wanting points to: a kind of site in the directory
@(private="file") Intent :: struct { word, category: string }
@(private="file") INTENT := [?]Intent{
	{"watch", "video"}, {"watching", "video"}, {"videos", "video"}, {"video", "video"}, {"movies", "video"}, {"movie", "video"}, {"films", "video"}, {"series", "video"}, {"shows", "video"}, {"anime", "video"}, {"stream", "video"}, {"streaming", "video"},
	{"listen", "music"}, {"music", "music"}, {"songs", "music"}, {"song", "music"}, {"lyrics", "music"}, {"podcast", "music"}, {"podcasts", "music"},
	{"lectures", "learn"}, {"lecture", "learn"}, {"courses", "learn"}, {"course", "learn"}, {"learn", "learn"}, {"learning", "learn"}, {"study", "learn"}, {"tutorials", "learn"}, {"tutorial", "learn"}, {"papers", "learn"}, {"research", "learn"}, {"books", "learn"}, {"class", "learn"}, {"classes", "learn"},
	{"news", "news"}, {"headlines", "news"}, {"newspaper", "news"},
	{"email", "mail"}, {"mail", "mail"}, {"inbox", "mail"},
	{"directions", "maps"}, {"map", "maps"}, {"maps", "maps"}, {"route", "maps"},
	{"buy", "shop"}, {"shopping", "shop"}, {"shop", "shop"}, {"order", "shop"}, {"cheap", "shop"},
	{"code", "dev"}, {"repos", "dev"}, {"repository", "dev"}, {"programming", "dev"}, {"developer", "dev"}, {"docs", "dev"}, {"documentation", "dev"},
	{"chat", "chat"}, {"message", "chat"}, {"messages", "chat"},
	{"games", "games"}, {"game", "games"}, {"play", "games"},
	{"flights", "travel"}, {"flight", "travel"}, {"hotel", "travel"}, {"hotels", "travel"}, {"trip", "travel"}, {"travel", "travel"},
	{"money", "finance"}, {"bank", "finance"}, {"stocks", "finance"}, {"crypto", "finance"},
	{"jobs", "work"}, {"job", "work"}, {"work", "work"}, {"meeting", "work"},
	{"social", "social"}, {"friends", "social"}, {"posts", "social"},
	{"translate", "tools"}, {"translation", "tools"}, {"weather", "tools"}, {"forecast", "tools"},
	{"sports", "sports"}, {"scores", "sports"}, {"football", "sports"}, {"soccer", "sports"},
	{"ai", "ai"}, {"assistant", "ai"},
	{"food", "food"}, {"recipes", "food"}, {"restaurants", "food"}, {"delivery", "food"},
}

@(private="file") Scored :: struct { i: int, s: f32 }

/// what the cheap sources make of a query: no model, no network, a few
/// microseconds for the whole directory. tabs and seen are what is open and
/// what was seen. An empty query lists the open tabs, then the best known sites.
go_match :: proc(q0: string, tabs, seen: []Go_Src, limit := 8, allocator := context.temp_allocator) -> []Go_Item {
	q := strings.trim_space(q0)
	out := make([dynamic]Go_Item, 0, limit + 4, allocator)
	fq := fold(q)
	hosts := make(map[string]bool, 16, context.temp_allocator)
	add_page :: proc(out: ^[dynamic]Go_Item, hosts: ^map[string]bool, s: Go_Src, kind: Go_Kind, score: f32) {
		host := site_domain_of(s.url)
		if hosts[host] && kind != .Tab do return
		hosts[host] = true
		cat := ""
		if st, ok := site_lookup(s.url); ok do cat = st.category
		append(out, Go_Item{kind = kind, name = site_name_of(s.url, s.title), host = host, url = s.url, category = cat, why = kind == .Tab ? "open tab" : "seen before", tab = s.tab, score = score})
	}
	if len(fq) == 0 {
		for t in tabs do if len(out) < 4 do add_page(&out, &hosts, t, .Tab, 100)
		for s, i in sites_all() {
			if len(out) >= limit do break
			if i >= 40 do break
			host := s.host
			if hosts[host] do continue
			append(&out, Go_Item{kind = .Site, name = s.name, host = host, url = strings.concatenate({"https://", s.domain}, allocator), category = s.category, why = "well known", score = 50 - f32(i) * 0.1})
		}
		return out[:]
	}
	// open tabs, then pages seen: by their title and their site's name
	page_score :: proc(fq: string, s: Go_Src) -> f32 {
		name := fold(site_name_of(s.url, s.title))
		best := text_score(fq, name)
		best = max(best, text_score(fq, fold(host_stem(site_domain_of(s.url)))))
		t := strings.to_lower(s.title, context.temp_allocator)
		for w in strings.fields_iterator(&t) {
			f := fold(w)
			if len(f) >= 2 do best = max(best, text_score(fq, f) * 0.9)
		}
		best = max(best, text_score(fq, fold(s.title)) * 0.85)
		return best
	}
	for t in tabs {
		if sc := page_score(fq, t); sc >= 20 do add_page(&out, &hosts, t, .Tab, sc + 40)
	}
	for s in seen {
		if sc := page_score(fq, s); sc >= 30 do add_page(&out, &hosts, s, .Seen, sc + 10)
	}
	// the directory, by name, alias and address
	scored := make([dynamic]Scored, context.temp_allocator)
	for s, i in sites_all() {
		best := f32(0)
		for c in s.cands do best = max(best, text_score(fq, c.text) * c.w)
		if best >= 20 do append(&scored, Scored{i, best - f32(s.order) * 0.004})
	}
	// what the words mean for a kind of site ("watch", "lectures")
	words := intent_words(q)
	if len(words) > 0 {
		cats := make([dynamic]string, context.temp_allocator)
		for w in words do for it in INTENT do if it.word == w do append(&cats, it.category)
		for s, i in sites_all() {
			hit := f32(0)
			for w in words {
				fw := fold(w)
				for c in s.cands do if len(fw) >= 3 && (c.text == fw || (strings.contains(c.text, fw) && len(c.text) > len(fw) && len(c.text) <= len(fw) + 6)) {
					hit += 14
					break
				}
				if len(fw) >= 3 && strings.contains(fold(s.category), fw) do hit += 6
			}
			for c in cats do if c == s.category do hit += 12
			if hit >= 12 {
				found := false
				for &x in scored do if x.i == i {
					x.s = max(x.s, 20 + hit) + 0.0
					found = true
				}
				if !found do append(&scored, Scored{i, 20 + hit - f32(s.order) * 0.004})
			}
		}
	}
	// best first; the better known on a tie
	for i in 1 ..< len(scored) {
		x := scored[i]
		j := i - 1
		for j >= 0 && scored[j].s < x.s {
			scored[j + 1] = scored[j]
			j -= 1
		}
		scored[j + 1] = x
	}
	for x in scored {
		if len(out) >= limit do break
		s := sites_all()[x.i]
		if hosts[s.host] do continue
		hosts[s.host] = true
		append(&out, Go_Item{kind = .Site, name = s.name, host = s.host, url = strings.concatenate({"https://", s.domain}, allocator), category = s.category, why = "well known", score = x.s})
	}
	// tabs and seen pages first (they were put first), then the directory, each by score
	for i in 1 ..< len(out) {
		x := out[i]
		j := i - 1
		for j >= 0 && go_rank(out[j]) < go_rank(x) {
			out[j + 1] = out[j]
			j -= 1
		}
		out[j + 1] = x
	}
	return out[:min(len(out), limit)]
}

@(private="file") go_rank :: proc(it: Go_Item) -> f32 {
	switch it.kind {
	case .Tab: return 1000 + it.score
	case .Seen: return 500 + it.score
	case .Site, .Meaning, .Model, .Url, .Search: return it.score
	}
	return it.score
}

// ---------------------------------------------------------------- by meaning

/// the pages whose words mean what the query means, by the embedding model (or
/// whatever embed is): "that article about Rust ownership" finds a page whose
/// title says so, with no word in common but the topic. embed fills out with a
/// unit vector (embed.odin's model_embed); dim is its width.
go_meaning :: proc(q: string, pages: []Go_Src, embed: proc(text: string, out: []f32) -> bool, dim: int, limit := 4, allocator := context.temp_allocator) -> []Go_Item {
	out := make([dynamic]Go_Item, 0, limit, allocator)
	if embed == nil || dim <= 0 || len(pages) == 0 do return out[:]
	words := intent_words(q)
	text := len(words) > 0 ? strings.join(words, " ", context.temp_allocator) : q
	qv := make([]f32, dim, context.temp_allocator)
	if !embed(text, qv) do return out[:]
	pv := make([]f32, dim, context.temp_allocator)
	for p in pages {
		if !embed(strings.concatenate({p.title, " ", site_domain_of(p.url)}, context.temp_allocator), pv) do continue
		s := f32(0)
		for k in 0 ..< dim do s += qv[k] * pv[k]
		if s < 0.32 do continue
		append(&out, Go_Item{kind = .Meaning, name = site_name_of(p.url, p.title), host = site_domain_of(p.url), url = p.url, why = "close in meaning", tab = p.tab, score = s * 100})
	}
	for i in 1 ..< len(out) {
		x := out[i]
		j := i - 1
		for j >= 0 && out[j].score < x.score {
			out[j + 1] = out[j]
			j -= 1
		}
		out[j + 1] = x
	}
	return out[:min(len(out), limit)]
}

// ---------------------------------------------------------------- tests

@(private="file") names_of :: proc(items: []Go_Item) -> string {
	b := strings.builder_make(context.temp_allocator)
	for it, i in items {
		if i > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, it.name)
	}
	return strings.to_string(b)
}

@(test) test_directory_is_sound :: proc(t: ^testing.T) {
	all := sites_all()
	testing.expect(t, len(all) >= 400, "the directory has about 400 sites")
	seen := make(map[string]bool, 512, context.temp_allocator)
	for s in all {
		testing.expectf(t, len(s.name) > 0 && len(s.host) > 0 && len(s.category) > 0, "a site with a field missing: %v", s.name)
		testing.expectf(t, strings.contains(s.host, ".") || s.host == "localhost", "%v has no domain: %v", s.name, s.host)
		testing.expectf(t, !strings.contains(s.domain, "?") && !strings.contains(s.domain, "utm_") && !strings.contains(s.domain, "#"), "%v: a parameter in its address", s.name)
		testing.expectf(t, !strings.contains(s.domain, " ") && !strings.contains(s.domain, "://"), "%v: an address that is not a domain", s.name)
		for r in s.name do testing.expectf(t, r < 0x80, "%v: a name with a letter outside ASCII", s.name)
		key := strings.concatenate({s.name, "|", s.domain}, context.temp_allocator)
		testing.expectf(t, !seen[key], "%v is listed twice", s.name)
		seen[key] = true
	}
}

@(test) test_by_name_and_alias :: proc(t: ^testing.T) {
	first :: proc(q: string) -> string {
		r := go_match(q, nil, nil)
		return len(r) > 0 ? r[0].name : ""
	}
	testing.expect_value(t, first("yt"), "YouTube")
	testing.expect_value(t, first("youtube"), "YouTube")
	testing.expect_value(t, first("YouTube"), "YouTube")
	testing.expect_value(t, first("you tub"), "YouTube")
	testing.expect_value(t, first("gh"), "GitHub")
	testing.expect_value(t, first("github"), "GitHub")
	testing.expect_value(t, first("wiki"), "Wikipedia")
	testing.expect_value(t, first("maps"), "Google Maps")
	testing.expect_value(t, first("hn"), "Hacker News")
	testing.expect_value(t, first("so"), "Stack Overflow")
	testing.expect_value(t, first("netflix"), "Netflix")
	testing.expect_value(t, first("spot"), "Spotify")
	// the domain is what the small text says, and the address is https
	r := go_match("yt", nil, nil)
	testing.expect_value(t, r[0].host, "youtube.com")
	testing.expect_value(t, r[0].url, "https://youtube.com")
	testing.expect_value(t, r[0].kind, Go_Kind.Site)
}

@(test) test_two_letters_are_quiet :: proc(t: ^testing.T) {
	r := go_match("gh", nil, nil, 10)
	testing.expect(t, len(r) > 0 && r[0].name == "GitHub", names_of(r))
	for it in r do testing.expectf(t, it.name != "Skyscanner" && it.name != "Google Flights", "\"gh\" found %s only because \"flights\" has those letters inside", it.name)
}

@(test) test_typos :: proc(t: ^testing.T) {
	first :: proc(q: string) -> string {
		r := go_match(q, nil, nil)
		return len(r) > 0 ? r[0].name : ""
	}
	testing.expect_value(t, first("gogle"), "Google")
	testing.expect_value(t, first("googel"), "Google")
	testing.expect_value(t, first("yotube"), "YouTube")
	testing.expect_value(t, first("wikipedai"), "Wikipedia")
	testing.expect_value(t, first("netflx"), "Netflix")
	testing.expect_value(t, first("githbu"), "GitHub")
	testing.expect_value(t, edit_distance("gogle", "google"), 1)
	testing.expect_value(t, edit_distance("googel", "google"), 1)
	// nothing close is nothing
	r := go_match("qzxwvk", nil, nil)
	testing.expect(t, len(r) == 0, "a string of nothing matches nothing")
}

@(test) test_tabs_come_first :: proc(t: ^testing.T) {
	tabs := []Go_Src{{title = "Pull requests - Tulip-Labs/Iris-Browser", url = "https://github.com/Tulip-Labs/Iris-Browser/pulls", tab = 7}}
	r := go_match("git", tabs, nil)
	testing.expect(t, len(r) >= 2, "tab and directory")
	testing.expect_value(t, r[0].kind, Go_Kind.Tab)
	testing.expect_value(t, r[0].tab, 7)
	testing.expect_value(t, r[0].name, "GitHub") // the site's name, not the page's title
	testing.expect_value(t, r[0].host, "github.com")
	// GitHub is not listed twice
	n := 0
	for it in r do if it.host == "github.com" do n += 1
	testing.expect_value(t, n, 1)
	// an empty box lists the open tabs, then the sites best known
	e := go_match("", tabs, nil)
	testing.expect_value(t, e[0].kind, Go_Kind.Tab)
	testing.expect(t, len(e) >= 6, "the empty box lists something to start from")
	// pages seen before are found by their title
	seen := []Go_Src{{title = "Understanding Ownership - The Rust Programming Language", url = "https://doc.rust-lang.org/book/ch04-01-what-is-ownership.html"}}
	r2 := go_match("ownership", nil, seen)
	testing.expect(t, len(r2) > 0 && r2[0].kind == .Seen, "a page seen before is found by its title")
}

@(test) test_site_names :: proc(t: ^testing.T) {
	testing.expect_value(t, site_name_of("https://www.youtube.com/watch?v=abc", "lofi beats - YouTube"), "YouTube")
	testing.expect_value(t, site_name_of("https://music.youtube.com/", ""), "YouTube Music")
	testing.expect_value(t, site_name_of("https://mail.google.com/mail/u/0/", ""), "Gmail")
	testing.expect_value(t, site_name_of("https://www.google.com/maps/place/x", ""), "Google Maps")
	testing.expect_value(t, site_name_of("https://www.google.com/search?q=odin", "odin - Google Search"), "Google")
	testing.expect_value(t, site_name_of("https://en.wikipedia.org/wiki/Odin", ""), "Wikipedia")
	// not in the directory: a short title is the name; a long one is not, so the host is
	testing.expect_value(t, site_name_of("https://example.org/", "Example Domain"), "Example Domain")
	testing.expect_value(t, site_name_of("https://blog.myproject.dev/posts/a-very-long-post-title", "A very long post title that goes on and on"), "Myproject")
	testing.expect_value(t, site_domain_of("https://www.example.org:8080/a"), "example.org")
	testing.expect_value(t, site_mark("YouTube"), "Y")
	testing.expect_value(t, site_mark("3Blue1Brown"), "3")
}

// A stand-in for the embedding model, for the day it is not installed: a
// vector of hashed words, with a few words known to mean the same.
@(private="file") stub_embed :: proc(text: string, out: []f32) -> bool {
	for k in 0 ..< len(out) do out[k] = 0
	lower := strings.to_lower(text, context.temp_allocator)
	n := 0
	for w in strings.fields_iterator(&lower) {
		x := strings.trim(w, ".,;:!?\"'()-")
		if len(x) < 3 do continue
		// words that mean the same land together
		switch x {
		case "borrowing", "borrow", "owner", "owns", "ownership": x = "ownership"
		case "rustlang", "rust": x = "rust"
		}
		h := u32(2166136261)
		for c in transmute([]u8)x do h = (h ~ u32(c)) * 16777619
		out[int(h) % len(out)] += 1
		n += 1
	}
	if n == 0 do return false
	ss := f32(0)
	for v in out do ss += v * v
	inv := 1 / math.sqrt(ss)
	for k in 0 ..< len(out) do out[k] *= inv
	return true
}

@(test) test_by_meaning_with_a_stub :: proc(t: ^testing.T) {
	pages := []Go_Src{
		{title = "Pasta carbonara recipe", url = "https://cooking.example.com/carbonara"},
		{title = "Understanding Ownership - The Rust Programming Language", url = "https://doc.rust-lang.org/book/ch04-01-what-is-ownership.html"},
		{title = "Flights to Madrid", url = "https://flights.example.com/madrid"},
	}
	r := go_meaning("that article about Rust ownership", pages, stub_embed, 64)
	testing.expect(t, len(r) >= 1, "the page about ownership is found by what it means")
	if len(r) > 0 {
		testing.expect_value(t, r[0].kind, Go_Kind.Meaning)
		testing.expect(t, strings.contains(r[0].url, "rust-lang.org"), names_of(r))
	}
	// no model: nothing, and no crash
	none := go_meaning("anything", pages, nil, 0)
	testing.expect_value(t, len(none), 0)
}

@(test) test_intent_sentences :: proc(t: ^testing.T) {
	words := intent_words("open the site where I watch lectures")
	testing.expect_value(t, len(words), 2)
	testing.expect(t, len(words) == 2 && words[0] == "watch" && words[1] == "lectures", "the filler is dropped")
	r := go_match("open the site where I watch lectures", nil, nil, 10)
	txt := names_of(r)
	testing.expect(t, strings.contains(txt, "YouTube"), txt)
	testing.expect(t, strings.contains(txt, "MIT OpenCourseWare"), txt)
	r2 := go_match("where do I check my email", nil, nil, 10)
	testing.expect(t, strings.contains(names_of(r2), "Gmail"), names_of(r2))
}
