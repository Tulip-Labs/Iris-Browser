// Iris, the goddess, drawn in characters: the pure half.
//
// Invariants (each has a test in iris_art_test.odin): a grid is pure printable ASCII; it is
// bounded (at most IRIS_MAX_COLS wide, the rows following the aspect); it is deterministic,
// the same cells for the same (pose, columns, mode); the cache is keyed by exactly those, so a
// second ask never rasterises again; the colours (the theme) are not part of the grid, only of
// the draw cache in iris_art.odin, so a theme change costs shaping, never rasterising.
// Costs: rasterising is O(shapes x rows of each shape's box x columns), paid once per
// (pose, columns, mode); asking again is a map lookup; drawing is one draw_shaped per
// (row, colour) run, and nothing at all when no frame is asked for. Her eight poses are
// SVG files (assets/iris/*.svg, one source for the app and the website),
// embedded here; each is rasterised once per grid size into a grid of cells
// (a character and a colour slot), and the grid is cached, so nothing is
// computed again until the size changes. Nothing here needs a window or GL:
// iris_art.odin draws a grid, and the tests read it.
//
// How a pose becomes characters:
//   1. every shape of the SVG is rasterised at 2 by 4 samples per cell (a cell is
//      about half as wide as it is tall, so a sample is square) with raster.odin's exact
//      area coverage, and laid over the ones before it: a sample's ink is the
//      paint's darkness (black is 1, white is 0), so a white shape cuts a hole
//      in a dark one;
//   2. the ink of a cell's eight samples is its density, a character of
//      " .:-=+*#%@"; where the cell is a short stretch of one edge or stroke
//      (the structure tensor of the ink says so) the character is the stroke:
//      - / \ | or _ ;
//   3. the colour slot of a cell is the group (<g id>) of the shape that
//      painted most of it: the body (hair, robe, skin, wing, flower, prop), or
//      one of the seven bands of the rainbow (bow1 to bow7).
package iris

import "base:runtime"
import "core:math"
import "core:strings"
import "core:time"

/// the figure's box: every pose has the same, so poses are interchangeable
IRIS_VIEW :: [2]f32{240, 250}
/// a cell's width over its height (DejaVu Sans Mono in the shell's grid)
IRIS_CELL_ASPECT :: f32(0.517)
IRIS_RAMP := " .:-=+*#%@"

/// the colour slots of a cell: the body's six, then the rainbow's seven bands
/// the widest grid there is (the area asks for 200 at most; the tests go to 230, the portrait's)
IRIS_MAX_COLS :: 400
IRIS_SLOT_BODY :: 6
IRIS_SLOTS :: 13

Iris_Mode :: enum u8 {
	Mixed, // density, and strokes where an edge is clear (what the app draws)
	Ramp,  // density only
	Line,  // strokes wherever an edge shows, even a wide one
}

Iris_Pose :: struct {
	id:  string,
	svg: string,
}

