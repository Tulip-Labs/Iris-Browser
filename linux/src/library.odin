// The library: chats, kept by the Rust core in one SQLite file (iris.db,
// core/src/store.rs) with search over what was said. Iris keeps no page
// history and no bookmarks.
// These wrappers turn its JSON into Odin values. If the file cannot be opened,
// lib_open() is false and the chat falls back to chats.json.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

Lib_Chat :: struct { id: i64, title: string, updated: i64 }
Lib_Found :: struct { kind, ref, title, snippet: string } // kind: chat

now_seconds :: proc() -> i64 { return time.to_unix_seconds(time.now()) }

@(private="file") rows_of :: proc($T: typeid, j: string) -> []T {
	out: [dynamic]T
	if len(j) > 0 && json.unmarshal(transmute([]u8)j, &out, allocator = context.temp_allocator) != nil do return nil
	return out[:]
}


@(private="file") store: ^Lib_Store

/// opens iris.db the first time (main does, at start: search only works on an
/// open library); false if it cannot be opened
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

/// chats that match the words, best first
lib_search :: proc(query: string, limit: int) -> []Lib_Found {
	if store == nil do return nil
	return rows_of(Lib_Found, take_string(iris_store_search(store, strings.clone_to_cstring(query, context.temp_allocator), i64(limit)), context.temp_allocator))
}

/// the vector the embedding model `model` made of `text` in chat `chat`, if the
/// library has kept it (it opens nothing: no library, no cache)
lib_vec_get :: proc(chat: i64, model, text: string, out: []f32) -> bool {
	if store == nil || chat <= 0 || len(out) == 0 do return false
	return iris_store_vec_get(store, chat, strings.clone_to_cstring(model, context.temp_allocator), strings.clone_to_cstring(text, context.temp_allocator), raw_data(out), uint(len(out)))
}

/// keeps that vector with the chat (it goes when the chat does)
lib_vec_put :: proc(chat: i64, model, text: string, v: []f32) -> bool {
	if store == nil || chat <= 0 || len(v) == 0 do return false
	return iris_store_vec_put(store, chat, strings.clone_to_cstring(model, context.temp_allocator), strings.clone_to_cstring(text, context.temp_allocator), raw_data(v), uint(len(v)))
}

/// for the render check: forgets the file and the open handle
lib_reset_for_check :: proc() {
	lib_close()
	p := data_path("iris.db")
	os.remove(p)
	os.remove(strings.concatenate({p, "-wal"}, context.temp_allocator))
	os.remove(strings.concatenate({p, "-shm"}, context.temp_allocator))
}




/// tests that open a library of their own take this (the library is one global, tests run side by side)
lib_test_mutex: sync.Mutex

@(test) test_library_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&lib_test_mutex)
	defer sync.mutex_unlock(&lib_test_mutex)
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

	// the last open chat is remembered
	// a vector kept for a text of the chat, found again, and gone with the chat
	vec := []f32{0.5, -1, 2}
	got: [3]f32
	testing.expect(t, !lib_vec_get(id, "m", "what is the capital of france", got[:]))
	testing.expect(t, lib_vec_put(id, "m", "what is the capital of france", vec))
	testing.expect(t, lib_vec_get(id, "m", "what is the capital of france", got[:]) && got == [3]f32{0.5, -1, 2})
	testing.expect(t, !lib_vec_get(id, "m2", "what is the capital of france", got[:]), "another model")
	testing.expect(t, !lib_vec_put(id + 1000, "m", "x", vec), "no such chat")
	testing.expect(t, lib_meta_set("cur", fmt.tprintf("%d", id)))
	testing.expect_value(t, lib_meta_get("cur"), fmt.tprintf("%d", id))
	testing.expect(t, lib_chat_delete(id))
	testing.expect(t, !lib_vec_get(id, "m", "what is the capital of france", got[:]), "the vector went with the chat")
	testing.expect_value(t, len(lib_chats(40)), 0)
}

