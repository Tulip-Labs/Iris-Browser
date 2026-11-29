// The library: chats, page history and bookmarks, kept by the Rust core in
// one SQLite file (iris.db, core/src/store.rs) with search across all three.
// These wrappers turn its JSON into Odin values. The WPE build has no core,
// so there lib_open() is false and the chat falls back to chats.json.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

Lib_Chat :: struct { id: i64, title: string, updated: i64 }
Lib_Page :: struct { url, title: string, visits, last: i64 } // a visited page
Lib_Bookmark :: struct { url, title: string, added: i64 }
Lib_Found :: struct { kind, ref, title, snippet: string } // kind: chat, history, bookmark

now_seconds :: proc() -> i64 { return time.to_unix_seconds(time.now()) }

@(private="file") rows_of :: proc($T: typeid, j: string) -> []T {
	out: [dynamic]T
	if len(j) > 0 && json.unmarshal(transmute([]u8)j, &out, allocator = context.temp_allocator) != nil do return nil
	return out[:]
}

when ENGINE_CEF {

@(private="file") store: ^Lib_Store

/// opens iris.db the first time (main does, at start: history, bookmarks and
/// search only work on an open library); false if it cannot be opened
lib_open :: proc() -> bool {
	if store != nil do return true
	store = iris_store_open(strings.clone_to_cstring(data_path("iris.db"), context.temp_allocator))
	return store != nil
}

/// for tests: opens a library at a path of the test's own
lib_open_at :: proc(path: string) -> bool {
	lib_close()
	store = iris_store_open(strings.clone_to_cstring(path, context.temp_allocator))
	return store != nil
}

lib_close :: proc() {
	if store != nil do iris_store_close(store)
	store = nil
}

lib_meta_get :: proc(key: string) -> string {
	if !lib_open() do return ""
	return take_string(iris_store_meta_get(store, strings.clone_to_cstring(key, context.temp_allocator)), context.temp_allocator)
}

lib_meta_set :: proc(key, value: string) -> bool {
	if !lib_open() do return false
	return iris_store_meta_set(store, strings.clone_to_cstring(key, context.temp_allocator), strings.clone_to_cstring(value, context.temp_allocator))
}

lib_chat_new :: proc() -> i64 {
	if !lib_open() do return 0
	return iris_store_chat_new(store, now_seconds())
}

/// msgs_json: a JSON array of messages; replaces the chat's messages
lib_chat_save :: proc(id: i64, title, msgs_json: string) -> bool {
	if !lib_open() do return false
	return iris_store_chat_save(store, id, strings.clone_to_cstring(title, context.temp_allocator), strings.clone_to_cstring(msgs_json, context.temp_allocator), now_seconds())
}

/// the last `limit` chats that have messages, oldest first
lib_chats :: proc(limit: int) -> []Lib_Chat {
	if !lib_open() do return nil
	return rows_of(Lib_Chat, take_string(iris_store_chats(store, i64(limit)), context.temp_allocator))
}

lib_chat_load :: proc(id: i64) -> string {
	if !lib_open() do return "[]"
	return take_string(iris_store_chat_load(store, id), context.temp_allocator)
}

lib_chat_delete :: proc(id: i64) -> bool {
	return lib_open() && iris_store_chat_delete(store, id)
}

/// a page was loaded (count), or its title changed (not count); http and https only
lib_visit :: proc(url, title: string, count: bool) {
	if store == nil do return
	iris_store_visit(store, strings.clone_to_cstring(url, context.temp_allocator), strings.clone_to_cstring(title, context.temp_allocator), count, now_seconds())
}

lib_history :: proc(limit: int) -> []Lib_Page {
	if store == nil do return nil
	return rows_of(Lib_Page, take_string(iris_store_history(store, i64(limit)), context.temp_allocator))
}

/// forgets what was visited before `before` (unix seconds); how many
lib_history_clear :: proc(before: i64) -> int {
	if store == nil do return 0
	return int(iris_store_history_clear(store, before))
}

lib_bookmark_set :: proc(url, title: string, on: bool) -> bool {
	if store == nil do return false
	return iris_store_bookmark_set(store, strings.clone_to_cstring(url, context.temp_allocator), strings.clone_to_cstring(title, context.temp_allocator), on, now_seconds())
}

lib_is_bookmarked :: proc(url: string) -> bool {
	return store != nil && iris_store_is_bookmarked(store, strings.clone_to_cstring(url, context.temp_allocator))
}

lib_bookmarks :: proc() -> []Lib_Bookmark {
	if store == nil do return nil
	return rows_of(Lib_Bookmark, take_string(iris_store_bookmarks(store), context.temp_allocator))
}

/// chats, history and bookmarks that match the words, best first
lib_search :: proc(query: string, limit: int) -> []Lib_Found {
	if store == nil do return nil
	return rows_of(Lib_Found, take_string(iris_store_search(store, strings.clone_to_cstring(query, context.temp_allocator), i64(limit)), context.temp_allocator))
}

/// for the render check: forgets the file and the open handle
lib_reset_for_check :: proc() {
	lib_close()
	p := data_path("iris.db")
	os.remove(p)
	os.remove(strings.concatenate({p, "-wal"}, context.temp_allocator))
	os.remove(strings.concatenate({p, "-shm"}, context.temp_allocator))
}

} else {

lib_open :: proc() -> bool { return false }
lib_close :: proc() {}
lib_open_at :: proc(path: string) -> bool { return false }
lib_meta_get :: proc(key: string) -> string { return "" }
lib_meta_set :: proc(key, value: string) -> bool { return false }
lib_chat_new :: proc() -> i64 { return 0 }
lib_chat_save :: proc(id: i64, title, msgs_json: string) -> bool { return false }
lib_chats :: proc(limit: int) -> []Lib_Chat { return nil }
lib_chat_load :: proc(id: i64) -> string { return "[]" }
lib_chat_delete :: proc(id: i64) -> bool { return false }
lib_visit :: proc(url, title: string, count: bool) {}
lib_history :: proc(limit: int) -> []Lib_Page { return nil }
lib_history_clear :: proc(before: i64) -> int { return 0 }
lib_bookmark_set :: proc(url, title: string, on: bool) -> bool { return false }
lib_is_bookmarked :: proc(url: string) -> bool { return false }
lib_bookmarks :: proc() -> []Lib_Bookmark { return nil }
lib_search :: proc(query: string, limit: int) -> []Lib_Found { return nil }
lib_reset_for_check :: proc() {}

}

