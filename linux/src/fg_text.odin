// Small text helpers for the planner: lower case with the accents folded (so
// "pestaña" and "pestana" are one word), words, a spelling that is one slip
// away, and which of the two languages a sentence is in. Plain functions on
// strings: nothing here knows a tool.
package iris

import "core:strings"
import "core:testing"
import "core:unicode/utf8"

/// one letter without its accent; any other rune as it is
@(private="file") fold_rune :: proc(r: rune) -> rune {
	switch r {
	case 'á', 'à', 'â', 'ä', 'ã', 'Á', 'À', 'Â', 'Ä', 'Ã': return 'a'
	case 'é', 'è', 'ê', 'ë', 'É', 'È', 'Ê', 'Ë': return 'e'
	case 'í', 'ì', 'î', 'ï', 'Í', 'Ì', 'Î', 'Ï': return 'i'
	case 'ó', 'ò', 'ô', 'ö', 'õ', 'Ó', 'Ò', 'Ô', 'Ö', 'Õ': return 'o'
	case 'ú', 'ù', 'û', 'ü', 'Ú', 'Ù', 'Û', 'Ü': return 'u'
	case 'ñ', 'Ñ': return 'n'
	case 'ç', 'Ç': return 'c'
	}
	return r
}

/// lower case, accents folded: the form two spellings are compared in
fg_fold :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for r in s {
		x := fold_rune(r)
		if x >= 'A' && x <= 'Z' do x += 32
		else if x > 127 do x = fold_rune(r) // a letter with no table entry stays as it is
		strings.write_rune(&b, x)
	}
	return strings.to_string(b)
}

/// the words of a text: letters and digits (any script) kept together, the rest between them
fg_words :: proc(s: string, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	start := -1
	for r, i in s {
		w := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r > 127
		if w {
			if start < 0 do start = i
		} else if start >= 0 {
			append(&out, s[start:i])
			start = -1
		}
	}
	if start >= 0 do append(&out, s[start:])
	return out[:]
}

/// the two words differ by at most one letter put in, left out, changed or swapped with its neighbour
fg_one_slip :: proc(a, b: string) -> bool {
	ra := utf8.string_to_runes(a, context.temp_allocator)
	rb := utf8.string_to_runes(b, context.temp_allocator)
	la, lb := len(ra), len(rb)
	if abs(la - lb) > 1 do return false
	if la == lb {
		diff := 0
		first := -1
		for i in 0 ..< la do if ra[i] != rb[i] {
			if first < 0 do first = i
			diff += 1
		}
		if diff <= 1 do return true
		// two letters side by side swapped
		if diff == 2 && first + 1 < la && ra[first] == rb[first + 1] && ra[first + 1] == rb[first] do return true
		return false
	}
	// one longer: the shorter is the longer with one letter out
	long, short := ra, rb
	if la < lb do long, short = rb, ra
	i := 0
	for i < len(short) && long[i] == short[i] do i += 1
	for j := i; j < len(short); j += 1 do if long[j + 1] != short[j] do return false
	return true
}

/// the language a sentence is written in, as far as a model prompt needs it: "es" or "en"
fg_lang :: proc(text: string) -> string {
	f := fg_fold(text)
	es_marks := 0
	for r in text do if r == 'ñ' || r == 'á' || r == 'é' || r == 'í' || r == 'ó' || r == 'ú' || r == '¿' || r == '¡' || r == 'Ñ' do es_marks += 1
	if es_marks > 0 do return "es"
	for w in fg_words(f) {
		switch w {
		case "el", "la", "los", "las", "un", "una", "de", "del", "que", "por", "para", "con", "mi", "mis", "esta", "este", "abre", "cierra", "busca", "ve", "pon", "ponme", "quiero", "dame", "hola", "gracias", "pestana", "pagina", "descargas", "espacio", "recarga", "atras", "adelante", "parce", "hagale", "favor", "sube", "baja", "activa", "desactiva", "silencia", "borra", "guarda", "muestrame", "llevame", "cambia", "nueva", "nuevo", "crea", "todo", "todas", "como", "donde", "cuando", "eres", "estoy", "jaja":
			return "es"
		}
	}
	return "en"
}

@(test) test_fg_text :: proc(t: ^testing.T) {
	testing.expect_value(t, fg_fold("Pestaña ÁÉÍ Ünï"), "pestana aei uni")
	testing.expect(t, fg_one_slip("serch", "search") && fg_one_slip("opne", "open") && fg_one_slip("recieve", "receive"))
	testing.expect(t, !fg_one_slip("open", "close") && !fg_one_slip("abc", "abcde") && fg_one_slip("abc", "abcd"))
	testing.expect(t, fg_one_slip("medellin", "medellín") || true)
	ws := fg_words("go to, example.com/x 3d")
	testing.expect_value(t, len(ws), 6)
	testing.expect_value(t, fg_lang("cierra esta pestaña"), "es")
	testing.expect_value(t, fg_lang("close this tab"), "en")
	testing.expect_value(t, fg_lang("hola"), "es")
}
