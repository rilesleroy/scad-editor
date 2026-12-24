package lang

import "core:math"
import "core:math/linalg"
import "z:core"

MAX_INSTRS :: 200_000
MAX_LIPSCHITZ :: 20
FAR :: f64(1e9)

@(private)
Rot :: matrix[3, 3]f64

@(private)
V3 :: [3]f64

@(private)
IDENTITY :: Rot{1, 0, 0, 0, 1, 0, 0, 0, 1}

@(private)
Xform :: struct {
	rot:    Rot,
	pos:    V3,
	scale:  f64,
	turned: bool,
}

@(private)
UNIT :: Xform{IDENTITY, {}, 1, false}

@(private)
Box3 :: struct {
	lo: V3,
	hi: V3,
}

@(private)
NO_BOX :: Box3{{FAR, FAR, FAR}, {-FAR, -FAR, -FAR}}

@(private)
Shape :: struct {
	some: bool,
	reg:  u16,
	lip:  f64,
	box:  Box3,
}

@(private)
Frame :: struct {
	parent: ^Frame,
	share:  ^Frame,
	base:   u16,
	reg:    u16,
	ready:  bool,
	at:     int,
	half:   f64,
	xf:     Xform,
}

@(private)
Regs :: struct {
	used: [8]u64,
	peak: int,
}

@(private)
Builder :: struct {
	first_instr: int,
	first_param: int,
	points:      Regs,
	dists:       Regs,
	world:       Xform,
	serial:      int,
}

@(private)
reg_take :: proc(e: ^Eval, r: ^Regs) -> u16 {
	for &word, i in r.used {
		if word == max(u64) {
			continue
		}
		for bit in 0 ..< 64 {
			if word >> uint(bit) & 1 == 0 {
				word |= 1 << uint(bit)
				reg := i * 64 + bit
				r.peak = max(r.peak, reg + 1)
				return u16(reg)
			}
		}
	}
	halt(e, "this shape is nested too deeply")
	return 0
}

@(private)
reg_drop :: #force_inline proc(r: ^Regs, reg: u16) {
	r.used[reg / 64] &~= 1 << uint(reg % 64)
}

@(private)
builder_begin :: proc(e: ^Eval, b: ^Builder, world: Xform) {
	b^ = {
		first_instr = len(e.instrs),
		first_param = len(e.params),
		world       = world,
		serial      = e.builders,
	}
	e.builders += 1
	b.points.used[0] = 1
	b.points.peak = 1
}

@(private)
emit :: proc(e: ^Eval, op: core.Tape_Op, out, a, b: u16, count: int, material: core.Material_Id, params: ..f64) {
	if len(e.instrs) >= MAX_INSTRS {
		halt(e, "this model is too large: more than %d operations", MAX_INSTRS)
		return
	}
	append(
		&e.instrs,
		core.Instr {
			op = op,
			material = material,
			out = out,
			a = a,
			b = b,
			count = u16(count),
			param = u32(len(e.params) - e.b.first_param),
			node = e.node,
		},
	)
	for p in params {
		append(&e.params, f32(p))
	}
}

@(private)
box_union :: proc "contextless" (a, b: Box3) -> Box3 {
	return {linalg.min(a.lo, b.lo), linalg.max(a.hi, b.hi)}
}

@(private)
box_meet :: proc "contextless" (a, b: Box3) -> Box3 {
	return {linalg.max(a.lo, b.lo), linalg.min(a.hi, b.hi)}
}

@(private)
box_grow :: proc "contextless" (a: Box3, r: f64) -> Box3 {
	return {a.lo - r, a.hi + r}
}

@(private)
box_empty :: proc "contextless" (a: Box3) -> bool {
	return a.lo.x > a.hi.x || a.lo.y > a.hi.y || a.lo.z > a.hi.z
}

@(private)
box_corner :: proc "contextless" (b: Box3, i: int) -> V3 {
	return {b.lo.x if i & 1 == 0 else b.hi.x, b.lo.y if i & 2 == 0 else b.hi.y, b.lo.z if i & 4 == 0 else b.hi.z}
}

