// What Iris knows about itself, as a small ontology the assistant reasons over.
//
// Concepts: a Space holds Tabs and Chats; a Tab shows a Site; a Site has a
// class (video, music, a call, a chat app, a search engine, reference); a Tab
// is Live (it has an engine view), Resting (the view is gone, the address,
// title and place are kept, so it resumes where it was) or Start (no page).
// A Private space is a Space that is isolated: nothing in it is ever recalled
// from another space.
//
// The World is a plain snapshot of those facts (no engine, no window), so
// every rule and plan can be checked, and tested, on its own. The harness
// (harness.odin) reasons over a World, and a plan is checked by running it on
// a copy of the World (world_apply) before anything touches the browser.
package iris

import "core:fmt"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------- concepts

Site_Class :: enum u8 { Other, Video, Music, Call, Chat_App, Search, Reference }

/// the host's class: the one place that says what kind of site this is
site_class :: proc(host0: string) -> Site_Class {
	host := strings.trim_prefix(strings.to_lower(host0, context.temp_allocator), "www.")
	on :: proc(h: string, names: []string) -> bool {
		for k in names do if h == k || strings.has_suffix(h, k) && len(h) > len(k) && h[len(h) - len(k) - 1] == '.' do return true
		return false
	}
	switch {
	case on(host, {"music.youtube.com", "spotify.com", "soundcloud.com"}): return .Music
	case on(host, {"youtube.com", "youtube-nocookie.com", "youtu.be", "twitch.tv", "netflix.com", "vimeo.com", "dailymotion.com"}): return .Video
	case on(host, {"meet.google.com", "teams.microsoft.com", "zoom.us"}): return .Call
	case on(host, {"discord.com", "web.whatsapp.com", "web.telegram.org"}): return .Chat_App
	case on(host, {"google.com", "duckduckgo.com", "bing.com", "kagi.com"}): return .Search
	case on(host, {"wikipedia.org", "mozilla.org", "odin-lang.org", "rust-lang.org", "github.com"}): return .Reference
	}
	return .Other
}

/// a site that plays media: leaving it ends the tab's view at once (the tab
/// stays, and resumes where the video was); every other site waits a moment
plays_media :: proc(c: Site_Class) -> bool { return c == .Video || c == .Music || c == .Call }

@(private="file") W_VIDEO := [?]string{"video", "videos", "watch", "youtube", "film", "movie", "stream"}
@(private="file") W_MUSIC := [?]string{"music", "song", "songs", "listen", "playlist"}
@(private="file") W_CALL := [?]string{"call", "meeting", "meet"}
@(private="file") W_CHAT := [?]string{"messages", "chat app"}
@(private="file") W_SEARCH := [?]string{"search"}
@(private="file") W_REF := [?]string{"docs", "documentation", "reference", "wiki"}

/// the words people use for a class, so "videos" finds youtube
class_words :: proc(c: Site_Class) -> []string {
	switch c {
	case .Video: return W_VIDEO[:]
	case .Music: return W_MUSIC[:]
	case .Call: return W_CALL[:]
	case .Chat_App: return W_CHAT[:]
	case .Search: return W_SEARCH[:]
	case .Reference: return W_REF[:]
	case .Other:
	}
	return nil
}

Tab_State :: enum u8 { Start, Live, Resting }

// ---------------------------------------------------------------- the snapshot

W_Space :: struct {
	id:      string, // "" is Home
	name:    string,
	private: bool,
}

W_Tab :: struct {
	id:       int,
	title:    string,
	url:      string,
	host:     string,
	space:    string,
	state:    Tab_State,
	site:     Site_Class,
	seen:     i64, // last time it was in front
	at_time:  int, // seconds into the video it rests at, 0 if none
	current:  bool,
}

W_Chat :: struct {
	id:      i64,
	index:   int, // its place in chats.chats
	title:   string,
	space:   string,
	updated: i64,
	msgs:    []Chat_Msg,
}

World :: struct {
	spaces:    []W_Space,
	tabs:      []W_Tab,
	chats:     []W_Chat,
	now:       i64,
	space:     string, // the space the conversation is in
	cur_tab:   int, // the tab in front, 0 if none
}

world_space :: proc(w: ^World, id: string) -> (W_Space, bool) {
	for s in w.spaces do if s.id == id do return s, true
	return {}, false
}

world_space_named :: proc(w: ^World, name: string) -> (W_Space, bool) {
	n := strings.trim_space(name)
	if len(n) == 0 do return {}, false
	for s in w.spaces do if strings.equal_fold(s.name, n) do return s, true
	return {}, false
}

world_tab :: proc(w: ^World, id: int) -> (^W_Tab, bool) {
	for &t in w.tabs do if t.id == id do return &t, true
	return nil, false
}

