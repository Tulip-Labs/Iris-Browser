// A page's file field: the desktop's file chooser, through the
// xdg-desktop-portal (org.freedesktop.portal.FileChooser) on D-Bus. It is
// the desktop's own dialog (GNOME's, KDE's), and inside the Flatpak the
// file you pick is the only one Iris can read.
package iris

import "core:fmt"
import "core:strings"

/// the files picked (nil-terminated, so at least 2 entries when any), or
/// nil for none: the engine hands them to the page
Picked :: proc(data: rawptr, files: []cstring)

@(private="file") Pick :: struct {
	done:   Picked,
	data:   rawptr,
	handle: string,
	sub:    u32,
	/// the OpenFile call has not answered yet: the Pick is freed by its answer
	calling: bool,
	/// the page was given its files (or none): nothing more is done for it
	ended:   bool,
}

@(private="file") bus: ^GDBusConnection
@(private="file") picks: [dynamic]^Pick
@(private="file") token_n: int

portal_open_file :: proc(multiple: bool, done: Picked, data: rawptr) {
	if bus == nil do bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, nil)
	if bus == nil {
		done(data, nil)
		browser_toast("No file chooser: the desktop portal is not running")
		return
	}
	p := new(Pick)
	p.done, p.data = done, data
	append(&picks, p)
	// every Response signal of the portal; the one for this request is matched by its path
	p.sub = g_dbus_connection_signal_subscribe(bus, "org.freedesktop.portal.Desktop", "org.freedesktop.portal.Request", "Response", nil, nil, 0,
		rawptr(proc "c" (c: ^GDBusConnection, sender, path, iface, signal: cstring, params: ^GVariant, data: rawptr) {
			context = main_context
			picked(string(path), params)
		}), nil, nil)

	token_n += 1
	token := fmt.tprintf("iris%d", token_n)
	// the request's path is known before the call returns: an answer that
	// comes first (a portal that answers at once, a quick cancel) is not lost
	p.handle = portal_request_path(string(g_dbus_connection_get_unique_name(bus)), token)
	opts := g_variant_builder_new(g_variant_type_new("a{sv}"))
	g_variant_builder_add_value(opts, g_variant_new_dict_entry(g_variant_new_string("handle_token"), g_variant_new_variant(g_variant_new_string(cstr(token)))))
	g_variant_builder_add_value(opts, g_variant_new_dict_entry(g_variant_new_string("multiple"), g_variant_new_variant(g_variant_new_boolean(multiple ? 1 : 0))))
	g_variant_builder_add_value(opts, g_variant_new_dict_entry(g_variant_new_string("modal"), g_variant_new_variant(g_variant_new_boolean(1))))
	args := [3]^GVariant{g_variant_new_string(""), g_variant_new_string(multiple ? "Choose files" : "Choose a file"), g_variant_builder_end(opts)}
	g_variant_builder_unref(opts)
	p.calling = true
	g_dbus_connection_call(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.FileChooser", "OpenFile",
		g_variant_new_tuple(&args[0], 3), nil, 0, -1, nil, proc "c" (o: ^GObject, res: ^GAsyncResult, data: rawptr) {
			context = main_context
			p := cast(^Pick)data
			p.calling = false
			r := g_dbus_connection_call_finish(cast(^GDBusConnection)o, res, nil)
			if p.ended {
				// answered before the call returned: only the Pick is left to free
				if r != nil do g_variant_unref(r)
				delete(p.handle)
				free(p)
				return
			}
			if r == nil {
				finish(p, nil)
				return
			}
			// an older portal names the request its own way: its answer says which
			h := g_variant_get_child_value(r, 0)
			if got := string(g_variant_get_string(h, nil)); got != p.handle {
				delete(p.handle)
				p.handle = strings.clone(got)
			}
			g_variant_unref(h)
			g_variant_unref(r)
		}, p)
}

/// where the portal puts a request: /org/freedesktop/portal/desktop/request/
/// SENDER/TOKEN, SENDER being this connection's unique name without its ':'
/// and with '_' for each '.'
portal_request_path :: proc(unique_name, token: string, allocator := context.allocator) -> string {
	sender := strings.trim_prefix(unique_name, ":")
	sender, _ = strings.replace_all(sender, ".", "_", context.temp_allocator)
	return strings.concatenate({"/org/freedesktop/portal/desktop/request/", sender, "/", token}, allocator)
}

/// the portal answered: 0 and the files' URIs, or a cancel
@(private="file") picked :: proc(path: string, params: ^GVariant) {
	for p in picks {
		if p.handle != path do continue
		code := g_variant_get_child_value(params, 0)
		ok := g_variant_get_uint32(code) == 0
		g_variant_unref(code)
		if !ok {
			finish(p, nil)
			return
		}
		results := g_variant_get_child_value(params, 1)
		defer g_variant_unref(results)
		as := g_variant_type_new("as")
		defer g_variant_type_free(as)
		uris := g_variant_lookup_value(results, "uris", as)
		if uris == nil {
			finish(p, nil)
			return
		}
		defer g_variant_unref(uris)
		files := make([dynamic]cstring, context.temp_allocator)
		for i in 0 ..< g_variant_n_children(uris) {
			u := g_variant_get_child_value(uris, i)
			if path, ok := file_path(string(g_variant_get_string(u, nil))); ok do append(&files, cstr(path))
			g_variant_unref(u)
		}
		append(&files, nil)
		finish(p, files[:])
		return
	}
}

/// file:///a%20b → /a b
@(private="file") file_path :: proc(uri: string) -> (string, bool) {
	if !strings.has_prefix(uri, "file://") do return "", false
	return decode(uri[len("file://"):], context.temp_allocator), true
}

@(private="file") finish :: proc(p: ^Pick, files: []cstring) {
	if p.ended do return
	p.ended = true
	p.done(p.data, files)
	if p.sub != 0 do g_dbus_connection_signal_unsubscribe(bus, p.sub)
	p.sub = 0
	for x, i in picks do if x == p {
		ordered_remove(&picks, i)
		break
	}
	// the call's answer still to come holds the Pick: it frees it then
	if p.calling do return
	delete(p.handle)
	free(p)
}

import "core:testing"

@(test)
test_portal_request_path :: proc(t: ^testing.T) {
	p := portal_request_path(":1.42", "iris3", context.temp_allocator)
	testing.expect_value(t, p, "/org/freedesktop/portal/desktop/request/1_42/iris3")
}
