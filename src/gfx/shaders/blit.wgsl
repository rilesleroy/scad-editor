struct Blit {
  texel: vec2f,
  linear_out: f32,
  pad: f32,
};

@group(0) @binding(0) var<uniform> blit: Blit;
@group(0) @binding(1) var source: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;

@fragment
fn fs_blit(s: Screen) -> @location(0) vec4f {
  let c = textureLoad(source, vec2i(s.clip.xy), 0).rgb;
  if (blit.linear_out > 0.5) {
    return vec4f(select(pow((c + 0.055) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(0.04045)), 1.0);
  }
  return vec4f(c, 1.0);
}

@fragment
fn fs_halve(s: Screen) -> @location(0) vec4f {
  let t = blit.texel;
  var c = textureSampleLevel(source, samp, s.uv, 0.0) * 4.0;
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, -t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, -t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, t.y), 0.0);
  return c * 0.125;
}
