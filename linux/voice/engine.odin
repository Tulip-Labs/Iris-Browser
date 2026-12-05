package voice

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// ---------------------------------------------------------------- the engine

// Everything that takes time runs on threads of its own: the microphone, the
// recognizer, the voice. The window talks to the engine from its one thread
// (listen_start, listen_stop, speak, poll) and learns what happened from the
// events poll returns; nothing here calls back into the window.

Event_Kind :: enum u8 {
	Partial,  // what has been heard so far, while listening (text)
	Final,    // the whole of what was said (text; "" if nothing was heard)
	Spoken,   // a reply has been said to its end, or was stopped
	Error,    // something could not go on (text says why)
}

Event :: struct {
	kind: Event_Kind,
	text: string, // owned by the event (event_free)
	ms:   int,    // Final: how long the recognizer took after you let go
}

event_free :: proc(e: Event) {
	delete(e.text, runtime.heap_allocator())
}

Engine :: struct {
	layout:   Layout,
	source:   string, // the microphone's name on the sound server, "" for the default
	sink:     string, // the speakers' name, "" for the default

	mu:       sync.Mutex, // events, session
	events:   [dynamic]Event,
	session:  ^Session,

	// the runtimes, loaded the first time they are wanted and kept
	load_mu:  sync.Mutex,
	api:      ^Api,
	pulse:    ^Pulse,
	asr:      Asr,
	asr_ok:   bool,
	tts:      Tts,
	tts_ok:   bool,

	speaker:  Speaker,
}

engine_init :: proc(e: ^Engine, layout: Layout) {
	e.layout = layout
	e.events = make([dynamic]Event, runtime.heap_allocator())
	e.asr.handle, e.tts.handle = -1, -1
}

@(private) push_event :: proc(e: ^Engine, kind: Event_Kind, text: string, ms := 0) {
	sync.mutex_guard(&e.mu)
	append(&e.events, Event{kind = kind, text = strings.clone(text, runtime.heap_allocator()), ms = ms})
}

/// the events since the last call, oldest first; free each with event_free
poll :: proc(e: ^Engine, allocator := context.temp_allocator) -> []Event {
	sync.mutex_guard(&e.mu)
	out := make([]Event, len(e.events), allocator)
	copy(out, e.events[:])
	clear(&e.events)
	return out
}

/// listening or speaking: the window keeps asking for events
engine_busy :: proc(e: ^Engine) -> bool {
	sync.mutex_guard(&e.mu)
	return e.session != nil || len(e.events) > 0 || sync.atomic_load(&e.speaker.speaking) || sync.atomic_load(&e.speaker.queued)
}

// ---------------------------------------------------------------- loading what is needed

/// the library, loaded now if it is not yet (not kept when it fails: it may be installed later)
@(private) get_api :: proc(e: ^Engine) -> (^Api, string) {
	sync.mutex_guard(&e.load_mu)
	if e.api != nil do return e.api, ""
	a, err := api_load(layout_lib(e.layout), runtime.heap_allocator())
	if a == nil do return nil, err
	e.api = a
	return a, ""
}

@(private) get_pulse :: proc(e: ^Engine) -> (^Pulse, string) {
	sync.mutex_guard(&e.load_mu)
	if e.pulse != nil do return e.pulse, ""
	p, err := pulse_load(runtime.heap_allocator())
	if p == nil do return nil, err
	e.pulse = p
	return p, ""
}

@(private) get_asr :: proc(e: ^Engine) -> (^Asr, string) {
	api, err := get_api(e)
	if api == nil do return nil, err
	sync.mutex_guard(&e.load_mu)
	if e.asr_ok do return &e.asr, ""
	if stt_status(e.layout) != .Ready do return nil, install_hint(e.layout, runtime.heap_allocator())
	asr, aerr := asr_load(api, layout_stt(e.layout))
	if len(aerr) > 0 do return nil, aerr
	e.asr, e.asr_ok = asr, true
	return &e.asr, ""
}

@(private) get_tts :: proc(e: ^Engine) -> (^Tts, string) {
	api, err := get_api(e)
	if api == nil do return nil, err
	sync.mutex_guard(&e.load_mu)
	if e.tts_ok do return &e.tts, ""
	if tts_status(e.layout) != .Ready do return nil, install_hint(e.layout, runtime.heap_allocator())
	tts, terr := tts_load(api, layout_tts(e.layout))
	if len(terr) > 0 do return nil, terr
	e.tts, e.tts_ok = tts, true
	return &e.tts, ""
}

/// Loads the recognizer ahead of use (what the check times). No part of Iris calls this:
/// the first press loads it.
engine_warm_asr :: proc(e: ^Engine) -> (err: string) {
	_, err = get_asr(e)
	return
}

engine_warm_tts :: proc(e: ^Engine) -> (err: string) {
	_, err = get_tts(e)
	return
}

// ---------------------------------------------------------------- listening

/// Capture is 16 kHz mono; the ring holds a minute, as long as listening may go
RATE :: 16000
CHUNK :: RATE / 50 // 20 ms

