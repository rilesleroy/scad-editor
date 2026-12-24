package ecad

import "core:math"
import "z:core"

TRACE_TOP :: f32(0.036)
ZONE_TOP :: f32(0.034)
SILK_TOP :: f32(0.042)
OPENING_TOP :: f32(0.006)
MASK_OPENING :: f32(0.05)

@(private)
Writer :: struct {
	mesh: ^core.Mesh,
	half: f32,
	sign: f32,
}

@(private)
Skin :: struct {
	material: u32,
	node:     u32,
}

@(private)
block :: proc(m: ^core.Mesh, nv, ni: int) -> (v: []core.Vertex, idx: []u32, base: u32) {
	v0, i0 := len(m.vertices), len(m.indices)
	if v0 + nv > cap(m.vertices) {
		reserve(&m.vertices, max(cap(m.vertices) * 2, v0 + nv))
	}
	if i0 + ni > cap(m.indices) {
		reserve(&m.indices, max(cap(m.indices) * 2, i0 + ni))
	}
	non_zero_resize(&m.vertices, v0 + nv)
	non_zero_resize(&m.indices, i0 + ni)
	return m.vertices[v0:], m.indices[i0:], u32(v0)
}

@(private)
tri :: #force_inline proc "contextless" (idx: []u32, at: ^int, flip: bool, a, b, c: u32) #no_bounds_check {
	k := at^
	idx[k] = a
	idx[k + 1] = c if flip else b
	idx[k + 2] = b if flip else c
	at^ = k + 3
}

@(private)
Ring :: struct {
	p: [72]core.Vec2,
	n: [72]core.Vec2,
	count: int,
}

@(private)
Trig :: struct {
	c, s: f32,
}

@(private)
quarter_step :: proc "contextless" (steps: int) -> Trig {
	a := f32(math.PI / 2) / f32(steps)
	return {math.cos(a), math.sin(a)}
}

@(private)
ring_shape :: proc "contextless" (ring: ^Ring, s: Shape, steps: int, trig: Trig, square_start: bool) #no_bounds_check {
	v := core.Vec2{-s.u.y, s.u.x}
	n := 0
	if s.r < 1e-6 {
		d := f32(0.70710678)
		ex, ey := s.u * s.h.x, v * s.h.y
		ring.p[0], ring.n[0] = s.c + ex - ey, (s.u - v) * d
		ring.p[1], ring.n[1] = s.c + ex + ey, (s.u + v) * d
		ring.p[2], ring.n[2] = s.c - ex + ey, (v - s.u) * d
		ring.p[3], ring.n[3] = s.c - ex - ey, -(s.u + v) * d
		ring.count = 4
		return
	}
	flat_y := s.h.y < 1e-6
	flat_x := s.h.x < 1e-6
	d := -v
	for corner in 0 ..< 4 {
		cx := s.h.x if corner == 0 || corner == 1 else -s.h.x
		cy := s.h.y if corner == 1 || corner == 2 else -s.h.y
		o := s.c + s.u * cx + v * cy
		if square_start && corner >= 2 {
			d = v if corner == 2 else -v
			ring.p[n] = o + d * s.r
			ring.n[n] = d
			n += 1
			continue
		}
		switch corner {
		case 0:
			d = -v
		case 1:
			d = s.u
		case 2:
			d = v
		case 3:
			d = -s.u
		}
		last := steps + 1
		if (corner == 0 || corner == 2) && flat_y || (corner == 1 || corner == 3) && flat_x {
			last = steps
		}
		for _ in 0 ..< last {
			ring.p[n] = o + d * s.r
			ring.n[n] = d
			n += 1
			d = {d.x * trig.c - d.y * trig.s, d.x * trig.s + d.y * trig.c}
		}
	}
	ring.count = n
}

