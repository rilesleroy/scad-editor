package sdf

import "core:simd"

@(private)
Field :: struct {
	d:    V,
	x:    V,
	y:    V,
	z:    V,
	face: VU,
}

BLENDED :: u32(1 << 31)
BLEND_EXCESS :: f32(1.0001)

@(private)
blended :: #force_inline proc "contextless" (m: VU) -> VU {
	return simd.select(m, VU(BLENDED), VU(0))
}

@(private)
Constants :: [12]V

@(private)
Field_Proc :: #type proc "contextless" (k: ^Constants, x, y, z: V) -> Field

@(private)
face_if :: #force_inline proc "contextless" (m: VU, face: u32, other: VU) -> VU {
	return simd.select(m, VU(face), other)
}

@(private)
corner2 :: #force_inline proc "contextless" (qx, qy, r: V) -> (d, gx, gy: V, first, mixed: VU) {
	mx, my := positive(qx), positive(qy)
	l := length2(mx, my)
	m := simd.max(qx, qy)
	d = l + simd.min(m, V(0)) - r
	first = simd.lanes_ge(qx, qy)
	inv := safe_inverse(l)
	outside := simd.lanes_gt(m, V(0))
	gx = simd.select(outside, mx * inv, simd.select(first, V(1), V(0)))
	gy = simd.select(outside, my * inv, simd.select(first, V(0), V(1)))
	mixed = blended(simd.lanes_gt(l, positive(m) * V(BLEND_EXCESS)) & simd.lanes_eq(r, V(0)))
	return
}

@(private)
box_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	qx, qy, qz := simd.abs(x) - k[0], simd.abs(y) - k[1], simd.abs(z) - k[2]
	mx, my, mz := positive(qx), positive(qy), positive(qz)
	l := length3(mx, my, mz)
	m := simd.max(qx, simd.max(qy, qz))
	f.d = l + simd.min(m, V(0)) - k[3]
	inv := safe_inverse(l)
	outside := simd.lanes_gt(m, V(0))
	is_x := simd.lanes_ge(qx, simd.max(qy, qz))
	is_y := simd.lanes_ge(qy, qz) & ~is_x
	is_z := ~(is_x | is_y)
	sx, sy, sz := unit_sign(x), unit_sign(y), unit_sign(z)
	f.x = sx * simd.select(outside, mx * inv, simd.select(is_x, V(1), V(0)))
	f.y = sy * simd.select(outside, my * inv, simd.select(is_y, V(1), V(0)))
	f.z = sz * simd.select(outside, mz * inv, simd.select(is_z, V(1), V(0)))
	side := simd.select(is_x, sx, simd.select(is_y, sy, sz))
	id := simd.select(is_x, VU(1), simd.select(is_y, VU(2), VU(3)))
	id += simd.select(simd.lanes_lt(side, V(0)), VU(3), VU(0))
	f.face = simd.select(simd.lanes_gt(k[3], V(0)), VU(0), id | blended(simd.lanes_gt(l, positive(m) * V(BLEND_EXCESS))))
	return
}

@(private)
sphere_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	l := length3(x, y, z)
	inv := safe_inverse(l)
	f.d = l - k[0]
	f.x, f.y, f.z = x * inv, y * inv, simd.select(simd.lanes_eq(inv, V(0)), V(1), z * inv)
	return
}

@(private)
ellipsoid_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	ax, ay, az := x * k[0], y * k[1], z * k[2]
	bx, by, bz := ax * k[0], ay * k[1], az * k[2]
	k0 := length3(ax, ay, az)
	k1 := length3(bx, by, bz)
	i1 := safe_inverse(k1)
	i0 := safe_inverse(k0)
	level := k0 - V(1)
	outside := simd.lanes_gt(level, V(0))
	raw := level * k0 * i1
	f.d = simd.select(outside, raw, level * k[3])
	u := (V(2) * k0 - V(1)) * i1 * i0
	w := raw * i1 * i1
	v := k[3] * i0
	centre := simd.lanes_eq(i0, V(0))
	f.x = simd.select(outside, u * bx - w * bx * k[0] * k[0], v * bx)
	f.y = simd.select(outside, u * by - w * by * k[1] * k[1], v * by)
	f.z = simd.select(outside, u * bz - w * bz * k[2] * k[2], simd.select(centre, V(1), v * bz))
	return
}

