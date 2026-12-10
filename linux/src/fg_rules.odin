// The rules that go first: the sentences whose meaning no model has to guess,
// in English and Spanish. Each rule is a whole pattern ("zoom in", "abre
// github.com", "cierra la pestaña de gmail"), never a keyword that might be
// in some other sentence. A sentence that matches none of them is not
// answered here: it goes to the model, and what the model says is checked.
// So these rules are few, exact and fast (microseconds), and a sentence they
// do not know stays unplanned instead of wrongly planned (harness.odin's own
// rules guess a search for anything).
//
// A rule that names a tab or a space answers only when the world has exactly
// one such thing; otherwise the model, or the person, is asked.
package iris

import "core:strings"
import "core:testing"

// ---------------------------------------------------------------- words

/// the words that start a request and are not part of it
@(private="file") FILLERS := [?][]string{
	{"please"}, {"pls"}, {"porfa"}, {"por", "favor"}, {"parce"}, {"hagale"}, {"oiga"}, {"hey"}, {"iris"}, {"ok"}, {"okay"}, {"pues"},
	{"can", "you"}, {"could", "you"}, {"would", "you"}, {"will", "you"}, {"i", "want", "to"}, {"i", "wanna"}, {"i'd", "like", "to"}, {"i", "would", "like", "to"},
	{"quiero"}, {"necesito"}, {"puedes"}, {"podrias"}, {"me", "puedes"}, {"me", "podrias"}, {"gimme"}, {"lets"}, {"let's"}, {"vamos", "a"},
}

@(private="file") Phrase :: struct { tool: string, words: []string }

@(private="file") fold_split :: proc(text: string) -> (orig, folded: []string) {
	orig = fg_words(text)
	folded = make([]string, len(orig), context.temp_allocator)
	for w, i in orig do folded[i] = fg_fold(w)
	return
}

/// the words with leading and trailing fillers dropped
@(private="file") strip_fillers :: proc(orig, folded: []string) -> (o, f: []string) {
	o, f = orig, folded
	for changed := true; changed; {
		changed = false
		for fl in FILLERS {
			if len(f) > len(fl) {
				same := true
				for w, i in fl do if f[i] != w do same = false
				if same {
					o, f = o[len(fl):], f[len(fl):]
					changed = true
				}
			}
			if len(f) > len(fl) {
				same := true
				for w, i in fl do if f[len(f) - len(fl) + i] != w do same = false
				if same {
					o, f = o[:len(o) - len(fl)], f[:len(f) - len(fl)]
					changed = true
				}
			}
		}
	}
	return
}

@(private="file") has_prefix_words :: proc(f: []string, p: []string) -> bool {
	if len(f) < len(p) do return false
	for w, i in p do if f[i] != w do return false
	return true
}

@(private="file") ARTICLES := [?]string{"the", "a", "an", "my", "this", "that", "el", "la", "los", "las", "un", "una", "mi", "mis", "esta", "este", "al"}

@(private="file") is_article :: proc(w: string) -> bool {
	for a in ARTICLES do if a == w do return true
	return false
}

/// the longest of the prefixes the words start with: how many words it takes, 0 if none
@(private="file") lead :: proc(f: []string, prefixes: [][]string) -> int {
	best := 0
	for p in prefixes do if len(p) > best && has_prefix_words(f, p) do best = len(p)
	return best
}

@(private="file") join_words :: proc(o: []string) -> string {
	return strings.join(o, " ", context.temp_allocator)
}

