// Iris's look: one sheet of grid paper with a colour wash, in light only. Each
// of the eight themes is a white that goes into one hue (the wash, drawn once
// into a texture: render.odin, paper_ensure), a faint tint for the grid of
// character cells that lies over it, a glass tint (white, translucent), a
// set of border characters, an accent and the pose of the goddess. All of
// ink, lines and the steps of the accent are made from those. The chat
// (chat.odin) draws only with these.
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
	paper_top, paper_bot:    [4]f32, // the wash's two ends: white, and the hue
	wash:                    [3][4]f32, // the wash in three stops (diagonal, top left to bottom right)
	grid:                    [4]f32, // the cell grid over it (alpha is its strength)
	ink, ink2, ink3, line:   [4]f32, // text, quieter text, quietest, thin lines
	edge:                    [4]f32, // the drawn outline of a card
	// the accent in steps: 50 the faintest tint ... 500 the colour ... 700 text on a tint
	a50, a100, a200, a300, a500, a700: [4]f32,
	coral:                   [4]f32, // a failure
	gold:                    [4]f32, // the sharp accent: a catch of light, a focus ring, work in progress
	deep:                    [4]f32, // the deepest step of the accent
}

tk: Tokens

/// the eight themes, light only, named for the colour of the wash
Palette_Name :: enum u8 { Dawn, Mist, Mint, Citrus, Lilac, Sand, Sky, Peach }

Theme_Def :: struct {
	name:   string,
	title:  string,
	accent: u32, // the colour of buttons and the lit text (dark enough for 4.5:1 on its tint)
	hue:    u32, // what the white of the wash goes into
	grid:   u32, // the cell grid's tint
	pose:   string, // the goddess's pose, by id (iris_art_stub.odin)
}

@(rodata) THEMES := [Palette_Name]Theme_Def{
	.Dawn = {"dawn", "Dawn", 0xB8304F, 0xFFB5C5, 0xD9667E, "standing"},
	.Mist = {"mist", "Mist", 0x2C68B0, 0xB4D2F4, 0x5E8FCB, "flying"},
	.Mint = {"mint", "Mint", 0x1B7F55, 0xB2EACA, 0x4FAF84, "kneeling-with-pitcher"},
	.Citrus = {"citrus", "Citrus", 0x8F6A00, 0xFFE57A, 0xC9A21D, "running"},
	.Lilac = {"lilac", "Lilac", 0x6F47B8, 0xD8C8F6, 0x9677D6, "seated"},
	.Sand = {"sand", "Sand", 0x6E5F4B, 0xE6DACA, 0xA8987F, "reaching"},
	.Sky = {"sky", "Sky", 0x0C7C9C, 0xB0E6F5, 0x4DB1CE, "arc"},
	.Peach = {"peach", "Peach", 0xC4561F, 0xFFCDA6, 0xE59468, "resting"},
}

/// the colours of the theme in use
accent_rgb: u32 = 0xB8304F
palette_cur: Palette_Name = .Dawn

/// the cream of the artwork: what is written on the red
ON_RED :: [4]f32{0.985, 0.95, 0.90, 1}

tokens_init :: proc() {
	d := THEMES[palette_cur]
	c, hue := hex(accent_rgb), hex(d.hue)
	white := [4]f32{1, 1, 1, 1}
	black := [4]f32{0.03, 0.04, 0.06, 1}
	// the sheet: white into the hue (a middle stop between, so the wash is soft)
	tk.wash = {white, mix(white, hue, 0.45), mix(white, hue, 0.95)}
	tk.paper_top, tk.paper_bot = tk.wash[0], tk.wash[2]
	tk.grid = {hex(d.grid).r, hex(d.grid).g, hex(d.grid).b, 0.20}
	// what the chrome sits on where it is a surface (the average of the wash)
	tk.paper = mix(white, hue, 0.30)
	tk.rail = mix(white, hue, 0.40)
	tk.card = mix(white, hue, 0.08)
	tk.ink = mix(c, black, 0.82)
	tk.ink2 = mix(tk.ink, tk.paper, 0.14)
	tk.ink3 = mix(tk.ink, tk.paper, 0.27) // the quietest text still reads (4.5:1 on the tab list and on a selected row: a test holds it)
	tk.line = {tk.ink.r, tk.ink.g, tk.ink.b, 0.14}
	tk.edge = mix(tk.ink, tk.paper, 0.30)
	tk.coral = hex(0xB23A2E)
	tk.a500 = c
	tk.a300 = mix(tk.paper, c, 0.50)
	tk.a200 = mix(tk.paper, c, 0.32)
	tk.a100 = mix(tk.paper, c, 0.18)
	tk.a50 = mix(tk.paper, c, 0.09)
	tk.a700 = mix(c, tk.ink, 0.45)
	tk.gold = hex(0xB07A12)
	tk.deep = mix(c, black, 0.45)
}

/// a theme by the name the user types or settings keep ("mist"); false if none
palette_by_name :: proc(name: string) -> (Palette_Name, bool) {
	for n in Palette_Name {
		if strings.equal_fold(name, THEMES[n].name) do return n, true
	}
	return .Dawn, false
}

/// the name to show: "Mist"
palette_title :: proc(n: Palette_Name) -> string { return THEMES[n].title }

/// the colours a space can have: eight steps of the palette itself (the
/// accent, the gold, the quiet ink, a rose and an ember made by blending, the
/// full ink, the coral, the quietest ink), so a space is never a colour the palette does not have. A space
/// keeps one of PALETTE's strings (engine.odin) as its slot.
space_colors :: proc() -> [8][4]f32 {
	return {tk.a500, tk.gold, tk.ink2, mix(tk.a500, tk.paper, 0.5), mix(tk.a500, tk.gold, 0.5), tk.ink, tk.coral, tk.ink3}
}

/// a space's colour, from the slot it was stored with
space_color :: proc(slot: string) -> [4]f32 {
	if slot == "#636366" do return tk.ink3 // the private space
	p := PALETTE
	for s, i in p do if s == slot do return space_colors()[i]
	return tk.a500
}
