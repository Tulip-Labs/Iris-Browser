// Iris's tabs as Chromium targets, and what a page tells Iris through them.
//
// One Iris tab is one page target of Chromium, in the browser context of its
// container (a space) or in the private one, created hidden (background) and
// brought to the front only when Iris shows it. Everything a tab reports
// arrives as an event on the one DevTools pipe, flat-attached by session id;
// nothing is polled.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------- the events

/// every message of Chromium that is not an answer, by its method; the ones that come
/// by thousands (a request a page makes) are the first cases
cdp_event :: proc(m: ^Cdp_Msg) {
	if len(m.session) > 0 {
		g := ce.sessions[m.session]
		if g == nil do return
		if len(m.method) > 4 && (m.method[:5] == "Page." || m.method[:5] == "Runt") {
			g.page_events += 1
			if ce.test_hooks && len(g.trace) < 60 do append(&g.trace, strings.clone(m.method[5:] if m.method[:5] == "Page." else m.method))
		}
		switch m.method {
		case "Fetch.requestPaused": shield_paused(g, m.session, m.params)
		case "Page.frameStartedLoading": on_loading(g, m.params, true)
		case "Page.frameStoppedLoading": on_loading(g, m.params, false)
		case "Page.frameNavigated": on_navigated(g, m.params)
		case "Page.navigatedWithinDocument": on_same_document(g, m.params)
		case "Page.domContentEventFired": if g.tab != nil && g.busy do g.tab.progress = max(g.tab.progress, 0.7)
		case "Page.backForwardCacheNotUsed": bfcache_not_used(g, m.params)
		case "Page.javascriptDialogOpening": dialog_opening(g, m.params)
		case "Page.javascriptDialogClosed": dialog_closed(g)
		case "Page.fileChooserOpened": file_chooser_opened(g, m.params)
		case "Runtime.bindingCalled": bridge_called(g, m.params)
		case "Security.certificateError": cert_error_event(g, m.session, m.params)
		case "Target.attachedToTarget": child_attached(g, m.session, m.params)
		case "Target.detachedFromTarget":
			if sid := jget_string(m.params, "sessionId"); len(sid) > 0 do delete_key(&ce.sessions, sid)
		case "Inspector.targetCrashed": on_crashed(g)
		}
		return
	}
	switch m.method {
	case "Target.targetInfoChanged": on_target_info(m.params)
	case "Target.attachedToTarget": on_attached(m.params)
	case "Target.targetDestroyed": on_destroyed(m.params)
	case "Target.targetCrashed": if g := ce.targets[jget_string(m.params, "targetId")]; g != nil do on_crashed(g)
	case "Target.detachedFromTarget":
		if sid := jget_string(m.params, "sessionId"); len(sid) > 0 do delete_key(&ce.sessions, sid)
	case "Browser.downloadWillBegin": download_will_begin(m.params)
	case "Browser.downloadProgress": download_progress(m.params)
	}
}

// ---------------------------------------------------------------- the tabs, in the log (for tests and for people)

@(private="file") tabs_pending: bool

/// the list of tabs as Iris has it, once the turn is over (only where a log is kept)
tabs_soon :: proc() {
	if (ce.log_fd == 0 && !ce.debug) || tabs_pending do return
	tabs_pending = true
	idle(proc(_: rawptr) {
		tabs_pending = false
		@(static) last: string
		sb := strings.builder_make(context.temp_allocator)
		for t, i in b.tabs {
			if i > 0 do strings.write_string(&sb, " | ")
			fmt.sbprintf(&sb, "%s[%d] %q %q%s", t == b.current ? "*" : "", t.id, t.title, t.url, t.loading ? " loading" : "")
		}
		s := strings.to_string(sb)
		if s == last do return
		delete(last)
		last = strings.clone(s)
		engine_log("tabs: %s", s)
	}, nil)
}

// ---------------------------------------------------------------- a tab's view

tab_has_view :: proc(t: ^Tab) -> bool { return t.cv != nil }

tab_ensure_web :: proc(t: ^Tab, related: rawptr = nil) -> ^Cr_Tab {
	if t.cv != nil do return t.cv
	g: ^Cr_Tab
	if related != nil {
		g = cast(^Cr_Tab)related // a pop-up's target, already there
	} else {
		g = new(Cr_Tab)
	}
	g.tab = t
	t.cv = g
	t.page = page_new(t)
	browser_attach(t)
	tabs_soon()
	return g
}

tab_release_web :: proc(t: ^Tab) {
	g := t.cv
	if g == nil do return
	browser_forget_dialog(t)
	asks_forget_tab(t.id)
	browser_detach(t)
	if ce.shown == t do ce.shown = nil
	tabs_soon()
	if g.created && !g.closing && len(g.target_id) > 0 && cdp.open {
		g.closing = true
		cdp_fire("", "Target.closeTarget", fmt.tprintf(`{{"targetId":"%s"}}`, g.target_id))
	}
	cr_forget(g)
	t.cv = nil
	page_free(t.page)
	t.page = nil
	forget_certs(t)
}

/// a target's records go (its pop-ups' too): the tab itself is the caller's
@(private="file") cr_forget :: proc(g: ^Cr_Tab) {
	if len(g.target_id) > 0 do delete_key(&ce.targets, g.target_id)
	if len(g.session) > 0 do delete_key(&ce.sessions, g.session)
	for c in g.children {
		delete_key(&ce.sessions, c)
		delete(c)
	}
	delete(g.children)
	delete(g.hist_ids)
	for s in ([?]^string{&g.target_id, &g.session, &g.context_id, &g.pending_url, &g.cr_url, &g.main_frame, &g.discard_url, &g.zoom_script, &g.popup_from, &g.nav_url, &g.reader_html, &g.reader_base, &g.find_text, &g.icon_key}) {
		delete(s^)
		s^ = ""
	}
	free(g)
}

