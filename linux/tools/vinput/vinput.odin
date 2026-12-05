// vinput: a test driver. It types and clicks into a Wayland compositor the way
// a person would (zwlr_virtual_pointer_v1 and zwp_virtual_keyboard_v1), so the
// CI can drive Iris running on a headless sway. Not part of Iris.
//
//   vinput [-W width] [-H height] COMMAND ARG... [, COMMAND ARG...]
//
//   move X Y          the pointer to X,Y (pixels of the output)
//   click X Y         move, press and release the left button
//   rclick X Y        the same with the right button
//   down X Y / up     press, release (a drag is down, move, up)
//   scroll N          N wheel steps down (negative: up), one step is 15 units
//   type TEXT         the keys of TEXT (US layout, ASCII)
//   key NAME          one key: enter tab esc backspace up down left right
//                     pageup pagedown home end space; ctrl+X, shift+X and alt+X too
//   sleep MS          wait
//
//   vinput [-W w] [-H h] serve     keep the devices and read command lines from stdin, answering
//                                  "ok" after each (a compositor drops a seat's keyboard and
//                                  pointer when a program that made them exits, and a client
//                                  that took them before does not always take them again: one
//                                  long-lived device is what a real keyboard is)
//
// Commands are separated by a lone "," argument. The output size (-W -H, default
// 1280x800) is what X and Y are relative to.
package main

import "base:runtime"
import "core:bufio"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import wl "iris:wl"

foreign import xkbc "system:xkbcommon"

Xkb_Context :: struct {}
Xkb_Keymap :: struct {}

Xkb_Rule_Names :: struct {
	rules, model, layout, variant, options: cstring,
}

@(default_calling_convention = "c")
foreign xkbc {
	xkb_context_new :: proc(flags: i32) -> ^Xkb_Context ---
	xkb_keymap_new_from_names :: proc(c: ^Xkb_Context, names: ^Xkb_Rule_Names, flags: i32) -> ^Xkb_Keymap ---
	xkb_keymap_get_as_string :: proc(k: ^Xkb_Keymap, format: i32) -> cstring ---
}

display: ^wl.Wl_Display
seat: ^wl.Wl_Seat
vptr_mgr: ^wl.Zwlr_Virtual_Pointer_Manager_V1
vkbd_mgr: ^wl.Zwp_Virtual_Keyboard_Manager_V1
vptr: ^wl.Zwlr_Virtual_Pointer_V1
vkbd: ^wl.Zwp_Virtual_Keyboard_V1
width, height: u32 = 1280, 800
shift_down, ctrl_down: bool

registry_listener := wl.Wl_Registry_Listener {
	global = proc "c" (data: rawptr, r: ^wl.Wl_Registry, name: u32, iface: cstring, version: u32) {
		switch string(iface) {
		case "wl_seat":
			if seat == nil do seat = cast(^wl.Wl_Seat)wl.wl_registry_bind(r, name, &wl.wl_seat_interface, 1)
		case "zwlr_virtual_pointer_manager_v1":
			vptr_mgr = cast(^wl.Zwlr_Virtual_Pointer_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwlr_virtual_pointer_manager_v1_interface, min(version, 2))
		case "zwp_virtual_keyboard_manager_v1":
			vkbd_mgr = cast(^wl.Zwp_Virtual_Keyboard_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwp_virtual_keyboard_manager_v1_interface, 1)
		}
	},
	global_remove = proc "c" (data: rawptr, r: ^wl.Wl_Registry, name: u32) {},
}

now_ms :: proc() -> u32 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return u32(ts.time_sec * 1000 + ts.time_nsec / 1_000_000)
}

// evdev codes, US layout. Shifted symbols are the unshifted key plus shift.
Key :: struct {
	code:  u32,
	shift: bool,
}

