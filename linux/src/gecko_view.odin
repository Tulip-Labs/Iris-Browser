// The Gecko engine's window on the page: Iris is a Wayland client of its own
// private nested compositor (headless sway), and Firefox or Zen is another.
//
// Pixels. ext-image-copy-capture-v1 on the nested output: the compositor
// writes into one shared-memory buffer only when something on the output
// changed (a capture that has nothing new waits, so a still page costs no
// work at all), says which rectangles changed, and Iris sends just those
// into the page's texture. The next capture is asked for when Iris has
// drawn the last one (its frame callback), so a slow window slows the
// capture down and does not queue frames. The output is exactly the page's
// rectangle in device pixels at Iris's own scale, so the texture is drawn
// one to one.
//
// Input. zwlr_virtual_pointer_v1 and zwp_virtual_keyboard_v1 speak to the
// nested compositor as a pointer and a keyboard; the keyboard has Iris's own
// keymap, so layouts, dead keys and AltGr are the user's.
//
// Not done: DMA-BUF frames (needs a GPU render node and GBM; CI has none to
// prove it on, so shared memory is all that is here).
package iris

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sys/linux"
import gl "vendor:OpenGL"
import wl "../wl"

when ENGINE_GECKO {

Gecko_Wl :: struct {
	display:  ^wl.Wl_Display,
	registry: ^wl.Wl_Registry,
	shm:      ^wl.Wl_Shm,
	seat:     ^wl.Wl_Seat,
	output:   ^wl.Wl_Output,
	src_mgr:  ^wl.Ext_Output_Image_Capture_Source_Manager_V1,
	cap_mgr:  ^wl.Ext_Image_Copy_Capture_Manager_V1,
	vptr_mgr: ^wl.Zwlr_Virtual_Pointer_Manager_V1,
	vkbd_mgr: ^wl.Zwp_Virtual_Keyboard_Manager_V1,
	vptr:     ^wl.Zwlr_Virtual_Pointer_V1,
	vkbd:     ^wl.Zwp_Virtual_Keyboard_V1,
	source:   ^wl.Ext_Image_Capture_Source_V1,
	session:  ^wl.Ext_Image_Copy_Capture_Session_V1,
	frame:    ^wl.Ext_Image_Copy_Capture_Frame_V1,
	glib_src: u32,

	// the capture buffer
	buffer:   ^wl.Wl_Buffer,
	mem:      [^]u8,
	mem_size: uint,
	bw, bh:   i32, // its size (device pixels)
	stride:   i32,
	format:   u32,
	// what the session last asked for
	want_w, want_h: u32,
	want_fmt: u32,
	have_fmt: bool,
	constraints: bool,
	stopped:  bool,
	/// the next capture asks for the whole output (a new buffer, a new page)
	need_full: bool,
	damage:   [dynamic][4]i32,
	/// a frame was uploaded and Iris has not drawn it yet: the next capture waits
	wait_present: bool,
	wait_timer: u32,
	/// the pointer is where (device pixels); the keyboard's modifiers last sent
	have_keymap: bool,
	keymap:   []u8,
	keymap_sent: bool,
	// what the capture loop costs (the statistics line, gecko_capture_take)
	req_t, ready_t:     f64,
	cap_wait_sum:       f64, // ms from asking for a frame to its arrival
	cap_wait_max:       f64,
	cap_n:              int,
	up_sum, up_max:     f64, // ms the upload took (the changed rectangles)
	pres_sum:           f64, // ms from a frame arriving to Iris having drawn it
	pres_n:             int,
	rects, rect_px:     int, // damage rectangles and their pixels, over the frames of the second
	unpresented:        int, // frames uploaded since Iris last drew
	mods:     [4]u32,
	dmabuf_device:  bool,
	keys_seen:      int,
	dmabuf_formats: int,

	// numbers for CI (IRIS_GECKO_STATS)
	frames, uploads: int,
	upload_px: int,
	full_uploads: int,
	input_t0: f64, // when the last click or key went to the page
	latencies: [dynamic]f64,
	t_start: f64,
}

gw: Gecko_Wl

@(private="file") now_ms :: proc() -> u32 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return u32(ts.time_sec * 1000 + ts.time_nsec / 1_000_000)
}

