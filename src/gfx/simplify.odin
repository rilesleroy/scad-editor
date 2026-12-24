package gfx

import "base:builtin"
import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:time"
import "z:core"

LOD_LEVELS :: 4
LOD_LEAST :: 2000

@(private)
CHUNK_TRIANGLES :: 2048
@(private)
LOD_ROUNDS :: 8
@(private)
SCAN_STEP :: 16384
@(private)
NONE :: max(u32)
@(private)
MAX_RING :: 40
@(private)
ON_CREASE :: u32(1) << 31

@(private)
LOD_REACH := [LOD_LEVELS]f32{3e-5, 1.2e-4, 5e-4, 2e-3}
@(private)
LOD_TURN := [LOD_LEVELS]f32{0.006, 0.010, 0.018, 0.04}
@(private)
LOD_FACING := [LOD_LEVELS]f32{0.95, 0.95, 0.90, 0.80}
@(private)
LOD_EASE := [?]f32{0.02, 0.25, 1, 1}

@(private)
Simplify_Phase :: enum u8 {
	Start,
	Weld,
	Count,
	Chunks,
	Done,
}

@(private)
Quadric :: struct {
	xx, xy, xz, yy, yz, zz: f64,
	x, y, z, c, w:          f64,
}

@(private)
Corner :: struct {
	wedge: u32,
	next:  u32,
}

@(private)
Move :: struct {
	point: u32,
	to:    u32,
}

@(private)
Simplifier :: struct {
	vertices: []core.Vertex,
	indices:  [dynamic]u32,
	out:      [dynamic]u32,
	weld:     []u32,
	table:    []u32,
	uses:     []u32,
	follow:   []u32,
	first:    [dynamic]u32,
	onward:   [dynamic]u32,
	turned:   []f32,
	local:    []u32,
	spot:     []u32,
	levels:   [LOD_LEVELS][]u32,
	errors:   [LOD_LEVELS]f32,
	reach:    f32,
	phase:    Simplify_Phase,
	at:       int,
	round:    int,
	idle:     int,
	level:    int,
	before:   int,
	busy:     time.Duration,
	steps:    int,
	slowest:  time.Duration,
	wedges:   [dynamic]u32,
	owner:    [dynamic]u32,
	spots:    [dynamic]u32,
	corners:  [dynamic]Corner,
	head:     [dynamic]u32,
	tail:     [dynamic]u32,
	quadrics: [dynamic]Quadric,
	moves:    [dynamic]Move,
	lean:     [dynamic]f32,
	locked:   [dynamic]bool,
	mark:     [dynamic]u32,
	stamp:    u32,
}

@(private)
simplify_begin :: proc(s: ^Simplifier) {
	n := len(s.vertices)
	size := 1024
	for size < n * 2 {
		size *= 2
	}
	s.table = make([]u32, size)
	s.weld = make([]u32, n)
	s.uses = make([]u32, n)
	s.follow = make([]u32, n)
	s.turned = make([]f32, n)
	s.local = make([]u32, n)
	s.spot = make([]u32, n)
	builtin.resize(&s.first, len(s.indices) / 3)
	mem.set(raw_data(s.first), 0xff, len(s.first) * size_of(u32))
	mem.set(raw_data(s.table), 0xff, size * size_of(u32))
	mem.set(raw_data(s.local), 0xff, n * size_of(u32))
	mem.set(raw_data(s.spot), 0xff, n * size_of(u32))
	s.phase = .Weld
}

