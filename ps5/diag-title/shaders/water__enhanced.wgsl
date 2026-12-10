// A river's water (water.rs): a ribbon down the river's middle line, the
// light off its moving surface. Its own pass over the scene, lit by the
// scene's globals as the ground is, so the game's drawing and the
// enhanced one both show it.

struct Globals {
    view_proj: mat4x4<f32>,
    camera: vec4<f32>,
    grid: vec4<f32>,
    fog: vec4<f32>,
    fog_range: vec4<f32>,
    ambient: vec4<f32>,
    sun: vec4<f32>,
    to_sun: vec4<f32>,
    shadow_view: mat4x4<f32>,
    shadow_on: vec4<f32>,
};

struct Water {
    // x: seconds; y: how bright the sky is over the water (1 by day).
    time: vec4<f32>,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(0) @binding(1) var<uniform> water: Water;

struct VertexOut {
    @builtin(position) clip: vec4<f32>,
    @location(0) world: vec3<f32>,
    // Feet down the river, and across it from -1 to 1.
    @location(1) along: vec2<f32>,
    // The way it flows, in the drawing's xz.
    @location(2) flow: vec2<f32>,
};

@vertex
fn vs_main(@location(0) pos: vec3<f32>, @location(1) along: vec2<f32>, @location(2) flow: vec2<f32>) -> VertexOut {
    var out: VertexOut;
    out.clip = globals.view_proj * vec4<f32>(pos, 1.0);
    out.world = pos;
    out.along = along;
    out.flow = flow;
    return out;
}

fn hash(p: vec2<f32>) -> f32 {
    return fract(sin(dot(p, vec2<f32>(127.1, 311.7))) * 43758.5453);
}

fn noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2<f32>(1.0, 0.0)), u.x), mix(hash(i + vec2<f32>(0.0, 1.0)), hash(i + vec2<f32>(1.0, 1.0)), u.x), u.y);
}

// The surface's height in small ripples, carried down the river (`q` in
// river space: down, across, in ft).
fn ripples(q: vec2<f32>, t: f32) -> f32 {
    var h = 0.0;
    h += noise(vec2<f32>(q.x * 0.11 - t * 0.55, q.y * 0.18)) * 0.5;
    h += noise(vec2<f32>(q.x * 0.27 - t * 1.1, q.y * 0.35 + 3.0)) * 0.3;
    h += noise(vec2<f32>(q.x * 0.71 - t * 2.3, q.y * 0.8 + 7.0)) * 0.14;
    h += noise(vec2<f32>(q.x * 1.6 - t * 3.1 + q.y * 0.4, q.y * 1.7)) * 0.06;
    return h;
}

// The sky the water mirrors along `r`: the fog's colour, paler at the
// horizon. (The enhanced drawing puts its sky's own light in its place,
// water.rs.)
fn plain_mirrored(r: vec3<f32>, rough: f32) -> vec3<f32> {
    let sky = globals.fog.rgb * (1.05 + 0.25 * water.time.y);
    return mix(sky * 0.82, sky * vec3<f32>(0.5, 0.58, 0.66), clamp(r.y * 1.6, 0.0, 1.0));
}

// The game's fog over the water, and how much of it shows.
fn plain_fogged(colour: vec3<f32>, alpha: f32, world: vec3<f32>) -> vec4<f32> {
    let dist = length(world - globals.camera.xyz);
    let range = max(globals.fog_range.y - globals.fog_range.x, 1.0);
    let fog = clamp((dist - globals.fog_range.x) / range, 0.0, 1.0);
    return vec4<f32>(mix(colour, globals.fog.rgb, fog), alpha * (1.0 - fog * 0.5));
}

@fragment
fn fs_main(in: VertexOut) -> @location(0) vec4<f32> {
    let t = water.time.x;
    let across = in.along.y;
    // Across in ft, near enough: the ribbon's own width is in the flow's
    // length (water.rs).
    let half = length(in.flow);
    let q = vec2<f32>(in.along.x, across * half);
    let e = 0.35;
    let h0 = ripples(q, t);
    let hx = ripples(q + vec2<f32>(e, 0.0), t);
    let hy = ripples(q + vec2<f32>(0.0, e), t);
    // Steeper where the water runs fast in the middle.
    let rough = 0.55 + 0.45 * (1.0 - across * across);
    let slope = vec2<f32>(hx - h0, hy - h0) / e * 0.9 * rough;
    // From river space back to the drawing's.
    let down = normalize(in.flow);
    let side = vec2<f32>(-down.y, down.x);
    let tilt = down * slope.x + side * slope.y;
    let n = normalize(vec3<f32>(-tilt.x, 1.0, -tilt.y));

    let to_eye = normalize(globals.camera.xyz - in.world);
    let cos_v = max(dot(n, to_eye), 0.0);
    let fresnel = (0.02 + 0.98 * pow(1.0 - cos_v, 5.0)) * 0.62;
    let to_sun = normalize(globals.to_sun.xyz);
    let r = reflect(-to_eye, n);
    let reflected = mirrored(r, rough);
    // The water itself: dark and a little green where deep, the sandy
    // bed showing through at the edges.
    let deep = vec3<f32>(0.035, 0.06, 0.05);
    let shallow = vec3<f32>(0.19, 0.17, 0.11);
    let edge = smoothstep(0.45, 1.0, abs(across));
    let light = globals.ambient.rgb + globals.sun.rgb * max(to_sun.y, 0.0) * 0.6;
    let body = mix(deep, shallow, edge) * light;
    var colour = mix(body, reflected, fresnel);
    // The sun's glints.
    let glint = pow(max(dot(r, to_sun), 0.0), 220.0) * 3.5 + pow(max(dot(r, to_sun), 0.0), 24.0) * 0.12;
    colour += globals.sun.rgb * glint * water.time.y;
    // A little froth where it meets the banks.
    let froth = smoothstep(0.78, 0.97, abs(across)) * smoothstep(0.45, 0.75, noise(q * vec2<f32>(0.6, 1.2) - vec2<f32>(t * 1.4, 0.0)));
    colour = mix(colour, light * vec3<f32>(0.62, 0.63, 0.6), froth * 0.22);
    // Seen through at the very edge, so it meets the bank softly.
    let alpha = mix(0.88, 0.0, smoothstep(0.8, 1.0, abs(across)));
    return fogged(colour, alpha, in.world);
}
// What the enhanced drawing adds to a river's water (water.wgsl, put
// after it by water.rs, which renames its plain `mirrored` and `fogged`):
// the sky's own light all round (ibl.rs) in the ripples, blurred as they
// roughen, and the enhanced haze over it.

