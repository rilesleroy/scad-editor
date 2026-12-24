package ecad

import "core:math"
import "core:math/linalg"
import "z:core"

Shape :: struct {
	c: core.Vec2,
	u: core.Vec2,
	h: core.Vec2,
	r: f32,
}

Rect :: struct {
	min: core.Vec2,
	max: core.Vec2,
}

rect_grow :: #force_inline proc "contextless" (r: Rect, by: f32) -> Rect {
	return {r.min - by, r.max + by}
}

rect_overlap :: #force_inline proc "contextless" (a, b: Rect) -> bool {
	return a.min.x <= b.max.x && b.min.x <= a.max.x && a.min.y <= b.max.y && b.min.y <= a.max.y
}

shape_disc :: proc "contextless" (c: core.Vec2, r: f32) -> Shape {
	return {c = c, u = {1, 0}, r = r}
}

shape_segment :: proc "contextless" (a, b: core.Vec2, r: f32) -> Shape {
	d := b - a
	l := math.sqrt(d.x * d.x + d.y * d.y)
	u := d / l if l > 1e-7 else core.Vec2{1, 0}
	return {c = (a + b) * 0.5, u = u, h = {l * 0.5, 0}, r = r}
}

pad_corner :: proc "contextless" (p: ^core.Pad) -> f32 {
	m := min(p.size.x, p.size.y) * 0.5
	switch p.shape {
	case .Rect:
		return 0
	case .Round_Rect:
		return min(m * 0.5, 0.25)
	case .Circle, .Oval:
		return m
	}
	return 0
}

shape_pad :: proc "contextless" (p: ^core.Pad) -> Shape {
	r := pad_corner(p)
	c := math.cos(p.rot)
	s := math.sin(p.rot)
	half := p.size * 0.5
	if p.shape == .Circle {
		half = r
	}
	return {c = p.at, u = {c, s}, h = {max(half.x - r, 0), max(half.y - r, 0)}, r = r}
}

shape_bounds :: #force_inline proc "contextless" (s: Shape) -> Rect {
	ux, uy := abs(s.u.x), abs(s.u.y)
	e := core.Vec2{ux * s.h.x + uy * s.h.y + s.r, uy * s.h.x + ux * s.h.y + s.r}
	return {s.c - e, s.c + e}
}

@(private)
box_point :: #force_inline proc "contextless" (s: Shape, p: core.Vec2) -> f32 {
	d := p - s.c
	x := max(abs(d.x * s.u.x + d.y * s.u.y) - s.h.x, 0)
	y := max(abs(d.y * s.u.x - d.x * s.u.y) - s.h.y, 0)
	return x * x + y * y
}

shape_point :: proc "contextless" (s: Shape, p: core.Vec2) -> f32 {
	return math.sqrt(box_point(s, p)) - s.r
}

shape_distance :: proc "contextless" (a, b: Shape, limit: f32) -> f32 {
	d := b.c - a.c
	co := a.u.x * b.u.x + a.u.y * b.u.y
	si := a.u.x * b.u.y - a.u.y * b.u.x
	aco, asi := abs(co), abs(si)
	r := a.r + b.r
	s0 := abs(d.x * a.u.x + d.y * a.u.y) - a.h.x - b.h.x * aco - b.h.y * asi
	s1 := abs(d.y * a.u.x - d.x * a.u.y) - a.h.y - b.h.x * asi - b.h.y * aco
	s2 := abs(d.x * b.u.x + d.y * b.u.y) - b.h.x - a.h.x * aco - a.h.y * asi
	s3 := abs(d.y * b.u.x - d.x * b.u.y) - b.h.y - a.h.x * asi - a.h.y * aco
	sep := max(s0, s1, s2, s3)
	if sep <= 0 || sep - r > limit {
		return sep - r
	}
	best := max(f32)
	av := core.Vec2{-a.u.y, a.u.x} * a.h.y
	au := a.u * a.h.x
	bv := core.Vec2{-b.u.y, b.u.x} * b.h.y
	bu := b.u * b.h.x
	best = min(best, box_point(b, a.c + au + av), box_point(b, a.c + au - av), box_point(b, a.c - au + av), box_point(b, a.c - au - av))
	best = min(best, box_point(a, b.c + bu + bv), box_point(a, b.c + bu - bv), box_point(a, b.c - bu + bv), box_point(a, b.c - bu - bv))
	return math.sqrt(best) - r
}

