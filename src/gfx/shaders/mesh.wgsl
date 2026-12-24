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

struct Sampled {
  @invariant @builtin(position) clip: vec4f,
  @location(0) world: vec3f,
  @location(1) normal: vec3f,
  @location(2) depth: f32,
  @location(3) @interpolate(flat) ids: vec3u,
  @location(4) @interpolate(perspective, sample) exact: vec3f,
};

fn item_normal(m: mat4x4f, n: vec3f) -> vec3f {
  let a = m[0].xyz;
  let b = m[1].xyz;
  let c = m[2].xyz;
  let s = sign(dot(a, cross(b, c)));
  return s * (cross(b, c) * n.x + cross(c, a) * n.y + cross(a, b) * n.z);
}

@vertex
fn vs_mesh(v: Vert) -> Sampled {
  let m = items[v.item].xform;
  let world = m * vec4f(v.pos, 1.0);
  var out: Sampled;
  out.clip = view.view_proj * world;
  out.world = world.xyz;
  out.normal = normalize(item_normal(m, v.normal));
  out.depth = -(view.view * world).z;
  out.ids = vec3u(v.material, v.node, v.item);
  out.exact = world.xyz;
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
  let n = crease_normal(f.world, f.normal, facet(f.world), front);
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

fn whole_pixel_kept(world: vec3f) -> bool {
  let d = section_distance(world);
  return d + (abs(dpdx(d)) + abs(dpdy(d))) * 0.375 <= 0.0;
}

fn mask_all(item: u32) -> vec4f {
  let look = items[item].look;
  return vec4f(saturate(look.x), saturate(look.y), 0.0, 1.0);
}

fn node_marked(ids: vec3u) -> bool {
  let id = items[ids.z].ids.x;
  return id != 0u && id == ids.y;
}

struct Mark {
  @builtin(position) clip: vec4f,
  @location(0) @interpolate(flat) item: u32,
};

@vertex
fn vs_mark(v: Vert) -> Mark {
  return Mark(view.view_proj * (items[v.item].xform * vec4f(v.pos, 1.0)), v.item);
}

@fragment
fn fs_mask_all(m: Mark) -> @location(0) vec4f {
  return mask_all(m.item);
}

@fragment
fn fs_mask_all_cut(f: Sampled) -> @location(0) vec4f {
  if (section_distance(f.exact) > 0.0) {
    discard;
  }
  return mask_all(f.ids.z);
}

@fragment
fn fs_mask_node(f: Frag) -> @location(0) vec4f {
  if (!node_marked(f.ids)) {
    discard;
  }
  return vec4f(0.0, 0.0, 1.0, 1.0);
}

@fragment
fn fs_mask_node_cut(f: Sampled) -> @location(0) vec4f {
  if (!node_marked(f.ids) || section_distance(f.exact) > 0.0) {
    discard;
  }
  return vec4f(0.0, 0.0, 1.0, 1.0);
}