tab_view_free :: proc(t: ^Tab) {}

// ---------------------------------------------------------------- making the target

/// the browser context a tab lives in: "" the default one (Home), or its container's, or
/// the private one. ok is false while the context is being made.
@(private="file") context_for :: proc(t: ^Tab) -> (id: string, ok: bool) {
	key := ctx_key(t)
	if len(key) == 0 do return "", true
	if c, found := ce.contexts[key]; found do return c, true
	return "", false
}

/// the key of the browser context a tab belongs in: its container's, or the sandbox's
@(private="file") ctx_key :: proc(t: ^Tab) -> string {
	if t.sandboxed do return SANDBOX_ID
	return t.container
}

/// the tabs waiting for a browser context to be made, by container
@(private="file") ctx_waiters: map[string][dynamic]int

@(private="file") context_make :: proc(container: string) {
	if ce.making_context[container] do return
	ce.making_context[strings.clone(container)] = true
	key := new(string)
	key^ = strings.clone(container)
	// not disposed when the DevTools session ends: Iris ends it only when it quits
	cdp_send("", "Target.createBrowserContext", `{"disposeOnDetach":false}`, proc(r: ^Cdp_Reply, d: rawptr) {
		key := cast(^string)d
		defer { delete(key^); free(key) }
		delete_key(&ce.making_context, key^)
		id := cdp_r_str(r, "browserContextId")
		if !r.ok || len(id) == 0 {
			engine_log("no browser context for %q: %s (its tabs are not opened in the default one's place: refused)", key^, r.message)
			// fail closed: a tab that could not be kept apart is not opened
			browser_toast(key^ == PRIVATE_ID ? "A private tab could not be kept apart from your other tabs, so it was not opened." : "Chromium could not make a space of its own for this tab, so it was not opened.")
			if w, found := ctx_waiters[key^]; found {
				for tid in w do for t in b.tabs do if t.id == tid do browser_close_later(t)
				delete(w)
				delete_key(&ctx_waiters, key^)
			}
			return
		}
		ce.contexts[strings.clone(key^)] = strings.clone(id)
		engine_log("browser context for %s: %s", key^ == PRIVATE_ID ? "private tabs" : fmt.tprintf("space %s", key^), id)
		// what a context needs once: downloads into Iris's folder, the permission defaults
		downloads_setup(id)
		permissions_defaults(id)
		if w, found := ctx_waiters[key^]; found {
			for tid in w do for t in b.tabs do if t.id == tid && t.cv != nil && !t.cv.created {
				cr_create_target(t)
			}
			delete(w)
			delete_key(&ctx_waiters, key^)
		}
	}, key)
}

/// Target.createTarget for a tab (about:blank first: the page is set up before it goes anywhere)
cr_create_target :: proc(t: ^Tab) {
	g := t.cv
	if g == nil || g.created || ce.state != .Ready do return
	ctx, ok := context_for(t)
	if !ok {
		// the context is made first; the tab follows when it is there
		key := ctx_key(t)
		w := ctx_waiters[key]
		already := false
		for tid in w do if tid == t.id do already = true
		if !already {
			append(&w, t.id)
			if key in ctx_waiters { ctx_waiters[key] = w } else { ctx_waiters[strings.clone(key)] = w }
		}
		context_make(key)
		return
	}
	g.created = true
	g.closing = false
	set_str(&g.context_id, ctx)
	ce.creating += 1
	Made :: struct { tab_id: int }
	made := new(Made)
	made.tab_id = t.id
	params := len(ctx) > 0 ? fmt.tprintf(`{{"url":"about:blank","background":true,"browserContextId":"%s"}}`, ctx) : `{"url":"about:blank","background":true}`
	cdp_send("", "Target.createTarget", params, proc(r: ^Cdp_Reply, d: rawptr) {
		made := cast(^Made)d
		defer free(made)
		ce.creating -= 1
		tid := cdp_r_str(r, "targetId")
		var_t: ^Tab
		for t in b.tabs do if t.id == made.tab_id && t.cv != nil {
			var_t = t
			break
		}
		if !r.ok || len(tid) == 0 {
			engine_log("Target.createTarget failed: %s", r.message)
			if var_t != nil do var_t.cv.created = false
			return
		}
		if var_t == nil {
			// the tab was closed while the page was being made
			cdp_fire("", "Target.closeTarget", fmt.tprintf(`{{"targetId":"%s"}}`, tid))
			return
		}
		g := var_t.cv
		set_str(&g.target_id, tid)
		ce.targets[strings.clone(tid)] = g
		// its attach event may be here already
		for u, i in ce.unclaimed do if u.target_id == tid {
			sid := strings.clone(u.session)
			waiting := u.waiting
			delete(u.session)
			delete(u.target_id)
			delete(u.url)
			delete(u.opener)
			delete(u.ctx)
			ordered_remove(&ce.unclaimed, i)
			cr_attached(g, sid, waiting)
			delete(sid)
			break
		}
		unclaimed_settle()
	}, made)
	engine_log("target for tab %d is being made%s", t.id, len(ctx) > 0 ? " in its context" : "")
}

/// a tab is detached as soon as it is made: tabs that were opened before the engine was ready
engine_flush_pending :: proc() {
	for t in b.tabs {
		g := t.cv
		if g == nil || g.created || g.life == .Discarded do continue
		cr_create_target(t)
	}
	if t := ce.shown; t != nil && t.cv != nil do page_activate(t)
}

// ---------------------------------------------------------------- attached

