package shapes

import "core:math"
import "core:math/linalg"
import "z:core"

vert :: proc(m: ^core.Mesh, p, n: core.Vec3, material: core.Material_Id, node: u32) -> u32 {
	append(&m.vertices, core.Vertex{p, u32(material), linalg.normalize0(n), node})
	return u32(len(m.vertices) - 1)
}

quad :: proc(m: ^core.Mesh, a, b, c, d: u32) {
	append(&m.indices, a, b, c, a, c, d)
}

finish :: proc(m: ^core.Mesh) {
	m.bounds = core.EMPTY_AABB
	for v in m.vertices {
		core.aabb_add(&m.bounds, v.pos)
	}
}

append_mesh :: proc(m: ^core.Mesh, other: core.Mesh, xform: core.Mat4) {
	base := u32(len(m.vertices))
	for v in other.vertices {
		p := xform * core.Vec4{v.pos.x, v.pos.y, v.pos.z, 1}
		n := xform * core.Vec4{v.normal.x, v.normal.y, v.normal.z, 0}
		vert(m, p.xyz, n.xyz, core.Material_Id(v.material), v.node)
	}
	for i in other.indices {
		append(&m.indices, base + i)
	}
	finish(m)
}

round_box :: proc(half: core.Vec3, radius: f32, material: core.Material_Id, node: u32 = 1, seg := 8) -> (m: core.Mesh) {
	r := min(radius, half.x, half.y, half.z)
	core_half := half - r
	rows := 2 * (seg + 1)
	cols := 4 * (seg + 1)
	for row in 0 ..< rows {
		upper := row > seg
		step := row - (seg + 1) if upper else row
		lat := f32(step) / f32(seg) * math.PI * 0.5 + (0 if upper else -math.PI * 0.5)
		for col in 0 ..< cols {
			part := col / (seg + 1)
			lon := (f32(part) + f32(col % (seg + 1)) / f32(seg)) * math.PI * 0.5
			n := core.Vec3{math.cos(lat) * math.cos(lon), math.cos(lat) * math.sin(lon), math.sin(lat)}
			s := core.Vec3{1 if part == 0 || part == 3 else -1, 1 if part < 2 else -1, 1 if upper else -1}
			vert(&m, s * core_half + n * r, n, material, node)
		}
	}
	for row in 0 ..< rows - 1 {
		for col in 0 ..< cols {
			next := (col + 1) % cols
			quad(&m, u32(row * cols + col), u32(row * cols + next), u32((row + 1) * cols + next), u32((row + 1) * cols + col))
		}
	}
	first := vert(&m, {0, 0, -half.z}, {0, 0, -1}, material, node)
	last := vert(&m, {0, 0, half.z}, {0, 0, 1}, material, node)
	for col in 0 ..< cols {
		next := (col + 1) % cols
		append(&m.indices, first, u32(next), u32(col))
		append(&m.indices, last, u32((rows - 1) * cols + col), u32((rows - 1) * cols + next))
	}
	finish(&m)
	return
}

lathe :: proc(profile: []core.Vec2, material: core.Material_Id, node: u32 = 1, seg := 96) -> (m: core.Mesh) {
	n := len(profile)
	slope := make([]core.Vec2, n - 1, context.temp_allocator)
	for i in 0 ..< n - 1 {
		d := linalg.normalize0(profile[i + 1] - profile[i])
		slope[i] = {d.y, -d.x}
	}
	for i in 0 ..< n - 1 {
		a, b := profile[i], profile[i + 1]
		na, nb := slope[i], slope[i]
		if i > 0 && linalg.dot(slope[i - 1], slope[i]) > 0.8 {
			na = linalg.normalize0(slope[i - 1] + slope[i])
		}
		if i + 2 < n && linalg.dot(slope[i + 1], slope[i]) > 0.8 {
			nb = linalg.normalize0(slope[i + 1] + slope[i])
		}
		base := u32(len(m.vertices))
		for s in 0 ..= seg {
			t := f32(s % seg) / f32(seg) * math.TAU
			c, k := math.cos(t), math.sin(t)
			vert(&m, {a.x * c, a.x * k, a.y}, {na.x * c, na.x * k, na.y}, material, node)
			vert(&m, {b.x * c, b.x * k, b.y}, {nb.x * c, nb.x * k, nb.y}, material, node)
		}
		for s in 0 ..< u32(seg) {
			o := base + s * 2
			quad(&m, o, o + 2, o + 3, o + 1)
		}
	}
	finish(&m)
	return
}

