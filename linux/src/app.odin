// What Iris holds: tabs, containers, split view, downloads, what pages ask,
// and the user's settings. The engine (engine.odin) does the pages; the
// interface (ui*.odin) draws all of this.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import plat "../plat"

Tab :: struct {
	id:          int,
	container:   string, // "" the default one, "private", "tmp-N", or a named one's id
	url:         string,
	title:       string,
	loading:     bool,
	progress:    f32, // 0..1
	can_back:    bool,
	can_fwd:     bool,
	secure:      bool,
	audio:       bool,
	muted:       bool,
	zoom:        int,
	icon:        Texture,
	has_icon:    bool,
	blocked:     int,
	blocked_falkon, blocked_brave: int,
	crashed:     bool,
	opened_at:   f64, // its entrance (an animation)
	hover_link:  string,
	// the engine has made it (a new tab with no address has no page yet)
	in_engine:   bool,
}

Container_Kind :: enum { Default, Named, Private, Temporary }

Container :: struct {
	id, name:  string,
	color:     [4]f32,
	hex:       string,
	kind:      Container_Kind,
}

Download :: struct {
	id:             int,
	name, path:     string,
	received, total: f64,
	state:          string, // progress, done, failed, cancelled
	started:        f64,
}

Dialog :: struct {
	req:      int,
	tab:      int,
	kind:     string, // alert confirm prompt auth permission cert password
	text:     string,
	origin:   string,
	host:     string,
	feature:  string,
	update:   bool,
	input:    Line, // prompt's answer, or the user name
	pass:     Line,
	field:    int,  // which input has the keyboard (0 the first, 1 the password)
	shown_at: f64,
}

Context_Info :: struct {
	tab:        int,
	x, y:       f32,
	link, link_text, image, media, media_url, selection: string,
	editable, can_paste: bool,
}

Shields_Level :: enum { Standard, Aggressive, Off }

SEARCH_ENGINES := [?]struct{ name, url: string }{
	// the default: Google's AI Mode (udm=50), answers with their sources
	{"Google AI Mode", "https://www.google.com/search?udm=50&q="},
	{"Google", "https://www.google.com/search?q="},
	{"DuckDuckGo", "https://duckduckgo.com/?q="},
	{"Brave Search", "https://search.brave.com/search?q="},
	{"Startpage", "https://www.startpage.com/do/search?q="},
}

Settings :: struct {
	accent:        int,  // ACCENTS
	vertical_tabs: bool,
	shields:       Shields_Level,
	search:        int,  // SEARCH_ENGINES
}

Closed_Tab :: struct {
	url, container: string,
}

App :: struct {
	win:          plat.Window,
	tabs:         [dynamic]^Tab,
	current:      ^Tab,
	containers:   [dynamic]Container,
	next_id:      int,
	next_temp:    int,
	settings:     Settings,
	shields_off:  [dynamic]string,
	downloads:    [dynamic]Download,
	dialogs:      [dynamic]Dialog,
	closed:       [dynamic]Closed_Tab,
	context_info: Maybe(Context_Info),
	// split view: two tabs side by side; ratio is the left one's share
	split_a, split_b: int,
	split_ratio:  f32,
	split_focus:  int, // which of the two has the keyboard (its id)
	fullscreen_tab: int,
	update_tag:   string,
	update_url:   string,
}

app: App

accent :: proc() -> Accent { return ACCENTS[clamp(app.settings.accent, 0, len(ACCENTS) - 1)] }

// ---------------------------------------------------------------- containers

containers_load :: proc() {
	clear(&app.containers)
	append(&app.containers, Container{id = "", name = "No container", color = TOKENS.faint, hex = "", kind = .Default})
	for c in store_containers() {
		append(&app.containers, Container{id = c.id, name = c.name, color = hex_color(c.color), hex = strings.clone(c.color), kind = .Named})
	}
	append(&app.containers, Container{id = "private", name = "Private", color = PRIVATE_COLOR, hex = color_hex(PRIVATE_COLOR, context.allocator), kind = .Private})
}


container_of :: proc(id: string) -> ^Container {
	for &c in app.containers do if c.id == id do return &c
	return &app.containers[0]
}

/// a new temporary container: its own cookies and storage, gone with its last tab
container_new_temporary :: proc() -> string {
	app.next_temp += 1
	id := fmt.aprintf("tmp-%d", app.next_temp)
	append(&app.containers, Container{id = id, name = fmt.aprintf("Temporary %d", app.next_temp), color = TEMPORARY_COLOR, hex = color_hex(TEMPORARY_COLOR, context.allocator), kind = .Temporary})
	return id
}

