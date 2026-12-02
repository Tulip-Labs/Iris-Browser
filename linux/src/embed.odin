// Meaning without a runtime: a static model2vec model (minishlab/potion-base-8M)
// run in plain Odin. No ONNX, no ML library: the model is a table with one
// vector per word piece, so an embedding is
//
//   tokenize (BERT WordPiece, as the model's tokenizer.json says)
//   -> add the rows of the pieces (the model's weights and token mapping,
//      when it has them)
//   -> mean -> L2 normalise
//
// and it is what the model2vec package computes for the same text.
//
// Files, in $DATA/models/potion-base-8M/ (or the folder IRIS_EMBED_MODEL names):
//   model.safetensors   the "embeddings" matrix as stored (F32, F16 or BF16);
//                       "weights" and "mapping" too when the model has them
//   tokenizer.json      a WordPiece model with the BERT normaliser and
//                       pre-tokenizer (anything else is refused, not guessed)
//   config.json         optional: "max_length" (default 512)
// When they are not there, `embedder` stays nil and recall is BM25 alone
// (rag.odin). The model is read the first time a text is embedded, not at
// start.
//
// What is not the reference: NFD (accent folding) is a table here, not the
// whole of Unicode. It covers the Latin letters (Latin-1, Extended-A, the
// common Extended-B, Vietnamese), Greek tonos, the common Cyrillic marks and
// Hangul; text in other scripts that has combining marks, or characters that
// Unicode has not assigned, can tokenize differently. The tests say how much
// (embed_ref_test and the CI step that compares every BMP character).
package iris

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"

// ---------------------------------------------------------------- safetensors

ST_Dtype :: enum u8 { F32, F16, BF16, I32, I64 }

/// a tensor of a .safetensors file: a view of the file's bytes, as stored
ST_Tensor :: struct {
	dtype: ST_Dtype,
	rows:  int, // the first dimension (all of it, for a vector)
	cols:  int, // the second (1 for a vector)
	data:  []u8,
}

@(private="file") st_size :: proc(d: ST_Dtype) -> int {
	switch d {
	case .F32, .I32: return 4
	case .F16, .BF16: return 2
	case .I64: return 8
	}
	return 0
}

@(private="file") f16_to_f32 :: proc(h: u16) -> f32 {
	s := u32(h >> 15) << 31
	e := u32((h >> 10) & 0x1f)
	m := u32(h & 0x3ff)
	switch e {
	case 0:
		v := f32(m) * (1.0 / 16777216.0) // subnormal: m * 2^-24
		return s != 0 ? -v : v
	case 31:
		return transmute(f32)(s | 0x7f800000 | (m << 13))
	}
	return transmute(f32)(s | ((e + 112) << 23) | (m << 13))
}

/// element i (flat) of a float tensor, as an f32
@(private="file") st_f32 :: #force_inline proc(t: ^ST_Tensor, i: int) -> f32 {
	d := t.data
	switch t.dtype {
	case .F32:
		o := i * 4
		return transmute(f32)(u32(d[o]) | u32(d[o + 1]) << 8 | u32(d[o + 2]) << 16 | u32(d[o + 3]) << 24)
	case .F16:
		o := i * 2
		return f16_to_f32(u16(d[o]) | u16(d[o + 1]) << 8)
	case .BF16:
		o := i * 2
		return transmute(f32)((u32(d[o]) | u32(d[o + 1]) << 8) << 16)
	case .I32, .I64:
		return 0
	}
	return 0
}

/// element i of an integer tensor
@(private="file") st_int :: proc(t: ^ST_Tensor, i: int) -> i64 {
	d := t.data
	switch t.dtype {
	case .I32:
		o := i * 4
		return i64(i32(u32(d[o]) | u32(d[o + 1]) << 8 | u32(d[o + 2]) << 16 | u32(d[o + 3]) << 24))
	case .I64:
		o := i * 8
		v := u64(0)
		for k in 0 ..< 8 do v |= u64(d[o + k]) << u64(8 * k)
		return i64(v)
	case .F32, .F16, .BF16:
		return 0
	}
	return 0
}

@(private="file") jget :: proc(v: json.Value, key: string) -> (json.Value, bool) {
	o, ok := v.(json.Object)
	if !ok do return nil, false
	x, found := o[key]
	return x, found
}

@(private="file") jint :: proc(v: json.Value) -> (int, bool) {
	#partial switch x in v {
	case json.Integer: return int(x), true
	case json.Float: return int(x), true
	}
	return 0, false
}

@(private="file") jstr :: proc(v: json.Value, key: string, fallback := "") -> string {
	x, ok := jget(v, key)
	if !ok do return fallback
	s, is_s := x.(json.String)
	return is_s ? string(s) : fallback
}

@(private="file") jbool :: proc(v: json.Value, key: string, fallback: bool) -> bool {
	x, ok := jget(v, key)
	if !ok do return fallback
	b, is_b := x.(json.Boolean)
	return is_b ? bool(b) : fallback
}

