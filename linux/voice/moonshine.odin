package voice

import "core:dynlib"
import "core:fmt"
import "core:strings"

// ---------------------------------------------------------------- libmoonshine

// Moonshine Voice (github.com/moonshine-ai/moonshine, MIT) is a C library
// over ONNX Runtime: the recognizer (Moonshine tiny, streaming) and the
// voice (Kokoro 82M) are both in it, behind a plain C API (moonshine-c-api.h).
// Iris does not link it: it is loaded with dlopen when you first press a voice
// button, from models/voice/lib in Iris's data folder, so with it absent Iris
// is exactly what it was. These are the declarations of the calls used,
// checked against the header in the check (voice check) and by the sizes below.

HEADER_VERSION :: 30000 // MOONSHINE_HEADER_VERSION of the header these were written from

Option :: struct {
	name:  cstring,
	value: cstring,
}

Word :: struct {
	text:       cstring,
	start, end: f32,
	confidence: f32,
}

/// struct transcript_line_t
Line :: struct {
	text:                          cstring,
	audio_data:                    [^]f32,
	audio_data_count:              uint,
	start_time:                    f32,
	duration:                      f32,
	id:                            u64,
	is_complete:                   i8,
	is_updated:                    i8,
	is_new:                        i8,
	has_text_changed:              i8,
	have_speakers_changed:         i8,
	speaker_spans:                 rawptr,
	speaker_span_count:            u64,
	last_transcription_latency_ms: u32,
	words:                         [^]Word,
	word_count:                    u64,
}

/// struct transcript_t
Transcript :: struct {
	lines:      [^]Line,
	line_count: u64,
}

#assert(size_of(Option) == 16)
#assert(size_of(Word) == 24)
#assert(size_of(Line) == 88)
#assert(offset_of(Line, is_complete) == 40)
#assert(offset_of(Line, speaker_spans) == 48)
#assert(offset_of(Line, last_transcription_latency_ms) == 64)
#assert(offset_of(Line, words) == 72)
#assert(size_of(Transcript) == 16)

/// The calls, found by name (moonshine_<field>) when the library is loaded.
Api :: struct {
	__handle:                       dynlib.Library,
	get_version:                    proc "c" () -> i32,
	error_to_string:                proc "c" (err: i32) -> cstring,
	free_buffer:                    proc "c" (p: rawptr),
	load_transcriber_from_files:    proc "c" (path: cstring, arch: u32, options: [^]Option, n: u64, version: i32) -> i32,
	free_transcriber:               proc "c" (h: i32),
	transcribe_without_streaming:   proc "c" (h: i32, audio: [^]f32, n: u64, rate: i32, flags: u32, out: ^^Transcript) -> i32,
	create_stream:                  proc "c" (h: i32, flags: u32) -> i32,
	free_stream:                    proc "c" (h: i32, s: i32) -> i32,
	start_stream:                   proc "c" (h: i32, s: i32) -> i32,
	stop_stream:                    proc "c" (h: i32, s: i32) -> i32,
	transcribe_add_audio_to_stream: proc "c" (h: i32, s: i32, audio: [^]f32, n: u64, rate: i32, flags: u32) -> i32,
	transcribe_stream:              proc "c" (h: i32, s: i32, flags: u32, out: ^^Transcript) -> i32,
	create_tts_synthesizer_from_files: proc "c" (language: cstring, files: [^]cstring, nfiles: u64, options: [^]Option, n: u64, version: i32) -> i32,
	free_tts_synthesizer:           proc "c" (h: i32),
	text_to_speech:                 proc "c" (h: i32, text: cstring, options: [^]Option, n: u64, out: ^[^]f32, out_n: ^u64, out_rate: ^i32) -> i32,
	get_stt_dependencies:           proc "c" (language: cstring, options: [^]Option, n: u64, out: ^cstring) -> i32,
	get_tts_dependencies:           proc "c" (languages: cstring, options: [^]Option, n: u64, out: ^cstring) -> i32,
}

