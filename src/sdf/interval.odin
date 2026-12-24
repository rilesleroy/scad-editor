package sdf

import "core:simd"

INTERVAL_STRIDE :: 6

@(private)
Box_Batch :: struct {
	cx: V,
	cy: V,
	cz: V,
	ex: V,
	ey: V,
	ez: V,
}

@(private)
interval_near_far :: #force_inline proc "contextless" (c, e: V) -> (near, far: V) {
	a := simd.abs(c)
	return positive(a - e), a + e
}

@(private)
interval_mul :: #force_inline proc "contextless" (alo, ahi, blo, bhi: V) -> (lo, hi: V) {
	p, q, r, s := alo * blo, alo * bhi, ahi * blo, ahi * bhi
	return simd.min(simd.min(p, q), simd.min(r, s)), simd.max(simd.max(p, q), simd.max(r, s))
}

@(private)
interval_lipschitz :: #force_inline proc "contextless" ($F: Field_Proc, c: [^]f32, count: int, p: ^Box_Batch) -> (lo, hi: V) {
	k := load_constants(c, count)
	d := F(&k, p.cx, p.cy, p.cz).d
	r := length3(p.ex, p.ey, p.ez)
	return d - r, d + r
}

@(private)
interval_lipschitz2 :: #force_inline proc "contextless" ($F: Field_Proc, c: [^]f32, count: int, p: ^Box_Batch) -> (lo, hi: V) {
	k := load_constants(c, count)
	d := F(&k, p.cx, p.cy, p.cz).d
	r := length2(p.ex, p.ey)
	return d - r, d + r
}

@(private)
box_level :: #force_inline proc "contextless" (qx, qy, qz, r: V) -> V {
	return length3(positive(qx), positive(qy), positive(qz)) + simd.min(simd.max(qx, simd.max(qy, qz)), V(0)) - r
}

@(private)
corner_level :: #force_inline proc "contextless" (qx, qy, r: V) -> V {
	return length2(positive(qx), positive(qy)) + simd.min(simd.max(qx, qy), V(0)) - r
}

@(private)
interval_rotate :: #force_inline proc "contextless" (b: ^Box_Batch, angle, spread: V) -> (cx, cy, ex, ey: V) {
	s, c := sin_cos(angle)
	cx, cy = b.cx * c + b.cy * s, b.cy * c - b.cx * s
	as, ac := simd.abs(s), simd.abs(c)
	reach := length2(simd.abs(b.cx) + b.ex, simd.abs(b.cy) + b.ey) * spread
	ex, ey = b.ex * ac + b.ey * as + reach, b.ey * ac + b.ex * as + reach
	return
}

