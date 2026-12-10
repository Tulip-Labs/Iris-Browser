// The page on screen and what reaches it from Iris: which target is in front, the
// pointer, the keyboard (as a virtual pointer and keyboard of the private
// compositor, remote_view.odin), the clipboard, zoom, find, the cursor and the link under
// the pointer.
//
// The clipboard of the private compositor is the browser's own and never the desktop's:
// what a page copies is read from the page and offered to Iris's clipboard, which is the
// desktop's (clipboard.odin); what is pasted goes into the page as text. So a page cannot
// read the desktop's clipboard by itself, on any desktop.
package iris

import "core:fmt"
import "core:strings"
import plat "../plat"

page_set_visible :: proc(p: ^Page, on: bool) {
	was := p.visible
	p.visible = on
	t := cast(^Tab)p.user
	tabs_soon()
	if on && !was {
		ce.shown = t
		p.full = true
		if p.placed do engine_output_wanted(p)
		page_activate(t)
		// the frames of the tab that was on screen are not this one's: the
		// next capture is the whole output, after Chromium has switched
		after(80, proc(_: rawptr) { gw_want_full() }, nil)
	} else if !on && was {
		if g := t.cv; g != nil do g.bg_since = now_s()
		// another page_set_visible(true) names the next one
		if ce.shown == t do ce.shown = nil
		lite_schedule()
	}
}

page_set_active :: proc(p: ^Page, on: bool) {}
page_focus :: proc(p: ^Page, on: bool) {}

/// Chromium's page in front is the one on screen (a discarded one is made again, a frozen one woken)
page_activate :: proc(t: ^Tab) {
	g := t.cv
	if g == nil || ce.state != .Ready do return
	g.bg_since = 0
	if g.life == .Discarded {
		lite_restore(g)
		return
	}
	if !g.attached || len(g.target_id) == 0 do return
	// wake first or show first (IRIS_ENGINE_WAKE=show: the order a test run can try, see chromium_lite.odin)
	show_first := ce.test_hooks && env("IRIS_ENGINE_WAKE") == "show"
	if !show_first && g.life == .Frozen do lite_wake(g)
	cdp_fire("", "Target.activateTarget", fmt.tprintf(`{{"targetId":"%s"}}`, g.target_id))
	if show_first && g.life == .Frozen do lite_wake(g)
	engine_activity()
	if ce.test_hooks {
		// the invariant: the page in front is visible to Chromium (a test run says so for every switch)
		after(700, proc(d: rawptr) {
			t := tab_by_id(int(uintptr(d)))
			if t == nil || t.cv == nil || t != ce.shown do return
			tab_run_in(t.cv, "document.visibilityState", false, proc(t: ^Tab, result: string) {
				engine_log("test: tab %d in front is %s", t.id, result)
			}, t)
		}, rawptr(uintptr(t.id)))
	}
}

set_keymap :: proc(format: u32, fd: i32, size: u32) {
	rv_set_keymap(format, fd, size)
}

set_modifiers :: proc(depressed, latched, locked, group: u32) {
	rv_set_modifiers(depressed, latched, locked, group)
}

/// the desktop copied something: a page gets it when it is pasted
clipboard_from_desktop :: proc(text: string) {
	delete(clipboard_text)
	clipboard_text = strings.clone(text)
}

// ---------------------------------------------------------------- the pointer

page_pointer :: proc(p: ^Page, e: plat.Pointer_Event) {
	if ce.state != .Ready || p != remote_shown_page() do return
	x, y := (e.x - p.x) * p.scale, (e.y - p.y) * p.scale
	switch e.kind {
	case .Enter, .Motion:
		p.pointer = {x, y}
		rv_pointer_to(x, y)
		hover_soon(p)
	case .Leave:
	case .Button:
		engine_activity()
		// the side buttons go back and forward, as in every browser
		if e.button == 8 || e.button == 9 {
			if e.pressed {
				t := cast(^Tab)p.user
				if e.button == 8 { tab_back(t) } else { tab_forward(t) }
			}
			return
		}
		// an extension's pane is open: a press outside it closes it, and is not the page's
		if e.pressed && ext_pane_press(e.x - p.x, e.y - p.y) do return
		p.pointer = {x, y}
		rv_pointer_to(x, y)
		rv_pointer_button(e.button, e.pressed)
		if e.pressed do ce.last_input = mono_s()
	case .Scroll:
		engine_activity()
		rv_pointer_scroll(e.dx, e.dy, e.precise, false)
	case .Scroll_Stop:
		rv_pointer_scroll(0, 0, true, true)
	}
}

