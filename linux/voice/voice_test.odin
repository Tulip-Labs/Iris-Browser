package voice

import "core:math"
import "core:testing"

// ---------------------------------------------------------------- the ring

@(test) test_ring_in_order :: proc(t: ^testing.T) {
	r := ring_make(8)
	defer ring_destroy(&r)
	testing.expect_value(t, ring_push(&r, {1, 2, 3}), 0)
	out: [8]f32
	testing.expect_value(t, ring_pop(&r, out[:2]), 2)
	testing.expect_value(t, out[0], 1)
	testing.expect_value(t, out[1], 2)
	testing.expect_value(t, ring_len(&r), 1)
	// wraps around the end
	testing.expect_value(t, ring_push(&r, {4, 5, 6, 7, 8, 9}), 0)
	testing.expect_value(t, ring_len(&r), 7)
	testing.expect_value(t, ring_pop(&r, out[:]), 7)
	testing.expect_value(t, [7]f32{out[0], out[1], out[2], out[3], out[4], out[5], out[6]}, [7]f32{3, 4, 5, 6, 7, 8, 9})
	testing.expect_value(t, ring_pop(&r, out[:]), 0)
}

@(test) test_ring_drops_oldest :: proc(t: ^testing.T) {
	r := ring_make(4)
	defer ring_destroy(&r)
	ring_push(&r, {1, 2, 3})
	// two more than fit: the two oldest go
	testing.expect_value(t, ring_push(&r, {4, 5, 6}), 2)
	out: [4]f32
	testing.expect_value(t, ring_pop(&r, out[:]), 4)
	testing.expect_value(t, out, [4]f32{3, 4, 5, 6})
	// a push bigger than the whole ring keeps its end
	testing.expect_value(t, ring_push(&r, {1, 2, 3, 4, 5, 6, 7}), 3)
	testing.expect_value(t, ring_pop(&r, out[:]), 4)
	testing.expect_value(t, out, [4]f32{4, 5, 6, 7})
	testing.expect_value(t, ring_dropped(&r), 5)
	ring_push(&r, {9})
	ring_clear(&r)
	testing.expect_value(t, ring_len(&r), 0)
}

@(test) test_ring_many_small_pushes :: proc(t: ^testing.T) {
	// 20 ms chunks, read in 100 ms blocks, as the capture and the recognizer do
	r := ring_make(16000)
	defer ring_destroy(&r)
	chunk: [320]f32
	next := 0
	seen := 0
	out: [1600]f32
	for _ in 0 ..< 50 {
		for _ in 0 ..< 5 {
			for i in 0 ..< 320 do chunk[i] = f32(next + i)
			next += 320
			ring_push(&r, chunk[:])
		}
		n := ring_pop(&r, out[:])
		for i in 0 ..< n do if out[i] != f32(seen + i) do testing.fail_now(t, "samples out of order")
		seen += n
	}
	testing.expect_value(t, seen, 50 * 1600)
	testing.expect_value(t, ring_dropped(&r), 0)
}

// ---------------------------------------------------------------- WAV

@(private) header :: proc(tag, channels, rate, bits: int, data: []u8, extra := 0) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	p32 :: proc(b: ^[dynamic]u8, v: int) { for i in 0 ..< 4 do append(b, u8(v >> uint(8 * i))) }
	p16 :: proc(b: ^[dynamic]u8, v: int) { append(b, u8(v)); append(b, u8(v >> 8)) }
	append(&b, ..transmute([]u8)string("RIFF"))
	p32(&b, 36 + len(data))
	append(&b, ..transmute([]u8)string("WAVE"))
	append(&b, ..transmute([]u8)string("fmt "))
	p32(&b, 16)
	p16(&b, tag)
	p16(&b, channels)
	p32(&b, rate)
	p32(&b, rate * channels * bits / 8)
	p16(&b, channels * bits / 8)
	p16(&b, bits)
	if extra > 0 {
		// a chunk the reader does not know, with an odd size (so one pad byte)
		append(&b, ..transmute([]u8)string("LIST"))
		p32(&b, extra)
		for _ in 0 ..< extra do append(&b, 7)
		if extra & 1 == 1 do append(&b, 0)
	}
	append(&b, ..transmute([]u8)string("data"))
	p32(&b, len(data))
	append(&b, ..data)
	return b[:]
}

