package ecad

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "z:core"

Violation :: struct {
	rule:    string,
	message: string,
	at:      core.Vec2,
	layer:   int,
	node_a:  core.Node_Id,
	node_b:  core.Node_Id,
}

MIN_TRACK :: f32(0.1)
MIN_RING :: f32(0.075)
MIN_DRILL :: f32(0.15)
MIN_DRILL_GAP :: f32(0.2)
MIN_EDGE :: f32(0.2)
MAX_VIOLATIONS :: 1000
TOUCH :: f32(0.002)
SLACK :: f32(1e-4)

@(private)
Item_Kind :: enum u8 {
	Trace,
	Via,
	Pad,
}

@(private)
Item :: struct {
	shape:  Shape,
	layers: u32,
	net:    i32,
	comp:   i32,
	index:  i32,
	kind:   Item_Kind,
	node:   core.Node_Id,
}

@(private)
Copper :: struct {
	items:   []Item,
	boxes:   []Rect,
	grid:    Grid,
	forest:  Forest,
	islands: int,
}

@(private)
Run :: struct {
	x0, x1: f32,
	id:     i32,
}

@(private)
collect_items :: proc(b: ^core.Board_Out) -> (items: []Item, boxes: []Rect) {
	list := make([dynamic]Item, 0, len(b.pads) + len(b.vias) + len(b.traces) * 2, context.temp_allocator)
	for &p, i in b.pads {
		if pad_usable(&p) && pad_plated(&p) {
			append(&list, Item{shape_pad(&p), pad_layers(b, &p), i32(p.net), i32(p.comp), i32(i), .Pad, pad_node(b, &p)})
		}
	}
	everywhere := all_layers(b)
	for &v, i in b.vias {
		if via_usable(&v) {
			append(&list, Item{shape_disc(v.at, v.d / 2), everywhere, i32(v.net), -1, i32(i), .Via, v.node})
		}
	}
	size := board_size(b)
	chunk := max(size.x, size.y) / 12
	for &t, i in b.traces {
		w := trace_width(&t)
		if w <= 0 {
			continue
		}
		prev: core.Vec2
		have := false
		for p, k in t.path {
			if !is_finite(p) {
				continue
			}
			if have && (p != prev || k == 1) {
				d := p - prev
				straight := min(abs(d.x), abs(d.y)) < chunk * 0.25
				parts := 1 if straight else clamp(int(max(abs(d.x), abs(d.y)) / chunk) + 1, 1, 64)
				for part in 0 ..< parts {
					a := prev + d * (f32(part) / f32(parts))
					c := prev + d * (f32(part + 1) / f32(parts))
					append(&list, Item{shape_segment(a, c, w / 2), layer_bit(t.layer), i32(t.net), -1, i32(i), .Trace, t.node})
				}
			}
			prev = p
			have = true
		}
	}
	items = list[:]
	boxes = make([]Rect, len(items), context.temp_allocator)
	#no_bounds_check for &it, i in items {
		boxes[i] = shape_bounds(it.shape)
	}
	return
}

@(private)
net_name :: proc(b: ^core.Board_Out, net: i32) -> string {
	return b.nets[net].name if net >= 0 && int(net) < len(b.nets) else "no net"
}

@(private)
item_label :: proc(b: ^core.Board_Out, it: ^Item) -> string {
	switch it.kind {
	case .Trace:
		return fmt.tprintf("%s trace", net_name(b, it.net))
	case .Via:
		return fmt.tprintf("%s via", net_name(b, it.net))
	case .Pad:
		p := &b.pads[it.index]
		c := b.comps[p.comp].name if p.comp >= 0 && p.comp < len(b.comps) else "pad"
		if p.net < 0 {
			return fmt.tprintf("%s.%s (unconnected)", c, p.name)
		}
		return fmt.tprintf("%s.%s (%s)", c, p.name, net_name(b, it.net))
	}
	return ""
}

