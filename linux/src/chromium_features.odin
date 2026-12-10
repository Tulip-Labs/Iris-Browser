// What pages ask of the browser, answered by Iris's chrome: script dialogs, permissions, file
// choosers, failing certificates, downloads, and Shields (every request a page makes is
// looked at before it goes out). Each arrives as an event on the DevTools pipe (or, for
// what Chromium reports to no one, as a message of the shim in chromium_shim.odin).
package iris

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "base:intrinsics"

// ---------------------------------------------------------------- asks (dialogs and permissions)

@(private="file") ask_free :: proc(a: ^Cr_Ask) {
	delete(a.session)
	delete(a.perm)
	delete(a.origin)
	delete(a.embedded)
	delete(a.dtype)
}

@(private="file") ask_drop :: proc(id: int) {
	a, ok := b.open[id]
	if !ok do return
	ask_free(&a)
	delete_key(&b.open, id)
}

/// a tab ends: what it asked for and nobody answered goes with it
asks_forget_tab :: proc(tab_id: int) {
	ids := make([dynamic]int, context.temp_allocator)
	for id, a in b.open do if a.tab_id == tab_id do append(&ids, id)
	for id in ids do ask_drop(id)
}

@(private="file") test_answer :: proc(what: string) -> string {
	if !ce.test_hooks do return ""
	return env(what)
}

// ---------------------------------------------------------------- script dialogs

dialog_opening :: proc(g: ^Cr_Tab, params: string) {
	t := g.tab
	dtype := strings.clone(jget_string(params, "type"), context.temp_allocator)
	msg := strings.clone(jget_string(params, "message"), context.temp_allocator)
	def := strings.clone(jget_string(params, "defaultPrompt"), context.temp_allocator)
	handle :: proc(session: string, accept: bool, text: string) {
		cdp_fire(session, "Page.handleJavaScriptDialog", fmt.tprintf(`{{"accept":%v,"promptText":%s}}`, accept, json_str(text, context.temp_allocator)))
	}
	// a dialog shows over its own page only, one at a time; the others are answered at once
	// (yes to leaving a page, no to a question), so no page waits for ever
	if t == nil || !browser_dialog_admit(t) {
		handle(g.session, dtype == "alert" || dtype == "beforeunload", "")
		return
	}
	kind: int
	switch dtype {
	case "alert": kind = DIALOG_ALERT
	case "confirm": kind = DIALOG_CONFIRM
	case "prompt": kind = DIALOG_PROMPT
	case "beforeunload": kind = DIALOG_LEAVING
	}
	b.dialog_tab = t
	b.asks += 1
	id := b.asks
	b.open[id] = {kind = .Dialog, tab_id = t.id, session = strings.clone(g.session), dtype = strings.clone(dtype)}
	host := display_url(t.url, context.temp_allocator)
	engine_log("dialog asked: %s %q", dtype, msg)
	chrome_dialog(id, kind, len(host) > 0 ? host : "This page", msg, kind == DIALOG_PROMPT ? def : "")
	if how := test_answer("IRIS_TEST_DIALOG"); len(how) > 0 {
		// a test hook (IRIS_ENGINE_TEST=1): answers on its own, so a scenario need not click Iris's dialog
		Hook :: struct { id: int, yes: bool }
		h := new(Hook)
		h^ = {id, how == "accept"}
		after(150, proc(d: rawptr) {
			h := cast(^Hook)d
			defer free(h)
			if _, open := b.open[h.id]; !open do return
			// the dialog of Iris's chrome closes as if its button was pressed
			ui.dialog_open = false
			b.dialog_tab = nil
			engine_answer_dialog(h.id, h.yes, line_string(&ui.prompt))
			chrome_set_focus(false) // (the prompt's field had the keys)
			chrome_push()
		}, h)
	}
}

/// the dialog is closed (answered, or its page went)
dialog_closed :: proc(g: ^Cr_Tab) {
	t := g.tab
	if t == nil do return
	for id, a in b.open do if a.kind == .Dialog && a.tab_id == t.id {
		ask_drop(id)
		if b.dialog_tab == t do chrome_dismiss_dialog()
		return
	}
}

engine_answer_dialog :: proc(id: int, yes: bool, text: string) {
	a, ok := b.open[id]
	if !ok || a.kind != .Dialog do return
	accept := yes || a.dtype == "alert"
	engine_log("dialog answered: %v", accept)
	cdp_fire(a.session, "Page.handleJavaScriptDialog", fmt.tprintf(`{{"accept":%v,"promptText":%s}}`, accept, json_str(text, context.temp_allocator)))
	ask_drop(id)
}

