package sdf

import "core:math"
import "z:core"

Op :: enum u8 {
	Input,
	Rigid,
	Move,
	Reflect,
	Scale,
	Mirror,
	Extrude_Point,
	Revolve_Point,
	Twist_Point,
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
	Face,
	Side,
	Slab,
	Prism_Face,
	Far,
	Extrude_Cap,
	Union,
	Subtract,
	Intersect,
	Offset,
	Inner,
	Shell,
	Rescale,
	Negate,
}

Op_Class :: enum u8 {
	Point,
	Primitive,
	Unary,
	Binary,
}

@(private)
op_class := [Op]Op_Class {
	.Input = .Point,
	.Rigid = .Point,
	.Move = .Point,
	.Reflect = .Point,
	.Scale = .Point,
	.Mirror = .Point,
	.Extrude_Point = .Point,
	.Revolve_Point = .Point,
	.Twist_Point = .Point,
	.Box = .Primitive,
	.Sphere = .Primitive,
	.Ellipsoid = .Primitive,
	.Cylinder = .Primitive,
	.Cone = .Primitive,
	.Capsule = .Primitive,
	.Torus = .Primitive,
	.Prism = .Primitive,
	.Wedge = .Primitive,
	.Plane = .Primitive,
	.Rect2 = .Primitive,
	.Circle2 = .Primitive,
	.Polygon2 = .Primitive,
	.Slot2 = .Primitive,
	.Star2 = .Primitive,
	.Face = .Primitive,
	.Side = .Primitive,
	.Slab = .Primitive,
	.Prism_Face = .Primitive,
	.Far = .Primitive,
	.Extrude_Cap = .Binary,
	.Union = .Binary,
	.Subtract = .Binary,
	.Intersect = .Binary,
	.Offset = .Unary,
	.Inner = .Unary,
	.Shell = .Unary,
	.Rescale = .Unary,
	.Negate = .Unary,
}

@(private)
op_linear := bit_set[Op]{.Input, .Rigid, .Move, .Reflect, .Scale, .Plane, .Face, .Prism_Face, .Offset, .Inner, .Rescale, .Negate}

Instruction :: struct {
	op:   Op,
	sub:  u8,
	slot: u16,
	a:    u32,
	b:    u32,
	c:    u32,
}

Label :: struct {
	material: core.Material_Id,
	node:     core.Node_Id,
}

HEADER :: 3

Program :: struct {
	code:      []Instruction,
	constants: []f32,
	labels:    []Label,
}

Builder :: struct {
	code:      [dynamic]Instruction,
	constants: [dynamic]f32,
	labels:    [dynamic]Label,
	points:    [dynamic]u32,
	dists:     [dynamic]u32,
	live:      [dynamic]u32,
}

builder_make :: proc(allocator := context.allocator) -> (b: Builder) {
	b.code = make([dynamic]Instruction, allocator)
	b.constants = make([dynamic]f32, allocator)
	b.labels = make([dynamic]Label, allocator)
	b.points = make([dynamic]u32, allocator)
	b.dists = make([dynamic]u32, allocator)
	b.live = make([dynamic]u32, allocator)
	return
}

builder_destroy :: proc(b: ^Builder) {
	delete(b.code)
	delete(b.constants)
	delete(b.labels)
	delete(b.points)
	delete(b.dists)
	delete(b.live)
	b^ = {}
}

builder_program :: proc(b: ^Builder) -> Program {
	return {b.code[:], b.constants[:], b.labels[:]}
}

@(private)
hash_step :: #force_inline proc "contextless" (h, v: u64) -> u64 {
	x := (h ~ v) * 0x9E3779B97F4A7C15
	return x ~ (x >> 29)
}

@(private)
finite :: #force_inline proc "contextless" (x: f32) -> f32 {
	return x if x - x == 0 else 0
}

