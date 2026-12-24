package sdf

import "core:math"
import "core:simd"
import "z:core"

@(private)
Probe :: struct {
	builder: Builder,
	slots:   Slot_Scratch,
	regs:    Registers,
	store:   []V,
	ok:      bool,
}

@(private)
probe_make :: proc(p: ^Probe, t: ^core.Tape, width := 1, place: ^core.Mat4 = nil) {
	p.builder = builder_make()
	builder_reset(&p.builder)
	input := u32(0)
	if place != nil {
		input = emit_placement(&p.builder, place^)
	}
	last, ok := compile_into(&p.builder, t, input)
	if !ok {
		return
	}
	strip(&p.builder, last)
	probe_ready(p, width)
}

@(private)
probe_ready :: proc(p: ^Probe, width: int) {
	points, dists := assign_slots(p.builder.code[:], &p.slots)
	registers_reserve(&p.regs, points, dists, width)
	p.store = make([]V, len(p.builder.code) * GRADIENT_STRIDE * width)
	p.ok = true
}

@(private)
probe_free :: proc(p: ^Probe) {
	builder_destroy(&p.builder)
	slot_scratch_free(&p.slots)
	registers_free(&p.regs)
	delete(p.store)
	p^ = {}
}

@(private)
emit_placement :: proc(b: ^Builder, m: core.Mat4) -> u32 {
	inverse: [12]f64
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			inverse[i * 3 + j] = f64(m[j, i])
		}
		for j in 0 ..< 3 {
			inverse[9 + i] -= f64(m[j, i]) * f64(m[j, 3])
		}
	}
	return emit_rigid(b, 0, inverse)
}

@(private)
probe_distance :: #force_inline proc "contextless" (p: ^Probe, x, y, z: V) -> V {
	if !p.ok {
		return V(FAR)
	}
	x, y, z := x, y, z
	return distance_kernel(p.builder.code[:], raw_data(p.builder.constants), {&x, &y, &z}, raw_data(p.regs.points), raw_data(p.regs.dists), 1)[0]
}

@(private)
probe_gradient :: #force_inline proc "contextless" (p: ^Probe, x, y, z: V) -> (f: Field) {
	if !p.ok {
		return {d = V(FAR)}
	}
	x, y, z := x, y, z
	g := gradient_kernel(p.builder.code[:], raw_data(p.builder.constants), {&x, &y, &z}, raw_data(p.store), 1)
	return {g.d[0], g.x[0], g.y[0], g.z[0], g.label[0]}
}

@(private)
lane0 :: #force_inline proc "contextless" (v: V) -> f32 {
	return simd.extract(v, 0)
}

eval :: proc(t: ^core.Tape, p: core.Vec3) -> f32 {
	probe: Probe
	probe_make(&probe, t)
	defer probe_free(&probe)
	return lane0(probe_distance(&probe, V(p.x), V(p.y), V(p.z)))
}

eval_label :: proc(t: ^core.Tape, p: core.Vec3) -> (d: f32, material: core.Material_Id, node: core.Node_Id) {
	probe: Probe
	probe_make(&probe, t)
	defer probe_free(&probe)
	if !probe.ok {
		return FAR, 0, 0
	}
	f := probe_gradient(&probe, V(p.x), V(p.y), V(p.z))
	label := probe.builder.labels[simd.extract(f.face, 0) >> 8]
	return lane0(f.d), label.material, label.node
}

@(private)
GRID_BATCHES :: 32

