struct Line {
  a: vec4f,
  b: vec4f,
  color: vec4f,
};

@group(1) @binding(0) var<storage, read> lines: array<Line>;

struct Stroke {
  @builtin(position) clip: vec4f,
  @location(0) side: vec2f,
  @location(1) @interpolate(flat) color: vec4f,
  @location(2) @interpolate(flat) width: f32,
};

@vertex
fn vs_line(@builtin(vertex_index) i: u32, @builtin(instance_index) id: u32) -> Stroke {
  let l = lines[id];
  let ends = array<f32, 6>(0.0, 1.0, 0.0, 0.0, 1.0, 1.0);
  let sides = array<f32, 6>(-1.0, -1.0, 1.0, 1.0, -1.0, 1.0);
  var a = view.view_proj * vec4f(l.a.xyz, 1.0);
  var b = view.view_proj * vec4f(l.b.xyz, 1.0);
  let near = view.proj.z * 1.01;
  if (view.eye.w < 0.5) {
    if (a.w < near && b.w < near) {
      return Stroke(vec4f(0.0, 0.0, -1.0, 1.0), vec2f(0.0), vec4f(0.0), 0.0);
    }
    if (a.w < near) {
      a = mix(a, b, (near - a.w) / (b.w - a.w));
    } else if (b.w < near) {
      b = mix(b, a, (near - b.w) / (a.w - b.w));
    }
  }
  let dims = view.size.xy;
  let pa = a.xy / a.w * dims * 0.5;
  let pb = b.xy / b.w * dims * 0.5;
  let along = pb - pa;
  let len = max(length(along), 1e-4);
  let t = along / len;
  let n = vec2f(-t.y, t.x);
  let reach = l.a.w * 0.5 + 1.0;
  let s = sides[i];
  let e = ends[i];
  let at = select(a, b, e > 0.5);
  let p = select(pa, pb, e > 0.5) + n * s * reach + t * (e * 2.0 - 1.0) * l.a.w * 0.5;
  return Stroke(vec4f(p / dims * 2.0 * at.w, at.z + at.w * 1e-5, at.w), vec2f(s * reach, 0.0), l.color, l.a.w);
}

@fragment
fn fs_line(s: Stroke) -> @location(0) vec4f {
  let a = saturate(s.width * 0.5 + 0.5 - abs(s.side.x)) * s.color.a;
  let m = max(s.color.r, max(s.color.g, s.color.b));
  return vec4f(s.color.rgb / (1.0 + m) * a, a);
}
