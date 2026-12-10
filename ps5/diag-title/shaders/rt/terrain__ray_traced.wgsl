enable wgpu_ray_query;
struct Globals {
    view_proj: mat4x4<f32>,
    camera: vec4<f32>,
    // x: samples per side, y: world units per terrain unit,
    // z: terrain units per texture tile, w: tiles per side
    grid: vec4<f32>,
    // The fog's colour, and its start and end in x and y.
    fog: vec4<f32>,
    fog_range: vec4<f32>,
    // The scene's ambient and sun colours (0..1 of the game's 0..255) and
    // the way to the sun.
    ambient: vec4<f32>,
    sun: vec4<f32>,
    to_sun: vec4<f32>,
    // The player's shadow: from the drawing to its mask, and whether it
    // falls (x).
    shadow_view: mat4x4<f32>,
    shadow_on: vec4<f32>,
};


@group(0) @binding(0) var<uniform> globals: Globals;
@group(0) @binding(1) var textures: texture_2d_array<f32>;
@group(0) @binding(2) var tex_sampler: sampler;
@group(0) @binding(3) var tile_map: texture_2d<u32>;
// The scene's detail texture (GrayNoise.tga): a colour, and how much of
// it to lay over each texel in its alpha.
@group(0) @binding(4) var detail: texture_2d<f32>;
@group(0) @binding(5) var detail_sampler: sampler;
// The player's shadow's mask: the bike and rider as the sun sees them.
@group(0) @binding(6) var shadow_mask: texture_2d<f32>;
@group(0) @binding(7) var shadow_sampler: sampler;
// The free pack's fine ground (fine_ground.rs): per terrain sample its
// two ground materials and the second's share, their full-size pictures,
// and per material one over the feet a repeat covers (x) and whether it
// has a picture (y). ground_info.on: x 1 when on, y the baked tiles' feet
// per texel, z the pictures' side.
struct GroundInfo {
    on: vec4<f32>,
    repeats: array<vec4<f32>, 12>,
};
@group(0) @binding(8) var ground_map: texture_2d<u32>;
@group(0) @binding(9) var ground_pictures: texture_2d_array<f32>;
@group(0) @binding(10) var ground_sampler: sampler;
@group(0) @binding(11) var<uniform> ground_info: GroundInfo;

// How much of the player's shadow falls on `world`: the mask laid along
// the light (0x4df8c0's texture matrix), shrunk to half its size as
// 0x4e0520 does, and drawn half dark (0x4df4d0: alpha 0x80).
fn shadow_at(world: vec3<f32>) -> f32 {
    let p = globals.shadow_view * vec4<f32>(world, 1.0);
    let uv = vec2<f32>(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    let step = 0.5 / 128.0;
    var m = 0.0;
    m += textureSampleLevel(shadow_mask, shadow_sampler, uv + vec2<f32>(-step, -step), 0.0).r;
    m += textureSampleLevel(shadow_mask, shadow_sampler, uv + vec2<f32>(step, -step), 0.0).r;
    m += textureSampleLevel(shadow_mask, shadow_sampler, uv + vec2<f32>(-step, step), 0.0).r;
    m += textureSampleLevel(shadow_mask, shadow_sampler, uv + vec2<f32>(step, step), 0.0).r;
    let inside = all(uv > vec2<f32>(0.0)) && all(uv < vec2<f32>(1.0));
    return select(0.0, 0.25 * m * 0.5 * globals.shadow_on.x, inside);
}

struct VertexOut {
    @builtin(position) clip: vec4<f32>,
    @location(0) terrain_xz: vec2<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) world: vec3<f32>,
};

@vertex
fn vs_main(
    @builtin(vertex_index) index: u32,
    @location(0) height: f32,
    @location(1) normal: vec4<f32>,
) -> VertexOut {
    let size = u32(globals.grid.x);
    let xz = vec2<f32>(f32(index % size), f32(index / size));
    // z is flipped: the game is left-handed, the viewer right-handed.
    let world = vec3<f32>(xz.x, height, -xz.y) * globals.grid.y;
    var out: VertexOut;
    out.clip = globals.view_proj * vec4<f32>(world, 1.0);
    out.terrain_xz = xz;
    out.normal = normalize(normal.xyz * vec3<f32>(1.0, 1.0, -1.0));
    out.world = world;
    return out;
}

/// How far into a tile, in tiles, it fades into its neighbour.
const BAND: f32 = 0.08;

/// Tile `cell`'s texture at tile coordinate `t`, which may lie just
/// outside it (the sampler clamps to its edge).
fn tile(t: vec2<f32>, cell: vec2<i32>, ddx: vec2<f32>, ddy: vec2<f32>) -> vec3<f32> {
    let tiles = i32(globals.grid.w);
    let c = clamp(cell, vec2<i32>(0), vec2<i32>(tiles - 1));
    let layer = textureLoad(tile_map, c, 0).r;
    if (layer == 0xffffu) {
        return vec3<f32>(0.45, 0.42, 0.36);
    }
    let at = tile_layer(layer, t - vec2<f32>(c));
    let k = select(1.0, 0.5, layer >= 0x8000u);
    return textureSampleGrad(textures, tex_sampler, at.xy, u32(at.z), ddx * k, ddy * k).rgb;
}

// A tile map value's layer, and where `uv` (0 to 1 over the tile) falls in
// it: four tiles to a layer (renderer::fit_layers) when the top bit is set.
fn tile_layer(raw: u32, uv: vec2<f32>) -> vec3<f32> {
    if (raw < 0x8000u) {
        return vec3<f32>(uv, f32(raw));
    }
    let q = (raw >> 13u) & 3u;
    let edge = 1.0 / f32(textureDimensions(textures).x);
    let inside = clamp(uv, vec2<f32>(edge), vec2<f32>(1.0 - edge));
    return vec3<f32>((inside + vec2<f32>(f32(q & 1u), f32(q >> 1u))) * 0.5, f32(raw & 0x1fffu));
}

// How much material `m`'s picture brightens or darkens the baked colour
// at `feet`: its full-size texel over the same spot blurred to the baked
// tiles' texel size, so only the finer detail is added.
fn fine_ratio(m: u32, feet: vec2<f32>, dx: vec2<f32>, dy: vec2<f32>) -> vec3<f32> {
    let r = ground_info.repeats[m];
    if (r.y == 0.0) {
        return vec3<f32>(1.0);
    }
    let uv = feet * r.x;
    let fine = textureSampleGrad(ground_pictures, ground_sampler, uv, m, dx * r.x, dy * r.x).rgb;
    let baked = log2(max(ground_info.on.y * ground_info.on.z * r.x, 1.0));
    let coarse = textureSampleLevel(ground_pictures, ground_sampler, uv, m, baked).rgb;
    return clamp(fine / max(coarse, vec3<f32>(0.01)), vec3<f32>(0.35), vec3<f32>(2.2));
}

