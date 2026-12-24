package ecad

import "core:math"
import "z:core"

EDGE_KEEPOUT :: f32(0.3)
ZONE_CLEARANCE :: f32(0.25)

@(private)
layer_bit :: #force_inline proc "contextless" (layer: int) -> u32 {
	return 1 << u32(clamp(layer, 0, 31))
}

@(private)
all_layers :: proc(b: ^core.Board_Out) -> u32 {
	n := board_layers(b)
	return 0xffffffff if n >= 32 else (1 << u32(n)) - 1
}

pad_layers :: proc(b: ^core.Board_Out, p: ^core.Pad) -> u32 {
	if p.through {
		return all_layers(b)
	}
	return layer_bit(0) if p.side == .Top else layer_bit(board_layers(b) - 1)
}

pad_usable :: proc "contextless" (p: ^core.Pad) -> bool {
	return is_finite(p.at) && p.size.x > 0 && p.size.y > 0 && p.size.x < LIMIT && p.size.y < LIMIT && p.rot > -LIMIT && p.rot < LIMIT
}

pad_plated :: proc "contextless" (p: ^core.Pad) -> bool {
	return !(p.through && p.drill >= min(p.size.x, p.size.y))
}

via_usable :: proc "contextless" (v: ^core.Via_Out) -> bool {
	return is_finite(v.at) && v.d > 0 && v.d < LIMIT && v.drill >= 0 && v.drill < LIMIT
}

hole_usable :: proc "contextless" (h: ^core.Hole_Out) -> bool {
	return is_finite(h.at) && h.d > 0 && h.d < LIMIT
}

trace_width :: proc "contextless" (t: ^core.Trace_Out) -> f32 {
	return t.width if t.width > 0 && t.width < LIMIT else 0
}

Drill :: struct {
	at:     core.Vec2,
	d:      f32,
	net:    int,
	node:   core.Node_Id,
	plated: bool,
	via:    bool,
}

board_drills :: proc(b: ^core.Board_Out, allocator := context.temp_allocator) -> []Drill {
	out := make([dynamic]Drill, 0, len(b.vias) + len(b.holes) + 64, allocator)
	for &v in b.vias {
		if via_usable(&v) && v.drill > 0 {
			append(&out, Drill{v.at, v.drill, v.net, v.node, true, true})
		}
	}
	for &p in b.pads {
		if p.through && p.drill > 0 && p.drill < LIMIT && pad_usable(&p) {
			append(&out, Drill{p.at, p.drill, p.net, pad_node(b, &p), pad_plated(&p), false})
		}
	}
	for &h in b.holes {
		if hole_usable(&h) {
			append(&out, Drill{h.at, h.d, -1, h.node, false, false})
		}
	}
	return out[:]
}

pad_node :: proc(b: ^core.Board_Out, p: ^core.Pad) -> core.Node_Id {
	return b.comps[p.comp].node if p.comp >= 0 && p.comp < len(b.comps) else b.node
}

outline_loops :: proc(b: ^core.Board_Out, allocator := context.temp_allocator) -> [][]core.Vec2 {
	if b.custom_outline && len(b.outline.instrs) > 0 {
		loops := contour_loops(&b.outline, allocator)
		if len(loops) > 0 {
			return loops
		}
	}
	size := board_size(b)
	r := clamp(b.radius, 0, min(size.x, size.y) / 2) if b.radius > 0 else 0
	buf: [72]core.Vec2
	n := shape_outline({u = {1, 0}, h = size / 2 - r, r = r}, 0, 0.01, false, buf[:])
	loops := make([][]core.Vec2, 1, allocator)
	loops[0] = make([]core.Vec2, n, allocator)
	copy(loops[0], buf[:n])
	return loops
}

loops_bounds :: proc(loops: [][]core.Vec2) -> Rect {
	r := Rect{{max(f32), max(f32)}, {min(f32), min(f32)}}
	for loop in loops {
		for p in loop {
			r.min = {min(r.min.x, p.x), min(r.min.y, p.y)}
			r.max = {max(r.max.x, p.x), max(r.max.y, p.y)}
		}
	}
	return r
}

zone_clearance :: proc "contextless" (z: ^core.Zone_Out) -> f32 {
	return clamp(z.clearance, 0.001, 100) if z.clearance > 0 else ZONE_CLEARANCE
}

zone_loop :: proc(z: ^core.Zone_Out) -> []core.Vec2 {
	if len(z.points) < 3 {
		return nil
	}
	for p in z.points {
		if !is_finite(p) {
			return nil
		}
	}
	return z.points
}

@(private)
zone_area :: proc(z: ^core.Zone_Out, whole: f32) -> f32 {
	loop := zone_loop(z)
	return abs(loop_area(loop)) if loop != nil else whole
}

@(private)
zone_yields :: proc(b: ^core.Board_Out, zi, oi: int, whole: f32) -> bool {
	z, o := &b.zones[zi], &b.zones[oi]
	if zi == oi || z.layer != o.layer || z.net == o.net {
		return false
	}
	za, oa := zone_area(z, whole), zone_area(o, whole)
	return oa < za || oa == za && oi < zi
}

Zone_Shape :: struct {
	loops:  [][]core.Vec2,
	groups: []int,
	cuts:   Cut_Set,
	bounds: Rect,
}