/// a session came for a page target
@(private="file") on_attached :: proc(params: string) {
	sid := jget_string(params, "sessionId")
	ti, _ := jget(params, "targetInfo")
	tid := jget_string(ti, "targetId")
	kind := jget_string(ti, "type")
	waiting := jget_bool(params, "waitingForDebugger")
	if len(sid) == 0 do return
	if kind != "page" {
		// the service worker of an extension, which Iris attached to for a moment (its badge)
		if ext_owns_target(tid) do return
		// workers and the like are not Iris's: let them run, and let them go
		if waiting do cdp_fire(sid, "Runtime.runIfWaitingForDebugger", "")
		cdp_fire("", "Target.detachFromTarget", fmt.tprintf(`{{"sessionId":"%s"}}`, sid))
		return
	}
	if g := ce.targets[tid]; g != nil {
		cr_attached(g, sid, waiting)
		return
	}
	// the window's own first page: kept to the end, never shown (closing the last tab would end the browser)
	if ce.state != .Ready && len(ce.parking) == 0 {
		ce.parking = strings.clone(tid)
		ce.parking_session = strings.clone(sid)
		if waiting do cdp_fire(sid, "Runtime.runIfWaitingForDebugger", "")
		engine_log("parking page: %s", tid)
		return
	}
	if tid == ce.parking do return
	u := Cr_Unclaimed{
		session = strings.clone(sid), target_id = strings.clone(tid), url = strings.clone(jget_string(ti, "url")),
		opener = strings.clone(jget_string(ti, "openerId")), can_access_opener = jget_bool(ti, "canAccessOpener"),
		waiting = waiting, ctx = strings.clone(jget_string(ti, "browserContextId")),
	}
	append(&ce.unclaimed, u)
	unclaimed_settle()
}

/// the pages that waited for a command's answer are looked at again
cr_settle :: proc() { unclaimed_settle() }

/// pages nobody claims, once every command that makes one has been answered, are pop-ups
@(private="file") unclaimed_settle :: proc() {
	if ce.creating > 0 do return
	i := 0
	for i < len(ce.unclaimed) {
		u := ce.unclaimed[i]
		// a page made by an Iris command with no opener is not a pop-up; its answer is here, so it is claimed already
		if len(u.opener) == 0 && ce.targets[u.target_id] != nil {
			i += 1
			continue
		}
		ordered_remove(&ce.unclaimed, i)
		// an extension's own page (its popup, its options): the pane, never a tab
		if ext_claim_page(u.session, u.target_id, u.url, u.waiting) {
			delete(u.session)
			delete(u.target_id)
			delete(u.url)
			delete(u.opener)
			delete(u.ctx)
			continue
		}
		popup_arrived(u)
		delete(u.session)
		delete(u.target_id)
		delete(u.url)
		delete(u.opener)
		delete(u.ctx)
	}
}

/// The invariant: a page that was sent somewhere is heard from within HEARD_MS (its first Page event,
/// frameStartedLoading, comes with the navigation). Seen on the CI runner: now and then a tab's
/// session stays attached to the blank page's renderer while the page loads in another, and says
/// nothing (no title, no load end, no shim messages). Then the session is made again, twice at most,
/// and the page is sent again; the log says so. Cost: one timer per new tab, 2.5 s long.
HEARD_MS :: 2500

@(private="file") heard_arm :: proc(g: ^Cr_Tab) {
	g.page_events = 0
	if ce.test_hooks {
		// a test run says, 8 s after a page was sent, what its session had said if the page has not finished
		after(8000, proc(d: rawptr) {
			id := int(uintptr(d))
			for t in b.tabs do if t.id == id && t.cv != nil && !t.cv.finished {
				engine_log("test: tab %d has not finished loading; its events: %s (cr_url %s, busy %v)", t.id, strings.join(t.cv.trace[:], " ", context.temp_allocator), t.cv.cr_url, t.cv.busy)
			}
		}, rawptr(uintptr(g.tab.id)))
	}
	after(HEARD_MS, proc(d: rawptr) {
		id := int(uintptr(d))
		for t in b.tabs do if t.id == id && t.cv != nil do heard_check(t.cv)
	}, rawptr(uintptr(g.tab.id)))
}

@(private="file") heard_check :: proc(g: ^Cr_Tab) {
	if g.page_events > 0 || !g.attached || g.closing || g.life == .Discarded || len(g.target_id) == 0 || g.tab == nil || ce.state != .Ready do return
	if g.reattached >= 2 {
		engine_log("tab %d: still not heard from after %d new sessions: given up", g.tab.id, g.reattached)
		return
	}
	g.reattached += 1
	engine_log("tab %d: no page events from its session after %d ms: a new session (%d)", g.tab.id, HEARD_MS, g.reattached)
	old := strings.clone(g.session, context.temp_allocator)
	cdp_fire("", "Target.detachFromTarget", fmt.tprintf(`{{"sessionId":"%s"}}`, old))
	delete_key(&ce.sessions, old)
	g.attached = false
	set_str(&g.session, "")
	g.fetch_on = false
	// the page goes again, in a session that has the shim registered
	set_str(&g.pending_url, len(g.nav_url) > 0 ? g.nav_url : g.tab.url)
	cdp_fire("", "Target.attachToTarget", fmt.tprintf(`{{"targetId":"%s","flatten":true}}`, g.target_id))
}

