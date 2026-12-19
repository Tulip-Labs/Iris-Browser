// Iris's look: monochrome and light (tokens_gen.odin, made from
// design/tokens.edn), with one accent the user picks.
package iris

Theme :: struct {
	dark:          bool, // Iris is light only; the renderer still asks
	reduce_motion: bool,
}

theme: Theme

/// the window is translucent where the desktop blurs what is behind it (mica)
mica :: proc() -> bool { return app.win.blur != nil }

window_color :: proc() -> [4]f32 {
	c := TOKENS.window
	if mica() do c.a = TOKENS.window_alpha
	return c
}

card_color :: proc() -> [4]f32 {
	c := TOKENS.card
	if mica() do c.a = TOKENS.card_alpha
	return c
}

ink :: proc(level: int) -> [4]f32 {
	switch level {
	case 0: return TOKENS.strong
	case 1: return TOKENS.normal
	case 2: return TOKENS.soft
	}
	return TOKENS.faint
}

/// a soft shadow under a raised surface
shadow :: proc(x, y, w, h, r: f32, depth: f32 = 1) {
	draw_fill(x, y + 2 * depth, w, h, r, {0, 0, 0, 0.06 * depth}, soft = 10 * depth)
	draw_fill(x, y + 0.5, w, h, r, {0, 0, 0, 0.05}, soft = 1.5)
}

/// a hairline around a rounded rectangle
outline :: proc(x, y, w, h, r: f32, c: [4]f32) {
	draw_fill(x, y, w, h, r, c)
}

/// a rounded card with a hairline and, raised, a shadow
card :: proc(x, y, w, h, r: f32, fill: [4]f32, raised := false) {
	if raised do shadow(x, y, w, h, r)
	draw_fill(x - 0.5, y - 0.5, w + 1, h + 1, r + 0.5, with_alpha(TOKENS.line, 0.9))
	draw_fill(x, y, w, h, r, fill)
}