@(private)
simplify_drop_scratch :: proc(s: ^Simplifier) {
	delete(s.vertices)
	delete(s.indices)
	delete(s.out)
	delete(s.weld)
	delete(s.table)
	delete(s.uses)
	delete(s.follow)
	delete(s.first)
	delete(s.onward)
	delete(s.moves)
	delete(s.turned)
	delete(s.local)
	delete(s.spot)
	delete(s.wedges)
	delete(s.owner)
	delete(s.spots)
	delete(s.corners)
	delete(s.head)
	delete(s.tail)
	delete(s.quadrics)
	delete(s.lean)
	delete(s.locked)
	delete(s.mark)
	s.vertices, s.weld, s.table, s.uses, s.follow, s.turned, s.local, s.spot = nil, nil, nil, nil, nil, nil, nil, nil
	s.indices, s.out, s.wedges, s.owner, s.spots, s.corners, s.head, s.tail = {}, {}, {}, {}, {}, {}, {}, {}
	s.quadrics, s.lean, s.locked, s.mark, s.first, s.onward, s.moves = {}, {}, {}, {}, {}, {}, {}
}

@(private)
simplify_free :: proc(s: ^Simplifier) {
	simplify_drop_scratch(s)
	for &l in s.levels {
		delete(l)
		l = nil
	}
}

@(private)
simplify_memory :: proc(s: ^Simplifier) -> int {
	n := len(s.vertices)
	return n * (size_of(core.Vertex) + 7 * 4) + len(s.table) * 4 + (cap(s.indices) + cap(s.out) + cap(s.first) + cap(s.onward)) * 4
}

@(private)
simplify_step :: proc(s: ^Simplifier, budget_ms: f64) -> (done: bool) {
	start := time.tick_now()
	last := start
	for s.phase != .Done {
		switch s.phase {
		case .Start:
			simplify_begin(s)
		case .Weld:
			weld_some(s)
		case .Count:
			count_some(s)
		case .Chunks:
			chunk_some(s)
		case .Done:
		}
		now := time.tick_now()
		s.slowest = max(s.slowest, time.tick_diff(last, now))
		s.steps += 1
		last = now
		if time.duration_milliseconds(time.tick_diff(start, now)) >= budget_ms {
			break
		}
	}
	s.busy += time.tick_diff(start, last)
	return s.phase == .Done
}

@(private)
weld_some :: proc(s: ^Simplifier) {
	mask := u32(len(s.table) - 1)
	stop := min(s.at + SCAN_STEP, len(s.vertices))
	#no_bounds_check for i in s.at ..< stop {
		p := s.vertices[i].pos + 0
		bits := transmute([3]u32)p
		h := (bits.x * 73856093) ~ (bits.y * 19349663) ~ (bits.z * 83492791)
		h = (h ~ (h >> 15)) * 0x2c1b3c6d
		h ~= h >> 13
		for {
			h &= mask
			found := s.table[h]
			if found == NONE {
				s.table[h] = u32(i)
				s.weld[i] = u32(i)
				break
			}
			if s.vertices[found].pos == p {
				s.weld[i] = found
				break
			}
			h += 1
		}
	}
	s.at = stop
	if stop == len(s.vertices) {
		s.phase = .Count
		s.at = 0
	}
}

@(private)
count_some :: proc(s: ^Simplifier) {
	if s.at == 0 {
		mem.zero_slice(s.uses)
	}
	stop := min(s.at + SCAN_STEP * 3, len(s.indices))
	#no_bounds_check for i in s.indices[s.at:stop] {
		s.uses[s.weld[i]] += 1
	}
	s.at = stop
	if stop == len(s.indices) {
		s.phase = .Chunks
		s.at = 0
		s.before = len(s.indices)
		clear(&s.out)
		clear(&s.onward)
	}
}

