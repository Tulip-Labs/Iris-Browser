package voice

// ---------------------------------------------------------------- the mic button

/// Where the mic button is. Push to talk: hold it, and let go to hear what
/// you said. A quick tap instead starts listening and stays on until the next
/// tap (for those who cannot hold a button down).
Mic :: enum u8 {
	Idle,
	Held,      // the button is down: listening
	Latched,   // a tap: listening until the next press
	Finishing, // listening is over, the last of the audio is being read
}

Mic_Event :: enum u8 {
	Press,
	Release,   // the button came up
	Done,      // the recognizer has the whole of what was said
	Failed,    // capture or recognition could not go on
	Cancel,    // Escape, or the window left
}

/// what the caller does next
Mic_Effect :: enum u8 {
	None,
	Start,     // open the microphone and begin
	Stop,      // close the microphone, finish the transcript
	Discard,   // close the microphone, throw the audio away
	Explain,   // voice is not installed: say how
}

/// a press shorter than this is a tap
TAP_MS :: 350
/// listening never goes on longer than this (a latched mic left on)
MAX_LISTEN_MS :: 60_000

/// One step of the mic button. `ready` is whether the models and the
/// library are there; `held_ms` is how long the button was down (for Release).
mic_step :: proc(s: Mic, e: Mic_Event, ready: bool, held_ms := 0) -> (next: Mic, fx: Mic_Effect) {
	switch s {
	case .Idle:
		#partial switch e {
		case .Press:
			if !ready do return .Idle, .Explain
			return .Held, .Start
		}
	case .Held:
		#partial switch e {
		case .Release:
			if held_ms < TAP_MS do return .Latched, .None
			return .Finishing, .Stop
		case .Failed, .Cancel: return .Idle, .Discard
		}
	case .Latched:
		#partial switch e {
		case .Press: return .Finishing, .Stop
		case .Failed, .Cancel: return .Idle, .Discard
		}
	case .Finishing:
		#partial switch e {
		case .Done, .Failed: return .Idle, .None
		case .Cancel: return .Idle, .Discard
		}
	}
	return s, .None
}

// ---------------------------------------------------------------- the speaker

/// what the speaker does with a reply
Speak_Effect :: enum u8 {
	None,
	Start,     // say it
	Replace,   // stop what is being said, say this
}

/// A reply arrives. `on` is the speaker toggle; `speaking` whether something
/// is being said now; `text` is what would be said (empty: nothing).
speak_step :: proc(on, speaking: bool, text: string) -> Speak_Effect {
	if !on || len(text) == 0 do return .None
	return speaking ? .Replace : .Start
}