@(private)
layer_of :: proc(bits: u32) -> int {
	for i in 0 ..< 32 {
		if bits & (1 << u32(i)) != 0 {
			return i
		}
	}
	return 0
}

@(private)
Report :: struct {
	list: [dynamic]Violation,
	full: bool,
}

@(private)
report :: proc(r: ^Report, v: Violation) {
	if len(r.list) >= MAX_VIOLATIONS {
		if !r.full {
			r.full = true
			append(&r.list, Violation{rule = "limit", message = fmt.aprintf("stopped after %d problems", MAX_VIOLATIONS, allocator = r.list.allocator)})
		}
		return
	}
	v := v
	v.message = strings.clone(v.message, r.list.allocator)
	append(&r.list, v)
}

@(private)
copper_build :: proc(b: ^core.Board_Out, r: ^Report) -> (c: Copper) {
	c.items, c.boxes = collect_items(b)
	clearance := board_clearance(b)
	grown := make([]Rect, len(c.boxes), context.temp_allocator)
	for box, i in c.boxes {
		grown[i] = rect_grow(box, clearance * 0.5)
	}
	c.grid = grid_build(grown)
	runs := zone_runs(b, &c, r)
	c.islands = runs.count
	c.forest = forest_make(len(c.items) + runs.count)
	items := c.items
	seen_pairs := make(map[u64]bool, 16, context.temp_allocator)
	pairs: for y in 0 ..< c.grid.ny {
		#no_bounds_check for x in 0 ..< c.grid.nx {
			k := y * c.grid.nx + x
			cell := c.grid.items[c.grid.start[k]:c.grid.start[k + 1]]
			for i, at in cell {
				a := &items[i]
				ba := grown[i]
				for j in cell[at + 1:] {
					e := &items[j]
					if a.layers & e.layers == 0 {
						continue
					}
					bb := grown[j]
					if ba.min.x > bb.max.x || bb.min.x > ba.max.x || ba.min.y > bb.max.y || bb.min.y > ba.max.y {
						continue
					}
					same := a.net == e.net && a.net >= 0
					if same {
						if forest_find(&c.forest, i) == forest_find(&c.forest, j) {
							continue
						}
						if shape_distance(a.shape, e.shape, TOUCH) <= TOUCH {
							forest_join(&c.forest, i, j)
						}
						continue
					}
					if r == nil || a.comp >= 0 && a.comp == e.comp {
						continue
					}
					if a.kind == .Trace && e.kind == .Trace && a.index == e.index {
						continue
					}
					d := shape_distance(a.shape, e.shape, clearance)
					if d >= clearance - SLACK {
						continue
					}
					key := u64(a.kind) << 63 | u64(a.index) << 32 | u64(e.kind) << 31 | u64(e.index)
					if a.kind != .Pad && e.kind != .Pad {
						if seen_pairs[key] {
							continue
						}
						seen_pairs[key] = true
					} else {
						cx, cy := grid_cell(&c.grid, {max(ba.min.x, bb.min.x), max(ba.min.y, bb.min.y)})
						if cx != x || cy != y {
							continue
						}
					}
					where_at := shape_contact(a.shape, e.shape)
					v := Violation {
						at     = where_at,
						layer  = layer_of(a.layers & e.layers),
						node_a = a.node,
						node_b = e.node,
					}
					if d <= 0 {
						v.rule = "short"
						v.message = fmt.tprintf("%s touches %s", item_label(b, a), item_label(b, e))
					} else {
						v.rule = "clearance"
						v.message = fmt.tprintf("%s is %.3f mm from %s; %.3f mm needed", item_label(b, a), d, item_label(b, e), clearance)
					}
					report(r, v)
					if r.full {
						break pairs
					}
				}
			}
		}
	}
	for link in runs.links {
		forest_join(&c.forest, link[0], i32(len(items)) + link[1])
	}
	return
}

@(private)
Zone_Runs :: struct {
	count: int,
	links: [dynamic][2]i32,
}