// The free pack's fine detail over the baked colour at terrain sample
// coordinate `xz`, 1 where there is none.
fn fine_ground(xz: vec2<f32>) -> vec3<f32> {
    let feet = xz * globals.grid.y;
    let dx = dpdx(feet);
    let dy = dpdy(feet);
    if (ground_info.on.x == 0.0) {
        return vec3<f32>(1.0);
    }
    // The four samples round the pixel, each giving its two materials
    // their shares; the two with the most between them are drawn.
    let size = vec2<i32>(textureDimensions(ground_map));
    let i0 = vec2<i32>(floor(xz));
    let f = fract(xz);
    var w = array<f32, 12>(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    for (var k = 0; k < 4; k++) {
        let o = vec2<i32>(k & 1, k >> 1u);
        let c = textureLoad(ground_map, clamp(i0 + o, vec2<i32>(0), size - 1), 0);
        let bw = select(1.0 - f.x, f.x, o.x == 1) * select(1.0 - f.y, f.y, o.y == 1);
        let share = f32(c.b) / 255.0;
        w[min(c.r, 11u)] += bw * (1.0 - share);
        w[min(c.g, 11u)] += bw * share;
    }
    var a = 0u;
    for (var m = 1u; m < 12u; m++) {
        if (w[m] > w[a]) {
            a = m;
        }
    }
    var b = select(0u, 1u, a == 0u);
    for (var m = 0u; m < 12u; m++) {
        if (m != a && w[m] > w[b]) {
            b = m;
        }
    }
    let wb = w[b] / max(w[a] + w[b], 1e-4);
    var ratio = fine_ratio(a, feet, dx, dy) * (1.0 - wb);
    if (wb > 0.02) {
        ratio += fine_ratio(b, feet, dx, dy) * wb;
    } else {
        ratio += vec3<f32>(wb);
    }
    return ratio;
}

// The ground's colour at a pixel, as the game shows it, before its
// shadow and fog.
fn ground(in: VertexOut) -> vec3<f32> {
    return ground_soft(in, 1.0);
}

// The painted ground, its texture read `soft` times blurrier (a coarser
// mip): Enhanced+ softens the painted streaks near the eye, where the photo
// materials' own grain takes over.
fn ground_soft(in: VertexOut, soft: f32) -> vec3<f32> {
    // Continuous coordinates in tiles, so mip selection has no seams.
    let t = in.terrain_xz / globals.grid.z;
    let ddx = dpdx(t) * soft;
    let ddy = dpdy(t) * soft;
    let cell = vec2<i32>(floor(t));
    // Each tile is its own texture, so their edges need not match (the
    // upscaled ones least of all): near an edge, fade into the next tile
    // so no line shows. Halfway across the band at the edge itself, both
    // sides take half of each, so the colour runs on across it.
    let f = fract(t);
    let towards = vec2<i32>(select(-1, 1, f.x >= 0.5), select(-1, 1, f.y >= 0.5));
    let edge = min(f, 1.0 - f);
    let blend = 0.5 * (1.0 - smoothstep(vec2<f32>(0.0), vec2<f32>(BAND), edge));
    // Most of a tile lies outside the bands (blend 0 there), where the
    // neighbours' share is nothing and so they are not looked up: the
    // colour is the same to the bit.
    let own = tile(t, cell, ddx, ddy);
    var row = own;
    if (blend.x > 0.0) {
        row = mix(own, tile(t, cell + vec2<i32>(towards.x, 0), ddx, ddy), blend.x);
    }
    var mixed_tiles = row;
    if (blend.y > 0.0) {
        var other = tile(t, cell + vec2<i32>(0, towards.y), ddx, ddy);
        if (blend.x > 0.0) {
            other = mix(other, tile(t, cell + towards, ddx, ddy), blend.x);
        }
        mixed_tiles = mix(row, other, blend.y);
    }
    let base = mixed_tiles * fine_ground(in.terrain_xz);
    // The detail texture, once over each tile, blended over the texel in
    // the game's own colour space (its second texture stage,
    // BLENDTEXTUREALPHA).
    // 0x50b990 maps it as the tile's own texture coordinates.
    let d = textureSampleGrad(detail, detail_sampler, 0.03125 + 0.9375 * f, 0.9375 * ddx, 0.9375 * ddy);
    let mixed = mix(pow(base, vec3<f32>(1.0 / 2.2)), d.rgb, d.a);
    return pow(mixed, vec3<f32>(2.2));
}

@fragment
fn fs_main(in: VertexOut) -> @location(0) vec4<f32> {
    let detailed = ground(in);
    // The game never lights the terrain: its textures have the light
    // painted in. 0x47fed0 could light it as the objects, but only when
    // 0x50b140 is asked to (+0xc34), and the scene loader (0x4e3f14)
    // never asks.
    var light = 1.0 - shadow_at(in.world);
    // Ground with no light painted into it (the Free Pack's and the
    // Course Builder's tracks): shaded softly as it faces the sun, level
    // ground as it was, so hills read as hills.
    if (globals.shadow_on.y > 0.0) {
        let n = normalize(in.normal);
        let lum = vec3<f32>(0.3, 0.59, 0.11);
        let amb = dot(globals.ambient.rgb, lum);
        let sun = dot(globals.sun.rgb, lum);
        let level = amb + sun * max(globals.to_sun.y, 0.25);
        let here = amb + sun * max(dot(n, globals.to_sun.xyz), 0.0);
        light *= clamp(mix(1.0, here / max(level, 0.05), 0.75 * globals.shadow_on.y), 0.55, 1.2);
    }
    let sky = globals.fog.rgb;
    let dist = length(in.world - globals.camera.xyz);
    let range = max(globals.fog_range.y - globals.fog_range.x, 1.0);
    let fog = clamp((dist - globals.fog_range.x) / range, 0.0, 1.0);
    return vec4<f32>(mix(detailed * light, sky, fog), 1.0);
}

// ---- The enhanced drawing (graphics.rs), none of it the game's. ----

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
@group(1) @binding(8) var rt_shadows: texture_2d<f32>;
@group(1) @binding(9) var rt_scene: acceleration_structure;
@group(1) @binding(10) var<storage, read> rt_cutouts: array<vec4<f32>>;
@group(1) @binding(11) var rt_masks: texture_2d_array<f32>;
@group(1) @binding(12) var rt_sampler: sampler;
@group(1) @binding(13) var<storage, read> rt_vertices: array<u32>;
@group(1) @binding(14) var<storage, read> rt_nodes: array<mat4x4<f32>>;
@group(1) @binding(15) var<storage, read> rt_hits: array<vec4<u32>>;
@group(1) @binding(16) var rt_colours: texture_2d_array<f32>;
@group(1) @binding(17) var rt_ground: texture_2d<f32>;
@group(1) @binding(18) var<storage, read> rt_points: array<f32>;
@group(1) @binding(19) var<storage, read> rt_terrain: array<u32>;
@group(1) @binding(20) var rt_lamps: texture_2d<f32>;
@group(1) @binding(2) var sun_sampler: sampler_comparison;
// The photo materials (materials.rs): colour and roughness, normal and
// height; dirt, packed dirt, grass, rock, sand.
@group(1) @binding(3) var material_colour: texture_2d_array<f32>;
@group(1) @binding(4) var material_normal: texture_2d_array<f32>;
@group(1) @binding(5) var material_sampler: sampler;
// How deep the tyres have rutted the ground.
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

fn sun_mapped(world: vec3<f32>, n: vec3<f32>, dist: f32, lift: f32) -> f32 {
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
fn headlight_none(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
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
fn headlight_soft_none(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    return headlight_at(world, n, dist);
}

// Whether the sun reaches `p`, a point in the air, past what is solid: -1
// here, for not known (the shadow maps are read per pixel); the ray-traced
// scene's (enhanced_rt.wgsl) answers when it is drawn.
fn sun_point_mapped(p: vec3<f32>) -> f32 {
    return -1.0;
}

// What a reflection from `origin` along `dir` shows: here only the sky,
// `sky`; the ray-traced scene's (enhanced_rt.wgsl) takes its place when it
// is drawn.
fn reflection_sky(origin: vec3<f32>, dir: vec3<f32>, sky: vec3<f32>) -> vec3<f32> {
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


// The game's light, ambient plus the sun as squarely as `n` faces it.
fn game_light(n: vec3<f32>, sun: f32) -> vec3<f32> {
    return globals.ambient.rgb + globals.sun.rgb * max(dot(n, globals.to_sun.xyz), 0.0) * sun;
}

const DIRT: i32 = 0;
const PACKED: i32 = 1;
const GRASS: i32 = 2;
const ROCK: i32 = 3;
const SAND: i32 = 4;

// How many ft each material's texture spans.
fn material_scale(m: i32) -> f32 {
    switch m {
        case 0: { return 5.0; }
        case 1: { return 7.0; }
        case 2: { return 4.0; }
        case 3: { return 14.0; }
        default: { return 8.0; }
    }
}

struct Sample {
    colour: vec3<f32>,
    rough: f32,
    // The normal in the texture's own frame (z out of it), and the height.
    normal: vec3<f32>,
    height: f32,
};

// Material `m` at `uv` (in its texture's own repeats), with the
// derivatives taken before any branch.
fn sample_material(m: i32, uv: vec2<f32>, ddx: vec2<f32>, ddy: vec2<f32>) -> Sample {
    let c = textureSampleGrad(material_colour, material_sampler, uv, m, ddx, ddy);
    let n = textureSampleGrad(material_normal, material_sampler, uv, m, ddx, ddy);
    var out: Sample;
    out.colour = c.rgb / max(enh.material_average[m].rgb, vec3<f32>(0.02));
    out.rough = c.a;
    out.normal = normalize(n.xyz * 2.0 - 1.0);
    out.height = n.a;
    return out;
}

// Hex tiling (after Heitz and Neyret's by-example noise and Mikkelsen's
// "Practical Real-Time Hex-Tiling", JCGT 2022): the plane cut into
// triangles; each corner shows the texture turned and shifted its own
// way, and a point blends the three corners round it, the blend sharpened
// so mostly one shows and favouring the highest (stones over the dirt
// between), so no repeat shows and no smear either.
struct Hex {
    w: vec3<f32>,
    // Each corner's turn (cos, sin) and shift.
    r0: vec4<f32>,
    r1: vec4<f32>,
    r2: vec4<f32>,
};

fn hex_corner(v: vec2<f32>) -> vec4<f32> {
    let h = fract(sin(vec3<f32>(dot(v, vec2<f32>(127.1, 311.7)), dot(v, vec2<f32>(269.5, 183.3)), dot(v, vec2<f32>(419.2, 371.9)))) * 43758.547);
    let a = h.x * 6.2832;
    return vec4<f32>(cos(a), sin(a), h.y * 7.0, h.z * 7.0);
}

// The corners round `uv` (in the texture's repeats): about two patches
// to a repeat.
fn hex_grid(uv: vec2<f32>) -> Hex {
    let g = uv * 2.6;
    let skewed = vec2<f32>(g.x - g.y * 0.57735027, g.y * 1.15470054);
    let base = floor(skewed);
    let t = fract(skewed);
    let z = 1.0 - t.x - t.y;
    var out: Hex;
    if (z > 0.0) {
        out.w = vec3<f32>(z, t.y, t.x);
        out.r0 = hex_corner(base);
        out.r1 = hex_corner(base + vec2<f32>(0.0, 1.0));
        out.r2 = hex_corner(base + vec2<f32>(1.0, 0.0));
    } else {
        out.w = vec3<f32>(-z, 1.0 - t.y, 1.0 - t.x);
        out.r0 = hex_corner(base + vec2<f32>(1.0, 1.0));
        out.r1 = hex_corner(base + vec2<f32>(1.0, 0.0));
        out.r2 = hex_corner(base + vec2<f32>(0.0, 1.0));
    }
    return out;
}

fn hex_turn(r: vec4<f32>, v: vec2<f32>) -> vec2<f32> {
    return vec2<f32>(r.x * v.x - r.y * v.y, r.y * v.x + r.x * v.y);
}

// One corner's look: the texture turned, its normal turned back.
fn hex_look(m: i32, r: vec4<f32>, uv: vec2<f32>, ddx: vec2<f32>, ddy: vec2<f32>) -> Sample {
    var s = sample_material(m, hex_turn(r, uv) + r.zw, hex_turn(r, ddx), hex_turn(r, ddy));
    let back = vec4<f32>(r.x, -r.y, 0.0, 0.0);
    s.normal = vec3<f32>(hex_turn(back, s.normal.xy), s.normal.z);
    return s;
}

fn hex_weights(w: vec3<f32>, h: vec3<f32>) -> vec3<f32> {
    let w2 = w * w;
    let lift = vec3<f32>(0.15) + h;
    let k = w2 * w2 * w * lift * lift;
    return k / max(k.x + k.y + k.z, 1e-5);
}

fn hex_sample(m: i32, uv: vec2<f32>, ddx: vec2<f32>, ddy: vec2<f32>) -> Sample {
    let g = hex_grid(uv);
    let a = hex_look(m, g.r0, uv, ddx, ddy);
    let b = hex_look(m, g.r1, uv, ddx, ddy);
    let c = hex_look(m, g.r2, uv, ddx, ddy);
    let k = hex_weights(g.w, vec3<f32>(a.height, b.height, c.height));
    var out: Sample;
    out.colour = a.colour * k.x + b.colour * k.y + c.colour * k.z;
    out.rough = a.rough * k.x + b.rough * k.y + c.rough * k.z;
    out.normal = normalize(a.normal * k.x + b.normal * k.y + c.normal * k.z);
    out.height = a.height * k.x + b.height * k.y + c.height * k.z;
    return out;
}

// One look of material `m`, hex tiled when that is on.
fn material_look(m: i32, uv: vec2<f32>, ddx: vec2<f32>, ddy: vec2<f32>) -> Sample {
    if (enh.extra.x > 0.5) {
        return hex_sample(m, uv, ddx, ddy);
    }
    return sample_material(m, uv, ddx, ddy);
}

// Material `m` on the level, seen from above, twice at different sizes
// and turns so its repeats do not show; `dx`, `dy` are the derivatives of
// the level's x, z, taken before any branch.
// Far off (`single` 1), where its repeats are too small to see, the
// second look is left out: each is the texture's own on average.
fn material_level(m: i32, world: vec3<f32>, dx: vec2<f32>, dy: vec2<f32>, single: f32) -> Sample {
    let s = material_scale(m);
    let uv = world.xz / s;
    let a = material_look(m, uv, dx / s, dy / s);
    if (single >= 1.0) {
        return a;
    }
    let turn = mat2x2<f32>(0.8 * 0.37, 0.6 * 0.37, -0.6 * 0.37, 0.8 * 0.37);
    let uv2 = turn * uv + 0.31;
    let b = sample_material(m, uv2, turn * (dx / s), turn * (dy / s));
    var out: Sample;
    out.colour = mix(a.colour * mix(vec3<f32>(1.0), b.colour, 0.45), a.colour, single);
    out.rough = mix(mix(a.rough, b.rough, 0.3), a.rough, single);
    out.normal = normalize(mix(vec3<f32>(a.normal.xy + b.normal.xy * 0.5, a.normal.z), a.normal, single));
    out.height = mix(mix(a.height, b.height, 0.35), a.height, single);
    return out;
}

// The ground's own sorts by its painted colour (in the game's 0..1) and
// how steep it is: how much is grass, rock, sand and packed dirt (the
// rest is loose dirt).
fn sorts(painted: vec3<f32>, up: f32) -> vec4<f32> {
    let c = pow(painted, vec3<f32>(1.0 / 2.2));
    let lum = dot(c, vec3<f32>(0.3, 0.55, 0.15));
    let hi = max(c.r, max(c.g, c.b));
    let lo = min(c.r, min(c.g, c.b));
    let sat = (hi - lo) / max(hi, 0.01);
    let grass = smoothstep(0.0, 0.05, c.g - c.r * 0.93) * smoothstep(0.0, 0.03, c.g - c.b);
    let grey = 1.0 - smoothstep(0.12, 0.25, sat);
    let steep = smoothstep(0.62, 0.42, up);
    let rock = max(grey * smoothstep(0.25, 0.4, lum) * 0.8, steep) * (1.0 - grass * 0.7);
    let sand = smoothstep(0.55, 0.7, lum) * smoothstep(0.1, 0.25, c.r - c.b) * (1.0 - rock);
    let packed = smoothstep(0.38, 0.52, lum) * (1.0 - sand) * (1.0 - grass) * (1.0 - rock);
    return vec4<f32>(grass, rock, sand, packed);
}

// The game's sun and sky light on a surface facing `n` (0..1 of 255 each),
// with `sun` of the sun reaching it.
fn real_light(n: vec3<f32>, sun: f32) -> vec3<f32> {
    let sky = mix(0.95, 1.3, n.y * 0.5 + 0.5);
    return globals.ambient.rgb * sky + globals.sun.rgb * max(dot(n, globals.to_sun.xyz), 0.0) * sun;
}

// The same where only `seen` of the sky's light gets past the hills.
fn real_light_seen(n: vec3<f32>, sun: f32, seen: f32) -> vec3<f32> {
    let sky = mix(0.95, 1.3, n.y * 0.5 + 0.5) * seen;
    return globals.ambient.rgb * sky + globals.sun.rgb * max(dot(n, globals.to_sun.xyz), 0.0) * sun;
}

// How much still water the ground drawn last holds, for the screen's
// reflections (post.wgsl fs_ssr): 0 dry.
var<private> water_here: f32 = 0.0;

// How far down a rut is, 0 to 1, from the ruts' map (ruts.rs): sunk
// once a few tyres have run there, deeper as more do.
fn rut_shape(v: f32) -> f32 {
    return smoothstep(0.16, 0.3, v) * 0.6 + smoothstep(0.3, 1.0, v) * 0.4;
}

// How near the relief steps reach (ft), and how deep the ground's
// heights are taken to be at most (ft): a stone or clod's height.
const RELIEF_REACH: f32 = 32.0;
const RELIEF_DEPTH: f32 = 0.25;
const RELIEF_STEPS: i32 = 8;

// Material `m`'s height (0 low, 1 high) at `xz`, as it is drawn.
fn relief_height(m: i32, xz: vec2<f32>, dx: vec2<f32>, dy: vec2<f32>) -> f32 {
    let s = material_scale(m);
    return material_look(m, xz / s, dx / s, dy / s).height;
}

// Relief (parallax occlusion) mapping on the level ground: where the eye's
// ray, coming down through a layer RELIEF_DEPTH deep, first meets the
// heights of material `m`; the point it meets them at is drawn in place
// of `world`. Faded out toward RELIEF_REACH and on steep ground.
fn relief(m: i32, world: vec3<f32>, n: vec3<f32>, dist: f32, dx: vec2<f32>, dy: vec2<f32>) -> vec3<f32> {
    let fade = (1.0 - smoothstep(RELIEF_REACH * 0.6, RELIEF_REACH, dist)) * smoothstep(0.6, 0.85, n.y);
    if (fade <= 0.0) {
        return world;
    }
    let v = normalize(globals.camera.xyz - world);
    // Across the ground per unit down, held back at grazing angles.
    let across = -v.xz / max(v.y, 0.25) * RELIEF_DEPTH * fade;
    let step = 1.0 / f32(RELIEF_STEPS);
    var depth = 0.0;
    var h = relief_height(m, world.xz, dx, dy);
    var before_depth = 0.0;
    var before_gap = 1.0 - h;
    for (var i = 0; i < RELIEF_STEPS; i++) {
        let gap = (1.0 - h) - depth;
        if (gap <= 0.0) {
            // Between the last step and this one, where the gap closed.
            let t = before_gap / max(before_gap - gap, 1e-4);
            depth = mix(before_depth, depth, t);
            break;
        }
        before_depth = depth;
        before_gap = gap;
        depth += step;
        h = relief_height(m, world.xz + across * depth, dx, dy);
    }
    return vec3<f32>(world.x + across.x * depth, world.y, world.z + across.y * depth);
}

// The new ground: the painted colour with its light taken out, the photo
// materials' detail laid over it by what each part of the ground is, and
// then lit by the sun as it really falls, bumps, ruts and shadows and all.
fn new_ground(in: VertexOut, painted: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    let w = sorts(painted, n.y);
    // Blend by weight and by height, so grass grows between the stones
    // rather than fading into them.
    var weights = array<f32, 5>(
        max(1.0 - w.x - w.y - w.z - w.w, 0.0),
        w.w,
        w.x,
        w.y,
        w.z,
    );
    // How near the detail shows (see below), and where only one look of
    // each material is needed.
    let detail = enh.haze.w;
    let reach = 0.5 + detail;
    let near = 1.0 - smoothstep(180.0 * reach, 450.0 * reach, dist);
    let single = smoothstep(80.0, 120.0, dist);
    // Only the materials that are here are looked up, and only where their
    // detail shows; past it, only their sheen and the puddles' hollows
    // would use them, and an average does.
    let dx = dpdx(in.world.xz);
    let dy = dpdy(in.world.xz);
    // Up close, the ground's own heights stepped through along the eye's
    // ray, so stones and clods stand up and hide what is behind them.
    var at = in.world;
    if (enh.extra.z > 0.5 && dist < RELIEF_REACH) {
        var main_here = 0;
        for (var m = 1; m < 5; m++) {
            if (weights[m] > weights[main_here]) {
                main_here = m;
            }
        }
        at = relief(main_here, in.world, n, dist, dx, dy);
    }
    var level: array<Sample, 5>;
    for (var m = 0; m < 5; m++) {
        if (near > 0.0 && weights[m] > 0.0) {
            level[m] = material_level(m, at, dx, dy, single);
        } else {
            level[m] = Sample(vec3<f32>(1.0), 0.6, vec3<f32>(0.0, 0.0, 1.0), 0.4);
        }
    }
    // Rock is seen from three sides, so cliffs are not smeared.
    let rs = material_scale(ROCK);
    let dzy = vec2<f32>(dpdx(in.world.z), dpdx(in.world.y)) / rs;
    let dzy2 = vec2<f32>(dpdy(in.world.z), dpdy(in.world.y)) / rs;
    let dxy = dpdx(in.world.xy) / rs;
    let dxy2 = dpdy(in.world.xy) / rs;
    var side_x: Sample;
    var side_z: Sample;
    if (weights[ROCK] > 0.0 && near > 0.0) {
        side_x = sample_material(ROCK, in.world.zy / rs, dzy, dzy2);
        side_z = sample_material(ROCK, in.world.xy / rs, dxy, dxy2);
    } else {
        side_x = level[ROCK];
        side_z = level[ROCK];
    }
    var best = 0.0;
    for (var m = 0; m < 5; m++) {
        weights[m] = weights[m] * (0.35 + level[m].height);
        best = max(best, weights[m]);
    }
    var total = 0.0;
    for (var m = 0; m < 5; m++) {
        weights[m] = max(weights[m] - best * 0.55, 0.0);
        total += weights[m];
    }
    var colour = vec3<f32>(0.0);
    var normal = vec3<f32>(0.0);
    var rough = 0.0;
    var surface = 0.0;
    for (var m = 0; m < 5; m++) {
        if (weights[m] <= 0.0) {
            continue;
        }
        let k = weights[m] / max(total, 1e-4);
        var s = level[m];
        if (m == ROCK) {
            let t = abs(n);
            let tw = t * t * t / dot(t * t, t);
            s.colour = s.colour * tw.y + side_x.colour * tw.x + side_z.colour * tw.z;
            s.normal = normalize(s.normal * tw.y + side_x.normal * tw.x + side_z.normal * tw.z);
        }
        colour += s.colour * k;
        normal += s.normal * k;
        rough += s.rough * k;
        surface += level[m].height * k;
    }
    // The detail fades with distance, where the painted colour suffices;
    // mostly its light and dark, a little of its own colour.
    // `detail=` (enh.haze.w, 0 to 1) sets how strongly, and how far.
    // Close up (and more so on Enhanced+): the photo dirt laid on firmly
    // near the eye, so it reads as real dirt (clods, stones, grain) at the
    // wheels; Enhanced+ also keeps more of the photo's own colour.
    let ng = next_gen();
    let firm = close_up();
    colour = mix(vec3<f32>(luminance(colour)), colour, select(0.35, 0.6, ng));
    if (firm) {
        // The photo's clods and stones darker and lighter, so the grain
        // reads at riding speed and not as noise.
        colour = pow(max(colour, vec3<f32>(0.0)), vec3<f32>(select(1.3, 1.5, ng)));
    }
    // Gently: the painted ground stays what the eye reads.
    let lay = select(0.35 + 0.5 * detail, select(max(0.35 + 0.5 * detail, 0.8), 0.95, ng), firm);
    colour = mix(vec3<f32>(1.0), colour, near * lay);
    // Further off, where the painted texture is stretched soft, the main
    // material again at six times its size: only its light and dark,
    // faintly, so the middle distance has grain without new colour.
    var main = 0;
    for (var m = 1; m < 5; m++) {
        if (weights[m] > weights[main]) {
            main = m;
        }
    }
    let big = material_scale(main) * 6.0;
    let grain = material_look(main, in.world.xz / big, dx / big, dy / big).colour;
    let middle = smoothstep(40.0, 160.0, dist) * (1.0 - smoothstep(700.0, 1600.0, dist));
    colour *= mix(1.0, luminance(grain), middle * 0.9 * detail);
    // The normal from the texture's frame to the world's: across is +x,
    // up the texture is -z.
    let t = normalize(vec3<f32>(1.0, 0.0, 0.0) - n * n.x);
    let b = cross(t, n);
    let nm = normalize(mix(vec3<f32>(0.0, 0.0, 1.0), normalize(normal), near * select(0.4 + 0.5 * detail, 1.0, firm)));
    var bent = normalize(t * nm.x + b * nm.y + n * nm.z);
    // The ruts: dark, damp grooves where the tyres have run.
    var rut = 0.0;
    var worn = 0.0;
    var lip = 0.0;
    // How much smoother and shinier the tyres have packed the ground: the
    // gentle wear only; the ruts are loose, matte dirt.
    var packed = 0.0;
    if (enh.ruts.w > 1.5) {
        // The gentle wear: where the tyres have run, again and again, the
        // ground packs a little darker and smoother, a soft band with no
        // grooves, blurred over a couple of feet.
        let ruv = (in.world.xz - enh.ruts.xy) / enh.ruts.z;
        let r = 1.0 / enh.ruts.z;
        var sum = 0.0;
        for (var i = 0; i < 9; i++) {
            let o = vec2<f32>(f32(i % 3) - 1.0, f32(i / 3) - 1.0) * 1.4 * r;
            sum += textureSampleLevel(rut_map, rut_sampler, ruv + o, 0.0).r;
        }
        worn = smoothstep(0.0, 0.05, sum / 9.0);
        packed = worn;
    } else if (enh.ruts.w > 0.5) {
        // Tyre marks that build up into ruts: each pass of a tyre adds a
        // little to the map (ruts.rs), so a line ridden once is a faint,
        // packed mark, and the racing line ridden lap after lap sinks
        // into a dark, damp rut with loose dirt pushed up either side and
        // a gently packed band round it all. Close by only the shape and
        // the dirt's grain; far off just the band, as the map's texels
        // would shimmer.
        let ruv = (in.world.xz - enh.ruts.xy) / enh.ruts.z;
        let e = 1.5 / 8192.0;
        let c = textureSampleLevel(rut_map, rut_sampler, ruv, 0.0).r;
        let px = textureSampleLevel(rut_map, rut_sampler, ruv + vec2<f32>(e, 0.0), 0.0).r;
        let nx = textureSampleLevel(rut_map, rut_sampler, ruv - vec2<f32>(e, 0.0), 0.0).r;
        let pz = textureSampleLevel(rut_map, rut_sampler, ruv + vec2<f32>(0.0, e), 0.0).r;
        let nz = textureSampleLevel(rut_map, rut_sampler, ruv - vec2<f32>(0.0, e), 0.0).r;
        var ring = 0.0;
        for (var i = 0; i < 4; i++) {
            let o = vec2<f32>(f32(i % 2) * 2.0 - 1.0, f32(i / 2) * 2.0 - 1.0) * 2.4 * e;
            ring += textureSampleLevel(rut_map, rut_sampler, ruv + o, 0.0).r;
        }
        let blur = (px + nx + pz + nz + ring) / 8.0;
        let close = 1.0 - smoothstep(50.0 * reach, 160.0 * reach, dist);
        // Read as a contour of the map, smoothed a little first (a tent
        // over the nearest texels) so the edge follows the tyre's line
        // rather than the map's texels and the joins between one frame's
        // line and the next; only gently broken up by the dirt's grain,
        // so the edge is never ragged.
        let tent = (c * 4.0 + px + nx + pz + nz) / 8.0;
        let rough_edge = 0.92 + 0.16 * clamp(surface, 0.0, 1.0);
        let here = mix(blur, tent, close) * mix(1.0, rough_edge, close);
        let mark = smoothstep(0.02, 0.07, here);
        rut = smoothstep(0.14, 0.32, here);
        let deep = smoothstep(0.3, 1.0, here);
        // Loose dirt pushed out just beside a rut.
        lip = smoothstep(0.06, 0.16, blur) * (1.0 - smoothstep(0.08, 0.18, here)) * close;
        worn = smoothstep(0.0, 0.3, blur) * (0.15 + 0.15 * (1.0 - close)) + mark * 0.2 * (1.0 - rut) + deep * 0.25;
        // The rut's walls, from its shape round about: from the wider ring
        // of samples, so the light on them rolls smoothly. Only close by:
        // far off `close` is 0 and the walls show nothing, so the four
        // taps are left out.
        var hx = 0.0;
        var hz = 0.0;
        if (close > 0.0) {
            let ring_x = (textureSampleLevel(rut_map, rut_sampler, ruv + vec2<f32>(2.4 * e, 0.0), 0.0).r + px) * 0.5;
            let ring_nx = (textureSampleLevel(rut_map, rut_sampler, ruv - vec2<f32>(2.4 * e, 0.0), 0.0).r + nx) * 0.5;
            let ring_z = (textureSampleLevel(rut_map, rut_sampler, ruv + vec2<f32>(0.0, 2.4 * e), 0.0).r + pz) * 0.5;
            let ring_nz = (textureSampleLevel(rut_map, rut_sampler, ruv - vec2<f32>(0.0, 2.4 * e), 0.0).r + nz) * 0.5;
            hx = (rut_shape(ring_x) - rut_shape(ring_nx)) * 0.75;
            hz = (rut_shape(ring_z) - rut_shape(ring_nz)) * 0.75;
        }
        bent = normalize(bent + vec3<f32>(hx, 0.0, hz) * 0.8 * close * near);
    }
    // Take out the light the painter put in: as the scene's sun would
    // have lit the land's shape, half of it.
    let flat_light = globals.ambient.rgb + globals.sun.rgb * max(globals.to_sun.y, 0.0);
    let baked = mix(vec3<f32>(1.0), max(real_light(n, 1.0), vec3<f32>(0.05)) / max(flat_light, vec3<f32>(0.05)), 0.5);
    let albedo_game = pow(painted, vec3<f32>(1.0 / 2.2)) / baked;
    var albedo = pow(max(albedo_game, vec3<f32>(0.0)), vec3<f32>(2.2)) * colour;
    albedo *= 1.0 - rut * 0.16;
    albedo *= mix(vec3<f32>(1.0), vec3<f32>(0.55, 0.52, 0.5), worn);
    // Loose dirt thrown up beside a rut: drier, a little lighter.
    albedo *= 1.0 + lip * vec3<f32>(0.2, 0.19, 0.16);
    // The wet ground is darker.
    albedo *= 1.0 - enh.world.y * 0.35;
    // In the wet, puddles in the hollows of flat ground and in the ruts:
    // still water, darker below, the sky in it.
    var puddle = 0.0;
    if (enh.world.y > 0.0) {
        let swell = 0.5 + 0.3 * sin(in.world.x * 0.071 + sin(in.world.z * 0.05) * 2.0) * sin(in.world.z * 0.093);
        let low = 1.0 - smoothstep(0.32, 0.42, surface * 0.6 + swell * 0.5);
        puddle = clamp(max(low * smoothstep(0.95, 0.99, n.y), smoothstep(0.3, 0.7, rut)) * enh.world.y, 0.0, 1.0);
        bent = normalize(mix(bent, n, puddle));
        albedo *= 1.0 - puddle * 0.4;
    }
    let sun = sun_visible(in.world, n, dist, 0.4);
    // At night, against the track's own light, so the ground goes dark.
    let against = mix(flat_light, enh.night.yzw, enh.night.x);
    let light = real_light_seen(bent, sun, sky_seen(in.world)) / max(against, vec3<f32>(0.05));
    var lit = albedo * pow(max(light, vec3<f32>(0.0)), vec3<f32>(2.2)) * 1.05;
    // The bikes' headlights, as they light the ground's own colour.
    lit += albedo * headlight_at(in.world, n, dist);
    if (puddle > 0.0) {
        let eye = normalize(globals.camera.xyz - in.world);
        let r = reflect(-eye, n);
        var sky = mix(enh.horizon.rgb, enh.zenith.rgb, clamp(r.y, 0.0, 1.0));
        let fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(eye, n), 0.0), 5.0);
        // Ray traced, what stands round the water shows in it too.
        if (fresnel * puddle > 0.02) {
            sky = reflection(in.world + n * 0.1, r, sky);
        }
        lit = mix(lit, sky, fresnel * puddle * 0.85);
    }
    // For the screen's reflections: the puddles' still water, and the rest
    // of the wet ground a dim mirror.
    if (enh.sky_light.w > 0.5 && enh.world.y > 0.0) {
        water_here = clamp(puddle * 0.85 + enh.world.y * 0.2 * (1.0 - puddle), 0.0, 1.0) * (1.0 - haze_amount(dist));
    }
    // Ray traced, the rest of the wet ground is a dim, rippled mirror
    // too, as water's glancing angles make it: the far track shines with
    // the sky and what stands by it, the ground at the wheels hardly.
    if (enh.world.y > 0.0 && enh.traced.x > 0.5) {
        let eye = normalize(globals.camera.xyz - in.world);
        let rn = normalize(mix(bent, n, 0.8));
        let r = reflect(-eye, rn);
        let fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(eye, rn), 0.0), 5.0);
        // Dirt is no lake: at most a sixth of what it shows is reflected.
        let wet = min(fresnel * enh.world.y * (1.0 - puddle) * 0.35, 0.16);
        if (wet > 0.03 && r.y > 0.0) {
            let sky = mix(enh.horizon.rgb, enh.zenith.rgb, r.y);
            lit = mix(lit, reflection(in.world + n * 0.1, r, sky), wet);
        }
    }
    // A sheen off the smoother and the wet ground.
    let v = normalize(globals.camera.xyz - in.world);
    let h = normalize(globals.to_sun.xyz + v);
    let r = clamp(mix(rough, 0.15, enh.world.y) - packed * 0.25, 0.08, 1.0);
    let power = 2.0 / (r * r * r * r) - 2.0;
    let glint = pow(max(dot(bent, h), 0.0), power) * (power + 2.0) / 8.0 * 0.04 * sun * max(dot(bent, globals.to_sun.xyz), 0.0);
    lit += globals.sun.rgb * glint;
    // Under a stadium's floodlights the packed dirt catches their glints.
    let lamp = lamps(bent, v, clamp(1.0 - r, 0.0, 1.0) * 0.5 + packed * 0.2);
    lit += (albedo * lamp.x + albedo * lamp.y * 1.5) * vec3<f32>(1.0, 0.97, 0.92);
    return lit;
}

