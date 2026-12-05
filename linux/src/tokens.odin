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
	paper_top, paper_bot:    [4]f32, // the ground is a slow gradient (a flat paper has both the same)
	ink, ink2, ink3, line:   [4]f32, // text, quieter text, quietest, thin lines
	edge:                    [4]f32, // the drawn outline of a card
	// the accent in steps: 50 the faintest tint ... 500 the colour ... 700 text on a tint
	a50, a100, a200, a300, a500, a700: [4]f32,
	coral:                   [4]f32, // a failure
	gold:                    [4]f32, // the sharp accent: a catch of light, a focus ring, work in progress
	deep:                    [4]f32, // the deepest step of the accent (the maroon of Velvet Night)
}

tk: Tokens

/// the palettes, named for pigments: one colour each, and the paper, the ink
/// and every step are made from it (a palette is a different sheet of paper,
/// not a recolouring). The first is Iris's own.
Palette_Name :: enum u8 { Sanguine, Mulberry, Velvet, Verdigris, Cyanotype, Madder, Ochre, Graphite, Frost, Dusk, Ink }

@(rodata) PALETTE_ACCENT := [Palette_Name]u32{
	.Sanguine = 0x9A0A20,
	.Mulberry = 0xB03C37,
	.Velvet = 0xDC143C,
	.Cyanotype = 0x2F6EA5,
	.Madder = 0xC0485A,
	.Verdigris = 0x2E8B7A,
	.Ochre = 0xB9822B,
	.Graphite = 0x4C5662,
	.Frost = 0x2B6CB0,
	.Dusk = 0xE0795A,
	.Ink = 0x38BDF8,
}

/// the accent in use (kept, so light and dark can be rebuilt on it)
accent_rgb: u32 = 0x9A0A20
tokens_dark: bool
palette_cur: Palette_Name = .Sanguine

/// Crimson & Velvet Night: charcoal #1A1A1A for the ground, maroon #800020 for
/// depth, crimson #DC143C for the accent and gold #FFD700 for the sharp
/// edge. A night palette: it is always dark.
tokens_velvet :: proc() {
	charcoal, maroon, crimson, gold := hex(0x1A1A1A), hex(0x800020), hex(0xDC143C), hex(0xFFD700)
	warm := hex(0xF4ECE6)
	tk.paper = charcoal
	tk.rail = mix(charcoal, maroon, 0.20)
	tk.card = mix(charcoal, warm, 0.075)
	tk.ink = warm
	tk.ink2 = mix(warm, charcoal, 0.34)
	tk.ink3 = mix(warm, charcoal, 0.58)
	tk.line = {warm.r, warm.g, warm.b, 0.13}
	tk.edge = mix(warm, charcoal, 0.50)
	tk.a500 = crimson
	tk.a300 = mix(charcoal, maroon, 0.80)
	tk.a200 = mix(charcoal, maroon, 0.52)
	tk.a100 = mix(charcoal, maroon, 0.34)
	tk.a50 = mix(charcoal, maroon, 0.18)
	tk.a700 = mix(crimson, warm, 0.52)
	tk.coral = hex(0xFF8A5C)
	tk.gold = gold
	tk.deep = maroon
}

/// Mulberry: the plum-to-black ground, brick red and cream of the reference
/// (sampled from it: #4A272D at the top, #1D1115 at the foot, #B03C37 for the
/// red), with copper from the skin tones for the sharp accent. A night palette.
tokens_mulberry :: proc() {
	cream := hex(0xF1E6DF)
	tk.paper_top, tk.paper_bot = hex(0x4A272D), hex(0x1D1115)
	tk.paper = hex(0x331A1F)
	tk.rail = hex(0x26131A)
	tk.card = hex(0x3C2026)
	tk.ink = cream
	tk.ink2 = mix(cream, tk.paper, 0.32)
	tk.ink3 = mix(cream, tk.paper, 0.56)
	tk.line = {cream.r, cream.g, cream.b, 0.13}
	tk.edge = {cream.r, cream.g, cream.b, 0.30}
	tk.a500 = hex(0xB03C37)
	tk.a300 = hex(0x7A2E2F)
	tk.a200 = hex(0x5E2A2E)
	tk.a100 = hex(0x4B2328)
	tk.a50 = hex(0x3A1E24)
	tk.a700 = hex(0xEE9585)
	tk.coral = hex(0xFFA07A)
	tk.gold = hex(0xD9935F)
	tk.deep = hex(0x7A1F26)
}