@(private)
slab :: proc(w: ^Writer, ring: ^Ring, top, bevel: f32, skin: Skin, walls: bool) #no_bounds_check {
	n := ring.count
	flip := w.sign < 0
	zt := w.sign * (w.half + top)
	zb := w.sign * w.half
	nv := n * 3 if walls else n
	ni := (n - 2) * 3 + (n * 6 if walls else 0)
	v, idx, base := block(w.mesh, nv, ni)
	at := 0
	for i in 0 ..< n {
		v[i] = {{ring.p[i].x, ring.p[i].y, zt}, skin.material, {0, 0, w.sign}, skin.node}
	}
	lo, hi := 1, n - 1
	prev := 0
	for lo < hi {
		tri(idx, &at, flip, base + u32(prev), base + u32(lo), base + u32(hi))
		prev = lo
		lo += 1
		if lo < hi {
			tri(idx, &at, flip, base + u32(prev), base + u32(lo), base + u32(hi))
			prev = hi
			hi -= 1
		}
	}
	if !walls {
		return
	}
	for i in 0 ..< n {
		p, d := ring.p[i], ring.n[i]
		normal := core.Vec3{d.x * 0.8, d.y * 0.8, w.sign * 0.6}
		q := p + d * bevel
		v[n + i] = {{p.x, p.y, zt}, skin.material, normal, skin.node}
		v[n * 2 + i] = {{q.x, q.y, zb}, skin.material, normal, skin.node}
	}
	for i in 0 ..< n {
		j := i + 1 if i + 1 < n else 0
		a, b := base + u32(n + i), base + u32(n + j)
		c, d := base + u32(n * 2 + i), base + u32(n * 2 + j)
		tri(idx, &at, flip, c, d, b)
		tri(idx, &at, flip, c, b, a)
	}
}

@(private)
hole_ring :: proc(ring: ^Ring, at: core.Vec2, d: f32) {
	buf: [72]core.Vec2
	n := shape_outline(shape_disc(at, d / 2), 0, HOLE_TOLERANCE, true, buf[:])
	ring.count = n
	for i in 0 ..< n {
		ring.p[i] = buf[i]
		e := buf[i] - at
		ring.n[i] = e / max(math.sqrt(e.x * e.x + e.y * e.y), 1e-6)
	}
}

HOLE_TOLERANCE :: f32(0.012)

@(private)
annulus :: proc(w: ^Writer, outer, inner: ^Ring, matched: bool, center: core.Vec2, top, bevel: f32, skin, barrel: Skin) {
	no, ni := outer.count, inner.count
	flip := w.sign < 0
	zt := w.sign * (w.half + top)
	zb := w.sign * w.half
	v, idx, base := block(w.mesh, no * 3 + ni * 3, (no + ni) * 3 + no * 6 + ni * 6)
	at := 0
	for i in 0 ..< no {
		p, d := outer.p[i], outer.n[i]
		q := p + d * bevel
		normal := core.Vec3{d.x * 0.8, d.y * 0.8, w.sign * 0.6}
		v[i] = {{p.x, p.y, zt}, skin.material, {0, 0, w.sign}, skin.node}
		v[no + i] = {{p.x, p.y, zt}, skin.material, normal, skin.node}
		v[no * 2 + i] = {{q.x, q.y, zb}, skin.material, normal, skin.node}
	}
	b1 := base + u32(no * 3)
	for i in 0 ..< ni {
		p, d := inner.p[i], inner.n[i]
		v[no * 3 + i] = {{p.x, p.y, zt}, skin.material, {0, 0, w.sign}, skin.node}
		v[no * 3 + ni + i] = {{p.x, p.y, zt}, barrel.material, {-d.x, -d.y, 0}, barrel.node}
		v[no * 3 + ni * 2 + i] = {{p.x, p.y, zb}, barrel.material, {-d.x, -d.y, 0}, barrel.node}
	}
	if matched {
		for i in 0 ..< no {
			j := (i + 1) % no
			tri(idx, &at, flip, base + u32(i), base + u32(j), b1 + u32(j))
			tri(idx, &at, flip, base + u32(i), b1 + u32(j), b1 + u32(i))
		}
	} else {
		angle_of :: proc(p, c: core.Vec2) -> f32 {
			return math.atan2(p.y - c.y, p.x - c.x)
		}
		first_angle := angle_of(outer.p[0], center)
		start := 0
		best := max(f32)
		for i in 0 ..< ni {
			a := angle_of(inner.p[i], center) - first_angle
			a = abs(a - math.round(a / math.TAU) * math.TAU)
			if a < best {
				best = a
				start = i
			}
		}
		turned :: proc(p, c: core.Vec2, zero: f32, last: f32) -> f32 {
			a := math.atan2(p.y - c.y, p.x - c.x) - zero
			for a < last - 1e-4 {
				a += math.TAU
			}
			return a
		}
		i, j := 0, 0
		ao, ai := f32(0), f32(0)
		for i < no || j < ni {
			next_o := turned(outer.p[(i + 1) % no], center, first_angle, ao) if i < no else max(f32)
			next_i := turned(inner.p[(start + j + 1) % ni], center, first_angle, ai) if j < ni else max(f32)
			o := base + u32(i % no)
			n := b1 + u32((start + j) % ni)
			if next_o <= next_i {
				tri(idx, &at, flip, o, base + u32((i + 1) % no), n)
				ao = next_o
				i += 1
			} else {
				tri(idx, &at, flip, o, b1 + u32((start + j + 1) % ni), n)
				ai = next_i
				j += 1
			}
		}
	}
	for i in 0 ..< no {
		j := (i + 1) % no
		a, b := base + u32(no + i), base + u32(no + j)
		c, d := base + u32(no * 2 + i), base + u32(no * 2 + j)
		tri(idx, &at, flip, c, d, b)
		tri(idx, &at, flip, c, b, a)
	}
	for i in 0 ..< ni {
		j := (i + 1) % ni
		a, b := b1 + u32(ni + i), b1 + u32(ni + j)
		c, d := b1 + u32(ni * 2 + i), b1 + u32(ni * 2 + j)
		tri(idx, &at, flip, c, b, d)
		tri(idx, &at, flip, c, a, b)
	}
}