/// the tensors of a .safetensors file (views of `file`, not copies); tensors
/// of a dtype this does not read are left out
safetensors_parse :: proc(file: []u8, allocator := context.allocator) -> (tensors: map[string]ST_Tensor, err: string) {
	if len(file) < 8 do return nil, "safetensors: shorter than its length field"
	n := u64(0)
	for k in 0 ..< 8 do n |= u64(file[k]) << u64(8 * k)
	if n > u64(len(file) - 8) || n > 100 << 20 do return nil, "safetensors: the header does not fit the file"
	head, jerr := json.parse(file[8:8 + int(n)], json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if jerr != nil do return nil, "safetensors: the header is not JSON"
	obj, is_obj := head.(json.Object)
	if !is_obj do return nil, "safetensors: the header is not an object"
	body := file[8 + int(n):]
	tensors = make(map[string]ST_Tensor, len(obj), allocator)
	for name, v in obj {
		if name == "__metadata__" do continue
		dt: ST_Dtype
		switch jstr(v, "dtype") {
		case "F32": dt = .F32
		case "F16": dt = .F16
		case "BF16": dt = .BF16
		case "I32": dt = .I32
		case "I64": dt = .I64
		case: continue
		}
		shape_v, has_shape := jget(v, "shape")
		offs_v, has_offs := jget(v, "data_offsets")
		shape, s_ok := shape_v.(json.Array)
		offs, o_ok := offs_v.(json.Array)
		if !has_shape || !has_offs || !s_ok || !o_ok || len(offs) != 2 || len(shape) < 1 || len(shape) > 2 do return nil, fmt.tprintf("safetensors: tensor %s has an odd shape or offsets", name)
		a, a_ok := jint(offs[0])
		b, b_ok := jint(offs[1])
		r, r_ok := jint(shape[0])
		c := 1
		c_ok := true
		if len(shape) == 2 do c, c_ok = jint(shape[1])
		if !a_ok || !b_ok || !r_ok || !c_ok || a < 0 || b < a || b > len(body) || r < 0 || c < 0 do return nil, fmt.tprintf("safetensors: tensor %s points outside the file", name)
		if r * c * st_size(dt) != b - a do return nil, fmt.tprintf("safetensors: tensor %s: shape and size disagree", name)
		tensors[strings.clone(name, allocator)] = ST_Tensor{dtype = dt, rows = r, cols = c, data = body[a:b]}
	}
	return tensors, ""
}

// ---------------------------------------------------------------- text, as BERT sees it

@(private="file") Special_Tok :: struct { text: string, id: i32 }

/// Cc (but not tab, newline, return), Cf, Co and Cs: what the BERT normaliser drops.
/// Unassigned code points (Cn) are not known here.
@(private="file") is_other :: proc(c: rune) -> bool {
	switch {
	case c == '\t' || c == '\n' || c == '\r': return false
	case c < 0x20 || (c >= 0x7F && c <= 0x9F): return true
	case c < 0xAD: return false
	case c == 0xAD || (c >= 0x600 && c <= 0x605) || c == 0x61C || c == 0x6DD || c == 0x70F || c == 0x8E2 || c == 0x180E: return true
	case (c >= 0x200B && c <= 0x200F) || (c >= 0x202A && c <= 0x202E) || (c >= 0x2060 && c <= 0x2064) || (c >= 0x2066 && c <= 0x206F): return true
	case c == 0xFEFF || (c >= 0xFFF9 && c <= 0xFFFB): return true
	case c == 0x110BD || c == 0x110CD || (c >= 0x1BCA0 && c <= 0x1BCA3) || (c >= 0x1D173 && c <= 0x1D17A): return true
	case c == 0xE0001 || (c >= 0xE0020 && c <= 0xE007F): return true
	case (c >= 0xD800 && c <= 0xDFFF) || (c >= 0xE000 && c <= 0xF8FF) || c >= 0xF0000: return true
	}
	return false
}

@(private="file") is_cjk :: proc(c: rune) -> bool {
	return (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x20000 && c <= 0x2A6DF) ||
	       (c >= 0x2A700 && c <= 0x2B73F) || (c >= 0x2B740 && c <= 0x2B81F) || (c >= 0x2B820 && c <= 0x2CEAF) ||
	       (c >= 0xF900 && c <= 0xFAFF) || (c >= 0x2F800 && c <= 0x2FA1F)
}

/// what the BERT pre-tokenizer cuts out as a word of its own
@(private="file") is_bert_punct :: proc(c: rune) -> bool {
	if c < 0x80 do return (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126)
	return unicode.is_punct(c)
}

// runs of code points and the letter each loses its mark to ('_': no canonical
// decomposition, the character stays)
@(private="file") Decomp_Run :: struct { lo: rune, base: string }
@(private="file") DECOMP_RUNS := [?]Decomp_Run{
	{0xC0, "AAAAAA_CEEEEIIII_NOOOOO__UUUUY__aaaaaa_ceeeeiiii_nooooo__uuuuy_y"},
	{0x100, "AaAaAaCcCcCcCcDd__EeEeEeEeEeGgGgGgGgHh__IiIiIiIiI___JjKk_LlLlLl____NnNnNn___OoOoOo__RrRrRrSsSsSsSsTtTt__UuUuUuUuUuUuWwYyYZzZzZz_"},
	{0x1A0, "Oo"},
	{0x1AF, "Uu"},
	{0x1CD, "AaIiOoUuUuUuUuUu"},
	{0x1DE, "AaAa"},
	{0x1E6, "GgKkOoOo"},
	{0x1F0, "j"},
	{0x1F4, "Gg"},
	{0x1F8, "NnAa"},
	{0x200, "AaAaEeEeIiIiOoOoRrRrUuUuSsTt"},
	{0x21E, "Hh"},
	{0x226, "AaEeOoOoOoOoYy"},
	{0x386, "Α·ΕΗΙ_Ο_ΥΩ"},
	{0x390, "ι"},
	{0x3AA, "ΙΥαεηιυ"},
	{0x3CA, "ιυουω"},
	{0x400, "ЕЕ_Г___І_____ЌИУ"},
	{0x419, "И"},
	{0x439, "и"},
	{0x450, "ее_г___і_____ќиу"},
}

@(private="file") decomp_map: map[rune]rune

@(private="file") decomp :: proc(c: rune) -> (rune, bool) {
	if decomp_map == nil {
		context.allocator = runtime.heap_allocator() // for good: not a test's to track
		decomp_map = make(map[rune]rune, 512)
		for run in DECOMP_RUNS {
			at := run.lo
			for b in run.base {
				if b != '_' do decomp_map[at] = b
				at += 1
			}
		}
	}
	if b, ok := decomp_map[c]; ok do return b, true
	// Vietnamese: the letters with two marks (even code points are the capitals)
	if c >= 0x1EA0 && c <= 0x1EF9 {
		base: rune
		switch {
		case c <= 0x1EB7: base = 'a'
		case c <= 0x1EC7: base = 'e'
		case c <= 0x1ECB: base = 'i'
		case c <= 0x1EE3: base = 'o'
		case c <= 0x1EF1: base = 'u'
		case: base = 'y'
		}
		return c % 2 == 0 ? base - 32 : base, true
	}
	return c, false
}

HANGUL_S :: 0xAC00
HANGUL_COUNT :: 11172

// ---------------------------------------------------------------- the model

/// a static model: the matrix, the weights and the mapping when it has them,
/// and the tokenizer
Static_Model :: struct {
	dim, rows:     int,
	emb:           ST_Tensor,
	weights:       []f32, // per token id; empty: none
	mapping:       []i32, // token id to row; empty: the id is the row
	file:          []u8, // what the tensors view
	vocab:         map[string]i32,
	unk:           i32, // -1: none
	prefix:        string,
	max_chars:     int,
	specials:      []Special_Tok,
	clean:         bool,
	chinese:       bool,
	strip_accents: bool,
	lower:         bool,
	max_length:    int,
	median_len:    int,
}

/// a model from the bytes of its three files (config may be empty); the error
/// says what is wrong with them. The model keeps `safetensors` (the matrix is a
/// view of it) and frees it with model_free; on an error the caller keeps it.
model_from_bytes :: proc(safetensors, tokenizer, config: []u8) -> (m: ^Static_Model, err: string) {
	m = new(Static_Model)
	if err = model_fill(m, safetensors, tokenizer, config); err != "" {
		m.file = nil
		model_free(m)
		return nil, err
	}
	return m, ""
}

@(private="file") model_fill :: proc(m: ^Static_Model, safetensors, tokenizer, config: []u8) -> string {
	tensors, serr := safetensors_parse(safetensors, context.temp_allocator)
	if len(serr) > 0 do return serr
	emb, has_emb := tensors["embeddings"]
	if !has_emb || emb.dtype == .I32 || emb.dtype == .I64 do return "the model has no float \"embeddings\" matrix"
	if emb.cols < 1 || emb.rows < 1 do return "the \"embeddings\" matrix is empty"

	tok, jerr := json.parse(tokenizer, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if jerr != nil do return "tokenizer.json is not JSON"
	model_v, has_model := jget(tok, "model")
	if !has_model do return "tokenizer.json has no model"
	if t := jstr(model_v, "type"); t != "WordPiece" do return fmt.tprintf("tokenizer model %q is not supported (WordPiece is)", t)
	vocab_v, _ := jget(model_v, "vocab")
	vocab_o, vocab_ok := vocab_v.(json.Object)
	if !vocab_ok || len(vocab_o) == 0 do return "tokenizer.json has no vocabulary"

	// the normaliser and pre-tokenizer: BERT's, or refuse
	norm, has_norm := jget(tok, "normalizer")
	if has_norm && norm != nil {
		if t := jstr(norm, "type"); t != "BertNormalizer" do return fmt.tprintf("tokenizer normalizer %q is not supported (BertNormalizer is)", t)
		m.clean = jbool(norm, "clean_text", true)
		m.chinese = jbool(norm, "handle_chinese_chars", true)
		m.lower = jbool(norm, "lowercase", true)
		m.strip_accents = jbool(norm, "strip_accents", m.lower) // null: as lowercase
	}
	pre, has_pre := jget(tok, "pre_tokenizer")
	if !has_pre || pre == nil || jstr(pre, "type") != "BertPreTokenizer" do return "tokenizer pre_tokenizer is not BertPreTokenizer (the only one supported)"

	m.dim, m.rows, m.emb, m.file = emb.cols, emb.rows, emb, safetensors
	m.unk = -1
	m.prefix = strings.clone(jstr(model_v, "continuing_subword_prefix", "##"))
	m.max_chars = 100
	if x, ok := jget(model_v, "max_input_chars_per_word"); ok do if n, n_ok := jint(x); n_ok do m.max_chars = n
	m.vocab = make(map[string]i32, len(vocab_o) * 2)
	max_id := 0
	lens := make([dynamic]int, 0, len(vocab_o), context.temp_allocator)
	for word, idv in vocab_o {
		id, ok := jint(idv)
		if !ok || id < 0 do return "tokenizer.json: a vocabulary id is not a number"
		m.vocab[strings.clone(word)] = i32(id)
		max_id = max(max_id, id)
		append(&lens, utf8.rune_count_in_string(word))
	}
	if u := jstr(model_v, "unk_token"); len(u) > 0 {
		if id, ok := m.vocab[u]; ok do m.unk = id
	}
	// added tokens: the text is cut at them before anything else ("[SEP]" in a text is the token)
	specials := make([dynamic]Special_Tok)
	if at, ok := jget(tok, "added_tokens"); ok {
		if arr, is_arr := at.(json.Array); is_arr do for a in arr {
			if jbool(a, "normalized", false) do continue
			id_v, _ := jget(a, "id")
			id, id_ok := jint(id_v)
			text := jstr(a, "content")
			if id_ok && id >= 0 && len(text) > 0 {
				append(&specials, Special_Tok{strings.clone(text), i32(id)})
				max_id = max(max_id, id)
			}
		}
	}
	m.specials = specials[:]

	// the matrix has a row for every id, or the mapping says which
	if mt, has_map := tensors["mapping"]; has_map {
		if mt.dtype != .I32 && mt.dtype != .I64 do return "the model's mapping is not integers"
		m.mapping = make([]i32, mt.rows)
		for i in 0 ..< mt.rows {
			r := st_int(&mt, i)
			if r < 0 || int(r) >= m.rows do return "the model's mapping points outside its matrix"
			m.mapping[i] = i32(r)
		}
		if max_id >= len(m.mapping) do return "the vocabulary has more tokens than the model's mapping"
	} else if max_id >= m.rows {
		return fmt.tprintf("the vocabulary has ids up to %d, the matrix %d rows", max_id, m.rows)
	}
	if wt, has_w := tensors["weights"]; has_w {
		if wt.dtype == .I32 || wt.dtype == .I64 || wt.rows * wt.cols <= max_id do return "the model's weights do not cover its vocabulary"
		m.weights = make([]f32, wt.rows * wt.cols)
		for i in 0 ..< len(m.weights) do m.weights[i] = st_f32(&wt, i)
	}

	m.max_length = 512
	if len(config) > 0 {
		if cfg, cerr := json.parse(config, json.DEFAULT_SPECIFICATION, true, context.temp_allocator); cerr == nil {
			if x, ok := jget(cfg, "max_length"); ok do if n, n_ok := jint(x); n_ok && n > 0 do m.max_length = n
		}
	}
	// model2vec cuts a text to max_length * the median length of a vocabulary token (in characters)
	// before it tokenizes, and the tokens to max_length after
	slice.sort(lens[:])
	if k := len(lens); k > 0 {
		m.median_len = k % 2 == 1 ? lens[k / 2] : (lens[k / 2 - 1] + lens[k / 2]) / 2
	}
	return ""
}

/// a model from its folder (model.safetensors, tokenizer.json, config.json)
model_load :: proc(dir: string) -> (m: ^Static_Model, err: string) {
	st, ok := read_file(join({dir, "model.safetensors"}, context.temp_allocator))
	if !ok do return nil, fmt.tprintf("cannot read %s/model.safetensors", dir)
	tk, tk_ok := read_file(join({dir, "tokenizer.json"}, context.temp_allocator), context.temp_allocator)
	if !tk_ok do return nil, fmt.tprintf("cannot read %s/tokenizer.json", dir)
	cfg, _ := read_file(join({dir, "config.json"}, context.temp_allocator), context.temp_allocator)
	return model_from_bytes(st, tk, cfg)
}

model_free :: proc(m: ^Static_Model) {
	if m == nil do return
	for k in m.vocab do delete(k)
	delete(m.vocab)
	delete(m.prefix)
	for s in m.specials do delete(s.text)
	delete(m.specials)
	delete(m.weights)
	delete(m.mapping)
	delete(m.file)
	free(m)
}

// ---------------------------------------------------------------- tokenize

@(private="file") normalize_into :: proc(m: ^Static_Model, b: ^strings.Builder, seg: string) {
	for r in seg {
		c := r
		if m.clean {
			if c == 0 || c == 0xFFFD || is_other(c) do continue
			if unicode.is_space(c) do c = ' '
		}
		if m.chinese && is_cjk(c) {
			strings.write_rune(b, ' ')
			strings.write_rune(b, c)
			strings.write_rune(b, ' ')
			continue
		}
		if m.strip_accents && c >= 0x80 {
			if c >= HANGUL_S && c < HANGUL_S + HANGUL_COUNT {
				s := int(c) - HANGUL_S
				strings.write_rune(b, rune(0x1100 + s / 588))
				strings.write_rune(b, rune(0x1161 + (s % 588) / 28))
				if t := s % 28; t != 0 do strings.write_rune(b, rune(0x11A7 + t))
				continue
			}
			if base, ok := decomp(c); ok {
				c = base
			} else if unicode.is_nonspacing_mark(c) {
				continue
			}
		}
		if m.lower do c = unicode.to_lower(c)
		strings.write_rune(b, c)
	}
}

/// WordPiece, longest match first; a word with a part the vocabulary does not
/// have is the unknown token as a whole
@(private="file") wordpiece :: proc(m: ^Static_Model, word: string, ids: ^[dynamic]i32) {
	unk :: proc(m: ^Static_Model, ids: ^[dynamic]i32) {
		if m.unk >= 0 do append(ids, m.unk)
	}
	if utf8.rune_count_in_string(word) > m.max_chars {
		unk(m, ids)
		return
	}
	buf := make([]u8, len(m.prefix) + len(word), context.temp_allocator)
	copy(buf, m.prefix)
	first := len(ids)
	start := 0
	for start < len(word) {
		end := len(word)
		found := false
		for end > start {
			key: string
			if start == 0 {
				key = word[start:end]
			} else {
				n := copy(buf[len(m.prefix):], word[start:end])
				key = string(buf[:len(m.prefix) + n])
			}
			if id, ok := m.vocab[key]; ok {
				append(ids, id)
				found = true
				break
			}
			// one character shorter
			_, w := utf8.decode_last_rune_in_string(word[start:end])
			end -= w
		}
		if !found {
			resize(ids, first)
			unk(m, ids)
			return
		}
		start = end
	}
}

@(private="file") segment_ids :: proc(m: ^Static_Model, seg: string, ids: ^[dynamic]i32) {
	b := strings.builder_make(0, len(seg) + 16, context.temp_allocator)
	normalize_into(m, &b, seg)
	norm := strings.to_string(b)
	start := -1
	i := 0
	for i < len(norm) {
		r, w := utf8.decode_rune_in_string(norm[i:])
		switch {
		case unicode.is_space(r):
			if start >= 0 do wordpiece(m, norm[start:i], ids)
			start = -1
		case is_bert_punct(r):
			if start >= 0 do wordpiece(m, norm[start:i], ids)
			start = -1
			wordpiece(m, norm[i:i + w], ids)
		case:
			if start < 0 do start = i
		}
		i += w
	}
	if start >= 0 do wordpiece(m, norm[start:], ids)
}

/// the token ids of a text as model2vec feeds them to the matrix: cut to
/// max_length, the unknown token left out
model_tokens :: proc(m: ^Static_Model, text: string, allocator := context.temp_allocator) -> []i32 {
	text := text
	if limit := m.max_length * m.median_len; limit > 0 && len(text) > limit {
		// by characters, not bytes
		n, at := 0, len(text)
		for _, i in text {
			if n == limit {
				at = i
				break
			}
			n += 1
		}
		text = text[:at]
	}
	ids := make([dynamic]i32, 0, 32, context.temp_allocator)
	rest := text
	for len(rest) > 0 {
		at, which := -1, -1
		for s, i in m.specials {
			j := strings.index(rest, s.text)
			if j >= 0 && (at < 0 || j < at || (j == at && len(s.text) > len(m.specials[which].text))) do at, which = j, i
		}
		seg := at < 0 ? rest : rest[:at]
		if len(seg) > 0 do segment_ids(m, seg, &ids)
		if at < 0 do break
		append(&ids, m.specials[which].id)
		rest = rest[at + len(m.specials[which].text):]
	}
	if len(ids) > m.max_length do resize(&ids, m.max_length)
	out := make([dynamic]i32, 0, len(ids), allocator)
	for id in ids do if id != m.unk do append(&out, id)
	return out[:]
}

// ---------------------------------------------------------------- embed

/// acc += w * (the row of t that starts at element base)
@(private="file") add_row :: proc(t: ^ST_Tensor, base: int, w: f32, acc: []f32) #no_bounds_check {
	d := t.data
	switch t.dtype {
	case .F32:
		for k in 0 ..< len(acc) {
			o := (base + k) * 4
			acc[k] += w * transmute(f32)(u32(d[o]) | u32(d[o + 1]) << 8 | u32(d[o + 2]) << 16 | u32(d[o + 3]) << 24)
		}
	case .F16, .BF16, .I32, .I64:
		for k in 0 ..< len(acc) do acc[k] += w * st_f32(t, base + k)
	}
}

/// the embedding of a text: the mean of its pieces' rows, unit length. False
/// when the text has no piece the model knows (a vector of nothing).
model_embed :: proc(m: ^Static_Model, text: string, out: []f32) -> bool {
	if len(out) < m.dim do return false
	ids := model_tokens(m, text)
	if len(ids) == 0 do return false
	acc := out[:m.dim]
	for k in 0 ..< m.dim do acc[k] = 0
	for id in ids {
		row := len(m.mapping) > 0 ? int(m.mapping[id]) : int(id)
		w := len(m.weights) > 0 ? m.weights[id] : 1
		add_row(&m.emb, row * m.dim, w, acc)
	}
	inv := 1 / f32(len(ids))
	ss := f32(0)
	for k in 0 ..< m.dim {
		acc[k] *= inv
		ss += acc[k] * acc[k]
	}
	if ss > 0 {
		n := 1 / math.sqrt(ss)
		for k in 0 ..< m.dim do acc[k] *= n
	}
	return true
}

// ---------------------------------------------------------------- installing it

EMBED_NAME :: "potion-base-8M"

/// where the model's files are: IRIS_EMBED_MODEL, else $DATA/models/potion-base-8M
embed_dir :: proc() -> string {
	if p := env("IRIS_EMBED_MODEL"); len(p) > 0 do return p
	return join({data_dir(), "models", EMBED_NAME}, context.temp_allocator)
}

/// the model's files are there
embed_available :: proc() -> bool {
	d := embed_dir()
	return os.exists(join({d, "model.safetensors"}, context.temp_allocator)) && os.exists(join({d, "tokenizer.json"}, context.temp_allocator))
}

@(private="file") loaded: ^Static_Model
@(private="file") load_failed: bool
embed_load_error: string // why the model could not be read, for the log

/// the model, read the first time it is asked for; nil if it cannot be read
embed_model :: proc() -> ^Static_Model {
	if loaded != nil || load_failed do return loaded
	context.allocator = runtime.heap_allocator() // for good: not a test's to track
	m, err := model_load(embed_dir())
	if m == nil {
		load_failed = true
		embed_load_error = strings.clone(err)
		fmt.eprintfln("Iris: the embedding model could not be read (%s); recall is by words only", err)
		return nil
	}
	loaded = m
	return m
}

@(private="file") embed_lazy :: proc(text: string, out: []f32) -> bool {
	m := embed_model()
	if m == nil {
		embedder = nil // the words alone, from now on
		return false
	}
	return model_embed(m, text, out)
}

/// at start: when the files are there, recall also ranks by meaning. The model
/// itself is read on the first recall, not here.
embed_install :: proc() {
	if !embed_available() do return
	d := embed_dir()
	// the width and the size name the vectors in the store's cache
	head, ok := read_header(join({d, "model.safetensors"}, context.temp_allocator))
	if !ok do return
	context.allocator = runtime.heap_allocator()
	embedder = Embedder{name = fmt.aprintf("%s-%d", EMBED_NAME, head.size), dim = head.dim, embed = embed_lazy}
}

@(private="file") Header_Peek :: struct { dim, size: int }

/// the width of the embeddings matrix and the file's size, without reading the file
@(private="file") read_header :: proc(path: string) -> (h: Header_Peek, ok: bool) {
	f, err := os.open(path)
	if err != nil do return
	defer os.close(f)
	size, serr := os.file_size(f)
	if serr != nil || size < 8 do return
	lenb: [8]u8
	if n, rerr := os.read(f, lenb[:]); rerr != nil || n != 8 do return
	n := u64(0)
	for k in 0 ..< 8 do n |= u64(lenb[k]) << u64(8 * k)
	if n == 0 || n > 1 << 20 do return
	buf := make([]u8, int(n), context.temp_allocator)
	if got, rerr := os.read(f, buf); rerr != nil || got != int(n) do return
	head, jerr := json.parse(buf, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
	if jerr != nil do return
	e, has := jget(head, "embeddings")
	if !has do return
	shape_v, _ := jget(e, "shape")
	shape, is_arr := shape_v.(json.Array)
	if !is_arr || len(shape) != 2 do return
	d, d_ok := jint(shape[1])
	if !d_ok || d < 1 || d > 4096 do return
	return Header_Peek{d, int(size)}, true
}

// ---------------------------------------------------------------- tests

@(private="file") put_u64 :: proc(b: ^[dynamic]u8, v: u64) {
	for k in 0 ..< 8 do append(b, u8(v >> u64(8 * k)))
}

@(private="file") Tensor_Spec :: struct { name, dtype: string, rows, cols: int, data: []u8 }

/// the bytes of a .safetensors file
@(private="file") st_bytes :: proc(specs: []Tensor_Spec) -> []u8 {
	hb := strings.builder_make(context.temp_allocator)
	strings.write_string(&hb, "{")
	off := 0
	for s, i in specs {
		if i > 0 do strings.write_string(&hb, ",")
		strings.write_string(&hb, fmt.tprintf("%q:", s.name))
		strings.write_string(&hb, fmt.tprintf("{{\"dtype\":%q,\"shape\":[%d", s.dtype, s.rows))
		if s.cols > 0 do strings.write_string(&hb, fmt.tprintf(",%d", s.cols))
		strings.write_string(&hb, fmt.tprintf("],\"data_offsets\":[%d,%d]}}", off, off + len(s.data)))
		off += len(s.data)
	}
	strings.write_string(&hb, "}")
	head := strings.to_string(hb)
	out := make([dynamic]u8, context.temp_allocator)
	put_u64(&out, u64(len(head)))
	append(&out, ..transmute([]u8)head)
	for s in specs do append(&out, ..s.data)
	return out[:]
}

@(private="file") f32_bytes :: proc(vals: []f32) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	for v in vals {
		b := transmute(u32)v
		for k in 0 ..< 4 do append(&out, u8(b >> u32(8 * k)))
	}
	return out[:]
}

@(private="file") bf16_bytes :: proc(vals: []f32) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	for v in vals {
		b := transmute(u32)v >> 16
		append(&out, u8(b), u8(b >> 8))
	}
	return out[:]
}

