// What opens over the page: menus (a page's right click, a tab's, new tab in
// a container), the Shields panel, the settings, downloads, and what pages
// ask (dialogs). All frosted: the page shows through, blurred.
package iris

import "core:fmt"
import "core:math"
import "core:strings"
import plat "../plat"

MENU_W :: f32(248)
ROW_H :: f32(32)

menu_open :: proc(kind: Menu_Kind, at: [2]f32, sub := 0) {
	ui.menu = kind
	ui.menu_at = at
	ui.menu_opened = now_s()
	ui.menu_sel = -1
	ui.menu_sub = sub
	ui_dirty()
}

menu_close :: proc() {
	if ui.menu == .None do return
	ui.menu = .None
	for it in ui.menu_items do delete(it.label)
	clear(&ui.menu_items)
	ui_dirty()
}

@(private="file") item :: proc(label: string, action: Menu_Action, a := 0, s := "", icon: Maybe(Icon) = nil, dot: Maybe([4]f32) = nil, hint := "", disabled := false) {
	append(&ui.menu_items, Menu_Item{label = strings.clone(label), action = action, a = a, s = s, icon = icon, dot = dot, hint = hint, disabled = disabled})
}

@(private="file") sep :: proc() { item("", .Sep) }
@(private="file") header :: proc(label: string) { item(label, .Header) }

/// the engine says a page was right-clicked: the menu for what is under the pointer
ui_open_context_menu :: proc() {
	ci, ok := app.context_info.?
	if !ok do return
	menu_close()
	t := tab_by_id(ci.tab)
	if t == nil do return
	if len(ci.link) > 0 {
		item("Open link in new tab", .Link_New_Tab, icon = Icon.Tab)
		item("Open in container…", .Link_Container, icon = Icon.Layers)
		item("Open in temporary container", .Link_Temporary, icon = Icon.Layers)
		item("Open in private tab", .Link_Private, icon = Icon.Mask)
		item("Copy link", .Link_Copy, icon = Icon.Link)
		item("Save link as…", .Link_Save, icon = Icon.Download)
		sep()
	}
	if len(ci.image) > 0 {
		item("Open image in new tab", .Image_Open, icon = Icon.Image)
		item("Copy image", .Image_Copy, icon = Icon.Copy)
		item("Copy image address", .Image_Copy_Url, icon = Icon.Link)
		item("Save image as…", .Image_Save, icon = Icon.Download)
		sep()
	} else if ci.media == "video" || ci.media == "audio" {
		item("Copy media address", .Media_Copy, icon = Icon.Link)
		item("Save media as…", .Media_Save, icon = Icon.Download)
		sep()
	}
	if ci.editable {
		item("Cut", .Cut, icon = Icon.Cut, hint = "Ctrl+X", disabled = len(ci.selection) == 0)
		item("Copy", .Copy, icon = Icon.Copy, hint = "Ctrl+C", disabled = len(ci.selection) == 0)
		item("Paste", .Paste, icon = Icon.Paste, hint = "Ctrl+V", disabled = !ci.can_paste)
		item("Select all", .Select_All, icon = Icon.Select_All, hint = "Ctrl+A")
	} else if len(ci.selection) > 0 {
		item("Copy", .Copy, icon = Icon.Copy, hint = "Ctrl+C")
		sel := ci.selection
		if len(sel) > 24 do sel = strings.concatenate({sel[:24], "…"}, context.temp_allocator)
		item(fmt.tprintf("Search %s for “%s”", SEARCH_ENGINES[app.settings.search].name, sel), .Search_Selection, icon = Icon.Search)
	} else if len(ci.link) == 0 && len(ci.image) == 0 {
		item("Back", .Back, icon = Icon.Back, hint = "Alt+←", disabled = !t.can_back)
		item("Forward", .Forward, icon = Icon.Forward, hint = "Alt+→", disabled = !t.can_fwd)
		item("Reload", .Reload, icon = Icon.Reload, hint = "Ctrl+R")
		sep()
		item("Save page as…", .Save_Page, icon = Icon.Download, hint = "Ctrl+S")
		item("View page source", .View_Source, icon = Icon.Command, hint = "Ctrl+U")
	}
	// trailing separators
	for len(ui.menu_items) > 0 && ui.menu_items[len(ui.menu_items) - 1].action == .Sep do pop(&ui.menu_items)
	r := ui.page_rect
	px := f32(eng.page.x) + ci.x
	py := f32(eng.page.y) + ci.y
	_ = r
	menu_open(.Context, {px, py}, ci.tab)
}

