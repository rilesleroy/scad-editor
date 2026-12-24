package tools

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:sdf"

Copper_Kind :: enum u8 {
	Pad,
	Trace,
	Via,
	Zone,
}

Copper :: struct {
	kind:    Copper_Kind,
	index:   int,
	segment: int,
	cluster: int,
}

Routed :: struct {
	net:   int,
	layer: int,
	width: f32,
	path:  []core.Vec2,
}

Router :: struct {
	b:         ^core.Board_Out,
	nx, ny:    int,
	step:      f32,
	origin:    core.Vec2,
	center:    core.Vec2,
	layers:    int,
	outside:   []bool,
	blocked:   []bool,
	via_stop:  []bool,
	cost:      []u32,
	from:      []i32,
	owner:     []i32,
	traces:    [dynamic]Routed,
	vias:      [dynamic]core.Via_Out,
	via_d:     f32,
	via_drill: f32,
	clearance: f32,
	edge:      f32,
	margin:    f32,
	ring:      [RING][dynamic]Front,
}

Front :: struct {
	cost: u32,
	cell: i32,
}

RING :: 256
VIA_COST :: 160

segment_point :: proc(p, a, b: core.Vec2) -> (core.Vec2, f32) {
	ab := b - a
	l := linalg.dot(ab, ab)
	t := clamp(linalg.dot(p - a, ab) / l, 0, 1) if l > 0 else 0
	q := a + ab * t
	return q, linalg.length(p - q)
}

segments_cross :: proc(a, b, c, d: core.Vec2) -> bool {
	side :: proc(p, q, r: core.Vec2) -> f32 {
		return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
	}
	return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
}

segment_distance :: proc(a, b, c, d: core.Vec2) -> f32 {
	if segments_cross(a, b, c, d) {
		return 0
	}
	_, r0 := segment_point(a, c, d)
	_, r1 := segment_point(b, c, d)
	_, r2 := segment_point(c, a, b)
	_, r3 := segment_point(d, a, b)
	return min(r0, r1, r2, r3)
}

pad_local :: proc(p: ^core.Pad, q: core.Vec2) -> core.Vec2 {
	v := q - p.at
	s, c := math.sin(-p.rot), math.cos(-p.rot)
	return {c * v.x - s * v.y, s * v.x + c * v.y}
}

pad_distance :: proc(p: ^core.Pad, q: core.Vec2) -> f32 {
	v := pad_local(p, q)
	d := core.Vec2{abs(v.x), abs(v.y)} - p.size / 2
	out := core.Vec2{max(d.x, 0), max(d.y, 0)}
	return linalg.length(out) + min(max(d.x, d.y), 0)
}

pad_segment_distance :: proc(p: ^core.Pad, a, b: core.Vec2) -> f32 {
	n := clamp(int(linalg.length(b - a) / max(0.05, min(p.size.x, p.size.y) / 4)), 1, 2000)
	best := max(f32)
	for i in 0 ..= n {
		best = min(best, pad_distance(p, linalg.lerp(a, b, f32(i) / f32(n))))
	}
	return best
}

pad_on :: proc(b: ^core.Board_Out, p: ^core.Pad, layer: int) -> bool {
	return p.through || layer == (top_layer() if p.side == .Top else bottom_layer(b))
}

inside_points :: proc(points: []core.Vec2, p: core.Vec2) -> bool {
	inside := false
	k := len(points) - 1
	for i in 0 ..< len(points) {
		a, b := points[i], points[k]
		if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
			inside = !inside
		}
		k = i
	}
	return inside
}

zone_holds :: proc(z: ^core.Zone_Out, p: core.Vec2) -> bool {
	return len(z.points) < 3 || inside_points(z.points, p)
}