/// a new named container, coloured with the next colour of the palette
container_new_named :: proc(name: string) -> string {
	n := 0
	for c in app.containers do if c.kind == .Named do n += 1
	base := strings.to_lower(name, context.temp_allocator)
	b := strings.builder_make()
	for r in base {
		switch r {
		case 'a' ..= 'z', '0' ..= '9': strings.write_rune(&b, r)
		case ' ', '-', '_': strings.write_byte(&b, '-')
		}
	}
	id := strings.to_string(b)
	if len(id) == 0 do id = fmt.aprintf("c%d", now_unix())
	for c in app.containers do if c.id == id do id = fmt.aprintf("%s-%d", id, now_unix() % 1000)
	color := CONTAINER_COLORS[n % len(CONTAINER_COLORS)]
	store_container_put({id = id, name = name, color = color}, n)
	containers_load()
	engine_containers()
	return id
}

container_delete :: proc(id: string) {
	for t in app.tabs do if t.container == id do return // in use: kept
	store_container_delete(id)
	engine_forget_container(id)
	containers_load()
	engine_containers()
}

/// a temporary container goes with its last tab (the engine forgets it too)
@(private="file") temporary_gone :: proc(id: string) {
	if !strings.has_prefix(id, "tmp-") do return
	for t in app.tabs do if t.container == id do return
	for c, i in app.containers {
		if c.id == id {
			ordered_remove(&app.containers, i)
			break
		}
	}
}

// ---------------------------------------------------------------- tabs

tab_by_id :: proc(id: int) -> ^Tab {
	for t in app.tabs do if t.id == id do return t
	return nil
}

tab_index :: proc(t: ^Tab) -> int {
	for x, i in app.tabs do if x == t do return i
	return -1
}

New_Tab :: struct {
	url:        string,
	container:  string,
	select:     bool,
	after:      ^Tab, // placed after this one (its opener)
	id:         int,  // the engine's id, for a tab it opened itself
}

tab_new :: proc(o: New_Tab) -> ^Tab {
	t := new(Tab)
	if o.id > 0 {
		t.id = o.id
		t.in_engine = true
	} else {
		app.next_id += 1
		t.id = app.next_id
	}
	t.container = strings.clone(o.container)
	t.url = strings.clone(o.url)
	t.zoom = 100
	t.opened_at = now_s()
	idx := len(app.tabs)
	if o.after != nil {
		idx = tab_index(o.after) + 1
		// after the others it already opened
		for idx < len(app.tabs) && app.tabs[idx].opened_at > o.after.opened_at && app.tabs[idx].container == o.container do idx += 1
	}
	inject_at(&app.tabs, idx, t)
	if len(o.url) > 0 && !t.in_engine do engine_tab_new(t, o.url, o.select)
	if o.select || app.current == nil do tab_select(t)
	ui_dirty()
	return t
}

tab_select :: proc(t: ^Tab) {
	if t == nil do return
	app.current = t
	// leaving a split for a tab outside it ends nothing: it shows again when either comes back
	if t.id == app.split_a || t.id == app.split_b do app.split_focus = t.id
	ui_address_reset()
	engine_layout()
	ui_dirty()
}

tab_close :: proc(t: ^Tab) {
	i := tab_index(t)
	if i < 0 do return
	if c := container_of(t.container); c.kind != .Private && len(t.url) > 0 {
		append(&app.closed, Closed_Tab{url = strings.clone(t.url), container = strings.clone(c.kind == .Temporary ? "" : t.container)})
	}
	if t.id == app.split_a || t.id == app.split_b do split_end()
	if t.in_engine do engine_tab_close(t)
	ordered_remove(&app.tabs, i)
	if app.current == t {
		app.current = nil
		if len(app.tabs) > 0 do tab_select(app.tabs[min(i, len(app.tabs) - 1)])
	}
	cid := t.container
	if t.has_icon do texture_free(&t.icon)
	free(t)
	temporary_gone(cid)
	if len(app.tabs) == 0 do tab_new({select = true})
	engine_layout()
	ui_dirty()
}

tab_reopen_closed :: proc() {
	if len(app.closed) == 0 do return
	c := pop(&app.closed)
	tab_new({url = c.url, container = c.container, select = true})
}

/// opens an address in a tab: the tab's page, made now if it had none
tab_load :: proc(t: ^Tab, url: string) {
	if len(url) == 0 do return
	delete(t.url)
	t.url = strings.clone(url)
	if !t.in_engine {
		engine_tab_new(t, url, t == app.current)
	} else {
		engine_send(fmt.tprintf(`{{"op":"load","id":%d,"url":%s}}`, t.id, json_str(url)))
	}
	t.loading = true
	engine_layout()
	ui_dirty()
}

tab_duplicate :: proc(t: ^Tab) {
	tab_new({url = t.url, container = t.container, select = true, after = t})
}

/// a tab's page in another container: a new tab there (cookies do not move)
tab_move_to_container :: proc(t: ^Tab, container: string) {
	tab_new({url = t.url, container = container, select = true, after = t})
	tab_close(t)
}

