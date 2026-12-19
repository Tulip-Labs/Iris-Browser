// Small things every part of Iris uses: the environment, Iris's folders,
// files, JSON strings, the clock, and opening things with the desktop.
package iris

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "core:testing"

foreign import gio "system:gio-2.0"

@(default_calling_convention = "c")
foreign gio {
	g_app_info_launch_default_for_uri :: proc(uri: cstring, ctx: rawptr, err: ^^GError) -> gboolean ---
}

APP_ID :: "io.github.tulip_labs.Iris"
REPO :: "Tulip-Labs/Iris-Browser"

env :: proc(name: string) -> string {
	return os.get_env_alloc(name, context.temp_allocator)
}

join :: proc(parts: []string, allocator := context.allocator) -> string {
	s, _ := filepath.join(parts, allocator)
	return s
}

/// Iris's data folder ($XDG_DATA_HOME/iris, or what IRIS_DATA_DIR names)
data_dir :: proc() -> string {
	@(static) cached: string
	if len(cached) > 0 do return cached
	if d := env("IRIS_DATA_DIR"); len(d) > 0 {
		cached = strings.clone(d)
	} else if d := env("XDG_DATA_HOME"); len(d) > 0 {
		cached = join({d, "iris"})
	} else {
		cached = join({env("HOME"), ".local", "share", "iris"})
	}
	make_dirs(cached)
	return cached
}

data_path :: proc(name: string, allocator := context.allocator) -> string {
	return join({data_dir(), name}, allocator)
}

make_dirs :: proc(dir: string) {
	if len(dir) == 0 || os.exists(dir) do return
	os.make_directory_all(dir, {.Read_User, .Write_User, .Execute_User})
}

write_file :: proc(path: string, data: []u8) -> bool {
	tmp := strings.concatenate({path, ".tmp"}, context.temp_allocator)
	if os.write_entire_file(tmp, data) != nil do return false
	return os.rename(tmp, path) == nil
}

read_file :: proc(path: string, allocator := context.allocator) -> (string, bool) {
	b, err := os.read_entire_file(path, allocator)
	if err != nil do return "", false
	return string(b), true
}