// The enhanced drawing's settings (enhance.rs EnhGlobals).
struct Enh {
    cascades: array<mat4x4<f32>, 3>,
    // Each cascade's reach, ft, and in w where the shadows end.
    splits: vec4<f32>,
    // x lighting, y shadows, z haze, w sky: 1 on.
    flags: vec4<f32>,
    // The haze's start, thickness per ft, and the far plane; w how
    // strongly the new ground's detail shows (0 to 1).
    haze: vec4<f32>,
    sun: vec4<f32>,
    to_sun: vec4<f32>,
    fog: vec4<f32>,
    // Each cascade's texel, ft; w soft shadows.
    texel: vec4<f32>,
    // The clock (s), wetness, rain, cloud cover.
    world: vec4<f32>,
    // The ruts' map: its corner (x, z), the ft it spans, on.
    ruts: vec4<f32>,
    // x the new ground, y grass, z the real sky, w the bikes' paint.
    more: vec4<f32>,
    // The photo materials' average colours (materials.rs).
    material_average: array<vec4<f32>, 9>,
    // x the screen's width over its height, y the bikes' mud, z cloud
    // drift, w exposure.
    sky: vec4<f32>,
    zenith: vec4<f32>,
    horizon: vec4<f32>,
    // The smooth ground's patch: its corner (terrain units), cells a side,
    // on.
    fine_ground: vec4<f32>,
    // x the objects' photo materials, y swaying trees, z round bikes and
    // riders, w a stadium's floodlights.
    surfaces: vec4<f32>,
    // x the shadows ray traced; y the dirt building up on the bikes and
    // riders (grime.rs) in place of the quicker caking.
    traced: vec4<f32>,
    // From the drawing to the screen, for the ray-traced shadows.
    view_proj: mat4x4<f32>,
    // The ambient light's colour, for what the reflections see.
    ambient: vec4<f32>,
    // From the drawing to the dust's shadow map, and x whether it is
    // drawn, y the least spread of a cloud's depth in it.
    dust_view: mat4x4<f32>,
    dust: vec4<f32>,
    // The terrain for the reflections: ft a terrain unit, and terrain
    // units the ground's colour map spans.
    terrain: vec4<f32>,
    // x how much it is night (0 to 1); yzw the track's own light on level
    // ground, which the ground's painted light is taken against at night.
    night: vec4<f32>,
    // Each bike's headlight, ray traced (rt.rs): x on, y how many glow.
    headlights: vec4<f32>,
    // Each glowing headlight's place and strength.
    lamps: array<vec4<f32>, 64>,
    // The light poles' baked light (flood.rs): its map's corner (x, z)
    // and the ft it spans across and down; 0 for none.
    flood: vec4<f32>,
    // The sky's light baked over the land (skylight.rs): samples a side,
    // ft between them, how strongly it shows (0 off), and w 1 when the
    // ground marks its water for the screen's reflections (post.wgsl).
    sky_light: vec4<f32>,
    // The baked map's heights: the lowest (ft) and the range over them.
    sky_height: vec4<f32>,
    // A stadium's own lights at night (night.rs): x how many, y how much
    // they light (0 off), z the lowest lamp's height, w the shadow groups.
    stadium: vec4<f32>,
    stadium_views: array<mat4x4<f32>, 3>,
    stadium_texels: vec4<f32>,
    // Each lamp: xyz where, w power; xyz its way, w its beam's edge plus
    // 10 times its shadow group.
    stadium_lamps: array<vec4<f32>, 24>,
    stadium_ways: array<vec4<f32>, 24>,
    // The sky's light all round (ibl.rs): x whether the physically based
    // materials take it, y the cube's roughest level, z how much of it the
    // game's own models take; w 1 for the sunlit air in the haze.
    ibl: vec4<f32>,
    // Its irradiance as harmonics, for the polynomials in irradiance().
    sh: array<vec4<f32>, 9>,
    // x how dark the clouds' shadows over the land are (0 off), y their
    // drift (ft), z how much the riders' clothes flutter (0 off).
    modern: vec4<f32>,
    // x the ground's hex tiling on, y how strongly the far hills shade the
    // land, z the relief steps up close on, w a lightning flash's light.
    extra: vec4<f32>,
};


@group(1) @binding(0) var<uniform> enh: Enh;
@group(1) @binding(1) var sun_map: texture_depth_2d;
@group(1) @binding(32) var flood_map: texture_2d<f32>;
@group(1) @binding(33) var flood_sampler: sampler;
@group(1) @binding(34) var sky_map: texture_2d<f32>;
@group(1) @binding(36) var env_map: texture_cube<f32>;
@group(1) @binding(37) var env_sampler: sampler;
@group(1) @binding(30) var dust_map: texture_2d<f32>;
@group(1) @binding(31) var dust_sampler: sampler;
@group(1) @binding(2) var sun_sampler: sampler_comparison;
@group(1) @binding(6) var rut_map: texture_2d<f32>;
@group(1) @binding(7) var rut_sampler: sampler;