@(private)
Skins :: struct {
	mask, raised, gold, fr4, silk, lit: u32,
}

@(private)
board_skins :: proc(b: ^core.Board_Out) -> (s: Skins) {
	mask := b.mask
	if mask == 0 {
		mask = builtin_material("mask_black")
	}
	s.mask = u32(mask)
	s.raised = u32(b.mask_copper) if b.mask_copper != 0 else s.mask
	s.gold = u32(builtin_material("gold"))
	s.fr4 = u32(builtin_material("fr4"))
	s.silk = u32(builtin_material("silk"))
	s.lit = u32(builtin_material("led"))
	return
}

board_mesh :: proc(b: ^core.Board_Out, highlight_net: int, allocator := context.allocator) -> core.Mesh {
	context.allocator = context.temp_allocator
	m: core.Mesh
	m.vertices = make([dynamic]core.Vertex, 0, 4096 + len(b.traces) * 48 + len(b.pads) * 48 + len(b.vias) * 200, allocator)
	m.indices = make([dynamic]u32, 0, 8192 + len(b.traces) * 90 + len(b.pads) * 100 + len(b.vias) * 500, allocator)
	skins := board_skins(b)
	half := board_thickness(b) / 2
	outline := outline_loops(b)
	drills := board_drills(b)
	substrate(&m, b, outline, drills, half, skins, highlight_net)
	layers := board_layers(b)
	steps_trig: [17]Trig
	for i in 1 ..< len(steps_trig) {
		steps_trig[i] = quarter_step(i)
	}
	ring, inner: Ring
	for side in 0 ..< 2 {
		layer := 0 if side == 0 else layers - 1
		if side == 1 && layers == 1 {
			continue
		}
		w := Writer{&m, half, 1 if side == 0 else -1}
		for &z, zi in b.zones {
			if z.layer == layer {
				lit := highlight_net >= 0 && z.net == highlight_net
				zone_slab(&w, b, zi, outline, {skins.lit if lit else skins.raised, u32(z.node)})
			}
		}
		for &t, ti in b.traces {
			width := trace_width(&t)
			if t.layer != layer || width <= 0 {
				continue
			}
			lit := highlight_net >= 0 && t.net == highlight_net
			skin := Skin{skins.lit if lit else skins.raised, u32(t.node)}
			steps := arc_steps(width / 2, 0.012)
			prev: core.Vec2
			have, drawn := false, false
			lift := TRACE_TOP + f32(ti & 7) * 0.0002
			for p, k in t.path {
				if !is_finite(p) {
					continue
				}
				if have && (p != prev || k == len(t.path) - 1 && !drawn) {
					ring_shape(&ring, shape_segment(prev, p, width / 2), steps, steps_trig[steps], drawn)
					slab(&w, &ring, lift, 0.015, skin, true)
					drawn = true
				}
				prev = p
				have = true
			}
		}
	}
	for &p in b.pads {
		if !pad_usable(&p) || !pad_plated(&p) {
			continue
		}
		lit := highlight_net >= 0 && p.net == highlight_net
		skin := Skin{skins.lit if lit else skins.gold, u32(pad_node(b, &p))}
		s := shape_pad(&p)
		steps := arc_steps(max(s.r, 0.02), 0.012)
		wide := s
		wide.r += MASK_OPENING
		wide_steps := arc_steps(wide.r, 0.02)
		for side in 0 ..< 2 {
			if !p.through && int(p.side) != side {
				continue
			}
			w := Writer{&m, half, 1 if side == 0 else -1}
			if p.through && p.drill > 0 {
				ring_shape(&ring, s, steps, steps_trig[steps], false)
				hole_ring(&inner, p.at, p.drill)
				annulus(&w, &ring, &inner, false, p.at, PAD_TOP, 0.01, skin, skin)
				continue
			}
			ring_shape(&ring, wide, wide_steps, steps_trig[wide_steps], false)
			slab(&w, &ring, OPENING_TOP, 0, {skins.fr4, skin.node}, false)
			ring_shape(&ring, s, steps, steps_trig[steps], false)
			slab(&w, &ring, PAD_TOP, 0.01, skin, true)
		}
	}
	for &v in b.vias {
		if !via_usable(&v) {
			continue
		}
		lit := highlight_net >= 0 && v.net == highlight_net
		skin := Skin{skins.lit if lit else skins.gold, u32(v.node)}
		solid := v.drill <= 0 || v.drill >= v.d
		if !solid {
			hole_ring(&inner, v.at, v.drill)
			ring = inner
			for i in 0 ..< ring.count {
				ring.p[i] = v.at + ring.n[i] * v.d / 2
			}
		} else if v.drill < v.d {
			steps := arc_steps(v.d / 2, 0.012)
			ring_shape(&ring, shape_disc(v.at, v.d / 2), steps, steps_trig[steps], false)
		} else {
			continue
		}
		for side in 0 ..< 2 {
			w := Writer{&m, half, 1 if side == 0 else -1}
			if solid {
				slab(&w, &ring, PAD_TOP - 0.004, 0.01, skin, true)
			} else {
				annulus(&w, &ring, &inner, true, v.at, PAD_TOP - 0.004, 0.01, skin, skin)
			}
		}
	}
	for s in silk_strokes(b) {
		w := Writer{&m, half, 1 if s.side == .Top else -1}
		if s.a == s.b {
			ring_shape(&ring, shape_disc(s.a, s.width / 2), 3, steps_trig[3], false)
		} else {
			ring_shape(&ring, shape_segment(s.a, s.b, s.width / 2), 1, steps_trig[1], false)
		}
		slab(&w, &ring, SILK_TOP, 0, {skins.silk, u32(s.node)}, false)
	}
	m.bounds = core.EMPTY_AABB
	#no_bounds_check for &v in m.vertices {
		core.aabb_add(&m.bounds, v.pos)
	}
	return m
}

