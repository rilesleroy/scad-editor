package sdf

import "base:intrinsics"
import "core:math"
import "core:simd"
import "core:sync"
import "z:core"

REFINE_LEVELS :: 3
REFINE_TRIANGLES :: 500_000
REFINE_SHARE :: 2000
PARALLEL :: f32(-0.98)
SIZABLE :: f32(0.02)
WALL_BATCH :: CHUNK * W / 2
SWELL :: f32(0.9)
SCRAP_THICKNESS :: 0.25
SCRAP_SHARE :: 64
SCRAP_TRIANGLES :: 256
COARSER :: f32(math.SQRT_TWO)
SETTLE_GROUP :: 512
SETTLE_STEPS :: 6
SWELL_TRIES :: 3

@(private)
Thin_Count :: [REFINE_LEVELS + 1]u32

@(private)
Gap_Edge :: struct {
	sample: u16,
	axis:   u8,
}

@(private)
thin_walls :: #force_inline proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid, d: [^]f32) -> (found: Thin_Count) {
	list: [WALL_BATCH]Gap_Edge = ---
	count := 0
	#no_bounds_check for axis in 0 ..< 3 {
		stride := sample_stride[axis]
		for z in 0 ..< CELLS {
			for y in 0 ..< CELLS {
				row := (z * SIDE + y) * SIDE
				last := axis == 1 && y == CELLS - 1 || axis == 2 && z == CELLS - 1
				for x := 0; x < CELLS; x += W {
					s := row + x
					d0 := intrinsics.unaligned_load((^V)(&d[s]))
					d1 := intrinsics.unaligned_load((^V)(&d[s + stride]))
					ahead: V
					if last {
						ahead = d0 + d0 - intrinsics.unaligned_load((^V)(&d[s - stride]))
					} else {
						ahead = d1 + d1 - intrinsics.unaligned_load((^V)(&d[s + 2 * stride]))
					}
					in0, in1, turned := simd.lanes_lt(d0, V(0)), simd.lanes_lt(d1, V(0)), simd.lanes_lt(ahead, V(0))
					mask := lane_bits(~(in0 ~ in1) & (in0 ~ turned))
					if axis == 0 && x + W == CELLS {
						mask &~= 1 << (W - 1)
						if e := row + CELLS - 1; (d[e] < 0) == (d[e + 1] < 0) && (d[e] < 0) != (2 * d[e] - d[e - 1] < 0) {
							mask |= 1 << (W - 1)
						}
					}
					for mask != 0 {
						lane := int(intrinsics.count_trailing_zeros(mask))
						mask &= mask - 1
						list[count] = {u16(s + lane), u8(axis)}
						count += 1
						if count == WALL_BATCH {
							found += confirm_walls(w, code, constants, origin, grid, list[:count])
							count = 0
						}
					}
				}
			}
		}
	}
	if count > 0 {
		found += confirm_walls(w, code, constants, origin, grid, list[:count])
	}
	return
}

@(private)
lane_bits :: #force_inline proc "contextless" (m: VU) -> u32 {
	when W == 8 {
		return u32(transmute(u8)simd.extract_msbs(m))
	} else {
		return u32(transmute(u8)simd.extract_msbs(m)) & 15
	}
}

@(private)
edge_point :: #force_inline proc "contextless" (w: ^Worker, at: int, origin: [3]i32, grid: ^Grid, e: Gap_Edge, t: f32) {
	s := int(e.sample)
	p := core.Vec3{f32(s % SIDE), f32(s / SIDE % SIDE), f32(s / (SIDE * SIDE))}
	p[e.axis] += t
	#no_bounds_check {
		w.tx.f[at] = (f32(origin.x) + p.x) * grid.cell + grid.offset.x
		w.ty.f[at] = (f32(origin.y) + p.y) * grid.cell + grid.offset.y
		w.tz.f[at] = (f32(origin.z) + p.z) * grid.cell + grid.offset.z
	}
}

@(private)
probe_points :: proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, count: int) -> Gradient_Ptr {
	#no_bounds_check for i in count ..< batches(count) * W {
		w.tx.f[i], w.ty.f[i], w.tz.f[i] = w.tx.f[count - 1], w.ty.f[count - 1], w.tz.f[count - 1]
	}
	return gradient_kernel(code, constants, {&w.tx.v[0], &w.ty.v[0], &w.tz.v[0]}, raw_data(w.store), batches(count))
}