ZONE_PITCH :: f32(0.125)
ZONE_NECK :: f32(0.1)

@(private)
Row_Span :: struct {
	x0, x1: f32,
	row:    i32,
	next:   i32,
}

@(private)
row_above :: #force_inline proc "contextless" (v: f32) -> int {
	return 0 if v <= 0 else int(min(v, 1e6)) + 1
}

@(private)
scan_polygon :: proc(points: []Vec2d, y0, pitch: f32, rows: int, lo, hi: []f32) -> (first, last: int) #no_bounds_check {
	top, bottom := min(f64), max(f64)
	for p in points {
		top = max(top, p.y)
		bottom = min(bottom, p.y)
	}
	inv := 1 / pitch
	first = row_above((f32(bottom) - y0) * inv)
	last = min(row_above((f32(top) - y0) * inv) - 1, rows - 1)
	if first > last {
		return
	}
	for r in first ..= last {
		lo[r] = max(f32)
		hi[r] = min(f32)
	}
	p := points[len(points) - 1]
	#no_bounds_check for q in points {
		a, c := p, q
		p = q
		if a.y > c.y {
			a, c = c, a
		}
		ay, cy := f32(a.y), f32(c.y)
		if cy == ay {
			continue
		}
		r0 := max(row_above((ay - y0) * inv), first)
		r1 := min(row_above((cy - y0) * inv) - 1, last)
		if r0 > r1 {
			continue
		}
		slope := f32(c.x - a.x) / (cy - ay)
		x := f32(a.x) + (y0 + f32(r0) * pitch - ay) * slope
		dx := slope * pitch
		for r in r0 ..= r1 {
			lo[r] = min(lo[r], x)
			hi[r] = max(hi[r], x)
			x += dx
		}
	}
	return
}