/// the monotonic clock in seconds (latency numbers)
mono_s :: proc() -> f64 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return f64(ts.time_sec) + f64(ts.time_nsec) / 1e9
}

// ---------------------------------------------------------------- connecting

@(private="file") registry_listener := wl.Wl_Registry_Listener {
	global = proc "c" (data: rawptr, r: ^wl.Wl_Registry, name: u32, iface: cstring, version: u32) {
		context = main_context
		switch string(iface) {
		case "wl_shm":
			gw.shm = cast(^wl.Wl_Shm)wl.wl_registry_bind(r, name, &wl.wl_shm_interface, 1)
		case "wl_seat":
			if gw.seat == nil do gw.seat = cast(^wl.Wl_Seat)wl.wl_registry_bind(r, name, &wl.wl_seat_interface, 1)
		case "wl_output":
			if gw.output == nil do gw.output = cast(^wl.Wl_Output)wl.wl_registry_bind(r, name, &wl.wl_output_interface, 1)
		case "ext_output_image_capture_source_manager_v1":
			gw.src_mgr = cast(^wl.Ext_Output_Image_Capture_Source_Manager_V1)wl.wl_registry_bind(r, name, &wl.ext_output_image_capture_source_manager_v1_interface, 1)
		case "ext_image_copy_capture_manager_v1":
			gw.cap_mgr = cast(^wl.Ext_Image_Copy_Capture_Manager_V1)wl.wl_registry_bind(r, name, &wl.ext_image_copy_capture_manager_v1_interface, 1)
		case "zwlr_virtual_pointer_manager_v1":
			gw.vptr_mgr = cast(^wl.Zwlr_Virtual_Pointer_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwlr_virtual_pointer_manager_v1_interface, min(version, 2))
		case "zwp_virtual_keyboard_manager_v1":
			gw.vkbd_mgr = cast(^wl.Zwp_Virtual_Keyboard_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwp_virtual_keyboard_manager_v1_interface, 1)
		}
	},
	global_remove = proc "c" (data: rawptr, r: ^wl.Wl_Registry, name: u32) {},
}

/// connects to the nested compositor's socket (an absolute path) and sets
/// up capture and input; false (with the reason logged) when it cannot
gecko_wl_connect :: proc(socket: string) -> bool {
	gw.display = wl.display_connect(strings.clone_to_cstring(socket, context.temp_allocator))
	if gw.display == nil do return false
	gw.registry = wl.wl_display_get_registry(gw.display)
	wl.wl_registry_add_listener(gw.registry, &registry_listener, nil)
	wl.display_roundtrip(gw.display)
	missing := make([dynamic]string, context.temp_allocator)
	if gw.shm == nil do append(&missing, "wl_shm")
	if gw.output == nil do append(&missing, "wl_output")
	if gw.src_mgr == nil do append(&missing, "ext_output_image_capture_source_manager_v1")
	if gw.cap_mgr == nil do append(&missing, "ext_image_copy_capture_manager_v1")
	if gw.seat == nil do append(&missing, "wl_seat")
	if gw.vptr_mgr == nil do append(&missing, "zwlr_virtual_pointer_manager_v1")
	if gw.vkbd_mgr == nil do append(&missing, "zwp_virtual_keyboard_manager_v1")
	if len(missing) > 0 {
		gecko_log("the nested compositor lacks: %s", strings.join(missing[:], ", ", context.temp_allocator))
		return false
	}
	gw.vptr = wl.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(gw.vptr_mgr, gw.seat)
	gw.vkbd = wl.zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(gw.vkbd_mgr, gw.seat)
	gw.source = wl.ext_output_image_capture_source_manager_v1_create_source(gw.src_mgr, gw.output)
	gw.session = wl.ext_image_copy_capture_manager_v1_create_session(gw.cap_mgr, gw.source, 0)
	wl.ext_image_copy_capture_session_v1_add_listener(gw.session, &session_listener, nil)
	gw.need_full = true
	gw.t_start = mono_s()
	wl.display_flush(gw.display)
	gw.glib_src = g_unix_fd_add_full(G_PRIORITY_DEFAULT, wl.display_get_fd(gw.display), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
		context = main_context
		return gw_pump(cond) ? 1 : 0
	}, nil, nil)
	gw_send_keymap()
	return true
}