/// s as a JSON string, with its quotes
json_str :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '"')
	for r in s {
		switch r {
		case '"': strings.write_string(&b, `\"`)
		case '\\': strings.write_string(&b, `\\`)
		case '\n': strings.write_string(&b, `\n`)
		case '\r': strings.write_string(&b, `\r`)
		case '\t': strings.write_string(&b, `\t`)
		case:
			if r < 0x20 {
				fmt.sbprintf(&b, "\\u%04x", int(r))
			} else {
				strings.write_rune(&b, r)
			}
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

/// seconds since the epoch (history, the store)
now_unix :: proc() -> i64 {
	ts, _ := linux.clock_gettime(.REALTIME)
	return i64(ts.time_sec)
}

/// the monotonic clock in seconds, for animations
now_s :: proc() -> f64 { return mono_s() }

downloads_dir :: proc() -> string {
	if d := env("XDG_DOWNLOAD_DIR"); len(d) > 0 do return d
	return join({env("HOME"), "Downloads"}, context.temp_allocator)
}

/// opens a file or address with the desktop (through the portal in a Flatpak)
open_with_desktop :: proc(uri: string) {
	u := uri
	if strings.has_prefix(u, "/") do u = strings.concatenate({"file://", u}, context.temp_allocator)
	g_app_info_launch_default_for_uri(strings.clone_to_cstring(u, context.temp_allocator), nil, nil)
}

/// at most n bytes of s, cut on a character's boundary
clip :: proc(s: string, n: int) -> string {
	if len(s) <= n do return s
	i := n
	for i > 0 && (s[i] & 0xC0) == 0x80 do i -= 1
	return s[:i]
}

/// the desktop copied something: the engine's pages paste it
clipboard_from_desktop :: proc(text: string) {
	engine_clipboard(text)
}

/// the host of an address ("" if none), without www.
url_host :: proc(u: string) -> string {
	s := u
	if i := strings.index(s, "://"); i >= 0 do s = s[i + 3:]
	if i := strings.index_any(s, "/?#"); i >= 0 do s = s[:i]
	if i := strings.last_index_byte(s, '@'); i >= 0 do s = s[i + 1:]
	if i := strings.last_index_byte(s, ':'); i >= 0 && !strings.contains(s, "]") do s = s[:i]
	return strings.trim_prefix(s, "www.")
}

/// what was typed in the address bar: an address to load, or a search
resolve_input :: proc(text: string, allocator := context.allocator) -> string {
	t := strings.trim_space(text)
	if len(t) == 0 do return ""
	if strings.contains(t, "://") || strings.has_prefix(t, "about:") || strings.has_prefix(t, "falkon:") || strings.has_prefix(t, "file:") || strings.has_prefix(t, "data:") {
		return strings.clone(t, allocator)
	}
	if strings.has_prefix(t, "/") do return strings.concatenate({"file://", t}, allocator)
	looks_like_host := !strings.contains_any(t, " \t") && (strings.contains(t, ".") || strings.has_prefix(t, "localhost")) && !strings.has_suffix(t, ".")
	if looks_like_host {
		// a machine on this network (localhost, an address of numbers) speaks http more often than not
		h := t
		if i := strings.index_any(h, ":/"); i >= 0 do h = h[:i]
		local := h == "localhost" || strings.has_suffix(h, ".local") || strings.trim(h, "0123456789.") == ""
		return strings.concatenate({local ? "http://" : "https://", t}, allocator)
	}
	return search_url(t, allocator)
}

/// a search for text with the engine the user picked
search_url :: proc(text: string, allocator := context.allocator) -> string {
	q := url_encode(text, context.temp_allocator)
	return strings.concatenate({SEARCH_ENGINES[app.settings.search].url, q}, allocator)
}

url_encode :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for c in transmute([]u8)s {
		switch c {
		case 'A' ..= 'Z', 'a' ..= 'z', '0' ..= '9', '-', '_', '.', '~':
			strings.write_byte(&b, c)
		case ' ':
			strings.write_byte(&b, '+')
		case:
			fmt.sbprintf(&b, "%%%02X", c)
		}
	}
	return strings.to_string(b)
}

/// the address as the bar shows it while not editing: no scheme, no trailing slash
display_url :: proc(u: string, allocator := context.temp_allocator) -> string {
	s := u
	for p in ([?]string{"https://", "http://"}) do s = strings.trim_prefix(s, p)
	s = strings.trim_prefix(s, "www.")
	if strings.count(s, "/") == 1 do s = strings.trim_suffix(s, "/")
	return strings.clone(s, allocator)
}

/// #rrggbb as a colour
hex_color :: proc(h: string, alpha: f32 = 1) -> [4]f32 {
	s := strings.trim_prefix(h, "#")
	if len(s) != 6 do return {0.5, 0.5, 0.5, alpha}
	v: [3]f32
	for i in 0 ..< 3 {
		n := 0
		for c in transmute([]u8)s[i * 2:i * 2 + 2] {
			d := 0
			switch c {
			case '0' ..= '9': d = int(c - '0')
			case 'a' ..= 'f': d = int(c - 'a' + 10)
			case 'A' ..= 'F': d = int(c - 'A' + 10)
			}
			n = n * 16 + d
		}
		v[i] = f32(n) / 255
	}
	return {v[0], v[1], v[2], alpha}
}

with_alpha :: proc(c: [4]f32, a: f32) -> [4]f32 { return {c.r, c.g, c.b, c.a * a} }

mix :: proc(a, b: [4]f32, t: f32) -> [4]f32 { return a + (b - a) * t }

/// a colour as #rrggbb (the engine's stage)
color_hex :: proc(c: [4]f32, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("#%02x%02x%02x", int(c.r * 255 + 0.5), int(c.g * 255 + 0.5), int(c.b * 255 + 0.5), allocator = allocator)
}

@(test) test_resolve_input :: proc(t: ^testing.T) {
	app.settings.search = 0
	testing.expect_value(t, resolve_input("example.com", context.temp_allocator), "https://example.com")
	testing.expect_value(t, resolve_input("127.0.0.1:8765/a", context.temp_allocator), "http://127.0.0.1:8765/a")
	testing.expect_value(t, resolve_input("localhost:3000", context.temp_allocator), "http://localhost:3000")
	testing.expect_value(t, resolve_input("https://kde.org/x", context.temp_allocator), "https://kde.org/x")
	testing.expect_value(t, resolve_input("falkon:about", context.temp_allocator), "falkon:about")
	testing.expect_value(t, resolve_input("odin lang", context.temp_allocator), "https://www.google.com/search?udm=50&q=odin+lang")
	testing.expect_value(t, resolve_input("a & b", context.temp_allocator), "https://www.google.com/search?udm=50&q=a+%26+b")
	testing.expect_value(t, resolve_input("   ", context.temp_allocator), "")
}

@(test) test_urls :: proc(t: ^testing.T) {
	testing.expect_value(t, url_host("https://www.kde.org:443/path?q#f"), "kde.org")
	testing.expect_value(t, url_host("http://user@host.example/x"), "host.example")
	testing.expect_value(t, display_url("https://www.kde.org/"), "kde.org")
	testing.expect_value(t, display_url("https://kde.org/a/b"), "kde.org/a/b")
	c := hex_color("#7c3aed")
	testing.expect(t, abs(c.r - 0.486) < 0.01 && abs(c.b - 0.929) < 0.01)
	testing.expect_value(t, clip("héllo", 2), "h")
}

@(test) test_shields_sites :: proc(t: ^testing.T) {
	app.settings.shields = .Standard
	append(&app.shields_off, "example.com")
	defer clear(&app.shields_off)
	testing.expect(t, !shields_on_for("https://example.com/a"))
	testing.expect(t, !shields_on_for("https://news.example.com/"))
	testing.expect(t, shields_on_for("https://notexample.com/"))
	app.settings.shields = .Off
	testing.expect(t, !shields_on_for("https://kde.org/"))
	app.settings.shields = .Standard
}
