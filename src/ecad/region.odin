package ecad

import "core:math"
import "core:slice"
import "z:core"

@(private)
Vec2d :: [2]f64

Cut_Set :: struct {
	points: [dynamic]Vec2d,
	start:  [dynamic]i32,
	boxes:  [dynamic]Rect,
	tags:   [dynamic]i32,
	seed:   u32,
}

Region :: struct {
	points: [dynamic]Vec2d,
	next:   [dynamic]i32,
	prev:   [dynamic]i32,
	tags:   [dynamic]i32,
	tris:   [dynamic][3]i32,
}

cuts_make :: proc(shapes: int, allocator := context.temp_allocator) -> (c: Cut_Set) {
	c.points = non_zero_make([dynamic]Vec2d, 0, shapes * 14 + 16, allocator)
	c.start = make([dynamic]i32, 0, shapes + 1, allocator)
	c.boxes = make([dynamic]Rect, 0, shapes, allocator)
	c.tags = make([dynamic]i32, 0, shapes, allocator)
	c.seed = 2463534242
	append(&c.start, 0)
	return
}

@(private)
cuts_jitter :: proc "contextless" (c: ^Cut_Set) -> Vec2d {
	c.seed ~= c.seed << 13
	c.seed ~= c.seed >> 17
	c.seed ~= c.seed << 5
	a := f64(c.seed & 0xffff) / 65536 - 0.5
	b := f64(c.seed >> 16) / 65536 - 0.5
	return {a * 3e-5, b * 3e-5}
}

cuts_polygon :: proc(c: ^Cut_Set, points: []core.Vec2, tag: int) #no_bounds_check {
	j := cuts_jitter(c)
	box := Rect{{max(f32), max(f32)}, {min(f32), min(f32)}}
	base := len(c.points)
	non_zero_resize(&c.points, base + len(points))
	out := c.points[base:]
	for p, i in points {
		out[i] = {f64(p.x) + j.x, f64(p.y) + j.y}
		box.min = {min(box.min.x, p.x), min(box.min.y, p.y)}
		box.max = {max(box.max.x, p.x), max(box.max.y, p.y)}
	}
	append(&c.start, i32(len(c.points)))
	append(&c.boxes, rect_grow(box, 1e-4))
	append(&c.tags, i32(tag))
}

cuts_shape :: proc(c: ^Cut_Set, s: Shape, extra: f32, tolerance: f32, tag: int) {
	buf: [72]core.Vec2 = ---
	n := shape_outline(s, extra, tolerance, true, buf[:])
	cuts_polygon(c, buf[:n], tag)
}

@(private)
Span_Hit :: struct {
	t0: f64,
	t1: f64,
	k0: i32,
	k1: i32,
}

@(private)
Loop_Edge :: struct {
	a:     Vec2d,
	b:     Vec2d,
	group: i32,
}

@(private)
Bands :: struct {
	edges:  []Loop_Edge,
	start:  []i32,
	items:  []i32,
	y0:     f64,
	inv:    f64,
	rows:   int,
}

@(private)
bands_build :: proc(edges: []Loop_Edge, allocator := context.temp_allocator) -> (b: Bands) {
	b.edges = edges
	lo, hi := max(f64), min(f64)
	for e in edges {
		lo = min(lo, e.a.y, e.b.y)
		hi = max(hi, e.a.y, e.b.y)
	}
	b.rows = clamp(len(edges), 1, 512)
	b.y0 = lo
	b.inv = f64(b.rows) / max(hi - lo, 1e-9)
	b.start = make([]i32, b.rows + 1, allocator)
	row_of :: proc(b: ^Bands, y: f64) -> int {
		return int(clamp((y - b.y0) * b.inv, 0, f64(b.rows - 1)))
	}
	for e in edges {
		for r in row_of(&b, min(e.a.y, e.b.y)) ..= row_of(&b, max(e.a.y, e.b.y)) {
			b.start[r + 1] += 1
		}
	}
	for r in 0 ..< b.rows {
		b.start[r + 1] += b.start[r]
	}
	b.items = make([]i32, b.start[b.rows], allocator)
	fill := make([]i32, b.rows, allocator)
	for e, i in edges {
		for r in row_of(&b, min(e.a.y, e.b.y)) ..= row_of(&b, max(e.a.y, e.b.y)) {
			b.items[b.start[r] + fill[r]] = i32(i)
			fill[r] += 1
		}
	}
	return
}