@(private="file") gw_pump :: proc(cond: u32) -> bool {
	if gw.display == nil do return false
	if cond & (G_IO_HUP | G_IO_ERR) != 0 && cond & G_IO_IN == 0 {
		gecko_nested_gone("the nested compositor closed its socket")
		return false
	}
	m := ui_busy_start()
	defer ui_busy_stop(.Capture, m)
	for wl.display_prepare_read(gw.display) != 0 {
		if wl.display_dispatch_pending(gw.display) < 0 do break
	}
	if wl.display_read_events(gw.display) < 0 {
		gecko_nested_gone("reading from the nested compositor failed")
		return false
	}
	if wl.display_dispatch_pending(gw.display) < 0 {
		gecko_nested_gone("the nested compositor sent something wrong")
		return false
	}
	wl.display_flush(gw.display)
	return true
}

gecko_wl_close :: proc() {
	if gw.display == nil do return
	if gw.glib_src != 0 do g_source_remove(gw.glib_src)
	if gw.wait_timer != 0 do g_source_remove(gw.wait_timer)
	gw.glib_src, gw.wait_timer = 0, 0
	// (the compositor is going too: no need to say goodbye object by object)
	wl.display_disconnect(gw.display)
	gw.display = nil
	gw.frame, gw.session, gw.buffer = nil, nil, nil
}

// ---------------------------------------------------------------- the capture session

@(private="file") session_listener := wl.Ext_Image_Copy_Capture_Session_V1_Listener {
	buffer_size = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, width, height: u32) {
		gw.want_w, gw.want_h = width, height
	},
	shm_format = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, f: u32) {
		// XRGB8888 first (no alpha to carry), then ARGB8888: both are BGRA bytes
		if f == wl.WL_SHM_FORMAT_XRGB8888 || (f == wl.WL_SHM_FORMAT_ARGB8888 && !gw.have_fmt) {
			gw.want_fmt, gw.have_fmt = f, true
		}
	},
	// what the compositor could give as DMA-BUF: noted, not used (see gw_make_buffer)
	dmabuf_device = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, device: ^wl.Array) {
		gw.dmabuf_device = true
	},
	dmabuf_format = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, f: u32, modifiers: ^wl.Array) {
		gw.dmabuf_formats += 1
	},
	done = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1) {
		context = main_context
		gw_constraints()
	},
	stopped = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1) {
		context = main_context
		gw.stopped = true
		gecko_log("capture: the session stopped")
	},
}

@(private="file") gw_constraints :: proc() {
	if !gw.have_fmt || gw.want_w == 0 || gw.want_h == 0 {
		gecko_log("capture: no usable shared-memory format (%d x %d)", gw.want_w, gw.want_h)
		return
	}
	if gw.buffer == nil || gw.bw != i32(gw.want_w) || gw.bh != i32(gw.want_h) || gw.format != gw.want_fmt {
		gw_make_buffer()
	}
	gw.constraints = true
	gw_capture_request()
}

@(private="file") gw_make_buffer :: proc() {
	if gw.buffer != nil {
		wl.wl_buffer_destroy(gw.buffer)
		linux.munmap(gw.mem, gw.mem_size)
		gw.buffer, gw.mem = nil, nil
	}
	w, h := i32(gw.want_w), i32(gw.want_h)
	stride := w * 4
	size := uint(stride) * uint(h)
	fd, err := linux.memfd_create("iris-gecko-frame", {.CLOEXEC})
	if err != nil do return
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(size)) != nil do return
	mem, merr := linux.mmap(0, size, {.READ}, {.SHARED}, fd, 0)
	if merr != nil do return
	pool := wl.wl_shm_create_pool(gw.shm, i32(fd), i32(size))
	gw.buffer = wl.wl_shm_pool_create_buffer(pool, 0, w, h, stride, gw.want_fmt)
	wl.wl_shm_pool_destroy(pool)
	gw.mem, gw.mem_size = cast([^]u8)mem, size
	gw.bw, gw.bh, gw.stride, gw.format = w, h, stride, gw.want_fmt
	gw.need_full = true
	// The frame goes compositor -> this shared-memory buffer -> glTexSubImage2D (the damaged
	// rectangles only): two copies of the changed pixels, none through Rust or Mojo, no
	// glReadPixels. A DMA-BUF path (the compositor renders into a buffer Iris imports
	// with EGL_EXT_image_dma_buf_import: no copy at all) needs a compositor that can
	// allocate one, which a headless sway on the software renderer cannot; it is not
	// written, because it could not be tested here. The log says what the compositor offers.
	gecko_log("capture: path=shm buffer %d x %d, format %s; the compositor offers dmabuf: device=%v formats=%d (not used)", w, h, gw.format == wl.WL_SHM_FORMAT_XRGB8888 ? "XRGB8888" : "ARGB8888", gw.dmabuf_device, gw.dmabuf_formats)
}

