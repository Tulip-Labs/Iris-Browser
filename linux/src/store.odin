// Where Iris keeps things: ~/.local/share/iris (settings, history, the
// session, containers, compiled shields) and ~/.cache/iris; inside the
// Flatpak these are the app's own folders. Files are JSON, written through
// a temporary file so a crash never leaves half of one.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

env :: proc(k: string) -> string {
	return os.get_env(k, context.temp_allocator)
}

home_dir :: proc() -> string {
	h := env("HOME")
	return len(h) > 0 ? h : "/"
}

@(private="file") xdg :: proc(var, fallback: string) -> string {
	v := env(var)
	base := len(v) > 0 ? v : join({home_dir(), fallback}, context.temp_allocator)
	return join({base, "iris"})
}

data_dir :: proc() -> string {
	@(static) d: string
	if d == "" do d = xdg("XDG_DATA_HOME", ".local/share")
	return d
}

cache_dir :: proc() -> string {
	@(static) d: string
	if d == "" do d = xdg("XDG_CACHE_HOME", ".cache")
	return d
}

/// the Downloads folder (XDG_DOWNLOAD_DIR in user-dirs.dirs, else ~/Downloads)
downloads_dir :: proc() -> string {
	@(static) d: string
	if d != "" do return d
	cfg := env("XDG_CONFIG_HOME")
	if len(cfg) == 0 do cfg = join({home_dir(), ".config"}, context.temp_allocator)
	if text, ok := read_file(join({cfg, "user-dirs.dirs"}, context.temp_allocator), context.temp_allocator); ok {
		s := string(text)
		for line in strings.split_lines_iterator(&s) {
			if !strings.has_prefix(line, "XDG_DOWNLOAD_DIR=") do continue
			v := strings.trim(line[len("XDG_DOWNLOAD_DIR="):], "\" ")
			v, _ = strings.replace_all(v, "$HOME", home_dir(), context.temp_allocator)
			// an empty or relative folder would put files where Iris started
			if !strings.has_prefix(v, "/") do break
			d = strings.clone(v)
			return d
		}
	}
	d = join({home_dir(), "Downloads"})
	return d
}

data_path :: proc(name: string, allocator := context.temp_allocator) -> string {
	return join({data_dir(), name}, allocator)
}

make_dirs :: proc(p: string) {
	if p != "" && !os.exists(p) do os.make_directory_all(p)
}

/// a whole file, or false
read_file :: proc(path: string, allocator := context.allocator) -> ([]u8, bool) {
	d, err := os.read_entire_file(path, allocator)
	return d, err == nil
}

/// path parts joined with /
join :: proc(parts: []string, allocator := context.allocator) -> string {
	s, _ := filepath.join(parts, allocator)
	return s
}

/// writes a file whole, through a temporary one that reaches the disk
/// before it takes the file's place (a power cut leaves the old file or the
/// new one, never an empty one). Readable by you alone: your history and
/// session are nobody else's.
write_file :: proc(path: string, data: []u8) -> bool {
	make_dirs(filepath.dir(path))
	tmp := strings.concatenate({path, ".tmp"}, context.temp_allocator)
	// one left by a crash goes first: opening it would keep its old permissions
	// (which may not be yours alone), or follow it if it were a link
	os.remove(tmp)
	f, err := os.open(tmp, os.O_WRONLY | os.O_CREATE | os.O_TRUNC, {.Read_User, .Write_User})
	if err != nil do return false
	_, werr := os.write(f, data)
	if werr == nil do werr = os.sync(f)
	if cerr := os.close(f); werr == nil do werr = cerr
	if werr != nil {
		os.remove(tmp)
		return false
	}
	return os.rename(tmp, path) == nil
}

/// a file Iris can no longer read (cut short by a full disk, edited by hand,
/// or written by a newer Iris) is moved aside as NAME.broken before Iris
/// starts afresh: the next save would otherwise write over the only copy of
/// your settings or history
load_json :: proc($T: typeid, name: string) -> (v: T, ok: bool) {
	return load_json_file(T, data_path(name))
}

