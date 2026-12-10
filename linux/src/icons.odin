// Iris's icons: SVG files of its own (resources/ui-icons, 24 × 24, round
// 1.75 strokes), built into Iris and rasterised by Iris (svg.odin,
// raster.odin) at the screen's own pixels the first time each size is
// drawn, kept in the glyph atlas and drawn in any colour.
package iris

import "core:math"
import gl "vendor:OpenGL"

Icon :: enum u8 {
	Back, Forward, Reload, Stop, Plus, Close, Shield, Shield_On, Shield_Off, Download,
	Layers, Search, Sparkle, Globe, Warn, Mask, History, Link, Tab, Copy, Image, Cut,
	Paste, Select_All, Check, Folder, Trash, Up, Down, Min, Max, Restore, Open,
	Pin, Speaker, Speaker_Off, Reader, Split, Compact, Expand, Command, Eye, Grid, Lock,
	Play, Mic, Send, Chat, Playlist, Bookmark, Settings, Bolt,
	Dot, // a container: a dot in its colour
	// the sets (assets/ui-icons): a mark for each kind of site (Go tiles, the tab list), each
	// group of the settings, spaces, tabs, the toolbar, downloads, and Shields
	Cat_Ai, Cat_Chat, Cat_Cloud, Cat_Design, Cat_Dev, Cat_Docs, Cat_Finance, Cat_Food, Cat_Forum, Cat_Games, Cat_General, Cat_Gov, Cat_Health, Cat_Learn, Cat_Mail, Cat_Maps, Cat_Music, Cat_News, Cat_Reference, Cat_Search, Cat_Shop, Cat_Social, Cat_Sports, Cat_Tools, Cat_Travel, Cat_Video, Cat_Work, Dl_Active, Dl_Done, Dl_Folder, Grp_About, Grp_Accessibility, Grp_Advanced, Grp_Appearance, Grp_Downloads, Grp_General, Grp_Languages, Grp_Performance, Grp_Privacy, Grp_Shortcuts, Grp_Sites, Sh_Block, Sh_Ok, Sh_Warn, Sp_Add, Sp_Private, Sp_Space, Tab_Loading, Tab_Pinned, Tab_Sound, Tab_Tab, Bar_Go, Bar_Home, Bar_Menu, Bar_Star,
}

