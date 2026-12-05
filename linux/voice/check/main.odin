// What CI runs to show voice works: the real models, the real library, the
// same code Iris calls. Not part of Iris.
//
//   voice-check DIR asr WAV "the words it should say" [MIN_MATCH]
//   voice-check DIR phrases WAV MIN "phrase one" "phrase two" ...
//   voice-check DIR tts "A sentence." OUT.wav
//   voice-check DIR roundtrip "A sentence."          (voice, then the recognizer)
//   voice-check DIR loop "A sentence." SINK          (voice to a sound server's sink, heard through its monitor)
//   voice-check DIR manifests
//
// Each prints its timings as "TIMING name=ms" lines and ends with a line that
// begins PASS or FAIL; the exit status says the same.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import voice ".."

failed := false

pass :: proc(what: string, args: ..any) {
	fmt.printf("  ok    %s\n", fmt.tprintf(what, ..args))
}

fail :: proc(what: string, args: ..any) {
	fmt.printf("  FAIL  %s\n", fmt.tprintf(what, ..args))
	failed = true
}

timing :: proc(name: string, d: time.Duration) {
	fmt.printf("TIMING %s=%.0f\n", name, time.duration_milliseconds(d))
}

main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("usage: voice-check DIR (asr|phrases|tts|roundtrip|loop|manifests) ...")
		os.exit(2)
	}
	layout := voice.Layout{root = os.args[1]}
	mode := os.args[2]
	rest := os.args[3:]
	switch mode {
	case "asr": check_asr(layout, rest)
	case "phrases": check_phrases(layout, rest)
	case "tts": check_tts(layout, rest)
	case "roundtrip": check_roundtrip(layout, rest)
	case "loop": check_loop(layout, rest)
	case "manifests": print_manifests(layout)
	case:
		fmt.eprintln("unknown mode", mode)
		os.exit(2)
	}
	fmt.println(failed ? "FAIL" : "PASS", mode)
	os.exit(failed ? 1 : 0)
}

// ---------------------------------------------------------------- loading

load_api :: proc(l: voice.Layout) -> ^voice.Api {
	t0 := time.tick_now()
	api, err := voice.api_load(voice.layout_lib(l))
	if api == nil {
		fail("%s", err)
		return nil
	}
	timing("load_library", time.tick_since(t0))
	pass("libmoonshine loaded (version %d)", api.get_version())
	return api
}

load_wav :: proc(path: string) -> (voice.Wav, bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s", path)
		return {}, false
	}
	w, werr := voice.wav_parse(data)
	if werr != .None {
		fail("%s is not a WAV this reads: %v", path, werr)
		return {}, false
	}
	return w, true
}

/// the recognizer, loaded and timed
load_asr :: proc(api: ^voice.Api, l: voice.Layout) -> (voice.Asr, bool) {
	if s := voice.stt_status(l); s != .Ready {
		fail("recognizer files: %v (%s)", s, voice.layout_stt(l))
		return {}, false
	}
	t0 := time.tick_now()
	asr, err := voice.asr_load(api, voice.layout_stt(l))
	if len(err) > 0 {
		fail("%s", err)
		return {}, false
	}
	timing("load_recognizer", time.tick_since(t0))
	pass("Moonshine tiny streaming loaded")
	return asr, true
}

load_tts :: proc(api: ^voice.Api, l: voice.Layout) -> (voice.Tts, bool) {
	if s := voice.tts_status(l); s != .Ready {
		fail("voice files: %v (%s)", s, voice.layout_tts(l))
		return {}, false
	}
	t0 := time.tick_now()
	tts, err := voice.tts_load(api, voice.layout_tts(l))
	if len(err) > 0 {
		fail("%s", err)
		return {}, false
	}
	timing("load_voice", time.tick_since(t0))
	pass("Kokoro 82M loaded")
	return tts, true
}

// ---------------------------------------------------------------- hearing

