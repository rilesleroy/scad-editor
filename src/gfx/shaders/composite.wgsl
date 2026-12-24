struct Show {
  rect: vec4f,
  clear: vec4f,
  accent: vec4f,
  look: vec4f,
  marked: vec4f,
};

@group(0) @binding(0) var<uniform> show: Show;
@group(0) @binding(1) var scene_tex: texture_2d<f32>;
@group(0) @binding(2) var bloom_tex: texture_2d<f32>;
@group(0) @binding(3) var mask_tex: texture_2d<f32>;
@group(0) @binding(4) var samp: sampler;

fn curve(c: vec3f) -> vec3f {
  return clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), vec3f(0.0), vec3f(1.0));
}

fn film(x: vec3f) -> vec3f {
  let c = x * 0.78;
  let l = max(dot(c, vec3f(0.2126, 0.7152, 0.0722)), 1e-5);
  let kept = c * (curve(vec3f(l)).x / l);
  let over = max(max(kept.x, max(kept.y, kept.z)) - 1.0, 0.0);
  let held = mix(kept, vec3f(1.0), over / (1.0 + over));
  return clamp(mix(curve(c), held, 0.55), vec3f(0.0), vec3f(1.0));
}

fn encode_srgb(c: vec3f) -> vec3f {
  return select(1.055 * pow(max(c, vec3f(1e-6)), vec3f(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3f(0.0031308));
}

fn noise(p: vec2f) -> f32 {
  return fract(52.9829189 * fract(dot(p, vec2f(0.06711056, 0.00583715))));
}

const RING = array<vec2f, 16>(
  vec2f(1.00000000, 0.00000000), vec2f(0.92387953, 0.38268343), vec2f(0.70710678, 0.70710678), vec2f(0.38268344, 0.92387953),
  vec2f(0.00000001, 1.00000000), vec2f(-0.38268342, 0.92387954), vec2f(-0.70710677, 0.70710679), vec2f(-0.92387953, 0.38268344),
  vec2f(-1.00000000, 0.00000001), vec2f(-0.92387954, -0.38268342), vec2f(-0.70710679, -0.70710677), vec2f(-0.38268345, -0.92387953),
  vec2f(-0.00000002, -1.00000000), vec2f(0.38268341, -0.92387954), vec2f(0.70710676, -0.70710680), vec2f(0.92387952, -0.38268346),
);

fn mask_at(uv: vec2f) -> vec4f {
  return textureSampleLevel(mask_tex, samp, uv, 0.0);
}

@fragment
fn fs_composite(s: Screen) -> @location(0) vec4f {
  let uv = (s.clip.xy - show.rect.xy) / show.rect.zw;
  let raw = textureSampleLevel(scene_tex, samp, uv, 0.0);
  let m = max(raw.x, max(raw.y, raw.z));
  var light = raw.rgb / max(1.0 - m, 0.01);
  let halo = textureSampleLevel(bloom_tex, samp, uv, 0.0);
  light += halo.rgb * 0.07;
  var c = encode_srgb(film(light * show.look.x));
  let aspect = show.rect.z / show.rect.w;
  let q = (uv - vec2f(0.5, 0.46)) * vec2f(aspect, 1.0);
  let lift = exp(-dot(q, q) * 4.5) * 0.022;
  c += (show.clear.rgb + lift) * (1.0 - raw.a);
  if (show.look.y > 0.5) {
    let texel = 1.0 / show.rect.zw;
    var here = vec4f(0.0);
    var most = vec4f(0.0);
    var least = vec4f(0.0);
    if (all(uv >= show.marked.xy) && all(uv <= show.marked.zw)) {
      here = mask_at(uv);
      least = vec4f(1.0);
      for (var i = 0; i < 16; i++) {
        let t = mask_at(uv + RING[i] * texel * 1.6 * show.look.z);
        most = max(most, t);
        least = min(least, t);
      }
    }
    let line = max(most.r - here.r, 0.0);
    let edge = saturate((most.b - least.b) * 0.9);
    let glow = min(halo.a * 0.34, 1.0) * (1.0 - here.g);
    c += show.accent.rgb * glow * 0.7;
    c = mix(c, show.accent.rgb, saturate(max(line, edge)));
  }
  c += (noise(floor(s.clip.xy)) - 0.5) / 255.0;
  return vec4f(c, 1.0);
}