@(private)
box_point :: proc "contextless" (b: ^Box3, p: V3) {
	b.lo = linalg.min(b.lo, p)
	b.hi = linalg.max(b.hi, p)
}

@(private)
box_center :: proc "contextless" (c, half: V3) -> Box3 {
	return {c - half, c + half}
}

@(private)
box_turned :: proc "contextless" (x: ^Xform, b: Box3) -> Box3 {
	c := (b.lo + b.hi) * 0.5
	h := (b.hi - b.lo) * 0.5
	if !x.turned {
		return box_center(x.pos + c, h)
	}
	return box_center(x.pos + x.rot * c, abs_rot(x.rot) * h)
}

@(private)
abs_rot :: proc "contextless" (r: Rot) -> (out: Rot) {
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			out[i, j] = abs(r[i, j])
		}
	}
	return
}

@(private)
disc_half :: proc "contextless" (n: V3, r, h: f64) -> (out: V3) {
	for i in 0 ..< 3 {
		out[i] = r * math.sqrt(max(0, 1 - n[i] * n[i])) + h * abs(n[i])
	}
	return
}

@(private)
axis_z :: #force_inline proc "contextless" (x: ^Xform) -> V3 {
	return {x.rot[0, 2], x.rot[1, 2], x.rot[2, 2]}
}

@(private)
to_base :: #force_inline proc "contextless" (x: ^Xform, p: V3) -> V3 {
	return x.pos + x.rot * p
}

@(private)
xform_mul :: proc "contextless" (a, b: Xform) -> (r: Xform) {
	r.scale = a.scale * b.scale
	if !a.turned {
		r.rot = b.rot
		r.turned = b.turned
		r.pos = a.pos + b.pos * a.scale
		return
	}
	r.pos = a.pos + a.rot * (b.pos * a.scale)
	r.rot = a.rot * b.rot if b.turned else a.rot
	r.turned = true
	return
}

@(private)
xform_mat4 :: proc "contextless" (x: Xform) -> (m: core.Mat4) {
	m = core.Mat4(1)
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			m[i, j] = f32(x.rot[i, j])
		}
		m[i, 3] = f32(x.pos[i])
	}
	return
}

@(private)
rotation_z :: proc "contextless" (degrees: f64) -> Rot {
	s, c := degrees_sin_cos(degrees)
	return Rot{c, -s, 0, s, c, 0, 0, 0, 1}
}

@(private)
rotation_xyz :: proc "contextless" (degrees: V3) -> Rot {
	r := rotation_z(degrees.z)
	if degrees.y != 0 {
		s, c := degrees_sin_cos(degrees.y)
		r = r * Rot{c, 0, s, 0, 1, 0, -s, 0, c}
	}
	if degrees.x != 0 {
		s, c := degrees_sin_cos(degrees.x)
		r = r * Rot{1, 0, 0, 0, c, -s, 0, s, c}
	}
	return r
}

@(private)
rotation_about :: proc "contextless" (axis: V3, radians: f64) -> Rot {
	s, c := math.sin(radians), math.cos(radians)
	t := 1 - c
	x, y, z := axis.x, axis.y, axis.z
	return Rot {
		t * x * x + c, t * x * y - s * z, t * x * z + s * y,
		t * x * y + s * z, t * y * y + c, t * y * z - s * x,
		t * x * z - s * y, t * y * z + s * x, t * z * z + c,
	}
}

@(private)
child_frame :: proc(f: ^Frame, xf: Xform) -> Frame {
	return {parent = f, base = f.base, half = f.half, xf = xf}
}

@(private)
frame_end :: proc(e: ^Eval, f: ^Frame) {
	if f.ready {
		reg_drop(&e.b.points, f.reg)
		f.ready = false
	}
}

