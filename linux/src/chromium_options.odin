// The options (options.odin) as Chromium takes them. Three ways in, and each option says
// in options.odin which it is:
//   Preferences  a line of the profile's Preferences file, written before Chromium starts
//                (chromium_write_preferences); a change waits for the next start
//   flags        chromium_flags (chromium_engine.odin); the same
//   protocol     a DevTools command, applied now (engine_apply_options)
// And the things a browser does on request: clear what sites kept, print a page to PDF, save
// it, show its source, open the developer tools.
package iris

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------- the profile's Preferences

/// a value at a dotted path of a JSON object ("webkit.webprefs.default_font_size"), the objects between made
@(private="file") pref_set :: proc(root: ^json.Object, path: string, v: json.Value) {
	parts := strings.split(path, ".", context.temp_allocator)
	cur := root
	for p, i in parts {
		if i == len(parts) - 1 {
			cur[strings.clone(p)] = v
			return
		}
		next, ok := cur[p].(json.Object)
		if !ok {
			next = make(json.Object)
			cur[strings.clone(p)] = next
		}
		// a nested object is a map: it is the same map after the assignment
		cur = &(&cur[p]).(json.Object)
	}
}

/// the Preferences of the profile as the options say them. What Chromium has written there
/// before is kept (the file is read, changed, written).
chromium_write_preferences :: proc() {
	o := engine_opts
	dir := join({ce.profile, "Default"}, context.temp_allocator)
	make_dirs(dir)
	path := join({dir, "Preferences"}, context.temp_allocator)
	root := make(json.Object, context.temp_allocator)
	if data, ok := read_file(path, context.temp_allocator); ok {
		if v, err := json.parse(data, json.DEFAULT_SPECIFICATION, true, context.temp_allocator); err == nil {
			if obj, is_obj := v.(json.Object); is_obj do root = obj
		}
	}
	root_p := &root
	// the language pages and menus are asked in
	if len(o.languages) > 0 {
		pref_set(root_p, "intl.accept_languages", json.String(o.languages))
	}
	pref_set(root_p, "browser.enable_spellchecking", json.Boolean(o.spellcheck))
	if len(o.languages) > 0 {
		dicts := make(json.Array, context.temp_allocator)
		first := o.languages
		if i := strings.index_byte(first, ','); i >= 0 do first = first[:i]
		append(&dicts, json.String(first))
		pref_set(root_p, "spellcheck.dictionaries", dicts)
	}
	// fonts (CSS px; 0 leaves Chromium's own)
	if o.font_size > 0 do pref_set(root_p, "webkit.webprefs.default_font_size", json.Integer(o.font_size))
	if o.fixed_font_size > 0 do pref_set(root_p, "webkit.webprefs.default_fixed_font_size", json.Integer(o.fixed_font_size))
	if o.min_font_size > 0 do pref_set(root_p, "webkit.webprefs.minimum_font_size", json.Integer(o.min_font_size))
	// cookies
	switch o.cookies {
	case .Allow_All:
		pref_set(root_p, "profile.cookie_controls_mode", json.Integer(0))
	case .Block_Third_Party_Incognito:
		pref_set(root_p, "profile.cookie_controls_mode", json.Integer(2))
	case .Block_Third_Party:
		pref_set(root_p, "profile.cookie_controls_mode", json.Integer(1))
		pref_set(root_p, "profile.block_third_party_cookies", json.Boolean(true))
	case .Block_All:
		pref_set(root_p, "profile.default_content_setting_values.cookies", json.Integer(2))
	}
	pref_set(root_p, "enable_do_not_track", json.Boolean(o.do_not_track))
	// downloads go where Iris says (Browser.setDownloadBehavior); Chromium asks nothing
	pref_set(root_p, "download.prompt_for_download", json.Boolean(false))
	pref_set(root_p, "download.directory_upgrade", json.Boolean(true))
	// PDFs: Chromium's viewer, or the file saved
	pref_set(root_p, "plugins.always_open_pdf_externally", json.Boolean(!o.pdf_viewer))
	// no translate bubble, no welcome, no sign-in, no default-browser nag, no password manager
	pref_set(root_p, "translate.enabled", json.Boolean(o.translate))
	pref_set(root_p, "browser.check_default_browser", json.Boolean(false))
	pref_set(root_p, "signin.allowed", json.Boolean(false))
	pref_set(root_p, "credentials_enable_service", json.Boolean(false))
	pref_set(root_p, "profile.password_manager_enabled", json.Boolean(false))
	pref_set(root_p, "autofill.profile_enabled", json.Boolean(false))
	pref_set(root_p, "autofill.credit_card_enabled", json.Boolean(false))
	pref_set(root_p, "session.restore_on_startup", json.Integer(5)) // the new tab page: Iris restores its own tabs
	// one light look: Chromium's own pages (errors, the PDF viewer) are light whatever the desktop says
	pref_set(root_p, "browser.theme.color_scheme2", json.Integer(1))
	pref_set(root_p, "browser.theme.color_scheme", json.Integer(1))
	pref_set(root_p, "profile.exit_type", json.String("Normal"))
	pref_set(root_p, "profile.exited_cleanly", json.Boolean(true))

	out, err := json.marshal(root, {}, context.temp_allocator)
	if err != nil {
		engine_log("preferences: could not be written (%v)", err)
		return
	}
	if !write_file(path, out) do engine_log("preferences: %s could not be written", path)
}

