package sdf

import "core:simd"
import "z:core"

OVERLAP_BUDGET :: 1 << 18
OVERLAP_LEVELS :: 14
OVERLAP_REGIONS :: 2048
OVERLAP_SPLITS :: 8
OVERLAP_LEAST_SPLITS :: 3
OVERLAP_ERROR :: f32(5e-3)
OVERLAP_REST :: 4e-2
OVERLAP_COLUMNS :: 8
OVERLAP_COARSEST :: 6
PIECE_DEPTH :: 4
OVERLAP_DEPTH :: f32(2.5e-4)
OVERLAP_DOUBT :: 0.02

@(private)
Curving :: enum u8 {
	Linear,
	Convex,
	Concave,
	Mixed,
}

@(private)
upside_down :: #force_inline proc "contextless" (c: Curving) -> Curving {
	return .Concave if c == .Convex else (.Convex if c == .Concave else c)
}

@(private)
curving_of :: proc(code: []Instruction, scratch: ^[dynamic]Curving) -> Curving {
	resize(scratch, len(code))
	#no_bounds_check for ins, i in code {
		c := Curving.Mixed
		a, b := scratch[ins.a], scratch[ins.b]
		#partial switch ins.op {
		case .Input, .Rigid, .Move, .Reflect, .Scale, .Face, .Prism_Face, .Plane:
			c = .Linear
		case .Box, .Sphere, .Cylinder, .Cone, .Capsule, .Prism, .Wedge, .Rect2, .Circle2, .Slot2, .Side, .Slab:
			c = .Convex
		case .Offset, .Rescale:
			c = a
		case .Negate, .Inner:
			c = upside_down(a)
		case .Union:
			c = .Concave if (a == .Linear || a == .Concave) && (b == .Linear || b == .Concave) else .Mixed
		case .Intersect:
			c = .Convex if (a == .Linear || a == .Convex) && (b == .Linear || b == .Convex) else .Mixed
		case .Subtract:
			c = .Convex if (a == .Linear || a == .Convex) && (b == .Linear || b == .Concave) else .Mixed
		}
		scratch[i] = c
	}
	return scratch[len(code) - 1]
}

@(private)
Overlap_Side :: struct {
	probe:  Probe,
	code:   []Instruction,
	curve:  Curving,
	curves: [dynamic]Curving,
}

@(private)
Overlap :: struct {
	a, b:    Overlap_Side,
	store:   []V,
	prune:   Prune_Scratch,
	volume:  f64,
	doubt:   f64,
	deepest: f32,
	slack:   f32,
	least:   f32,
	enough:  f32,
	regions: int,
	spent:   int,
}

@(private)
Overlap_Region :: struct {
	centre: [3]f32,
	begin:  [2]u32,
	count:  [2]u32,
	level:  int,
	half:   core.Vec3,
}

@(private)
side_use :: proc(s: ^Overlap_Side, code: []Instruction) {
	s.code = code
	points, dists := assign_slots(code, &s.probe.slots)
	registers_reserve(&s.probe.regs, points, dists, 1)
	s.curve = curving_of(code, &s.curves)
}

@(private)
side_distance :: #force_inline proc "contextless" (s: ^Overlap_Side, x, y, z: V) -> V {
	x, y, z := x, y, z
	return distance_kernel(s.code, raw_data(s.probe.builder.constants), {&x, &y, &z}, raw_data(s.probe.regs.points), raw_data(s.probe.regs.dists), 1)[0]
}

@(private)
side_interval :: #force_inline proc "contextless" (s: ^Overlap_Side, region: ^Box_Batch, store: [^]V) -> (lo, hi: V) {
	interval_kernel(s.code, raw_data(s.probe.builder.constants), region, store)
	at := (len(s.code) - 1) * INTERVAL_STRIDE
	return store[at], store[at + 1]
}

@(private)
Plane_Batch :: struct {
	d, x, y, z: [W]f32,
}

