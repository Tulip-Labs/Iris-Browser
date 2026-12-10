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
// What is not the reference: the accent folding (NFD, then the marks off) is a
// table made from Unicode 15, and the character classes (punctuation, marks)
// are Odin's. The tokenizers library has older tables, so a character assigned
// since (a few hundred rare ones, mostly marks of small scripts) can tokenize
// differently; the CI step that compares every character says how many (580 of
// 133120, none below U+0800). The model is English: other languages tokenize
// but find little.
package iris

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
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
	case json.Float: return jint_exact(f64(x))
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

/// rows * cols elements of `size` bytes are exactly `bytes` bytes, with no
/// overflow on the way
st_shape_fits :: proc(rows, cols, size, bytes: int) -> bool {
	if rows < 0 || cols < 0 || size <= 0 || bytes < 0 do return false
	if rows == 0 || cols == 0 do return bytes == 0
	if bytes % size != 0 do return false
	n := bytes / size
	return n % rows == 0 && n / rows == cols
}

/// a JSON number as an int, when it is a whole number an int holds
@(private="file") jint_exact :: proc(f: f64) -> (int, bool) {
	if !(f >= -9.0e15 && f <= 9.0e15) do return 0, false // NaN too
	i := int(f)
	return i, f64(i) == f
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
		// checked without multiplying first: rows * cols could wrap around to
		// the byte count of a small tensor, and the matrix is read unchecked
		if !st_shape_fits(r, c, st_size(dt), b - a) do return nil, fmt.tprintf("safetensors: tensor %s: shape and size disagree", name)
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

// The canonical decomposition (NFD) of the characters that the BERT normaliser
// folds, with the combining marks (Mn) taken off: each run is the characters from
// `lo` on, each with what it becomes ('_': stays as it is). Read from Unicode 15
// (Python's unicodedata, once), checked against the reference character by
// character (the CI step "every character"). Hangul is arithmetic, below.
@(private="file") Decomp_Run :: struct { lo: rune, base: string }
@(private="file") DECOMP_RUNS := [?]Decomp_Run{
	{0xC0, "AAAAAA_CEEEEIIII_NOOOOO__UUUUY__aaaaaa_ceeeeiiii_nooooo__uuuuy_yAaAaAaCcCcCcCcDd__EeEeEeEeEeGgGgGgGgHh__IiIiIiIiI___JjKk_LlLlLl____NnNnNn___OoOoOo__RrRrRrSsSsSsSsTtTt__UuUuUuUuUuUuWwYyYZzZzZz"},
	{0x1A0, "Oo"},
	{0x1AF, "Uu"},
	{0x1CD, "AaIiOoUuUuUuUuUu_AaAa\u00c6\u00e6__GgKkOoOo\u01b7\u0292j___Gg__NnAa\u00c6\u00e6\u00d8\u00f8AaAaEeEeIiIiOoOoRrRrUuUuSsTt__Hh"},
	{0x226, "AaEeOoOoOoOoYy"},
	{0x374, "\u02b9"},
	{0x37E, ";"},
	{0x385, "\u00a8\u0391\u00b7\u0395\u0397\u0399_\u039f_\u03a5\u03a9\u03b9"},
	{0x3AA, "\u0399\u03a5\u03b1\u03b5\u03b7\u03b9\u03c5"},
	{0x3CA, "\u03b9\u03c5\u03bf\u03c5\u03c9____\u03d2\u03d2"},
	{0x400, "\u0415\u0415_\u0413___\u0406____\u041a\u0418\u0423"},
	{0x419, "\u0418"},
	{0x439, "\u0438"},
	{0x450, "\u0435\u0435_\u0433___\u0456____\u043a\u0438\u0443"},
	{0x476, "\u0474\u0475"},
	{0x4C1, "\u0416\u0436"},
	{0x4D0, "\u0410\u0430\u0410\u0430__\u0415\u0435__\u04d8\u04d9\u0416\u0436\u0417\u0437__\u0418\u0438\u0418\u0438\u041e\u043e__\u04e8\u04e9\u042d\u044d\u0423\u0443\u0423\u0443\u0423\u0443\u0427\u0447__\u042b\u044b"},
	{0x622, "\u0627\u0627\u0648\u0627\u064a"},
	{0x6C0, "\u06d5_\u06c1"},
	{0x6D3, "\u06d2"},
	{0x929, "\u0928"},
	{0x931, "\u0930__\u0933"},
	{0x958, "\u0915\u0916\u0917\u091c\u0921\u0922\u092b\u092f"},
	{0x9DC, "\u09a1\u09a2_\u09af"},
	{0xA33, "\u0a32__\u0a38"},
	{0xA59, "\u0a16\u0a17\u0a1c__\u0a2b"},
	{0xB48, "\u0b47"},
	{0xB5C, "\u0b21\u0b22"},
	{0xCC0, "\u0cd5"},
	{0xCC7, "\u0cd5\u0cd6_\u0cc2"},
	{0xDDA, "\u0dd9"},
	{0xF43, "\u0f42"},
	{0xF4D, "\u0f4c____\u0f51____\u0f56____\u0f5b"},
	{0xF69, "\u0f40"},
	{0x1026, "\u1025"},
	{0x1B3B, "\u1b35_\u1b35_____\u1b35"},
	{0x1E00, "AaBbBbBbCcDdDdDdDdDdEeEeEeEeEeFfGgHhHhHhHhHhIiIiKkKkKkLlLlLlLlMmMmMmNnNnNnNnOoOoOoOoPpPpRrRrRrRrSsSsSsSsSsTtTtTtTtUuUuUuUuUuVvVvWwWwWwWwWwXxXxYyZzZzZzhtwy_\u017f____AaAaAaAaAaAaAaAaAaAaAaAaEeEeEeEeEeEeEeEeIiIiOoOoOoOoOoOoOoOoOoOoOoOoUuUuUuUuUuUuUuYyYyYyYy"},
	{0x1F00, "\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u0391\u0391\u0391\u0391\u0391\u0391\u0391\u0391\u03b5\u03b5\u03b5\u03b5\u03b5\u03b5__\u0395\u0395\u0395\u0395\u0395\u0395__\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u0397\u0397\u0397\u0397\u0397\u0397\u0397\u0397\u03b9\u03b9\u03b9\u03b9\u03b9\u03b9\u03b9\u03b9\u0399\u0399\u0399\u0399\u0399\u0399\u0399\u0399\u03bf\u03bf\u03bf\u03bf\u03bf\u03bf__\u039f\u039f\u039f\u039f\u039f\u039f__\u03c5\u03c5\u03c5\u03c5\u03c5\u03c5\u03c5\u03c5_\u03a5_\u03a5_\u03a5_\u03a5\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03b1\u03b1\u03b5\u03b5\u03b7\u03b7\u03b9\u03b9\u03bf\u03bf\u03c5\u03c5\u03c9\u03c9__\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u03b1\u0391\u0391\u0391\u0391\u0391\u0391\u0391\u0391\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u03b7\u0397\u0397\u0397\u0397\u0397\u0397\u0397\u0397\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03c9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03a9\u03b1\u03b1\u03b1\u03b1\u03b1_\u03b1\u03b1\u0391\u0391\u0391\u0391\u0391_\u03b9__\u00a8\u03b7\u03b7\u03b7_\u03b7\u03b7\u0395\u0395\u0397\u0397\u0397\u1fbf\u1fbf\u1fbf\u03b9\u03b9\u03b9\u03b9__\u03b9\u03b9\u0399\u0399\u0399\u0399_\u1ffe\u1ffe\u1ffe\u03c5\u03c5\u03c5\u03c5\u03c1\u03c1\u03c5\u03c5\u03a5\u03a5\u03a5\u03a5\u03a1\u00a8\u00a8`__\u03c9\u03c9\u03c9_\u03c9\u03c9\u039f\u039f\u03a9\u03a9\u03a9\u00b4__\u2002\u2003"},
	{0x2126, "\u03a9___KA"},
	{0x219A, "\u2190\u2192"},
	{0x21AE, "\u2194"},
	{0x21CD, "\u21d0\u21d4\u21d2"},
	{0x2204, "\u2203____\u2208__\u220b"},
	{0x2224, "\u2223_\u2225"},
	{0x2241, "\u223c__\u2243__\u2245_\u2248"},
	{0x2260, "=_\u2261"},
	{0x226D, "\u224d<>\u2264\u2265__\u2272\u2273__\u2276\u2277"},
	{0x2280, "\u227a\u227b__\u2282\u2283__\u2286\u2287"},
	{0x22AC, "\u22a2\u22a8\u22a9\u22ab"},
	{0x22E0, "\u227c\u227d\u2291\u2292"},
	{0x22EA, "\u22b2\u22b3\u22b4\u22b5"},
	{0x2329, "\u3008\u3009"},
	{0x2ADC, "\u2add"},
	{0x304C, "\u304b_\u304d_\u304f_\u3051_\u3053_\u3055_\u3057_\u3059_\u305b_\u305d_\u305f_\u3061__\u3064_\u3066_\u3068"},
	{0x3070, "\u306f\u306f_\u3072\u3072_\u3075\u3075_\u3078\u3078_\u307b\u307b"},
	{0x3094, "\u3046"},
	{0x309E, "\u309d"},
	{0x30AC, "\u30ab_\u30ad_\u30af_\u30b1_\u30b3_\u30b5_\u30b7_\u30b9_\u30bb_\u30bd_\u30bf_\u30c1__\u30c4_\u30c6_\u30c8"},
	{0x30D0, "\u30cf\u30cf_\u30d2\u30d2_\u30d5\u30d5_\u30d8\u30d8_\u30db\u30db"},
	{0x30F4, "\u30a6__\u30ef\u30f0\u30f1\u30f2___\u30fd"},
	{0xF900, "\u8c48\u66f4\u8eca\u8cc8\u6ed1\u4e32\u53e5\u9f9c\u9f9c\u5951\u91d1\u5587\u5948\u61f6\u7669\u7f85\u863f\u87ba\u88f8\u908f\u6a02\u6d1b\u70d9\u73de\u843d\u916a\u99f1\u4e82\u5375\u6b04\u721b\u862d\u9e1e\u5d50\u6feb\u85cd\u8964\u62c9\u81d8\u881f\u5eca\u6717\u6d6a\u72fc\u90ce\u4f86\u51b7\u52de\u64c4\u6ad3\u7210\u76e7\u8001\u8606\u865c\u8def\u9732\u9b6f\u9dfa\u788c\u797f\u7da0\u83c9\u9304\u9e7f\u8ad6\u58df\u5f04\u7c60\u807e\u7262\u78ca\u8cc2\u96f7\u58d8\u5c62\u6a13\u6dda\u6f0f\u7d2f\u7e37\u964b\u52d2\u808b\u51dc\u51cc\u7a1c\u7dbe\u83f1\u9675\u8b80\u62cf\u6a02\u8afe\u4e39\u5be7\u6012\u7387\u7570\u5317\u78fb\u4fbf\u5fa9\u4e0d\u6ccc\u6578\u7d22\u53c3\u585e\u7701\u8449\u8aaa\u6bba\u8fb0\u6c88\u62fe\u82e5\u63a0\u7565\u4eae\u5169\u51c9\u6881\u7ce7\u826f\u8ad2\u91cf\u52f5\u5442\u5973\u5eec\u65c5\u6ffe\u792a\u95ad\u9a6a\u9e97\u9ece\u529b\u66c6\u6b77\u8f62\u5e74\u6190\u6200\u649a\u6f23\u7149\u7489\u79ca\u7df4\u806f\u8f26\u84ee\u9023\u934a\u5217\u52a3\u54bd\u70c8\u88c2\u8aaa\u5ec9\u5ff5\u637b\u6bae\u7c3e\u7375\u4ee4\u56f9\u5be7\u5dba\u601c\u73b2\u7469\u7f9a\u8046\u9234\u96f6\u9748\u9818\u4f8b\u79ae\u91b4\u96b8\u60e1\u4e86\u50da\u5bee\u5c3f\u6599\u6a02\u71ce\u7642\u84fc\u907c\u9f8d\u6688\u962e\u5289\u677b\u67f3\u6d41\u6e9c\u7409\u7559\u786b\u7d10\u985e\u516d\u622e\u9678\u502b\u5d19\u6dea\u8f2a\u5f8b\u6144\u6817\u7387\u9686\u5229\u540f\u5c65\u6613\u674e\u68a8\u6ce5\u7406\u75e2\u7f79\u88cf\u88e1\u91cc\u96e2\u533f\u6eba\u541d\u71d0\u7498\u85fa\u96a3\u9c57\u9e9f\u6797\u6dcb\u81e8\u7acb\u7b20\u7c92\u72c0\u7099\u8b58\u4ec0\u8336\u523a\u5207\u5ea6\u62d3\u7cd6\u5b85\u6d1e\u66b4\u8f3b\u884c\u964d\u898b\u5ed3\u5140\u55c0__\u585a_\u6674__\u51de\u732a\u76ca\u793c\u795e\u7965\u798f\u9756\u7cbe\u7fbd_\u8612_\u8af8__\u9038\u90fd___\u98ef\u98fc\u9928\u9db4\u90de\u96b7\u4fae\u50e7\u514d\u52c9\u52e4\u5351\u559d\u5606\u5668\u5840\u58a8\u5c64\u5c6e\u6094\u6168\u618e\u61f2\u654f\u65e2\u6691\u6885\u6d77\u6e1a\u6f22\u716e\u722b\u7422\u7891\u793e\u7949\u7948\u7950\u7956\u795d\u798d\u798e\u7a40\u7a81\u7bc0\u7df4\u7e09\u7e41\u7f72\u8005\u81ed\u8279\u8279\u8457\u8910\u8996\u8b01\u8b39\u8cd3\u8d08\u8fb6\u9038\u96e3\u97ff\u983b\u6075\U000242ee\u8218__\u4e26\u51b5\u5168\u4f80\u5145\u5180\u52c7\u52fa\u559d\u5555\u5599\u55e2\u585a\u58b3\u5944\u5954\u5a62\u5b28\u5ed2\u5ed9\u5f69\u5fad\u60d8\u614e\u6108\u618e\u6160\u61f2\u6234\u63c4\u641c\u6452\u6556\u6674\u6717\u671b\u6756\u6b79\u6bba\u6d41\u6edb\u6ecb\u6f22\u701e\u716e\u77a7\u7235\u72af\u732a\u7471\u7506\u753b\u761d\u761f\u76ca\u76db\u76f4\u774a\u7740\u78cc\u7ab1\u7bc0\u7c7b\u7d5b\u7df4\u7f3e\u8005\u8352\u83ef\u8779\u8941\u8986\u8996\u8abf\u8af8\u8acb\u8b01\u8afe\u8aed\u8b39\u8b8a\u8d08\u8f38\u9072\u9199\u9276\u967c\u96e3\u9756\u97db\u97ff\u980b\u983b\u9b12\u9f9c\U0002284a\U00022844\U000233d5\u3b9d\u4018\u4039\U00025249\U00025cd0\U00027ed3\u9f43\u9f8e"},
	{0xFB1D, "\u05d9_\u05f2"},
	{0xFB2A, "\u05e9\u05e9\u05e9\u05e9\u05d0\u05d0\u05d0\u05d1\u05d2\u05d3\u05d4\u05d5\u05d6_\u05d8\u05d9\u05da\u05db\u05dc_\u05de_\u05e0\u05e1_\u05e3\u05e4_\u05e6\u05e7\u05e8\u05e9\u05ea\u05d5\u05d1\u05db\u05e4"},
	{0x1109A, "\U00011099_\U0001109b"},
	{0x110AB, "\U000110a5"},
	{0x114BB, "\U000114b9"},
	{0x2F800, "\u4e3d\u4e38\u4e41\U00020122\u4f60\u4fae\u4fbb\u5002\u507a\u5099\u50e7\u50cf\u349e\U0002063a\u514d\u5154\u5164\u5177\U0002051c\u34b9\u5167\u518d\U0002054b\u5197\u51a4\u4ecc\u51ac\u51b5\U000291df\u51f5\u5203\u34df\u523b\u5246\u5272\u5277\u3515\u52c7\u52c9\u52e4\u52fa\u5305\u5306\u5317\u5349\u5351\u535a\u5373\u537d\u537f\u537f\u537f\U00020a2c\u7070\u53ca\u53df\U00020b63\u53eb\u53f1\u5406\u549e\u5438\u5448\u5468\u54a2\u54f6\u5510\u5553\u5563\u5584\u5584\u5599\u55ab\u55b3\u55c2\u5716\u5606\u5717\u5651\u5674\u5207\u58ee\u57ce\u57f4\u580d\u578b\u5832\u5831\u58ac\U000214e4\u58f2\u58f7\u5906\u591a\u5922\u5962\U000216a8\U000216ea\u59ec\u5a1b\u5a27\u59d8\u5a66\u36ee\u36fc\u5b08\u5b3e\u5b3e\U000219c8\u5bc3\u5bd8\u5be7\u5bf3\U00021b18\u5bff\u5c06\u5f53\u5c22\u3781\u5c60\u5c6e\u5cc0\u5c8d\U00021de4\u5d43\U00021de6\u5d6e\u5d6b\u5d7c\u5de1\u5de2\u382f\u5dfd\u5e28\u5e3d\u5e69\u3862\U00022183\u387c\u5eb0\u5eb3\u5eb6\u5eca\U0002a392\u5efe\U00022331\U00022331\u8201\u5f22\u5f22\u38c7\U000232b8\U000261da\u5f62\u5f6b\u38e3\u5f9a\u5fcd\u5fd7\u5ff9\u6081\u393a\u391c\u6094\U000226d4\u60c7\u6148\u614c\u614e\u614c\u617a\u618e\u61b2\u61a4\u61af\u61de\u61f2\u61f6\u6210\u621b\u625d\u62b1\u62d4\u6350\U00022b0c\u633d\u62fc\u6368\u6383\u63e4\U00022bf1\u6422\u63c5\u63a9\u3a2e\u6469\u647e\u649d\u6477\u3a6c\u654f\u656c\U0002300a\u65e3\u66f8\u6649\u3b19\u6691\u3b08\u3ae4\u5192\u5195\u6700\u669c\u80ad\u43d9\u6717\u671b\u6721\u675e\u6753\U000233c3\u3b49\u67fa\u6785\u6852\u6885\U0002346d\u688e\u681f\u6914\u3b9d\u6942\u69a3\u69ea\u6aa8\U000236a3\u6adb\u3c18\u6b21\U000238a7\u6b54\u3c4e\u6b72\u6b9f\u6bba\u6bbb\U00023a8d\U00021d0b\U00023afa\u6c4e\U00023cbc\u6cbf\u6ccd\u6c67\u6d16\u6d3e\u6d77\u6d41\u6d69\u6d78\u6d85\U00023d1e\u6d34\u6e2f\u6e6e\u3d33\u6ecb\u6ec7\U00023ed1\u6df9\u6f6e\U00023f5e\U00023f8e\u6fc6\u7039\u701e\u701b\u3d96\u704a\u707d\u7077\u70ad\U00020525\u7145\U00024263\u719c\U000243ab\u7228\u7235\u7250\U00024608\u7280\u7295\U00024735\U00024814\u737a\u738b\u3eac\u73a5\u3eb8\u3eb8\u7447\u745c\u7471\u7485\u74ca\u3f1b\u7524\U00024c36\u753e\U00024c92\u7570\U0002219f\u7610\U00024fa1\U00024fb8\U00025044\u3ffc\u4008\u76f4\U000250f3\U000250f2\U00025119\U00025133\u771e\u771f\u771f\u774a\u4039\u778b\u4046\u4096\U0002541d\u784e\u788c\u78cc\u40e3\U00025626\u7956\U0002569a\U000256c5\u798f\u79eb\u412f\u7a40\u7a4a\u7a4f\U0002597c\U00025aa7\U00025aa7\u7aee\u4202\U00025bab\u7bc6\u7bc9\u4227\U00025c80\u7cd2\u42a0\u7ce8\u7ce3\u7d00\U00025f86\u7d63\u4301\u7dc7\u7e02\u7e45\u4334\U00026228\U00026247\u4359\U000262d9\u7f7a\U0002633e\u7f95\u7ffa\u8005\U000264da\U00026523\u8060\U000265a8\u8070\U0002335f\u43d5\u80b2\u8103\u440b\u813e\u5ab5\U000267a7\U000267b5\U00023393\U0002339c\u8201\u8204\u8f9e\u446b\u8291\u828b\u829d\u52b3\u82b1\u82b3\u82bd\u82e6\U00026b3c\u82e5\u831d\u8363\u83ad\u8323\u83bd\u83e7\u8457\u8353\u83ca\u83cc\u83dc\U00026c36\U00026d6b\U00026cd5\u452b\u84f1\u84f3\u8516\U000273ca\u8564\U00026f2c\u455d\u4561\U00026fb1\U000270d2\u456b\u8650\u865c\u8667\u8669\u86a9\u8688\u870e\u86e2\u8779\u8728\u876b\u8786\u45d7\u87e1\u8801\u45f9\u8860\u8863\U00027667\u88d7\u88de\u4635\u88fa\u34bb\U000278ae\U00027966\u46be\u46c7\u8aa0\u8aed\u8b8a\u8c55\U00027ca8\u8cab\u8cc1\u8d1b\u8d77\U00027f2f\U00020804\u8dcb\u8dbc\u8df0\U000208de\u8ed4\u8f38\U000285d2\U000285ed\u9094\u90f1\u9111\U0002872e\u911b\u9238\u92d7\u92d8\u927c\u93f9\u9415\U00028bfa\u958b\u4995\u95b7\U00028d77\u49e6\u96c3\u5db2\u9723\U00029145\U0002921a\u4a6e\u4a76\u97e0\U0002940a\u4ab2\U00029496\u980b\u980b\u9829\U000295b6\u98e2\u4b33\u9929\u99a7\u99c2\u99fe\u4bce\U00029b30\u9b12\u9c40\u9cfd\u4cce\u4ced\u9d67\U0002a0ce\u4cf8\U0002a105\U0002a20e\U0002a291\u9ebb\u4d56\u9ef9\u9efe\u9f05\u9f0f\u9f16\u9f3b\U0002a600"},
}

// the characters that become more than one (Indic vowel signs, musical symbols)
@(private="file") Decomp_Multi :: struct { c: rune, to: string }
@(private="file") DECOMP_MULTI := [?]Decomp_Multi{
	{0x9CB, "\u09c7\u09be"},
	{0x9CC, "\u09c7\u09d7"},
	{0xB4B, "\u0b47\u0b3e"},
	{0xB4C, "\u0b47\u0b57"},
	{0xB94, "\u0b92\u0bd7"},
	{0xBCA, "\u0bc6\u0bbe"},
	{0xBCB, "\u0bc7\u0bbe"},
	{0xBCC, "\u0bc6\u0bd7"},
	{0xCCB, "\u0cc2\u0cd5"},
	{0xD4A, "\u0d46\u0d3e"},
	{0xD4B, "\u0d47\u0d3e"},
	{0xD4C, "\u0d46\u0d57"},
	{0xDDC, "\u0dd9\u0dcf"},
	{0xDDD, "\u0dd9\u0dcf"},
	{0xDDE, "\u0dd9\u0ddf"},
	{0x1B06, "\u1b05\u1b35"},
	{0x1B08, "\u1b07\u1b35"},
	{0x1B0A, "\u1b09\u1b35"},
	{0x1B0C, "\u1b0b\u1b35"},
	{0x1B0E, "\u1b0d\u1b35"},
	{0x1B12, "\u1b11\u1b35"},
	{0x1B40, "\u1b3e\u1b35"},
	{0x1B41, "\u1b3f\u1b35"},
	{0x1134B, "\U00011347\U0001133e"},
	{0x1134C, "\U00011347\U00011357"},
	{0x114BC, "\U000114b9\U000114b0"},
	{0x114BE, "\U000114b9\U000114bd"},
	{0x115BA, "\U000115b8\U000115af"},
	{0x115BB, "\U000115b9\U000115af"},
	{0x11938, "\U00011935\U00011930"},
	{0x1D15E, "\U0001d157\U0001d165"},
	{0x1D15F, "\U0001d158\U0001d165"},
	{0x1D160, "\U0001d158\U0001d165\U0001d16e"},
	{0x1D161, "\U0001d158\U0001d165\U0001d16f"},
	{0x1D162, "\U0001d158\U0001d165\U0001d170"},
	{0x1D163, "\U0001d158\U0001d165\U0001d171"},
	{0x1D164, "\U0001d158\U0001d165\U0001d172"},
	{0x1D1BB, "\U0001d1b9\U0001d165"},
	{0x1D1BC, "\U0001d1ba\U0001d165"},
	{0x1D1BD, "\U0001d1b9\U0001d165\U0001d16e"},
	{0x1D1BE, "\U0001d1ba\U0001d165\U0001d16e"},
	{0x1D1BF, "\U0001d1b9\U0001d165\U0001d16f"},
	{0x1D1C0, "\U0001d1ba\U0001d165\U0001d16f"},
}

@(private="file") decomp_once: sync.Once
@(private="file") decomp_one: map[rune]rune
@(private="file") decomp_many: map[rune]string

@(private="file") decomp_build :: proc() {
	context.allocator = runtime.heap_allocator() // for good: not a test's to track
	decomp_one = make(map[rune]rune, 2048)
	decomp_many = make(map[rune]string, 64)
	for run in DECOMP_RUNS {
		at := run.lo
		for b in run.base {
			if b != '_' do decomp_one[at] = b
			at += 1
		}
	}
	for m in DECOMP_MULTI do decomp_many[m.c] = m.to
}

/// what a character folds to: false when it stays as it is
@(private="file") decomp :: proc(c: rune) -> (one: rune, many: string, ok: bool) {
	sync.once_do(&decomp_once, decomp_build)
	if b, found := decomp_one[c]; found do return b, "", true
	if s, found := decomp_many[c]; found do return 0, s, true
	return c, "", false
}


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
	if !tk_ok {
		// the matrix file is not kept for a model that is not loaded (tens of MB)
		delete(st)
		return nil, fmt.tprintf("cannot read %s/tokenizer.json", dir)
	}
	cfg, _ := read_file(join({dir, "config.json"}, context.temp_allocator), context.temp_allocator)
	m, err = model_from_bytes(st, tk, cfg)
	if m == nil do delete(st)
	return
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

HANGUL_S :: 0xAC00
HANGUL_COUNT :: 11172

/// one character through the normaliser: cleaned, its accents folded, lower
/// case. A character with a mark to lose can be several (NFD), or none.
@(private="file") normalize_rune :: proc(m: ^Static_Model, b: ^strings.Builder, r: rune) {
	c := r
	if m.clean {
		if c == 0 || c == 0xFFFD || is_other(c) do return
		if unicode.is_space(c) do c = ' '
	}
	wrap := m.chinese && is_cjk(c) // spaces around it, whatever it folds to
	if wrap do strings.write_rune(b, ' ')
	defer if wrap do strings.write_rune(b, ' ')
	put :: proc(m: ^Static_Model, b: ^strings.Builder, c: rune) {
		strings.write_rune(b, m.lower ? unicode.to_lower(c) : c)
	}
	if !m.strip_accents || c < 0x80 {
		put(m, b, c)
		return
	}
	if c >= HANGUL_S && c < HANGUL_S + HANGUL_COUNT {
		s := int(c) - HANGUL_S
		put(m, b, rune(0x1100 + s / 588))
		put(m, b, rune(0x1161 + (s % 588) / 28))
		if t := s % 28; t != 0 do put(m, b, rune(0x11A7 + t))
		return
	}
	one, many, folds := decomp(c)
	switch {
	case !folds:
		if !unicode.is_nonspacing_mark(c) do put(m, b, c)
	case len(many) > 0:
		for x in many do put(m, b, x)
	case:
		put(m, b, one)
	}
}

@(private="file") normalize_into :: proc(m: ^Static_Model, b: ^strings.Builder, seg: string) {
	for r in seg do normalize_rune(m, b, r)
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

@(private="file") load_mutex: sync.Mutex
@(private="file") loaded: ^Static_Model
@(private="file") load_failed: bool
embed_load_error: string // why the model could not be read, for the log

/// the model, read the first time it is asked for; nil if it cannot be read
embed_model :: proc() -> ^Static_Model {
	sync.mutex_lock(&load_mutex)
	defer sync.mutex_unlock(&load_mutex)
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
	// the file was replaced by one of another width since start: its vectors
	// would not fit the ones kept, so the words alone until the next start
	if len(out) != m.dim do return false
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

@(test) test_embed_shape_overflow :: proc(t: ^testing.T) {
	testing.expect(t, st_shape_fits(5, 4, 4, 80))
	testing.expect(t, !st_shape_fits(5, 4, 4, 76))
	testing.expect(t, st_shape_fits(0, 4, 4, 0))
	// shapes whose product wraps around past the largest int: refused
	testing.expect(t, !st_shape_fits(1 << 62, 4, 4, 0))
	testing.expect(t, !st_shape_fits(1 << 61, 8, 4, 64))
	// a header whose shape wraps around to the size of its data is refused
	head := `{"embeddings":{"dtype":"F32","shape":[4611686018427387905,4],"data_offsets":[0,16]}}`
	file := make([dynamic]u8, context.temp_allocator)
	put_u64(&file, u64(len(head)))
	append(&file, ..transmute([]u8)string(head))
	for _ in 0 ..< 16 do append(&file, 0)
	_, err := safetensors_parse(file[:], context.temp_allocator)
	testing.expect(t, len(err) > 0)
	// a fractional or huge float is not an int
	_, ok := jint_exact(2.5)
	testing.expect(t, !ok)
	_, ok = jint_exact(1e300)
	testing.expect(t, !ok)
	n, ok2 := jint_exact(768)
	testing.expect(t, ok2 && n == 768)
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
/// line per character, its code point in hex, a tab, the ids).
///
/// The reference's Unicode tables are older than Odin's: a character that was
/// assigned since (a mark, a sign) is a letter to the reference, which then
/// finds no piece for the whole word ("want []"), and a mark or a sign to us.
/// That is not a mistake in the folding and the test does not count it; any
/// other difference below U+0800 (Latin, Greek, Cyrillic, Hebrew, Arabic) is.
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
	total, bad, skew, real_bad := 0, 0, 0, 0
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
		want := line[tab + 1:]
		if strings.to_string(b) == want do continue
		bad += 1
		is_skew := len(want) == 0
		if is_skew do skew += 1
		else if cp < 0x800 do real_bad += 1
		fmt.eprintfln("embed: U+%04X: want [%s] got [%s]%s", cp, want, strings.to_string(b), is_skew ? " (newer than the reference's Unicode)" : "")
	}
	fmt.eprintfln("embed: characters compared with the reference: %d, different: %d (%d of them newer than the reference's Unicode, %d below U+0800 otherwise)", total, bad, skew, real_bad)
	testing.expect_value(t, real_bad, 0)
	testing.expectf(t, total > 100000 && bad * 100 < total, "%d of %d characters differ", bad, total)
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
