// Iris's settings, drawn in the grid like the rest: every option a browser has,
// in groups, searchable (type to filter), each row two cells high: its name and
// its value, and under the name what it does or why it cannot be changed yet.
//
// An option is either wired (it acts now: a Shields level, the search engine,
// the glass, the theme...) or it waits for the engine (the page engine's own
// options: cookies, permissions, languages...). Those that wait are shown
// disabled with the reason, never as a toggle that does nothing. The engine's
// options are applied through options.odin's engine_apply_options when that file
// is in the build; until then ENGINE_APPLIES says no for each of them.
//
// What is kept is in ui-options.json beside settings.json (store.odin's
// folder): only what this screen adds; the options Iris had before (Shields,
// https first, clear on exit, the palette) stay where they were.
package iris

import "core:fmt"
import "core:strings"
import "core:testing"
import plat "../plat"

// ---------------------------------------------------------------- what is kept

Ui_Options :: struct {
	/// "restore" (the default), "new_tab", "homepage"
	startup:       string,
	homepage:      string,
	/// google (the default), duckduckgo, bing, brave, kagi, startpage, ecosia, custom
	search:        string,
	/// an address with %s where the words go
	search_custom: string,
	/// off, low (the default), full
	glass:         string,
	/// system (the default), on, off
	motion:        string,
	/// narrow, normal (the default), wide
	side_width:    string,
}

ui_opt: Ui_Options

ui_options_load :: proc() {
	if o, ok := load_json(Ui_Options, "ui-options.json"); ok do ui_opt = o
	glass_set_mode(glass_mode_by_name(ui_opt.glass))
	apply_motion()
}

ui_options_save :: proc() {
	save_json("ui-options.json", ui_opt)
}

@(private="file") set_opt :: proc(s: ^string, v: string) {
	if s^ != v {
		delete(s^)
		s^ = strings.clone(v)
	}
	ui_options_save()
}

@(private="file") or_default :: proc(s, d: string) -> string { return len(s) > 0 ? s : d }

// ---------------------------------------------------------------- search engines

Engine_Def :: struct { id, name, url: string }

@(rodata) ENGINES := [?]Engine_Def{
	{"google", "Google", ""}, // search.odin's own address
	{"duckduckgo", "DuckDuckGo", "https://duckduckgo.com/?q=%s"},
	{"bing", "Bing", "https://www.bing.com/search?q=%s"},
	{"brave", "Brave Search", "https://search.brave.com/search?q=%s"},
	{"kagi", "Kagi", "https://kagi.com/search?q=%s"},
	{"startpage", "Startpage", "https://www.startpage.com/do/search?q=%s"},
	{"ecosia", "Ecosia", "https://www.ecosia.org/search?q=%s"},
	{"custom", "Custom", ""},
}

engine_search_name :: proc() -> string {
	id := or_default(ui_opt.search, "google")
	for e in ENGINES do if e.id == id do return e.name
	return "Google"
}

/// the address of a search for q with the engine chosen; "" for Google (the
/// caller keeps its own form, which Iris reads back)
engine_search_template :: proc() -> string {
	id := or_default(ui_opt.search, "google")
	if id == "custom" {
		t := strings.trim_space(ui_opt.search_custom)
		if strings.contains(t, "%s") && (strings.has_prefix(t, "https://") || strings.has_prefix(t, "http://")) do return t
		return ""
	}
	for e in ENGINES do if e.id == id do return e.url
	return ""
}

search_with_template :: proc(tmpl, q: string, allocator := context.allocator) -> string {
	esc := escape(strings.trim_space(q), context.temp_allocator)
	return strings.concatenate({tmpl[:strings.index(tmpl, "%s")], esc, tmpl[strings.index(tmpl, "%s") + 2:]}, allocator)
}

/// the address of a search for q: Google's by default, or the engine chosen in the settings
engine_search_url :: proc(q: string, allocator := context.allocator) -> string {
	if t := engine_search_template(); len(t) > 0 do return search_with_template(t, q, allocator)
	return strings.concatenate({GOOGLE, "&q=", escape(strings.trim_space(q), context.temp_allocator)}, allocator)
}

// ---------------------------------------------------------------- the options

Group :: enum u8 { General, Appearance, Privacy, Sites, Downloads, Languages, Performance, Accessibility, Shortcuts, Advanced, About }

@(rodata) GROUP_NAMES := [Group]string{.General = "GENERAL", .Appearance = "APPEARANCE", .Privacy = "PRIVACY", .Sites = "SITES", .Downloads = "DOWNLOADS", .Languages = "LANGUAGES", .Performance = "PERFORMANCE", .Accessibility = "ACCESSIBILITY", .Shortcuts = "SHORTCUTS", .Advanced = "ADVANCED", .About = "ABOUT"}

@(rodata) GROUP_ICONS := [Group]Icon{.General = .Grp_General, .Appearance = .Grp_Appearance, .Privacy = .Grp_Privacy, .Sites = .Grp_Sites, .Downloads = .Grp_Downloads, .Languages = .Grp_Languages, .Performance = .Grp_Performance, .Accessibility = .Grp_Accessibility, .Shortcuts = .Grp_Shortcuts, .Advanced = .Grp_Advanced, .About = .Grp_About}

Opt_Kind :: enum u8 { Toggle, Choice, Text, Action, Info }