// the sentences that are a whole command with nothing to fill in
@(private="file") EXACT := [?]Phrase{
	{"go_back", {"back"}}, {"go_back", {"go", "back"}}, {"go_back", {"previous", "page"}}, {"go_back", {"go", "to", "the", "previous", "page"}}, {"go_back", {"take", "me", "back"}},
	{"go_back", {"one", "page", "back"}}, {"go_back", {"navigate", "back"}}, {"go_back", {"atras"}}, {"go_back", {"ve", "atras"}}, {"go_back", {"volver"}}, {"go_back", {"regresa"}},
	{"go_back", {"regresame"}}, {"go_back", {"retrocede"}}, {"go_back", {"pagina", "anterior"}}, {"go_back", {"una", "pagina", "atras"}}, {"go_back", {"ve", "a", "la", "pagina", "anterior"}},
	{"go_forward", {"forward"}}, {"go_forward", {"go", "forward"}}, {"go_forward", {"next", "page"}}, {"go_forward", {"navigate", "forward"}}, {"go_forward", {"one", "page", "forward"}},
	{"go_forward", {"adelante"}}, {"go_forward", {"avanzar"}}, {"go_forward", {"avanza"}}, {"go_forward", {"siguiente", "pagina"}}, {"go_forward", {"una", "pagina", "adelante"}}, {"go_forward", {"ve", "hacia", "adelante"}},
	{"reload_page", {"reload"}}, {"reload_page", {"refresh"}}, {"reload_page", {"reload", "page"}}, {"reload_page", {"reload", "the", "page"}}, {"reload_page", {"reload", "this", "page"}}, {"reload_page", {"refresh", "the", "page"}},
	{"reload_page", {"refresh", "this", "page"}}, {"reload_page", {"refresh", "this", "tab"}}, {"reload_page", {"reload", "the", "tab"}}, {"reload_page", {"recargar"}}, {"reload_page", {"recarga"}}, {"reload_page", {"recarga", "la", "pagina"}},
	{"reload_page", {"recarga", "esta", "pagina"}}, {"reload_page", {"refresca", "la", "pagina"}}, {"reload_page", {"actualiza", "la", "pagina"}}, {"reload_page", {"actualiza", "esta", "pagina"}}, {"reload_page", {"actualiza", "la", "pestana"}},
	{"reload_page", {"vuelve", "a", "cargar", "la", "pagina"}}, {"reload_page", {"dale", "refresh"}}, {"reload_page", {"hit", "refresh"}},
	{"new_tab", {"new", "tab"}}, {"new_tab", {"open", "a", "new", "tab"}}, {"new_tab", {"make", "a", "new", "tab"}}, {"new_tab", {"open", "another", "tab"}}, {"new_tab", {"nueva", "pestana"}}, {"new_tab", {"pestana", "nueva"}},
	{"new_tab", {"abre", "una", "pestana", "nueva"}}, {"new_tab", {"abre", "otra", "pestana"}}, {"new_tab", {"abre", "una", "nueva", "pestana"}}, {"new_tab", {"crea", "una", "pestana", "nueva"}}, {"new_tab", {"una", "pestana", "en", "blanco"}},
	{"new_private_tab", {"new", "private", "tab"}}, {"new_private_tab", {"open", "a", "private", "tab"}}, {"new_private_tab", {"open", "a", "private", "window"}}, {"new_private_tab", {"new", "incognito", "tab"}}, {"new_private_tab", {"incognito"}},
	{"new_private_tab", {"private", "browsing"}}, {"new_private_tab", {"pestana", "privada", "nueva"}}, {"new_private_tab", {"abre", "una", "pestana", "privada"}}, {"new_private_tab", {"navegacion", "privada"}}, {"new_private_tab", {"modo", "incognito"}},
	{"new_private_tab", {"abre", "una", "ventana", "privada"}}, {"new_private_tab", {"abre", "una", "ventana", "de", "incognito"}}, {"new_private_tab", {"pestana", "de", "incognito"}},
	{"reopen_tab", {"reopen", "the", "last", "closed", "tab"}}, {"reopen_tab", {"reopen", "closed", "tab"}}, {"reopen_tab", {"restore", "closed", "tab"}}, {"reopen_tab", {"undo", "close", "tab"}}, {"reopen_tab", {"undo", "closing", "that", "tab"}},
	{"reopen_tab", {"reabre", "la", "ultima", "pestana", "cerrada"}}, {"reopen_tab", {"restaura", "la", "pestana", "cerrada"}}, {"reopen_tab", {"recupera", "la", "pestana"}}, {"reopen_tab", {"recupera", "la", "pestana", "que", "cerre"}},
	{"show_downloads", {"downloads"}}, {"show_downloads", {"show", "downloads"}}, {"show_downloads", {"show", "my", "downloads"}}, {"show_downloads", {"open", "downloads"}}, {"show_downloads", {"open", "my", "downloads"}},
	{"show_downloads", {"descargas"}}, {"show_downloads", {"mostrar", "descargas"}}, {"show_downloads", {"muestrame", "mis", "descargas"}}, {"show_downloads", {"abre", "las", "descargas"}}, {"show_downloads", {"abre", "mis", "descargas"}},
	{"show_downloads", {"donde", "estan", "mis", "descargas"}}, {"show_downloads", {"where", "are", "my", "downloads"}},
	{"change_palette", {"change", "the", "palette"}}, {"change_palette", {"change", "palette"}}, {"change_palette", {"change", "the", "colors"}}, {"change_palette", {"change", "the", "colours"}}, {"change_palette", {"change", "colors"}},
	{"change_palette", {"change", "colours"}}, {"change_palette", {"switch", "the", "palette"}}, {"change_palette", {"next", "color", "theme"}}, {"change_palette", {"use", "another", "palette"}},
	{"change_palette", {"cambia", "la", "paleta"}}, {"change_palette", {"cambia", "los", "colores"}}, {"change_palette", {"cambiame", "los", "colores"}}, {"change_palette", {"usa", "otra", "paleta"}}, {"change_palette", {"otra", "paleta"}}, {"change_palette", {"otros", "colores"}},
	{"toggle_mute", {"mute"}}, {"toggle_mute", {"unmute"}}, {"toggle_mute", {"mute", "this", "tab"}}, {"toggle_mute", {"mute", "the", "tab"}}, {"toggle_mute", {"unmute", "this", "tab"}}, {"toggle_mute", {"unmute", "the", "tab"}},
	{"toggle_mute", {"silenciar"}}, {"toggle_mute", {"silencia", "esta", "pestana"}}, {"toggle_mute", {"silencia", "la", "pestana"}}, {"toggle_mute", {"quita", "el", "sonido"}}, {"toggle_mute", {"apaga", "el", "audio"}}, {"toggle_mute", {"ponlo", "en", "silencio"}},
	{"read_page", {"reader", "mode"}}, {"read_page", {"reader", "view"}}, {"read_page", {"open", "reader", "view"}}, {"read_page", {"read", "this", "page"}}, {"read_page", {"summarize", "this", "page"}}, {"read_page", {"summarize", "the", "page"}},
	{"read_page", {"simplify", "this", "page"}}, {"read_page", {"modo", "lectura"}}, {"read_page", {"vista", "de", "lectura"}}, {"read_page", {"abre", "la", "vista", "de", "lectura"}}, {"read_page", {"lee", "esta", "pagina"}},
	{"read_page", {"resume", "esta", "pagina"}}, {"read_page", {"resumeme", "esta", "pagina"}}, {"read_page", {"simplifica", "esta", "pagina"}}, {"read_page", {"ponlo", "en", "modo", "lectura"}},
	{"save_page", {"bookmark", "this", "page"}}, {"save_page", {"bookmark", "this"}}, {"save_page", {"bookmark", "it"}}, {"save_page", {"save", "this", "page"}}, {"save_page", {"remember", "this", "page"}}, {"save_page", {"save", "this", "for", "later"}},
	{"save_page", {"guarda", "esta", "pagina"}}, {"save_page", {"guarda", "esto", "para", "despues"}}, {"save_page", {"recuerda", "esta", "pagina"}}, {"save_page", {"agrega", "esta", "pagina", "a", "mis", "favoritos"}},
	{"save_page", {"add", "this", "page", "to", "my", "bookmarks"}},
	{"close_all_tabs", {"close", "all", "tabs"}}, {"close_all_tabs", {"close", "all", "my", "tabs"}}, {"close_all_tabs", {"close", "all", "the", "tabs"}}, {"close_all_tabs", {"close", "every", "tab"}}, {"close_all_tabs", {"shut", "all", "tabs"}},
	{"close_all_tabs", {"cierra", "todas", "las", "pestanas"}}, {"close_all_tabs", {"cierra", "todas", "mis", "pestanas"}}, {"close_all_tabs", {"cerrar", "todas", "las", "pestanas"}},
	{"clear_data", {"clear", "history"}}, {"clear_data", {"clear", "my", "history"}}, {"clear_data", {"clear", "my", "browsing", "data"}}, {"clear_data", {"delete", "my", "browsing", "history"}}, {"clear_data", {"clear", "cookies"}},
	{"clear_data", {"borra", "el", "historial"}}, {"clear_data", {"borra", "mi", "historial"}}, {"clear_data", {"borra", "mis", "datos"}}, {"clear_data", {"limpia", "mis", "datos"}}, {"clear_data", {"elimina", "mi", "historial", "de", "navegacion"}},
}