/// the page that shows what the nested compositor shows (the tab on screen)
@(private="file") gw_target :: proc() -> ^Page {
	return gecko_shown_page()
}

/// asks for the next frame when there is a page to show it in and Iris is
/// done with the last one
gw_capture_request :: proc() {
	if gw.frame != nil || gw.buffer == nil || !gw.constraints || gw.stopped || gw.wait_present do return
	if gw_target() == nil do return // nothing shows it: no frames, no work
	f := wl.ext_image_copy_capture_session_v1_create_frame(gw.session)
	wl.ext_image_copy_capture_frame_v1_add_listener(f, &frame_listener, nil)
	wl.ext_image_copy_capture_frame_v1_attach_buffer(f, gw.buffer)
	// without damage the compositor waits for the output to change; the
	// whole buffer asks for the output as it is now
	if gw.need_full {
		wl.ext_image_copy_capture_frame_v1_damage_buffer(f, 0, 0, gw.bw, gw.bh)
		gw.need_full = false
	}
	wl.ext_image_copy_capture_frame_v1_capture(f)
	gw.req_t = mono_s()
	gw.frame = f
	wl.display_flush(gw.display)
}

@(private="file") frame_listener := wl.Ext_Image_Copy_Capture_Frame_V1_Listener {
	transform = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, t: u32) {},
	damage = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, x, y, w, h: i32) {
		context = main_context
		append(&gw.damage, [4]i32{x, y, w, h})
	},
	presentation_time = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, hi, lo, ns: u32) {},
	ready = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1) {
		context = main_context
		gw_frame_ready(f)
	},
	failed = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, reason: u32) {
		context = main_context
		wl.ext_image_copy_capture_frame_v1_destroy(f)
		gw.frame = nil
		clear(&gw.damage)
		gw.need_full = true
		// reason 1: the constraints changed (the session says so, before or after
		// this); 2: unknown; 3: stopped. Asked again a moment later in every case
		// (after the constraints, so the new buffer is the one attached)
		if !gw.stopped do after(reason == 1 ? 5 : 50, proc(_: rawptr) { gw_capture_request() }, nil)
	},
}

@(private="file") gw_frame_ready :: proc(f: ^wl.Ext_Image_Copy_Capture_Frame_V1) {
	wl.ext_image_copy_capture_frame_v1_destroy(f)
	gw.frame = nil
	gw.frames += 1
	now := mono_s()
	if gw.req_t > 0 {
		w := (now - gw.req_t) * 1000
		gw.cap_wait_sum += w
		gw.cap_wait_max = max(gw.cap_wait_max, w)
		gw.cap_n += 1
	}
	if gw.input_t0 > 0 {
		append(&gw.latencies, (now - gw.input_t0) * 1000)
		gw.input_t0 = 0
	}
	p := gw_target()
	if p == nil {
		clear(&gw.damage)
		return
	}
	gw.rects += len(gw.damage)
	for r in gw.damage do gw.rect_px += int(r[2]) * int(r[3])
	gw_upload(p)
	clear(&gw.damage)
	t1 := mono_s()
	gw.up_sum += (t1 - now) * 1000
	gw.up_max = max(gw.up_max, (t1 - now) * 1000)
	if gw.unpresented == 0 do gw.ready_t = t1
	gw.unpresented += 1
	if gw.unpresented >= 2 {
		// Iris has two frames it has not drawn: the capture waits for it
		// (frames nobody sees are not worth the copies)
		gw.wait_present = true
		if gw.wait_timer == 0 {
			// a window that is not drawing (hidden) never presents: the capture
			// must not stop for good
			gw.wait_timer = after(250, proc(_: rawptr) {
				gw.wait_timer = 0
				if gw.wait_present {
					gw.wait_present = false
					gw.unpresented = 0
					gw_capture_request()
				}
			}, nil)
		}
	}
	// (one frame ahead of the drawing: the next is asked for now, so the
	// compositor, the copy and Iris's drawing overlap instead of taking turns)
	if p.on_frame != nil do p.on_frame(p)
	if !gw.wait_present do gw_capture_request()
}

