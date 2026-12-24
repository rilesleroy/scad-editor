struct Material {
  color: vec3f,
  metal: f32,
  rough: f32,
  clear: f32,
  emit: f32,
  pad: f32,
};

@group(1) @binding(0) var<storage, read> materials: array<Material>;
@group(1) @binding(1) var env_tex: texture_cube<f32>;
@group(1) @binding(2) var irradiance_tex: texture_cube<f32>;
@group(1) @binding(3) var env_samp: sampler;
@group(1) @binding(4) var occlusion_tex: texture_2d<f32>;
@group(1) @binding(5) var depth_tex: texture_2d<f32>;
@group(1) @binding(6) var shadow_tex: texture_depth_2d;
@group(1) @binding(7) var shadow_samp: sampler_comparison;
@group(1) @binding(8) var contact_tex: texture_2d<f32>;

const ENV_TOP = 5.0;

fn encode_light(c: vec3f, a: f32) -> vec4f {
  let m = max(c.x, max(c.y, c.z));
  return vec4f(c / (1.0 + m) * a, a);
}

fn rig(d: vec3f) -> vec3f {
  let s = view.light.w;
  let c = view.ground.z;
  return vec3f(c * d.x + s * d.y, c * d.y - s * d.x, d.z);
}

fn upsampled(at: vec2f, z: f32, slope: f32) -> vec2f {
  let dims = vec2i(textureDimensions(depth_tex));
  let h = at * 0.5 - 0.5;
  let base = floor(h);
  let f = h - base;
  let slack = slope * 4.0 + z * 0.002;
  var sum = vec2f(0.0);
  var weight = 0.0;
  for (var i = 0; i < 4; i++) {
    let o = vec2i(i & 1, i >> 1u);
    let q = clamp(vec2i(base) + o, vec2i(0), dims - 1);
    let dz = abs(textureLoad(depth_tex, q, 0).x - z);
    let b = select(1.0 - f.x, f.x, o.x == 1) * select(1.0 - f.y, f.y, o.y == 1);
    let w = (b + 0.02) * (1e-4 + saturate(1.0 - dz / slack));
    sum += textureLoad(occlusion_tex, q, 0).xy * w;
    weight += w;
  }
  return sum / weight;
}

fn split_sum(rough: f32, nv: f32) -> vec2f {
  let r = rough * vec4f(-1.0, -0.0275, -0.572, 0.022) + vec4f(1.0, 0.0425, 1.04, -0.04);
  let a = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
  return vec2f(-1.04, 1.04) * a + r.zw;
}

fn ggx(n: vec3f, v: vec3f, l: vec3f, rough: f32, f0: vec3f) -> vec3f {
  let h = normalize(v + l);
  let nh = saturate(dot(n, h));
  let nl = saturate(dot(n, l));
  let nv = max(dot(n, v), 1e-3);
  let a = rough * rough;
  let a2 = a * a;
  let d = a2 / (PI * pow(nh * nh * (a2 - 1.0) + 1.0, 2.0));
  let k = a * 0.5;
  let vis = 0.25 / ((nl * (1.0 - k) + k) * (nv * (1.0 - k) + k));
  let f = f0 + (1.0 - f0) * pow(1.0 - saturate(dot(v, h)), 5.0);
  return f * (d * vis * nl);
}

fn shade(world: vec3f, normal: vec3f, m: Material, tint: vec4f, occ: vec2f, bump: f32) -> vec3f {
  let n = normal;
  let v = view_dir(world);
  let nv = clamp(dot(n, v), 1e-3, 1.0);
  let base = mix(m.color, tint.rgb, tint.a);
  let rough = clamp(sqrt(m.rough * m.rough + bump), 0.045, 1.0);
  let f0 = mix(vec3f(0.04), base, m.metal);
  let albedo = base * (1.0 - m.metal);
  let dfg = split_sum(rough, nv);
  let single = f0 * dfg.x + dfg.y;
  let ess = dfg.x + dfg.y;
  let mean = f0 + (1.0 - f0) / 21.0;
  let multi = single * mean * (1.0 - ess) / (1.0 - mean * (1.0 - ess));
  let ao = occ.x;
  let bounce = max(vec3f(ao), ((ao * (2.0404 * albedo - 0.3324) + (-4.7951 * albedo + 0.6417)) * ao + (2.7552 * albedo + 0.6903)) * ao);
  let spec_ao = saturate(pow(nv + ao, exp2(-16.0 * rough * rough - 1.0)) - 1.0 + ao);
  let irradiance = textureSampleLevel(irradiance_tex, env_samp, rig(n), 0.0).rgb * 0.72;
  var r = reflect(-v, n);
  r = normalize(mix(r, n, rough * rough * 0.5));
  let mirror = textureSampleLevel(env_tex, env_samp, rig(r), rough * ENV_TOP).rgb;
  var c = irradiance * (albedo * (1.0 - single - multi)) * bounce;
  c += mirror * single * spec_ao + irradiance * multi * ao;
  let l = view.light.xyz;
  let sun = 2.3 * occ.y * saturate(dot(n, l));
  c += albedo / PI * sun * (1.0 - single);
  c += ggx(n, v, l, max(rough, 0.18), f0) * 0.9 * occ.y;
  if (m.clear > 0.0) {
    let cr = 0.08;
    let cd = split_sum(cr, nv);
    let f = (0.04 * cd.x + cd.y) * m.clear;
    c = c * (1.0 - f) + textureSampleLevel(env_tex, env_samp, rig(reflect(-v, n)), cr * ENV_TOP).rgb * f * spec_ao;
  }
  return c + base * base * m.emit;
}

