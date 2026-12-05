package voice

import "core:math"

// ---------------------------------------------------------------- is it sound

/// What a stretch of audio is like, enough to tell speech from silence or noise
Stats :: struct {
	seconds:  f32,
	rms:      f32, // over the whole of it
	peak:     f32,
	active:   f32, // the share of 20 ms frames that are louder than silence (0..1)
	bad:      int, // samples that are not numbers or lie outside -1.5..1.5
}

/// a frame whose rms is below this is silence (-50 dBFS)
SILENCE_RMS :: f32(0.003)

analyze :: proc(samples: []f32, rate: int) -> (st: Stats) {
	if len(samples) == 0 || rate <= 0 do return
	st.seconds = f32(len(samples)) / f32(rate)
	sum := f64(0)
	for s in samples {
		if s != s || s > 1.5 || s < -1.5 {
			st.bad += 1
			continue
		}
		sum += f64(s) * f64(s)
		st.peak = max(st.peak, abs(s))
	}
	st.rms = f32(math.sqrt(sum / f64(len(samples))))
	frame := max(rate / 50, 1)
	frames, loud := 0, 0
	for at := 0; at < len(samples); at += frame {
		end := min(at + frame, len(samples))
		fs := f64(0)
		for s in samples[at:end] do if s == s do fs += f64(s) * f64(s)
		frames += 1
		if f32(math.sqrt(fs / f64(end - at))) > SILENCE_RMS do loud += 1
	}
	st.active = f32(loud) / f32(frames)
	return
}

/// Whether speech of `words` words lasting `seconds` is a sensible length:
/// people say 1.5 to 5 words a second; the voice may pause at sentence ends.
sensible_length :: proc(words: int, seconds: f32) -> bool {
	if words <= 0 do return seconds > 0
	per := seconds / f32(words)
	return per >= 0.15 && per <= 1.0
}