/// Iris drew a frame: the capture may go on
gw_presented :: proc() {
	if gw.unpresented > 0 {
		gw.pres_sum += (mono_s() - gw.ready_t) * 1000
		gw.pres_n += 1
	}
	gw.unpresented = 0
	if !gw.wait_present do return
	gw.wait_present = false
	if gw.wait_timer != 0 {
		g_source_remove(gw.wait_timer)
		gw.wait_timer = 0
	}
	gw_capture_request()
}

/// the second's cost of the capture loop, as a piece of the statistics line
gecko_capture_take :: proc() -> string {
	s := ""
	if gw.cap_n > 0 {
		s = fmt.tprintf(" cap_wait_ms_avg=%.1f cap_wait_ms_max=%.1f cap_up_ms_avg=%.2f cap_up_ms_max=%.2f cap_present_wait_ms_avg=%.1f cap_rects_per_frame=%.1f cap_px_per_frame=%d",
			gw.cap_wait_sum / f64(gw.cap_n), gw.cap_wait_max, gw.up_sum / f64(gw.cap_n), gw.up_max,
			gw.pres_n > 0 ? gw.pres_sum / f64(gw.pres_n) : 0, f64(gw.rects) / f64(gw.cap_n), gw.rect_px / gw.cap_n)
	}
	gw.cap_wait_sum, gw.cap_wait_max, gw.cap_n, gw.up_sum, gw.up_max, gw.pres_sum, gw.pres_n, gw.rects, gw.rect_px = 0, 0, 0, 0, 0, 0, 0, 0, 0
	return s
}

/// the buffer's changed rectangles (or all of it) into the page's texture
@(private="file") gw_upload :: proc(p: ^Page) {
	if gw.mem == nil do return
	w, h := gw.bw, gw.bh
	full := p.tex.id == 0 || !p.tex.owned || p.tex.w != w || p.tex.h != h || p.full || len(gw.damage) == 0
	if full {
		texture_upload(&p.tex, gw.mem, w, h, gw.stride)
		if gw.format == wl.WL_SHM_FORMAT_XRGB8888 {
			// no alpha in the bytes: read it as opaque
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_SWIZZLE_A, i32(gl.ONE))
		}
		p.full = false
		gw.full_uploads += 1
		gw.upload_px += int(w) * int(h)
	} else {
		gl.BindTexture(gl.TEXTURE_2D, p.tex.id)
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, w)
		for r in gw.damage {
			x0, y0 := clamp(r[0], 0, w), clamp(r[1], 0, h)
			x1, y1 := clamp(r[0] + r[2], 0, w), clamp(r[1] + r[3], 0, h)
			if x1 <= x0 || y1 <= y0 do continue
			gl.PixelStorei(gl.UNPACK_SKIP_PIXELS, x0)
			gl.PixelStorei(gl.UNPACK_SKIP_ROWS, y0)
			gl.TexSubImage2D(gl.TEXTURE_2D, 0, x0, y0, x1 - x0, y1 - y0, gl.RGBA, gl.UNSIGNED_BYTE, gw.mem)
			gw.upload_px += int(x1 - x0) * int(y1 - y0)
		}
		gl.PixelStorei(gl.UNPACK_SKIP_PIXELS, 0)
		gl.PixelStorei(gl.UNPACK_SKIP_ROWS, 0)
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, 0)
	}
	gw.uploads += 1
}

/// the next frame must be the whole output (a different tab now shows)
gw_want_full :: proc() {
	gw.need_full = true
	// a capture already asked for without it: its damage is only part
	if gw.display != nil && gw.frame == nil do gw_capture_request()
}

// ---------------------------------------------------------------- input