@(private)
add_block :: proc(b: ^Builder, label: Label, op: Op, values: ..f32) -> u32 {
	h := u64(op) + 0x517cc1b727220a95
	h = hash_step(h, u64(label.material) << 32 | u64(label.node))
	for v in values {
		h = hash_step(h, u64(transmute(u32)v))
	}
	index := u32(len(b.labels))
	if len(b.labels) > 0 && b.labels[len(b.labels) - 1] == label {
		index -= 1
	} else {
		append(&b.labels, label)
	}
	append(&b.constants, transmute(f32)u32(h), transmute(f32)u32(h >> 32), transmute(f32)index)
	at := u32(len(b.constants))
	append(&b.constants, ..values)
	return at
}

@(private)
emit :: proc(b: ^Builder, op: Op, a, bb, c: u32, sub: u8 = 0) -> u32 {
	append(&b.code, Instruction{op = op, sub = sub, a = a, b = bb, c = c})
	return u32(len(b.code) - 1)
}

@(private)
param_count :: proc "contextless" (op: core.Tape_Op, count: int) -> int {
	#partial switch op {
	case .Point_Rigid:
		return 12
	case .Point_Scale, .Point_Twist, .Point_Revolve, .Sphere, .Circle2, .Extrude_Cap, .Offset, .Shell, .Rescale:
		return 1
	case .Union, .Subtract, .Intersect:
		return 1
	case .Point_Extrude, .Point_Mirror, .Ellipsoid, .Cylinder, .Cone, .Wedge, .Rect2:
		return 3
	case .Box, .Plane:
		return 4
	case .Capsule:
		return 7
	case .Torus, .Prism, .Slot2, .Star2:
		return 2
	case .Polygon2:
		return 1 + 2 * count
	}
	return 0
}

@(private)
read_reg :: proc "contextless" (regs: []u32, r: u16, fallback: u32) -> u32 {
	if int(r) < len(regs) && regs[r] != max(u32) {
		return regs[r]
	}
	return fallback
}

@(private)
write_reg :: proc(regs: ^[dynamic]u32, r: u16, value: u32) {
	for len(regs) <= int(r) {
		append(regs, max(u32))
	}
	regs[r] = value
}

@(private)
snap_unit :: proc "contextless" (x: f64) -> f32 {
	if abs(x) < 1e-7 {
		return 0
	}
	if abs(abs(x) - 1) < 1e-7 {
		return 1 if x > 0 else -1
	}
	return f32(x)
}

@(private)
emit_rigid :: proc(b: ^Builder, from: u32, local: [12]f64) -> u32 {
	m, a := local, from
	parent := b.code[a]
	if parent.op == .Rigid || parent.op == .Move {
		p := b.constants[parent.c:]
		outer := [12]f64{1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0}
		if parent.op == .Rigid {
			for i in 0 ..< 12 {
				outer[i] = f64(p[i])
			}
		} else {
			for i in 0 ..< 3 {
				outer[9 + i] = f64(p[i])
			}
		}
		r: [12]f64
		for i in 0 ..< 3 {
			for j in 0 ..< 3 {
				r[i * 3 + j] = m[i * 3] * outer[j] + m[i * 3 + 1] * outer[3 + j] + m[i * 3 + 2] * outer[6 + j]
			}
			r[9 + i] = m[i * 3] * outer[9] + m[i * 3 + 1] * outer[10] + m[i * 3 + 2] * outer[11] + m[9 + i]
		}
		m = r
		a = parent.a
	}
	c: [12]f32
	identity := true
	for i in 0 ..< 9 {
		c[i] = snap_unit(m[i])
		identity &&= c[i] == (1 if i % 4 == 0 else 0)
	}
	for i in 9 ..< 12 {
		c[i] = f32(m[i])
	}
	if identity {
		if c[9] == 0 && c[10] == 0 && c[11] == 0 {
			return a
		}
		return emit(b, .Move, a, 0, add_block(b, {}, .Move, ..c[9:]))
	}
	return emit(b, .Rigid, a, 0, add_block(b, {}, .Rigid, ..c[:]))
}

@(private)
label_of :: proc "contextless" (b: ^Builder, from: u32) -> Label {
	at := from
	for {
		ins := b.code[at]
		#partial switch op_class[ins.op] {
		case .Point:
			return {}
		case .Primitive:
			return b.labels[transmute(u32)b.constants[ins.c - 1]]
		case:
			at = ins.a
		}
	}
}