@(private)
plane_batch :: #force_inline proc "contextless" (s: ^Overlap_Side, x, y, z: V) -> Plane_Batch {
	x, y, z := x, y, z
	g := gradient_kernel(s.code, raw_data(s.probe.builder.constants), {&x, &y, &z}, raw_data(s.probe.store), 1)
	return {transmute([W]f32)g.d[0], transmute([W]f32)g.x[0], transmute([W]f32)g.y[0], transmute([W]f32)g.z[0]}
}

@(private)
Corners :: [8]V

@(private)
bend_of :: proc "contextless" (s: ^Overlap_Side, x, y, z: V, half: core.Vec3, f: ^Plane_Batch, tangent: bool, low: ^Corners) -> (worst, mean: V) {
	d, gx, gy, gz := transmute(V)f.d, transmute(V)f.x, transmute(V)f.y, transmute(V)f.z
	for corner in 0 ..< 8 {
		ox := V(half.x if corner & 1 != 0 else -half.x)
		oy := V(half.y if corner & 2 != 0 else -half.y)
		oz := V(half.z if corner & 4 != 0 else -half.z)
		here, plane := side_distance(s, x + ox, y + oy, z + oz), d + gx * ox + gy * oy + gz * oz
		off := here - plane
		worst = simd.max(worst, simd.abs(off))
		mean += off
		low[corner] = plane if tangent else here
	}
	mean *= V(1.0 / 24)
	return
}

@(private)
shallowest :: #force_inline proc "contextless" (a, b: ^Corners) -> (best: V) {
	best = V(min(f32))
	for step in 0 ..= 4 {
		t := V(f32(step) * 0.25)
		u := V(1) - t
		least := V(max(f32))
		for corner in 0 ..< 8 {
			least = simd.min(least, a[corner] * u + b[corner] * t)
		}
		best = simd.max(best, least)
	}
	return
}

@(private)
limit_column :: #force_inline proc "contextless" (d, slope: V, lo, hi: V) -> (V, V) {
	flat := simd.lanes_lt(simd.abs(slope), V(1e-6))
	cut := -d / simd.select(flat, V(1), slope)
	rising := simd.lanes_gt(slope, V(0))
	top := simd.select(rising, simd.min(hi, cut), hi)
	bottom := simd.select(rising, lo, simd.max(lo, cut))
	return simd.select(flat, lo, bottom), simd.select(flat, simd.select(simd.lanes_gt(d, V(0)), lo, hi), top)
}

@(private)
clip_cell :: proc "contextless" (a, b: ^Plane_Batch, lane: int, use_a, use_b: bool, half: core.Vec3) -> (volume: f64, middle: core.Vec3) {
	na, nb := core.Vec3{a.x[lane], a.y[lane], a.z[lane]}, core.Vec3{b.x[lane], b.y[lane], b.z[lane]}
	da, db := a.d[lane], b.d[lane]
	guide := na if use_a else nb
	axis := 0
	for i in 1 ..< 3 {
		if abs(guide[i]) > abs(guide[axis]) {
			axis = i
		}
	}
	u, v := (axis + 1) % 3, (axis + 2) % 3
	tall := half[axis]
	total, longest := f32(0), f32(0)
	for row in 0 ..< OVERLAP_COLUMNS {
		pv := ((f32(row) + 0.5) * (2.0 / OVERLAP_COLUMNS) - 1) * half[v]
		for from := 0; from < OVERLAP_COLUMNS; from += W {
			offsets: [W]f32
			for i in 0 ..< W {
				offsets[i] = ((f32(from + i) + 0.5) * (2.0 / OVERLAP_COLUMNS) - 1) * half[u]
			}
			pu := transmute(V)offsets
			lo, hi := V(-tall), V(tall)
			if use_a {
				lo, hi = limit_column(V(da) + pu * V(na[u]) + V(pv * na[v]), V(na[axis]), lo, hi)
			}
			if use_b {
				l, h := limit_column(V(db) + pu * V(nb[u]) + V(pv * nb[v]), V(nb[axis]), V(-tall), V(tall))
				lo, hi = simd.max(lo, l), simd.min(hi, h)
			}
			length := positive(hi - lo)
			total += simd.reduce_add_pairs(length)
			if best := highest(length); best > longest {
				longest = best
				lengths, lows := transmute([W]f32)length, transmute([W]f32)lo
				for i in 0 ..< W {
					if lengths[i] == best {
						middle[axis] = lows[i] + best * 0.5
						middle[u] = offsets[i]
						middle[v] = pv
						break
					}
				}
			}
		}
	}
	volume = f64(total) * f64(4 * half[u] * half[v]) / (OVERLAP_COLUMNS * OVERLAP_COLUMNS)
	return
}

