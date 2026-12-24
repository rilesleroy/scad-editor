struct Vert {
  @location(0) pos: vec3f,
  @location(1) material: u32,
  @location(2) normal: vec3f,
  @location(3) node: u32,
  @builtin(instance_index) item: u32,
};

struct Frag {
  @invariant @builtin(position) clip: vec4f,
  @location(0) world: vec3f,
  @location(1) normal: vec3f,
  @location(2) depth: f32,
  @location(3) @interpolate(flat) ids: vec3u,
};

fn item_normal(m: mat4x4f, n: vec3f) -> vec3f {
  let a = m[0].xyz;
  let b = m[1].xyz;
  let c = m[2].xyz;
  let s = sign(dot(a, cross(b, c)));
  return s * (cross(b, c) * n.x + cross(c, a) * n.y + cross(a, b) * n.z);
}

@vertex
fn vs_mesh(v: Vert) -> Frag {
  let m = items[v.item].xform;
  let world = m * vec4f(v.pos, 1.0);
  var out: Frag;
  out.clip = view.view_proj * world;
  out.world = world.xyz;
  out.normal = normalize(item_normal(m, v.normal));
  out.depth = -(view.view * world).z;
  out.ids = vec3u(v.material, v.node, v.item);
  return out;
}

struct Flat {
  @builtin(position) clip: vec4f,
  @location(0) world: vec3f,
  @location(1) height: f32,
};

@vertex
fn vs_shadow(v: Vert) -> Flat {
  let world = items[v.item].xform * vec4f(v.pos, 1.0);
  return Flat(view.light_proj * world, world.xyz, 0.0);
}

@fragment
fn fs_shadow_cut(f: Flat) {
  if (section_distance(f.world) > 0.0) {
    discard;
  }
}

@vertex
fn vs_contact(v: Vert) -> Flat {
  let world = items[v.item].xform * vec4f(v.pos, 1.0);
  let h = (world.z - view.ground.w) / view.reach.x;
  return Flat(view.contact_proj * world, world.xyz, h);
}

@fragment
fn fs_contact(f: Flat) -> @location(0) vec4f {
  if (view.shade.y > 0.5 && section_distance(f.world) > 0.0) {
    discard;
  }
  let h = saturate(f.height);
  return vec4f(exp(-h * 9.0), exp(-h * 2.6) * (1.0 - h), 0.0, 1.0);
}

struct Thin {
  @location(0) depth: f32,
  @location(1) normal: vec2f,
};

@fragment
fn fs_prepass(f: Frag, @builtin(front_facing) facing: bool) -> Thin {
  let front = facing != (items[f.ids.z].ids.y != 0u);
  var world = f.world;
  let n = crease_normal(f.world, f.normal, front);
  if (view.shade.y > 0.5) {
    if (section_distance(f.world) > 0.0) {
      discard;
    }
    if (!front) {
      world = cap_point(f.world);
      return Thin(-(view.view * vec4f(world, 1.0)).z, oct_encode(view.section.xyz));
    }
  }
  return Thin(f.depth, oct_encode(n));
}

fn kept_samples(world: vec3f) -> u32 {
  let d = section_distance(world);
  let g = vec2f(dpdx(d), dpdy(d));
  if (view.shade.y < 0.5) {
    return 15u;
  }
  var mask = 0u;
  if (d + dot(g, vec2f(-0.125, -0.375)) <= 0.0) { mask |= 1u; }
  if (d + dot(g, vec2f(0.375, -0.125)) <= 0.0) { mask |= 2u; }
  if (d + dot(g, vec2f(-0.375, 0.125)) <= 0.0) { mask |= 4u; }
  if (d + dot(g, vec2f(0.125, 0.375)) <= 0.0) { mask |= 8u; }
  return mask;
}

struct Marks {
  @location(0) mask: vec4f,
  @builtin(sample_mask) kept: u32,
};

@fragment
fn fs_mask_all(f: Frag) -> Marks {
  let look = items[f.ids.z].look;
  return Marks(vec4f(saturate(look.x), saturate(look.y), 0.0, 1.0), kept_samples(f.world));
}

@fragment
fn fs_mask_node(f: Frag) -> Marks {
  let id = items[f.ids.z].ids.x;
  let kept = kept_samples(f.world);
  if (id == 0u || id != f.ids.y) {
    discard;
  }
  return Marks(vec4f(0.0, 0.0, 1.0, 1.0), kept);
}