/// the commands a page gets when its session starts. They go out together, in one write.
cr_attached :: proc(g: ^Cr_Tab, sid: string, waiting: bool) {
	if g.attached && g.session == sid do return
	set_str(&g.session, sid)
	g.attached = true
	ce.sessions[strings.clone(sid)] = g
	engine_log("attached: tab %d session %s", g.tab != nil ? g.tab.id : 0, sid)
	// the domains a page needs, and no more (each one costs events on the pipe)
	cdp_fire(sid, "Page.enable", "")
	cdp_fire(sid, "Runtime.enable", "")
	cdp_fire(sid, "Runtime.addBinding", fmt.tprintf(`{{"name":"%s"}}`, ce.bridge))
	cdp_fire(sid, "Page.addScriptToEvaluateOnNewDocument", fmt.tprintf(`{{"source":%s}}`, json_str(shim_source(), context.temp_allocator)))
	cdp_fire(sid, "Page.setInterceptFileChooserDialog", `{"enabled":true}`)
	cdp_fire(sid, "Security.enable", "")
	cdp_fire(sid, "Security.setOverrideCertificateErrors", `{"override":true}`)
	tab_emulation_apply(g)
	shield_attach(g, sid)
	if waiting do cdp_fire(sid, "Runtime.runIfWaitingForDebugger", "")
	t := g.tab
	if t == nil do return
	// The invariant: a page is sent to its address only once the renderer has acknowledged the commands
	// that set it up (the shim, the domains). Sent together with them, the navigation could commit in
	// another renderer process before that one had the setup (DevTools carries over only what the old
	// renderer had answered): then the page ran with no shim, said no frameNavigated, and was not heard
	// (seen on the CI runner in about half the runs). The answers come in order, so the answer to the
	// last setup command is the barrier. Cost: one round trip (a millisecond) before a new tab loads.
	if len(g.pending_url) > 0 {
		BarrierTab :: struct { tab_id: int, session: string }
		bt := new(BarrierTab)
		bt^ = {t.id, strings.clone(sid)}
		cdp_send(sid, "Page.getFrameTree", "", proc(r: ^Cdp_Reply, d: rawptr) {
			bt := cast(^BarrierTab)d
			defer { delete(bt.session); free(bt) }
			for t in b.tabs do if t.id == bt.tab_id && t.cv != nil && t.cv.session == bt.session && len(t.cv.pending_url) > 0 {
				g := t.cv
				u := strings.clone(g.pending_url, context.temp_allocator)
				delete(g.pending_url)
				g.pending_url = ""
				cr_navigate(g, u)
				heard_arm(g)
			}
		}, bt)
	}
	if t == ce.shown {
		page_activate(t)
	} else {
		// not on screen: its time in the background starts (freezing, discarding: chromium_lite.odin)
		if g.bg_since == 0 do g.bg_since = now_s()
		lite_schedule()
	}
	// a new tab opens at the zoom the options say
	if t.zoom == 1 && engine_opts.default_zoom != 1 && engine_opts.default_zoom > 0 do t.zoom = engine_opts.default_zoom
	if t.zoom != 1 do tab_set_zoom(t, t.zoom)
}

/// the colour scheme, the languages, the user agent: what a page is told about its surroundings
tab_emulation_apply :: proc(g: ^Cr_Tab) {
	if len(g.session) == 0 do return
	// Iris has one look, a light one: a page is always told so (never dark, whatever the desktop says)
	cdp_fire(g.session, "Emulation.setEmulatedMedia", `{"features":[{"name":"prefers-color-scheme","value":"light"}]}`)
	o := engine_opts
	if len(o.user_agent) > 0 || len(o.languages) > 0 {
		sb := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&sb, `{{"userAgent":%s`, json_str(o.user_agent, context.temp_allocator))
		if len(o.languages) > 0 do fmt.sbprintf(&sb, `,"acceptLanguage":%s`, json_str(o.languages, context.temp_allocator))
		strings.write_string(&sb, "}")
		if len(o.user_agent) == 0 {
			// the user agent as it is, with only the languages changed: Chromium's own is used when it is empty
		}
		cdp_fire(g.session, "Emulation.setUserAgentOverride", strings.to_string(sb))
	}
	if o.do_not_track || o.global_privacy_control {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, `{"headers":{`)
		first := true
		if o.do_not_track {
			strings.write_string(&sb, `"DNT":"1"`)
			first = false
		}
		if o.global_privacy_control {
			if !first do strings.write_string(&sb, ",")
			strings.write_string(&sb, `"Sec-GPC":"1"`)
		}
		strings.write_string(&sb, "}}")
		cdp_fire(g.session, "Network.setExtraHTTPHeaders", strings.to_string(sb))
	}
}

/// Iris has one (light) look: there is nothing for the pages to follow
engine_theme_changed :: proc() {}

/// a child session of a page (a frame of another site, in its own process): Shields look at its requests too
@(private="file") child_attached :: proc(g: ^Cr_Tab, parent, params: string) {
	sid := jget_string(params, "sessionId")
	waiting := jget_bool(params, "waitingForDebugger")
	if len(sid) == 0 do return
	ti, _ := jget(params, "targetInfo")
	kind := jget_string(ti, "type")
	if kind == "iframe" && settings().shields {
		append(&g.children, strings.clone(sid))
		ce.sessions[strings.clone(sid)] = g
		shield_attach_child(sid)
	}
	if waiting do cdp_fire(sid, "Runtime.runIfWaitingForDebugger", "")
}

// ---------------------------------------------------------------- pop-ups and new windows

