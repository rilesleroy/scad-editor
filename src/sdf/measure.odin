package sdf

import "core:math"
import "core:simd"
import "z:core"

MEASURE_RAYS :: 1 << 16
MEASURE_SCOUTS :: 1 << 11
MEASURE_PASSES :: 3
MEASURE_STEPS :: 1 << 13
MEASURE_WORK :: 1 << 22
MEASURE_ROOM :: 0.1
MEASURE_TRUST :: 0.01
MEASURE_QUICK :: 1 << 13
MEASURE_LANES :: GRID_BATCHES * W

@(private)
Frame :: struct {
	turn:   matrix[3, 3]f64,
	centre: [3]f64,
	low:    [3]f64,
	high:   [3]f64,
}

@(private)
Wall_Sums :: struct {
	seen:   [3]f64,
	volume: [3]f64,
	first:  [3][3]f64,
	second: [3][3][3]f64,
	low:    [3]f64,
	high:   [3]f64,
	area:   f64,
}

@(private)
main_axes :: proc(points: []core.Vec3) -> (f: Frame) {
	f.turn = 1
	if len(points) == 0 {
		return
	}
	for p in points {
		f.centre += {f64(p.x), f64(p.y), f64(p.z)}
	}
	f.centre /= f64(len(points))
	s: matrix[3, 3]f64
	for p in points {
		d := [3]f64{f64(p.x), f64(p.y), f64(p.z)} - f.centre
		for i in 0 ..< 3 {
			for j in 0 ..< 3 {
				s[i, j] += d[i] * d[j]
			}
		}
	}
	for _ in 0 ..< 12 {
		for p in 0 ..< 2 {
			for q in p + 1 ..< 3 {
				if abs(s[p, q]) <= 1e-14 * (abs(s[p, p]) + abs(s[q, q])) {
					continue
				}
				angle := 0.5 * math.atan2(2 * s[p, q], s[q, q] - s[p, p])
				co, si := math.cos(angle), math.sin(angle)
				r: matrix[3, 3]f64 = 1
				r[p, p], r[q, q], r[p, q], r[q, p] = co, co, si, -si
				rt: matrix[3, 3]f64
				for i in 0 ..< 3 {
					for j in 0 ..< 3 {
						rt[i, j] = r[j, i]
					}
				}
				s = rt * s * r
				f.turn = f.turn * r
			}
		}
	}
	f.low, f.high = max(f64), min(f64)
	for p in points {
		d := [3]f64{f64(p.x), f64(p.y), f64(p.z)} - f.centre
		for a in 0 ..< 3 {
			x := d.x * f.turn[0, a] + d.y * f.turn[1, a] + d.z * f.turn[2, a]
			f.low[a], f.high[a] = min(f.low[a], x), max(f.high[a], x)
		}
	}
	room := (f.high - f.low) * MEASURE_ROOM + 1e-6
	f.low -= room
	f.high += room
	return
}

@(private)
wall_add :: proc(p: ^Probe, axis: int, cell: f64, hits: []core.Vec3, c: ^Wall_Sums) {
	for from := 0; from < len(hits); from += W {
		count := min(W, len(hits) - from)
		x, y, z: [W]f32
		for i in 0 ..< W {
			h := hits[from + min(i, count - 1)]
			x[i], y[i], z[i] = h.x, h.y, h.z
		}
		vx, vy, vz := transmute(V)x, transmute(V)y, transmute(V)z
		g := gradient_kernel(p.builder.code[:], raw_data(p.builder.constants), {&vx, &vy, &vz}, raw_data(p.store), 1)
		gx, gy, gz := transmute([W]f32)g.x[0], transmute([W]f32)g.y[0], transmute([W]f32)g.z[0]
		for i in 0 ..< count {
			n := [3]f64{f64(gx[i]), f64(gy[i]), f64(gz[i])}
			long := math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
			if !(long > 1e-6) {
				continue
			}
			n /= long
			q := [3]f64{f64(x[i]), f64(y[i]), f64(z[i])}
			steep := n * n * n * n
			area := cell * abs(n[axis] * n[axis] * n[axis]) / (steep.x + steep.y + steep.z)
			c.area += area
			for a in 0 ..< 3 {
				u, v := (a + 1) % 3, (a + 2) % 3
				face := n[a] * area
				one, two, three := q[a] * face, q[a] * q[a] * face / 2, q[a] * q[a] * q[a] * face / 3
				c.seen[a] += abs(face)
				c.volume[a] += one
				c.first[a][a] += two
				c.first[a][u] += q[u] * one
				c.first[a][v] += q[v] * one
				m := &c.second[a]
				m[a][a] += three
				m[u][u] += q[u] * q[u] * one
				m[v][v] += q[v] * q[v] * one
				m[min(a, u)][max(a, u)] += q[u] * two
				m[min(a, v)][max(a, v)] += q[v] * two
				m[min(u, v)][max(u, v)] += q[u] * q[v] * one
				c.low[a], c.high[a] = min(c.low[a], q[a]), max(c.high[a], q[a])
			}
		}
	}
}