@(private="file") i32_bytes :: proc(vals: []i32) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	for v in vals {
		b := u32(v)
		for k in 0 ..< 4 do append(&out, u8(b >> u32(8 * k)))
	}
	return out[:]
}

// a vocabulary of 20 pieces, ids as listed
@(private="file") TINY_TOKENIZER :: `{"version":"1.0","truncation":null,"padding":null,
"added_tokens":[{"id":0,"content":"[PAD]","special":true,"normalized":false},{"id":1,"content":"[UNK]","special":true,"normalized":false},
 {"id":2,"content":"[CLS]","special":true,"normalized":false},{"id":3,"content":"[SEP]","special":true,"normalized":false}],
"normalizer":{"type":"BertNormalizer","clean_text":true,"handle_chinese_chars":true,"strip_accents":null,"lowercase":true},
"pre_tokenizer":{"type":"BertPreTokenizer"},
"model":{"type":"WordPiece","unk_token":"[UNK]","continuing_subword_prefix":"##","max_input_chars_per_word":10,
"vocab":{"[PAD]":0,"[UNK]":1,"[CLS]":2,"[SEP]":3,"hello":4,"world":5,"play":6,"##ing":7,"##er":8,"un":9,"##able":10,"cafe":11,"nina":12,"!":13,"?":14,"a":15,"##a":16,"di":17,"\u65e5":18,"x":19}}}`

