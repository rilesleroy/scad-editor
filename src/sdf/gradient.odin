package sdf

import "core:simd"

GRADIENT_STRIDE :: 5

@(private)
Gradient_Ptr :: struct {
	d:     [^]V,
	x:     [^]V,
	y:     [^]V,
	z:     [^]V,
	label: [^]VU,
}

@(private)
gradient_at :: #force_inline proc "contextless" (store: [^]V, index: u32, n: int) -> Gradient_Ptr {
	base := store[int(index) * GRADIENT_STRIDE * n:]
	return {base, base[n:], base[2 * n:], base[3 * n:], ([^]VU)(base[4 * n:])}
}

@(private)
point_at :: #force_inline proc "contextless" (store: [^]V, index: u32, n: int, input: Point_Ptr) -> Point_Ptr {
	if index == 0 {
		return input
	}
	base := store[int(index) * GRADIENT_STRIDE * n:]
	return {base, base[n:], base[2 * n:]}
}

@(private)
gradient_loop :: #force_inline proc "contextless" ($F: Field_Proc, c: [^]f32, count: int, p: Point_Ptr, o: Gradient_Ptr, n: int) {
	k := load_constants(c, count)
	label := VU(transmute(u32)c[-1] << 8)
	#no_bounds_check for i in 0 ..< n {
		f := F(&k, p.x[i], p.y[i], p.z[i])
		o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = f.d, f.x, f.y, f.z, f.face | label
	}
}

@(private)
pull_back :: #force_inline proc "contextless" (code: []Instruction, constants: [^]f32, store: [^]V, input: Point_Ptr, from: u32, g: Gradient_Ptr, n: int) {
	at := from
	#no_bounds_check for at != 0 {
		ins := code[at]
		c := constants[ins.c:]
		p := point_at(store, ins.a, n, input)
		#partial switch ins.op {
		case .Rigid:
			k := load_constants(c, 9)
			for i in 0 ..< n {
				x, y, z := g.x[i], g.y[i], g.z[i]
				g.x[i] = x * k[0] + y * k[3] + z * k[6]
				g.y[i] = x * k[1] + y * k[4] + z * k[7]
				g.z[i] = x * k[2] + y * k[5] + z * k[8]
			}
		case .Scale:
			s := V(c[0])
			for i in 0 ..< n {
				g.x[i], g.y[i], g.z[i] = g.x[i] * s, g.y[i] * s, g.z[i] * s
			}
		case .Mirror, .Reflect:
			nx, ny, nz := V(c[0]), V(c[1]), V(c[2])
			limit := V(0) if ins.op == .Mirror else V(FAR)
			for i in 0 ..< n {
				side := p.x[i] * nx + p.y[i] * ny + p.z[i] * nz
				x, y, z := g.x[i], g.y[i], g.z[i]
				d := simd.select(simd.lanes_lt(side, limit), V(2) * (x * nx + y * ny + z * nz), V(0))
				g.x[i], g.y[i], g.z[i] = x - d * nx, y - d * ny, z - d * nz
			}
		case .Extrude_Point:
			k := load_constants(c, 3)
			for i in 0 ..< n {
				px, py := p.x[i], p.y[i]
				s, co, inv, inside := extrude_frame(&k, p.z[i])
				x, y := g.x[i], g.y[i]
				ux, uy := px * co + py * s, py * co - px * s
				g.x[i] = inv * (co * x - s * y)
				g.y[i] = inv * (s * x + co * y)
				g.z[i] += inside * (k[0] * inv * (uy * x - ux * y) - k[2] * inv * inv * (ux * x + uy * y))
			}
		case .Twist_Point:
			t := V(c[0])
			for i in 0 ..< n {
				px, py := p.x[i], p.y[i]
				s, co := sin_cos(p.z[i] * t)
				x, y := g.x[i], g.y[i]
				ux, uy := px * co + py * s, py * co - px * s
				g.x[i] = co * x - s * y
				g.y[i] = s * x + co * y
				g.z[i] += t * (uy * x - ux * y)
			}
		case .Revolve_Point:
			for i in 0 ..< n {
				px, py := p.x[i], p.y[i]
				inv := safe_inverse(length2(px, py))
				c0, s0 := px * inv, py * inv
				x, y, z := g.x[i], g.y[i], g.z[i]
				g.x[i] = x * c0 - z * s0 * inv
				g.y[i] = x * s0 + z * c0 * inv
				g.z[i] = y
			}
		}
		at = ins.a
	}
}