substrate_mesh :: proc(b: ^core.Board_Out, allocator := context.allocator) -> core.Mesh {
	m: core.Mesh
	m.vertices = make([dynamic]core.Vertex, 0, 1024, allocator)
	m.indices = make([dynamic]u32, 0, 4096, allocator)
	context.allocator = context.temp_allocator
	substrate(&m, b, outline_loops(b), board_drills(b), board_thickness(b) / 2, board_skins(b), -1)
	m.bounds = core.EMPTY_AABB
	for &v in m.vertices {
		core.aabb_add(&m.bounds, v.pos)
	}
	return m
}

@(private)
edge_normals :: proc(r: ^Region, allocator := context.temp_allocator) -> []core.Vec2 {
	out := make([]core.Vec2, len(r.points), allocator)
	for i in 0 ..< len(r.points) {
		j := r.next[i]
		if j < 0 {
			continue
		}
		d := r.points[j] - r.points[i]
		l := math.sqrt(d.x * d.x + d.y * d.y)
		if l > 1e-9 {
			out[i] = {f32(d.y / l), f32(-d.x / l)}
		}
	}
	return out
}

@(private)
zone_slab :: proc(w: ^Writer, b: ^core.Board_Out, zi: int, outline: [][]core.Vec2, skin: Skin) {
	r := zone_region(b, zi, outline, true)
	n := len(r.points)
	if n < 3 {
		return
	}
	normals := edge_normals(&r)
	edges := 0
	for i in 0 ..< n {
		edges += 1 if r.next[i] >= 0 else 0
	}
	v, idx, base := block(w.mesh, n * 3, len(r.tris) * 3 + edges * 6)
	flip := w.sign < 0
	zt := w.sign * (w.half + ZONE_TOP)
	zb := w.sign * w.half
	at := 0
	un := u32(n)
	#no_bounds_check for i in 0 ..< n {
		p := core.Vec2{f32(r.points[i].x), f32(r.points[i].y)}
		d := normals[i]
		if r.prev[i] >= 0 {
			d += normals[r.prev[i]]
		}
		l := math.sqrt(d.x * d.x + d.y * d.y)
		d = d / l if l > 1e-4 else normals[i]
		q := p + d * 0.015
		normal := core.Vec3{d.x * 0.8, d.y * 0.8, w.sign * 0.6}
		v[i] = {{p.x, p.y, zt}, skin.material, {0, 0, w.sign}, skin.node}
		v[n + i] = {{p.x, p.y, zt}, skin.material, normal, skin.node}
		v[n * 2 + i] = {{q.x, q.y, zb}, skin.material, normal, skin.node}
	}
	for t in r.tris {
		tri(idx, &at, flip, base + u32(t[0]), base + u32(t[1]), base + u32(t[2]))
	}
	for i in 0 ..< n {
		if r.next[i] < 0 {
			continue
		}
		s, e := u32(i), u32(r.next[i])
		tri(idx, &at, flip, base + un * 2 + s, base + un * 2 + e, base + un + e)
		tri(idx, &at, flip, base + un * 2 + s, base + un + e, base + un + s)
	}
}

