package ecad

import "core:math"
import "z:core"

TRACE_TOP :: f32(0.036)
ZONE_TOP :: f32(0.034)
SILK_TOP :: f32(0.042)
VIA_TOP :: f32(0.046)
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
		non_zero_reserve(&m.vertices, max(cap(m.vertices) * 2, v0 + nv))
	}
	if i0 + ni > cap(m.indices) {
		non_zero_reserve(&m.indices, max(cap(m.indices) * 2, i0 + ni))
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
slab :: proc(w: ^Writer, ring: ^Ring, top, bevel: f32, skin: Skin, walls: bool, joined := false) #no_bounds_check {
	n := ring.count
	flip := w.sign < 0
	zt := w.sign * (w.half + top)
	zb := w.sign * w.half
	nv := n * 3 if walls else n
	hidden := n - 2 if joined else -1
	ni := (n - 2) * 3 + ((n - 1 if joined else n) * 6 if walls else 0)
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
		if i == hidden {
			continue
		}
		j := i + 1 if i + 1 < n else 0
		a, b := base + u32(n + i), base + u32(n + j)
		c, d := base + u32(n * 2 + i), base + u32(n * 2 + j)
		tri(idx, &at, flip, c, d, b)
		tri(idx, &at, flip, c, b, a)
	}
}

@(private)
hole_ring :: proc(ring: ^Ring, at: core.Vec2, d: f32) {
	buf: [72]core.Vec2 = ---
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
SPECK :: 1.5e-4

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
			if j >= ni || i < no && ao + next_o <= ai + next_i {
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
	mask, raised, gold, copper, fr4, silk, lit: u32,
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
	s.copper = u32(builtin_material("copper"))
	s.fr4 = u32(builtin_material("fr4"))
	s.silk = u32(builtin_material("silk"))
	s.lit = u32(builtin_material("led"))
	return
}

@(private)
Trig_Table :: [17]Trig

@(private)
trig_table :: proc() -> (t: Trig_Table) {
	for i in 1 ..< len(t) {
		t[i] = quarter_step(i)
	}
	return
}

@(private)
seal_bounds :: proc(m: ^core.Mesh) {
	m.bounds = core.EMPTY_AABB
	#no_bounds_check for &v in m.vertices {
		core.aabb_add(&m.bounds, v.pos)
	}
}

board_mesh :: proc(b: ^core.Board_Out, highlight_net: int, allocator := context.allocator) -> core.Mesh {
	context.allocator = context.temp_allocator
	m: core.Mesh
	copper := len(b.pads) * 60 + len(b.vias) * 100
	for t in b.traces {
		copper += len(t.path) * 30
	}
	for z in b.zones {
		copper += 1024 + (len(b.pads) + len(b.vias)) * 16 if z.layer == 0 || z.layer == board_layers(b) - 1 else 0
	}
	m.vertices = non_zero_make([dynamic]core.Vertex, 0, 8192 + copper + len(b.comps) * 200, allocator)
	m.indices = non_zero_make([dynamic]u32, 0, 16384 + copper * 3 + len(b.comps) * 400, allocator)
	skins := board_skins(b)
	outline := outline_loops(b)
	trig := trig_table()
	substrate(&m, b, outline, board_drills(b), board_thickness(b) / 2, skins, highlight_net)
	layers := board_layers(b)
	copper_layer(&m, b, 0, outline, &skins, &trig, highlight_net)
	if layers > 1 {
		copper_layer(&m, b, layers - 1, outline, &skins, &trig, highlight_net)
	}
	silk_layer(&m, b, .Top, &skins, &trig)
	silk_layer(&m, b, .Bottom, &skins, &trig)
	seal_bounds(&m)
	return m
}

Board_Piece :: enum u8 {
	Substrate,
	Copper,
	Silk,
}

piece_mesh :: proc(b: ^core.Board_Out, piece: Board_Piece, layer: int, highlight_net: int, allocator := context.allocator) -> core.Mesh {
	context.allocator = context.temp_allocator
	m: core.Mesh
	m.vertices = make([dynamic]core.Vertex, 0, 1024, allocator)
	m.indices = make([dynamic]u32, 0, 4096, allocator)
	skins := board_skins(b)
	trig := trig_table()
	switch piece {
	case .Substrate:
		substrate(&m, b, outline_loops(b), board_drills(b), board_thickness(b) / 2, skins, highlight_net)
	case .Copper:
		if layer >= 0 && layer < board_layers(b) {
			copper_layer(&m, b, layer, outline_loops(b), &skins, &trig, highlight_net)
		}
	case .Silk:
		if layer == 0 || layer == 1 {
			silk_layer(&m, b, core.Side(layer), &skins, &trig)
		}
	}
	seal_bounds(&m)
	return m
}

@(private)
layer_writer :: proc(m: ^core.Mesh, b: ^core.Board_Out, layer: int) -> Writer {
	half := board_thickness(b) / 2
	last := board_layers(b) - 1
	if layer == 0 {
		return {m, half, 1}
	}
	if layer == last {
		return {m, half, -1}
	}
	return {m, half - 2 * half * f32(layer) / f32(last), 1}
}