@fragment
fn fs_enhanced(in: VertexOut) -> @location(0) vec4<f32> {
    // Under the smooth ground round the eye (smooth.rs), the game's own
    // mesh gives way to it, but only SMOOTH_OVERLAP in from the patch's
    // edge: meshes meeting edge to edge leave pixels neither covers, and
    // the haze showed through as a bright line.
    let p = in.terrain_xz - enh.fine_ground.xy;
    let inside = vec2<f32>(SMOOTH_OVERLAP);
    if (enh.fine_ground.w > 0.5 && all(p > inside) && all(p < vec2<f32>(enh.fine_ground.z) - inside)) {
        discard;
    }
    return enhanced_ground(in);
}

// The ray-traced shadows' depth pass (rt.rs): the game's mesh where it is
// drawn, giving way to the smooth ground as fs_enhanced does, so the depth
// is of the very ground the scene shows.
@fragment
fn fs_rt_depth(in: VertexOut) {
    let p = in.terrain_xz - enh.fine_ground.xy;
    let inside = vec2<f32>(SMOOTH_OVERLAP);
    if (enh.fine_ground.w > 0.5 && all(p > inside) && all(p < vec2<f32>(enh.fine_ground.z) - inside)) {
        discard;
    }
}

@fragment
fn fs_smooth(in: VertexOut) -> @location(0) vec4<f32> {
    return enhanced_ground(in);
}