/// Sanguine, Iris's own: the two engravings she is drawn in. By day red ink on
/// cream paper (the red of the light artwork); by night black, crimson and
/// gold (the dark artwork). The ground is the paper itself, a very slow gradient.
tokens_sanguine :: proc(dark: bool) {
	if dark {
		tk.paper_top, tk.paper_bot = hex(0x140809), hex(0x0B0405)
		tk.paper = hex(0x110607)
		tk.rail = hex(0x0F0708)
		tk.card = hex(0x1D0D0F)
		tk.ink = hex(0xF1D4C4)
		tk.ink2 = mix(tk.ink, tk.paper, 0.30)
		tk.ink3 = mix(tk.ink, tk.paper, 0.52)
		tk.line = {tk.ink.r, tk.ink.g, tk.ink.b, 0.12}
		tk.edge = {tk.ink.r, tk.ink.g, tk.ink.b, 0.28}
		tk.a500 = hex(0xC4141F)
		tk.a700 = hex(0xF07A6A)
		tk.a50, tk.a100, tk.a200, tk.a300 = hex(0x1C0A0C), hex(0x2B0B0F), hex(0x3D0D13), hex(0x680611)
		tk.coral = hex(0xFF9A62)
		tk.gold = hex(0xD8AA6C)
		tk.deep = hex(0x680611)
		return
	}
	tk.paper_top, tk.paper_bot = hex(0xFBF5EA), hex(0xF6EEE0)
	tk.paper = hex(0xF8F3E8)
	tk.rail = hex(0xF1E8DA)
	tk.card = hex(0xFFFBF3)
	tk.ink = hex(0x3B0409)
	tk.ink2 = mix(tk.ink, tk.paper, 0.30)
	tk.ink3 = mix(tk.ink, tk.paper, 0.46)
	tk.line = {tk.ink.r, tk.ink.g, tk.ink.b, 0.14}
	tk.edge = {tk.ink.r, tk.ink.g, tk.ink.b, 0.38}
	tk.a500 = hex(0x9A0A20)
	tk.a700 = hex(0x86081B)
	tk.a300, tk.a200, tk.a100, tk.a50 = mix(tk.paper, tk.a500, 0.30), mix(tk.paper, tk.a500, 0.20), mix(tk.paper, tk.a500, 0.12), mix(tk.paper, tk.a500, 0.07)
	tk.coral = hex(0xC4452F)
	tk.gold = hex(0xA9761F)
	tk.deep = hex(0x5C000C)
}

/// Dusk: indigo going to plum with a low orange sun for the accent. A night
/// palette made for glass: the ground is a deep blue the page shows through.
tokens_dusk :: proc() {
	cream := hex(0xF3E9E4)
	tk.paper_top, tk.paper_bot = hex(0x1B1A3A), hex(0x2A1B3D)
	tk.paper = hex(0x201C3C)
	tk.rail = hex(0x1A1733)
	tk.card = hex(0x2A2549)
	tk.ink = cream
	tk.ink2 = mix(cream, tk.paper, 0.26)
	tk.ink3 = mix(cream, tk.paper, 0.50)
	tk.line = {cream.r, cream.g, cream.b, 0.14}
	tk.edge = {cream.r, cream.g, cream.b, 0.34}
	tk.a500 = hex(0xE0795A)
	tk.a300 = hex(0x8A4A4F)
	tk.a200 = hex(0x6A3F52)
	tk.a100 = hex(0x4A3560)
	tk.a50 = hex(0x35294F)
	tk.a700 = hex(0xFFB199)
	tk.coral = hex(0xFF9E80)
	tk.gold = hex(0xF2B866)
	tk.deep = hex(0x5A2E4F)
}