IRIS_POSES := [?]Iris_Pose{
	{"standing", #load("../../assets/iris/standing.svg", string)},
	{"flying", #load("../../assets/iris/flying.svg", string)},
	{"kneeling", #load("../../assets/iris/kneeling.svg", string)},
	{"running", #load("../../assets/iris/running.svg", string)},
	{"seated", #load("../../assets/iris/seated.svg", string)},
	{"reaching", #load("../../assets/iris/reaching.svg", string)},
	{"arc", #load("../../assets/iris/arc.svg", string)},
	{"resting", #load("../../assets/iris/resting.svg", string)},
}

/// the eight light themes and the pose of each; hue in degrees
Iris_Theme :: struct {
	name, pose: string,
	hue, sat:   f32, // the body's tint: its hue, and how much colour it has
}

IRIS_THEMES := [?]Iris_Theme{
	{"dawn", "standing", 350, 0.55},   // rose
	{"mist", "flying", 215, 0.55},     // blue
	{"mint", "kneeling", 150, 0.55},   // green, a pitcher (hydria)
	{"citrus", "running", 48, 0.70},   // yellow
	{"lilac", "seated", 270, 0.45},    // violet
	{"sand", "reaching", 34, 0.30},    // warm grey
	{"sky", "arc", 190, 0.60},         // cyan, a rainbow she spans
	{"peach", "resting", 20, 0.60},    // orange
}

/// the pose of a theme ("standing" for a name that is not one)
iris_art_pose_for_theme :: proc(theme_name: string) -> string {
	for t in IRIS_THEMES do if t.name == theme_name do return t.pose
	return "standing"
}

iris_pose_index :: proc(id: string) -> int {
	for p, i in IRIS_POSES do if p.id == id do return i
	return -1
}

/// what each slot of a cell is drawn in: ink (hair and strokes), robe, skin,
/// wing, flower, prop (staff, column, pitcher), then the seven bands
Iris_Art_Colours :: struct {
	body:  [IRIS_SLOT_BODY][4]f32,
	bands: [7][4]f32,
}

iris_hsv :: proc(h, s, v: f32) -> [4]f32 {
	hh := math.mod(h, 360)
	if hh < 0 do hh += 360
	c := v * s
	x := c * (1 - abs(math.mod(hh / 60, 2) - 1))
	m := v - c
	r, g, b: f32
	switch int(hh / 60) {
	case 0: r, g, b = c, x, 0
	case 1: r, g, b = x, c, 0
	case 2: r, g, b = 0, c, x
	case 3: r, g, b = 0, x, c
	case 4: r, g, b = x, 0, c
	case: r, g, b = c, 0, x
	}
	return {r + m, g + m, b + m, 1}
}

/// the colours of a theme: the body in shades of its hue, the rainbow a
/// gradient from the hue through its neighbours (45 degrees each way)
iris_art_colours_for_theme :: proc(theme_name: string) -> Iris_Art_Colours {
	th := IRIS_THEMES[0]
	for t in IRIS_THEMES do if t.name == theme_name do th = t
	c: Iris_Art_Colours
	h, s := th.hue, th.sat
	c.body[0] = iris_hsv(h, s, 0.30)        // ink
	c.body[1] = iris_hsv(h + 6, s * 0.9, 0.42) // robe
	c.body[2] = iris_hsv(h, s * 0.65, 0.62) // skin
	c.body[3] = iris_hsv(h - 8, s * 0.55, 0.70) // wing
	c.body[4] = iris_hsv(h + 22, s * 0.95, 0.52) // flower
	c.body[5] = iris_hsv(h, s * 0.5, 0.50)  // prop
	for i in 0 ..< 7 do c.bands[i] = iris_hsv(h + (f32(i) - 3) * 15, 0.72, 0.88)
	return c
}

/// the colour of a slot
iris_slot_colour :: proc(c: Iris_Art_Colours, slot: u8) -> [4]f32 {
	if int(slot) < IRIS_SLOT_BODY do return c.body[slot]
	return c.bands[min(int(slot) - IRIS_SLOT_BODY, 6)]
}

/// the slot of a group id: bow1..bow7 are the rainbow, the rest the body's
iris_slot_of_group :: proc(g: string) -> u8 {
	// a group repeated under a suffixed id (skina, haira, bow3a) is read by its prefix
	if len(g) >= 4 && g[:3] == "bow" && g[3] >= '1' && g[3] <= '7' do return u8(IRIS_SLOT_BODY + int(g[3] - '1'))
	if strings.has_prefix(g, "robe") do return 1
	if strings.has_prefix(g, "skin") do return 2
	if strings.has_prefix(g, "wing") do return 3
	if strings.has_prefix(g, "flower") do return 4
	if strings.has_prefix(g, "prop") do return 5
	return 0 // hair, line, and anything else
}

Iris_Cell :: struct {
	ch:   u8, // ' ' for nothing; else printable ASCII
	slot: u8,
	d:    u8, // the density, 0..9 (the ink, before a stroke took the place of a ramp character)
}

Iris_Grid :: struct {
	pose, cols, rows: int,
	mode:             Iris_Mode,
	cells:            []Iris_Cell,
	us:               f64, // microseconds it took to rasterise
}

/// the grid a figure of the pose's box takes in a given width: the rows keep
/// the aspect, with a cell about twice as tall as wide
iris_rows_for :: proc(cols: int) -> int {
	return max(1, int(math.round(f32(cols) * IRIS_VIEW.y / IRIS_VIEW.x * IRIS_CELL_ASPECT)))
}

/// the size in cells of the figure in a rect of w by h pixels, and the pixels of
/// its box: more characters in a bigger area (about one per 5.2 pixels, never
/// fewer than 24 columns or more than 200), the aspect always the figure's
iris_grid_size :: proc(w, h: f32) -> (cols, rows: int, fit_w, fit_h: f32) {
	a := IRIS_VIEW.x / IRIS_VIEW.y
	fit_w = min(w, h * a)
	fit_h = fit_w / a
	cols = clamp(int(fit_w / 5.2), 24, 200)
	rows = iris_rows_for(cols)
	return
}

@(private="file") Grid_Key :: struct {
	pose, cols, rows: int,
	mode:             Iris_Mode,
}

@(private="file") grid_cache: map[Grid_Key]^Iris_Grid

/// what the rasteriser did (for the log: the first draw of a size is the only one that costs)
iris_art_stats: struct {
	rasters:      int,
	total_us:     f64,
	last_us:      f64,
	cache_hits:   int,
}

/// the grid of a pose at cols by iris_rows_for(cols) cells, from the cache when it was made before
iris_art_grid :: proc(pose: int, cols: int, mode: Iris_Mode = .Mixed) -> ^Iris_Grid {
	context.allocator = runtime.default_allocator() // the cache outlives whoever asked (a test's allocator, say)
	// invariant: a grid is at most IRIS_MAX_COLS wide (so at most about 400 by 215 cells, 86 thousand), or there is none
	if pose < 0 || pose >= len(IRIS_POSES) || cols < 4 || cols > IRIS_MAX_COLS do return nil
	rows := iris_rows_for(cols)
	key := Grid_Key{pose, cols, rows, mode}
	if g, ok := grid_cache[key]; ok {
		iris_art_stats.cache_hits += 1
		return g
	}
	if len(grid_cache) >= 24 do iris_art_cache_clear()
	g := iris_art_raster(pose, cols, rows, mode)
	grid_cache[key] = g
	return g
}

iris_art_cache_clear :: proc() {
	context.allocator = runtime.default_allocator()
	for _, g in grid_cache {
		delete(g.cells)
		free(g)
	}
	clear(&grid_cache)
}

/// rasterises a pose into a new grid (use iris_art_grid: it caches)
iris_art_raster :: proc(pose, cols, rows: int, mode: Iris_Mode) -> ^Iris_Grid {
	t0 := time.tick_now()
	W, H := cols * 2, rows * 4
	sv := svg_parse(IRIS_POSES[pose].svg)
	vw, vh := max(sv.view.z, 1), max(sv.view.w, 1)
	kx := f32(W) / vw
	ky := f32(H) / vh
	stretch := ky / kx // path points are stretched in y, so the samples are square on screen
	ink := make([]f32, W * H, context.temp_allocator)
	slot := make([]u8, W * H, context.temp_allocator)
	r := raster_make(W, H)

	// a shape only touches the rows of its own box: those are what is summed and cleared
	paint :: proc(r: ^Raster, ink: []f32, slot: []u8, tone: f32, sl: u8, y0, y1: int) {
		W := r.w
		for y in y0 ..= y1 {
			acc: f32
			row := y * W
			for x in 0 ..< W {
				acc += r.acc[row + x]
				c := min(abs(acc), 1)
				if c < 0.004 do continue
				i := row + x
				ink[i] = ink[i] * (1 - c) + tone * c
				if c >= 0.5 && tone > 0.15 do slot[i] = sl // a white cut leaves the colour of what it cut
			}
		}
		for i in y0 * W ..< min((y1 + 1) * W + 2, len(r.acc)) do r.acc[i] = 0
	}
	for sh in sv.shapes {
		p := path_parse(sh.d, kx)
		ymin, ymax := f32(1e9), f32(-1e9)
		for poly in p.polys do for &pt in poly {
			pt.y *= stretch
			ymin = min(ymin, pt.y * kx)
			ymax = max(ymax, pt.y * kx)
		}
		if ymin > ymax do continue
		sl := iris_slot_of_group(sh.group)
		if sh.fill {
			y0, y1 := clamp(int(ymin) - 2, 0, H - 1), clamp(int(ymax) + 2, 0, H - 1)
			raster_fill(&r, p, kx, {0, 0})
			paint(&r, ink, slot, sh.fill_tone, sl, y0, y1)
		}
		if sh.stroke {
			hw := max(sh.width * kx, 0.6)
			y0, y1 := clamp(int(ymin - hw) - 2, 0, H - 1), clamp(int(ymax + hw) + 2, 0, H - 1)
			raster_stroke(&r, p, kx, {0, 0}, hw)
			paint(&r, ink, slot, sh.stroke_tone, sl, y0, y1)
		}
	}

	g := new(Iris_Grid)
	g.pose, g.cols, g.rows, g.mode = pose, cols, rows, mode
	g.cells = make([]Iris_Cell, cols * rows)
	at :: proc(ink: []f32, W, H, x, y: int) -> f32 {
		return ink[clamp(y, 0, H - 1) * W + clamp(x, 0, W - 1)]
	}
	for cy in 0 ..< rows {
		for cx in 0 ..< cols {
			sum: f32
			weight: [IRIS_SLOTS]f32
			jxx, jyy, jxy: f32
			ysum: f32
			for sy in 0 ..< 4 {
				for sx in 0 ..< 2 {
					x, y := cx * 2 + sx, cy * 4 + sy
					v := ink[y * W + x]
					sum += v
					ysum += v * (f32(sy) + 0.5)
					weight[slot[y * W + x]] += v
				}
			}
			// the structure tensor over the cell and a sample around it
			for y in cy * 4 - 1 ..= cy * 4 + 4 {
				for x in cx * 2 - 1 ..= cx * 2 + 2 {
					gx := (at(ink, W, H, x + 1, y - 1) + 2 * at(ink, W, H, x + 1, y) + at(ink, W, H, x + 1, y + 1)) -
					      (at(ink, W, H, x - 1, y - 1) + 2 * at(ink, W, H, x - 1, y) + at(ink, W, H, x - 1, y + 1))
					gy := (at(ink, W, H, x - 1, y + 1) + 2 * at(ink, W, H, x, y + 1) + at(ink, W, H, x + 1, y + 1)) -
					      (at(ink, W, H, x - 1, y - 1) + 2 * at(ink, W, H, x, y - 1) + at(ink, W, H, x + 1, y - 1))
					jxx += gx * gx
					jyy += gy * gy
					jxy += gx * gy
				}
			}
			m := sum / 8
			best: u8
			for s in 1 ..< IRIS_SLOTS do if weight[s] > weight[best] do best = u8(s)
			cell := Iris_Cell{ch = ' ', slot = best}
			if m >= 0.045 {
				idx := clamp(int(math.pow(m, 0.8) * 10), 1, 9)
				cell.d = u8(idx)
				cell.ch = IRIS_RAMP[idx]
				if mode != .Ramp {
					lo, hi: f32 = 0.16, 0.66
					if mode == .Line do lo, hi = 0.08, 0.92
					tr := jxx + jyy
					if m >= lo && m <= hi && tr > 1.2 {
						coh := math.sqrt((jxx - jyy) * (jxx - jyy) + 4 * jxy * jxy) / tr
						if coh >= 0.55 {
							tg := 0.5 * math.atan2(2 * jxy, jxx - jyy) // the gradient's direction
							phi := tg + math.PI / 2                     // the stroke's
							for phi < 0 do phi += math.PI
							for phi >= math.PI do phi -= math.PI
							q := int(phi / (math.PI / 4) + 0.5) % 4 // 0 horizontal, 1 down-right, 2 vertical, 3 up-right
							switch q {
							case 0:
								cy_frac := (ysum / sum) / 4 // where the ink sits in the cell, 0 top, 1 bottom
								cell.ch = cy_frac > 0.68 ? '_' : '-'
							case 1: cell.ch = '\\'
							case 2: cell.ch = '|'
							case 3: cell.ch = '/'
							}
						}
					}
				}
			}
			g.cells[cy * cols + cx] = cell
		}
	}
	g.us = f64(time.duration_microseconds(time.tick_diff(t0, time.tick_now())))
	iris_art_stats.rasters += 1
	iris_art_stats.last_us = g.us
	iris_art_stats.total_us += g.us
	return g
}
