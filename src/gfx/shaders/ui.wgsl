struct Ui {
  size: vec2f,
  scale: f32,
  spread: f32,
  pointer: vec2f,
  atlas: vec2f,
  reduce: f32,
  linear_out: f32,
  levels: f32,
  pad: f32,
};

struct Prim {
  kind: u32,
  clip: u32,
  radius: f32,
  border: f32,
  rect: vec4f,
  uv: vec4f,
  color: vec4f,
  color2: vec4f,
  glow: vec4f,
  glow_radius: f32,
  softness: f32,
  press: f32,
  merge: u32,
};

@group(0) @binding(0) var<uniform> ui: Ui;
@group(0) @binding(1) var<storage, read> prims: array<Prim>;
@group(0) @binding(2) var<storage, read> clips: array<vec4f>;

const PI = 3.14159265359;

fn deliver(c: vec4f) -> vec4f {
  if (ui.linear_out < 0.5 || c.a <= 0.0) {
    return c;
  }
  let s = c.rgb / c.a;
  return vec4f(select(pow((s + 0.055) / 1.055, vec3f(2.4)), s / 12.92, s <= vec3f(0.04045)) * c.a, c.a);
}

fn grain(p: vec2f) -> f32 {
  return fract(52.9829189 * fract(dot(p, vec2f(0.06711056, 0.00583715))));
}

fn to_clip(p: vec2f) -> vec4f {
  return vec4f(p.x / ui.size.x * 2.0 - 1.0, 1.0 - p.y / ui.size.y * 2.0, 0.0, 1.0);
}

fn clip_box(id: u32) -> vec4f {
  if (id >= arrayLength(&clips)) {
    return vec4f(0.0, 0.0, ui.size);
  }
  let c = clips[id] * ui.scale;
  return vec4f(c.xy, c.xy + max(c.zw, vec2f(0.0)));
}

fn clip_cover(p: vec2f, c: vec4f) -> f32 {
  let a = clamp(p - c.xy + 0.5, vec2f(0.0), vec2f(1.0)) * clamp(c.zw - p + 0.5, vec2f(0.0), vec2f(1.0));
  return a.x * a.y;
}

fn corner(i: u32) -> vec2f {
  let x = array<f32, 6>(0.0, 1.0, 0.0, 0.0, 1.0, 1.0);
  let y = array<f32, 6>(0.0, 0.0, 1.0, 1.0, 0.0, 1.0);
  return vec2f(x[i], y[i]);
}
