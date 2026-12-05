package voice

import "core:strings"
import "core:unicode/utf8"

// ---------------------------------------------------------------- what is said aloud

/// the most a reply is read out: past this, the rest is left (the chat has it)
MAX_SPOKEN :: 400

/// Iris's words made fit to say: one line, no control characters, a web
/// address read as its site, cut at a sentence (or a word) if long.
speakable :: proc(text: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	last_space := true
	i := 0
	for i < len(text) {
		r, w := utf8.decode_rune_in_string(text[i:])
		// an address: its site only
		if rest := text[i:]; strings.has_prefix(rest, "http://") || strings.has_prefix(rest, "https://") {
			start := strings.index(rest, "://") + 3
			end := start
			for end < len(rest) && !is_blank(rest[end]) && rest[end] != '/' && rest[end] != '?' && rest[end] != '#' do end += 1
			site := rest[start:end]
			site = strings.trim_prefix(site, "www.")
			if !last_space do strings.write_byte(&b, ' ')
			strings.write_string(&b, site)
			// the path, query and fragment are not read
			skip := end
			for skip < len(rest) && !is_blank(rest[skip]) do skip += 1
			i += skip
			last_space = false
			continue
		}
		i += w
		if r <= ' ' || r == 0x7f || r == 0x200e || r == 0x200f {
			if !last_space do strings.write_byte(&b, ' ')
			last_space = true
			continue
		}
		strings.write_rune(&b, r)
		last_space = false
	}
	s := strings.trim_space(strings.to_string(b))
	if len(s) > MAX_SPOKEN {
		s = cut_at_sentence(s, MAX_SPOKEN)
	}
	out := strings.clone(s, allocator)
	strings.builder_destroy(&b)
	return out
}

@(private) is_blank :: proc(c: u8) -> bool { return c == ' ' || c == '\t' || c == '\n' || c == '\r' }

/// s cut to at most n bytes: at the last sentence end before n if there is
/// one past the half, else at the last word, never inside a character
@(private) cut_at_sentence :: proc(s: string, n: int) -> string {
	if len(s) <= n do return s
	end := n
	for end > 0 && !utf8.rune_start(s[end]) do end -= 1
	head := s[:end]
	best := -1
	for i in 0 ..< len(head) {
		if (head[i] == '.' || head[i] == '!' || head[i] == '?') && (i + 1 == len(head) || head[i + 1] == ' ') do best = i + 1
	}
	if best > n / 2 do return strings.trim_space(head[:best])
	if sp := strings.last_index_byte(head, ' '); sp > 0 do return strings.trim_space(head[:sp])
	return head
}

/// the sentences of a text, in order (a full stop, ! or ? and a space ends
/// one); each is spoken on its own, so stopping takes effect between them
sentences :: proc(text: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, allocator)
	start := 0
	for i in 0 ..< len(text) {
		c := text[i]
		if (c == '.' || c == '!' || c == '?') && (i + 1 == len(text) || text[i + 1] == ' ') {
			// "3.5" and "e.g." are not ends: a stop followed by a space only counts
			s := strings.trim_space(text[start:i + 1])
			if len(s) > 0 do append(&out, s)
			start = i + 1
		}
	}
	if s := strings.trim_space(text[start:]); len(s) > 0 do append(&out, s)
	return out[:]
}

// ---------------------------------------------------------------- what was heard

/// a transcript made fit for the input: one line, trimmed, spaces collapsed
tidy_transcript :: proc(text: string, allocator := context.allocator) -> string {
	fields := strings.fields(text, context.temp_allocator)
	return strings.join(fields, " ", allocator)
}

/// how much of `want`'s words are in `got`, 0..1 (case and punctuation do
/// not count; order does not either, only whether each word was heard in
/// order: a word error rate measure, used by the check)
word_match :: proc(want, got: string) -> f32 {
	a := words_of(want)
	b := words_of(got)
	defer delete(a)
	defer delete(b)
	if len(a) == 0 do return 1
	// the longest common subsequence of words
	prev := make([]int, len(b) + 1, context.temp_allocator)
	cur := make([]int, len(b) + 1, context.temp_allocator)
	for x in a {
		for y, j in b {
			if x == y {
				cur[j + 1] = prev[j] + 1
			} else {
				cur[j + 1] = max(cur[j], prev[j + 1])
			}
		}
		prev, cur = cur, prev
	}
	return f32(prev[len(b)]) / f32(len(a))
}

@(private) words_of :: proc(s: string) -> [dynamic]string {
	out := make([dynamic]string)
	lower := strings.to_lower(s, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	for r in lower {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '\'' {
			strings.write_rune(&b, r)
		} else if strings.builder_len(b) > 0 {
			append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
			strings.builder_reset(&b)
		}
	}
	if strings.builder_len(b) > 0 do append(&out, strings.clone(strings.to_string(b), context.temp_allocator))
	return out
}