@(private)
frame_point :: proc(e: ^Eval, frame: ^Frame) -> u16 {
	f := frame
	for f.share != nil {
		f = f.share
	}
	if !f.xf.turned && f.xf.pos == {} {
		return f.base
	}
	if f.ready {
		return f.reg
	}
	f.reg = reg_take(e, &e.b.points)
	f.ready = true
	f.at = len(e.instrs)
	r := linalg.transpose(f.xf.rot)
	t := r * -f.xf.pos
	emit(e, .Point_Rigid, f.reg, f.base, 0, 0, 0, r[0, 0], r[0, 1], r[0, 2], r[1, 0], r[1, 1], r[1, 2], r[2, 0], r[2, 1], r[2, 2], t.x, t.y, t.z)
	return f.reg
}

@(private)
Mark :: struct {
	instrs: int,
	params: int,
	dists:  Regs,
}

@(private)
mark :: proc(e: ^Eval) -> Mark {
	return {len(e.instrs), len(e.params), e.b.dists}
}

@(private)
rollback :: proc(e: ^Eval, m: Mark, frame: ^Frame) {
	resize(&e.instrs, m.instrs)
	resize(&e.params, m.params)
	e.b.dists.used = m.dists.used
	for f := frame; f != nil; f = f.parent {
		if f.ready && f.at >= m.instrs {
			frame_end(e, f)
		}
	}
}

@(private)
blend :: proc "contextless" (a, b, k: f64) -> f64 {
	h := max(4 * k - abs(a - b), 0) / (4 * k)
	return min(a, b) - h * h * k
}

@(private)
combine :: proc(e: ^Eval, op: core.Tape_Op, a, b: Shape, k: f64) -> Shape {
	emit(e, op, a.reg, a.reg, b.reg, 0, 0, k)
	reg_drop(&e.b.dists, b.reg)
	r := a
	r.lip = max(a.lip, b.lip)
	#partial switch op {
	case .Union:
		r.box = box_union(a.box, b.box)
		if k > 0 && (!box_empty(box_meet(box_grow(a.box, k), box_grow(b.box, 4 * k))) || !box_empty(box_meet(box_grow(a.box, 4 * k), box_grow(b.box, k)))) {
			for i in 0 ..< 3 {
				r.box.lo[i] = blend(a.box.lo[i], b.box.lo[i], k)
				r.box.hi[i] = -blend(-a.box.hi[i], -b.box.hi[i], k)
			}
		}
	case .Intersect:
		r.box = box_meet(a.box, b.box)
	}
	return r
}

@(private)
leaf :: proc(e: ^Eval, box: Box3) -> Shape {
	return {some = true, reg = reg_take(e, &e.b.dists), lip = 1, box = box}
}

@(private)
round_limit :: proc(e: ^Eval, id: core.Node_Id, key: core.Key, most: f64) -> f64 {
	r := get_number(e, id, key)
	if r > most {
		say(e, .Warning, "range", "%s = %v is reduced to %v to fit", core.KEY_WORDS[key], r, most)
		return most
	}
	return r
}

