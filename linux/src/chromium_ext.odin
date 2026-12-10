// Extensions in the Chromium engine.
//
// How an extension gets into this browser (measured on Chrome for Testing 160 in CI, see the
// extension section of chromium-view.yml and its log): Extensions.loadUnpacked over the DevTools
// pipe. The Extensions domain answers only with --enable-unsafe-extension-debugging and a pipe, and
// the pipe is Iris's alone. Chrome 160 runs manifest version 3 extensions and refuses version 2
// ("unsupported manifest version"): Iris says so and does not pretend otherwise.
//
// What Iris keeps: <data>/extensions.json (the list: key, name, version, where it came from, on or
// off) and <data>/extensions/<key>/ (the unpacked files of those Iris fetched or unzipped itself; an
// extension added from a folder is loaded where it is). Chromium keeps an unpacked extension's
// storage in the profile, so it stays between runs; extensions are loaded again at each start (a
// DevTools-loaded extension does not outlive the browser).
//
// uBlock Origin Lite: fetched by Iris on first run from the project's own GitHub release (the zip
// uBOLite_<version>.chromium.mv3.zip of github.com/uBlockOrigin/uBOL-home, never redistributed with Iris: it is GPL-3.0, see
// THIRD_PARTY_NOTICES), kept current in the background, off with one switch (Settings.ubolOff).
// Hosts Iris talks to for it: api.github.com, github.com and GitHub's release-asset hosts only,
// and every answer's final host is checked after redirects.
//
// The toolbar: a button for each loaded extension that has an action, drawn by Iris (shell.odin), with the
// badge text and the tooltip read from the extension's service worker (a short attach, an
// evaluate, a detach). The popup and the options page are shown as a pane over the page: they are
// windows of Chromium in Iris's private compositor, made small and floating there; the pane
// is inside the captured output and gets the pointer and keys like the page does.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"

foreign import ext_soup "system:soup-3.0"
foreign import ext_glib "system:glib-2.0"

@(default_calling_convention = "c")
foreign ext_soup {
	@(link_name = "soup_message_get_uri") ext_msg_uri :: proc(msg: ^SoupMessage) -> rawptr ---
}
@(default_calling_convention = "c")
foreign ext_glib {
	@(link_name = "g_uri_get_host") ext_uri_host :: proc(uri: rawptr) -> cstring ---
}

UBOL_KEY :: "ubol"
UBOL_RELEASES :: "https://api.github.com/repos/uBlockOrigin/uBOL-home/releases?per_page=12"
UBOL_DOWNLOADS :: "https://github.com/uBlockOrigin/uBOL-home/releases/download/"
UBOL_MAX_ZIP :: 48 << 20

/// what is kept of an extension between runs
Ext_Rec :: struct {
	key, name, version: string,
	/// "ubol" (fetched by Iris), "zip" (a file or a link), "folder" (loaded where it is)
	source:             string,
	/// the folder that holds manifest.json: relative to <data>/extensions, or absolute
	dir:                string,
	enabled:            bool,
}

Ext_File :: struct {
	items:   [dynamic]Ext_Rec,
	/// when uBO Lite was last looked for (seconds)
	checked: f64,
}

Ext :: struct {
	using rec:    Ext_Rec,
	/// Chromium's id for it while it is loaded
	id:           string,
	badge, title: string,
	popup, options: string, // pages of the extension (from its manifest), "" when it has none
	has_action:   bool,
	loaded, loading, failed: bool,
}

/// who blocks requests: Iris's own engine through the DevTools Fetch domain, uBlock Origin Lite, or no one
Shield_Engine :: enum u8 { None, Fetch, Ubol }

@(private="file") exts: [dynamic]Ext
@(private="file") ext_checked: f64
@(private="file") ext_started: bool
@(private="file") ext_fetching: bool
@(private="file") ext_session: ^SoupSession

// ---------------------------------------------------------------- the choice of who blocks

/// uBO Lite is the one that blocks when it is installed, on and not failed; else Iris's own engine
/// (until it is installed, the first run). IRIS_SHIELD_ENGINE=fetch|ubol|none overrides it (the
/// measurements of perf-vs-stock.yml, tests).
shield_engine :: proc() -> Shield_Engine {
	switch env("IRIS_SHIELD_ENGINE") {
	case "none": return .None
	case "fetch": return settings().shields ? .Fetch : .None
	case "ubol": return .Ubol
	}
	if !settings().shields do return .None
	if i := ext_index(UBOL_KEY); i >= 0 && exts[i].enabled && !exts[i].failed && ubol_allowed() do return .Ubol
	return .Fetch
}

/// nothing forbids uBO Lite: the switch in the settings is on, a test run did not turn it off
ubol_allowed :: proc() -> bool {
	if env("IRIS_UBOL") == "off" || settings().ubolOff do return false
	e := env("IRIS_SHIELD_ENGINE")
	return len(e) == 0 || e == "ubol"
}

/// the Fetch interception is on for pages
fetch_wanted :: proc() -> bool {
	return shield_engine() == .Fetch
}

// ---------------------------------------------------------------- the list

@(private="file") ext_listed: bool

/// the list on disk, read once (before the engine starts: who blocks is asked then)
@(private="file") ext_list_load :: proc() {
	if ext_listed do return
	ext_listed = true
	if f, ok := load_json(Ext_File, "extensions.json"); ok {
		ext_checked = f.checked
		for r in f.items do append(&exts, Ext{rec = r})
	}
}

@(private="file") ext_index :: proc(key: string) -> int {
	ext_list_load()
	for e, i in exts do if e.key == key do return i
	return -1
}

@(private="file") ext_by_id :: proc(id: string) -> int {
	for e, i in exts do if len(e.id) > 0 && e.id == id do return i
	return -1
}

ext_count :: proc() -> int {
	ext_list_load()
	return len(exts)
}
ext_at :: proc(i: int) -> ^Ext { return i >= 0 && i < len(exts) ? &exts[i] : nil }

@(private="file") ext_save :: proc() {
	f := Ext_File{checked = ext_checked}
	f.items = make([dynamic]Ext_Rec, context.temp_allocator)
	for e in exts do append(&f.items, e.rec)
	save_json("extensions.json", f)
}

@(private="file") ext_folder :: proc(e: ^Ext) -> string {
	if strings.has_prefix(e.dir, "/") do return e.dir
	return data_path(join({"extensions", e.dir}, context.temp_allocator))
}

// ---------------------------------------------------------------- the manifest

Ext_Manifest :: struct {
	name, version, popup, options: string,
	mv:                            int,
	has_action:                    bool,
}

