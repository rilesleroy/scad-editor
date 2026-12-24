@group(1) @binding(0) var depth_tex: texture_2d<f32>;
@group(1) @binding(1) var normal_tex: texture_2d<f32>;
@group(1) @binding(2) var shadow_tex: texture_depth_2d;
@group(1) @binding(3) var shadow_samp: sampler_comparison;

const SLICES = 3;
const STEPS = 4;
const BAYER = array<f32, 16>(0.0, 8.0, 2.0, 10.0, 12.0, 4.0, 14.0, 6.0, 3.0, 11.0, 1.0, 9.0, 15.0, 7.0, 13.0, 5.0);

fn view_point(px: vec2f, z: f32, dims: vec2f) -> vec3f {
  let ndc = vec2f(px.x / dims.x * 2.0 - 1.0, 1.0 - px.y / dims.y * 2.0);
  if (view.eye.w > 0.5) {
    return vec3f(ndc * view.proj.xy, -z);
  }
  return vec3f(ndc * view.proj.xy * z, -z);
}

fn load_point(px: vec2f, dims: vec2f) -> vec4f {
  let p = clamp(px, vec2f(0.0), dims - 1.0);
  let z = textureLoad(depth_tex, vec2i(p), 0).x;
  return vec4f(view_point(floor(p) + 0.5, z, dims), z);
}

fn vogel(i: f32, count: f32, turn: f32) -> vec2f {
  let r = sqrt((i + 0.5) / count);
  let a = i * 2.39996323 + turn;
  return r * vec2f(cos(a), sin(a));
}

fn soft_shadow(world: vec3f, n: vec3f, noise: f32) -> f32 {
  if (view.shade.z < 0.5) {
    return 1.0;
  }
  let l = view.light.xyz;
  let lifted = world + n * view.reach.y * (1.0 + 2.0 * (1.0 - saturate(dot(n, l))));
  let c = view.light_proj * vec4f(lifted, 1.0);
  let uv = vec2f(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5);
  if (any(uv < vec2f(0.0)) || any(uv > vec2f(1.0))) {
    return 1.0;
  }
  let dims = vec2f(textureDimensions(shadow_tex));
  let turn = noise * 2.0 * PI;
  let search = view.reach.z;
  var sum = 0.0;
  var hits = 0.0;
  for (var i = 0; i < 10; i++) {
    let p = uv + vogel(f32(i), 10.0, turn) * search;
    let d = textureLoad(shadow_tex, vec2i(clamp(p, vec2f(0.0), vec2f(0.9999)) * dims), 0);
    if (d < c.z) {
      sum += d;
      hits += 1.0;
    }
  }
  if (hits < 0.5) {
    return 1.0;
  }
  let gap = c.z - sum / hits;
  let width = clamp(gap * view.reach.w, 1.2 / dims.x, search);
  var lit = 0.0;
  for (var i = 0; i < 16; i++) {
    lit += textureSampleCompareLevel(shadow_tex, shadow_samp, uv + vogel(f32(i), 16.0, turn) * width, c.z);
  }
  return lit / 16.0;
}

@fragment
fn fs_occlusion(@builtin(position) at: vec4f) -> @location(0) vec4f {
  let dims = vec2f(textureDimensions(depth_tex));
  let here = load_point(at.xy, dims);
  if (here.w <= 0.0) {
    return vec4f(1.0);
  }
  let world_normal = oct_decode(textureLoad(normal_tex, vec2i(at.xy), 0).xy);
  let n = normalize((view.view * vec4f(world_normal, 0.0)).xyz);
  let cell = vec2u(at.xy) & vec2u(3u);
  let noise = (BAYER[cell.y * 4u + cell.x] + 0.5) / 16.0;
  let noise_b = fract(noise * 7.0 + 0.37);
  let p = here.xyz * 0.9995;
  let v = select(normalize(-p), vec3f(0.0, 0.0, 1.0), view.eye.w > 0.5);
  let radius = view.shade.w;
  let depth_scale = select(here.w, 1.0, view.eye.w > 0.5);
  let radius_px = clamp(radius / (view.proj.y * depth_scale) * dims.y * 0.5, 3.0, 96.0);
  var open = 0.0;
  for (var s = 0; s < SLICES; s++) {
    let phi = (f32(s) + noise) * PI / f32(SLICES);
    let dir = vec2f(cos(phi), sin(phi));
    let along = vec3f(dir, 0.0);
    let flat_dir = along - dot(along, v) * v;
    let axis = normalize(cross(flat_dir, v));
    let proj = n - axis * dot(n, axis);
    let proj_len = max(length(proj), 1e-4);
    let cos_n = saturate(dot(proj, v) / proj_len);
    let angle = sign(dot(flat_dir, proj)) * acos(cos_n);
    let low = vec2f(cos(angle + PI * 0.5), cos(angle - PI * 0.5));
    var horizon = low;
    for (var k = 0; k < STEPS; k++) {
      let t = (f32(k) + noise_b) / f32(STEPS);
      let offset = vec2f(dir.x, -dir.y) * max(t * t * radius_px, 1.0 + f32(k));
      let a = load_point(at.xy + offset, dims);
      let b = load_point(at.xy - offset, dims);
      let da = a.xyz - p;
      let db = b.xyz - p;
      let la = max(length(da), 1e-5);
      let lb = max(length(db), 1e-5);
      let wa = select(0.0, saturate(2.0 - 2.0 * la / radius), a.w > 0.0);
      let wb = select(0.0, saturate(2.0 - 2.0 * lb / radius), b.w > 0.0);
      horizon.x = max(horizon.x, mix(low.x, dot(da / la, v), wa));
      horizon.y = max(horizon.y, mix(low.y, dot(db / lb, v), wb));
    }
    let h0 = -acos(clamp(horizon.y, -1.0, 1.0));
    let h1 = acos(clamp(horizon.x, -1.0, 1.0));
    let arc = (cos_n + 2.0 * h0 * sin(angle) - cos(2.0 * h0 - angle)) * 0.25
      + (cos_n + 2.0 * h1 * sin(angle) - cos(2.0 * h1 - angle)) * 0.25;
    open += proj_len * arc;
  }
  let ao = saturate(open / f32(SLICES));
  let world = (view.inv_view * vec4f(here.xyz, 1.0)).xyz;
  return vec4f(ao, soft_shadow(world, world_normal, noise), 0.0, 1.0);
}