router_make :: proc(b: ^core.Board_Out) -> (r: Router) {
	r.b = b
	r.layers = 1 if max(1, b.layers) == 1 else 2
	fine := min(b.size.x, b.size.y)
	for p in b.pads {
		fine = min(fine, p.size.x, p.size.y)
	}
	r.step = 0.1 if fine < 0.45 else 0.2
	area := b.size.x * b.size.y
	r.step = max(r.step, math.sqrt(area / 500000))
	r.nx = int(b.size.x / r.step) + 1
	r.ny = int(b.size.y / r.step) + 1
	if b.custom_outline && !core.aabb_empty(b.outline.bounds) {
		r.center = (b.outline.bounds.min.xy + b.outline.bounds.max.xy) / 2
	}
	r.origin = r.center - core.Vec2{f32(r.nx - 1), f32(r.ny - 1)} * r.step / 2
	r.clearance = max(b.clearance, 0.05)
	r.edge = max(r.clearance, 0.3)
	via_d, _ := core_default(.Via, .D)
	via_hole, _ := core_default(.Via, .Hole)
	r.via_d, r.via_drill = f32(via_d), f32(via_hole)
	plane := r.nx * r.ny
	r.outside = make([]bool, plane)
	r.blocked = make([]bool, plane * 2)
	r.via_stop = make([]bool, plane)
	r.cost = make([]u32, plane * 2)
	r.from = make([]i32, plane * 2)
	r.owner = make([]i32, plane * 2)
	r.traces = make([dynamic]Routed)
	r.vias = make([dynamic]core.Via_Out)
	return
}

router_clear :: proc(r: ^Router) {
	for t in r.traces {
		delete(t.path)
	}
	clear(&r.traces)
	clear(&r.vias)
}

router_free :: proc(r: ^Router) {
	router_clear(r)
	delete(r.outside)
	delete(r.blocked)
	delete(r.via_stop)
	delete(r.cost)
	delete(r.from)
	delete(r.owner)
	delete(r.traces)
	delete(r.vias)
	for q in r.ring {
		delete(q)
	}
}

cell_at :: proc(r: ^Router, p: core.Vec2) -> (x, y: int) {
	q := (p - r.origin) / r.step
	return clamp(int(math.round(q.x)), 0, r.nx - 1), clamp(int(math.round(q.y)), 0, r.ny - 1)
}

cell_point :: proc(r: ^Router, cell: int) -> core.Vec2 {
	c := cell % (r.nx * r.ny)
	return r.origin + core.Vec2{f32(c % r.nx), f32(c / r.nx)} * r.step
}

plane_layer :: proc(r: ^Router, plane: int) -> int {
	return top_layer() if plane == 0 else bottom_layer(r.b)
}

stamp :: proc(r: ^Router, grid: []bool, lo, hi: core.Vec2, reach: f32, shape: rawptr, distance: proc(shape: rawptr, p: core.Vec2) -> f32) {
	x0, y0 := cell_at(r, lo - reach)
	x1, y1 := cell_at(r, hi + reach)
	for y in y0 ..= y1 {
		for x in x0 ..= x1 {
			i := y * r.nx + x
			if !grid[i] && distance(shape, cell_point(r, i)) < reach - 1e-4 {
				grid[i] = true
			}
		}
	}
}

Stroke :: struct {
	a, b: core.Vec2,
}

stroke_distance :: proc(shape: rawptr, p: core.Vec2) -> f32 {
	s := (^Stroke)(shape)
	_, d := segment_point(p, s.a, s.b)
	return d
}

pad_shape_distance :: proc(shape: rawptr, p: core.Vec2) -> f32 {
	return pad_distance((^core.Pad)(shape), p)
}

stamp_stroke :: proc(r: ^Router, layer_mask: [2]bool, a, b: core.Vec2, half, width: f32) {
	plane := r.nx * r.ny
	s := Stroke{a, b}
	lo, hi := linalg.min(a, b), linalg.max(a, b)
	for on, l in layer_mask {
		if on {
			stamp(r, r.blocked[l * plane:(l + 1) * plane], lo, hi, half + r.clearance + width / 2, &s, stroke_distance)
		}
	}
	stamp(r, r.via_stop, lo, hi, half + r.clearance + r.via_d / 2, &s, stroke_distance)
}