// ---------------------------------------------------------------- live

/// the options changed (the settings screen, or the start): what can change now does, and the
/// answer says whether something waits for the next start of the engine
engine_apply_options :: proc(o: Engine_Options) -> (restart: bool) {
	prev := engine_opts
	engine_opts = o
	engine_options_sanitize(&engine_opts)
	restart = engine_options_restart(prev, engine_opts) && ce.applied
	ce.applied = true
	if ce.state != .Ready do return
	permissions_defaults_all()
	downloads_setup("")
	for _, id in ce.contexts do downloads_setup(id)
	for t in b.tabs do if t.cv != nil && len(t.cv.session) > 0 {
		tab_emulation_apply(t.cv)
		if engine_opts.default_zoom != prev.default_zoom && t.zoom == prev.default_zoom do tab_set_zoom(t, engine_opts.default_zoom)
	}
	if restart do engine_log("options: some take effect when Chromium starts again")
	lite_schedule()
	return
}

// ---------------------------------------------------------------- what sites kept

Clear_Kind :: enum u8 { Cookies, Cache, Site_Data }
Clear_Kinds :: bit_set[Clear_Kind]

/// clears what sites kept in every browser context that is open: cookies, the cache, and (for the
/// origins of the open tabs) their storage. The rest of the storage (a site no tab shows) is
/// cleared when the engine next starts: a marker file says so.
engine_clear_data :: proc(what: Clear_Kinds, done: proc(ok: bool)) {
	if ce.state != .Ready {
		if done != nil do done(false)
		return
	}
	ctxs := make([dynamic]string, context.temp_allocator)
	append(&ctxs, "")
	for _, id in ce.contexts do append(&ctxs, id)
	for ctx in ctxs {
		if .Cookies in what {
			cdp_fire("", "Storage.clearCookies", len(ctx) > 0 ? fmt.tprintf(`{{"browserContextId":"%s"}}`, ctx) : "")
		}
		if .Cache in what {
			// the cache is the network service's, reached through a page of that context
			for t in b.tabs do if g := t.cv; g != nil && len(g.session) > 0 && g.context_id == ctx {
				cdp_fire(g.session, "Network.clearBrowserCache", "")
				break
			}
		}
	}
	if .Site_Data in what {
		seen := make(map[string]bool, context.temp_allocator)
		for t in b.tabs do if g := t.cv; g != nil && len(g.session) > 0 {
			origin := origin_of_url(t.url)
			if len(origin) == 0 || origin in seen do continue
			seen[origin] = true
			sb := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&sb, `{{"origin":%s,"storageTypes":"all"`, json_str(origin, context.temp_allocator))
			if len(g.context_id) > 0 do fmt.sbprintf(&sb, `,"browserContextId":"%s"`, g.context_id)
			strings.write_string(&sb, "}")
			cdp_fire("", "Storage.clearDataForOrigin", strings.to_string(sb))
		}
		write_file(join({ce.profile, "iris-clear-site-data"}, context.temp_allocator), []u8{'1'})
	}
	engine_log("cleared: cookies=%v cache=%v site_data=%v", .Cookies in what, .Cache in what, .Site_Data in what)
	if done != nil do done(true)
}