ui_open_tab_menu :: proc(t: ^Tab, at: [2]f32) {
	menu_close()
	item("Reload", .Tab_Reload, t.id, icon = Icon.Reload)
	item("Duplicate", .Tab_Duplicate, t.id, icon = Icon.Copy)
	item(t.muted ? "Unmute" : "Mute", .Tab_Mute, t.id, icon = t.muted ? Icon.Speaker : Icon.Speaker_Off)
	if split_on() && (t.id == app.split_a || t.id == app.split_b) {
		item("End split view", .Tab_Unsplit, t.id, icon = Icon.Split)
	} else if t != app.current {
		item("Split with this tab", .Tab_Split, t.id, icon = Icon.Split)
	}
	sep()
	header("Move to container")
	for c in app.containers {
		if c.kind != .Named && c.kind != .Default do continue
		if c.id == t.container do continue
		item(c.kind == .Default ? "No container" : c.name, .Tab_Container, t.id, c.id, dot = c.kind == .Named ? c.color : nil)
	}
	sep()
	item("Close other tabs", .Tab_Close_Others, t.id, disabled = len(app.tabs) < 2)
	item("Close tab", .Tab_Close, t.id, icon = Icon.Close, hint = "Ctrl+W")
	menu_open(.Tab, at, t.id)
}

ui_open_new_tab_menu :: proc(at: [2]f32) {
	menu_close()
	header("New tab in")
	for c in app.containers {
		if c.kind != .Named do continue
		item(c.name, .New_In_Container, 0, c.id, dot = c.color)
	}
	sep()
	item("New temporary container", .New_Temporary, icon = Icon.Layers, hint = "Ctrl+Shift+E")
	item("New private tab", .New_Private, icon = Icon.Mask, hint = "Ctrl+Shift+P")
	item("New container…", .New_Container, icon = Icon.Plus)
	menu_open(.New_Tab, at)
}

ui_open_split_pick :: proc(at: [2]f32) {
	menu_close()
	header("Show beside this tab")
	for t in app.tabs {
		if t == app.current do continue
		item(tab_title(t), .Split_With, t.id, dot = container_of(t.container).kind == .Named ? container_of(t.container).color : nil)
	}
	if len(ui.menu_items) == 1 do item("A new tab", .Split_With, 0, icon = Icon.Plus)
	menu_open(.Split_Pick, at)
}

// ---------------------------------------------------------------- doing what was picked