@(private)
interval_run :: #force_inline proc "contextless" (code: []Instruction, constants: [^]f32, region: ^Box_Batch, store: [^]V) {
	(^Box_Batch)(store)^ = region^
	#no_bounds_check for at in 1 ..< len(code) {
		ins := code[at]
		c := constants[ins.c:]
		out := store[at * INTERVAL_STRIDE:]
		a := store[int(ins.a) * INTERVAL_STRIDE:]
		b := store[int(ins.b) * INTERVAL_STRIDE:]
		p := (^Box_Batch)(a)
		q := (^Box_Batch)(out)
		lo, hi: V
		switch ins.op {
		case .Input:
			continue
		case .Rigid:
			k := load_constants(c, 12)
			q.cx, q.cy, q.cz = rigid_apply(&k, p.cx, p.cy, p.cz)
			q.ex = p.ex * simd.abs(k[0]) + p.ey * simd.abs(k[1]) + p.ez * simd.abs(k[2])
			q.ey = p.ex * simd.abs(k[3]) + p.ey * simd.abs(k[4]) + p.ez * simd.abs(k[5])
			q.ez = p.ex * simd.abs(k[6]) + p.ey * simd.abs(k[7]) + p.ez * simd.abs(k[8])
			continue
		case .Move:
			q^ = p^
			q.cx += V(c[0])
			q.cy += V(c[1])
			q.cz += V(c[2])
			continue
		case .Scale:
			s := V(c[0])
			m := simd.abs(s)
			q^ = {p.cx * s, p.cy * s, p.cz * s, p.ex * m, p.ey * m, p.ez * m}
			continue
		case .Mirror, .Reflect:
			nx, ny, nz := V(c[0]), V(c[1]), V(c[2])
			ax, ay, az := simd.abs(nx), simd.abs(ny), simd.abs(nz)
			d := p.cx * nx + p.cy * ny + p.cz * nz
			e := p.ex * ax + p.ey * ay + p.ez * az
			flipped := simd.lanes_lt(d + e, V(0)) if ins.op == .Mirror else VU(max(u32))
			kept := simd.lanes_ge(d - e, V(0)) if ins.op == .Mirror else VU(0)
			rx, ry, rz := p.cx - V(2) * d * nx, p.cy - V(2) * d * ny, p.cz - V(2) * d * nz
			fx := simd.abs(V(1) - V(2) * nx * nx) * p.ex + V(2) * ax * ay * p.ey + V(2) * ax * az * p.ez
			fy := simd.abs(V(1) - V(2) * ny * ny) * p.ey + V(2) * ay * ax * p.ex + V(2) * ay * az * p.ez
			fz := simd.abs(V(1) - V(2) * nz * nz) * p.ez + V(2) * az * ax * p.ex + V(2) * az * ay * p.ey
			lx, hx := simd.min(p.cx - p.ex, rx - fx), simd.max(p.cx + p.ex, rx + fx)
			ly, hy := simd.min(p.cy - p.ey, ry - fy), simd.max(p.cy + p.ey, ry + fy)
			lz, hz := simd.min(p.cz - p.ez, rz - fz), simd.max(p.cz + p.ez, rz + fz)
			half := V(0.5)
			q.cx = simd.select(flipped, rx, simd.select(kept, p.cx, (lx + hx) * half))
			q.cy = simd.select(flipped, ry, simd.select(kept, p.cy, (ly + hy) * half))
			q.cz = simd.select(flipped, rz, simd.select(kept, p.cz, (lz + hz) * half))
			q.ex = simd.select(flipped, fx, simd.select(kept, p.ex, (hx - lx) * half))
			q.ey = simd.select(flipped, fy, simd.select(kept, p.ey, (hy - ly) * half))
			q.ez = simd.select(flipped, fz, simd.select(kept, p.ez, (hz - lz) * half))
			continue
		case .Extrude_Point:
			tw, h, slope := V(c[0]), V(c[1]), V(c[2])
			z0 := simd.min(simd.max(p.cz - p.ez, -h), h) + h
			z1 := simd.min(simd.max(p.cz + p.ez, -h), h) + h
			mid, half := (z0 + z1) * V(0.5), (z1 - z0) * V(0.5)
			cx, cy, ex, ey := interval_rotate(p, mid * tw, half * simd.abs(tw))
			s0 := V(1) / simd.max(V(1) + slope * z0, V(1e-3))
			s1 := V(1) / simd.max(V(1) + slope * z1, V(1e-3))
			slo, shi := simd.min(s0, s1), simd.max(s0, s1)
			xl, xh := interval_mul(cx - ex, cx + ex, slo, shi)
			yl, yh := interval_mul(cy - ey, cy + ey, slo, shi)
			q^ = {(xl + xh) * V(0.5), (yl + yh) * V(0.5), p.cz, (xh - xl) * V(0.5), (yh - yl) * V(0.5), p.ez}
			continue
		case .Twist_Point:
			tw := V(c[0])
			cx, cy, ex, ey := interval_rotate(p, p.cz * tw, p.ez * simd.abs(tw))
			q^ = {cx, cy, p.cz, ex, ey, p.ez}
			continue
		case .Revolve_Point:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			l0, l1 := length2(xn, yn), length2(xf, yf)
			q^ = {(l0 + l1) * V(0.5) - V(c[0]), p.cz, V(0), (l1 - l0) * V(0.5), p.ez, V(3.1415928)}
			continue
		case .Box:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			zn, zf := interval_near_far(p.cz, p.ez)
			bx, by, bz, r := V(c[0]), V(c[1]), V(c[2]), V(c[3])
			l0, l1 := interval_lipschitz(box_field, c, 4, p)
			lo = simd.max(l0, box_level(xn - bx, yn - by, zn - bz, r))
			hi = simd.min(l1, box_level(xf - bx, yf - by, zf - bz, r))
		case .Sphere:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			zn, zf := interval_near_far(p.cz, p.ez)
			lo, hi = length3(xn, yn, zn) - V(c[0]), length3(xf, yf, zf) - V(c[0])
		case .Ellipsoid:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			zn, zf := interval_near_far(p.cz, p.ez)
			ix, iy, iz := V(c[0]), V(c[1]), V(c[2])
			a0, a1 := length3(xn * ix, yn * iy, zn * iz), length3(xf * ix, yf * iy, zf * iz)
			b0 := length3(xn * ix * ix, yn * iy * iy, zn * iz * iz)
			b1 := length3(xf * ix * ix, yf * iy * iy, zf * iz * iz)
			r0 := simd.select(simd.lanes_lt(a0, V(1)), V(c[3]), simd.max(V(c[3]), a0 * safe_inverse(b1)))
			r1 := simd.min(V(c[4]), a1 / simd.max(b0, V(1e-20)))
			lo, hi = interval_mul(a0 - V(1), a1 - V(1), r0, r1)
		case .Cylinder:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			zn, zf := interval_near_far(p.cz, p.ez)
			r, h, e := V(c[0]), V(c[1]), V(c[2])
			lo = corner_level(length2(xn, yn) - r, zn - h, e)
			hi = corner_level(length2(xf, yf) - r, zf - h, e)
		case .Cone:
			lo, hi = interval_lipschitz(cone_field, c, 8, p)
		case .Capsule:
			lo, hi = interval_lipschitz(capsule_field, c, 8, p)
		case .Torus:
			lo, hi = interval_lipschitz(torus_field, c, 2, p)
		case .Prism:
			l0, l1 := interval_lipschitz(prism_field, c, 5, p)
			zn, zf := interval_near_far(p.cz, p.ez)
			lo, hi = simd.max(l0, zn - V(c[1])), l1
			_ = zf
		case .Wedge:
			lo, hi = interval_lipschitz(wedge_field, c, 6, p)
		case .Plane:
			nx, ny, nz := V(c[0]), V(c[1]), V(c[2])
			d := p.cx * nx + p.cy * ny + p.cz * nz - V(c[3])
			e := p.ex * simd.abs(nx) + p.ey * simd.abs(ny) + p.ez * simd.abs(nz)
			lo, hi = d - e, d + e
		case .Rect2:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			bx, by, r := V(c[0]), V(c[1]), V(c[2])
			lo = corner_level(xn - bx, yn - by, r)
			hi = corner_level(xf - bx, yf - by, r)
		case .Circle2, .Side:
			xn, xf := interval_near_far(p.cx, p.ex)
			yn, yf := interval_near_far(p.cy, p.ey)
			r := V(c[0]) if ins.op == .Circle2 else V(c[0] + c[2])
			lo, hi = length2(xn, yn) - r, length2(xf, yf) - r
		case .Slot2:
			lo, hi = interval_lipschitz2(slot_field, c, 3, p)
		case .Star2:
			lo, hi = interval_lipschitz2(star_field, c, 8, p)
		case .Polygon2:
			d := polygon_field(c, p.cx, p.cy).d
			r := length2(p.ex, p.ey)
			lo, hi = d - r, d + r
		case .Face, .Slab:
			level, radius := face_level(c, ins.sub)
			base := V(level + radius)
			axis := ins.sub & 3
			m := p.cx if axis == 0 else (p.cy if axis == 1 else p.cz)
			e := p.ex if axis == 0 else (p.ey if axis == 1 else p.ez)
			if ins.op == .Slab {
				n0, n1 := interval_near_far(m, e)
				lo, hi = n0 - base, n1 - base
			} else {
				if ins.sub & FACE_NEGATIVE != 0 {
					m = -m
				}
				lo, hi = m - e - base, m + e - base
			}
		case .Prism_Face:
			k := load_constants(c, 5)
			k[8] = V(f32(int(ins.sub) - PRISM_TURN))
			f := prism_face(&k, p.cx, p.cy, p.cz)
			e := simd.abs(f.x) * p.ex + simd.abs(f.y) * p.ey
			lo, hi = f.d - e, f.d + e
		case .Far:
			lo, hi = V(FAR), V(FAR)
		case .Extrude_Cap:
			z := (^Box_Batch)(b)
			zn, zf := interval_near_far(z.cz, z.ez)
			h := V(c[0])
			lo = corner_level(a[0], zn - h, V(0))
			hi = corner_level(a[1], zf - h, V(0))
		case .Union:
			if ins.sub == 0 {
				lo, hi = simd.min(a[0], b[0]), simd.min(a[1], b[1])
			} else {
				k, i4k := V(c[0]), V(c[1])
				lo, hi = smooth_min(a[0], b[0], k, i4k), smooth_min(a[1], b[1], k, i4k)
			}
		case .Subtract:
			if ins.sub == 0 {
				lo, hi = simd.max(a[0], -b[1]), simd.max(a[1], -b[0])
			} else {
				k, i4k := V(c[0]), V(c[1])
				lo, hi = -smooth_min(-a[0], b[1], k, i4k), -smooth_min(-a[1], b[0], k, i4k)
			}
		case .Intersect:
			if ins.sub == 0 {
				lo, hi = simd.max(a[0], b[0]), simd.max(a[1], b[1])
			} else {
				k, i4k := V(c[0]), V(c[1])
				lo, hi = -smooth_min(-a[0], -b[0], k, i4k), -smooth_min(-a[1], -b[1], k, i4k)
			}
		case .Offset:
			lo, hi = a[0] - V(c[0]), a[1] - V(c[0])
		case .Inner:
			lo, hi = -(a[1] + V(c[0])), -(a[0] + V(c[0]))
		case .Shell:
			t := V(c[0])
			f0, f1 := simd.max(a[0], -(a[0] + t)), simd.max(a[1], -(a[1] + t))
			half := t * V(0.5)
			crosses := simd.lanes_lt(a[0], -half) & simd.lanes_gt(a[1], -half)
			lo = simd.select(crosses, -half, simd.min(f0, f1))
			hi = simd.max(f0, f1)
		case .Rescale:
			lo, hi = a[0] * V(c[0]), a[1] * V(c[0])
		case .Negate:
			lo, hi = -a[1], -a[0]
		}
		out[0], out[1] = lo, hi
	}
}

@(private)
Interval_Proc :: #type proc "contextless" (code: []Instruction, constants: [^]f32, region: ^Box_Batch, store: [^]V)

@(private)
interval_base :: proc "contextless" (code: []Instruction, constants: [^]f32, region: ^Box_Batch, store: [^]V) {
	interval_run(code, constants, region, store)
}