// ---------------------------------------------------------------- resolving words to things

Resolve :: enum u8 { Found, None, Ambiguous }

/// "this tab", "the odin tab", "youtube", "the docs one": the tab meant. The
/// ontology helps: a class word ("video") matches every site of that class.
resolve_tab :: proc(w: ^World, ref0: string) -> (id: int, how: Resolve, others: []int) {
	ref := strings.trim_space(strings.to_lower(ref0, context.temp_allocator))
	for p in ([?]string{"the ", "this ", "that ", "my "}) do ref = strings.trim_prefix(ref, p)
	for s in ([?]string{" tab", " page", " one"}) do ref = strings.trim_suffix(ref, s)
	ref = strings.trim_space(ref)
	if ref == "" || ref == "current" || ref == "tab" || ref == "page" || ref == "one" || ref == "here" || ref == "it" {
		if w.cur_tab != 0 do return w.cur_tab, .Found, nil
		return 0, .None, nil
	}
	found := make([dynamic]int, context.temp_allocator)
	// an id: "tab 3", "#3"
	for pre in ([?]string{"tab ", "#"}) do if strings.has_prefix(ref, pre) {
		n := 0
		for c in ref[len(pre):] {
			// a number too long for a tab is none (it would wrap round to a
			// small one, and close a tab nobody named)
			if c < '0' || c > '9' || n > 100_000_000 {
				n = 0
				break
			}
			n = n * 10 + int(c - '0')
		}
		if _, ok := world_tab(w, n); ok && n != 0 do return n, .Found, nil
	}
	for t in w.tabs {
		if t.state == .Start do continue
		hay := strings.to_lower(strings.concatenate({t.title, " ", t.host}, context.temp_allocator), context.temp_allocator)
		hit := strings.contains(hay, ref)
		if !hit do for word in class_words(t.site) do if word == ref || ref == word {
			hit = true
			break
		}
		if hit do append(&found, t.id)
	}
	switch len(found) {
	case 0: return 0, .None, nil
	case 1: return found[0], .Found, nil
	}
	// several: the one in front wins if it is among them, else it is ambiguous
	for id in found do if id == w.cur_tab do return id, .Found, nil
	return 0, .Ambiguous, found[:]
}

/// a space by name: "work", "the work space", "private"
resolve_space :: proc(w: ^World, ref0: string) -> (id: string, how: Resolve) {
	ref := strings.trim_space(strings.to_lower(ref0, context.temp_allocator))
	for p in ([?]string{"the ", "my ", "space ", "to "}) do ref = strings.trim_prefix(ref, p)
	for s in ([?]string{" space"}) do ref = strings.trim_suffix(ref, s)
	if s, ok := world_space_named(w, ref); ok do return s.id, .Found
	found := make([dynamic]string, context.temp_allocator)
	for s in w.spaces do if len(ref) > 0 && strings.contains(strings.to_lower(s.name, context.temp_allocator), ref) do append(&found, s.id)
	if len(found) == 1 do return found[0], .Found
	if len(found) > 1 do return "", .Ambiguous
	return "", .None
}

// ---------------------------------------------------------------- effects: what a call does to the world

/// a call run on a copy of the world, to check the next one against what it
/// would have done (a tab that was finished cannot be opened again)
world_apply :: proc(w: ^World, c: Call) {
	switch c.tool {
	case "open_url":
		u := call_arg(c, "url")
		host, _ := host_of(u, context.temp_allocator)
		nid := -(len(w.tabs) + 1)
		old := w.tabs
		w.tabs = make([]W_Tab, len(old) + 1, context.temp_allocator)
		copy(w.tabs, old)
		for &t in w.tabs do t.current = false
		w.tabs[len(old)] = {id = nid, url = u, host = host, title = host, space = w.space, state = .Live, site = site_class(host), current = true}
		w.cur_tab = nid
	case "close_all_tabs":
		w.tabs = nil
		w.cur_tab = 0
	case "new_tab", "new_private_tab":
		nid := -(len(w.tabs) + 1)
		old := w.tabs
		w.tabs = make([]W_Tab, len(old) + 1, context.temp_allocator)
		copy(w.tabs, old)
		for &t in w.tabs do t.current = false
		w.tabs[len(old)] = {id = nid, state = .Start, current = true, space = c.tool == "new_private_tab" ? PRIVATE_ID : w.space}
		// a page is not in front until one is opened: cur_tab stays 0 for a start page
		w.cur_tab = 0
	case "new_space":
		old := w.spaces
		w.spaces = make([]W_Space, len(old) + 1, context.temp_allocator)
		copy(w.spaces, old)
		name := call_arg(c, "name")
		w.spaces[len(old)] = {id = fmt.tprintf("new:%s", strings.to_lower(name, context.temp_allocator)), name = name}
		w.space = w.spaces[len(old)].id
	case "switch_space":
		if id, how := resolve_space(w, call_arg(c, "space")); how == .Found do w.space = id
	case "finish_tab":
		if id, how, _ := resolve_tab(w, call_arg(c, "tab")); how == .Found {
			kept := make([dynamic]W_Tab, context.temp_allocator)
			for t in w.tabs do if t.id != id do append(&kept, t)
			w.tabs = kept[:]
			if w.cur_tab == id do w.cur_tab = 0
		}
	case "open_tab":
		if id, how, _ := resolve_tab(w, call_arg(c, "tab")); how == .Found {
			tabs := make([]W_Tab, len(w.tabs), context.temp_allocator)
			copy(tabs, w.tabs)
			for &t in tabs {
				t.current = t.id == id
				if t.id == id do t.state = .Live
			}
			w.tabs = tabs
			w.cur_tab = id
		}
	}
}

