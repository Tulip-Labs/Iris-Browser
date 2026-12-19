// The engine's window on the pages: Iris is a Wayland client of its own
// private nested compositor (headless sway), and iris-engine is another.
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


Nested :: struct {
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
	// a compositor without ext-image-copy-capture (sway before 1.10): wlr-screencopy
	sc_mgr:   ^wl.Zwlr_Screencopy_Manager_V1,
	sc_frame: ^wl.Zwlr_Screencopy_Frame_V1,
	sc_mode:  bool,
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
	// what the capture loop costs (the statistics line, nested_stats)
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

nest: Nested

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
			nest.shm = cast(^wl.Wl_Shm)wl.wl_registry_bind(r, name, &wl.wl_shm_interface, 1)
		case "wl_seat":
			if nest.seat == nil do nest.seat = cast(^wl.Wl_Seat)wl.wl_registry_bind(r, name, &wl.wl_seat_interface, 1)
		case "wl_output":
			if nest.output == nil do nest.output = cast(^wl.Wl_Output)wl.wl_registry_bind(r, name, &wl.wl_output_interface, 1)
		case "ext_output_image_capture_source_manager_v1":
			nest.src_mgr = cast(^wl.Ext_Output_Image_Capture_Source_Manager_V1)wl.wl_registry_bind(r, name, &wl.ext_output_image_capture_source_manager_v1_interface, 1)
		case "ext_image_copy_capture_manager_v1":
			nest.cap_mgr = cast(^wl.Ext_Image_Copy_Capture_Manager_V1)wl.wl_registry_bind(r, name, &wl.ext_image_copy_capture_manager_v1_interface, 1)
		case "zwlr_virtual_pointer_manager_v1":
			nest.vptr_mgr = cast(^wl.Zwlr_Virtual_Pointer_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwlr_virtual_pointer_manager_v1_interface, min(version, 2))
		case "zwlr_screencopy_manager_v1":
			nest.sc_mgr = cast(^wl.Zwlr_Screencopy_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwlr_screencopy_manager_v1_interface, min(version, 3))
		case "zwp_virtual_keyboard_manager_v1":
			nest.vkbd_mgr = cast(^wl.Zwp_Virtual_Keyboard_Manager_V1)wl.wl_registry_bind(r, name, &wl.zwp_virtual_keyboard_manager_v1_interface, 1)
		}
	},
	global_remove = proc "c" (data: rawptr, r: ^wl.Wl_Registry, name: u32) {},
}

/// connects to the nested compositor's socket (an absolute path) and sets
/// up capture and input; false (with the reason logged) when it cannot
nested_connect :: proc(socket: string) -> bool {
	nest.display = wl.display_connect(strings.clone_to_cstring(socket, context.temp_allocator))
	if nest.display == nil do return false
	nest.registry = wl.wl_display_get_registry(nest.display)
	wl.wl_registry_add_listener(nest.registry, &registry_listener, nil)
	wl.display_roundtrip(nest.display)
	missing := make([dynamic]string, context.temp_allocator)
	if nest.shm == nil do append(&missing, "wl_shm")
	if nest.output == nil do append(&missing, "wl_output")
	nest.sc_mode = (nest.src_mgr == nil || nest.cap_mgr == nil) && nest.sc_mgr != nil
	if !nest.sc_mode {
		if nest.src_mgr == nil do append(&missing, "ext_output_image_capture_source_manager_v1")
		if nest.cap_mgr == nil do append(&missing, "ext_image_copy_capture_manager_v1")
	}
	if nest.seat == nil do append(&missing, "wl_seat")
	if nest.vptr_mgr == nil do append(&missing, "zwlr_virtual_pointer_manager_v1")
	if nest.vkbd_mgr == nil do append(&missing, "zwp_virtual_keyboard_manager_v1")
	if len(missing) > 0 {
		engine_log("the nested compositor lacks: %s", strings.join(missing[:], ", ", context.temp_allocator))
		return false
	}
	nest.vptr = wl.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(nest.vptr_mgr, nest.seat)
	nest.vkbd = wl.zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(nest.vkbd_mgr, nest.seat)
	if nest.sc_mode {
		engine_log("capture: wlr-screencopy (the compositor has no ext-image-copy-capture)")
		nest.constraints = true
	} else {
		nest.source = wl.ext_output_image_capture_source_manager_v1_create_source(nest.src_mgr, nest.output)
		nest.session = wl.ext_image_copy_capture_manager_v1_create_session(nest.cap_mgr, nest.source, 0)
		wl.ext_image_copy_capture_session_v1_add_listener(nest.session, &session_listener, nil)
	}
	nest.need_full = true
	nest.t_start = mono_s()
	wl.display_flush(nest.display)
	nest.glib_src = g_unix_fd_add_full(G_PRIORITY_DEFAULT, wl.display_get_fd(nest.display), G_IO_IN | G_IO_HUP | G_IO_ERR, proc "c" (fd: i32, cond: u32, data: rawptr) -> gboolean {
		context = main_context
		return nest_pump(cond) ? 1 : 0
	}, nil, nil)
	nest_send_keymap()
	return true
}

