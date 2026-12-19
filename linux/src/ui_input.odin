// The pointer and the keyboard: what was clicked (matched against the last
// frame's hits), the address field and its suggestions, the shortcuts, and
// what goes on to the page.
package iris

import "core:fmt"
import "core:strings"
import plat "../plat"

@(private="file") find_hit :: proc(p: [2]f32) -> int {
	// last drawn is on top
	for i := len(ui.hits) - 1; i >= 0; i -= 1 {
		h := ui.hits[i]
		if h.kind != .None && inside(p, h.r) do return i
	}
	return -1
}

/// the edges of a window Iris draws its own frame for: drag them to resize
@(private="file") resize_edges :: proc(p: [2]f32) -> u32 {
	if app.win.server_frame || app.win.maximized || app.win.fullscreen || app.win.tiled do return 0
	W, H := f32(app.win.width), f32(app.win.height)
	m := f32(5)
	e: u32
	if p.y < m do e |= 1 // top
	if p.y > H - m do e |= 2 // bottom
	if p.x < m do e |= 4 // left
	if p.x > W - m do e |= 8 // right
	return e
}

ui_pointer :: proc(w: ^plat.Window, e: plat.Pointer_Event) {
	p := [2]f32{f32(e.x), f32(e.y)}
	ui.pointer = p
	if e.kind == .Leave {
		ui.pointer_in = false
		ui.hover, ui.hover_kind = -1, .None
		ui_dirty()
		return
	}
	ui.pointer_in = true

	// the page has the pointer while a button is held in it, and for wheels over it
	if ui.page_grab {
		engine_pointer(e)
		if e.kind == .Button && !e.pressed do ui.page_grab = false
		return
	}
	if ui.dragging_divider {
		if e.kind == .Motion {
			r := ui.page_rect
			app.split_ratio = clamp((p.x - r[0]) / r[2], 0.2, 0.8)
			engine_layout()
			ui_dirty()
		} else if e.kind == .Button && !e.pressed {
			ui.dragging_divider = false
		}
		return
	}

	i := find_hit(p)
	kind := i >= 0 ? ui.hits[i].kind : Hit_Kind.None
	a := i >= 0 ? ui.hits[i].a : 0
	if kind != ui.hover_kind || a != ui.hover_a {
		ui.hover, ui.hover_kind, ui.hover_a = i, kind, a
		ui_dirty()
	}
	ui.hover = i
	shape := i >= 0 ? ui.hits[i].cursor : plat.Cursor_Shape.Default
	if kind == .Page do shape = ui.page_cursor
	edges := resize_edges(p)
	if edges != 0 do shape = (edges & 3 != 0 && edges & 12 == 0) ? .Ns_Resize : .Ew_Resize
	if shape != ui.cursor {
		ui.cursor = shape
		plat.set_cursor(w, shape)
	}

	// over the page with nothing on top of it: the page has it
	if kind == .Page && i >= 0 {
		t := tab_by_id(a)
		if t != nil && len(t.url) > 0 {
			if e.kind == .Button && e.pressed {
				if ui.menu != .None do menu_close()
				if ui.focus == .Address || ui.focus == .Find || ui.focus == .Start do ui.focus = .None
				// in split view a click picks which page has the keyboard
				if split_on() && app.split_focus != t.id {
					app.split_focus = t.id
					engine_layout()
					ui_address_reset()
				}
				ui.page_grab = true
			}
			engine_pointer(e)
			return
		}
	}
	if kind == .Page || kind == .Start_Search {
		if e.kind == .Scroll do return
	}

	#partial switch e.kind {
	case .Button:
		if e.pressed {
			if edges != 0 && e.button == 1 {
				plat.begin_resize(w, edges)
				return
			}
			ui.press_kind, ui.press_a = kind, a
			if e.button == 3 {
				ui_right_click(kind, a, p)
				return
			}
			if e.button == 2 && kind == .Tab {
				if t := tab_by_id(a); t != nil do tab_close(t)
				return
			}
			if e.button != 1 do return
			// a press that starts something
			#partial switch kind {
			case .Strip:
				if e.clicks == 2 {
					plat.toggle_maximized(w)
				} else {
					plat.begin_move(w)
				}
				ui.press_kind = .None
			case .Divider:
				ui.dragging_divider = true
			case .Address:
				ui_focus_address(e.clicks)
			case .Start_Search:
				ui.focus = .Start
				ui.address.blink = now_s()
			case .Find_Field:
				ui.focus = .Find
			case .Dialog_Input:
				if ui.menu == .Containers {
					ui.focus = .Name
				} else if d := current_dialog(); d != nil {
					ui.focus = .Dialog
					d.field = 0
				}
			case .Dialog_Pass:
				if d := current_dialog(); d != nil {
					ui.focus = .Dialog
					d.field = 1
				}
			case .None:
				menu_close()
				if ui.focus == .Address do ui_address_reset()
			}
			ui_dirty()
		} else {
			if e.button == 1 && ui.press_kind == kind && ui.press_a == a && kind != .None do ui_click(kind, a, i >= 0 ? ui.hits[i] : {}, p)
			ui.press_kind = .None
			ui_dirty()
		}
	case .Scroll:
		if app.settings.vertical_tabs == false && (kind == .Tab || kind == .Strip) {
			// the wheel over the tabs moves between them
			if t := app.current; t != nil {
				idx := tab_index(t) + (e.dy > 0 ? 1 : -1)
				if idx >= 0 && idx < len(app.tabs) do tab_select(app.tabs[idx])
			}
		}
	}
}