key_of :: proc(c: u8) -> (k: Key, ok: bool) {
	letters := [26]u32{30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, 50, 49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45, 21, 44}
	digits := [10]u32{11, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	switch {
	case c >= 'a' && c <= 'z': return {letters[c - 'a'], false}, true
	case c >= 'A' && c <= 'Z': return {letters[c - 'A'], true}, true
	case c >= '0' && c <= '9': return {digits[c - '0'], false}, true
	}
	switch c {
	case ' ': return {57, false}, true
	case '\n': return {28, false}, true
	case '\t': return {15, false}, true
	case '-': return {12, false}, true
	case '_': return {12, true}, true
	case '=': return {13, false}, true
	case '+': return {13, true}, true
	case '.': return {52, false}, true
	case ',': return {51, false}, true
	case '/': return {53, false}, true
	case '?': return {53, true}, true
	case ';': return {39, false}, true
	case ':': return {39, true}, true
	case '\'': return {40, false}, true
	case '"': return {40, true}, true
	case '!': return {2, true}, true
	case '@': return {3, true}, true
	case '#': return {4, true}, true
	case '$': return {5, true}, true
	case '%': return {6, true}, true
	case '^': return {7, true}, true
	case '&': return {8, true}, true
	case '*': return {9, true}, true
	case '(': return {10, true}, true
	case ')': return {11, true}, true
	case '[': return {26, false}, true
	case ']': return {27, false}, true
	case '{': return {26, true}, true
	case '}': return {27, true}, true
	case '\\': return {43, false}, true
	case '|': return {43, true}, true
	case '`': return {41, false}, true
	case '~': return {41, true}, true
	case '<': return {51, true}, true
	case '>': return {52, true}, true
	}
	return {}, false
}

named_key :: proc(n: string) -> (code: u32, ok: bool) {
	switch n {
	case "enter", "return": return 28, true
	case "tab": return 15, true
	case "esc", "escape": return 1, true
	case "backspace": return 14, true
	case "space": return 57, true
	case "up": return 103, true
	case "down": return 108, true
	case "left": return 105, true
	case "right": return 106, true
	case "pageup": return 104, true
	case "pagedown": return 109, true
	case "home": return 102, true
	case "end": return 107, true
	case "delete": return 111, true
	}
	if len(n) == 1 {
		k, kok := key_of(n[0])
		if kok do return k.code, true
	}
	return 0, false
}

set_mods :: proc(shift, ctrl: bool, alt := false) {
	m: u32 = 0
	if shift do m |= 1 // Shift
	if ctrl do m |= 4 // Control
	if alt do m |= 8 // Mod1, Alt
	wl.zwp_virtual_keyboard_v1_modifiers(vkbd, m, 0, 0, 0)
	wl.display_flush(display)
	pause(15)
}

pause :: proc(ms: int) {
	wl.display_roundtrip(display)
	time.sleep(time.Duration(ms) * time.Millisecond)
}

press :: proc(code: u32, shift, ctrl: bool, alt := false) {
	if shift || ctrl || alt do set_mods(shift, ctrl, alt)
	wl.zwp_virtual_keyboard_v1_key(vkbd, now_ms(), code, 1)
	wl.display_flush(display)
	pause(12)
	wl.zwp_virtual_keyboard_v1_key(vkbd, now_ms(), code, 0)
	wl.display_flush(display)
	pause(12)
	if shift || ctrl || alt do set_mods(false, false)
}

pointer_to :: proc(x, y: int) {
	wl.zwlr_virtual_pointer_v1_motion_absolute(vptr, now_ms(), u32(max(x, 0)), u32(max(y, 0)), width, height)
	wl.zwlr_virtual_pointer_v1_frame(vptr)
	wl.display_flush(display)
}

button :: proc(code: u32, down: bool) {
	wl.zwlr_virtual_pointer_v1_button(vptr, now_ms(), code, down ? 1 : 0)
	wl.zwlr_virtual_pointer_v1_frame(vptr)
	wl.display_flush(display)
}

arg_int :: proc(args: []string, i: int) -> int {
	if i >= len(args) {
		fmt.eprintln("vinput: a number is missing")
		os.exit(2)
	}
	v, ok := strconv.parse_int(args[i])
	if !ok {
		fmt.eprintln("vinput: not a number:", args[i])
		os.exit(2)
	}
	return v
}

run :: proc(c: []string) {
	if len(c) == 0 do return
	switch c[0] {
	case "move":
		pointer_to(arg_int(c, 1), arg_int(c, 2))
		pause(20)
	case "click", "rclick":
		btn: u32 = c[0] == "click" ? 0x110 : 0x111
		pointer_to(arg_int(c, 1), arg_int(c, 2))
		pause(40)
		button(btn, true)
		pause(30)
		button(btn, false)
		pause(20)
	case "down":
		pointer_to(arg_int(c, 1), arg_int(c, 2))
		pause(40)
		button(0x110, true)
		pause(20)
	case "up":
		button(0x110, false)
		pause(20)
	case "scroll":
		n := arg_int(c, 1)
		t := now_ms()
		wl.zwlr_virtual_pointer_v1_axis_source(vptr, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_WHEEL)
		wl.zwlr_virtual_pointer_v1_axis(vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL, wl.fixed_from_f64(f64(n) * 15))
		wl.zwlr_virtual_pointer_v1_axis_discrete(vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL, wl.fixed_from_f64(f64(n) * 15), i32(n))
		wl.zwlr_virtual_pointer_v1_frame(vptr)
		wl.display_flush(display)
		pause(20)
	case "type":
		if len(c) < 2 do return
		text := strings.join(c[1:], " ")
		for ch in transmute([]u8)text {
			k, ok := key_of(ch)
			if !ok {
				fmt.eprintln("vinput: no key for", rune(ch))
				continue
			}
			press(k.code, k.shift, false)
		}
	case "key":
		if len(c) < 2 do return
		name := c[1]
		shift, ctrl, alt := false, false, false
		for {
			if strings.has_prefix(name, "ctrl+") {
				ctrl = true
				name = name[5:]
			} else if strings.has_prefix(name, "alt+") {
				alt = true
				name = name[4:]
			} else if strings.has_prefix(name, "shift+") {
				shift = true
				name = name[6:]
			} else do break
		}
		code, ok := named_key(name)
		if !ok {
			fmt.eprintln("vinput: no such key:", name)
			os.exit(2)
		}
		press(code, shift, ctrl, alt)
	case "sleep":
		pause(arg_int(c, 1))
	case:
		fmt.eprintln("vinput: no such command:", c[0])
		os.exit(2)
	}
}

// one line: commands separated by " , "; "type" takes the rest of its part as the text
run_line :: proc(line: string) {
	for part in strings.split(line, " , ", context.temp_allocator) {
		p := strings.trim_space(part)
		if strings.has_prefix(p, "type ") {
			run({"type", p[5:]})
		} else {
			run(strings.fields(p, context.temp_allocator))
		}
	}
}

main :: proc() {
	args := os.args[1:]
	for len(args) >= 2 && (args[0] == "-W" || args[0] == "-H") {
		v := u32(arg_int(args, 1))
		if args[0] == "-W" do width = v
		else do height = v
		args = args[2:]
	}
	if len(args) == 0 {
		fmt.eprintln("usage: vinput [-W w] [-H h] COMMAND ARG... [, COMMAND ARG...]")
		os.exit(2)
	}
	display = wl.display_connect(nil)
	if display == nil {
		fmt.eprintln("vinput: no Wayland display (WAYLAND_DISPLAY)")
		os.exit(1)
	}
	reg := wl.wl_display_get_registry(display)
	wl.wl_registry_add_listener(reg, &registry_listener, nil)
	wl.display_roundtrip(display)
	if seat == nil || vptr_mgr == nil || vkbd_mgr == nil {
		fmt.eprintln("vinput: the compositor lacks wl_seat, zwlr_virtual_pointer_manager_v1 or zwp_virtual_keyboard_manager_v1")
		os.exit(1)
	}
	vptr = wl.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(vptr_mgr, seat)
	vkbd = wl.zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(vkbd_mgr, seat)

	// the keymap: plain US
	ctx := xkb_context_new(0)
	names := Xkb_Rule_Names{layout = "us"}
	km := xkb_keymap_new_from_names(ctx, &names, 0)
	if km == nil {
		fmt.eprintln("vinput: no US keymap (xkeyboard-config missing?)")
		os.exit(1)
	}
	text := xkb_keymap_get_as_string(km, 1)
	n := len(string(text)) + 1
	fd, err := linux.memfd_create("vinput-keymap", {})
	if err != nil {
		fmt.eprintln("vinput: memfd_create failed")
		os.exit(1)
	}
	linux.ftruncate(fd, i64(n))
	linux.write(fd, (cast([^]u8)rawptr(text))[:n])
	wl.zwp_virtual_keyboard_v1_keymap(vkbd, 1, i32(fd), u32(n))
	wl.display_roundtrip(display)
	time.sleep(50 * time.Millisecond)

	if args[0] == "serve" {
		r: bufio.Reader
		bufio.reader_init(&r, os.to_stream(os.stdin))
		for {
			line, err := bufio.reader_read_string(&r, '\n')
			if err != nil do break
			run_line(strings.trim_space(line))
			fmt.println("ok")
		}
		return
	}
	cmd := make([dynamic]string)
	for a in args {
		if a == "," {
			run(cmd[:])
			clear(&cmd)
		} else do append(&cmd, a)
	}
	run(cmd[:])
	wl.display_roundtrip(display)
}