@(private)
copper_layer :: proc(m: ^core.Mesh, b: ^core.Board_Out, layer: int, outline: [][]core.Vec2, skins: ^Skins, trig: ^Trig_Table, highlight_net: int) {
	w := layer_writer(m, b, layer)
	outer := layer == 0 || layer == board_layers(b) - 1
	covered := skins.raised if outer else skins.copper
	exposed := skins.gold if outer else skins.copper
	ring, inner: Ring = ---, ---
	for &z, zi in b.zones {
		if z.layer == layer {
			lit := highlight_net >= 0 && z.net == highlight_net
			zone_slab(&w, b, zi, outline, {skins.lit if lit else covered, u32(z.node)})
		}
	}
	for &t, ti in b.traces {
		width := trace_width(&t)
		if t.layer != layer || width <= 0 {
			continue
		}
		lit := highlight_net >= 0 && t.net == highlight_net
		skin := Skin{skins.lit if lit else covered, u32(t.node)}
		steps := arc_steps(width / 2, 0.012)
		prev: core.Vec2
		have, drawn := false, false
		lift := TRACE_TOP + f32(ti & 7) * 0.0002
		for p, k in t.path {
			if !is_finite(p) {
				continue
			}
			if have && (p != prev || k == len(t.path) - 1 && !drawn) {
				ring_shape(&ring, shape_segment(prev, p, width / 2), steps, trig[steps], drawn)
				slab(&w, &ring, lift, 0.015, skin, true, drawn)
				drawn = true
			}
			prev = p
			have = true
		}
	}
	bit := layer_bit(layer)
	for &p in b.pads {
		if !pad_usable(&p) || !pad_plated(&p) || pad_layers(b, &p) & bit == 0 {
			continue
		}
		lit := highlight_net >= 0 && p.net == highlight_net
		skin := Skin{skins.lit if lit else exposed, u32(pad_node(b, &p))}
		s := shape_pad(&p)
		steps := arc_steps(max(s.r, 0.02), 0.012)
		if p.through && p.drill > 0 {
			ring_shape(&ring, s, steps, trig[steps], false)
			hole_ring(&inner, p.at, p.drill)
			annulus(&w, &ring, &inner, false, p.at, PAD_TOP, 0.01, skin, skin)
			continue
		}
		if outer {
			wide := s
			wide.r += MASK_OPENING
			wide_steps := arc_steps(wide.r, 0.02)
			ring_shape(&ring, wide, wide_steps, trig[wide_steps], false)
			slab(&w, &ring, OPENING_TOP, 0, {skins.fr4, skin.node}, false)
		}
		ring_shape(&ring, s, steps, trig[steps], false)
		slab(&w, &ring, PAD_TOP, 0.01, skin, true)
	}
	for &v in b.vias {
		if !via_usable(&v) || v.drill >= v.d {
			continue
		}
		lit := highlight_net >= 0 && v.net == highlight_net
		skin := Skin{skins.lit if lit else exposed, u32(v.node)}
		if v.drill <= 0 {
			steps := arc_steps(v.d / 2, 0.012)
			ring_shape(&ring, shape_disc(v.at, v.d / 2), steps, trig[steps], false)
			slab(&w, &ring, VIA_TOP, 0.01, skin, true)
			continue
		}
		hole_ring(&inner, v.at, v.drill)
		ring.count = inner.count
		for i in 0 ..< inner.count {
			ring.n[i] = inner.n[i]
			ring.p[i] = v.at + inner.n[i] * v.d / 2
		}
		annulus(&w, &ring, &inner, true, v.at, VIA_TOP, 0.01, skin, skin)
	}
}

@(private)
silk_layer :: proc(m: ^core.Mesh, b: ^core.Board_Out, side: core.Side, skins: ^Skins, trig: ^Trig_Table) {
	w := Writer{m, board_thickness(b) / 2, 1 if side == .Top else -1}
	ring: Ring = ---
	for s in silk_strokes(b) {
		if s.side != side {
			continue
		}
		if s.a == s.b {
			ring_shape(&ring, shape_disc(s.a, s.width / 2), 3, trig[3], false)
		} else {
			ring_shape(&ring, shape_segment(s.a, s.b, s.width / 2), 1, trig[1], false)
		}
		slab(&w, &ring, SILK_TOP, 0, {skins.silk, u32(s.node)}, false)
	}
}

substrate_mesh :: proc(b: ^core.Board_Out, allocator := context.allocator) -> core.Mesh {
	return piece_mesh(b, .Substrate, 0, -1, allocator)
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
	r := zone_region(b, zi, outline, true, 0.03)
	solid := 0
	for t in r.tris {
		if quality, _ := tri_shape(r.points[t[0]], r.points[t[1]], r.points[t[2]]); quality > SPECK {
			r.tris[solid] = t
			solid += 1
		}
	}
	resize(&r.tris, solid)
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
		reach := f64(max(f32))
		if r.prev[i] >= 0 {
			before := normals[r.prev[i]]
			if d.x * before.x + d.y * before.y < -0.5 {
				bend := before.x * d.y - before.y * d.x
				tip := before - d
				d = {-tip.y, tip.x} if bend > 0 else {tip.y, -tip.x}
			} else {
				d += before
			}
			e := r.points[i] - r.points[r.prev[i]]
			reach = min(reach, e.x * e.x + e.y * e.y)
		}
		if r.next[i] >= 0 {
			e := r.points[r.next[i]] - r.points[i]
			reach = min(reach, e.x * e.x + e.y * e.y)
		}
		l := math.sqrt(d.x * d.x + d.y * d.y)
		d = d / l if l > 1e-4 else normals[i]
		q := p + d * min(0.015, 0.45 * f32(math.sqrt(reach)))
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