@(private="file") popup_arrived :: proc(u: Cr_Unclaimed) {
	var_o: ^Cr_Tab = ce.targets[u.opener]
	close_popup :: proc(sid, tid: string) {
		cdp_fire("", "Target.closeTarget", fmt.tprintf(`{{"targetId":"%s"}}`, tid))
	}
	if var_o == nil || var_o.tab == nil {
		// a page of a tab Iris has not got any more, or one it never made: not Iris's to show
		if len(u.opener) > 0 || len(ce.parking) > 0 {
			if u.waiting do cdp_fire(u.session, "Runtime.runIfWaitingForDebugger", "")
			close_popup(u.session, u.target_id)
		}
		return
	}
	ot := var_o.tab
	real := len(u.url) > 0 && u.url != "about:blank"
	page_host, _ := host_of(ot.url, context.temp_allocator)
	shield := shields_on_for(page_host)
	// a link that opens a tab has no opener to talk to (rel=noopener is the default for target=_blank)
	link := real && !u.can_access_opener
	gesture := mono_s() - ce.last_input < 2.0
	if len(u.url) > 0 && (internal_url(u.url) || !url_plausible(u.url)) {
		if !link && shield && !ot.sandboxed do browser_toast("Pop-up blocked")
		if u.waiting do cdp_fire(u.session, "Runtime.runIfWaitingForDebugger", "")
		close_popup(u.session, u.target_id)
		return
	}
	choice := new_window_choice(u.url, ot.url, link, gesture, ot.sandboxed, shield)
	if link && real do choice = .Own_Tab
	if engine_opts.perm_popups == .Block && !gesture && !link do choice = .Block
	switch choice {
	case .Own_Tab:
		if u.waiting do cdp_fire(u.session, "Runtime.runIfWaitingForDebugger", "")
		close_popup(u.session, u.target_id)
		if real do browser_open_link(ot, u.url, !gesture)
	case .Block:
		if u.waiting do cdp_fire(u.session, "Runtime.runIfWaitingForDebugger", "")
		close_popup(u.session, u.target_id)
		if !link && shield && !ot.sandboxed do browser_toast("Pop-up blocked")
	case .Related:
		// it talks to its opener (a sign-in, a payment): its own target, shown once it knows where it goes
		g := new(Cr_Tab)
		set_str(&g.target_id, u.target_id)
		set_str(&g.context_id, u.ctx)
		set_str(&g.popup_from, ot.url)
		g.created = true
		ce.targets[strings.clone(u.target_id)] = g
		t := browser_new_tab({url = "", container = ot.container, after = ot, select = false, related = g})
		if t == nil {
			ce.targets[u.target_id] = nil
			delete_key(&ce.targets, u.target_id)
			free(g)
			close_popup(u.session, u.target_id)
			return
		}
		engine_log("pop-up of tab %d adopted as tab %d (%s)", ot.id, t.id, u.url)
		cr_attached(g, u.session, u.waiting)
		if real do popup_reveal(t)
	}
}

/// a held pop-up shows (it has a real address, or it has loaded)
popup_reveal :: proc(t: ^Tab) {
	if t == nil || !t.held || !browser_has_tab(t) do return
	t.held = false
	browser_select(t)
}

// ---------------------------------------------------------------- navigation

tab_load :: proc(t: ^Tab, u0: string) {
	if len(u0) == 0 do return
	if internal_url(u0) && url_scheme(u0) != "view-source" {
		browser_toast("Chromium's internal pages are not part of Iris")
		return
	}
	u := shields_clean_url(https_first(t, u0))
	if !engine_url_allowed(u0) || !engine_url_allowed(u) {
		engine_log("tab_load refused an address with scheme %q", url_scheme(u0))
		browser_toast("Iris opens web addresses and files, not this kind of link")
		return
	}
	// a tab in the sandbox stays there only for the host you chose to see anyway
	if t.cv != nil && t.sandboxed {
		if h, ok := host_of(u, context.temp_allocator); !ok || h not_in t.allowed_certs {
			tab_release_web(t)
			t.sandboxed = false
		}
	}
	g := tab_ensure_web(t)
	set_str(&t.url, u)
	t.dialogs_blocked, t.dialogs_n = false, 0
	set_str(&g.nav_url, u)
	{
		h, _ := host_of(u, context.temp_allocator)
		tab_shields_apply(t, h)
	}
	if g.life == .Discarded {
		// a discarded tab asked to go somewhere: it is made again, there
		g.life = .Live
		set_str(&g.discard_url, "")
	}
	if g.life == .Frozen do lite_wake(g)
	if ce.state == .Ready {
		if !g.created {
			set_str(&g.pending_url, u)
			cr_create_target(t)
		} else if g.attached {
			cr_navigate(g, u)
		} else {
			set_str(&g.pending_url, u)
		}
	} else {
		set_str(&g.pending_url, u) // when the browser is ready
	}
	browser_tab_changed(t)
}

@(private="file") cr_navigate :: proc(g: ^Cr_Tab, u: string) {
	if len(g.session) == 0 do return
	set_str(&g.nav_url, u)
	g.finished = false
	Nav :: struct { tab_id: int, url: string }
	n := new(Nav)
	n^ = {g.tab.id, strings.clone(u)}
	cdp_send(g.session, "Page.navigate", fmt.tprintf(`{{"url":%s}}`, json_str(u, context.temp_allocator)), proc(r: ^Cdp_Reply, d: rawptr) {
		n := cast(^Nav)d
		defer { delete(n.url); free(n) }
		err := cdp_r_str(r, "errorText")
		if len(err) == 0 && r.ok do return
		// a navigation that failed to start (no such host, a refused connection, a certificate): the page
		// Chromium shows for it commits next (frameNavigated), and Iris says what happened there
		for t in b.tabs do if t.id == n.tab_id && t.cv != nil {
			engine_log("navigation to %s failed: %s", n.url, len(err) > 0 ? err : r.message)
			last_error_set(t.cv, err)
			break
		}
	}, n)
}

/// the cause of the failed navigation Chromium reported, for when its error page commits
@(private="file") last_errors: map[int]string

