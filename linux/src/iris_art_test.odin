package iris

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

@(private="file") ORIGINAL := #load("../resources/ascii-hero-light.txt", string)

@(private="file") SIZES := [3]int{36, 64, 110} // S, M, L: columns

@(test)
test_iris_poses_parse :: proc(t: ^testing.T) {
	testing.expect_value(t, len(IRIS_POSES), 8)
	testing.expect_value(t, len(IRIS_THEMES), 8)
	for p in IRIS_POSES {
		sv := svg_parse(p.svg)
		testing.expectf(t, sv.view == {0, 0, IRIS_VIEW.x, IRIS_VIEW.y}, "%s: the viewBox is %v, not the shared one", p.id, sv.view)
		testing.expectf(t, len(sv.shapes) >= 12, "%s has only %d shapes", p.id, len(sv.shapes))
		// the rainbow: six or seven bands, each its own group
		bands: [7]bool
		n := 0
		for sh in sv.shapes {
			sl := iris_slot_of_group(sh.group)
			if int(sl) >= IRIS_SLOT_BODY && !bands[int(sl) - IRIS_SLOT_BODY] {
				bands[int(sl) - IRIS_SLOT_BODY] = true
				n += 1
			}
			testing.expectf(t, sh.fill || sh.stroke, "%s has a shape that paints nothing", p.id)
		}
		testing.expectf(t, n >= 6, "%s has %d rainbow bands (bow1..bow7), wants 6 or 7", p.id, n)
		testing.expectf(t, !strings.contains(p.svg, "\xe2\x80\x94"), "%s has an em dash", p.id)
	}
	// every theme has a pose that exists, and the eight poses are all used once
	used: [8]int
	for th in IRIS_THEMES {
		i := iris_pose_index(th.pose)
		testing.expectf(t, i >= 0, "theme %s: no pose %s", th.name, th.pose)
		if i >= 0 do used[i] += 1
		testing.expect_value(t, iris_art_pose_for_theme(th.name), th.pose)
	}
	for u, i in used do testing.expectf(t, u == 1, "pose %s is used by %d themes", IRIS_POSES[i].id, u)
	testing.expect_value(t, iris_art_pose_for_theme("dawn"), "standing")
	testing.expect_value(t, iris_art_pose_for_theme("peach"), "resting")
	testing.expect_value(t, iris_art_pose_for_theme("nonsense"), "standing")
}

/// the share of cells with a character, and of cells that are dense
@(private="file") coverage_of :: proc(g: ^Iris_Grid) -> (ink, dense: f32) {
	n, d := 0, 0
	for c in g.cells {
		if c.ch != ' ' do n += 1
		if c.d >= 8 do d += 1
	}
	return f32(n) / f32(len(g.cells)), f32(d) / f32(len(g.cells))
}

@(test)
test_iris_every_pose_at_three_sizes :: proc(t: ^testing.T) {
	iris_art_cache_clear()
	for p, pi in IRIS_POSES {
		for cols in SIZES {
			g := iris_art_grid(pi, cols)
			testing.expect(t, g != nil)
			if g == nil do continue
			testing.expect_value(t, g.rows, iris_rows_for(cols))
			testing.expect_value(t, len(g.cells), g.cols * g.rows)
			for c, i in g.cells {
				testing.expectf(t, c.ch == ' ' || (c.ch > ' ' && c.ch < 127), "%s %d: cell %d is not printable ASCII (%d)", p.id, cols, i, c.ch)
				testing.expectf(t, int(c.slot) < IRIS_SLOTS, "%s %d: slot %d", p.id, cols, c.slot)
			}
			ink, dense := coverage_of(g)
			fmt.printfln("iris_art: %-8s %3d x %2d cells: %4.1f%% of the cells have a character, %4.1f%% are dense; %.2f ms to rasterise", p.id, g.cols, g.rows, ink * 100, dense * 100, g.us / 1000)
			testing.expectf(t, ink > 0.06 && ink < 0.9, "%s %d: %.0f%% of the cells have a character (empty or solid)", p.id, cols, ink * 100)
			testing.expectf(t, dense < 0.5, "%s %d: %.0f%% of the cells are dense (a solid block)", p.id, cols, dense * 100)
			// the rainbow shows at every size
			bands := 0
			seen: [7]bool
			for c in g.cells do if c.ch != ' ' && int(c.slot) >= IRIS_SLOT_BODY && !seen[int(c.slot) - IRIS_SLOT_BODY] {
				seen[int(c.slot) - IRIS_SLOT_BODY] = true
				bands += 1
			}
			want := cols >= 64 ? 5 : 3
			testing.expectf(t, bands >= want, "%s %d: only %d bands of the rainbow show (want %d)", p.id, cols, bands, want)
		}
	}
}