cylinder :: proc(r, half, fillet: f32, material: core.Material_Id, node: u32 = 1, bore: f32 = 0) -> core.Mesh {
	profile: [dynamic]core.Vec2
	defer delete(profile)
	if bore > 0 {
		append(&profile, core.Vec2{bore, half}, core.Vec2{bore, -half})
	} else {
		append(&profile, core.Vec2{0, -half})
	}
	steps := 6
	for i in 0 ..= steps {
		t := f32(i) / f32(steps) * math.PI * 0.5
		append(&profile, core.Vec2{r - fillet + math.sin(t) * fillet, -half + fillet - math.cos(t) * fillet})
	}
	for i in 0 ..= steps {
		t := f32(i) / f32(steps) * math.PI * 0.5
		append(&profile, core.Vec2{r - fillet + math.cos(t) * fillet, half - fillet + math.sin(t) * fillet})
	}
	append(&profile, core.Vec2{bore, half})
	return lathe(profile[:], material, node)
}

capsule :: proc(length, r: f32, material: core.Material_Id, node: u32 = 1) -> core.Mesh {
	profile: [dynamic]core.Vec2
	defer delete(profile)
	for i in 0 ..= 16 {
		t := f32(i) / 16 * math.PI * 0.5
		append(&profile, core.Vec2{math.sin(t) * r, -length * 0.5 - math.cos(t) * r})
	}
	for i in 0 ..= 16 {
		t := f32(i) / 16 * math.PI * 0.5
		append(&profile, core.Vec2{math.cos(t) * r, length * 0.5 + math.sin(t) * r})
	}
	return lathe(profile[:], material, node)
}

torus :: proc(r1, r2: f32, material: core.Material_Id, node: u32 = 1) -> core.Mesh {
	profile: [33]core.Vec2
	for &p, i in profile {
		t := f32(i % 32) / 32 * math.TAU
		p = {r1 + math.cos(t) * r2, math.sin(t) * r2}
	}
	return lathe(profile[:], material, node)
}

gear :: proc(teeth: int, r_in, r_out, bore, half: f32, material: core.Material_Id, node: u32 = 1) -> (m: core.Mesh) {
	points: [dynamic]core.Vec2
	defer delete(points)
	for i in 0 ..< teeth {
		for k in 0 ..< 8 {
			t := (f32(i) + f32(k) / 8) / f32(teeth) * math.TAU
			r := r_in
			switch k {
			case 2, 5:
				r = (r_in + r_out) * 0.5
			case 3, 4:
				r = r_out
			}
			append(&points, core.Vec2{math.cos(t), math.sin(t)} * r)
		}
	}
	n := len(points)
	for i in 0 ..< n {
		a, b := points[i], points[(i + 1) % n]
		p, q := linalg.normalize(a) * bore, linalg.normalize(b) * bore
		d := linalg.normalize(b - a)
		side := core.Vec3{d.y, -d.x, 0}
		quad(&m, vert(&m, {a.x, a.y, -half}, side, material, node), vert(&m, {b.x, b.y, -half}, side, material, node), vert(&m, {b.x, b.y, half}, side, material, node), vert(&m, {a.x, a.y, half}, side, material, node))
		quad(&m, vert(&m, {q.x, q.y, -half}, {-q.x, -q.y, 0}, material, node), vert(&m, {p.x, p.y, -half}, {-p.x, -p.y, 0}, material, node), vert(&m, {p.x, p.y, half}, {-p.x, -p.y, 0}, material, node), vert(&m, {q.x, q.y, half}, {-q.x, -q.y, 0}, material, node))
		quad(&m, vert(&m, {p.x, p.y, half}, {0, 0, 1}, material, node), vert(&m, {a.x, a.y, half}, {0, 0, 1}, material, node), vert(&m, {b.x, b.y, half}, {0, 0, 1}, material, node), vert(&m, {q.x, q.y, half}, {0, 0, 1}, material, node))
		quad(&m, vert(&m, {q.x, q.y, -half}, {0, 0, -1}, material, node), vert(&m, {b.x, b.y, -half}, {0, 0, -1}, material, node), vert(&m, {a.x, a.y, -half}, {0, 0, -1}, material, node), vert(&m, {p.x, p.y, -half}, {0, 0, -1}, material, node))
	}
	finish(&m)
	return
}