// row i of the tiny matrix: a distinct direction per id
@(private="file") tiny_rows :: proc() -> []f32 {
	v := make([]f32, 20 * 4, context.temp_allocator)
	for i in 0 ..< 20 {
		v[i * 4 + 0] = f32(i + 1)
		v[i * 4 + 1] = f32(i % 3) - 1
		v[i * 4 + 2] = f32(i % 5) * 0.5
		v[i * 4 + 3] = 1
	}
	return v
}

@(private="file") tiny_model :: proc(t: ^testing.T, dtype := "F32") -> ^Static_Model {
	rows := tiny_rows()
	data: []u8
	switch dtype {
	case "BF16": data = bf16_bytes(rows)
	case: data = f32_bytes(rows)
	}
	file := st_bytes({{"embeddings", dtype, 20, 4, data}})
	m, err := model_from_bytes(slice.clone(file), transmute([]u8)string(TINY_TOKENIZER), nil)
	testing.expect_value(t, err, "")
	return m
}

@(private="file") ids_str :: proc(m: ^Static_Model, text: string) -> string {
	ids := model_tokens(m, text)
	b := strings.builder_make(context.temp_allocator)
	for id, i in ids {
		if i > 0 do strings.write_byte(&b, ' ')
		strings.write_int(&b, int(id))
	}
	return strings.to_string(b)
}