engine_answer_option :: proc(id, index: int) {} // Chromium draws <select> lists itself, in the page

// ---------------------------------------------------------------- permissions

/// https://host:port of an address (what a permission is for)
origin_of_url :: proc(u: string) -> string {
	i := strings.index(u, "://")
	if i < 0 do return ""
	rest := u[i + 3:]
	end := len(rest)
	for c, k in transmute([]u8)rest do if c == '/' || c == '?' || c == '#' {
		end = k
		break
	}
	auth := rest[:end]
	if at := strings.last_index_byte(auth, '@'); at >= 0 do auth = auth[at + 1:]
	return strings.concatenate({u[:i], "://", auth}, context.temp_allocator)
}

@(private="file") perm_setting :: proc(d: Permission_Default) -> string {
	switch d {
	case .Allow: return "granted"
	case .Block: return "denied"
	case .Ask: return "prompt"
	}
	return "prompt"
}

/// Browser.setPermission: one kind, for an origin (embedded: the frame asking inside it) or, with no origin, for the whole context
@(private="file") perm_set :: proc(ctx, name, setting, origin, embedded: string) {
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, `{{"permission":{{"name":"%s"}},"setting":"%s"`, name, setting)
	if len(origin) > 0 do fmt.sbprintf(&sb, `,"origin":%s`, json_str(origin, context.temp_allocator))
	if len(embedded) > 0 && embedded != origin do fmt.sbprintf(&sb, `,"embeddedOrigin":%s`, json_str(embedded, context.temp_allocator))
	if len(ctx) > 0 do fmt.sbprintf(&sb, `,"browserContextId":"%s"`, ctx)
	strings.write_string(&sb, "}")
	cdp_send("", "Browser.setPermission", strings.to_string(sb), proc(r: ^Cdp_Reply, d: rawptr) {
		if !r.ok do engine_log("Browser.setPermission refused: %s", r.message)
	})
}

/// what the options say each kind gets until a site is decided
permissions_defaults :: proc(ctx: string) {
	o := engine_opts
	perm_set(ctx, "geolocation", perm_setting(o.perm_geolocation), "", "")
	perm_set(ctx, "notifications", perm_setting(o.perm_notifications), "", "")
	perm_set(ctx, "camera", perm_setting(o.perm_camera), "", "")
	perm_set(ctx, "microphone", perm_setting(o.perm_microphone), "", "")
	perm_set(ctx, "clipboard-read", perm_setting(o.perm_clipboard), "", "")
	// the sandbox's context: nothing of your computer
	if id, ok := ce.contexts[SANDBOX_ID]; ok && id == ctx {
		for n in ([?]string{"geolocation", "notifications", "camera", "microphone", "clipboard-read"}) do perm_set(ctx, n, "denied", "", "")
	}
}

/// every browser context takes the defaults again (the options changed)
permissions_defaults_all :: proc() {
	permissions_defaults("")
	for _, id in ce.contexts do permissions_defaults(id)
}

@(private="file") perm_default_for :: proc(p: string, cam, mic: bool) -> Permission_Default {
	o := engine_opts
	switch p {
	case "geolocation": return o.perm_geolocation
	case "notifications": return o.perm_notifications
	case:
		// camera and microphone: Block if either asked for is blocked, Allow if all are allowed
		d := Permission_Default.Allow
		if cam do d = o.perm_camera
		if mic {
			switch {
			case o.perm_microphone == .Block || d == .Block: d = .Block
			case o.perm_microphone == .Ask: d = .Ask
			}
		}
		return d
	}
}

/// the decisions of this run, by origin and kind (the profile of a context keeps none)
@(private="file") decided: map[string]bool

@(private="file") perm_words :: proc(p: string, cam, mic: bool) -> string {
	switch p {
	case "geolocation": return "know your location"
	case "notifications": return "show notifications"
	}
	switch {
	case cam && mic: return "use your camera and microphone"
	case cam: return "use your camera"
	}
	return "use your microphone"
}