// ---------------------------------------------------------------- the pattern rules

@(private="file") OPEN_LEADS := [?][]string{
	{"open"}, {"go", "to"}, {"visit"}, {"take", "me", "to"}, {"navigate", "to"}, {"load"}, {"pull", "up"}, {"launch"}, {"bring", "up"},
	{"abre"}, {"abrir"}, {"abrime"}, {"ve", "a"}, {"ir", "a"}, {"entra", "a"}, {"entra", "en"}, {"llevame", "a"}, {"visita"}, {"carga"}, {"abre", "la", "pagina"}, {"muestrame"},
}

@(private="file") SEARCH_LEADS := [?][]string{
	{"search", "for"}, {"search", "the", "web", "for"}, {"search"}, {"google"}, {"look", "up"}, {"busca"}, {"buscar"}, {"buscame"}, {"googlea"}, {"googlear"}, {"busca", "informacion", "sobre"}, {"investiga"}, {"busqueda", "web", "de"},
}

@(private="file") PLAY_LEADS := [?][]string{
	{"play"}, {"search", "youtube", "for"}, {"youtube"}, {"reproduce"}, {"busca", "en", "youtube"}, {"busca", "videos", "de"}, {"videos", "of"},
}

@(private="file") CLOSE_LEADS := [?][]string{{"close"}, {"finish"}, {"kill"}, {"end"}, {"shut"}, {"cierra"}, {"cerrar"}, {"termina"}, {"quita"}, {"ciérrame"}, {"cierrame"}}
@(private="file") GOTAB_LEADS := [?][]string{
	{"go", "back", "to"}, {"back", "to"}, {"switch", "to"}, {"resume"}, {"return", "to"}, {"jump", "to"}, {"show", "me"},
	{"vuelve", "a"}, {"cambia", "a"}, {"ve", "a"}, {"ir", "a"}, {"regresa", "a"}, {"muestrame"}, {"pasame", "a"},
}
@(private="file") NEWSPACE_LEADS := [?][]string{
	{"new", "space"}, {"make", "a", "space", "called"}, {"make", "a", "space", "named"}, {"make", "a", "new", "space", "called"}, {"make", "a", "new", "space", "named"}, {"make", "a", "space"}, {"create", "a", "space", "called"}, {"create", "a", "space", "named"},
	{"create", "a", "new", "space", "called"}, {"create", "space"}, {"create", "a", "space"}, {"add", "a", "space"}, {"start", "a", "new", "space", "called"},
	{"nuevo", "espacio"}, {"crea", "un", "espacio", "llamado"}, {"crea", "el", "espacio"}, {"crea", "un", "espacio"}, {"crear", "espacio"}, {"agrega", "el", "espacio"}, {"haz", "un", "espacio", "que", "se", "llame"},
}
@(private="file") SPACE_LEADS := [?][]string{
	{"switch", "to"}, {"go", "to"}, {"open"}, {"take", "me", "to"}, {"change", "to"}, {"ve", "a"}, {"ve", "al"}, {"ir", "a"}, {"ir", "al"}, {"cambia", "a"}, {"cambia", "al"}, {"cambiame", "a"}, {"cambiame", "al"}, {"llevame", "a"}, {"llevame", "al"}, {"abre"},
}
@(private="file") FIND_LEADS := [?][]string{
	{"find"}, {"search", "this", "page", "for"}, {"look", "for"}, {"highlight"}, {"busca"}, {"encuentra"}, {"resalta"}, {"search"},
}
@(private="file") RECALL_LEADS := [?][]string{
	{"what", "did", "i"}, {"what", "was", "i"}, {"where", "did", "i"}, {"what", "have", "i"}, {"que", "lei"}, {"que", "vi"}, {"donde", "vi"}, {"que", "estaba"}, {"que", "estuve"},
}
@(private="file") PAGE_ENDS := [?][]string{
	{"on", "this", "page"}, {"on", "the", "page"}, {"in", "this", "page"}, {"in", "the", "page"}, {"on", "page"}, {"en", "la", "pagina"}, {"en", "esta", "pagina"}, {"aqui"}, {"here"},
}
@(private="file") YT_ENDS := [?][]string{{"on", "youtube"}, {"in", "youtube"}, {"en", "youtube"}}