@(private="file") nest_pump :: proc(cond: u32) -> bool {
	if nest.display == nil do return false
	if cond & (G_IO_HUP | G_IO_ERR) != 0 && cond & G_IO_IN == 0 {
		engine_nested_gone("the nested compositor closed its socket")
		return false
	}
	for wl.display_prepare_read(nest.display) != 0 {
		if wl.display_dispatch_pending(nest.display) < 0 do break
	}
	if wl.display_read_events(nest.display) < 0 {
		engine_nested_gone("reading from the nested compositor failed")
		return false
	}
	if wl.display_dispatch_pending(nest.display) < 0 {
		engine_nested_gone("the nested compositor sent something wrong")
		return false
	}
	wl.display_flush(nest.display)
	return true
}

nested_close :: proc() {
	if nest.display == nil do return
	if nest.glib_src != 0 do g_source_remove(nest.glib_src)
	if nest.wait_timer != 0 do g_source_remove(nest.wait_timer)
	nest.glib_src, nest.wait_timer = 0, 0
	// (the compositor is going too: no need to say goodbye object by object)
	wl.display_disconnect(nest.display)
	nest.display = nil
	nest.frame, nest.session, nest.buffer = nil, nil, nil
}

// ---------------------------------------------------------------- the capture session

@(private="file") session_listener := wl.Ext_Image_Copy_Capture_Session_V1_Listener {
	buffer_size = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, width, height: u32) {
		nest.want_w, nest.want_h = width, height
	},
	shm_format = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, f: u32) {
		// XRGB8888 first (no alpha to carry), then ARGB8888: both are BGRA bytes
		if f == wl.WL_SHM_FORMAT_XRGB8888 || (f == wl.WL_SHM_FORMAT_ARGB8888 && !nest.have_fmt) {
			nest.want_fmt, nest.have_fmt = f, true
		}
	},
	// what the compositor could give as DMA-BUF: noted, not used (see nest_make_buffer)
	dmabuf_device = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, device: ^wl.Array) {
		nest.dmabuf_device = true
	},
	dmabuf_format = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1, f: u32, modifiers: ^wl.Array) {
		nest.dmabuf_formats += 1
	},
	done = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1) {
		context = main_context
		nest_constraints()
	},
	stopped = proc "c" (data: rawptr, s: ^wl.Ext_Image_Copy_Capture_Session_V1) {
		context = main_context
		nest.stopped = true
		engine_log("capture: the session stopped")
	},
}

@(private="file") nest_constraints :: proc() {
	if !nest.have_fmt || nest.want_w == 0 || nest.want_h == 0 {
		engine_log("capture: no usable shared-memory format (%d x %d)", nest.want_w, nest.want_h)
		return
	}
	if nest.buffer == nil || nest.bw != i32(nest.want_w) || nest.bh != i32(nest.want_h) || nest.format != nest.want_fmt {
		nest_make_buffer()
	}
	nest.constraints = true
	nest_capture_request()
}