/// Feeds samples to a stream the way the microphone does (tenths of a second
/// at a time), reads partials on the way, and returns the final text.
transcribe :: proc(asr: ^voice.Asr, samples: []f32, rate: int) -> (text: string, ok: bool) {
	stream, err := voice.stream_open(asr)
	if len(err) > 0 {
		fail("%s", err)
		return
	}
	defer voice.stream_close(&stream)
	step := rate / 10
	t0 := time.tick_now()
	first_partial := time.Duration(0)
	partials := 0
	last := ""
	for at := 0; at < len(samples); at += step {
		n := min(step, len(samples) - at)
		if e := voice.stream_add(&stream, samples[at:at + n], rate); len(e) > 0 {
			fail("%s", e)
			return
		}
		// a partial about every quarter second of audio
		if (at / step) % 3 == 2 {
			t, _, e := voice.stream_text(&stream, false)
			if len(e) > 0 {
				fail("%s", e)
				return
			}
			if t != last && len(t) > 0 {
				partials += 1
				if first_partial == 0 do first_partial = time.tick_since(t0)
				last = t
			}
		}
	}
	feed := time.tick_since(t0)
	t1 := time.tick_now()
	voice.stream_stop(&stream)
	final, _, e := voice.stream_text(&stream, true)
	if len(e) > 0 {
		fail("%s", e)
		return
	}
	finish := time.tick_since(t1)
	seconds := f64(len(samples)) / f64(rate)
	timing("asr_feed", feed)
	timing("asr_after_stop", finish)
	timing("asr_first_partial_wall", first_partial)
	fmt.printf("INFO audio=%.2fs partials=%d feed_realtime_factor=%.3f\n", seconds, partials, time.duration_seconds(feed) / seconds)
	return voice.tidy_transcript(final), true
}

check_asr :: proc(l: voice.Layout, args: []string) {
	if len(args) < 2 do fail("asr needs WAV and the expected words")
	if failed do return
	api := load_api(l)
	if api == nil do return
	asr, ok := load_asr(api, l)
	if !ok do return
	w, wok := load_wav(args[0])
	if !wok do return
	min_match := f32(0.8)
	if len(args) > 2 {
		v, _ := strconv.parse_f64(args[2])
		min_match = f32(v)
	}
	text, tok := transcribe(&asr, w.samples, w.rate)
	if !tok do return
	fmt.printf("HEARD \"%s\"\n", text)
	fmt.printf("WANTED \"%s\"\n", args[1])
	m := voice.word_match(args[1], text)
	if m >= min_match do pass("%.0f%% of the words heard, in order (needed %.0f%%)", m * 100, min_match * 100)
	else do fail("%.0f%% of the words heard, in order (needed %.0f%%)", m * 100, min_match * 100)
}

/// real speech whose words are not known to the letter: some phrases must be in it
check_phrases :: proc(l: voice.Layout, args: []string) {
	if len(args) < 3 do fail("phrases needs WAV, MIN and phrases")
	if failed do return
	api := load_api(l)
	if api == nil do return
	asr, ok := load_asr(api, l)
	if !ok do return
	w, wok := load_wav(args[0])
	if !wok do return
	text, tok := transcribe(&asr, w.samples, w.rate)
	if !tok do return
	fmt.printf("HEARD \"%s\"\n", text)
	need, _ := strconv.parse_int(args[1])
	lower := strings.to_lower(text)
	found := 0
	for p in args[2:] {
		if strings.contains(lower, strings.to_lower(p)) {
			found += 1
			pass("heard \"%s\"", p)
		} else {
			fmt.printf("  --    did not hear \"%s\"\n", p)
		}
	}
	if found >= need do pass("%d of %d phrases (needed %d)", found, len(args) - 2, need)
	else do fail("%d of %d phrases (needed %d)", found, len(args) - 2, need)
}

// ---------------------------------------------------------------- speaking

say :: proc(tts: ^voice.Tts, text: string) -> (samples: []f32, rate: int, ok: bool) {
	t0 := time.tick_now()
	s, r, err := voice.tts_say(tts, text)
	if len(err) > 0 {
		fail("%s", err)
		return
	}
	d := time.tick_since(t0)
	timing("tts_synthesis", d)
	seconds := f64(len(s)) / f64(r)
	fmt.printf("INFO speech=%.2fs synthesis_realtime_factor=%.3f rate=%d\n", seconds, time.duration_seconds(d) / seconds, r)
	return s, r, true
}

/// non-silent, a number everywhere, and a sensible length for the words
judge_speech :: proc(text: string, samples: []f32, rate: int) {
	st := voice.analyze(samples, rate)
	fmt.printf("INFO seconds=%.2f rms=%.4f peak=%.3f active=%.0f%% bad=%d\n", st.seconds, st.rms, st.peak, st.active * 100, st.bad)
	if st.bad == 0 do pass("every sample is a number in range")
	else do fail("%d samples are not numbers or out of range", st.bad)
	if st.rms > 0.01 && st.peak > 0.1 do pass("not silent (rms %.3f, peak %.2f)", st.rms, st.peak)
	else do fail("silent or nearly (rms %.4f, peak %.3f)", st.rms, st.peak)
	if st.active > 0.5 do pass("%.0f%% of the 20 ms frames carry sound", st.active * 100)
	else do fail("only %.0f%% of the frames carry sound", st.active * 100)
	words := len(strings.fields(text))
	if voice.sensible_length(words, st.seconds) do pass("%.1f s for %d words", st.seconds, words)
	else do fail("%.1f s for %d words is not speech", st.seconds, words)
}

