package sdf

import "core:simd"
import "z:core"

OVERLAP_CAP :: 65536
OVERLAP_LEVELS :: 14
OVERLAP_COLUMNS :: 8
OVERLAP_DEPTH :: f32(2.5e-4)

@(private)
Overlap :: struct {
	a, b:    Probe,
	store:   []V,
	volume:  f64,
	deepest: f32,
	slack:   f32,
}

@(private)
Plane_Batch :: struct {
	d, x, y, z: [W]f32,
}

@(private)
plane_batch :: #force_inline proc "contextless" (p: ^Probe, x, y, z: V) -> Plane_Batch {
	f := probe_gradient(p, x, y, z)
	return {transmute([W]f32)f.d, transmute([W]f32)f.x, transmute([W]f32)f.y, transmute([W]f32)f.z}
}

@(private)
bends :: proc "contextless" (p: ^Probe, x, y, z: V, half: core.Vec3, f: ^Plane_Batch, slack: f32) -> VU {
	d, gx, gy, gz := transmute(V)f.d, transmute(V)f.x, transmute(V)f.y, transmute(V)f.z
	worst := V(0)
	for corner in 0 ..< 8 {
		ox := V(half.x if corner & 1 != 0 else -half.x)
		oy := V(half.y if corner & 2 != 0 else -half.y)
		oz := V(half.z if corner & 4 != 0 else -half.z)
		worst = simd.max(worst, simd.abs(probe_distance(p, x + ox, y + oy, z + oz) - (d + gx * ox + gy * oy + gz * oz)))
	}
	return simd.lanes_gt(worst, V(slack))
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
overlap_cells :: proc(o: ^Overlap, cells: [][3]f32, half: core.Vec3, next: ^[dynamic][3]f32, crowded, last: bool) {
	for from := 0; from < len(cells); from += W {
		count := min(W, len(cells) - from)
		x, y, z: [W]f32
		for i in 0 ..< W {
			c := cells[from + min(i, count - 1)]
			x[i], y[i], z[i] = c.x, c.y, c.z
		}
		vx, vy, vz := transmute(V)x, transmute(V)y, transmute(V)z
		region := Box_Batch{vx, vy, vz, V(half.x), V(half.y), V(half.z)}
		alo, ahi := interval_of(&o.a, &region, raw_data(o.store))
		blo, bhi := interval_of(&o.b, &region, raw_data(o.store))
		meets := simd.lanes_lt(alo, V(0)) & simd.lanes_lt(blo, V(0))
		if !any_lane(meets) {
			continue
		}
		cut_a, cut_b := simd.lanes_ge(ahi, V(0)), simd.lanes_ge(bhi, V(0))
		open, by_a, by_b := transmute([W]u32)meets, transmute([W]u32)cut_a, transmute([W]u32)cut_b
		fa, fb := plane_batch(&o.a, vx, vy, vz), plane_batch(&o.b, vx, vy, vz)
		bent: [W]u32
		if !last {
			bent = transmute([W]u32)((bends(&o.a, vx, vy, vz, half, &fa, o.slack) & cut_a) | (bends(&o.b, vx, vy, vz, half, &fb, o.slack) & cut_b))
		}
		tx, ty, tz := x, y, z
		volumes: [W]f64
		tried := false
		for i in 0 ..< count {
			if open[i] == 0 {
				continue
			}
			if by_a[i] | by_b[i] == 0 {
				volumes[i] = 8 * f64(half.x) * f64(half.y) * f64(half.z)
				tried = true
				continue
			}
			if bent[i] == 0 {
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
			append(next, cells[from + i])
		}
		if tried {
			px, py, pz := transmute(V)tx, transmute(V)ty, transmute(V)tz
			worst := simd.max(probe_distance(&o.a, px, py, pz), probe_distance(&o.b, px, py, pz))
			depths := transmute([W]f32)worst
			for i in 0 ..< count {
				if volumes[i] > 0 && depths[i] < 0 {
					o.volume += volumes[i]
					o.deepest = min(o.deepest, depths[i])
				}
			}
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
	probe_make(&o.a, a, 1, &ma)
	defer probe_free(&o.a)
	probe_make(&o.b, b, 1, &mb)
	defer probe_free(&o.b)
	if !o.a.ok || !o.b.ok {
		return 0
	}
	o.store = make([]V, max(len(o.a.builder.code), len(o.b.builder.code)) * INTERVAL_STRIDE)
	defer delete(o.store)
	half := (bounds.max - bounds.min) * 0.5
	extent := max(half.x, half.y, half.z)
	reach := f32(0)
	for i in 0 ..< 3 {
		reach = max(reach, abs(bounds.min[i]), abs(bounds.max[i]))
	}
	o.slack = 1e-5 * extent + 1e-6
	cells := make([dynamic][3]f32, 0, 1024)
	defer delete(cells)
	next := make([dynamic][3]f32, 0, 1024)
	defer delete(next)
	append(&cells, (bounds.min + bounds.max) * 0.5)
	crowded := false
	for level in 0 ..< OVERLAP_LEVELS {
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
		clear(&next)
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
						append(&next, p)
					}
				}
			}
		}
		half = quarter
		cells, next = next, cells
		clear(&next)
		if level < 4 {
			keep_near(&o, cells[:], half, &next)
		} else {
			last := level == OVERLAP_LEVELS - 1 || (crowded && len(cells) > OVERLAP_CAP)
			crowded ||= last || len(cells) > OVERLAP_CAP
			overlap_cells(&o, cells[:], half, &next, crowded, last)
		}
		cells, next = next, cells
		if len(cells) == 0 {
			break
		}
	}
	return o.volume if o.deepest < -max(OVERLAP_DEPTH, reach * 4e-6) else 0
}

@(private)
keep_near :: proc(o: ^Overlap, cells: [][3]f32, half: core.Vec3, next: ^[dynamic][3]f32) {
	for from := 0; from < len(cells); from += W {
		count := min(W, len(cells) - from)
		x, y, z: [W]f32
		for i in 0 ..< W {
			c := cells[from + min(i, count - 1)]
			x[i], y[i], z[i] = c.x, c.y, c.z
		}
		region := Box_Batch{transmute(V)x, transmute(V)y, transmute(V)z, V(half.x), V(half.y), V(half.z)}
		alo, _ := interval_of(&o.a, &region, raw_data(o.store))
		blo, _ := interval_of(&o.b, &region, raw_data(o.store))
		meets := transmute([W]u32)(simd.lanes_lt(alo, V(0)) & simd.lanes_lt(blo, V(0)))
		for i in 0 ..< count {
			if meets[i] != 0 {
				append(next, cells[from + i])
			}
		}
	}
}