/// the page's shim told the frame's answer (true or false) to the page that waits
@(private="file") perm_reply :: proc(session: string, exec_ctx, req: int, allow: bool) {
	cdp_fire(session, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s,"contextId":%d}}`, json_str(shim_call("a", fmt.tprintf("%d,%v", req, allow)), context.temp_allocator), exec_ctx))
}

@(private="file") perm_names :: proc(p: string, cam, mic: bool) -> []string {
	@(static) geo := [?]string{"geolocation"}
	@(static) note := [?]string{"notifications"}
	@(static) both := [?]string{"camera", "microphone"}
	@(static) cam_only := [?]string{"camera"}
	@(static) mic_only := [?]string{"microphone"}
	switch p {
	case "geolocation": return geo[:]
	case "notifications": return note[:]
	}
	switch {
	case cam && mic: return both[:]
	case cam: return cam_only[:]
	}
	return mic_only[:]
}

@(private="file") perm_apply :: proc(g: ^Cr_Tab, a: Cr_Ask, allow: bool) {
	for n in perm_names(a.perm, a.cam, a.mic) do perm_set(g.context_id, n, allow ? "granted" : "denied", a.origin, a.embedded)
	decided[strings.concatenate({a.origin, "|", a.embedded, "|", a.perm})] = allow
	engine_log("permission %s for %s: %s", a.perm, a.origin, allow ? "allowed" : "blocked")
}

@(private="file") perm_from_page :: proc(g: ^Cr_Tab, payload: string, exec_ctx: int) {
	t := g.tab
	p := strings.clone(jget_string(payload, "p"), context.temp_allocator)
	req := jget_int(payload, "req")
	origin := strings.clone(jget_string(payload, "o"), context.temp_allocator)
	top := jget_bool(payload, "top")
	cam, mic := jget_bool(payload, "cam"), jget_bool(payload, "mic")
	if t == nil || len(p) == 0 {
		perm_reply(g.session, exec_ctx, req, false)
		return
	}
	a := Cr_Ask{kind = .Permission, tab_id = t.id, perm = p, origin = origin_of_url(t.url), embedded = top ? "" : origin, req = req, exec_ctx = exec_ctx, cam = cam, mic = mic}
	if len(a.origin) == 0 do a.origin = origin
	// nothing of your computer for a site in the sandbox
	if t.sandboxed {
		engine_log("permission %s for %s: blocked (the sandbox)", p, a.origin)
		perm_reply(g.session, exec_ctx, req, false)
		return
	}
	if prior, found := decided[strings.concatenate({a.origin, "|", a.embedded, "|", p}, context.temp_allocator)]; found {
		perm_reply(g.session, exec_ctx, req, prior)
		return
	}
	switch perm_default_for(p, cam, mic) {
	case .Allow:
		perm_apply(g, a, true)
		perm_reply(g.session, exec_ctx, req, true)
		return
	case .Block:
		perm_apply(g, a, false)
		perm_reply(g.session, exec_ctx, req, false)
		return
	case .Ask:
	}
	// a page that keeps asking is not asked again for
	n := 0
	for _, o in b.open do if o.kind == .Permission && o.tab_id == t.id do n += 1
	if n >= 3 {
		perm_reply(g.session, exec_ctx, req, false)
		return
	}
	b.asks += 1
	id := b.asks
	a.session = strings.clone(g.session)
	a.perm = strings.clone(a.perm)
	a.origin = strings.clone(a.origin)
	a.embedded = strings.clone(a.embedded)
	b.open[id] = a
	site := display_url(t.url, context.temp_allocator)
	engine_log("permission asked: %s for %s", p, a.origin)
	chrome_permission(id, strings.concatenate({len(site) > 0 ? site : "This page", " wants to ", perm_words(p, cam, mic)}, context.temp_allocator))
	if how := test_answer("IRIS_TEST_PERM"); len(how) > 0 {
		Hook :: struct { id: int, allow: bool }
		h := new(Hook)
		h^ = {id, how == "allow"}
		after(150, proc(d: rawptr) {
			h := cast(^Hook)d
			defer free(h)
			if _, open := b.open[h.id]; open do engine_answer_permission(h.id, h.allow)
		}, h)
	}
}

engine_answer_permission :: proc(id: int, allow: bool) {
	a, ok := b.open[id]
	if !ok || a.kind != .Permission do return
	if g := cr_tab_by_id(a.tab_id); g != nil {
		perm_apply(g, a, allow)
		perm_reply(a.session, a.exec_ctx, a.req, allow)
	}
	ask_drop(id)
}

/// a tab's view, by the tab's id (nil when it has none)
cr_tab_by_id :: proc(id: int) -> ^Cr_Tab {
	for t in b.tabs do if t.id == id do return t.cv
	return nil
}

// ---------------------------------------------------------------- the shim's messages

/// the shim of a page says something (chromium_shim.odin)
bridge_called :: proc(g: ^Cr_Tab, params: string) {
	if jget_string(params, "name") != ce.bridge do return
	payload := strings.clone(jget_string(params, "payload"), context.temp_allocator)
	exec := jget_int(params, "executionContextId")
	t := g.tab
	if t == nil do return
	switch jget_string(payload, "k") {
	case "perm": perm_from_page(g, payload, exec)
	case "note":
		title := strings.clone(jget_string(payload, "t"), context.temp_allocator)
		body := strings.clone(jget_string(payload, "b"), context.temp_allocator)
		host := display_url(t.url, context.temp_allocator)
		text := len(body) > 0 ? strings.concatenate({title, ": ", body}, context.temp_allocator) : title
		engine_log("notification from %s: %s", host, text)
		browser_toast(strings.concatenate({host, ": ", text}, context.temp_allocator))
	case "menu":
		info: Context_Info
		info.link = strings.clone(jget_string(payload, "link"), context.temp_allocator)
		info.image = strings.clone(jget_string(payload, "image"), context.temp_allocator)
		info.media = strings.clone(jget_string(payload, "media"), context.temp_allocator)
		info.editable = jget_bool(payload, "ed")
		info.selection = jget_bool(payload, "sel")
		// where the pointer is: the page's device pixels, as Iris's own logical ones
		p := t.page
		if p == nil do return
		sc := p.scale > 0 ? p.scale : 1
		browser_context_menu_at(t, f32(p.pointer[0] / sc), f32(p.pointer[1] / sc), info)
	case "title":
		// only the page's top frame sends it (the shim), and only the document now shown counts
		g.shim_title = true
		title := jget_string(payload, "t")
		if title != t.title {
			set_str(&t.title, title)
			browser_tab_changed(t)
			tabs_soon()
		}
	case "fs":
		if p := t.page; p != nil && p.on_fullscreen != nil do p.on_fullscreen(p, jget_bool(payload, "on"))
	case "audio":
		if jget_bool(payload, "on") { g.audio[exec] = true } else { delete_key(&g.audio, exec) }
		browser_page_audio(t, len(g.audio) > 0)
	}
}

/// a new document in the tab: what the last one's shim said is over, and the tab's mute holds
features_committed :: proc(g: ^Cr_Tab, url: string) {
	t := g.tab
	if t == nil do return
	if len(g.audio) > 0 {
		clear(&g.audio)
		browser_page_audio(t, false)
	}
	if g.muted do mute_send(g)
	shield_cosmetic(g, url)
}

@(private="file") mute_send :: proc(g: ^Cr_Tab) {
	if len(g.session) == 0 do return
	cdp_fire(g.session, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s}}`, json_str(shim_call("m", fmt.tprintf("%v", g.muted)), context.temp_allocator)))
}

