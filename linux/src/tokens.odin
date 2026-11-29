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
	edge:                    [4]f32, // the drawn outline of a card
	// the accent in steps: 50 the faintest tint ... 500 the colour ... 700 text on a tint
	a50, a100, a200, a300, a500, a700: [4]f32,
	coral:                   [4]f32, // a failure; the only other colour
}

tk: Tokens

/// the palettes, named for pigments: one colour each, and the paper, the ink
/// and every step are made from it (a palette is a different sheet of paper,
/// not a recolouring). The first is Iris's own.
Palette_Name :: enum u8 { Verdigris, Cyanotype, Madder, Ochre, Graphite }

@(rodata) PALETTE_ACCENT := [Palette_Name]u32{
	.Cyanotype = 0x2F6EA5,
	.Madder = 0xC0485A,
	.Verdigris = 0x2E8B7A,
	.Ochre = 0xB9822B,
	.Graphite = 0x4C5662,
}

/// the accent in use (kept, so light and dark can be rebuilt on it)
accent_rgb: u32 = 0x2E8B7A
tokens_dark: bool

tokens_init :: proc(dark := false) {
	tokens_dark = dark
	c := hex(accent_rgb)
	white := [4]f32{0.985, 0.985, 0.98, 1}
	black := [4]f32{0.03, 0.04, 0.06, 1}
	if dark {
		d := [4]f32{0.055, 0.068, 0.085, 1}
		tk.paper = mix(d, c, 0.10)
		tk.rail = mix(d, c, 0.06)
		tk.card = mix(d, c, 0.17)
		tk.ink = mix(white, c, 0.10)
		tk.ink2 = mix(tk.ink, tk.paper, 0.38)
		tk.ink3 = mix(tk.ink, tk.paper, 0.62)
		tk.line = {tk.ink.r, tk.ink.g, tk.ink.b, 0.14}
		tk.edge = mix(tk.ink, tk.paper, 0.55)
		tk.coral = hex(0xE98A80)
	} else {
		tk.paper = mix(white, c, 0.075)
		tk.rail = mix(white, c, 0.125)
		tk.card = mix(white, c, 0.02)
		tk.ink = mix(c, black, 0.80)
		tk.ink2 = mix(tk.ink, tk.paper, 0.36)
		tk.ink3 = mix(tk.ink, tk.paper, 0.60)
		tk.line = {tk.ink.r, tk.ink.g, tk.ink.b, 0.14}
		tk.edge = mix(tk.ink, tk.paper, 0.18)
		tk.coral = hex(0xC8584B)
	}
	k: [5]f32 = dark ? {0.55, 0.40, 0.26, 0.15, 0.07} : {0.50, 0.32, 0.18, 0.09, 0}
	tk.a500 = c
	tk.a300 = mix(tk.paper, c, k[0])
	tk.a200 = mix(tk.paper, c, k[1])
	tk.a100 = mix(tk.paper, c, k[2])
	tk.a50 = mix(tk.paper, c, k[3])
	tk.a700 = dark ? mix(c, tk.ink, 0.55) : mix(c, tk.ink, 0.50)
}

/// the accent colour (the paper and ink follow)
tokens_set_accent :: proc(rgb: u32) {
	accent_rgb = rgb
	tokens_init(tokens_dark)
}

tokens_palette :: proc(n: Palette_Name) {
	tokens_set_accent(PALETTE_ACCENT[n])
}

/// a palette by the name the user types or settings keep ("madder"); false if none
palette_by_name :: proc(name: string) -> (Palette_Name, bool) {
	for n in Palette_Name {
		if strings.equal_fold(name, PALETTE_NAMES[n]) do return n, true
	}
	return .Verdigris, false
}

@(rodata) PALETTE_NAMES := [Palette_Name]string{.Cyanotype = "cyanotype", .Madder = "madder", .Verdigris = "verdigris", .Ochre = "ochre", .Graphite = "graphite"}

/// the name to show: "Cyanotype"
palette_title :: proc(n: Palette_Name) -> string {
	t := PALETTE_NAMES[n]
	return strings.concatenate({strings.to_upper(t[:1], context.temp_allocator), t[1:]}, context.temp_allocator)
}
