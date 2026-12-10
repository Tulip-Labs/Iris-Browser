// Iris's renderer, OpenGL ES 3 through EGL. Each frame:
//   1. the scene: the backdrop behind everything (near colourless) and
//      the page (the browser's frame, as the private compositor drew it,
//      uploaded damage by damage), into a texture;
//   2. a blurred copy of it, small (two halvings);
//   3. the scene on screen, then Liquid Glass wherever the chrome asked for
//      it: what is behind is magnified a little, pulled in from beyond the
//      edge towards the rim (red and blue apart, a little), tinted, lit
//      along its rim and where the pointer is;
//   4. the chrome's own frame (its HTML, transparent around it) on top.
package iris

import "core:fmt"
import "core:math"
import "core:strings"
import "vendor:egl"
import gl "vendor:OpenGL"

Texture :: struct {
	id:            u32,
	w, h:          i32,
	premultiplied: bool,
	bgra:          bool, // software frames are BGRA bytes
	owned:         bool, // made here (freed here)
}

Imported :: struct {
	image: egl.Image,
	tex:   u32,
	w, h:  i32,
}

Glass :: struct {
	radius:     f32,
	tint:       [4]f32, // straight alpha
	bend:       f32, // pixels pulled in at the rim
	rim:        f32, // width of the bending rim
	lens:       f32, // magnification of the middle
	frost:      f32, // 0 clear, 1 the blurred scene
	shadow:     f32,
	rim_light:  f32,
	dispersion: bool,
	kind:       u8, // which surface (glass_style's kinds): the paper design draws by it
	ring:       f32, // > 0: a ring this thick, in the circle w × w
}

Renderer :: struct {
	egl_display:     egl.Display,
	create_image:    proc "c" (d: egl.Display, c: egl.Context, target: u32, buffer: rawptr, attribs: [^]i32) -> egl.Image,
	destroy_image:   proc "c" (d: egl.Display, image: egl.Image) -> b32,
	target_texture:  proc "c" (target: u32, image: rawptr),
	query_formats:   proc "c" (d: egl.Display, max: i32, formats: ^i32, n: ^i32) -> b32,
	query_modifiers: proc "c" (d: egl.Display, format: i32, max: i32, mods: ^u64, external_only: ^b32, n: ^i32) -> b32,
	vao, vbo:        u32,
	fill, tex, glass, paper, down, ring, dots, grain, up, pane: Program,
	scene_fbo:       [3]u32, // full, half, quarter
	scene_tex:       [3]u32,
	sizes:           [3][2]i32,
	sw, sh:          i32, // the screen in pixels
	scale:           f32,
	pointer:         [2]f32, // logical, or -1
	/// where the finished frame goes: 0, the window (an offscreen check sets its own)
	target_fbo:      u32,
}

Program :: struct {
	id:   u32,
	locs: map[string]i32,
}

rnd: Renderer

// ---------------------------------------------------------------- shaders

VERT :: `#version 300 es
in vec2 a_pos;
uniform vec4 u_rect;   // x, y, w, h in pixels (top-left origin)
uniform vec2 u_screen;
out vec2 v_px;
void main() {
	vec2 p = u_rect.xy + a_pos * u_rect.zw;
	v_px = p;
	gl_Position = vec4(p.x / u_screen.x * 2.0 - 1.0, 1.0 - p.y / u_screen.y * 2.0, 0.0, 1.0);
}`

SDF :: `
uniform vec4 u_box;     // the shape: x, y, w, h in pixels
uniform float u_radius;
uniform float u_ring;   // > 0: a ring this thick (the box is its outer circle)
float sdf(vec2 p) {
	vec2 c = u_box.xy + u_box.zw * 0.5;
	if (u_ring > 0.0) return abs(length(p - c) - (u_box.z * 0.5 - u_ring * 0.5)) - u_ring * 0.5;
	vec2 q = abs(p - c) - (u_box.zw * 0.5 - vec2(u_radius));
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - u_radius;
}
vec2 outward(vec2 p) {
	vec2 c = u_box.xy + u_box.zw * 0.5;
	vec2 d = p - c;
	if (u_ring > 0.0) return normalize(d + 1e-4) * sign(length(d) - (u_box.z * 0.5 - u_ring * 0.5) + 1e-4);
	vec2 q = abs(d) - (u_box.zw * 0.5 - vec2(u_radius));
	vec2 n = q.x > 0.0 && q.y > 0.0 ? normalize(q) : (q.x > q.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
	return n * sign(d + 1e-4);
}`

FILL_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform vec4 u_color;   // premultiplied, top
uniform vec4 u_color2;  // premultiplied, bottom
uniform float u_soft;   // > 0: a soft shadow of this blur
` + SDF + `
void main() {
	float d = sdf(v_px);
	float t = clamp((v_px.y - u_box.y) / max(u_box.w, 1.0), 0.0, 1.0);
	vec4 c = mix(u_color, u_color2, t);
	float a = u_soft > 0.0 ? 1.0 - smoothstep(-u_soft, u_soft, d) : clamp(0.5 - d, 0.0, 1.0);
	o = c * a;
}`

DOTS_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform vec4 u_color;   // premultiplied
uniform vec4 u_box;     // the canvas: x, y, w, h in pixels
uniform float u_step;   // the grid, pixels
uniform float u_r;      // a dot's radius, pixels
void main() {
	vec2 q = mod(v_px - u_box.xy + u_step * 0.5, u_step) - u_step * 0.5;
	float a = clamp(u_r + 0.5 - length(q), 0.0, 1.0);
	o = u_color * a;
}`