Session :: struct {
	e:            ^Engine,
	ring:         Ring,
	stop:         bool,
	discard:      bool,
	capture_done: bool,
	failed:       bool,
	stopped_at:   time.Tick,
}

/// Begins listening: the microphone opens and the recognizer loads at the
/// same time (what you say first waits in the ring). False if a session is
/// already running.
listen_start :: proc(e: ^Engine) -> bool {
	sync.mutex_guard(&e.mu)
	if e.session != nil do return false
	s := new(Session, runtime.heap_allocator())
	s.e = e
	s.ring = ring_make(RATE * (MAX_LISTEN_MS / 1000 + 5), runtime.heap_allocator())
	e.session = s
	thread.create_and_start_with_poly_data(s, capture_main, self_cleanup = true)
	thread.create_and_start_with_poly_data(s, recognize_main, self_cleanup = true)
	return true
}

/// Ends listening: the microphone closes, what was heard is finished, and a
/// Final event follows.
listen_stop :: proc(e: ^Engine) {
	sync.mutex_guard(&e.mu)
	if s := e.session; s != nil && !sync.atomic_load(&s.stop) {
		s.stopped_at = time.tick_now()
		sync.atomic_store(&s.stop, true)
	}
}

/// Ends listening and throws away what was heard (no Final follows)
listen_cancel :: proc(e: ^Engine) {
	sync.mutex_guard(&e.mu)
	if s := e.session; s != nil {
		sync.atomic_store(&s.discard, true)
		sync.atomic_store(&s.stop, true)
	}
}

@(private) capture_main :: proc(s: ^Session) {
	e := s.e
	defer {
		sync.atomic_store(&s.capture_done, true)
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	}
	p, perr := get_pulse(e)
	if p == nil {
		push_event(e, .Error, perr)
		sync.atomic_store(&s.failed, true)
		sync.atomic_store(&s.stop, true)
		return
	}
	h, herr := pulse_record(p, e.source)
	if h == nil {
		push_event(e, .Error, herr)
		sync.atomic_store(&s.failed, true)
		sync.atomic_store(&s.stop, true)
		return
	}
	defer p.close(h)
	chunk: [CHUNK]f32
	began := time.tick_now()
	for !sync.atomic_load(&s.stop) {
		perr: i32
		if p.read(h, &chunk[0], size_of(chunk), &perr) < 0 {
			push_event(e, .Error, fmt.tprintf("the microphone stopped: %s", pulse_error(p, perr)))
			sync.atomic_store(&s.failed, true)
			sync.atomic_store(&s.stop, true)
			return
		}
		ring_push(&s.ring, chunk[:])
		if time.duration_milliseconds(time.tick_since(began)) > MAX_LISTEN_MS {
			// a latched mic left on: it ends itself, and what it heard is kept
			sync.atomic_store(&s.stop, true)
		}
	}
}

@(private) recognize_main :: proc(s: ^Session) {
	e := s.e
	final, ms, ok := recognize(s)
	// the session is over before its result is told, so the next press can begin at once
	sync.atomic_store(&s.stop, true)
	for !sync.atomic_load(&s.capture_done) do time.sleep(2 * time.Millisecond)
	{
		sync.mutex_guard(&e.mu)
		ring_destroy(&s.ring, runtime.heap_allocator())
		e.session = nil
		free(s, runtime.heap_allocator())
	}
	if ok do push_event(e, .Final, final, ms)
	delete(final, runtime.heap_allocator())
	runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
}

/// the recognizer's side of a session; the text, how long it took after the
/// stop, and whether there is a result to tell (not when discarded or failed)
@(private) recognize :: proc(s: ^Session) -> (final: string, ms: int, ok: bool) {
	e := s.e
	fail :: proc(s: ^Session, why: string) {
		push_event(s.e, .Error, why)
		sync.atomic_store(&s.failed, true)
		sync.atomic_store(&s.stop, true)
	}
	asr, aerr := get_asr(e)
	if asr == nil {
		fail(s, aerr)
		return
	}
	stream, serr := stream_open(asr)
	if len(serr) > 0 {
		fail(s, serr)
		return
	}
	defer stream_close(&stream)

	buf := make([]f32, RATE / 10, runtime.heap_allocator())
	defer delete(buf, runtime.heap_allocator())
	last_text: string
	defer delete(last_text, runtime.heap_allocator())
	last_run := time.tick_now()
	for {
		n := ring_pop(&s.ring, buf)
		if n > 0 {
			if err := stream_add(&stream, buf[:n], RATE); len(err) > 0 {
				fail(s, err)
				break
			}
		}
		stopping := sync.atomic_load(&s.stop)
		if stopping && sync.atomic_load(&s.capture_done) && ring_len(&s.ring) == 0 do break
		// a partial transcript about every quarter second while listening
		if !stopping && time.duration_milliseconds(time.tick_since(last_run)) >= 250 {
			last_run = time.tick_now()
			text, _, terr := stream_text(&stream, false, runtime.heap_allocator())
			if len(terr) > 0 {
				fail(s, terr)
				break
			}
			if text != last_text {
				push_event(e, .Partial, text)
				delete(last_text, runtime.heap_allocator())
				last_text = text
			} else {
				delete(text, runtime.heap_allocator())
			}
		}
		if n == 0 do time.sleep(8 * time.Millisecond)
	}
	if sync.atomic_load(&s.discard) || sync.atomic_load(&s.failed) do return
	// the end: what is left is read, every line is complete
	stream_stop(&stream)
	text, _, terr := stream_text(&stream, true, runtime.heap_allocator())
	defer delete(text, runtime.heap_allocator())
	if len(terr) > 0 {
		push_event(e, .Error, terr)
		return
	}
	final = tidy_transcript(text, runtime.heap_allocator())
	return final, int(time.duration_milliseconds(time.tick_since(s.stopped_at))), true
}