@(private="file") nest_make_buffer :: proc() {
	if nest.buffer != nil {
		wl.wl_buffer_destroy(nest.buffer)
		linux.munmap(nest.mem, nest.mem_size)
		nest.buffer, nest.mem = nil, nil
	}
	w, h := i32(nest.want_w), i32(nest.want_h)
	stride := w * 4
	size := uint(stride) * uint(h)
	fd, err := linux.memfd_create("iris-engine-frame", {.CLOEXEC})
	if err != nil do return
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(size)) != nil do return
	mem, merr := linux.mmap(0, size, {.READ}, {.SHARED}, fd, 0)
	if merr != nil do return
	pool := wl.wl_shm_create_pool(nest.shm, i32(fd), i32(size))
	nest.buffer = wl.wl_shm_pool_create_buffer(pool, 0, w, h, stride, nest.want_fmt)
	wl.wl_shm_pool_destroy(pool)
	nest.mem, nest.mem_size = cast([^]u8)mem, size
	nest.bw, nest.bh, nest.stride, nest.format = w, h, stride, nest.want_fmt
	nest.need_full = true
	// The frame goes compositor -> this shared-memory buffer -> glTexSubImage2D (the damaged
	// rectangles only): two copies of the changed pixels, none through Rust or Mojo, no
	// glReadPixels. A DMA-BUF path (the compositor renders into a buffer Iris imports
	// with EGL_EXT_image_dma_buf_import: no copy at all) needs a compositor that can
	// allocate one, which a headless sway on the software renderer cannot; it is not
	// written, because it could not be tested here. The log says what the compositor offers.
	engine_log("capture: path=shm buffer %d x %d, format %s; the compositor offers dmabuf: device=%v formats=%d (not used)", w, h, nest.format == wl.WL_SHM_FORMAT_XRGB8888 ? "XRGB8888" : "ARGB8888", nest.dmabuf_device, nest.dmabuf_formats)
}

/// the page that shows what the nested compositor shows (the tab on screen)
@(private="file") nest_target :: proc() -> ^Page {
	return engine_shown_page()
}

/// asks for the next frame when there is a page to show it in and Iris is
/// done with the last one
nest_capture_request :: proc() {
	if nest.sc_mode {
		sc_request()
		return
	}
	if nest.frame != nil || nest.buffer == nil || !nest.constraints || nest.stopped || nest.wait_present do return
	if nest_target() == nil do return // nothing shows it: no frames, no work
	f := wl.ext_image_copy_capture_session_v1_create_frame(nest.session)
	wl.ext_image_copy_capture_frame_v1_add_listener(f, &frame_listener, nil)
	wl.ext_image_copy_capture_frame_v1_attach_buffer(f, nest.buffer)
	// without damage the compositor waits for the output to change; the
	// whole buffer asks for the output as it is now
	if nest.need_full {
		wl.ext_image_copy_capture_frame_v1_damage_buffer(f, 0, 0, nest.bw, nest.bh)
		nest.need_full = false
	}
	wl.ext_image_copy_capture_frame_v1_capture(f)
	nest.req_t = mono_s()
	nest.frame = f
	wl.display_flush(nest.display)
}

@(private="file") frame_listener := wl.Ext_Image_Copy_Capture_Frame_V1_Listener {
	transform = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, t: u32) {},
	damage = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, x, y, w, h: i32) {
		context = main_context
		append(&nest.damage, [4]i32{x, y, w, h})
	},
	presentation_time = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, hi, lo, ns: u32) {},
	ready = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1) {
		context = main_context
		nest_frame_ready(f)
	},
	failed = proc "c" (data: rawptr, f: ^wl.Ext_Image_Copy_Capture_Frame_V1, reason: u32) {
		context = main_context
		wl.ext_image_copy_capture_frame_v1_destroy(f)
		nest.frame = nil
		clear(&nest.damage)
		nest.need_full = true
		// reason 1: the constraints changed (the session says so, before or after
		// this); 2: unknown; 3: stopped. Asked again a moment later in every case
		// (after the constraints, so the new buffer is the one attached)
		if !nest.stopped do after(reason == 1 ? 5 : 50, proc(_: rawptr) { nest_capture_request() }, nil)
	},
}

@(private="file") nest_frame_ready :: proc(f: ^wl.Ext_Image_Copy_Capture_Frame_V1) {
	wl.ext_image_copy_capture_frame_v1_destroy(f)
	nest.frame = nil
	nest_frame_done()
}