@(private="file") ends_with_words :: proc(f: []string, p: []string) -> bool {
	if len(f) < len(p) do return false
	for w, i in p do if f[len(f) - len(p) + i] != w do return false
	return true
}

/// strips the leading articles ("the", "la") off the words; where they end
@(private="file") skip_articles :: proc(f: []string, from: int) -> int {
	i := from
	for i < len(f) && is_article(f[i]) do i += 1
	return i
}

/// the clause as calls, or false when no rule is sure of it
@(private="file") rule_clause :: proc(w: ^World, text: string) -> (call: Call, ok: bool) {
	o0, f0 := fold_split(text)
	o, f := strip_fillers(o0, f0)
	if len(f) == 0 do return
	// 1. whole commands
	for p in EXACT do if len(p.words) == len(f) && has_prefix_words(f, p.words) do return Call{tool = p.tool}, true
	// a web address alone, or after "open"
	if len(o) == 1 && looks_like_url(strings.trim(o0[0], ".,!?")) && strings.contains(text, ".") {
		// the words were split at the dots: the address is the text itself
	}
	raw := trim_filler_text(strings.trim(strings.trim_space(text), ".,!?;"))
	rf := fg_fold(raw)
	if looks_like_url(raw) do return Call{tool = "open_url", args = args1("url", raw)}, true
	// the address after an opening word: it is the rest of the clause, as written
	{
		rest_f := rf
		for p in OPEN_LEADS {
			lead_s := strings.join(p, " ", context.temp_allocator)
			if strings.has_prefix(rest_f, strings.concatenate({lead_s, " "}, context.temp_allocator)) {
				// find the same place in the text as written: after the same number of words
				after := text_after_words(raw, len(p))
				after = strings.trim(after, " .,!?;\"'")
				// "abre el sitio de mozilla.org": the address is the last word
				cands := strings.fields(after, context.temp_allocator)
				if len(cands) >= 1 {
					last := strings.trim(cands[len(cands) - 1], ".,!?;\"'")
					if looks_like_url(last) {
						// nothing but small words may stand before it
						small := true
						for k in 0 ..< len(cands) - 1 do if !is_article(fg_fold(cands[k])) && fg_fold(cands[k]) != "sitio" && fg_fold(cands[k]) != "pagina" && fg_fold(cands[k]) != "site" && fg_fold(cands[k]) != "page" && fg_fold(cands[k]) != "de" && fg_fold(cands[k]) != "the" && fg_fold(cands[k]) != "web" do small = false
						if small do return Call{tool = "open_url", args = args1("url", last)}, true
					}
				}
			}
		}
	}
	// 2. a new space, a space to go to
	if n := lead(f, NEWSPACE_LEADS[:]); n > 0 && len(f) > n {
		name := strings.trim(join_words(o[n:]), " \"'")
		for pre in ([?]string{"called ", "named ", "llamado "}) do if strings.has_prefix(strings.to_lower(name, context.temp_allocator), pre) do name = strings.trim_space(name[len(pre):])
		// "nmaed Compras": the first word is a slip of "named" or "called", not part of the name
		if fw := fg_words(fg_fold(name)); len(fw) > 1 do for key in ([?]string{"called", "named", "llamado", "llamada"}) do if fw[0] != key && len(fw[0]) >= 4 && fg_one_slip(fw[0], key) do return
		if len(name) > 0 && len(name) <= 40 do return Call{tool = "new_space", args = args1("name", name)}, true
	}
	if n := lead(f, SPACE_LEADS[:]); n > 0 {
		// "<lead> [the|my|el] space [of|de] NAME", or "<lead> [the|my] NAME space"
		i := skip_articles(f, n)
		name := ""
		if i < len(f) && (f[i] == "space" || f[i] == "espacio") {
			i += 1
			if i < len(f) && (f[i] == "de" || f[i] == "of") do i += 1
			i = skip_articles(f, i)
			name = join_words(o[i:])
		} else if len(f) >= i + 2 && f[len(f) - 1] == "space" {
			name = join_words(o[i:len(f) - 1])
		}
		if len(name) > 0 {
			if _, how := resolve_space(w, name); how == .Found do return Call{tool = "switch_space", args = args1("space", name)}, true
		}
	}
	// 3. tabs
	if n := lead(f, CLOSE_LEADS[:]); n > 0 {
		i := skip_articles(f, n)
		if i < len(f) && (f[i] == "tab" || f[i] == "pestana") {
			i += 1
			if i < len(f) && (f[i] == "de" || f[i] == "of") do i += 1
			ref := join_words(o[skip_articles(f, i):])
			if len(ref) > 0 do if _, how, _ := resolve_tab(w, ref); how == .Found do return Call{tool = "finish_tab", args = args1("tab", ref)}, true
		} else if i < len(f) && is_article(f[n]) && len(f) >= i + 2 && (f[len(f) - 1] == "tab" || f[len(f) - 1] == "pestana") {
			ref := join_words(o[i:len(f) - 1])
			if len(ref) > 0 do if _, how, _ := resolve_tab(w, ref); how == .Found do return Call{tool = "finish_tab", args = args1("tab", ref)}, true
		}
		// this tab, the current one
		rest := f[n:]
		if len(rest) == 2 && (rest[0] == "this" || rest[0] == "the" && rest[1] == "current" || rest[0] == "esta" || rest[0] == "la" && rest[1] == "actual") && (rest[1] == "tab" || rest[1] == "page" || rest[1] == "pestana" || rest[1] == "pagina") do return Call{tool = "finish_tab"}, true
		if len(rest) == 3 && rest[0] == "the" && rest[1] == "current" && rest[2] == "tab" do return Call{tool = "finish_tab"}, true
		if len(rest) == 3 && rest[0] == "la" && rest[1] == "pestana" && rest[2] == "actual" do return Call{tool = "finish_tab"}, true
	}
	if n := lead(f, GOTAB_LEADS[:]); n > 0 {
		i := skip_articles(f, n)
		if i < len(f) && (f[i] == "tab" || f[i] == "pestana") {
			i += 1
			if i < len(f) && (f[i] == "de" || f[i] == "of") do i += 1
			ref := join_words(o[skip_articles(f, i):])
			if len(ref) > 0 do if _, how, _ := resolve_tab(w, ref); how == .Found do return Call{tool = "open_tab", args = args1("tab", ref)}, true
		} else if len(f) >= i + 2 && (f[len(f) - 1] == "tab" || f[len(f) - 1] == "pestana") && n >= 2 {
			ref := join_words(o[i:len(f) - 1])
			if len(ref) > 0 do if _, how, _ := resolve_tab(w, ref); how == .Found do return Call{tool = "open_tab", args = args1("tab", ref)}, true
		}
	}
	// 4. zoom, theme, shields: a word that names the thing and a word that says which way
	has :: proc(f: []string, ws: []string) -> bool {
		for x in f do for y in ws do if x == y do return true
		return false
	}
	// "bigger text", "agranda el texto": the words settle the way, and a word for the thing is enough
	if !has(f, {"zoom"}) && len(f) <= 6 && has(f, {"text", "texto", "letra", "font", "page", "pagina", "tamano", "size"}) {
		if d := fg_choice_hint("set_zoom", f); len(d) > 0 do return Call{tool = "set_zoom", args = args1("direction", d)}, true
	}
	if has(f, {"zoom"}) {
		in_, out_, reset := has(f, {"in", "up", "bigger", "larger", "increase", "aumenta", "sube", "acerca", "agranda", "aumentar"}), has(f, {"out", "down", "smaller", "decrease", "reduce", "baja", "aleja", "reducir", "disminuye"}), has(f, {"reset", "default", "normal", "restablece", "defecto", "100"})
		switch {
		case in_ && !out_ && !reset: return Call{tool = "set_zoom", args = args1("direction", "in")}, true
		case out_ && !in_ && !reset: return Call{tool = "set_zoom", args = args1("direction", "out")}, true
		case reset && !in_ && !out_: return Call{tool = "set_zoom", args = args1("direction", "reset")}, true
		}
		return
	}
	if has(f, {"mode", "theme", "modo", "tema", "iris", "interfaz"}) && !has(f, {"palette", "paleta", "colors", "colores"}) && len(f) <= 7 {
		if d := fg_choice_hint("set_theme", f); len(d) > 0 do return Call{tool = "set_theme", args = args1("mode", d)}, true
	}
	if has(f, {"shields", "shield", "escudos", "escudo"}) && len(f) <= 9 {
		off, on := has(f, {"off", "disable", "desactiva", "apaga", "apagados", "quita", "quitar", "stop", "disabled"}), has(f, {"on", "enable", "activa", "enciende", "encendidos", "activar", "enabled"})
		if off && !on do return Call{tool = "set_shields", args = args1("state", "off")}, true
		if on && !off do return Call{tool = "set_shields", args = args1("state", "on")}, true
		if has(f, {"back"}) && has(f, {"on"}) do return Call{tool = "set_shields", args = args1("state", "on")}, true
	}
	// 5. finding a word on the page: "find X on this page", "ctrl f X"
	if len(f) >= 3 && f[0] == "ctrl" && (f[1] == "f" || f[1] == "+f") {
		return Call{tool = "find_in_page", args = args1("text", strip_quotes(join_words(o[2:])))}, true
	}
	if n := lead(f, FIND_LEADS[:]); n > 0 && len(f) > n + 2 {
		for pe in PAGE_ENDS do if ends_with_words(f, pe) && len(f) > n + len(pe) {
			x := o[n:len(o) - len(pe)]
			xf := f[n:len(f) - len(pe)]
			// "the word", "la palabra"
			for len(xf) > 1 && (is_article(xf[0]) || xf[0] == "palabra" || xf[0] == "word" || xf[0] == "text" || xf[0] == "texto") {
				x, xf = x[1:], xf[1:]
			}
			if len(x) > 0 && len(x) <= 4 do return Call{tool = "find_in_page", args = args1("text", strip_quotes(join_words(x)))}, true
		}
	}
	// 6. YouTube: a word that says play, or the search says where
	if n := lead(f, PLAY_LEADS[:]); n > 0 && len(f) > n {
		q := strip_suffix_words(o, f, n, YT_ENDS[:])
		if len(q) > 0 do return Call{tool = "search_youtube", args = args1("query", q)}, true
	}
	// 7. a search
	if n := lead(f, SEARCH_LEADS[:]); n > 0 && len(f) > n {
		for ye in YT_ENDS do if ends_with_words(f, ye) {
			q := strip_suffix_words(o, f, n, YT_ENDS[:])
			if len(q) > 0 do return Call{tool = "search_youtube", args = args1("query", q)}, true
			return
		}
		for pe in PAGE_ENDS do if ends_with_words(f, pe) do return
		// a word one slip from "page", "pagina", "youtube" or "tab" ("págna"): the sentence is about
		// the page or the tab, and a typo must not turn it into a web search
		for x in f[n:] do for key in ([?]string{"pagina", "page", "youtube", "pestana", "tab"}) do if x != key && len(x) >= 4 && fg_one_slip(x, key) do return
		// "search" on its own is also a word of other sentences: only the plain search words
		q := join_words(o[n:])
		if len(q) > 0 do return Call{tool = "search_web", args = args1("query", q)}, true
	}
	// 8. what the person did before
	if lead(f, RECALL_LEADS[:]) > 0 do return Call{tool = "recall", args = args1("query", raw)}, true
	return
}