fn luminance(c: vec3<f32>) -> f32 {
    return dot(c, vec3<f32>(0.2126, 0.7152, 0.0722));
}

// `n` bent by the bumps a texture's brightness `height` suggests, as it
// changes across the screen (bump mapping without tangents, Mikkelsen
// 2010).
fn bump(n: vec3<f32>, world: vec3<f32>, height: f32, strength: f32) -> vec3<f32> {
    let dp_dx = dpdx(world);
    let dp_dy = dpdy(world);
    let dh_dx = dpdx(height) * strength;
    let dh_dy = dpdy(height) * strength;
    let r1 = cross(dp_dy, n);
    let r2 = cross(n, dp_dx);
    let det = dot(dp_dx, r1);
    let grad = sign(det) * (dh_dx * r1 + dh_dy * r2);
    let bent = abs(det) * n - grad;
    if (dot(bent, bent) < 1e-12) {
        return n;
    }
    return normalize(bent);
}

// The game clamps its light at full; let it run a little past, rolling off.
fn soft_clamp(c: vec3<f32>) -> vec3<f32> {
    let over = max(c - vec3<f32>(0.9), vec3<f32>(0.0));
    return min(c, vec3<f32>(0.9)) + over / (vec3<f32>(1.0) + over * 2.5);
}

// How much of the sun reaches `world` (1 all, 0 none), from the cascade
// its distance from the camera falls in, filtered over 3×3 texels; seen
// from `lift` ft off the surface, so what lies flat on it (painted ruts,
// planks) casts nothing.
// Texels a side of one cascade's tile: the cascades lie side by side
// in one map (enhance.rs), three tiles across.
fn sun_side() -> f32 {
    return f32(textureDimensions(sun_map).x) / 3.0;
}

// A tile's own uv (0..1) shifted onto its tile in the one map, held
// half a texel inside the tile so a filtered tap at its edge reads only
// the tile's own edge texels, as a layer of its own would (clamped to
// its edge), and never the tile beside it.
fn sun_uv(uv: vec2<f32>, c: u32) -> vec2<f32> {
    let half = 0.5 / sun_side();
    let u = clamp(uv, vec2<f32>(half), vec2<f32>(1.0 - half));
    return vec2<f32>((u.x + f32(c)) / 3.0, u.y);
}

fn sun_solid(world: vec3<f32>, n: vec3<f32>, dist: f32, lift: f32) -> f32 {
    let far = far_sun(world);
    if (enh.flags.y < 0.5 || dist > enh.splits.w) {
        return far;
    }
    var c = 0u;
    if (dist > enh.splits.x) {
        c = 1u;
    }
    if (dist > enh.splits.y) {
        c = 2u;
    }
    let texel = enh.texel[c];
    // Off the surface by a texel or two, so it does not shadow itself.
    let lifted = world + n * (texel * 1.5 + lift) + enh.to_sun.xyz * texel;
    let p = enh.cascades[c] * vec4<f32>(lifted, 1.0);
    let uv = vec2<f32>(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0)) || p.z > 1.0) {
        return far;
    }
    let step = 1.0 / sun_side();
    if (enh.texel.w > 0.5) {
        return min(mix(soft_sun(uv, p.z, c, texel), 1.0, smoothstep(enh.splits.w * 0.9, enh.splits.w, dist)), far);
    }
    var sum = 0.0;
    for (var y = -1; y <= 1; y++) {
        for (var x = -1; x <= 1; x++) {
            sum += textureSampleCompareLevel(sun_map, sun_sampler, sun_uv(uv + vec2<f32>(f32(x), f32(y)) * step, c), p.z);
        }
    }
    let seen = sum / 9.0;
    // Fade out over the last tenth of the last cascade.
    let fade = smoothstep(enh.splits.w * 0.9, enh.splits.w, dist);
    return min(mix(seen, 1.0, fade), far);
}

// How much of the sun the far hills leave `world` (skylight.rs
// shade_hills): 1 all. Their map holds, for each of the land's samples,
// the height below which hills further off than the shadow maps look
// hide the sun; a soft edge a few ft deep, so the ground just at a
// shadow's edge is half lit.
fn far_sun(world: vec3<f32>) -> f32 {
    if (enh.extra.y <= 0.0) {
        return 1.0;
    }
    let uv = (vec2<f32>(world.x, -world.z) / enh.sky_light.y + 0.5) / enh.sky_light.x;
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0))) {
        return 1.0;
    }
    let m = textureSampleLevel(sky_map, flood_sampler, uv, 0.0);
    let hidden = enh.sky_height.x + m.b * enh.sky_height.y;
    let lit = 1.0 - smoothstep(1.5, 9.0, hidden - world.y);
    return mix(1.0, lit, enh.extra.y);
}

const POISSON: array<vec2<f32>, 16> = array<vec2<f32>, 16>(
    vec2<f32>(-0.94201624, -0.39906216), vec2<f32>(0.94558609, -0.76890725),
    vec2<f32>(-0.09418410, -0.92938870), vec2<f32>(0.34495938, 0.29387760),
    vec2<f32>(-0.91588581, 0.45771432), vec2<f32>(-0.81544232, -0.87912464),
    vec2<f32>(-0.38277543, 0.27676845), vec2<f32>(0.97484398, 0.75648379),
    vec2<f32>(0.44323325, -0.97511554), vec2<f32>(0.53742981, -0.47373420),
    vec2<f32>(-0.26496911, -0.41893023), vec2<f32>(0.79197514, 0.19090188),
    vec2<f32>(-0.24188840, 0.99706507), vec2<f32>(-0.81409955, 0.91437590),
    vec2<f32>(0.19984126, 0.78641367), vec2<f32>(0.14383161, -0.14100790),
);