/// whether an option acts now
Support :: enum u8 {
	Wired, // it does something now
	Engine, // the page engine's own option: waits for engine_apply_options
	Later, // Iris itself does not do this (yet); the reason says why
}

Opt :: enum u16 {
	Startup, Homepage, Search_Engine, Search_Custom, Default_Browser,
	Palette, Glass, Density, Font_Size, Reduce_Motion, Side_Side, Side_Width, Zoom_In, Zoom_Out, Zoom_Reset, Compact,
	Shields, Shield_Level, Third_Party_Cookies, Https_Only, Dnt, Gpc, Clear_On_Exit, Clear_Now, Safe_Browsing,
	Site_Autoplay, Site_Notifications, Site_Camera, Site_Microphone, Site_Location, Site_Popups,
	Dl_Folder, Dl_Open, Dl_Ask,
	Lang_Ui, Spellcheck, Accept_Language,
	Perf_Freeze, Perf_Discard, Perf_Accel, Perf_Memory, Light_Video,
	Acc_Min_Font, Acc_Caret, Acc_Force_Dark, Acc_Text_Zoom,
	Adv_Devtools, Adv_User_Agent, Adv_Flags, Adv_Engine, Adv_Update, Adv_Sandbox,
	About_Version, About_License, About_Privacy,
}

Opt_Def :: struct {
	group:   Group,
	kind:    Opt_Kind,
	label:   string,
	hint:    string,
	words:   string, // what else finds it when you type
	support: Support,
	reason:  string, // why it is not wired
}

ENGINE_WAITS :: "The page engine has no switch for this in this build yet."