@(private="file") ui_right_click :: proc(kind: Hit_Kind, a: int, p: [2]f32) {
	#partial switch kind {
	case .Tab:
		if t := tab_by_id(a); t != nil do ui_open_tab_menu(t, p)
	case .New_Tab:
		ui_open_new_tab_menu(p)
	case .Address:
	case:
		menu_close()
	}
}

ui_click :: proc(kind: Hit_Kind, a: int, h: Hit, p: [2]f32) {
	r := h.r
	below := [2]f32{r[0] + r[2] / 2, r[1] + r[3] + 6}
	#partial switch kind {
	case .Tab:
		if t := tab_by_id(a); t != nil {
			menu_close()
			tab_select(t)
		}
	case .Tab_Close:
		if t := tab_by_id(a); t != nil do tab_close(t)
	case .New_Tab:
		tab_new({select = true, container = (app.current != nil && container_of(app.current.container).kind == .Named) ? app.current.container : ""})
		ui_focus_new_tab()
	case .Back: engine_nav(focused_tab(), "back")
	case .Forward: engine_nav(focused_tab(), "forward")
	case .Reload:
		if t := focused_tab(); t != nil do engine_nav(t, t.loading ? "stop" : "reload")
	case .Shield:
		if ui.menu == .Shields do menu_close()
		else do menu_open(.Shields, {r[0] + r[2], r[1] + r[3] + 8})
	case .Container_Chip:
		if t := focused_tab(); t != nil do ui_open_tab_menu(t, below)
	case .Split:
		if split_on() do split_end()
		else do ui_open_split_pick({r[0] - 200, r[1] + r[3] + 8})
	case .Downloads:
		if ui.menu == .Downloads do menu_close()
		else do menu_open(.Downloads, {r[0] + r[2], r[1] + r[3] + 8})
	case .Menu:
		if ui.menu == .Settings do menu_close()
		else do menu_open(.Settings, {r[0] + r[2], r[1] + r[3] + 8})
	case .Win_Min: plat.minimize(&app.win)
	case .Win_Max: plat.toggle_maximized(&app.win)
	case .Win_Close: g_main_loop_quit(main_loop)
	case .Update: open_with_desktop(app.update_url)
	case .Menu_Item:
		if a >= 0 && a < len(ui.menu_items) {
			it := ui.menu_items[a]
			// a link waiting for its container
			if it.action == .New_In_Container && len(pending_link) > 0 {
				link := pending_link
				pending_link = ""
				menu_close()
				tab_new({url = link, container = it.s, select = true, after = app.current})
				delete(link)
				return
			}
			menu_do(it)
		}
	case .Suggestion:
		if a < len(ui.suggestions) do ui_go(ui.suggestions[a].url)
	case .Start_Tile:
		if t := app.current; t != nil do tab_load(t, h.s)
	case .Find_Prev: ui_find_step(true)
	case .Find_Next: ui_find_step(false)
	case .Find_Close: ui_find_close()
	case .Toggle:
		if t := focused_tab(); t != nil do shields_toggle_site(t.url)
	case .Swatch:
		app.settings.accent = a
		settings_save()
	case .Option:
		switch {
		case a >= 100 && a < 103:
			app.settings.shields = Shields_Level(a - 100)
			settings_save()
			engine_shields()
		case a == 200 || a == 201:
			app.settings.vertical_tabs = a == 201
			settings_save()
		case a >= 300 && a < 300 + len(SEARCH_ENGINES):
			app.settings.search = a - 300
			settings_save()
		case a == 400:
			menu_close()
			ui.focus = .Name
			line_set(&ui.name, "")
			menu_open(.Containers, {})
		case a == 401:
			menu_close()
			store_history_clear()
			engine_send(`{"op":"clear","what":["cookies","cache"]}`)
			for c in app.containers do if c.kind == .Named do engine_forget_container(c.id)
			ui_toast("History, cookies and cache cleared")
		}
	case .Dialog_Ok:
		if ui.menu == .Containers {
			name := strings.trim_space(line_string(&ui.name))
			if len(name) > 0 {
				id := container_new_named(name)
				menu_close()
				ui.focus = .None
				tab_new({container = id, select = true})
				ui_focus_new_tab()
			}
			return
		}
		if d := current_dialog(); d != nil do dialog_answer(d, true)
	case .Dialog_Cancel:
		if d := current_dialog(); d != nil do dialog_answer(d, false)
	case .Dialog_Always:
		if d := current_dialog(); d != nil do dialog_answer(d, d.kind == "alert" || d.kind == "password" ? d.kind == "alert" : false, true)
	case .Download_Row, .Download_Open:
		for d in app.downloads do if d.id == a && d.state == "done" do open_with_desktop(d.path)
	case .Download_Cancel:
		engine_send(fmt.tprintf(`{{"op":"download_cancel","id":%d}}`, a))
	}
	ui_dirty()
}