/// the sentence as written, without the polite words at either end
@(private="file") trim_filler_text :: proc(s0: string) -> string {
	s := s0
	for changed := true; changed; {
		changed = false
		for w in ([?]string{" please", " pls", " porfa", " por favor", " parce"}) {
			if len(s) > len(w) && strings.equal_fold(s[len(s) - len(w):], w) {
				s = strings.trim_right(s[:len(s) - len(w)], " ,.!?;")
				changed = true
			}
		}
		for w in ([?]string{"please ", "pls ", "porfa ", "parce ", "hey iris ", "iris "}) {
			if len(s) > len(w) && strings.equal_fold(s[:len(w)], w) {
				s = strings.trim_left(s[len(w):], " ,")
				changed = true
			}
		}
	}
	return s
}

@(private="file") strip_quotes :: proc(s: string) -> string {
	return strings.trim(strings.trim_space(s), "\"'`")
}

@(private="file") args1 :: proc(k, v: string) -> []Arg {
	a := make([]Arg, 1, context.temp_allocator)
	a[0] = {k, strings.clone(v, context.temp_allocator)}
	return a
}

/// the text after its first n words, as written
@(private="file") text_after_words :: proc(s: string, n: int) -> string {
	i, seen := 0, 0
	in_word := false
	for i < len(s) {
		c := s[i]
		sep := c == ' ' || c == '\t' || c == '\n'
		if !sep && !in_word do in_word = true
		if sep && in_word {
			in_word = false
			seen += 1
			if seen == n do return strings.trim_left_space(s[i:])
		}
		i += 1
	}
	return ""
}