@(rodata) OPTS := [Opt]Opt_Def{
	.Startup = {.General, .Choice, "On start", "What Iris opens when it starts.", "startup restore new tab homepage session", .Wired, ""},
	.Homepage = {.General, .Text, "Homepage", "The page the start choice \"homepage\" opens.", "home page start", .Wired, ""},
	.Search_Engine = {.General, .Choice, "Search engine", "Where words that name no site are searched.", "default search google duckduckgo bing brave kagi", .Wired, ""},
	.Search_Custom = {.General, .Text, "Custom search address", "An address with %s where the words go.", "search engine url", .Wired, ""},
	.Default_Browser = {.General, .Action, "Default browser", "Make Iris the browser links open in.", "default web browser xdg", .Wired, ""},
	.Palette = {.Appearance, .Choice, "Theme", "The colour of the sheet: eight themes, all light.", "color colour palette theme dawn mist mint citrus lilac sand sky peach", .Wired, ""},
	.Glass = {.Appearance, .Choice, "Glass", "Panels over the page: off is a flat tint, low blurs a little, full blurs more.", "blur translucent transparency", .Wired, ""},
	.Density = {.Appearance, .Choice, "Density", "How close the rows of the lists are.", "compact roomy spacing", .Later, "The grid's cells follow the window's size; rows have one height."},
	.Font_Size = {.Appearance, .Choice, "Font size", "The size of Iris's own letters.", "text size", .Later, "Iris's letters are one cell each; the cell grows with the window."},
	.Reduce_Motion = {.Appearance, .Choice, "Reduce motion", "System follows the desktop's animation setting.", "animation animations motion", .Wired, ""},
	.Side_Side = {.Appearance, .Choice, "Sidebar side", "Which edge the tabs sit on.", "left right tabs vertical", .Later, "The tabs stay at the left in this build."},
	.Side_Width = {.Appearance, .Choice, "Sidebar width", "How wide the tab list is when the window is wide.", "tabs vertical width", .Wired, ""},
	.Zoom_In = {.Appearance, .Action, "Page zoom in", "Make the page in front larger.", "zoom magnify bigger", .Wired, ""},
	.Zoom_Out = {.Appearance, .Action, "Page zoom out", "Make the page in front smaller.", "zoom smaller", .Wired, ""},
	.Zoom_Reset = {.Appearance, .Action, "Page zoom reset", "Back to 100%.", "zoom 100", .Wired, ""},
	.Compact = {.Appearance, .Toggle, "Compact mode", "Hide the bars until the pointer reaches the top edge.", "hide bars", .Wired, ""},
	.Shields = {.Privacy, .Toggle, "Shields", "Stop ads and trackers inside the engine, before a request leaves.", "ads trackers block adblock", .Wired, ""},
	.Shield_Level = {.Privacy, .Choice, "Shields level", "How hard Shields block.", "moderate aggressive ultra", .Wired, ""},
	.Third_Party_Cookies = {.Privacy, .Choice, "Third-party cookies", "Cookies set by sites other than the one you are on.", "cookies cross site tracking", .Engine, ENGINE_WAITS},
	.Https_Only = {.Privacy, .Toggle, "HTTPS first", "Try http addresses over https first.", "https secure upgrade tls", .Wired, ""},
	.Dnt = {.Privacy, .Toggle, "Do Not Track", "Send the DNT header.", "dnt do not track header", .Engine, ENGINE_WAITS},
	.Gpc = {.Privacy, .Toggle, "Global Privacy Control", "Tell sites not to sell or share your data.", "gpc opt out", .Engine, ENGINE_WAITS},
	.Clear_On_Exit = {.Privacy, .Toggle, "Clear data on exit", "When Iris closes, history, cookies, site data and tabs go.", "forget exit close history cookies", .Wired, ""},
	.Clear_Now = {.Privacy, .Action, "Clear Iris's records now", "The privacy report's numbers and the list of closed tabs. Cookies and site data are the engine's.", "delete erase clear history", .Wired, ""},
	.Safe_Browsing = {.Privacy, .Toggle, "Safe browsing", "Warn about pages known to be harmful.", "phishing malware warning", .Engine, ENGINE_WAITS},
	.Site_Autoplay = {.Sites, .Choice, "Autoplay", "Whether pages may start sound on their own.", "sound video media play", .Engine, ENGINE_WAITS},
	.Site_Notifications = {.Sites, .Choice, "Notifications", "Whether sites may ask to show notifications.", "alerts push", .Engine, ENGINE_WAITS},
	.Site_Camera = {.Sites, .Choice, "Camera", "Whether sites may ask for the camera.", "webcam video capture", .Engine, ENGINE_WAITS},
	.Site_Microphone = {.Sites, .Choice, "Microphone", "Whether sites may ask for the microphone.", "mic audio capture", .Engine, ENGINE_WAITS},
	.Site_Location = {.Sites, .Choice, "Location", "Whether sites may ask where you are.", "geolocation gps", .Engine, ENGINE_WAITS},
	.Site_Popups = {.Sites, .Info, "Pop-ups", "Blocked unless you click a link or button first. Iris decides this itself.", "popup windows block", .Wired, ""},
	.Dl_Folder = {.Downloads, .Info, "Downloads folder", "Where files go.", "download directory save location", .Wired, ""},
	.Dl_Open = {.Downloads, .Action, "Open the downloads folder", "Show it in your files.", "files folder", .Wired, ""},
	.Dl_Ask = {.Downloads, .Toggle, "Ask where to save each file", "Choose a place for every download.", "save as prompt", .Engine, ENGINE_WAITS},
	.Lang_Ui = {.Languages, .Choice, "Iris's language", "The words of Iris's own screens.", "interface locale translation", .Later, "Iris's screens are in English only."},
	.Spellcheck = {.Languages, .Toggle, "Spell check", "Underline misspelled words in text fields.", "spelling dictionary typo", .Engine, ENGINE_WAITS},
	.Accept_Language = {.Languages, .Text, "Languages sent to sites", "The Accept-Language header.", "accept language header locale", .Engine, ENGINE_WAITS},
	.Perf_Freeze = {.Performance, .Info, "Background tabs", "Every tab stays awake: Iris has no sleeping or discarding of tabs.", "freeze discard sleep suspend memory saver", .Wired, ""},
	.Perf_Discard = {.Performance, .Choice, "Discard tabs after", "Free the memory of tabs you have not used.", "unload sleep", .Later, "Iris keeps every tab awake by design."},
	.Perf_Accel = {.Performance, .Info, "Hardware acceleration", "How Iris's own window is drawn.", "gpu software llvmpipe renderer", .Wired, ""},
	.Perf_Memory = {.Performance, .Toggle, "Memory saver", "Let the engine free memory of idle pages.", "ram", .Engine, ENGINE_WAITS},
	.Light_Video = {.Performance, .Toggle, "Light video", "YouTube sends H.264 instead of VP9 or AV1: much lighter on the processor.", "youtube h264 codec battery", .Wired, ""},
	.Acc_Min_Font = {.Accessibility, .Choice, "Minimum font size", "No text on a page smaller than this.", "small text", .Engine, ENGINE_WAITS},
	.Acc_Caret = {.Accessibility, .Toggle, "Caret browsing", "Move through pages with a cursor of text.", "keyboard navigation", .Engine, ENGINE_WAITS},
	.Acc_Force_Dark = {.Accessibility, .Toggle, "Force dark pages", "Darken pages that have no dark style.", "night dark mode", .Engine, ENGINE_WAITS},
	.Acc_Text_Zoom = {.Accessibility, .Info, "Text zoom", "Ctrl + and Ctrl - resize the page in front; Ctrl 0 resets it.", "zoom magnify", .Wired, ""},
	.Adv_Devtools = {.Advanced, .Toggle, "Developer tools", "Inspect pages.", "inspector console devtools", .Engine, ENGINE_WAITS},
	.Adv_User_Agent = {.Advanced, .Text, "User agent", "What the engine says it is.", "ua header", .Engine, ENGINE_WAITS},
	.Adv_Flags = {.Advanced, .Info, "Flags", "Iris reads IRIS_REDUCE_MOTION, IRIS_SOFT_FPS, IRIS_NO_UPDATE_CHECK, IRIS_MODEL.", "environment variables experiments", .Wired, ""},
	.Adv_Engine = {.Advanced, .Info, "Engine", "The page engine in use.", "version firefox chromium gecko", .Wired, ""},
	.Adv_Update = {.Advanced, .Action, "Check for updates", "Ask GitHub for the newest release (the only thing Iris asks the network for by itself).", "upgrade release", .Wired, ""},
	.Adv_Sandbox = {.Advanced, .Info, "Sandbox", "Pages run in the engine's content sandbox; sites you do not trust run in a throwaway world.", "security isolation", .Wired, ""},
	.About_Version = {.About, .Info, "Iris", "A browser you talk to.", "version build", .Wired, ""},
	.About_License = {.About, .Info, "License", "GPL 3.0. The source is open.", "gpl source code", .Wired, ""},
	.About_Privacy = {.About, .Info, "Privacy", "No account, no telemetry. See PRIVACY.md.", "telemetry data", .Wired, ""},
}