@(private)
bands_parity :: proc(b: ^Bands, p: Vec2d) -> u32 #no_bounds_check {
	r := int((p.y - b.y0) * b.inv)
	if p.y < b.y0 || r >= b.rows || r < 0 {
		return 0
	}
	parity: u32
	for k in b.start[r] ..< b.start[r + 1] {
		e := &b.edges[b.items[k]]
		if (e.a.y > p.y) != (e.b.y > p.y) && p.x < (e.b.x - e.a.x) * (p.y - e.a.y) / (e.b.y - e.a.y) + e.a.x {
			parity ~= 1 << u32(e.group)
		}
	}
	return parity
}

@(private)
Vertex_Map :: struct {
	keys: []u64,
	vals: []i32,
	mask: u64,
}

@(private)
Region_Build :: struct {
	using region: ^Region,
	table:   Vertex_Map,
	corners: []i32,
	loose:   bool,
}

@(private)
region_vertex :: proc(rb: ^Region_Build, key: u64, p: Vec2d) -> i32 #no_bounds_check {
	h := (key * 0x9e3779b97f4a7c15) >> 20 & rb.table.mask
	for {
		k := rb.table.keys[h]
		if k == key {
			return rb.table.vals[h]
		}
		if k == 0 {
			break
		}
		h = (h + 1) & rb.table.mask
	}
	i := i32(len(rb.points))
	if (u64(i) + 1) * 4 > (rb.table.mask + 1) * 3 {
		table_grow(&rb.table)
		return region_vertex(rb, key, p)
	}
	rb.table.keys[h] = key
	rb.table.vals[h] = i
	return vertex_new(rb, p)
}

@(private)
vertex_new :: proc(rb: ^Region_Build, p: Vec2d) -> i32 {
	append(&rb.points, p)
	append(&rb.next, -1)
	append(&rb.prev, -1)
	append(&rb.tags, -1)
	return i32(len(rb.points) - 1)
}

@(private)
region_corner :: #force_inline proc(rb: ^Region_Build, id: i32, p: Vec2d) -> i32 #no_bounds_check {
	if rb.corners[id] < 0 {
		rb.corners[id] = vertex_new(rb, p)
	}
	return rb.corners[id]
}

@(private)
table_grow :: proc(t: ^Vertex_Map) {
	size := (t.mask + 1) * 2
	keys := make([]u64, size, context.temp_allocator)
	vals := make([]i32, size, context.temp_allocator)
	for k, i in t.keys {
		if k != 0 {
			h := (k * 0x9e3779b97f4a7c15) >> 20 & (size - 1)
			for keys[h] != 0 {
				h = (h + 1) & (size - 1)
			}
			keys[h] = k
			vals[h] = t.vals[i]
		}
	}
	t.keys = keys
	t.vals = vals
	t.mask = size - 1
}

@(private)
edge_key :: #force_inline proc "contextless" (a, b: i32) -> u64 {
	lo, hi := u64(min(a, b)) + 1, u64(max(a, b)) + 1
	return hi << 32 | lo
}

@(private)
region_link :: proc(rb: ^Region_Build, a, b: i32, tag: i32) #no_bounds_check {
	if a == b {
		return
	}
	if rb.next[a] >= 0 || rb.prev[b] >= 0 {
		rb.loose = true
		return
	}
	rb.next[a] = b
	rb.prev[b] = a
	rb.tags[a] = tag
}

@(private)
convex_hit :: #force_inline proc "contextless" (points: []Vec2d, base: i32, a, b: Vec2d) -> (h: Span_Hit, ok: bool) #no_bounds_check {
	t0, t1 := 0.0, 1.0
	k0, k1 := i32(-1), i32(-1)
	n := len(points)
	p := points[n - 1]
	for i in 0 ..< n {
		q := points[i]
		ex, ey := q.x - p.x, q.y - p.y
		da := ex * (a.y - p.y) - ey * (a.x - p.x)
		db := ex * (b.y - p.y) - ey * (b.x - p.x)
		if da < 0 {
			if db < 0 {
				return
			}
			t := da / (da - db)
			if t > t0 {
				t0 = t
				k0 = i32(i)
			}
		} else if db < 0 {
			t := da / (da - db)
			if t < t1 {
				t1 = t
				k1 = i32(i)
			}
		}
		p = q
	}
	if t0 >= t1 {
		return
	}
	wrap := i32(n)
	h = {t0, t1, base + (k0 + wrap - 1) % wrap if k0 >= 0 else -1, base + (k1 + wrap - 1) % wrap if k1 >= 0 else -1}
	return h, true
}

@(private)
Mark :: struct {
	t: f64,
	k: i32,
}