/// the words from n on, without an ending that says where (on youtube)
@(private="file") strip_suffix_words :: proc(o, f: []string, n: int, ends: [][]string) -> string {
	end := len(o)
	for e in ends do if ends_with_words(f, e) do end = len(o) - len(e)
	if end <= n do return ""
	x := o[n:end]
	// "play lofi beats on youtube", "busca en youtube X": the leading "for" of "youtube for X"
	if len(x) > 1 && (fg_fold(x[0]) == "for" || fg_fold(x[0]) == "de") do x = x[1:]
	return join_words(x)
}

/// the words that start the next clause of a sentence: a verb of the rules
@(private="file") starts_clause :: proc(f: []string) -> bool {
	if len(f) == 0 do return false
	for set in ([?][][]string{OPEN_LEADS[:], SEARCH_LEADS[:], PLAY_LEADS[:], CLOSE_LEADS[:], GOTAB_LEADS[:], NEWSPACE_LEADS[:], SPACE_LEADS[:]}) do if lead(f, set) > 0 do return true
	for p in EXACT do if has_prefix_words(f, p.words) do return true
	if has_prefix_words(f, {"zoom"}) || has_prefix_words(f, {"mute"}) do return true
	return false
}

/// the clauses a sentence joins ("and then", "y luego", "then"), cut where the next one starts with a command
@(private="file") split_clauses :: proc(text: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	rest := text
	SEPS := [?]string{" and then ", " then ", " y luego ", " y despues ", " y después ", " luego ", ", then ", ", luego ", " and ", " y "}
	for len(rest) > 0 {
		best, bw := -1, 0
		for sp in SEPS {
			i := index_ascii_fold(rest, sp)
			if i > 0 && (best < 0 || i < best || i == best && len(sp) > bw) { best, bw = i, len(sp) }
		}
		if best < 0 {
			append(&out, rest)
			break
		}
		after := strings.trim_space(rest[best + bw:])
		_, af := fold_split(after)
		_, af = strip_fillers(af, af)
		// the part after the join must start a command; else the join is part of the words ("salt and pepper")
		if !starts_clause(af) {
			append(&out, rest)
			break
		}
		append(&out, strings.trim_space(rest[:best]))
		rest = after
	}
	return out[:]
}

/// the calls the rules are sure of for a whole sentence; false if any part is not theirs
fg_rules :: proc(w: ^World, text: string) -> (calls: []Call, ok: bool) {
	t := strings.trim_space(text)
	if len(t) == 0 || len(t) > 300 do return
	list := make([dynamic]Call, context.temp_allocator)
	for part in split_clauses(t) {
		c, got := rule_clause(w, part)
		if !got do return nil, false
		append(&list, c)
		if len(list) > MAX_CALLS do return nil, false
	}
	return list[:], len(list) > 0
}