// ---------------------------------------------------------------- speaking

Speaker :: struct {
	mu:       sync.Mutex,
	cond:     sync.Cond,
	text:     string, // the next thing to say (heap), "" for none
	started:  bool,   // the thread exists
	cancel:   bool,
	speaking: bool,
	queued:   bool,
	quit:     bool,
}

/// Says a reply, in place of whatever is being said. Returns at once.
speak :: proc(e: ^Engine, text: string) {
	sp := &e.speaker
	sync.mutex_lock(&sp.mu)
	delete(sp.text, runtime.heap_allocator())
	sp.text = strings.clone(text, runtime.heap_allocator())
	sync.atomic_store(&sp.queued, true)
	sync.atomic_store(&sp.cancel, true)
	if !sp.started {
		sp.started = true
		thread.create_and_start_with_poly_data(e, speaker_main, self_cleanup = true)
	}
	sync.mutex_unlock(&sp.mu)
	sync.cond_signal(&sp.cond)
}

/// the speaker's thread ends (the window is closing)
engine_shutdown :: proc(e: ^Engine) {
	listen_cancel(e)
	speak_stop(e)
	sp := &e.speaker
	sync.mutex_lock(&sp.mu)
	sp.quit = true
	sync.mutex_unlock(&sp.mu)
	sync.cond_signal(&sp.cond)
}

/// stops what is being said, and anything queued
speak_stop :: proc(e: ^Engine) {
	sp := &e.speaker
	sync.mutex_lock(&sp.mu)
	delete(sp.text, runtime.heap_allocator())
	sp.text = {}
	sync.atomic_store(&sp.queued, false)
	sync.atomic_store(&sp.cancel, true)
	sync.mutex_unlock(&sp.mu)
}

is_speaking :: proc(e: ^Engine) -> bool {
	return sync.atomic_load(&e.speaker.speaking) || sync.atomic_load(&e.speaker.queued)
}

@(private) speaker_main :: proc(e: ^Engine) {
	sp := &e.speaker
	for {
		sync.mutex_lock(&sp.mu)
		for len(sp.text) == 0 && !sp.quit do sync.cond_wait(&sp.cond, &sp.mu)
		if sp.quit {
			sync.mutex_unlock(&sp.mu)
			return
		}
		text := sp.text
		sp.text = {}
		sync.atomic_store(&sp.cancel, false)
		sync.atomic_store(&sp.queued, false)
		sync.atomic_store(&sp.speaking, true)
		sync.mutex_unlock(&sp.mu)

		say_all(e, text)
		delete(text, runtime.heap_allocator())
		sync.atomic_store(&sp.speaking, false)
		push_event(e, .Spoken, "")
		runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	}
}

/// each sentence is made and played in turn: a stop takes effect between them
/// and within one (the audio is written in tenths of a second)
@(private) say_all :: proc(e: ^Engine, text: string) {
	sp := &e.speaker
	tts, terr := get_tts(e)
	if tts == nil {
		push_event(e, .Error, terr)
		return
	}
	p, perr := get_pulse(e)
	if p == nil {
		push_event(e, .Error, perr)
		return
	}
	out: rawptr
	out_rate := 0
	defer if out != nil {
		perr: i32
		if sync.atomic_load(&sp.cancel) do p.flush(out, &perr)
		else do p.drain(out, &perr)
		p.close(out)
	}
	for sentence in sentences(text, context.temp_allocator) {
		if sync.atomic_load(&sp.cancel) do return
		samples, rate, err := tts_say(tts, sentence, runtime.heap_allocator())
		if len(err) > 0 {
			push_event(e, .Error, err)
			return
		}
		defer delete(samples, runtime.heap_allocator())
		if out == nil {
			h, herr := pulse_play(p, rate, e.sink)
			if h == nil {
				push_event(e, .Error, herr)
				return
			}
			out, out_rate = h, rate
		}
		if rate != out_rate do continue // one voice, one rate: never differs
		step := rate / 10
		for at := 0; at < len(samples); at += step {
			if sync.atomic_load(&sp.cancel) do return
			n := min(step, len(samples) - at)
			werr: i32
			if p.write(out, &samples[at], uint(n * 4), &werr) < 0 {
				push_event(e, .Error, fmt.tprintf("the speakers stopped: %s", pulse_error(p, werr)))
				return
			}
		}
	}
}
