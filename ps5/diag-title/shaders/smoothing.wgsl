// SMAA 1x (smaa.rs): Enhanced Subpixel Morphological Antialiasing, a
// WGSL port of the luma edge detection, blending weights (with corner
// detection, without the diagonal search) and neighbourhood blending of
// SMAA.hlsl, at its High preset.
//
// Copyright (C) 2013 Jorge Jimenez, Jose I. Echevarria, Belen Masia,
// Fernando Navarro and Diego Gutierrez (http://www.iryoku.com/smaa/).
// MIT licence: Permission is hereby granted, free of charge, to any person
// obtaining a copy of this software and associated documentation files
// (the "Software"), to deal in the Software without restriction,
// including without limitation the rights to use, copy, modify, merge,
// publish, distribute, sublicense, and/or sell copies of the Software,
// and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions: The above copyright notice and
// this permission notice shall be included in all copies or substantial
// portions of the Software. As clarification, there is no requirement
// that the copyright notice and permission be included in binary
// distributions of the Software. THE SOFTWARE IS PROVIDED "AS IS",
// WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
// LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
// PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
// HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN
// AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
// CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

struct Smaa {
    // 1 / width, 1 / height, width, height (SMAA_RT_METRICS).
    metrics: vec4<f32>,
};

@group(0) @binding(0) var<uniform> smaa: Smaa;
// The picture (an sRGB view: read as linear).
@group(0) @binding(1) var colour_tex: texture_2d<f32>;
@group(0) @binding(2) var edges_tex: texture_2d<f32>;
@group(0) @binding(3) var area_tex: texture_2d<f32>;
@group(0) @binding(4) var search_tex: texture_2d<f32>;
@group(0) @binding(5) var blend_tex: texture_2d<f32>;
@group(0) @binding(6) var linear_sampler: sampler;

const THRESHOLD: f32 = 0.1;
const MAX_SEARCH_STEPS: f32 = 16.0;
const CORNER_ROUNDING_NORM: f32 = 0.25;
const LOCAL_CONTRAST_ADAPTATION_FACTOR: f32 = 2.0;
const AREATEX_MAX_DISTANCE: f32 = 16.0;
const AREATEX_PIXEL_SIZE: vec2<f32> = vec2<f32>(1.0 / 160.0, 1.0 / 560.0);
const AREATEX_SUBTEX_SIZE: f32 = 1.0 / 7.0;
const SEARCHTEX_SIZE: vec2<f32> = vec2<f32>(66.0, 33.0);
const SEARCHTEX_PACKED_SIZE: vec2<f32> = vec2<f32>(64.0, 16.0);

struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn vs_full(@builtin(vertex_index) i: u32) -> Out {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    var out: Out;
    out.position = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
    out.uv = vec2<f32>(p.x, 1.0 - p.y);
    return out;
}

// ---- First pass: edges, from the picture's luma in gamma. ----

fn luma_at(uv: vec2<f32>) -> f32 {
    let c = textureSampleLevel(colour_tex, linear_sampler, uv, 0.0).rgb;
    // Linear (the sRGB view) back to roughly what the screen shows.
    return sqrt(dot(c, vec3<f32>(0.2126, 0.7152, 0.0722)));
}

@fragment
fn fs_edges(in: Out) -> @location(0) vec4<f32> {
    let m = smaa.metrics;
    // Point samples: at pixel centres the linear sampler reads one texel.
    let uv = (floor(in.position.xy) + 0.5) * m.xy;
    let l = luma_at(uv);
    let left = luma_at(uv + vec2<f32>(-m.x, 0.0));
    let top = luma_at(uv + vec2<f32>(0.0, -m.y));
    var delta = vec4<f32>(abs(vec2<f32>(l) - vec2<f32>(left, top)), 0.0, 0.0);
    var edges = step(vec2<f32>(THRESHOLD), delta.xy);
    if (dot(edges, vec2<f32>(1.0)) == 0.0) {
        discard;
    }
    let right = luma_at(uv + vec2<f32>(m.x, 0.0));
    let bottom = luma_at(uv + vec2<f32>(0.0, m.y));
    delta = vec4<f32>(delta.xy, abs(vec2<f32>(l) - vec2<f32>(right, bottom)));
    var max_delta = max(delta.xy, delta.zw);
    let leftleft = luma_at(uv + vec2<f32>(-2.0 * m.x, 0.0));
    let toptop = luma_at(uv + vec2<f32>(0.0, -2.0 * m.y));
    let far_delta = abs(vec2<f32>(left, top) - vec2<f32>(leftleft, toptop));
    max_delta = max(max_delta, far_delta);
    let final_delta = max(max_delta.x, max_delta.y);
    edges *= step(vec2<f32>(final_delta), LOCAL_CONTRAST_ADAPTATION_FACTOR * delta.xy);
    return vec4<f32>(edges, 0.0, 0.0);
}