load_json_file :: proc($T: typeid, path: string) -> (v: T, ok: bool) {
	data := read_file(path, context.temp_allocator) or_return
	if err := json.unmarshal(data, &v); err != nil {
		_ = os.rename(path, broken_path(path))
		return {}, false
	}
	return v, true
}

/// where a file Iris could not read is kept
broken_path :: proc(path: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({path, ".broken"}, allocator)
}

save_json :: proc(name: string, v: any) {
	data, err := json.marshal(v, {pretty = true}, context.temp_allocator)
	if err == nil do write_file(data_path(name), data)
}

now_s :: proc() -> f64 {
	return f64(time.now()._nsec) / 1e9
}

// ---------------------------------------------------------------- settings

Saved_Tab :: struct {
	url:       string,
	title:     string,
	container: string,
	pinned:    bool,
	/// its workspace's id ("" the first one)
	space:     string,
}

/// a workspace (as in Zen): a named set of tabs. The first one, Home, is
/// implicit (id "").
Space :: struct {
	id:   string,
	name: string,
}

Settings :: struct {
	shields:           bool,
	/// sites where the shield is off
	shieldsOff:        [dynamic]string,
	/// the pages open when Iris last closed, to open again
	session:           [dynamic]Saved_Tab,
	lastUpdateCheck:   f64,
	/// YouTube sends H.264 instead of VP9 or AV1 (much lighter)
	lightVideo:        bool,
	/// how hard Shields block
	shieldLevel:       Level,
	/// which of Iris's changes to the settings this file has had (see
	/// settings_migrate)
	settingsRev:       int,
	/// 2.3: the tab strip and bar hidden until the pointer reaches the top
	compact:           bool,
	/// http addresses are tried over https first
	httpsOnly:         bool,
	/// history, cookies, site data and the session go when Iris closes
	clearOnExit:       bool,
	/// the workspaces after the first (Home), and the one you are in
	spaces:            [dynamic]Space,
	space:             string,
	/// the accent of the paper design: iris, rose, moss, sky or clay
	palette:           string,
	/// "light" (the default), "dark", or "system" (follows the desktop)
	theme:             string,
	/// voice: Iris's replies are read aloud (off until you turn it on; needs the voice installed)
	speakReplies:      bool,
	/// the small local model that understands sentences (fgemma.odin) is not used (it is on once it is installed)
	localModelOff:     bool,
}

/// 1: Shields at the ultra level, the new default, once for everyone (a
/// level chosen after that stays)
/// 2: https first, on for everyone (2.3.0)
SETTINGS_REV :: 2

/// brings settings written by an older Iris up to date; true if anything changed
settings_migrate :: proc(s: ^Settings) -> bool {
	if s.settingsRev >= SETTINGS_REV do return false
	if s.settingsRev < 1 do s.shieldLevel = .ultra
	if s.settingsRev < 2 do s.httpsOnly = true
	s.settingsRev = SETTINGS_REV
	return true
}

@(private="file") settings_value: Settings
@(private="file") settings_loaded: bool

settings :: proc() -> ^Settings {
	if !settings_loaded {
		settings_loaded = true
		settings_value = {shields = true, lightVideo = true, shieldLevel = .ultra, settingsRev = SETTINGS_REV, httpsOnly = true}
		if s, ok := load_json(Settings, "settings.json"); ok {
			settings_value = s
			if settings_migrate(&settings_value) do settings_save()
		}
	}
	return &settings_value
}

/// the bytes last written to settings.json: the same again is not written
/// (the session is saved often while you browse, mostly unchanged)
@(private="file") settings_written: []u8

settings_save :: proc() {
	data, err := json.marshal(settings()^, {pretty = true}, context.temp_allocator)
	if err != nil do return
	if settings_written != nil && string(data) == string(settings_written) do return
	if !write_file(data_path("settings.json"), data) do return
	delete(settings_written)
	settings_written = slice.clone(data)
}