@(private)
Piece :: struct {
	side:   ^Overlap_Side,
	at:     u32,
	negate: bool,
	depth:  int,
}

@(private)
piece_corners :: proc "contextless" (p: Piece, x, y, z: V, half: core.Vec3) -> (low: Corners) {
	part := p.side^
	part.code = part.code[:p.at + 1]
	if part.curves[p.at] == (.Concave if p.negate else .Convex) {
		f := plane_batch(&part, x, y, z)
		bend_of(&part, x, y, z, half, &f, true, &low)
	} else {
		for &v, corner in low {
			v = side_distance(&part, x + V(half.x if corner & 1 != 0 else -half.x), y + V(half.y if corner & 2 != 0 else -half.y), z + V(half.z if corner & 4 != 0 else -half.z))
		}
	}
	if p.negate {
		for &v in low {
			v = -v
		}
	}
	return
}

@(private)
piece_parts :: proc "contextless" (p: Piece) -> (first, second: Piece, every, ok: bool) {
	at, negate := p.at, p.negate
	for {
		ins := p.side.code[at]
		#partial switch ins.op {
		case .Negate:
			at, negate = ins.a, !negate
			continue
		case .Union, .Subtract, .Intersect:
			every = (ins.op == .Union) != negate
			if every && p.side.probe.builder.constants[ins.c] != 0 {
				return
			}
			first = {p.side, ins.a, negate, p.depth + 1}
			second = {p.side, ins.b, negate != (ins.op == .Subtract), p.depth + 1}
			return first, second, every, true
		}
		return
	}
}

@(private)
apart :: proc "contextless" (a, b: Piece, ta, tb: ^Corners, x, y, z: V, half: core.Vec3, least: V) -> VU {
	ta, tb := ta, tb
	fresh: [2]Corners
	open_a, open_b := a.side.curves[a.at] == .Mixed, b.side.curves[b.at] == .Mixed
	if !open_a && !open_b {
		if ta == nil {
			fresh[0] = piece_corners(a, x, y, z, half)
			ta = &fresh[0]
		}
		if tb == nil {
			fresh[1] = piece_corners(b, x, y, z, half)
			tb = &fresh[1]
		}
		return simd.lanes_ge(shallowest(ta, tb), -least)
	}
	if open_a {
		first, second, every, ok := piece_parts(a)
		if !ok || a.depth >= PIECE_DEPTH {
			return VU(0)
		}
		if !open_b && tb == nil {
			fresh[1] = piece_corners(b, x, y, z, half)
			tb = &fresh[1]
		}
		one := apart(first, b, nil, tb, x, y, z, half, least)
		if every && !any_lane(one) {
			return one
		}
		two := apart(second, b, nil, tb, x, y, z, half, least)
		return one & two if every else one | two
	}
	first, second, every, ok := piece_parts(b)
	if !ok || b.depth >= PIECE_DEPTH {
		return VU(0)
	}
	if ta == nil {
		fresh[0] = piece_corners(a, x, y, z, half)
		ta = &fresh[0]
	}
	one := apart(a, first, ta, nil, x, y, z, half, least)
	if every && !any_lane(one) {
		return one
	}
	two := apart(a, second, ta, nil, x, y, z, half, least)
	return one & two if every else one | two
}

