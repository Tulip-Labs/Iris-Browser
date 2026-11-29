// Iris's paper design: a parchment ground, navy ink, and ONE hue (the
// accent, a periwinkle by default) in pastel steps, all derived from that
// one colour. Solid fills and thin lines; no glass, no gradients. Changing
// the palette changes one colour (tokens_set_accent), and everything
// follows. The chat (chat.odin) draws only with these.
package iris

import "core:strings"

hex :: proc "contextless" (h: u32, a: f32 = 1) -> [4]f32 {
	return {f32((h >> 16) & 0xff) / 255, f32((h >> 8) & 0xff) / 255, f32(h & 0xff) / 255, a}
}

mix :: proc "contextless" (a, b: [4]f32, t: f32) -> [4]f32 {
	return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t}
}

Tokens :: struct {
	paper, rail, card:       [4]f32, // the ground, the side rail, a raised surface
	ink, ink2, ink3, line:   [4]f32, // text, quieter text, quietest, thin lines
	// the accent in steps: 50 the faintest tint ... 500 the colour ... 700 text on a tint
	a50, a100, a200, a300, a500, a700: [4]f32,
	coral:                   [4]f32, // a failure; the only other colour
}

tk: Tokens

/// the palettes: one accent each, named. The first is Iris's own.
Palette_Name :: enum u8 { Iris, Rose, Moss, Sky, Clay }

@(rodata) PALETTE_ACCENT := [Palette_Name]u32{
	.Iris = 0x8577DC,
	.Rose = 0xD9788F,
	.Moss = 0x7FA27A,
	.Sky = 0x6E9FD6,
	.Clay = 0xD58A66,
}

/// the accent in use (kept, so light and dark can be rebuilt on it)
accent_rgb: u32 = 0x8577DC
tokens_dark: bool

tokens_init :: proc(dark := false) {
	tokens_dark = dark
	if dark {
		tk.paper = hex(0x15162A)
		tk.rail = hex(0x1A1B31)
		tk.card = hex(0x212341)
		tk.ink = hex(0xEFEBF8)
		tk.ink2 = hex(0xAEB1CC)
		tk.ink3 = hex(0x73779A)
		tk.line = hex(0xFFFFFF, 0.11)
		tk.coral = hex(0xE98A80)
	} else {
		tk.paper = hex(0xF5F1E8)
		tk.rail = hex(0xEFEADF)
		tk.card = hex(0xFCFAF5)
		tk.ink = hex(0x1E2243)
		tk.ink2 = hex(0x5A5F80)
		tk.ink3 = hex(0x9A9DB4)
		tk.line = hex(0x1E2243, 0.13)
		tk.coral = hex(0xD9776D)
	}
	tokens_set_accent(accent_rgb)
}

/// the accent colour and its pastel steps (mixed with the paper)
tokens_set_accent :: proc(rgb: u32) {
	accent_rgb = rgb
	c := hex(rgb)
	k: [5]f32 = tokens_dark ? {0.55, 0.40, 0.26, 0.15, 0.07} : {0.52, 0.34, 0.20, 0.09, 0}
	tk.a500 = c
	tk.a300 = mix(tk.paper, c, k[0])
	tk.a200 = mix(tk.paper, c, k[1])
	tk.a100 = mix(tk.paper, c, k[2])
	tk.a50 = mix(tk.paper, c, k[3])
	tk.a700 = mix(c, tk.ink, 0.55)
}

tokens_palette :: proc(n: Palette_Name) {
	tokens_set_accent(PALETTE_ACCENT[n])
}

/// a palette by the name the user types or settings keep ("rose"); false if none
palette_by_name :: proc(name: string) -> (Palette_Name, bool) {
	for n in Palette_Name {
		if strings.equal_fold(name, PALETTE_NAMES[n]) do return n, true
	}
	return .Iris, false
}

@(rodata) PALETTE_NAMES := [Palette_Name]string{.Iris = "iris", .Rose = "rose", .Moss = "moss", .Sky = "sky", .Clay = "clay"}