@(private)
zone_runs :: proc(b: ^core.Board_Out, c: ^Copper, r: ^Report) -> (out: Zone_Runs) #no_bounds_check {
	context.allocator = context.temp_allocator
	out.links = make([dynamic][2]i32, 0, 256)
	if len(b.zones) == 0 {
		return
	}
	outline := outline_loops(b)
	for &z, zi in b.zones {
		if r != nil && zone_clearance(&z) < board_clearance(b) - SLACK {
			report(
				r,
				{rule = "zone_clearance", message = fmt.tprintf("%s zone keeps %.3f mm; %.3f mm needed", net_name(b, i32(z.net)), zone_clearance(&z), board_clearance(b)), at = (zone_loop(&z)[0] if zone_loop(&z) != nil else core.Vec2{}), layer = z.layer, node_a = z.node, node_b = z.node},
			)
		}
		zs := zone_shape(b, zi, outline, 0.05)
		if !(zs.bounds.max.x > zs.bounds.min.x && zs.bounds.max.y > zs.bounds.min.y) {
			continue
		}
		height := zs.bounds.max.y - zs.bounds.min.y
		pitch := clamp(ZONE_PITCH, height / 2000, max(height / 2, 1e-4))
		rows := clamp(int(height / pitch), 1, 2000)
		y0 := zs.bounds.min.y + pitch * 0.5
		lo := make([]f32, rows)
		hi := make([]f32, rows)
		spans := make([dynamic]Row_Span, 0, len(zs.cuts.boxes) * 12 + rows)
		head := make([]i32, rows)
		for &h in head {
			h = -1
		}
		sweep := non_zero_make([]u64, len(zs.cuts.boxes))
		for box, i in zs.cuts.boxes {
			sweep[i] = u64(max(box.min.x - zs.bounds.min.x + 1000, 0) * 1024) << 32 | u64(i)
		}
		slice.sort(sweep)
		#reverse for key in sweep {
			ci := int(key & 0xffffffff)
			first, last := scan_polygon(zs.cuts.points[zs.cuts.start[ci]:zs.cuts.start[ci + 1]], y0, pitch, rows, lo, hi)
			for row in first ..= last {
				if lo[row] < hi[row] {
					append(&spans, Row_Span{lo[row], hi[row], i32(row), head[row]})
					head[row] = i32(len(spans) - 1)
				}
			}
		}
		edges := make([dynamic]Loop_Edge, 0, 64)
		for loop, li in zs.loops {
			for i in 0 ..< len(loop) {
				p, q := loop[i], loop[(i + 1) % len(loop)]
				append(&edges, Loop_Edge{{f64(p.x), f64(p.y)}, {f64(q.x), f64(q.y)}, i32(zs.groups[li])})
			}
		}
		mask: u32
		for g in zs.groups {
			mask |= 1 << u32(g)
		}
		runs := make([dynamic]Run, 0, len(spans) + rows)
		row_start := make([]i32, rows + 1)
		row_cuts := make([dynamic][2]f32, 0, 256)
		crossings := make([dynamic]Mark, 0, 64)
		joins := make([dynamic][2]i32, 0, len(spans))
		for row in 0 ..< rows {
			row_start[row] = i32(len(runs))
			y := f64(y0 + f32(row) * pitch)
			clear(&row_cuts)
			for s := head[row]; s >= 0; s = spans[s].next {
				append(&row_cuts, [2]f32{spans[s].x0, spans[s].x1})
			}
			for i in 1 ..< len(row_cuts) {
				cut := row_cuts[i]
				k := i
				for ; k > 0 && row_cuts[k - 1][0] > cut[0]; k -= 1 {
					row_cuts[k] = row_cuts[k - 1]
				}
				row_cuts[k] = cut
			}
			clear(&crossings)
			for e in edges {
				if (e.a.y > y) != (e.b.y > y) {
					append(&crossings, Mark{e.a.x + (e.b.x - e.a.x) * (y - e.a.y) / (e.b.y - e.a.y), e.group})
				}
			}
			slice.sort_by(crossings[:], proc(x, y: Mark) -> bool {return x.t < y.t})
			parity: u32
			ci := 0
			for m, mi in crossings {
				parity ~= 1 << u32(m.k)
				if parity != mask || mi + 1 >= len(crossings) {
					continue
				}
				x := f32(m.t)
				end := f32(crossings[mi + 1].t)
				for ci > 0 && row_cuts[ci - 1][1] > x {
					ci -= 1
				}
				for ci < len(row_cuts) && row_cuts[ci][0] < end {
					if row_cuts[ci][0] - x > ZONE_NECK {
						append(&runs, Run{x, row_cuts[ci][0], i32(len(runs))})
					}
					x = max(x, row_cuts[ci][1])
					ci += 1
				}
				if end - x > ZONE_NECK {
					append(&runs, Run{x, end, i32(len(runs))})
				}
			}
			if row > 0 {
				i, j := row_start[row - 1], row_start[row]
				for i < row_start[row] && int(j) < len(runs) {
					if min(runs[i].x1, runs[j].x1) - max(runs[i].x0, runs[j].x0) > ZONE_NECK * 0.5 {
						append(&joins, [2]i32{i, j})
					}
					if runs[i].x1 < runs[j].x1 {
						i += 1
					} else {
						j += 1
					}
				}
			}
		}
		row_start[rows] = i32(len(runs))
		local := forest_make(len(runs))
		for j in joins {
			forest_join(&local, j[0], j[1])
		}
		base := i32(out.count)
		out.count += len(runs)
		for &it, i in c.items {
			if int(it.net) != z.net || z.net < 0 || it.layers & layer_bit(z.layer) == 0 || !rect_overlap(c.boxes[i], zs.bounds) {
				continue
			}
			buf: [72]core.Vec2
			points: [72]Vec2d
			n := shape_outline(it.shape, 0, 0.05, true, buf[:])
			for k in 0 ..< n {
				points[k] = {f64(buf[k].x), f64(buf[k].y)}
			}
			first, last := scan_polygon(points[:n], y0, pitch, rows, lo, hi)
			if first > last {
				row := clamp(int((it.shape.c.y - y0) / pitch + 0.5), 0, rows - 1)
				first, last = row, row
				lo[row], hi[row] = c.boxes[i].min.x, c.boxes[i].max.x
			}
			previous := i32(-1)
			for row in first ..= last {
				for k in row_start[row] ..< row_start[row + 1] {
					if runs[k].x0 < hi[row] && runs[k].x1 > lo[row] {
						root := forest_find(&local, k)
						if root != previous {
							append(&out.links, [2]i32{i32(i), base + root})
							previous = root
						}
					}
				}
			}
		}
	}
	return
}