@(private)
chunk_some :: proc(s: ^Simplifier) {
	total := len(s.indices)
	size := CHUNK_TRIANGLES * 3
	if s.at == 0 && s.round & 1 == 1 && total > size {
		size = CHUNK_TRIANGLES / 2 * 3
	}
	stop := min(s.at + size, total)
	if total - stop < CHUNK_TRIANGLES {
		stop = total
	}
	simplify_chunk(s, s.indices[s.at:stop], s.first[s.at / 3:stop / 3])
	whole := s.at == 0 && stop == total
	s.at = stop
	if stop < total {
		return
	}
	s.indices, s.out = s.out, s.indices
	s.first, s.onward = s.onward, s.first
	s.at = 0
	s.round += 1
	s.phase = .Count
	left := len(s.indices)
	s.idle = s.idle + 1 if left * 20 > s.before * 19 else 0
	if !whole && s.round < LOD_ROUNDS && s.idle < 2 {
		return
	}
	s.levels[s.level] = make([]u32, left)
	copy(s.levels[s.level], s.indices[:])
	s.errors[s.level] = LOD_REACH[s.level] * s.reach
	s.level += 1
	s.round = 0
	s.idle = 0
	if s.level == LOD_LEVELS {
		s.phase = .Done
		simplify_drop_scratch(s)
	}
}

@(private)
quadric_plane :: #force_inline proc "contextless" (q: ^Quadric, normal, at: core.Vec3, weight: f32) {
	n := [3]f64{f64(normal.x), f64(normal.y), f64(normal.z)}
	d := -(n.x * f64(at.x) + n.y * f64(at.y) + n.z * f64(at.z))
	w := f64(weight)
	q.xx += w * n.x * n.x
	q.xy += w * n.x * n.y
	q.xz += w * n.x * n.z
	q.yy += w * n.y * n.y
	q.yz += w * n.y * n.z
	q.zz += w * n.z * n.z
	q.x += w * n.x * d
	q.y += w * n.y * d
	q.z += w * n.z * d
	q.c += w * d * d
	q.w += w
}

@(private)
quadric_sum :: #force_inline proc "contextless" (a, b: Quadric) -> Quadric {
	x := transmute([11]f64)a
	y := transmute([11]f64)b
	return transmute(Quadric)(x + y)
}

@(private)
quadric_error :: #force_inline proc "contextless" (q: ^Quadric, point: core.Vec3) -> f32 {
	p := [3]f64{f64(point.x), f64(point.y), f64(point.z)}
	e := p.x * (q.xx * p.x + 2 * (q.xy * p.y + q.xz * p.z + q.x)) + p.y * (q.yy * p.y + 2 * (q.yz * p.z + q.y)) + p.z * (q.zz * p.z + 2 * q.z) + q.c
	return f32(max(e, 0) / max(q.w, 1e-30))
}

@(private)
Ring :: struct {
	count:   int,
	corner:  [MAX_RING]u32,
	hub:     [MAX_RING]u32,
	ahead:   [MAX_RING]u32,
	behind:  [MAX_RING]u32,
	a:       [MAX_RING]u32,
	b:       [MAX_RING]u32,
	mate:    [MAX_RING]i32,
	feature: [MAX_RING]bool,
	sharp:   int,
}

@(private)
ring_read :: proc(s: ^Simplifier, u: u32, g: ^Ring) -> bool {
	g.count = 0
	g.sharp = 0
	#no_bounds_check {
		for c := s.head[u]; c != NONE; c = s.corners[c].next {
			t := c / 3 * 3
			if s.corners[t].wedge == NONE {
				continue
			}
			if g.count == MAX_RING {
				return false
			}
			k := c - t
			i := g.count
			g.corner[i] = c
			g.hub[i] = s.corners[c].wedge
			g.ahead[i] = s.corners[t + (k + 1) % 3].wedge
			g.behind[i] = s.corners[t + (k + 2) % 3].wedge
			g.a[i] = s.owner[g.ahead[i]]
			g.b[i] = s.owner[g.behind[i]]
			g.count += 1
		}
		for i in 0 ..< g.count {
			g.mate[i] = -1
			for j in 0 ..< g.count {
				if g.b[j] == g.a[i] {
					if g.mate[i] >= 0 {
						return false
					}
					g.mate[i] = i32(j)
				}
				if j != i && g.a[j] == g.a[i] {
					return false
				}
			}
			j := g.mate[i]
			if j < 0 {
				return false
			}
			g.feature[i] = g.hub[i] != g.hub[j] || g.ahead[i] != g.behind[j]
			g.sharp += 1 if g.feature[i] else 0
		}
	}
	return g.count >= 3
}

