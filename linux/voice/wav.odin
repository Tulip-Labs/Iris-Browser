package voice

import "core:math"
import "core:mem"

// ---------------------------------------------------------------- WAV files

Wav_Error :: enum u8 {
	None,
	Too_Short,    // not even a header
	Not_Riff,     // not a RIFF/WAVE file
	No_Format,    // no "fmt " chunk before the data
	No_Data,      // no "data" chunk
	Unsupported,  // a sample format this does not read (ADPCM, 12 bits, ...)
	Bad_Format,   // a "fmt " chunk that contradicts itself
}

/// a WAV read as mono floats in -1..1
Wav :: struct {
	samples:  []f32,
	rate:     int,
	channels: int, // in the file (the samples are mixed down to one)
	bits:     int,
}

@(private) le16 :: proc(b: []u8, at: int) -> int { return int(b[at]) | int(b[at + 1]) << 8 }
@(private) le32 :: proc(b: []u8, at: int) -> int { return le16(b, at) | le16(b, at + 2) << 16 }

/// Reads a RIFF/WAVE file: integer PCM of 8, 16, 24 or 32 bits, or 32 or 64
/// bit float, any rate, any number of channels (mixed to one). Chunks it does
/// not know are skipped; a data chunk whose size is 0, too big, or the
/// streaming 0xFFFFFFFF reads to the end of the file, as recorders that were
/// cut short leave them.
wav_parse :: proc(data: []u8, allocator := context.allocator) -> (w: Wav, err: Wav_Error) {
	if len(data) < 12 do return {}, .Too_Short
	if string(data[0:4]) != "RIFF" || string(data[8:12]) != "WAVE" do return {}, .Not_Riff
	pos := 12
	have_fmt := false
	tag, channels, rate, bits, block: int
	for pos + 8 <= len(data) {
		id := string(data[pos:pos + 4])
		size := le32(data, pos + 4)
		body := pos + 8
		switch id {
		case "fmt ":
			if size < 16 || body + 16 > len(data) do return {}, .Bad_Format
			tag = le16(data, body)
			channels = le16(data, body + 2)
			rate = le32(data, body + 4)
			block = le16(data, body + 12)
			bits = le16(data, body + 14)
			// WAVE_FORMAT_EXTENSIBLE: the real tag is the first two bytes of the sub-format
			if tag == 0xFFFE && size >= 26 && body + 26 <= len(data) do tag = le16(data, body + 24)
			have_fmt = true
		case "data":
			if !have_fmt do return {}, .No_Format
			if channels < 1 || rate < 1 || bits < 8 do return {}, .Bad_Format
			end := body + size
			if size == 0 || end > len(data) do end = len(data)
			return wav_decode(data[body:end], tag, channels, rate, bits, block, allocator)
		}
		// chunks are padded to an even size
		pos = body + size + (size & 1)
	}
	if !have_fmt do return {}, .No_Format
	return {}, .No_Data
}

@(private) wav_decode :: proc(pcm: []u8, tag, channels, rate, bits, block: int, allocator: mem.Allocator) -> (w: Wav, err: Wav_Error) {
	bytes := bits / 8
	if bits % 8 != 0 do return {}, .Unsupported
	floaty := tag == 3
	switch {
	case tag == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32):
	case floaty && (bits == 32 || bits == 64):
	case:
		return {}, .Unsupported
	}
	frame := bytes * channels
	if block != 0 && block != frame do return {}, .Bad_Format
	frames := len(pcm) / frame
	out := make([]f32, frames, allocator)
	for i in 0 ..< frames {
		sum := f32(0)
		for c in 0 ..< channels {
			at := i * frame + c * bytes
			v: f32
			switch {
			case floaty && bits == 32: v = transmute(f32)u32(le32(pcm, at))
			case floaty:               v = f32(transmute(f64)(u64(le32(pcm, at)) | u64(le32(pcm, at + 4)) << 32))
			case bits == 8:            v = (f32(pcm[at]) - 128) / 128
			case bits == 16:           v = f32(i16(le16(pcm, at))) / 32768
			case bits == 24:
				v24 := i32(pcm[at]) | i32(pcm[at + 1]) << 8 | i32(pcm[at + 2]) << 16
				if v24 & 0x800000 != 0 do v24 -= 0x1000000
				v = f32(v24) / 8388608
			case:                      v = f32(i32(le32(pcm, at))) / 2147483648
			}
			sum += v
		}
		out[i] = sum / f32(channels)
	}
	return Wav{samples = out, rate = rate, channels = channels, bits = bits}, .None
}

/// a mono 16-bit WAV file (samples clipped to -1..1)
wav_encode16 :: proc(samples: []f32, rate: int, allocator := context.allocator) -> []u8 {
	n := len(samples) * 2
	out := make([]u8, 44 + n, allocator)
	put32 :: proc(b: []u8, at, v: int) { for i in 0 ..< 4 do b[at + i] = u8(v >> uint(8 * i)) }
	put16 :: proc(b: []u8, at, v: int) { b[at] = u8(v); b[at + 1] = u8(v >> 8) }
	copy(out[0:], "RIFF")
	put32(out, 4, 36 + n)
	copy(out[8:], "WAVEfmt ")
	put32(out, 16, 16)
	put16(out, 20, 1)
	put16(out, 22, 1)
	put32(out, 24, rate)
	put32(out, 28, rate * 2)
	put16(out, 32, 2)
	put16(out, 34, 16)
	copy(out[36:], "data")
	put32(out, 40, n)
	for s, i in samples {
		v := int(math.round(clamp(s, -1, 1) * 32767))
		put16(out, 44 + 2 * i, v & 0xFFFF)
	}
	return out
}