// Soft sun shadows (percentage-closer soft shadows, Fernando 2005): how far
// the shadow lies from what casts it sets how soft its edge is, as the
// sun's disc blurs a real one: sharp where a tyre meets the ground, softer
// under a tree's crown.
fn soft_sun(uv: vec2<f32>, z: f32, c: u32, texel: f32) -> f32 {
    let side = sun_side();
    // The search and the blur reach as far in ft as at 2048 texels a
    // side, so a finer map (Ultra) is sharper, not smaller.
    let k = side / 2048.0;
    // The cascade's depth, ft (enhance::cascades: 2 radii plus the reach
    // toward the sun).
    let depth_ft = side * texel + 1500.0;
    // A turn of the taps of its own for each pixel, so the few taps blur
    // into a smooth edge rather than repeat.
    let spin = fract(sin(dot(uv * side, vec2<f32>(12.9898, 78.233))) * 43758.547) * 6.2832;
    let turn = mat2x2<f32>(cos(spin), sin(spin), -sin(spin), cos(spin));
    // What lies between it and the sun, within 6 texels.
    var blockers = 0.0;
    var count = 0.0;
    for (var i = 0; i < 16; i++) {
        let at = uv + turn * POISSON[i] * 6.0 * k / side;
        let t = clamp(vec2<i32>(at * side), vec2<i32>(0), vec2<i32>(i32(side) - 1));
        let d = textureLoad(sun_map, vec2<i32>(t.x + i32(c) * i32(side), t.y), 0);
        if (d < z) {
            blockers += d;
            count += 1.0;
        }
    }
    if (count < 0.5) {
        return 1.0;
    }
    let gap_ft = (z - blockers / count) * depth_ft;
    // The sun's disc, about half a degree across.
    let radius = clamp(gap_ft * 0.022 / texel, 1.0, 8.0 * k);
    var sum = 0.0;
    for (var i = 0; i < 16; i++) {
        sum += textureSampleCompareLevel(sun_map, sun_sampler, sun_uv(uv + turn * POISSON[i] * radius / side, c), z);
    }
    return sum / 16.0;
}

// The enhanced fog: a haze that thickens with distance and never quite
// hides the land, in place of the game's fog wall.
fn haze_amount(dist: f32) -> f32 {
    return 1.0 - exp(-max(dist - enh.haze.x, 0.0) * enh.haze.y);
}

// How much the haze or the game's fog hides at `dist`, 0 to 1.
fn haze_at(dist: f32) -> f32 {
    if (enh.flags.z > 0.5) {
        return haze_amount(dist);
    }
    let range = max(globals.fog_range.y - globals.fog_range.x, 1.0);
    return clamp((dist - globals.fog_range.x) / range, 0.0, 1.0);
}

// The haze as real air makes it (enh.ibl.w): thinner higher up, so far
// hilltops stand clearer than the valleys; blue light lost a little
// sooner than red, so distant land cools a touch; and the air's own glow
// brighter and warmer looking toward the sun (its forward scattering,
// Henyey-Greenstein), dimmer looking away. Averaged round the horizon it
// is the plain haze's colour, so it still meets the sky.
fn sunlit_air(c: vec3<f32>, world: vec3<f32>, dist: f32) -> vec3<f32> {
    let to = world - globals.camera.xyz;
    let v = to / max(length(to), 1e-3);
    // Thinner by e every 900 ft up, along the whole way from the eye.
    let k = to.y / 900.0;
    let height = select((1.0 - exp(-k)) / k, 1.0 - 0.5 * k, abs(k) < 0.01);
    let depth = max(dist - enh.haze.x, 0.0) * enh.haze.y * clamp(height, 0.55, 1.6);
    let amount = 1.0 - exp(-depth * vec3<f32>(0.92, 1.0, 1.1));
    let cos_t = dot(v, enh.to_sun.xyz);
    let g = 0.7;
    // Scaled so straight at the sun is 1.
    let forward = (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * cos_t, 1.5) * (1.0 - g) * (1.0 - g) / (1.0 + g);
    let up = smoothstep(-0.05, 0.15, enh.to_sun.y) * (1.0 - 0.8 * enh.world.w);
    let air = enh.fog.rgb * (1.0 + 0.1 * cos_t * up) + enh.sun.rgb * forward * 0.3 * up;
    return mix(c, air, amount);
}

// The Enhanced+ preset's stronger look is on (renderer: enh.terrain.z).
fn next_gen() -> bool {
    return enh.terrain.z > 0.5;
}

// The photo dirt taking over from the painted ground's smears near the eye
// (renderer: enh.terrain.w).
fn close_up() -> bool {
    return enh.terrain.w > 0.5;
}

// Gusts rolling across the grass in waves, and the trees moving with them
// (renderer: enh.traced.w).
fn windy_day() -> bool {
    return enh.traced.w > 0.5;
}

// How strongly the air near the ground is lit (renderer: enh.traced.z),
// 0 for none: a hint on the usual presets, plainly there on Enhanced+.
fn air_light() -> f32 {
    return enh.traced.z;
}

// Whether the sun reaches point `p` in the air, from the shadow
// cascades: one tap, as the light in the air is many taps blended. 1 past
// the shadows' reach.
fn sun_in_air(p: vec3<f32>) -> f32 {
    if (enh.flags.y < 0.5) {
        return 1.0;
    }
    let d = length(p - globals.camera.xyz);
    if (d > enh.splits.w) {
        return 1.0;
    }
    var c = 0u;
    if (d > enh.splits.x) {
        c = 1u;
    }
    if (d > enh.splits.y) {
        c = 2u;
    }
    let q = enh.cascades[c] * vec4<f32>(p, 1.0);
    let uv = vec2<f32>(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5);
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0)) || q.z > 1.0) {
        return 1.0;
    }
    return textureSampleCompareLevel(sun_map, sun_sampler, sun_uv(uv, c), q.z);
}