@(test) test_embed_wordpiece :: proc(t: ^testing.T) {
	m := tiny_model(t)
	defer model_free(m)
	testing.expect_value(t, ids_str(m, "Hello, World"), "4 5") // "," is not in the vocabulary: unknown, dropped
	testing.expect_value(t, ids_str(m, "hello!"), "4 13")
	testing.expect_value(t, ids_str(m, "playing player"), "6 7 6 8")
	testing.expect_value(t, ids_str(m, "unable unplayable"), "9 10") // "unplayable" has "##play": not a piece: the whole word is unknown
	testing.expect_value(t, ids_str(m, "  hello \t\n world  "), "4 5")
	testing.expect_value(t, ids_str(m, "toolongaword"), "") // more than 10 characters: unknown
	testing.expect_value(t, ids_str(m, ""), "")
}

@(test) test_embed_normalizer :: proc(t: ^testing.T) {
	m := tiny_model(t)
	defer model_free(m)
	testing.expect_value(t, ids_str(m, "CAFÉ"), "11") // accents folded, then lower case
	testing.expect_value(t, ids_str(m, "Cafe\u0301"), "11") // a combining mark alone
	testing.expect_value(t, ids_str(m, "NIÑA"), "12")
	testing.expect_value(t, ids_str(m, "hel\u00adlo"), "4") // a soft hyphen is dropped
	testing.expect_value(t, ids_str(m, "hel\x00lo"), "4")
	testing.expect_value(t, ids_str(m, "\u65e5\u65e5"), "18 18") // CJK: one piece each
	testing.expect_value(t, ids_str(m, "hello\u65e5world"), "4 18 5")
	testing.expect_value(t, ids_str(m, "hello\u00a0world"), "4 5") // no-break space is a space
	testing.expect_value(t, ids_str(m, "hello\u2014world"), "4 5") // an em dash: punctuation, unknown, dropped
	testing.expect_value(t, ids_str(m, "hello[SEP]world"), "4 3 5") // an added token in the text is the token
	testing.expect_value(t, ids_str(m, "[UNK] hello"), "4")
}

