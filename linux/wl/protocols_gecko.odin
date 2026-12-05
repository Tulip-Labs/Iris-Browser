// The Wayland protocols the Gecko engine (src/gecko_*.odin) speaks to its
// private nested compositor, beyond protocols.odin's:
//   ext-image-capture-source-v1 and ext-image-copy-capture-v1 (the output's
//     pixels, damage by damage), cut out unchanged from shell/wl/protocols_shell.odin,
//     which tools/gen_wayland.nim made from the protocol XML (CI compares
//     them with wayland-scanner's: nim r tools/abi_wayland.nim)
//   wlr-virtual-pointer-unstable-v1 and virtual-keyboard-unstable-v1 (input
//     into that compositor), written by hand in the same shape from
//     linux/protocols/*.xml
package wl

// ---- ext_image_capture_source_v1 (version 1)
Ext_Image_Capture_Source_V1 :: struct {}
@(private) _ext_image_capture_source_v1_requests := [1]Message{
	{"destroy", "", nil},
}
ext_image_capture_source_v1_interface: Interface = {"ext_image_capture_source_v1", 1, 1, &_ext_image_capture_source_v1_requests[0], 0, nil}
ext_image_capture_source_v1_destroy :: proc "contextless" (self: ^Ext_Image_Capture_Source_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ext_image_capture_source_v1_set_user_data :: proc "contextless" (self: ^Ext_Image_Capture_Source_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_image_capture_source_v1_get_user_data :: proc "contextless" (self: ^Ext_Image_Capture_Source_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_image_capture_source_v1_get_version :: proc "contextless" (self: ^Ext_Image_Capture_Source_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }

// ---- ext_output_image_capture_source_manager_v1 (version 1)
Ext_Output_Image_Capture_Source_Manager_V1 :: struct {}
@(private) _ext_output_image_capture_source_manager_v1_requests_0_types: [2]^Interface
@(private) _ext_output_image_capture_source_manager_v1_requests := [2]Message{
	{"create_source", "no", &_ext_output_image_capture_source_manager_v1_requests_0_types[0]},
	{"destroy", "", nil},
}
ext_output_image_capture_source_manager_v1_interface: Interface = {"ext_output_image_capture_source_manager_v1", 1, 2, &_ext_output_image_capture_source_manager_v1_requests[0], 0, nil}
ext_output_image_capture_source_manager_v1_create_source :: proc "contextless" (self: ^Ext_Output_Image_Capture_Source_Manager_V1, output: ^Wl_Output) -> ^Ext_Image_Capture_Source_V1 {
	args: [2]Argument
	args[0].o = nil
	args[1].o = rawptr(output)
	return cast(^Ext_Image_Capture_Source_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &ext_image_capture_source_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_output_image_capture_source_manager_v1_destroy :: proc "contextless" (self: ^Ext_Output_Image_Capture_Source_Manager_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ext_output_image_capture_source_manager_v1_set_user_data :: proc "contextless" (self: ^Ext_Output_Image_Capture_Source_Manager_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_output_image_capture_source_manager_v1_get_user_data :: proc "contextless" (self: ^Ext_Output_Image_Capture_Source_Manager_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_output_image_capture_source_manager_v1_get_version :: proc "contextless" (self: ^Ext_Output_Image_Capture_Source_Manager_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }

// ---- ext_image_copy_capture_manager_v1 (version 1)
Ext_Image_Copy_Capture_Manager_V1 :: struct {}
@(private) _ext_image_copy_capture_manager_v1_requests_0_types: [3]^Interface
@(private) _ext_image_copy_capture_manager_v1_requests_1_types: [3]^Interface
@(private) _ext_image_copy_capture_manager_v1_requests := [3]Message{
	{"create_session", "nou", &_ext_image_copy_capture_manager_v1_requests_0_types[0]},
	{"create_pointer_cursor_session", "noo", &_ext_image_copy_capture_manager_v1_requests_1_types[0]},
	{"destroy", "", nil},
}
ext_image_copy_capture_manager_v1_interface: Interface = {"ext_image_copy_capture_manager_v1", 1, 3, &_ext_image_copy_capture_manager_v1_requests[0], 0, nil}
ext_image_copy_capture_manager_v1_create_session :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1, source: ^Ext_Image_Capture_Source_V1, options: u32) -> ^Ext_Image_Copy_Capture_Session_V1 {
	args: [3]Argument
	args[0].o = nil
	args[1].o = rawptr(source)
	args[2].u = options
	return cast(^Ext_Image_Copy_Capture_Session_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &ext_image_copy_capture_session_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_image_copy_capture_manager_v1_create_pointer_cursor_session :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1, source: ^Ext_Image_Capture_Source_V1, pointer: ^Wl_Pointer) -> ^Ext_Image_Copy_Capture_Cursor_Session_V1 {
	args: [3]Argument
	args[0].o = nil
	args[1].o = rawptr(source)
	args[2].o = rawptr(pointer)
	return cast(^Ext_Image_Copy_Capture_Cursor_Session_V1)proxy_marshal_array_flags(cast(^Proxy)self, 1, &ext_image_copy_capture_cursor_session_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_image_copy_capture_manager_v1_destroy :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ext_image_copy_capture_manager_v1_set_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_image_copy_capture_manager_v1_get_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_image_copy_capture_manager_v1_get_version :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Manager_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }
EXT_IMAGE_COPY_CAPTURE_MANAGER_V1_ERROR_INVALID_OPTION :: 1
EXT_IMAGE_COPY_CAPTURE_MANAGER_V1_OPTIONS_PAINT_CURSORS :: 1

// ---- ext_image_copy_capture_session_v1 (version 1)
Ext_Image_Copy_Capture_Session_V1 :: struct {}
@(private) _ext_image_copy_capture_session_v1_requests_0_types: [1]^Interface
@(private) _ext_image_copy_capture_session_v1_requests := [2]Message{
	{"create_frame", "n", &_ext_image_copy_capture_session_v1_requests_0_types[0]},
	{"destroy", "", nil},
}
@(private) _ext_image_copy_capture_session_v1_events_0_types: [2]^Interface
@(private) _ext_image_copy_capture_session_v1_events_1_types: [1]^Interface
@(private) _ext_image_copy_capture_session_v1_events_2_types: [1]^Interface
@(private) _ext_image_copy_capture_session_v1_events_3_types: [2]^Interface
@(private) _ext_image_copy_capture_session_v1_events := [6]Message{
	{"buffer_size", "uu", &_ext_image_copy_capture_session_v1_events_0_types[0]},
	{"shm_format", "u", &_ext_image_copy_capture_session_v1_events_1_types[0]},
	{"dmabuf_device", "a", &_ext_image_copy_capture_session_v1_events_2_types[0]},
	{"dmabuf_format", "ua", &_ext_image_copy_capture_session_v1_events_3_types[0]},
	{"done", "", nil},
	{"stopped", "", nil},
}
ext_image_copy_capture_session_v1_interface: Interface = {"ext_image_copy_capture_session_v1", 1, 2, &_ext_image_copy_capture_session_v1_requests[0], 6, &_ext_image_copy_capture_session_v1_events[0]}
ext_image_copy_capture_session_v1_create_frame :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1) -> ^Ext_Image_Copy_Capture_Frame_V1 {
	args: [1]Argument
	args[0].o = nil
	return cast(^Ext_Image_Copy_Capture_Frame_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &ext_image_copy_capture_frame_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_image_copy_capture_session_v1_destroy :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
Ext_Image_Copy_Capture_Session_V1_Listener :: struct {
	buffer_size: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1, width: u32, height: u32),
	shm_format: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1, shm_format: u32),
	dmabuf_device: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1, device: ^Array),
	dmabuf_format: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1, dmabuf_format: u32, modifiers: ^Array),
	done: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1),
	stopped: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Session_V1),
}
ext_image_copy_capture_session_v1_add_listener :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1, l: ^Ext_Image_Copy_Capture_Session_V1_Listener, data: rawptr) -> i32 {
	return proxy_add_listener(cast(^Proxy)self, cast(rawptr)l, data)
}
ext_image_copy_capture_session_v1_set_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_image_copy_capture_session_v1_get_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_image_copy_capture_session_v1_get_version :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Session_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }

// ---- ext_image_copy_capture_frame_v1 (version 1)
Ext_Image_Copy_Capture_Frame_V1 :: struct {}
@(private) _ext_image_copy_capture_frame_v1_requests_1_types: [1]^Interface
@(private) _ext_image_copy_capture_frame_v1_requests_2_types: [4]^Interface
@(private) _ext_image_copy_capture_frame_v1_requests := [4]Message{
	{"destroy", "", nil},
	{"attach_buffer", "o", &_ext_image_copy_capture_frame_v1_requests_1_types[0]},
	{"damage_buffer", "iiii", &_ext_image_copy_capture_frame_v1_requests_2_types[0]},
	{"capture", "", nil},
}
@(private) _ext_image_copy_capture_frame_v1_events_0_types: [1]^Interface
@(private) _ext_image_copy_capture_frame_v1_events_1_types: [4]^Interface
@(private) _ext_image_copy_capture_frame_v1_events_2_types: [3]^Interface
@(private) _ext_image_copy_capture_frame_v1_events_4_types: [1]^Interface
@(private) _ext_image_copy_capture_frame_v1_events := [5]Message{
	{"transform", "u", &_ext_image_copy_capture_frame_v1_events_0_types[0]},
	{"damage", "iiii", &_ext_image_copy_capture_frame_v1_events_1_types[0]},
	{"presentation_time", "uuu", &_ext_image_copy_capture_frame_v1_events_2_types[0]},
	{"ready", "", nil},
	{"failed", "u", &_ext_image_copy_capture_frame_v1_events_4_types[0]},
}
ext_image_copy_capture_frame_v1_interface: Interface = {"ext_image_copy_capture_frame_v1", 1, 4, &_ext_image_copy_capture_frame_v1_requests[0], 5, &_ext_image_copy_capture_frame_v1_events[0]}
ext_image_copy_capture_frame_v1_destroy :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ext_image_copy_capture_frame_v1_attach_buffer :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1, buffer: ^Wl_Buffer) {
	args: [1]Argument
	args[0].o = rawptr(buffer)
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_image_copy_capture_frame_v1_damage_buffer :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1, x: i32, y: i32, width: i32, height: i32) {
	args: [4]Argument
	args[0].i = x
	args[1].i = y
	args[2].i = width
	args[3].i = height
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
ext_image_copy_capture_frame_v1_capture :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 3, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
Ext_Image_Copy_Capture_Frame_V1_Listener :: struct {
	transform: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Frame_V1, transform: u32),
	damage: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Frame_V1, x: i32, y: i32, width: i32, height: i32),
	presentation_time: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Frame_V1, tv_sec_hi: u32, tv_sec_lo: u32, tv_nsec: u32),
	ready: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Frame_V1),
	failed: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Frame_V1, reason: u32),
}
ext_image_copy_capture_frame_v1_add_listener :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1, l: ^Ext_Image_Copy_Capture_Frame_V1_Listener, data: rawptr) -> i32 {
	return proxy_add_listener(cast(^Proxy)self, cast(rawptr)l, data)
}
ext_image_copy_capture_frame_v1_set_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_image_copy_capture_frame_v1_get_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_image_copy_capture_frame_v1_get_version :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Frame_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_ERROR_NO_BUFFER :: 1
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_ERROR_INVALID_BUFFER_DAMAGE :: 2
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_ERROR_ALREADY_CAPTURED :: 3
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_UNKNOWN :: 0
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_BUFFER_CONSTRAINTS :: 1
EXT_IMAGE_COPY_CAPTURE_FRAME_V1_FAILURE_REASON_STOPPED :: 2