@(private)
normalized3 :: proc "contextless" (x, y, z: f32) -> (f32, f32, f32) {
	l := math.sqrt(f64(x) * f64(x) + f64(y) * f64(y) + f64(z) * f64(z))
	if l < 1e-12 {
		return 0, 0, 1
	}
	return f32(f64(x) / l), f32(f64(y) / l), f32(f64(z) / l)
}

compile :: proc(b: ^Builder, t: ^core.Tape) -> bool {
	builder_reset(b)
	last, ok := compile_into(b, t, 0)
	if ok {
		strip(b, last)
	}
	return ok
}

@(private)
builder_reset :: proc(b: ^Builder) {
	clear(&b.code)
	clear(&b.constants)
	clear(&b.labels)
	emit(b, .Input, 0, 0, 0)
}

@(private)
compile_into :: proc(b: ^Builder, t: ^core.Tape, input: u32) -> (result: u32, ok: bool) {
	clear(&b.points)
	clear(&b.dists)
	if t == nil || len(t.instrs) == 0 {
		return
	}
	far := max(u32)
	last := max(u32)
	for ins in t.instrs {
		count := int(ins.count)
		need := param_count(ins.op, count)
		if int(ins.param) + need > len(t.params) {
			return
		}
		buffer: [12]f32
		p := t.params[ins.param:][:need]
		if ins.op != .Polygon2 {
			for v, i in p {
				buffer[i] = finite(v)
			}
			p = buffer[:need]
		}
		label := Label{ins.material, ins.node}
		a := u32(0)
		second := u32(0)
		#partial switch ins.op {
		case .Nop:
			continue
		case .Extrude_Cap, .Union, .Subtract, .Intersect, .Offset, .Shell, .Rescale:
			if far == max(u32) {
				far = emit(b, .Far, input, 0, add_block(b, {}, .Far, FAR))
			}
			a = read_reg(b.dists[:], ins.a, far)
			second = read_reg(b.points[:], ins.b, input) if ins.op == .Extrude_Cap else read_reg(b.dists[:], ins.b, far)
		case:
			a = read_reg(b.points[:], ins.a, input)
		}
		out := u32(0)
		#partial switch ins.op {
		case .Point_Rigid:
			m: [12]f64
			for v, i in p {
				m[i] = f64(v)
			}
			out = emit_rigid(b, a, m)
		case .Point_Scale:
			out = a if p[0] == 1 else emit(b, .Scale, a, 0, add_block(b, {}, .Scale, p[0]))
		case .Point_Extrude:
			half := max(p[1], 1e-6)
			if p[0] == 0 && p[2] == 1 {
				out = a
			} else {
				out = emit(b, .Extrude_Point, a, 0, add_block(b, {}, .Extrude_Point, p[0], half, (p[2] - 1) / (2 * half)))
			}
		case .Point_Revolve:
			out = emit(b, .Revolve_Point, a, 0, add_block(b, {}, .Revolve_Point, p[0]))
		case .Point_Twist:
			out = a if p[0] == 0 else emit(b, .Twist_Point, a, 0, add_block(b, {}, .Twist_Point, p[0]))
		case .Point_Mirror:
			x, y, z := normalized3(p[0], p[1], p[2])
			out = emit(b, .Mirror, a, 0, add_block(b, {}, .Mirror, x, y, z))
		case .Box:
			hx, hy, hz := abs(p[0]), abs(p[1]), abs(p[2])
			r := clamp(p[3], 0, min(hx, hy, hz))
			out = emit(b, .Box, a, 0, add_block(b, label, .Box, hx - r, hy - r, hz - r, r))
		case .Sphere:
			out = emit(b, .Sphere, a, 0, add_block(b, label, .Sphere, p[0]))
		case .Ellipsoid:
			rx, ry, rz := max(abs(p[0]), 1e-6), max(abs(p[1]), 1e-6), max(abs(p[2]), 1e-6)
			if rx == ry && ry == rz {
				out = emit(b, .Sphere, a, 0, add_block(b, label, .Sphere, rx))
			} else {
				out = emit(b, .Ellipsoid, a, 0, add_block(b, label, .Ellipsoid, 1 / rx, 1 / ry, 1 / rz, min(rx, ry, rz), max(rx, ry, rz)))
			}
		case .Cylinder:
			radius, half := abs(p[0]), abs(p[1])
			r := clamp(p[2], 0, min(radius, half))
			out = emit(b, .Cylinder, a, 0, add_block(b, label, .Cylinder, radius - r, half - r, r))
		case .Cone:
			r1, r2, h := abs(p[0]), abs(p[1]), max(abs(p[2]), 1e-6)
			kx, ky := r2 - r1, 2 * h
			l := math.sqrt(kx * kx + ky * ky)
			out = emit(b, .Cone, a, 0, add_block(b, label, .Cone, r1, r2, h, kx, ky, 1 / (l * l), ky / l, -kx / l))
		case .Capsule:
			bx, by, bz := p[3] - p[0], p[4] - p[1], p[5] - p[2]
			l2 := bx * bx + by * by + bz * bz
			out = emit(b, .Capsule, a, 0, add_block(b, label, .Capsule, p[0], p[1], p[2], bx, by, bz, 1 / l2 if l2 > 1e-20 else 0, p[6]))
		case .Torus:
			out = emit(b, .Torus, a, 0, add_block(b, label, .Torus, p[0], p[1]))
		case .Prism:
			n := f64(max(count, 3))
			sector := 2 * math.PI / n
			out = emit(b, .Prism, a, 0, add_block(b, label, .Prism, abs(p[0]), abs(p[1]), f32(f64(abs(p[0])) * math.tan(sector * 0.5)), f32(sector), f32(1 / sector)))
		case .Wedge:
			hx, hy, hz := max(abs(p[0]), 1e-6), abs(p[1]), max(abs(p[2]), 1e-6)
			l := math.sqrt(hx * hx + hz * hz)
			out = emit(b, .Wedge, a, 0, add_block(b, label, .Wedge, hx, hy, hz, 1 / (4 * l * l), hz / l, hx / l))
		case .Plane:
			x, y, z := normalized3(p[0], p[1], p[2])
			out = emit(b, .Plane, a, 0, add_block(b, label, .Plane, x, y, z, p[3]))
		case .Rect2:
			hx, hy := abs(p[0]), abs(p[1])
			r := clamp(p[2], 0, min(hx, hy))
			out = emit(b, .Rect2, a, 0, add_block(b, label, .Rect2, hx - r, hy - r, r))
		case .Circle2:
			out = emit(b, .Circle2, a, 0, add_block(b, label, .Circle2, p[0]))
		case .Polygon2:
			out = compile_polygon(b, a, label, p, count)
		case .Slot2:
			hx, hy := abs(p[0]), abs(p[1])
			r := min(hx, hy)
			out = emit(b, .Slot2, a, 0, add_block(b, label, .Slot2, hx - r, hy - r, r))
		case .Star2:
			n := f64(max(count, 2))
			sector := 2 * math.PI / n
			r1, r2 := f64(abs(p[0])), f64(abs(p[1]))
			ex, ey := r2 * math.cos(sector * 0.5) - r1, r2 * math.sin(sector * 0.5)
			l := max(math.sqrt(ex * ex + ey * ey), 1e-12)
			out = emit(
				b,
				.Star2,
				a,
				0,
				add_block(b, label, .Star2, f32(sector), f32(1 / sector), f32(r1), f32(ex), f32(ey), f32(1 / (l * l)), f32(ey / l), f32(-ex / l)),
			)
		case .Extrude_Cap:
			out = emit(b, .Extrude_Cap, a, second, add_block(b, label_of(b, a), .Extrude_Cap, abs(p[0])))
		case .Union, .Subtract, .Intersect:
			op := Op.Union if ins.op == .Union else (.Subtract if ins.op == .Subtract else .Intersect)
			k := max(p[0], 0) * 4
			out = emit(b, op, a, second, add_block(b, {}, op, k, 1 / (4 * k) if k > 0 else 0), 1 if k > 0 else 0)
		case .Offset:
			out = a if p[0] == 0 else emit(b, .Offset, a, 0, add_block(b, {}, .Offset, p[0]))
		case .Shell:
			out = emit(b, .Shell, a, 0, add_block(b, {}, .Shell, max(p[0], 0)))
		case .Rescale:
			out = a if p[0] == 1 else emit(b, .Rescale, a, 0, add_block(b, {}, .Rescale, max(p[0], 1e-9)))
		}
		if ins.op >= .Point_Rigid && ins.op <= .Point_Mirror {
			write_reg(&b.points, ins.out, out)
		} else {
			write_reg(&b.dists, ins.out, out)
			last = out
		}
	}
	return last, last != max(u32)
}