/// the saved tabs gone, their strings too
session_clear :: proc(s: ^[dynamic]Saved_Tab) {
	for x in s {
		delete(x.url)
		delete(x.title)
		delete(x.container)
		delete(x.space)
	}
	clear(s)
}

shields_off_for :: proc(site: string) -> bool {
	return slice.contains(settings().shieldsOff[:], site)
}

/// turns the shield off for a site, or back on
toggle_site :: proc(site: string) {
	s := settings()
	for x, i in s.shieldsOff do if x == site {
		ordered_remove(&s.shieldsOff, i)
		settings_save()
		return
	}
	append(&s.shieldsOff, strings.clone(site))
	settings_save()
}

/// at most n bytes of s, never cutting a character in two
clip :: proc(s: string, n: int) -> string {
	if len(s) <= n do return s
	i := n
	for i > 0 && (s[i] & 0xC0) == 0x80 do i -= 1
	return s[:i]
}

// ---------------------------------------------------------------- tests

@(test) test_settings_migrate :: proc(t: ^testing.T) {
	// a profile from before: aggressive (or anything) becomes ultra, once
	old := Settings{shields = true, shieldLevel = .aggressive}
	testing.expect(t, settings_migrate(&old))
	testing.expect_value(t, old.shieldLevel, Level.ultra)
	testing.expect_value(t, old.settingsRev, SETTINGS_REV)
	// 2.3: https first, on for everyone once (turning it off afterwards stays)
	testing.expect(t, old.httpsOnly)
	old.httpsOnly = false
	testing.expect(t, !settings_migrate(&old))
	testing.expect(t, !old.httpsOnly)
	// a level chosen afterwards stays
	old.shieldLevel = .moderate
	testing.expect(t, !settings_migrate(&old))
	testing.expect_value(t, old.shieldLevel, Level.moderate)
	// the file as an older Iris wrote it (the level by name or by number)
	for text in ([?]string{`{"shields": true, "shieldLevel": "aggressive"}`, `{"shields": true, "shieldLevel": 1}`}) {
		s: Settings
		err := json.unmarshal(transmute([]u8)text, &s, allocator = context.temp_allocator)
		testing.expect(t, err == nil)
		settings_migrate(&s)
		testing.expect_value(t, s.shieldLevel, Level.ultra)
	}
}

@(test) test_broken_files_kept :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/iris-test-store-%d", time.now()._nsec)
	defer os.remove_all(dir)
	path := join({dir, "settings.json"}, context.temp_allocator)
	// a good file reads, and stays where it is
	testing.expect(t, write_file(path, transmute([]u8)string(`{"shields": true, "compact": true}`)))
	s, ok := load_json_file(Settings, path)
	testing.expect(t, ok)
	testing.expect(t, s.compact)
	testing.expect(t, os.exists(path))
	// a file cut short is moved aside, never left for the next save to overwrite
	testing.expect(t, write_file(path, transmute([]u8)string(`{"shields": true, "shieldsOff": ["exa`)))
	_, ok = load_json_file(Settings, path)
	testing.expect(t, !ok)
	testing.expect(t, !os.exists(path))
	kept, kok := read_file(broken_path(path), context.temp_allocator)
	testing.expect(t, kok)
	testing.expect_value(t, string(kept), `{"shields": true, "shieldsOff": ["exa`)
	// no file at all is just no file
	_, ok = load_json_file(Settings, join({dir, "none.json"}, context.temp_allocator))
	testing.expect(t, !ok)
}

@(test) test_clip :: proc(t: ^testing.T) {
	testing.expect_value(t, clip("hello", 10), "hello")
	testing.expect_value(t, clip("hello", 3), "hel")
	// "é" is two bytes: it is kept whole or not at all
	testing.expect_value(t, clip("caf\u00e9", 4), "caf")
	testing.expect_value(t, clip("caf\u00e9", 5), "caf\u00e9")
	testing.expect_value(t, clip("\u2713\u2713", 4), "\u2713")
	testing.expect_value(t, clip("", 0), "")
}
