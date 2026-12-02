// Iris's voice: optional, local, off by default. This package holds
// everything about it that is not Iris's window: the ring between the
// microphone and the recognizer, WAV files, the state of the mic button, the
// paths of the models, and the two runtimes (Moonshine for hearing, through
// libmoonshine; the sound server's own client library for the microphone and
// the speakers). Both are loaded with dlopen when you first use voice, so
// Iris links no inference code and nothing here runs until you press the
// button. Nothing it does touches the network.
package voice

import "core:sync"

// ---------------------------------------------------------------- the ring

/// A ring of samples between the capture thread and the recognizer. Pushing
/// never blocks (the microphone must not wait for the model): when the reader
/// falls behind, the oldest samples go, and they are counted.
Ring :: struct {
	buf:     []f32,
	head:    int, // the next sample to read
	count:   int,
	dropped: int, // samples lost so far, for the log
	mu:      sync.Mutex,
}

ring_make :: proc(capacity: int, allocator := context.allocator) -> Ring {
	return Ring{buf = make([]f32, max(capacity, 1), allocator)}
}

ring_destroy :: proc(r: ^Ring, allocator := context.allocator) {
	delete(r.buf, allocator)
	r^ = {}
}

/// adds samples; returns how many old ones were dropped to make room
ring_push :: proc(r: ^Ring, s: []f32) -> (dropped: int) {
	sync.mutex_guard(&r.mu)
	n := len(r.buf)
	src := s
	// more than the ring holds: only the last n can matter
	if len(src) > n {
		dropped += len(src) - n
		src = src[len(src) - n:]
	}
	over := r.count + len(src) - n
	if over > 0 {
		r.head = (r.head + over) % n
		r.count -= over
		dropped += over
	}
	tail := (r.head + r.count) % n
	first := min(len(src), n - tail)
	copy(r.buf[tail:tail + first], src[:first])
	copy(r.buf[:len(src) - first], src[first:])
	r.count += len(src)
	r.dropped += dropped
	return
}

/// takes up to len(out) samples, oldest first; returns how many
ring_pop :: proc(r: ^Ring, out: []f32) -> int {
	sync.mutex_guard(&r.mu)
	n := len(r.buf)
	k := min(len(out), r.count)
	first := min(k, n - r.head)
	copy(out[:first], r.buf[r.head:r.head + first])
	copy(out[first:k], r.buf[:k - first])
	r.head = (r.head + k) % n
	r.count -= k
	return k
}

ring_len :: proc(r: ^Ring) -> int {
	sync.mutex_guard(&r.mu)
	return r.count
}

ring_dropped :: proc(r: ^Ring) -> int {
	sync.mutex_guard(&r.mu)
	return r.dropped
}

ring_clear :: proc(r: ^Ring) {
	sync.mutex_guard(&r.mu)
	r.head, r.count = 0, 0
}
