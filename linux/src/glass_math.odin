// The numbers of Iris's glass, with no window and no GL in them: what each
// theme's glass looks like (tint, blur, border), WCAG contrast, and how much
// a pane's tint must be raised for its text to stay readable over what is
// behind it. Flat and square: a pane is a rectangle of cells, a one cell
// border of characters, and no rounded corner anywhere. The drawing is in
// glass.odin and render.odin; this file is tested on its own.
package iris

import "core:math"
import "core:testing"

/// glass = off: a flat translucent tint, no blur. low (the default): the page
/// blurred at a quarter of its size, refreshed at most 10 times a second.
/// full: three levels of dual Kawase, refreshed with every page frame.
Glass_Mode :: enum u8 { Off, Low, Full }

GLASS_MODE_NAMES := [Glass_Mode]string{.Off = "off", .Low = "low", .Full = "full"}

glass_mode_by_name :: proc(s: string) -> Glass_Mode {
	for n in Glass_Mode do if GLASS_MODE_NAMES[n] == s do return n
	return .Low
}

/// the characters of a one cell border: square corners only
Border_Set :: struct {
	tl, tr, bl, br, h, v: string,
}

Border_Kind :: enum u8 { Single, Double, Heavy, Plus, Dots, Dash }

@(rodata) BORDERS := [Border_Kind]Border_Set{
	.Single = {"┌", "┐", "└", "┘", "─", "│"},
	.Double = {"╔", "╗", "╚", "╝", "═", "║"},
	.Heavy = {"┏", "┓", "┗", "┛", "━", "┃"},
	.Plus = {"+", "+", "+", "+", "-", "|"},
	.Dots = {"·", "·", "·", "·", "·", "·"},
	.Dash = {"┌", "┐", "└", "┘", "┄", "┆"},
}

/// how one theme's glass looks
Glass_Look :: struct {
	/// the tint's opacity before readability raises it (0..1)
	alpha:      f32,
	/// how far the tint is pulled from the paper towards the accent (0..1)
	accent_mix: f32,
	/// the blur's reach: 0.6 tight .. 1.6 wide (the Kawase offset)
	blur:       f32,
	border:     Border_Kind,
	/// the one cell high highlight on the top edge (0..1)
	shine:      f32,
}

@(rodata) GLASS_LOOK := [Palette_Name]Glass_Look{
	.Dawn = {alpha = 0.55, accent_mix = 0.06, blur = 1.0, border = .Single, shine = 0.34},
	.Mist = {alpha = 0.52, accent_mix = 0.08, blur = 1.2, border = .Dash, shine = 0.34},
	.Mint = {alpha = 0.55, accent_mix = 0.08, blur = 1.1, border = .Plus, shine = 0.32},
	.Citrus = {alpha = 0.58, accent_mix = 0.06, blur = 1.0, border = .Heavy, shine = 0.30},
	.Lilac = {alpha = 0.54, accent_mix = 0.08, blur = 1.3, border = .Double, shine = 0.34},
	.Sand = {alpha = 0.60, accent_mix = 0.05, blur = 0.9, border = .Dots, shine = 0.28},
	.Sky = {alpha = 0.50, accent_mix = 0.08, blur = 1.4, border = .Single, shine = 0.36},
	.Peach = {alpha = 0.56, accent_mix = 0.07, blur = 1.1, border = .Dash, shine = 0.32},
}

// ---------------------------------------------------------------- contrast (WCAG 2)

/// the contrast a text must have against its ground: WCAG AA for body text
WCAG_AA :: f32(4.5)

@(private="file") lin :: proc(c: f32) -> f32 {
	if c <= 0.04045 do return c / 12.92
	return math.pow((c + 0.055) / 1.055, 2.4)
}

/// the relative luminance of an sRGB colour (0 black .. 1 white)
rel_lum :: proc(c: [3]f32) -> f32 {
	return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
}