@(private="file") nest_frame_done :: proc() {
	nest.frames += 1
	now := mono_s()
	if nest.req_t > 0 {
		w := (now - nest.req_t) * 1000
		nest.cap_wait_sum += w
		nest.cap_wait_max = max(nest.cap_wait_max, w)
		nest.cap_n += 1
	}
	if nest.input_t0 > 0 {
		append(&nest.latencies, (now - nest.input_t0) * 1000)
		nest.input_t0 = 0
	}
	p := nest_target()
	if p == nil {
		clear(&nest.damage)
		return
	}
	nest.rects += len(nest.damage)
	for r in nest.damage do nest.rect_px += int(r[2]) * int(r[3])
	nest_upload(p)
	clear(&nest.damage)
	t1 := mono_s()
	nest.up_sum += (t1 - now) * 1000
	nest.up_max = max(nest.up_max, (t1 - now) * 1000)
	if nest.unpresented == 0 do nest.ready_t = t1
	nest.unpresented += 1
	if nest.unpresented >= 2 {
		// Iris has two frames it has not drawn: the capture waits for it
		// (frames nobody sees are not worth the copies)
		nest.wait_present = true
		if nest.wait_timer == 0 {
			// a window that is not drawing (hidden) never presents: the capture
			// must not stop for good
			nest.wait_timer = after(250, proc(_: rawptr) {
				nest.wait_timer = 0
				if nest.wait_present {
					nest.wait_present = false
					nest.unpresented = 0
					nest_capture_request()
				}
			}, nil)
		}
	}
	// (one frame ahead of the drawing: the next is asked for now, so the
	// compositor, the copy and Iris's drawing overlap instead of taking turns)
	if p.on_frame != nil do p.on_frame(p)
	if !nest.wait_present do nest_capture_request()
}

// ---------------------------------------------------------------- wlr-screencopy

@(private="file") sc_request :: proc() {
	if nest.sc_frame != nil || nest.stopped || nest.wait_present do return
	if nest_target() == nil do return
	f := wl.zwlr_screencopy_manager_v1_capture_output(nest.sc_mgr, 0, nest.output)
	wl.zwlr_screencopy_frame_v1_add_listener(f, &sc_listener, nil)
	nest.sc_frame = f
	nest.req_t = mono_s()
	wl.display_flush(nest.display)
}

@(private="file") sc_listener := wl.Zwlr_Screencopy_Frame_V1_Listener {
	buffer = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1, format, width, height, stride: u32) {
		if format == wl.WL_SHM_FORMAT_XRGB8888 || format == wl.WL_SHM_FORMAT_ARGB8888 {
			nest.want_w, nest.want_h, nest.want_fmt, nest.have_fmt = width, height, format, true
		}
	},
	flags = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1, flags: u32) {},
	linux_dmabuf = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1, format, width, height: u32) {},
	buffer_done = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1) {
		context = main_context
		sc_copy(f)
	},
	damage = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1, x, y, w, h: u32) {
		context = main_context
		append(&nest.damage, [4]i32{i32(x), i32(y), i32(w), i32(h)})
	},
	ready = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1, hi, lo, ns: u32) {
		context = main_context
		wl.zwlr_screencopy_frame_v1_destroy(f)
		nest.sc_frame = nil
		nest_frame_done()
	},
	failed = proc "c" (data: rawptr, f: ^wl.Zwlr_Screencopy_Frame_V1) {
		context = main_context
		wl.zwlr_screencopy_frame_v1_destroy(f)
		nest.sc_frame = nil
		clear(&nest.damage)
		nest.need_full = true
		after(50, proc(_: rawptr) { nest_capture_request() }, nil)
	},
}

@(private="file") sc_copy :: proc(f: ^wl.Zwlr_Screencopy_Frame_V1) {
	if !nest.have_fmt || nest.want_w == 0 do return
	if nest.buffer == nil || nest.bw != i32(nest.want_w) || nest.bh != i32(nest.want_h) || nest.format != nest.want_fmt {
		nest_make_buffer()
	}
	if nest.need_full {
		// now, whatever changed: a new page or a new size
		wl.zwlr_screencopy_frame_v1_copy(f, nest.buffer)
		nest.need_full = false
	} else {
		// waits until something on the output changes: a still page costs nothing
		wl.zwlr_screencopy_frame_v1_copy_with_damage(f, nest.buffer)
	}
	wl.display_flush(nest.display)
}

/// Iris drew a frame: the capture may go on
nest_presented :: proc() {
	if nest.unpresented > 0 {
		nest.pres_sum += (mono_s() - nest.ready_t) * 1000
		nest.pres_n += 1
	}
	nest.unpresented = 0
	if !nest.wait_present do return
	nest.wait_present = false
	if nest.wait_timer != 0 {
		g_source_remove(nest.wait_timer)
		nest.wait_timer = 0
	}
	nest_capture_request()
}

