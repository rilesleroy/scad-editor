struct Box {
  dir: vec3f,
  half: vec2f,
  color: vec3f,
};

fn softbox(d: vec3f, dir: vec3f, half: vec2f, color: vec3f, blur: f32) -> vec3f {
  let n = normalize(dir);
  let u = normalize(cross(vec3f(0.0, 0.0, 1.0) + vec3f(0.001, 0.0, 0.0), n));
  let v = cross(n, u);
  let t = dot(d, n);
  if (t <= 0.02) {
    return vec3f(0.0);
  }
  let q = vec2f(dot(d, u), dot(d, v)) / t;
  let e = vec2f(0.05 + blur);
  let m = smoothstep(half + e, half - e, abs(q));
  let hot = 0.65 + 0.35 * exp(-dot(q / half, q / half) * 0.8);
  return color * (m.x * m.y * hot);
}

fn studio(d: vec3f, blur: f32) -> vec3f {
  let up = d.z * 0.5 + 0.5;
  var c = mix(vec3f(0.012, 0.012, 0.013), vec3f(0.10, 0.103, 0.11), up * up);
  c += softbox(d, vec3f(0.42, 0.62, 0.72), vec2f(0.62, 0.42), vec3f(3.5, 3.42, 3.28), blur);
  c += softbox(d, vec3f(-0.25, -0.05, 1.0), vec2f(0.62, 0.42), vec3f(1.05, 1.07, 1.12), blur);
  c += softbox(d, vec3f(0.38, -0.95, 0.22), vec2f(0.16, 0.85), vec3f(1.7, 1.74, 1.8), blur);
  c += softbox(d, vec3f(-0.82, 0.72, 0.30), vec2f(0.15, 0.75), vec3f(5.6, 5.75, 6.0), blur);
  c += softbox(d, vec3f(-0.82, -0.72, 0.34), vec2f(0.15, 0.75), vec3f(5.0, 5.15, 5.4), blur);
  let front = saturate(d.x * 0.8 + d.y * 0.25 + 0.1);
  c += vec3f(0.34, 0.335, 0.325) * front * front * smoothstep(-0.5, 0.5, d.z);
  return c;
}