tab_set_muted :: proc(t: ^Tab, on: bool) {
	// Chromium's per-tab mute is a browser feature with no protocol command: the page's media
	// elements are muted by the shim (sound made another way, WebAudio, is not)
	g := cr_live(t)
	if g == nil do return
	g.muted = on
	mute_send(g)
}

// ---------------------------------------------------------------- the file chooser

@(private="file") Chooser :: struct {
	session: string,
	node:    int,
	retried: bool,
}

file_chooser_opened :: proc(g: ^Cr_Tab, params: string) {
	t := g.tab
	mode := jget_string(params, "mode")
	c := new(Chooser)
	c.session = strings.clone(g.session)
	c.node = jget_int(params, "backendNodeId")
	if t == nil || t.sandboxed {
		// the sandbox reads no files of yours
		if t != nil do browser_toast("Files can't be uploaded to sites in the sandbox")
		chooser_files(c, nil)
		return
	}
	portal_open_file(mode == "selectMultiple", proc(d: rawptr, files: []cstring) {
		c := cast(^Chooser)d
		picked := make([dynamic]string, context.temp_allocator)
		// the portal's list: a first entry that is no file, then the files
		if len(files) >= 2 do for f in files do if f != nil do append(&picked, string(f))
		chooser_files(c, picked[:])
	}, c)
}