// ---- Second pass: blending weights. ----

fn edges_at(uv: vec2<f32>) -> vec2<f32> {
    return textureSampleLevel(edges_tex, linear_sampler, uv, 0.0).rg;
}

fn edges_off(uv: vec2<f32>, off: vec2<f32>) -> vec2<f32> {
    return edges_at(uv + off * smaa.metrics.xy);
}

fn search_length(e: vec2<f32>, offset: f32) -> f32 {
    var scale = SEARCHTEX_SIZE * vec2<f32>(0.5, -1.0);
    var bias = SEARCHTEX_SIZE * vec2<f32>(offset, 1.0);
    scale += vec2<f32>(-1.0, 1.0);
    bias += vec2<f32>(0.5, -0.5);
    scale /= SEARCHTEX_PACKED_SIZE;
    bias /= SEARCHTEX_PACKED_SIZE;
    return textureSampleLevel(search_tex, linear_sampler, scale * e + bias, 0.0).r;
}

fn search_x_left(start: vec2<f32>, end: f32) -> f32 {
    var uv = start;
    var e = vec2<f32>(0.0, 1.0);
    while (uv.x > end && e.g > 0.8281 && e.r == 0.0) {
        e = edges_at(uv);
        uv -= vec2<f32>(2.0, 0.0) * smaa.metrics.xy;
    }
    let offset = -(255.0 / 127.0) * search_length(e, 0.0) + 3.25;
    return smaa.metrics.x * offset + uv.x;
}

fn search_x_right(start: vec2<f32>, end: f32) -> f32 {
    var uv = start;
    var e = vec2<f32>(0.0, 1.0);
    while (uv.x < end && e.g > 0.8281 && e.r == 0.0) {
        e = edges_at(uv);
        uv += vec2<f32>(2.0, 0.0) * smaa.metrics.xy;
    }
    let offset = -(255.0 / 127.0) * search_length(e, 0.5) + 3.25;
    return -smaa.metrics.x * offset + uv.x;
}

fn search_y_up(start: vec2<f32>, end: f32) -> f32 {
    var uv = start;
    var e = vec2<f32>(1.0, 0.0);
    while (uv.y > end && e.r > 0.8281 && e.g == 0.0) {
        e = edges_at(uv);
        uv -= vec2<f32>(0.0, 2.0) * smaa.metrics.xy;
    }
    let offset = -(255.0 / 127.0) * search_length(e.gr, 0.0) + 3.25;
    return smaa.metrics.y * offset + uv.y;
}

fn search_y_down(start: vec2<f32>, end: f32) -> f32 {
    var uv = start;
    var e = vec2<f32>(1.0, 0.0);
    while (uv.y < end && e.r > 0.8281 && e.g == 0.0) {
        e = edges_at(uv);
        uv += vec2<f32>(0.0, 2.0) * smaa.metrics.xy;
    }
    let offset = -(255.0 / 127.0) * search_length(e.gr, 0.5) + 3.25;
    return -smaa.metrics.y * offset + uv.y;
}

fn area(dist: vec2<f32>, e1: f32, e2: f32) -> vec2<f32> {
    var uv = vec2<f32>(AREATEX_MAX_DISTANCE) * round(4.0 * vec2<f32>(e1, e2)) + dist;
    uv = AREATEX_PIXEL_SIZE * uv + 0.5 * AREATEX_PIXEL_SIZE;
    // SMAA 1x: subpixel offset 0, so the first of the seven subtextures.
    uv.y = AREATEX_SUBTEX_SIZE * 0.0 + uv.y;
    return textureSampleLevel(area_tex, linear_sampler, uv, 0.0).rg;
}

fn corner_horizontal(weights: vec2<f32>, uv: vec4<f32>, d: vec2<f32>) -> vec2<f32> {
    let left_right = step(d.xy, d.yx);
    var rounding = (1.0 - CORNER_ROUNDING_NORM) * left_right;
    rounding /= left_right.x + left_right.y;
    var factor = vec2<f32>(1.0);
    factor.x -= rounding.x * edges_off(uv.xy, vec2<f32>(0.0, 1.0)).r;
    factor.x -= rounding.y * edges_off(uv.zw, vec2<f32>(1.0, 1.0)).r;
    factor.y -= rounding.x * edges_off(uv.xy, vec2<f32>(0.0, -2.0)).r;
    factor.y -= rounding.y * edges_off(uv.zw, vec2<f32>(1.0, -2.0)).r;
    return weights * clamp(factor, vec2<f32>(0.0), vec2<f32>(1.0));
}

