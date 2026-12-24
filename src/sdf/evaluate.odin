package sdf

import "core:simd"

@(private)
Registers :: struct {
	points: []V,
	dists:  []V,
}

@(private)
registers_reserve :: proc(r: ^Registers, points, dists, n: int, allocator := context.allocator) {
	if len(r.points) < points * 3 * n {
		delete(r.points, allocator)
		r.points = make([]V, points * 3 * n, allocator)
	}
	if len(r.dists) < dists * n {
		delete(r.dists, allocator)
		r.dists = make([]V, dists * n, allocator)
	}
}

@(private)
registers_free :: proc(r: ^Registers, allocator := context.allocator) {
	delete(r.points, allocator)
	delete(r.dists, allocator)
	r^ = {}
}

@(private)
Slot_Scratch :: struct {
	last:   [dynamic]u32,
	points: [dynamic]u16,
	dists:  [dynamic]u16,
}

@(private)
slot_scratch_free :: proc(s: ^Slot_Scratch) {
	delete(s.last)
	delete(s.points)
	delete(s.dists)
}

@(private)
assign_slots :: proc(code: []Instruction, s: ^Slot_Scratch) -> (points, dists: int) {
	n := len(code)
	if len(s.last) < n {
		resize(&s.last, n * 2)
	}
	last := s.last[:n]
	#no_bounds_check for ins, i in code {
		last[i] = max(u32)
		if i == 0 {
			continue
		}
		last[ins.a] = u32(i)
		if op_class[ins.op] == .Binary {
			last[ins.b] = u32(i)
		}
	}
	clear(&s.points)
	clear(&s.dists)
	#no_bounds_check for i in 1 ..< n {
		ins := &code[i]
		class := op_class[ins.op]
		second := class == .Binary && ins.b != ins.a
		if class != .Point {
			release(code, s, ins.a, u32(i))
			if second {
				release(code, s, ins.b, u32(i))
			}
		}
		if class == .Point {
			if len(s.points) > 0 {
				ins.slot = pop(&s.points)
			} else {
				ins.slot = u16(points)
				points += 1
			}
			release(code, s, ins.a, u32(i))
		} else {
			if len(s.dists) > 0 {
				ins.slot = pop(&s.dists)
			} else {
				ins.slot = u16(dists)
				dists += 1
			}
		}
	}
	return
}

@(private)
release :: #force_inline proc(code: []Instruction, s: ^Slot_Scratch, index, at: u32) {
	#no_bounds_check if index != 0 && s.last[index] == at {
		if op_class[code[index].op] == .Point {
			append(&s.points, code[index].slot)
		} else {
			append(&s.dists, code[index].slot)
		}
	}
}

@(private)
Point_Ptr :: struct {
	x: [^]V,
	y: [^]V,
	z: [^]V,
}

@(private)
Distance_Proc :: #type proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, points, dists: [^]V, n: int) -> [^]V

@(private)
distance_loop :: #force_inline proc "contextless" ($F: Field_Proc, constants: [^]f32, count: int, p: Point_Ptr, o: [^]V, n: int) {
	k := load_constants(constants, count)
	#no_bounds_check for i in 0 ..< n {
		o[i] = F(&k, p.x[i], p.y[i], p.z[i]).d
	}
}

@(private)
rigid_apply :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (V, V, V) {
	return x * k[0] + y * k[1] + z * k[2] + k[9], x * k[3] + y * k[4] + z * k[5] + k[10], x * k[6] + y * k[7] + z * k[8] + k[11]
}

@(private)
extrude_frame :: #force_inline proc "contextless" (k: ^Constants, z: V) -> (s, c, inverse_scale, inside: V) {
	t := simd.min(simd.max(z, -k[1]), k[1]) + k[1]
	s, c = sin_cos(t * k[0])
	inverse_scale = V(1) / simd.max(V(1) + k[2] * t, V(1e-3))
	inside = simd.select(simd.lanes_lt(simd.abs(z), k[1]), V(1), V(0))
	return
}

