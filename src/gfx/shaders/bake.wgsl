struct Face {
  right: vec4f,
  up: vec4f,
  look: vec4f,
};

@group(0) @binding(0) var<uniform> face: Face;

const TAU = 6.28318530718;

fn radical(i: u32) -> f32 {
  return f32(reverseBits(i)) * 2.3283064365386963e-10;
}

fn facing(uv: vec2f) -> vec3f {
  let p = uv * 2.0 - 1.0;
  return normalize(face.look.xyz + p.x * face.right.xyz - p.y * face.up.xyz);
}

@fragment
fn fs_prefilter(s: Screen) -> @location(0) vec4f {
  let n = facing(s.uv);
  let rough = face.right.w;
  if (rough < 0.01) {
    return vec4f(studio(n, 0.0), 1.0);
  }
  let t = normalize(cross(select(vec3f(0.0, 0.0, 1.0), vec3f(1.0, 0.0, 0.0), abs(n.z) > 0.9), n));
  let b = cross(n, t);
  let a = rough * rough;
  let count = u32(face.up.w);
  var sum = vec3f(0.0);
  var weight = 0.0;
  for (var i = 0u; i < count; i++) {
    let e = vec2f((f32(i) + 0.5) / f32(count), radical(i));
    let cos_t = sqrt((1.0 - e.y) / (1.0 + (a * a - 1.0) * e.y));
    let sin_t = sqrt(1.0 - cos_t * cos_t);
    let h = t * (cos(e.x * TAU) * sin_t) + b * (sin(e.x * TAU) * sin_t) + n * cos_t;
    let l = 2.0 * dot(n, h) * h - n;
    let w = dot(n, l);
    if (w > 0.0) {
      sum += studio(l, 0.25 * a) * w;
      weight += w;
    }
  }
  return vec4f(sum / max(weight, 1e-4), 1.0);
}

@fragment
fn fs_irradiance(s: Screen) -> @location(0) vec4f {
  let n = facing(s.uv);
  let t = normalize(cross(select(vec3f(0.0, 0.0, 1.0), vec3f(1.0, 0.0, 0.0), abs(n.z) > 0.9), n));
  let b = cross(n, t);
  let count = u32(face.up.w);
  var sum = vec3f(0.0);
  for (var i = 0u; i < count; i++) {
    let e = vec2f((f32(i) + 0.5) / f32(count), radical(i));
    let r = sqrt(e.y);
    let l = t * (cos(e.x * TAU) * r) + b * (sin(e.x * TAU) * r) + n * sqrt(1.0 - e.y);
    sum += studio(l, 0.08);
  }
  return vec4f(sum / f32(count), 1.0);
}