last_error_set :: proc(g: ^Cr_Tab, err: string) {
	if g.tab == nil do return
	if old, ok := last_errors[g.tab.id]; ok do delete(old)
	last_errors[g.tab.id] = strings.clone(err)
}

tab_back :: proc(t: ^Tab) { cr_history(t, -1) }
tab_forward :: proc(t: ^Tab) { cr_history(t, 1) }
tab_reload :: proc(t: ^Tab) { if g := cr_live(t); g != nil do cdp_fire(g.session, "Page.reload", `{"ignoreCache":false}`) }
tab_reload_bypass :: proc(t: ^Tab) { if g := cr_live(t); g != nil do cdp_fire(g.session, "Page.reload", `{"ignoreCache":true}`) }
tab_stop :: proc(t: ^Tab) { if g := cr_live(t); g != nil do cdp_fire(g.session, "Page.stopLoading", "") }

/// a tab that has a page to talk to (a frozen one is woken first)
cr_live :: proc(t: ^Tab) -> ^Cr_Tab {
	g := t.cv
	if g == nil || !g.attached || ce.state != .Ready do return nil
	if g.life == .Frozen do lite_wake(g)
	return g
}

@(private="file") cr_history :: proc(t: ^Tab, d: int) {
	g := cr_live(t)
	if g == nil do return
	i := g.hist_cur + d
	if i >= 0 && i < len(g.hist_ids) {
		cdp_fire(g.session, "Page.navigateToHistoryEntry", fmt.tprintf(`{{"entryId":%d}}`, g.hist_ids[i]))
		return
	}
	// the history is not known yet: the page's own
	tab_run_in(g, d < 0 ? "history.back()" : "history.forward()", true, nil, nil)
}

/// the history of the page, after each navigation: what back and forward can do
@(private="file") history_ask :: proc(g: ^Cr_Tab) {
	if len(g.session) == 0 || g.tab == nil do return
	tid := new(int)
	tid^ = g.tab.id
	cdp_send(g.session, "Page.getNavigationHistory", "", proc(r: ^Cdp_Reply, d: rawptr) {
		tid := cast(^int)d
		defer free(tid)
		var_t: ^Tab
		for t in b.tabs do if t.id == tid^ && t.cv != nil do var_t = t
		if var_t == nil || !r.ok do return
		g := var_t.cv
		v := cdp_r_tree(r)
		o, ok := v.(json.Object)
		if !ok do return
		clear(&g.hist_ids)
		if entries, isarr := o["entries"].(json.Array); isarr {
			for e in entries {
				if eo, isobj := e.(json.Object); isobj do append(&g.hist_ids, jv_int(eo, "id"))
			}
		}
		g.hist_cur = jv_int(o, "currentIndex")
		back, fwd := g.hist_cur > 0, g.hist_cur < len(g.hist_ids) - 1
		if back != var_t.can_back || fwd != var_t.can_forward {
			var_t.can_back, var_t.can_forward = back, fwd
			browser_tab_changed(var_t)
		}
	}, tid)
}
// ---------------------------------------------------------------- what a page reports

@(private="file") on_loading :: proc(g: ^Cr_Tab, params: string, started: bool) {
	t := g.tab
	if t == nil do return
	fid := jget_string(params, "frameId")
	if len(g.main_frame) > 0 && fid != g.main_frame do return
	if started {
		if g.busy do return
		g.busy = true
		g.finished = false
		t.loading = true
		t.progress = 0.3
		browser_tab_changed(t)
		return
	}
	if !g.busy do return
	g.busy = false
	t.loading = false
	t.progress = 1
	browser_tab_changed(t)
	if !g.finished && len(g.cr_url) > 0 && g.cr_url != "about:blank" && !strings.has_prefix(g.cr_url, "chrome-error:") {
		g.finished = true
		browser_page_finished(t)
		ext_badges_soon()
		if ce.test_hooks {
			// a test run says whether the page got the shim (its two answer functions are on window) and its title
			tab_run_in(g, "Object.getOwnPropertyNames(window).filter(n => n.indexOf('__iris') === 0).length + ' answer functions, title ' + JSON.stringify(document.title)", false, proc(t: ^Tab, result: string) {
				engine_log("test: tab %d page has %s (the title Iris has: %q)", t.id, result, t.title)
			}, t)
		}
		if t.held do popup_reveal(t)
		if g.restore_scroll > 0 {
			want := g.restore_scroll
			tab_run_in(g, fmt.tprintf("(() => {{ window.scrollTo(0, %v); return window.scrollY; }})()", want), false, proc(t: ^Tab, result: string) {
				engine_log("tab %d scrolled back to where it was: %s", t.id, result)
			}, t)
			g.restore_scroll = 0
		}
	}
}