@(private)
smooth_min :: #force_inline proc "contextless" (a, b, k, i4k: V) -> V {
	h := positive(k - simd.abs(a - b))
	return simd.min(a, b) - h * h * i4k
}

@(private)
point_step :: #force_inline proc "contextless" (ins: Instruction, c: [^]f32, p, q: Point_Ptr, n: int) {
	#no_bounds_check #partial switch ins.op {
	case .Rigid:
		k := load_constants(c, 12)
		for i in 0 ..< n {
			q.x[i], q.y[i], q.z[i] = rigid_apply(&k, p.x[i], p.y[i], p.z[i])
		}
	case .Move:
		tx, ty, tz := V(c[0]), V(c[1]), V(c[2])
		for i in 0 ..< n {
			q.x[i], q.y[i], q.z[i] = p.x[i] + tx, p.y[i] + ty, p.z[i] + tz
		}
	case .Scale:
		s := V(c[0])
		for i in 0 ..< n {
			q.x[i], q.y[i], q.z[i] = p.x[i] * s, p.y[i] * s, p.z[i] * s
		}
	case .Mirror, .Reflect:
		nx, ny, nz := V(c[0]), V(c[1]), V(c[2])
		limit := V(0) if ins.op == .Mirror else V(FAR)
		for i in 0 ..< n {
			x, y, z := p.x[i], p.y[i], p.z[i]
			d := V(2) * simd.min(x * nx + y * ny + z * nz, limit)
			q.x[i], q.y[i], q.z[i] = x - d * nx, y - d * ny, z - d * nz
		}
	case .Extrude_Point:
		k := load_constants(c, 3)
		for i in 0 ..< n {
			x, y, z := p.x[i], p.y[i], p.z[i]
			s, co, inv, _ := extrude_frame(&k, z)
			q.x[i], q.y[i], q.z[i] = (x * co + y * s) * inv, (y * co - x * s) * inv, z
		}
	case .Twist_Point:
		t := V(c[0])
		for i in 0 ..< n {
			x, y, z := p.x[i], p.y[i], p.z[i]
			s, co := sin_cos(z * t)
			q.x[i], q.y[i], q.z[i] = x * co + y * s, y * co - x * s, z
		}
	case .Revolve_Point:
		d := V(c[0])
		for i in 0 ..< n {
			x, y, z := p.x[i], p.y[i], p.z[i]
			q.x[i], q.y[i], q.z[i] = length2(x, y) - d, z, arc_tan2(y, x)
		}
	}
}

