// Iris's Rust core (core/src/store.rs, lib.rs): the store, behind a flat C
// interface. tools/abi_rust.nim checks these against the Rust.
package iris

import "core:encoding/json"
import "core:strings"

foreign import core "system:iris_core"

Store :: struct {}

@(default_calling_convention = "c")
foreign core {
	iris_core_version :: proc() -> cstring ---
	iris_string_free :: proc(s: cstring) ---
	iris_store_open :: proc(path: cstring) -> ^Store ---
	iris_store_close :: proc(s: ^Store) ---
	iris_store_meta_get :: proc(s: ^Store, key: cstring) -> cstring ---
	iris_store_meta_set :: proc(s: ^Store, key: cstring, value: cstring) -> bool ---
	iris_store_containers :: proc(s: ^Store) -> cstring ---
	iris_store_container_put :: proc(s: ^Store, id, name, color, icon: cstring, pos: i64) -> bool ---
	iris_store_container_delete :: proc(s: ^Store, id: cstring) -> bool ---
	iris_store_shields_off :: proc(s: ^Store) -> cstring ---
	iris_store_shields_set :: proc(s: ^Store, host: cstring, off: bool) -> bool ---
	iris_store_visit :: proc(s: ^Store, url, title: cstring, now: i64) -> bool ---
	iris_store_set_title :: proc(s: ^Store, url, title: cstring) -> bool ---
	iris_store_suggest :: proc(s: ^Store, query: cstring, limit: i64, now: i64) -> cstring ---
	iris_store_top :: proc(s: ^Store, limit: i64, now: i64) -> cstring ---
	iris_store_history_clear :: proc(s: ^Store, since: i64) -> bool ---
}

@(private="file") db: ^Store

@(private="file") cs :: proc(s: string) -> cstring { return strings.clone_to_cstring(s, context.temp_allocator) }

/// a string the core made, copied, and the core's freed
@(private="file") take :: proc(p: cstring, allocator := context.temp_allocator) -> string {
	if p == nil do return ""
	s := strings.clone(string(p), allocator)
	iris_string_free(p)
	return s
}

store_open :: proc() -> bool {
	db = iris_store_open(cs(data_path("iris.db", context.temp_allocator)))
	return db != nil
}

store_close :: proc() {
	if db != nil do iris_store_close(db)
	db = nil
}

meta_get :: proc(key: string, allocator := context.temp_allocator) -> string {
	if db == nil do return ""
	return take(iris_store_meta_get(db, cs(key)), allocator)
}

meta_set :: proc(key, value: string) {
	if db != nil do iris_store_meta_set(db, cs(key), cs(value))
}

Stored_Container :: struct {
	id, name, color, icon: string,
}

store_containers :: proc(allocator := context.allocator) -> []Stored_Container {
	if db == nil do return nil
	text := take(iris_store_containers(db))
	out: []Stored_Container
	json.unmarshal_string(text, &out, allocator = allocator)
	return out
}

store_container_put :: proc(c: Stored_Container, pos: int) -> bool {
	if db == nil do return false
	return iris_store_container_put(db, cs(c.id), cs(c.name), cs(c.color), cs(c.icon), i64(pos))
}

store_container_delete :: proc(id: string) {
	if db != nil do iris_store_container_delete(db, cs(id))
}

store_shields_off :: proc(allocator := context.allocator) -> []string {
	if db == nil do return nil
	out: []string
	json.unmarshal_string(take(iris_store_shields_off(db)), &out, allocator = allocator)
	return out
}

store_shields_set :: proc(host: string, off: bool) {
	if db != nil do iris_store_shields_set(db, cs(host), off)
}

store_visit :: proc(url, title: string) {
	if db != nil do iris_store_visit(db, cs(url), cs(title), now_unix())
}

Suggestion :: struct {
	url, title: string,
}

store_suggest :: proc(query: string, limit: int, allocator := context.temp_allocator) -> []Suggestion {
	if db == nil do return nil
	out: []Suggestion
	json.unmarshal_string(take(iris_store_suggest(db, cs(query), i64(limit), now_unix())), &out, allocator = allocator)
	return out
}

store_top :: proc(limit: int, allocator := context.temp_allocator) -> []Suggestion {
	if db == nil do return nil
	out: []Suggestion
	json.unmarshal_string(take(iris_store_top(db, i64(limit), now_unix())), &out, allocator = allocator)
	return out
}

store_history_clear :: proc(since: i64 = 0) {
	if db != nil do iris_store_history_clear(db, since)
}