@(test)
test_iris_modes_and_strokes :: proc(t: ^testing.T) {
	pi := iris_pose_index("flying")
	ramp := iris_art_grid(pi, 110, .Ramp)
	mixed := iris_art_grid(pi, 110, .Mixed)
	line := iris_art_grid(pi, 110, .Line)
	strokes :: proc(g: ^Iris_Grid) -> (n: int) {
		for c in g.cells do if c.ch == '/' || c.ch == '\\' || c.ch == '|' || c.ch == '_' do n += 1
		return
	}
	testing.expect_value(t, strokes(ramp), 0)
	testing.expectf(t, strokes(mixed) > 30, "the mixed mode draws %d stroke characters", strokes(mixed))
	testing.expectf(t, strokes(line) >= strokes(mixed), "the line mode draws fewer strokes (%d) than the mixed (%d)", strokes(line), strokes(mixed))
	// the same ink under every mode: where one has a character, the others do
	for i in 0 ..< len(ramp.cells) {
		testing.expect_value(t, ramp.cells[i].ch == ' ', mixed.cells[i].ch == ' ')
	}
}

@(test)
test_iris_cache_and_idle_cost :: proc(t: ^testing.T) {
	iris_art_cache_clear()
	pi := iris_pose_index("kneeling")
	before := iris_art_stats.rasters
	a := iris_art_grid(pi, 64)
	testing.expect_value(t, iris_art_stats.rasters, before + 1)
	for _ in 0 ..< 1000 {
		b := iris_art_grid(pi, 64)
		testing.expect(t, a == b)
	}
	testing.expect_value(t, iris_art_stats.rasters, before + 1) // a thousand more asks, no more work
	c := iris_art_grid(pi, 65)
	testing.expect(t, c != a)
	testing.expect_value(t, iris_art_stats.rasters, before + 2)
	// the aspect: the rows follow the columns, at any width
	for cols in 24 ..= 200 {
		rows := iris_rows_for(cols)
		want := f32(cols) * IRIS_VIEW.y / IRIS_VIEW.x * IRIS_CELL_ASPECT
		testing.expectf(t, abs(f32(rows) - want) <= 0.5001, "%d columns: %d rows, the aspect asks %.2f", cols, rows, want)
	}
	// the size follows the area: more characters in a larger one, never past the limits
	c1, _, w1, h1 := iris_grid_size(150, 400)
	c2, _, _, _ := iris_grid_size(600, 600)
	c3, _, _, _ := iris_grid_size(2000, 2000)
	c4, _, _, _ := iris_grid_size(20, 20)
	testing.expectf(t, c1 < c2 && c2 < c3, "columns %d, %d, %d do not grow with the area", c1, c2, c3)
	testing.expect_value(t, c3, 200)
	testing.expect_value(t, c4, 24)
	testing.expectf(t, abs(w1 / h1 - IRIS_VIEW.x / IRIS_VIEW.y) < 0.001, "the box keeps the aspect: %v by %v", w1, h1)
	testing.expectf(t, w1 <= 150.001, "the box fits its rect")
}