planes_of :: proc(r: ^Router, layer: int) -> [2]bool {
	return {layer == top_layer(), layer == bottom_layer(r.b) && r.layers == 2}
}

router_obstacles :: proc(r: ^Router, net: int, width: f32) {
	plane := r.nx * r.ny
	copy(r.blocked[:plane], r.outside)
	copy(r.blocked[plane:], r.outside)
	copy(r.via_stop, r.outside)
	b := r.b
	for &p in b.pads {
		reach := linalg.length(p.size) / 2
		lo, hi := p.at - reach, p.at + reach
		if p.net != net || net < 0 {
			for l in 0 ..< 2 {
				if pad_on(b, &p, plane_layer(r, l)) && (l == 0 || r.layers == 2) {
					stamp(r, r.blocked[l * plane:(l + 1) * plane], lo, hi, r.clearance + width / 2, &p, pad_shape_distance)
				}
			}
			stamp(r, r.via_stop, lo, hi, r.clearance + r.via_d / 2, &p, pad_shape_distance)
		} else {
			stamp(r, r.via_stop, lo, hi, r.via_d / 2 + 0.05, &p, pad_shape_distance)
		}
	}
	for t in b.traces {
		if t.net == net {
			continue
		}
		for i in 1 ..< len(t.path) {
			stamp_stroke(r, planes_of(r, t.layer), t.path[i - 1], t.path[i], t.width / 2, width)
		}
	}
	for t in r.traces {
		if t.net == net {
			continue
		}
		for i in 1 ..< len(t.path) {
			stamp_stroke(r, planes_of(r, t.layer), t.path[i - 1], t.path[i], t.width / 2, width)
		}
	}
	lists := [2][]core.Via_Out{b.vias[:], r.vias[:]}
	for list in lists {
		for v in list {
			if v.net != net {
				stamp_stroke(r, {true, true}, v.at, v.at, v.d / 2, width)
			} else {
				stop_near_via(r, v)
			}
		}
	}
	for h in b.holes {
		extra := max(0, r.edge - r.clearance)
		stamp_stroke(r, {true, true}, h.at, h.at, h.d / 2 + extra, width)
	}
}

stop_near_via :: proc(r: ^Router, v: core.Via_Out) {
	s := Stroke{v.at, v.at}
	stamp(r, r.via_stop, v.at, v.at, v.drill / 2 + r.via_drill / 2 + 0.25, &s, stroke_distance)
}

router_outside :: proc(r: ^Router, width: f32) {
	half := r.b.size / 2
	margin := r.edge + max(width, r.via_d) / 2
	if margin == r.margin {
		return
	}
	r.margin = margin
	for i in 0 ..< r.nx * r.ny {
		p := cell_point(r, i)
		away := p - r.center
		d := max(abs(away.x) - half.x, abs(away.y) - half.y)
		if !r.b.custom_outline && r.b.radius > 0 {
			q := core.Vec2{abs(away.x), abs(away.y)} - half + r.b.radius
			if q.x > 0 && q.y > 0 {
				d = linalg.length(q) - r.b.radius
			}
		}
		if r.b.custom_outline && len(r.b.outline.instrs) > 0 {
			d = max(d, sdf.eval(&r.b.outline, {p.x, p.y, 0}))
		}
		r.outside[i] = d > -margin
	}
}

