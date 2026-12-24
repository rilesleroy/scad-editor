@group(1) @binding(0) var font_tex: texture_2d<f32>;
@group(1) @binding(1) var font_samp: sampler;

struct Shape {
  @builtin(position) clip: vec4f,
  @location(0) at: vec2f,
  @location(1) @interpolate(flat) id: u32,
  @location(2) @interpolate(flat) box: vec4f,
  @location(3) @interpolate(flat) bound: vec4f,
};

const RECT = 0u;
const GLYPH = 1u;
const SEGMENT = 2u;
const GLASS = 3u;
const RING = 4u;
const BEZIER = 5u;

@vertex
fn vs_prim(@builtin(vertex_index) i: u32, @builtin(instance_index) id: u32) -> Shape {
  let p = prims[id];
  var box = vec4f(p.rect.xy, p.rect.xy + p.rect.zw) * ui.scale;
  var pad = 1.0 + p.softness * ui.scale;
  if (p.kind == SEGMENT || p.kind == BEZIER) {
    let a = p.rect.xy * ui.scale;
    let b = p.rect.zw * ui.scale;
    box = vec4f(min(a, b), max(a, b));
    if (p.kind == BEZIER) {
      let c = p.uv.xy * ui.scale;
      let d = p.uv.zw * ui.scale;
      box = vec4f(min(box.xy, min(c, d)), max(box.zw, max(c, d)));
    }
    pad += max(p.border * ui.scale, 1.0) * 0.5;
  } else if (p.kind == RECT && p.radius <= 0.0 && p.softness <= 0.0) {
    let lo = floor(box.xy + 0.5);
    let size = p.rect.zw * ui.scale;
    let thin = lo + max(floor(size + 0.5), select(vec2f(0.0), vec2f(1.0), size > vec2f(0.0)));
    box = vec4f(lo, select(floor(box.zw + 0.5), thin, size < vec2f(4.0)));
  }
  if (p.glow.a > 0.0) {
    pad += p.glow_radius * ui.scale;
  }
  let bound = clip_box(p.clip);
  let lo = max(box.xy - pad, bound.xy - 1.0);
  let hi = max(min(box.zw + pad, bound.zw + 1.0), lo);
  let at = mix(lo, hi, corner(i));
  return Shape(to_clip(at), at, id, box, bound);
}

fn round_box(p: vec2f, h: vec2f, r: f32) -> f32 {
  let q = abs(p) - h + r;
  return length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

fn segment_at(p: vec2f, a: vec2f, b: vec2f) -> vec2f {
  let ab = b - a;
  let t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0);
  return vec2f(length(p - a - ab * t), t);
}

fn curve(a: vec2f, b: vec2f, c: vec2f, d: vec2f, t: f32) -> vec2f {
  let s = 1.0 - t;
  return a * (s * s * s) + b * (3.0 * s * s * t) + c * (3.0 * s * t * t) + d * (t * t * t);
}

fn curve_at(p: vec2f, a: vec2f, b: vec2f, c: vec2f, d: vec2f, reach: f32) -> vec2f {
  var best = vec2f(1e9, 0.0);
  var from_pt = a;
  let n = 10.0;
  for (var i = 1.0; i <= n; i += 1.0) {
    let to_pt = curve(a, b, c, d, i / n);
    let s = segment_at(p, from_pt, to_pt);
    if (s.x < best.x) {
      best = vec2f(s.x, (i - 1.0 + s.y) / n);
    }
    from_pt = to_pt;
  }
  let sag = (length(a - 2.0 * b + c) + length(b - 2.0 * c + d)) * 0.0075 + 1.0;
  if (best.x > reach + sag) {
    return best;
  }
  var t = best.y;
  for (var k = 0; k < 3; k++) {
    let s = 1.0 - t;
    let e = curve(a, b, c, d, t) - p;
    let v = 3.0 * (s * s * (b - a) + 2.0 * s * t * (c - b) + t * t * (d - c));
    let w = 6.0 * (s * (c - 2.0 * b + a) + t * (d - 2.0 * c + b));
    let g = dot(v, v) + max(dot(e, w), -0.5 * dot(v, v));
    t = clamp(t - dot(e, v) / max(g, 1e-6), 0.0, 1.0);
  }
  return vec2f(length(curve(a, b, c, d, t) - p), t);
}

fn ring_at(p: vec2f, radius: f32, start: f32, sweep: f32) -> f32 {
  let flat_ring = abs(length(p) - radius);
  if (sweep == 0.0 || abs(sweep) >= 2.0 * PI) {
    return flat_ring;
  }
  let mid = start + sweep * 0.5;
  let half_sweep = abs(sweep) * 0.5;
  let q = vec2f(dot(p, vec2f(cos(mid), sin(mid))), abs(dot(p, vec2f(-sin(mid), cos(mid)))));
  let e = vec2f(cos(half_sweep), sin(half_sweep));
  if (q.y * e.x - q.x * e.y <= 0.0 && atan2(q.y, q.x) <= half_sweep) {
    return flat_ring;
  }
  return length(q - e * radius);
}

fn font_value(uv: vec2f) -> f32 {
  return textureSampleLevel(font_tex, font_samp, uv, 0.0).r * 255.0 - 128.0;
}

fn over(a: vec4f, b: vec4f) -> vec4f {
  return a + b * (1.0 - a.a);
}