region_build :: proc(loops: [][]core.Vec2, groups: []int, cuts: ^Cut_Set, triangulate: bool, allocator := context.temp_allocator) -> (region: Region) #no_bounds_check {
	context.allocator = context.temp_allocator
	loop_edges := make([dynamic]Loop_Edge, 0, 256)
	group_mask: u32
	for loop, li in loops {
		n := len(loop)
		if n < 3 {
			continue
		}
		g := groups[li] if li < len(groups) else 0
		group_mask |= 1 << u32(g)
		for i in 0 ..< n {
			a, b := loop[i], loop[(i + 1) % n]
			if a != b && is_finite(a) && is_finite(b) {
				append(&loop_edges, Loop_Edge{{f64(a.x), f64(a.y)}, {f64(b.x), f64(b.y)}, i32(g)})
			}
		}
	}
	ne := len(loop_edges)
	nc := len(cuts.boxes)
	cut_points := len(cuts.points)
	estimate := cut_points + ne * 2 + 64
	region.points = non_zero_make([dynamic]Vec2d, 0, estimate, allocator)
	region.next = non_zero_make([dynamic]i32, 0, estimate, allocator)
	region.prev = non_zero_make([dynamic]i32, 0, estimate, allocator)
	region.tags = non_zero_make([dynamic]i32, 0, estimate, allocator)
	if ne == 0 {
		return
	}
	rb := Region_Build {
		region = &region,
	}
	size := u64(1024)
	for size < u64(estimate) {
		size *= 2
	}
	rb.table.keys = make([]u64, size)
	rb.table.vals = non_zero_make([]i32, size)
	rb.table.mask = size - 1
	rb.corners = non_zero_make([]i32, cut_points + ne)
	slice.fill(rb.corners, -1)

	boxes := non_zero_make([]Rect, nc + ne)
	copy(boxes, cuts.boxes[:])
	for e, i in loop_edges {
		boxes[nc + i] = rect_grow({{f32(min(e.a.x, e.b.x)), f32(min(e.a.y, e.b.y))}, {f32(max(e.a.x, e.b.x)), f32(max(e.a.y, e.b.y))}}, 1e-3)
	}
	grid := grid_build(boxes)
	bands := bands_build(loop_edges[:])
	seen := non_zero_make([]i32, nc + ne)
	for &s in seen {
		s = -1
	}
	near_cuts := make([dynamic]i32, 0, 64)
	near_edges := make([dynamic]i32, 0, 64)
	hits := make([dynamic]Span_Hit, 0, 64)
	marks := make([dynamic]Mark, 0, 64)

	gather :: proc(grid: ^Grid, boxes: []Rect, seen: []i32, self: i32, nc: int, near_cuts, near_edges: ^[dynamic]i32) #no_bounds_check {
		clear(near_cuts)
		clear(near_edges)
		box := boxes[self]
		x0, y0 := grid_cell(grid, box.min)
		x1, y1 := grid_cell(grid, box.max)
		for y in y0 ..= y1 {
			for x in x0 ..= x1 {
				k := y * grid.nx + x
				for at in grid.start[k] ..< grid.start[k + 1] {
					j := grid.items[at]
					if seen[j] == self || j == self {
						continue
					}
					seen[j] = self
					if !rect_overlap(box, boxes[j]) {
						continue
					}
					if int(j) < nc {
						append(near_cuts, j)
					} else {
						append(near_edges, j)
					}
				}
			}
		}
	}

	for ci in 0 ..< nc {
		gather(&grid, boxes, seen, i32(ci), nc, &near_cuts, &near_edges)
		base := cuts.start[ci]
		poly := cuts.points[base:cuts.start[ci + 1]]
		n := len(poly)
		whole: i32 = -1
		if len(near_edges) == 0 {
			whole = 1 if bands_parity(&bands, poly[0]) == group_mask else 0
			if whole == 0 {
				continue
			}
		}
		for i in 0 ..< n {
			a, b := poly[i], poly[(i + 1) % n]
			id := base + i32(i)
			lo := Vec2d{min(a.x, b.x), min(a.y, b.y)}
			hi := Vec2d{max(a.x, b.x), max(a.y, b.y)}
			clear(&hits)
			clear(&marks)
			covered := false
			for j in near_cuts {
				r := cuts.boxes[j]
				if hi.x < f64(r.min.x) || lo.x > f64(r.max.x) || hi.y < f64(r.min.y) || lo.y > f64(r.max.y) {
					continue
				}
				other := cuts.start[j]
				h, ok := convex_hit(cuts.points[other:cuts.start[j + 1]], other, a, b)
				if !ok {
					continue
				}
				if h.k0 < 0 && h.k1 < 0 {
					covered = true
					break
				}
				append(&hits, h)
			}
			if covered {
				continue
			}
			for j in near_edges {
				e := &loop_edges[int(j) - nc]
				if t, ok := segment_cross(a, b, e.a, e.b); ok {
					append(&marks, Mark{t, i32(cut_points) + j - i32(nc)})
				}
			}
			emit_fragments(&rb, &bands, hits[:], marks[:], a, b, id, base + i32((i + 1) % n), cuts.tags[ci], true, group_mask, whole == 1, 0)
		}
	}
	loop_first := 0
	for loop in loops {
		if len(loop) < 3 {
			continue
		}
		first := loop_first
		for i in 0 ..< len(loop) {
			a, b := loop[i], loop[(i + 1) % len(loop)]
			if a != b && is_finite(a) && is_finite(b) {
				loop_first += 1
			}
		}
		count := loop_first - first
		for i in 0 ..< count {
			ei := first + i
			e := loop_edges[ei]
			self := i32(nc + ei)
			gather(&grid, boxes, seen, self, nc, &near_cuts, &near_edges)
			clear(&hits)
			clear(&marks)
			covered := false
			for j in near_cuts {
				other := cuts.start[j]
				h, ok := convex_hit(cuts.points[other:cuts.start[j + 1]], other, e.a, e.b)
				if !ok {
					continue
				}
				if h.k0 < 0 && h.k1 < 0 {
					covered = true
					break
				}
				append(&hits, h)
			}
			if covered {
				continue
			}
			for j in near_edges {
				o := &loop_edges[int(j) - nc]
				if t, ok := segment_cross(e.a, e.b, o.a, o.b); ok {
					append(&marks, Mark{t, i32(cut_points) + j - i32(nc)})
				}
			}
			id := i32(cut_points + ei)
			after := i32(cut_points + first + (i + 1) % count)
			emit_fragments(&rb, &bands, hits[:], marks[:], e.a, e.b, id, after, -1, false, group_mask, false, u32(e.group))
		}
	}
	region_repair(&region)
	region_weld(&region)
	if triangulate {
		region_fill(&region, allocator)
		region_polish(&region)
	}
	return
}