shape_contact :: proc "contextless" (a, b: Shape) -> core.Vec2 {
	best := max(f32)
	at := (a.c + b.c) * 0.5
	for pass in 0 ..< 2 {
		s, o := a, b
		if pass == 1 {
			s, o = b, a
		}
		v := core.Vec2{-s.u.y, s.u.x} * s.h.y
		u := s.u * s.h.x
		for q in ([5]core.Vec2{s.c, s.c + u + v, s.c + u - v, s.c - u + v, s.c - u - v}) {
			d := box_point(o, q)
			if d < best {
				best = d
				at = q
			}
		}
	}
	return at
}

arc_steps :: proc "contextless" (r: f32, tolerance: f32) -> int {
	if r <= tolerance {
		return 1
	}
	a := math.acos(1 - tolerance / r)
	return clamp(int(math.ceil(math.PI / 4 / max(a, 1e-3))), 1, 16)
}

shape_outline :: proc "contextless" (s: Shape, extra: f32, tolerance: f32, circumscribe: bool, out: []core.Vec2) -> int {
	r := max(s.r + extra, 0)
	v := core.Vec2{-s.u.y, s.u.x}
	steps := arc_steps(r, tolerance)
	flat_y := s.h.y < 1e-6
	flat_x := s.h.x < 1e-6
	rr := r
	n := 0
	if r < 1e-7 {
		e := s.h
		out[0] = s.c + s.u * e.x - v * e.y
		out[1] = s.c + s.u * e.x + v * e.y
		out[2] = s.c - s.u * e.x + v * e.y
		out[3] = s.c - s.u * e.x - v * e.y
		return 4
	}
	quarter := f32(math.PI / 2)
	if circumscribe {
		rr = r / math.cos(quarter / f32(steps) * 0.5)
		step := quarter / f32(steps)
		cs, sn := math.cos(step), math.sin(step)
		d := core.Vec2{math.cos(step * 0.5), math.sin(step * 0.5)}
		d = {d.y, -d.x}
		for corner in 0 ..< 4 {
			cx := s.h.x if corner == 0 || corner == 1 else -s.h.x
			cy := s.h.y if corner == 1 || corner == 2 else -s.h.y
			for _ in 0 ..< steps {
				p := core.Vec2{cx + d.x * rr, cy + d.y * rr}
				out[n] = s.c + s.u * p.x + v * p.y
				n += 1
				d = {d.x * cs - d.y * sn, d.x * sn + d.y * cs}
			}
		}
		return n
	}
	step := quarter / f32(steps)
	cs, sn := math.cos(step), math.sin(step)
	for corner in 0 ..< 4 {
		cx := s.h.x if corner == 0 || corner == 1 else -s.h.x
		cy := s.h.y if corner == 1 || corner == 2 else -s.h.y
		d: core.Vec2
		switch corner {
		case 0:
			d = {0, -1}
		case 1:
			d = {1, 0}
		case 2:
			d = {0, 1}
		case 3:
			d = {-1, 0}
		}
		skip := (corner == 0 || corner == 2) && flat_y || (corner == 1 || corner == 3) && flat_x
		last := steps if skip else steps + 1
		for _ in 0 ..< last {
			p := core.Vec2{cx + d.x * r, cy + d.y * r}
			out[n] = s.c + s.u * p.x + v * p.y
			n += 1
			d = {d.x * cs - d.y * sn, d.x * sn + d.y * cs}
		}
	}
	return n
}