@(private)
substrate :: proc(m: ^core.Mesh, b: ^core.Board_Out, outline: [][]core.Vec2, drills: []Drill, half: f32, skins: Skins, highlight: int) {
	cuts := cuts_make(len(drills))
	for d, i in drills {
		cuts_shape(&cuts, shape_disc(d.at, d.d / 2), 0, HOLE_TOLERANCE, i)
	}
	r := region_build(outline, nil, &cuts, true)
	n := len(r.points)
	normals := edge_normals(&r)
	edges := 0
	for i in 0 ..< n {
		edges += 1 if r.next[i] >= 0 else 0
	}
	v, idx, base := block(m, n * 2 + edges * 4, len(r.tris) * 6 + edges * 6)
	node := u32(b.node)
	for p, i in r.points {
		x, y := f32(p.x), f32(p.y)
		v[i] = {{x, y, half}, skins.mask, {0, 0, 1}, node}
		v[n + i] = {{x, y, -half}, skins.mask, {0, 0, -1}, node}
	}
	at := 0
	un := u32(n)
	for t in r.tris {
		a, c, d := u32(t[0]), u32(t[1]), u32(t[2])
		tri(idx, &at, false, base + a, base + c, base + d)
		tri(idx, &at, true, base + un + a, base + un + c, base + un + d)
	}
	k := n * 2
	for i in 0 ..< n {
		j := r.next[i]
		if j < 0 {
			continue
		}
		skin := Skin{skins.fr4, node}
		if tag := r.tags[i]; tag >= 0 {
			d := drills[tag]
			skin.node = u32(d.node)
			if d.plated {
				skin.material = skins.lit if highlight >= 0 && d.net == highlight else skins.gold
			}
		}
		own := normals[i]
		smooth :: proc(own, other: core.Vec2) -> core.Vec3 {
			if own.x * other.x + own.y * other.y < 0.8 {
				return {own.x, own.y, 0}
			}
			s := own + other
			l := math.sqrt(s.x * s.x + s.y * s.y)
			return {s.x / l, s.y / l, 0}
		}
		n0 := smooth(own, normals[r.prev[i]] if r.prev[i] >= 0 else own)
		n1 := smooth(own, normals[j])
		p, q := r.points[i], r.points[j]
		v[k] = {{f32(p.x), f32(p.y), half}, skin.material, n0, skin.node}
		v[k + 1] = {{f32(q.x), f32(q.y), half}, skin.material, n1, skin.node}
		v[k + 2] = {{f32(p.x), f32(p.y), -half}, skin.material, n0, skin.node}
		v[k + 3] = {{f32(q.x), f32(q.y), -half}, skin.material, n1, skin.node}
		c := base + u32(k)
		tri(idx, &at, false, c + 2, c + 3, c + 1)
		tri(idx, &at, false, c + 2, c + 1, c)
		k += 4
	}
}