@(private)
segment_cross :: proc "contextless" (a, b, c, d: Vec2d) -> (f64, bool) {
	cr :: #force_inline proc "contextless" (o, p, q: Vec2d) -> f64 {
		return (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x)
	}
	da, db := cr(c, d, a), cr(c, d, b)
	if (da < 0) == (db < 0) {
		return 0, false
	}
	dc, dd := cr(a, b, c), cr(a, b, d)
	if (dc < 0) == (dd < 0) {
		return 0, false
	}
	return da / (da - db), true
}

@(private)
emit_fragments :: proc(rb: ^Region_Build, bands: ^Bands, hits: []Span_Hit, marks: []Mark, a, b: Vec2d, id, after: i32, tag: i32, is_cut: bool, group_mask: u32, known_inside: bool, group: u32) #no_bounds_check {
	for i in 1 ..< len(hits) {
		h := hits[i]
		k := i
		for ; k > 0 && hits[k - 1].t0 > h.t0; k -= 1 {
			hits[k] = hits[k - 1]
		}
		hits[k] = h
	}
	if len(marks) > 1 {
		slice.sort_by(marks, proc(x, y: Mark) -> bool {return x.t < y.t})
	}
	if known_inside && len(hits) == 0 && len(marks) == 0 {
		va, vb := region_corner(rb, id, a), region_corner(rb, after, b)
		if is_cut {
			region_link(rb, vb, va, tag)
		} else {
			region_link(rb, va, vb, tag)
		}
		return
	}
	d := b - a
	at := Mark{0, -1}
	mi := 0
	for hi in 0 ..= len(hits) {
		stop := Mark{1, -2}
		if hi < len(hits) {
			stop = {hits[hi].t0, hits[hi].k0}
			if stop.k < 0 {
				stop.t = 0
			}
		}
		if stop.t > at.t {
			for mi < len(marks) && marks[mi].t <= at.t {
				mi += 1
			}
			from := at
			for {
				to := stop
				split := mi < len(marks) && marks[mi].t < stop.t
				if split {
					to = marks[mi]
					mi += 1
				}
				keep := known_inside
				flip := is_cut
				if !known_inside {
					m := a + d * ((from.t + to.t) * 0.5)
					if is_cut {
						keep = bands_parity(bands, m) == group_mask
					} else {
						l := math.sqrt(d.x * d.x + d.y * d.y)
						e := Vec2d{-d.y, d.x} * (2e-6 / max(l, 1e-12))
						left := bands_parity(bands, m + e)
						right := bands_parity(bands, m - e)
						keep = (left == group_mask) != (right == group_mask)
						flip = right == group_mask
					}
				}
				if keep {
					va := region_corner(rb, id, a) if from.k == -1 else region_vertex(rb, edge_key(id, from.k), a + d * from.t)
					vb := region_corner(rb, after, b) if to.k == -2 else region_vertex(rb, edge_key(id, to.k), a + d * to.t)
					if flip {
						region_link(rb, vb, va, tag)
					} else {
						region_link(rb, va, vb, tag)
					}
				}
				from = to
				if !split {
					break
				}
			}
		}
		if hi < len(hits) && hits[hi].t1 > at.t {
			at = {hits[hi].t1, hits[hi].k1}
			if at.k < 0 {
				return
			}
		}
	}
}

