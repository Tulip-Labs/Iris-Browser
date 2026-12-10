// Iris, the goddess, drawn in characters (the drawing half; the grid is
// iris_art_grid.odin). iris_art_draw puts a pose into a rect: the figure is as
// big as fits, with as many characters as the area asks for (more in a larger
// one, fewer in a small one, the aspect always the figure's), in the colours
// of the theme. Shaping is cached too, per pose, grid, size and colours, so
// a frame that draws her again only draws the glyphs it has: at rest, when
// nothing asks for a frame, it costs nothing.
package iris

import "core:math"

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
}