@(private="file") chooser_files :: proc(c: ^Chooser, files: []string) {
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, `{{"files":[`)
	for f, i in files {
		if i > 0 do strings.write_string(&sb, ",")
		strings.write_string(&sb, json_str(f, context.temp_allocator))
	}
	fmt.sbprintf(&sb, `],"backendNodeId":%d}}`, c.node)
	cdp_send(c.session, "DOM.setFileInputFiles", strings.to_string(sb), proc(r: ^Cdp_Reply, d: rawptr) {
		c := cast(^Chooser)d
		if !r.ok && !c.retried && strings.contains(r.message, "not enabled") {
			// the DOM domain is on only for as long as this takes
			c.retried = true
			cdp_fire(c.session, "DOM.enable", "")
			// (the first attempt's parameters are not kept: ask again from the portal's list is not possible; cancel)
			cdp_fire(c.session, "DOM.disable", "")
		}
		delete(c.session)
		free(c)
	}, c)
}

// ---------------------------------------------------------------- failing certificates

@(private="file") cert_words :: proc(code: string) -> string {
	switch code {
	case "net::ERR_CERT_AUTHORITY_INVALID": return "The certificate was not issued by an authority your computer trusts"
	case "net::ERR_CERT_DATE_INVALID": return "The certificate has expired, or is not valid yet"
	case "net::ERR_CERT_COMMON_NAME_INVALID": return "The certificate is for another site"
	case "net::ERR_CERT_REVOKED": return "The certificate was revoked"
	case "net::ERR_CERT_WEAK_SIGNATURE_ALGORITHM", "net::ERR_CERT_WEAK_KEY": return "The certificate is too weak"
	case "net::ERR_CERT_NAME_CONSTRAINT_VIOLATION": return "The certificate breaks its issuer's rules"
	case "net::ERR_CERT_VALIDITY_TOO_LONG": return "The certificate is valid for longer than browsers allow"
	case "net::ERR_CERT_TRANSPARENCY_REQUIRED": return "The certificate is not in the public logs"
	case "net::ERR_CERT_SYMANTEC_LEGACY": return "The certificate is of a distrusted issuer"
	case "net::ERR_SSL_PINNED_KEY_NOT_IN_CERT_CHAIN": return "The site's key does not match what Chromium expects of it"
	}
	return "The site's certificate cannot be trusted"
}

/// Security.certificateError: Iris's page (interstitial.odin) first; the certificate is let
/// through only for the host you chose, in the sandbox tab you chose it in
cert_error_event :: proc(g: ^Cr_Tab, session, params: string) {
	eid := jget_int(params, "eventId")
	code := strings.clone(jget_string(params, "errorType"), context.temp_allocator)
	u := strings.clone(jget_string(params, "requestURL"), context.temp_allocator)
	respond :: proc(session: string, eid: int, action: string) {
		cdp_fire(session, "Security.handleCertificateError", fmt.tprintf(`{{"eventId":%d,"action":"%s"}}`, eid, action))
	}
	t := g.tab
	if t == nil {
		respond(session, eid, "cancel")
		return
	}
	// the page itself, not something it loads
	host, _ := host_of(u, context.temp_allocator)
	nav_host, _ := host_of(g.nav_url, context.temp_allocator)
	main := len(host) > 0 && host == nav_host
	switch cert_decide(t, u) {
	case .Upgrade_Failed:
		engine_log("certificate error for %s (%s): the https try of an http address", u, code)
		respond(session, eid, "cancel")
		https_failed(t, u)
	case .Allowed:
		engine_log("certificate error for %s (%s): let through, by your choice in this sandboxed tab", u, code)
		respond(session, eid, "continue")
	case .Block:
		engine_log("certificate error for %s (%s): blocked%s", u, code, main ? ", Iris's page" : " (not the page itself)")
		respond(session, eid, "cancel")
		if main {
			cert_block(t, u, cert_words(code), code, nil)
			if ce.test_hooks && env("IRIS_TEST_CERT") == "proceed" {
				// a test hook: the "Show anyway" button pressed for you, so a scenario need not click the details open
				after(700, proc(d: rawptr) {
					id := int(uintptr(d))
					for t in b.tabs do if t.id == id && t.cert_error != nil {
						engine_log("test hook: Show anyway pressed")
						cert_proceed(t)
					}
				}, rawptr(uintptr(t.id)))
			}
		}
	}
}

/// "Show anyway": the tab goes to a view of the sandbox (a browser context of its own, with no
/// cookies or sign-ins of yours), where this host's certificate is let through
tab_cert_proceed :: proc(t: ^Tab, url, host: string, engine: rawptr) {
	if t.cv != nil do tab_release_web(t)
	t.sandboxed = true
	if len(host) > 0 && host not_in t.allowed_certs do t.allowed_certs[strings.clone(host)] = true
	tab_load(t, url)
}