/// what a folder's manifest.json says; err when it is not an extension this browser can run
ext_manifest_read :: proc(text: []u8) -> (m: Ext_Manifest, err: string) {
	v, perr := json.parse(text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if perr != .None do return {}, "its manifest.json cannot be read"
	o, is_obj := v.(json.Object)
	if !is_obj do return {}, "its manifest.json cannot be read"
	if f, ok := o["manifest_version"].(json.Float); ok do m.mv = int(f)
	if i, ok := o["manifest_version"].(json.Integer); ok do m.mv = int(i)
	if n, ok := o["name"].(json.String); ok do m.name = strings.clone(string(n))
	if n, ok := o["version"].(json.String); ok do m.version = strings.clone(string(n))
	if m.mv != 3 {
		return m, m.mv == 2 ? "it is a manifest version 2 extension, and this Chromium no longer runs those" : "it has no manifest version 3"
	}
	if a, ok := o["action"].(json.Object); ok {
		m.has_action = true
		if p, ok := a["default_popup"].(json.String); ok do m.popup = strings.clone(string(p))
	}
	if p, ok := o["options_page"].(json.String); ok do m.options = strings.clone(string(p))
	if ou, ok := o["options_ui"].(json.Object); ok {
		if p, ok := ou["page"].(json.String); ok && len(m.options) == 0 do m.options = strings.clone(string(p))
	}
	if len(m.name) == 0 do return m, "its manifest.json has no name"
	return m, ""
}

@(private="file") ext_manifest_of :: proc(e: ^Ext) -> (m: Ext_Manifest, err: string) {
	text, ok := read_file(join({ext_folder(e), "manifest.json"}, context.temp_allocator), context.temp_allocator)
	if !ok do return {}, "its folder has no manifest.json"
	return ext_manifest_read(text)
}

// ---------------------------------------------------------------- start

/// the engine is ready: the extensions on the list are loaded, uBO Lite is looked after
ext_start :: proc() {
	if ext_started do return
	ext_started = true
	ext_list_load()
	// the test run's own extension (a folder), added once
	if d := env("IRIS_EXT_DIR"); ce.test_hooks && len(d) > 0 && ext_index("test") < 0 {
		ext_add_folder(d, "test")
	}
	// a test run adds files (a zip, a CRX) the way the Extensions panel would
	if paths := env("IRIS_EXT_ADD"); ce.test_hooks && len(paths) > 0 {
		for p in strings.split(paths, ":", context.temp_allocator) do ext_add_path(p)
	}
	for i in 0 ..< len(exts) do if exts[i].enabled && !exts[i].loading && !exts[i].loaded && (exts[i].key != UBOL_KEY || shield_engine() == .Ubol) do ext_load(i)
	// the first page loads before anything is fetched
	after(6000, proc(_: rawptr) { ubol_ensure() }, nil)
	ext_test_start()
}

@(private="file") ext_load :: proc(i: int) {
	e := &exts[i]
	if e.loaded || e.loading do return
	m, err := ext_manifest_of(e)
	if len(err) > 0 {
		e.failed = true
		engine_log("extension %s not loaded: %s", e.key, err)
		browser_toast(fmt.tprintf("%s was not loaded: %s", e.name, err))
		return
	}
	e.popup, e.options, e.has_action = m.popup, m.options, m.has_action
	e.loading, e.failed = true, false
	// enableInIncognito: containers and private tabs are browser contexts apart (off the record):
	// the extension runs in them too, as one that is let into private windows
	params := fmt.tprintf(`{{"path":%s,"enableInIncognito":true}}`, json_str(ext_folder(e), context.temp_allocator))
	cdp_send("", "Extensions.loadUnpacked", params, proc(r: ^Cdp_Reply, d: rawptr) {
		key := cast(^string)d
		defer { delete(key^); free(key) }
		i := ext_index(key^)
		if i < 0 do return
		e := &exts[i]
		e.loading = false
		if !r.ok {
			e.failed = true
			engine_log("extension %s: Extensions.loadUnpacked failed: %s", e.key, r.message)
			browser_toast(fmt.tprintf("%s was not loaded: %s", e.name, r.message))
			shield_engine_changed()
			return
		}
		set_str(&e.id, cdp_r_str(r, "id"))
		e.loaded = true
		engine_log("extension loaded: %s id=%s", e.key, e.id)
		ext_refresh()
		after(2500, proc(_: rawptr) { ext_badges() }, nil)
		shield_engine_changed()
	}, key_box(e.key))
}

@(private="file") key_box :: proc(k: string) -> rawptr {
	p := new(string)
	p^ = strings.clone(k)
	return p
}

@(private="file") ext_unload :: proc(i: int) {
	e := &exts[i]
	if !e.loaded do return
	id := strings.clone(e.id, context.temp_allocator)
	e.loaded = false
	set_str(&e.badge, "")
	set_str(&e.title, "")
	set_str(&e.id, "")
	cdp_send("", "Extensions.uninstall", fmt.tprintf(`{{"id":"%s"}}`, id), proc(r: ^Cdp_Reply, d: rawptr) {
		if !r.ok do engine_log("Extensions.uninstall failed: %s", r.message)
	})
}

/// what Chromium calls each (the name from its translations, the version): kept
@(private="file") ext_refresh :: proc() {
	cdp_send("", "Extensions.getExtensions", "", proc(r: ^Cdp_Reply, _: rawptr) {
		if !r.ok do return
		v := cdp_r_tree(r)
		o, _ := v.(json.Object)
		arr, _ := o["extensions"].(json.Array)
		changed := false
		for it in arr {
			x, _ := it.(json.Object)
			id, _ := x["id"].(json.String)
			name, _ := x["name"].(json.String)
			ver, _ := x["version"].(json.String)
			if i := ext_by_id(string(id)); i >= 0 {
				e := &exts[i]
				if len(name) > 0 && e.name != string(name) {
					set_str(&e.name, string(name))
					changed = true
				}
				if len(ver) > 0 && e.version != string(ver) {
					set_str(&e.version, string(ver))
					changed = true
				}
			}
		}
		if changed do ext_save()
		chrome_push()
	})
}

// ---------------------------------------------------------------- adding, switching, removing

/// an extension kept where it is (an unpacked folder)
ext_add_folder :: proc(path: string, key := "") -> bool {
	for e in exts do if e.source == "folder" && e.dir == path {
		browser_toast(fmt.tprintf("%s is already added", e.name))
		return false
	}
	text, ok := read_file(join({path, "manifest.json"}, context.temp_allocator), context.temp_allocator)
	if !ok {
		browser_toast("That folder has no manifest.json: it is not an extension")
		return false
	}
	m, err := ext_manifest_read(text)
	if len(err) > 0 {
		browser_toast(fmt.tprintf("Not added: %s", err))
		return false
	}
	k := len(key) > 0 ? key : ext_new_key()
	append(&exts, Ext{rec = {key = strings.clone(k), name = m.name, version = m.version, source = "folder", dir = strings.clone(path), enabled = true}})
	ext_save()
	ext_load(len(exts) - 1)
	return true
}

@(private="file") ext_key_n: int

@(private="file") ext_new_key :: proc() -> string {
	ext_key_n += 1
	return fmt.tprintf("x%x%x", u64(now_s() * 1000) & 0xffffffffff, ext_key_n)
}

/// a zip or a CRX (its signature is not checked: Iris loads it unpacked, as a developer would)
ext_add_bytes :: proc(data: []u8, source_name: string, key := "", replace := -1) -> bool {
	zip := data
	// a CRX is a zip behind a header (versions 2 and 3)
	if len(data) > 16 && string(data[:4]) == "Cr24" {
		ver := int(data[4]) | int(data[5]) << 8
		if ver == 3 {
			h := 12 + (int(data[8]) | int(data[9]) << 8 | int(data[10]) << 16)
			if h < len(data) do zip = data[h:]
		} else if ver == 2 {
			h := 16 + (int(data[8]) | int(data[9]) << 8) + (int(data[12]) | int(data[13]) << 8)
			if h < len(data) do zip = data[h:]
		}
	}
	k := len(key) > 0 ? key : ext_new_key()
	dest_rel := fmt.tprintf("%s-%x", k, u64(now_s() * 1000) & 0xffffff)
	dest := data_path(join({"extensions", dest_rel}, context.temp_allocator))
	remove_tree(dest)
	sub, err := zip_unpack(zip, dest)
	if len(err) > 0 {
		remove_tree(dest)
		browser_toast(fmt.tprintf("%s was not added: %s", source_name, err))
		return false
	}
	rel := len(sub) > 0 ? strings.concatenate({dest_rel, "/", strings.trim_right(sub, "/")}, context.temp_allocator) : dest_rel
	text, ok := read_file(join({data_path("extensions"), rel, "manifest.json"}, context.temp_allocator), context.temp_allocator)
	m: Ext_Manifest
	merr := "its manifest.json cannot be read"
	if ok do m, merr = ext_manifest_read(text)
	if len(merr) > 0 {
		remove_tree(dest)
		browser_toast(fmt.tprintf("%s was not added: %s", source_name, merr))
		return false
	}
	if replace >= 0 && replace < len(exts) {
		old := &exts[replace]
		old_root := ext_root(old)
		ext_unload(replace)
		set_str(&old.dir, rel)
		set_str(&old.name, m.name)
		set_str(&old.version, m.version)
		old.failed = false
		if old.enabled do ext_load(replace)
		ext_save()
		if len(old_root) > 0 && old_root != dest do remove_tree(old_root)
		return true
	}
	append(&exts, Ext{rec = {key = strings.clone(k), name = m.name, version = m.version, source = "zip", dir = strings.clone(rel), enabled = true}})
	ext_save()
	ext_load(len(exts) - 1)
	browser_toast(fmt.tprintf("%s added", m.name))
	return true
}

/// the folder Iris unpacked an extension into ("" for one that is loaded where it is)
@(private="file") ext_root :: proc(e: ^Ext) -> string {
	if strings.has_prefix(e.dir, "/") do return ""
	slash := strings.index_byte(e.dir, '/')
	return data_path(join({"extensions", e.dir[:slash if slash >= 0 else len(e.dir)]}, context.temp_allocator), context.temp_allocator)
}

/// a path the person gave or copied: a folder, a .zip or a .crx
ext_add_path :: proc(path: string) {
	p := strings.trim_space(path)
	if strings.has_prefix(p, "file://") do p = p[len("file://"):]
	if !strings.has_prefix(p, "/") {
		browser_toast("Copy a link to a .zip or .crx, or the full path of a folder or file, then try again")
		return
	}
	if os.is_dir(p) {
		ext_add_folder(p)
		return
	}
	data, ok := read_file(p, context.temp_allocator)
	if !ok || len(data) > UBOL_MAX_ZIP {
		browser_toast("That file could not be read")
		return
	}
	ext_add_bytes(data, "That file")
}

/// a link to a .zip or a .crx: any https address (it is what the person pointed at)
ext_add_url :: proc(url: string) {
	u := strings.trim_space(url)
	if !strings.has_prefix(u, "https://") {
		browser_toast("Only https links can be added")
		return
	}
	browser_toast("Getting the extension...")
	ext_get(u, "*/*", UBOL_MAX_ZIP, false, proc(data: []u8, ok: bool, user: rawptr) {
		if !ok {
			browser_toast("The extension could not be downloaded")
			return
		}
		ext_add_bytes(data, "That link")
	}, nil)
}

/// the copied text, whatever it is: a link, or a path
ext_add_clipboard :: proc() {
	t := strings.trim_space(clipboard_text)
	switch {
	case len(t) == 0: browser_toast("Copy a link to a .zip or .crx, or the path of a folder, then press this again")
	case strings.has_prefix(t, "https://"): ext_add_url(t)
	case: ext_add_path(t)
	}
}

/// a file chosen with the desktop's own dialog
ext_add_pick :: proc() {
	portal_open_file(false, proc(data: rawptr, files: []cstring) {
		if len(files) == 0 || files[0] == nil do return
		ext_add_path(string(files[0]))
	}, nil)
}

ext_set_enabled :: proc(i: int, on: bool) {
	if i < 0 || i >= len(exts) do return
	e := &exts[i]
	e.enabled = on
	if e.key == UBOL_KEY {
		// the one switch for uBO Lite is the setting; the list agrees with it
		settings().ubolOff = !on
		settings_save()
	}
	ext_save()
	if on {
		e.failed = false
		ext_load(i)
	} else {
		ext_unload(i)
	}
	ext_popup_close()
	shield_engine_changed()
	chrome_push()
}

ext_remove :: proc(i: int) {
	if i < 0 || i >= len(exts) do return
	e := exts[i]
	ext_unload(i)
	ext_popup_close()
	if r := ext_root(&e); len(r) > 0 do remove_tree(r)
	if e.key == UBOL_KEY {
		settings().ubolOff = true
		settings_save()
	}
	ordered_remove(&exts, i)
	ext_save()
	shield_engine_changed()
	chrome_push()
}

// ---------------------------------------------------------------- uBlock Origin Lite

/// the newest release of uBO Lite in GitHub's list of the project's releases: its version and the
/// link to the Chromium zip. The link must be on the project's own release path on github.com.
ubol_pick :: proc(data: []u8) -> (version, url: string, ok: bool) {
	list: []Gh_Release
	if json.unmarshal(data, &list, allocator = context.temp_allocator) != nil do return
	for r in list {
		if r.draft do continue
		for a in r.assets {
			// uBOLite_<version>.chromium.mv3.zip (the name now), or .chromium.zip (the name before)
			if !strings.has_prefix(a.name, "uBOLite_") || !strings.has_suffix(a.name, ".zip") do continue
			dot := strings.index(a.name, ".chromium")
			if dot <= len("uBOLite_") do continue
			if !strings.has_prefix(a.browser_download_url, UBOL_DOWNLOADS) do continue
			if strings.contains(a.browser_download_url, "..") || strings.contains(a.browser_download_url, "%") do continue
			v := a.name[len("uBOLite_"):dot]
			return strings.clone(v), strings.clone(a.browser_download_url), true
		}
	}
	return
}

/// at start, a few seconds in, and then every day: is uBO Lite there, is it the newest
@(private="file") ubol_ensure :: proc() {
	if !ubol_allowed() || ext_fetching do return
	i := ext_index(UBOL_KEY)
	if i >= 0 && now_s() - ext_checked < 86400 do return
	if z := env("IRIS_UBOL_ZIP"); len(z) > 0 {
		// a measuring run (perf-vs-stock.yml) brings the zip itself: nothing is fetched
		if i >= 0 do return
		if data, ok := read_file(z, context.temp_allocator); ok {
			ext_add_bytes(data, "uBlock Origin Lite", UBOL_KEY)
			if j := ext_index(UBOL_KEY); j >= 0 do exts[j].source = "ubol"
			ext_save()
		}
		return
	}
	ext_fetching = true
	engine_log("uBO Lite: looking for the newest release")
	ext_get(UBOL_RELEASES, "application/vnd.github+json", 4 << 20, true, proc(data: []u8, ok: bool, user: rawptr) {
		if !ok {
			ext_fetching = false
			engine_log("uBO Lite: the list of releases could not be read")
			return
		}
		ver, url, found := ubol_pick(data)
		if !found {
			ext_fetching = false
			engine_log("uBO Lite: no release with a Chromium zip in the list")
			return
		}
		defer { delete(ver); delete(url) }
		ext_checked = now_s()
		if i := ext_index(UBOL_KEY); i >= 0 && exts[i].version == ver {
			ext_fetching = false
			ext_save()
			engine_log("uBO Lite %s is the newest", ver)
			return
		}
		engine_log("uBO Lite: fetching %s", ver)
		ext_get(url, "application/octet-stream", UBOL_MAX_ZIP, true, proc(data: []u8, ok: bool, user: rawptr) {
			ext_fetching = false
			if !ok {
				engine_log("uBO Lite: the download failed")
				return
			}
			replace := ext_index(UBOL_KEY)
			if ext_add_bytes(data, "uBlock Origin Lite", UBOL_KEY, replace) {
				if j := ext_index(UBOL_KEY); j >= 0 {
					exts[j].source = "ubol"
					set_str(&exts[j].name, "uBlock Origin Lite")
					engine_log("uBO Lite %s installed", exts[j].version)
				}
				ext_save()
				if replace < 0 do browser_toast("uBlock Origin Lite is installed and blocks ads and trackers")
			}
		}, nil)
	}, nil)
}

/// "check for updates", at a person's request
ext_update_now :: proc() {
	ext_checked = 0
	ubol_ensure()
	browser_toast("Looking for a newer uBlock Origin Lite...")
}

/// who blocks has changed (an extension loaded or unloaded, a switch): uBO Lite runs while it is the one
/// that blocks, Iris's own engine while it is, and pages take it
shield_engine_changed :: proc() {
	if i := ext_index(UBOL_KEY); i >= 0 && exts[i].enabled && !exts[i].loading {
		want := shield_engine() == .Ubol
		if want && !exts[i].loaded && !exts[i].failed {
			ext_load(i)
		} else if !want && exts[i].loaded {
			ext_unload(i)
		}
	}
	engine_log("shield engine: %v", shield_engine())
	if shield_engine() == .Fetch do chromium_shields_start()
	browser_reapply_shields()
}

// ---------------------------------------------------------------- HTTPS, to GitHub for uBO Lite (and to a link that is given)

@(private="file") Ext_Get :: struct {
	msg:        ^SoupMessage,
	done:       proc(data: []u8, ok: bool, user: rawptr),
	user:       rawptr,
	max:        int,
	github:     bool,
}

/// the hosts uBO Lite is fetched from, and nothing else: the release list, the release, its assets
ext_host_ok :: proc(h: string) -> bool {
	return h == "api.github.com" || h == "github.com" || h == "objects.githubusercontent.com" || h == "release-assets.githubusercontent.com"
}

@(private="file") ext_get :: proc(url, accept: string, max: int, github: bool, done: proc(data: []u8, ok: bool, user: rawptr), user: rawptr) {
	if github {
		rest := strings.trim_prefix(url, "https://")
		host := rest[:strings.index_byte(rest, '/') if strings.index_byte(rest, '/') >= 0 else len(rest)]
		if !strings.has_prefix(url, "https://") || !ext_host_ok(host) {
			done(nil, false, user)
			return
		}
	}
	if ext_session == nil do ext_session = soup_session_new()
	msg := soup_message_new("GET", cstr(url))
	if msg == nil {
		done(nil, false, user)
		return
	}
	h := soup_message_get_request_headers(msg)
	soup_message_headers_append(h, "Accept", cstr(accept))
	soup_message_headers_append(h, "User-Agent", USER_AGENT)
	req := new(Ext_Get)
	req^ = {msg = msg, done = done, user = user, max = max, github = github}
	soup_session_send_and_read_async(ext_session, msg, 300, nil, rawptr(proc "c" (o: ^GObject, res: ^GAsyncResult, d: rawptr) {
		context = main_context
		req := cast(^Ext_Get)d
		defer { unref(req.msg); free(req) }
		bytes := soup_session_send_and_read_finish(cast(^SoupSession)o, res, nil)
		ok := bytes != nil && soup_message_get_status(req.msg) == 200
		if ok && req.github {
			// the host the answer came from after the redirects
			uri := ext_msg_uri(req.msg)
			host := uri != nil ? string(ext_uri_host(uri)) : ""
			if !ext_host_ok(host) do ok = false
		}
		data: []u8
		if ok {
			n: uint
			p := g_bytes_get_data(bytes, &n)
			if p != nil && int(n) <= req.max {
				data = ([^]u8)(p)[:n]
			} else {
				ok = false
			}
		}
		req.done(data, ok, req.user)
		if bytes != nil do g_bytes_unref(bytes)
	}), req)
}

// ---------------------------------------------------------------- badges and tooltips (from the service worker)

@(private="file") badge_busy: bool
@(private="file") badge_tid: string // the service worker target Iris attached to (on_attached must not let it go)

/// a service worker session of this module: its attach event is not for the engine to detach
ext_owns_target :: proc(tid: string) -> bool {
	return len(badge_tid) > 0 && badge_tid == tid
}

@(private="file") Badge_Item :: struct { tid, id: string }
@(private="file") Badge_Job :: struct { items: [dynamic]Badge_Item, at: int, session: string }

@(private="file") BADGE_JS :: `(async () => { const [t] = await chrome.tabs.query({active: true, currentWindow: true}); const a = t ? {tabId: t.id} : {}; return JSON.stringify([await chrome.action.getBadgeText(a), await chrome.action.getTitle(a)]); })()`

/// every loaded extension's badge text and title for the tab in front, one service worker at a time
/// (attach, evaluate, detach: a worker is not held awake)
ext_badges :: proc() {
	if badge_busy do return
	any_loaded := false
	for e in exts do if e.loaded && e.has_action do any_loaded = true
	if !any_loaded do return
	badge_busy = true
	cdp_send("", "Target.getTargets", "", proc(r: ^Cdp_Reply, _: rawptr) {
		job := new(Badge_Job)
		v := cdp_r_tree(r)
		o, _ := v.(json.Object)
		arr, _ := o["targetInfos"].(json.Array)
		for it in arr {
			t, _ := it.(json.Object)
			kind, _ := t["type"].(json.String)
			url, _ := t["url"].(json.String)
			tid, _ := t["targetId"].(json.String)
			if kind != "service_worker" || !strings.has_prefix(string(url), "chrome-extension://") do continue
			rest := strings.trim_prefix(string(url), "chrome-extension://")
			slash := strings.index_byte(rest, '/')
			id := rest[:slash if slash >= 0 else len(rest)]
			append(&job.items, Badge_Item{strings.clone(string(tid)), strings.clone(id)})
		}
		badge_next(job)
	})
}

@(private="file") badge_next :: proc(job: ^Badge_Job) {
	if job.at >= len(job.items) {
		for it in job.items {
			delete(it.tid)
			delete(it.id)
		}
		delete(job.items)
		free(job)
		badge_busy = false
		chrome_push()
		return
	}
	set_str(&badge_tid, job.items[job.at].tid)
	cdp_send("", "Target.attachToTarget", fmt.tprintf(`{{"targetId":"%s","flatten":true}}`, job.items[job.at].tid), proc(r: ^Cdp_Reply, d: rawptr) {
		job := cast(^Badge_Job)d
		if !r.ok {
			badge_done(job, "")
			return
		}
		set_str(&job.session, cdp_r_str(r, "sessionId"))
		cdp_send(job.session, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s,"awaitPromise":true,"returnByValue":true}}`, json_str(BADGE_JS, context.temp_allocator)), proc(r: ^Cdp_Reply, d: rawptr) {
			job := cast(^Badge_Job)d
			text := ""
			if r.ok {
				res, _ := jget(r.result, "result")
				text = jget_string(res, "value")
			}
			badge_done(job, text)
		}, job)
	}, job)
}

@(private="file") badge_done :: proc(job: ^Badge_Job, text: string) {
	if len(job.session) > 0 do cdp_fire("", "Target.detachFromTarget", fmt.tprintf(`{{"sessionId":"%s"}}`, job.session))
	set_str(&job.session, "")
	set_str(&badge_tid, "")
	if len(text) > 0 {
		// ["badge","title"]
		v, err := json.parse(transmute([]u8)text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
		if arr, ok := v.(json.Array); err == .None && ok && len(arr) == 2 {
			b, _ := arr[0].(json.String)
			t, _ := arr[1].(json.String)
			if i := ext_by_id(job.items[job.at].id); i >= 0 {
				// "<<declarativeNetRequestActionCount>>" is a template Chromium fills in with the count of
				// requests an extension's rules blocked on the page: the number itself is not asked of the worker
				text := strings.has_prefix(string(b), "<<") ? "" : string(b)
				if exts[i].badge != text do engine_log("extension badge: %s text=%s title=%s", exts[i].key, string(b), string(t))
				set_str(&exts[i].badge, text)
				set_str(&exts[i].title, string(t))
			}
		}
	}
	job.at += 1
	badge_next(job)
}

/// a page finished loading or a tab came to the front: the badges are read again (at most every 2 s)
@(private="file") badges_at: f64

ext_badges_soon :: proc() {
	if len(exts) == 0 do return
	if mono_s() - badges_at < 2 do return
	badges_at = mono_s()
	after(700, proc(_: rawptr) { ext_badges() }, nil)
}

// ---------------------------------------------------------------- the toolbar button, the popup and the options page

@(private="file") PANE_TITLE_JS :: `(function () { var t = function () { if (document.title !== "iris-ext-pane") document.title = "iris-ext-pane"; }; t(); document.addEventListener("DOMContentLoaded", t); new MutationObserver(t).observe(document, { subtree: true, childList: true, characterData: true }); })();`

/// the title Iris gives the page of an extension's pane, to find its window in the compositor
PANE_TITLE :: "iris-ext-pane"

Ext_Popup :: struct {
	tid, session: string,
	/// the extension (key) whose page it is, "" when none is shown
	key:          string,
	/// a page made by Iris (createTarget) that has not been seen yet
	pending:      bool,
	w, h:         int, // the pane's size in logical pixels
	x, y:         int, // its place in the page's rect
}

@(private="file") popup: Ext_Popup

/// the pane is showing
ext_popup_open :: proc() -> bool { return len(popup.key) > 0 }

/// where the pane is, in the page rect's logical pixels; ok false when none shows
ext_popup_rect :: proc() -> (x, y, w, h: int, ok: bool) {
	if !ext_popup_open() do return
	return popup.x, popup.y, popup.w, popup.h, true
}

/// the extension's toolbar button was pressed
ext_action :: proc(i: int) {
	if i < 0 || i >= len(exts) do return
	e := &exts[i]
	if !e.loaded do return
	if ext_popup_open() && popup.key == e.key {
		ext_popup_close()
		return
	}
	ext_popup_close()
	if len(e.popup) > 0 {
		ext_page_show(e, e.popup, 360, 540)
		return
	}
	// an action without a popup: the extension's own click handler runs (Extensions.triggerAction)
	g := b.current != nil ? b.current.cv : nil
	if g == nil || len(g.target_id) == 0 do return
	cdp_send("", "Extensions.triggerAction", fmt.tprintf(`{{"id":"%s","targetId":"%s"}}`, e.id, g.target_id), proc(r: ^Cdp_Reply, _: rawptr) {
		engine_log("extension action: ok=%v %s", r.ok, r.ok ? "" : r.message)
	})
}

ext_options :: proc(i: int) {
	if i < 0 || i >= len(exts) || !exts[i].loaded do return
	e := &exts[i]
	if len(e.options) == 0 {
		browser_toast(fmt.tprintf("%s has no settings page", e.name))
		return
	}
	ext_popup_close()
	ext_page_show(e, e.options, 720, 560)
}

@(private="file") ext_page_show :: proc(e: ^Ext, page: string, w, h: int) {
	pg := remote_shown_page()
	if pg == nil do return
	// the pane is inside the page's rectangle, with room around it
	popup.w = min(w, int(pg.w) - 24)
	popup.h = min(h, int(pg.h) - 16)
	popup.x = int(pg.w) - popup.w - 12
	popup.y = 8
	if popup.w < 120 || popup.h < 120 {
		browser_toast("The window is too small for an extension's pane")
		return
	}
	set_str(&popup.key, e.key)
	popup.pending = true
	url := fmt.tprintf("chrome-extension://%s/%s", e.id, strings.trim_left(page, "/"))
	engine_log("extension pane: %s %s (%dx%d at %d,%d)", e.key, url, popup.w, popup.h, popup.x, popup.y)
	// the page may attach before the answer comes: unclaimed pages wait while a command that makes one is out
	ce.creating += 1
	cdp_send("", "Target.createTarget", fmt.tprintf(`{{"url":%s,"newWindow":true,"width":%d,"height":%d}}`, json_str(url, context.temp_allocator), popup.w, popup.h), proc(r: ^Cdp_Reply, _: rawptr) {
		ce.creating -= 1
		defer cr_settle()
		if !r.ok {
			engine_log("extension pane: createTarget failed: %s", r.message)
			set_str(&popup.key, "")
			popup.pending = false
			return
		}
		set_str(&popup.tid, cdp_r_str(r, "targetId"))
		ext_pane_place()
	})
	chrome_push()
}

/// the window is placed by the compositor: floating, small, where the pane is. Asked twice (the
/// window may not be mapped at the first); the second is also what a window that was made fullscreen
/// by the compositor's rule (everything Chromium opens fills the output) gets.
@(private="file") ext_pane_place :: proc() {
	for ms in ([?]u32{350, 900, 1800}) {
		after(ms, proc(_: rawptr) {
			if !ext_popup_open() do return
			// the window is found by its title (the pane's page is given PANE_TITLE when it is claimed): the
			// focused window is the page's, not the pane's. Commas keep the criteria for each command.
			rv_sway_command(ce.ipc, fmt.tprintf("[title=\"%s\"] fullscreen disable, floating enable, resize set %d %d, move position %d %d, focus", PANE_TITLE, popup.w, popup.h, popup.x, popup.y), proc(ok: bool) {
				engine_log("extension pane placed: %v", ok)
			})
		}, nil)
	}
}

ext_popup_close :: proc() {
	if !ext_popup_open() do return
	tid := strings.clone(popup.tid, context.temp_allocator)
	set_str(&popup.key, "")
	set_str(&popup.tid, "")
	set_str(&popup.session, "")
	popup.pending = false
	if len(tid) > 0 do cdp_fire("", "Target.closeTarget", fmt.tprintf(`{{"targetId":"%s"}}`, tid))
	engine_log("extension pane closed")
	pane_page_back()
	chrome_push()
}

/// the pane is gone: the page's window is the focused one again, and fills the output
@(private="file") pane_page_back :: proc() {
	after(150, proc(_: rawptr) {
		rv_sway_command(ce.ipc, "fullscreen enable", proc(ok: bool) { engine_log("page window back to full size: %v", ok) })
	}, nil)
}

/// a page that came attached and is an extension's own (a popup that Chromium opened, an options page
/// opened by an extension's code): it is the pane, never a tab. true when taken.
ext_claim_page :: proc(sid, tid, url: string, waiting: bool) -> bool {
	mine := (popup.pending && tid == popup.tid) || (len(popup.tid) > 0 && tid == popup.tid)
	theirs := strings.has_prefix(url, "chrome-extension://") && ce.targets[tid] == nil
	if !mine && !theirs do return false
	if theirs && !mine {
		// opened by an extension itself (openOptionsPage, a window.open): shown as the pane
		set_str(&popup.tid, tid)
		set_str(&popup.key, "extension")
		pg := remote_shown_page()
		if pg != nil {
			popup.w, popup.h = min(720, int(pg.w) - 24), min(560, int(pg.h) - 16)
			popup.x, popup.y = int(pg.w) - popup.w - 12, 8
		}
		ext_pane_place()
	}
	popup.pending = false
	set_str(&popup.session, sid)
	// the page's title says which window is the pane's (the session stays until the pane closes)
	cdp_fire(sid, "Page.addScriptToEvaluateOnNewDocument", fmt.tprintf(`{{"source":%s}}`, json_str(PANE_TITLE_JS, context.temp_allocator)))
	if waiting do cdp_fire(sid, "Runtime.runIfWaitingForDebugger", "")
	cdp_fire(sid, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s}}`, json_str(PANE_TITLE_JS, context.temp_allocator)))
	chrome_push()
	return true
}

