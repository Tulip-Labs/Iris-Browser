// Voice in the window: a mic button and a speaker button beside the input.
// Both are off until you press them, and nothing of voice is loaded until
// then. Hold the mic and speak (let go to finish; a tap keeps it listening
// until the next tap): what Moonshine (tiny, streaming) heard goes into the
// input, to read, change and send; it never runs by itself. The speaker
// reads Iris's reply line aloud with Kokoro (82M) while it is on.
//
// Everything of voice is in ../voice, loaded with dlopen from the data
// folder's models/voice when first used; this file is the window's side of
// it: the buttons, the line of words above the input, where the text goes.
// Without the models the buttons say how to install them (voice never
// downloads anything itself) and do nothing else.
package iris

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import vc "../voice"

/// how long a note above the input stays
NOTE_MS :: 9000

voice: struct {
	e:          vc.Engine,
	inited:     bool,
	mic:        vc.Mic,
	pressed_at: time.Tick,
	heard:      string, // what the recognizer has so far, while listening
	note:       string, // the one line above the input
	note_at:    time.Tick,
	note_id:    int,    // which note a timer is waiting to clear
	polling:    bool,   // a timer is asking the engine for events
}

// ---------------------------------------------------------------- where it lives

/// $IRIS_VOICE_DIR, or models/voice in Iris's data folder (as the planner's model is under models/)
voice_layout :: proc() -> vc.Layout {
	if p := env("IRIS_VOICE_DIR"); len(p) > 0 do return {root = p}
	return {root = join({data_dir(), "models", "voice"}, context.temp_allocator)}
}

@(private="file") voice_engine :: proc() -> ^vc.Engine {
	if !voice.inited {
		voice.inited = true
		vc.engine_init(&voice.e, {root = strings.clone(voice_layout().root)})
		// a particular microphone or speakers, by the sound server's names (the check uses these)
		voice.e.source = strings.clone(env("IRIS_VOICE_SOURCE"))
		voice.e.sink = strings.clone(env("IRIS_VOICE_SINK"))
	}
	return &voice.e
}

voice_shutdown :: proc() {
	if voice.inited do vc.engine_shutdown(&voice.e)
}

// ---------------------------------------------------------------- the line above the input

voice_note :: proc(text: string) {
	delete(voice.note)
	voice.note = strings.clone(text)
	voice.note_at = time.tick_now()
	voice.note_id += 1
	id := voice.note_id
	after(NOTE_MS + 100, proc(d: rawptr) {
		if int(uintptr(d)) == voice.note_id do chrome_push()
	}, rawptr(uintptr(id)))
	chrome_push()
}

/// the note gone (the render check, between pictures)
voice_clear_note :: proc() {
	delete(voice.note)
	voice.note = ""
	voice.note_id += 1
}

/// What the line above the input says now, and its label: what voice is doing,
/// else the last note while it is recent; ("", "") for nothing.
voice_line :: proc() -> (label, text: string) {
	switch voice.mic {
	case .Held, .Latched:
		hint := voice.mic == .Held ? "release to finish" : "tap the mic to finish"
		if len(voice.heard) > 0 do return "LISTENING", voice.heard
		return "LISTENING", hint
	case .Finishing:
		return "READING", "what you said"
	case .Idle:
	}
	if voice.inited && vc.is_speaking(&voice.e) do return "SPEAKING", "Esc stops it"
	if len(voice.note) > 0 && time.duration_milliseconds(time.tick_since(voice.note_at)) < NOTE_MS do return "VOICE", voice.note
	return "", ""
}

/// what voice is doing needs frames while it runs (the line changes)
voice_active :: proc() -> bool {
	return voice.mic != .Idle || (voice.inited && vc.engine_busy(&voice.e))
}

// ---------------------------------------------------------------- the mic

voice_hearing_ready :: proc() -> bool { return vc.stt_status(voice_layout()) == .Ready }
voice_speaking_ready :: proc() -> bool { return vc.tts_status(voice_layout()) == .Ready }