// ---------------------------------------------------------------- the address field

ui_focus_address :: proc(clicks: int = 1) {
	t := focused_tab()
	if ui.focus != .Address {
		ui.focus = .Address
		line_set(&ui.address, t != nil ? t.url : "")
		line_select_all(&ui.address)
		ui.address_edited = false
		clear(&ui.suggestions)
	} else if clicks == 2 {
		line_select_all(&ui.address)
	}
	ui.address.blink = now_s()
	menu_close()
	ui_dirty()
}

/// a new tab: the start page's field has the keyboard
ui_focus_new_tab :: proc() {
	line_set(&ui.address, "")
	ui.focus = .Start
	ui.address.blink = now_s()
	clear(&ui.suggestions)
}

ui_address_reset :: proc() {
	if ui.focus == .Address || ui.focus == .Start do ui.focus = .None
	t := focused_tab()
	if t != nil && len(t.url) == 0 {
		ui.focus = .Start
		line_set(&ui.address, "")
	}
	clear(&ui.suggestions)
}

/// the page's address changed: the field shows it (unless it is being edited)
ui_address_sync :: proc() {
	if ui.focus == .Address && ui.address_edited do return
	if ui.focus == .Start {
		if t := focused_tab(); t != nil && len(t.url) > 0 do ui.focus = .None
	}
}

