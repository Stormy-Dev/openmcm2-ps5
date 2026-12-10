
struct Out {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) color: vec4<f32>,
};

@vertex
fn vs_main(@location(0) position: vec2<f32>, @location(1) uv: vec2<f32>,
           @location(2) color: vec4<f32>) -> Out {
    var out: Out;
    out.position = vec4<f32>(position, 0.0, 1.0);
    out.uv = uv;
    // Tints are the game's own sRGB colours; the target blends in linear.
    let c = color.rgb;
    let lin = select(pow((c + 0.055) / 1.055, vec3<f32>(2.4)), c / 12.92, c <= vec3<f32>(0.04045));
    out.color = vec4<f32>(lin, color.a);
    return out;
}

@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var image_sampler: sampler;

// Sharp bilinear: a magnified texel stays a solid square, blended with
// its neighbour only across the last screen pixel at its edge, so the
// game's 640x480 art and text keep hard pixels at any window size without
// the uneven rows of plain nearest. Minified images (the hi-res pack)
// sample plainly.
@fragment
fn fs_main(in: Out) -> @location(0) vec4<f32> {
    let size = vec2<f32>(textureDimensions(image));
    let texel = in.uv * size;
    let per_pixel = max(fwidth(texel), vec2<f32>(1e-6));
    let edge = max(vec2<f32>(0.5) - 0.5 * per_pixel, vec2<f32>(0.0));
    let d = fract(texel) - 0.5;
    let f = (d - clamp(d, -edge, edge)) / per_pixel + 0.5;
    let uv = select((floor(texel) + f) / size, in.uv, per_pixel >= vec2<f32>(1.0));
    return textureSampleGrad(image, image_sampler, uv, dpdx(in.uv), dpdy(in.uv)) * in.color;
}