zone_shape :: proc(b: ^core.Board_Out, zi: int, outline: [][]core.Vec2, tolerance: f32) -> (zs: Zone_Shape) {
	context.allocator = context.temp_allocator
	z := &b.zones[zi]
	loop := zone_loop(z)
	board := loops_bounds(outline)
	zs.bounds = board
	if loop == nil {
		zs.loops = outline
		zs.groups = make([]int, len(outline))
	} else {
		zs.loops = make([][]core.Vec2, len(outline) + 1)
		zs.groups = make([]int, len(outline) + 1)
		zs.loops[0] = loop
		for l, i in outline {
			zs.loops[i + 1] = l
			zs.groups[i + 1] = 1
		}
		own := loops_bounds(zs.loops[:1])
		zs.bounds.min = {max(board.min.x, own.min.x), max(board.min.y, own.min.y)}
		zs.bounds.max = {min(board.max.x, own.max.x), min(board.max.y, own.max.y)}
	}
	gap := zone_clearance(z)
	bit := layer_bit(z.layer)
	zs.cuts = cuts_make(len(b.traces) + len(b.pads) + len(b.vias) + 64)
	cuts := &zs.cuts
	put :: proc(cuts: ^Cut_Set, box: Rect, s: Shape, extra, tolerance: f32, tag: int) {
		if rect_overlap(rect_grow(shape_bounds(s), extra), box) {
			cuts_shape(cuts, s, extra, tolerance, tag)
		}
	}
	for &t in b.traces {
		w := trace_width(&t)
		if t.net == z.net || t.layer != z.layer || w <= 0 {
			continue
		}
		prev: core.Vec2
		have := false
		for p in t.path {
			if !is_finite(p) {
				continue
			}
			if have && (p != prev || len(t.path) == 2) {
				put(cuts, zs.bounds, shape_segment(prev, p, w / 2), gap, tolerance, 0)
			}
			prev = p
			have = true
		}
	}
	for &p in b.pads {
		if !pad_usable(&p) || pad_layers(b, &p) & bit == 0 {
			continue
		}
		if p.net != z.net || p.net < 0 {
			if pad_plated(&p) {
				put(cuts, zs.bounds, shape_pad(&p), gap, tolerance, 1)
			} else {
				put(cuts, zs.bounds, shape_disc(p.at, p.drill / 2), max(gap, EDGE_KEEPOUT), tolerance, 2)
			}
		} else if p.through && p.drill > 0 {
			put(cuts, zs.bounds, shape_disc(p.at, p.drill / 2), 0.02, tolerance, 3)
		}
	}
	for &v in b.vias {
		if !via_usable(&v) {
			continue
		}
		if v.net != z.net {
			put(cuts, zs.bounds, shape_disc(v.at, v.d / 2), gap, tolerance, 1)
		} else if v.drill > 0 {
			put(cuts, zs.bounds, shape_disc(v.at, v.drill / 2), 0.02, tolerance, 3)
		}
	}
	for &h in b.holes {
		if hole_usable(&h) {
			put(cuts, zs.bounds, shape_disc(h.at, h.d / 2), EDGE_KEEPOUT, tolerance, 2)
		}
	}
	for l in outline {
		for i in 0 ..< len(l) {
			put(cuts, zs.bounds, shape_segment(l[i], l[(i + 1) % len(l)], 0), EDGE_KEEPOUT, tolerance, 4)
		}
	}
	whole := (board.max.x - board.min.x) * (board.max.y - board.min.y)
	for oi in 0 ..< len(b.zones) {
		if !zone_yields(b, zi, oi, whole) {
			continue
		}
		other := zone_loop(&b.zones[oi])
		if other == nil {
			cuts_shape(cuts, {c = (board.min + board.max) / 2, u = {1, 0}, h = (board.max - board.min) / 2}, 1, 1, 5)
			continue
		}
		single := [1][]core.Vec2{other}
		empty := cuts_make(1)
		inside := region_build(single[:], nil, &empty, true)
		for tri in inside.tris {
			p, q, r := inside.points[tri[0]], inside.points[tri[1]], inside.points[tri[2]]
			if turn_of(p, q, r) <= 0 {
				continue
			}
			m := (p + q + r) / 3
			corner: [3]core.Vec2
			for v, k in ([3]Vec2d{p, q, r}) {
				d := v - m
				l := math.sqrt(d.x * d.x + d.y * d.y)
				d = v + d * (1e-3 / max(l, 1e-6))
				corner[k] = {f32(d.x), f32(d.y)}
			}
			cuts_polygon(cuts, corner[:], 5)
		}
		for i in 0 ..< len(other) {
			put(cuts, zs.bounds, shape_segment(other[i], other[(i + 1) % len(other)], 0), max(gap, zone_clearance(&b.zones[oi])), tolerance, 5)
		}
	}
	return
}

zone_region :: proc(b: ^core.Board_Out, zi: int, outline: [][]core.Vec2, triangulate: bool, tolerance: f32 = 0.02) -> Region {
	zs := zone_shape(b, zi, outline, tolerance)
	return region_build(zs.loops, zs.groups, &zs.cuts, triangulate)
}