// How thick the Enhanced+ air is near the ground: light lost by e every
// this many ft.
const AIR_CLEAR: f32 = 2600.0;
// How far out the air's light is marched through the shadows, ft, and in
// how many steps.
const AIR_REACH: f32 = 320.0;
const AIR_STEPS: i32 = 10;

// Enhanced+'s lit air (volumetric light, as Unreal's and Frostbite's
// height fog, marched through the sun's shadow cascades): a thin air from
// the eye out, lit by the sun where the sun reaches it, so the shade of
// hills, trees and riders shows as darker shafts in it, the light
// brightest looking toward the sun. Over `c`, seen at `world`.
fn lit_air(c: vec3<f32>, world: vec3<f32>, dist: f32) -> vec3<f32> {
    let eye = globals.camera.xyz;
    let to = world - eye;
    let v = to / max(length(to), 1e-3);
    // How much of the colour the air's light can move at all: close by
    // it is under one step of the 8-bit picture, so the march's ten
    // shadow taps are left out and the colour stands.
    // Thinner higher up, by e every 600 ft above the eye.
    let thin = exp(-max(to.y, 0.0) / 600.0);
    let amount = (1.0 - exp(-dist * air_light() / AIR_CLEAR)) * thin;
    if (amount < 0.004) {
        return c;
    }
    let reach = min(dist, AIR_REACH);
    // A different start along the ray each pixel, so the steps don't band
    // (temporal anti-aliasing blends them smooth).
    let jitter = fract(sin(dot(world.xz, vec2<f32>(12.9898, 78.233)) + enh.world.x * 7.31) * 43758.547);
    var seen = 0.0;
    for (var i = 0; i < AIR_STEPS; i++) {
        let t = (f32(i) + jitter) / f32(AIR_STEPS);
        seen += sun_in_air(eye + v * reach * t);
    }
    seen /= f32(AIR_STEPS);
    // Past the marched stretch the air is lit as on open ground.
    let marched = reach / max(dist, 1.0);
    let lit = seen * marched + (1.0 - marched);
    let cos_t = dot(v, enh.to_sun.xyz);
    // Forward scattering: much brighter toward the sun (a soft glow), a
    // little all round.
    let toward = pow(max(cos_t, 0.0), 6.0);
    let up = smoothstep(-0.05, 0.15, enh.to_sun.y) * (1.0 - 0.7 * enh.world.w);
    let sunlit = enh.sun.rgb * (0.18 + 1.1 * toward) * lit * up;
    let air = enh.fog.rgb * 0.55 + sunlit;
    return mix(c, air, amount);
}

fn apply_haze(c0: vec3<f32>, world: vec3<f32>, dist: f32) -> vec3<f32> {
    var c = c0;
    if (air_light() > 0.0) {
        c = lit_air(c, world, dist);
    }
    if (enh.flags.z > 0.5) {
        if (enh.ibl.w > 0.5) {
            return sunlit_air(c, world, dist);
        }
        return mix(c, enh.fog.rgb, haze_amount(dist));
    }
    let range = max(globals.fog_range.y - globals.fog_range.x, 1.0);
    let fog = clamp((dist - globals.fog_range.x) / range, 0.0, 1.0);
    return mix(c, globals.fog.rgb, fog);
}

// A stadium's floodlights (enh.surfaces.w): four banks high in the
// corners, in place of the open sky's one sun. x the soft light they add
// on a surface facing `n`, y their glints off it seen from `v`, for a
// surface `shine` 0 (matte) to 1 (gloss).
fn lamps(n: vec3<f32>, v: vec3<f32>, shine: f32) -> vec2<f32> {
    // At night the stadium's own lamps light it instead (stadium_light).
    if (enh.surfaces.w < 0.5 || enh.stadium.y > 0.0) {
        return vec2<f32>(0.0);
    }
    var soft = 0.0;
    var glint = 0.0;
    let power = mix(12.0, 90.0, shine);
    for (var i = 0; i < 4; i++) {
        let sx = select(-1.0, 1.0, (i & 1) == 1);
        let sz = select(-1.0, 1.0, (i & 2) == 2);
        let l = normalize(vec3<f32>(sx * 0.8, 1.0, sz * 0.8));
        soft += max(dot(n, l), 0.0);
        let h = normalize(l + v);
        glint += pow(max(dot(n, h), 0.0), power) * (power + 2.0) / 8.0;
    }
    return vec2<f32>(soft * 0.12, glint * 0.03);
}

// The bikes' headlights' light at `world` facing `n`: none without ray
// tracing (enhanced_rt.wgsl's takes its place).
fn headlight_at(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    // A stadium's own lamps at night, shadows and all.
    let stadium = stadium_light(world, n);
    // Without ray tracing, only the light poles' light, baked over the
    // ground once (flood.rs): as it falls on the ground where a surface
    // faces up, and for what stands up from it, as much as reaches there,
    // less on faces turned down.
    if (enh.flood.z <= 0.0 || enh.night.x <= 0.0) {
        return stadium;
    }
    let uv = (world.xz - enh.flood.xy) / enh.flood.zw;
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0))) {
        return vec3<f32>(0.0);
    }
    let m = textureSampleLevel(flood_map, flood_sampler, uv, 0.0);
    let standing = vec3<f32>(0.95, 0.97, 1.0) / 0.97 * m.a * (0.15 + 0.3 * clamp(n.y + 0.5, 0.0, 1.0));
    let c = mix(standing, m.rgb, smoothstep(0.6, 0.9, n.y));
    return stadium + min(c, vec3<f32>(2.5)) * enh.night.x;
}