@(private)
cylinder_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	l := length2(x, y)
	inv := safe_inverse(l)
	d, gr, gz, side, mixed := corner2(l - k[0], simd.abs(z) - k[1], k[2])
	f.d = d
	f.x, f.y, f.z = gr * x * inv, gr * y * inv, gz * unit_sign(z)
	cap := simd.select(simd.lanes_lt(z, V(0)), VU(3), VU(2))
	f.face = simd.select(simd.lanes_gt(k[2], V(0)) | side, simd.select(simd.lanes_gt(k[2], V(0)), VU(0), VU(1)), cap) | mixed
	return
}

@(private)
cone_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	q := length2(x, y)
	inv := safe_inverse(q)
	r1, r2, h, kx, ky, ikk, nr, nz := k[0], k[1], k[2], k[3], k[4], k[5], k[6], k[7]
	cap_r := simd.select(simd.lanes_lt(z, V(0)), r1, r2)
	cax := q - simd.min(q, cap_r)
	cay := simd.abs(z) - h
	t := ((r2 - q) * kx + (h - z) * ky) * ikk
	s := saturate(t)
	cbx := q - r2 + kx * s
	cby := z - h + ky * s
	da := cax * cax + cay * cay
	db := cbx * cbx + cby * cby
	inside := simd.lanes_lt(cbx, V(0)) & simd.lanes_lt(cay, V(0))
	sign := simd.select(inside, V(-1), V(1))
	slope := simd.lanes_lt(db, da)
	l := simd.sqrt(simd.min(da, db))
	f.d = sign * l
	il := safe_inverse(l) * sign
	up := unit_sign(z)
	flat := simd.lanes_eq(cax, V(0))
	free := simd.lanes_eq(s, t)
	ar := simd.select(flat, V(0), cax * il)
	az := simd.select(flat, up, up * cay * il)
	br := simd.select(free, nr, cbx * il)
	bz := simd.select(free, nz, cby * il)
	gr := simd.select(slope, br, ar)
	f.x, f.y, f.z = gr * x * inv, gr * y * inv, simd.select(slope, bz, az)
	f.face = simd.select(slope, VU(1), simd.select(simd.lanes_lt(z, V(0)), VU(3), VU(2))) | blended(~simd.select(slope, free, flat))
	return
}

@(private)
capsule_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	px, py, pz := x - k[0], y - k[1], z - k[2]
	h := saturate((px * k[3] + py * k[4] + pz * k[5]) * k[6])
	vx, vy, vz := px - k[3] * h, py - k[4] * h, pz - k[5] * h
	l := length3(vx, vy, vz)
	inv := safe_inverse(l)
	f.d = l - k[7]
	f.x, f.y, f.z = vx * inv, vy * inv, simd.select(simd.lanes_eq(inv, V(0)), V(1), vz * inv)
	return
}

@(private)
torus_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	q := length2(x, y)
	inv := safe_inverse(q)
	u := q - k[0]
	l := length2(u, z)
	il := safe_inverse(l)
	f.d = l - k[1]
	gr := u * il
	f.x, f.y, f.z = gr * x * inv, gr * y * inv, z * il
	return
}

@(private)
fold_sector :: #force_inline proc "contextless" (x, y, sector, inverse: V) -> (along, across, s, c, turn: V) {
	turn = simd.nearest(arc_tan2(x, y) * inverse)
	s, c = sin_cos(turn * sector)
	along = x * s + y * c
	across = x * c - y * s
	return
}

@(private)
prism_face :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	s, c := sin_cos(k[8] * k[3])
	f.d = x * s + y * c - k[0]
	f.x, f.y = s, c
	f.face = cast(VU)(k[8] + V(100))
	return
}