/// the contrast ratio of two relative luminances, 1 .. 21
contrast_of :: proc(a, b: f32) -> f32 {
	hi, lo := max(a, b), min(a, b)
	return (hi + 0.05) / (lo + 0.05)
}

contrast_rgb :: proc(a, b: [3]f32) -> f32 { return contrast_of(rel_lum(a), rel_lum(b)) }

/// the opacity a glass tint needs for text of colour ink to reach WCAG AA over
/// everything between the backdrop's darkest and lightest pixel, composited
/// the way the GPU does it (in sRGB, straight): the base opacity when it
/// already does; false when even a nearly opaque tint cannot (the theme's own
/// ink and paper do not have the contrast).
glass_alpha_for :: proc(ink, tint, dark_px, light_px: [3]f32, base: f32, target := WCAG_AA) -> (alpha: f32, ok: bool) {
	a := clamp(base, 0, 0.97)
	for {
		worst := f32(1000)
		for px in ([2][3]f32{dark_px, light_px}) {
			c := px * (1 - a) + tint * a
			worst = min(worst, contrast_rgb(ink, c))
		}
		if worst >= target do return a, true
		if a >= 0.97 do return a, false
		a = min(a + 0.01, 0.97)
	}
}

/// the tint of a theme's glass (no opacity yet): white, with a breath of the theme's hue
glass_tint_rgb :: proc(look: Glass_Look) -> [3]f32 {
	p := mix([4]f32{1, 1, 1, 1}, tk.wash[2], look.accent_mix * 2.2)
	return {p.r, p.g, p.b}
}

/// the opacity of a flat glass (no blur: whatever is behind may be anything, so
/// black and white are the extremes) that keeps ink readable
glass_flat_alpha :: proc(n: Palette_Name) -> (alpha: f32, ok: bool) {
	look := GLASS_LOOK[n]
	ink := [3]f32{tk.ink.r, tk.ink.g, tk.ink.b}
	return glass_alpha_for(ink, glass_tint_rgb(look), {0, 0, 0}, {1, 1, 1}, max(look.alpha, 0.86))
}

/// the darkest and the lightest colour in a block of RGBA bytes (what a pane's
/// text may sit on), by luminance; ok false for no pixels
pixel_extremes :: proc(px: []u8) -> (dark, light: [3]f32, ok: bool) {
	lo, hi := f32(2), f32(-1)
	for i := 0; i + 3 < len(px); i += 4 {
		c := [3]f32{f32(px[i]) / 255, f32(px[i + 1]) / 255, f32(px[i + 2]) / 255}
		l := rel_lum(c)
		if l < lo do lo, dark = l, c
		if l > hi do hi, light = l, c
		ok = true
	}
	return
}

// ---------------------------------------------------------------- tests

@(test) test_pixel_extremes :: proc(t: ^testing.T) {
	px := []u8{10, 10, 10, 255, 250, 240, 230, 255, 128, 128, 128, 255}
	d, l, ok := pixel_extremes(px)
	testing.expect(t, ok, "pixels were read")
	testing.expect_value(t, d, [3]f32{10.0 / 255, 10.0 / 255, 10.0 / 255})
	testing.expect_value(t, l, [3]f32{250.0 / 255, 240.0 / 255, 230.0 / 255})
	_, _, ok = pixel_extremes(nil)
	testing.expect(t, !ok, "no pixels, no answer")
}

@(test) test_wcag_contrast :: proc(t: ^testing.T) {
	testing.expect(t, abs(contrast_rgb({0, 0, 0}, {1, 1, 1}) - 21) < 0.01, "black on white is 21:1")
	testing.expect(t, abs(contrast_rgb({0.5, 0.5, 0.5}, {0.5, 0.5, 0.5}) - 1) < 0.001, "a colour on itself is 1:1")
	// WCAG's own example: #767676 on white is 4.54:1
	g := f32(0x76) / 255
	c := contrast_rgb({g, g, g}, {1, 1, 1})
	testing.expect(t, c > 4.5 && c < 4.6, "#767676 on white is about 4.54:1")
	testing.expect(t, rel_lum({1, 1, 1}) > 0.999 && rel_lum({0, 0, 0}) == 0, "luminance runs 0..1")
}