@(private)
gradient_run :: #force_inline proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, store: [^]V, n: int) -> Gradient_Ptr {
	#no_bounds_check for at in 1 ..< len(code) {
		ins := code[at]
		c := constants[ins.c:]
		class := op_class[ins.op]
		if class == .Point {
			point_step(ins, c, point_at(store, ins.a, n, input), point_at(store, u32(at), n, input), n)
			continue
		}
		o := gradient_at(store, u32(at), n)
		if class == .Primitive {
			p := point_at(store, ins.a, n, input)
			#partial switch ins.op {
			case .Box:
				gradient_loop(box_field, c, 4, p, o, n)
			case .Sphere:
				gradient_loop(sphere_field, c, 1, p, o, n)
			case .Ellipsoid:
				gradient_loop(ellipsoid_field, c, 5, p, o, n)
			case .Cylinder:
				gradient_loop(cylinder_field, c, 3, p, o, n)
			case .Cone:
				gradient_loop(cone_field, c, 8, p, o, n)
			case .Capsule:
				gradient_loop(capsule_field, c, 8, p, o, n)
			case .Torus:
				gradient_loop(torus_field, c, 2, p, o, n)
			case .Prism:
				gradient_loop(prism_field, c, 5, p, o, n)
			case .Wedge:
				gradient_loop(wedge_field, c, 6, p, o, n)
			case .Plane:
				gradient_loop(plane_field, c, 4, p, o, n)
			case .Rect2:
				gradient_loop(rect_field, c, 3, p, o, n)
			case .Circle2:
				gradient_loop(circle_field, c, 1, p, o, n)
			case .Slot2:
				gradient_loop(slot_field, c, 3, p, o, n)
			case .Star2:
				gradient_loop(star_field, c, 8, p, o, n)
			case .Side:
				gradient_loop(side_field, c, 3, p, o, n)
			case .Polygon2:
				label := VU(transmute(u32)c[-1] << 8)
				for i in 0 ..< n {
					f := polygon_field(c, p.x[i], p.y[i])
					o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = f.d, f.x, f.y, V(0), f.face | label
				}
			case .Face, .Slab:
				level, radius := face_level(c, ins.sub)
				b0, r0 := V(level), V(radius)
				axis := ins.sub & 3
				label := VU(transmute(u32)c[-1] << 8 | (FACE_BASE + u32(ins.sub & 0x37)))
				v := p.x if axis == 0 else (p.y if axis == 1 else p.z)
				hand := V(-1) if ins.sub & FACE_NEGATIVE != 0 else V(1)
				both := ins.op == .Slab
				gx, gy, gz := V(1) if axis == 0 else V(0), V(1) if axis == 1 else V(0), V(1) if axis == 2 else V(0)
				for i in 0 ..< n {
					w := v[i]
					s := unit_sign(w) if both else hand
					o.d[i] = s * w - b0 - r0
					o.x[i], o.y[i], o.z[i] = s * gx, s * gy, s * gz
					o.label[i] = label + simd.select(simd.lanes_lt(s, V(0)) & VU(max(u32) if both else 0), VU(u32(FACE_NEGATIVE)), VU(0))
				}
			case .Prism_Face:
				k := load_constants(c, 5)
				k[8] = V(f32(int(ins.sub) - PRISM_TURN))
				label := VU(transmute(u32)c[-1] << 8)
				for i in 0 ..< n {
					f := prism_face(&k, p.x[i], p.y[i], p.z[i])
					o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = f.d, f.x, f.y, V(0), f.face | label
				}
			case .Far:
				for i in 0 ..< n {
					o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = V(FAR), V(0), V(0), V(1), VU(0)
				}
			}
			pull_back(code, constants, store, input, ins.a, o, n)
			continue
		}
		a := gradient_at(store, ins.a, n)
		if ins.op == .Extrude_Cap {
			h := V(c[0])
			p := point_at(store, ins.b, n, input)
			for i in 0 ..< n {
				z := p.z[i]
				d, _, gz, first, mixed := corner2(a.d[i], simd.abs(z) - h, V(0))
				o.d[i] = d
				o.x[i], o.y[i], o.z[i] = V(0), V(0), gz * unit_sign(z)
				o.label[i] = simd.select(first, a.label[i], (a.label[i] & VU(0x7fffff00)) | simd.select(simd.lanes_lt(z, V(0)), VU(CAP_BOTTOM), VU(CAP_TOP))) | mixed
			}
			pull_back(code, constants, store, input, ins.b, o, n)
			for i in 0 ..< n {
				_, w, _, _, _ := corner2(a.d[i], simd.abs(p.z[i]) - h, V(0))
				o.x[i] += w * a.x[i]
				o.y[i] += w * a.y[i]
				o.z[i] += w * a.z[i]
			}
			continue
		}
		b := gradient_at(store, ins.b, n)
		#partial switch ins.op {
		case .Union, .Subtract, .Intersect:
			fa := V(-1) if ins.op != .Union else V(1)
			fb := V(-1) if ins.op == .Intersect else V(1)
			if ins.sub == 0 {
				for i in 0 ..< n {
					da, db := a.d[i] * fa, b.d[i] * fb
					m := simd.lanes_le(da, db)
					o.d[i] = fa * simd.min(da, db)
					ga, gb := V(1), fa * fb
					o.x[i] = simd.select(m, ga * a.x[i], gb * b.x[i])
					o.y[i] = simd.select(m, ga * a.y[i], gb * b.y[i])
					o.z[i] = simd.select(m, ga * a.z[i], gb * b.z[i])
					o.label[i] = simd.select(m, a.label[i], b.label[i])
				}
			} else {
				k, i4k := V(c[0]), V(c[1])
				for i in 0 ..< n {
					da, db := a.d[i] * fa, b.d[i] * fb
					m := simd.lanes_le(da, db)
					h := positive(k - simd.abs(da - db))
					o.d[i] = fa * (simd.min(da, db) - h * h * i4k)
					w := V(2) * h * i4k
					ga := simd.select(m, V(1) - w, w)
					gb := (V(1) - ga) * fa * fb
					o.x[i] = ga * a.x[i] + gb * b.x[i]
					o.y[i] = ga * a.y[i] + gb * b.y[i]
					o.z[i] = ga * a.z[i] + gb * b.z[i]
					o.label[i] = simd.select(m, a.label[i], b.label[i])
				}
			}
		case .Offset:
			r := V(c[0])
			for i in 0 ..< n {
				o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = a.d[i] - r, a.x[i], a.y[i], a.z[i], a.label[i] & VU(~BLENDED)
			}
		case .Negate, .Inner:
			t := V(c[0]) if ins.op == .Inner else V(0)
			for i in 0 ..< n {
				o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = -(a.d[i] + t), -a.x[i], -a.y[i], -a.z[i], a.label[i]
			}
		case .Shell:
			t := V(c[0])
			for i in 0 ..< n {
				d := a.d[i]
				outer := simd.lanes_ge(d, -(d + t))
				s := simd.select(outer, V(1), V(-1))
				o.d[i] = simd.max(d, -(d + t))
				o.x[i], o.y[i], o.z[i], o.label[i] = s * a.x[i], s * a.y[i], s * a.z[i], a.label[i]
			}
		case .Rescale:
			s := V(c[0])
			for i in 0 ..< n {
				o.d[i], o.x[i], o.y[i], o.z[i], o.label[i] = a.d[i] * s, a.x[i] * s, a.y[i] * s, a.z[i] * s, a.label[i]
			}
		}
	}
	return gradient_at(store, u32(len(code) - 1), n)
}

@(private)
Gradient_Proc :: #type proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, store: [^]V, n: int) -> Gradient_Ptr

@(private)
gradient_base :: proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, store: [^]V, n: int) -> Gradient_Ptr {
	return gradient_run(code, constants, input, store, n)
}
