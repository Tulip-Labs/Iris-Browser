// The options a normal browser has, as the page engine (Chromium) understands
// them. One struct, read by the settings screen and applied by the engine
// (chromium_options.odin: engine_apply_options). It is saved as
// engine_options.json in Iris's data folder.
//
// Each field says how it reaches Chromium, because that decides whether it
// takes effect at once or at the next start of the engine:
//   live     a DevTools Protocol command, per tab or for the whole browser
//   restart  a flag or a line of the profile's Preferences file, which
//            Chromium reads once when it starts (engine_options_restart
//            says whether a change needs it; Iris offers to restart the engine)
//   js       a script in each page (a shim; the field says so)
//   none     Chromium has no way to do it from outside; the field is kept so
//            the screen can show it as unavailable, and the gap list says why
package iris

import "core:testing"

/// what a new window shows when the engine starts
Startup :: enum u8 {
	New_Tab,
	/// the tabs of last time (Iris's own session, settings.json)
	Restore,
	Homepage,
}

/// the answer a site permission gets when the page asks and nothing was chosen for the site
Permission_Default :: enum u8 { Ask, Allow, Block }

/// how third-party cookies are treated (restart: the profile's cookie controls)
Cookie_Policy :: enum u8 { Allow_All, Block_Third_Party_Incognito, Block_Third_Party, Block_All }

/// Chromium's autoplay policy (--autoplay-policy, restart)
Autoplay :: enum u8 { User_Gesture_Required, No_User_Gesture_Required, Document_User_Activation_Required }

/// the engine's own memory and CPU policy (chromium_lite.odin)
Memory_Policy :: struct {
	/// a tab in the background this many seconds is frozen (its scripts and timers stop;
	/// it costs no CPU). 0 turns freezing off. Never a tab that plays sound.
	freeze_after_s:  int,
	/// a tab in the background this many seconds is closed in the engine and
	/// kept as an address and a scroll position: opening it loads it again. 0 off.
	discard_after_s: int,
	/// the most renderer processes (0: by the machine's memory). restart
	renderer_limit:  int,
	/// V8's old-space cap per renderer in MB (0: by the machine's memory). restart
	js_heap_mb:      int,
	/// Chromium's low-end-device mode (restart); off unless it measured lighter
	low_end_mode:    bool,
}

Engine_Options :: struct {
	// ---- startup
	startup:           Startup,
	homepage:          string,

	// ---- pages
	/// the zoom a new tab opens at, 1 = 100% (live: the same CSS zoom as Ctrl+plus, chromium_page.odin)
	default_zoom:      f64,
	/// font sizes in CSS px; 0 leaves Chromium's own (restart: Preferences)
	font_size:         int,
	fixed_font_size:   int,
	min_font_size:     int,
	/// text only larger or smaller, 1 = as the page says. NOT applied by the Chromium engine (a gap:
	/// the page zoom and the font sizes below are what it offers)
	text_scale:        f64,
	/// open pages in caret browsing (F7 in Chromium; restart: Preferences)
	caret_browsing:    bool,
	/// ask pages to draw dark (live: Emulation.setEmulatedMedia; "auto" follows Iris's theme)
	force_dark:        bool,
	/// pages are painted dark even when they do not ask (--enable-features=WebContentsForceDark, restart)
	force_dark_pages:  bool,

	// ---- language
	/// the languages pages are asked for, "en-US,en" (live: Network.setUserAgentOverride acceptLanguage; --lang for the UI)
	languages:         string,
	spellcheck:        bool,
	/// Chromium's own translate bubble; off, always (restart: --disable-features=Translate)
	translate:         bool,

	// ---- privacy
	cookies:           Cookie_Policy,
	do_not_track:      bool,
	/// Sec-GPC: 1 (live: Network.setExtraHTTPHeaders) and navigator.globalPrivacyControl (js)
	global_privacy_control: bool,
	/// http addresses are tried over https (Iris's own https first, features.odin; the engine adds nothing)
	https_only:        bool,
	/// a custom User-Agent ("" = Chromium's own, with the headless marker removed) (live)
	user_agent:        string,
	/// Chromium's phone-home services stay off (the flags in chromium_engine.odin); false only for testing
	background_services_off: bool,

	// ---- site permissions: the default for each, until you decide for a site
	perm_geolocation:  Permission_Default,
	perm_notifications: Permission_Default,
	perm_camera:       Permission_Default,
	perm_microphone:   Permission_Default,
	perm_clipboard:    Permission_Default,
	perm_popups:       Permission_Default,
	perm_autoplay:     Autoplay,

	// ---- downloads
	/// "" = Iris's Downloads folder (downloads_dir)
	download_dir:      string,
	/// ask where to save each file (Iris asks; the engine saves where Iris says)
	download_ask:      bool,

	// ---- the engine
	/// the GPU: false = software drawing for the page (restart: --disable-gpu)
	hardware_acceleration: bool,
	/// Chromium's PDF viewer (restart: Preferences plugins.always_open_pdf_externally)
	pdf_viewer:        bool,
	/// the hardware media keys reach the page's media session (Iris's own handler, MPRIS; see the gap list)
	media_keys:        bool,
	memory:            Memory_Policy,
}