/// the 230 by 124 art of the portrait as densities 0..9
@(private="file") original_density :: proc() -> (d: [124][230]f32) {
	src := ORIGINAL
	y := 0
	for line in strings.split_lines_iterator(&src) {
		if y >= 124 do break
		for x in 0 ..< min(len(line), 230) {
			d[y][x] = f32(max(0, strings.index_byte(IRIS_RAMP, line[x])))
		}
		y += 1
	}
	return
}

@(test)
test_iris_standing_resembles_the_portrait :: proc(t: ^testing.T) {
	// the portrait is 230 by 124 cells; Iris standing at 230 columns is the same grid
	g := iris_art_grid(iris_pose_index("standing"), 230, .Ramp)
	testing.expect_value(t, g.rows, 124)
	orig := original_density()
	// block means of 5 by 4 cells (46 by 31 blocks): how much ink is where
	bx, by := 5, 4
	n := (230 / bx) * (124 / by)
	a := make([]f32, n, context.temp_allocator)
	b := make([]f32, n, context.temp_allocator)
	k := 0
	for y in 0 ..< 124 / by {
		for x in 0 ..< 230 / bx {
			sa, sb: f32
			for yy in 0 ..< by do for xx in 0 ..< bx {
				sa += f32(g.cells[(y * by + yy) * 230 + x * bx + xx].d) / 9
				sb += orig[y * by + yy][x * bx + xx] / 9
			}
			a[k], b[k] = sa / f32(bx * by), sb / f32(bx * by)
			k += 1
		}
	}
	ma, mb: f32
	for i in 0 ..< n {
		ma += a[i]
		mb += b[i]
	}
	ma /= f32(n)
	mb /= f32(n)
	sab, saa, sbb: f32
	for i in 0 ..< n {
		sab += (a[i] - ma) * (b[i] - mb)
		saa += (a[i] - ma) * (a[i] - ma)
		sbb += (b[i] - mb) * (b[i] - mb)
	}
	corr := sab / math.sqrt(saa * sbb)
	// the dark masses (hair, robe, leaves) against the portrait's: intersection over union of the blocks above 0.6
	inter, uni := 0, 0
	for i in 0 ..< n {
		x, y := a[i] > 0.6, b[i] > 0.6
		if x && y do inter += 1
		if x || y do uni += 1
	}
	iou := f32(inter) / f32(max(uni, 1))
	fmt.printfln("iris_art: standing at 230 x 124 against the portrait (5 x 4 blocks): correlation %.3f, dark-mass overlap (IoU) %.3f; mean ink %.2f against %.2f", corr, iou, ma, mb)
	testing.expectf(t, corr > 0.45, "Iris standing does not resemble the portrait: correlation %.3f", corr)
	testing.expectf(t, iou > 0.35, "Iris standing's dark masses are not the portrait's: overlap %.3f", iou)
}

@(test)
test_iris_colours :: proc(t: ^testing.T) {
	for th in IRIS_THEMES {
		c := iris_art_colours_for_theme(th.name)
		for s in 0 ..< u8(IRIS_SLOTS) {
			v := iris_slot_colour(c, s)
			testing.expectf(t, v.a == 1 && v.r >= 0 && v.r <= 1 && v.g >= 0 && v.g <= 1 && v.b >= 0 && v.b <= 1, "theme %s slot %d: colour %v", th.name, s, v)
		}
		// the body reads on white: its ink is dark enough
		ink := iris_slot_colour(c, 0)
		lum := 0.299 * ink.r + 0.587 * ink.g + 0.114 * ink.b
		testing.expectf(t, lum < 0.4, "theme %s: the ink is too pale (%.2f)", th.name, lum)
		// seven different bands
		for i in 0 ..< 6 do testing.expectf(t, c.bands[i] != c.bands[i + 1], "theme %s: bands %d and %d are the same", th.name, i, i + 1)
	}
}

