struct Tap {
  texel: vec2f,
  pad: vec2f,
};

@group(0) @binding(0) var<uniform> tap: Tap;
@group(0) @binding(1) var source: texture_2d<f32>;
@group(0) @binding(2) var mask: texture_2d<f32>;
@group(0) @binding(3) var samp: sampler;

fn decoded(uv: vec2f) -> vec3f {
  let c = textureSampleLevel(source, samp, uv, 0.0).rgb;
  let m = max(c.x, max(c.y, c.z));
  return c / max(1.0 - m, 0.02);
}

@fragment
fn fs_bright(s: Screen) -> @location(0) vec4f {
  var sum = vec3f(0.0);
  var weight = 0.0;
  var glow = 0.0;
  for (var i = 0; i < 4; i++) {
    let uv = s.uv + (vec2f(f32(i & 1), f32(i >> 1u)) * 2.0 - 1.0) * tap.texel;
    let c = decoded(uv);
    let m = max(c.x, max(c.y, c.z));
    let keep = max(m - 2.0, 0.0) / max(m, 1e-4);
    let w = 1.0 / (1.0 + m * 0.25);
    sum += c * keep * w;
    weight += w;
    glow += textureSampleLevel(mask, samp, uv, 0.0).g;
  }
  return vec4f(sum / weight, glow * 0.25);
}

@fragment
fn fs_down(s: Screen) -> @location(0) vec4f {
  let t = tap.texel;
  var c = textureSampleLevel(source, samp, s.uv, 0.0) * 4.0;
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, -t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, -t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, t.y), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, t.y), 0.0);
  return c * 0.125;
}

@fragment
fn fs_up(s: Screen) -> @location(0) vec4f {
  let t = tap.texel;
  var c = textureSampleLevel(source, samp, s.uv + vec2f(-t.x * 2.0, 0.0), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x * 2.0, 0.0), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(0.0, -t.y * 2.0), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(0.0, t.y * 2.0), 0.0);
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, -t.y), 0.0) * 2.0;
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, -t.y), 0.0) * 2.0;
  c += textureSampleLevel(source, samp, s.uv + vec2f(-t.x, t.y), 0.0) * 2.0;
  c += textureSampleLevel(source, samp, s.uv + vec2f(t.x, t.y), 0.0) * 2.0;
  return c / 12.0;
}

@fragment
fn fs_soften(s: Screen) -> @location(0) vec4f {
  var sum = vec4f(0.0);
  var weight = 0.0;
  for (var i = -5; i <= 5; i++) {
    let w = exp(-f32(i * i) / 11.0);
    sum += textureSampleLevel(source, samp, s.uv + tap.texel * f32(i), 0.0) * w;
    weight += w;
  }
  return sum / weight;
}