/// a target went away: if it was the pane, the pane is closed
ext_target_gone :: proc(tid: string) {
	if len(tid) > 0 && tid == popup.tid && ext_popup_open() {
		set_str(&popup.key, "")
		set_str(&popup.tid, "")
		popup.pending = false
		pane_page_back()
		chrome_push()
	}
}

/// the pointer pressed at (x, y) in the page rect's logical pixels: a press outside the pane closes it
/// (and is not given to the page). true when it was taken.
ext_pane_press :: proc(x, y: f64) -> bool {
	if !ext_popup_open() do return false
	if x >= f64(popup.x) && x < f64(popup.x + popup.w) && y >= f64(popup.y) && y < f64(popup.y + popup.h) do return false
	ext_popup_close()
	return true
}

/// the lines of the Extensions panel (chrome.odin shows them)
ext_panel_items :: proc(items: ^[dynamic]Item) {
	append(items, Item{kind = .Title, text = "Extensions"})
	if len(exts) == 0 do append(items, Item{kind = .Note, text = "None yet. Add one below."})
	for e, i in exts {
		label := e.loaded ? e.name : (e.failed ? fmt.tprintf("%s (did not load)", e.name) : e.name)
		if len(e.version) > 0 do label = fmt.tprintf("%s %s", label, e.version)
		row(items, e.enabled ? Icon.Check : nil, label, {op = .Ext, n = int(Ext_Op.Toggle), n2 = i}, e.enabled ? "On" : "Off", on = e.enabled)
		if e.enabled && e.loaded && len(e.options) > 0 do row(items, .Settings, "   Settings of this extension", {op = .Ext, n = int(Ext_Op.Options), n2 = i})
		row(items, .Trash, "   Remove", {op = .Ext, n = int(Ext_Op.Remove), n2 = i})
	}
	append(items, Item{kind = .Sep})
	if ext_index(UBOL_KEY) < 0 do row(items, .Shield_On, "Install uBlock Origin Lite", {op = .Ext, n = int(Ext_Op.Ubol_On)})
	row(items, .Plus, "Add from a file (.zip, .crx)...", {op = .Ext, n = int(Ext_Op.Pick)})
	row(items, .Link, "Add from the copied link or folder path", {op = .Ext, n = int(Ext_Op.Clip)})
	row(items, .Reload, "Look for a newer uBlock Origin Lite", {op = .Ext, n = int(Ext_Op.Update)})
	append(items, Item{kind = .Note, text = "Version 3 extensions only: Chromium no longer runs version 2. uBlock Origin Lite (GPL-3.0) is fetched from its project's releases on GitHub and kept current."})
}

