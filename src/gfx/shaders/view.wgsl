struct View {
  view_proj: mat4x4f,
  view: mat4x4f,
  inv_view: mat4x4f,
  light_proj: mat4x4f,
  contact_proj: mat4x4f,
  eye: vec4f,
  light: vec4f,
  section: vec4f,
  size: vec4f,
  proj: vec4f,
  shade: vec4f,
  ground: vec4f,
  reach: vec4f,
  accent: vec4f,
};

struct Item {
  xform: mat4x4f,
  tint: vec4f,
  look: vec4f,
  ids: vec4u,
};

@group(0) @binding(0) var<uniform> view: View;
@group(0) @binding(1) var<storage, read> items: array<Item>;

const PI = 3.14159265359;

fn view_dir(world: vec3f) -> vec3f {
  if (view.eye.w > 0.5) {
    return view.inv_view[2].xyz;
  }
  return normalize(view.eye.xyz - world);
}

fn section_distance(world: vec3f) -> f32 {
  return dot(view.section.xyz, world) - view.section.w;
}

fn cap_point(world: vec3f) -> vec3f {
  let v = view_dir(world);
  let denom = dot(v, view.section.xyz);
  let t = -section_distance(world) / select(denom, 1e-5, abs(denom) < 1e-5);
  return world + v * max(t, 0.0);
}

fn oct_encode(n: vec3f) -> vec2f {
  let p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
  if (n.z >= 0.0) {
    return p;
  }
  return (1.0 - abs(p.yx)) * select(vec2f(-1.0), vec2f(1.0), p >= vec2f(0.0));
}

fn oct_decode(e: vec2f) -> vec3f {
  var n = vec3f(e, 1.0 - abs(e.x) - abs(e.y));
  let t = max(-n.z, 0.0);
  n = vec3f(n.xy + select(vec2f(t), vec2f(-t), n.xy >= vec2f(0.0)), n.z);
  return normalize(n);
}

fn facet(world: vec3f) -> vec3f {
  return cross(dpdx(world), dpdy(world));
}

fn crease_normal(world: vec3f, smooth_normal: vec3f, raw: vec3f, front: bool) -> vec3f {
  let n = normalize(smooth_normal);
  let len = length(raw);
  if (len < 1e-12) {
    return n;
  }
  var g = raw / len;
  g = select(-g, g, dot(g, view_dir(world)) > 0.0);
  g = select(-g, g, front);
  let k = smoothstep(0.93, 0.80, dot(g, n));
  return normalize(mix(n, g, k));
}