@(private)
region_repair :: proc(r: ^Region) {
	tails := make([dynamic]i32, 0, 16, context.temp_allocator)
	heads := make([dynamic]i32, 0, 16, context.temp_allocator)
	for i in 0 ..< len(r.points) {
		if r.next[i] < 0 && r.prev[i] >= 0 {
			append(&tails, i32(i))
		} else if r.prev[i] < 0 && r.next[i] >= 0 {
			append(&heads, i32(i))
		}
	}
	if len(tails) > 4096 {
		return
	}
	for t in tails {
		best := -1
		score := max(f64)
		for h, k in heads {
			if h < 0 {
				continue
			}
			d := r.points[h] - r.points[t]
			l := d.x * d.x + d.y * d.y
			if l < score {
				score = l
				best = k
			}
		}
		if best < 0 {
			break
		}
		h := heads[best]
		heads[best] = -1
		r.next[t] = h
		r.prev[h] = t
	}
}

@(private)
WELD :: 1e-3

@(private)
region_weld :: proc(r: ^Region) {
	n := len(r.points)
	dropped := 0
	drop :: proc(r: ^Region, i: i32) {
		p, q := r.prev[i], r.next[i]
		r.next[p] = q
		r.prev[q] = p
		r.next[i] = -1
		r.prev[i] = -1
	}
	for i in 0 ..< i32(n) {
		q := r.next[i]
		if q < 0 || r.prev[i] < 0 {
			dropped += 1
			continue
		}
		d := r.points[q] - r.points[i]
		if d.x * d.x + d.y * d.y >= WELD * WELD {
			continue
		}
		drop(r, i)
		dropped += 1
		if r.next[q] == r.prev[q] {
			last := r.next[q]
			r.next[q], r.prev[q] = -1, -1
			if last != q {
				r.next[last], r.prev[last] = -1, -1
			}
		}
	}
	if dropped == 0 {
		return
	}
	place := make([]i32, n, context.temp_allocator)
	kept := i32(0)
	for i in 0 ..< n {
		if r.next[i] >= 0 && r.prev[i] >= 0 {
			place[i] = kept
			kept += 1
		} else {
			place[i] = -1
		}
	}
	for i in 0 ..< n {
		at := place[i]
		if at < 0 {
			continue
		}
		r.points[at] = r.points[i]
		r.tags[at] = r.tags[i]
		r.next[at] = place[r.next[i]]
		r.prev[at] = place[r.prev[i]]
	}
	resize(&r.points, int(kept))
	resize(&r.tags, int(kept))
	resize(&r.next, int(kept))
	resize(&r.prev, int(kept))
}

@(private)
Stack_Node :: struct {
	v:    i32,
	down: i32,
}

@(private)
Mono :: struct {
	top:   i32,
	right: bool,
}

@(private)
Span :: struct {
	left:    i32,
	right:   i32,
	lx, ls:  f64,
	ly:      f64,
	rx, rs:  f64,
	ry:      f64,
	a:       Mono,
	b:       Mono,
	pending: bool,
}

@(private)
Filler :: struct {
	r:       ^Region,
	nodes:   [dynamic]Stack_Node,
	spans:   [dynamic]Span,
	order:   [dynamic]i32,
	owner:   []i32,
	free:    i32,
}

@(private)
node_new :: #force_inline proc(f: ^Filler, v, down: i32) -> i32 {
	append(&f.nodes, Stack_Node{v, down})
	return i32(len(f.nodes) - 1)
}

@(private)
turn_of :: #force_inline proc "contextless" (a, b, c: Vec2d) -> f64 {
	return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