/// loads libmoonshine.so (and, through its own rpath, the ONNX Runtime beside it)
api_load :: proc(path: string, allocator := context.allocator) -> (api: ^Api, err: string) {
	a := new(Api, allocator)
	_, ok := dynlib.initialize_symbols(a, path, "moonshine_")
	if !ok {
		why := dynlib.last_error()
		free(a, allocator)
		return nil, fmt.aprintf("could not load %s: %s", path, why, allocator = allocator)
	}
	missing := ""
	switch {
	case a.get_version == nil: missing = "moonshine_get_version"
	case a.error_to_string == nil: missing = "moonshine_error_to_string"
	case a.free_buffer == nil: missing = "moonshine_free_buffer"
	case a.load_transcriber_from_files == nil: missing = "moonshine_load_transcriber_from_files"
	case a.create_stream == nil || a.start_stream == nil || a.stop_stream == nil || a.free_stream == nil: missing = "the stream calls"
	case a.transcribe_add_audio_to_stream == nil || a.transcribe_stream == nil: missing = "the streaming transcription calls"
	case a.create_tts_synthesizer_from_files == nil || a.text_to_speech == nil || a.free_tts_synthesizer == nil: missing = "the text to speech calls"
	}
	if len(missing) > 0 {
		free(a, allocator)
		return nil, fmt.aprintf("%s is not a Moonshine Voice library this Iris knows (no %s)", path, missing, allocator = allocator)
	}
	return a, ""
}

api_error :: proc(a: ^Api, code: i32) -> string {
	if a.error_to_string == nil do return fmt.tprintf("error %d", code)
	return string(a.error_to_string(code))
}

// ---------------------------------------------------------------- hearing

Asr :: struct {
	api:    ^Api,
	handle: i32,
}

asr_load :: proc(a: ^Api, dir: string) -> (asr: Asr, err: string) {
	cdir := strings.clone_to_cstring(dir, context.temp_allocator)
	h := a.load_transcriber_from_files(cdir, STT_ARCH, nil, 0, HEADER_VERSION)
	if h < 0 do return {}, fmt.aprintf("the recognizer did not load from %s: %s", dir, api_error(a, h))
	return Asr{api = a, handle = h}, ""
}

asr_free :: proc(asr: ^Asr) {
	if asr.api != nil && asr.handle >= 0 do asr.api.free_transcriber(asr.handle)
	asr^ = {handle = -1}
}

Stream :: struct {
	asr:    ^Asr,
	handle: i32,
}

stream_open :: proc(asr: ^Asr) -> (s: Stream, err: string) {
	h := asr.api.create_stream(asr.handle, 0)
	if h < 0 do return {}, fmt.aprintf("no stream: %s", api_error(asr.api, h))
	if e := asr.api.start_stream(asr.handle, h); e < 0 {
		asr.api.free_stream(asr.handle, h)
		return {}, fmt.aprintf("the stream did not start: %s", api_error(asr.api, e))
	}
	return Stream{asr = asr, handle = h}, ""
}

stream_close :: proc(s: ^Stream) {
	if s.asr != nil do s.asr.api.free_stream(s.asr.handle, s.handle)
	s^ = {}
}

/// audio at 16 kHz, mono, -1..1 (any rate is accepted: the library resamples)
stream_add :: proc(s: ^Stream, audio: []f32, rate: int) -> (err: string) {
	if len(audio) == 0 do return ""
	if e := s.asr.api.transcribe_add_audio_to_stream(s.asr.handle, s.handle, raw_data(audio), u64(len(audio)), i32(rate), 0); e < 0 {
		return fmt.aprintf("audio refused: %s", api_error(s.asr.api, e))
	}
	return ""
}

/// stop listening: what is left of the audio is read by the next transcript call
stream_stop :: proc(s: ^Stream) {
	s.asr.api.stop_stream(s.asr.handle, s.handle)
}