/// at the start: the storage a site data clear left behind goes (nothing is using it yet)
chromium_wipe_marked :: proc() {
	marker := join({ce.profile, "iris-clear-site-data"}, context.temp_allocator)
	if !os.exists(marker) do return
	for sub in ([?]string{"Local Storage", "IndexedDB", "Session Storage", "Service Worker", "File System", "databases", "WebStorage", "Shared Dictionary", "Storage"}) {
		os.remove_all(join({ce.profile, "Default", sub}, context.temp_allocator))
	}
	os.remove(marker)
	engine_log("site data of the last run was cleared at the start")
}

// ---------------------------------------------------------------- print, save, source, tools

/// the page as a PDF (Page.printToPDF), in the file path. Chromium refuses it in some modes
/// ("not implemented"): then the answer is false and Iris says so
engine_print_pdf :: proc(t: ^Tab, path: string, done: proc(path: string, ok: bool)) {
	g := cr_live(t)
	if g == nil {
		if done != nil do done(path, false)
		return
	}
	Job :: struct { path: string, done: proc(path: string, ok: bool), session: string }
	j := new(Job)
	j^ = {strings.clone(path), done, strings.clone(g.session)}
	cdp_send(g.session, "Page.printToPDF", `{"printBackground":true,"preferCSSPageSize":true,"transferMode":"ReturnAsStream"}`, proc(r: ^Cdp_Reply, d: rawptr) {
		j := cast(^Job)d
		handle := cdp_r_str(r, "stream")
		if !r.ok || len(handle) == 0 {
			engine_log("print to PDF: refused (%s)", r.message)
			if j.done != nil do j.done(j.path, false)
			delete(j.path)
			delete(j.session)
			free(j)
			return
		}
		pdf_read(j.session, strings.clone(handle), j.path, j.done, nil)
		delete(j.session)
		free(j)
	}, j)
}

/// the stream's chunks, one after the other, into the file
@(private="file") pdf_read :: proc(session, handle, path: string, done: proc(path: string, ok: bool), buf: ^[dynamic]u8) {
	Rd :: struct { session, handle, path: string, done: proc(path: string, ok: bool), buf: ^[dynamic]u8 }
	rd := new(Rd)
	rd.session, rd.handle, rd.path, rd.done = strings.clone(session), handle, path, done
	rd.buf = buf
	if rd.buf == nil {
		rd.buf = new([dynamic]u8)
	}
	cdp_send(session, "IO.read", fmt.tprintf(`{{"handle":"%s","size":1048576}}`, handle), proc(r: ^Cdp_Reply, d: rawptr) {
		rd := cast(^Rd)d
		data := cdp_r_str(r, "data")
		if r.ok {
			if cdp_r_bool(r, "base64Encoded") {
				if raw, err := base64.decode(data, allocator = context.temp_allocator); err == nil do append(rd.buf, ..raw)
			} else {
				append(rd.buf, ..transmute([]u8)data)
			}
		}
		if r.ok && !cdp_r_bool(r, "eof") {
			pdf_read(rd.session, rd.handle, rd.path, rd.done, rd.buf)
			delete(rd.session)
			free(rd)
			return
		}
		ok := r.ok && write_file(rd.path, rd.buf[:])
		engine_log("print to PDF: %s, %d bytes (%v)", rd.path, len(rd.buf), ok)
		cdp_fire(rd.session, "IO.close", fmt.tprintf(`{{"handle":"%s"}}`, rd.handle))
		if rd.done != nil do rd.done(rd.path, ok)
		delete(rd.buf^)
		free(rd.buf)
		delete(rd.session)
		delete(rd.handle)
		delete(rd.path)
		free(rd)
	}, rd)
}