@(private)
between :: #force_inline proc "contextless" (a, b: core.Vec3) -> f32 {
	return math.sqrt(max(0, 2 - 2 * linalg.dot(a, b)))
}

@(private)
simplify_chunk :: proc(s: ^Simplifier, indices, first: []u32) {
	clear(&s.wedges)
	clear(&s.owner)
	clear(&s.spots)
	n := len(indices)
	builtin.resize(&s.corners, n)
	verts := s.vertices
	origin := verts[indices[0]].pos
	#no_bounds_check for i, at in indices {
		w := s.local[i]
		if w == NONE {
			w = u32(len(s.wedges))
			s.local[i] = w
			append(&s.wedges, i)
			home := s.weld[i]
			p := s.spot[home]
			if p == NONE {
				p = u32(len(s.spots))
				s.spot[home] = p
				append(&s.spots, home)
			}
			append(&s.owner, p)
		}
		s.corners[at].wedge = w
	}
	spots := len(s.spots)
	builtin.resize(&s.head, spots)
	builtin.resize(&s.tail, spots)
	builtin.resize(&s.quadrics, spots)
	builtin.resize(&s.lean, spots)
	builtin.resize(&s.locked, spots)
	builtin.resize(&s.mark, spots)
	mem.zero_slice(s.quadrics[:])
	mem.zero_slice(s.mark[:])
	s.stamp = 0
	#no_bounds_check for p in 0 ..< spots {
		s.head[p] = NONE
		s.tail[p] = NONE
		s.lean[p] = s.turned[s.spots[p]]
		s.locked[p] = false
		s.mark[p] = s.uses[s.spots[p]]
	}
	place :: #force_inline proc "contextless" (s: ^Simplifier, wedge: u32) -> core.Vec3 {
		#no_bounds_check return s.vertices[s.wedges[wedge]].pos
	}
	#no_bounds_check for c in 0 ..< u32(n) {
		p := s.owner[s.corners[c].wedge]
		s.corners[c].next = s.head[p]
		if s.head[p] == NONE {
			s.tail[p] = c
		}
		s.head[p] = c
		s.mark[p] -= 1
	}
	#no_bounds_check for p in 0 ..< spots {
		s.locked[p] = s.mark[p] != 0
		s.mark[p] = 0
	}
	#no_bounds_check for t := 0; t < n; t += 3 {
		one := &verts[indices[t]]
		for i in indices[t + 1:t + 3] {
			if verts[i].node != one.node || verts[i].material != one.material {
				for c in s.corners[t:t + 3] {
					s.locked[s.owner[c.wedge]] = true
				}
			}
		}
		a, b, c := place(s, s.corners[t].wedge) - origin, place(s, s.corners[t + 1].wedge) - origin, place(s, s.corners[t + 2].wedge) - origin
		m := linalg.cross(b - a, c - a)
		area := linalg.length(m)
		if area <= 0 {
			continue
		}
		m /= area
		for k in 0 ..< 3 {
			quadric_plane(&s.quadrics[s.owner[s.corners[t + k].wedge]], m, a, area)
		}
	}
	g: Ring = ---
	for p in 0 ..< u32(spots) {
		if s.locked[p] {
			continue
		}
		if !ring_read(s, p, &g) || (g.sharp != 0 && g.sharp != 2) {
			s.locked[p] = true
			continue
		}
		#no_bounds_check for i in 0 ..< g.count {
			if !g.feature[i] {
				continue
			}
			for side in ([2]int{i, int(g.mate[i])}) {
				a, b, c := place(s, g.hub[side]) - origin, place(s, g.ahead[side]) - origin, place(s, g.behind[side]) - origin
				m := linalg.normalize0(linalg.cross(b - a, c - a))
				e := (b if side == i else c) - a
				out := linalg.normalize0(linalg.cross(e, m))
				quadric_plane(&s.quadrics[p], out, a, linalg.dot(e, e))
			}
		}
	}
	reach := LOD_REACH[s.level] * s.reach
	turn := LOD_TURN[s.level]
	for ease, pass in LOD_EASE {
		changed := 0
		for p in 0 ..< u32(spots) {
			if !s.locked[p] && s.head[p] != NONE && ring_read(s, p, &g) && collapse(s, p, &g, first, reach * ease, turn, origin) {
				changed += 1
			}
		}
		if pass == len(LOD_EASE) - 1 && changed * 50 > spots {
			for p in 0 ..< u32(spots) {
				if !s.locked[p] && s.head[p] != NONE && ring_read(s, p, &g) {
					collapse(s, p, &g, first, reach, turn, origin)
				}
			}
		}
	}
	#no_bounds_check for t := 0; t < n; t += 3 {
		if s.corners[t].wedge != NONE {
			append(&s.out, s.wedges[s.corners[t].wedge], s.wedges[s.corners[t + 1].wedge], s.wedges[s.corners[t + 2].wedge])
			append(&s.onward, first[t / 3])
		}
	}
	#no_bounds_check for p in 0 ..< spots {
		home := s.spots[p]
		s.spot[home] = NONE
		s.turned[home] = s.lean[p]
	}
	#no_bounds_check for w in s.wedges {
		s.local[w] = NONE
	}
}