// ---------------------------------------------------------------- tests

@(test) test_site_class :: proc(t: ^testing.T) {
	testing.expect_value(t, site_class("www.youtube.com"), Site_Class.Video)
	testing.expect_value(t, site_class("music.youtube.com"), Site_Class.Music)
	testing.expect_value(t, site_class("m.youtube.com"), Site_Class.Video)
	testing.expect_value(t, site_class("notyoutube.com"), Site_Class.Other)
	testing.expect_value(t, site_class("odin-lang.org"), Site_Class.Reference)
	testing.expect(t, plays_media(.Video) && plays_media(.Music) && !plays_media(.Reference))
}

@(test) test_resolve :: proc(t: ^testing.T) {
	tabs := []W_Tab{
		{id = 1, title = "Odin Programming Language", host = "odin-lang.org", state = .Live, site = .Reference, current = true},
		{id = 2, title = "lofi beats - YouTube", host = "youtube.com", state = .Resting, site = .Video},
		{id = 3, title = "Rust talk - YouTube", host = "youtube.com", state = .Resting, site = .Video},
		{id = 4, title = "", host = "", state = .Start},
	}
	w := World{tabs = tabs, spaces = {{id = "", name = "Home"}, {id = "w", name = "Work"}}, cur_tab = 1}
	id, how, _ := resolve_tab(&w, "the odin tab")
	testing.expect(t, id == 1 && how == .Found)
	id, how, _ = resolve_tab(&w, "this tab")
	testing.expect(t, id == 1 && how == .Found)
	id, how, _ = resolve_tab(&w, "lofi")
	testing.expect(t, id == 2 && how == .Found)
	_, amb, others := resolve_tab(&w, "the video tab")
	testing.expect_value(t, amb, Resolve.Ambiguous)
	testing.expect_value(t, len(others), 2)
	_, none, _ := resolve_tab(&w, "banana")
	testing.expect_value(t, none, Resolve.None)
	id, how, _ = resolve_tab(&w, "tab 3")
	testing.expect(t, id == 3 && how == .Found)
	// a number too long for a tab never wraps round to one
	id, how, _ = resolve_tab(&w, "tab 18446744073709551617")
	testing.expectf(t, how != .Found, "a huge number found tab %d", id)
	id, how, _ = resolve_tab(&w, "#18446744073709551619")
	testing.expectf(t, how != .Found, "a huge number found tab %d", id)
	sid, show := resolve_space(&w, "the work space")
	testing.expect(t, sid == "w" && show == .Found)
	_, show = resolve_space(&w, "holiday")
	testing.expect_value(t, show, Resolve.None)
}

@(test) test_world_apply :: proc(t: ^testing.T) {
	tabs := []W_Tab{{id = 1, title = "Odin", host = "odin-lang.org", state = .Live, current = true}}
	w := World{tabs = tabs, spaces = {{id = "", name = "Home"}}, cur_tab = 1}
	world_apply(&w, Call{tool = "finish_tab", args = {{"tab", "odin"}}})
	testing.expect_value(t, len(w.tabs), 0)
	testing.expect_value(t, w.cur_tab, 0)
	world_apply(&w, Call{tool = "new_space", args = {{"name", "Trip"}}})
	testing.expect_value(t, len(w.spaces), 2)
	_, ok := world_space_named(&w, "trip")
	testing.expect(t, ok)
	world_apply(&w, Call{tool = "open_url", args = {{"url", "https://youtube.com/"}}})
	testing.expect_value(t, len(w.tabs), 1)
	testing.expect_value(t, w.tabs[0].site, Site_Class.Video)
}