eval_grid :: proc(t: ^core.Tape, origin: core.Vec3, step: f32, n: [3]int, out: []f32) {
	total := min(n.x * n.y * n.z, len(out))
	if n.x <= 0 || n.y <= 0 || n.z <= 0 {
		return
	}
	probe: Probe
	probe_make(&probe, t, GRID_BATCHES)
	defer probe_free(&probe)
	x, y, z: Wide(GRID_BATCHES)
	at := [3]int{}
	for from := 0; from < total; from += GRID_BATCHES * W {
		count := min(total - from, GRID_BATCHES * W)
		if !probe.ok {
			for i in 0 ..< count {
				out[from + i] = FAR
			}
			continue
		}
		for i in 0 ..< count {
			x.f[i], y.f[i], z.f[i] = origin.x + f32(at.x) * step, origin.y + f32(at.y) * step, origin.z + f32(at.z) * step
			at.x += 1
			if at.x == n.x {
				at.x = 0
				at.y += 1
				if at.y == n.y {
					at.y = 0
					at.z += 1
				}
			}
		}
		d := distance_kernel(
			probe.builder.code[:],
			raw_data(probe.builder.constants),
			{&x.v[0], &y.v[0], &z.v[0]},
			raw_data(probe.regs.points),
			raw_data(probe.regs.dists),
			batches(count),
		)
		copy(out[from:from + count], ([^]f32)(d)[:count])
	}
}

@(private)
tetra_normal :: proc "contextless" (probe: ^Probe, p: core.Vec3) -> core.Vec3 {
	h := 2e-4 * max(1, abs(p.x), abs(p.y), abs(p.z))
	corner := [4]core.Vec3{{1, -1, -1}, {-1, -1, 1}, {-1, 1, -1}, {1, 1, 1}}
	x, y, z: [W]f32
	for c, i in corner {
		x[i], y[i], z[i] = p.x + c.x * h, p.y + c.y * h, p.z + c.z * h
	}
	d := transmute([W]f32)probe_distance(probe, transmute(V)x, transmute(V)y, transmute(V)z)
	n: core.Vec3
	for c, i in corner {
		n += c * d[i]
	}
	l := math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
	if l < 1e-12 {
		return {0, 0, 1}
	}
	return n / l
}

normal :: proc(t: ^core.Tape, p: core.Vec3) -> core.Vec3 {
	probe: Probe
	probe_make(&probe, t)
	defer probe_free(&probe)
	if !probe.ok {
		return {0, 0, 1}
	}
	return tetra_normal(&probe, p)
}

@(private)
clip_ray :: proc "contextless" (b: core.Aabb, o, d: core.Vec3, tmax: f32) -> (t0, t1: f32) {
	t1 = tmax
	for i in 0 ..< 3 {
		if abs(d[i]) < 1e-12 {
			if o[i] < b.min[i] || o[i] > b.max[i] {
				return 1, 0
			}
			continue
		}
		a, c := (b.min[i] - o[i]) / d[i], (b.max[i] - o[i]) / d[i]
		t0 = max(t0, min(a, c))
		t1 = min(t1, max(a, c))
	}
	return
}

RAY_STEPS :: 2048

raycast :: proc(t: ^core.Tape, origin, dir: core.Vec3, tmax: f32) -> (hit: bool, dist: f32) {
	l := math.sqrt(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z)
	if t == nil || !(l > 0) {
		return false, tmax
	}
	probe: Probe
	probe_make(&probe, t)
	defer probe_free(&probe)
	if !probe.ok {
		return false, tmax
	}
	u := dir / l
	box := t.bounds
	size := box.max - box.min
	pad := max(1e-3, 1e-3 * max(size.x, size.y, size.z)) if usable(box) else 0
	from, to := f32(0), tmax
	if pad > 0 {
		box.min -= pad
		box.max += pad
		from, to = clip_ray(box, origin, u, tmax)
		if from > to {
			return false, tmax
		}
	}
	relax_step := 1 / max(t.lipschitz, 1)
	at := from
	last := at
	for _ in 0 ..< RAY_STEPS {
		p := origin + u * at
		d := lane0(probe_distance(&probe, V(p.x), V(p.y), V(p.z)))
		tiny := 2e-6 * max(1, at, abs(p.x), abs(p.y), abs(p.z))
		if d <= tiny {
			if d < -tiny && at > last {
				lo, hi := last, at
				for _ in 0 ..< 24 {
					mid := (lo + hi) * 0.5
					q := origin + u * mid
					if lane0(probe_distance(&probe, V(q.x), V(q.y), V(q.z))) > 0 {
						lo = mid
					} else {
						hi = mid
					}
				}
				at = hi
			}
			return true, at
		}
		last = at
		at += max(d * relax_step, tiny)
		if at > to {
			return false, tmax
		}
	}
	return false, tmax
}