GRAIN_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform vec4 u_color;   // premultiplied
float h(vec2 p) {
	p = fract(p * vec2(0.1031, 0.1030));
	p += dot(p, p.yx + 33.33);
	return fract((p.x + p.y) * p.x);
}
void main() {
	// fibres of the paper: fine speckle and a coarser mottle, still (it never moves)
	float n = 0.65 * h(floor(v_px)) + 0.35 * h(floor(v_px * 0.37) + 17.0);
	n = max(n - 0.45, 0.0) * 1.8;
	o = u_color * n;
}`

TEX_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform sampler2D u_tex;
uniform float u_alpha;
uniform float u_flip;   // 1: rows from the bottom (an FBO)
uniform float u_bgra;
uniform float u_premul;
` + SDF + `
void main() {
	vec2 uv = (v_px - u_box.xy) / u_box.zw;
	if (u_flip > 0.5) uv.y = 1.0 - uv.y;
	vec4 c = texture(u_tex, uv);
	if (u_bgra > 0.5) c = c.bgra;
	if (u_premul < 0.5) c.rgb *= c.a;
	float a = u_radius > 0.0 ? clamp(0.5 - sdf(v_px), 0.0, 1.0) : 1.0;
	o = c * (u_alpha * a);
}`

// The sheet: a soft wash from white into the theme's hue (three stops along
// a diagonal, a little bloom of the hue in the far corner) and, over it, the
// grid of character cells as thin lines in the theme's tint. It is drawn once
// into a texture (paper_ensure) and copied from there: never per frame.
PAPER_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform vec2 u_screen;
uniform vec4 u_c0;      // the wash: white
uniform vec4 u_c1;      // the middle
uniform vec4 u_c2;      // the hue
uniform vec4 u_grid;    // the grid's tint (alpha: its strength)
uniform vec2 u_cell;    // a character cell, pixels
void main() {
	vec2 uv = v_px / u_screen;
	// along the diagonal, corrected for the window's shape so it runs corner to corner
	float t = clamp(dot(uv, vec2(0.55, 0.45)) / 1.0, 0.0, 1.0);
	vec3 w = t < 0.5 ? mix(u_c0.rgb, u_c1.rgb, t * 2.0) : mix(u_c1.rgb, u_c2.rgb, (t - 0.5) * 2.0);
	float r = length((uv - vec2(1.0, 1.0)) * vec2(u_screen.x / u_screen.y, 1.0));
	w = mix(w, u_c2.rgb, 0.18 * exp(-r * r * 3.0));
	// the lines of the cells: a pixel wide, the nearest cell edge in each direction
	vec2 f = abs(fract(v_px / u_cell + 0.5) - 0.5) * u_cell;
	float d = min(f.x, f.y);
	float a = clamp(0.8 - d, 0.0, 1.0) * u_grid.a;
	o = vec4(mix(w, u_grid.rgb, a), 1.0);
}`

DOWN_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform sampler2D u_tex;
uniform vec2 u_texel;   // one source pixel
uniform vec2 u_screen;
void main() {
	vec2 uv = vec2(v_px.x / u_screen.x, 1.0 - v_px.y / u_screen.y);
	vec4 c = texture(u_tex, uv) * 4.0;
	c += texture(u_tex, uv + vec2(-1.0, -1.0) * u_texel);
	c += texture(u_tex, uv + vec2( 1.0, -1.0) * u_texel);
	c += texture(u_tex, uv + vec2(-1.0,  1.0) * u_texel);
	c += texture(u_tex, uv + vec2( 1.0,  1.0) * u_texel);
	o = c / 8.0;
}`