// The colour of a stadium's lamps: the near-white of metal halide.
const STADIUM_LAMP: vec3<f32> = vec3<f32>(1.0, 0.97, 0.92);
// The square distance (ft²) the lamps' strengths are given at (night.rs
// FALLOFF).
const STADIUM_FALLOFF: f32 = 10000.0;

// How much of shadow group `g`'s lamps reach `world` (1 all), from its map
// in the cascades' layer `g`, softly: the banks are broad, so the riders'
// shadows have soft edges.
fn stadium_seen(world: vec3<f32>, n: vec3<f32>, g: u32) -> f32 {
    if (f32(g) >= enh.stadium.w) {
        return 1.0;
    }
    let texel = enh.stadium_texels[g];
    let p = enh.stadium_views[g] * vec4<f32>(world + n * (texel * 2.0 + 0.15), 1.0);
    if (p.w <= 0.0) {
        return 1.0;
    }
    let q = p.xyz / p.w;
    let uv = vec2<f32>(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5);
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0)) || q.z > 1.0) {
        return 1.0;
    }
    let spin = fract(sin(dot(world.xz, vec2<f32>(12.9898, 78.233))) * 43758.547) * 6.2832;
    let turn = mat2x2<f32>(cos(spin), sin(spin), -sin(spin), cos(spin));
    // About 0.4 ft round, however fine the map.
    let radius = clamp(0.4 / texel, 1.0, 4.0 * sun_side() / 2048.0) / sun_side();
    var sum = 0.0;
    for (var i = 0; i < 8; i++) {
        sum += textureSampleCompareLevel(sun_map, sun_sampler, sun_uv(uv + turn * POISSON[i * 2] * radius, g), q.z);
    }
    return sum / 8.0;
}

// A stadium's own lamps' light on `world` facing `n` at night (night.rs):
// each lamp's beam, fading to its edge and with the square of how far it
// is, as squarely as it meets the surface, and only where its shadow group
// sees the surface.
fn stadium_light(world: vec3<f32>, n: vec3<f32>) -> vec3<f32> {
    if (enh.stadium.y <= 0.0) {
        return vec3<f32>(0.0);
    }
    let seen = vec3<f32>(stadium_seen(world, n, 0u), stadium_seen(world, n, 1u), stadium_seen(world, n, 2u));
    var sum = 0.0;
    for (var i = 0u; i < u32(enh.stadium.x); i++) {
        let lamp = enh.stadium_lamps[i];
        let way = enh.stadium_ways[i];
        let g = u32(floor(way.w / 10.0));
        let edge = way.w - f32(g) * 10.0;
        let to = lamp.xyz - world;
        let d2 = max(dot(to, to), 1.0);
        let l = to * inverseSqrt(d2);
        let full = 1.0 - (1.0 - edge) * 0.35;
        let cone = smoothstep(edge, full, dot(way.xyz, -l));
        // A little wrapped, as the light off the floor and the stands
        // softens where it grazes.
        let facing = clamp((dot(n, l) + 0.1) / 1.1, 0.0, 1.0);
        sum += lamp.w * cone * facing * STADIUM_FALLOFF / (d2 + STADIUM_FALLOFF) * seen[min(g, 2u)];
    }
    return STADIUM_LAMP * sum * enh.stadium.y;
}

// The same, softly, for what stands by the track: here as it is (the baked
// light is already smooth); ray traced (enhanced_rt.wgsl), spread wide.
fn headlight_soft(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    return headlight_at(world, n, dist);
}

// Whether the sun reaches `p`, a point in the air, past what is solid: -1
// here, for not known (the shadow maps are read per pixel); the ray-traced
// scene's (enhanced_rt.wgsl) answers when it is drawn.
fn sun_point(p: vec3<f32>) -> f32 {
    return -1.0;
}

// What a reflection from `origin` along `dir` shows: here only the sky,
// `sky`; the ray-traced scene's (enhanced_rt.wgsl) takes its place when it
// is drawn.
fn reflection(origin: vec3<f32>, dir: vec3<f32>, sky: vec3<f32>) -> vec3<f32> {
    return sky;
}

// How much of the sky's light reaches `world` past the hills round it
// (skylight.rs), 1 all: baked for the ground, and for what stands above it
// more of the sky the higher it is.
fn sky_seen(world: vec3<f32>) -> f32 {
    if (enh.sky_light.z <= 0.0) {
        return 1.0;
    }
    let uv = (vec2<f32>(world.x, -world.z) / enh.sky_light.y + 0.5) / enh.sky_light.x;
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0))) {
        return 1.0;
    }
    let m = textureSampleLevel(sky_map, flood_sampler, uv, 0.0);
    let ground = enh.sky_height.x + m.g * enh.sky_height.y;
    // Squared: a hollow that hides a fifth of the sky shows it, open
    // ground (nearly all of it) hardly changes.
    let seen = mix(m.r * m.r, 1.0, smoothstep(2.0, 30.0, world.y - ground));
    return mix(1.0, seen, enh.sky_light.z);
}

// ---- Physically based light (ibl.rs), for the free pack's materials. ----

const PI: f32 = 3.14159265;

// The irradiance (over pi) of the sky all round toward `n`, from its
// harmonics: what a white matte surface facing `n` takes from it.
fn irradiance(n: vec3<f32>) -> vec3<f32> {
    let s = enh.sh;
    var e = s[0].rgb + s[1].rgb * n.y + s[2].rgb * n.z + s[3].rgb * n.x;
    e += s[4].rgb * (n.x * n.y) + s[5].rgb * (n.y * n.z) + s[6].rgb * (3.0 * n.z * n.z - 1.0);
    e += s[7].rgb * (n.x * n.z) + s[8].rgb * (n.x * n.x - n.y * n.y);
    return max(e, vec3<f32>(0.0));
}