@(test) test_embed_vector :: proc(t: ^testing.T) {
	rows := tiny_rows()
	check :: proc(t: ^testing.T, m: ^Static_Model, rows: []f32, text: string, ids: []int, tol: f32) {
		out := make([]f32, 4, context.temp_allocator)
		testing.expect(t, model_embed(m, text, out), text)
		want: [4]f32
		for id in ids do for k in 0 ..< 4 do want[k] += rows[id * 4 + k] / f32(len(ids))
		n := math.sqrt(want[0] * want[0] + want[1] * want[1] + want[2] * want[2] + want[3] * want[3])
		for k in 0 ..< 4 do testing.expect(t, abs(out[k] - want[k] / n) < tol, text)
	}
	m := tiny_model(t)
	check(t, m, rows, "hello world", {4, 5}, 1e-6)
	check(t, m, rows, "play, unable", {6, 9, 10}, 1e-6) // "," is unknown and does not count
	out := make([]f32, 4, context.temp_allocator)
	testing.expect(t, !model_embed(m, "", out), "nothing to embed")
	testing.expect(t, !model_embed(m, ",,,", out), "only unknown pieces")
	model_free(m)
	// the same matrix stored as bfloat16: rows lose precision, not direction
	mb := tiny_model(t, "BF16")
	check(t, mb, rows, "hello world", {4, 5}, 2e-2)
	model_free(mb)
}