fn solid(c: vec4f, k: f32) -> vec4f {
  let a = c.a * k;
  return vec4f(c.rgb * a, a);
}

fn halo(d: f32, reach: f32) -> f32 {
  let x = saturate(d / max(reach, 1e-3));
  return (exp(-3.6 * x) - 0.0273237) / 0.9726763 * step(-0.5, d);
}

@fragment
fn fs_prim(s: Shape) -> @location(0) vec4f {
  let p = prims[s.id];
  let shown = clip_cover(s.at, s.bound);
  if (shown <= 0.0) {
    discard;
  }
  let half_size = (s.box.zw - s.box.xy) * 0.5;
  let at = s.at - s.box.xy - half_size;
  let soft = p.softness * ui.scale;
  var reach = p.glow_radius * ui.scale;
  var out = vec4f(0.0);
  var d = 1e9;
  var hollow = false;
  switch (p.kind) {
    case RECT: {
      let r = min(max(p.radius, 0.0) * ui.scale, min(half_size.x, half_size.y));
      d = round_box(at, half_size, r);
      var cover = saturate(0.5 - d);
      if (soft > 0.0) {
        cover = 1.0 - smoothstep(-soft, soft, d);
      } else if (r <= 0.0) {
        let c = saturate(s.at - s.box.xy + 0.5) * saturate(s.box.zw - s.at + 0.5);
        cover = c.x * c.y;
      }
      if (p.border > 0.0) {
        let b = max(round(p.border * ui.scale), 1.0);
        var inner = saturate(0.5 - (d + b));
        if (r <= 0.0) {
          let c = saturate(s.at - s.box.xy - b + 0.5) * saturate(s.box.zw - b - s.at + 0.5);
          inner = c.x * c.y;
        }
        inner = min(inner, cover);
        out = solid(p.color, inner) + solid(p.color2, cover - inner);
      } else if (p.color2.a > 0.0) {
        let t = saturate((s.at.y - s.box.y) / max(s.box.w - s.box.y, 1.0));
        let a = vec4f(p.color.rgb * p.color.a, p.color.a);
        let b = vec4f(p.color2.rgb * p.color2.a, p.color2.a);
        out = mix(a, b, t) * cover;
        out = vec4f(out.rgb + (grain(floor(s.at)) - 0.5) / 255.0 * out.a, out.a);
      } else {
        out = solid(p.color, cover);
      }
    }
    case GLYPH: {
      let size = max(s.box.zw - s.box.xy, vec2f(1e-3));
      let lo = p.uv.xy + 0.5 / ui.atlas;
      let hi = p.uv.xy + p.uv.zw - 0.5 / ui.atlas;
      let uv = p.uv.xy + (s.at - s.box.xy) / size * p.uv.zw;
      let step = p.uv.zw / size;
      let texel_px = size.y / (p.uv.w * ui.atlas.y);
      let to_px = texel_px * ui.spread / 127.0;
      let inside = clamp(uv, lo, hi);
      if (texel_px < 0.75) {
        var k = 0.0;
        for (var i = 0; i < 4; i++) {
          let o = array<vec2f, 4>(vec2f(-0.125, -0.375), vec2f(0.375, -0.125), vec2f(-0.375, 0.125), vec2f(0.125, 0.375))[i];
          k += saturate(font_value(clamp(uv + o * step * 0.8, lo, hi)) * to_px * 1.35 + 0.53);
        }
        out = solid(p.color, k * 0.25);
      } else {
        out = solid(p.color, saturate(font_value(inside) * to_px + 0.5));
      }
      if (p.glow.a > 0.0) {
        reach = min(reach, ui.spread * texel_px);
        d = select(-font_value(inside) * to_px, reach, any(uv != inside));
      }
    }
    case RING: {
      let b = p.border * ui.scale;
      let w = max(b, 1.0);
      let e = ring_at(at, max(min(half_size.x, half_size.y) - b * 0.5, 0.0), p.uv.x, p.uv.y);
      d = e - w * 0.5;
      out = solid(p.color, saturate(0.5 - d) * min(b, 1.0));
      hollow = true;
    }
    case SEGMENT, BEZIER: {
      let b = p.border * ui.scale;
      let w = max(b, 1.0);
      var e: vec2f;
      if (p.kind == SEGMENT) {
        e = segment_at(s.at, p.rect.xy * ui.scale, p.rect.zw * ui.scale);
      } else {
        e = curve_at(s.at, p.rect.xy * ui.scale, p.uv.xy * ui.scale, p.uv.zw * ui.scale, p.rect.zw * ui.scale, w * 0.5 + reach + soft + 1.0);
      }
      d = e.x - w * 0.5;
      var cover = saturate(0.5 - d);
      if (soft > 0.0) {
        cover = 1.0 - smoothstep(-soft, soft, d);
      }
      out = solid(mix(p.color, p.color2, e.y), cover * min(b, 1.0));
      hollow = true;
    }
    default: {
      d = round_box(at, half_size, min(p.radius * ui.scale, min(half_size.x, half_size.y)));
      out = solid(vec4f(p.color.rgb, max(p.color.a, 0.9)), saturate(0.5 - d) * p.uv.x);
    }
  }
  if (p.glow.a > 0.0 && reach > 0.0) {
    out = over(out, solid(p.glow, halo(select(d, max(d, 0.0), hollow), reach)));
  }
  return deliver(out * shown);
}