GLASS_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform sampler2D u_scene;
uniform sampler2D u_blurred;
uniform vec2 u_screen;
uniform vec4 u_tint;      // straight alpha
uniform float u_bend;
uniform float u_rim;
uniform float u_lens;
uniform float u_frost;
uniform float u_shadow;
uniform float u_rimlight;
uniform float u_dispersion;
uniform vec2 u_pointer;   // pixels, or negative
uniform float u_scale;
` + SDF + `
vec3 behind(vec2 p) {
	vec2 uv = vec2(p.x / u_screen.x, 1.0 - p.y / u_screen.y);
	return mix(texture(u_scene, uv).rgb, texture(u_blurred, uv).rgb, u_frost);
}
void main() {
	float d = sdf(v_px);
	if (d > 0.5) {
		// the shadow under the glass: neutral, faint, wide, a little below
		// it (premultiplied black)
		float ds = max(sdf(v_px - vec2(0.0, 4.0 * u_scale)), 0.0) / (13.0 * u_scale);
		float s = u_shadow * 0.07 * exp(-ds * ds) * smoothstep(0.0, 1.5, d);
		o = vec4(vec3(0.0), s);
		return;
	}
	float inside = clamp(0.5 - d, 0.0, 1.0);
	vec2 c = u_box.xy + u_box.zw * 0.5;
	vec2 n = outward(v_px);
	float e = -d;                                      // depth from the edge
	float t = 1.0 - clamp(e / max(u_rim, 1.0), 0.0, 1.0);
	float pull = u_bend * t * t;                       // more towards the edge
	vec2 p = c + (v_px - c) * (1.0 - u_lens);          // the gentle lens
	vec3 col;
	if (u_dispersion > 0.5 && pull > 0.01) {
		col.r = behind(p + n * pull * 0.86).r;
		col.g = behind(p + n * pull).g;
		col.b = behind(p + n * pull * 1.14).b;
	} else {
		col = behind(p + n * pull);
	}
	col = mix(col, u_tint.rgb, u_tint.a);
	// light from above: a bright line inside the top rim, a soft glow, a
	// faint shade along the bottom
	float top = clamp(-n.y, 0.0, 1.0);
	float line = exp(-e / (1.2 * u_scale));
	col += vec3(1.0) * u_rimlight * (0.55 * line * (0.35 + 0.65 * top) + 0.10 * t * t);
	col -= vec3(0.05) * u_rimlight * line * clamp(n.y, 0.0, 1.0);
	if (u_pointer.x >= 0.0) {
		float r = length(v_px - u_pointer) / (80.0 * u_scale);
		col += vec3(1.0) * 0.10 * exp(-r * r);
	}
	o = vec4(col, 1.0) * inside;
}`

/// the start page's Iris ring, drawn once into a texture of its own (for
/// its size and light or dark) and from then on only copied: clear glass,
/// lit along its rims, with a band of light from red to blue inside it
RING_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform float u_dark;
uniform float u_scale;
` + SDF + `
vec3 hsv(float h, float s, float v) {
	vec3 k = clamp(abs(mod(h * 6.0 + vec3(0.0, 4.0, 2.0), 6.0) - 3.0) - 1.0, 0.0, 1.0);
	return v * mix(vec3(1.0), k, s);
}
// red, orange, yellow, green, cyan, blue (220 degrees), then back to red
// through a short warm white: never through magenta or violet
vec3 spectrum(float h) {
	const float span = 0.84;
	if (h < span) return hsv(h / span * (220.0 / 360.0), 0.55, 1.0);
	float q = (h - span) / (1.0 - span);
	vec3 blue = hsv(220.0 / 360.0, 0.55, 1.0);
	vec3 warm = vec3(1.0, 0.97, 0.92);
	vec3 red = hsv(0.0, 0.55, 1.0);
	return q < 0.5 ? mix(blue, warm, q * 2.0) : mix(warm, red, q * 2.0 - 1.0);
}
void main() {
	float d = sdf(v_px);
	float s = u_scale;
	if (d > 0.5) {
		float ds = max(sdf(v_px - vec2(0.0, 4.0 * s)), 0.0) / (13.0 * s);
		float a = mix(0.07, 0.12, u_dark) * exp(-ds * ds) * smoothstep(0.0, 1.5, d);
		o = vec4(vec3(0.0), a);
		return;
	}
	float inside = clamp(0.5 - d, 0.0, 1.0);
	vec2 c = u_box.xy + u_box.zw * 0.5;
	vec2 n = outward(v_px);
	float e = -d;
	float t = 1.0 - clamp(e / max(u_ring * 0.5, 1.0), 0.0, 1.0);
	// the glass: a veil of white (premultiplied)
	float ga = mix(0.5, 0.07, u_dark);
	vec4 col = vec4(vec3(ga), ga);
	// the light through it
	vec2 dd = v_px - c;
	float h = fract(atan(dd.y, dd.x) / 6.2831853 + 0.5);
	float off = (length(dd) - (u_box.z * 0.5 - u_ring * 0.5)) / (u_ring * 0.5);
	float sa = mix(0.6, 0.75, u_dark) * exp(-pow((off - 0.3) / 0.3, 2.0));
	col = vec4(spectrum(h) * sa, sa) + col * (1.0 - sa);
	// lit from above along the rims, a faint shade below
	float top = clamp(-n.y, 0.0, 1.0);
	float line = exp(-e / (1.2 * s));
	float l = mix(1.0, 0.5, u_dark) * (0.55 * line * (0.35 + 0.65 * top) + 0.10 * t * t);
	col += vec4(vec3(l), l);
	col.rgb -= vec3(0.05) * line * clamp(n.y, 0.0, 1.0) * col.a;
	o = clamp(col, 0.0, 1.0) * inside;
}`

