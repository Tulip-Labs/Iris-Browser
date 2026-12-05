package voice

import "core:dynlib"
import "core:fmt"
import "core:strings"

// ---------------------------------------------------------------- the sound server

// The microphone and the speakers are reached through the sound server's own
// "simple" client library (libpulse-simple, which PulseAudio and PipeWire's
// pipewire-pulse both serve), loaded with dlopen when voice is first used: one
// blocking read for the microphone, one blocking write for the speakers, no
// callbacks and no main loop. In the Flatpak the sandbox's own
// --socket=pulseaudio is all it needs (packaging/flatpak/*.Cef.yml).

SAMPLE_FLOAT32LE :: 5 // PA_SAMPLE_FLOAT32LE
STREAM_PLAYBACK :: 1  // PA_STREAM_PLAYBACK
STREAM_RECORD :: 2    // PA_STREAM_RECORD

/// struct pa_sample_spec
Sample_Spec :: struct {
	format:   i32,
	rate:     u32,
	channels: u8,
}

/// struct pa_buffer_attr
Buffer_Attr :: struct {
	maxlength, tlength, prebuf, minreq, fragsize: u32,
}

#assert(size_of(Sample_Spec) == 12)
#assert(size_of(Buffer_Attr) == 20)

NO_VALUE :: u32(0xFFFFFFFF) // (uint32_t) -1: the server's choice

Pulse :: struct {
	simple:   dynlib.Library,
	main:     dynlib.Library,
	open:     proc "c" (server, name: cstring, dir: i32, dev, stream_name: cstring, ss: ^Sample_Spec, map_: rawptr, attr: ^Buffer_Attr, err: ^i32) -> rawptr,
	close:    proc "c" (s: rawptr),
	read:     proc "c" (s: rawptr, data: rawptr, bytes: uint, err: ^i32) -> i32,
	write:    proc "c" (s: rawptr, data: rawptr, bytes: uint, err: ^i32) -> i32,
	drain:    proc "c" (s: rawptr, err: ^i32) -> i32,
	flush:    proc "c" (s: rawptr, err: ^i32) -> i32,
	strerror: proc "c" (err: i32) -> cstring,
}

/// libpulse-simple, if this machine has it
pulse_load :: proc(allocator := context.allocator) -> (p: ^Pulse, err: string) {
	pa := new(Pulse, allocator)
	lib, ok := dynlib.load_library("libpulse-simple.so.0", false, context.temp_allocator)
	if !ok {
		why := dynlib.last_error()
		free(pa, allocator)
		return nil, fmt.aprintf("no sound server library (libpulse-simple.so.0): %s", why, allocator = allocator)
	}
	pa.simple = lib
	// pa_strerror is in libpulse itself, which libpulse-simple needs anyway
	if m, ok2 := dynlib.load_library("libpulse.so.0", false, context.temp_allocator); ok2 {
		pa.main = m
		if f, ok3 := dynlib.symbol_address(m, "pa_strerror", context.temp_allocator); ok3 do pa.strerror = cast(proc "c" (i32) -> cstring)f
	}
	sym :: proc(l: dynlib.Library, name: string) -> rawptr {
		p, _ := dynlib.symbol_address(l, name, context.temp_allocator)
		return p
	}
	pa.open = cast(type_of(pa.open))sym(lib, "pa_simple_new")
	pa.close = cast(type_of(pa.close))sym(lib, "pa_simple_free")
	pa.read = cast(type_of(pa.read))sym(lib, "pa_simple_read")
	pa.write = cast(type_of(pa.write))sym(lib, "pa_simple_write")
	pa.drain = cast(type_of(pa.drain))sym(lib, "pa_simple_drain")
	pa.flush = cast(type_of(pa.flush))sym(lib, "pa_simple_flush")
	if pa.open == nil || pa.close == nil || pa.read == nil || pa.write == nil || pa.drain == nil || pa.flush == nil {
		free(pa, allocator)
		return nil, "libpulse-simple.so.0 lacks the calls voice needs"
	}
	return pa, ""
}

pulse_error :: proc(p: ^Pulse, code: i32) -> string {
	if p.strerror != nil do return string(p.strerror(code))
	return fmt.tprintf("sound server error %d", code)
}

/// Opens the default microphone (or the source named by `device`, "" for the
/// default) for 16 kHz mono floats, with a short fragment so reads come
/// every 20 ms.
pulse_record :: proc(p: ^Pulse, device := "") -> (h: rawptr, err: string) {
	ss := Sample_Spec{format = SAMPLE_FLOAT32LE, rate = 16000, channels = 1}
	attr := Buffer_Attr{maxlength = NO_VALUE, tlength = NO_VALUE, prebuf = NO_VALUE, minreq = NO_VALUE, fragsize = 16000 / 50 * 4}
	e: i32
	dev: cstring = len(device) > 0 ? strings.clone_to_cstring(device, context.temp_allocator) : nil
	h = p.open(nil, "Iris", STREAM_RECORD, dev, "voice input", &ss, nil, &attr, &e)
	if h == nil do return nil, fmt.aprintf("the microphone did not open: %s", pulse_error(p, e))
	return h, ""
}

/// Opens the speakers (or the sink named by `device`) for mono floats at `rate`.
pulse_play :: proc(p: ^Pulse, rate: int, device := "") -> (h: rawptr, err: string) {
	ss := Sample_Spec{format = SAMPLE_FLOAT32LE, rate = u32(rate), channels = 1}
	e: i32
	dev: cstring = len(device) > 0 ? strings.clone_to_cstring(device, context.temp_allocator) : nil
	h = p.open(nil, "Iris", STREAM_PLAYBACK, dev, "voice output", &ss, nil, nil, &e)
	if h == nil do return nil, fmt.aprintf("the speakers did not open: %s", pulse_error(p, e))
	return h, ""
}