@(private)
mono_push :: proc(f: ^Filler, m: ^Mono, v: i32, right: bool) #no_bounds_check {
	if m.top < 0 {
		m.top = node_new(f, v, -1)
		m.right = right
		return
	}
	pts := f.r.points[:]
	if f.nodes[m.top].down < 0 {
		m.top = node_new(f, v, m.top)
		m.right = right
		return
	}
	if right != m.right {
		n := m.top
		for {
			d := f.nodes[n].down
			if d < 0 {
				break
			}
			if m.right {
				append(&f.r.tris, [3]i32{v, f.nodes[d].v, f.nodes[n].v})
			} else {
				append(&f.r.tris, [3]i32{v, f.nodes[n].v, f.nodes[d].v})
			}
			n = d
		}
		bottom := node_new(f, f.nodes[m.top].v, -1)
		m.top = node_new(f, v, bottom)
		m.right = right
		return
	}
	last := m.top
	for {
		below := f.nodes[last].down
		if below < 0 {
			break
		}
		lo, mid := f.nodes[below].v, f.nodes[last].v
		w := turn_of(pts[lo], pts[mid], pts[v])
		if right ? w <= 0 : w >= 0 {
			break
		}
		if right {
			append(&f.r.tris, [3]i32{lo, mid, v})
		} else {
			append(&f.r.tris, [3]i32{v, mid, lo})
		}
		last = below
	}
	m.top = node_new(f, v, last)
}

@(private)
mono_close :: proc(f: ^Filler, m: ^Mono, v: i32) {
	if m.top >= 0 && f.nodes[m.top].down >= 0 {
		mono_push(f, m, v, !m.right)
	}
	m.top = -1
}

@(private)
span_side :: #force_inline proc(f: ^Filler, s: ^Span, edge: i32, lower, upper: i32, right: bool) {
	p, q := f.r.points[lower], f.r.points[upper]
	slope := (q.x - p.x) / (q.y - p.y) if q.y > p.y else 0
	if right {
		s.right, s.rx, s.ry, s.rs = edge, p.x, p.y, slope
	} else {
		s.left, s.lx, s.ly, s.ls = edge, p.x, p.y, slope
	}
}

@(private)
span_miss :: #force_inline proc "contextless" (s: ^Span, at: Vec2d) -> (l, h: f64) {
	l = at.x - (s.lx + (at.y - s.ly) * s.ls)
	h = (s.rx + (at.y - s.ry) * s.rs) - at.x
	return
}

@(private)
span_find :: proc(f: ^Filler, at: Vec2d) -> int #no_bounds_check {
	lo, hi := 0, len(f.order)
	for lo < hi {
		mid := (lo + hi) / 2
		if l, _ := span_miss(&f.spans[f.order[mid]], at); l >= 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
sort_points :: proc(points: []Vec2d) -> []i32 {
	n := len(points)
	lo, hi := max(f64), min(f64)
	for p in points {
		lo = min(lo, p.y)
		hi = max(hi, p.y)
	}
	scale := 4294967295.0 / max(hi - lo, 1e-12)
	keys := non_zero_make([]u64, n, context.temp_allocator)
	other := non_zero_make([]u64, n, context.temp_allocator)
	counts: [3][2048]u32
	for p, i in points {
		k := u32((p.y - lo) * scale)
		keys[i] = u64(k) << 32 | u64(i)
		counts[0][k & 2047] += 1
		counts[1][k >> 11 & 2047] += 1
		counts[2][k >> 22] += 1
	}
	for pass in 0 ..< 3 {
		total: u32
		for &c in counts[pass] {
			v := c
			c = total
			total += v
		}
		s := uint(32 + pass * 11)
		#no_bounds_check for k in keys {
			b := k >> s & 2047
			other[counts[pass][b]] = k
			counts[pass][b] += 1
		}
		keys, other = other, keys
	}
	order := non_zero_make([]i32, n, context.temp_allocator)
	#no_bounds_check for k, i in keys {
		order[i] = i32(k & 0xffffffff)
	}
	return order
}