@(private)
Gap :: struct {
	net:  i32,
	a:    core.Vec2,
	b:    core.Vec2,
	ia:   i32,
	ib:   i32,
	span: f32,
}

@(private)
unconnected :: proc(b: ^core.Board_Out, c: ^Copper) -> []Gap {
	context.allocator = context.temp_allocator
	gaps := make([dynamic]Gap, 0, 64)
	nets := len(b.nets)
	counts := make([]i32, nets + 1)
	for it in c.items {
		if it.net >= 0 && int(it.net) < nets {
			counts[it.net + 1] += 1
		}
	}
	for i in 0 ..< nets {
		counts[i + 1] += counts[i]
	}
	members := make([]i32, counts[nets])
	fill := make([]i32, nets)
	for it, i in c.items {
		if it.net >= 0 && int(it.net) < nets {
			members[counts[it.net] + fill[it.net]] = i32(i)
			fill[it.net] += 1
		}
	}
	Anchor :: struct {
		p:    core.Vec2,
		item: i32,
		root: i32,
		best: f32,
		from: i32,
	}
	anchors := make([dynamic]Anchor, 0, 256)
	for net in 0 ..< nets {
		list := members[counts[net]:counts[net + 1]]
		if len(list) < 2 {
			continue
		}
		first := forest_find(&c.forest, list[0])
		split := false
		for i in list {
			if forest_find(&c.forest, i) != first {
				split = true
				break
			}
		}
		if !split {
			continue
		}
		clear(&anchors)
		live := make(map[i32]bool, 16)
		for i in list {
			if c.items[i].kind == .Pad {
				live[forest_find(&c.forest, i)] = true
			}
		}
		stride := max(len(list) / 3000, 1)
		for i, k in list {
			it := &c.items[i]
			root := forest_find(&c.forest, i)
			if !live[root] || it.kind != .Pad && k % stride != 0 {
				continue
			}
			if it.kind == .Trace {
				append(&anchors, Anchor{it.shape.c - it.shape.u * it.shape.h.x, i, root, max(f32), -1})
				append(&anchors, Anchor{it.shape.c + it.shape.u * it.shape.h.x, i, root, max(f32), -1})
			} else {
				append(&anchors, Anchor{it.shape.c, i, root, max(f32), -1})
			}
		}
		if len(live) < 2 || len(anchors) == 0 {
			continue
		}
		slice.sort_by(anchors[:], proc(x, y: Anchor) -> bool {
			if x.root != y.root {
				return x.root < y.root
			}
			return x.item < y.item
		})
		roots := make([dynamic][2]int, 0, len(live))
		for a, i in anchors {
			if i == 0 || anchors[i - 1].root != a.root {
				append(&roots, [2]int{i, i})
			}
			roots[len(roots) - 1][1] = i + 1
		}
		done := make([]bool, len(roots))
		current := 0
		for _ in 1 ..< len(roots) {
			done[current] = true
			for k in 0 ..< len(roots) {
				if done[k] {
					continue
				}
				for &q in anchors[roots[k][0]:roots[k][1]] {
					#no_bounds_check for pi in roots[current][0] ..< roots[current][1] {
						d := anchors[pi].p - q.p
						l := d.x * d.x + d.y * d.y
						if l < q.best {
							q.best = l
							q.from = i32(pi)
						}
					}
				}
			}
			pick, pick_anchor := -1, -1
			score := max(f32)
			for k in 0 ..< len(roots) {
				if done[k] {
					continue
				}
				for ai in roots[k][0] ..< roots[k][1] {
					if anchors[ai].best < score {
						score = anchors[ai].best
						pick = k
						pick_anchor = ai
					}
				}
			}
			if pick < 0 {
				break
			}
			q := &anchors[pick_anchor]
			o := &anchors[q.from]
			append(&gaps, Gap{i32(net), o.p, q.p, o.item, q.item, math.sqrt(score)})
			current = pick
		}
	}
	return gaps[:]
}