@(test) test_wav_roundtrip16 :: proc(t: ^testing.T) {
	samples := make([]f32, 1000, context.temp_allocator)
	for i in 0 ..< len(samples) do samples[i] = 0.5 * math.sin(f32(i) * 0.1)
	data := wav_encode16(samples, 24000, context.temp_allocator)
	testing.expect_value(t, len(data), 44 + 2000)
	w, err := wav_parse(data, context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect_value(t, w.rate, 24000)
	testing.expect_value(t, w.channels, 1)
	testing.expect_value(t, len(w.samples), 1000)
	for s, i in samples do if abs(w.samples[i] - s) > 1.0 / 16000 {
		testing.fail_now(t, "a sample changed more than a 16-bit step")
	}
	// clipping
	loud := wav_encode16({2, -2}, 16000, context.temp_allocator)
	w, err = wav_parse(loud, context.temp_allocator)
	testing.expect(t, w.samples[0] > 0.999 && w.samples[1] < -0.999)
}

@(test) test_wav_formats :: proc(t: ^testing.T) {
	// 8-bit unsigned: 128 is silence
	w, err := wav_parse(header(1, 1, 8000, 8, {128, 255, 0}), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect(t, w.samples[0] == 0 && w.samples[1] > 0.99 && w.samples[2] == -1)
	// 24-bit: -1 and the largest positive
	w, err = wav_parse(header(1, 1, 16000, 24, {0xff, 0xff, 0xff, 0xff, 0xff, 0x7f}), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect(t, w.samples[0] < 0 && w.samples[0] > -0.0001 && w.samples[1] > 0.9999)
	// 32-bit float
	f := transmute([4]u8)f32(0.25)
	w, err = wav_parse(header(3, 1, 16000, 32, f[:]), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect_value(t, w.samples[0], 0.25)
	// stereo is mixed to mono: (0.5 + -0.5) / 2 and (1 + 1) / 2
	st := []u8{0x00, 0x40, 0x00, 0xc0, 0xff, 0x7f, 0xff, 0x7f}
	w, err = wav_parse(header(1, 2, 16000, 16, st), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect_value(t, w.channels, 2)
	testing.expect_value(t, len(w.samples), 2)
	testing.expect(t, abs(w.samples[0]) < 0.0001 && w.samples[1] > 0.999)
}

@(test) test_wav_chunks_and_damage :: proc(t: ^testing.T) {
	pcm := []u8{0, 0x40, 0, 0x40}
	// an unknown chunk of odd size before the data is skipped, with its pad byte
	w, err := wav_parse(header(1, 1, 16000, 16, pcm, 5), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect_value(t, len(w.samples), 2)
	// a data size that says more than there is (a recording cut short): to the end
	cut := header(1, 1, 16000, 16, pcm)
	cut[40], cut[41], cut[42], cut[43] = 0xff, 0xff, 0xff, 0xff
	w, err = wav_parse(cut, context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.None)
	testing.expect_value(t, len(w.samples), 2)
	// not WAV, too short, no data, no format, a format it does not read
	_, err = wav_parse({1, 2, 3}, context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.Too_Short)
	_, err = wav_parse(transmute([]u8)string("RIFX\x00\x00\x00\x00WAVE"), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.Not_Riff)
	nodata := header(1, 1, 16000, 16, pcm)[:36]
	_, err = wav_parse(nodata, context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.No_Data)
	_, err = wav_parse(header(2, 1, 16000, 16, pcm), context.temp_allocator) // ADPCM
	testing.expect_value(t, err, Wav_Error.Unsupported)
	_, err = wav_parse(header(1, 0, 16000, 16, pcm), context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.Bad_Format)
	nofmt := transmute([]u8)string("RIFF\x04\x00\x00\x00WAVEdata\x00\x00\x00\x00")
	_, err = wav_parse(nofmt, context.temp_allocator)
	testing.expect_value(t, err, Wav_Error.No_Format)
}

// ---------------------------------------------------------------- the mic button

@(test) test_mic_hold_to_talk :: proc(t: ^testing.T) {
	s, fx := mic_step(.Idle, .Press, true)
	testing.expect_value(t, s, Mic.Held)
	testing.expect_value(t, fx, Mic_Effect.Start)
	// held long enough: stop, then done
	s, fx = mic_step(s, .Release, true, 900)
	testing.expect_value(t, s, Mic.Finishing)
	testing.expect_value(t, fx, Mic_Effect.Stop)
	s, fx = mic_step(s, .Done, true)
	testing.expect_value(t, s, Mic.Idle)
	testing.expect_value(t, fx, Mic_Effect.None)
}

@(test) test_mic_tap_latches :: proc(t: ^testing.T) {
	s, _ := mic_step(.Idle, .Press, true)
	s, _ = mic_step(s, .Release, true, TAP_MS - 1)
	testing.expect_value(t, s, Mic.Latched)
	// a press while latched is the end of it
	fx: Mic_Effect
	s, fx = mic_step(s, .Press, true)
	testing.expect_value(t, s, Mic.Finishing)
	testing.expect_value(t, fx, Mic_Effect.Stop)
	// the release of that press changes nothing
	s, fx = mic_step(s, .Release, true, 50)
	testing.expect_value(t, s, Mic.Finishing)
	testing.expect_value(t, fx, Mic_Effect.None)
}

@(test) test_mic_not_installed_explains :: proc(t: ^testing.T) {
	s, fx := mic_step(.Idle, .Press, false)
	testing.expect_value(t, s, Mic.Idle)
	testing.expect_value(t, fx, Mic_Effect.Explain)
}

@(test) test_mic_failure_and_cancel :: proc(t: ^testing.T) {
	for from in ([]Mic{.Held, .Latched}) {
		s, fx := mic_step(from, .Failed, true)
		testing.expect_value(t, s, Mic.Idle)
		testing.expect_value(t, fx, Mic_Effect.Discard)
		s, fx = mic_step(from, .Cancel, true)
		testing.expect_value(t, s, Mic.Idle)
		testing.expect_value(t, fx, Mic_Effect.Discard)
	}
	// finishing and failing: back to idle with nothing to throw away
	s, fx := mic_step(.Finishing, .Failed, true)
	testing.expect_value(t, s, Mic.Idle)
	testing.expect_value(t, fx, Mic_Effect.None)
	// nothing moves an idle mic but a press
	for e in ([]Mic_Event{.Release, .Done, .Failed, .Cancel}) {
		s, fx = mic_step(.Idle, e, true)
		testing.expect_value(t, s, Mic.Idle)
		testing.expect_value(t, fx, Mic_Effect.None)
	}
}

@(test) test_speak_step :: proc(t: ^testing.T) {
	testing.expect_value(t, speak_step(false, false, "Hello."), Speak_Effect.None)
	testing.expect_value(t, speak_step(true, false, ""), Speak_Effect.None)
	testing.expect_value(t, speak_step(true, false, "Hello."), Speak_Effect.Start)
	testing.expect_value(t, speak_step(true, true, "Hello."), Speak_Effect.Replace)
}

// ---------------------------------------------------------------- where the models are

@(test) test_layout_paths :: proc(t: ^testing.T) {
	l := Layout{root = "/data/models/voice"}
	testing.expect_value(t, layout_lib(l), "/data/models/voice/lib/libmoonshine.so")
	testing.expect_value(t, layout_stt(l), "/data/models/voice/stt/tiny-streaming-en")
	testing.expect_value(t, layout_tts(l), "/data/models/voice/tts")
	// nothing there: the library is what is missing first, for both
	testing.expect_value(t, stt_status(l), Status.No_Library)
	testing.expect_value(t, tts_status(l), Status.No_Library)
	hint := install_hint(l)
	testing.expect(t, contains(hint, "voice_models.nim") && contains(hint, "/data/models/voice"))
}

@(private) contains :: proc(s, sub: string) -> bool {
	for i in 0 ..= len(s) - len(sub) do if s[i:i + len(sub)] == sub do return true
	return false
}

// ---------------------------------------------------------------- what is said

@(test) test_speakable :: proc(t: ^testing.T) {
	s := speakable("Opening\n odin-lang.org.\t Done.", context.temp_allocator)
	testing.expect_value(t, s, "Opening odin-lang.org. Done.")
	s = speakable("Here: https://www.example.com/a/b?x=1#top and more.", context.temp_allocator)
	testing.expect_value(t, s, "Here: example.com and more.")
	s = speakable("  ", context.temp_allocator)
	testing.expect_value(t, s, "")
	// long text is cut at a sentence end past the middle
	long := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 60 do append(&long, ..transmute([]u8)string("Ten words in here, then it stops soon. "))
	s = speakable(string(long[:]), context.temp_allocator)
	testing.expect(t, len(s) <= MAX_SPOKEN && len(s) > MAX_SPOKEN / 2)
	testing.expect(t, s[len(s) - 1] == '.')
	// never inside a character
	acc := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 400 do append(&acc, ..transmute([]u8)string("é"))
	s = speakable(string(acc[:]), context.temp_allocator)
	testing.expect(t, len(s) <= MAX_SPOKEN && len(s) % 2 == 0)
}

@(test) test_sentences :: proc(t: ^testing.T) {
	s := sentences("Hello there. How are you? Fine! 3.5 is a number.", context.temp_allocator)
	testing.expect_value(t, len(s), 4)
	testing.expect_value(t, s[0], "Hello there.")
	testing.expect_value(t, s[3], "3.5 is a number.")
	s = sentences("no end", context.temp_allocator)
	testing.expect_value(t, len(s), 1)
	testing.expect_value(t, len(sentences("", context.temp_allocator)), 0)
}

@(test) test_word_match :: proc(t: ^testing.T) {
	testing.expect_value(t, word_match("Open the downloads panel.", "open the downloads panel"), 1)
	testing.expect_value(t, word_match("it was the best of times", "It was the best of times, it was the worst"), 1)
	testing.expect_value(t, word_match("one two three four", "one three four"), 0.75)
	testing.expect_value(t, word_match("one two", "completely different"), 0)
	testing.expect_value(t, tidy_transcript("  hello   world \n", context.temp_allocator), "hello world")
}

// ---------------------------------------------------------------- sound or silence

@(test) test_analyze :: proc(t: ^testing.T) {
	sil := make([]f32, 24000, context.temp_allocator)
	st := analyze(sil, 24000)
	testing.expect_value(t, st.seconds, 1)
	testing.expect_value(t, st.rms, 0)
	testing.expect_value(t, st.active, 0)
	tone := make([]f32, 24000, context.temp_allocator)
	for i in 0 ..< len(tone) do tone[i] = 0.3 * math.sin(f32(i) * 0.2)
	st = analyze(tone, 24000)
	testing.expect(t, st.rms > 0.2 && st.rms < 0.22, "a 0.3 sine has an rms near 0.212")
	testing.expect(t, st.peak > 0.29 && st.peak <= 0.3)
	testing.expect_value(t, st.active, 1)
	// half sound, half silence
	for i in 12000 ..< 24000 do tone[i] = 0
	st = analyze(tone, 24000)
	testing.expect(t, st.active > 0.45 && st.active < 0.55)
	// a sample that is not a number is counted, not summed
	tone[3] = math.nan_f32()
	st = analyze(tone, 24000)
	testing.expect_value(t, st.bad, 1)
	testing.expect(t, st.rms == st.rms)
	testing.expect_value(t, analyze(nil, 24000).seconds, 0)
}

@(test) test_sensible_length :: proc(t: ^testing.T) {
	testing.expect(t, sensible_length(5, 2.0))   // 2.5 words a second
	testing.expect(t, !sensible_length(5, 0.2))  // far too quick
	testing.expect(t, !sensible_length(5, 12))   // far too slow
	testing.expect(t, !sensible_length(0, 0))
}