EDGE_STRIDE :: 8

@(private)
near2 :: proc "contextless" (a, b: core.Vec2) -> bool {
	d := a - b
	return d.x * d.x + d.y * d.y < 1e-14
}

@(private)
compile_polygon :: proc(b: ^Builder, a: u32, label: Label, p: []f32, count: int) -> u32 {
	if count < 3 {
		return emit(b, .Far, a, 0, add_block(b, label, .Far, FAR))
	}
	points := make([dynamic]core.Vec2, 0, count)
	defer delete(points)
	area := f64(0)
	for i in 0 ..< count {
		q := core.Vec2{finite(p[1 + 2 * i]), finite(p[2 + 2 * i])}
		if len(points) > 0 && near2(points[len(points) - 1], q) {
			continue
		}
		append(&points, q)
	}
	for len(points) > 1 && near2(points[0], points[len(points) - 1]) {
		pop(&points)
	}
	if len(points) < 3 {
		return emit(b, .Far, a, 0, add_block(b, label, .Far, FAR))
	}
	for q, i in points {
		r := points[(i + 1) % len(points)]
		area += f64(q.x) * f64(r.y) - f64(q.y) * f64(r.x)
	}
	turn := f32(1) if area >= 0 else -1
	values := make([dynamic]f32, 0, 2 + len(points) * EDGE_STRIDE)
	defer delete(values)
	append(&values, f32(len(points)), finite(p[0]))
	for q, i in points {
		r := points[(i + 1) % len(points)]
		e := r - q
		l2 := e.x * e.x + e.y * e.y
		l := math.sqrt(l2) * turn
		append(&values, q.x, q.y, e.x, e.y, 1 / l2, e.y / l, -e.x / l, r.y)
	}
	return emit(b, .Polygon2, a, 0, add_block(b, label, .Polygon2, ..values[:]))
}