@(private)
overlap_cells :: proc(o: ^Overlap, cells: [][3]f32, half: core.Vec3, next: ^[dynamic][3]f32, crowded, last, settled, coarse: bool) {
	for from := 0; from < len(cells); from += W {
		count := min(W, len(cells) - from)
		x, y, z: [W]f32
		for i in 0 ..< W {
			c := cells[from + min(i, count - 1)]
			x[i], y[i], z[i] = c.x, c.y, c.z
		}
		vx, vy, vz := transmute(V)x, transmute(V)y, transmute(V)z
		region := Box_Batch{vx, vy, vz, V(half.x), V(half.y), V(half.z)}
		alo, ahi := side_interval(&o.a, &region, raw_data(o.store))
		blo, bhi := side_interval(&o.b, &region, raw_data(o.store))
		meets := simd.lanes_lt(alo, V(-o.least)) & simd.lanes_lt(blo, V(-o.least))
		if !any_lane(meets) {
			continue
		}
		cut_a, cut_b := simd.lanes_ge(ahi, V(0)), simd.lanes_ge(bhi, V(0))
		fa, fb := plane_batch(&o.a, vx, vy, vz), plane_batch(&o.b, vx, vy, vz)
		bent: [W]u32
		if !settled {
			slack := V(max(o.slack, -o.deepest * OVERLAP_ERROR))
			low_a, low_b: Corners
			bend_a, lift_a := bend_of(&o.a, vx, vy, vz, half, &fa, o.a.curve == .Convex, &low_a)
			bend_b, lift_b := bend_of(&o.b, vx, vy, vz, half, &fb, o.b.curve == .Convex, &low_b)
			bent = transmute([W]u32)((simd.lanes_gt(bend_a, slack) & cut_a) | (simd.lanes_gt(bend_b, slack) & cut_b))
			if o.a.curve != .Mixed && o.b.curve != .Mixed {
				meets &= simd.lanes_lt(shallowest(&low_a, &low_b), V(-o.least))
			}
			fa.d = transmute([W]f32)(transmute(V)fa.d + lift_a)
			fb.d = transmute([W]f32)(transmute(V)fb.d + lift_b)
		}
		open, by_a, by_b := transmute([W]u32)meets, transmute([W]u32)cut_a, transmute([W]u32)cut_b
		tx, ty, tz := x, y, z
		volumes: [W]f64
		tried := false
		waiting: [W]u32
		unsure: [W]bool
		for i in 0 ..< count {
			if open[i] == 0 {
				continue
			}
			if by_a[i] | by_b[i] == 0 {
				volumes[i] = 8 * f64(half.x) * f64(half.y) * f64(half.z)
				tried = true
				continue
			}
			if (bent[i] == 0 || last) && !coarse {
				unsure[i] = bent[i] != 0
				volume, middle := clip_cell(&fa, &fb, i, by_a[i] != 0, by_b[i] != 0, half)
				if volume > 0 || crowded {
					if volume > 0 {
						volumes[i] = volume
						tx[i] += middle.x
						ty[i] += middle.y
						tz[i] += middle.z
						tried = true
					}
					continue
				}
			}
			waiting[i] = max(u32)
		}
		if pending := transmute(VU)waiting; any_lane(pending) {
			if !last && (o.a.curve == .Mixed || o.b.curve == .Mixed) {
				whole_a, whole_b := Piece{&o.a, u32(len(o.a.code) - 1), false, 0}, Piece{&o.b, u32(len(o.b.code) - 1), false, 0}
				waiting = transmute([W]u32)(pending & ~apart(whole_a, whole_b, nil, nil, vx, vy, vz, half, V(o.least)))
			}
			for i in 0 ..< count {
				if waiting[i] != 0 {
					append(next, cells[from + i])
				}
			}
		}
		if tried {
			px, py, pz := transmute(V)tx, transmute(V)ty, transmute(V)tz
			worst := simd.max(side_distance(&o.a, px, py, pz), side_distance(&o.b, px, py, pz))
			depths := transmute([W]f32)worst
			for i in 0 ..< count {
				o.doubt += volumes[i] if unsure[i] else 0
				if volumes[i] > 0 && depths[i] < 0 {
					o.volume += volumes[i]
					o.deepest = min(o.deepest, depths[i])
				}
			}
		}
	}
}