@(test)
test_iris_is_deterministic_and_bounded :: proc(t: ^testing.T) {
	// the same (pose, columns, mode) rasterises to the same cells, every time, with no cache in between
	for p, pi in IRIS_POSES {
		for mode in Iris_Mode {
			a := iris_art_raster(pi, 64, rows_of(64), mode)
			b := iris_art_raster(pi, 64, rows_of(64), mode)
			same := len(a.cells) == len(b.cells)
			for i in 0 ..< min(len(a.cells), len(b.cells)) do if a.cells[i] != b.cells[i] do same = false
			testing.expectf(t, same, "%s %v: two rasterisations differ", p.id, mode)
			delete(a.cells)
			free(a)
			delete(b.cells)
			free(b)
		}
	}
	// bounded: nothing is made past the limit or below the least
	testing.expect(t, iris_art_grid(0, IRIS_MAX_COLS + 1) == nil)
	testing.expect(t, iris_art_grid(0, 3) == nil)
	testing.expect(t, iris_art_grid(-1, 64) == nil)
	testing.expect(t, iris_art_grid(len(IRIS_POSES), 64) == nil)
	g := iris_art_grid(0, IRIS_MAX_COLS)
	testing.expect(t, g != nil && len(g.cells) == IRIS_MAX_COLS * rows_of(IRIS_MAX_COLS) && len(g.cells) <= 90_000)
}

@(private="file") rows_of :: proc(cols: int) -> int { return iris_rows_for(cols) }

/// the cost of the first draw of each size, as median and spread over repeated rasterisations (no cache)
@(test)
test_iris_raster_time_spread :: proc(t: ^testing.T) {
	RUNS :: 9
	for cols in SIZES {
		times: [dynamic]f64
		defer delete(times)
		for p, pi in IRIS_POSES {
			for _ in 0 ..< RUNS {
				g := iris_art_raster(pi, cols, rows_of(cols), .Mixed)
				append(&times, g.us)
				delete(g.cells)
				free(g)
			}
		}
		slice.sort(times[:])
		n := len(times)
		fmt.printfln("iris_art: raster time at %3d columns, %d poses x %d runs: min %.2f ms, median %.2f ms, p90 %.2f ms, max %.2f ms (-o:%s build, the runner's CPU)",
			cols, len(IRIS_POSES), RUNS, times[0] / 1000, times[n / 2] / 1000, times[n * 9 / 10] / 1000, times[n - 1] / 1000, ODIN_OPTIMIZATION_MODE)
		// a loose ceiling that only a real regression crosses (an unoptimised build is several times slower)
		testing.expectf(t, times[n / 2] < 400_000, "the median raster at %d columns is %.1f ms", cols, times[n / 2] / 1000)
	}
}

@(test)
test_iris_slot_of_group_matches_prefixes :: proc(t: ^testing.T) {
	// the drawings repeat a group under a suffixed id (skina, haira, propa); the
	// slot is the one of the prefix, as the Nim twin reads it
	testing.expect_value(t, iris_slot_of_group("skin"), 2)
	testing.expect_value(t, iris_slot_of_group("skina"), 2)
	testing.expect_value(t, iris_slot_of_group("skind"), 2)
	testing.expect_value(t, iris_slot_of_group("robe"), 1)
	testing.expect_value(t, iris_slot_of_group("wing"), 3)
	testing.expect_value(t, iris_slot_of_group("flower"), 4)
	testing.expect_value(t, iris_slot_of_group("propa"), 5)
	testing.expect_value(t, iris_slot_of_group("hair"), 0)
	testing.expect_value(t, iris_slot_of_group("haira"), 0)
	testing.expect_value(t, iris_slot_of_group("linee"), 0)
	testing.expect_value(t, iris_slot_of_group("bow3"), 8)
	testing.expect_value(t, iris_slot_of_group("bow3a"), 8)
	testing.expect_value(t, iris_slot_of_group("bow8"), 0)
	testing.expect_value(t, iris_slot_of_group(""), 0)
}