net_copper :: proc(r: ^Router, net: int) -> []Copper {
	out := make([dynamic]Copper, 0, 32, context.temp_allocator)
	b := r.b
	for p, i in b.pads {
		if p.net == net {
			append(&out, Copper{kind = .Pad, index = i})
		}
	}
	for i in 0 ..< len(b.traces) + len(r.traces) {
		t := trace_get(r, i)
		if t.net != net {
			continue
		}
		for k in 1 ..< len(t.path) {
			append(&out, Copper{kind = .Trace, index = i, segment = k})
		}
	}
	for i in 0 ..< len(b.vias) + len(r.vias) {
		if via_get(r, i).net == net {
			append(&out, Copper{kind = .Via, index = i})
		}
	}
	for z, i in b.zones {
		if z.net == net {
			append(&out, Copper{kind = .Zone, index = i})
		}
	}
	for &c, i in out {
		c.cluster = i
	}
	changed := true
	for changed {
		changed = false
		for i in 0 ..< len(out) {
			for k in i + 1 ..< len(out) {
				if out[i].cluster != out[k].cluster && copper_touch(r, out[i], out[k]) {
					keep, drop := min(out[i].cluster, out[k].cluster), max(out[i].cluster, out[k].cluster)
					for &c in out {
						if c.cluster == drop {
							c.cluster = keep
						}
					}
					changed = true
				}
			}
		}
	}
	return out[:]
}

trace_get :: proc(r: ^Router, i: int) -> Routed {
	if i < len(r.b.traces) {
		t := r.b.traces[i]
		return {t.net, t.layer, t.width, t.path}
	}
	return r.traces[i - len(r.b.traces)]
}

via_get :: proc(r: ^Router, i: int) -> core.Via_Out {
	if i < len(r.b.vias) {
		return r.b.vias[i]
	}
	return r.vias[i - len(r.b.vias)]
}

copper_touch :: proc(r: ^Router, x, y: Copper) -> bool {
	a, b := x, y
	if a.kind > b.kind {
		a, b = b, a
	}
	board := r.b
	switch a.kind {
	case .Pad:
		p := &board.pads[a.index]
		switch b.kind {
		case .Pad:
			q := &board.pads[b.index]
			same := p.through || q.through || p.side == q.side
			return same && (pad_distance(p, q.at) <= 0 || pad_distance(q, p.at) <= 0)
		case .Trace:
			t := trace_get(r, b.index)
			return pad_on(board, p, t.layer) && pad_segment_distance(p, t.path[b.segment - 1], t.path[b.segment]) <= t.width / 2
		case .Via:
			v := via_get(r, b.index)
			return pad_distance(p, v.at) <= v.d / 2
		case .Zone:
			z := &board.zones[b.index]
			return pad_on(board, p, z.layer) && zone_holds(z, p.at)
		}
	case .Trace:
		t := trace_get(r, a.index)
		p, q := t.path[a.segment - 1], t.path[a.segment]
		#partial switch b.kind {
		case .Trace:
			u := trace_get(r, b.index)
			return t.layer == u.layer && segment_distance(p, q, u.path[b.segment - 1], u.path[b.segment]) <= (t.width + u.width) / 2
		case .Via:
			v := via_get(r, b.index)
			_, d := segment_point(v.at, p, q)
			return d <= (v.d + t.width) / 2
		case .Zone:
			z := &board.zones[b.index]
			return t.layer == z.layer && (zone_holds(z, p) || zone_holds(z, q))
		}
	case .Via:
		v := via_get(r, a.index)
		#partial switch b.kind {
		case .Via:
			w := via_get(r, b.index)
			return linalg.length(v.at - w.at) <= (v.d + w.d) / 2
		case .Zone:
			return zone_holds(&board.zones[b.index], v.at)
		}
	case .Zone:
		return board.zones[a.index].layer == board.zones[b.index].layer
	}
	return false
}