/// the page as one MHTML file (Page.captureSnapshot): what you see, saved
engine_save_page :: proc(t: ^Tab, path: string, done: proc(path: string, ok: bool)) {
	g := cr_live(t)
	if g == nil {
		if done != nil do done(path, false)
		return
	}
	Job :: struct { path: string, done: proc(path: string, ok: bool) }
	j := new(Job)
	j^ = {strings.clone(path), done}
	cdp_send(g.session, "Page.captureSnapshot", `{"format":"mhtml"}`, proc(r: ^Cdp_Reply, d: rawptr) {
		j := cast(^Job)d
		defer { delete(j.path); free(j) }
		data := cdp_r_str(r, "data")
		ok := r.ok && len(data) > 0 && write_file(j.path, transmute([]u8)data)
		engine_log("save page: %s (%v)", j.path, ok)
		if j.done != nil do j.done(j.path, ok)
	}, j)
}

/// the page's source in a tab of its own
tab_view_source :: proc(t: ^Tab) {
	if !strings.has_prefix(t.url, "http") do return
	browser_open_link(t, strings.concatenate({"view-source:", t.url}, context.temp_allocator), false)
}

/// the developer tools: Chromium has them in its own window, and with the DevTools pipe taken
/// by Iris there is no address to open them from, so the key that opens them is pressed (F12
/// or Ctrl+Shift+I): they dock beside the page, inside the page's rectangle
engine_devtools_toggle :: proc() {
	if ce.state != .Ready do return
	rv_key(88, true) // KEY_F12
	rv_key(88, false)
	engine_log("developer tools: F12 sent")
}

@(test) test_pref_set_nested :: proc(t: ^testing.T) {
	root := make(json.Object, context.temp_allocator)
	pref_set(&root, "a.b.c", json.Integer(3))
	pref_set(&root, "a.b.d", json.Boolean(true))
	pref_set(&root, "a.e", json.String("x"))
	a, ok := root["a"].(json.Object)
	testing.expect(t, ok)
	b2, ok2 := a["b"].(json.Object)
	testing.expect(t, ok2)
	c, _ := b2["c"].(json.Integer)
	d, _ := b2["d"].(json.Boolean)
	e, _ := a["e"].(json.String)
	testing.expect_value(t, c, json.Integer(3))
	testing.expect_value(t, d, json.Boolean(true))
	testing.expect_value(t, e, json.String("x"))
}

/// A page of the scenario's server asks for a tab in a container by its address, once it has
/// committed (a test hook, IRIS_ENGINE_TEST=1: Iris's container menus take a click on a chrome
/// the scenario cannot place): /hook.html?container=NAME&to=ADDRESS opens ADDRESS in the container
/// NAME (made if it is not there) and shows it
engine_test_committed :: proc(url: string) {
	if !ce.test_hooks do return
	i := strings.index(url, "/hook.html?container=")
	if i < 0 do return
	rest := url[i + len("/hook.html?container="):]
	amp := strings.index(rest, "&to=")
	if amp < 0 do return
	name, to := rest[:amp], rest[amp + len("&to="):]
	id := ""
	for k in containers do if k.name == name do id = k.id
	if len(id) == 0 do id = container_add(name, "").id
	engine_log("test hook: container %q (%s) opens %s", name, id, to)
	browser_new_tab({url = strings.clone(to, context.temp_allocator), container = id, select = true})
}

/// what a test run asks for by environment (IRIS_ENGINE_TEST=1 turns the hooks on; they are for
/// scenarios that cannot click Iris's chrome): a space made, a page printed
engine_test_ready :: proc() {
	if !ce.test_hooks do return
	ext_probe()
	if p := env("IRIS_TEST_PDF"); len(p) > 0 {
		after(9000, proc(d: rawptr) {
			if b.current == nil do return
			engine_print_pdf(b.current, string(cast(cstring)d), proc(path: string, ok: bool) {
				engine_log("test hook: print to PDF %s: %v", path, ok)
			})
		}, rawptr(strings.clone_to_cstring(p)))
	}
}