ratsnest :: proc(b: ^core.Board_Out, allocator := context.allocator) -> [][2]core.Vec2 {
	c := copper_build(b, nil)
	gaps := unconnected(b, &c)
	out := make([][2]core.Vec2, len(gaps), allocator)
	for g, i in gaps {
		out[i] = {g.a, g.b}
	}
	return out
}

drc :: proc(b: ^core.Board_Out, allocator := context.allocator) -> []Violation {
	r: Report
	r.list = make([dynamic]Violation, 0, 16, allocator)
	c := copper_build(b, &r)
	check_widths(b, &r)
	check_drills(b, &r)
	check_edges(b, &c, &r)
	check_courts(b, &r)
	for g in unconnected(b, &c) {
		a, e := &c.items[g.ia], &c.items[g.ib]
		report(
			&r,
			{rule = "unconnected", message = fmt.tprintf("%s: %s is not connected to %s", net_name(b, g.net), item_label(b, a), item_label(b, e)), at = (g.a + g.b) * 0.5, layer = layer_of(a.layers), node_a = a.node, node_b = e.node},
		)
	}
	return r.list[:]
}

@(private)
check_widths :: proc(b: ^core.Board_Out, r: ^Report) {
	for &t in b.traces {
		if !(t.width >= MIN_TRACK - SLACK) {
			report(r, {rule = "width", message = fmt.tprintf("%s trace is %.3f mm wide; %.3f mm is the minimum", net_name(b, i32(t.net)), t.width, MIN_TRACK), at = t.path[0] if len(t.path) > 0 else {}, layer = t.layer, node_a = t.node, node_b = t.node})
		}
		for p in t.path {
			if !is_finite(p) {
				report(r, {rule = "geometry", message = fmt.tprintf("%s trace has an unusable point", net_name(b, i32(t.net))), layer = t.layer, node_a = t.node, node_b = t.node})
				break
			}
		}
	}
	for &v in b.vias {
		if !via_usable(&v) {
			report(r, {rule = "geometry", message = fmt.tprintf("%s via has unusable geometry", net_name(b, i32(v.net))), node_a = v.node, node_b = v.node})
			continue
		}
		ring := (v.d - v.drill) / 2
		if ring < MIN_RING - SLACK {
			report(r, {rule = "annular", message = fmt.tprintf("%s via ring is %.3f mm; %.3f mm is the minimum", net_name(b, i32(v.net)), ring, MIN_RING), at = v.at, node_a = v.node, node_b = v.node})
		}
		if v.drill < MIN_DRILL - SLACK {
			report(r, {rule = "drill", message = fmt.tprintf("%s via drill is %.3f mm; %.3f mm is the minimum", net_name(b, i32(v.net)), v.drill, MIN_DRILL), at = v.at, node_a = v.node, node_b = v.node})
		}
	}
	for &p in b.pads {
		if !p.through || !pad_usable(&p) || !pad_plated(&p) || p.drill <= 0 {
			continue
		}
		ring := (min(p.size.x, p.size.y) - p.drill) / 2
		if ring < MIN_RING - SLACK {
			node := pad_node(b, &p)
			report(r, {rule = "annular", message = fmt.tprintf("pad %s ring is %.3f mm; %.3f mm is the minimum", p.name, ring, MIN_RING), at = p.at, node_a = node, node_b = node})
		}
	}
}