@(private)
prism_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	along, across, s, c, turn := fold_sector(x, y, k[3], k[4])
	u := along - k[0]
	v := across - simd.min(simd.max(across, -k[2]), k[2])
	outside := simd.lanes_gt(u, V(0))
	free := simd.lanes_eq(v, V(0))
	l := simd.select(free, simd.abs(u), length2(u, v))
	side := simd.select(outside, l, -l)
	il := safe_inverse(l) * unit_sign(u)
	ga := simd.select(free, V(1), u * il)
	gc := simd.select(free, V(0), v * il)
	d, gr, gz, first, mixed := corner2(side, simd.abs(z) - k[1], V(0))
	f.d = d
	f.x = gr * (ga * s + gc * c)
	f.y = gr * (ga * c - gc * s)
	f.z = gz * unit_sign(z)
	f.face = simd.select(first, cast(VU)(turn + V(100)), simd.select(simd.lanes_lt(z, V(0)), VU(2), VU(1))) | mixed | (blended(~free) & simd.select(first, VU(max(u32)), VU(0)))
	return
}

@(private)
wedge_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	hx, hy, hz := k[0], k[1], k[2]
	ax := x - simd.min(simd.max(x, -hx), hx)
	az := z + hz
	bx := x + hx
	bz := z - simd.min(simd.max(z, -hz), hz)
	t := ((hx - x) * V(2) * hx + (z + hz) * V(2) * hz) * k[3]
	s := saturate(t)
	cx := x - hx + V(2) * hx * s
	cz := z + hz - V(2) * hz * s
	da, db, dc := ax * ax + az * az, bx * bx + bz * bz, cx * cx + cz * cz
	inside := simd.lanes_gt(az, V(0)) & simd.lanes_gt(bx, V(0)) & simd.lanes_lt(x * hz + z * hx, V(0))
	sign := simd.select(inside, V(-1), V(1))
	is_c := simd.lanes_le(dc, simd.min(da, db))
	is_a := simd.lanes_le(da, db) & ~is_c
	best := simd.min(dc, simd.min(da, db))
	l := simd.sqrt(best)
	il := safe_inverse(l) * sign
	free_a := simd.lanes_eq(ax, V(0))
	free_b := simd.lanes_eq(bz, V(0))
	free_c := simd.lanes_eq(s, t)
	gx := simd.select(is_c, simd.select(free_c, k[4], cx * il), simd.select(is_a, simd.select(free_a, V(0), ax * il), simd.select(free_b, V(-1), bx * il)))
	gz := simd.select(is_c, simd.select(free_c, k[5], cz * il), simd.select(is_a, simd.select(free_a, V(-1), az * il), simd.select(free_b, V(0), bz * il)))
	d, gr, gy, first, mixed := corner2(sign * l, simd.abs(y) - hy, V(0))
	f.d = d
	f.x, f.y, f.z = gr * gx, gy * unit_sign(y), gr * gz
	side := simd.select(is_c, VU(1), simd.select(is_a, VU(2), VU(3)))
	free := simd.select(is_c, free_c, simd.select(is_a, free_a, free_b))
	f.face = simd.select(first, side | blended(~free), simd.select(simd.lanes_lt(y, V(0)), VU(5), VU(4))) | mixed
	return
}

@(private)
plane_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	f.d = x * k[0] + y * k[1] + z * k[2] - k[3]
	f.x, f.y, f.z = k[0], k[1], k[2]
	return
}

@(private)
rect_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	d, gx, gy, first, mixed := corner2(simd.abs(x) - k[0], simd.abs(y) - k[1], k[2])
	f.d = d
	f.x, f.y = gx * unit_sign(x), gy * unit_sign(y)
	id := simd.select(first, simd.select(simd.lanes_lt(x, V(0)), VU(4), VU(1)), simd.select(simd.lanes_lt(y, V(0)), VU(5), VU(2)))
	f.face = simd.select(simd.lanes_gt(k[2], V(0)), VU(0), id) | mixed
	return
}

@(private)
circle_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	l := length2(x, y)
	inv := safe_inverse(l)
	f.d = l - k[0]
	f.x, f.y = x * inv, y * inv
	return
}

@(private)
side_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	l := length2(x, y)
	inv := safe_inverse(l)
	f.d = l - k[0] - k[2]
	f.x, f.y = x * inv, y * inv
	f.face = simd.select(simd.lanes_gt(k[2], V(0)), VU(0), VU(1))
	return
}

@(private)
slot_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	ux := x - simd.min(simd.max(x, -k[0]), k[0])
	uy := y - simd.min(simd.max(y, -k[1]), k[1])
	l := length2(ux, uy)
	inv := safe_inverse(l)
	f.d = l - k[2]
	f.x, f.y = ux * inv, uy * inv
	return
}