/// a pointer position in the page: device pixels from its top left corner
gw_pointer_to :: proc(x, y: f64) {
	if gw.vptr == nil || gw.bw <= 0 do return
	px := u32(clamp(i32(math.round(x)), 0, gw.bw - 1))
	py := u32(clamp(i32(math.round(y)), 0, gw.bh - 1))
	wl.zwlr_virtual_pointer_v1_motion_absolute(gw.vptr, now_ms(), px, py, u32(gw.bw), u32(gw.bh))
	wl.zwlr_virtual_pointer_v1_frame(gw.vptr)
	wl.display_flush(gw.display)
}

/// a button (1 left, 2 middle, 3 right) pressed or let go
gw_pointer_button :: proc(button: u32, pressed: bool) {
	if gw.vptr == nil do return
	code := u32(0x110) // BTN_LEFT
	switch button {
	case 2: code = 0x112
	case 3: code = 0x111
	case 8: code = 0x113
	case 9: code = 0x114
	}
	wl.zwlr_virtual_pointer_v1_button(gw.vptr, now_ms(), code, pressed ? 1 : 0)
	wl.zwlr_virtual_pointer_v1_frame(gw.vptr)
	wl.display_flush(gw.display)
	if pressed do gw.input_t0 = mono_s()
}

/// scrolling: dx, dy in logical pixels (down and right positive); a wheel
/// gives whole notches too, a touchpad (precise) smooth values and an end
gw_pointer_scroll :: proc(dx, dy: f64, precise: bool, stop: bool) {
	if gw.vptr == nil do return
	t := now_ms()
	wl.zwlr_virtual_pointer_v1_axis_source(gw.vptr, precise ? wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_FINGER : wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_WHEEL)
	if stop {
		wl.zwlr_virtual_pointer_v1_axis_stop(gw.vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL)
		wl.zwlr_virtual_pointer_v1_axis_stop(gw.vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_HORIZONTAL_SCROLL)
	}
	axes := [2]struct{ axis: u32, v: f64 }{{wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_HORIZONTAL_SCROLL, dx}, {wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL, dy}}
	for a in axes {
		if a.v == 0 do continue
		wl.zwlr_virtual_pointer_v1_axis(gw.vptr, t, a.axis, wl.fixed_from_f64(a.v))
		if !precise {
			steps := i32(math.round(a.v / 15))
			if steps == 0 do steps = a.v > 0 ? 1 : -1
			wl.zwlr_virtual_pointer_v1_axis_discrete(gw.vptr, t, a.axis, wl.fixed_from_f64(a.v), steps)
		}
	}
	wl.zwlr_virtual_pointer_v1_frame(gw.vptr)
	wl.display_flush(gw.display)
}

/// Iris's keymap (the compositor's, as plat read it) becomes the nested
/// keyboard's: the same keys give the same letters
gecko_set_keymap :: proc(format: u32, fd: i32, size: u32) {
	if size == 0 || size > 1 << 22 do return
	mem, err := linux.mmap(0, uint(size), {.READ}, {.PRIVATE}, linux.Fd(fd), 0)
	if err != nil do return
	gecko_set_keymap_bytes((cast([^]u8)mem)[:size])
	linux.munmap(mem, uint(size))
}

/// the same, from text plat kept: Iris's window gets its keymap while it
/// opens, before the engine can ask for it
gecko_set_keymap_bytes :: proc(text: []u8) {
	if len(text) == 0 do return
	delete(gw.keymap)
	gw.keymap = make([]u8, len(text))
	copy(gw.keymap, text)
	gw.have_keymap = true
	gw.keymap_sent = false
	gecko_log("keymap from Iris's window: %d bytes", len(text))
	gw_send_keymap()
}

@(private="file") gw_send_keymap :: proc() {
	if gw.vkbd == nil || !gw.have_keymap || gw.keymap_sent do return
	fd, err := linux.memfd_create("iris-gecko-keymap", {.CLOEXEC})
	if err != nil do return
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(len(gw.keymap))) != nil do return
	n, werr := linux.write(fd, gw.keymap)
	if werr != nil || n != len(gw.keymap) do return
	wl.zwp_virtual_keyboard_v1_keymap(gw.vkbd, 1, i32(fd), u32(len(gw.keymap)))
	gw.keymap_sent = true
	wl.zwp_virtual_keyboard_v1_modifiers(gw.vkbd, gw.mods[0], gw.mods[1], gw.mods[2], gw.mods[3])
	wl.display_flush(gw.display)
}