/// the second's cost of the capture loop, as a piece of the statistics line
nested_stats :: proc() -> string {
	s := ""
	if nest.cap_n > 0 {
		s = fmt.tprintf(" cap_wait_ms_avg=%.1f cap_wait_ms_max=%.1f cap_up_ms_avg=%.2f cap_up_ms_max=%.2f cap_present_wait_ms_avg=%.1f cap_rects_per_frame=%.1f cap_px_per_frame=%d",
			nest.cap_wait_sum / f64(nest.cap_n), nest.cap_wait_max, nest.up_sum / f64(nest.cap_n), nest.up_max,
			nest.pres_n > 0 ? nest.pres_sum / f64(nest.pres_n) : 0, f64(nest.rects) / f64(nest.cap_n), nest.rect_px / nest.cap_n)
	}
	nest.cap_wait_sum, nest.cap_wait_max, nest.cap_n, nest.up_sum, nest.up_max, nest.pres_sum, nest.pres_n, nest.rects, nest.rect_px = 0, 0, 0, 0, 0, 0, 0, 0, 0
	return s
}

/// the buffer's changed rectangles (or all of it) into the page's texture
@(private="file") nest_upload :: proc(p: ^Page) {
	if nest.mem == nil do return
	w, h := nest.bw, nest.bh
	full := p.tex.id == 0 || !p.tex.owned || p.tex.w != w || p.tex.h != h || p.full || len(nest.damage) == 0
	if full {
		texture_upload(&p.tex, nest.mem, w, h, nest.stride)
		if nest.format == wl.WL_SHM_FORMAT_XRGB8888 {
			// no alpha in the bytes: read it as opaque
			gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_SWIZZLE_A, i32(gl.ONE))
		}
		p.full = false
		nest.full_uploads += 1
		nest.upload_px += int(w) * int(h)
	} else {
		gl.BindTexture(gl.TEXTURE_2D, p.tex.id)
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, w)
		for r in nest.damage {
			x0, y0 := clamp(r[0], 0, w), clamp(r[1], 0, h)
			x1, y1 := clamp(r[0] + r[2], 0, w), clamp(r[1] + r[3], 0, h)
			if x1 <= x0 || y1 <= y0 do continue
			gl.PixelStorei(gl.UNPACK_SKIP_PIXELS, x0)
			gl.PixelStorei(gl.UNPACK_SKIP_ROWS, y0)
			gl.TexSubImage2D(gl.TEXTURE_2D, 0, x0, y0, x1 - x0, y1 - y0, gl.RGBA, gl.UNSIGNED_BYTE, nest.mem)
			nest.upload_px += int(x1 - x0) * int(y1 - y0)
		}
		gl.PixelStorei(gl.UNPACK_SKIP_PIXELS, 0)
		gl.PixelStorei(gl.UNPACK_SKIP_ROWS, 0)
		gl.PixelStorei(gl.UNPACK_ROW_LENGTH, 0)
	}
	nest.uploads += 1
}

/// the next frame must be the whole output (a different tab now shows)
nest_want_full :: proc() {
	nest.need_full = true
	// a capture already asked for without it: its damage is only part
	if nest.display != nil && nest.frame == nil && nest.sc_frame == nil do nest_capture_request()
}

// ---------------------------------------------------------------- input

/// a pointer position in the page: device pixels from its top left corner
nest_pointer_to :: proc(x, y: f64) {
	if nest.vptr == nil || nest.bw <= 0 do return
	px := u32(clamp(i32(math.round(x)), 0, nest.bw - 1))
	py := u32(clamp(i32(math.round(y)), 0, nest.bh - 1))
	wl.zwlr_virtual_pointer_v1_motion_absolute(nest.vptr, now_ms(), px, py, u32(nest.bw), u32(nest.bh))
	wl.zwlr_virtual_pointer_v1_frame(nest.vptr)
	wl.display_flush(nest.display)
}

/// a button (1 left, 2 middle, 3 right) pressed or let go
nest_pointer_button :: proc(button: u32, pressed: bool) {
	if nest.vptr == nil do return
	code := u32(0x110) // BTN_LEFT
	switch button {
	case 2: code = 0x112
	case 3: code = 0x111
	case 8: code = 0x113
	case 9: code = 0x114
	}
	wl.zwlr_virtual_pointer_v1_button(nest.vptr, now_ms(), code, pressed ? 1 : 0)
	wl.zwlr_virtual_pointer_v1_frame(nest.vptr)
	wl.display_flush(nest.display)
	if pressed do nest.input_t0 = mono_s()
}