@(private)
collapse :: proc(s: ^Simplifier, u: u32, g: ^Ring, first: []u32, reach, turn: f32, origin: core.Vec3) -> bool {
	Choice :: struct {
		cost: f32,
		edge: i32,
	}
	best: [4]Choice
	count := 0
	#no_bounds_check {
		for i in 0 ..< g.count {
			if g.sharp > 0 && !g.feature[i] {
				continue
			}
			v := g.a[i]
			q := quadric_sum(s.quadrics[u], s.quadrics[v])
			cost := math.sqrt(quadric_error(&q, s.vertices[s.spots[v]].pos - origin))
			if !(cost <= reach) {
				continue
			}
			at := count if count < len(best) else len(best) - 1
			if count == len(best) && best[at].cost <= cost {
				continue
			}
			for at > 0 && best[at - 1].cost > cost {
				best[at] = best[at - 1]
				at -= 1
			}
			best[at] = {cost, i32(i)}
			count = min(count + 1, len(best))
		}
		for choice in best[:count] {
			if lean, ok := collapse_fits(s, u, g, int(choice.edge), turn); ok && points_fit(s, u, g, int(choice.edge), first, reach) {
				collapse_apply(s, u, g, int(choice.edge), first, lean)
				return true
			}
		}
	}
	return false
}