@(private="file") ui_suggest :: proc() {
	clear(&ui.suggestions)
	ui.suggest_sel = -1
	ui.suggest_moved = false
	text := strings.trim_space(line_string(&ui.address))
	if len(text) == 0 do return
	for s in store_suggest(text, 6, context.allocator) do append(&ui.suggestions, s)
	// and the search itself, first when it is not an address
	q := Suggestion{url = search_url(text), title = fmt.aprintf("%s · search %s", text, SEARCH_ENGINES[app.settings.search].name)}
	looks := !strings.contains(text, " ") && strings.contains(text, ".")
	if looks do append(&ui.suggestions, q)
	else do inject_at(&ui.suggestions, 0, q)
	ui.suggest_sel = looks ? -1 : 0
}

/// open what was typed or picked in the focused tab
ui_go :: proc(text: string) {
	url := resolve_input(text, context.temp_allocator)
	if len(url) == 0 do return
	t := focused_tab()
	if t == nil do t = tab_new({select = true})
	ui.focus = .None
	clear(&ui.suggestions)
	tab_load(t, url)
}

// ---------------------------------------------------------------- find

ui_find_open :: proc() {
	ui.find_open = true
	ui.focus = .Find
	line_select_all(&ui.find)
	ui_dirty()
}

ui_find_close :: proc() {
	ui.find_open = false
	if ui.focus == .Find do ui.focus = .None
	if t := focused_tab(); t != nil do engine_op(t, "find_stop")
	ui.find_matches = 0
	ui_dirty()
}

@(private="file") ui_find_step :: proc(back: bool) {
	t := focused_tab()
	if t == nil do return
	engine_op(t, "find", fmt.tprintf(`,"text":%s,"back":%v`, json_str(line_string(&ui.find)), back))
}

// ---------------------------------------------------------------- the keyboard

ui_key :: proc(w: ^plat.Window, e: plat.Key_Event) {
	ctrl := .Ctrl in e.mods
	shift := .Shift in e.mods
	alt := .Alt in e.mods
	if e.pressed && ui_shortcut(e, ctrl, shift, alt) {
		ui_dirty()
		return
	}
	#partial switch ui.focus {
	case .Address, .Start:
		if !e.pressed do return
		switch e.sym {
		case 0xff1b: // Escape
			ui_address_reset()
			ui_dirty()
			return
		case 0xff54: // Down
			ui.suggest_moved = true
			if len(ui.suggestions) > 0 do ui.suggest_sel = (ui.suggest_sel + 1) % len(ui.suggestions)
			ui_dirty()
			return
		case 0xff52: // Up
			ui.suggest_moved = true
			if len(ui.suggestions) > 0 do ui.suggest_sel = (ui.suggest_sel - 1 + len(ui.suggestions)) % len(ui.suggestions)
			ui_dirty()
			return
		}
		r := line_key(&ui.address, e)
		#partial switch r {
		case .Enter:
			// a suggestion only when one was picked with the arrows: what was typed is what opens
			if ui.suggest_moved && ui.suggest_sel >= 0 && ui.suggest_sel < len(ui.suggestions) && ui.address_edited {
				ui_go(ui.suggestions[ui.suggest_sel].url)
			} else {
				ui_go(line_string(&ui.address))
			}
		case .Changed:
			ui.address_edited = true
			ui.address.blink = now_s()
			ui_suggest()
		case .Moved:
			ui.address.blink = now_s()
		case .Escape:
			ui_address_reset()
		}
		ui_dirty()
		return
	case .Find:
		if !e.pressed do return
		r := line_key(&ui.find, e)
		#partial switch r {
		case .Enter: ui_find_step(shift)
		case .Changed:
			ui.find.blink = now_s()
			ui_find_step(false)
		case .Escape: ui_find_close()
		}
		ui_dirty()
		return
	case .Name:
		if !e.pressed do return
		r := line_key(&ui.name, e)
		#partial switch r {
		case .Enter: ui_click(.Dialog_Ok, 900, {}, {})
		case .Escape:
			menu_close()
			ui.focus = .None
		}
		ui_dirty()
		return
	case .Dialog:
		if !e.pressed do return
		d := current_dialog()
		if d == nil do return
		if e.sym == 0xff09 && d.kind == "auth" { // Tab
			d.field = 1 - d.field
			ui_dirty()
			return
		}
		if d.kind == "prompt" || d.kind == "auth" {
			l := d.field == 0 ? &d.input : &d.pass
			r := line_key(l, e)
			#partial switch r {
			case .Enter: dialog_answer(d, true)
			case .Escape: dialog_answer(d, false)
			}
		} else {
			switch e.sym {
			case 0xff0d, 0xff8d: dialog_answer(d, true)
			case 0xff1b: dialog_answer(d, false)
			}
		}
		ui_dirty()
		return
	}
	if ui.menu != .None {
		if e.pressed && e.sym == 0xff1b do menu_close()
		return
	}
	// everything else is the page's
	engine_key(e)
}