@(private)
wall_cast :: proc(p: ^Probe, f: ^Frame, axis, rays: int, relax_step: f32, hits: ^[dynamic]core.Vec3) -> (cell: f64) {
	u, v := (axis + 1) % 3, (axis + 2) % 3
	wide, tall := f.high[u] - f.low[u], f.high[v] - f.low[v]
	from, to := f32(f.low[axis]), f32(f.high[axis])
	reach := f32(0)
	for i in 0 ..< 3 {
		reach = max(reach, f32(abs(f.low[i])), f32(abs(f.high[i])))
	}
	tiny := 2e-6 * reach
	clear(hits)
	x: [3]Wide(GRID_BATCHES)
	last, before: Wide(GRID_BATCHES)
	inside, open: [GRID_BATCHES]VU
	steps: [MEASURE_LANES]i32
	idle := MEASURE_LANES
	for i in 0 ..< MEASURE_LANES {
		x[axis].f[i] = max(f32)
	}
	next, work := 0, 0
	for {
		if idle > 0 {
			for i in 0 ..< MEASURE_LANES {
				marks := ([^]u32)(&open)
				if marks[i] != 0 {
					continue
				}
				x[axis].f[i], last.f[i], before.f[i], steps[i] = from, from, 0, 0
				([^]u32)(&inside)[i] = 0
				if next < rays && work < MEASURE_WORK {
					next += 1
					s, t := f64(next) * 0.7548776662466927 + 0.5, f64(next) * 0.5698402909980532 + 0.5
					x[u].f[i], x[v].f[i] = f32(f.low[u] + wide * (s - math.floor(s))), f32(f.low[v] + tall * (t - math.floor(t)))
					marks[i] = max(u32)
					idle -= 1
				}
			}
			if idle == MEASURE_LANES {
				break
			}
		}
		work += MEASURE_LANES
		d := distance_kernel(p.builder.code[:], raw_data(p.builder.constants), {&x[0].v[0], &x[1].v[0], &x[2].v[0]}, raw_data(p.regs.points), raw_data(p.regs.dists), GRID_BATCHES)
		for k in 0 ..< GRID_BATCHES {
			at := x[axis].v[k]
			below := simd.lanes_lt(d[k], V(0))
			if turned := (below ~ inside[k]) & open[k]; any_lane(turned) {
				flags, now, ds := transmute([W]u32)turned, transmute([W]f32)at, transmute([W]f32)d[k]
				for i in 0 ..< W {
					if flags[i] == 0 {
						continue
					}
					n := k * W + i
					share := clamp(before.f[n] / (before.f[n] - ds[i]), 0, 1) if steps[n] > 0 else 0
					h: core.Vec3
					h[axis], h[u], h[v] = last.f[n] + (now[i] - last.f[n]) * share, x[u].f[n], x[v].f[n]
					append(hits, h)
				}
				inside[k] ~= turned
			}
			last.v[k], before.v[k] = at, d[k]
			at += simd.max(simd.abs(d[k]) * V(relax_step), V(tiny))
			x[axis].v[k] = at
			tired: [W]u32
			for i in 0 ..< W {
				steps[k * W + i] += 1
				tired[i] = max(u32) if steps[k * W + i] >= MEASURE_STEPS else 0
			}
			if done := (simd.lanes_gt(at, V(to)) | transmute(VU)tired) & open[k]; any_lane(done) {
				open[k] &= ~done
				for flag in transmute([W]u32)done {
					idle += 1 if flag != 0 else 0
				}
			}
		}
	}
	return wide * tall / f64(max(next, 1))
}

@(private)
wall_props :: proc(t: ^core.Tape, f: Frame, density: f32, rays: int) -> (r: core.Mass_Props) {
	f := f
	place := into_frame(&f)
	p: Probe
	probe_make(&p, t, GRID_BATCHES, &place)
	defer probe_free(&p)
	if !p.ok {
		r.center = f.centre
		return
	}
	return wall_sum(&p, f, 1 / max(t.lipschitz, 1), density, rays)
}

@(private)
into_frame :: proc "contextless" (f: ^Frame) -> (place: core.Mat4) {
	place = 1
	for i in 0 ..< 3 {
		at := 0.0
		for j in 0 ..< 3 {
			place[i, j] = f32(f.turn[j, i])
			at -= f.turn[j, i] * f.centre[j]
		}
		place[i, 3] = f32(at)
	}
	return
}

@(private)
shared_probe :: proc(p: ^Probe, a, b: ^core.Tape, ma, mb: core.Mat4) -> bool {
	p.builder = builder_make()
	builder_reset(&p.builder)
	one, ok := compile_into(&p.builder, a, emit_placement(&p.builder, ma))
	if !ok {
		return false
	}
	two, fine := compile_into(&p.builder, b, emit_placement(&p.builder, mb))
	if !fine {
		return false
	}
	strip(&p.builder, emit(&p.builder, .Intersect, one, two, add_block(&p.builder, {}, .Intersect, 0, 0)))
	probe_ready(p, GRID_BATCHES)
	return true
}