mark_copper :: proc(r: ^Router, list: []Copper) {
	plane := r.nx * r.ny
	for &o in r.owner {
		o = -1
	}
	for c, i in list {
		tag := i32(i)
		switch c.kind {
		case .Pad:
			p := &r.b.pads[c.index]
			reach := linalg.length(p.size) / 2
			x0, y0 := cell_at(r, p.at - reach)
			x1, y1 := cell_at(r, p.at + reach)
			for l in 0 ..< r.layers {
				if !pad_on(r.b, p, plane_layer(r, l)) {
					continue
				}
				for y in y0 ..= y1 {
					for x in x0 ..= x1 {
						k := y * r.nx + x
						if pad_distance(p, cell_point(r, k)) <= -r.step * 0.25 {
							r.owner[l * plane + k] = tag
						}
					}
				}
				x, y := cell_at(r, p.at)
				r.owner[l * plane + y * r.nx + x] = tag
			}
		case .Trace:
			t := trace_get(r, c.index)
			a, b := t.path[c.segment - 1], t.path[c.segment]
			on := planes_of(r, t.layer)
			n := max(1, int(linalg.length(b - a) / r.step))
			for k in 0 ..= n {
				x, y := cell_at(r, linalg.lerp(a, b, f32(k) / f32(n)))
				for l in 0 ..< r.layers {
					if on[l] {
						r.owner[l * plane + y * r.nx + x] = tag
					}
				}
			}
		case .Via:
			x, y := cell_at(r, via_get(r, c.index).at)
			for l in 0 ..< r.layers {
				r.owner[l * plane + y * r.nx + x] = tag
			}
		case .Zone:
			z := &r.b.zones[c.index]
			on := planes_of(r, z.layer)
			for l in 0 ..< r.layers {
				if !on[l] {
					continue
				}
				for k in 0 ..< plane {
					if !r.blocked[l * plane + k] && r.owner[l * plane + k] < 0 && zone_holds(z, cell_point(r, k)) {
						r.owner[l * plane + k] = tag
					}
				}
			}
		}
	}
}

anchor :: proc(r: ^Router, c: Copper, p: core.Vec2) -> core.Vec2 {
	switch c.kind {
	case .Pad:
		return r.b.pads[c.index].at
	case .Trace:
		t := trace_get(r, c.index)
		q, _ := segment_point(p, t.path[c.segment - 1], t.path[c.segment])
		return q
	case .Via:
		return via_get(r, c.index).at
	case .Zone:
	}
	return p
}

front_push :: #force_inline proc(r: ^Router, estimate, cost: u32, cell: int) {
	append(&r.ring[estimate % RING], Front{cost, i32(cell)})
}

octile :: #force_inline proc "contextless" (dx, dy: int) -> u32 {
	return u32(10 * max(dx, dy) + 4 * min(dx, dy))
}