menu_do :: proc(it: Menu_Item) {
	ci, _ := app.context_info.?
	t := tab_by_id(ci.tab)
	mt := tab_by_id(it.a)
	menu_close()
	switch it.action {
	case .None, .Sep, .Header:
	case .Link_New_Tab:
		if t != nil do tab_new({url = ci.link, container = t.container, after = t})
	case .Link_Container:
		if t != nil do ui_open_link_container_menu(ci.link)
	case .Link_Temporary:
		tab_new({url = ci.link, container = container_new_temporary(), select = true, after = t})
	case .Link_Private:
		tab_new({url = ci.link, container = "private", select = true, after = t})
	case .Link_Copy: engine_op(t, "context_do", `,"do":"copy_link"`)
	case .Link_Save: engine_op(t, "context_do", `,"do":"save_link"`)
	case .Image_Open:
		if t != nil do tab_new({url = ci.image, container = t.container, after = t})
	case .Image_Copy: engine_op(t, "context_do", `,"do":"copy_image"`)
	case .Image_Copy_Url: engine_op(t, "context_do", `,"do":"copy_image_url"`)
	case .Image_Save: engine_op(t, "context_do", `,"do":"save_image"`)
	case .Media_Copy: engine_op(t, "context_do", `,"do":"copy_media"`)
	case .Media_Save: engine_op(t, "context_do", `,"do":"save_media"`)
	case .Copy: engine_op(t, "edit", `,"do":"copy"`)
	case .Cut: engine_op(t, "edit", `,"do":"cut"`)
	case .Paste: engine_op(t, "edit", `,"do":"paste"`)
	case .Select_All: engine_op(t, "edit", `,"do":"select_all"`)
	case .Search_Selection:
		if t != nil do tab_new({url = search_url(ci.selection, context.temp_allocator), container = t.container, select = true, after = t})
	case .Back: engine_nav(t, "back")
	case .Forward: engine_nav(t, "forward")
	case .Reload: engine_nav(t, "reload")
	case .Save_Page: engine_op(t, "context_do", `,"do":"save_page"`)
	case .View_Source: engine_op(t, "context_do", `,"do":"view_source"`)
	case .Tab_Reload: engine_nav(mt, "reload")
	case .Tab_Duplicate: if mt != nil do tab_duplicate(mt)
	case .Tab_Mute: if mt != nil do engine_op(mt, "mute", fmt.tprintf(`,"on":%v`, !mt.muted))
	case .Tab_Close: if mt != nil do tab_close(mt)
	case .Tab_Close_Others:
		for i := len(app.tabs) - 1; i >= 0; i -= 1 do if app.tabs[i] != mt do tab_close(app.tabs[i])
	case .Tab_Container: if mt != nil do tab_move_to_container(mt, it.s)
	case .Tab_Split: if mt != nil && app.current != nil do split_with(app.current, mt)
	case .Tab_Unsplit: split_end()
	case .New_In_Container: tab_new({container = it.s, select = true}); ui_focus_new_tab()
	case .New_Temporary: tab_new({container = container_new_temporary(), select = true}); ui_focus_new_tab()
	case .New_Private: tab_new({container = "private", select = true}); ui_focus_new_tab()
	case .New_Container:
		ui.focus = .Name
		line_set(&ui.name, "")
		menu_open(.Containers, ui.menu_at)
	case .Delete_Container: container_delete(it.s)
	case .Split_With:
		if app.current == nil do return
		other := tab_by_id(it.a)
		if other == nil {
			other = tab_new({container = app.current.container, select = false, after = app.current})
		}
		split_with(app.current, other)
	}
	ui_dirty()
}

ui_open_link_container_menu :: proc(link: string) {
	menu_close()
	header("Open link in")
	for c in app.containers {
		if c.kind != .Named do continue
		item(c.name, .New_In_Container, 0, c.id, dot = c.color)
	}
	// remembered: the next pick opens this link
	pending_link = strings.clone(link)
	menu_open(.Context, ui.menu_at)
}

pending_link: string

// ---------------------------------------------------------------- drawing

draw_menu :: proc() {
	switch ui.menu {
	case .None:
	case .Context, .Tab, .New_Tab, .Split_Pick: draw_list_menu()
	case .Shields: draw_shields_panel()
	case .Settings: draw_settings_panel()
	case .Downloads: draw_downloads_panel()
	case .Containers: draw_new_container_panel()
	}
}

/// a menu appears: a quick scale and fade from where it opened
@(private="file") pop_in :: proc() -> f32 {
	k := clamp(f32(now_s() - ui.menu_opened) / f32(MOTION_FAST), 0, 1)
	if k < 1 do ui.animating = true
	return 1 - (1 - k) * (1 - k)
}

@(private="file") panel :: proc(x, y, w, h: f32) -> f32 {
	k := pop_in()
	dy := (1 - k) * -6
	shadow(x, y + dy, w, h, RADIUS_MENU, 1.6 * k)
	draw_frost(x, y + dy, w, h, RADIUS_MENU, with_alpha(TOKENS.card, 0.86 * k + 0.0))
	draw_fill(x, y + dy, w, h, RADIUS_MENU, with_alpha(TOKENS.card, 0.12 * k))
	hit(.Popover, {x, y + dy, w, h})
	return dy
}

@(private="file") fit :: proc(x, y, w, h: f32) -> (f32, f32) {
	W, H := f32(app.win.width), f32(app.win.height)
	return clamp(x, 8, W - w - 8), clamp(y, 8, H - h - 8)
}