@(private)
shared_volume :: proc(a, b: ^core.Tape, ma, mb: core.Mat4, bounds: core.Aabb) -> f64 {
	rough, fine: Probe
	defer probe_free(&rough)
	defer probe_free(&fine)
	if !shared_probe(&rough, a, b, ma, mb) {
		return 0
	}
	hits, found: [dynamic]core.Vec3
	defer delete(hits)
	defer delete(found)
	relax_step := 1 / max(a.lipschitz, b.lipschitz, 1)
	f := box_frame(bounds)
	for axis in 0 ..< 3 {
		wall_cast(&rough, &f, axis, MEASURE_SCOUTS, relax_step, &hits)
		append(&found, ..hits[:])
	}
	if len(found) == 0 {
		return 0
	}
	f = main_axes(found[:])
	place := into_frame(&f)
	if !shared_probe(&fine, a, b, place * ma, place * mb) {
		return 0
	}
	return wall_sum(&fine, f, relax_step, 1, MEASURE_RAYS).volume
}

@(private)
box_frame :: proc "contextless" (b: core.Aabb) -> (f: Frame) {
	f.turn = 1
	for i in 0 ..< 3 {
		low, high := f64(b.min[i]), f64(b.max[i])
		room := (high - low) * MEASURE_ROOM + 1e-6
		f.low[i], f.high[i] = low - room, high + room
	}
	return
}

@(private)
wall_sum :: proc(p: ^Probe, f: Frame, relax_step: f32, density: f32, rays: int) -> (r: core.Mass_Props) {
	f := f
	r.center = f.centre
	hits: [dynamic]core.Vec3
	defer delete(hits)
	c: Wall_Sums
	for pass in 0 ..= MEASURE_PASSES {
		c = {low = max(f64), high = min(f64)}
		for axis in 0 ..< 3 {
			cell := wall_cast(p, &f, axis, rays if pass == MEASURE_PASSES else MEASURE_SCOUTS, relax_step, &hits)
			wall_add(p, axis, cell, hits[:], &c)
		}
		if pass < MEASURE_PASSES && c.low.x <= c.high.x {
			room := (c.high - c.low) * MEASURE_ROOM + 1e-6
			f.low, f.high = c.low - room, c.high + room
		}
	}
	weights := c.seen * c.seen
	whole := weights.x + weights.y + weights.z
	if !(whole > 0) {
		return
	}
	first: [3]f64
	second: matrix[3, 3]f64
	for a in 0 ..< 3 {
		share := weights[a] / whole
		r.volume += c.volume[a] * share
		first += c.first[a] * share
		for i in 0 ..< 3 {
			for j in 0 ..< 3 {
				second[i, j] += c.second[a][min(i, j)][max(i, j)] * share
			}
		}
	}
	if !(r.volume > 0) {
		r.volume = 0
		return
	}
	r.area = c.area
	r.mass = r.volume * f64(density)
	middle := first / r.volume
	back: matrix[3, 3]f64
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			second[i, j] -= middle[i] * middle[j] * r.volume
			r.center[i] += f.turn[i, j] * middle[j]
			back[i, j] = f.turn[j, i]
		}
	}
	s := f.turn * second * back
	rho := f64(density)
	r.inertia = {(s[1, 1] + s[2, 2]) * rho, (s[0, 0] + s[2, 2]) * rho, (s[0, 0] + s[1, 1]) * rho, -s[0, 1] * rho, -s[0, 2] * rho, -s[1, 2] * rho}
	return
}

@(private)
mesh_weighs_true :: proc "contextless" (m: ^Mesher, plain: core.Mass_Props) -> bool {
	if m.stats.sheet {
		return false
	}
	if !m.stats.capped {
		return true
	}
	share := max(f64(m.stats.thin) / f64(max(m.stats.vertices, 1)), f64(m.stats.inward) / f64(max(m.stats.triangles, 1)))
	return share * plain.area * f64(m.stats.cell) < plain.volume * MEASURE_TRUST
}

mesher_props :: proc(m: ^Mesher, density: f32, rays := MEASURE_RAYS) -> core.Mass_Props {
	plain := mass_props(&m.result, density)
	if mesh_weighs_true(m, plain) {
		return plain
	}
	return walls_weigh(m, density, rays)
}

@(private)
walls_weigh :: proc(m: ^Mesher, density: f32, rays: int) -> core.Mass_Props {
	t := &m.tape
	if m.stats.sheet {
		points := make([]core.Vec3, len(m.result.vertices))
		defer delete(points)
		for v, i in m.result.vertices {
			points[i] = v.pos
		}
		return wall_props(t, main_axes(points), density, rays)
	}
	return wall_props(t, box_frame(t.bounds), density, rays)
}

measure :: proc(t: ^core.Tape, s: Settings, density: f32, weigh := true) -> (r: core.Mass_Props, bounds: core.Aabb, sure: bool) {
	m := new(Mesher)
	defer free(m)
	mesher_init(m)
	defer mesher_free(m)
	mesh_begin(m, t, s)
	for !mesh_step(m, 1e9) {}
	r = mass_props(&m.result, density)
	sure = mesh_weighs_true(m, r)
	if !sure && weigh {
		r, sure = walls_weigh(m, density, MEASURE_RAYS), true
	}
	return r, m.result.bounds, sure
}