// ---- ext_image_copy_capture_cursor_session_v1 (version 1)
Ext_Image_Copy_Capture_Cursor_Session_V1 :: struct {}
@(private) _ext_image_copy_capture_cursor_session_v1_requests_1_types: [1]^Interface
@(private) _ext_image_copy_capture_cursor_session_v1_requests := [2]Message{
	{"destroy", "", nil},
	{"get_capture_session", "n", &_ext_image_copy_capture_cursor_session_v1_requests_1_types[0]},
}
@(private) _ext_image_copy_capture_cursor_session_v1_events_2_types: [2]^Interface
@(private) _ext_image_copy_capture_cursor_session_v1_events_3_types: [2]^Interface
@(private) _ext_image_copy_capture_cursor_session_v1_events := [4]Message{
	{"enter", "", nil},
	{"leave", "", nil},
	{"position", "ii", &_ext_image_copy_capture_cursor_session_v1_events_2_types[0]},
	{"hotspot", "ii", &_ext_image_copy_capture_cursor_session_v1_events_3_types[0]},
}
ext_image_copy_capture_cursor_session_v1_interface: Interface = {"ext_image_copy_capture_cursor_session_v1", 1, 2, &_ext_image_copy_capture_cursor_session_v1_requests[0], 4, &_ext_image_copy_capture_cursor_session_v1_events[0]}
ext_image_copy_capture_cursor_session_v1_destroy :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ext_image_copy_capture_cursor_session_v1_get_capture_session :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1) -> ^Ext_Image_Copy_Capture_Session_V1 {
	args: [1]Argument
	args[0].o = nil
	return cast(^Ext_Image_Copy_Capture_Session_V1)proxy_marshal_array_flags(cast(^Proxy)self, 1, &ext_image_copy_capture_session_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
Ext_Image_Copy_Capture_Cursor_Session_V1_Listener :: struct {
	enter: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Cursor_Session_V1),
	leave: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Cursor_Session_V1),
	position: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Cursor_Session_V1, x: i32, y: i32),
	hotspot: proc "c" (data: rawptr, self: ^Ext_Image_Copy_Capture_Cursor_Session_V1, x: i32, y: i32),
}
ext_image_copy_capture_cursor_session_v1_add_listener :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1, l: ^Ext_Image_Copy_Capture_Cursor_Session_V1_Listener, data: rawptr) -> i32 {
	return proxy_add_listener(cast(^Proxy)self, cast(rawptr)l, data)
}
ext_image_copy_capture_cursor_session_v1_set_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1, d: rawptr) { proxy_set_user_data(cast(^Proxy)self, d) }
ext_image_copy_capture_cursor_session_v1_get_user_data :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1) -> rawptr { return proxy_get_user_data(cast(^Proxy)self) }
ext_image_copy_capture_cursor_session_v1_get_version :: proc "contextless" (self: ^Ext_Image_Copy_Capture_Cursor_Session_V1) -> u32 { return proxy_get_version(cast(^Proxy)self) }
EXT_IMAGE_COPY_CAPTURE_CURSOR_SESSION_V1_ERROR_DUPLICATE_SESSION :: 1