draw_list_menu :: proc() {
	h := f32(12)
	for it in ui.menu_items do h += it.action == .Sep ? 9 : it.action == .Header ? 26 : ROW_H
	x, y := fit(ui.menu_at.x, ui.menu_at.y, MENU_W, h)
	dy := panel(x, y, MENU_W, h)
	ry := y + 6 + dy
	for it, i in ui.menu_items {
		#partial switch it.action {
		case .Sep:
			draw_fill(x + 12, ry + 4, MENU_W - 24, 1, 0, with_alpha(TOKENS.line, 0.9))
			ry += 9
			continue
		case .Header:
			draw_text(it.label, x + 14, ry + 18, FONT_SMALL, ink(3), .Medium)
			ry += 26
			continue
		}
		hv := it.disabled ? 0 : hover_amount(.Menu_Item, i)
		if i == ui.menu_sel do hv = 1
		if hv > 0 do draw_fill(x + 6, ry, MENU_W - 12, ROW_H - 2, 8, with_alpha(accent().base, 0.12 * hv))
		col := it.disabled ? ink(3) : mix(ink(0), accent().strong, hv * 0.5)
		lx := x + 16
		if ic, ok := it.icon.?; ok {
			draw_icon(ic, lx, ry + 7, 16, it.disabled ? ink(3) : mix(ink(2), accent().base, hv))
			lx += 26
		} else if d, ok := it.dot.?; ok {
			draw_fill(lx + 3, ry + 11, 9, 9, 5, d)
			lx += 26
		} else {
			lx += 26
		}
		draw_text(it.label, lx, ry + 20, FONT_UI, col, max_w = MENU_W - (lx - x) - 16 - (len(it.hint) > 0 ? 60 : 0))
		if len(it.hint) > 0 {
			hw := text_width(it.hint, FONT_SMALL)
			draw_text(it.hint, x + MENU_W - 16 - hw, ry + 20, FONT_SMALL, ink(3))
		}
		if !it.disabled do hit(.Menu_Item, {x + 6, ry, MENU_W - 12, ROW_H - 2}, i)
		ry += ROW_H
	}
}

// ---------------------------------------------------------------- Shields

draw_shields_panel :: proc() {
	t := focused_tab()
	if t == nil {
		menu_close()
		return
	}
	w, h := f32(300), f32(268)
	x, y := fit(ui.menu_at.x - w + 30, ui.menu_at.y, w, h)
	dy := panel(x, y, w, h)
	y += dy
	host := url_host(t.url)
	on := shields_on_for(t.url)
	draw_icon(on ? .Shield_On : .Shield_Off, x + 18, y + 18, 22, on ? accent().base : ink(3))
	draw_text("Shields", x + 50, y + 28, 15, ink(0), .Semibold)
	draw_text(len(host) > 0 ? host : "this page", x + 50, y + 46, FONT_SMALL, ink(2), max_w = w - 120)
	// the switch for this site
	draw_switch(x + w - 62, y + 22, on, .Toggle, 1)
	// what was blocked, and by which engine
	by := y + 72
	draw_fill(x + 14, by, w - 28, 74, 10, with_alpha(TOKENS.sunken, 0.7))
	draw_text(fmt.tprintf("%d", on ? t.blocked : 0), x + 28, by + 36, 26, on ? accent().base : ink(3), .Semibold)
	draw_text("blocked on this page", x + 28, by + 58, FONT_SMALL, ink(2))
	draw_text(fmt.tprintf("Falkon AdBlock  %d", t.blocked_falkon), x + w - 140, by + 30, FONT_SMALL, ink(1))
	draw_text(fmt.tprintf("Brave engine    %d", t.blocked_brave), x + w - 140, by + 50, FONT_SMALL, ink(1))
	// the level, for every site
	ly := by + 92
	draw_text("Level for all sites", x + 16, ly, FONT_SMALL, ink(3), .Medium)
	opts := [3]string{"Standard", "Aggressive", "Off"}
	ow := (w - 32 - 8) / 3
	for o, i in opts {
		ox := x + 16 + f32(i) * (ow + 4)
		sel := int(app.settings.shields) == i
		hv := hover_amount(.Option, 100 + i)
		draw_fill(ox, ly + 10, ow, 32, 8, sel ? accent().base : with_alpha(TOKENS.strong, 0.05 + 0.04 * hv))
		tw := text_width(o, FONT_SMALL, .Medium)
		draw_text(o, ox + ow / 2 - tw / 2, ly + 30, FONT_SMALL, sel ? {1, 1, 1, 1} : ink(1), .Medium)
		hit(.Option, {ox, ly + 10, ow, 32}, 100 + i)
	}
	note := "Two engines block together: Falkon's AdBlock (EasyList) and Brave's adblock-rust (uBlock lists)."
	for ln, i in wrap_text(note, 10.5, w - 32) do draw_text(ln, x + 16, ly + 64 + f32(i) * 14, 10.5, ink(3))
}