@(private)
collapse_fits :: proc(s: ^Simplifier, u: u32, g: ^Ring, edge: int, turn: f32) -> (lean: f32, ok: bool) {
	#no_bounds_check {
		v := g.a[edge]
		other := int(g.mate[edge])
		s.stamp += 1
		for i in 0 ..< g.count {
			s.mark[g.a[i]] = s.stamp
		}
		shared, size := 0, 0
		for c := s.head[v]; c != NONE; c = s.corners[c].next {
			t := c / 3 * 3
			if s.corners[t].wedge == NONE {
				continue
			}
			size += 1
			if s.mark[s.owner[s.corners[t + (c - t + 1) % 3].wedge]] == s.stamp {
				shared += 1
			}
		}
		if s.locked[v] {
			if shared > 2 {
				return
			}
		} else if shared != 2 {
			return
		}
		if size + g.count - 4 > MAX_RING - 8 {
			return
		}
		at := s.vertices[s.spots[u]].pos
		to := s.vertices[s.spots[v]].pos
		near := [2]f32{max(f32), max(f32)}
		worst := [2]f32{}
		for i in 0 ..< g.count {
			if i == edge || i == other {
				continue
			}
			side := 0 if g.hub[i] == g.hub[edge] else 1
			if side == 1 && g.hub[i] != g.hub[other] {
				return
			}
			target := g.ahead[edge] if side == 0 else g.behind[other]
			x, y := &s.vertices[s.wedges[g.ahead[i]]], &s.vertices[s.wedges[g.behind[i]]]
			hub, swap := &s.vertices[s.wedges[g.hub[i]]], &s.vertices[s.wedges[target]]
			if hub.node != swap.node || hub.material != swap.material {
				return
			}
			old := linalg.cross(x.pos - at, y.pos - at)
			new := linalg.cross(x.pos - to, y.pos - to)
			size_old, size_new := linalg.length(old), linalg.length(new)
			long := max(linalg.dot(x.pos - to, x.pos - to), linalg.dot(y.pos - to, y.pos - to), linalg.dot(x.pos - y.pos, x.pos - y.pos))
			if size_new <= long * 0.01 && size_new * max(linalg.dot(x.pos - at, x.pos - at), linalg.dot(y.pos - at, y.pos - at)) <= size_old * long {
				return
			}
			new /= size_new
			if linalg.dot(new, old) < 0.5 * size_old {
				return
			}
			facing := min(linalg.dot(new, swap.normal), linalg.dot(new, x.normal), linalg.dot(new, y.normal))
			if facing < LOD_FACING[s.level] {
				if facing < min(linalg.dot(old, hub.normal), linalg.dot(old, x.normal), linalg.dot(old, y.normal)) / max(size_old, 1e-30) - 1e-3 {
					return
				}
			}
			e0, e1, e2 := x.pos - to, y.pos - to, at - to
			d00, d01, d11 := linalg.dot(e0, e0), linalg.dot(e0, e1), linalg.dot(e1, e1)
			d20, d21 := linalg.dot(e2, e0), linalg.dot(e2, e1)
			under := d00 * d11 - d01 * d01
			if under <= 0 {
				return
			}
			b0 := (d11 * d20 - d01 * d21) / under
			b1 := (d00 * d21 - d01 * d20) / under
			b2 := 1 - b0 - b1
			out := max(-b0, -b1, -b2, 0)
			if out < near[side] {
				near[side] = out
				b0, b1, b2 = max(b0, 0), max(b1, 0), max(b2, 0)
				mixed := linalg.normalize0(x.normal * b0 + y.normal * b1 + swap.normal * b2)
				worst[side] = between(mixed, hub.normal)
			}
		}
		lean = max(worst[0], worst[1]) + s.lean[u]
		return max(lean, s.lean[v]), lean <= turn
	}
}

@(private)
Facet :: struct {
	a, ab, ac, n:  core.Vec3,
	d00, d01, d11: f32,
	inverse:       f32,
	triangle:      u32,
}

@(private)
edge_gap :: #force_inline proc "contextless" (e, p: core.Vec3) -> f32 {
	d := p - e * clamp(linalg.dot(p, e) / max(linalg.dot(e, e), 1e-30), 0, 1)
	return linalg.dot(d, d)
}

@(private)
facet_gap :: #force_inline proc "contextless" (f: ^Facet, point: core.Vec3) -> f32 {
	p := point - f.a
	x, y := linalg.dot(p, f.ab), linalg.dot(p, f.ac)
	b := (f.d11 * x - f.d01 * y) * f.inverse
	c := (f.d00 * y - f.d01 * x) * f.inverse
	if b >= 0 && c >= 0 && b + c <= 1 {
		h := linalg.dot(p, f.n)
		return h * h
	}
	return min(edge_gap(f.ab, p), edge_gap(f.ac, p), edge_gap(f.ac - f.ab, p - f.ab))
}