/// the modifier state Iris got from its own compositor
gecko_set_modifiers :: proc(dep, lat, lock, group: u32) {
	gw.mods = {dep, lat, lock, group}
	if gw.vkbd == nil || !gw.keymap_sent do return
	wl.zwp_virtual_keyboard_v1_modifiers(gw.vkbd, dep, lat, lock, group)
	wl.display_flush(gw.display)
}

/// a key by its xkb keycode (evdev's + 8)
gw_key :: proc(code: u32, pressed: bool) {
	gw.keys_seen += 1
	if gw.keys_seen <= 40 do gecko_log("key to the nested keyboard: code=%d pressed=%v (vkbd=%v keymap_sent=%v)", code, pressed, gw.vkbd != nil, gw.keymap_sent)
	if gw.vkbd == nil || !gw.keymap_sent || code < 8 do return
	wl.zwp_virtual_keyboard_v1_key(gw.vkbd, now_ms(), code - 8, pressed ? 1 : 0)
	wl.display_flush(gw.display)
	if pressed do gw.input_t0 = mono_s()
}

// ---------------------------------------------------------------- sway's own control socket

/// a command for the nested sway (i3's IPC: "i3-ipc", length, type 0, text).
/// It is sent at once and the answer comes later, from the loop: the window
/// thread never waits for the compositor (which may be busy drawing a page).
/// done is told whether sway said it worked (after the answer, or 2 s).
Sway_Req :: struct {
	fd:      linux.Fd,
	command: string,
	src:     u32,
	timer:   u32,
	done:    proc(ok: bool),
}

gecko_sway_command :: proc(path, command: string, done: proc(ok: bool) = nil) -> bool {
	if len(path) == 0 do return false
	addr: linux.Sock_Addr_Un
	if len(path) >= len(addr.sun_path) do return false
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	fd, err := linux.socket(.UNIX, .STREAM, {.CLOEXEC, .NONBLOCK}, .UNSPECIFIED)
	if err != nil do return false
	if linux.connect(fd, &addr) != nil {
		linux.close(fd)
		return false
	}
	hdr: [14]u8
	copy(hdr[:6], "i3-ipc")
	(cast(^u32)&hdr[6])^ = u32(len(command))
	(cast(^u32)&hdr[10])^ = 0
	msg := make([]u8, 14 + len(command), context.temp_allocator)
	copy(msg, hdr[:])
	copy(msg[14:], command)
	// one small write on a fresh socket
	n, werr := linux.write(fd, msg)
	if werr != nil || n != len(msg) {
		linux.close(fd)
		return false
	}
	r := new(Sway_Req)
	r^ = {fd = fd, command = strings.clone(command), done = done}
	r.src = g_unix_fd_add_full(G_PRIORITY_DEFAULT, i32(fd), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
		context = main_context
		r := cast(^Sway_Req)data
		r.src = 0 // returning 0 removes it
		sway_answer(r)
		return 0
	}, r, nil)
	r.timer = g_timeout_add_full(G_PRIORITY_DEFAULT, 2000, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		r := cast(^Sway_Req)d
		r.timer = 0
		gecko_log("sway: no answer to %s", r.command)
		sway_finish(r, false)
		return 0
	}, r, nil)
	return true
}

@(private="file") sway_answer :: proc(r: ^Sway_Req) {
	buf: [4096]u8
	got, rerr := linux.read(r.fd, buf[:])
	ok := false
	if rerr == nil && got > 14 {
		text := string(buf[14:got])
		ok = strings.contains(text, `"success":true`) || strings.contains(text, `"success": true`)
		if !ok do gecko_log("sway: %s -> %s", r.command, text)
	}
	sway_finish(r, ok)
}

@(private="file") sway_finish :: proc(r: ^Sway_Req, ok: bool) {
	if r.src != 0 do g_source_remove(r.src)
	if r.timer != 0 do g_source_remove(r.timer)
	linux.close(r.fd)
	if r.done != nil do r.done(ok)
	delete(r.command)
	free(r)
}

} // when ENGINE_GECKO