@(private)
region_fill :: proc(r: ^Region, allocator := context.allocator) #no_bounds_check {
	n := len(r.points)
	r.tris = non_zero_make([dynamic][3]i32, 0, n + n / 4 + 16, allocator)
	if n < 3 {
		return
	}
	straight := r.points
	turned := non_zero_make([dynamic]Vec2d, n, context.temp_allocator)
	#no_bounds_check for p, i in straight {
		turned[i] = {p.x * TILT.x - p.y * TILT.y, p.x * TILT.y + p.y * TILT.x}
	}
	r.points = turned
	defer r.points = straight
	order := sort_points(r.points[:])
	rank := non_zero_make([]i32, n, context.temp_allocator)
	for v, i in order {
		rank[v] = i32(i)
	}
	f := Filler {
		r    = r,
		free = -1,
	}
	f.nodes = non_zero_make([dynamic]Stack_Node, 0, n * 2 + 16, context.temp_allocator)
	f.spans = make([dynamic]Span, 0, 256, context.temp_allocator)
	f.order = make([dynamic]i32, 0, 256, context.temp_allocator)
	f.owner = non_zero_make([]i32, n, context.temp_allocator)
	for &o in f.owner {
		o = -1
	}
	release :: proc(f: ^Filler, i: i32) {
		last := i32(len(f.spans) - 1)
		for o, k in f.order {
			if o == i {
				ordered_remove(&f.order, k)
				break
			}
		}
		if i != last {
			for &o in f.order {
				if o == last {
					o = i
					break
				}
			}
			f.spans[i] = f.spans[last]
			f.owner[f.spans[i].left] = i
			f.owner[f.spans[i].right] = i
		}
		pop(&f.spans)
	}
	from_left :: proc(f: ^Filler, s: ^Span, v: i32) {
		if s.pending {
			mono_close(f, &s.a, v)
			s.a = s.b
			s.pending = false
		}
		mono_push(f, &s.a, v, false)
	}
	from_right :: proc(f: ^Filler, s: ^Span, v: i32) {
		if s.pending {
			mono_close(f, &s.b, v)
			s.pending = false
		}
		mono_push(f, &s.a, v, true)
	}
	for v in order {
		p, q := r.prev[v], r.next[v]
		if p < 0 || q < 0 {
			continue
		}
		at := r.points[v]
		up_next := rank[q] > rank[v]
		up_prev := rank[p] > rank[v]
		if up_next && up_prev {
			w := turn_of(r.points[p], at, r.points[q])
			if w >= 0 {
				s: Span
				s.a.top = -1
				s.b.top = -1
				span_side(&f, &s, p, v, p, false)
				span_side(&f, &s, v, v, q, true)
				mono_push(&f, &s.a, v, false)
				i := i32(len(f.spans))
				append(&f.spans, s)
				inject_at(&f.order, span_find(&f, at), i)
				f.owner[p] = i
				f.owner[v] = i
				continue
			}
			best := i32(-1)
			place := -1
			score := max(f64)
			near := span_find(&f, at)
			for k in max(near - 2, 0) ..< min(near + 2, len(f.order)) {
				l, h := span_miss(&f.spans[f.order[k]], at)
				if miss := max(-l, -h, 0); miss < score {
					score = miss
					best = f.order[k]
					place = k
				}
			}
			if best < 0 {
				continue
			}
			s := &f.spans[best]
			fresh: Span
			fresh.a.top = -1
			fresh.b.top = -1
			fresh.right, fresh.rx, fresh.ry, fresh.rs = s.right, s.rx, s.ry, s.rs
			span_side(&f, &fresh, p, v, p, false)
			if s.pending {
				fresh.a = s.b
				s.pending = false
				s.b.top = -1
				mono_push(&f, &s.a, v, true)
				mono_push(&f, &fresh.a, v, false)
			} else {
				h := f.nodes[s.a.top].v
				if s.a.right {
					fresh.a.top = node_new(&f, h, -1)
					mono_push(&f, &s.a, v, true)
					mono_push(&f, &fresh.a, v, false)
				} else {
					fresh.a = s.a
					s.a.top = node_new(&f, h, -1)
					mono_push(&f, &s.a, v, true)
					mono_push(&f, &fresh.a, v, false)
				}
			}
			span_side(&f, s, v, v, q, true)
			f.owner[v] = best
			i := i32(len(f.spans))
			f.owner[p] = i
			f.owner[fresh.right] = i
			append(&f.spans, fresh)
			inject_at(&f.order, place + 1, i)
			continue
		}
		if up_next && !up_prev {
			i := f.owner[p]
			if i < 0 {
				continue
			}
			s := &f.spans[i]
			from_right(&f, s, v)
			span_side(&f, s, v, v, q, true)
			f.owner[p] = -1
			f.owner[v] = i
			continue
		}
		if !up_next && up_prev {
			i := f.owner[v]
			if i < 0 {
				continue
			}
			s := &f.spans[i]
			from_left(&f, s, v)
			f.owner[v] = -1
			span_side(&f, s, p, v, p, false)
			f.owner[p] = i
			continue
		}
		il, ir := f.owner[v], f.owner[p]
		if il < 0 || ir < 0 {
			continue
		}
		if il == ir {
			s := &f.spans[il]
			mono_close(&f, &s.a, v)
			if s.pending {
				mono_close(&f, &s.b, v)
			}
			f.owner[v] = -1
			f.owner[p] = -1
			release(&f, il)
			continue
		}
		left, right := &f.spans[ir], &f.spans[il]
		from_right(&f, left, v)
		from_left(&f, right, v)
		left.b = right.a
		left.pending = true
		left.right, left.rx, left.ry, left.rs = right.right, right.rx, right.ry, right.rs
		f.owner[v] = -1
		f.owner[p] = -1
		f.owner[left.right] = ir
		release(&f, il)
	}
}