// The sky's light round about on the game's own models, as a tint of
// their old even ambient (a surface facing up keeps 1.15, as before):
// a little bluer from the sky, warmer and dimmer from the ground; by
// `enh.ibl.z`, gently.
fn sky_tint(n: vec3<f32>, old: f32) -> vec3<f32> {
    if (enh.ibl.z <= 0.0) {
        return vec3<f32>(old);
    }
    let up = max(luminance(irradiance(vec3<f32>(0.0, 1.0, 0.0))), 1e-4);
    return mix(vec3<f32>(old), irradiance(n) / up * 1.15, enh.ibl.z);
}

// What the sky all round shows along `r` to a surface of `roughness`
// (perceptual), blurred as it would be.
fn sky_reflected(r: vec3<f32>, roughness: f32) -> vec3<f32> {
    return textureSampleLevel(env_map, env_sampler, r, roughness * enh.ibl.y).rgb;
}

// GGX's spread of microfacets, with `a` the roughness squared.
fn ggx(nh: f32, a: f32) -> f32 {
    let a2 = a * a;
    let d = nh * nh * (a2 - 1.0) + 1.0;
    return a2 / (PI * d * d + 1e-7);
}

// Smith's height-correlated visibility for GGX (Heitz 2014), with the
// 4 n.l n.v of the microfacet model taken in.
fn smith(nv: f32, nl: f32, a: f32) -> f32 {
    let a2 = a * a;
    let v = nl * sqrt(nv * nv * (1.0 - a2) + a2);
    let l = nv * sqrt(nl * nl * (1.0 - a2) + a2);
    return 0.5 / max(v + l, 1e-5);
}

fn schlick(f0: vec3<f32>, cos_t: f32) -> vec3<f32> {
    let f = pow(1.0 - clamp(cos_t, 0.0, 1.0), 5.0);
    return f0 + (vec3<f32>(1.0) - f0) * f;
}

// The split sum's scale and bias on f0 for the sky's reflection, fitted
// (Karis 2014, mobile), so no lookup table is needed.
fn sky_brdf(f0: vec3<f32>, roughness: f32, nv: f32) -> vec3<f32> {
    let c0 = vec4<f32>(-1.0, -0.0275, -0.572, 0.022);
    let c1 = vec4<f32>(1.0, 0.0425, 1.04, -0.04);
    let r = roughness * c0 + c1;
    let a004 = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
    let ab = vec2<f32>(-1.04, 1.04) * a004 + r.zw;
    return f0 * ab.x + vec3<f32>(ab.y);
}

// How much of the sky's reflection a crease that hides `ao` of its light
// still lets out (Lagarde 2014).
fn reflection_seen(nv: f32, ao: f32, roughness: f32) -> f32 {
    return clamp(pow(nv + ao, exp2(-16.0 * roughness - 1.0)) - 1.0 + ao, 0.0, 1.0);
}

// The normal a tangent-space normal map's `t` gives, on a surface facing
// `n` at `world` with texture coordinates `uv`: its frame worked out
// from how they change across the screen (Schüler 2006), so the models
// need no tangents.
fn mapped_normal(n: vec3<f32>, world: vec3<f32>, uv: vec2<f32>, t: vec3<f32>) -> vec3<f32> {
    let dp1 = dpdx(world);
    let dp2 = dpdy(world);
    let duv1 = dpdx(uv);
    let duv2 = dpdy(uv);
    let dp2perp = cross(dp2, n);
    let dp1perp = cross(n, dp1);
    let tangent = dp2perp * duv1.x + dp1perp * duv2.x;
    let bitangent = dp2perp * duv1.y + dp1perp * duv2.y;
    let size = max(dot(tangent, tangent), dot(bitangent, bitangent));
    if (size < 1e-20) {
        return n;
    }
    let s = inverseSqrt(size);
    let bent = tangent * s * t.x + bitangent * s * t.y + n * t.z;
    if (dot(bent, bent) < 1e-12) {
        return n;
    }
    return normalize(bent);
}

// The parts of a physically based material at a pixel.
struct Pbr {
    base: vec3<f32>,
    metal: f32,
    // Perceptual roughness, widened where the normal changes fast across
    // the pixel so highlights don't sparkle (Tokuyoshi and Kaplanyan 2019).
    roughness: f32,
    ao: f32,
    n: vec3<f32>,
    // How much of the usual 4% a non-metal reflects (KHR_materials_specular).
    specular: f32,
};

// What a physically based material sends to the eye from the sun and the
// sky all round: (the diffuse part, over its colour; what it reflects).
// The sun as the game's light gives it, `sun_lin` square on (ibl.rs
// linear_light), `lit` of it past the shadows; `sky` of the sky seen past
// the hills.
struct Shaded {
    diffuse: vec3<f32>,
    reflected: vec3<f32>,
};