draw_switch :: proc(x, y: f32, on: bool, kind: Hit_Kind, a: int) {
	k := ui_anim(anim_key_pub(kind, a), on ? 1 : 0, MOTION_FAST)
	hv := hover_amount(kind, a)
	draw_fill(x, y, 44, 24, 12, mix(with_alpha(TOKENS.strong, 0.14 + 0.04 * hv), accent().base, k))
	shadow(x + 2 + 20 * k, y + 2, 20, 20, 10, 0.6)
	draw_fill(x + 2 + 20 * k, y + 2, 20, 20, 10, {1, 1, 1, 1})
	hit(kind, {x, y, 44, 24}, a)
}

anim_key_pub :: proc(kind: Hit_Kind, a: int) -> u64 { return u64(kind) << 56 ~ u64(a) * 0x9E3779B97F4A7C15 ~ 0x51 }

// ---------------------------------------------------------------- settings

draw_settings_panel :: proc() {
	w := f32(320)
	h := f32(482)
	x, y := fit(ui.menu_at.x - w + 30, ui.menu_at.y, w, h)
	dy := panel(x, y, w, h)
	y += dy
	draw_text("Iris", x + 18, y + 30, 15, ink(0), .Semibold)
	draw_text("Falkon engine · Odin · Rust · Nim", x + 56, y + 30, FONT_SMALL, ink(3))
	// the accent
	sy := y + 58
	draw_text("Accent", x + 18, sy, FONT_SMALL, ink(3), .Medium)
	for a, i in ACCENTS {
		cx := x + 18 + f32(i) * 40
		sel := app.settings.accent == i
		hv := hover_amount(.Swatch, i)
		if sel do draw_fill(cx - 3, sy + 9, 34, 34, 17, with_alpha(a.base, 0.25))
		draw_fill(cx + 1 - hv, sy + 13 - hv, 26 + 2 * hv, 26 + 2 * hv, 14, a.base)
		if sel do draw_icon(.Check, cx + 6, sy + 18, 16, {1, 1, 1, 1})
		hit(.Swatch, {cx - 3, sy + 9, 34, 34}, i)
	}
	// tabs: on top or down the side
	ty := sy + 70
	draw_text("Tabs", x + 18, ty, FONT_SMALL, ink(3), .Medium)
	opts := [2]string{"On top", "At the side"}
	ow := (w - 36 - 6) / 2
	for o, i in opts {
		ox := x + 18 + f32(i) * (ow + 6)
		sel := app.settings.vertical_tabs == (i == 1)
		hv := hover_amount(.Option, 200 + i)
		draw_fill(ox, ty + 10, ow, 32, 8, sel ? accent().base : with_alpha(TOKENS.strong, 0.05 + 0.04 * hv))
		tw := text_width(o, FONT_SMALL, .Medium)
		draw_text(o, ox + ow / 2 - tw / 2, ty + 30, FONT_SMALL, sel ? {1, 1, 1, 1} : ink(1), .Medium)
		hit(.Option, {ox, ty + 10, ow, 32}, 200 + i)
	}
	// search
	ey := ty + 66
	draw_text("Search with", x + 18, ey, FONT_SMALL, ink(3), .Medium)
	for e, i in SEARCH_ENGINES {
		// the default on a row of its own, the rest two by two
		ex := x + 18 + (i == 0 ? 0 : f32((i - 1) % 2) * ((w - 36) / 2 + 3))
		eyy := ey + 10 + (i == 0 ? 0 : f32((i - 1) / 2 + 1) * 36)
		ew := i == 0 ? w - 36 : (w - 36) / 2 - 3
		sel := app.settings.search == i
		hv := hover_amount(.Option, 300 + i)
		draw_fill(ex, eyy, ew, 32, 8, sel ? accent().base : with_alpha(TOKENS.strong, 0.05 + 0.04 * hv))
		tw := text_width(e.name, FONT_SMALL, .Medium)
		draw_text(e.name, ex + ew / 2 - tw / 2, eyy + 20, FONT_SMALL, sel ? {1, 1, 1, 1} : ink(1), .Medium)
		hit(.Option, {ex, eyy, ew, 32}, 300 + i)
	}
	// containers
	cy := ey + 128
	draw_text("Containers", x + 18, cy, FONT_SMALL, ink(3), .Medium)
	cx := x + 18
	for c in app.containers {
		if c.kind != .Named do continue
		lw := text_width(c.name, FONT_SMALL, .Medium) + 26
		if cx + lw > x + w - 18 do break
		draw_fill(cx, cy + 10, lw, 26, 13, with_alpha(c.color, 0.14))
		draw_fill(cx + 9, cy + 19, 8, 8, 4, c.color)
		draw_text(c.name, cx + 21, cy + 27, FONT_SMALL, ink(0), .Medium)
		cx += lw + 6
	}
	hv := hover_amount(.Option, 400)
	draw_fill(x + 18, cy + 44, w - 36, 32, 8, with_alpha(TOKENS.strong, 0.05 + 0.04 * hv))
	draw_icon(.Plus, x + 28, cy + 52, 16, ink(1))
	draw_text("New container", x + 52, cy + 64, FONT_SMALL, ink(1), .Medium)
	hit(.Option, {x + 18, cy + 44, w - 36, 32}, 400)
	// forget
	fy := cy + 90
	hv2 := hover_amount(.Option, 401)
	draw_fill(x + 18, fy, w - 36, 32, 8, with_alpha(hex_color("#dc2626"), 0.06 + 0.06 * hv2))
	draw_icon(.Trash, x + 28, fy + 8, 16, hex_color("#dc2626"))
	draw_text("Clear history, cookies and cache", x + 52, fy + 20, FONT_SMALL, hex_color("#b91c1c"), .Medium)
	hit(.Option, {x + 18, fy, w - 36, 32}, 401)
}