@(private)
points_fit :: proc(s: ^Simplifier, u: u32, g: ^Ring, edge: int, first: []u32, reach: f32) -> bool {
	facets: [MAX_RING]Facet = ---
	count := 0
	clear(&s.moves)
	other := int(g.mate[edge])
	#no_bounds_check {
		to := s.vertices[s.spots[g.a[edge]]].pos
		for i in 0 ..< g.count {
			if i == edge || i == other {
				continue
			}
			ab := s.vertices[s.wedges[g.ahead[i]]].pos - to
			ac := s.vertices[s.wedges[g.behind[i]]].pos - to
			f := Facet {
				a        = to,
				ab       = ab,
				ac       = ac,
				n        = linalg.normalize0(linalg.cross(ab, ac)),
				d00      = linalg.dot(ab, ab),
				d01      = linalg.dot(ab, ac),
				d11      = linalg.dot(ac, ac),
				triangle = g.corner[i] / 3,
			}
			f.inverse = 1 / max(f.d00 * f.d11 - f.d01 * f.d01, 1e-30)
			facets[count] = f
			count += 1
		}
		limit := reach * reach
		here := s.vertices[s.spots[u]].pos
		away := here
		for i in 0 ..< g.count {
			if g.sharp == 2 && g.feature[i] && i != edge {
				away = s.vertices[s.spots[g.a[i]]].pos
			}
		}
		for i in -1 ..< g.count {
			point := s.spots[u] | (ON_CREASE if g.sharp == 2 else 0) if i < 0 else first[g.corner[i] / 3]
			for point != NONE {
				p := s.vertices[point &~ ON_CREASE].pos
				if g.sharp == 2 && point & ON_CREASE != 0 && edge_gap(away - to, p - to) > limit {
					if min(edge_gap(to - here, p - here), edge_gap(away - here, p - here)) <= limit {
						return false
					}
				}
				least := max(f32)
				at: u32
				for &f in facets[:count] {
					if d := facet_gap(&f, p); d < least {
						least, at = d, f.triangle
					}
				}
				if !(least <= limit) {
					return false
				}
				append(&s.moves, Move{point, at})
				point = NONE if i < 0 else s.follow[point &~ ON_CREASE]
			}
		}
	}
	return true
}

@(private)
collapse_apply :: proc(s: ^Simplifier, u: u32, g: ^Ring, edge: int, first: []u32, lean: f32) {
	#no_bounds_check {
		v := g.a[edge]
		other := int(g.mate[edge])
		for i in 0 ..< g.count {
			first[g.corner[i] / 3] = NONE
			if i == edge || i == other {
				s.corners[g.corner[i] / 3 * 3].wedge = NONE
				continue
			}
			s.corners[g.corner[i]].wedge = g.ahead[edge] if g.hub[i] == g.hub[edge] else g.behind[other]
		}
		for m in s.moves {
			s.follow[m.point &~ ON_CREASE] = first[m.to]
			first[m.to] = m.point
		}
		s.corners[s.tail[v]].next = s.head[u]
		s.tail[v] = s.tail[u]
		s.head[u] = NONE
		s.quadrics[v] = quadric_sum(s.quadrics[u], s.quadrics[v])
		s.lean[v] = lean
		if intrinsics.expect(s.stamp > max(u32) - 8, false) {
			s.stamp = 0
			mem.zero_slice(s.mark[:])
		}
	}
}

simplified :: proc(vertices: []core.Vertex, indices: []u32, level: int, allocator := context.allocator) -> (out: []u32, error: f32) {
	context.allocator = allocator
	s: Simplifier
	s.vertices = make([]core.Vertex, len(vertices))
	copy(s.vertices, vertices)
	append(&s.indices, ..indices)
	bounds := core.EMPTY_AABB
	for v in vertices {
		core.aabb_add(&bounds, v.pos)
	}
	s.reach = linalg.length(bounds.max - bounds.min)
	for !simplify_step(&s, 1e9) {}
	out, error = s.levels[level], s.errors[level]
	s.levels[level] = nil
	simplify_free(&s)
	return
}
