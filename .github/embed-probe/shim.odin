package iris

import "core:os"
import "core:strings"
import "core:path/filepath"

Embedder :: struct {
	name:  string,
	dim:   int,
	embed: proc(text: string, out: []f32) -> bool,
}
embedder: Maybe(Embedder)

env :: proc(k: string) -> string { return os.get_env(k, context.temp_allocator) }
home_dir :: proc() -> string { h := env("HOME"); return len(h) > 0 ? h : "/" }
data_dir :: proc() -> string { return join({home_dir(), ".local/share/iris"}) }
make_dirs :: proc(p: string) { if p != "" && !os.exists(p) do os.make_directory_all(p) }
read_file :: proc(path: string, allocator := context.allocator) -> ([]u8, bool) {
	d, err := os.read_entire_file(path, allocator)
	return d, err == nil
}
join :: proc(parts: []string, allocator := context.allocator) -> string {
	s, _ := filepath.join(parts, allocator)
	return s
}
write_file :: proc(path: string, data: []u8) -> bool {
	return os.write_entire_file(path, data) == nil
}
