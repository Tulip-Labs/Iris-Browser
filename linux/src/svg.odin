// A small SVG reader for Iris's own icons (resources/ui-icons) and her
// drawings (assets/iris): the viewBox, and each <path>, <circle> and <rect>
// as path data with its fill and stroke (inherited from <svg> and from <g>).
// The paths (M, L, H, V, C, S, Q, T, A, Z) go to raster.odin, which fills and
// strokes them with round caps. For iris_art.odin a shape also says which
// <g id> (or own id) it is in, and how dark its paint is (from its colour:
// black is 1, white is 0). Nothing more of SVG: no transforms, no opacity,
// no styles, no text.
package iris

import "core:fmt"
import "core:strconv"
import "core:strings"

Svg_Shape :: struct {
	d:            string,
	fill, stroke: bool,
	width:        f32,
	/// the id of the nearest <g> that has one, or the shape's own id ("" when none)
	group:        string,
	/// how dark the paint is, 0 (white) to 1 (black, currentColor, or a colour not understood)
	fill_tone, stroke_tone: f32,
}

/// what a tag hands down to the shapes inside it
@(private="file") Svg_State :: struct {
	fill, stroke:           bool,
	fill_tone, stroke_tone: f32,
	width:                  f32,
	group:                  string,
}

Svg :: struct {
	view:   [4]f32,
	shapes: [dynamic]Svg_Shape,
}

/// an attribute's value in a tag's text ("" and false when it has none)
@(private="file") attr :: proc(tag, name: string) -> (string, bool) {
	rest := tag
	for {
		i := strings.index(rest, name)
		if i < 0 do return "", false
		before := i > 0 ? rest[i - 1] : ' '
		after := rest[i + len(name):]
		if (before == ' ' || before == '\n' || before == '\t') && strings.has_prefix(after, "=\"") {
			v := after[2:]
			e := strings.index_byte(v, '"')
			if e < 0 do return "", false
			return v[:e], true
		}
		rest = rest[i + len(name):]
	}
}

@(private="file") num_attr :: proc(tag, name: string, def: f32 = 0) -> f32 {
	v, ok := attr(tag, name)
	if !ok do return def
	f, fok := strconv.parse_f32(strings.trim_space(v))
	return fok ? f : def
}

/// paint: "none" is none; anything else (a colour, currentColor) paints,
/// in the colour the icon is drawn in
@(private="file") paints :: proc(tag: string, name: string, inherited: bool) -> bool {
	v, ok := attr(tag, name)
	if !ok do return inherited
	return v != "none"
}

/// the state a tag's own paint attributes make out of the one it is in
@(private="file") inherit :: proc(st: Svg_State, tag: string) -> (n: Svg_State) {
	n = st
	n.fill = paints(tag, "fill", st.fill)
	n.stroke = paints(tag, "stroke", st.stroke)
	n.width = num_attr(tag, "stroke-width", st.width)
	if v, ok := attr(tag, "fill"); ok do n.fill_tone = tone_of(v, st.fill_tone)
	if v, ok := attr(tag, "stroke"); ok do n.stroke_tone = tone_of(v, st.stroke_tone)
	return
}

/// how dark a paint is: #rgb or #rrggbb, black, white; anything else is black
@(private="file") tone_of :: proc(v: string, def: f32) -> f32 {
	hexv :: proc(c: u8) -> f32 {
		switch c {
		case '0' ..= '9': return f32(c - '0')
		case 'a' ..= 'f': return f32(c - 'a' + 10)
		case 'A' ..= 'F': return f32(c - 'A' + 10)
		}
		return 0
	}
	switch v {
	case "", "none": return def
	case "white": return 0
	case "black", "currentColor": return 1
	}
	if v[0] != '#' do return 1
	r, g, b: f32
	switch len(v) {
	case 4:
		r, g, b = hexv(v[1]) / 15, hexv(v[2]) / 15, hexv(v[3]) / 15
	case 7:
		r, g, b = (hexv(v[1]) * 16 + hexv(v[2])) / 255, (hexv(v[3]) * 16 + hexv(v[4])) / 255, (hexv(v[5]) * 16 + hexv(v[6])) / 255
	case:
		return 1
	}
	return 1 - (0.299 * r + 0.587 * g + 0.114 * b)
}

svg_parse :: proc(src: string, allocator := context.temp_allocator) -> (s: Svg) {
	s.shapes = make([dynamic]Svg_Shape, allocator)
	s.view = {0, 0, 24, 24}
	st := Svg_State{fill = true, stroke = false, fill_tone = 1, stroke_tone = 1, width = 1} // SVG's own defaults
	stack: [dynamic]Svg_State // the states outside the open <g>s
	stack.allocator = context.temp_allocator
	rest := src
	for {
		i := strings.index_byte(rest, '<')
		if i < 0 do break
		rest = rest[i + 1:]
		e := strings.index_byte(rest, '>')
		if e < 0 do break
		tag := rest[:e]
		rest = rest[e + 1:]
		if strings.has_prefix(tag, "/g") {
			if n := len(stack); n > 0 {
				st = stack[n - 1]
				pop(&stack)
			}
			continue
		}
		name_end := strings.index_any(tag, " \n\t/")
		name := name_end < 0 ? tag : tag[:name_end]
		switch name {
		case "g":
			if !strings.has_suffix(tag, "/") {
				append(&stack, st)
				st = inherit(st, tag)
				if id, ok := attr(tag, "id"); ok do st.group = id
			}
		case "svg":
			if vb, ok := attr(tag, "viewBox"); ok {
				parts := strings.fields(vb, context.temp_allocator)
				if len(parts) == 4 do for p, k in parts {
					f, _ := strconv.parse_f32(p)
					s.view[k] = f
				}
			}
			st = inherit(st, tag)
		case "path", "circle", "rect":
			d: string
			switch name {
			case "path":
				d, _ = attr(tag, "d")
			case "circle":
				cx, cy, r := num_attr(tag, "cx"), num_attr(tag, "cy"), num_attr(tag, "r")
				d = fmt.aprintf("M%v %vA%v %v 0 1 0 %v %vA%v %v 0 1 0 %v %vZ", cx - r, cy, r, r, cx + r, cy, r, r, cx - r, cy, allocator = allocator)
			case "rect":
				x, y := num_attr(tag, "x"), num_attr(tag, "y")
				w, h := num_attr(tag, "width"), num_attr(tag, "height")
				rx := min(num_attr(tag, "rx"), w / 2, h / 2)
				if rx <= 0 {
					d = fmt.aprintf("M%v %vH%vV%vH%vZ", x, y, x + w, y + h, x, allocator = allocator)
				} else {
					d = fmt.aprintf("M%v %vH%vA%v %v 0 0 1 %v %vV%vA%v %v 0 0 1 %v %vH%vA%v %v 0 0 1 %v %vV%vA%v %v 0 0 1 %v %vZ",
						x + rx, y, x + w - rx, rx, rx, x + w, y + rx, y + h - rx, rx, rx, x + w - rx, y + h,
						x + rx, rx, rx, x, y + h - rx, y + rx, rx, rx, x + rx, y, allocator = allocator)
				}
			}
			if len(d) == 0 do continue
			own := inherit(st, tag)
			group := st.group
			if id, ok := attr(tag, "id"); ok do group = id
			append(&s.shapes, Svg_Shape{d = d, fill = own.fill, stroke = own.stroke, width = own.width, group = group,
				fill_tone = own.fill_tone, stroke_tone = own.stroke_tone})
		}
	}
	return
}
