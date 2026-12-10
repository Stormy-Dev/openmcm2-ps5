// The enhanced drawing's real sky (sky.rs), none of it the game's: the
// sky's colour from overhead to the horizon by where the sun is, the sun's
// disc and glow, clouds that drift and are lit from the sun, and the
// painted sky's distant hills kept along the horizon.

struct SkyGlobals {
    turn: mat4x4<f32>,
    // From the screen back to a way to look, in drawing coordinates.
    inverse: mat4x4<f32>,
};

@group(0) @binding(0) var<uniform> sky_globals: SkyGlobals;
@group(0) @binding(1) var faces: texture_2d_array<f32>;
@group(0) @binding(2) var faces_sampler: sampler;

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

struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) ndc: vec2<f32>,
};

@vertex
fn vs_full(@builtin(vertex_index) i: u32) -> Out {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u)) * 2.0 - 1.0;
    var out: Out;
    // At the far plane, behind everything.
    out.position = vec4<f32>(p, 1.0, 1.0);
    out.ndc = p;
    return out;
}

fn hash(p: vec2<f32>) -> f32 {
    let q = fract(p * vec2<f32>(0.1031, 0.1030));
    let r = q + dot(q, q.yx + 33.33);
    return fract((r.x + r.y) * r.x);
}

fn noise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2<f32>(1.0, 0.0)), u.x), mix(hash(i + vec2<f32>(0.0, 1.0)), hash(i + vec2<f32>(1.0, 1.0)), u.x), u.y);
}

fn fbm(p: vec2<f32>) -> f32 {
    var sum = 0.0;
    var amp = 0.5;
    var q = p;
    for (var k = 0; k < 6; k++) {
        sum += noise(q) * amp;
        q = vec2<f32>(q.x * 1.6 - q.y * 1.2, q.x * 1.2 + q.y * 1.6) + 7.1;
        amp *= 0.5;
    }
    return sum;
}

// The painted sky in way `d` (drawing coordinates), from the side faces.
fn painted(d: vec3<f32>) -> vec4<f32> {
    let g = vec3<f32>(d.x, d.y, -d.z);
    let a = abs(g);
    var face = 0;
    var uv = vec2<f32>(0.0);
    if (a.z >= a.x) {
        if (g.z > 0.0) {
            face = 0;
            uv = vec2<f32>(g.x, g.y) / a.z;
        } else {
            face = 2;
            uv = vec2<f32>(-g.x, g.y) / a.z;
        }
    } else {
        if (g.x < 0.0) {
            face = 1;
            uv = vec2<f32>(g.z, g.y) / a.x;
        } else {
            face = 3;
            uv = vec2<f32>(-g.z, g.y) / a.x;
        }
    }
    let t = vec2<f32>((uv.x + 1.0) * 0.5, (1.0 - uv.y) * 0.5);
    return textureSampleLevel(faces, faces_sampler, t, face, 0.0);
}

@fragment
fn fs_real(in: Out) -> @location(0) vec4<f32> {
    let far = sky_globals.inverse * vec4<f32>(in.ndc, 1.0, 1.0);
    let d = normalize(far.xyz / far.w);
    let l = enh.to_sun.xyz;
    let s = max(dot(d, l), 0.0);
    let up = max(d.y, 0.0);
    // The sky's colour, bluer overhead, paler and lit by the sun low down.
    var c = mix(enh.horizon.rgb, enh.zenith.rgb, pow(up, 0.45));
    c += enh.sun.rgb * (pow(s, 8.0) * 0.18 + pow(s, 64.0) * 0.3) * (1.0 - enh.world.w * 0.7);
    if (d.y < 0.0) {
        c = enh.horizon.rgb * mix(1.0, 0.75, smoothstep(0.0, -0.3, d.y));
    }
    // The sun's disc, hidden by heavy cloud.
    let disc = smoothstep(0.99985, 0.99995, s) * 40.0 * (1.0 - enh.world.w);
    c += enh.sun.rgb * disc;
    // Clouds on a layer 3000 ft up, drifting with the wind.
    if (d.y > 0.01) {
        let p = d.xz / d.y * 3000.0 + vec2<f32>(enh.sky.z, enh.sky.z * 0.4);
        let cover = enh.world.w;
        let q = p / 5000.0;
        let f = fbm(q);
        // Puffs with firm edges in fair weather, a sheet when overcast.
        let lo = mix(0.62, 0.3, cover);
        let density = smoothstep(lo, lo + mix(0.12, 0.3, cover), f);
        // Lit from the sun's side: thinner toward the sun, brighter.
        let toward = fbm(q + l.xz * 0.08);
        let lit = clamp(0.55 + (f - toward) * 4.0, 0.15, 1.0);
        let shade = mix(vec3<f32>(0.42, 0.45, 0.52), vec3<f32>(1.0), lit) * mix(enh.zenith.rgb * 0.6 + enh.horizon.rgb * 0.4, enh.sun.rgb * 1.2 + vec3<f32>(0.25), 0.7);
        let rim = pow(s, 12.0) * (1.0 - density) * 0.8;
        let cloud = shade * (1.0 - enh.world.z * 0.4) + enh.sun.rgb * rim;
        let fade = smoothstep(0.01, 0.2, d.y);
        c = mix(c, cloud, density * fade);
    }
    // The painted sky's hills and trees along the horizon, where it is
    // not sky: unlike the painted sky above it.
    if (d.y < 0.22 && d.y > -0.05) {
        let here = painted(d);
        let above = painted(normalize(vec3<f32>(d.x, 0.35, d.z)));
        // Land is darker than the sky above it, and stands on the horizon:
        // painted clouds low down are neither.
        let darker = smoothstep(0.1, 0.2, dot(above.rgb - here.rgb, vec3<f32>(0.3, 0.59, 0.11)));
        let foot = painted(normalize(vec3<f32>(d.x, 0.005, d.z)));
        let grounded = smoothstep(0.08, 0.16, dot(above.rgb - foot.rgb, vec3<f32>(0.3, 0.59, 0.11)));
        let dim = 1.0 - smoothstep(0.4, 0.55, dot(here.rgb, vec3<f32>(0.3, 0.59, 0.11)));
        let land = darker * grounded * dim * here.a * foot.a * (1.0 - smoothstep(0.1, 0.2, d.y));
        let hazed = mix(here.rgb, enh.horizon.rgb, 0.35);
        c = mix(c, hazed, land);
    }
    return vec4<f32>(c * enh.sky.w, 1.0);
}