@(rodata) ICON_SVG := [Icon]string{
	.Back = #load("../resources/ui-icons/back.svg", string),
	.Forward = #load("../resources/ui-icons/forward.svg", string),
	.Reload = #load("../resources/ui-icons/reload.svg", string),
	.Stop = #load("../resources/ui-icons/stop.svg", string),
	.Plus = #load("../resources/ui-icons/plus.svg", string),
	.Close = #load("../resources/ui-icons/close.svg", string),
	.Shield = #load("../resources/ui-icons/shield.svg", string),
	.Shield_On = #load("../resources/ui-icons/shield_on.svg", string),
	.Shield_Off = #load("../resources/ui-icons/shield_off.svg", string),
	.Download = #load("../resources/ui-icons/download.svg", string),
	.Layers = #load("../resources/ui-icons/layers.svg", string),
	.Search = #load("../resources/ui-icons/search.svg", string),
	.Sparkle = #load("../resources/ui-icons/sparkle.svg", string),
	.Globe = #load("../resources/ui-icons/globe.svg", string),
	.Warn = #load("../resources/ui-icons/warn.svg", string),
	.Mask = #load("../resources/ui-icons/mask.svg", string),
	.History = #load("../resources/ui-icons/history.svg", string),
	.Link = #load("../resources/ui-icons/link.svg", string),
	.Tab = #load("../resources/ui-icons/tab.svg", string),
	.Copy = #load("../resources/ui-icons/copy.svg", string),
	.Image = #load("../resources/ui-icons/image.svg", string),
	.Cut = #load("../resources/ui-icons/cut.svg", string),
	.Paste = #load("../resources/ui-icons/paste.svg", string),
	.Select_All = #load("../resources/ui-icons/select_all.svg", string),
	.Check = #load("../resources/ui-icons/check.svg", string),
	.Folder = #load("../resources/ui-icons/folder.svg", string),
	.Trash = #load("../resources/ui-icons/trash.svg", string),
	.Up = #load("../resources/ui-icons/up.svg", string),
	.Down = #load("../resources/ui-icons/down.svg", string),
	.Min = #load("../resources/ui-icons/min.svg", string),
	.Max = #load("../resources/ui-icons/max.svg", string),
	.Restore = #load("../resources/ui-icons/restore.svg", string),
	.Open = #load("../resources/ui-icons/open.svg", string),
	.Pin = #load("../resources/ui-icons/pin.svg", string),
	.Speaker = #load("../resources/ui-icons/speaker.svg", string),
	.Speaker_Off = #load("../resources/ui-icons/speaker_off.svg", string),
	.Reader = #load("../resources/ui-icons/reader.svg", string),
	.Split = #load("../resources/ui-icons/split.svg", string),
	.Compact = #load("../resources/ui-icons/compact.svg", string),
	.Expand = #load("../resources/ui-icons/expand.svg", string),
	.Command = #load("../resources/ui-icons/command.svg", string),
	.Eye = #load("../resources/ui-icons/eye.svg", string),
	.Grid = #load("../resources/ui-icons/grid.svg", string),
	.Lock = #load("../resources/ui-icons/lock.svg", string),
	.Play = #load("../resources/ui-icons/play.svg", string),
	.Mic = #load("../resources/ui-icons/mic.svg", string),
	.Send = #load("../resources/ui-icons/send.svg", string),
	.Chat = #load("../resources/ui-icons/chat.svg", string),
	.Playlist = #load("../resources/ui-icons/playlist.svg", string),
	.Bookmark = #load("../resources/ui-icons/bookmark.svg", string),
	.Settings = #load("../resources/ui-icons/settings.svg", string),
	.Bolt = #load("../resources/ui-icons/bolt.svg", string),
	.Dot = #load("../resources/ui-icons/dot.svg", string),
	.Cat_Ai = #load("../resources/ui-icons/c_ai.svg", string),
	.Cat_Chat = #load("../resources/ui-icons/c_chat.svg", string),
	.Cat_Cloud = #load("../resources/ui-icons/c_cloud.svg", string),
	.Cat_Design = #load("../resources/ui-icons/c_design.svg", string),
	.Cat_Dev = #load("../resources/ui-icons/c_dev.svg", string),
	.Cat_Docs = #load("../resources/ui-icons/c_docs.svg", string),
	.Cat_Finance = #load("../resources/ui-icons/c_finance.svg", string),
	.Cat_Food = #load("../resources/ui-icons/c_food.svg", string),
	.Cat_Forum = #load("../resources/ui-icons/c_forum.svg", string),
	.Cat_Games = #load("../resources/ui-icons/c_games.svg", string),
	.Cat_General = #load("../resources/ui-icons/c_general.svg", string),
	.Cat_Gov = #load("../resources/ui-icons/c_gov.svg", string),
	.Cat_Health = #load("../resources/ui-icons/c_health.svg", string),
	.Cat_Learn = #load("../resources/ui-icons/c_learn.svg", string),
	.Cat_Mail = #load("../resources/ui-icons/c_mail.svg", string),
	.Cat_Maps = #load("../resources/ui-icons/c_maps.svg", string),
	.Cat_Music = #load("../resources/ui-icons/c_music.svg", string),
	.Cat_News = #load("../resources/ui-icons/c_news.svg", string),
	.Cat_Reference = #load("../resources/ui-icons/c_reference.svg", string),
	.Cat_Search = #load("../resources/ui-icons/c_search.svg", string),
	.Cat_Shop = #load("../resources/ui-icons/c_shop.svg", string),
	.Cat_Social = #load("../resources/ui-icons/c_social.svg", string),
	.Cat_Sports = #load("../resources/ui-icons/c_sports.svg", string),
	.Cat_Tools = #load("../resources/ui-icons/c_tools.svg", string),
	.Cat_Travel = #load("../resources/ui-icons/c_travel.svg", string),
	.Cat_Video = #load("../resources/ui-icons/c_video.svg", string),
	.Cat_Work = #load("../resources/ui-icons/c_work.svg", string),
	.Dl_Active = #load("../resources/ui-icons/d_active.svg", string),
	.Dl_Done = #load("../resources/ui-icons/d_done.svg", string),
	.Dl_Folder = #load("../resources/ui-icons/d_folder.svg", string),
	.Grp_About = #load("../resources/ui-icons/g_about.svg", string),
	.Grp_Accessibility = #load("../resources/ui-icons/g_accessibility.svg", string),
	.Grp_Advanced = #load("../resources/ui-icons/g_advanced.svg", string),
	.Grp_Appearance = #load("../resources/ui-icons/g_appearance.svg", string),
	.Grp_Downloads = #load("../resources/ui-icons/g_downloads.svg", string),
	.Grp_General = #load("../resources/ui-icons/g_general.svg", string),
	.Grp_Languages = #load("../resources/ui-icons/g_languages.svg", string),
	.Grp_Performance = #load("../resources/ui-icons/g_performance.svg", string),
	.Grp_Privacy = #load("../resources/ui-icons/g_privacy.svg", string),
	.Grp_Shortcuts = #load("../resources/ui-icons/g_shortcuts.svg", string),
	.Grp_Sites = #load("../resources/ui-icons/g_sites.svg", string),
	.Sh_Block = #load("../resources/ui-icons/h_block.svg", string),
	.Sh_Ok = #load("../resources/ui-icons/h_ok.svg", string),
	.Sh_Warn = #load("../resources/ui-icons/h_warn.svg", string),
	.Sp_Add = #load("../resources/ui-icons/s_add.svg", string),
	.Sp_Private = #load("../resources/ui-icons/s_private.svg", string),
	.Sp_Space = #load("../resources/ui-icons/s_space.svg", string),
	.Tab_Loading = #load("../resources/ui-icons/t_loading.svg", string),
	.Tab_Pinned = #load("../resources/ui-icons/t_pinned.svg", string),
	.Tab_Sound = #load("../resources/ui-icons/t_sound.svg", string),
	.Tab_Tab = #load("../resources/ui-icons/t_tab.svg", string),
	.Bar_Go = #load("../resources/ui-icons/tb_go.svg", string),
	.Bar_Home = #load("../resources/ui-icons/tb_home.svg", string),
	.Bar_Menu = #load("../resources/ui-icons/tb_menu.svg", string),
	.Bar_Star = #load("../resources/ui-icons/tb_star.svg", string),
}