/// the options of a fresh install: what a person expects of a browser, lightly
engine_options_default :: proc() -> Engine_Options {
	return {
		startup = .Restore,
		default_zoom = 1,
		text_scale = 1,
		languages = "en-US,en",
		spellcheck = true,
		translate = false,
		cookies = .Block_Third_Party_Incognito,
		do_not_track = false,
		global_privacy_control = true,
		https_only = true,
		background_services_off = true,
		perm_geolocation = .Ask,
		perm_notifications = .Ask,
		perm_camera = .Ask,
		perm_microphone = .Ask,
		perm_clipboard = .Ask,
		perm_popups = .Block,
		perm_autoplay = .User_Gesture_Required,
		download_ask = false,
		hardware_acceleration = true,
		pdf_viewer = true,
		media_keys = true,
		memory = {freeze_after_s = 60, discard_after_s = 30 * 60},
	}
}

/// the options in force (loaded by engine_start; the screen edits it and calls engine_apply_options)
engine_opts: Engine_Options

@(private="file") opts_loaded: bool

engine_options_load :: proc() {
	if opts_loaded do return
	opts_loaded = true
	engine_opts = engine_options_default()
	if o, ok := load_json(Engine_Options, "engine_options.json"); ok {
		engine_opts = o
		engine_options_sanitize(&engine_opts)
	}
}

engine_options_save :: proc() {
	save_json("engine_options.json", engine_opts)
}

/// out-of-range values (a hand-edited file) put back to something sane
engine_options_sanitize :: proc(o: ^Engine_Options) {
	if !(o.default_zoom >= 0.25 && o.default_zoom <= 5) do o.default_zoom = 1
	if !(o.text_scale >= 0.5 && o.text_scale <= 3) do o.text_scale = 1
	o.font_size = o.font_size < 0 || o.font_size > 72 ? 0 : o.font_size
	o.fixed_font_size = o.fixed_font_size < 0 || o.fixed_font_size > 72 ? 0 : o.fixed_font_size
	o.min_font_size = o.min_font_size < 0 || o.min_font_size > 40 ? 0 : o.min_font_size
	o.memory.freeze_after_s = clamp(o.memory.freeze_after_s, 0, 24 * 3600)
	o.memory.discard_after_s = clamp(o.memory.discard_after_s, 0, 7 * 24 * 3600)
	o.memory.renderer_limit = clamp(o.memory.renderer_limit, 0, 64)
	o.memory.js_heap_mb = o.memory.js_heap_mb != 0 ? clamp(o.memory.js_heap_mb, 128, 16384) : 0
	// a language list is letters, digits, dashes, commas and q-values; anything else would end up in a header
	if !options_languages_ok(o.languages) do o.languages = "en-US,en"
}

options_languages_ok :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 200 do return false
	for c in transmute([]u8)s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == ',' || c == '.' || c == ';' || c == '='
		if !ok do return false
	}
	return true
}

/// whether going from a to b needs the engine to be started again (the fields marked restart above)
engine_options_restart :: proc(a, b: Engine_Options) -> bool {
	return a.font_size != b.font_size || a.fixed_font_size != b.fixed_font_size ||
		a.min_font_size != b.min_font_size || a.caret_browsing != b.caret_browsing || a.force_dark_pages != b.force_dark_pages ||
		a.spellcheck != b.spellcheck || a.translate != b.translate || a.cookies != b.cookies || a.do_not_track != b.do_not_track ||
		a.perm_geolocation != b.perm_geolocation || a.perm_notifications != b.perm_notifications ||
		a.perm_camera != b.perm_camera || a.perm_microphone != b.perm_microphone || a.perm_clipboard != b.perm_clipboard ||
		a.perm_popups != b.perm_popups || a.perm_autoplay != b.perm_autoplay || a.download_dir != b.download_dir ||
		a.hardware_acceleration != b.hardware_acceleration || a.pdf_viewer != b.pdf_viewer || a.background_services_off != b.background_services_off ||
		a.memory.renderer_limit != b.memory.renderer_limit || a.memory.js_heap_mb != b.memory.js_heap_mb || a.memory.low_end_mode != b.memory.low_end_mode ||
		(a.languages != b.languages)
}

@(test) test_options_defaults_sane :: proc(t: ^testing.T) {
	d := engine_options_default()
	o := d
	engine_options_sanitize(&o)
	testing.expect(t, o == d)
	testing.expect(t, !engine_options_restart(d, d))
	bad := d
	bad.default_zoom = 99
	bad.languages = "en\r\nX-Evil: 1"
	bad.memory.js_heap_mb = 5
	engine_options_sanitize(&bad)
	testing.expect_value(t, bad.default_zoom, 1.0)
	testing.expect_value(t, bad.languages, "en-US,en")
	testing.expect_value(t, bad.memory.js_heap_mb, 128)
	changed := d
	changed.hardware_acceleration = false
	testing.expect(t, engine_options_restart(d, changed))
	live := d
	live.force_dark = true
	live.user_agent = "x"
	testing.expect(t, !engine_options_restart(d, live))
}

