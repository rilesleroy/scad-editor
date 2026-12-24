package test_sdf

import "core:math"

P2 :: [2]f64
P3 :: [3]f64

len2 :: proc(p: P2) -> f64 {
	return math.sqrt(p.x * p.x + p.y * p.y)
}

len3 :: proc(p: P3) -> f64 {
	return math.sqrt(p.x * p.x + p.y * p.y + p.z * p.z)
}

segment_distance :: proc(p, a, b: P2) -> f64 {
	e, w := b - a, p - a
	l2 := e.x * e.x + e.y * e.y
	t := clamp((w.x * e.x + w.y * e.y) / l2, 0, 1) if l2 > 0 else 0
	return len2(w - e * t)
}

winding_inside :: proc(p: P2, poly: []P2) -> bool {
	turn := 0.0
	for a, i in poly {
		b := poly[(i + 1) % len(poly)]
		u, v := a - p, b - p
		turn += math.atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y)
	}
	return abs(turn) > math.PI
}

polygon_distance :: proc(p: P2, poly: []P2) -> f64 {
	best := math.INF_F64
	for a, i in poly {
		best = min(best, segment_distance(p, a, poly[(i + 1) % len(poly)]))
	}
	return -best if winding_inside(p, poly) else best
}

slab_distance :: proc(d, z, half: f64) -> f64 {
	w := abs(z) - half
	if d <= 0 && w <= 0 {
		return max(d, w)
	}
	return len2({max(d, 0), max(w, 0)})
}

box_distance :: proc(p, h: P3, r: f64) -> f64 {
	q := P3{abs(p.x), abs(p.y), abs(p.z)} - (h - r)
	if q.x <= 0 && q.y <= 0 && q.z <= 0 {
		return max(q.x, q.y, q.z) - r
	}
	return len3({max(q.x, 0), max(q.y, 0), max(q.z, 0)}) - r
}

cylinder_distance :: proc(p: P3, r, h, k: f64) -> f64 {
	return slab_distance(len2(p.xy) - (r - k), p.z, h - k) - k
}

cone_distance :: proc(p: P3, r1, r2, h: f64) -> f64 {
	profile := [4]P2{{-r1, -h}, {r1, -h}, {r2, h}, {-r2, h}}
	return polygon_distance({len2(p.xy), p.z}, profile[:])
}

ring_points :: proc(n: int, radius: f64, phase: f64, out: []P2, stride := 1, first := 0) {
	for i in 0 ..< n {
		a := (f64(i) + phase) * 2 * math.PI / f64(n)
		out[first + i * stride] = {math.sin(a) * radius, math.cos(a) * radius}
	}
}

prism_distance :: proc(p: P3, n: int, r, h: f64) -> f64 {
	poly: [64]P2
	ring_points(n, r / math.cos(math.PI / f64(n)), 0.5, poly[:])
	return slab_distance(polygon_distance(p.xy, poly[:n]), p.z, h)
}

star_distance :: proc(p: P2, n: int, r1, r2: f64) -> f64 {
	poly: [128]P2
	ring_points(n, r1, 0, poly[:], 2, 0)
	ring_points(n, r2, 0.5, poly[:], 2, 1)
	return polygon_distance(p, poly[:2 * n])
}

wedge_distance :: proc(p, h: P3) -> f64 {
	poly := [3]P2{{-h.x, -h.z}, {h.x, -h.z}, {-h.x, h.z}}
	return slab_distance(polygon_distance({p.x, p.z}, poly[:]), p.y, h.y)
}

capsule_distance :: proc(p, a, b: P3, r: f64) -> f64 {
	e, w := b - a, p - a
	l2 := e.x * e.x + e.y * e.y + e.z * e.z
	t := clamp((w.x * e.x + w.y * e.y + w.z * e.z) / l2, 0, 1) if l2 > 0 else 0
	return len3(w - e * t) - r
}

ellipsoid_distance :: proc(p, r: P3) -> f64 {
	q := P3{abs(p.x), abs(p.y), abs(p.z)}
	level := (q.x / r.x) * (q.x / r.x) + (q.y / r.y) * (q.y / r.y) + (q.z / r.z) * (q.z / r.z)
	best := math.INF_F64
	least := min(r.x, r.y, r.z)
	at :: proc(q, r: P3, t: f64) -> (g: f64, d: f64) {
		c := P3{q.x * r.x * r.x / (t + r.x * r.x), q.y * r.y * r.y / (t + r.y * r.y), q.z * r.z * r.z / (t + r.z * r.z)}
		g = (c.x / r.x) * (c.x / r.x) + (c.y / r.y) * (c.y / r.y) + (c.z / r.z) * (c.z / r.z) - 1
		return g, len3(c - q)
	}
	lo, hi := -least * least * (1 - 1e-15), len3(q) * max(r.x, r.y, r.z) * 4 + 1
	for _ in 0 ..< 200 {
		mid := (lo + hi) * 0.5
		if g, _ := at(q, r, mid); g > 0 {
			lo = mid
		} else {
			hi = mid
		}
	}
	_, best = at(q, r, (lo + hi) * 0.5)
	return best if level > 1 else -best
}