when ENGINE_CEF {

@(test) test_library_round_trip :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/iris-lib-test-%d", os.get_pid())
	os.make_directory_all(dir)
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/iris.db", dir)
	testing.expect(t, lib_open_at(path))
	defer lib_close()

	// a chat with every kind of message, as the interface keeps it
	c: Chat
	push(&c, {kind = .Day, text = "NOV 29"})
	push(&c, {kind = .User, text = "what is the capital of france"})
	push(&c, {kind = .Nodes, nodes = nodes_of({.Search, "Search the web", "capital of france", "", .Done})})
	push(&c, {kind = .Result, result = {thumb = "paris", title = "Paris", source = "wikipedia.org", blurb = "The capital of France.", url = "https://en.wikipedia.org/wiki/Paris"}})
	data, err := json.marshal(c.msgs[:], {use_enum_names = true}, context.temp_allocator)
	testing.expect(t, err == nil)
	id := lib_chat_new()
	testing.expect(t, id > 0)
	testing.expect(t, lib_chat_save(id, "what is the capital of france", string(data)))
	// nothing yet in the list for a chat with no messages
	empty := lib_chat_new()
	testing.expect(t, empty > 0 && empty != id)

	rows := lib_chats(40)
	testing.expect_value(t, len(rows), 1)
	testing.expect_value(t, rows[0].id, id)
	testing.expect_value(t, rows[0].title, "what is the capital of france")

	// read back: the same messages, enums by name
	back: [dynamic]Chat_Msg
	defer delete(back)
	testing.expect(t, json.unmarshal(transmute([]u8)lib_chat_load(id), &back, allocator = context.temp_allocator) == nil)
	testing.expect_value(t, len(back), 4)
	testing.expect_value(t, back[2].nodes[0].state, Node_State.Done)
	testing.expect_value(t, back[2].nodes[0].icon, Icon.Search)
	testing.expect_value(t, back[3].result.url, "https://en.wikipedia.org/wiki/Paris")

	// the words of a chat are searchable; the address of a result card is not
	// (https appears only there)
	hits := lib_search("capit fra", 10)
	testing.expect(t, len(hits) > 0 && hits[0].kind == "chat")
	testing.expect_value(t, len(lib_search("https", 10)), 0)

	// history: a load counts, a title change does not; only the web is kept
	lib_visit("https://odin-lang.org/", "", true)
	lib_visit("https://odin-lang.org/", "Odin Programming Language", false)
	lib_visit("file:///tmp/x.html", "x", true)
	h := lib_history(10)
	testing.expect_value(t, len(h), 1)
	testing.expect_value(t, h[0].visits, 1)
	testing.expect_value(t, h[0].title, "Odin Programming Language")
	hits = lib_search("odin lang", 10)
	testing.expect(t, len(hits) == 1 && hits[0].kind == "history")
	testing.expect_value(t, lib_history_clear(max(i64)), 1)
	testing.expect_value(t, len(lib_history(10)), 0)

	// bookmarks
	testing.expect(t, !lib_is_bookmarked("https://odin-lang.org/"))
	testing.expect(t, lib_bookmark_set("https://odin-lang.org/", "Odin", true))
	testing.expect(t, lib_is_bookmarked("https://odin-lang.org/"))
	testing.expect_value(t, len(lib_bookmarks()), 1)
	testing.expect(t, lib_bookmark_set("https://odin-lang.org/", "", false))
	testing.expect_value(t, len(lib_bookmarks()), 0)

	// the last open chat is remembered
	testing.expect(t, lib_meta_set("cur", fmt.tprintf("%d", id)))
	testing.expect_value(t, lib_meta_get("cur"), fmt.tprintf("%d", id))
	testing.expect(t, lib_chat_delete(id))
	testing.expect_value(t, len(lib_chats(40)), 0)
}

}