@(private)
emit_solid :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, m: core.Material_Id) -> Shape {
	x := &f.xf
	s := x.scale
	#partial switch e.d.nodes[id].kind {
	case .Box:
		h := get_vec(e, id, .Size, 3, true) * 0.5
		r := round_limit(e, id, .R, min(h.x, h.y, h.z)) * s
		h *= s
		p := frame_point(e, f)
		out := leaf(e, box_turned(x, {-h, h}))
		emit(e, .Box, out.reg, p, 0, 0, m, h.x, h.y, h.z, r)
		return out
	case .Sphere:
		r := get_number(e, id, .R) * s
		p := frame_point(e, f)
		out := leaf(e, box_center(x.pos, r))
		emit(e, .Sphere, out.reg, p, 0, 0, m, r)
		return out
	case .Ellipsoid:
		h := get_vec(e, id, .Size, 3, true) * 0.5 * s
		p := frame_point(e, f)
		half: V3
		for i in 0 ..< 3 {
			half[i] = math.sqrt(square(x.rot[i, 0] * h.x) + square(x.rot[i, 1] * h.y) + square(x.rot[i, 2] * h.z))
		}
		out := leaf(e, box_center(x.pos, half))
		emit(e, .Ellipsoid, out.reg, p, 0, 0, m, h.x, h.y, h.z)
		return out
	case .Cylinder:
		r := get_number(e, id, .R)
		h := get_number(e, id, .H) * 0.5
		k := round_limit(e, id, .K, min(r, h)) * s
		r *= s
		h *= s
		p := frame_point(e, f)
		out := leaf(e, box_center(x.pos, disc_half(axis_z(x), r, h)))
		emit(e, .Cylinder, out.reg, p, 0, 0, m, r, h, k)
		return out
	case .Cone:
		r1 := get_number(e, id, .R1) * s
		r2 := get_number(e, id, .R2) * s
		h := get_number(e, id, .H) * 0.5 * s
		if r1 == 0 && r2 == 0 {
			fail(e, "range", "a cone needs at least one radius above zero")
			r1 = s
		}
		p := frame_point(e, f)
		n := axis_z(x)
		bottom := box_center(x.pos - n * h, disc_half(n, r1, 0))
		top := box_center(x.pos + n * h, disc_half(n, r2, 0))
		out := leaf(e, box_union(bottom, top))
		emit(e, .Cone, out.reg, p, 0, 0, m, r1, r2, h)
		return out
	case .Capsule:
		a := get_vec(e, id, .A, 3, false) * s
		b := get_vec(e, id, .B, 3, false) * s
		r := get_number(e, id, .R) * s
		p := frame_point(e, f)
		wa, wb := to_base(x, a), to_base(x, b)
		out := leaf(e, box_grow({linalg.min(wa, wb), linalg.max(wa, wb)}, r))
		emit(e, .Capsule, out.reg, p, 0, 0, m, a.x, a.y, a.z, b.x, b.y, b.z, r)
		return out
	case .Torus:
		r1 := get_number(e, id, .R1) * s
		r2 := get_number(e, id, .R2) * s
		p := frame_point(e, f)
		out := leaf(e, box_center(x.pos, disc_half(axis_z(x), r1, 0) + r2))
		emit(e, .Torus, out.reg, p, 0, 0, m, r1, r2)
		return out
	case .Prism:
		n := int(get_number(e, id, .N))
		r := get_number(e, id, .R) * s
		h := get_number(e, id, .H) * 0.5 * s
		p := frame_point(e, f)
		out := leaf(e, ring_box(x, n, 0.5, r / math.cos(math.PI / f64(n)), h))
		emit(e, .Prism, out.reg, p, 0, n, m, r, h)
		return out
	case .Wedge:
		h := get_vec(e, id, .Size, 3, true) * 0.5 * s
		p := frame_point(e, f)
		box := NO_BOX
		for y in ([2]f64{-h.y, h.y}) {
			box_point(&box, to_base(x, {-h.x, y, -h.z}))
			box_point(&box, to_base(x, {h.x, y, -h.z}))
			box_point(&box, to_base(x, {-h.x, y, h.z}))
		}
		out := leaf(e, box)
		emit(e, .Wedge, out.reg, p, 0, 0, m, h.x, h.y, h.z)
		return out
	case .Plane:
		n, ok := get_axis(e, id)
		if !ok {
			return {}
		}
		d := get_number(e, id, .D) * s
		p := frame_point(e, f)
		w := x.rot * n
		offset := linalg.dot(w, x.pos) + d
		box := Box3{{-FAR, -FAR, -FAR}, {FAR, FAR, FAR}}
		for i in 0 ..< 3 {
			if w[i] > 1 - 1e-12 {
				box.hi[i] = offset
			} else if w[i] < -1 + 1e-12 {
				box.lo[i] = -offset
			}
		}
		out := leaf(e, box)
		emit(e, .Plane, out.reg, p, 0, 0, m, n.x, n.y, n.z, d)
		return out
	}
	return {}
}

