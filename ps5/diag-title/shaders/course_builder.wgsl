
struct U {
    view_proj: mat4x4<f32>,
    eye: vec4<f32>,
    sun: vec4<f32>,
    ring: vec4<f32>,
    ring_color: vec4<f32>,
    fog: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: U;

struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) world: vec3<f32>,
    @location(1) normal: vec3<f32>,
    @location(2) color: vec3<f32>,
};

@vertex
fn vs(@location(0) p: vec3<f32>, @location(1) n: vec3<f32>, @location(2) c: vec3<f32>) -> Out {
    var o: Out;
    o.position = u.view_proj * vec4<f32>(p, 1.0);
    o.world = p;
    o.normal = n;
    o.color = c;
    return o;
}

@fragment
fn fs(i: Out) -> @location(0) vec4<f32> {
    let n = normalize(i.normal);
    let light = 0.30 + 0.95 * max(dot(n, normalize(u.sun.xyz)), 0.0);
    var c = i.color * light;
    // Faint 100 ft squares, for scale.
    let g = i.world.xz / 100.0;
    let w = fwidth(g);
    let f = abs(fract(g - 0.5) - 0.5) / max(w, vec2<f32>(1e-4));
    let line = 1.0 - min(min(f.x, f.y), 1.0);
    c = mix(c, c * 0.8, line * 0.35);
    // The brush's ring and a light tint inside it.
    if (u.ring.w > 0.5) {
        let d = distance(i.world.xz, u.ring.xy);
        let e = abs(d - u.ring.z) / max(fwidth(d), 1e-4);
        let rim = 1.0 - clamp(e - 0.75, 0.0, 1.0);
        let inside = select(0.0, 0.12, d < u.ring.z);
        c = mix(c, u.ring_color.rgb, max(rim, inside));
    }
    // Haze with distance.
    let dist = distance(i.world, u.eye.xyz);
    let haze = 1.0 - exp(-dist * u.fog.w);
    c = mix(c, u.fog.rgb, clamp(haze, 0.0, 0.6));
    return vec4<f32>(c, 1.0);
}

// The AI riders: lit and hazed, with no squares or brush on them.
@fragment
fn fs_plain(i: Out) -> @location(0) vec4<f32> {
    let n = normalize(i.normal);
    let light = 0.40 + 0.85 * abs(dot(n, normalize(u.sun.xyz)));
    var c = i.color * light;
    let dist = distance(i.world, u.eye.xyz);
    let haze = 1.0 - exp(-dist * u.fog.w);
    c = mix(c, u.fog.rgb, clamp(haze, 0.0, 0.6));
    return vec4<f32>(c, 1.0);
}