/// a container's icon: a dot in its colour (Mask for private tabs)
container_icon :: proc(name: string) -> Icon {
	return name == "private" ? .Mask : .Dot
}

Icon_Key :: struct {
	icon: Icon,
	px:   u16, // device pixels × 4
}

@(private="file") icon_slot :: proc(ic: Icon, px: f32) -> (Atlas_Slot, bool) {
	key := Icon_Key{ic, u16(px * 4)}
	if s, ok := atlas.icons[key]; ok do return s, true
	sv := svg_parse(ICON_SVG[ic])
	n := i32(math.ceil(px)) + 2
	r := raster_make(int(n), int(n))
	k := px / max(sv.view.z, 1)
	off := [2]f32{1, 1} - sv.view.xy * k
	for sh in sv.shapes {
		p := path_parse(sh.d, k)
		if sh.fill do raster_fill(&r, p, k, off)
		// a stroke never thinner than a pixel
		if sh.stroke do raster_stroke(&r, p, k, off, max(sh.width * k, 1.1))
	}
	cov := make([]u8, int(n * n), context.temp_allocator)
	raster_coverage(&r, cov)
	x, y, ok := atlas_place(n, n)
	if !ok {
		atlas_clear()
		x, y, ok = atlas_place(n, n)
		if !ok do return {}, false
	}
	atlas_upload(x, y, n, n, cov)
	s := Atlas_Slot{x = x, y = y, w = n, h = n, ox = -1, oy = -1}
	atlas.icons[key] = s
	return s, true
}

/// an icon in a size × size square at (x, y), logical pixels
draw_icon :: proc(ic: Icon, x, y, size: f32, color: [4]f32) {
	if .Icons in glass.old do return
	sc := rnd.scale
	px := math.round(size * sc)
	slot, ok := icon_slot(ic, px)
	if !ok do return
	x0 := math.round(x * sc) + slot.ox
	y0 := math.round(y * sc) + slot.oy
	inv := 1 / f32(atlas.size)
	verts := [24]f32{}
	x1, y1 := x0 + f32(slot.w), y0 + f32(slot.h)
	u0, v0 := f32(slot.x) * inv, f32(slot.y) * inv
	u1, v1 := f32(slot.x + slot.w) * inv, f32(slot.y + slot.h) * inv
	verts = {x0, y0, u0, v0, x1, y0, u1, v0, x0, y1, u0, v1, x1, y0, u1, v0, x1, y1, u1, v1, x0, y1, u0, v1}
	p := &atlas.prog
	gl.UseProgram(p.id)
	gl.BindVertexArray(atlas.vao)
	gl.BindBuffer(gl.ARRAY_BUFFER, atlas.vbo)
	gl.BufferData(gl.ARRAY_BUFFER, size_of(verts), &verts[0], gl.STREAM_DRAW)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, atlas.tex)
	gl.Uniform1i(loc(p, "u_atlas"), 0)
	gl.Uniform2f(loc(p, "u_screen"), f32(rnd.sw), f32(rnd.sh))
	c := premul(color)
	gl.Uniform4f(loc(p, "u_color"), c.r, c.g, c.b, c.a)
	gl.DrawArrays(gl.TRIANGLES, 0, 6)
	gl.BindVertexArray(rnd.vao)
}

/// the mark of a site's category (sites.txt): the tile's picture in the Go box and the tab list
category_icon :: proc(category: string) -> Icon {
	switch category {
	case "dev": return .Cat_Dev
	case "tools": return .Cat_Tools
	case "learn": return .Cat_Learn
	case "news": return .Cat_News
	case "work": return .Cat_Work
	case "finance": return .Cat_Finance
	case "shop": return .Cat_Shop
	case "cloud": return .Cat_Cloud
	case "video": return .Cat_Video
	case "reference": return .Cat_Reference
	case "social": return .Cat_Social
	case "design": return .Cat_Design
	case "travel": return .Cat_Travel
	case "sports": return .Cat_Sports
	case "ai": return .Cat_Ai
	case "music": return .Cat_Music
	case "games": return .Cat_Games
	case "food": return .Cat_Food
	case "search": return .Cat_Search
	case "maps": return .Cat_Maps
	case "mail": return .Cat_Mail
	case "chat": return .Cat_Chat
	case "health": return .Cat_Health
	case "gov": return .Cat_Gov
	case "docs": return .Cat_Docs
	case "forum": return .Cat_Forum
	}
	return .Cat_General
}