/// which way a sentence says, from its words (folded, split): the value of a choice that the words settle,
/// or "" when they do not or disagree. One slip is forgiven in a word of five letters or more.
fg_choice_hint :: proc(tool: string, f: []string) -> string {
	// exact words first: "light" is one slip from "night", and it is "light"
	hit :: proc(f: []string, ws: []string, slip: bool) -> bool {
		for x in f do for y in ws do if x == y || slip && len(x) >= 5 && len(y) >= 5 && fg_one_slip(x, y) do return true
		return false
	}
	one :: proc(a, b, c: bool) -> int {
		n := int(a) + int(b) + int(c)
		if n != 1 do return -1
		if a do return 0
		if b do return 1
		return 2
	}
	pick :: proc(f: []string, groups: [3][]string, vals: [3]string) -> string {
		exact := one(hit(f, groups[0], false), hit(f, groups[1], false), hit(f, groups[2], false))
		if exact >= 0 do return vals[exact]
		// no word of the lists as written: a word one slip off one of them (a typo)
		any_exact := hit(f, groups[0], false) || hit(f, groups[1], false) || hit(f, groups[2], false)
		if any_exact do return "" // two groups disagree
		slipped := one(hit(f, groups[0], true), hit(f, groups[1], true), hit(f, groups[2], true))
		if slipped >= 0 do return vals[slipped]
		return ""
	}
	switch tool {
	case "set_zoom":
		return pick(f, {
			{"bigger", "larger", "enlarge", "magnify", "increase", "aumenta", "aumentar", "acerca", "acercar", "agranda", "agrandar", "amplia", "ampliar", "grande", "grandes"},
			{"smaller", "shrink", "decrease", "reduce", "reducir", "encoge", "encoger", "aleja", "alejar", "achica", "achicar", "disminuye", "disminuir", "pequeno", "pequena"},
			{"reset", "default", "normal", "restablece", "defecto", "predeterminado"},
		}, {"in", "out", "reset"})
	case "set_theme":
		return pick(f, {
			{"dark", "oscuro", "oscura", "night", "nocturno", "noche"},
			{"light", "claro", "clara", "day", "diurno", "bright"},
			{},
		}, {"dark", "light", ""})
	}
	return ""
}

/// the model's choice, where the sentence's own words settle it the other way: the words win (the model
/// wrote "out" for "bigger text"); where the words say nothing, the model's choice stays
fg_snap_choices :: proc(text: string, calls: []Call) -> []Call {
	f := fg_words(fg_fold(text))
	out := make([dynamic]Call, context.temp_allocator)
	for c in calls {
		nc := Call{tool = c.tool}
		args := make([dynamic]Arg, context.temp_allocator)
		hint := fg_choice_hint(c.tool, f)
		for a in c.args {
			v := a.val
			if len(hint) > 0 && (a.key == "direction" || a.key == "mode") do v = hint
			append(&args, Arg{key = a.key, val = v})
		}
		nc.args = args[:]
		append(&out, nc)
	}
	return out[:]
}

/// fg_rules, with the addresses written as Iris opens them (https:// in front of a bare host), the form
/// check_plan accepts; what the planner and the eval use
fg_rules_ready :: proc(w: ^World, text: string) -> (calls: []Call, ok: bool) {
	got, found := fg_rules(w, text)
	if !found do return nil, false
	out := make([dynamic]Call, context.temp_allocator)
	for c in got {
		nc := Call{tool = c.tool}
		args := make([dynamic]Arg, context.temp_allocator)
		for a in c.args {
			v := a.val
			if c.tool == "open_url" && a.key == "url" do v = normalize_url(v, context.temp_allocator)
			append(&args, Arg{key = a.key, val = v})
		}
		nc.args = args[:]
		append(&out, nc)
	}
	return out[:], true
}

// ---------------------------------------------------------------- tests

@(private="file") rules_world :: proc() -> World {
	tabs := make([]W_Tab, 3, context.temp_allocator)
	tabs[0] = {id = 1, title = "Odin Programming Language", host = "odin-lang.org", url = "https://odin-lang.org/", state = .Live, site = .Reference, current = true}
	tabs[1] = {id = 2, title = "lofi beats - YouTube", host = "youtube.com", url = "https://youtube.com/watch?v=1", state = .Resting, site = .Video}
	tabs[2] = {id = 3, title = "Receta de arepas - Cocina", host = "cocina.co", url = "https://cocina.co/arepas", state = .Resting}
	spaces := make([]W_Space, 3, context.temp_allocator)
	spaces[0], spaces[1], spaces[2] = {id = "", name = "Home"}, {id = "w", name = "Work"}, {id = "t", name = "Trabajo"}
	return World{tabs = tabs, spaces = spaces, cur_tab = 1, now = 1796133900}
}

@(private="file") show_calls :: proc(calls: []Call) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c, i in calls {
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, c.tool)
		for a in c.args {
			strings.write_string(&b, " ")
			strings.write_string(&b, a.key)
			strings.write_string(&b, "=")
			strings.write_string(&b, a.val)
		}
	}
	return strings.to_string(b)
}