/// Iris's own keys (before the page sees them); true when one was
@(private="file") ui_shortcut :: proc(e: plat.Key_Event, ctrl, shift, alt: bool) -> bool {
	t := focused_tab()
	if ctrl && !alt {
		switch e.sym {
		case 't':
			if shift {
				tab_reopen_closed()
			} else {
				tab_new({select = true})
				ui_focus_new_tab()
			}
			return true
		case 'e':
			if shift {
				tab_new({container = container_new_temporary(), select = true})
				ui_focus_new_tab()
				return true
			}
		case 'p', 'n':
			if shift {
				tab_new({container = "private", select = true})
				ui_focus_new_tab()
				return true
			}
			if e.sym == 'n' {
				tab_new({select = true})
				ui_focus_new_tab()
				return true
			}
		case 'w':
			if t != nil do tab_close(t)
			return true
		case 'l':
			ui_focus_address()
			return true
		case 'r':
			engine_nav(t, shift ? "reload_bypass" : "reload")
			return true
		case 'f':
			ui_find_open()
			return true
		case 'u':
			engine_op(t, "context_do", `,"do":"view_source"`)
			return true
		case 's':
			engine_op(t, "context_do", `,"do":"save_page"`)
			return true
		case '=', '+':
			engine_op(t, "zoom", `,"step":1`)
			return true
		case '-':
			engine_op(t, "zoom", `,"step":-1`)
			return true
		case '0':
			engine_op(t, "zoom", `,"step":0`)
			return true
		case '\\':
			if split_on() do split_end()
			else do ui_open_split_pick({f32(app.win.width) - 260, TAB_STRIP_H + TOOLBAR_H})
			return true
		case 0xff09, 0xfe20: // Ctrl+Tab, Ctrl+Shift+Tab
			if t := app.current; t != nil && len(app.tabs) > 1 {
				i := tab_index(t) + (shift || e.sym == 0xfe20 ? -1 : 1)
				tab_select(app.tabs[(i + len(app.tabs)) % len(app.tabs)])
			}
			return true
		case '1' ..= '9':
			n := int(e.sym - '1')
			if e.sym == '9' do n = len(app.tabs) - 1
			if n < len(app.tabs) do tab_select(app.tabs[n])
			return true
		}
	}
	if alt && !ctrl {
		switch e.sym {
		case 0xff51: engine_nav(t, "back"); return true // Left
		case 0xff53: engine_nav(t, "forward"); return true // Right
		}
	}
	switch e.sym {
	case 0xffc2: engine_nav(t, "reload"); return true // F5
	case 0xffc8: // F11
		plat.set_fullscreen(&app.win, !app.win.fullscreen)
		return true
	case 0xffc3: ui_focus_address(); return true // F6
	}
	return false
}