/// what is under the pointer (its cursor, its link), asked of the page when
/// the pointer stops, at most every 70 ms
@(private="file") hover_soon :: proc(p: ^Page) {
	if ce.hover_busy {
		ce.hover_dirty = true
		return
	}
	wait := 0.07 - (mono_s() - ce.hover_at)
	if wait > 0 {
		if !ce.hover_dirty {
			ce.hover_dirty = true
			after(u32(wait * 1000) + 1, proc(_: rawptr) {
				if ce.hover_dirty && !ce.hover_busy do hover_ask()
			}, nil)
		}
		return
	}
	hover_ask()
}

@(private="file") HOVER_JS :: `((x, y) => {
const dpr = window.devicePixelRatio || 1;
const el = document.elementFromPoint(x / dpr, y / dpr);
if (!el) return 'default|';
let c = getComputedStyle(el).cursor;
const a = el.closest('a[href]');
const href = a ? a.href : '';
if (c === 'auto') {
  if (el.closest('textarea, [contenteditable=""], [contenteditable="true"], input:not([type=button]):not([type=submit]):not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color])')) c = 'text';
  else if (a || el.closest('button, select, summary, [role=button], label[for], input[type=button], input[type=submit], input[type=checkbox], input[type=radio]')) c = 'pointer';
  else { c = 'default'; for (const n of el.childNodes) if (n.nodeType === 3 && n.textContent.trim()) { c = 'text'; break; } }
}
return c + '|' + href;
})`

@(private="file") hover_ask :: proc() {
	t := ce.shown
	if t == nil || t.cv == nil || !t.cv.attached || t.page == nil || t.cv.life != .Live do return
	ce.hover_busy, ce.hover_dirty = true, false
	ce.hover_at = mono_s()
	tab_run_in(t.cv, fmt.tprintf("%s(%d, %d)", HOVER_JS, int(t.page.pointer.x), int(t.page.pointer.y)), false, proc(t: ^Tab, s: string) {
		ce.hover_busy = false
		if bar := strings.index_byte(s, '|'); bar > 0 do hover_apply(s[:bar], s[bar + 1:])
		if ce.hover_dirty do hover_ask()
	}, nil)
	// a page that never answers must not stop the hover for good
	after(1500, proc(_: rawptr) { ce.hover_busy = false }, nil)
}

@(private="file") hover_apply :: proc(css, href: string) {
	t := ce.shown
	if t == nil || t.page == nil do return
	shape := plat.Cursor_Shape.Default
	switch css {
	case "pointer": shape = .Pointer
	case "text", "vertical-text": shape = .Text
	case "grab", "grabbing", "move", "all-scroll": shape = .Grab
	case "ew-resize", "e-resize", "w-resize", "col-resize": shape = .Ew_Resize
	case "ns-resize", "n-resize", "s-resize", "row-resize": shape = .Ns_Resize
	}
	if shape != t.page.cursor {
		t.page.cursor = shape
		if t.page.on_cursor != nil do t.page.on_cursor(t.page)
	}
	if href != ce.hover_link {
		delete(ce.hover_link)
		ce.hover_link = strings.clone(href)
		browser_hover_link(t, href)
	}
}

// ---------------------------------------------------------------- the keyboard

/// the letter a Latin keysym is, as a capital (0 for any other key)
@(private="file") key_letter :: proc(sym: u32) -> i32 {
	if sym >= 'a' && sym <= 'z' do return i32(sym - 'a' + 'A')
	if sym >= 'A' && sym <= 'Z' do return i32(sym)
	return 0
}

page_key :: proc(p: ^Page, e: plat.Key_Event) {
	if ce.state != .Ready || p != remote_shown_page() {
		engine_log("page_key dropped: state=%v shown=%v", ce.state, p == remote_shown_page())
		return
	}
	engine_activity()
	// the compositor repeats a held key itself: Iris's repeats are not sent
	if e.repeat do return
	// Escape closes an extension's pane (the key goes to the pane's page too: it is the focused window)
	if e.pressed && e.sym == plat.KEY_Escape && ext_popup_open() do ext_popup_close()
	ctrl := .Ctrl in e.mods && !(.Alt in e.mods)
	letter := ctrl ? key_letter(e.sym) : 0
	t := cast(^Tab)p.user
	if e.pressed do ce.last_input = mono_s()
	if ctrl && letter == 'V' && len(clipboard_text) > 0 {
		// Ctrl+V: the desktop's text goes into the page as typed text (the browser has no desktop
		// clipboard of its own, and must not be given one)
		if e.pressed do page_paste(t)
		return
	}
	if e.pressed && ctrl && (letter == 'C' || letter == 'X') {
		// what is selected is read before the key reaches the page (a cut takes it away)
		selection_to_clipboard(t)
	}
	rv_key(e.code, e.pressed)
}