draw_new_container_panel :: proc() {
	w, h := f32(300), f32(132)
	x, y := fit(f32(app.win.width) / 2 - w / 2, f32(app.win.height) / 3, w, h)
	dy := panel(x, y, w, h)
	y += dy
	draw_text("New container", x + 18, y + 30, 15, ink(0), .Semibold)
	draw_fill(x + 16, y + 44, w - 32, 34, RADIUS_FIELD, TOKENS.card)
	draw_line_field(&ui.name, x + 26, y + 44, w - 52, 34, FONT_UI, ui.focus == .Name, "Name (Bank, Shopping…)")
	hit(.Dialog_Input, {x + 16, y + 44, w - 32, 34}, 0, "", .Text)
	n := 0
	for c in app.containers do if c.kind == .Named do n += 1
	col := hex_color(CONTAINER_COLORS[n % len(CONTAINER_COLORS)])
	draw_fill(x + 18, y + 100, 12, 12, 6, col)
	draw_text("its colour", x + 36, y + 110, FONT_SMALL, ink(3))
	button(x + w - 96, y + 92, 80, "Create", .Dialog_Ok, 900, true)
}

// ---------------------------------------------------------------- downloads

draw_downloads_panel :: proc() {
	n := min(len(app.downloads), 6)
	w := f32(340)
	h := f32(54 + n * 54)
	x, y := fit(ui.menu_at.x - w + 30, ui.menu_at.y, w, h)
	dy := panel(x, y, w, h)
	y += dy
	draw_text("Downloads", x + 18, y + 30, 15, ink(0), .Semibold)
	for i in 0 ..< n {
		d := app.downloads[len(app.downloads) - 1 - i]
		ry := y + 46 + f32(i) * 54
		hv := hover_amount(.Download_Row, d.id)
		if hv > 0 do draw_fill(x + 6, ry, w - 12, 50, 10, with_alpha(TOKENS.strong, 0.04 * hv))
		draw_icon(d.state == "done" ? .Check : d.state == "progress" ? .Download : .Warn, x + 18, ry + 15, 18, d.state == "done" ? accent().base : ink(2))
		draw_text(d.name, x + 46, ry + 21, FONT_UI, ink(0), max_w = w - 100)
		sub := ""
		switch d.state {
		case "progress":
			sub = d.total > 0 ? fmt.tprintf("%s of %s", size_str(d.received), size_str(d.total)) : size_str(d.received)
			frac := d.total > 0 ? f32(d.received / d.total) : 0.3
			draw_fill(x + 46, ry + 40, w - 100, 3, 2, with_alpha(TOKENS.strong, 0.08))
			draw_fill(x + 46, ry + 40, (w - 100) * frac, 3, 2, accent().base)
		case "done": sub = fmt.tprintf("%s · Open", size_str(d.total > 0 ? d.total : d.received))
		case "failed": sub = "Failed"
		case "cancelled": sub = "Cancelled"
		}
		draw_text(sub, x + 46, ry + 36, FONT_SMALL, ink(3))
		hit(.Download_Row, {x + 6, ry, w - 12, 50}, d.id)
		if d.state == "progress" do icon_button(.Download_Cancel, x + w - 44, ry + 9, .Close, d.id)
		else if d.state == "done" do icon_button(.Download_Open, x + w - 44, ry + 9, .Folder, d.id)
	}
}

