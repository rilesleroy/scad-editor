@group(1) @binding(0) var depth_tex: texture_2d<f32>;
@group(1) @binding(1) var normal_tex: texture_2d<f32>;
@group(1) @binding(2) var occlusion_tex: texture_2d<f32>;

@fragment
fn fs_occlusion_blur(@builtin(position) at: vec4f) -> @location(0) vec4f {
  let p = vec2i(at.xy);
  let top = vec2i(textureDimensions(depth_tex)) - 1;
  let z = textureLoad(depth_tex, p, 0).x;
  if (z <= 0.0) {
    return vec4f(1.0);
  }
  let n = oct_decode(textureLoad(normal_tex, p, 0).xy);
  let z_dx = min(abs(textureLoad(depth_tex, min(p + vec2i(1, 0), top), 0).x - z), abs(textureLoad(depth_tex, max(p - vec2i(1, 0), vec2i(0)), 0).x - z));
  let z_dy = min(abs(textureLoad(depth_tex, min(p + vec2i(0, 1), top), 0).x - z), abs(textureLoad(depth_tex, max(p - vec2i(0, 1), vec2i(0)), 0).x - z));
  let slack = (z_dx + z_dy) * 3.0 + z * 0.002;
  var sum = vec2f(0.0);
  var weight = 0.0;
  for (var y = -2; y <= 2; y++) {
    for (var x = -2; x <= 2; x++) {
      let q = clamp(p + vec2i(x, y), vec2i(0), top);
      let qz = textureLoad(depth_tex, q, 0).x;
      let qn = oct_decode(textureLoad(normal_tex, q, 0).xy);
      let edge = select(1.0, 0.5, x == -2 || x == 2) * select(1.0, 0.5, y == -2 || y == 2);
      let w = edge * saturate(1.0 - abs(qz - z) / slack) * saturate(dot(n, qn) * 4.0 - 3.0) + select(0.0, 1e-4, x == 0 && y == 0);
      sum += textureLoad(occlusion_tex, q, 0).xy * w;
      weight += w;
    }
  }
  return vec4f(sum / weight, 0.0, 1.0);
}
