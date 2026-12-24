package ecad

import "core:math"
import "z:core"
import "z:sdf"

@(private)
Crossing :: struct {
	p:    core.Vec2,
	n:    core.Vec2,
	cell: [2]i32,
	flip: bool,
}

@(private)
field :: #force_inline proc(t: ^core.Tape, p: core.Vec2) -> f32 {
	d := sdf.eval(t, {p.x, p.y, 0})
	return d if d == d else 1
}

contour_loops :: proc(t: ^core.Tape, allocator := context.temp_allocator) -> [][]core.Vec2 {
	context.allocator = context.temp_allocator
	lo := core.Vec2{t.bounds.min.x, t.bounds.min.y}
	hi := core.Vec2{t.bounds.max.x, t.bounds.max.y}
	if !is_finite(lo) || !is_finite(hi) || lo.x >= hi.x || lo.y >= hi.y {
		return nil
	}
	RES :: 192
	h := max(hi.x - lo.x, hi.y - lo.y) / (RES - 5)
	origin := lo - h * 2.13
	nx := min(int((hi.x - lo.x) / h) + 6, RES + 3)
	ny := min(int((hi.y - lo.y) / h) + 6, RES + 3)
	values := make([]f32, nx * ny)
	STEP :: 8
	reach := h * STEP * 0.75 * max(t.lipschitz, 1)
	for by := 0; by < ny; by += STEP {
		for bx := 0; bx < nx; bx += STEP {
			d := field(t, origin + core.Vec2{f32(bx) + 3.5, f32(by) + 3.5} * h)
			near := abs(d) < reach
			for y in by ..< min(by + STEP, ny) {
				for x in bx ..< min(bx + STEP, nx) {
					values[y * nx + x] = field(t, origin + core.Vec2{f32(x), f32(y)} * h) if near else d
				}
			}
		}
	}
	for x in 0 ..< nx {
		values[x] = max(values[x], 1e-3)
		values[(ny - 1) * nx + x] = max(values[(ny - 1) * nx + x], 1e-3)
	}
	for y in 0 ..< ny {
		values[y * nx] = max(values[y * nx], 1e-3)
		values[y * nx + nx - 1] = max(values[y * nx + nx - 1], 1e-3)
	}
	crossings := make([dynamic]Crossing, 0, 1024)
	edge_x := make([]i32, nx * ny)
	edge_y := make([]i32, nx * ny)
	for y in 0 ..< ny {
		for x in 0 ..< nx {
			k := y * nx + x
			edge_x[k] = -1
			edge_y[k] = -1
			for axis in 0 ..< 2 {
				ox, oy := 1 - axis, axis
				if x + ox >= nx || y + oy >= ny {
					continue
				}
				a, b := values[k], values[(y + oy) * nx + x + ox]
				if (a < 0) == (b < 0) {
					continue
				}
				p := origin + core.Vec2{f32(x), f32(y)} * h
				q := origin + core.Vec2{f32(x + ox), f32(y + oy)} * h
				c := Crossing {
					flip = (a < 0) != (axis == 0),
				}
				c.p = refine(t, p, q, a)
				e := h * 0.01
				g := core.Vec2{field(t, c.p + {e, 0}) - field(t, c.p - {e, 0}), field(t, c.p + {0, e}) - field(t, c.p - {0, e})}
				l := math.sqrt(g.x * g.x + g.y * g.y)
				c.n = g / l if l > 1e-9 else core.Vec2{f32(ox), f32(oy)}
				if axis == 0 {
					edge_x[k] = i32(len(crossings))
				} else {
					edge_y[k] = i32(len(crossings))
				}
				append(&crossings, c)
			}
		}
	}
	verts := make([dynamic]core.Vec2, 0, len(crossings))
	for &c in crossings {
		c.cell = {-1, -1}
	}
	for y in 0 ..< ny - 1 {
		for x in 0 ..< nx - 1 {
			k := y * nx + x
			ids := [4]i32{edge_x[k], edge_y[k + 1], edge_x[k + nx], edge_y[k]}
			count := 0
			for i in ids {
				count += 1 if i >= 0 else 0
			}
			if count < 2 {
				continue
			}
			lo_cell := origin + core.Vec2{f32(x), f32(y)} * h
			attach :: proc(crossings: []Crossing, id: i32, slot: int, v: i32) {
				crossings[id].cell[slot] = v
			}
			if count == 4 {
				center := field(t, lo_cell + h / 2) < 0
				corner := values[k] < 0
				pairs := [2][2]int{{0, 3}, {1, 2}} if center != corner else [2][2]int{{0, 1}, {2, 3}}
				for pair in pairs {
					v := i32(len(verts))
					append(&verts, corner_point(crossings[:], ids, {pair[0], pair[1]}, lo_cell, h))
					for e in pair {
						attach(crossings[:], ids[e], 1 if e == 0 || e == 3 else 0, v)
					}
				}
				continue
			}
			pair: [2]int
			n := 0
			for i, e in ids {
				if i >= 0 && n < 2 {
					pair[n] = e
					n += 1
				}
			}
			v := i32(len(verts))
			append(&verts, corner_point(crossings[:], ids, pair, lo_cell, h))
			for e in pair {
				attach(crossings[:], ids[e], 1 if e == 0 || e == 3 else 0, v)
			}
		}
	}
	next := make([]i32, len(verts))
	for &n in next {
		n = -1
	}
	for c in crossings {
		a, b := c.cell[0], c.cell[1]
		if a < 0 || b < 0 {
			continue
		}
		if c.flip {
			a, b = b, a
		}
		next[a] = b
	}
	loops := make([dynamic][]core.Vec2, 0, 8, allocator)
	used := make([]bool, len(verts))
	loop := make([dynamic]core.Vec2, 0, 512)
	for start in 0 ..< len(verts) {
		if used[start] {
			continue
		}
		clear(&loop)
		at := i32(start)
		for at >= 0 && !used[at] {
			used[at] = true
			append(&loop, verts[at])
			at = next[at]
		}
		if at != i32(start) || len(loop) < 3 {
			continue
		}
		thin := simplify_loop(loop[:], h * 0.01)
		if len(thin) < 3 || abs(loop_area(thin)) < h * h {
			continue
		}
		kept := make([]core.Vec2, len(thin), allocator)
		copy(kept, thin)
		append(&loops, kept)
	}
	return loops[:]
}

