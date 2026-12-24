package core

Vec2 :: [2]f32
Vec3 :: [3]f32
Vec4 :: [4]f32
Mat3 :: matrix[3, 3]f32
Mat4 :: matrix[4, 4]f32

Aabb :: struct {
	min: Vec3,
	max: Vec3,
}

EMPTY_AABB :: Aabb{{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}

aabb_union :: proc "contextless" (a, b: Aabb) -> (r: Aabb) {
	for i in 0 ..< 3 {
		r.min[i] = min(a.min[i], b.min[i])
		r.max[i] = max(a.max[i], b.max[i])
	}
	return
}

aabb_add :: proc "contextless" (a: ^Aabb, p: Vec3) {
	for i in 0 ..< 3 {
		a.min[i] = min(a.min[i], p[i])
		a.max[i] = max(a.max[i], p[i])
	}
}

aabb_empty :: proc "contextless" (a: Aabb) -> bool {
	return a.min.x > a.max.x || a.min.y > a.max.y || a.min.z > a.max.z
}

aabb_transform :: proc "contextless" (a: Aabb, m: Mat4) -> (r: Aabb) {
	r = EMPTY_AABB
	if aabb_empty(a) {
		return
	}
	for i in 0 ..< 8 {
		p := Vec4{a.min.x if i & 1 == 0 else a.max.x, a.min.y if i & 2 == 0 else a.max.y, a.min.z if i & 4 == 0 else a.max.z, 1}
		aabb_add(&r, (m * p).xyz)
	}
	return
}

Material_Id :: distinct u16

Tape_Op :: enum u8 {
	Nop,
	Point_Rigid,
	Point_Scale,
	Point_Extrude,
	Point_Revolve,
	Point_Twist,
	Point_Mirror,
	Box,
	Sphere,
	Ellipsoid,
	Cylinder,
	Cone,
	Capsule,
	Torus,
	Prism,
	Wedge,
	Plane,
	Rect2,
	Circle2,
	Polygon2,
	Slot2,
	Star2,
	Extrude_Cap,
	Union,
	Subtract,
	Intersect,
	Offset,
	Shell,
	Rescale,
}

Instr :: struct {
	op:       Tape_Op,
	_:        u8,
	material: Material_Id,
	out:      u16,
	a:        u16,
	b:        u16,
	count:    u16,
	param:    u32,
	node:     Node_Id,
}

Tape :: struct {
	instrs:      []Instr,
	params:      []f32,
	point_regs:  int,
	dist_regs:   int,
	bounds:      Aabb,
	lipschitz:   f32,
}

Vertex :: struct {
	pos:      Vec3,
	material: u32,
	normal:   Vec3,
	node:     u32,
}

Mesh :: struct {
	vertices: [dynamic]Vertex,
	indices:  [dynamic]u32,
	bounds:   Aabb,
}

mesh_destroy :: proc(m: ^Mesh) {
	delete(m.vertices)
	delete(m.indices)
	m^ = {}
}

Mass_Props :: struct {
	volume:  f64,
	area:    f64,
	mass:    f64,
	center:  [3]f64,
	inertia: [6]f64,
}