tab_cert_release :: proc(engine: rawptr) {}

// ---------------------------------------------------------------- downloads

/// where files go (Iris's Downloads folder), for a browser context
downloads_setup :: proc(ctx: string) {
	dir := downloads_dir()
	make_dirs(dir)
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, `{{"behavior":"allowAndName","downloadPath":%s,"eventsEnabled":true`, json_str(dir, context.temp_allocator))
	if len(ctx) > 0 do fmt.sbprintf(&sb, `,"browserContextId":"%s"`, ctx)
	strings.write_string(&sb, "}")
	cdp_send("", "Browser.setDownloadBehavior", strings.to_string(sb), proc(r: ^Cdp_Reply, d: rawptr) {
		if !r.ok do engine_log("downloads: Browser.setDownloadBehavior refused: %s", r.message)
	})
}

@(private="file") download_of :: proc(guid: string) -> ^Download {
	return ce.dl_known[guid]
}

download_will_begin :: proc(params: string) {
	guid := strings.clone(jget_string(params, "guid"), context.temp_allocator)
	name := strings.clone(jget_string(params, "suggestedFilename"), context.temp_allocator)
	frame := jget_string(params, "frameId")
	if _, known := ce.dl_known[guid]; len(guid) == 0 || known do return
	// a download of a sandboxed tab is not kept
	for t in b.tabs do if t.sandboxed && t.cv != nil && t.cv.target_id == frame {
		browser_toast("Downloads are off for sites in the sandbox")
		cdp_fire("", "Browser.cancelDownload", fmt.tprintf(`{{"guid":"%s","browserContextId":"%s"}}`, guid, t.cv.context_id))
		return
	}
	d := new(Download)
	d.id = next_download
	next_download += 1
	p := unique_download(len(name) > 0 ? name : "download")
	d.path = p
	d.name = filepath_base(p)
	d.guid = strings.clone(guid)
	d.tmp = join({downloads_dir(), guid})
	for t in b.tabs do if t.cv != nil && t.cv.target_id == frame do d.ctx = strings.clone(t.cv.context_id)
	ce.dl_known[d.guid] = d
	inject_at(&downloads, 0, d)
	engine_log("download %d begins: %s", d.id, d.name)
	download_changed(d)
}

@(private="file") filepath_base :: proc(p: string) -> string {
	i := strings.last_index_byte(p, '/')
	return i < 0 ? p : p[i + 1:]
}

download_progress :: proc(params: string) {
	guid := strings.clone(jget_string(params, "guid"), context.temp_allocator)
	d := download_of(guid)
	if d == nil {
		// cleared from the list while it ran: no record to write into, but the file it goes on to
		// make is still named as it would have been (and a cancelled one leaves nothing)
		if path, orphan := ce.dl_orphan[guid]; orphan {
			switch jget_string(params, "state") {
			case "completed":
				os.rename(join({downloads_dir(), guid}, context.temp_allocator), path)
				delete_key(&ce.dl_orphan, guid)
				delete(path)
				delete_key(&ce.dl_known, guid)
			case "canceled":
				os.remove(join({downloads_dir(), guid}, context.temp_allocator))
				delete_key(&ce.dl_orphan, guid)
				delete(path)
				delete_key(&ce.dl_known, guid)
			}
		}
		return
	}
	state := jget_string(params, "state")
	total := jget_f64(params, "totalBytes")
	got := jget_f64(params, "receivedBytes")
	d.received = u64(max(0, got))
	if total > 0 do d.progress = got / total
	switch state {
	case "completed":
		// Chromium named the file by its guid: it takes its own name now
		if err := os.rename(d.tmp, d.path); err != nil {
			engine_log("download %d: the file could not take its name (%v)", d.id, err)
			d.failed = true
		} else {
			d.done = true
			d.progress = 1
			engine_log("download %d done: %s, %d bytes", d.id, d.name, d.received)
		}
		download_release(d)
	case "canceled":
		d.failed = true
		os.remove(d.tmp)
		engine_log("download %d cancelled", d.id)
		download_release(d)
	}
	download_changed(d)
}

download_cancel :: proc(d: ^Download) {
	d.cancelled = true
	if len(d.guid) > 0 {
		cdp_fire("", "Browser.cancelDownload", fmt.tprintf(`{{"guid":"%s"%s}}`, d.guid, len(d.ctx) > 0 ? fmt.tprintf(`,"browserContextId":"%s"`, d.ctx) : ""))
	}
}