@(test) test_embed_f16_decode :: proc(t: ^testing.T) {
	testing.expect_value(t, f16_to_f32(0x3C00), 1.0)
	testing.expect_value(t, f16_to_f32(0xC000), -2.0)
	testing.expect_value(t, f16_to_f32(0x3555), f32(0.333251953125))
	testing.expect_value(t, f16_to_f32(0x0001), f32(5.960464477539063e-08)) // the smallest subnormal
	testing.expect_value(t, f16_to_f32(0x7BFF), 65504.0)
	testing.expect_value(t, f16_to_f32(0x0000), 0.0)
	testing.expect(t, math.is_inf(f16_to_f32(0x7C00)))
	testing.expect(t, math.is_nan(f16_to_f32(0x7E00)))
}

@(test) test_embed_weights_and_mapping :: proc(t: ^testing.T) {
	// a vocabulary-quantised model: 3 rows serve 20 ids, each id with a weight
	rows := []f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}
	mapping := make([]i32, 20, context.temp_allocator)
	weights := make([]f32, 20, context.temp_allocator)
	for i in 0 ..< 20 {
		mapping[i] = i32(i % 3)
		weights[i] = 1
	}
	weights[5] = 3 // "world": three times as much
	file := st_bytes({{"embeddings", "F32", 3, 4, f32_bytes(rows)}, {"mapping", "I32", 20, 0, i32_bytes(mapping)}, {"weights", "F32", 20, 0, f32_bytes(weights)}})
	m, err := model_from_bytes(slice.clone(file), transmute([]u8)string(TINY_TOKENIZER), transmute([]u8)string(`{"max_length":4}`))
	testing.expect_value(t, err, "")
	defer model_free(m)
	testing.expect_value(t, m.max_length, 4)
	out := make([]f32, 4, context.temp_allocator)
	testing.expect(t, model_embed(m, "hello world", out)) // ids 4 and 5: rows 1 and 2, weights 1 and 3
	n := math.sqrt(f32(1 + 9))
	testing.expect(t, abs(out[1] - 1 / n) < 1e-6 && abs(out[2] - 3 / n) < 1e-6 && out[0] == 0, "weights and mapping")
	// the tokens are cut at max_length (4), unknown ones counting
	testing.expect_value(t, ids_str(m, "a a a a a a"), "15 15 15 15") // six tokens, cut at four
	testing.expect_value(t, ids_str(m, "hello hello hello hello hello"), "4 4") // cut at 16 characters (4 x the median piece, 4): the third "hello" is "hell"
	testing.expect_value(t, ids_str(m, "zz zz zz zz hello"), "") // four unknown first, then cut
}

@(test) test_embed_refuses :: proc(t: ^testing.T) {
	good := st_bytes({{"embeddings", "F32", 20, 4, f32_bytes(tiny_rows())}})
	tok := transmute([]u8)string(TINY_TOKENIZER)
	_, err := model_from_bytes(nil, tok, nil)
	testing.expect(t, err != "", "no file")
	_, err = model_from_bytes(good[:20], tok, nil)
	testing.expect(t, err != "", "cut short")
	bad, _ := strings.replace_all(TINY_TOKENIZER, "WordPiece", "BPE", context.temp_allocator)
	_, err = model_from_bytes(good, transmute([]u8)bad, nil)
	testing.expect(t, strings.contains(err, "BPE"), err)
	bad, _ = strings.replace_all(TINY_TOKENIZER, "BertPreTokenizer", "Whitespace", context.temp_allocator)
	_, err = model_from_bytes(good, transmute([]u8)bad, nil)
	testing.expect(t, strings.contains(err, "pre_tokenizer"), err)
	// a matrix with fewer rows than the vocabulary has ids
	small := st_bytes({{"embeddings", "F32", 5, 4, f32_bytes(tiny_rows()[:20])}})
	_, err = model_from_bytes(small, tok, nil)
	testing.expect(t, strings.contains(err, "rows"), err)
	// an offset past the end
	broken := slice.clone(good, context.temp_allocator)
	broken = broken[:len(broken) - 8]
	_, err = model_from_bytes(broken, tok, nil)
	testing.expect(t, err != "", "offsets past the file")
}

@(test) test_embed_install_without_files :: proc(t: ^testing.T) {
	// nothing at the default place: recall stays on the words
	saved := embedder
	embedder = nil
	defer embedder = saved
	if embed_available() do return // a machine that has the model: nothing to show
	embed_install()
	testing.expect(t, embedder == nil)
}

@(test) test_embed_header_peek :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/iris-embed-peek-%d", os.get_pid())
	make_dirs(dir)
	defer os.remove_all(dir)
	path := join({dir, "model.safetensors"}, context.temp_allocator)
	file := st_bytes({{"embeddings", "F32", 20, 4, f32_bytes(tiny_rows())}})
	testing.expect(t, write_file(path, file))
	h, ok := read_header(path)
	testing.expect(t, ok && h.dim == 4 && h.size == len(file))
	testing.expect(t, write_file(path, file[:5]))
	_, ok = read_header(path)
	testing.expect(t, !ok, "a short file")
}

// ---- against the real model (CI downloads it; IRIS_EMBED_MODEL names the folder)

@(private="file") Ref :: struct {
	text: string,
	ids:  []int,
	vec:  []f32,
}

/// the model, or nil (and the test is skipped) when it is not installed
@(private="file") real_model :: proc(t: ^testing.T) -> ^Static_Model {
	if !embed_available() {
		if len(env("IRIS_EMBED_REQUIRED")) > 0 do testing.fail_now(t, "IRIS_EMBED_REQUIRED is set and the model is not there")
		fmt.eprintln("embed: the model is not installed, the real-model tests are skipped")
		return nil
	}
	started := time.tick_now()
	m := embed_model()
	if m == nil do testing.fail_now(t, embed_load_error)
	fmt.eprintfln("embed: model read in %.1f ms (%d rows x %d, median piece length %d, max length %d)", f64(time.duration_microseconds(time.tick_since(started))) / 1000, m.rows, m.dim, m.median_len, m.max_length)
	return m
}