@(private)
subdivide :: proc(cells: [][3]f32, half: core.Vec3, next: ^[dynamic][3]f32) -> core.Vec3 {
	longest := max(half.x, half.y, half.z)
	parts: [3]int
	quarter := half
	for i in 0 ..< 3 {
		parts[i] = 1
		if half[i] > longest * 0.6 {
			parts[i] = 2
			quarter[i] = half[i] * 0.5
		}
	}
	clear(next)
	for c in cells {
		for z in 0 ..< parts.z {
			for y in 0 ..< parts.y {
				for x in 0 ..< parts.x {
					p := c
					for k, i in ([3]int{x, y, z}) {
						if parts[i] == 2 {
							p[i] += quarter[i] if k == 1 else -quarter[i]
						}
					}
					append(next, p)
				}
			}
		}
	}
	return quarter
}

@(private)
overlap_split :: proc(o: ^Overlap, from: ^Overlap_Region, codes: []Instruction, cells: ^[dynamic][3]f32, regions: ^[dynamic]Overlap_Region, kept: ^[dynamic]Instruction) {
	quarter := subdivide({from.centre}, from.half, cells)
	sides := [2]^Overlap_Side{&o.a, &o.b}
	for side, i in sides {
		side.code = codes[from.begin[i]:][:from.count[i]]
	}
	x, y, z: [W]f32
	stride := len(o.store) / 2
	for start := 0; start < len(cells); start += W {
		count := min(W, len(cells) - start)
		for i in 0 ..< W {
			c := cells[start + min(i, count - 1)]
			x[i], y[i], z[i] = c.x, c.y, c.z
		}
		region := Box_Batch{transmute(V)x, transmute(V)y, transmute(V)z, V(quarter.x), V(quarter.y), V(quarter.z)}
		alo, _ := side_interval(&o.a, &region, raw_data(o.store))
		blo, _ := side_interval(&o.b, &region, raw_data(o.store[stride:]))
		meets := transmute([W]u32)(simd.lanes_lt(alo, V(-o.least)) & simd.lanes_lt(blo, V(-o.least)))
		for lane in 0 ..< count {
			if meets[lane] == 0 {
				continue
			}
			r := Overlap_Region{centre = cells[start + lane], level = from.level + 1, half = quarter}
			for side, i in sides {
				r.begin[i] = u32(len(kept))
				prune_program(side.code, raw_data(side.probe.builder.constants), ([^]f32)(raw_data(o.store[stride * i:])), lane, o.least, &o.prune, kept, o.least * 8)
				r.count[i] = u32(len(kept)) - r.begin[i]
			}
			append(regions, r)
		}
	}
}

@(private)
overlap_region :: proc(o: ^Overlap, half: core.Vec3, levels, cap: int, cells, next: ^[dynamic][3]f32) {
	half := half
	crowded := false
	before := o.volume
	for level in 0 ..< levels {
		if level > 0 {
			half = subdivide(cells[:], half, next)
			cells^, next^ = next^, cells^
		}
		o.spent += len(cells)
		full := len(cells) > cap
		found := max(o.volume - before, o.volume / f64(o.regions))
		rest := 8 * f64(half.x) * f64(half.y) * f64(half.z) * f64(len(cells)) * min(1, f64(-o.deepest * 1.5 / max(half.x, half.y, half.z)))
		settled := o.deepest < -o.enough && rest < found * OVERLAP_REST
		last := level == levels - 1 || settled || (crowded && full)
		crowded ||= last || full
		clear(next)
		overlap_cells(o, cells[:], half, next, crowded, last, settled, !last && OVERLAP_LEVELS - levels + 1 + level < OVERLAP_COARSEST)
		cells^, next^ = next^, cells^
		if len(cells) == 0 {
			break
		}
	}
}