/// the engine's options Iris can apply now: none until options.odin is in the build
ENGINE_APPLIES :: false

/// the shortcuts, listed (not rebindable yet)
@(rodata) SHORTCUTS := [?][2]string{
	{"Ctrl+L, Ctrl+K, F6", "Go to a site by its name"}, {"Ctrl+T", "New tab"}, {"Ctrl+Shift+T", "Reopen a closed tab"}, {"Ctrl+W", "Close the tab"},
	{"Ctrl+Tab, Ctrl+PgDn", "Next tab"}, {"Ctrl+Shift+Tab, Ctrl+PgUp", "Previous tab"}, {"Ctrl+1 to 9", "Tab by number (9 is the last)"},
	{"Alt+1 to 9", "Space by number"}, {"Alt+Left, Alt+Right", "Back, forward"}, {"Ctrl+R, F5", "Reload"}, {"Ctrl+F", "Find in the page"},
	{"Ctrl+Plus, Ctrl+Minus, Ctrl+0", "Zoom"}, {"Ctrl+N, Ctrl+Shift+N", "New window space, private"}, {"Ctrl+Shift+S", "Split view"},
	{"Ctrl+Shift+C", "Compact mode"}, {"Ctrl+M", "Mute the tab"}, {"Ctrl+J", "Downloads"}, {"Ctrl+Comma", "These settings"}, {"F11", "Full screen"}, {"Ctrl+Q", "Quit"},
}

// ---------------------------------------------------------------- the screen's state

Set_Op :: enum u8 { Row, Group, Close, Step, Open }

sx: struct {
	open:    bool,
	search:  Line,
	edit:    Line,
	editing: Maybe(Opt),
	group:   Group,
	sel:     int,
	t0:      f64,
	rows:    int, // how many rows were drawn (the keys wrap)
}

@(private="file") SX_ID :: u64(0x5E_0000_0001)

settings_open :: proc() {
	if go.open do go_close()
	close_panel()
	sx.open = true
	line_set(&sx.search, "")
	sx.editing = nil
	sx.sel = 0
	focus_field(.Settings)
	chrome_push()
}

settings_close :: proc() {
	if !sx.open do return
	sx.open = false
	sx.editing = nil
	glass_enter(SX_ID, false)
	if ui.focus == .Settings do ui.focus = .None
	chrome_set_focus(false)
	chrome_push()
}

// ---------------------------------------------------------------- rows

Row :: struct {
	opt:      Opt,
	dyn:      int, // >= 0: a row of a list that is not an option (a site, a shortcut)
	label:    string,
	value:    string,
	hint:     string,
	kind:     Opt_Kind,
	enabled:  bool,
	group:    Group,
}

@(private="file") on_off :: proc(b: bool) -> string { return b ? "ON" : "OFF" }

@(private="file") side_width_cols :: proc() -> int {
	switch ui_opt.side_width {
	case "narrow": return 22
	case "wide": return 32
	}
	return SIDE_WIDE
}

/// the width of the expanded tab list, from the setting (sidebar.odin asks)
side_wide_cols :: proc() -> int { return side_width_cols() }

@(private="file") Choices :: struct { opt: Opt, list: []string }

@(rodata) STARTUP_CHOICES := [?]string{"restore", "new_tab", "homepage"}
@(rodata) GLASS_CHOICES := [?]string{"off", "low", "full"}
@(rodata) MOTION_CHOICES := [?]string{"system", "on", "off"}
@(rodata) WIDTH_CHOICES := [?]string{"narrow", "normal", "wide"}

@(private="file") choice_list :: proc(o: Opt) -> []string {
	#partial switch o {
	case .Startup: return STARTUP_CHOICES[:]
	case .Search_Engine:
		out := make([dynamic]string, context.temp_allocator)
		for e in ENGINES do append(&out, e.id)
		return out[:]
	case .Palette:
		out := make([dynamic]string, context.temp_allocator)
		for n in Palette_Name do append(&out, THEMES[n].name)
		return out[:]
	case .Glass: return GLASS_CHOICES[:]
	case .Reduce_Motion: return MOTION_CHOICES[:]
	case .Side_Width: return WIDTH_CHOICES[:]
	case .Shield_Level:
		out := make([dynamic]string, context.temp_allocator)
		for l in Level do append(&out, level_title(l))
		return out[:]
	}
	return nil
}

@(private="file") choice_now :: proc(o: Opt) -> string {
	#partial switch o {
	case .Startup: return or_default(ui_opt.startup, "restore")
	case .Search_Engine: return or_default(ui_opt.search, "google")
	case .Palette:
		n, _ := palette_by_name(settings().palette)
		return THEMES[n].name
	case .Glass: return GLASS_MODE_NAMES[glass.mode]
	case .Reduce_Motion: return or_default(ui_opt.motion, "system")
	case .Side_Width: return or_default(ui_opt.side_width, "normal")
	case .Shield_Level: return level_title(settings().shieldLevel)
	}
	return ""
}

