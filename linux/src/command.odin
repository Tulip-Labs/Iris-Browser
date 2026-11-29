// The commands of the chat: what the user can type, as one table. The chips
// above the input, the hints and the parser (command_parse) all read it, so
// a new command is one entry here and a handler.
package iris

import "core:strings"
import "core:testing"

Command_Id :: enum u8 { None, Open, Search, Search_Youtube, Find, History, Bookmarks, Bookmark, Agent, Lab }

Command_Def :: struct {
	id:   Command_Id,
	name: string, // "/search"
	hint: string, // what it does, in a few words
	icon: Icon,
}

@(rodata) COMMANDS := [?]Command_Def{
	{.Search, "/search", "Search the web", .Search},
	{.Search_Youtube, "/searchyoutube", "Search YouTube", .Play},
	{.Open, "/open", "Open a website", .Globe},
	{.Find, "/find", "Search your chats, history and bookmarks", .Search},
	{.History, "/history", "Pages you visited", .Globe},
	{.Bookmarks, "/bookmarks", "Pages you saved", .Bookmark},
	{.Bookmark, "/bookmark", "Save or unsave this page", .Bookmark},
	{.Agent, "/agent", "Ask the assistant", .Eye},
	{.Lab, "/lab", "The moving portrait", .Eye},
}

// ---------------------------------------------------------------- the parser
// The first thing every line goes through, before any model: exact commands
// and plain URLs are handled by code, so they cost nothing and never go wrong.
// Whatever it cannot place is .Free, and goes on to the router.

Intent_Kind :: enum u8 { Empty, Open_Url, Search, Search_Youtube, Find, History, Bookmarks, Bookmark, Agent, Unknown_Command, Free }

Intent :: struct {
	kind: Intent_Kind,
	arg:  string, // what to search for, ask, or (for Open_Url) the address, ready to load
}

/// text is a single word that is an address: has a scheme, or name.tld, or localhost
looks_like_url :: proc(s: string) -> bool {
	if len(s) == 0 || strings.contains_any(s, " \t") do return false
	if strings.has_prefix(s, "http://") || strings.has_prefix(s, "https://") || strings.has_prefix(s, "file://") || strings.has_prefix(s, "about:") do return true
	host := s
	if i := strings.index_any(host, "/?#"); i >= 0 do host = host[:i]
	if i := strings.last_index_byte(host, ':'); i >= 0 do host = host[:i]
	if host == "localhost" do return true
	dot := strings.last_index_byte(host, '.')
	if dot <= 0 || dot >= len(host) - 2 do return false // needs name.tld, tld of 2+ letters
	for c in host[dot + 1:] do if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) do return false
	return true
}

/// an address as the browser loads it: https:// unless it says otherwise
normalize_url :: proc(s: string, allocator := context.temp_allocator) -> string {
	if strings.contains(s, "://") || strings.has_prefix(s, "about:") do return s
	scheme := (strings.has_prefix(s, "localhost") || strings.has_prefix(s, "127.")) ? "http://" : "https://"
	return strings.concatenate({scheme, s}, allocator)
}

@(private="file") strip_prefix_ci :: proc(s: string, words: []string) -> (rest: string, ok: bool) {
	for w in words {
		if len(s) > len(w) && strings.equal_fold(s[:len(w)], w) && s[len(w)] == ' ' {
			return strings.trim_space(s[len(w):]), true
		}
	}
	return s, false
}

command_parse :: proc(line: string) -> Intent {
	s := strings.trim_space(line)
	if len(s) == 0 do return {kind = .Empty}
	if s[0] == '/' {
		name, rest := s, ""
		if i := strings.index_byte(s, ' '); i >= 0 do name, rest = s[:i], strings.trim_space(s[i:])
		for c in COMMANDS {
			if !strings.equal_fold(c.name, name) do continue
			switch c.id {
			case .Search: return {.Search, rest}
			case .Search_Youtube: return {.Search_Youtube, rest}
			case .Find: return {.Find, rest}
			case .History: return {.History, rest}
			case .Bookmarks: return {.Bookmarks, rest}
			case .Bookmark: return {.Bookmark, rest}
			case .Agent: return {.Agent, rest}
			case .Lab: return {.Open_Url, lab_url()}
			case .Open: return looks_like_url(rest) ? {.Open_Url, normalize_url(rest)} : {.Search, rest}
			case .None:
			}
		}
		return {.Unknown_Command, name}
	}
	if looks_like_url(s) do return {.Open_Url, normalize_url(s)}
	if rest, ok := strip_prefix_ci(s, {"open", "go to", "visit"}); ok && looks_like_url(rest) do return {.Open_Url, normalize_url(rest)}
	if rest, ok := strip_prefix_ci(s, {"search youtube for", "search youtube", "youtube"}); ok do return {.Search_Youtube, rest}
	if rest, ok := strip_prefix_ci(s, {"search for", "search", "google"}); ok do return {.Search, rest}
	return {.Free, s}
}

@(test) test_command_parse :: proc(t: ^testing.T) {
	cases := [?]struct{ line: string, kind: Intent_Kind, arg: string }{
		{"", .Empty, ""},
		{"  /search  rust borrow checker ", .Search, "rust borrow checker"},
		{"/SearchYoutube RAG explained in 7 minutes", .Search_Youtube, "RAG explained in 7 minutes"},
		{"/agent find the best AI tools", .Agent, "find the best AI tools"},
		{"/find borrow checker", .Find, "borrow checker"},
		{"/FIND", .Find, ""},
		{"/history", .History, ""},
		{"/bookmarks", .Bookmarks, ""},
		{"/bookmark", .Bookmark, ""},
		{"/open google.com", .Open_Url, "https://google.com"},
		{"/open nothing here", .Search, "nothing here"},
		{"/nope x", .Unknown_Command, "/nope"},
		{"open google.com", .Open_Url, "https://google.com"},
		{"go to odin-lang.org/docs", .Open_Url, "https://odin-lang.org/docs"},
		{"example.com", .Open_Url, "https://example.com"},
		{"localhost:8080/x", .Open_Url, "http://localhost:8080/x"},
		{"https://a.b/c?d=1", .Open_Url, "https://a.b/c?d=1"},
		{"search youtube for lofi beats", .Search_Youtube, "lofi beats"},
		{"search tulips", .Search, "tulips"},
		{"what is the capital of france", .Free, "what is the capital of france"},
		{"open the pod bay doors", .Free, "open the pod bay doors"},
		{"v1.2 released", .Free, "v1.2 released"},
	}
	for c in cases {
		got := command_parse(c.line)
		testing.expectf(t, got.kind == c.kind && got.arg == c.arg, "%q: got %v %q, want %v %q", c.line, got.kind, got.arg, c.kind, c.arg)
	}
}