Ext_Op :: enum u8 { None, Toggle, Remove, Options, Pick, Clip, Update, Action, Ubol_On }

/// a click on an extensions row (n: Ext_Op, n2: the index)
ext_do :: proc(op: Ext_Op, i: int) {
	switch op {
	case .None:
	case .Toggle: ext_set_enabled(i, !(i >= 0 && i < len(exts) && exts[i].enabled))
	case .Remove: ext_remove(i)
	case .Options: ext_options(i)
	case .Pick: ext_add_pick()
	case .Clip: ext_add_clipboard()
	case .Update: ext_update_now()
	case .Ubol_On:
		settings().ubolOff = false
		settings_save()
		ext_checked = 0
		ubol_ensure()
	case .Action: ext_action(i)
	}
}

/// the text of a toolbar button: two letters of the name, then the badge
ext_button_text :: proc(i: int, allocator := context.temp_allocator) -> string {
	e := &exts[i]
	b := strings.builder_make(allocator)
	strings.write_byte(&b, '[')
	n := 0
	for c in e.name {
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') {
			strings.write_byte(&b, byte(c >= 'a' && c <= 'z' ? c - 32 : c))
			n += 1
			if n == 2 do break
		}
	}
	if n == 0 do strings.write_string(&b, "EX")
	if len(e.badge) > 0 {
		strings.write_byte(&b, ':')
		strings.write_string(&b, e.badge)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// ---------------------------------------------------------------- tests and the probe

@(private="file") ext_test_start :: proc() {
	if !ce.test_hooks do return
	// a test run opens the pane of its own extension (the toolbar button's action, or its options page) once the first page has loaded
	if what := env("IRIS_EXT_OPEN"); len(what) > 0 {
		after(14000, proc(d: rawptr) {
			what := string(cast(cstring)d)
			i := ext_index("test")
			if i < 0 || !exts[i].loaded do return
			engine_log("test: opening the %s of the test extension", what)
			switch what {
			case "options": ext_options(i)
			case "trigger": ext_probe_trigger(i)
			case "swpopup": ext_probe_swpopup(i)
			case: ext_action(i)
			}
		}, rawptr(strings.clone_to_cstring(what)))
	}
	ext_probe()
}

/// a test run: asks Chromium what it does with the ways in that Iris does not use (the answers are in the CI log)
ext_probe :: proc() {
	mv2 := env("IRIS_EXT_PROBE_MV2")
	if len(mv2) == 0 do return
	engine_log("ext probe: browser %s", ce.version)
	cdp_send("", "Extensions.loadUnpacked", fmt.tprintf(`{{"path":%s}}`, json_str(mv2, context.temp_allocator)), proc(r: ^Cdp_Reply, _: rawptr) {
		engine_log("ext probe: Extensions.loadUnpacked (a manifest version 2 extension): ok=%v id=%s %s", r.ok, cdp_r_str(r, "id"), r.ok ? "" : r.message)
	})
	after(5000, proc(_: rawptr) {
		cdp_send("", "Target.getTargets", "", proc(r: ^Cdp_Reply, _: rawptr) {
			v := cdp_r_tree(r)
			o, _ := v.(json.Object)
			arr, _ := o["targetInfos"].(json.Array)
			for e in arr {
				t, _ := e.(json.Object)
				url, _ := t["url"].(json.String)
				kind, _ := t["type"].(json.String)
				engine_log("ext probe: target %s %s", kind, url)
			}
		})
		cdp_send("", "Extensions.getExtensions", "", proc(r: ^Cdp_Reply, _: rawptr) {
			engine_log("ext probe: Extensions.getExtensions: ok=%v %s", r.ok, r.ok ? r.result : r.message)
		})
	}, nil)
}

@(test) test_ubol_pick :: proc(t: ^testing.T) {
	list := `[{"tag_name": "1.2.3", "draft": false, "assets": [{"name": "uBlock0_1.2.3.chromium.zip", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/1.2.3/x.zip"}]},
		{"tag_name": "uBOLite_2026.1.2.3", "draft": true, "assets": [{"name": "uBOLite_2026.1.2.3.chromium.mv3.zip", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/uBOLite_2026.1.2.3/uBOLite_2026.1.2.3.chromium.mv3.zip"}]},
		{"tag_name": "uBOLite_2026.1.1.1", "draft": false, "assets": [{"name": "uBOLite_2026.1.1.1.firefox.xpi", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/a/b.xpi"},
			{"name": "uBOLite_2026.1.1.1.chromium.mv3.zip", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/uBOLite_2026.1.1.1/uBOLite_2026.1.1.1.chromium.mv3.zip"}]}]`
	v, u, ok := ubol_pick(transmute([]u8)list)
	testing.expect(t, ok)
	testing.expect_value(t, v, "2026.1.1.1")
	testing.expect(t, strings.has_suffix(u, "uBOLite_2026.1.1.1.chromium.mv3.zip"))
	// the older name
	v, _, ok = ubol_pick(transmute([]u8)string(`[{"tag_name": "x", "assets": [{"name": "uBOLite_2025.5.5.chromium.zip", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/x/uBOLite_2025.5.5.chromium.zip"}]}]`))
	testing.expect(t, ok)
	testing.expect_value(t, v, "2025.5.5")
	_, _, ok = ubol_pick(transmute([]u8)string(`[{"tag_name": "x", "assets": [{"name": "uBOLite_1.chromium.mv3.zip", "browser_download_url": "https://evil.example/uBOLite_1.chromium.mv3.zip"}]}]`))
	testing.expect(t, !ok)
	_, _, ok = ubol_pick(transmute([]u8)string(`[{"tag_name": "x", "assets": [{"name": "uBOLite_1.chromium.mv3.zip", "browser_download_url": "https://github.com/uBlockOrigin/uBOL-home/releases/download/../../x/uBOLite_1.chromium.mv3.zip"}]}]`))
	testing.expect(t, !ok)
	testing.expect(t, ext_host_ok("objects.githubusercontent.com"))
	testing.expect(t, !ext_host_ok("evilgithub.com"))
	testing.expect(t, !ext_host_ok("github.com.evil.example"))
}

@(test) test_zip_names :: proc(t: ^testing.T) {
	testing.expect(t, zip_name_ok("manifest.json"))
	testing.expect(t, zip_name_ok("_locales/en/messages.json"))
	testing.expect(t, !zip_name_ok("../x"))
	testing.expect(t, !zip_name_ok("a/../../x"))
	testing.expect(t, !zip_name_ok("/etc/passwd"))
	testing.expect(t, !zip_name_ok("a\\b"))
	testing.expect(t, !zip_name_ok(""))
}

@(test) test_manifest_read :: proc(t: ^testing.T) {
	m, err := ext_manifest_read(transmute([]u8)string(`{"manifest_version": 3, "name": "X", "version": "1.0", "action": {"default_popup": "p.html"}, "options_ui": {"page": "o.html"}}`))
	testing.expect_value(t, err, "")
	testing.expect_value(t, m.popup, "p.html")
	testing.expect_value(t, m.options, "o.html")
	_, err = ext_manifest_read(transmute([]u8)string(`{"manifest_version": 2, "name": "X"}`))
	testing.expect(t, len(err) > 0)
	_, err = ext_manifest_read(transmute([]u8)string(`not json`))
	testing.expect(t, len(err) > 0)
}

/// a stored (not compressed) zip with one file, made by hand, for the tests
@(private="file") zip_of :: proc(name, body: string) -> []u8 {
	b: [dynamic]u8
	le :: proc(b: ^[dynamic]u8, v: int, n: int) { for i in 0 ..< n do append(b, u8(v >> uint(8 * i))) }
	crc := int(hash.crc32(transmute([]u8)body))
	le(&b, 0x04034b50, 4); le(&b, 20, 2); le(&b, 0, 2); le(&b, 0, 2); le(&b, 0, 4)
	le(&b, crc, 4); le(&b, len(body), 4); le(&b, len(body), 4); le(&b, len(name), 2); le(&b, 0, 2)
	append(&b, ..transmute([]u8)name); append(&b, ..transmute([]u8)body)
	cd := len(b)
	le(&b, 0x02014b50, 4); le(&b, 20, 2); le(&b, 20, 2); le(&b, 0, 2); le(&b, 0, 2); le(&b, 0, 4)
	le(&b, crc, 4); le(&b, len(body), 4); le(&b, len(body), 4); le(&b, len(name), 2); le(&b, 0, 2); le(&b, 0, 2)
	le(&b, 0, 2); le(&b, 0, 2); le(&b, 0, 4); le(&b, 0, 4)
	append(&b, ..transmute([]u8)name)
	end := len(b)
	le(&b, 0x06054b50, 4); le(&b, 0, 2); le(&b, 0, 2); le(&b, 1, 2); le(&b, 1, 2); le(&b, end - cd, 4); le(&b, cd, 4); le(&b, 0, 2)
	return b[:]
}

@(test) test_zip_unpack :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/iris-zip-test-%d", os.get_pid())
	defer os.remove_all(dir)
	z := zip_of("manifest.json", `{"manifest_version": 3, "name": "T", "version": "1"}`)
	sub, err := zip_unpack(z, dir)
	testing.expect_value(t, err, "")
	testing.expect_value(t, sub, "")
	_, ok := read_file(join({dir, "manifest.json"}, context.temp_allocator), context.temp_allocator)
	testing.expect(t, ok)
	// a name that leaves the folder is refused before anything is written
	_, err = zip_unpack(zip_of("../evil.txt", "x"), dir)
	testing.expect(t, len(err) > 0)
	testing.expect(t, !os.exists(join({dir, "..", "evil.txt"}, context.temp_allocator)))
	// not an extension: no manifest
	_, err = zip_unpack(zip_of("a.txt", "x"), dir)
	testing.expect(t, len(err) > 0)
	// a file whose bytes do not match its checksum
	bad := zip_of("manifest.json", "abc")
	bad[30 + len("manifest.json")] ~= 0xff
	_, err = zip_unpack(bad, dir)
	testing.expect(t, len(err) > 0)
	// not a zip at all
	_, err = zip_unpack(transmute([]u8)string("this is not a zip file, just text that is long enough"), dir)
	testing.expect(t, len(err) > 0)
}