/// the mic button went down
voice_mic_press :: proc() {
	e := voice_engine()
	was := voice.mic
	next, fx := vc.mic_step(voice.mic, .Press, voice_hearing_ready())
	voice.mic = next
	switch fx {
	case .Start:
		// Iris does not listen to itself
		vc.speak_stop(e)
		if !vc.listen_start(e) {
			voice.mic = .Idle
			voice_note("Voice is still finishing the last one. Try again in a moment.")
			return
		}
		delete(voice.heard)
		voice.heard = ""
		voice.pressed_at = time.tick_now()
		voice_poll_start()
	case .Stop: vc.listen_stop(e)
	case .Explain: voice_note(vc.install_hint(voice_layout()))
	case .Discard, .None:
	}
	if was != voice.mic do chrome_push()
}

/// the mic button came up (anywhere: the press is followed to its end)
voice_mic_release :: proc() {
	if voice.mic == .Idle do return
	held := int(time.duration_milliseconds(time.tick_since(voice.pressed_at)))
	next, fx := vc.mic_step(voice.mic, .Release, true, held)
	voice.mic = next
	if fx == .Stop do vc.listen_stop(voice_engine())
	chrome_push()
}

/// Esc: stop listening and drop it, or stop speaking; true if there was something to stop
voice_escape :: proc() -> bool {
	if !voice.inited do return false
	if voice.mic != .Idle {
		_, fx := vc.mic_step(voice.mic, .Cancel, true)
		voice.mic = .Idle
		if fx == .Discard do vc.listen_cancel(&voice.e)
		delete(voice.heard)
		voice.heard = ""
		chrome_push()
		return true
	}
	if vc.is_speaking(&voice.e) {
		vc.speak_stop(&voice.e)
		chrome_push()
		return true
	}
	return false
}

/// Asks the engine for what happened, about ten times a second while voice does anything
@(private="file") voice_poll_start :: proc() {
	if voice.polling do return
	voice.polling = true
	every(100, proc(d: rawptr) -> bool {
		voice_poll()
		if voice_active() do return true
		voice.polling = false
		chrome_push()
		return false
	}, nil)
}

@(private="file") voice_poll :: proc() {
	if !voice.inited do return
	for ev in vc.poll(&voice.e, context.temp_allocator) {
		defer vc.event_free(ev)
		switch ev.kind {
		case .Partial:
			if voice.mic == .Held || voice.mic == .Latched {
				delete(voice.heard)
				voice.heard = strings.clone(ev.text)
			}
		case .Final:
			// the session ended: with words they go into the input, for you to read and send
			voice.mic, _ = vc.mic_step(voice.mic, .Done, true)
			delete(voice.heard)
			voice.heard = ""
			if len(ev.text) > 0 {
				voice_into_input(&ui.start, ev.text)
				focus_field(.Start)
				voice_note(fmt.tprintf("Heard in %d ms. Press Enter to send, or change it first.", ev.ms))
			} else {
				voice_note("Heard nothing. Hold the mic and speak, then let go.")
			}
		case .Spoken:
		case .Error:
			_, fx := vc.mic_step(voice.mic, .Failed, true)
			voice.mic = .Idle
			if fx == .Discard do vc.listen_cancel(&voice.e)
			delete(voice.heard)
			voice.heard = ""
			voice_note(ev.text)
		}
	}
	chrome_push()
}

/// the transcript goes in at the cursor, a space apart from the words already there
voice_into_input :: proc(l: ^Line, text: string) {
	have := line_string(l)
	if len(have) > 0 && l.cursor > 0 && have[l.cursor - 1] != ' ' do line_insert(l, " ")
	line_insert(l, text)
}

// ---------------------------------------------------------------- the speaker

voice_speaker_on :: proc() -> bool { return settings().speakReplies }

