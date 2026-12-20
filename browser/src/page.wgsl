// A page: CEF's texture, pixel for pixel, in a rectangle with rounded corners.
// Where the texture is smaller than the rectangle (while resizing), white.

struct Uniforms {
    dest: vec2<f32>,
    tex: vec2<f32>,
    radius: f32,
};

@group(0) @binding(0) var page: texture_2d<f32>;
@group(0) @binding(1) var page_sampler: sampler;
@group(0) @binding(2) var<uniform> u: Uniforms;

struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) px: vec2<f32>,
};

@vertex
fn vs(@builtin(vertex_index) i: u32) -> Out {
    let corner = vec2<f32>(f32(i & 1u), f32(i >> 1u));
    var out: Out;
    out.position = vec4<f32>(corner.x * 2.0 - 1.0, 1.0 - corner.y * 2.0, 0.0, 1.0);
    out.px = corner * u.dest;
    return out;
}

@fragment
fn fs(in: Out) -> @location(0) vec4<f32> {
    let half = u.dest * 0.5;
    let q = abs(in.px - half) - (half - vec2<f32>(u.radius));
    let d = length(max(q, vec2<f32>(0.0))) + min(max(q.x, q.y), 0.0) - u.radius;
    let coverage = clamp(0.5 - d, 0.0, 1.0);
    let sampled = textureSampleLevel(page, page_sampler, in.px / max(u.tex, vec2<f32>(1.0)), 0.0);
    let inside = all(in.px < u.tex);
    let color = select(vec4<f32>(1.0), vec4<f32>(sampled.rgb, 1.0), inside);
    return vec4<f32>(color.rgb * coverage, coverage);
}