fn corner_vertical(weights: vec2<f32>, uv: vec4<f32>, d: vec2<f32>) -> vec2<f32> {
    let left_right = step(d.xy, d.yx);
    var rounding = (1.0 - CORNER_ROUNDING_NORM) * left_right;
    rounding /= left_right.x + left_right.y;
    var factor = vec2<f32>(1.0);
    factor.x -= rounding.x * edges_off(uv.xy, vec2<f32>(1.0, 0.0)).g;
    factor.x -= rounding.y * edges_off(uv.zw, vec2<f32>(1.0, 1.0)).g;
    factor.y -= rounding.x * edges_off(uv.xy, vec2<f32>(-2.0, 0.0)).g;
    factor.y -= rounding.y * edges_off(uv.zw, vec2<f32>(-2.0, 1.0)).g;
    return weights * clamp(factor, vec2<f32>(0.0), vec2<f32>(1.0));
}

@fragment
fn fs_weights(in: Out) -> @location(0) vec4<f32> {
    let m = smaa.metrics;
    let uv = (floor(in.position.xy) + 0.5) * m.xy;
    let pix = uv * m.zw;
    let offset0 = m.xyxy * vec4<f32>(-0.25, -0.125, 1.25, -0.125) + uv.xyxy;
    let offset1 = m.xyxy * vec4<f32>(-0.125, -0.25, -0.125, 1.25) + uv.xyxy;
    let offset2 = m.xxyy * vec4<f32>(-2.0, 2.0, -2.0, 2.0) * MAX_SEARCH_STEPS + vec4<f32>(offset0.xz, offset1.yw);

    var weights = vec4<f32>(0.0);
    let e = textureSampleLevel(edges_tex, linear_sampler, uv, 0.0).rg;
    if (e.g > 0.0) {
        // An edge to the north: how far it runs left and right.
        var coords = vec3<f32>(search_x_left(offset0.xy, offset2.x), offset1.y, 0.0);
        var d = vec2<f32>(coords.x, 0.0);
        let e1 = edges_at(coords.xy).r;
        coords.z = search_x_right(offset0.zw, offset2.y);
        d.y = coords.z;
        d = abs(round(m.zz * d - pix.xx));
        let e2 = edges_off(coords.zy, vec2<f32>(1.0, 0.0)).r;
        var w = area(sqrt(d), e1, e2);
        coords.y = uv.y;
        w = corner_horizontal(w, coords.xyzy, d);
        weights = vec4<f32>(w, weights.zw);
    }
    if (e.r > 0.0) {
        // An edge to the west: how far it runs up and down.
        var coords = vec3<f32>(offset0.x, search_y_up(offset1.xy, offset2.z), 0.0);
        var d = vec2<f32>(coords.y, 0.0);
        let e1 = edges_at(coords.xy).g;
        coords.z = search_y_down(offset1.zw, offset2.w);
        d.y = coords.z;
        d = abs(round(m.ww * d - pix.yy));
        let e2 = edges_off(coords.xz, vec2<f32>(0.0, 1.0)).g;
        var w = area(sqrt(d), e1, e2);
        coords.x = uv.x;
        w = corner_vertical(w, coords.xyxz, d);
        weights = vec4<f32>(weights.xy, w);
    }
    return weights;
}

// ---- Third pass: each pixel blended with the neighbour its edge says. ----

@fragment
fn fs_blend(in: Out) -> @location(0) vec4<f32> {
    let m = smaa.metrics;
    let uv = (floor(in.position.xy) + 0.5) * m.xy;
    let offset = m.xyxy * vec4<f32>(1.0, 0.0, 0.0, 1.0) + uv.xyxy;
    var a: vec4<f32>;
    a.x = textureSampleLevel(blend_tex, linear_sampler, offset.xy, 0.0).a;
    a.y = textureSampleLevel(blend_tex, linear_sampler, offset.zw, 0.0).g;
    let here = textureSampleLevel(blend_tex, linear_sampler, uv, 0.0);
    a.w = here.x;
    a.z = here.z;
    if (dot(a, vec4<f32>(1.0)) < 1e-5) {
        return textureSampleLevel(colour_tex, linear_sampler, uv, 0.0);
    }
    let h = max(a.x, a.z) > max(a.y, a.w);
    var blending_offset = vec4<f32>(0.0, a.y, 0.0, a.w);
    var blending_weight = a.yw;
    if (h) {
        blending_offset = vec4<f32>(a.x, 0.0, a.z, 0.0);
        blending_weight = a.xz;
    }
    blending_weight /= dot(blending_weight, vec2<f32>(1.0));
    let coord = blending_offset * vec4<f32>(m.xy, -m.xy) + uv.xyxy;
    var colour = blending_weight.x * textureSampleLevel(colour_tex, linear_sampler, coord.xy, 0.0);
    colour += blending_weight.y * textureSampleLevel(colour_tex, linear_sampler, coord.zw, 0.0);
    return colour;
}