fn enhanced_ground(in: VertexOut) -> vec4<f32> {
    let dist = length(in.world - globals.camera.xyz);
    // Enhanced+, with the new ground: near the eye the painted texture's
    // smears give way to the photo dirt's grain (new_ground).
    let soft = select(1.0, mix(select(6.0, 12.0, next_gen()), 1.0, smoothstep(30.0, 160.0, dist)), close_up() && enh.more.x > 0.5);
    let colour = ground_soft(in, soft);
    let n = normalize(in.normal);
    // The new ground lights itself: none of the plain light below is
    // needed, and its shadow lookups were most of a pixel's cost.
    if (enh.more.x > 0.5) {
        let lit = new_ground(in, colour, n, dist);
        return vec4<f32>(apply_haze(lit, in.world, dist), select(1.0, 2.0 + water_here, water_here > 0.0));
    }
    let bumped = bump(n, in.world, luminance(colour), 1.2);
    // The textures have the land's light painted in, so keep it: only the
    // small bumps the texture suggests, and the objects' shadows, change
    // it, as they change the light the game would give the ground here.
    var light = vec3<f32>(1.0 - shadow_at(in.world));
    // At night against the track's own light, so the ground goes dark.
    let plain = max(mix(game_light(n, 1.0), enh.night.yzw, enh.night.x), vec3<f32>(0.05));
    if (enh.flags.y > 0.5) {
        let sun = sun_visible(in.world, n, dist, 0.4);
        light = game_light(n, sun) / plain;
    }
    if (enh.flags.x > 0.5) {
        let sun = select(1.0, sun_visible(in.world, n, dist, 0.4), enh.flags.y > 0.5);
        light = game_light(bumped, sun) / plain;
    }
    var lit = colour * pow(max(light, vec3<f32>(0.0)), vec3<f32>(2.2));
    lit += colour * headlight_at(in.world, n, dist);
    // Water marked past 2 in the alpha, which nothing else writes there.
    return vec4<f32>(apply_haze(lit, in.world, dist), select(1.0, 2.0 + water_here, water_here > 0.0));
}

