// wlr-screencopy-unstable-v1 (version 3): the output's pixels from a
// compositor without ext-image-copy-capture-v1 (sway before 1.10, as in
// Ubuntu 24.04 and Debian 13). Written by hand in the shape of
// protocols_gecko.odin, from wlroots' protocol/wlr-screencopy-unstable-v1.xml.
package wl

// ---- zwlr_screencopy_manager_v1 (version 3)
Zwlr_Screencopy_Manager_V1 :: struct {}
@(private) _zwlr_screencopy_manager_v1_requests_0_types: [3]^Interface
@(private) _zwlr_screencopy_manager_v1_requests_1_types: [7]^Interface
@(private) _zwlr_screencopy_manager_v1_requests := [3]Message{
	{"capture_output", "nio", &_zwlr_screencopy_manager_v1_requests_0_types[0]},
	{"capture_output_region", "nioiiii", &_zwlr_screencopy_manager_v1_requests_1_types[0]},
	{"destroy", "", nil},
}
zwlr_screencopy_manager_v1_interface: Interface = {"zwlr_screencopy_manager_v1", 3, 3, &_zwlr_screencopy_manager_v1_requests[0], 0, nil}

zwlr_screencopy_manager_v1_capture_output :: proc "contextless" (self: ^Zwlr_Screencopy_Manager_V1, overlay_cursor: i32, output: ^Wl_Output) -> ^Zwlr_Screencopy_Frame_V1 {
	args: [3]Argument
	args[0].o = nil
	args[1].i = overlay_cursor
	args[2].o = rawptr(output)
	return cast(^Zwlr_Screencopy_Frame_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &zwlr_screencopy_frame_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_screencopy_manager_v1_destroy :: proc "contextless" (self: ^Zwlr_Screencopy_Manager_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}

// ---- zwlr_screencopy_frame_v1 (version 3)
Zwlr_Screencopy_Frame_V1 :: struct {}
@(private) _zwlr_screencopy_frame_v1_requests_0_types: [1]^Interface
@(private) _zwlr_screencopy_frame_v1_requests_2_types: [1]^Interface
@(private) _zwlr_screencopy_frame_v1_requests := [3]Message{
	{"copy", "o", &_zwlr_screencopy_frame_v1_requests_0_types[0]},
	{"destroy", "", nil},
	{"copy_with_damage", "2o", &_zwlr_screencopy_frame_v1_requests_2_types[0]},
}
@(private) _zwlr_screencopy_frame_v1_events_none: [4]^Interface
@(private) _zwlr_screencopy_frame_v1_events := [7]Message{
	{"buffer", "uuuu", &_zwlr_screencopy_frame_v1_events_none[0]},
	{"flags", "u", &_zwlr_screencopy_frame_v1_events_none[0]},
	{"ready", "uuu", &_zwlr_screencopy_frame_v1_events_none[0]},
	{"failed", "", nil},
	{"damage", "2uuuu", &_zwlr_screencopy_frame_v1_events_none[0]},
	{"linux_dmabuf", "3uuu", &_zwlr_screencopy_frame_v1_events_none[0]},
	{"buffer_done", "3", nil},
}
zwlr_screencopy_frame_v1_interface: Interface = {"zwlr_screencopy_frame_v1", 3, 3, &_zwlr_screencopy_frame_v1_requests[0], 7, &_zwlr_screencopy_frame_v1_events[0]}

Zwlr_Screencopy_Frame_V1_Listener :: struct {
	buffer:       proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1, format: u32, width: u32, height: u32, stride: u32),
	flags:        proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1, flags: u32),
	ready:        proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1, tv_sec_hi: u32, tv_sec_lo: u32, tv_nsec: u32),
	failed:       proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1),
	damage:       proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1, x: u32, y: u32, width: u32, height: u32),
	linux_dmabuf: proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1, format: u32, width: u32, height: u32),
	buffer_done:  proc "c" (data: rawptr, self: ^Zwlr_Screencopy_Frame_V1),
}
zwlr_screencopy_frame_v1_add_listener :: proc "contextless" (self: ^Zwlr_Screencopy_Frame_V1, l: ^Zwlr_Screencopy_Frame_V1_Listener, data: rawptr) -> i32 {
	return proxy_add_listener(cast(^Proxy)self, cast(rawptr)l, data)
}
zwlr_screencopy_frame_v1_copy :: proc "contextless" (self: ^Zwlr_Screencopy_Frame_V1, buffer: ^Wl_Buffer) {
	args: [1]Argument
	args[0].o = rawptr(buffer)
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_screencopy_frame_v1_destroy :: proc "contextless" (self: ^Zwlr_Screencopy_Frame_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
zwlr_screencopy_frame_v1_copy_with_damage :: proc "contextless" (self: ^Zwlr_Screencopy_Frame_V1, buffer: ^Wl_Buffer) {
	args: [1]Argument
	args[0].o = rawptr(buffer)
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}

@(init, private)
_init_types_screencopy :: proc "contextless" () {
	_zwlr_screencopy_manager_v1_requests_0_types[0] = &zwlr_screencopy_frame_v1_interface
	_zwlr_screencopy_manager_v1_requests_0_types[2] = &wl_output_interface
	_zwlr_screencopy_manager_v1_requests_1_types[0] = &zwlr_screencopy_frame_v1_interface
	_zwlr_screencopy_manager_v1_requests_1_types[2] = &wl_output_interface
	_zwlr_screencopy_frame_v1_requests_0_types[0] = &wl_buffer_interface
	_zwlr_screencopy_frame_v1_requests_2_types[0] = &wl_buffer_interface
}