route_join :: proc(r: ^Router, net: int, width: f32, list: []Copper) -> bool {
	plane := r.nx * r.ny
	total := plane * r.layers
	first := list[0].cluster
	for c in list {
		if c.kind != .Zone {
			first = c.cluster
			break
		}
	}
	for i in 0 ..< total {
		r.cost[i] = max(u32)
		r.from[i] = -1
	}
	for &q in r.ring {
		clear(&q)
	}
	lo, hi := [2]int{max(int), max(int)}, [2]int{-1, -1}
	open := 0
	for i in 0 ..< total {
		o := r.owner[i]
		if o >= 0 && list[o].cluster != first {
			at := [2]int{i % plane % r.nx, i % plane / r.nx}
			lo, hi = {min(lo.x, at.x), min(lo.y, at.y)}, {max(hi.x, at.x), max(hi.y, at.y)}
		}
	}
	if hi.x < 0 {
		return false
	}
	least := max(u32)
	for i in 0 ..< total {
		o := r.owner[i]
		if o >= 0 && list[o].cluster == first {
			x, y := i % plane % r.nx, i % plane / r.nx
			r.cost[i] = 0
			least = min(least, octile(max(lo.x - x, x - hi.x, 0), max(lo.y - y, y - hi.y, 0)))
		}
	}
	waiting := make([dynamic]Front, 0, 256, context.temp_allocator)
	for i in 0 ..< total {
		if r.cost[i] == 0 {
			x, y := i % plane % r.nx, i % plane / r.nx
			h := octile(max(lo.x - x, x - hi.x, 0), max(lo.y - y, y - hi.y, 0))
			if h < least + RING {
				front_push(r, h, 0, i)
				open += 1
			} else {
				append(&waiting, Front{h, i32(i)})
			}
		}
	}
	goal := -1
	search: for now := least; open > 0 || len(waiting) > 0; now += 1 {
		for i := 0; i < len(waiting); {
			if waiting[i].cost < now + RING {
				front_push(r, waiting[i].cost, 0, int(waiting[i].cell))
				open += 1
				unordered_remove(&waiting, i)
			} else {
				i += 1
			}
		}
		bucket := &r.ring[now % RING]
		for len(bucket) > 0 {
			f := pop(bucket)
			open -= 1
			i := int(f.cell)
			if f.cost != r.cost[i] {
				continue
			}
			o := r.owner[i]
			if o >= 0 && list[o].cluster != first {
				goal = i
				break search
			}
			l := 1 if i >= plane else 0
			k := i - l * plane
			y := k / r.nx
			x := k - y * r.nx
			for dy in -1 ..= 1 {
				ny := y + dy
				if ny < 0 || ny >= r.ny {
					continue
				}
				for dx in -1 ..= 1 {
					nx := x + dx
					if (dx == 0 && dy == 0) || nx < 0 || nx >= r.nx {
						continue
					}
					n := l * plane + ny * r.nx + nx
					price := f.cost + (14 if dx != 0 && dy != 0 else 10)
					if price >= r.cost[n] {
						continue
					}
					if r.blocked[n] {
						no := r.owner[n]
						if no < 0 || list[no].kind != .Pad {
							continue
						}
					}
					r.cost[n] = price
					r.from[n] = i32(i)
					front_push(r, price + octile(max(lo.x - nx, nx - hi.x, 0), max(lo.y - ny, ny - hi.y, 0)), price, n)
					open += 1
				}
			}
			if r.layers == 2 && !r.via_stop[k] {
				n := (1 - l) * plane + k
				price := f.cost + VIA_COST
				if !r.blocked[n] && price < r.cost[n] {
					r.cost[n] = price
					r.from[n] = i32(i)
					front_push(r, price + octile(max(lo.x - x, x - hi.x, 0), max(lo.y - y, y - hi.y, 0)), price, n)
					open += 1
				}
			}
		}
	}
	if goal < 0 {
		return false
	}
	cells := make([dynamic]int, 0, 256, context.temp_allocator)
	for i := goal; i >= 0; i = int(r.from[i]) {
		append(&cells, i)
	}
	points := make([dynamic]core.Vec2, 0, 64, context.temp_allocator)
	end_copper := list[r.owner[goal]]
	append(&points, anchor(r, end_copper, cell_point(r, goal)))
	append(&points, cell_point(r, goal))
	for i in 1 ..< len(cells) {
		if cells[i] / plane != cells[i - 1] / plane {
			at := cell_point(r, cells[i])
			append(&r.vias, core.Via_Out{net = net, at = round_point(at), d = r.via_d, drill = r.via_drill})
			finish_trace(r, net, plane_layer(r, cells[i - 1] / plane), width, points[:])
			clear(&points)
		}
		append(&points, cell_point(r, cells[i]))
	}
	start := cells[len(cells) - 1]
	append(&points, anchor(r, list[r.owner[start]], cell_point(r, start)))
	finish_trace(r, net, plane_layer(r, start / plane), width, points[:])
	return true
}

round_point :: proc(p: core.Vec2) -> core.Vec2 {
	return {math.round(p.x * 1000) / 1000, math.round(p.y * 1000) / 1000}
}

finish_trace :: proc(r: ^Router, net, layer: int, width: f32, points: []core.Vec2) {
	path := make([dynamic]core.Vec2, 0, 16)
	for raw in points {
		p := round_point(raw)
		if len(path) > 0 && linalg.length(p - path[len(path) - 1]) < 0.002 {
			continue
		}
		if len(path) >= 2 {
			a, b := path[len(path) - 2], path[len(path) - 1]
			_, off := segment_point(b, a, p)
			if off < 0.002 {
				path[len(path) - 1] = p
				continue
			}
		}
		append(&path, p)
	}
	if len(path) < 2 {
		delete(path)
		return
	}
	append(&r.traces, Routed{net, layer, width, path[:]})
}