@(private="file") on_navigated :: proc(g: ^Cr_Tab, params: string) {
	t := g.tab
	if t == nil do return
	fr, _ := jget(params, "frame")
	if _, child := jget(fr, "parentId"); child do return // a frame of the page, not the page
	url := jget_string(fr, "url")
	unreachable := jget_string(fr, "unreachableUrl")
	set_str(&g.main_frame, jget_string(fr, "id"))
	g.nav_n += 1
	g.iso_ctx = 0
	set_str(&g.cr_url, url)
	g.shim_title = false // the new document tells its own
	if len(unreachable) > 0 || strings.has_prefix(url, "chrome-error:") {
		// Chromium's page for a load that failed: Iris keeps the address you asked for
		failed := len(unreachable) > 0 ? unreachable : g.nav_url
		err := last_errors[t.id]
		engine_log("load failed: %s (%s)", failed, err)
		if len(failed) > 0 {
			set_str(&t.url, failed)
			cancelled := err == "net::ERR_ABORTED"
			if t.cert_error == nil do browser_load_failed(t, failed, cancelled)
		}
		g.busy = false
		t.loading = false
		t.progress = 1
		browser_tab_changed(t)
		history_ask(g)
		return
	}
	delete_key(&last_errors, t.id)
	real := url != "about:blank" && url != ""
	if real do g.had_real = true
	// a blank page keeps the address Iris showed until a real one has been
	if real || g.had_real || len(t.url) == 0 {
		if t.url != url do set_str(&t.url, url)
	}
	if real {
		browser_page_committed(t, url)
		if tab_is_private(t) do private_saw(url)
		host, _ := host_of(url, context.temp_allocator)
		tab_shields_apply(t, host)
		features_committed(g, url)
		engine_test_committed(url)
		if t.held do popup_reveal(t)
	}
	// the reader's page goes into the blank page that its tab was sent to
	if len(g.reader_html) > 0 && url == "about:blank" do reader_write(g)
	history_ask(g)
	browser_tab_changed(t)
	tabs_soon()
}

@(private="file") on_same_document :: proc(g: ^Cr_Tab, params: string) {
	t := g.tab
	if t == nil do return
	if fid := jget_string(params, "frameId"); len(g.main_frame) > 0 && fid != g.main_frame do return
	url := jget_string(params, "url")
	if len(url) == 0 do return
	set_str(&g.cr_url, url)
	if t.url != url do set_str(&t.url, url)
	set_str(&t.committed_url, url)
	history_ask(g)
	browser_tab_changed(t)
}

@(private="file") on_target_info :: proc(params: string) {
	ti, _ := jget(params, "targetInfo")
	g := ce.targets[jget_string(ti, "targetId")]
	if g == nil || g.tab == nil do return
	t := g.tab
	title := jget_string(ti, "title")
	url := jget_string(ti, "url")
	if len(g.cr_url) == 0 || strings.has_prefix(g.cr_url, "chrome-error:") do return
	// the page's own script says its title (chromium_shim.odin) and is the truth; Chromium's target
	// title is for pages the script cannot see, and it names a page by its address until it has a
	// title (and lags a navigation behind): an address is no title
	if g.shim_title do return
	if len(title) == 0 || title == url || strings.has_suffix(url, title) || strings.contains(url, title) && !strings.contains(title, " ") do return
	if title != t.title {
		set_str(&t.title, title)
		browser_tab_changed(t)
		tabs_soon()
	}
}

@(private="file") on_destroyed :: proc(params: string) {
	tid := jget_string(params, "targetId")
	ext_target_gone(tid)
	g := ce.targets[tid]
	if g == nil do return
	if g.closing || g.life == .Discarded || g.tab == nil {
		return
	}
	// the page closed itself (window.close) or the renderer's window went: the tab goes
	engine_log("target %s is gone: closing tab %d", tid, g.tab.id)
	g.created = false
	g.attached = false
	delete_key(&ce.targets, tid)
	if len(g.session) > 0 do delete_key(&ce.sessions, g.session)
	delete(g.target_id)
	g.target_id = ""
	g.closing = true
	browser_close_later(g.tab)
}

@(private="file") on_crashed :: proc(g: ^Cr_Tab) {
	if g.tab != nil do browser_toast("This page stopped working: reload it to go on")
}

@(private="file") private_saw :: proc(url: string) {
	sc := url_scheme(url)
	if sc != "http" && sc != "https" && sc != "file" do return
	if len(ce.private_seen) >= 5000 do return
	for u in ce.private_seen do if u == url do return
	append(&ce.private_seen, strings.clone(url))
}

// ---------------------------------------------------------------- running scripts in a page

@(private="file") Run :: struct {
	tab_id:   int,
	done:     proc(t: ^Tab, result: string),
	js:       string,
	gesture:  bool,
	isolated: bool,
}

/// evaluates js in the page's own world (main) or, isolated, in a world of Iris's own that the
/// page cannot see or reach (Page.createIsolatedWorld, made again for each document); the answer's
/// value as text, or nothing when the script threw.
tab_run_in :: proc(g: ^Cr_Tab, js: string, gesture: bool, done: proc(t: ^Tab, result: string), t: ^Tab, isolated := false) {
	if g == nil || !g.attached do return
	r := new(Run)
	r^ = {tab_id = g.tab != nil ? g.tab.id : 0, done = done, js = strings.clone(js), gesture = gesture, isolated = isolated}
	run_go(g, r)
}

@(private="file") run_free :: proc(r: ^Run) {
	delete(r.js)
	free(r)
}

@(private="file") run_tab :: proc(id: int) -> ^Cr_Tab {
	for t in b.tabs do if t.id == id && t.cv != nil && t.cv.attached do return t.cv
	return nil
}