/// What the stream has heard so far, as one line of text, and the largest
/// time the recognizer took for an update (ms). `force` reads the audio now
/// instead of waiting for 200 ms of new samples.
stream_text :: proc(s: ^Stream, force: bool, allocator := context.allocator) -> (text: string, latency_ms: int, err: string) {
	t: ^Transcript
	if e := s.asr.api.transcribe_stream(s.asr.handle, s.handle, force ? 1 : 0, &t); e < 0 {
		return "", 0, fmt.aprintf("recognition failed: %s", api_error(s.asr.api, e))
	}
	return transcript_text(t, allocator), transcript_latency(t), ""
}

transcript_text :: proc(t: ^Transcript, allocator := context.allocator) -> string {
	if t == nil do return ""
	b := strings.builder_make(allocator)
	for i in 0 ..< int(t.line_count) {
		line := t.lines[i]
		if line.text == nil do continue
		s := strings.trim_space(string(line.text))
		if len(s) == 0 do continue
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, s)
	}
	return strings.to_string(b)
}

transcript_latency :: proc(t: ^Transcript) -> int {
	if t == nil do return 0
	worst := 0
	for i in 0 ..< int(t.line_count) do worst = max(worst, int(t.lines[i].last_transcription_latency_ms))
	return worst
}

// ---------------------------------------------------------------- speaking

Tts :: struct {
	api:    ^Api,
	handle: i32,
}

/// `root` is the folder holding en_us/ and kokoro/ (models/voice/tts)
tts_load :: proc(a: ^Api, root: string) -> (tts: Tts, err: string) {
	opts := [2]Option{
		{"g2p_root", strings.clone_to_cstring(root, context.temp_allocator)},
		{"voice", TTS_VOICE},
	}
	h := a.create_tts_synthesizer_from_files(TTS_LANGUAGE, nil, 0, raw_data(opts[:]), 2, HEADER_VERSION)
	if h < 0 do return {}, fmt.aprintf("the voice did not load from %s: %s", root, api_error(a, h))
	return Tts{api = a, handle = h}, ""
}

tts_free :: proc(t: ^Tts) {
	if t.api != nil && t.handle >= 0 do t.api.free_tts_synthesizer(t.handle)
	t^ = {handle = -1}
}

/// speech for a text: mono samples (a copy; the library's buffer is freed) and their rate
tts_say :: proc(t: ^Tts, text: string, allocator := context.allocator) -> (samples: []f32, rate: int, err: string) {
	ctext := strings.clone_to_cstring(text, context.temp_allocator)
	out: [^]f32
	n: u64
	sr: i32
	if e := t.api.text_to_speech(t.handle, ctext, nil, 0, &out, &n, &sr); e < 0 {
		return nil, 0, fmt.aprintf("the voice could not say that: %s", api_error(t.api, e))
	}
	defer if out != nil do t.api.free_buffer(out)
	if out == nil || n == 0 || sr <= 0 do return nil, 0, "the voice made no sound"
	s := make([]f32, int(n), allocator)
	copy(s, out[:n])
	return s, int(sr), ""
}

// ---------------------------------------------------------------- the download manifests

/// The files a model needs, as the library's own JSON (for tools/voice_models.nim
/// and the check): the same text the library hands out.
manifest_stt :: proc(a: ^Api, allocator := context.allocator) -> (json: string, err: string) {
	opts := [1]Option{{"model_arch", "2"}}
	out: cstring
	if e := a.get_stt_dependencies("en", raw_data(opts[:]), 1, &out); e < 0 || out == nil {
		return "", fmt.aprintf("no manifest: %s", api_error(a, e))
	}
	defer a.free_buffer(rawptr(out))
	return strings.clone(string(out), allocator), ""
}

manifest_tts :: proc(a: ^Api, root: string, allocator := context.allocator) -> (json: string, err: string) {
	opts := [2]Option{{"voice", TTS_VOICE}, {"g2p_root", strings.clone_to_cstring(root, context.temp_allocator)}}
	out: cstring
	if e := a.get_tts_dependencies(TTS_LANGUAGE, raw_data(opts[:]), 2, &out); e < 0 || out == nil {
		return "", fmt.aprintf("no manifest: %s", api_error(a, e))
	}
	defer a.free_buffer(rawptr(out))
	return strings.clone(string(out), allocator), ""
}