@(private)
confirm_walls :: proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid, list: []Gap_Edge) -> (found: Thin_Count) {
	#no_bounds_check {
		for e, i in list {
			edge_point(w, i * 2, origin, grid, e, 0)
			edge_point(w, i * 2 + 1, origin, grid, e, 1)
		}
		g := probe_points(w, code, constants, len(list) * 2)
		gd, gx, gy, gz := ([^]f32)(g.d), ([^]f32)(g.x), ([^]f32)(g.y), ([^]f32)(g.z)
		inside: [WALL_BATCH]bool
		level: [WALL_BATCH]u8
		live := 0
		for e, i in list {
			n: [2]core.Vec3
			t: [2]f32
			for &v, k in n {
				at := i * 2 + k
				v = {gx[at], gy[at], gz[at]}
				l := max(math.sqrt(dot3(v, v)), 1e-12)
				v /= l
				t[k] = gd[at] / (l * grid.cell)
			}
			if dot3(n[0], n[1]) > PARALLEL {
				continue
			}
			a, b := -n[0][e.axis], n[1][e.axis]
			if t[0] < 0 {
				a, b = -a, -b
			}
			if a <= 1e-3 || b <= 1e-3 {
				continue
			}
			from, to := abs(t[0]) / a, 1 - abs(t[1]) / b
			if from >= to {
				continue
			}
			inside[live] = t[0] < 0
			level[live] = 0
			for k in 1 ..= REFINE_LEVELS {
				if (to - from) * f32(int(1) << uint(k)) >= 1 {
					level[live] = u8(k)
					break
				}
			}
			edge_point(w, live, origin, grid, e, (from + to) * 0.5)
			live += 1
		}
		if live == 0 {
			return
		}
		g = probe_points(w, code, constants, live)
		gd = ([^]f32)(g.d)
		for i in 0 ..< live {
			found[level[i]] += 1 if (gd[i] < 0) != inside[i] else 0
		}
	}
	return
}

@(private)
count_inward :: #force_inline proc "contextless" (near: ^[8]^Brick, indices: []u32, cell: f32) -> (wrong: u32) {
	least := cell * cell * SIZABLE
	least *= least
	#no_bounds_check for i := 0; i < len(indices); i += 3 {
		a, b, c := indices[i], indices[i + 1], indices[i + 2]
		pa := position_of(near, a)
		n := cross3(position_of(near, b) - pa, position_of(near, c) - pa)
		if dot3(n, normal_of(near, a) + normal_of(near, b) + normal_of(near, c)) < 0 && dot3(n, n) >= least {
			wrong += 1
		}
	}
	return
}

@(private)
too_thin :: proc "contextless" (m: ^Mesher) -> bool {
	return m.stats.thin * REFINE_SHARE > m.stats.vertices || m.stats.inward * REFINE_SHARE > m.stats.triangles
}

@(private)
triangle_limit :: #force_inline proc "contextless" (m: ^Mesher) -> int {
	return m.settings.max_triangles if m.settings.max_triangles > 0 else REFINE_TRIANGLES
}

@(private)
overflow_limit :: proc "contextless" (m: ^Mesher) -> int {
	return 2 * triangle_limit(m) if m.depth > 0 || may_coarsen(m) else max(int)
}

@(private)
may_coarsen :: proc "contextless" (m: ^Mesher) -> bool {
	size := m.bounds.max - m.bounds.min
	return m.depth == 0 && m.grid.cell * COARSER < max(size.x, size.y, size.z) * 0.25
}

@(private)
may_refine :: proc "contextless" (m: ^Mesher, levels: int) -> bool {
	return m.depth + levels <= REFINE_LEVELS && m.stats.triangles << uint(2 * levels) <= triangle_limit(m) && cell_fits(&m.bounds, m.grid.cell / f32(int(1) << uint(levels)), &m.settings)
}

@(private)
levels_needed :: proc "contextless" (m: ^Mesher) -> int {
	if m.stats.thin * REFINE_SHARE > m.stats.vertices {
		left := m.stats.thin
		for k in 1 ..= REFINE_LEVELS {
			if !may_refine(m, k) {
				break
			}
			left -= m.thin[k]
			if left * REFINE_SHARE <= m.stats.vertices {
				return k
			}
		}
		return 0
	}
	if m.depth > 0 && m.stats.inward * 4 >= m.folds * 3 {
		return 0
	}
	return 1 if may_refine(m, 1) else 0
}

@(private)
refine_begin :: proc(m: ^Mesher, levels: int) {
	if m.finer == nil {
		m.finer = new(Mesher, m.allocator)
		mesher_init(m.finer, m.allocator)
	}
	f := m.finer
	f.depth = m.depth + levels
	f.folds = m.stats.inward if m.stats.thin * REFINE_SHARE <= m.stats.vertices else max(int) / 4
	f.no_prune, f.no_flat = m.no_prune, m.no_flat
	s := m.settings
	s.cell = m.grid.cell / f32(int(1) << uint(levels))
	context.allocator = locked_allocator(&f.locked)
	prepare(f, s)
	f.program = m.program
	f.bounds = {m.bounds.min - m.grid.cell, m.bounds.max + m.grid.cell}
	begin_grid(f, s.cell)
}

