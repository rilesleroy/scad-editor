package lang_tests

import "core:math"
import "core:math/linalg"
import "z:core"

MAX_REGS :: 64

box2 :: proc(p: core.Vec2, hx, hy, r: f32) -> f32 {
	q := core.Vec2{abs(p.x) - hx + r, abs(p.y) - hy + r}
	return linalg.length(core.Vec2{max(q.x, 0), max(q.y, 0)}) + min(max(q.x, q.y), 0) - r
}

box3 :: proc(p, h: core.Vec3, r: f32) -> f32 {
	q := core.Vec3{abs(p.x), abs(p.y), abs(p.z)} - h + r
	return linalg.length(core.Vec3{max(q.x, 0), max(q.y, 0), max(q.z, 0)}) + min(max(q.x, q.y, q.z), 0) - r
}

segment :: proc(p, a, b: core.Vec2) -> f32 {
	e := b - a
	t := clamp(linalg.dot(p - a, e) / max(linalg.dot(e, e), 1e-12), 0, 1)
	return linalg.length(p - a - e * t)
}

outline :: proc(p: core.Vec2, points: []core.Vec2) -> f32 {
	best := max(f32)
	inside := false
	for a, i in points {
		b := points[(i + 1) % len(points)]
		best = min(best, segment(p, a, b))
		if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
			inside = !inside
		}
	}
	return -best if inside else best
}

cap :: proc(flat, z, h: f32) -> f32 {
	w := core.Vec2{flat, abs(z) - h}
	return min(max(w.x, w.y), 0) + linalg.length(core.Vec2{max(w.x, 0), max(w.y, 0)})
}

smooth :: proc(a, b, k: f32) -> f32 {
	if k <= 0 {
		return min(a, b)
	}
	h := max(4 * k - abs(a - b), 0) / (4 * k)
	return min(a, b) - h * h * k
}

reference :: proc(t: ^core.Tape, at: core.Vec3) -> f32 {
	points: [MAX_REGS]core.Vec3
	d: [MAX_REGS]f32
	points[0] = at
	for ins in t.instrs {
		k := t.params[ins.param:]
		p := points[ins.a] if ins.op <= .Star2 else {}
		o := ins.out
		switch ins.op {
		case .Nop, .Point_Twist:
			panic("unused op")
		case .Point_Rigid:
			points[o] = {k[0] * p.x + k[1] * p.y + k[2] * p.z + k[9], k[3] * p.x + k[4] * p.y + k[5] * p.z + k[10], k[6] * p.x + k[7] * p.y + k[8] * p.z + k[11]}
		case .Point_Scale:
			points[o] = p * k[0]
		case .Point_Extrude:
			u := clamp(p.z + k[1], 0, 2 * k[1])
			s, c := math.sincos(-k[0] * u)
			scale := math.lerp(f32(1), k[2], u / (2 * k[1]))
			points[o] = {(p.x * c - p.y * s) / max(scale, 1e-3), (p.x * s + p.y * c) / max(scale, 1e-3), p.z}
		case .Point_Revolve:
			points[o] = {linalg.length(p.xy) - k[0], p.z, 0}
		case .Point_Mirror:
			n := core.Vec3{k[0], k[1], k[2]}
			points[o] = p - n * (2 * min(linalg.dot(p, n), 0))
		case .Box:
			d[o] = box3(p, {k[0], k[1], k[2]}, k[3])
		case .Sphere:
			d[o] = linalg.length(p) - k[0]
		case .Ellipsoid:
			h := core.Vec3{k[0], k[1], k[2]}
			a := linalg.length(p / h)
			b := linalg.length(p / (h * h))
			d[o] = a * (a - 1) / max(b, 1e-9)
		case .Cylinder:
			d[o] = box2({linalg.length(p.xy), p.z}, k[0], k[1], k[2])
		case .Cone:
			d[o] = outline({linalg.length(p.xy), p.z}, {{-k[0], -k[2]}, {k[0], -k[2]}, {k[1], k[2]}, {-k[1], k[2]}})
		case .Capsule:
			a, b := core.Vec3{k[0], k[1], k[2]}, core.Vec3{k[3], k[4], k[5]}
			e := b - a
			u := clamp(linalg.dot(p - a, e) / max(linalg.dot(e, e), 1e-12), 0, 1)
			d[o] = linalg.length(p - a - e * u) - k[6]
		case .Torus:
			d[o] = linalg.length(core.Vec2{linalg.length(p.xy) - k[0], p.z}) - k[1]
		case .Prism:
			best := min(f32)
			for i in 0 ..< int(ins.count) {
				s, c := math.sincos(2 * math.PI * f32(i) / f32(ins.count))
				best = max(best, p.x * s + p.y * c - k[0])
			}
			d[o] = max(best, abs(p.z) - k[1])
		case .Wedge:
			flat := outline(p.xz, {{-k[0], -k[2]}, {k[0], -k[2]}, {-k[0], k[2]}})
			d[o] = cap(flat, p.y, k[1])
		case .Plane:
			d[o] = linalg.dot(p, core.Vec3{k[0], k[1], k[2]}) - k[3]
		case .Rect2:
			d[o] = box2(p.xy, k[0], k[1], k[2])
		case .Circle2:
			d[o] = linalg.length(p.xy) - k[0]
		case .Polygon2:
			list := (cast([^]core.Vec2)raw_data(k[1:]))[:ins.count]
			d[o] = outline(p.xy, list) - k[0]
		case .Slot2:
			r := min(k[0], k[1])
			d[o] = box2(p.xy, k[0], k[1], r)
		case .Star2:
			ring: [128]core.Vec2
			for i in 0 ..< int(ins.count) * 2 {
				s, c := math.sincos(math.PI * f32(i) / f32(ins.count))
				ring[i] = core.Vec2{s, c} * (k[0] if i % 2 == 0 else k[1])
			}
			d[o] = outline(p.xy, ring[:int(ins.count) * 2])
		case .Extrude_Cap:
			d[o] = cap(d[ins.a], points[ins.b].z, k[0])
		case .Union:
			d[o] = smooth(d[ins.a], d[ins.b], k[0])
		case .Subtract:
			d[o] = -smooth(-d[ins.a], d[ins.b], k[0])
		case .Intersect:
			d[o] = -smooth(-d[ins.a], -d[ins.b], k[0])
		case .Offset:
			d[o] = d[ins.a] - k[0]
		case .Shell:
			d[o] = max(d[ins.a], -(d[ins.a] + k[0]))
		case .Rescale:
			d[o] = d[ins.a] * k[0]
		}
	}
	return d[t.instrs[len(t.instrs) - 1].out]
}
