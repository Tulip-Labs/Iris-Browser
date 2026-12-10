// A stand-in for the goddess's poses, until the art agent's iris_art.odin
// lands. The interface is the one that file will have: iris_art_draw(pose_id,
// rect, theme_colours). The stub ignores the pose and the colours and draws
// the ASCII engraving Iris has always had (shell.odin: draw_hero), scaled to
// fit the rectangle. Each theme names its pose (tokens.odin: THEMES[].pose):
// dawn standing, mist flying, mint kneeling-with-pitcher, citrus running,
// lilac seated, sand reaching, sky arc, peach resting.
//
// To switch: delete this file when iris_art.odin is merged; nothing else
// changes (the callers are iris_art_draw and iris_art_pose).
package iris

/// the colours a pose is drawn in (the theme's)
Iris_Art_Colours :: struct {
	ink, accent, wash: [4]f32,
}

/// the pose of the theme in use, by id
iris_art_pose :: proc() -> string { return THEMES[palette_cur].pose }

/// the theme's colours for the art
iris_art_colours :: proc() -> Iris_Art_Colours {
	return {ink = tk.ink, accent = tk.a500, wash = tk.wash[2]}
}

/// how many times she was drawn (a check: the start page and About must draw her)
iris_art_drawn: u64

/// the goddess in pose_id, filling as much of rect (x, y, w, h; logical pixels) as keeps her shape
iris_art_draw :: proc(pose_id: string, rect: [4]f32, c: Iris_Art_Colours) {
	iris_art_drawn += 1
	s := min(rect.z / (HERO_COLS * CW), rect.w / (HERO_ROWS * CH))
	if s <= 0.02 do return
	// centred in the rectangle
	w, h := HERO_COLS * CW * s, HERO_ROWS * CH * s
	draw_hero(rect.x + (rect.z - w) / 2, rect.y + (rect.w - h) / 2, s)
}