@(private)
ring_box :: proc "contextless" (x: ^Xform, n: int, phase, r, half: f64) -> Box3 {
	box := NO_BOX
	for i in 0 ..< n {
		a := (f64(i) + phase) * 2 * math.PI / f64(n)
		s, c := math.sin(a), math.cos(a)
		box_point(&box, to_base(x, {s * r, c * r, -half}))
		box_point(&box, to_base(x, {s * r, c * r, half}))
	}
	return box
}

@(private)
square :: #force_inline proc "contextless" (v: f64) -> f64 {
	return v * v
}

@(private)
get_axis :: proc(e: ^Eval, id: core.Node_Id) -> (V3, bool) {
	n := get_vec(e, id, .Axis, 3, false)
	size := linalg.length(n)
	if size < 1e-9 {
		if has(e, id, .Axis) {
			fail(e, "range", "axis needs a direction such as [0, 0, 1]")
		}
		return {}, false
	}
	return n / size, true
}

@(private)
emit_sketch :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, m: core.Material_Id) -> Shape {
	x := &f.xf
	s := x.scale
	#partial switch e.d.nodes[id].kind {
	case .Rect:
		h := get_vec(e, id, .Size, 2, true) * 0.5
		r := round_limit(e, id, .R, min(h.x, h.y)) * s
		h *= s
		p := frame_point(e, f)
		out := leaf(e, box_turned(x, {{-h.x, -h.y, -f.half}, {h.x, h.y, f.half}}))
		emit(e, .Rect2, out.reg, p, 0, 0, m, h.x, h.y, r)
		return out
	case .Circle:
		r := get_number(e, id, .R) * s
		p := frame_point(e, f)
		out := leaf(e, box_center(x.pos, disc_half(axis_z(x), r, f.half)))
		emit(e, .Circle2, out.reg, p, 0, 0, m, r)
		return out
	case .Slot:
		h := get_vec(e, id, .Size, 2, true) * 0.5 * s
		p := frame_point(e, f)
		out := leaf(e, box_turned(x, {{-h.x, -h.y, -f.half}, {h.x, h.y, f.half}}))
		emit(e, .Slot2, out.reg, p, 0, 0, m, h.x, h.y)
		return out
	case .Star:
		n := int(get_number(e, id, .N))
		r1 := get_number(e, id, .R1) * s
		r2 := round_limit(e, id, .R2, r1 / s) * s
		p := frame_point(e, f)
		box := box_union(ring_box(x, n, 0, r1, f.half), ring_box(x, n, 0.5, r2, f.half))
		out := leaf(e, box)
		emit(e, .Star2, out.reg, p, 0, n, m, r1, r2)
		return out
	case .Polygon:
		points := get_points(e, id, .Points)
		r := get_number(e, id, .R) * s
		e.field = .Points
		if points == nil {
			return {}
		}
		if len(points) < 3 || len(points) > 4096 {
			fail(e, "range", "a polygon needs 3 to 4096 points")
			return {}
		}
		p := frame_point(e, f)
		box := NO_BOX
		for q in points {
			box_point(&box, to_base(x, {q.x * s, q.y * s, -f.half}))
			box_point(&box, to_base(x, {q.x * s, q.y * s, f.half}))
		}
		out := leaf(e, box_grow(box, r))
		emit(e, .Polygon2, out.reg, p, 0, len(points), m, r)
		for q in points {
			append(&e.params, f32(q.x * s), f32(q.y * s))
		}
		return out
	}
	return {}
}