@(private="file") value_of :: proc(o: Opt) -> string {
	d := OPTS[o]
	s := settings()
	#partial switch o {
	case .Homepage: return or_default(ui_opt.homepage, "(none)")
	case .Search_Custom: return or_default(ui_opt.search_custom, "(none)")
	case .Compact: return on_off(s.compact)
	case .Shields: return on_off(s.shields)
	case .Https_Only: return on_off(s.httpsOnly)
	case .Clear_On_Exit: return on_off(s.clearOnExit)
	case .Light_Video: return on_off(s.lightVideo)
	case .Dl_Folder: return downloads_dir()
	case .Perf_Accel: return rnd_software ? "software (no GPU)" : (len(rnd_renderer) > 0 ? rnd_renderer : "GPU")
	case .Adv_Engine: return fmt.tprintf("%s, Iris %s", engine_name(), BUILD_VERSION)
	case .About_Version: return BUILD_VERSION
	case .Site_Popups: return "blocked"
	case .Perf_Freeze: return "awake"
	case .Acc_Text_Zoom:
		if t := b.current; t != nil do return fmt.tprintf("%d%%", int(t.zoom * 100 + 0.5))
		return "100%"
	case .Adv_Sandbox: return "on"
	case .About_License: return "GPL 3.0"
	case .About_Privacy: return "none sent"
	case .Adv_Flags: return "environment"
	}
	if d.kind == .Choice && d.support == .Wired do return choice_now(o)
	if d.support != .Wired {
		switch d.kind {
		case .Toggle: return "OFF"
		case .Choice: return "default"
		case .Text, .Action, .Info: return ""
		}
	}
	return ""
}

/// the text of a name, its group and what else finds it, as a filter reads it
@(private="file") haystack :: proc(d: Opt_Def) -> string {
	return strings.to_lower(strings.concatenate({d.label, " ", GROUP_NAMES[d.group], " ", d.words, " ", d.hint}, context.temp_allocator), context.temp_allocator)
}

/// every word typed is somewhere in the text (case does not matter)
filter_matches :: proc(filter, text: string) -> bool {
	f := strings.to_lower(filter, context.temp_allocator)
	h := strings.to_lower(text, context.temp_allocator)
	for w in strings.fields_iterator(&f) do if !strings.contains(h, w) do return false
	return true
}

/// the rows to show: the chosen group, or every row that has all the words typed
settings_rows :: proc() -> []Row {
	out := make([dynamic]Row, context.temp_allocator)
	filter := strings.trim_space(line_string(&sx.search))
	searching := len(filter) > 0
	s := settings()
	add :: proc(out: ^[dynamic]Row, o: Opt) {
		d := OPTS[o]
		append(out, Row{opt = o, dyn = -1, label = d.label, value = value_of(o), hint = d.hint, kind = d.kind, enabled = d.support == .Wired || (d.support == .Engine && ENGINE_APPLIES), group = d.group})
	}
	for o in Opt {
		d := OPTS[o]
		if searching ? !filter_matches(filter, haystack(d)) : d.group != sx.group do continue
		add(&out, o)
		// the lists that belong under an option
		if o == .Site_Popups && !searching {
			for site, i in s.shieldsOff {
				append(&out, Row{dyn = i, label = fmt.tprintf("Shields are off on %s", site), value = "TURN ON", hint = "A site you turned Shields off for.", kind = .Action, enabled = true, group = .Sites})
			}
			if len(s.shieldsOff) == 0 do append(&out, Row{dyn = -1, label = "Per-site permissions", value = "", hint = "Camera, microphone, location and notifications per site: " + ENGINE_WAITS, kind = .Info, enabled = false, group = .Sites})
		}
	}
	if (!searching && sx.group == .Shortcuts) || searching {
		for sc, i in SHORTCUTS {
			if searching && !filter_matches(filter, strings.concatenate({sc[0], " ", sc[1], " shortcuts keys"}, context.temp_allocator)) do continue
			append(&out, Row{dyn = 1000 + i, label = sc[1], value = sc[0], hint = "", kind = .Info, enabled = true, group = .Shortcuts})
		}
	}
	return out[:]
}

// ---------------------------------------------------------------- doing what a row says

@(private="file") cycle :: proc(list: []string, now: string, dir: int) -> string {
	if len(list) == 0 do return now
	at := 0
	for v, i in list do if v == now do at = i
	return list[(at + dir + len(list)) % len(list)]
}

@(private="file") apply_motion :: proc() {
	switch ui_opt.motion {
	case "on": theme.reduce_motion, theme.fixed_motion = true, true
	case "off": theme.reduce_motion, theme.fixed_motion = false, true
	}
}