fn shade_pbr(m: Pbr, v: vec3<f32>, l: vec3<f32>, sun_lin: vec3<f32>, lit: f32, sky: f32) -> Shaded {
    let n = m.n;
    let nv = max(dot(n, v), 1e-3);
    let nl = max(dot(n, l), 0.0);
    let h = normalize(l + v);
    let nh = max(dot(n, h), 0.0);
    let vh = max(dot(v, h), 0.0);
    let rough = clamp(m.roughness, 0.045, 1.0);
    let a = rough * rough;
    let f0 = mix(vec3<f32>(0.04 * m.specular), m.base, m.metal);
    let f = schlick(f0, vh);
    var out: Shaded;
    // The sun: Lambert under what the surface doesn't reflect, and GGX.
    let sun = sun_lin * nl * lit;
    out.diffuse = (vec3<f32>(1.0) - f) * (1.0 - m.metal) * sun;
    out.reflected = f * (ggx(nh, a) * smith(nv, nl, a) * PI) * sun;
    // The sky all round, darker in creases and past the hills.
    let env = sky_brdf(f0, rough, nv);
    out.diffuse += irradiance(n) * (1.0 - m.metal) * m.ao * sky * (vec3<f32>(1.0) - env);
    let r = reflect(-v, n);
    // What lies below the horizon is mostly the ground's, nearer than
    // the sky: let a reflection pointed into it fade toward it softly.
    out.reflected += sky_reflected(r, rough) * env * reflection_seen(nv, m.ao, rough) * sky;
    return out;
}

// ---- The clouds' shadows over the land. ----
//
// A layer of fair-weather cloud 3000 ft up, drifting with the wind, its
// shadow cast down the sun's way: soft at the edges (a cloud is no hard
// thing, and the sun is half a degree wide), slow, and faint, the sun
// dimmed by enh.modern.x at most. Value noise in a few octaves, fixed to
// the land so a shadow stays put as the camera moves.

fn cloud_hash(p: vec2<f32>) -> f32 {
    let q = fract(p * vec2<f32>(0.1031, 0.1030));
    let r = q + dot(q, q.yx + 33.33);
    return fract((r.x + r.y) * r.x);
}

fn cloud_noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(mix(cloud_hash(i), cloud_hash(i + vec2<f32>(1.0, 0.0)), u.x), mix(cloud_hash(i + vec2<f32>(0.0, 1.0)), cloud_hash(i + vec2<f32>(1.0, 1.0)), u.x), u.y);
}

const CLOUD_HEIGHT: f32 = 3000.0;
// Ft across a cloud's first octave: puffs a few hundred ft to a
// thousand across.
const CLOUD_SIZE: f32 = 1800.0;

// How much of the sun gets past the clouds to `world`, 0 to 1.
fn cloud_shade(world: vec3<f32>) -> f32 {
    if (enh.modern.x <= 0.0) {
        return 1.0;
    }
    let l = enh.to_sun.xyz;
    let up = max(l.y, 0.2);
    let on_layer = world.xz + l.xz / up * (CLOUD_HEIGHT - world.y) + vec2<f32>(enh.modern.y, enh.modern.y * 0.4);
    var q = on_layer / CLOUD_SIZE;
    var sum = 0.0;
    var amp = 0.5;
    // Two octaves: the shadow is soft, finer ones would not show (and
    // each is a few dozen sums a pixel).
    for (var k = 0; k < 2; k++) {
        sum += cloud_noise(q) * amp;
        q = vec2<f32>(q.x * 1.6 - q.y * 1.2, q.x * 1.2 + q.y * 1.6) + 7.1;
        amp *= 0.5;
    }
    let density = smoothstep(0.42, 0.6, sum);
    return 1.0 - density * enh.modern.x;
}


fn mirrored(r: vec3<f32>, rough: f32) -> vec3<f32> {
    if (enh.ibl.x < 0.5) {
        return plain_mirrored(r, rough);
    }
    // Below the horizon a ripple shows the far bank, darker than the sky.
    let blur = 0.04 + 0.12 * rough;
    let up = vec3<f32>(r.x, max(r.y, 0.02), r.z);
    let sky = sky_reflected(normalize(up), blur);
    // As bright at the horizon as the plain water's sky, which matches
    // the haze the scene fades into; the cube gives its colour and how it
    // changes overhead and round toward the sun.
    let horizon = sky_reflected(normalize(vec3<f32>(r.x, 0.02, r.z)), blur);
    let k = clamp(luminance(plain_mirrored(vec3<f32>(r.x, 0.0, r.z), rough)) / max(luminance(horizon), 1e-3), 0.5, 4.0);
    return sky * k * mix(0.7, 1.0, smoothstep(-0.05, 0.1, r.y));
}

fn fogged(colour: vec3<f32>, alpha: f32, world: vec3<f32>) -> vec4<f32> {
    let dist = length(world - globals.camera.xyz);
    return vec4<f32>(apply_haze(colour, world, dist), alpha * (1.0 - haze_at(dist) * 0.5));
}

// The dust clouds' shadows (dust.rs), put in by enhance::shader after the
// sun's own: the dust as the sun sees it, how thick it is along each of
// its rays and how deep into it that thickness lies (its mean and spread),
// so what is past a cloud is shaded by it and what is in front is not.

// How much of the sun gets through the dust to `world`, 0 to 1.
fn dust_through(world: vec3<f32>) -> f32 {
    if (enh.dust.x < 0.5) {
        return 1.0;
    }
    let p = enh.dust_view * vec4<f32>(world, 1.0);
    let uv = vec2<f32>(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    if (any(uv < vec2<f32>(0.0)) || any(uv > vec2<f32>(1.0))) {
        return 1.0;
    }
    let m = textureSampleLevel(dust_map, dust_sampler, uv, 0.0);
    if (m.r < 0.01) {
        return 1.0;
    }
    let mean = m.g / m.r;
    // At least a puff's depth, so a lone puff shades its far side softly.
    let spread = sqrt(max(m.b / m.r - mean * mean, 0.0)) + enh.dust.y;
    let past = smoothstep(-1.6, 1.6, (p.z - mean) / spread);
    return exp(-m.r * past);
}

// How much of the sun reaches `world`: past what is solid, then the dust
// and the clouds overhead.
fn sun_visible(world: vec3<f32>, n: vec3<f32>, dist: f32, lift: f32) -> f32 {
    return sun_solid(world, n, dist, lift) * dust_through(world) * cloud_shade(world);
}