@(test) test_glass_alpha_solver :: proc(t: ^testing.T) {
	ink := [3]f32{0.1, 0.1, 0.12}
	tint := [3]f32{0.97, 0.97, 0.98}
	// over a ground as light as the tint the base opacity already reads
	a, ok := glass_alpha_for(ink, tint, {0.97, 0.97, 0.98}, {1, 1, 1}, 0.5)
	testing.expect(t, ok && a == 0.5, "a light backdrop under dark ink needs no more tint")
	// over black, a half tint is not enough for dark ink: the tint is raised, and then it reads
	a, ok = glass_alpha_for(ink, tint, {0, 0, 0}, {1, 1, 1}, 0.5)
	testing.expect(t, ok && a > 0.5, "a black backdrop raises the tint")
	for px in ([2][3]f32{{0, 0, 0}, {1, 1, 1}}) {
		comp := px * (1 - a) + tint * a
		testing.expectf(t, contrast_rgb(ink, comp) >= WCAG_AA, "text over %v at alpha %v has %v:1", px, a, contrast_rgb(ink, comp))
	}
	// ink the same as the tint can never read
	_, ok = glass_alpha_for(tint, tint, {0, 0, 0}, {1, 1, 1}, 0.5)
	testing.expect(t, !ok, "ink the colour of its ground cannot reach 4.5:1")
	// a base above the cap is kept under it
	a, _ = glass_alpha_for(ink, tint, {1, 1, 1}, {1, 1, 1}, 2)
	testing.expect(t, a <= 0.97, "opacity never reaches 1 (it stays glass)")
}

@(test) test_every_theme_reads_on_glass :: proc(t: ^testing.T) {
	saved_pal := palette_cur
	saved_acc := accent_rgb
	defer {
		palette_cur = saved_pal
		accent_rgb = saved_acc
		tokens_init()
	}
	themes := 0
	for n in Palette_Name {
		palette_cur = n
		accent_rgb = THEMES[n].accent
		tokens_init()
		themes += 1
		ink := [3]f32{tk.ink.r, tk.ink.g, tk.ink.b}
		ink2 := [3]f32{tk.ink2.r, tk.ink2.g, tk.ink2.b}
		paper := [3]f32{tk.paper.r, tk.paper.g, tk.paper.b}
		a700 := [3]f32{tk.a700.r, tk.a700.g, tk.a700.b}
		a100 := [3]f32{tk.a100.r, tk.a100.g, tk.a100.b}
		// the theme's own ink on its own paper, and on the wash's ends
		testing.expectf(t, contrast_rgb(ink, paper) >= 7, "%v: ink on paper is %v:1", n, contrast_rgb(ink, paper))
		for w in tk.wash do testing.expectf(t, contrast_rgb(ink, {w.r, w.g, w.b}) >= 7, "%v: ink on the wash is %v:1", n, contrast_rgb(ink, {w.r, w.g, w.b}))
		testing.expectf(t, contrast_rgb(ink2, paper) >= WCAG_AA, "%v: quieter ink on paper is %v:1", n, contrast_rgb(ink2, paper))
		// the lit text (a selected row's name, a button) on its tint
		testing.expectf(t, contrast_rgb(a700, a100) >= WCAG_AA, "%v: the accent's text on its tint is %v:1", n, contrast_rgb(a700, a100))
		// glass with no blur, over anything from black to white
		a, ok := glass_flat_alpha(n)
		testing.expectf(t, ok && a <= 0.97, "%v: flat glass cannot be made readable (alpha %v)", n, a)
		// glass over the lightest and the darkest of a busy page
		look := GLASS_LOOK[n]
		a2, ok2 := glass_alpha_for(ink, glass_tint_rgb(look), {0.02, 0.02, 0.03}, {0.98, 0.97, 0.9}, look.alpha)
		testing.expectf(t, ok2, "%v: blurred glass cannot be made readable (alpha %v)", n, a2)
		testing.expect(t, look.blur >= 0.5 && look.blur <= 2, "a blur reach in range")
		// the grid is a whisper: strong enough to see, too faint to compete with text
		testing.expect(t, tk.grid.a >= 0.1 && tk.grid.a <= 0.3, "the grid's strength is a whisper")
	}
	testing.expect_value(t, len(Palette_Name), 8)
	testing.expect_value(t, themes, 8)
}