@(test) test_fg_rules :: proc(t: ^testing.T) {
	w := rules_world()
	cases := [?]struct{ say, want: string }{
		{"go back", "go_back"},
		{"Atrás", "go_back"},
		{"please reload the page", "reload_page"},
		{"zoom in", "set_zoom direction=in"},
		{"aumenta el zoom", "set_zoom direction=in"},
		{"reset the zoom", "set_zoom direction=reset"},
		{"zoom out please", "set_zoom direction=out"},
		{"dark mode please", "set_theme mode=dark"},
		{"activa el modo oscuro", "set_theme mode=dark"},
		{"switch to light theme", "set_theme mode=light"},
		{"turn off shields for this site", "set_shields state=off"},
		{"activa los escudos", "set_shields state=on"},
		{"open example.org", "open_url url=example.org"},
		{"abre wikipedia.org", "open_url url=wikipedia.org"},
		{"abre el sitio de mozilla.org please", "open_url url=mozilla.org"},
		{"go to https://example.com/docs", "open_url url=https://example.com/docs"},
		{"search for rust borrow checker", "search_web query=rust borrow checker"},
		{"busca recetas de ajiaco", "search_web query=recetas de ajiaco"},
		{"play lofi hip hop", "search_youtube query=lofi hip hop"},
		{"busca guitarra en youtube", "search_youtube query=guitarra"},
		{"new space Trip", "new_space name=Trip"},
		{"crea un espacio llamado Familia", "new_space name=Familia"},
		{"switch to the Work space", "switch_space space=Work"},
		{"ve al espacio Trabajo", "switch_space space=Trabajo"},
		{"close the lofi tab", "finish_tab tab=lofi"},
		{"cierra la pestaña de arepas", "finish_tab tab=arepas"},
		{"close this tab", "finish_tab"},
		{"go back to the odin tab", "open_tab tab=odin"},
		{"find budget on this page", "find_in_page text=budget"},
		{"ctrl f deadline", "find_in_page text=deadline"},
		{"new private tab", "new_private_tab"},
		{"cierra todas las pestañas", "close_all_tabs"},
		{"open example.org and then close the lofi tab", "open_url url=example.org | finish_tab tab=lofi"},
		{"reload and zoom in", "reload_page | set_zoom direction=in"},
		{"what did I read yesterday", "recall query=what did I read yesterday"},
	}
	for c in cases {
		calls, ok := fg_rules(&w, c.say)
		got := ok ? show_calls(calls) : "(none)"
		testing.expectf(t, got == c.want, "%q: got %q, want %q", c.say, got, c.want)
	}
	// what the rules leave to the model
	for say in ([?]string{"tell me a joke", "the text is too small", "find a rust tutorial on youtube", "close the banana tab", "switch to the Study space", "my eyes hurt, make it dark", "salt and pepper recipes", "busca precio en la págna", "create a space nmaed Compras", "hola", "turn the volume up", "open", "search for"}) {
		calls, ok := fg_rules(&w, say)
		testing.expectf(t, !ok, "%q should be left to the model, got %s", say, show_calls(calls))
	}
}

/// the rules' open_url used to fail the checks (a bare host is not "an address Iris can open"), so every
/// "open github.com" fell through to the model; fg_rules_ready writes the address as it is opened
@(test) test_fg_rules_ready_passes_checks :: proc(t: ^testing.T) {
	w := rules_world()
	raw, ok := fg_rules(&w, "abre wikipedia.org")
	testing.expect(t, ok)
	v, _ := check_plan(&w, raw, "abre wikipedia.org")
	testing.expect(t, !v.ok, "the bare host fails the checks (the old behaviour)")
	calls, ok2 := fg_rules_ready(&w, "abre wikipedia.org")
	testing.expect(t, ok2 && len(calls) == 1)
	v2, _ := check_plan(&w, calls, "abre wikipedia.org")
	testing.expectf(t, v2.ok, "after: %s", v2.why)
	testing.expect(t, call_arg(calls[0], "url") == "https://wikipedia.org")
}

@(test) test_fg_choice_words :: proc(t: ^testing.T) {
	w := rules_world()
	cases := [?][2]string{
		{"bigger text", "set_zoom direction=in"},
		{"agranda el texto", "set_zoom direction=in"},
		{"smaller text", "set_zoom direction=out"},
		{"encoge el texto", "set_zoom direction=out"},
		{"pon iris claro", "set_theme mode=light"},
		{"usa el tema calro", "set_theme mode=light"},
		{"tema oscuro", "set_theme mode=dark"},
	}
	for c in cases {
		calls, ok := fg_rules(&w, c[0])
		testing.expectf(t, ok && show_calls(calls) == c[1], "%q: %v %s", c[0], ok, show_calls(calls))
	}
	// words that do not settle it are left alone (the model decides), and it is not a rule's to guess
	for text in ([?]string{"the text is too small", "make it light and dark", "pagina grande y pequena", "cambia el aspecto de iris", "I like the dark chocolate page"}) {
		calls, ok := fg_rules(&w, text)
		testing.expectf(t, !ok || len(calls) == 0 || calls[0].tool != "set_zoom" && calls[0].tool != "set_theme", "%q was answered: %s", text, show_calls(calls))
	}
	// the model wrote the wrong way: the words win
	got := fg_snap_choices("bigger text", []Call{{tool = "set_zoom", args = {{"direction", "out"}}}})
	testing.expect(t, call_arg(got[0], "direction") == "in")
	same := fg_snap_choices("the text is too small", []Call{{tool = "set_zoom", args = {{"direction", "in"}}}})
	testing.expect(t, call_arg(same[0], "direction") == "in")
}