@(private)
refine_end :: proc(m: ^Mesher) {
	f := m.finer
	m.result, f.result = f.result, m.result
	built, stitched := m.stats.bricks_built, m.stats.bricks_stitched
	m.stats = f.stats
	m.stats.bricks_built += built
	m.stats.bricks_stitched += stitched
	m.stats.refined += 1
}

@(private)
missing_walls :: proc(m: ^Mesher) -> bool {
	if m.depth > 0 || len(m.program.code) < 2 {
		return false
	}
	if m.stats.triangles == 0 {
		return true
	}
	if m.stats.thin * SCRAP_SHARE <= m.stats.vertices && m.stats.triangles > SCRAP_TRIANGLES {
		return false
	}
	solid := mass_props(&m.result, 1)
	return solid.volume < solid.area * f64(m.grid.cell) * SCRAP_THICKNESS
}

@(private)
swell_begin :: proc(m: ^Mesher) {
	cell := m.grid.cell * f32(int(1) << uint(m.swells))
	m.swells += 1
	grow := cell * SWELL
	b := &m.builder
	resize(&b.code, len(m.program.code))
	emit(b, .Offset, u32(len(b.code) - 1), 0, add_block(b, {}, .Offset, grow))
	m.program = builder_program(b)
	refine_begin(m, 0)
	f := m.finer
	f.depth = REFINE_LEVELS
	f.settings.no_refine = true
	f.bounds = {m.bounds.min - grow, m.bounds.max + grow}
	begin_grid(f, cell)
	m.program.code = m.program.code[:len(m.program.code) - 1]
}

@(private)
settle_item :: proc(data: rawptr, worker, item: int) {
	m := (^Mesher)(data)
	context.allocator = locked_allocator(&m.locked)
	w := m.workers[worker]
	code, constants := m.program.code, raw_data(m.program.constants)
	store := ensure(&w.store, len(code) * GRADIENT_STRIDE)
	vertices := m.finer.result.vertices[:]
	last := min((item + 1) * SETTLE_GROUP, len(vertices))
	near, depth := m.grid.cell * 0.01, m.grid.cell * 1e-3
	settled, solid := 0, 0
	for from := item * SETTLE_GROUP; from < last; from += W {
		count := min(W, last - from)
		p: [3][W]f32
		for i in 0 ..< W {
			v := &vertices[from + min(i, count - 1)]
			p[0][i], p[1][i], p[2][i] = v.pos.x, v.pos.y, v.pos.z
		}
		x, y, z := transmute(V)p[0], transmute(V)p[1], transmute(V)p[2]
		off: V
		for step in 0 ..= SETTLE_STEPS {
			g := gradient_kernel(code, constants, {&x, &y, &z}, store, 1)
			off = g.d[0]
			if step == SETTLE_STEPS {
				break
			}
			gx, gy, gz := g.x[0], g.y[0], g.z[0]
			back := off / simd.max(gx * gx + gy * gy + gz * gz, V(1e-6))
			x, y, z = x - gx * back, y - gy * back, z - gz * back
		}
		p[0], p[1], p[2] = transmute([W]f32)x, transmute([W]f32)y, transmute([W]f32)z
		inner: [3][W]f32
		for i in 0 ..< W {
			n := vertices[from + min(i, count - 1)].normal
			inner[0][i], inner[1][i], inner[2][i] = p[0][i] - n.x * depth, p[1][i] - n.y * depth, p[2][i] - n.z * depth
		}
		x, y, z = transmute(V)inner[0], transmute(V)inner[1], transmute(V)inner[2]
		below := transmute([W]f32)gradient_kernel(code, constants, {&x, &y, &z}, store, 1).d[0]
		off_by := transmute([W]f32)off
		for i in 0 ..< count {
			vertices[from + i].pos = {p[0][i], p[1][i], p[2][i]}
			settled += 1 if abs(off_by[i]) <= near else 0
			solid += 1 if below[i] < 0 else 0
		}
	}
	sync.atomic_add(&m.settled, settled)
	sync.atomic_add(&m.solid, solid)
}

@(private)
swell_end :: proc(m: ^Mesher) {
	f := m.finer
	count := len(f.result.vertices)
	if count == 0 || m.settled * 100 < count * 99 || m.solid * 4 < count {
		return
	}
	thin := m.stats.thin
	refine_end(m)
	m.stats.refined -= 1
	m.stats.thin = thin
	m.stats.capped = true
	m.stats.sheet = true
	m.result.bounds = core.EMPTY_AABB
	for v in m.result.vertices {
		core.aabb_add(&m.result.bounds, v.pos)
	}
}
