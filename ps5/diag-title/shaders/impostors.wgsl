// The far trees' pictures from round about (impostor.rs): a tree drawn
// into its picture, its colour and the way its leaves face; then the
// pictures' smaller copies.

struct Cell {
    view_proj: mat4x4<f32>,
    // The tree's foot (its vertices are placed), and the way to the eye.
    foot: vec4<f32>,
    eye: vec4<f32>,
};

@group(0) @binding(0) var<uniform> cell: Cell;
@group(1) @binding(0) var tex: texture_2d<f32>;
@group(1) @binding(1) var tex_sampler: sampler;

struct Out {
    @builtin(position) clip: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) color: vec4<f32>,
    @location(2) normal: vec3<f32>,
};

@vertex
fn vs_tree(
    @location(0) position: vec3<f32>,
    @location(1) normal: vec4<f32>,
    @location(2) uv: vec2<f32>,
    @location(3) color: vec4<f32>,
    @location(4) node: u32,
) -> Out {
    var out: Out;
    out.clip = cell.view_proj * vec4<f32>(position - cell.foot.xyz, 1.0);
    out.uv = uv;
    out.color = color;
    out.normal = normal.xyz;
    return out;
}

struct Pictures {
    @location(0) colour: vec4<f32>,
    @location(1) normal: vec4<f32>,
};

@fragment
fn fs_tree(in: Out) -> Pictures {
    let texel = textureSample(tex, tex_sampler, in.uv) * in.color;
    if (texel.a < 0.5) {
        discard;
    }
    // A leaf seen from behind faces the eye's side.
    var n = normalize(in.normal + vec3<f32>(0.0, 1e-5, 0.0));
    if (dot(n, cell.eye.xyz) < 0.0) {
        n = -n;
    }
    var out: Pictures;
    out.colour = vec4<f32>(texel.rgb, 1.0);
    out.normal = vec4<f32>(n * 0.5 + 0.5, 1.0);
    return out;
}

@group(0) @binding(1) var src: texture_2d<f32>;

@vertex
fn vs_full(@builtin(vertex_index) i: u32) -> @builtin(position) vec4<f32> {
    let p = vec2<f32>(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
}

@fragment
fn fs_down(@builtin(position) at: vec4<f32>) -> @location(0) vec4<f32> {
    let p = vec2<i32>(at.xy) * 2;
    var sum = vec3<f32>(0.0);
    var solid = 0.0;
    for (var k = 0; k < 4; k++) {
        let t = textureLoad(src, p + vec2<i32>(k & 1, k >> 1), 0);
        sum += t.rgb * t.a;
        solid += t.a;
    }
    if (solid <= 0.0) {
        return vec4<f32>(0.0);
    }
    return vec4<f32>(sum / solid, min(solid * 0.25 * 1.35, 1.0));
}