fn hatch(world: vec3f) -> f32 {
  let n = view.section.xyz;
  let t = normalize(cross(select(vec3f(0.0, 0.0, 1.0), vec3f(1.0, 0.0, 0.0), abs(n.z) > 0.9), n));
  let q = dot(world, t) + dot(world, cross(n, t));
  let px = max(length(vec2f(dpdx(q), dpdy(q))), 1e-7);
  let gap = exp2(round(log2(view.size.w * 12.0 * view.size.z)));
  let d = abs(fract(q / gap) - 0.5) * gap / px;
  return saturate(0.5 * view.size.z + 0.5 - d);
}

fn accent_tint(c: vec3f, world: vec3f, n: vec3f, ids: vec3u) -> vec3f {
  let it = items[ids.z];
  var k = 0.0;
  let rim = pow(1.0 - saturate(dot(n, view_dir(world))), 3.0);
  if (it.ids.x != 0u && it.ids.x == ids.y) {
    k = 0.010 + 0.40 * rim;
  }
  return mix(c, view.accent.rgb, saturate(k)) + view.accent.rgb * (it.look.y * rim * 0.22);
}

struct Change {
  facet: vec3f,
  slope: f32,
  bump: f32,
  line: f32,
};

fn change(f: Frag) -> Change {
  let wn = normalize(f.normal);
  let ndx = dpdx(wn);
  let ndy = dpdy(wn);
  let slope = length(vec2f(dpdx(f.depth), dpdy(f.depth)));
  let bump = min(0.18, 0.5 * (dot(ndx, ndx) + dot(ndy, ndy)));
  return Change(facet(f.world), slope, bump, hatch(cap_point(f.world)));
}

fn surface(f: Frag, by: Change, front: bool, cut: bool) -> vec4f {
  let it = items[f.ids.z];
  var m = materials[min(f.ids.x, arrayLength(&materials) - 1u)];
  let slope = by.slope;
  let n = crease_normal(f.world, f.normal, by.facet, front);
  if (cut && !front) {
    let p = cap_point(f.world);
    let z = -(view.view * vec4f(p, 1.0)).z;
    let occ = upsampled(f.clip.xy, z, slope + z * 0.004);
    m.color = mix(max(m.color, vec3f(0.05)), vec3f(0.36), 0.25);
    m.metal = 0.0;
    m.rough = 0.8;
    m.clear = 0.0;
    m.emit = 0.0;
    let lit = shade(p, view.section.xyz, m, it.tint, vec2f(mix(1.0, occ.x, 0.5), 1.0), 0.0);
    let c = lit * mix(1.0, 0.45, by.line);
    return encode_light(accent_tint(c, p, view.section.xyz, f.ids), it.look.z);
  }
  let occ = upsampled(f.clip.xy, f.depth, slope);
  let c = shade(f.world, n, m, it.tint, occ, by.bump);
  return encode_light(accent_tint(c, f.world, n, f.ids), it.look.z);
}

@fragment
fn fs_surface(f: Frag, @builtin(front_facing) facing: bool) -> @location(0) vec4f {
  return surface(f, change(f), facing != (items[f.ids.z].ids.y != 0u), false);
}

@fragment
fn fs_surface_cut(f: Frag, @builtin(front_facing) facing: bool) -> @location(0) vec4f {
  let by = change(f);
  if (!whole_pixel_kept(f.world)) {
    discard;
  }
  return surface(f, by, facing != (items[f.ids.z].ids.y != 0u), true);
}