@(private="file") run_go :: proc(g: ^Cr_Tab, r: ^Run) {
	if r.isolated && !(g.iso_ctx != 0 && g.iso_nav == g.nav_n) {
		if len(g.main_frame) == 0 {
			run_free(r)
			return
		}
		cdp_send(g.session, "Page.createIsolatedWorld", fmt.tprintf(`{{"frameId":"%s","worldName":"Iris"}}`, g.main_frame), proc(rep: ^Cdp_Reply, d: rawptr) {
			r := cast(^Run)d
			g := run_tab(r.tab_id)
			ctx := cdp_r_int(rep, "executionContextId")
			if g == nil || !rep.ok || ctx == 0 {
				run_free(r)
				return
			}
			g.iso_ctx, g.iso_nav = ctx, g.nav_n
			run_go(g, r)
		}, r)
		return
	}
	params: string
	if r.isolated {
		params = fmt.tprintf(`{{"expression":%s,"contextId":%d,"returnByValue":true,"userGesture":%v}}`, json_str(r.js, context.temp_allocator), g.iso_ctx, r.gesture)
	} else {
		params = fmt.tprintf(`{{"expression":%s,"returnByValue":true,"userGesture":%v}}`, json_str(r.js, context.temp_allocator), r.gesture)
	}
	cdp_send(g.session, "Runtime.evaluate", params, proc(rep: ^Cdp_Reply, d: rawptr) {
		r := cast(^Run)d
		defer run_free(r)
		if r.done == nil do return
		result := ""
		if ce.test_hooks && !rep.ok do engine_log("test: a script in tab %d did not run: %d %s", r.tab_id, rep.code, rep.message)
		if rep.ok {
			if _, exc := jget(rep.result, "exceptionDetails"); !exc {
				if v, has := jpath(rep.result, "result", "value"); has {
					if s, esc, isstr := jstr(v); isstr {
						result = esc ? junescape(s) : s
					} else if v != "null" {
						result = v
					}
				}
			}
		}
		for t in b.tabs do if t.id == r.tab_id {
			r.done(t, result)
			break
		}
	}, r)
}
/// a script in the page: the answer is the script's value as text
tab_run :: proc(t: ^Tab, js: string, done: proc(t: ^Tab, result: string)) {
	g := t.cv
	if g == nil || done == nil || ce.state != .Ready do return
	tab_run_in(g, js, false, done, t)
}

/// a script in a world of Iris's own (Page.createIsolatedWorld): it sees the page's DOM, the page sees none of it
tab_run_isolated :: proc(t: ^Tab, js: string, done: proc(t: ^Tab, result: string)) {
	g := t.cv
	if g == nil || done == nil || ce.state != .Ready do return
	tab_run_in(g, js, false, done, t, true)
}

// ---------------------------------------------------------------- the reader

/// the reader's page, in a fresh document of its own: the tab goes to a blank page (a new history
/// entry; the article's scripts and timers end with its document), and the reader's page is written into
/// it when it has committed. The address shown stays the article's.
tab_show_html :: proc(t: ^Tab, html, base: string) {
	g := t.cv
	if g == nil || !g.attached do return
	set_str(&g.reader_html, html)
	set_str(&g.reader_base, base)
	t.reader_pending = true // the blank page's commit makes it the reader
	cdp_fire(g.session, "Page.navigate", `{"url":"about:blank"}`)
	browser_tab_changed(t)
}

@(private="file") reader_write :: proc(g: ^Cr_Tab) {
	html := g.reader_html
	g.reader_html = ""
	// the document is replaced whole; a policy keeps the reader's page from running a script
	expr := fmt.tprintf(`(() => {{ document.open(); document.write(%s); document.close(); }})()`, json_str(html, context.temp_allocator))
	tab_run_in(g, expr, false, nil, nil)
	delete(html)
}

tab_reader_exit :: proc(t: ^Tab) {
	if g := t.cv; g != nil {
		delete(g.reader_html)
		g.reader_html = ""
	}
	t.reader_pending = false
	if t.can_back {
		tab_back(t)
	} else {
		t.reader = false
		tab_load(t, t.url)
	}
}

// ---------------------------------------------------------------- what a tab does for the page it shows

// ---------------------------------------------------------------- the browser context's end

end_private :: proc() {
	if ce.state != .Ready do return
	// what private tabs showed goes with its context (Chromium keeps no history for one); the throwaway
	// context is disposed: its cookies, storage and cache end with it
	engine_log("private ended: %d addresses forgotten", len(ce.private_seen))
	for u in ce.private_seen do delete(u)
	clear(&ce.private_seen)
	id, ok := ce.contexts[PRIVATE_ID]
	if !ok do return
	delete_key(&ce.contexts, PRIVATE_ID)
	context_dispose(id, "private browsing ended")
}

engine_forget_container :: proc(id: string) {
	if ce.state != .Ready do return
	ctx, ok := ce.contexts[id]
	if !ok do return
	delete_key(&ce.contexts, id)
	context_dispose(ctx, fmt.tprintf("space %s removed", id))
}

@(private="file") context_dispose :: proc(ctx, why: string) {
	engine_log("browser context %s ends (%s)", ctx, why)
	cdp_send("", "Target.disposeBrowserContext", fmt.tprintf(`{{"browserContextId":"%s"}}`, ctx), proc(r: ^Cdp_Reply, d: rawptr) {
		engine_log("browser context disposed: %v", r.ok)
	})
}

@(test) test_tab_state_names :: proc(t: ^testing.T) {
	testing.expect_value(t, Cr_Life.Live, Cr_Life(0))
}

/// A history navigation that did not come from the back/forward cache: Chromium says why (the reasons
/// are its names: "BrowsingInstanceNotSwapped", "JavaScriptExecution", ...). Logged, one line each,
/// because a back that is not instant is the first thing a person feels.
@(private="file") bfcache_not_used :: proc(g: ^Cr_Tab, params: string) {
	expl, _ := jget(params, "notRestoredExplanations")
	names := make([dynamic]string, context.temp_allocator)
	rest := expl
	for {
		i := strings.index(rest, `"reason":"`)
		if i < 0 do break
		rest = rest[i + len(`"reason":"`):]
		j := strings.index_byte(rest, '"')
		if j < 0 do break
		append(&names, rest[:j])
		rest = rest[j:]
	}
	engine_log("tab %d: not from the back/forward cache: %s", g.tab != nil ? g.tab.id : 0, strings.join(names[:], ",", context.temp_allocator))
}