// ---- The smooth ground round the eye (smooth.rs), only drawn. ----

// The terrain's heights (terrain units) and the game's normals.
@group(2) @binding(0) var heights: texture_2d<f32>;
@group(2) @binding(1) var normals: texture_2d<f32>;

// Smoothing moves the ground at most this far from the game's, ft.
const SMOOTH_MOST: f32 = 0.35;
// Cells over which the smoothing fades in from the patch's edge.
const SMOOTH_FADE: f32 = 6.0;
// Cells the game's mesh carries on under the patch's edge (fs_enhanced);
// the smoothing there is a hundredth of a foot at most.
const SMOOTH_OVERLAP: f32 = 0.5;
// Each cell is cut into this many a side (smooth.rs SPLIT).
const SMOOTH_SPLIT: u32 = 4u;

fn height_cell(i: vec2<i32>) -> f32 {
    let last = i32(globals.grid.x) - 1;
    return textureLoad(heights, clamp(i, vec2<i32>(0), vec2<i32>(last)), 0).r;
}

fn normal_cell(i: vec2<i32>) -> vec3<f32> {
    let last = i32(globals.grid.x) - 1;
    return textureLoad(normals, clamp(i, vec2<i32>(0), vec2<i32>(last)), 0).xyz;
}

// The game's ground at terrain point `t`: its triangles, split as the
// physics samples them (ride::ground), and their normals blended alike.
fn game_ground(t: vec2<f32>) -> vec4<f32> {
    let i = vec2<i32>(floor(t));
    let f = t - vec2<f32>(i);
    let a = height_cell(i);
    let b = height_cell(i + vec2<i32>(1, 0));
    let d = height_cell(i + vec2<i32>(0, 1));
    let e = height_cell(i + vec2<i32>(1, 1));
    let na = normal_cell(i);
    let nb = normal_cell(i + vec2<i32>(1, 0));
    let nd = normal_cell(i + vec2<i32>(0, 1));
    let ne = normal_cell(i + vec2<i32>(1, 1));
    // Weights of a, b, d, e.
    var w = vec4<f32>(0.0);
    if (((i.x ^ i.y) & 1) == 0) {
        if (f.y >= f.x) {
            w = vec4<f32>(1.0 - f.y, 0.0, f.y - f.x, f.x);
        } else {
            w = vec4<f32>(1.0 - f.x, f.x - f.y, 0.0, f.y);
        }
    } else if (f.x + f.y <= 1.0) {
        w = vec4<f32>(1.0 - f.x - f.y, f.x, f.y, 0.0);
    } else {
        w = vec4<f32>(0.0, 1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
    }
    let h = dot(w, vec4<f32>(a, b, d, e));
    let n = na * w.x + nb * w.y + nd * w.z + ne * w.w;
    return vec4<f32>(n, h);
}

fn catmull(p0: f32, p1: f32, p2: f32, p3: f32, t: f32) -> f32 {
    return p1 + 0.5 * t * (p2 - p0 + t * (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3 + t * (3.0 * (p1 - p2) + p3 - p0)));
}

// A smooth surface through the same heights.
fn smooth_height(t: vec2<f32>) -> f32 {
    let i = vec2<i32>(floor(t));
    let f = t - vec2<f32>(i);
    var row = vec4<f32>(0.0);
    for (var k = 0; k < 4; k++) {
        let z = i.y - 1 + k;
        row[k] = catmull(
            height_cell(vec2<i32>(i.x - 1, z)), height_cell(vec2<i32>(i.x, z)),
            height_cell(vec2<i32>(i.x + 1, z)), height_cell(vec2<i32>(i.x + 2, z)), f.x);
    }
    return catmull(row.x, row.y, row.z, row.w, f.y);
}

// How far the smooth ground lies off the game's at `t`, terrain units:
// kept within SMOOTH_MOST, and none at the patch's edge.
fn smooth_offset(t: vec2<f32>, base: f32) -> f32 {
    let most = SMOOTH_MOST / globals.grid.y;
    let p = t - enh.fine_ground.xy;
    let edge = min(min(p.x, p.y), min(enh.fine_ground.z - p.x, enh.fine_ground.z - p.y));
    return clamp(smooth_height(t) - base, -most, most) * smoothstep(0.0, SMOOTH_FADE, edge);
}

@vertex
fn vs_smooth(@builtin(vertex_index) index: u32) -> VertexOut {
    // The patch: enh.fine_ground.z cells a side from enh.fine_ground.xy, each cut
    // into SMOOTH_SPLIT a side.
    let split = SMOOTH_SPLIT;
    let side = u32(enh.fine_ground.z) * split + 1u;
    let t = enh.fine_ground.xy + vec2<f32>(f32(index % side), f32(index / side)) / f32(split);
    let game = game_ground(t);
    let off = smooth_offset(t, game.w);
    // Tilted by how the smoothing slopes.
    let step = 0.25;
    let gx = (smooth_offset(t + vec2<f32>(step, 0.0), game_ground(t + vec2<f32>(step, 0.0)).w) - off) / step;
    let gz = (smooth_offset(t + vec2<f32>(0.0, step), game_ground(t + vec2<f32>(0.0, step)).w) - off) / step;
    var n = normalize(game.xyz);
    n = normalize(n + vec3<f32>(-gx, 0.0, -gz) * n.y);
    let world = vec3<f32>(t.x, game.w + off, -t.y) * globals.grid.y;
    var out: VertexOut;
    out.clip = globals.view_proj * vec4<f32>(world, 1.0);
    out.terrain_xz = t;
    out.normal = normalize(n * vec3<f32>(1.0, 1.0, -1.0));
    out.world = world;
    return out;
}

// The ray-traced shadows (rt.rs), put in by enhance::ray_traced in place
// of the shadow maps' sun_visible (kept as sun_mapped): traced for each
// pixel before the scene is drawn (rt_shadow.wgsl), and read back here.

// How much of the sun reaches `world`, `dist` ft from the camera: what
// was traced round its place on screen, blended between the four pixels
// nearest it as a texture is filtered, but only those whose surface is
// about as far away, so an edge (a leaf, a rider against the hills, grass
// over the ground) takes its own side's. Blended, not picked, so the
// shadow's edges hold still as the camera moves by a fraction of a pixel.
fn sun_solid(world: vec3<f32>, n: vec3<f32>, dist: f32, lift: f32) -> f32 {
    if (enh.flags.y < 0.5) {
        return 1.0;
    }
    if (enh.traced.x < 0.5) {
        return sun_mapped(world, n, dist, lift);
    }
    let c = enh.view_proj * vec4<f32>(world, 1.0);
    if (c.w <= 0.0) {
        return 1.0;
    }
    let size = vec2<i32>(textureDimensions(rt_shadows));
    let uv = vec2<f32>(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
    let at = uv * vec2<f32>(size) - 0.5;
    let base = vec2<i32>(floor(at));
    let f = fract(at);
    let tolerance = dist * 0.03 + 0.3;
    var sum = 0.0;
    var weight = 0.0;
    for (var k = 0; k < 4; k++) {
        let o = vec2<i32>(k & 1, k >> 1u);
        let t = textureLoad(rt_shadows, clamp(base + o, vec2<i32>(0), size - 1), 0);
        let w = select(1.0 - f.x, f.x, o.x == 1) * select(1.0 - f.y, f.y, o.y == 1);
        if (abs(t.y - dist) < tolerance) {
            sum += t.x * w;
            weight += w;
        }
    }
    if (weight > 1e-4) {
        return sum / weight;
    }
    // None of them: the pixel round about whose surface is nearest as far.
    let p = clamp(vec2<i32>(uv * vec2<f32>(size)), vec2<i32>(0), size - 1);
    var best = textureLoad(rt_shadows, p, 0);
    var gap = abs(best.y - dist);
    for (var y = -1; y <= 1; y++) {
        for (var x = -1; x <= 1; x++) {
            let t = textureLoad(rt_shadows, clamp(p + vec2<i32>(x, y), vec2<i32>(0), size - 1), 0);
            let g = abs(t.y - dist);
            if (g < gap) {
                best = t;
                gap = g;
            }
        }
    }
    return best.x;
}

// ---- Reflections: what a ray meets, from the scene the shadows are
// traced in (rt.rs). ----

// How far a reflection looks, ft.
const RT_REACH: f32 = 6000.0;
// The object vertex words (objects.rs Vertex): position, normal, uv,
// colour, node.
const RT_WORDS: u32 = 9u;
const RT_NO_COLOUR: u32 = 0xffffffffu;

// Whether a cut-out triangle the ray meets is solid where it meets it.
fn rt_solid(c: RayIntersection) -> bool {
    let r = (c.instance_custom_data + c.primitive_index) * 2u;
    let a = rt_cutouts[r];
    let b = rt_cutouts[r + 1u];
    let w = c.barycentrics;
    let uv = a.xy * (1.0 - w.x - w.y) + a.zw * w.x + b.xy * w.y;
    return textureSampleLevel(rt_masks, rt_sampler, uv, i32(b.z), 0.0).r >= 0.5;
}

fn rt_point(i: u32) -> vec3<f32> {
    return vec3<f32>(rt_points[i * 3u], rt_points[i * 3u + 1u], rt_points[i * 3u + 2u]);
}

fn rt_word(i: u32, k: u32) -> f32 {
    return bitcast<f32>(rt_vertices[i * RT_WORDS + k]);
}

// Whether the sun reaches `p`: past solid things only, to be quick.
fn rt_sunlit(p: vec3<f32>) -> f32 {
    var rq: ray_query;
    rayQueryInitialize(&rq, rt_scene, RayDesc(RAY_FLAG_TERMINATE_ON_FIRST_HIT | RAY_FLAG_CULL_NO_OPAQUE, 0xffu, 0.0, RT_REACH, p, enh.to_sun.xyz));
    rayQueryProceed(&rq);
    return select(1.0, 0.0, rayQueryGetCommittedIntersection(&rq).kind != RAY_QUERY_INTERSECTION_NONE);
}

// What a reflection from `origin` along `dir` shows: what it meets, as
// the sun and the sky light it, hazed by how far it is; or `sky` when it
// meets nothing.
fn reflection(origin: vec3<f32>, dir: vec3<f32>, sky: vec3<f32>) -> vec3<f32> {
    if (enh.traced.x < 0.5) {
        return sky;
    }
    var rq: ray_query;
    rayQueryInitialize(&rq, rt_scene, RayDesc(RAY_FLAG_NONE, 0xffu, 0.0, RT_REACH, origin, dir));
    while (rayQueryProceed(&rq)) {
        let c = rayQueryGetCandidateIntersection(&rq);
        if (c.kind == RAY_QUERY_INTERSECTION_TRIANGLE && rt_solid(c)) {
            rayQueryConfirmIntersection(&rq);
        }
    }
    let hit = rayQueryGetCommittedIntersection(&rq);
    if (hit.kind == RAY_QUERY_INTERSECTION_NONE) {
        return sky;
    }
    let p = origin + dir * hit.t;
    let w = hit.barycentrics;
    let weights = vec3<f32>(1.0 - w.x - w.y, w.x, w.y);
    let to_sun = enh.to_sun.xyz;
    let flat_light = enh.ambient.rgb + enh.sun.rgb * max(to_sun.y, 0.0);
    var colour: vec3<f32>;
    if (hit.instance_index == 0u) {
        // The ground: its painted colour, which has the light of a level
        // sun in it, lit again as it faces the sun.
        let k = hit.primitive_index * 3u;
        let a = rt_point(rt_terrain[k]);
        let b = rt_point(rt_terrain[k + 1u]);
        let c = rt_point(rt_terrain[k + 2u]);
        var n = normalize(cross(b - a, c - a));
        if (n.y < 0.0) {
            n = -n;
        }
        let uv = vec2<f32>(p.x, -p.z) / enh.terrain.x / enh.terrain.y;
        let painted = textureSampleLevel(rt_ground, rt_sampler, uv, 0.0).rgb;
        let sun = rt_sunlit(p + n * 0.2);
        let light = (enh.ambient.rgb + enh.sun.rgb * max(dot(n, to_sun), 0.0) * sun) / max(flat_light, vec3<f32>(0.05));
        colour = painted * pow(clamp(light, vec3<f32>(0.0), vec3<f32>(1.6)), vec3<f32>(2.2));
    } else {
        // An object: its texture and vertex colours, lit as the game
        // lights it (objects.wgsl), turned with its part if it moves.
        let head = rt_hits[hit.instance_index / 2u];
        let base = select(select(head.x, head.y, hit.geometry_index == 1u), select(head.z, head.w, hit.geometry_index == 1u), (hit.instance_index & 1u) == 1u);
        let tri = rt_hits[base + hit.primitive_index];
        var n = vec3<f32>(0.0);
        var uv = vec2<f32>(0.0);
        var tint = vec4<f32>(0.0);
        for (var k = 0u; k < 3u; k++) {
            let i = tri[k];
            n += vec3<f32>(unpack2x16float(rt_vertices[i * RT_WORDS + 3u]), unpack2x16float(rt_vertices[i * RT_WORDS + 4u]).x) * weights[k];
            uv += vec2<f32>(rt_word(i, 5u), rt_word(i, 6u)) * weights[k];
            tint += unpack4x8unorm(rt_vertices[i * RT_WORDS + 7u]) * weights[k];
        }
        let node = rt_vertices[tri.x * RT_WORDS + 8u];
        if (hit.instance_index == rt_hits[1].w) {
            n = (rt_nodes[node & 0x0fffffffu] * vec4<f32>(n, 0.0)).xyz;
        }
        n = normalize(n + vec3<f32>(0.0, 1e-5, 0.0));
        if (dot(n, dir) > 0.0) {
            n = -n;
        }
        var albedo = tint.rgb;
        if (tri.w != RT_NO_COLOUR) {
            // Blurred by how far: a reflection is seldom sharp.
            let lod = clamp(log2(max(hit.t, 1.0) / 6.0), 0.0, 7.0);
            albedo *= textureSampleLevel(rt_colours, rt_sampler, uv, i32(tri.w), lod).rgb;
        }
        if ((node >> 31u) != 0u) {
            colour = albedo;
        } else {
            let sun = rt_sunlit(p + n * 0.1);
            let game = min(enh.ambient.rgb + enh.sun.rgb * max(dot(n, to_sun), 0.0) * sun, vec3<f32>(1.0));
            colour = albedo * pow(game, vec3<f32>(2.2));
        }
    }
    if (enh.flags.z > 0.5) {
        colour = mix(colour, enh.fog.rgb, haze_amount(hit.t));
    }
    return colour;
}

// Whether the sun reaches `p`, a point in the air (a puff of dust), past
// what is solid: asked of the scene itself, since the traced shadows are
// only of the surfaces on screen.
fn sun_point(p: vec3<f32>) -> f32 {
    if (enh.traced.x < 0.5) {
        return -1.0;
    }
    return rt_sunlit(p);
}

// The lamps' light at `world` softly, for what stands by the track: the mean
// of the traced light over a wide patch round it (5 x 5 pixels 3 apart),
// of those about as far away, so a thin rail's or post's pixels, each traced alone
// and easily lit or shaded by chance, are evened out.
fn headlight_soft(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    if (enh.headlights.x < 0.5) {
        return vec3<f32>(0.0);
    }
    let c = enh.view_proj * vec4<f32>(world, 1.0);
    if (c.w <= 0.0) {
        return vec3<f32>(0.0);
    }
    let size = vec2<i32>(textureDimensions(rt_lamps));
    let uv = vec2<f32>(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
    let at = vec2<i32>(uv * vec2<f32>(size));
    let tolerance = dist * 0.15 + 1.0;
    var sum = vec3<f32>(0.0);
    var weight = 0.0;
    for (var y = -2; y <= 2; y++) {
        for (var x = -2; x <= 2; x++) {
            let q = clamp(at + vec2<i32>(x, y) * 3, vec2<i32>(0), size - 1);
            if (abs(textureLoad(rt_shadows, q, 0).y - dist) < tolerance) {
                sum += textureLoad(rt_lamps, q, 0).rgb;
                weight += 1.0;
            }
        }
    }
    return sum / max(weight, 1.0);
}

// The bikes' headlights' light at `world` facing `n` (rt_shadow.wgsl
// traced it, shadows and all, for each pixel): read as the shadows are,
// from the pixels round about whose surface is about as far away.
fn headlight_at(world: vec3<f32>, n: vec3<f32>, dist: f32) -> vec3<f32> {
    if (enh.headlights.x < 0.5) {
        return vec3<f32>(0.0);
    }
    let c = enh.view_proj * vec4<f32>(world, 1.0);
    if (c.w <= 0.0) {
        return vec3<f32>(0.0);
    }
    let size = vec2<i32>(textureDimensions(rt_lamps));
    let uv = vec2<f32>(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
    let at = uv * vec2<f32>(size) - 0.5;
    let base = vec2<i32>(floor(at));
    let f = fract(at);
    let tolerance = dist * 0.03 + 0.3;
    var sum = vec3<f32>(0.0);
    var weight = 0.0;
    for (var k = 0; k < 4; k++) {
        let o = vec2<i32>(k & 1, k >> 1u);
        let q = clamp(base + o, vec2<i32>(0), size - 1);
        let t = textureLoad(rt_lamps, q, 0);
        let w = select(1.0 - f.x, f.x, o.x == 1) * select(1.0 - f.y, f.y, o.y == 1);
        if (abs(textureLoad(rt_shadows, q, 0).y - dist) < tolerance) {
            sum += t.rgb * w;
            weight += w;
        }
    }
    return sum / max(weight, 1e-4);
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