@(test) test_borders_are_square :: proc(t: ^testing.T) {
	for set, k in BORDERS {
		for s in ([6]string{set.tl, set.tr, set.bl, set.br, set.h, set.v}) {
			testing.expectf(t, len(s) > 0, "%v has an empty border piece", k)
			// no rounded corner (U+256D to U+2570)
			testing.expectf(t, s != "╭" && s != "╮" && s != "╯" && s != "╰", "%v has a rounded corner", k)
		}
	}
}

/// the opacity of the tint of a pane that stands beside the page (the tab list): over
/// the plain paper, so the ground is only the wash's own stops, and no blur or page
/// can be behind it. `ink` is the quietest text the pane carries.
beside_alpha :: proc(look: Glass_Look, ink: [3]f32) -> (alpha: f32, ok: bool) {
	w0 := [3]f32{tk.wash[0].r, tk.wash[0].g, tk.wash[0].b}
	w2 := [3]f32{tk.wash[2].r, tk.wash[2].g, tk.wash[2].b}
	return glass_alpha_for(ink, glass_tint_rgb(look), w2, w0, look.alpha)
}

/// the invariant: every text colour the tab list uses reaches WCAG AA (4.5:1) on
/// the pane's tint over every stop of the wash, in every theme
@(test) test_sidebar_text_reads_on_every_theme :: proc(t: ^testing.T) {
	saved_pal := palette_cur
	saved_acc := accent_rgb
	defer {
		palette_cur = saved_pal
		accent_rgb = saved_acc
		tokens_init()
	}
	rgb :: proc(c: [4]f32) -> [3]f32 { return {c.r, c.g, c.b} }
	for n in Palette_Name {
		palette_cur = n
		accent_rgb = THEMES[n].accent
		tokens_init()
		look := GLASS_LOOK[n]
		a, ok := beside_alpha(look, rgb(tk.ink3))
		testing.expectf(t, ok, "%v: the quietest text cannot be made readable on the tab list (alpha %v)", n, a)
		tint := glass_tint_rgb(look)
		texts := [?]struct { name: string, c: [3]f32 }{
			{"ink", rgb(tk.ink)}, {"ink2", rgb(tk.ink2)}, {"ink3", rgb(tk.ink3)},
			{"a700", rgb(tk.a700)}, {"coral", rgb(tk.coral)},
		}
		for w in tk.wash {
			ground := rgb(w) * (1 - a) + tint * a
			for x in texts {
				testing.expectf(t, contrast_rgb(x.c, ground) >= WCAG_AA, "%v: %v on the tab list over the wash is %v:1 (needs 4.5)", n, x.name, contrast_rgb(x.c, ground))
			}
		}
		// the selected row: its text on the accent's tint
		testing.expectf(t, contrast_rgb(rgb(tk.ink), rgb(tk.a100)) >= WCAG_AA, "%v: ink on the selected row is %v:1", n, contrast_rgb(rgb(tk.ink), rgb(tk.a100)))
		testing.expectf(t, contrast_rgb(rgb(tk.ink3), rgb(tk.a100)) >= WCAG_AA, "%v: quiet ink on the selected row is %v:1", n, contrast_rgb(rgb(tk.ink3), rgb(tk.a100)))
	}
}
