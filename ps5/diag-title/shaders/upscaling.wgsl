// AMD FidelityFX Super Resolution 1 (FSR 1): the scene drawn smaller than
// the screen stretched over it along its edges (EASU, edge-adaptive
// spatial upsampling) and then sharpened (RCAS, robust contrast-adaptive
// sharpening), in place of a plain bilinear stretch. Ported to WGSL from
// AMD's ffx_fsr1.h (v1.20210629), the 32-bit paths, with its texture
// gathers as loads (the same twelve taps), so it runs wherever WebGPU
// does.
//
// Copyright (c) 2021 Advanced Micro Devices, Inc. All rights reserved.
// Permission is hereby granted, free of charge, to any person obtaining a
// copy of this software and associated documentation files (the
// "Software"), to deal in the Software without restriction, including
// without limitation the rights to use, copy, modify, merge, publish,
// distribute, sublicense, and/or sell copies of the Software, and to
// permit persons to whom the Software is furnished to do so, subject to
// the following conditions: The above copyright notice and this
// permission notice shall be included in all copies or substantial
// portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT
// WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
// THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
// NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
// LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
// OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
// WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
//
// The input is the finished picture (post.wgsl fs_composite) in gamma 2
// (its square root), as FSR wants it perceptual; RCAS squares it back.

struct Fsr {
    // The input's size and one over it.
    input: vec4<f32>,
    // The output's size and one over it.
    output: vec4<f32>,
    // x: RCAS's sharpness as AMD's constant (2^-stops, 1 the sharpest).
    sharp: vec4<f32>,
};

@group(0) @binding(0) var<uniform> fsr: Fsr;
@group(0) @binding(1) var src: texture_2d<f32>;

@vertex
fn vs_full(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
}

fn tap(p: vec2<i32>) -> vec3<f32> {
    return textureLoad(src, clamp(p, vec2<i32>(0), vec2<i32>(textureDimensions(src)) - 1), 0).rgb;
}

// Luma times 2, as FSR's.
fn luma2(c: vec3<f32>) -> f32 {
    return c.b * 0.5 + (c.r * 0.5 + c.g);
}

// FsrEasuSetF: the direction and length of the edge, for one of the four
// nearest's bilinear share `w`.
fn easu_set(dir: ptr<function, vec2<f32>>, len: ptr<function, f32>, w: f32, la: f32, lb: f32, lc: f32, ld: f32, le: f32) {
    let dc = ld - lc;
    let cb = lc - lb;
    var len_x = max(abs(dc), abs(cb));
    len_x = 1.0 / max(len_x, 1e-8);
    let dir_x = ld - lb;
    (*dir).x += dir_x * w;
    len_x = clamp(abs(dir_x) * len_x, 0.0, 1.0);
    len_x *= len_x;
    *len += len_x * w;
    let ec = le - lc;
    let ca = lc - la;
    var len_y = max(abs(ec), abs(ca));
    len_y = 1.0 / max(len_y, 1e-8);
    let dir_y = le - la;
    (*dir).y += dir_y * w;
    len_y = clamp(abs(dir_y) * len_y, 0.0, 1.0);
    len_y *= len_y;
    *len += len_y * w;
}

// FsrEasuTapF: one tap's share, by its place along and across the edge.
fn easu_tap(ac: ptr<function, vec3<f32>>, aw: ptr<function, f32>, off: vec2<f32>, dir: vec2<f32>, len: vec2<f32>, lob: f32, clp: f32, c: vec3<f32>) {
    var v = vec2<f32>(off.x * dir.x + off.y * dir.y, off.x * -dir.y + off.y * dir.x);
    v *= len;
    let d2 = min(dot(v, v), clp);
    var wb = 2.0 / 5.0 * d2 - 1.0;
    var wa = lob * d2 - 1.0;
    wb *= wb;
    wa *= wa;
    wb = 25.0 / 16.0 * wb - (25.0 / 16.0 - 1.0);
    let w = wb * wa;
    *ac += c * w;
    *aw += w;
}