@(private)
refine :: proc(t: ^core.Tape, from, to: core.Vec2, start: f32) -> core.Vec2 {
	a, b := from, to
	negative := start < 0
	for _ in 0 ..< 14 {
		m := (a + b) * 0.5
		if (field(t, m) < 0) == negative {
			a = m
		} else {
			b = m
		}
	}
	return (a + b) * 0.5
}

@(private)
corner_point :: proc(crossings: []Crossing, ids: [4]i32, pair: [2]int, lo: core.Vec2, h: f32) -> core.Vec2 {
	p, q := crossings[ids[pair[0]]], crossings[ids[pair[1]]]
	mid := (p.p + q.p) * 0.5
	det := p.n.x * q.n.y - p.n.y * q.n.x
	if abs(det) < 0.05 {
		return mid
	}
	dp := p.n.x * p.p.x + p.n.y * p.p.y
	dq := q.n.x * q.p.x + q.n.y * q.p.y
	v := core.Vec2{(dp * q.n.y - dq * p.n.y) / det, (p.n.x * dq - q.n.x * dp) / det}
	slack := h * 0.3
	if v.x < lo.x - slack || v.y < lo.y - slack || v.x > lo.x + h + slack || v.y > lo.y + h + slack {
		return mid
	}
	return v
}

@(private)
simplify_loop :: proc(loop: []core.Vec2, tolerance: f32) -> []core.Vec2 {
	n := len(loop)
	out := make([dynamic]core.Vec2, 0, n, context.temp_allocator)
	start := 0
	best: f32
	for i in 0 ..< n {
		a, b, c := loop[(i + n - 1) % n], loop[i], loop[(i + 1) % n]
		u, v := b - a, c - b
		lu, lv := math.sqrt(u.x * u.x + u.y * u.y), math.sqrt(v.x * v.x + v.y * v.y)
		bend := abs(u.x * v.y - u.y * v.x) / max(lu * lv, 1e-12)
		if bend > best {
			best = bend
			start = i
		}
	}
	at := 0
	for at < n {
		anchor := loop[(start + at) % n]
		append(&out, anchor)
		reach := 1
		for reach < n - at {
			end := loop[(start + at + reach + 1) % n]
			d := end - anchor
			l := math.sqrt(d.x * d.x + d.y * d.y)
			fits := l > 1e-9
			for k in 1 ..= reach {
				if !fits {
					break
				}
				e := loop[(start + at + k) % n] - anchor
				fits = abs(e.x * d.y - e.y * d.x) <= tolerance * l
			}
			if !fits {
				break
			}
			reach += 1
		}
		at += reach
	}
	return out[:]
}