Grid :: struct {
	origin: core.Vec2,
	inv:    f32,
	nx:     int,
	ny:     int,
	start:  []i32,
	items:  []i32,
}

grid_cell :: #force_inline proc "contextless" (g: ^Grid, p: core.Vec2) -> (int, int) {
	x := int(clamp((p.x - g.origin.x) * g.inv, 0, f32(g.nx - 1)))
	y := int(clamp((p.y - g.origin.y) * g.inv, 0, f32(g.ny - 1)))
	return x, y
}

grid_build :: proc(boxes: []Rect, allocator := context.temp_allocator) -> (g: Grid) {
	bounds := Rect{{max(f32), max(f32)}, {min(f32), min(f32)}}
	span: f32
	for b in boxes {
		bounds.min = linalg.min(bounds.min, b.min)
		bounds.max = linalg.max(bounds.max, b.max)
		span += max(b.max.x - b.min.x, b.max.y - b.min.y)
	}
	n := len(boxes)
	if n == 0 {
		bounds = {}
	}
	size := linalg.max(bounds.max - bounds.min, core.Vec2{1e-3, 1e-3})
	cell := max(math.sqrt(size.x * size.y / f32(max(n, 1))) * 1.2, span / f32(max(n, 1)) * 0.7, max(size.x, size.y) / 512, 1e-3)
	g.origin = bounds.min
	g.inv = 1 / cell
	g.nx = clamp(int(size.x * g.inv) + 1, 1, 1024)
	g.ny = clamp(int(size.y * g.inv) + 1, 1, 1024)
	g.start = make([]i32, g.nx * g.ny + 1, allocator)
	for b in boxes {
		x0, y0 := grid_cell(&g, b.min)
		x1, y1 := grid_cell(&g, b.max)
		for y in y0 ..= y1 {
			for x in x0 ..= x1 {
				g.start[y * g.nx + x] += 1
			}
		}
	}
	total: i32
	for &s in g.start {
		c := s
		s = total
		total += c
	}
	g.items = make([]i32, int(total), allocator)
	for b, i in boxes {
		x0, y0 := grid_cell(&g, b.min)
		x1, y1 := grid_cell(&g, b.max)
		for y in y0 ..= y1 {
			for x in x0 ..= x1 {
				k := y * g.nx + x
				g.items[g.start[k]] = i32(i)
				g.start[k] += 1
			}
		}
	}
	for k := len(g.start) - 1; k > 0; k -= 1 {
		g.start[k] = g.start[k - 1]
	}
	g.start[0] = 0
	return
}

Forest :: struct {
	parent: []i32,
}

forest_make :: proc(n: int, allocator := context.temp_allocator) -> (f: Forest) {
	f.parent = make([]i32, n, allocator)
	for &p, i in f.parent {
		p = i32(i)
	}
	return
}

forest_find :: proc "contextless" (f: ^Forest, i: i32) -> i32 {
	x := i
	for f.parent[x] != x {
		f.parent[x] = f.parent[f.parent[x]]
		x = f.parent[x]
	}
	return x
}

forest_join :: proc "contextless" (f: ^Forest, a, b: i32) -> bool {
	x, y := forest_find(f, a), forest_find(f, b)
	if x == y {
		return false
	}
	if x < y {
		f.parent[y] = x
	} else {
		f.parent[x] = y
	}
	return true
}

point_in_loop :: proc "contextless" (p: core.Vec2, loop: []core.Vec2) -> bool {
	inside := false
	j := len(loop) - 1
	for i in 0 ..< len(loop) {
		a, b := loop[i], loop[j]
		if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
			inside = !inside
		}
		j = i
	}
	return inside
}

loop_area :: proc "contextless" (loop: []core.Vec2) -> f32 {
	area: f32
	j := len(loop) - 1
	for i in 0 ..< len(loop) {
		area += loop[j].x * loop[i].y - loop[i].x * loop[j].y
		j = i
	}
	return area * 0.5
}