@(private)
check_drills :: proc(b: ^core.Board_Out, r: ^Report) {
	drills := board_drills(b)
	boxes := make([]Rect, len(drills), context.temp_allocator)
	for d, i in drills {
		boxes[i] = {d.at - d.d / 2 - MIN_DRILL_GAP / 2, d.at + d.d / 2 + MIN_DRILL_GAP / 2}
	}
	grid := grid_build(boxes)
	for y in 0 ..< grid.ny {
		for x in 0 ..< grid.nx {
			k := y * grid.nx + x
			cell := grid.items[grid.start[k]:grid.start[k + 1]]
			for i, at in cell {
				for j in cell[at + 1:] {
					if !rect_overlap(boxes[i], boxes[j]) {
						continue
					}
					a, e := &drills[i], &drills[j]
					v := e.at - a.at
					gap := math.sqrt(v.x * v.x + v.y * v.y) - (a.d + e.d) / 2
					if gap >= MIN_DRILL_GAP - SLACK {
						continue
					}
					cx, cy := grid_cell(&grid, {max(boxes[i].min.x, boxes[j].min.x), max(boxes[i].min.y, boxes[j].min.y)})
					if cx != x || cy != y {
						continue
					}
					report(r, {rule = "drill_spacing", message = fmt.tprintf("drills are %.3f mm apart; %.3f mm needed", gap, MIN_DRILL_GAP), at = (a.at + e.at) / 2, node_a = a.node, node_b = e.node})
					if r.full {
						return
					}
				}
			}
		}
	}
	for &h in b.holes {
		if !hole_usable(&h) {
			report(r, {rule = "geometry", message = "a hole has unusable geometry", node_a = h.node, node_b = h.node})
		}
	}
}

@(private)
check_edges :: proc(b: ^core.Board_Out, c: ^Copper, r: ^Report) {
	outline := outline_loops(b)
	loop_edges := make([dynamic]Loop_Edge, 0, 64, context.temp_allocator)
	for loop in outline {
		for i in 0 ..< len(loop) {
			p, q := loop[i], loop[(i + 1) % len(loop)]
			append(&loop_edges, Loop_Edge{{f64(p.x), f64(p.y)}, {f64(q.x), f64(q.y)}, 0})
		}
	}
	bands := bands_build(loop_edges[:])
	bounds := loops_bounds(outline)
	simple := !b.custom_outline
	radius := clamp(b.radius, 0, min(board_size(b).x, board_size(b).y) / 2) if b.radius > 0 else 0
	safe := rect_grow(bounds, -(radius * 0.3 + MIN_EDGE))
	seen := make([]bool, len(b.traces), context.temp_allocator)
	for &it, i in c.items {
		box := c.boxes[i]
		if simple && box.min.x >= safe.min.x && box.min.y >= safe.min.y && box.max.x <= safe.max.x && box.max.y <= safe.max.y {
			continue
		}
		if it.kind == .Trace && seen[it.index] {
			continue
		}
		if it.kind == .Pad && b.pads[it.index].through && b.pads[it.index].name == "SHIELD" {
			continue
		}
		gap := max(f32)
		if bands_parity(&bands, {f64(it.shape.c.x), f64(it.shape.c.y)}) == 0 {
			gap = -1
		} else {
			grown := rect_grow(box, MIN_EDGE)
			for e in loop_edges {
				p, q := core.Vec2{f32(e.a.x), f32(e.a.y)}, core.Vec2{f32(e.b.x), f32(e.b.y)}
				if !rect_overlap(grown, {{min(p.x, q.x), min(p.y, q.y)}, {max(p.x, q.x), max(p.y, q.y)}}) {
					continue
				}
				gap = min(gap, shape_distance(it.shape, shape_segment(p, q, 0), MIN_EDGE))
			}
		}
		if gap < MIN_EDGE - SLACK {
			if it.kind == .Trace {
				seen[it.index] = true
			}
			text := fmt.tprintf("%s is %.3f mm from the board edge; %.3f mm needed", item_label(b, &it), gap, MIN_EDGE) if gap > 0 else fmt.tprintf("%s crosses the board edge", item_label(b, &it))
			report(r, {rule = "edge", message = text, at = it.shape.c, layer = layer_of(it.layers), node_a = it.node, node_b = it.node})
			if r.full {
				return
			}
		}
	}
	clearance := board_clearance(b)
	drills := board_drills(b)
	for &d in drills {
		if d.plated {
			continue
		}
		s := shape_disc(d.at, d.d / 2)
		box := rect_grow(shape_bounds(s), clearance)
		x0, y0 := grid_cell(&c.grid, box.min)
		x1, y1 := grid_cell(&c.grid, box.max)
		hits := 0
		for y in y0 ..= y1 {
			for x in x0 ..= x1 {
				k := y * c.grid.nx + x
				for j in c.grid.items[c.grid.start[k]:c.grid.start[k + 1]] {
					it := &c.items[j]
					if it.node == d.node || !rect_overlap(box, c.boxes[j]) {
						continue
					}
					overlap := shape_distance(s, it.shape, clearance)
					cx, cy := grid_cell(&c.grid, {max(box.min.x, c.boxes[j].min.x), max(box.min.y, c.boxes[j].min.y)})
					if overlap >= clearance - SLACK || cx != x || cy != y || hits > 16 {
						continue
					}
					hits += 1
					report(r, {rule = "hole", message = fmt.tprintf("%s is %.3f mm from a hole; %.3f mm needed", item_label(b, it), max(overlap, 0), clearance), at = d.at, layer = layer_of(it.layers), node_a = it.node, node_b = d.node})
				}
			}
		}
	}
}