size_str :: proc(b: f64) -> string {
	switch {
	case b >= 1e9: return fmt.tprintf("%.1f GB", b / 1e9)
	case b >= 1e6: return fmt.tprintf("%.1f MB", b / 1e6)
	case b >= 1e3: return fmt.tprintf("%.0f KB", b / 1e3)
	}
	return fmt.tprintf("%.0f B", b)
}

// ---------------------------------------------------------------- what pages ask

button :: proc(x, y, w: f32, label: string, kind: Hit_Kind, a: int, primary: bool) {
	hv := hover_amount(kind, a)
	if primary {
		draw_fill(x, y, w, 32, 9, mix(accent().base, accent().strong, hv * 0.35))
	} else {
		draw_fill(x, y, w, 32, 9, with_alpha(TOKENS.strong, 0.06 + 0.05 * hv))
	}
	tw := text_width(label, FONT_UI, .Medium)
	draw_text(label, x + w / 2 - tw / 2, y + 21, FONT_UI, primary ? {1, 1, 1, 1} : ink(0), .Medium)
	hit(kind, {x, y, w, 32}, a)
}

current_dialog :: proc() -> ^Dialog {
	for &d in app.dialogs {
		if d.tab == 0 || tab_by_id(d.tab) == nil do return &d
		if t := tab_by_id(d.tab); t == app.current || t.id == app.split_a && split_on() || t.id == app.split_b && split_on() do return &d
	}
	return nil
}

draw_dialog :: proc(page: [4]f32) {
	d := current_dialog()
	if d == nil {
		if ui.focus == .Dialog do ui.focus = .None
		return
	}
	if ui.focus != .Dialog && ui.focus != .Address do ui.focus = .Dialog
	k := clamp(f32(now_s() - d.shown_at) / f32(MOTION_NORMAL), 0, 1)
	if k < 1 do ui.animating = true
	k = 1 - (1 - k) * (1 - k)
	small := d.kind == "permission" || d.kind == "password"
	w := f32(small ? 360 : 420)
	title, body := dialog_words(d)
	lines := wrap_text(body, FONT_UI, w - 40)
	nl := min(len(lines), 8)
	h := f32(70 + nl * 19 + 52)
	if d.kind == "prompt" do h += 44
	if d.kind == "auth" do h += 88
	x := page[0] + page[2] / 2 - w / 2
	y := page[1] + (small ? 14 : page[3] * 0.22)
	if small do x = page[0] + 14
	if !small {
		// the page behind dims a little
		draw_fill(page[0], page[1], page[2], page[3], RADIUS_PAGE, {0, 0, 0, 0.12 * k})
	}
	y -= (1 - k) * 10
	shadow(x, y, w, h, RADIUS_MENU + 2, 2 * k)
	draw_frost(x, y, w, h, RADIUS_MENU + 2, with_alpha(TOKENS.card, 0.9 * k))
	hit(.Popover, {x, y, w, h})
	icon := Icon.Globe
	switch d.kind {
	case "permission": icon = .Lock
	case "cert": icon = .Warn
	case "password": icon = .Lock
	case "auth": icon = .Lock
	}
	draw_fill(x + 18, y + 18, 30, 30, 15, accent().soft)
	draw_icon(icon, x + 24, y + 24, 18, accent().strong)
	draw_text(title, x + 58, y + 38, 14.5, ink(0), .Semibold, max_w = w - 76)
	ty := y + 70
	for ln in lines[:nl] {
		draw_text(ln, x + 20, ty, FONT_UI, ink(1))
		ty += 19
	}
	if d.kind == "prompt" || d.kind == "auth" {
		draw_fill(x + 18, ty, w - 36, 34, RADIUS_FIELD, TOKENS.card)
		draw_line_field(&d.input, x + 28, ty, w - 56, 34, FONT_UI, ui.focus == .Dialog && d.field == 0, d.kind == "auth" ? "User name" : "")
		hit(.Dialog_Input, {x + 18, ty, w - 36, 34}, 0, "", .Text)
		ty += 44
	}
	if d.kind == "auth" {
		draw_fill(x + 18, ty, w - 36, 34, RADIUS_FIELD, TOKENS.card)
		masked := strings.repeat("•", strings.rune_count(line_string(&d.pass)), context.temp_allocator)
		if ui.focus == .Dialog && d.field == 1 {
			tmp: Line
			line_set(&tmp, masked)
			tmp.cursor = len(masked)
			tmp.anchor = tmp.cursor
			draw_line_field(&tmp, x + 28, ty, w - 56, 34, FONT_UI, true, "Password")
			line_free(&tmp)
		} else {
			draw_text(len(masked) > 0 ? masked : "Password", x + 28, ty + 22, FONT_UI, len(masked) > 0 ? ink(0) : ink(3))
		}
		hit(.Dialog_Pass, {x + 18, ty, w - 36, 34}, 0, "", .Text)
		ty += 44
	}
	ok, cancel, always := dialog_buttons(d)
	by := y + h - 48
	bx := x + w - 18
	bw := max(text_width(ok, FONT_UI, .Medium) + 32, 84)
	bx -= bw
	button(bx, by, bw, ok, .Dialog_Ok, d.req, true)
	if len(cancel) > 0 {
		cw := max(text_width(cancel, FONT_UI, .Medium) + 32, 84)
		bx -= cw + 8
		button(bx, by, cw, cancel, .Dialog_Cancel, d.req, false)
	}
	if len(always) > 0 {
		aw := text_width(always, FONT_SMALL) + 16
		hv := hover_amount(.Dialog_Always, d.req)
		draw_text(always, x + 20, by + 21, FONT_SMALL, mix(ink(2), accent().strong, hv))
		hit(.Dialog_Always, {x + 14, by + 4, aw, 26}, d.req)
	}
}