@(private)
star_field :: #force_inline proc "contextless" (k: ^Constants, x, y, z: V) -> (f: Field) {
	along, across, s, c, turn := fold_sector(x, y, k[0], k[1])
	hand := unit_sign(across)
	a := simd.abs(across)
	ux := along - k[2]
	t := (ux * k[3] + a * k[4]) * k[5]
	h := saturate(t)
	vx := ux - k[3] * h
	vy := a - k[4] * h
	inside := simd.lanes_gt(k[3] * a - k[4] * ux, V(0))
	sign := simd.select(inside, V(-1), V(1))
	l := length2(vx, vy)
	il := safe_inverse(l) * sign
	free := simd.lanes_eq(h, t)
	ga := simd.select(free, k[6], vx * il)
	gc := simd.select(free, k[7], vy * il) * hand
	f.d = sign * l
	f.x = ga * s + gc * c
	f.y = ga * c - gc * s
	f.face = cast(VU)(V(100) + V(2) * turn + simd.select(simd.lanes_lt(hand, V(0)), V(1), V(0)))
	return
}

@(private)
polygon_field :: #force_inline proc "contextless" (p: [^]f32, x, y: V) -> (f: Field) {
	count := int(p[0])
	best := V(max(f32))
	flips := VU(0)
	bx, by := V(0), V(0)
	id := VU(0)
	free := VU(0)
	e := p[2:]
	#no_bounds_check for i in 0 ..< count {
		wx, wy := x - V(e[0]), y - V(e[1])
		ex, ey := V(e[2]), V(e[3])
		t := (wx * ex + wy * ey) * V(e[4])
		h := saturate(t)
		vx, vy := wx - ex * h, wy - ey * h
		d := vx * vx + vy * vy
		nearer := simd.lanes_lt(d, best)
		best = simd.min(best, d)
		free_here := simd.lanes_eq(h, t)
		free = simd.select(nearer, free_here, free)
		bx = simd.select(nearer, simd.select(free_here, V(e[5]), vx), bx)
		by = simd.select(nearer, simd.select(free_here, V(e[6]), vy), by)
		id = simd.select(nearer, VU(u32(i) + 1), id)
		c0 := simd.lanes_ge(y, V(e[1]))
		c1 := simd.lanes_lt(y, V(e[7]))
		c2 := simd.lanes_gt(ex * wy, ey * wx)
		flips ~= (c0 & c1 & c2) | ~(c0 | c1 | c2)
		e = e[EDGE_STRIDE:]
	}
	l := simd.sqrt(best)
	inside := simd.lanes_ne(flips, VU(0))
	sign := simd.select(inside, V(-1), V(1))
	il := safe_inverse(l) * sign
	f.d = sign * l - V(p[1])
	f.x = simd.select(free, bx, bx * il)
	f.y = simd.select(free, by, by * il)
	f.face = (id & VU(63)) | blended(~free & simd.lanes_eq(V(p[1]), V(0)))
	return
}

@(private)
load_constants :: #force_inline proc "contextless" (p: [^]f32, count: int) -> (k: Constants) {
	#no_bounds_check for i in 0 ..< count {
		k[i] = V(p[i])
	}
	return
}

Face_Source :: enum u8 {
	Box,
	Cylinder,
	Rect,
	Cap,
}

PRISM_TURN :: 64
FACE_NEGATIVE :: u8(4)
FACE_BOTH :: u8(8)

@(private)
face_code :: #force_inline proc "contextless" (source: Face_Source, axis: u8, negative: bool) -> u8 {
	return axis | (FACE_NEGATIVE if negative else 0) | u8(source) << 4
}

@(private)
face_level :: #force_inline proc "contextless" (p: [^]f32, sub: u8) -> (b, r: f32) {
	switch Face_Source(sub >> 4) {
	case .Box:
		return p[sub & 3], p[3]
	case .Cylinder:
		return p[1], p[2]
	case .Rect:
		return p[sub & 3], p[2]
	case .Cap:
		return p[0], 0
	}
	return 0, 0
}

@(private)
CAP_TOP :: u32(254)
@(private)
CAP_BOTTOM :: u32(255)
@(private)
FACE_BASE :: u32(192)