// ---------------------------------------------------------------- probes of the ways to open a popup (a test run)

@(private="file") ext_probe_dump :: proc(what: string) {
	cdp_send("", "Target.getTargets", "", proc(r: ^Cdp_Reply, _: rawptr) {
		v := cdp_r_tree(r)
		o, _ := v.(json.Object)
		arr, _ := o["targetInfos"].(json.Array)
		for e in arr {
			t, _ := e.(json.Object)
			url, _ := t["url"].(json.String)
			kind, _ := t["type"].(json.String)
			title, _ := t["title"].(json.String)
			engine_log("ext probe: target %s %s [%s]", kind, url, title)
		}
	})
}

/// Extensions.triggerAction on the page in front: does Chromium open the action's popup with no toolbar?
@(private="file") ext_probe_trigger :: proc(i: int) {
	g := b.current != nil ? b.current.cv : nil
	if g == nil || len(g.target_id) == 0 do return
	cdp_send("", "Extensions.triggerAction", fmt.tprintf(`{{"id":"%s","targetId":"%s"}}`, exts[i].id, g.target_id), proc(r: ^Cdp_Reply, _: rawptr) {
		engine_log("ext probe: Extensions.triggerAction: ok=%v %s", r.ok, r.ok ? "" : r.message)
	})
	after(2000, proc(_: rawptr) { ext_probe_dump("after triggerAction") }, nil)
}