/// scrolling: dx, dy in logical pixels (down and right positive); a wheel
/// gives whole notches too, a touchpad (precise) smooth values and an end
nest_pointer_scroll :: proc(dx, dy: f64, precise: bool, stop: bool) {
	if nest.vptr == nil do return
	t := now_ms()
	wl.zwlr_virtual_pointer_v1_axis_source(nest.vptr, precise ? wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_FINGER : wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_WHEEL)
	if stop {
		wl.zwlr_virtual_pointer_v1_axis_stop(nest.vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL)
		wl.zwlr_virtual_pointer_v1_axis_stop(nest.vptr, t, wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_HORIZONTAL_SCROLL)
	}
	axes := [2]struct{ axis: u32, v: f64 }{{wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_HORIZONTAL_SCROLL, dx}, {wl.ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL, dy}}
	for a in axes {
		if a.v == 0 do continue
		wl.zwlr_virtual_pointer_v1_axis(nest.vptr, t, a.axis, wl.fixed_from_f64(a.v))
		if !precise {
			steps := i32(math.round(a.v / 15))
			if steps == 0 do steps = a.v > 0 ? 1 : -1
			wl.zwlr_virtual_pointer_v1_axis_discrete(nest.vptr, t, a.axis, wl.fixed_from_f64(a.v), steps)
		}
	}
	wl.zwlr_virtual_pointer_v1_frame(nest.vptr)
	wl.display_flush(nest.display)
}

/// Iris's keymap (the compositor's, as plat read it) becomes the nested
/// keyboard's: the same keys give the same letters
nested_set_keymap :: proc(format: u32, fd: i32, size: u32) {
	if size == 0 || size > 1 << 22 do return
	mem, err := linux.mmap(0, uint(size), {.READ}, {.PRIVATE}, linux.Fd(fd), 0)
	if err != nil do return
	nested_set_keymap_bytes((cast([^]u8)mem)[:size])
	linux.munmap(mem, uint(size))
}

/// the same, from text plat kept: Iris's window gets its keymap while it
/// opens, before the engine can ask for it
nested_set_keymap_bytes :: proc(text: []u8) {
	if len(text) == 0 do return
	delete(nest.keymap)
	nest.keymap = make([]u8, len(text))
	copy(nest.keymap, text)
	nest.have_keymap = true
	nest.keymap_sent = false
	engine_log("keymap from Iris's window: %d bytes", len(text))
	nest_send_keymap()
}

@(private="file") nest_send_keymap :: proc() {
	if nest.vkbd == nil || !nest.have_keymap || nest.keymap_sent do return
	fd, err := linux.memfd_create("iris-engine-keymap", {.CLOEXEC})
	if err != nil do return
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(len(nest.keymap))) != nil do return
	n, werr := linux.write(fd, nest.keymap)
	if werr != nil || n != len(nest.keymap) do return
	wl.zwp_virtual_keyboard_v1_keymap(nest.vkbd, 1, i32(fd), u32(len(nest.keymap)))
	nest.keymap_sent = true
	wl.zwp_virtual_keyboard_v1_modifiers(nest.vkbd, nest.mods[0], nest.mods[1], nest.mods[2], nest.mods[3])
	wl.display_flush(nest.display)
}

/// the modifier state Iris got from its own compositor
nested_set_modifiers :: proc(dep, lat, lock, group: u32) {
	nest.mods = {dep, lat, lock, group}
	if nest.vkbd == nil || !nest.keymap_sent do return
	wl.zwp_virtual_keyboard_v1_modifiers(nest.vkbd, dep, lat, lock, group)
	wl.display_flush(nest.display)
}

/// a key by its xkb keycode (evdev's + 8)
nest_key :: proc(code: u32, pressed: bool) {
	nest.keys_seen += 1
	if nest.keys_seen <= 40 do engine_log("key to the nested keyboard: code=%d pressed=%v (vkbd=%v keymap_sent=%v)", code, pressed, nest.vkbd != nil, nest.keymap_sent)
	if nest.vkbd == nil || !nest.keymap_sent || code < 8 do return
	wl.zwp_virtual_keyboard_v1_key(nest.vkbd, now_ms(), code - 8, pressed ? 1 : 0)
	wl.display_flush(nest.display)
	if pressed do nest.input_t0 = mono_s()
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

sway_command :: proc(path, command: string, done: proc(ok: bool) = nil) -> bool {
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
		engine_log("sway: no answer to %s", r.command)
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
		if !ok do engine_log("sway: %s -> %s", r.command, text)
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