@fragment
fn fs_easu(@builtin(position) at: vec4<f32>) -> @location(0) vec4<f32> {
    // Where this output pixel's middle falls on the input, from 'f'.
    let scale = fsr.input.xy * fsr.output.zw;
    var pp = floor(at.xy) * scale + (0.5 * scale - 0.5);
    let fp = floor(pp);
    pp -= fp;
    let f0 = vec2<i32>(fp);
    //    b c
    //  e f g h
    //  i j k l
    //    n o
    let b = tap(f0 + vec2<i32>(0, -1));
    let c = tap(f0 + vec2<i32>(1, -1));
    let e = tap(f0 + vec2<i32>(-1, 0));
    let f = tap(f0);
    let g = tap(f0 + vec2<i32>(1, 0));
    let h = tap(f0 + vec2<i32>(2, 0));
    let i = tap(f0 + vec2<i32>(-1, 1));
    let j = tap(f0 + vec2<i32>(0, 1));
    let k = tap(f0 + vec2<i32>(1, 1));
    let l = tap(f0 + vec2<i32>(2, 1));
    let n = tap(f0 + vec2<i32>(0, 2));
    let o = tap(f0 + vec2<i32>(1, 2));
    let bl = luma2(b);
    let cl = luma2(c);
    let el = luma2(e);
    let fl = luma2(f);
    let gl = luma2(g);
    let hl = luma2(h);
    let il = luma2(i);
    let jl = luma2(j);
    let kl = luma2(k);
    let ll = luma2(l);
    let nl = luma2(n);
    let ol = luma2(o);
    var dir = vec2<f32>(0.0);
    var len = 0.0;
    easu_set(&dir, &len, (1.0 - pp.x) * (1.0 - pp.y), bl, el, fl, gl, jl);
    easu_set(&dir, &len, pp.x * (1.0 - pp.y), cl, fl, gl, hl, kl);
    easu_set(&dir, &len, (1.0 - pp.x) * pp.y, fl, il, jl, kl, nl);
    easu_set(&dir, &len, pp.x * pp.y, gl, jl, kl, ll, ol);
    // Normalised, cleaned up close to zero.
    let dir2 = dir * dir;
    var dir_r = dir2.x + dir2.y;
    let zero = dir_r < 1.0 / 32768.0;
    dir_r = select(inverseSqrt(max(dir_r, 1e-12)), 1.0, zero);
    dir.x = select(dir.x, 1.0, zero);
    dir *= dir_r;
    len = len * 0.5;
    len *= len;
    let stretch = dot(dir, dir) / max(max(abs(dir.x), abs(dir.y)), 1e-8);
    let len2 = vec2<f32>(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
    let lob = 0.5 + ((1.0 / 4.0 - 0.04) - 0.5) * len;
    let clp = 1.0 / lob;
    // Kept within the four nearest, so it rings nowhere.
    let min4 = min(min(f, g), min(j, k));
    let max4 = max(max(f, g), max(j, k));
    var ac = vec3<f32>(0.0);
    var aw = 0.0;
    easu_tap(&ac, &aw, vec2<f32>(0.0, -1.0) - pp, dir, len2, lob, clp, b);
    easu_tap(&ac, &aw, vec2<f32>(1.0, -1.0) - pp, dir, len2, lob, clp, c);
    easu_tap(&ac, &aw, vec2<f32>(-1.0, 1.0) - pp, dir, len2, lob, clp, i);
    easu_tap(&ac, &aw, vec2<f32>(0.0, 1.0) - pp, dir, len2, lob, clp, j);
    easu_tap(&ac, &aw, vec2<f32>(0.0, 0.0) - pp, dir, len2, lob, clp, f);
    easu_tap(&ac, &aw, vec2<f32>(-1.0, 0.0) - pp, dir, len2, lob, clp, e);
    easu_tap(&ac, &aw, vec2<f32>(1.0, 1.0) - pp, dir, len2, lob, clp, k);
    easu_tap(&ac, &aw, vec2<f32>(2.0, 1.0) - pp, dir, len2, lob, clp, l);
    easu_tap(&ac, &aw, vec2<f32>(2.0, 0.0) - pp, dir, len2, lob, clp, h);
    easu_tap(&ac, &aw, vec2<f32>(1.0, 0.0) - pp, dir, len2, lob, clp, g);
    easu_tap(&ac, &aw, vec2<f32>(1.0, 2.0) - pp, dir, len2, lob, clp, o);
    easu_tap(&ac, &aw, vec2<f32>(0.0, 2.0) - pp, dir, len2, lob, clp, n);
    let pix = min(max4, max(min4, ac / max(aw, 1e-8)));
    return vec4<f32>(pix, 1.0);
}

// FSR_RCAS_LIMIT: the most negative lobe.
const RCAS_LIMIT: f32 = 0.25 - 1.0 / 16.0;

// RCAS (FsrRcasF, with its noise removal): sharpened as much as each
// pixel can be without leaving the range of the four round it; then out
// of gamma 2 back to linear for the screen.
@fragment
fn fs_rcas(@builtin(position) at: vec4<f32>) -> @location(0) vec4<f32> {
    let sp = vec2<i32>(at.xy);
    let b = tap(sp + vec2<i32>(0, -1));
    let d = tap(sp + vec2<i32>(-1, 0));
    let e = tap(sp);
    let f = tap(sp + vec2<i32>(1, 0));
    let h = tap(sp + vec2<i32>(0, 1));
    let bl = luma2(b);
    let dl = luma2(d);
    let el = luma2(e);
    let fl = luma2(f);
    let hl = luma2(h);
    // Noise detection.
    var nz = 0.25 * bl + 0.25 * dl + 0.25 * fl + 0.25 * hl - el;
    let range = max(max(max(bl, dl), max(el, fl)), hl) - min(min(min(bl, dl), min(el, fl)), hl);
    nz = clamp(abs(nz) / max(range, 1e-8), 0.0, 1.0);
    nz = -0.5 * nz + 1.0;
    // Min and max of the ring.
    let mn4 = min(min(b, d), min(f, h));
    let mx4 = max(max(b, d), max(f, h));
    let peak = vec2<f32>(1.0, -4.0);
    let hit_min = min(mn4, e) / max(4.0 * mx4, vec3<f32>(1e-8));
    let hit_max = (peak.x - max(mx4, e)) / min(4.0 * mn4 + peak.y, vec3<f32>(-1e-8));
    let lobe3 = max(-hit_min, hit_max);
    var lobe = max(-RCAS_LIMIT, min(max(max(lobe3.r, lobe3.g), lobe3.b), 0.0)) * fsr.sharp.x;
    lobe *= nz;
    let pix = (lobe * (b + d + h + f) + e) / (4.0 * lobe + 1.0);
    let lin = max(pix, vec3<f32>(0.0)) * max(pix, vec3<f32>(0.0));
    return vec4<f32>(lin, 1.0);
}

// ---- Snapdragon Game Super Resolution 1 (SGSR 1) ----
// In place of EASU and RCAS where a lighter stretch is wanted (Low, the
// browser): one pass, a bilinear stretch with the edges rebuilt by a
// 12-tap Lanczos-like filter along the green channel, only where the
// picture has an edge. Ported to WGSL from Qualcomm's
// sgsr1_shader_mobile.frag (RGBA mode), its texture gathers as loads of
// the same twelve texels.
//
// Copyright (c) 2025, Qualcomm Innovation Center, Inc. All rights reserved.
// SPDX-License-Identifier: BSD-3-Clause
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met: 1. Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
// notice, this list of conditions and the following disclaimer in the
// documentation and/or other materials provided with the distribution.
// 3. Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
// IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
// TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
// PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
// TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
// PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
// LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
// NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

const SGSR_EDGE_THRESHOLD: f32 = 8.0 / 255.0;
const SGSR_EDGE_SHARPNESS: f32 = 2.0;

fn sgsr_lanczos2(x: f32) -> f32 {
    var wa = x - 4.0;
    let wb = x * wa - wa;
    wa *= wa;
    return wb * wa;
}

fn sgsr_weight(dx: f32, dy: f32, c: f32, spread: f32) -> vec2<f32> {
    let x = (dx * dx + dy * dy) * 0.55 + clamp(abs(c) * spread, 0.0, 1.0);
    let w = sgsr_lanczos2(x);
    return vec2<f32>(w, w * c);
}

fn sgsr_g(base: vec2<i32>, x: i32, y: i32) -> f32 {
    return tap(base + vec2<i32>(x, y)).g;
}

@fragment
fn fs_sgsr(@builtin(position) at: vec4<f32>) -> @location(0) vec4<f32> {
    // The pixel's place in the input's texels (their centres at k + 0.5),
    // the texel up and left of it, and how far past that it lies.
    let p = at.xy * fsr.input.xy * fsr.output.zw;
    let fb = floor(p - 0.5);
    let base = vec2<i32>(fb);
    let pl = p - 0.5 - fb;
    // The bilinear stretch, from the four texels round it.
    let c00 = tap(base);
    let c10 = tap(base + vec2<i32>(1, 0));
    let c01 = tap(base + vec2<i32>(0, 1));
    let c11 = tap(base + vec2<i32>(1, 1));
    var colour = mix(mix(c00, c10, pl.x), mix(c01, c11, pl.x), pl.y);
    // SGSR's names: left.y the texel below the corner, left.z the corner.
    let ly = c01.g;
    let lz = c00.g;
    let vote = abs(lz - ly) + abs(colour.g - ly) + abs(colour.g - lz);
    if (vote > SGSR_EDGE_THRESHOLD) {
        let rx = c11.g;
        let rw = c10.g;
        let mean = (ly + lz + rx + rw) * 0.25;
        let left = vec4<f32>(sgsr_g(base, -1, 1), ly, lz, sgsr_g(base, -1, 0)) - mean;
        let right = vec4<f32>(rx, sgsr_g(base, 2, 1), sgsr_g(base, 2, 0), rw) - mean;
        let ud = vec4<f32>(sgsr_g(base, 0, -1), sgsr_g(base, 1, -1), sgsr_g(base, 1, 2), sgsr_g(base, 0, 2)) - mean;
        let cw = colour.g - mean;
        let sum = abs(left.x) + abs(left.y) + abs(left.z) + abs(left.w)
            + abs(right.x) + abs(right.y) + abs(right.z) + abs(right.w)
            + abs(ud.x) + abs(ud.y) + abs(ud.z) + abs(ud.w);
        let spread = 2.181818 / max(sum, 1e-6);
        var a = sgsr_weight(pl.x, pl.y + 1.0, ud.x, spread);
        a += sgsr_weight(pl.x - 1.0, pl.y + 1.0, ud.y, spread);
        a += sgsr_weight(pl.x - 1.0, pl.y - 2.0, ud.z, spread);
        a += sgsr_weight(pl.x, pl.y - 2.0, ud.w, spread);
        a += sgsr_weight(pl.x + 1.0, pl.y - 1.0, left.x, spread);
        a += sgsr_weight(pl.x, pl.y - 1.0, left.y, spread);
        a += sgsr_weight(pl.x, pl.y, left.z, spread);
        a += sgsr_weight(pl.x + 1.0, pl.y, left.w, spread);
        a += sgsr_weight(pl.x - 1.0, pl.y - 1.0, right.x, spread);
        a += sgsr_weight(pl.x - 2.0, pl.y - 1.0, right.y, spread);
        a += sgsr_weight(pl.x - 2.0, pl.y, right.z, spread);
        a += sgsr_weight(pl.x - 1.0, pl.y, right.w, spread);
        var y = a.y / a.x;
        let hi = max(max(left.y, left.z), max(right.x, right.w));
        let lo = min(min(left.y, left.z), min(right.x, right.w));
        y = clamp(SGSR_EDGE_SHARPNESS * y, lo, hi);
        let delta = clamp(y - cw, -23.0 / 255.0, 23.0 / 255.0);
        colour = clamp(colour + vec3<f32>(delta), vec3<f32>(0.0), vec3<f32>(1.0));
    }
    // Out of gamma 2, as RCAS does.
    return vec4<f32>(colour * colour, 1.0);
}