/// the speaker button: on reads each reply aloud; it will not turn on without a voice installed
voice_speaker_toggle :: proc() {
	s := settings()
	if s.speakReplies {
		s.speakReplies = false
		settings_save()
		if voice.inited do vc.speak_stop(&voice.e)
		voice_note("Replies are not read aloud.")
	} else if !voice_speaking_ready() {
		voice_note(vc.install_hint(voice_layout()))
	} else {
		s.speakReplies = true
		settings_save()
		voice_note("Replies are read aloud (Esc stops one).")
	}
	chrome_push()
}

/// the words of the replies Iris gave after message `from` of the chat
voice_reply_text :: proc(msgs: []Chat_Msg, from: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for m in msgs[min(from, len(msgs)):] do if m.kind == .Said && len(m.text) > 0 {
		if strings.builder_len(b) > 0 do strings.write_byte(&b, ' ')
		strings.write_string(&b, m.text)
	}
	return strings.to_string(b)
}

/// Iris answered: with the speaker on, the answer is read aloud (the chat has it, too)
voice_after_reply :: proc(c: ^Chat, from: int) {
	if !voice_speaker_on() || !voice_speaking_ready() do return
	text := vc.speakable(voice_reply_text(c.msgs[:], from), context.temp_allocator)
	e := voice_engine()
	if vc.speak_step(true, vc.is_speaking(e), text) == .None do return
	vc.speak(e, text)
	voice_poll_start()
}

// ---------------------------------------------------------------- the input's row

Composer_Cols :: struct {
	field:     int, // the field's box: from the composer's first column, this wide
	send:      int, // columns of the buttons (-1 where there is no room)
	mic:       int,
	speaker:   int,
	palette:   int,
	downloads: int,
}

BUTTON_W :: 5
SEND_W :: 8

/// The input's row for a composer w cells wide starting at `col`: the field,
/// SEND, then (as the window allows) the mic and speaker, the palette and the
/// downloads, each one box of five cells with a cell between.
composer_cols :: proc(col, w: int) -> Composer_Cols {
	cols := Composer_Cols{mic = -1, speaker = -1, palette = -1, downloads = -1}
	voice_buttons := w >= 72
	small_buttons := w >= 54
	extras := (small_buttons ? 12 : 0) + (voice_buttons ? 12 : 0)
	cols.field = w - SEND_W - extras
	cols.send = col + cols.field
	x := cols.send + SEND_W + 1
	if voice_buttons {
		cols.mic, cols.speaker = x, x + BUTTON_W + 1
		x += 2 * (BUTTON_W + 1)
	}
	if small_buttons {
		cols.palette, cols.downloads = x, x + BUTTON_W + 1
	}
	return cols
}

// ---------------------------------------------------------------- tests

@(test) test_composer_cols :: proc(t: ^testing.T) {
	for w in 30 ..= 240 {
		c := composer_cols(4, w)
		// every box inside the composer, none over another
		boxes := make([dynamic][2]int, context.temp_allocator)
		append(&boxes, [2]int{4, c.field}, [2]int{c.send, SEND_W})
		for x in ([]int{c.mic, c.speaker, c.palette, c.downloads}) do if x >= 0 do append(&boxes, [2]int{x, BUTTON_W})
		for bx, i in boxes {
			testing.expectf(t, bx.x >= 4 && bx.x + bx.y <= 4 + w, "w=%d: box %d (%v) leaves the composer", w, i, bx)
			for o, j in boxes do if j > i do testing.expectf(t, bx.x + bx.y <= o.x || o.x + o.y <= bx.x, "w=%d: boxes %d and %d overlap", w, i, j)
		}
		testing.expectf(t, c.field >= 20, "w=%d: the field is %d cells", w, c.field)
		// the mic and speaker come together, and with the old buttons
		testing.expect_value(t, c.mic >= 0, w >= 72)
		testing.expect_value(t, c.speaker >= 0, w >= 72)
		testing.expect_value(t, c.palette >= 0, w >= 54)
		testing.expect_value(t, c.downloads >= 0, w >= 54)
	}
	// the buttons that were there keep their order and their spacing
	c := composer_cols(4, 60)
	testing.expect_value(t, c.palette, c.send + SEND_W + 1)
	testing.expect_value(t, c.downloads, c.palette + BUTTON_W + 1)
	testing.expect_value(t, c.downloads + BUTTON_W, 4 + 60)
}

