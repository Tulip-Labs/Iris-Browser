// Iris's commands: what the menus, the tab list and the reader's button send
// (Action{op = .Command}). There is no command palette: typing is for the chat.
package iris

import "core:strings"
import plat "../plat"

Command :: enum u8 {
	None, New_Tab, New_Private, Reopen, Close_Tab, Duplicate, Pin, Mute, Reader, Split, Split_With,
	Compact, Report, Copy_Link, Find, Downloads, Address,
	Spaces, Space, Space_New, Space_Add, Space_Remove, Space_Move, Https, Clear_Exit, Shields_Site,
	Zoom_In, Zoom_Out, Zoom_Reset, Full_Screen, Next_Space, Prev_Space,
}

/// one of Iris's commands; a.n2 names a tab (else the current one), a.s
/// an address or a workspace
run_command :: proc(c: Command, a: Action) {
	t := b.current
	if a.n2 != 0 {
		t = tab_by_id(a.n2)
		if t == nil do return
	}
	switch c {
	case .None:
	case .New_Tab: browser_new_tab({select = true})
	case .New_Private: browser_new_tab({container = PRIVATE_ID, select = true})
	case .Reopen: browser_reopen()
	case .Close_Tab: if t != nil do browser_close(t)
	case .Duplicate: if t != nil && !tab_is_start(t) do browser_new_tab({url = t.url, container = t.container, after = t, select = true})
	case .Pin: if t != nil do tab_set_pinned(t, !t.pinned)
	case .Mute: tab_toggle_mute(t)
	case .Reader: reader_toggle(t)
	case .Split: split_toggle()
	case .Split_With: if t != nil && b.current != nil do split_start(b.current, t)
	case .Compact: compact_toggle()
	case .Report: privacy_open(button_rect(.Shield))
	case .Copy_Link:
		if len(a.s) > 0 {
			copy_clean_link(a.s)
		} else if t != nil && !tab_is_start(t) {
			copy_clean_link(t.url)
		}
	case .Find: chrome_open_find()
	case .Downloads: chrome_open_downloads()
	case .Address: chrome_focus_address()
	case .Spaces: toggle_panel(.Containers, button_rect(.Space_Chip), false)
	case .Space: space_switch(a.s)
	case .Space_New: open_panel(.New_Space, button_rect(.Containers), true)
	case .Space_Add:
		name := strings.trim_space(line_string(&ui.name))
		if len(name) == 0 do break
		close_panel()
		id := space_add(name)
		space_switch(id)
	case .Space_Remove:
		close_panel()
		space_remove(a.s)
	case .Space_Move: tab_move_to_space(t, a.s)
	case .Https:
		s := settings()
		s.httpsOnly = !s.httpsOnly
		settings_save()
		browser_toast(s.httpsOnly ? "HTTPS first: http addresses are tried over https first" : "HTTPS first is off")
	case .Clear_Exit:
		s := settings()
		s.clearOnExit = !s.clearOnExit
		settings_save()
		browser_toast(s.clearOnExit ? "When Iris closes, your history, cookies, site data and tabs go" : "Iris keeps your history, sign-ins and tabs again")
	case .Shields_Site: act({op = .Shield_Site})
	case .Zoom_In: browser_zoom(1)
	case .Zoom_Out: browser_zoom(-1)
	case .Zoom_Reset: browser_zoom(0)
	case .Full_Screen:
		b.fullscreen = !b.fullscreen
		plat.set_fullscreen(&b.win, b.fullscreen)
		browser_layout()
	case .Next_Space: space_cycle(1)
	case .Prev_Space: space_cycle(-1)
	}
	chrome_push()
}