overlap :: proc(a, b: ^core.Tape, ma, mb: core.Mat4) -> f64 {
	bounds, meets := overlap_bounds(a, b, ma, mb)
	if !meets {
		return 0
	}
	ma, mb := ma, mb
	o: Overlap
	probe_make(&o.a.probe, a, 1, &ma)
	defer probe_free(&o.a.probe)
	probe_make(&o.b.probe, b, 1, &mb)
	defer probe_free(&o.b.probe)
	if !o.a.probe.ok || !o.b.probe.ok {
		return 0
	}
	defer prune_scratch_free(&o.prune)
	code_a, code_b := o.a.probe.builder.code[:], o.b.probe.builder.code[:]
	o.store = make([]V, max(len(code_a), len(code_b)) * INTERVAL_STRIDE * 2)
	defer delete(o.store)
	defer delete(o.a.curves)
	defer delete(o.b.curves)
	half := (bounds.max - bounds.min) * 0.5
	extent := max(half.x, half.y, half.z)
	reach := f32(0)
	for i in 0 ..< 3 {
		reach = max(reach, abs(bounds.min[i]), abs(bounds.max[i]))
	}
	o.slack = 1e-5 * extent + 1e-6
	o.enough = max(OVERLAP_DEPTH, reach * 4e-6)
	o.least = o.enough * 0.5
	cells, next: [dynamic][3]f32
	defer delete(cells)
	defer delete(next)
	regions, finer, leaves: [dynamic]Overlap_Region
	defer delete(regions)
	defer delete(finer)
	defer delete(leaves)
	codes, kept, tapes: [dynamic]Instruction
	defer delete(codes)
	defer delete(kept)
	defer delete(tapes)
	append(&codes, ..code_a)
	append(&codes, ..code_b)
	append(&regions, Overlap_Region{centre = (bounds.min + bounds.max) * 0.5, begin = {0, u32(len(code_a))}, count = {u32(len(code_a)), u32(len(code_b))}, half = half})
	for level := 0; len(regions) > 0; level += 1 {
		clear(&finer)
		clear(&kept)
		full := level == OVERLAP_SPLITS || len(regions) + len(leaves) > OVERLAP_REGIONS
		for &r in regions {
			tape_a, tape_b := codes[r.begin[0]:][:r.count[0]], codes[r.begin[1]:][:r.count[1]]
			if !full && (level < OVERLAP_LEAST_SPLITS || curving_of(tape_a, &o.a.curves) == .Mixed || curving_of(tape_b, &o.b.curves) == .Mixed) {
				overlap_split(&o, &r, codes[:], &cells, &finer, &kept)
				continue
			}
			r.begin = {u32(len(tapes)), u32(len(tapes)) + r.count[0]}
			append(&tapes, ..tape_a)
			append(&tapes, ..tape_b)
			append(&leaves, r)
		}
		regions, finer = finer, regions
		codes, kept = kept, codes
	}
	if len(leaves) == 0 {
		return 0
	}
	o.regions = len(leaves)
	side_use(&o.a, code_a)
	side_use(&o.b, code_b)
	for from := 0; from < len(leaves); from += W {
		x, y, z: [W]f32
		for i in 0 ..< W {
			c := leaves[min(from + i, len(leaves) - 1)].centre
			x[i], y[i], z[i] = c.x, c.y, c.z
		}
		vx, vy, vz := transmute(V)x, transmute(V)y, transmute(V)z
		o.deepest = min(o.deepest, lowest(simd.max(side_distance(&o.a, vx, vy, vz), side_distance(&o.b, vx, vy, vz))))
	}
	for &r, i in leaves {
		share := max(256, (OVERLAP_BUDGET - o.spent) / (len(leaves) - i))
		side_use(&o.a, tapes[r.begin[0]:][:r.count[0]])
		side_use(&o.b, tapes[r.begin[1]:][:r.count[1]])
		clear(&cells)
		append(&cells, r.centre)
		overlap_region(&o, r.half, OVERLAP_LEVELS - r.level + 1, share, &cells, &next)
	}
	if o.deepest >= -o.enough {
		return 0
	}
	if o.doubt > o.volume * OVERLAP_DOUBT {
		if exact := shared_volume(a, b, ma, mb, bounds); exact > 0 {
			return exact
		}
	}
	return o.volume
}