dialog_words :: proc(d: ^Dialog) -> (title, body: string) {
	who := len(d.origin) > 0 ? d.origin : len(d.host) > 0 ? d.host : "This page"
	switch d.kind {
	case "alert": return fmt.tprintf("%s says", who), d.text
	case "confirm": return fmt.tprintf("%s asks", who), d.text
	case "prompt": return fmt.tprintf("%s asks", who), d.text
	case "auth": return fmt.tprintf("Sign in to %s", d.host), len(d.text) > 0 ? fmt.tprintf("The site says: “%s”", d.text) : "This site asks for a user name and password."
	case "permission": return fmt.tprintf("%s wants your %s", who, d.feature), "Allow it for this site?"
	case "cert": return "This connection is not private", fmt.tprintf("%s has a certificate Iris cannot trust: %s. Someone may be trying to read what you send.", d.host, d.text)
	case "password": return d.update ? "Update the saved password?" : "Save this password?", fmt.tprintf("For %s on %s.", len(d.text) > 0 ? d.text : "your account", d.host)
	}
	return who, d.text
}

dialog_buttons :: proc(d: ^Dialog) -> (ok, cancel, always: string) {
	switch d.kind {
	case "alert": return "OK", "", "Stop this page's dialogs"
	case "confirm", "prompt": return "OK", "Cancel", "Stop this page's dialogs"
	case "auth": return "Sign in", "Cancel", ""
	case "permission": return "Allow", "Block", ""
	case "cert": return "Go back", "Show anyway", ""
	case "password": return d.update ? "Update" : "Save", "Not now", d.update ? "" : "Never for this site"
	}
	return "OK", "", ""
}

/// the user answered: the engine is told, the dialog goes
dialog_answer :: proc(d: ^Dialog, ok: bool, always := false) {
	switch d.kind {
	case "cert":
		// the first button is the safe one: Go back (no), Show anyway (yes)
		engine_answer(d.req, !ok)
		if ok do engine_nav(tab_by_id(d.tab), "back")
	case "auth": engine_answer(d.req, ok, user = line_string(&d.input), pass = line_string(&d.pass))
	case "password": engine_answer(d.req, ok, never = always)
	case: engine_answer(d.req, ok, text = line_string(&d.input), always = always)
	}
	for &x, i in app.dialogs {
		if x.req == d.req {
			line_free(&x.input)
			line_free(&x.pass)
			ordered_remove(&app.dialogs, i)
			break
		}
	}
	if ui.focus == .Dialog do ui.focus = .None
	ui_dirty()
}