@(private)
emit_extrude :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	h := get_number(e, id, .H) * 0.5 * f.xf.scale
	twist := math.to_radians(get_number(e, id, .Twist))
	taper := get_number(e, id, .Taper)
	inner := ctx^
	inner.sketch = true
	profile := Sketch_Frame {
		xf     = f.xf,
		warped = twist != 0 || taper != 1,
	}
	inner.flat = &profile
	inner.half = h
	if twist == 0 && taper == 1 {
		g := child_frame(f, f.xf)
		g.share = f
		g.half = h
		out := emit_children(e, id, &g, &inner, 0)
		if !out.some {
			return out
		}
		e.node = id
		emit(e, .Extrude_Cap, out.reg, out.reg, frame_point(e, f), 0, 0, h)
		if !f.xf.turned {
			out.box.lo.z = max(out.box.lo.z, f.xf.pos.z - h)
			out.box.hi.z = min(out.box.hi.z, f.xf.pos.z + h)
		}
		return out
	}
	start := mark(e)
	p := frame_point(e, f)
	q := reg_take(e, &e.b.points)
	defer reg_drop(&e.b.points, q)
	emit(e, .Point_Extrude, q, p, 0, 0, 0, twist / (2 * h), h, taper)
	g := Frame {
		parent = f,
		base   = q,
		xf     = {IDENTITY, {}, f.xf.scale, false},
	}
	out := emit_children(e, id, &g, &inner, 0)
	if !out.some {
		rollback(e, start, f)
		return out
	}
	e.node = id
	emit(e, .Extrude_Cap, out.reg, out.reg, frame_point(e, f), 0, 0, h)
	wide := max(1, taper)
	reach := 0.0
	for i in 0 ..< 4 {
		c := box_corner(out.box, i)
		reach = max(reach, math.sqrt(c.x * c.x + c.y * c.y))
	}
	flat := box_union(out.box, {out.box.lo * taper, out.box.hi * taper})
	if twist != 0 {
		flat = {{-reach * wide, -reach * wide, 0}, {reach * wide, reach * wide, 0}}
	}
	flat.lo.z, flat.hi.z = -h, h
	out.box = box_turned(&f.xf, flat)
	narrow := max(min(1, taper), 1.0 / MAX_LIPSCHITZ)
	spin := twist / (2 * h) * reach
	slope := (1 - taper) / (2 * h) * reach
	out.lip = min(MAX_LIPSCHITZ, out.lip / narrow * math.sqrt(1 + square(spin * narrow) + square(slope)))
	return out
}

@(private)
emit_revolve :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	angle := get_number(e, id, .Angle)
	d := get_number(e, id, .D) * f.xf.scale
	inner := ctx^
	inner.sketch = true
	upright := Xform{Rot{1, 0, 0, 0, 0, -1, 0, 1, 0}, {d, 0, 0}, 1, true}
	profile := Sketch_Frame {
		xf     = xform_mul({f.xf.rot, f.xf.pos, 1, f.xf.turned}, upright),
		warped = true,
	}
	inner.flat = &profile
	start := mark(e)
	p := frame_point(e, f)
	q := reg_take(e, &e.b.points)
	emit(e, .Point_Revolve, q, p, 0, 0, 0, d)
	g := Frame {
		parent = f,
		base   = q,
		xf     = {IDENTITY, {}, f.xf.scale, false},
	}
	out := emit_children(e, id, &g, &inner, 0)
	reg_drop(&e.b.points, q)
	e.node = id
	if out.some && out.box.hi.x + d <= 0 {
		fail(e, "range", "the profile must lie on the positive x side of the axis")
		out.some = false
	}
	if !out.some {
		rollback(e, start, f)
		return {}
	}
	outer := out.box.hi.x + d
	inner_radius := max(0, out.box.lo.x + d)
	z0, z1 := out.box.lo.y, out.box.hi.y
	axis := axis_z(&f.xf)
	if angle >= 360 {
		middle := to_base(&f.xf, {0, 0, (z0 + z1) * 0.5})
		out.box = box_center(middle, disc_half(axis, outer, (z1 - z0) * 0.5))
		return out
	}
	sin_a, cos_a := degrees_sin_cos(angle)
	box := NO_BOX
	for r in ([2]f64{inner_radius, outer}) {
		box_point(&box, {r, 0, z0})
		box_point(&box, {r * cos_a, r * sin_a, z1})
	}
	for quarter in 1 ..= 3 {
		if angle > f64(quarter) * 90 {
			s, c := degrees_sin_cos(f64(quarter) * 90)
			box_point(&box, {outer * c, outer * s, z0})
		}
	}
	p = frame_point(e, f)
	material := ctx.material
	first, second := reg_take(e, &e.b.dists), reg_take(e, &e.b.dists)
	emit(e, .Plane, first, p, 0, 0, material, 0, -1, 0, 0)
	emit(e, .Plane, second, p, 0, 0, material, -sin_a, cos_a, 0, 0)
	emit(e, .Intersect if angle <= 180 else .Union, first, first, second, 0, 0, 0)
	emit(e, .Intersect, out.reg, out.reg, first, 0, 0, 0)
	reg_drop(&e.b.dists, first)
	reg_drop(&e.b.dists, second)
	out.box = box_turned(&f.xf, box)
	return out
}

