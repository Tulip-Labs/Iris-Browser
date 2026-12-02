package voice

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// ---------------------------------------------------------------- where the models are

/// The speech-to-text model: Moonshine, tiny, streaming, English.
STT_ARCH :: 2 // MOONSHINE_MODEL_ARCH_TINY_STREAMING
STT_NAME :: "tiny-streaming-en"
/// The text-to-speech voice: Kokoro (82M), the voice "af_heart", US English.
TTS_LANGUAGE :: "en_us"
TTS_VOICE :: "kokoro_af_heart"

/// Where everything of voice lives, under one folder (Iris's data folder,
/// models/voice, as the planner's model is under models/):
///   lib/libmoonshine.so (and libonnxruntime.so.1 beside it)
///   stt/tiny-streaming-en/   the recognizer's files
///   tts/                     the voice's files (en_us/, kokoro/)
/// tools/voice_models.nim puts them there.
Layout :: struct {
	root: string,
}

layout_lib :: proc(l: Layout, allocator := context.temp_allocator) -> string {
	return join(l.root, "lib/libmoonshine.so", allocator)
}
layout_stt :: proc(l: Layout, allocator := context.temp_allocator) -> string {
	return join(l.root, "stt/" + STT_NAME, allocator)
}
layout_tts :: proc(l: Layout, allocator := context.temp_allocator) -> string {
	return join(l.root, "tts", allocator)
}

@(private) join :: proc(a, b: string, allocator := context.temp_allocator) -> string {
	s, _ := filepath.join({a, b}, allocator)
	return s
}

/// What is missing for a part of voice (hearing, or speaking)
Status :: enum u8 {
	Ready,
	No_Library, // libmoonshine.so is not there
	No_Models,  // the model files are not there
}

/// the files a streaming recognizer cannot start without
STT_REQUIRED := [?]string{"streaming_config.json", "tokenizer.bin", "encoder.ort", "decoder_kv.ort"}

@(private) have :: proc(path: string) -> bool { return os.exists(path) }

stt_status :: proc(l: Layout) -> Status {
	if !have(layout_lib(l)) do return .No_Library
	d := layout_stt(l)
	for f in STT_REQUIRED do if !have(join(d, f)) do return .No_Models
	// the front end is one file or a model and its weights
	if !have(join(d, "frontend.ort")) && !have(join(d, "frontend.model.ort")) do return .No_Models
	return .Ready
}

tts_status :: proc(l: Layout) -> Status {
	if !have(layout_lib(l)) do return .No_Library
	root := layout_tts(l)
	if !have(join(root, "kokoro/config.json")) do return .No_Models
	voice := strings.trim_prefix(TTS_VOICE, "kokoro_")
	if !have(join(root, fmt.tprintf("kokoro/voices/%s.kokorovoice", voice))) do return .No_Models
	if !have(join(root, TTS_LANGUAGE)) do return .No_Models
	return .Ready
}

/// What to tell someone pressing a voice button that cannot work yet. The
/// models are fetched by a separate program, never by Iris itself: Iris
/// downloads nothing for voice (PRIVACY.md).
install_hint :: proc(l: Layout, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("Voice is not installed. In a terminal: nim r tools/voice_models.nim %s", l.root, allocator = allocator)
}