/// dual Kawase's way back up: eight taps (the four sides at twice the offset, the
/// four corners at one, the corners counting double), from a smaller copy to a larger
UP_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform sampler2D u_tex;
uniform vec2 u_texel;   // one source pixel, times the reach
uniform vec2 u_screen;
void main() {
	vec2 uv = vec2(v_px.x / u_screen.x, 1.0 - v_px.y / u_screen.y);
	vec4 c = texture(u_tex, uv + vec2(-2.0, 0.0) * u_texel);
	c += texture(u_tex, uv + vec2(-1.0, 1.0) * u_texel) * 2.0;
	c += texture(u_tex, uv + vec2(0.0, 2.0) * u_texel);
	c += texture(u_tex, uv + vec2(1.0, 1.0) * u_texel) * 2.0;
	c += texture(u_tex, uv + vec2(2.0, 0.0) * u_texel);
	c += texture(u_tex, uv + vec2(1.0, -1.0) * u_texel) * 2.0;
	c += texture(u_tex, uv + vec2(0.0, -2.0) * u_texel);
	c += texture(u_tex, uv + vec2(-1.0, -1.0) * u_texel) * 2.0;
	o = c / 12.0;
}`

/// a pane of glass: what is behind it (the page as it is, or blurred), under a
/// tint. A rectangle: flat, with no corner to round. u_a is how far it has come in.
PANE_FRAG :: `#version 300 es
precision highp float;
in vec2 v_px;
out vec4 o;
uniform sampler2D u_scene;
uniform sampler2D u_blurred;
uniform vec2 u_screen;
uniform vec4 u_tint;      // straight alpha
uniform float u_frost;    // 0 the page as it is, 1 the blurred copy
uniform float u_a;
void main() {
	vec2 uv = vec2(v_px.x / u_screen.x, 1.0 - v_px.y / u_screen.y);
	vec3 bg = mix(texture(u_scene, uv).rgb, texture(u_blurred, uv).rgb, u_frost);
	vec3 col = mix(bg, u_tint.rgb, u_tint.a);
	o = vec4(col, 1.0) * u_a;
}`

compile :: proc(frag: string, vert := VERT) -> Program {
	sh :: proc(kind: u32, src: string) -> u32 {
		s := gl.CreateShader(kind)
		cs := strings.clone_to_cstring(src, context.temp_allocator)
		gl.ShaderSource(s, 1, &cs, nil)
		gl.CompileShader(s)
		ok: i32
		gl.GetShaderiv(s, gl.COMPILE_STATUS, &ok)
		if ok == 0 {
			buf: [2048]u8
			n: i32
			gl.GetShaderInfoLog(s, len(buf), &n, &buf[0])
			panic(string(buf[:n]))
		}
		return s
	}
	p := gl.CreateProgram()
	gl.AttachShader(p, sh(gl.VERTEX_SHADER, vert))
	gl.AttachShader(p, sh(gl.FRAGMENT_SHADER, frag))
	gl.BindAttribLocation(p, 0, "a_pos")
	gl.LinkProgram(p)
	ok: i32
	gl.GetProgramiv(p, gl.LINK_STATUS, &ok)
	if ok == 0 do panic("a shader did not link")
	return {id = p}
}

loc :: proc(p: ^Program, name: string) -> i32 {
	if l, ok := p.locs[name]; ok do return l
	l := gl.GetUniformLocation(p.id, strings.clone_to_cstring(name, context.temp_allocator))
	p.locs[name] = l
	return l
}

/// Iris's own GL is a software renderer (llvmpipe, softpipe): every frame of
/// the glass is drawn by the CPU, so frames are paced (browser_page_frame)
rnd_software: bool
rnd_renderer: string

renderer_init :: proc(d: egl.Display) {
	rnd.egl_display = d
	if r := gl.GetString(gl.RENDERER); r != nil {
		rnd_renderer = strings.clone(string(r))
		low := strings.to_lower(rnd_renderer, context.temp_allocator)
		rnd_software = strings.contains(low, "llvmpipe") || strings.contains(low, "softpipe") || strings.contains(low, "swrast") || strings.contains(low, "software") || strings.contains(low, "swiftshader")
		if rnd_software {
			fmt.eprintfln("iris: Iris's own drawing runs on a SOFTWARE renderer (%s): the window will use a lot of CPU; the Flatpak needs --device=dri and the GL runtime for your GPU (flatpak info shows the runtime's GL extensions)", rnd_renderer)
		} else if env("IRIS_PERF") == "1" {
			fmt.eprintfln("iris: GL renderer %s", rnd_renderer)
		}
		diag_log("GL renderer: %s%s", rnd_renderer, rnd_software ? " (software)" : "")
	}
	rnd.create_image = auto_cast egl.GetProcAddress("eglCreateImageKHR")
	rnd.destroy_image = auto_cast egl.GetProcAddress("eglDestroyImageKHR")
	rnd.target_texture = auto_cast egl.GetProcAddress("glEGLImageTargetTexture2DOES")
	rnd.query_formats = auto_cast egl.GetProcAddress("eglQueryDmaBufFormatsEXT")
	rnd.query_modifiers = auto_cast egl.GetProcAddress("eglQueryDmaBufModifiersEXT")
	rnd.fill = compile(FILL_FRAG)
	rnd.tex = compile(TEX_FRAG)
	rnd.glass = compile(GLASS_FRAG)
	rnd.paper = compile(PAPER_FRAG)
	rnd.ring = compile(RING_FRAG)
	rnd.dots = compile(DOTS_FRAG)
	rnd.grain = compile(GRAIN_FRAG)
	rnd.down = compile(DOWN_FRAG)
	rnd.up = compile(UP_FRAG)
	rnd.pane = compile(PANE_FRAG)
	quad := [8]f32{0, 0, 1, 0, 0, 1, 1, 1}
	gl.GenVertexArrays(1, &rnd.vao)
	gl.BindVertexArray(rnd.vao)
	gl.GenBuffers(1, &rnd.vbo)
	gl.BindBuffer(gl.ARRAY_BUFFER, rnd.vbo)
	gl.BufferData(gl.ARRAY_BUFFER, size_of(quad), &quad[0], gl.STATIC_DRAW)
	gl.EnableVertexAttribArray(0)
	gl.VertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0)
	gl.GenFramebuffers(3, &rnd.scene_fbo[0])
	gl.GenTextures(3, &rnd.scene_tex[0])
	rnd.pointer = {-1, -1}
}

// ---------------------------------------------------------------- frames

/// starts a frame of sw × sh pixels: drawing goes into the scene
frame_begin :: proc(sw, sh: i32, scale: f64) {
	rnd.sw, rnd.sh, rnd.scale = sw, sh, f32(scale)
	for i in 0 ..< 3 {
		w, h := max(1, sw >> uint(i)), max(1, sh >> uint(i))
		if rnd.sizes[i] == {w, h} do continue
		rnd.sizes[i] = {w, h}
		gl.BindTexture(gl.TEXTURE_2D, rnd.scene_tex[i])
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
		gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.scene_fbo[i])
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, rnd.scene_tex[i], 0)
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.scene_fbo[0])
	gl.Viewport(0, 0, sw, sh)
	gl.Enable(gl.BLEND)
	gl.BlendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA) // premultiplied
	gl.ClearColor(0, 0, 0, 0)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	gl.BindVertexArray(rnd.vao)
}

/// the scene is done: it goes on screen. (The blur behind the panes of glass is
/// made later, by the first pane that is drawn over a page and only when the page
/// or the pane changed: glass.odin, blur_scene. blur is kept for the callers.)
frame_scene_done :: proc(blur := true) {
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.target_fbo)
	gl.Viewport(0, 0, rnd.sw, rnd.sh)
	gl.Enable(gl.BLEND)
	draw_texture({id = rnd.scene_tex[0], w = rnd.sw, h = rnd.sh, premultiplied = true}, 0, 0, f32(rnd.sw) / rnd.scale, f32(rnd.sh) / rnd.scale, flip = true)
}

// ---------------------------------------------------------------- drawing (logical pixels)

@(private="file") common :: proc(p: ^Program, x, y, w, h: f32, margin: f32 = 0) {
	s := rnd.scale
	gl.UseProgram(p.id)
	m := margin * s
	gl.Uniform4f(loc(p, "u_rect"), x * s - m, y * s - m, w * s + 2 * m, h * s + 2 * m)
	gl.Uniform4f(loc(p, "u_box"), x * s, y * s, w * s, h * s)
	gl.Uniform2f(loc(p, "u_screen"), f32(rnd.sw), f32(rnd.sh))
}

/// a canvas of dots (the grid of a flow editor), one cheap quad: step and
/// radius in logical pixels
draw_dots :: proc(x, y, w, h, step, radius: f32, color: [4]f32) {
	p := &rnd.dots
	common(p, x, y, w, h)
	c := premul(color)
	gl.Uniform4f(loc(p, "u_color"), c.r, c.g, c.b, c.a)
	gl.Uniform1f(loc(p, "u_step"), step * rnd.scale)
	gl.Uniform1f(loc(p, "u_r"), radius * rnd.scale)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
}

/// the grain of paper over a rectangle (ink at a very low alpha; still)
draw_grain :: proc(x, y, w, h: f32, alpha: f32) {
	p := &rnd.grain
	common(p, x, y, w, h)
	c := premul({tk.ink.r, tk.ink.g, tk.ink.b, alpha})
	gl.Uniform4f(loc(p, "u_color"), c.r, c.g, c.b, c.a)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
}

/// the sheet behind everything (the wash and the grid), made once for this
/// window size, scale and theme and copied here: one textured quad a frame,
/// the same cost as a flat fill
@(private="file") paper: struct {
	tex, fbo: u32,
	w, h:     i32,
	scale:    f32,
	pal:      Palette_Name,
	made:     u64, // how many times it was made (a check)
}

paper_made :: proc() -> u64 { return paper.made }

@(private="file") paper_ensure :: proc() {
	if paper.tex != 0 && paper.w == rnd.sw && paper.h == rnd.sh && paper.scale == rnd.scale && paper.pal == palette_cur do return
	if paper.tex == 0 {
		gl.GenTextures(1, &paper.tex)
		gl.GenFramebuffers(1, &paper.fbo)
	}
	if paper.w != rnd.sw || paper.h != rnd.sh {
		gl.BindTexture(gl.TEXTURE_2D, paper.tex)
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, rnd.sw, rnd.sh, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
		gl.BindFramebuffer(gl.FRAMEBUFFER, paper.fbo)
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, paper.tex, 0)
	}
	paper.w, paper.h, paper.scale, paper.pal = rnd.sw, rnd.sh, rnd.scale, palette_cur
	paper.made += 1
	gl.BindFramebuffer(gl.FRAMEBUFFER, paper.fbo)
	gl.Viewport(0, 0, rnd.sw, rnd.sh)
	gl.Disable(gl.BLEND)
	p := &rnd.paper
	gl.UseProgram(p.id)
	gl.Uniform4f(loc(p, "u_rect"), 0, 0, f32(rnd.sw), f32(rnd.sh))
	gl.Uniform2f(loc(p, "u_screen"), f32(rnd.sw), f32(rnd.sh))
	gl.Uniform4f(loc(p, "u_c0"), tk.wash[0].r, tk.wash[0].g, tk.wash[0].b, 1)
	gl.Uniform4f(loc(p, "u_c1"), tk.wash[1].r, tk.wash[1].g, tk.wash[1].b, 1)
	gl.Uniform4f(loc(p, "u_c2"), tk.wash[2].r, tk.wash[2].g, tk.wash[2].b, 1)
	gl.Uniform4f(loc(p, "u_grid"), tk.grid.r, tk.grid.g, tk.grid.b, tk.grid.a)
	gl.Uniform2f(loc(p, "u_cell"), CW * rnd.scale, CH * rnd.scale)
	gl.BindVertexArray(rnd.vao)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
	gl.Enable(gl.BLEND)
	// back into the scene
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.scene_fbo[0])
}

/// the backdrop behind everything: the sheet of grid paper with its wash
draw_dawn :: proc() {
	if .Paper in glass.old {
		draw_fill(0, 0, f32(rnd.sw) / rnd.scale, f32(rnd.sh) / rnd.scale, 0, tk.wash[0], tk.wash[2])
		return
	}
	paper_ensure()
	// a copy of the texture into the scene (both are framebuffers drawn the same way up):
	// a blit, not a shader pass, so it is the cheapest thing a frame can do for a backdrop
	gl.BindFramebuffer(gl.READ_FRAMEBUFFER, paper.fbo)
	gl.BindFramebuffer(gl.DRAW_FRAMEBUFFER, rnd.scene_fbo[0])
	gl.Disable(gl.SCISSOR_TEST)
	gl.BlitFramebuffer(0, 0, rnd.sw, rnd.sh, 0, 0, rnd.sw, rnd.sh, gl.COLOR_BUFFER_BIT, gl.NEAREST)
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.scene_fbo[0])
}

premul :: proc(c: [4]f32) -> [4]f32 { return {c.r * c.a, c.g * c.a, c.b * c.a, c.a} }

/// a rounded rectangle, one colour or top to bottom; soft > 0 makes it a shadow
draw_fill :: proc(x, y, w, h, radius: f32, top: [4]f32, bottom: Maybe([4]f32) = nil, soft: f32 = 0) {
	p := &rnd.fill
	common(p, x, y, w, h, soft * 2)
	a := premul(top)
	b := premul(bottom.? or_else top)
	gl.Uniform4f(loc(p, "u_color"), a.r, a.g, a.b, a.a)
	gl.Uniform4f(loc(p, "u_color2"), b.r, b.g, b.b, b.a)
	// the design is square: only a disc (a dot, a mark) keeps its round
	rr := (abs(w - h) < 1.5 && radius >= w / 2 - 1) ? min(radius, min(w, h) / 2) : f32(0)
	gl.Uniform1f(loc(p, "u_radius"), rr * rnd.scale)
	gl.Uniform1f(loc(p, "u_soft"), soft * rnd.scale)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
}

draw_texture :: proc(t: Texture, x, y, w, h: f32, radius: f32 = 0, alpha: f32 = 1, flip := false) {
	if t.id == 0 do return
	p := &rnd.tex
	common(p, x, y, w, h)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, t.id)
	gl.Uniform1i(loc(p, "u_tex"), 0)
	gl.Uniform1f(loc(p, "u_alpha"), alpha)
	gl.Uniform1f(loc(p, "u_flip"), flip ? 1 : 0)
	gl.Uniform1f(loc(p, "u_bgra"), t.bgra ? 1 : 0)
	gl.Uniform1f(loc(p, "u_premul"), t.premultiplied ? 1 : 0)
	gl.Uniform1f(loc(p, "u_radius"), min(radius, min(w, h) / 2) * rnd.scale)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
}

/// a pane of glass over what the scene has behind (x, y, w, h): flat, square,
/// translucent, with the ASCII border (glass.odin). The old Liquid Glass shader
/// (GLASS_FRAG) is only compiled, by the check that every shader builds.
draw_glass :: proc(x, y, w, h: f32, g: Glass) {
	if w < 1 || h < 1 || g.ring > 0 do return
	glass_px(x, y, w, h, g)
}

// ---------------------------------------------------------------- the blur and the panes

@(private="file") glass_fbo, glass_tex: [3]u32
@(private="file") glass_sz: [3][2]i32
@(private="file") glass_levels: int

@(private="file") glass_sizes :: proc() {
	for i in 0 ..< 3 {
		w, h := max(1, rnd.sw >> uint(i + 1)), max(1, rnd.sh >> uint(i + 1))
		if glass_sz[i] == {w, h} && glass_tex[i] != 0 do continue
		if glass_tex[i] == 0 {
			gl.GenTextures(1, &glass_tex[i])
			gl.GenFramebuffers(1, &glass_fbo[i])
		}
		glass_sz[i] = {w, h}
		gl.BindTexture(gl.TEXTURE_2D, glass_tex[i])
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
		gl.BindFramebuffer(gl.FRAMEBUFFER, glass_fbo[i])
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, glass_tex[i], 0)
	}
}

@(private="file") pass :: proc(p: ^Program, src: u32, src_size, dst_size: [2]i32, reach: f32) {
	gl.UseProgram(p.id)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, src)
	gl.Uniform1i(loc(p, "u_tex"), 0)
	gl.Uniform2f(loc(p, "u_texel"), reach / f32(src_size.x), reach / f32(src_size.y))
	gl.Uniform2f(loc(p, "u_screen"), f32(dst_size.x), f32(dst_size.y))
	gl.Uniform4f(loc(p, "u_rect"), 0, 0, f32(dst_size.x), f32(dst_size.y))
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
}

/// the scene, blurred, in copies a half, a quarter and an eighth its size. Low:
/// down to a quarter (two passes of a 5 tap filter). Full: down to an eighth and
/// back up to a half (five passes), a wider and smoother blur. reach scales the
/// filter's offset (a theme's blur). Draws nothing on screen.
blur_scene :: proc(mode: Glass_Mode, reach: f32) {
	if mode == .Off do return
	glass_sizes()
	glass_levels = mode == .Full ? 3 : 2
	gl.Disable(gl.SCISSOR_TEST)
	gl.Disable(gl.BLEND)
	src, src_size := rnd.scene_tex[0], [2]i32{rnd.sw, rnd.sh}
	for i in 0 ..< glass_levels {
		gl.BindFramebuffer(gl.FRAMEBUFFER, glass_fbo[i])
		gl.Viewport(0, 0, glass_sz[i].x, glass_sz[i].y)
		pass(&rnd.down, src, src_size, glass_sz[i], reach)
		src, src_size = glass_tex[i], glass_sz[i]
	}
	if mode == .Full {
		for i := glass_levels - 2; i >= 0; i -= 1 {
			gl.BindFramebuffer(gl.FRAMEBUFFER, glass_fbo[i])
			gl.Viewport(0, 0, glass_sz[i].x, glass_sz[i].y)
			pass(&rnd.up, glass_tex[i + 1], glass_sz[i + 1], glass_sz[i], reach)
		}
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.target_fbo)
	gl.Viewport(0, 0, rnd.sw, rnd.sh)
	gl.Enable(gl.BLEND)
	apply_clip()
}

/// the copy a pane samples: the one the blur ended in
@(private="file") blur_result :: proc() -> u32 {
	return glass_levels == 3 ? glass_tex[0] : glass_tex[glass_levels - 1]
}

/// the darkest and lightest colour behind a rectangle (logical pixels), read
/// from the smallest copy of the blur (a few hundred bytes)
backdrop_extremes :: proc(r: [4]f32) -> (dark, light: [3]f32, ok: bool) {
	if glass_levels == 0 do return
	k := glass_levels - 1
	sz := glass_sz[k]
	fx, fy := f32(sz.x) / f32(rnd.sw), f32(sz.y) / f32(rnd.sh)
	s := rnd.scale
	x0 := clamp(i32(math.floor(r.x * s * fx)), 0, sz.x - 1)
	x1 := clamp(i32(math.ceil((r.x + r.z) * s * fx)), x0 + 1, sz.x)
	// rows count from the bottom of the copy
	y0 := clamp(sz.y - i32(math.ceil((r.y + r.w) * s * fy)), 0, sz.y - 1)
	y1 := clamp(sz.y - i32(math.floor(r.y * s * fy)), y0 + 1, sz.y)
	w, h := x1 - x0, y1 - y0
	if w <= 0 || h <= 0 || w * h > 1 << 18 do return
	px := make([]u8, int(w * h * 4), context.temp_allocator)
	gl.BindFramebuffer(gl.FRAMEBUFFER, glass_fbo[k])
	gl.ReadPixels(x0, y0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, &px[0])
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.target_fbo)
	return pixel_extremes(px)
}

/// the ground of a pane: the scene (or its blur) under a tint, over a rectangle
draw_pane_gl :: proc(x, y, w, h: f32, tint: [4]f32, blurred: bool, a: f32) {
	p := &rnd.pane
	common(p, x, y, w, h)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, rnd.scene_tex[0])
	gl.ActiveTexture(gl.TEXTURE1)
	gl.BindTexture(gl.TEXTURE_2D, blurred ? blur_result() : rnd.scene_tex[0])
	gl.Uniform1i(loc(p, "u_scene"), 0)
	gl.Uniform1i(loc(p, "u_blurred"), 1)
	gl.Uniform4f(loc(p, "u_tint"), tint.r, tint.g, tint.b, tint.a)
	gl.Uniform1f(loc(p, "u_frost"), blurred ? 1 : 0)
	gl.Uniform1f(loc(p, "u_a"), a)
	gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
	gl.ActiveTexture(gl.TEXTURE0)
}

// ---------------------------------------------------------------- textures

/// a software frame (BGRA, premultiplied) into a texture
texture_upload :: proc(t: ^Texture, data: rawptr, w, h, stride: i32) {
	if t.id == 0 || !t.owned {
		gl.GenTextures(1, &t.id)
		t.owned = true
	}
	gl.BindTexture(gl.TEXTURE_2D, t.id)
	gl.PixelStorei(gl.UNPACK_ROW_LENGTH, stride / 4)
	if t.w != w || t.h != h {
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, data)
	} else {
		gl.TexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, data)
	}
	gl.PixelStorei(gl.UNPACK_ROW_LENGTH, 0)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	t.w, t.h, t.bgra, t.premultiplied = w, h, true, true
}


/// a buffer's format modifier that says there is none (drm_fourcc.h)
DRM_FORMAT_MOD_INVALID :: u64(0x00ffffffffffffff)

image_free :: proc(im: Imported) {
	t := im.tex
	if t != 0 do gl.DeleteTextures(1, &t)
	if im.image != nil && rnd.destroy_image != nil do rnd.destroy_image(rnd.egl_display, im.image)
}

texture_free :: proc(t: ^Texture) {
	if t.owned && t.id != 0 do gl.DeleteTextures(1, &t.id)
	t^ = {}
}

/// a C string for one call (freed with the frame's temporary memory)
cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

@(private="file") _m :: math.PI

// ---------------------------------------------------------------- clipping

@(private="file") clips: [dynamic][4]i32

/// what follows is drawn only inside r (logical pixels); clips nest
clip_push :: proc(r: [4]f32) {
	s := rnd.scale
	x0 := i32(math.floor(r.x * s))
	y0 := i32(math.floor(r.y * s))
	x1 := i32(math.ceil((r.x + r.z) * s))
	y1 := i32(math.ceil((r.y + r.w) * s))
	if len(clips) > 0 {
		p := clips[len(clips) - 1]
		x0, y0 = max(x0, p.x), max(y0, p.y)
		x1, y1 = min(x1, p.z), min(y1, p.w)
	}
	append(&clips, [4]i32{x0, y0, max(x0, x1), max(y0, y1)})
	apply_clip()
}

clip_pop :: proc() {
	if len(clips) > 0 do pop(&clips)
	apply_clip()
}

@(private="file") apply_clip :: proc() {
	if len(clips) == 0 {
		gl.Disable(gl.SCISSOR_TEST)
		return
	}
	c := clips[len(clips) - 1]
	gl.Enable(gl.SCISSOR_TEST)
	// GL counts rows from the bottom
	gl.Scissor(c.x, rnd.sh - c.w, c.z - c.x, c.w - c.y)
}

// ---------------------------------------------------------------- the chrome's layer

/// the chrome drawn once into a layer of its own and copied while only the
/// page changes (a video playing redraws no glass, no text, no icons)
@(private="file") Layer :: struct {
	fbo, tex: u32,
	w, h:     i32,
	saved:    u32,
}
@(private="file") layer: Layer

/// what follows (the chrome) goes into its layer, cleared
layer_begin :: proc() {
	if layer.fbo == 0 {
		gl.GenFramebuffers(1, &layer.fbo)
		gl.GenTextures(1, &layer.tex)
	}
	if layer.w != rnd.sw || layer.h != rnd.sh {
		layer.w, layer.h = rnd.sw, rnd.sh
		gl.BindTexture(gl.TEXTURE_2D, layer.tex)
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, layer.w, layer.h, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST)
		gl.BindFramebuffer(gl.FRAMEBUFFER, layer.fbo)
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, layer.tex, 0)
	}
	layer.saved = rnd.target_fbo
	rnd.target_fbo = layer.fbo
	gl.BindFramebuffer(gl.FRAMEBUFFER, layer.fbo)
	gl.Viewport(0, 0, rnd.sw, rnd.sh)
	gl.ClearColor(0, 0, 0, 0)
	gl.Clear(gl.COLOR_BUFFER_BIT)
}

/// the layer done: back to the frame, and the layer onto it
layer_end :: proc() {
	rnd.target_fbo = layer.saved
	gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.target_fbo)
	gl.Viewport(0, 0, rnd.sw, rnd.sh)
	layer_copy()
}

/// the layer as last drawn onto the frame; false when it does not fit it
layer_copy :: proc() -> bool {
	if layer.tex == 0 || layer.w != rnd.sw || layer.h != rnd.sh do return false
	draw_texture({id = layer.tex, w = layer.w, h = layer.h, premultiplied = true}, 0, 0, f32(rnd.sw) / rnd.scale, f32(rnd.sh) / rnd.scale, flip = true)
	return true
}

// ---------------------------------------------------------------- the ring

@(private="file") Ring_Cache :: struct {
	fbo, tex: u32,
	px:       i32, // its diameter in device pixels
	dark:     bool,
	scale:    f32,
}
@(private="file") ring_cache: Ring_Cache

RING_MARGIN :: f32(24) // room for its shadow

/// the Iris ring of diameter d (logical) centred at (cx, cy): drawn into its
/// texture only when its size or the theme changed, then copied
draw_ring :: proc(cx, cy, d: f32) {
	s := rnd.scale
	px := i32(math.round(d * s))
	if px < 8 do return
	m := RING_MARGIN
	full := i32(math.ceil((d + 2 * m) * s))
	c := &ring_cache
	if c.tex == 0 || c.px != px || c.dark != theme.dark || c.scale != s {
		if c.fbo == 0 {
			gl.GenFramebuffers(1, &c.fbo)
			gl.GenTextures(1, &c.tex)
		}
		c.px, c.dark, c.scale = px, theme.dark, s
		gl.BindTexture(gl.TEXTURE_2D, c.tex)
		gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, full, full, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
		gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
		gl.BindFramebuffer(gl.FRAMEBUFFER, c.fbo)
		gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, c.tex, 0)
		gl.Viewport(0, 0, full, full)
		gl.ClearColor(0, 0, 0, 0)
		gl.Clear(gl.COLOR_BUFFER_BIT)
		gl.Disable(gl.SCISSOR_TEST)
		p := &rnd.ring
		gl.UseProgram(p.id)
		gl.Uniform4f(loc(p, "u_rect"), 0, 0, f32(full), f32(full))
		gl.Uniform4f(loc(p, "u_box"), m * s, m * s, f32(px), f32(px))
		gl.Uniform2f(loc(p, "u_screen"), f32(full), f32(full))
		gl.Uniform1f(loc(p, "u_radius"), f32(px) / 2)
		gl.Uniform1f(loc(p, "u_ring"), f32(px) * 0.14)
		gl.Uniform1f(loc(p, "u_dark"), theme.dark ? 1 : 0)
		gl.Uniform1f(loc(p, "u_scale"), s)
		gl.Disable(gl.BLEND)
		gl.DrawArrays(gl.TRIANGLE_STRIP, 0, 4)
		gl.Enable(gl.BLEND)
		gl.BindFramebuffer(gl.FRAMEBUFFER, rnd.target_fbo)
		gl.Viewport(0, 0, rnd.sw, rnd.sh)
		apply_clip()
	}
	side := f32(full) / s
	draw_texture({id = c.tex, w = full, h = full, premultiplied = true}, cx - d / 2 - m, cy - d / 2 - m, side, side, flip = true)
}