/// a value changed by a step (dir -1 or 1) or a click (dir 1)
settings_step :: proc(o: Opt, dir: int) {
	s := settings()
	d := OPTS[o]
	if d.support != .Wired && !(d.support == .Engine && ENGINE_APPLIES) do return
	#partial switch o {
	case .Startup: set_opt(&ui_opt.startup, cycle(choice_list(o), choice_now(o), dir))
	case .Search_Engine: set_opt(&ui_opt.search, cycle(choice_list(o), choice_now(o), dir))
	case .Palette:
		n, _ := palette_by_name(cycle(choice_list(o), choice_now(o), dir))
		s.palette = THEMES[n].name
		settings_save()
		palette_apply()
		engine_theme_changed()
	case .Glass:
		v := cycle(choice_list(o), choice_now(o), dir)
		set_opt(&ui_opt.glass, v)
		glass_set_mode(glass_mode_by_name(v))
	case .Reduce_Motion:
		set_opt(&ui_opt.motion, cycle(choice_list(o), choice_now(o), dir))
		apply_motion()
	case .Side_Width:
		set_opt(&ui_opt.side_width, cycle(choice_list(o), choice_now(o), dir))
		browser_layout()
	case .Shield_Level:
		l := Level((int(s.shieldLevel) + dir + len(Level)) % len(Level))
		act({op = .Level, n = int(l)})
	case .Compact: compact_toggle()
	case .Shields: act({op = .Shield_All})
	case .Https_Only: run_command(.Https, {})
	case .Clear_On_Exit: run_command(.Clear_Exit, {})
	case .Light_Video:
		s.lightVideo = !s.lightVideo
		settings_save()
		browser_toast(s.lightVideo ? "Light video on: pages loaded from now ask for H.264" : "Light video off")
	case .Default_Browser:
		spawn({"xdg-settings", "set", "default-web-browser", strings.concatenate({APP_ID, ".desktop"}, context.temp_allocator)})
		browser_toast("Asked the desktop to make Iris the default browser")
	case .Zoom_In: browser_zoom(1)
	case .Zoom_Out: browser_zoom(-1)
	case .Zoom_Reset: browser_zoom(0)
	case .Clear_Now:
		closed_clear()
		privacy_forget()
		browser_toast("Iris's records are cleared")
	case .Dl_Open: spawn({"xdg-open", downloads_dir()})
	case .Adv_Update:
		s.lastUpdateCheck = 0
		updates_check()
		browser_toast("Looking for a newer release")
	case .Homepage, .Search_Custom:
		sx.editing = o
		cur := o == .Homepage ? ui_opt.homepage : ui_opt.search_custom
		line_set(&sx.edit, cur)
		line_select_all(&sx.edit)
	case .Density, .Font_Size, .Side_Side, .Third_Party_Cookies, .Dnt, .Gpc, .Safe_Browsing, .Site_Autoplay, .Site_Notifications, .Site_Camera,
	     .Site_Microphone, .Site_Location, .Site_Popups, .Dl_Folder, .Dl_Ask, .Lang_Ui, .Spellcheck, .Accept_Language, .Perf_Freeze, .Perf_Discard,
	     .Perf_Accel, .Perf_Memory, .Acc_Min_Font, .Acc_Caret, .Acc_Force_Dark, .Acc_Text_Zoom, .Adv_Devtools, .Adv_User_Agent, .Adv_Flags,
	     .Adv_Engine, .Adv_Sandbox, .About_Version, .About_License, .About_Privacy:
	}
	chrome_push()
}

settings_act :: proc(a: Action) {
	switch Set_Op(a.n) {
	case .Close: settings_close()
	case .Open: settings_open()
	case .Group:
		sx.group = Group(clamp(a.n2, 0, len(Group) - 1))
		sx.sel = 0
		line_set(&sx.search, "")
	case .Row, .Step:
		rows := settings_rows()
		if a.n2 < 0 || a.n2 >= len(rows) do return
		r := rows[a.n2]
		sx.sel = a.n2
		if !r.enabled do return
		dir := Set_Op(a.n) == .Step ? a.s == "-" ? -1 : 1 : 1
		if r.dyn >= 0 && r.dyn < 1000 {
			// a site Shields are off on: on again
			st := settings()
			if r.dyn < len(st.shieldsOff) {
				toggle_site(strings.clone(st.shieldsOff[r.dyn], context.temp_allocator))
				browser_reapply_shields()
			}
		} else if r.dyn < 0 {
			settings_step(r.opt, dir)
		}
	}
	chrome_push()
}

settings_key :: proc(e: plat.Key_Event) {
	if o, ok := sx.editing.?; ok {
		switch line_key(&sx.edit, e) {
		case .Enter:
			v := strings.trim_space(line_string(&sx.edit))
			if o == .Homepage { set_opt(&ui_opt.homepage, v) } else { set_opt(&ui_opt.search_custom, v) }
			sx.editing = nil
		case .Escape: sx.editing = nil
		case .Changed, .Moved, .Ignored:
		}
		chrome_push()
		return
	}
	rows := settings_rows()
	n := len(rows)
	switch e.sym {
	case plat.KEY_Down: if n > 0 do sx.sel = (sx.sel + 1) % n
	case plat.KEY_Up: if n > 0 do sx.sel = (sx.sel - 1 + n) % n
	case plat.KEY_Tab:
		if len(strings.trim_space(line_string(&sx.search))) == 0 {
			sx.group = Group((int(sx.group) + 1) % len(Group))
			sx.sel = 0
		}
	case plat.KEY_ISO_Left_Tab:
		if len(strings.trim_space(line_string(&sx.search))) == 0 {
			sx.group = Group((int(sx.group) + len(Group) - 1) % len(Group))
			sx.sel = 0
		}
	case plat.KEY_Left, plat.KEY_Right:
		if .Ctrl in e.mods || len(line_string(&sx.search)) == 0 {
			if sx.sel < n do settings_act({op = .Set, n = int(Set_Op.Step), n2 = sx.sel, s = e.sym == plat.KEY_Left ? "-" : "+"})
		} else {
			line_key(&sx.search, e)
		}
	case plat.KEY_Return, plat.KEY_KP_Enter:
		if sx.sel < n do settings_act({op = .Set, n = int(Set_Op.Row), n2 = sx.sel})
	case plat.KEY_Escape:
		if len(line_string(&sx.search)) > 0 {
			line_set(&sx.search, "")
			sx.sel = 0
		} else {
			settings_close()
		}
	case:
		if line_key(&sx.search, e) == .Changed do sx.sel = 0
	}
	chrome_push()
}