@(private)
emit_boolean :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	kind := e.d.nodes[id].kind
	k := get_number(e, id, .K) * f.xf.scale
	inner := ctx^
	inner.inside = true
	env := e.env
	defer e.env = env
	bind_locals(e, id, &inner)
	acc: Shape
	started := false
	for c := e.d.nodes[id].first_child; c != core.NONE_NODE && !e.halted; c = e.d.nodes[c].next {
		if !is_operand(e, c) {
			continue
		}
		begin := mark(e)
		s := emit_node(e, c, f, &inner)
		if !started {
			started = true
			acc = s
			if !s.some && kind == .Subtract {
				return {}
			}
			started = s.some
			continue
		}
		if !s.some {
			continue
		}
		e.node = id
		if kind == .Subtract {
			if box_empty(box_meet(box_grow(acc.box, 4 * k), s.box)) {
				rollback(e, begin, f)
				continue
			}
			acc = combine(e, .Subtract, acc, s, k)
		} else {
			acc = combine(e, .Intersect, acc, s, k)
		}
	}
	e.node = id
	if !started {
		say(e, .Warning, "empty", "%s has no shapes inside", core.KINDS[kind].word)
		return {}
	}
	if box_empty(acc.box) {
		say(e, .Warning, "empty", "these shapes do not overlap")
	}
	return acc
}

@(private)
is_operand :: proc(e: ^Eval, id: core.Node_Id) -> bool {
	n := &e.d.nodes[id]
	if .Hidden in n.flags && !revealed(e, id) {
		return false
	}
	#partial switch n.kind {
	case .Param, .Let, .Def, .Material, .Check, .Joint, .None, .Root:
		return false
	}
	return true
}

@(private)
emit_modifier :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	shell := e.d.nodes[id].kind == .Shell
	amount := get_number(e, id, .Thick if shell else .R) * f.xf.scale
	inner := ctx^
	inner.inside = true
	out := emit_children(e, id, f, &inner, 0)
	e.node = id
	if !out.some {
		say(e, .Warning, "empty", "%s has no shapes inside", core.KINDS[e.d.nodes[id].kind].word)
		return out
	}
	if shell {
		emit(e, .Shell, out.reg, out.reg, 0, 0, 0, amount)
		return out
	}
	if amount == 0 {
		return out
	}
	emit(e, .Offset, out.reg, out.reg, 0, 0, 0, amount)
	out.box = box_grow(out.box, amount)
	if box_empty(out.box) {
		say(e, .Warning, "empty", "nothing is left after this offset")
	}
	return out
}

@(private)
reflection :: proc "contextless" (n: V3) -> (r: Rot) {
	r = IDENTITY
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			r[i, j] -= 2 * n[i] * n[j]
		}
	}
	return
}

