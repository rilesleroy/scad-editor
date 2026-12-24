struct Group {
  box: vec4f,
  first: u32,
  count: u32,
  clip: u32,
  pad: u32,
};

struct Pane {
  rect: vec4f,
  tint: vec4f,
  radius: f32,
  press: f32,
  opacity: f32,
  pad: f32,
};

@group(1) @binding(0) var canvas_tex: texture_2d<f32>;
@group(1) @binding(1) var blur_tex: texture_2d<f32>;
@group(1) @binding(2) var samp: sampler;
@group(1) @binding(3) var<storage, read> groups: array<Group>;
@group(1) @binding(4) var<storage, read> panes: array<Pane>;

struct Sheet {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
  @location(1) @interpolate(flat) id: u32,
  @location(2) @interpolate(flat) behind: vec4f,
  @location(3) @interpolate(flat) bound: vec4f,
};

const ETA = 0.6666667;

fn luma(c: vec3f) -> f32 {
  return dot(c, vec3f(0.2126, 0.7152, 0.0722));
}

fn shadow_reach(size: vec2f) -> f32 {
  return clamp(min(size.x, size.y) * 0.32, 10.0 * ui.scale, 44.0 * ui.scale);
}

@vertex
fn vs_glass(@builtin(vertex_index) i: u32, @builtin(instance_index) id: u32) -> Sheet {
  let g = groups[id];
  let box = vec4f(g.box.xy, g.box.xy + g.box.zw) * ui.scale;
  let pad = shadow_reach(g.box.zw * ui.scale) * 1.6 + 6.0 * ui.scale;
  let bound = clip_box(g.clip);
  let lo = max(box.xy - pad, bound.xy - 1.0);
  let hi = max(min(box.zw + pad, bound.zw + 1.0), lo);
  let at = mix(lo, hi, corner(i));
  var sum = vec4f(0.0);
  for (var k = 0; k < 12; k++) {
    let q = vec2f((f32(k % 4) + 0.5) / 4.0, (f32(k / 4) + 0.5) / 3.0);
    let c = textureSampleLevel(blur_tex, samp, mix(box.xy, box.zw, q) / ui.size, ui.levels - 1.0);
    sum += vec4f(c.rgb, luma(c.rgb));
  }
  return Sheet(to_clip(at), at, id, sum / 12.0, bound);
}

struct Field {
  d: f32,
  grad: vec2f,
  size: f32,
  press: f32,
  opacity: f32,
  tint: vec4f,
  whole: f32,
};

fn pane_field(p: vec2f, pane: Pane) -> vec4f {
  let grow = pane.press * 2.5 * ui.scale;
  let h = max(pane.rect.zw * ui.scale * 0.5 + grow, vec2f(0.5));
  let c = (pane.rect.xy + pane.rect.zw * 0.5) * ui.scale;
  let least = min(h.x, h.y);
  let r = min(pane.radius * ui.scale + grow, least);
  let e = p - c;
  let q = abs(e) - h + r;
  let s = select(vec2f(-1.0), vec2f(1.0), e >= vec2f(0.0));
  let m = max(q, vec2f(0.0));
  let l = length(m);
  let d = l + min(max(q.x, q.y), 0.0) - r;
  var g = select(vec2f(0.0, 1.0), vec2f(1.0, 0.0), q.x > q.y);
  if (l > 1e-4) {
    g = m / l;
  }
  return vec4f(d, g * s, least);
}

fn fused(p: vec2f, g: Group) -> Field {
  let first = panes[g.first];
  let a = pane_field(p, first);
  var f = Field(a.x, a.yz, a.w, first.press, first.opacity, first.tint, 1.0);
  let k = 14.0 * ui.scale;
  for (var i = 1u; i < g.count; i++) {
    let pane = panes[g.first + i];
    let b = pane_field(p, pane);
    let h = saturate(0.5 + 0.5 * (f.d - b.x) / k);
    f.d = mix(f.d, b.x, h) - k * h * (1.0 - h);
    f.grad = mix(f.grad, b.yz, h);
    f.size = mix(f.size, b.w, h);
    f.press = mix(f.press, pane.press, h);
    f.opacity = mix(f.opacity, pane.opacity, h);
    f.tint = mix(f.tint, pane.tint, h);
  }
  f.whole = min(length(f.grad), 1.0);
  f.grad = f.grad / max(f.whole, 1e-4);
  return f;
}

fn frosted(uv: vec2f, lod: f32) -> vec3f {
  let t = 0.75 * exp2(lod + 1.0) / ui.size;
  var c = textureSampleLevel(blur_tex, samp, uv, lod).rgb * 2.0;
  c += textureSampleLevel(blur_tex, samp, uv + vec2f(t.x, t.y * 0.5), lod).rgb;
  c += textureSampleLevel(blur_tex, samp, uv + vec2f(-t.x, -t.y * 0.5), lod).rgb;
  c += textureSampleLevel(blur_tex, samp, uv + vec2f(-t.x * 0.5, t.y), lod).rgb;
  c += textureSampleLevel(blur_tex, samp, uv + vec2f(t.x * 0.5, -t.y), lod).rgb;
  return c / 6.0;
}