// ---------------------------------------------------------------- drawing

settings_draw :: proc(W, H, dt: f32) {
	if !sx.open do return
	nc, nr := int(W / CW), int(H / CH)
	if nc < 30 || nr < 12 do return
	x, y, w, h := 2, 2, nc - 4, nr - 4
	k := glass_enter(SX_ID, true)
	y -= slide_cells(k, 2)
	ck_hit(.Scrim, 89, ck_rect(0, 0, nc, nr), {op = .Set, n = int(Set_Op.Close)}, .Default)
	glass_cells(x, y, w, h, SX_ID, k)
	// a screen, not a hint: a white veil over the glass keeps the small ink easy to read over any page
	ck_fill(x + 1, y + 1, w - 2, h - 2, {1, 1, 1, 0.5 * k})
	hit(id(.Panel, 121), ck_rect(x, y, w, h))
	title := " SETTINGS "
	ck_fill(x + 1, y, ck_cells(title) + 2, 1, {tk.paper.r, tk.paper.g, tk.paper.b, 0.9})
	ck_putb(x + 2, y, title, tk.a700)
	// the close box and the search
	cx := x + w - 6
	ch := ui.hot == id(.Set_Close)
	ck_put(cx, y, "[ X ]", ch ? tk.coral : tk.ink2)
	ck_hit(.Set_Close, 0, ck_rect(cx, y, 5, 1), {op = .Set, n = int(Set_Op.Close)})
	ck_putb(x + 2, y + 1, ">", tk.a700)
	fr := ck_rect(x + 4, y + 1, w - 8, 1)
	if ui.focus == .Settings && sx.editing == nil {
		draw_field(&sx.search, fr, SIZE, "type to filter: cookies, search, zoom, glass", dt)
	} else {
		t := line_string(&sx.search)
		draw_text(len(t) > 0 ? t : "type to filter: cookies, search, zoom, glass", fr.x, baseline(fr.y, fr.w, SIZE), SIZE, len(t) > 0 ? tk.ink : tk.ink3, max_w = fr.z)
	}
	hit(id(.Set_Search), fr, {}, .Text)
	// the groups, in a row that scrolls to keep the chosen one in sight
	searching := len(strings.trim_space(line_string(&sx.search))) > 0
	gx := x + 2
	pos := [len(Group)]int{}
	total := 0
	for g in Group {
		pos[g] = total
		total += ck_cells(GROUP_NAMES[g]) + 4 // (a picture two cells wide before the name)
	}
	shift := max(0, pos[sx.group] + ck_cells(GROUP_NAMES[sx.group]) + 4 - (w - 4))
	for g in Group {
		gcol := gx + pos[g] - shift
		gw := ck_cells(GROUP_NAMES[g]) + 2
		if gcol < x + 2 || gcol + gw > x + w - 2 do continue
		sel := g == sx.group && !searching
		hv := ui.hot == id(.Set_Group, int(g))
		ck_wash(gcol - 1, y + 2, gw + 2, 1, SX_ID + 200 + u64(g), sel, hv)
		ic := sel ? tk.a700 : (hv ? tk.ink : tk.ink3)
		draw_icon(GROUP_ICONS[g], f32(gcol) * CW, f32(y + 2) * CH + 2, 14, ic)
		if sel { ck_putb(gcol + 2, y + 2, GROUP_NAMES[g], tk.a700) } else { ck_put(gcol + 2, y + 2, GROUP_NAMES[g], hv ? tk.ink : tk.ink3) }
		ck_hit(.Set_Group, int(g), ck_rect(gcol - 1, y + 2, gw + 2, 1), {op = .Set, n = int(Set_Op.Group), n2 = int(g)})
	}
	ck_put(x + 1, y + 3, ck_rep("─", w - 2), tk.line)
	// the rows, two cells each
	rows := settings_rows()
	top := y + 4
	cap := (h - 7) / 2
	sx.rows = len(rows)
	sx.sel = clamp(sx.sel, 0, max(0, len(rows) - 1))
	first := clamp(sx.sel - cap + 1, 0, max(0, len(rows) - cap))
	if len(rows) == 0 do ck_put(x + 4, top + 1, "Nothing here has those words.", tk.ink3)
	for i := first; i < len(rows) && i - first < cap; i += 1 {
		r := rows[i]
		ry := top + (i - first) * 2
		ik := glass_enter(SX_ID + 10 + u64(i - first), true, f64(i - first) * 0.02)
		if ik <= 0 do continue
		selected := i == sx.sel
		hv := ui.hot == id(.Set_Row, i)
		ck_wash(x + 1, ry, w - 2, 2, SX_ID + 300 + u64(i), selected, hv)
		if selected do ck_put(x + 1, ry, "▌", tk.a500)
		ink, dim := tk.ink, tk.ink3
		if !r.enabled {
			ink, dim = tk.ink3, tk.ink3
			ink.a, dim.a = 0.75, 0.75
		}
		ink.a *= ik
		dim.a *= ik
		label := r.label
		if searching do label = strings.concatenate({r.label, "  ", GROUP_NAMES[r.group]}, context.temp_allocator)
		// the value, at the right
		val := r.value
		editing := false
		if o, ok := sx.editing.?; ok && r.dyn < 0 && r.opt == o do editing = true
		switch {
		case editing: val = ""
		case r.kind == .Toggle: val = fmt.tprintf("[ %-3s ]", r.value)
		case r.kind == .Choice && r.enabled: val = fmt.tprintf("< %s >", r.value)
		case r.kind == .Choice: val = fmt.tprintf("[ %s ]", r.value)
		case r.kind == .Action: val = r.dyn >= 0 ? fmt.tprintf("[ %s ]", r.value) : "[ RUN ]"
		case r.kind == .Text: val = fmt.tprintf("[ %s ]", r.value)
		}
		vw := min(ck_cells(val), w / 2)
		ck_put(x + 3, ry, ck_fit(label, w - 8 - vw), ink)
		if editing {
			er := ck_rect(x + w - 2 - w / 2, ry, w / 2, 1)
			draw_field(&sx.edit, er, SIZE, "type, then Enter", dt)
		} else {
			ck_put(x + w - 2 - vw, ry, ck_fit(val, vw), r.enabled ? (r.kind == .Info ? ink : tk.a700) : dim)
		}
		hint := r.hint
		if !r.enabled && r.dyn < 0 {
			// why it cannot be changed, in the quiet ink (a red line would read as a fault)
			hint = strings.concatenate({"Unavailable. ", OPTS[r.opt].reason}, context.temp_allocator)
		}
		ck_put(x + 3, ry + 1, ck_fit(hint, w - 6), dim)
		ck_hit(.Set_Row, i, ck_rect(x + 1, ry, w - 2, 2), {op = .Set, n = int(Set_Op.Row), n2 = i})
		if r.enabled && r.kind == .Choice && vw > 4 {
			ck_hit(.Set_Step_Down, i, ck_rect(x + w - 2 - vw, ry, 3, 1), {op = .Set, n = int(Set_Op.Step), n2 = i, s = "-"})
			ck_hit(.Set_Step_Up, i, ck_rect(x + w - 2 - 3, ry, 3, 1), {op = .Set, n = int(Set_Op.Step), n2 = i, s = "+"})
		}
	}
	// About: the goddess, in the pose of the theme, in the room under the rows
	if !searching && sx.group == .About {
		ay := top + len(rows) * 2 + 1
		ah := y + h - 3 - ay
		if ah >= 8 do iris_art_draw(iris_art_pose(), ck_rect(x + 2, ay, w - 4, ah), iris_art_colours())
	}
	ck_put(x + 2, y + h - 2, ck_fit("TYPE filter   TAB group   UP DOWN choose   ENTER change   LEFT RIGHT step   ESC close", w - 18), tk.ink3)
	if len(rows) > cap do ck_put(x + w - 14, y + h - 2, fmt.tprintf("%d of %d", sx.sel + 1, len(rows)), tk.ink3)
	if !theme.reduce_motion && k < 1 do ui.animating = true
}