route_net :: proc(r: ^Router, net: int, width: f32) -> bool {
	pad_width := width
	for p in r.b.pads {
		if p.net == net {
			pad_width = min(pad_width, max(0.1, min(p.size.x, p.size.y)))
		}
	}
	widths := [3]f32{pad_width, min(pad_width, 0.2), min(pad_width, 0.15)}
	for w, i in widths {
		if i > 0 && w == widths[i - 1] {
			continue
		}
		ready := false
		seen := 0
		for {
			list := net_copper(r, net)
			split := false
			for c in list {
				split |= c.cluster != list[0].cluster
			}
			if !split {
				return true
			}
			if !ready {
				router_obstacles(r, net, w)
				ready = true
			} else {
				for v in r.vias[seen:] {
					stop_near_via(r, v)
				}
			}
			seen = len(r.vias)
			mark_copper(r, list)
			route_join(r, net, w, list) or_break
		}
	}
	return false
}

net_split :: proc(r: ^Router, net: int) -> bool {
	list := net_copper(r, net)
	for c in list {
		if c.cluster != list[0].cluster {
			return true
		}
	}
	return false
}

net_reach :: proc(b: ^core.Board_Out, net: int) -> f32 {
	lo, hi := core.Vec2{max(f32), max(f32)}, core.Vec2{min(f32), min(f32)}
	for p in b.pads {
		if p.net == net {
			lo, hi = linalg.min(lo, p.at), linalg.max(hi, p.at)
		}
	}
	return max(0, hi.x - lo.x) + max(0, hi.y - lo.y)
}

autoroute :: proc(r: ^Router, nets: []int, width: f32) -> (left: []int) {
	order := make([dynamic]int, 0, len(nets), context.temp_allocator)
	for n in nets {
		if net_split(r, n) {
			append(&order, n)
		}
	}
	for i in 1 ..< len(order) {
		for k := i; k > 0 && net_reach(r.b, order[k]) < net_reach(r.b, order[k - 1]); k -= 1 {
			order[k], order[k - 1] = order[k - 1], order[k]
		}
	}
	best := max(int)
	stale := 0
	for try in 0 ..< 8 {
		router_clear(r)
		missed := make([dynamic]int, 0, 4, context.temp_allocator)
		for n in order {
			w := width
			if w <= 0 {
				w = r.b.nets[n].width
			}
			if w <= 0 {
				w = f32(first_num(core_default(.Trace, .W)))
			}
			router_outside(r, w)
			if !route_net(r, n, w) {
				append(&missed, n)
			}
		}
		if len(missed) == 0 || (len(missed) == best && stale >= 2) || try == 7 {
			return missed[:]
		}
		if len(missed) < best {
			best = len(missed)
			stale = 0
		} else {
			stale += 1
		}
		next := make([dynamic]int, 0, len(order), context.temp_allocator)
		append(&next, ..missed[:])
		for n in order {
			known := false
			for m in missed {
				known |= m == n
			}
			if !known {
				append(&next, n)
			}
		}
		order = next
	}
	return nil
}

add_trace :: proc(d: ^core.Document, board: core.Node_Id, net: string, layer: string, width: f64, path: []f64) -> core.Node_Id {
	id := core.add_node(d, board, .Trace)
	core.set_prop(d, id, .Net, name_expr(d, net))
	core.set_prop(d, id, .Path, points_expr(d, path))
	core.set_prop(d, id, .W, core.num(d, width))
	core.set_prop(d, id, .Layer, core.ident(d, layer))
	return id
}