@(private)
emit_mirror :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	n, ok := get_axis(e, id)
	if ok && ctx.sketch && abs(n.z) > 1e-9 {
		fail(e, "sketch", "a 2D mirror needs its axis in the x, y plane")
		ok = false
	}
	if !ok {
		return emit_children(e, id, f, ctx, 0)
	}
	placed := e.placed
	begin := mark(e)
	a := emit_children(e, id, f, ctx, 0)
	normal := f.xf.rot * n
	low, high := FAR, -FAR
	if a.some {
		for i in 0 ..< 8 {
			d := linalg.dot(normal, box_corner(a.box, i) - f.xf.pos)
			low = min(low, d)
			high = max(high, d)
		}
	}
	e.node = id
	if a.some && placed == e.placed && (low > -1e-6 || high < 1e-6) {
		rollback(e, begin, f)
		p := frame_point(e, f)
		q := reg_take(e, &e.b.points)
		side := n if low > -1e-6 else -n
		emit(e, .Point_Mirror, q, p, 0, 0, 0, side.x, side.y, side.z)
		g := Frame {
			parent = f,
			base   = q,
			half   = f.half,
			xf     = {IDENTITY, {}, f.xf.scale, false},
		}
		e.quiet += 1
		out := emit_children(e, id, &g, ctx, 0)
		e.quiet -= 1
		reg_drop(&e.b.points, q)
		world := reflection(normal)
		center := (a.box.lo + a.box.hi) * 0.5 - f.xf.pos
		half := abs_rot(world) * ((a.box.hi - a.box.lo) * 0.5)
		out.box = box_union(a.box, box_center(f.xf.pos + world * center, half))
		return out
	}
	flipped := f.xf
	flipped.rot = flipped.rot * reflection(n)
	flipped.turned = true
	g := child_frame(f, flipped)
	e.quiet += 1
	b := emit_children(e, id, &g, ctx, 0)
	e.quiet -= 1
	frame_end(e, &g)
	e.node = id
	if !a.some {
		return b
	}
	if !b.some {
		return a
	}
	return combine(e, .Union, a, b, 0)
}

@(private)
emit_copy :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx, xf: Xform, acc: ^Shape) {
	g := child_frame(f, xform_mul(f.xf, xf))
	e.scopes += 1
	inner := ctx^
	inner.scope = e.scopes
	s := emit_children(e, id, &g, &inner, 0)
	frame_end(e, &g)
	e.node = id
	if !s.some {
		return
	}
	acc^ = combine(e, .Union, acc^, s, 0) if acc.some else s
}

@(private)
emit_grid :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> (acc: Shape) {
	n := get_vec(e, id, .N, 3, false)
	step := get_vec(e, id, .Step, 3, true)
	for i in 0 ..< 3 {
		n[i] = math.round(n[i])
	}
	if n.x * n.y * n.z > MAX_INSTRS {
		halt(e, "this grid has too many copies")
		return
	}
	quiet := e.quiet
	for z in 0 ..< int(n.z) {
		for y in 0 ..< int(n.y) {
			for x in 0 ..< int(n.x) {
				if e.halted {
					break
				}
				at := (V3{f64(x), f64(y), f64(z)} - (n - 1) * 0.5) * step
				emit_copy(e, id, f, ctx, {IDENTITY, at, 1, false}, &acc)
				e.quiet = quiet + 1
			}
		}
	}
	e.quiet = quiet
	return
}

@(private)
emit_polar :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> (acc: Shape) {
	n := int(get_number(e, id, .N))
	r := get_number(e, id, .R)
	sweep := get_number(e, id, .Angle)
	step := sweep / f64(n)
	if abs(sweep) < 360 && n > 1 {
		step = sweep / f64(n - 1)
	}
	quiet := e.quiet
	for i in 0 ..< n {
		if e.halted {
			break
		}
		rot := rotation_z(step * f64(i))
		emit_copy(e, id, f, ctx, {rot, rot * V3{r, 0, 0}, 1, i != 0}, &acc)
		e.quiet = quiet + 1
	}
	e.quiet = quiet
	return
}