// ---------------------------------------------------------------- tests

@(test) test_filter_matches :: proc(t: ^testing.T) {
	testing.expect(t, filter_matches("cookie", "Third-party cookies Cookies set by sites"))
	testing.expect(t, filter_matches("COOKIE third", "Third-party cookies"))
	testing.expect(t, !filter_matches("cookie zoom", "Third-party cookies"))
	testing.expect(t, filter_matches("", "anything"))
}

@(test) test_search_template :: proc(t: ^testing.T) {
	saved := ui_opt
	defer ui_opt = saved
	ui_opt = {}
	testing.expect_value(t, engine_search_template(), "")
	ui_opt.search = "duckduckgo"
	testing.expect_value(t, search_with_template(engine_search_template(), "rust ownership", context.temp_allocator), "https://duckduckgo.com/?q=rust%20ownership")
	// a custom engine without %s or without https is not used
	ui_opt.search = "custom"
	ui_opt.search_custom = "https://example.org/find"
	testing.expect_value(t, engine_search_template(), "")
	ui_opt.search_custom = "ftp://example.org/?q=%s"
	testing.expect_value(t, engine_search_template(), "")
	ui_opt.search_custom = "https://example.org/find?q=%s&x=1"
	testing.expect_value(t, search_with_template(engine_search_template(), "a b", context.temp_allocator), "https://example.org/find?q=a%20b&x=1")
}

@(test) test_every_option_is_honest :: proc(t: ^testing.T) {
	for o in Opt {
		d := OPTS[o]
		testing.expectf(t, len(d.label) > 0 && len(d.hint) > 0, "%v has no label or hint", o)
		// a row that cannot be changed says why
		if d.support != .Wired do testing.expectf(t, len(d.reason) > 0, "%v is disabled and says nothing", o)
		for r in d.label do testing.expectf(t, r < 0x80, "%v: a letter outside ASCII in its label", o)
		for r in d.hint do testing.expectf(t, r < 0x80, "%v: a letter outside ASCII in its hint", o)
		testing.expectf(t, !strings.contains(d.label, "\u2014") && !strings.contains(d.hint, "\u2014"), "%v: an em-dash", o)
	}
	// every group has something
	for g in Group {
		n := 0
		for o in Opt do if OPTS[o].group == g do n += 1
		if g == .Shortcuts do n += len(SHORTCUTS)
		testing.expectf(t, n > 0, "the group %v is empty", g)
	}
}

@(test) test_wired_choices_have_lists :: proc(t: ^testing.T) {
	for o in Opt {
		d := OPTS[o]
		if d.kind == .Choice && d.support == .Wired {
			testing.expectf(t, len(choice_list(o)) >= 2, "%v is a choice with nothing to choose", o)
		}
	}
}