@(private)
distance_run :: #force_inline proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, points, dists: [^]V, n: int) -> [^]V {
	result := dists
	#no_bounds_check for at in 1 ..< len(code) {
		ins := code[at]
		c := constants[ins.c:]
		class := op_class[ins.op]
		p := input
		if class <= .Primitive && ins.a != 0 {
			base := points[int(code[ins.a].slot) * 3 * n:]
			p = {base, base[n:], base[2 * n:]}
		}
		if class == .Point {
			base := points[int(ins.slot) * 3 * n:]
			point_step(ins, c, p, {base, base[n:], base[2 * n:]}, n)
			continue
		}
		o := dists[int(ins.slot) * n:]
		result = o
		a := dists[int(code[ins.a].slot) * n:]
		b := dists[int(code[ins.b].slot) * n:]
		switch ins.op {
		case .Input, .Rigid, .Move, .Reflect, .Scale, .Mirror, .Extrude_Point, .Revolve_Point, .Twist_Point:
		case .Box:
			distance_loop(box_field, c, 4, p, o, n)
		case .Sphere:
			distance_loop(sphere_field, c, 1, p, o, n)
		case .Ellipsoid:
			distance_loop(ellipsoid_field, c, 5, p, o, n)
		case .Cylinder:
			distance_loop(cylinder_field, c, 3, p, o, n)
		case .Cone:
			distance_loop(cone_field, c, 8, p, o, n)
		case .Capsule:
			distance_loop(capsule_field, c, 8, p, o, n)
		case .Torus:
			distance_loop(torus_field, c, 2, p, o, n)
		case .Prism:
			distance_loop(prism_field, c, 5, p, o, n)
		case .Wedge:
			distance_loop(wedge_field, c, 6, p, o, n)
		case .Plane:
			distance_loop(plane_field, c, 4, p, o, n)
		case .Rect2:
			distance_loop(rect_field, c, 3, p, o, n)
		case .Circle2:
			distance_loop(circle_field, c, 1, p, o, n)
		case .Slot2:
			distance_loop(slot_field, c, 3, p, o, n)
		case .Star2:
			distance_loop(star_field, c, 8, p, o, n)
		case .Side:
			distance_loop(side_field, c, 3, p, o, n)
		case .Polygon2:
			for i in 0 ..< n {
				o[i] = polygon_field(c, p.x[i], p.y[i]).d
			}
		case .Face, .Slab:
			level, radius := face_level(c, ins.sub)
			b0, r0 := V(level), V(radius)
			axis := ins.sub & 3
			v := p.x if axis == 0 else (p.y if axis == 1 else p.z)
			if ins.op == .Slab {
				for i in 0 ..< n {
					o[i] = simd.abs(v[i]) - b0 - r0
				}
			} else if ins.sub & FACE_NEGATIVE != 0 {
				for i in 0 ..< n {
					o[i] = -v[i] - b0 - r0
				}
			} else {
				for i in 0 ..< n {
					o[i] = v[i] - b0 - r0
				}
			}
		case .Prism_Face:
			k := load_constants(c, 5)
			k[8] = V(f32(int(ins.sub) - PRISM_TURN))
			for i in 0 ..< n {
				o[i] = prism_face(&k, p.x[i], p.y[i], p.z[i]).d
			}
		case .Far:
			for i in 0 ..< n {
				o[i] = V(FAR)
			}
		case .Extrude_Cap:
			h := V(c[0])
			z := input.z
			if ins.b != 0 {
				z = points[(int(code[ins.b].slot) * 3 + 2) * n:]
			}
			for i in 0 ..< n {
				o[i], _, _, _, _ = corner2(a[i], simd.abs(z[i]) - h, V(0))
			}
		case .Union:
			if ins.sub == 0 {
				for i in 0 ..< n {
					o[i] = simd.min(a[i], b[i])
				}
			} else {
				k, i4k := V(c[0]), V(c[1])
				for i in 0 ..< n {
					o[i] = smooth_min(a[i], b[i], k, i4k)
				}
			}
		case .Subtract:
			if ins.sub == 0 {
				for i in 0 ..< n {
					o[i] = simd.max(a[i], -b[i])
				}
			} else {
				k, i4k := V(c[0]), V(c[1])
				for i in 0 ..< n {
					o[i] = -smooth_min(-a[i], b[i], k, i4k)
				}
			}
		case .Intersect:
			if ins.sub == 0 {
				for i in 0 ..< n {
					o[i] = simd.max(a[i], b[i])
				}
			} else {
				k, i4k := V(c[0]), V(c[1])
				for i in 0 ..< n {
					o[i] = -smooth_min(-a[i], -b[i], k, i4k)
				}
			}
		case .Offset:
			r := V(c[0])
			for i in 0 ..< n {
				o[i] = a[i] - r
			}
		case .Inner:
			t := V(c[0])
			for i in 0 ..< n {
				o[i] = -(a[i] + t)
			}
		case .Shell:
			t := V(c[0])
			for i in 0 ..< n {
				o[i] = simd.max(a[i], -(a[i] + t))
			}
		case .Rescale:
			s := V(c[0])
			for i in 0 ..< n {
				o[i] = a[i] * s
			}
		case .Negate:
			for i in 0 ..< n {
				o[i] = -a[i]
			}
		}
	}
	return result
}

@(private)
distance_base :: proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, points, dists: [^]V, n: int) -> [^]V {
	return distance_run(code, constants, input, points, dists, n)
}