fn seen(p: vec2f, sharp: f32, lod: f32) -> vec3f {
  let uv = p / ui.size;
  let soft = frosted(uv, lod);
  let clear = textureSampleLevel(canvas_tex, samp, uv, 0.0).rgb;
  return mix(soft, clear, sharp);
}

@fragment
fn fs_glass(s: Sheet) -> @location(0) vec4f {
  let shown = clip_cover(s.at, s.bound);
  if (shown <= 0.0) {
    discard;
  }
  let g = groups[s.id];
  let f = fused(s.at, g);
  let bright = s.behind.w;
  let reach = shadow_reach(vec2f(f.size * 2.0));
  let drop = fused(s.at - vec2f(0.0, reach * 0.22), g);
  let fall = saturate(1.0 - max(drop.d, 0.0) / reach);
  let shade = fall * fall * mix(0.30, 0.40, smoothstep(0.05, 0.5, bright)) * f.opacity;
  let cover = saturate(0.5 - f.d);
  let outside = vec4f(0.0, 0.0, 0.0, shade * (1.0 - cover));
  if (cover <= 0.0) {
    return outside * shown;
  }
  let bezel = clamp(f.size * 0.62, 5.0 * ui.scale, 26.0 * ui.scale);
  let depth = max(-f.d, 0.0) + (1.0 - f.whole) * bezel;
  let thick = bezel * 1.35 * (1.0 + 0.35 * f.press);
  let x = saturate(depth / bezel);
  let i = 1.0 - x;
  let i4 = i * i * i * i;
  let height = pow(max(1.0 - i4, 1e-5), 0.25);
  let slope = min(i * i * i / pow(max(1.0 - i4, 1e-4), 0.75), 12.0) * thick / bezel;
  let n = normalize(vec3f(f.grad * slope, 1.0));
  let ray = refract(vec3f(0.0, 0.0, -1.0), n, ETA);
  let bend = ray.xy / max(-ray.z, 0.05) * (height * thick + bezel * 0.45) * f.opacity;
  let solid_look = ui.reduce;
  let lens = bend * (1.0 - solid_look);
  let sharp = mix(0.4 * smoothstep(0.9, 0.1, x), 0.0, solid_look);
  let lod = mix(mix(1.1, 2.1, smoothstep(0.0, 1.0, x)), ui.levels - 1.0, solid_look);
  let fringe = 0.035;
  let mid = seen(s.at + lens, sharp, lod);
  var c = mid;
  if (dot(lens, lens) > 0.25) {
    c = vec3f(seen(s.at + lens * (1.0 - fringe), sharp, lod).r, mid.g, seen(s.at + lens * (1.0 + fringe), sharp, lod).b);
  }
  let grey = luma(c);
  c = max(mix(vec3f(grey), c, 1.25), vec3f(0.0));
  let glare = smoothstep(0.18, 0.75, bright);
  c = mix(c, vec3f(0.035, 0.037, 0.04), mix(0.18, 0.62, glare));
  c += vec3f(0.052, 0.054, 0.057) * (1.0 - glare);
  c = mix(c, vec3f(0.105, 0.11, 0.115), solid_look * 0.93);
  c = mix(c, f.tint.rgb, f.tint.a);
  let toward = ui.pointer - s.at;
  let gap = length(toward) / ui.scale;
  let near = exp(-gap * gap / 5200.0);
  let touch = exp(-gap * gap / 1800.0);
  let sun = normalize(vec2f(-0.55, -0.83));
  let face = dot(f.grad, sun);
  let lit = pow(saturate(face), 1.6) * 0.85 + pow(saturate(-face), 2.4) * 0.45 + 0.10;
  let aim = saturate(dot(f.grad, toward / max(length(toward), 1e-3)));
  let rim = exp(-depth * depth / (0.9 * ui.scale * ui.scale)) * (lit * 0.62 + near * (0.25 + 0.75 * aim) * 0.7);
  let sheen = pow(i, 3.0) * (0.05 * saturate(face) + 0.028 * saturate(-face)) + touch * (0.035 + 0.10 * f.press);
  c += vec3f(rim + sheen) * (1.0 - 0.4 * solid_look);
  c -= vec3f(0.03) * pow(i, 5.0) * saturate(-face);
  c += (grain(floor(s.at)) - 0.5) / 255.0;
  let a = cover * f.opacity;
  let body = vec4f(max(c, vec3f(0.0)) * a, a);
  return deliver((body + outside) * shown);
}