/// Ink: near black with white ink and one cold cyan. A night palette: glass
/// over a page is a smoked pane.
tokens_ink :: proc() {
	white := hex(0xF4F6F8)
	tk.paper_top, tk.paper_bot = hex(0x0B0D10), hex(0x07080A)
	tk.paper = hex(0x0A0C0F)
	tk.rail = hex(0x090B0D)
	tk.card = hex(0x14181D)
	tk.ink = white
	tk.ink2 = mix(white, tk.paper, 0.24)
	tk.ink3 = mix(white, tk.paper, 0.48)
	tk.line = {white.r, white.g, white.b, 0.12}
	tk.edge = {white.r, white.g, white.b, 0.34}
	tk.a500 = hex(0x38BDF8)
	tk.a300 = hex(0x1E5F7E)
	tk.a200 = hex(0x174B63)
	tk.a100 = hex(0x113A4D)
	tk.a50 = hex(0x0E2A38)
	tk.a700 = hex(0x8FD8FB)
	tk.coral = hex(0xFF8F7A)
	tk.gold = hex(0xE5C07B)
	tk.deep = hex(0x0F4C6B)
}

/// the cream of the artwork: what is written on the red
ON_RED :: [4]f32{0.985, 0.95, 0.90, 1}

tokens_init :: proc(dark := false) {
	if palette_cur == .Sanguine {
		tokens_dark = dark
		tokens_sanguine(dark)
		return
	}
	if palette_cur == .Mulberry {
		tokens_dark = true
		tokens_mulberry()
		return
	}
	if palette_cur == .Dusk {
		tokens_dark = true
		tokens_dusk()
		return
	}
	if palette_cur == .Ink {
		tokens_dark = true
		tokens_ink()
		return
	}
	if palette_cur == .Velvet {
		tokens_dark = true
		tokens_velvet()
		tk.paper_top, tk.paper_bot = tk.paper, tk.paper
		return
	}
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
	tk.gold = dark ? hex(0xE8B84F) : hex(0xD9A441)
	tk.deep = mix(c, black, 0.45)
	tk.paper_top, tk.paper_bot = tk.paper, tk.paper
}

/// the accent colour (the paper and ink follow)
tokens_set_accent :: proc(rgb: u32) {
	accent_rgb = rgb
	tokens_init(tokens_dark)
}

tokens_palette :: proc(n: Palette_Name) {
	palette_cur = n
	tokens_set_accent(PALETTE_ACCENT[n])
}

/// a palette by the name the user types or settings keep ("madder"); false if none
palette_by_name :: proc(name: string) -> (Palette_Name, bool) {
	for n in Palette_Name {
		if strings.equal_fold(name, PALETTE_NAMES[n]) do return n, true
	}
	return .Sanguine, false
}

@(rodata) PALETTE_NAMES := [Palette_Name]string{.Sanguine = "sanguine", .Mulberry = "mulberry", .Velvet = "velvet", .Cyanotype = "cyanotype", .Madder = "madder", .Verdigris = "verdigris", .Ochre = "ochre", .Graphite = "graphite", .Frost = "frost", .Dusk = "dusk", .Ink = "ink"}

/// the name to show: "Cyanotype"
palette_title :: proc(n: Palette_Name) -> string {
	if n == .Sanguine do return "Sanguine"
	if n == .Mulberry do return "Mulberry"
	if n == .Velvet do return "Velvet Night"
	t := PALETTE_NAMES[n]
	return strings.concatenate({strings.to_upper(t[:1], context.temp_allocator), t[1:]}, context.temp_allocator)
}

/// the colours a space can have: eight steps of the palette itself (the
/// accent, the gold, the quiet ink, a rose and an ember made by blending, the
/// full ink, the coral, the quietest ink), so a space is never a colour the palette does not have. A space
/// keeps one of PALETTE's strings (engine.odin) as its slot.
space_colors :: proc() -> [8][4]f32 {
	return {tk.a500, tk.gold, tk.ink2, (tokens_dark ? tk.a700 : mix(tk.a500, tk.paper, 0.5)), mix(tk.a500, tk.gold, 0.5), tk.ink, tk.coral, tk.ink3}
}

/// a space's colour, from the slot it was stored with
space_color :: proc(slot: string) -> [4]f32 {
	if slot == "#636366" do return tk.ink3 // the private space
	p := PALETTE
	for s, i in p do if s == slot do return space_colors()[i]
	return tk.a500
}