mass_props :: proc(m: ^core.Mesh, density: f32) -> (r: core.Mass_Props) {
	origin: [3]f64
	if !core.aabb_empty(m.bounds) {
		for i in 0 ..< 3 {
			origin[i] = (f64(m.bounds.min[i]) + f64(m.bounds.max[i])) * 0.5
		}
	}
	six, area2: f64
	first, square, mixed: [3]f64
	for i := 0; i + 2 < len(m.indices); i += 3 {
		p: [3][3]f64
		for k in 0 ..< 3 {
			q := m.vertices[m.indices[i + k]].pos
			p[k] = {f64(q.x) - origin.x, f64(q.y) - origin.y, f64(q.z) - origin.z}
		}
		a, b, c := p[0], p[1], p[2]
		ab, ac := b - a, c - a
		n := [3]f64{ab.y * ac.z - ab.z * ac.y, ab.z * ac.x - ab.x * ac.z, ab.x * ac.y - ab.y * ac.x}
		area2 += math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
		det := a.x * n.x + a.y * n.y + a.z * n.z
		six += det
		s := a + b + c
		first += s * det
		square += (a * a + b * b + c * c + s * s) * det
		for k in 0 ..< 3 {
			u, v := (k + 1) % 3, (k + 2) % 3
			mixed[k] += (a[u] * a[v] + b[u] * b[v] + c[u] * c[v] + s[u] * s[v]) * det
		}
	}
	r.volume = six / 6
	r.area = area2 / 2
	r.mass = r.volume * f64(density)
	r.center = origin
	if abs(six) < 1e-300 {
		return
	}
	centre := first / (4 * six)
	r.center = origin + centre
	xx := square / 120 - centre * centre * r.volume
	yz := mixed / 120
	for k in 0 ..< 3 {
		yz[k] -= centre[(k + 1) % 3] * centre[(k + 2) % 3] * r.volume
	}
	rho := f64(density)
	r.inertia = {(xx.y + xx.z) * rho, (xx.x + xx.z) * rho, (xx.x + xx.y) * rho, -yz.z * rho, -yz.y * rho, -yz.x * rho}
	return
}

@(private)
overlap_bounds :: proc "contextless" (a, b: ^core.Tape, ma, mb: core.Mat4) -> (r: core.Aabb, ok: bool) {
	if a == nil || b == nil || !usable(a.bounds) || !usable(b.bounds) {
		return
	}
	pa, pb := core.aabb_transform(a.bounds, ma), core.aabb_transform(b.bounds, mb)
	for i in 0 ..< 3 {
		r.min[i] = max(pa.min[i], pb.min[i])
		r.max[i] = min(pa.max[i], pb.max[i])
	}
	return r, !core.aabb_empty(r)
}

OVERLAP_CELLS :: 48

overlap :: proc(a, b: ^core.Tape, ma, mb: core.Mat4) -> f64 {
	bounds, meets := overlap_bounds(a, b, ma, mb)
	if !meets {
		return 0
	}
	m := new(Mesher)
	defer free(m)
	mesher_init(m)
	defer mesher_free(m)
	settings := Settings {
		cell    = auto_cell(bounds, OVERLAP_CELLS),
		threads = 1,
	}
	{
		context.allocator = locked_allocator(&m.locked)
		prepare(m, settings)
		g := &m.builder
		builder_reset(g)
		first, ok_a := compile_into(g, a, emit_placement(g, ma))
		if !ok_a {
			return 0
		}
		second, ok_b := compile_into(g, b, emit_placement(g, mb))
		if !ok_b {
			return 0
		}
		strip(g, emit(g, .Intersect, first, second, add_block(g, {}, .Intersect, 0, 0)))
		begin(m, bounds, settings)
	}
	for !mesh_step(m, 1e9) {}
	return max(0, mass_props(&m.result, 1).volume)
}