@(test) test_voice_into_input :: proc(t: ^testing.T) {
	l: Line
	defer line_free(&l)
	voice_into_input(&l, "open odin-lang.org")
	testing.expect_value(t, line_string(&l), "open odin-lang.org")
	// after words already typed: a space between
	line_set(&l, "please")
	voice_into_input(&l, "open odin-lang.org")
	testing.expect_value(t, line_string(&l), "please open odin-lang.org")
	line_set(&l, "please ")
	voice_into_input(&l, "go")
	testing.expect_value(t, line_string(&l), "please go")
}

@(test) test_voice_reply_text :: proc(t: ^testing.T) {
	msgs := []Chat_Msg{
		{kind = .User, text = "open odin-lang.org"},
		{kind = .Said, text = "Opening odin-lang.org."},
		{kind = .Nodes},
		{kind = .Said, text = "Done."},
	}
	testing.expect_value(t, voice_reply_text(msgs, 1), "Opening odin-lang.org. Done.")
	// only what came after the line that was sent
	testing.expect_value(t, voice_reply_text(msgs, 2), "Done.")
	testing.expect_value(t, voice_reply_text(msgs, 4), "")
	testing.expect_value(t, voice_reply_text(msgs, 9), "")
	testing.expect_value(t, vc.speakable(voice_reply_text(msgs, 0), context.temp_allocator), "Opening odin-lang.org. Done.")
}

@(test) test_voice_not_installed_explains :: proc(t: ^testing.T) {
	// a folder with nothing in it: the mic says how to install, and listens to nothing
	dir := join({os.get_env("TMPDIR", context.temp_allocator) != "" ? os.get_env("TMPDIR", context.temp_allocator) : "/tmp", "iris-voice-test-empty"}, context.temp_allocator)
	make_dirs(dir)
	os.set_env("IRIS_VOICE_DIR", dir)
	defer os.unset_env("IRIS_VOICE_DIR")
	testing.expect_value(t, voice_layout().root, dir)
	testing.expect(t, !voice_hearing_ready())
	testing.expect(t, !voice_speaking_ready())
	voice_mic_press()
	testing.expect_value(t, voice.mic, vc.Mic.Idle)
	testing.expect(t, strings.contains(voice.note, "voice_models.nim") && strings.contains(voice.note, dir), voice.note)
	testing.expect(t, voice.e.session == nil, "a session started with nothing installed")
	label, text := voice_line()
	testing.expect_value(t, label, "VOICE")
	testing.expect(t, strings.contains(text, "not installed"))
	// the speaker does not turn on either
	s := settings()
	was := s.speakReplies
	s.speakReplies = false
	voice_speaker_toggle()
	testing.expect(t, !settings().speakReplies, "the speaker turned on with no voice installed")
	settings().speakReplies = was
	// and a reply is not read
	c := Chat{}
	append(&c.msgs, Chat_Msg{kind = .Said, text = "Hello."})
	voice_after_reply(&c, 0)
	testing.expect(t, !vc.is_speaking(&voice.e))
	delete(c.msgs)
}

@(test) test_voice_icons_exist :: proc(t: ^testing.T) {
	// the mic and the speaker are in the icon set, as for the tab's sound button
	for ic in ([]Icon{.Mic, .Speaker, .Speaker_Off}) {
		sv := svg_parse(ICON_SVG[ic])
		testing.expectf(t, len(sv.shapes) > 0, "icon %v has no shapes", ic)
	}
}