SELECTION_JS :: `(() => { const a = document.activeElement; if (a && (a.tagName === 'INPUT' || a.tagName === 'TEXTAREA') && typeof a.selectionStart === 'number' && a.type !== 'password') return a.value.substring(a.selectionStart, a.selectionEnd); return String(getSelection()); })()`

/// the page's selection goes to the desktop's clipboard (Iris's own, clipboard.odin)
@(private="file") selection_to_clipboard :: proc(t: ^Tab) {
	g := t.cv
	if g == nil || !g.attached do return
	tab_run_in(g, SELECTION_JS, false, proc(t: ^Tab, s: string) {
		if len(s) > 0 && s != clipboard_text do clipboard_offer(s)
	}, nil)
	cdp_flush() // before the key, which comes through the compositor
}

@(private="file") page_paste :: proc(t: ^Tab) {
	g := t.cv
	if g == nil || !g.attached || len(clipboard_text) == 0 do return
	cdp_fire(g.session, "Input.insertText", fmt.tprintf(`{{"text":%s}}`, json_str(clipboard_text, context.temp_allocator)))
}

/// edit commands from a menu: done in the page, with the clipboard of Iris
tab_edit :: proc(t: ^Tab, cmd: string) {
	g := cr_live(t)
	if g == nil do return
	switch cmd {
	case EDIT_COPY:
		selection_to_clipboard(t)
	case EDIT_CUT:
		selection_to_clipboard(t)
		tab_run_in(g, "document.execCommand('cut')", true, nil, nil)
	case EDIT_PASTE:
		page_paste(t)
	case EDIT_SELECT_ALL:
		tab_run_in(g, "document.execCommand('selectAll')", true, nil, nil)
	}
}

// ---------------------------------------------------------------- zoom, find

/// Zoom is the page's own (CSS zoom on the root, repeated on each new document of the tab):
/// Chromium has no protocol command for the browser's zoom. The size of the layout viewport
/// does not change with it, as it would with the browser's own (a media query on width does not move).
tab_set_zoom :: proc(t: ^Tab, z: f64) {
	t.zoom = z
	g := t.cv
	if g == nil || !g.attached || ce.state != .Ready || g.life != .Live do return
	if len(g.zoom_script) > 0 {
		cdp_fire(g.session, "Page.removeScriptToEvaluateOnNewDocument", fmt.tprintf(`{{"identifier":"%s"}}`, g.zoom_script))
		delete(g.zoom_script)
		g.zoom_script = ""
	}
	value := z == 1 ? "" : fmt.tprintf("%v", z)
	if z != 1 {
		src := fmt.tprintf(`(() => {{ const a = () => {{ document.documentElement.style.zoom = '%s'; }}; if (document.documentElement) a(); else new MutationObserver((_, o) => {{ if (document.documentElement) {{ a(); o.disconnect(); }} }}).observe(document, {{ childList: true }}); }})()`, value)
		id := new(int)
		id^ = t.id
		cdp_send(g.session, "Page.addScriptToEvaluateOnNewDocument", fmt.tprintf(`{{"source":%s}}`, json_str(src, context.temp_allocator)), proc(r: ^Cdp_Reply, d: rawptr) {
			id := cast(^int)d
			defer free(id)
			sid := cdp_r_str(r, "identifier")
			for t in b.tabs do if t.id == id^ && t.cv != nil {
				if len(t.cv.zoom_script) > 0 do delete(t.cv.zoom_script)
				t.cv.zoom_script = strings.clone(sid)
				return
			}
		}, id)
	}
	tab_run_in(g, fmt.tprintf("if (document.documentElement) document.documentElement.style.zoom = '%s'", value), false, nil, nil)
}

tab_find :: proc(t: ^Tab, text: string, dir: string) {
	g := cr_live(t)
	if g == nil do return
	set_str(&g.find_text, text)
	if len(text) == 0 {
		tab_run_in(g, "getSelection().removeAllRanges()", false, nil, nil)
		return
	}
	back := dir == "prev"
	// window.find selects the next match and scrolls to it (the match is drawn as the selection)
	if dir != "next" && dir != "prev" do tab_run_in(g, "getSelection().removeAllRanges()", false, nil, nil)
	tab_run_in(g, fmt.tprintf("window.find(%s, false, %v, true, false, false, false)", json_str(text, context.temp_allocator), back), false, nil, nil)
}

tab_find_stop :: proc(t: ^Tab) {
	g := cr_live(t)
	if g == nil do return
	tab_run_in(g, "getSelection().removeAllRanges()", false, nil, nil)
}