@(private)
strip :: proc(b: ^Builder, last: u32) {
	n := int(last) + 1
	resize(&b.live, n)
	for i in 0 ..< n {
		b.live[i] = 0
	}
	b.live[last] = 1
	b.live[0] = 1
	for i := n - 1; i >= 0; i -= 1 {
		if b.live[i] == 0 {
			continue
		}
		ins := b.code[i]
		b.live[ins.a] = 1
		if op_class[ins.op] == .Binary {
			b.live[ins.b] = 1
		}
	}
	w := u32(0)
	for i in 0 ..< n {
		if b.live[i] == 0 {
			continue
		}
		ins := b.code[i]
		ins.a = b.live[ins.a] if i > 0 else 0
		ins.b = b.live[ins.b] if op_class[ins.op] == .Binary else 0
		b.code[w] = ins
		b.live[i] = w
		w += 1
	}
	resize(&b.code, int(w))
}

@(private)
program_hash :: proc "contextless" (code: []Instruction, constants: []f32) -> u64 {
	h := u64(0xcbf29ce484222325)
	#no_bounds_check for ins in code {
		h = hash_step(h, u64(ins.op) | u64(ins.sub) << 8 | u64(ins.a) << 16 | u64(ins.b) << 40)
		if ins.op != .Input {
			h = hash_step(h, u64(transmute(u32)constants[ins.c - 3]) | u64(transmute(u32)constants[ins.c - 2]) << 32)
		}
	}
	return h
}