// ---------------------------------------------------------------- split view

split_with :: proc(a, b: ^Tab) {
	if a == nil || b == nil || a == b do return
	app.split_a, app.split_b = a.id, b.id
	if app.split_ratio <= 0.1 || app.split_ratio >= 0.9 do app.split_ratio = 0.5
	app.split_focus = a.id
	app.current = a
	engine_layout()
	ui_dirty()
}

split_end :: proc() {
	app.split_a, app.split_b = 0, 0
	engine_layout()
	ui_dirty()
}

/// the two tabs on screen side by side now (the current one is one of them)
split_active :: proc() -> (a, b: ^Tab, ok: bool) {
	if app.split_a == 0 || app.current == nil do return nil, nil, false
	if app.current.id != app.split_a && app.current.id != app.split_b do return nil, nil, false
	a, b = tab_by_id(app.split_a), tab_by_id(app.split_b)
	return a, b, a != nil && b != nil
}

/// the tab the keyboard and the toolbar act on
focused_tab :: proc() -> ^Tab {
	if a, b, ok := split_active(); ok {
		if app.split_focus == b.id do return b
		return a
	}
	return app.current
}

// ---------------------------------------------------------------- Shields

shields_on_for :: proc(url: string) -> bool {
	if app.settings.shields == .Off do return false
	h := url_host(url)
	for s in app.shields_off do if s == h || strings.has_suffix(h, strings.concatenate({".", s}, context.temp_allocator)) do return false
	return true
}

shields_toggle_site :: proc(url: string) {
	h := url_host(url)
	if len(h) == 0 do return
	off := shields_on_for(url)
	store_shields_set(h, off)
	shields_reload_list()
	engine_shields()
	// the page again, with or without them
	if t := focused_tab(); t != nil && t.in_engine do engine_send(fmt.tprintf(`{{"op":"nav","id":%d,"do":"reload"}}`, t.id))
}

shields_reload_list :: proc() {
	for s in app.shields_off do delete(s)
	clear(&app.shields_off)
	for s in store_shields_off() do append(&app.shields_off, s)
}

shields_level_name :: proc(l: Shields_Level) -> string {
	switch l {
	case .Standard: return "standard"
	case .Aggressive: return "aggressive"
	case .Off: return "off"
	}
	return "standard"
}

// ---------------------------------------------------------------- settings and the session

settings_load :: proc() {
	s := meta_get("settings")
	if len(s) > 0 do json.unmarshal_string(s, &app.settings)
	app.settings.accent = clamp(app.settings.accent, 0, len(ACCENTS) - 1)
	app.settings.search = clamp(app.settings.search, 0, len(SEARCH_ENGINES) - 1)
}

settings_save :: proc() {
	data, err := json.marshal(app.settings, allocator = context.temp_allocator)
	if err == nil do meta_set("settings", string(data))
}

Saved_Tab :: struct {
	url, title, container: string,
	current: bool,
}

/// the tabs to open again next time: never private or temporary ones
session_save :: proc() {
	saved := make([dynamic]Saved_Tab, context.temp_allocator)
	for t in app.tabs {
		c := container_of(t.container)
		if c.kind == .Private || c.kind == .Temporary || len(t.url) == 0 do continue
		append(&saved, Saved_Tab{url = t.url, title = t.title, container = t.container, current = t == app.current})
	}
	data, err := json.marshal(saved[:], allocator = context.temp_allocator)
	if err == nil do meta_set("session", string(data))
}

session_restore :: proc() -> bool {
	s := meta_get("session")
	if len(s) == 0 do return false
	saved: []Saved_Tab
	if json.unmarshal_string(s, &saved, allocator = context.temp_allocator) != nil do return false
	cur: ^Tab
	for st in saved {
		// a container deleted since: the tab opens in none
		cid := st.container
		if container_of(cid).id != cid do cid = ""
		t := tab_new({url = st.url, container = cid, select = false})
		delete(t.title)
		t.title = strings.clone(st.title)
		if st.current do cur = t
	}
	if cur == nil && len(app.tabs) > 0 do cur = app.tabs[len(app.tabs) - 1]
	if cur != nil do tab_select(cur)
	return len(app.tabs) > 0
}

// ---------------------------------------------------------------- what the page says

tab_title :: proc(t: ^Tab) -> string {
	if len(t.title) > 0 do return t.title
	if len(t.url) == 0 do return "New tab"
	return display_url(t.url)
}

downloads_active :: proc() -> int {
	n := 0
	for d in app.downloads do if d.state == "progress" do n += 1
	return n
}

sort_containers_named :: proc() -> []Container {
	out := make([dynamic]Container, context.temp_allocator)
	for c in app.containers do if c.kind == .Named do append(&out, c)
	return out[:]
}