// ---- zwlr_virtual_pointer_manager_v1 (version 2)
Zwlr_Virtual_Pointer_Manager_V1 :: struct {}
@(private) _zwlr_virtual_pointer_manager_v1_requests_0_types: [2]^Interface
@(private) _zwlr_virtual_pointer_manager_v1_requests_2_types: [3]^Interface
@(private) _zwlr_virtual_pointer_manager_v1_requests := [3]Message{
	{"create_virtual_pointer", "?on", &_zwlr_virtual_pointer_manager_v1_requests_0_types[0]},
	{"destroy", "", nil},
	{"create_virtual_pointer_with_output", "2?o?on", &_zwlr_virtual_pointer_manager_v1_requests_2_types[0]},
}
zwlr_virtual_pointer_manager_v1_interface: Interface = {"zwlr_virtual_pointer_manager_v1", 2, 3, &_zwlr_virtual_pointer_manager_v1_requests[0], 0, nil}
zwlr_virtual_pointer_manager_v1_create_virtual_pointer :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_Manager_V1, seat: ^Wl_Seat) -> ^Zwlr_Virtual_Pointer_V1 {
	args: [2]Argument
	args[0].o = rawptr(seat)
	args[1].o = nil
	return cast(^Zwlr_Virtual_Pointer_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &zwlr_virtual_pointer_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_manager_v1_destroy :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_Manager_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
zwlr_virtual_pointer_manager_v1_create_virtual_pointer_with_output :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_Manager_V1, seat: ^Wl_Seat, output: ^Wl_Output) -> ^Zwlr_Virtual_Pointer_V1 {
	args: [3]Argument
	args[0].o = rawptr(seat)
	args[1].o = rawptr(output)
	args[2].o = nil
	return cast(^Zwlr_Virtual_Pointer_V1)proxy_marshal_array_flags(cast(^Proxy)self, 2, &zwlr_virtual_pointer_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}

// ---- zwlr_virtual_pointer_v1 (version 2)
Zwlr_Virtual_Pointer_V1 :: struct {}
@(private) _zwlr_virtual_pointer_v1_requests_0_types: [3]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_1_types: [5]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_2_types: [3]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_3_types: [3]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_5_types: [1]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_6_types: [2]^Interface
@(private) _zwlr_virtual_pointer_v1_requests_7_types: [4]^Interface
@(private) _zwlr_virtual_pointer_v1_requests := [9]Message{
	{"motion", "uff", &_zwlr_virtual_pointer_v1_requests_0_types[0]},
	{"motion_absolute", "uuuuu", &_zwlr_virtual_pointer_v1_requests_1_types[0]},
	{"button", "uuu", &_zwlr_virtual_pointer_v1_requests_2_types[0]},
	{"axis", "uuf", &_zwlr_virtual_pointer_v1_requests_3_types[0]},
	{"frame", "", nil},
	{"axis_source", "u", &_zwlr_virtual_pointer_v1_requests_5_types[0]},
	{"axis_stop", "uu", &_zwlr_virtual_pointer_v1_requests_6_types[0]},
	{"axis_discrete", "uufi", &_zwlr_virtual_pointer_v1_requests_7_types[0]},
	{"destroy", "", nil},
}
zwlr_virtual_pointer_v1_interface: Interface = {"zwlr_virtual_pointer_v1", 2, 9, &_zwlr_virtual_pointer_v1_requests[0], 0, nil}
zwlr_virtual_pointer_v1_motion :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, dx: Fixed, dy: Fixed) {
	args: [3]Argument
	args[0].u = time
	args[1].f = dx
	args[2].f = dy
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_motion_absolute :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, x: u32, y: u32, x_extent: u32, y_extent: u32) {
	args: [5]Argument
	args[0].u = time
	args[1].u = x
	args[2].u = y
	args[3].u = x_extent
	args[4].u = y_extent
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_button :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, button: u32, state: u32) {
	args: [3]Argument
	args[0].u = time
	args[1].u = button
	args[2].u = state
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_axis :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, axis: u32, value: Fixed) {
	args: [3]Argument
	args[0].u = time
	args[1].u = axis
	args[2].f = value
	proxy_marshal_array_flags(cast(^Proxy)self, 3, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_frame :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 4, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_axis_source :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, axis_source: u32) {
	args: [1]Argument
	args[0].u = axis_source
	proxy_marshal_array_flags(cast(^Proxy)self, 5, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_axis_stop :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, axis: u32) {
	args: [2]Argument
	args[0].u = time
	args[1].u = axis
	proxy_marshal_array_flags(cast(^Proxy)self, 6, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_axis_discrete :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1, time: u32, axis: u32, value: Fixed, discrete: i32) {
	args: [4]Argument
	args[0].u = time
	args[1].u = axis
	args[2].f = value
	args[3].i = discrete
	proxy_marshal_array_flags(cast(^Proxy)self, 7, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwlr_virtual_pointer_v1_destroy :: proc "contextless" (self: ^Zwlr_Virtual_Pointer_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 8, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}
ZWLR_VIRTUAL_POINTER_V1_BUTTON_STATE_RELEASED :: 0
ZWLR_VIRTUAL_POINTER_V1_BUTTON_STATE_PRESSED :: 1
ZWLR_VIRTUAL_POINTER_V1_AXIS_VERTICAL_SCROLL :: 0
ZWLR_VIRTUAL_POINTER_V1_AXIS_HORIZONTAL_SCROLL :: 1
ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_WHEEL :: 0
ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_FINGER :: 1
ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_CONTINUOUS :: 2
ZWLR_VIRTUAL_POINTER_V1_AXIS_SOURCE_WHEEL_TILT :: 3

// ---- zwp_virtual_keyboard_manager_v1 (version 1)
Zwp_Virtual_Keyboard_Manager_V1 :: struct {}
@(private) _zwp_virtual_keyboard_manager_v1_requests_0_types: [2]^Interface
@(private) _zwp_virtual_keyboard_manager_v1_requests := [1]Message{
	{"create_virtual_keyboard", "on", &_zwp_virtual_keyboard_manager_v1_requests_0_types[0]},
}
zwp_virtual_keyboard_manager_v1_interface: Interface = {"zwp_virtual_keyboard_manager_v1", 1, 1, &_zwp_virtual_keyboard_manager_v1_requests[0], 0, nil}
zwp_virtual_keyboard_manager_v1_create_virtual_keyboard :: proc "contextless" (self: ^Zwp_Virtual_Keyboard_Manager_V1, seat: ^Wl_Seat) -> ^Zwp_Virtual_Keyboard_V1 {
	args: [2]Argument
	args[0].o = rawptr(seat)
	args[1].o = nil
	return cast(^Zwp_Virtual_Keyboard_V1)proxy_marshal_array_flags(cast(^Proxy)self, 0, &zwp_virtual_keyboard_v1_interface, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}

// ---- zwp_virtual_keyboard_v1 (version 1)
Zwp_Virtual_Keyboard_V1 :: struct {}
@(private) _zwp_virtual_keyboard_v1_requests_0_types: [3]^Interface
@(private) _zwp_virtual_keyboard_v1_requests_1_types: [3]^Interface
@(private) _zwp_virtual_keyboard_v1_requests_2_types: [4]^Interface
@(private) _zwp_virtual_keyboard_v1_requests := [4]Message{
	{"keymap", "uhu", &_zwp_virtual_keyboard_v1_requests_0_types[0]},
	{"key", "uuu", &_zwp_virtual_keyboard_v1_requests_1_types[0]},
	{"modifiers", "uuuu", &_zwp_virtual_keyboard_v1_requests_2_types[0]},
	{"destroy", "", nil},
}
zwp_virtual_keyboard_v1_interface: Interface = {"zwp_virtual_keyboard_v1", 1, 4, &_zwp_virtual_keyboard_v1_requests[0], 0, nil}
zwp_virtual_keyboard_v1_keymap :: proc "contextless" (self: ^Zwp_Virtual_Keyboard_V1, format: u32, fd: i32, size: u32) {
	args: [3]Argument
	args[0].u = format
	args[1].h = fd
	args[2].u = size
	proxy_marshal_array_flags(cast(^Proxy)self, 0, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwp_virtual_keyboard_v1_key :: proc "contextless" (self: ^Zwp_Virtual_Keyboard_V1, time: u32, key: u32, state: u32) {
	args: [3]Argument
	args[0].u = time
	args[1].u = key
	args[2].u = state
	proxy_marshal_array_flags(cast(^Proxy)self, 1, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwp_virtual_keyboard_v1_modifiers :: proc "contextless" (self: ^Zwp_Virtual_Keyboard_V1, mods_depressed: u32, mods_latched: u32, mods_locked: u32, group: u32) {
	args: [4]Argument
	args[0].u = mods_depressed
	args[1].u = mods_latched
	args[2].u = mods_locked
	args[3].u = group
	proxy_marshal_array_flags(cast(^Proxy)self, 2, nil, proxy_get_version(cast(^Proxy)self), 0, &args[0])
}
zwp_virtual_keyboard_v1_destroy :: proc "contextless" (self: ^Zwp_Virtual_Keyboard_V1) {
	args: [1]Argument
	proxy_marshal_array_flags(cast(^Proxy)self, 3, nil, proxy_get_version(cast(^Proxy)self), MARSHAL_FLAG_DESTROY, &args[0])
}

/// the argument types of every message (before main runs)
@(init, private)
_init_types_gecko :: proc "contextless" () {
	_ext_output_image_capture_source_manager_v1_requests_0_types[0] = &ext_image_capture_source_v1_interface
	_ext_output_image_capture_source_manager_v1_requests_0_types[1] = &wl_output_interface
	_ext_image_copy_capture_manager_v1_requests_0_types[0] = &ext_image_copy_capture_session_v1_interface
	_ext_image_copy_capture_manager_v1_requests_0_types[1] = &ext_image_capture_source_v1_interface
	_ext_image_copy_capture_manager_v1_requests_1_types[0] = &ext_image_copy_capture_cursor_session_v1_interface
	_ext_image_copy_capture_manager_v1_requests_1_types[1] = &ext_image_capture_source_v1_interface
	_ext_image_copy_capture_manager_v1_requests_1_types[2] = &wl_pointer_interface
	_ext_image_copy_capture_session_v1_requests_0_types[0] = &ext_image_copy_capture_frame_v1_interface
	_ext_image_copy_capture_frame_v1_requests_1_types[0] = &wl_buffer_interface
	_ext_image_copy_capture_cursor_session_v1_requests_1_types[0] = &ext_image_copy_capture_session_v1_interface
	_zwlr_virtual_pointer_manager_v1_requests_0_types[0] = &wl_seat_interface
	_zwlr_virtual_pointer_manager_v1_requests_0_types[1] = &zwlr_virtual_pointer_v1_interface
	_zwlr_virtual_pointer_manager_v1_requests_2_types[0] = &wl_seat_interface
	_zwlr_virtual_pointer_manager_v1_requests_2_types[1] = &wl_output_interface
	_zwlr_virtual_pointer_manager_v1_requests_2_types[2] = &zwlr_virtual_pointer_v1_interface
	_zwp_virtual_keyboard_manager_v1_requests_0_types[0] = &wl_seat_interface
	_zwp_virtual_keyboard_manager_v1_requests_0_types[1] = &zwp_virtual_keyboard_v1_interface
}