/// the lines of the fixtures at path (JSON, one text per line)
@(private="file") ref_lines :: proc(path: string) -> (refs: []Ref, ok: bool) {
	data := read_file(path, context.temp_allocator) or_return
	out := make([dynamic]Ref, context.temp_allocator)
	s := string(data)
	for line in strings.split_lines_iterator(&s) {
		if len(strings.trim_space(line)) == 0 do continue
		r: Ref
		if json.unmarshal(transmute([]u8)line, &r, allocator = context.temp_allocator) != nil do return nil, false
		append(&out, r)
	}
	return out[:], true
}

REF_FILE :: #directory + "../testdata/embed_ref.jsonl"

@(test) test_embed_ref_tokens_and_vectors :: proc(t: ^testing.T) {
	m := real_model(t)
	if m == nil do return
	paths := make([dynamic]string, context.temp_allocator)
	append(&paths, REF_FILE)
	if d := env("IRIS_EMBED_REF_DIR"); len(d) > 0 do append(&paths, join({d, "embed_ref.jsonl"}, context.temp_allocator))
	for path in paths {
		refs, ok := ref_lines(path)
		testing.expectf(t, ok && len(refs) > 0, "fixtures at %s", path)
		worst_cos, worst_abs := f32(1), f32(0)
		bad_ids := 0
		for r in refs {
			ids := model_tokens(m, r.text)
			same := len(ids) == len(r.ids)
			if same do for id, i in ids do if int(id) != r.ids[i] do same = false
			if !same {
				bad_ids += 1
				fmt.eprintfln("embed: tokens differ for %q (%d chars):\n  want %v\n  got  %v", r.text, len(r.text), r.ids, ids)
			}
			out := make([]f32, m.dim, context.temp_allocator)
			testing.expect(t, model_embed(m, r.text, out), r.text)
			testing.expect_value(t, len(r.vec), m.dim)
			dot, na, nb := f32(0), f32(0), f32(0)
			for k in 0 ..< min(m.dim, len(r.vec)) {
				dot += out[k] * r.vec[k]
				na += out[k] * out[k]
				nb += r.vec[k] * r.vec[k]
				worst_abs = max(worst_abs, abs(out[k] - r.vec[k]))
			}
			cos := dot / math.sqrt(na * nb)
			worst_cos = min(worst_cos, cos)
			testing.expectf(t, 1 - cos < 1e-4, "cosine to the reference is %.7f for %q", cos, r.text)
		}
		fmt.eprintfln("embed: %s: %d texts, tokens differ in %d, lowest cosine %.8f, largest element difference %.2e", path, len(refs), bad_ids, worst_cos, worst_abs)
		testing.expect_value(t, bad_ids, 0)
	}
}

/// every character, between two letters, tokenizes as the reference does (the
/// reference's ids come from the CI step, in IRIS_EMBED_REF_DIR/chars.tsv: one
/// line per character, its code point in hex, a tab, the ids)
@(test) test_embed_ref_every_character :: proc(t: ^testing.T) {
	d := env("IRIS_EMBED_REF_DIR")
	if len(d) == 0 do return
	m := real_model(t)
	if m == nil do return
	data, ok := read_file(join({d, "chars.tsv"}, context.temp_allocator), context.temp_allocator)
	if !ok {
		fmt.eprintln("embed: no chars.tsv in IRIS_EMBED_REF_DIR, the character comparison is skipped")
		return
	}
	s := string(data)
	total, bad := 0, 0
	by_block := make(map[int]int, 64, context.temp_allocator)
	shown := 0
	for line in strings.split_lines_iterator(&s) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		tab := strings.index_byte(line, '\t')
		if tab < 0 do continue
		cp := 0
		for c in line[:tab] do cp = cp * 16 + (c >= 'a' ? int(c - 'a') + 10 : int(c - '0'))
		ids := model_tokens(m, fmt.tprintf("a%cb", rune(cp)))
		b := strings.builder_make(context.temp_allocator)
		for id, i in ids {
			if i > 0 do strings.write_byte(&b, ' ')
			strings.write_int(&b, int(id))
		}
		total += 1
		if strings.to_string(b) != line[tab + 1:] {
			bad += 1
			by_block[cp >> 8] += 1
			if shown < 5000 {
				shown += 1
				fmt.eprintfln("embed: U+%04X: want [%s] got [%s]", cp, line[tab + 1:], strings.to_string(b))
			}
		}
	}
	fmt.eprintfln("embed: characters compared with the reference: %d, different: %d", total, bad)
	blocks := make([dynamic]int, context.temp_allocator)
	for k in by_block do append(&blocks, k)
	slice.sort(blocks[:])
	for k in blocks do fmt.eprintfln("embed:   U+%02X00..U+%02XFF: %d", k, k, by_block[k])
}

@(test) test_embed_speed :: proc(t: ^testing.T) {
	m := real_model(t)
	if m == nil do return
	refs, ok := ref_lines(REF_FILE)
	if !ok || len(refs) == 0 do return
	out := make([]f32, m.dim, context.temp_allocator)
	N :: 100
	total_chars := 0
	for r in refs do total_chars += len(r.text)
	started := time.tick_now()
	for _ in 0 ..< N do for r in refs {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		_ = model_embed(m, r.text, out)
	}
	per := f64(time.duration_microseconds(time.tick_since(started))) / f64(N * len(refs))
	fmt.eprintfln("embed: latency %.1f us per text over %d texts (%.1f characters each), %d runs", per, len(refs), f64(total_chars) / f64(len(refs)), N)
	// one short sentence, on its own
	started = time.tick_now()
	for _ in 0 ..< 1000 {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		_ = model_embed(m, "cheap flights to Madrid next week", out)
	}
	fmt.eprintfln("embed: latency %.1f us for \"cheap flights to Madrid next week\"", f64(time.duration_microseconds(time.tick_since(started))) / 1000)
}