/// a download needs no handle once it ends
download_release :: proc(d: ^Download) {
	if len(d.guid) > 0 {
		if !d.done && !d.failed && !d.cancelled {
			// the record goes while the download runs (cleared from the list): its guid stays
			// known with no record, so a later event neither brings it back nor writes into it
			ce.dl_known[d.guid] = nil
			ce.dl_orphan[strings.clone(d.guid)] = strings.clone(d.path)
		} else {
			delete_key(&ce.dl_known, d.guid)
		}
		delete(d.guid)
		d.guid = ""
	}
	delete(d.tmp)
	d.tmp = ""
	delete(d.ctx)
	d.ctx = ""
}

/// saves an address (a link's, an image's): a link made and clicked in the page, which Chromium
/// downloads when the address is the page's own site or answers as an attachment (an address of
/// another site that shows inline is opened in the tab: the protocol has no "download this")
tab_download :: proc(t: ^Tab, url: string) {
	g := cr_live(t)
	if g == nil do return
	js := fmt.tprintf(`(() => {{ const a = document.createElement('a'); a.href = %s; a.download = %s; a.style.display = 'none'; (document.body || document.documentElement).appendChild(a); a.click(); a.remove(); }})()`, json_str(url, context.temp_allocator), json_str(link_file_name(url), context.temp_allocator))
	tab_run_in(g, js, true, nil, nil)
}

// ---------------------------------------------------------------- Shields: every request is looked at

/// the shield for the page the tab shows: on or off for its site, and the page's own exception
tab_shields_apply :: proc(t: ^Tab, host: string) {
	shield_apply(t, t.url, host)
}

@(private="file") shield_apply :: proc(t: ^Tab, url, host: string) {
	g := t.cv
	if g == nil do return
	on := shields_on_for(host)
	g.shield_on = on
	g.page_ignore = on ? matcher_page_ignore(engine_matcher(), url, host) : -1
}

/// new rules or the switch changed: every open page takes them
browser_reapply_shields :: proc() {
	for t in b.tabs do if g := t.cv; g != nil {
		h, _ := host_of(t.url, context.temp_allocator)
		tab_shields_apply(t, h)
		// Fetch is on only while Shields are
		if len(g.session) > 0 {
			if settings().shields && !g.fetch_on do shield_attach(g, g.session)
			if !settings().shields && g.fetch_on {
				g.fetch_on = false
				cdp_fire(g.session, "Fetch.disable", "")
				for c in g.children do cdp_fire(c, "Fetch.disable", "")
			}
		}
	}
}

/// Fetch for a page: each request it makes waits for Iris's answer (a few hundred bytes each way)
shield_attach :: proc(g: ^Cr_Tab, sid: string) {
	if !settings().shields || g.fetch_on do return
	g.fetch_on = true
	cdp_fire(sid, "Fetch.enable", `{"patterns":[{"urlPattern":"*"}]}`)
}

shield_attach_child :: proc(sid: string) {
	cdp_fire(sid, "Fetch.enable", `{"patterns":[{"urlPattern":"*"}]}`)
}

@(private="file") fetch_continue :: proc(session, rid: string) {
	cdp_fire(session, "Fetch.continueRequest", fmt.tprintf(`{{"requestId":"%s"}}`, rid))
}