check_tts :: proc(l: voice.Layout, args: []string) {
	if len(args) < 2 do fail("tts needs a sentence and an output file")
	if failed do return
	api := load_api(l)
	if api == nil do return
	tts, ok := load_tts(api, l)
	if !ok do return
	samples, rate, sok := say(&tts, args[0])
	if !sok do return
	judge_speech(args[0], samples, rate)
	wav := voice.wav_encode16(samples, rate)
	if err := os.write_entire_file(args[1], wav); err != nil do fail("cannot write %s", args[1])
	else do pass("wrote %s (%d bytes)", args[1], len(wav))
}

check_roundtrip :: proc(l: voice.Layout, args: []string) {
	if len(args) < 1 do fail("roundtrip needs a sentence")
	if failed do return
	api := load_api(l)
	if api == nil do return
	asr, aok := load_asr(api, l)
	if !aok do return
	tts, tok := load_tts(api, l)
	if !tok do return
	samples, rate, sok := say(&tts, args[0])
	if !sok do return
	judge_speech(args[0], samples, rate)
	text, hok := transcribe(&asr, samples, rate)
	if !hok do return
	fmt.printf("SAID  \"%s\"\nHEARD \"%s\"\n", args[0], text)
	m := voice.word_match(args[0], text)
	if m >= 0.8 do pass("the recognizer heard %.0f%% of what the voice said", m * 100)
	else do fail("the recognizer heard %.0f%% of what the voice said", m * 100)
}

// ---------------------------------------------------------------- through a sound server

/// The engine as Iris uses it: the voice plays to a sink, the microphone
/// is that sink's monitor, and what was heard comes back as a transcript.
check_loop :: proc(l: voice.Layout, args: []string) {
	if len(args) < 2 do fail("loop needs a sentence and a sink")
	if failed do return
	e: voice.Engine
	voice.engine_init(&e, l)
	e.sink = args[1]
	e.source = strings.concatenate({args[1], ".monitor"})
	// the models load first, so the timing is of listening and speaking
	if err := voice.engine_warm_asr(&e); len(err) > 0 {
		fail("%s", err)
		return
	}
	if err := voice.engine_warm_tts(&e); len(err) > 0 {
		fail("%s", err)
		return
	}
	t0 := time.tick_now()
	if !voice.listen_start(&e) {
		fail("listening did not start")
		return
	}
	time.sleep(600 * time.Millisecond) // the microphone is open before the voice speaks
	voice.speak(&e, args[0])
	spoken := false
	deadline := time.tick_now()
	partials := 0
	for time.duration_seconds(time.tick_since(deadline)) < 60 {
		time.sleep(50 * time.Millisecond)
		for ev in voice.poll(&e) {
			#partial switch ev.kind {
			case .Spoken: spoken = true
			case .Partial: partials += 1
			case .Error: fail("%s", ev.text)
			}
		}
		if failed do return
		if spoken do break
	}
	if !spoken {
		fail("the voice never finished speaking")
		return
	}
	timing("loop_speaking", time.tick_since(t0))
	time.sleep(700 * time.Millisecond) // the tail of the sound reaches the microphone
	voice.listen_stop(&e)
	final := ""
	got := false
	stop_at := time.tick_now()
	for time.duration_seconds(time.tick_since(stop_at)) < 30 && !got {
		time.sleep(20 * time.Millisecond)
		for ev in voice.poll(&e) {
			#partial switch ev.kind {
			case .Final:
				final, got = strings.clone(ev.text), true
				timing("loop_final_after_stop", time.Duration(ev.ms) * time.Millisecond)
			case .Error: fail("%s", ev.text)
			}
		}
		if failed do return
	}
	if !got {
		fail("no transcript after stopping")
		return
	}
	fmt.printf("SAID  \"%s\"\nHEARD \"%s\"\nINFO partials=%d\n", args[0], final, partials)
	m := voice.word_match(args[0], final)
	if m >= 0.7 do pass("through the sound server, %.0f%% of the words came back", m * 100)
	else do fail("through the sound server, %.0f%% of the words came back", m * 100)
	voice.engine_shutdown(&e)
}

// ---------------------------------------------------------------- the manifests

print_manifests :: proc(l: voice.Layout) {
	api := load_api(l)
	if api == nil do return
	s, err := voice.manifest_stt(api)
	if len(err) > 0 do fail("stt: %s", err)
	else do fmt.printf("STT %s\n", s)
	t, terr := voice.manifest_tts(api, voice.layout_tts(l))
	if len(terr) > 0 do fail("tts: %s", terr)
	else do fmt.printf("TTS %s\n", t)
}
