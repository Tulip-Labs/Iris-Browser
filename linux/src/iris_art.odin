// Iris, the goddess, drawn in characters (the drawing half; the grid is
// iris_art_grid.odin). iris_art_draw puts a pose into a rect: the figure is as
// big as fits, with as many characters as the area asks for (more in a larger
// one, fewer in a small one, the aspect always the figure's), in the colours
// of the theme. Shaping is cached too, per pose, grid, size and colours, so
// a frame that draws her again only draws the glyphs it has: at rest, when
// nothing asks for a frame, it costs nothing. The UI asks for her with
// iris_art_pose and iris_art_colours: the theme's, from IRIS_THEMES in the grid
// file (one table of poses and tints, by theme name).
package iris

import "core:math"
import "core:testing"

/// the pose of the theme in use, by id
iris_art_pose :: proc() -> string { return iris_art_pose_for_theme(THEMES[palette_cur].name) }

/// the colours of the theme in use
iris_art_colours :: proc() -> Iris_Art_Colours { return iris_art_colours_for_theme(THEMES[palette_cur].name) }

/// how many times her glyphs were issued (a check: the start page and About must draw her)
iris_art_drawn: u64
/// the figure's box when last drawn (x, y, w, h; logical pixels), for the check that she is whole
iris_art_box: [4]f32

@(private="file") Art_Run :: struct {
	row, slot: int,
	s:         Shaped,
}

@(private="file") Art_Draw :: struct {
	key:  Art_Key,
	cw:   f32,
	runs: [dynamic]Art_Run,
}

@(private="file") Art_Key :: struct {
	pose, cols, rows: int,
	size:             f32,
	colours:          u64, // a hash of the colours
}

@(private="file") draw_cache: [dynamic]^Art_Draw

@(private="file") colours_hash :: proc(c: Iris_Art_Colours) -> u64 {
	h: u64 = 1469598103934665603
	mix :: proc(h: ^u64, v: [4]f32) {
		for k in 0 ..< 3 {
			h^ = (h^ ~ u64(math.round(v[k] * 255))) * 1099511628211
		}
	}
	for v in c.body do mix(&h, v)
	for v in c.bands do mix(&h, v)
	return h
}

iris_art_draw_cache_clear :: proc() {
	for d in draw_cache {
		for r in d.runs do delete(r.s.glyphs)
		delete(d.runs)
		free(d)
	}
	clear(&draw_cache)
}

/// Iris in a pose, in the rect (x, y, w, h in logical pixels): centred, as big as
/// fits. An unknown pose draws nothing.
iris_art_draw :: proc(pose_id: string, rect: [4]f32, colours: Iris_Art_Colours) {
	pose := iris_pose_index(pose_id)
	if pose < 0 || rect.z < 24 || rect.w < 24 do return
	cols, rows, fw, fh := iris_grid_size(rect.z, rect.w)
	cw := fw / f32(cols)
	ch := fh / f32(rows)
	size := cw / 0.602 // DejaVu Sans Mono's advance is 0.602 em
	key := Art_Key{pose, cols, rows, math.round(size * 100) / 100, colours_hash(colours)}
	ad: ^Art_Draw
	for d in draw_cache do if d.key == key {
		ad = d
		break
	}
	if ad == nil {
		g := iris_art_grid(pose, cols)
		if g == nil do return
		if len(draw_cache) >= 8 do iris_art_draw_cache_clear()
		ad = new(Art_Draw)
		ad.key, ad.cw = key, cw
		for r in 0 ..< rows {
			buf := make([]u8, cols, context.temp_allocator)
			for sl in 0 ..< IRIS_SLOTS {
				any := false
				for c in 0 ..< cols {
					cell := g.cells[r * cols + c]
					if cell.ch != ' ' && int(cell.slot) == sl {
						buf[c] = cell.ch
						any = true
					} else do buf[c] = ' '
				}
				if any do append(&ad.runs, Art_Run{row = r, slot = sl, s = shape(string(buf), size, .Regular, context.allocator, .Mono)})
			}
		}
		append(&draw_cache, ad)
	}
	x0 := rect.x + (rect.z - fw) / 2
	y0 := rect.y + (rect.w - fh) / 2
	base := ch * 0.797 // from the top of a row to its baseline (DejaVu Sans Mono: 14.35 of 18)
	for run in ad.runs {
		draw_shaped(run.s, x0, y0 + f32(run.row) * ch + base, iris_slot_colour(colours, u8(run.slot)))
	}
	if len(ad.runs) > 0 {
		iris_art_drawn += 1
		iris_art_box = {x0, y0, fw, fh}
	}
}

// invariant: every theme of the UI has its own entry in IRIS_THEMES and its own pose that
// exists (an unknown name falls back to "standing" and an unknown pose draws nothing, both
// without a word, so a renamed theme or pose would show the wrong figure, or none)
@(test) test_every_theme_has_its_pose :: proc(t: ^testing.T) {
	testing.expect_value(t, len(IRIS_THEMES), len(Palette_Name))
	used: [8]int
	testing.expect_value(t, len(IRIS_POSES), len(used))
	for pal in Palette_Name {
		name := THEMES[pal].name
		listed := false
		for th in IRIS_THEMES do if th.name == name do listed = true
		testing.expectf(t, listed, "the theme %s is not in IRIS_THEMES", name)
		i := iris_pose_index(iris_art_pose_for_theme(name))
		testing.expectf(t, i >= 0, "the theme %s names a pose that is not drawn", name)
		if i >= 0 && i < len(used) do used[i] += 1
	}
	for n, i in used do testing.expectf(t, n == 1, "pose %d is used by %d themes", i, n)
}