/// Fetch.requestPaused: the hot path (one for each request of every page). Nothing here
/// allocates beyond the answer's own text.
shield_paused :: proc(g: ^Cr_Tab, session, params: string) {
	rid, _, _ := jget_str(params, "requestId")
	rt, _, _ := jget_str(params, "resourceType")
	frame, _, _ := jget_str(params, "frameId")
	req, _ := jget(params, "request")
	url := jget_string(req, "url")
	t := g.tab
	// the page itself: never blocked here (a navigation to a blocked site is Iris's own check, shields.odin),
	// and its address is where the shield for this page is decided, before its first request
	if rt == "Document" && frame == g.target_id {
		if t != nil && strings.has_prefix(url, "http") {
			h, _ := host_of(url, context.temp_allocator)
			shield_apply(t, url, h)
		}
		fetch_continue(session, rid)
		return
	}
	m := engine_matcher()
	if m == nil || !g.shield_on || !strings.has_prefix(url, "http") {
		fetch_continue(session, rid)
		return
	}
	ce.shield_seen += 1
	host, _ := host_of(url, context.temp_allocator)
	page := len(g.cr_url) > 0 ? g.cr_url : url
	page_host, _ := host_of(page, context.temp_allocator)
	if len(page_host) == 0 do page_host = host
	// Brave's engine, once it is built: blocks, surrogates (a harmless stand-in for a tracker's
	// script) and $removeparam. Iris's own domain list is the answer until it is there
	if e := engine_adblock(); e != nil {
		action, payload := core_adblock_check_c(e, url, page, adblock_type_of(rt))
		switch action {
		case CORE_BLOCK:
			shield_block(session, rid, url, rt)
		case CORE_REDIRECT:
			if !strings.has_prefix(payload, "data:") || !shield_fulfill(session, rid, payload) do shield_block(session, rid, url, rt)
		case CORE_REWRITE:
			if strings.has_prefix(payload, "http") {
				cdp_fire(session, "Fetch.continueRequest", fmt.tprintf(`{{"requestId":"%s","url":%s}}`, rid, json_str(payload, context.temp_allocator)))
			} else {
				fetch_continue(session, rid)
			}
		case:
			fetch_continue(session, rid)
		}
		return
	}
	if matcher_blocks(m, url, host, page_host, g.page_ignore, req_type_of(rt), rt == "Document") {
		shield_block(session, rid, url, rt)
		return
	}
	fetch_continue(session, rid)
}

@(private="file") shield_block :: proc(session, rid, url, rt: string) {
	ce.shield_blocked += 1
	if ce.debug || ce.log_fd != 0 do engine_log("shield blocked: %s (%s)", url, rt)
	cdp_fire(session, "Fetch.failRequest", fmt.tprintf(`{{"requestId":"%s","errorReason":"BlockedByClient"}}`, rid))
}

/// a surrogate: a data: address's content answers the request
@(private="file") shield_fulfill :: proc(session, rid, payload: string) -> bool {
	rest := payload[len("data:"):]
	comma := strings.index_byte(rest, ',')
	if comma < 0 do return false
	meta, body := rest[:comma], rest[comma + 1:]
	is64 := strings.has_suffix(meta, ";base64")
	mime := strings.trim_suffix(meta, ";base64")
	if len(mime) == 0 do mime = "text/plain"
	enc := body
	if !is64 {
		raw := make([dynamic]u8, context.temp_allocator)
		for i := 0; i < len(body); i += 1 {
			c := body[i]
			if c == '%' && i + 2 < len(body) {
				hi, lo := hex_val(body[i + 1]), hex_val(body[i + 2])
				if hi >= 0 && lo >= 0 {
					append(&raw, u8(hi * 16 + lo))
					i += 2
					continue
				}
			}
			append(&raw, c)
		}
		enc = base64.encode(raw[:], allocator = context.temp_allocator)
	}
	cdp_fire(session, "Fetch.fulfillRequest", fmt.tprintf(`{{"requestId":"%s","responseCode":200,"responseHeaders":[{{"name":"Content-Type","value":%s}}],"body":"%s"}}`, rid, json_str(mime, context.temp_allocator), enc))
	return true
}

@(private="file") hex_val :: proc(c: u8) -> int {
	switch c {
	case '0' ..= '9': return int(c - '0')
	case 'a' ..= 'f': return int(c - 'a') + 10
	case 'A' ..= 'F': return int(c - 'A') + 10
	}
	return -1
}

/// what Shields hide on the page that committed, as a style sheet and (Brave's engine) scripts
shield_cosmetic :: proc(g: ^Cr_Tab, u: string) {
	if !g.shield_on || len(g.session) == 0 || !strings.has_prefix(u, "http") do return
	h, _ := host_of(u, context.temp_allocator)
	css := matcher_css(engine_matcher(), u, h, context.temp_allocator)
	if e := engine_adblock(); e != nil {
		ecss, script, _ := core_adblock_cosmetic(e, u)
		if len(script) > 0 do cdp_fire(g.session, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s}}`, json_str(script, context.temp_allocator)))
		css = ecss
	}
	if len(css) == 0 do return
	js := fmt.tprintf(`(() => {{ const add = () => {{ const s = document.createElement('style'); s.textContent = %s; (document.head || document.documentElement).appendChild(s); }}; if (document.documentElement) add(); else document.addEventListener('readystatechange', add, {{ once: true }}); }})();`, json_str(css, context.temp_allocator))
	cdp_fire(g.session, "Runtime.evaluate", fmt.tprintf(`{{"expression":%s}}`, json_str(js, context.temp_allocator)))
}

@(private="file") _features_unused :: intrinsics.atomic_load