@fragment
fn fs_surface_edge(s: Sampled, @builtin(front_facing) facing: bool) -> @location(0) vec4f {
  let f = Frag(s.clip, s.world, s.normal, s.depth, s.ids);
  let by = change(f);
  let whole = whole_pixel_kept(f.world);
  if (whole || section_distance(s.exact) > 0.0) {
    discard;
  }
  return surface(f, by, facing != (items[f.ids.z].ids.y != 0u), true);
}

struct Floor {
  @builtin(position) clip: vec4f,
  @location(0) world: vec3f,
};

@vertex
fn vs_floor(@builtin(vertex_index) i: u32) -> Floor {
  let corner = vec2f(f32(i & 1u), f32(i >> 1u)) * 2.0 - 1.0;
  let world = vec3f(view.ground.xy + corner * view.proj.w, view.ground.w);
  return Floor(view.view_proj * vec4f(world, 1.0), world);
}

fn grid_lines(p: vec2f, step: f32, px: vec2f) -> f32 {
  let g = abs(fract(p / step - 0.5) - 0.5) * step;
  let w = px * 0.5 * view.size.z;
  let c = clamp((w + px * 0.5 - g) / px, vec2f(0.0), vec2f(1.0)) * min(vec2f(1.0), step / (px * 6.0));
  return max(c.x, c.y);
}

const DISC = array<vec2f, 16>(
  vec2f(0.17677670, 0.00000000), vec2f(-0.22577219, 0.20682582), vec2f(0.03455805, -0.39377118), vec2f(0.28457122, 0.37117276),
  vec2f(-0.52222319, -0.09237393), vec2f(0.49469539, -0.31468471), vec2f(-0.16546593, 0.61552500), vec2f(-0.31556147, -0.60759440),
  vec2f(0.68464216, 0.25003022), vec2f(-0.71225609, 0.29400896), vec2f(0.34335450, -0.73372862), vec2f(0.25373024, 0.80893199),
  vec2f(-0.76474589, -0.44318588), vec2f(0.89713398, -0.19723239), vec2f(-0.54750691, 0.77877223), vec2f(-0.12648677, -0.97608970),
);

fn floor_shadow(world: vec3f) -> f32 {
  if (view.shade.z < 0.5) {
    return 1.0;
  }
  let c = view.light_proj * vec4f(world, 1.0);
  let uv = vec2f(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5);
  if (any(uv <= vec2f(0.0)) || any(uv >= vec2f(1.0))) {
    return 1.0;
  }
  var lit = 0.0;
  for (var i = 0; i < 16; i++) {
    lit += textureSampleCompareLevel(shadow_tex, shadow_samp, uv + DISC[i] * view.reach.z * 0.8, c.z);
  }
  return lit / 16.0;
}

@fragment
fn fs_floor(f: Floor) -> @location(0) vec4f {
  let p = f.world.xy;
  let px = max(fwidth(p), vec2f(1e-6));
  let away = length(p - view.ground.xy) / view.proj.w;
  if (away >= 1.0) {
    return vec4f(0.0);
  }
  let fade = pow(saturate(1.0 - away), 2.0);
  let v = view_dir(f.world);
  let facing = smoothstep(0.0, 0.12, v.z);
  let cuv = (view.contact_proj * vec4f(f.world, 1.0)).xy * vec2f(0.5, -0.5) + 0.5;
  let near = textureSampleLevel(contact_tex, env_samp, cuv, 0.0).xy;
  let inside = all(cuv > vec2f(0.0)) && all(cuv < vec2f(1.0));
  let contact = select(1.0, (1.0 - 0.9 * saturate(near.x)) * (1.0 - 0.75 * saturate(near.y)), inside);
  let shadow = contact * mix(0.22, 1.0, floor_shadow(f.world));
  let pool = exp(-away * away * 9.0) * facing;
  var alpha = pool;
  var c = vec3f(0.021, 0.0215, 0.0225) * shadow;
  if (view.shade.x > 0.0) {
    let scale = max(px.x, px.y) * 14.0;
    let level = log(max(scale, 1e-4)) / log(10.0);
    let whole = floor(level);
    let blend = 1.0 - (level - whole);
    let fine = pow(10.0, whole + 1.0);
    let minor = grid_lines(p, fine, px) * blend * 0.35;
    let major = grid_lines(p, fine * 10.0, px);
    let line = max(minor, major * 0.8) * fade * facing * view.shade.x;
    let ink = vec3f(0.115, 0.118, 0.12) * mix(0.35, 1.0, contact);
    c = mix(c, ink, line);
    alpha = max(alpha, line);
  }
  return encode_light(c, alpha);
}