@(private)
TILT :: Vec2d{0.9393727128473789, 0.3428978074554514}

@(private)
THIN :: 3e-4

@(private)
tri_shape :: #force_inline proc "contextless" (a, b, c: Vec2d) -> (quality: f64, longest: int) {
	u, v, w := b - a, c - b, a - c
	l := [3]f64{u.x * u.x + u.y * u.y, v.x * v.x + v.y * v.y, w.x * w.x + w.y * w.y}
	longest = 0 if l[0] >= l[1] && l[0] >= l[2] else 1 if l[1] >= l[2] else 2
	quality = turn_of(a, b, c) / max(l[longest], 1e-30)
	return
}

@(private)
region_polish :: proc(r: ^Region) {
	Thin :: struct {
		key: u64,
		tri: i32,
	}
	edge :: #force_inline proc "contextless" (a, b: i32) -> u64 {
		return u64(u32(a)) << 32 | u64(u32(b))
	}
	home :: #force_inline proc "contextless" (key: u64) -> u64 {
		return key * 0x9e3779b97f4a7c15 >> 32
	}
	thin := make([dynamic]i32, 0, 256, context.temp_allocator)
	table := make([dynamic]Thin, 0, 1024, context.temp_allocator)
	flagged := make([]bool, len(r.points), context.temp_allocator)
	settled := make([]bool, len(r.tris), context.temp_allocator)
	pts := r.points[:]
	for _ in 0 ..< 4 {
		clear(&thin)
		#no_bounds_check for &t, i in r.tris {
			if settled[i] {
				continue
			}
			quality, k := tri_shape(pts[t[0]], pts[t[1]], pts[t[2]])
			if quality >= THIN {
				settled[i] = true
				continue
			}
			t = {t[k], t[(k + 1) % 3], t[(k + 2) % 3]}
			append(&thin, i32(i))
		}
		if len(thin) == 0 {
			return
		}
		size := 16
		for size < len(thin) * 2 {
			size *= 2
		}
		clear(&table)
		resize(&table, size)
		mask := u64(size - 1)
		slice.fill(flagged, false)
		#no_bounds_check for i in thin {
			t := r.tris[i]
			flagged[t[0]] = true
			flagged[t[1]] = true
			key := edge(t[0], t[1])
			h := home(key) & mask
			for table[h].key != 0 {
				h = (h + 1) & mask
			}
			table[h] = {key, i}
		}
		flips := 0
		#no_bounds_check for i in 0 ..< len(r.tris) {
			t := r.tris[i]
			f0, f1, f2 := flagged[t[0]], flagged[t[1]], flagged[t[2]]
			if int(f0) + int(f1) + int(f2) < 2 {
				continue
			}
			search: for k in 0 ..< 3 {
				b, a, d := t[k], t[(k + 1) % 3], t[(k + 2) % 3]
				if !flagged[a] || !flagged[b] {
					continue
				}
				key := edge(a, b)
				h := home(key) & mask
				for table[h].key != 0 && table[h].key != key {
					h = (h + 1) & mask
				}
				if table[h].key == 0 {
					continue
				}
				j := table[h].tri
				o := r.tris[j]
				if int(j) == i || o[0] != a || o[1] != b {
					continue
				}
				c := o[2]
				if c == d || turn_of(pts[a], pts[d], pts[c]) <= 0 || turn_of(pts[d], pts[b], pts[c]) <= 0 {
					continue
				}
				ca, cb := pts[a] - pts[c], pts[b] - pts[c]
				da, db := pts[a] - pts[d], pts[b] - pts[d]
				cross_c, dot_c := ca.x * cb.y - ca.y * cb.x, ca.x * cb.x + ca.y * cb.y
				cross_d, dot_d := db.x * da.y - db.y * da.x, da.x * db.x + da.y * db.y
				if cross_c * dot_d + dot_c * cross_d >= 0 {
					continue
				}
				r.tris[j] = {a, d, c}
				r.tris[i] = {d, b, c}
				settled[i] = false
				settled[j] = false
				flips += 1
				break search
			}
		}
		if flips == 0 {
			return
		}
	}
}