@(private)
check_courts :: proc(b: ^core.Board_Out, r: ^Report) {
	boxes := make([]Rect, len(b.comps), context.temp_allocator)
	for c, i in b.comps {
		boxes[i] = {c.court[0], c.court[1]}
	}
	grid := grid_build(boxes)
	quarter :: proc(rot: f32) -> bool {
		t := finite(rot) / (math.PI / 2)
		return abs(t - math.round(t)) < 1e-4
	}
	for y in 0 ..< grid.ny {
		for x in 0 ..< grid.nx {
			k := y * grid.nx + x
			cell := grid.items[grid.start[k]:grid.start[k + 1]]
			for i, at in cell {
				for j in cell[at + 1:] {
					a, e := &b.comps[i], &b.comps[j]
					if a.side != e.side || a.pad_count <= 0 || e.pad_count <= 0 || !rect_overlap(rect_grow(boxes[i], -0.005), rect_grow(boxes[j], -0.005)) {
						continue
					}
					cx, cy := grid_cell(&grid, {max(boxes[i].min.x, boxes[j].min.x), max(boxes[i].min.y, boxes[j].min.y)})
					if cx != x || cy != y {
						continue
					}
					if !quarter(a.rot) || !quarter(e.rot) {
						sa, oka := court_shape(a)
						se, oke := court_shape(e)
						if oka && oke && shape_distance(sa, se, 0) > -0.01 {
							continue
						}
					}
					lo := core.Vec2{max(boxes[i].min.x, boxes[j].min.x), max(boxes[i].min.y, boxes[j].min.y)}
					hi := core.Vec2{min(boxes[i].max.x, boxes[j].max.x), min(boxes[i].max.y, boxes[j].max.y)}
					report(r, {rule = "courtyard", message = fmt.tprintf("%s and %s are too close together", a.name, e.name), at = (lo + hi) / 2, layer = 0 if a.side == .Top else board_layers(b) - 1, node_a = a.node, node_b = e.node})
					if r.full {
						return
					}
				}
			}
		}
	}
}