run_route_trace :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	net := core.NONE_NODE
	if has(&c, "net") && fold(arg_text(&c, "net")) != "all" {
		net = arg_net(&c, board)
	}
	width := arg_num(&c, "w", 0)
	b := board_out(s, board)
	if c.err != "" {
		return fail(c.err)
	}
	if b == nil {
		return fail("That board does not build yet.")
	}
	if has(&c, "path") {
		if net == core.NONE_NODE {
			return fail("A drawn trace needs net.")
		}
		layer := arg_layer(&c, board)
		v, _ := core.arg_get(args, "path")
		path, _ := v.([]f64)
		for i := 0; i + 1 < len(path); i += 2 {
			on_board(&c, board, {path[i], path[i + 1], 0}, 0)
		}
		if c.err != "" {
			return fail(c.err)
		}
		if width == 0 {
			width = first_num(prop_num(d, net, .W))
		}
		if width == 0 {
			width = first_num(core_default(.Trace, .W))
		}
		id := add_trace(d, board, name_of(d, net), layer, width, path)
		choose_only(s, id)
		return node_result(s, fmt.tprintf("Routed %s with a %s mm trace on the %s layer.", name_of(d, net), number_text(width), layer), id)
	}
	if has(&c, "layer") {
		return fail("layer only applies when you give a path. The automatic router picks layers itself.")
	}
	if len(b.nets) == 0 {
		return failf("%s has no nets to route. Join pins with connect_pins first.", capital(display_name(d, board)))
	}
	wanted := make([dynamic]int, 0, len(b.nets), context.temp_allocator)
	for n, i in b.nets {
		if net == core.NONE_NODE || n.node == net {
			append(&wanted, i)
		}
	}
	before := len(ecad.drc(b, context.temp_allocator))
	names := make([]string, len(b.nets), context.temp_allocator)
	for n, i in b.nets {
		names[i] = strings.clone(n.name, context.temp_allocator)
	}
	r := router_make(b)
	defer router_free(&r)
	left := autoroute(&r, wanted[:], f32(width))
	if len(r.traces) + len(r.vias) == 0 {
		if len(left) > 0 {
			return failf("I found no way to route %s. Move parts apart, use thinner traces or add a layer.", names[left[0]])
		}
		if net != core.NONE_NODE {
			return answer(fmt.tprintf("%s is already fully routed.", name_of(d, net)), "", net)
		}
		return answer("Everything is already routed.", "", board)
	}
	for t in r.traces {
		flat := make([]f64, len(t.path) * 2, context.temp_allocator)
		for p, i in t.path {
			flat[i * 2] = round3(p.x)
			flat[i * 2 + 1] = round3(p.y)
		}
		add_trace(d, board, names[t.net], layer_word(b, t.layer), round3(t.width), flat)
	}
	for v in r.vias {
		id := core.add_node(d, board, .Via)
		core.set_prop(d, id, .Net, name_expr(d, names[v.net]))
		core.set_prop(d, id, .At, core.vec(d, round3(v.at.x), round3(v.at.y)))
	}
	traces, vias := len(r.traces), len(r.vias)
	after := before
	if fresh := board_out(s, board); fresh != nil {
		after = len(ecad.drc(fresh, context.temp_allocator))
	}
	j := json_make()
	json_open(&j, '{')
	json_num(&j, "traces", f64(traces))
	json_num(&j, "vias", f64(vias))
	json_open(&j, '[', "unrouted")
	missing := make([]string, len(left), context.temp_allocator)
	for n, i in left {
		json_str(&j, "", names[n])
		missing[i] = names[n]
	}
	json_close(&j, ']')
	json_num(&j, "drc_problems", f64(after))
	json_num(&j, "drc_problems_before", f64(before))
	json_close(&j, '}')
	choose_only(s, board)
	what := name_of(d, net) if net != core.NONE_NODE else "the board"
	if net == core.NONE_NODE && len(left) > 0 {
		what = "part of the board"
	}
	tail := ""
	if len(left) > 0 {
		tail = fmt.tprintf(" I could not route %s.", list_text(missing, 6))
	}
	if after > before {
		tail = fmt.tprintf("%s Run the design rule check: it now reports %s.", tail, plural(after, "problem"))
	}
	return done(fmt.tprintf("Routed %s with %s and %s.%s", what, plural(traces, "trace"), plural(vias, "via"), tail), board, json_text(&j))
}

round3 :: proc(v: f32) -> f64 {
	return math.round(f64(v) * 1000) / 1000
}