/// chrome.windows.create({type: "popup"}) run in the extension's service worker
@(private="file") ext_probe_swpopup :: proc(i: int) {
	id := strings.clone(exts[i].id)
	cdp_send("", "Target.getTargets", "", proc(r: ^Cdp_Reply, d: rawptr) {
		id := cast(^string)d
		v := cdp_r_tree(r)
		o, _ := v.(json.Object)
		arr, _ := o["targetInfos"].(json.Array)
		for e in arr {
			t, _ := e.(json.Object)
			url, _ := t["url"].(json.String)
			kind, _ := t["type"].(json.String)
			tid, _ := t["targetId"].(json.String)
			if kind != "service_worker" || !strings.has_prefix(string(url), strings.concatenate({"chrome-extension://", id^}, context.temp_allocator)) do continue
			set_str(&badge_tid, string(tid))
			cdp_send("", "Target.attachToTarget", fmt.tprintf(`{{"targetId":"%s","flatten":true}}`, string(tid)), proc(r: ^Cdp_Reply, _: rawptr) {
				sess := strings.clone(cdp_r_str(r, "sessionId"))
				js := `chrome.windows.create({url: chrome.runtime.getURL("popup.html"), type: "popup", width: 360, height: 540}).then(w => JSON.stringify({id: w.id, type: w.type, state: w.state, w: w.width, h: w.height}))`
				cdp_send(sess, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s,"awaitPromise":true,"returnByValue":true}}`, json_str(js, context.temp_allocator)), proc(r: ^Cdp_Reply, d: rawptr) {
					engine_log("ext probe: chrome.windows.create popup: ok=%v %s", r.ok, r.ok ? r.result : r.message)
				}, nil)
				after(1500, proc(d: rawptr) {
					s := cast(^string)d
					cdp_fire("", "Target.detachFromTarget", fmt.tprintf(`{{"sessionId":"%s"}}`, s^))
					set_str(&badge_tid, "")
					delete(s^)
					free(s)
				}, new_clone(sess))
			})
			break
		}
		delete(id^)
		free(id)
	}, new_clone(id))
	after(2500, proc(_: rawptr) { ext_probe_dump("after the popup window") }, nil)
}

@(private="file") new_clone :: proc(s: string) -> ^string {
	p := new(string)
	p^ = strings.clone(s)
	return p
}
