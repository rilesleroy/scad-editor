package sdf

import "core:math"
import "core:simd"
import "core:slice"
import "z:core"

GAP_LEVELS :: 9
GAP_CELLS :: 2048
GAP_POLISH :: 48

@(private)
Gap_Cell :: struct {
	centre: core.Vec3,
	near:   f32,
}

@(private)
Gap_Seed :: struct {
	at: core.Vec3,
	d:  f32,
}

@(private)
project_onto :: #force_inline proc "contextless" (p: ^Probe, x, y, z: V, rounds: int) -> (px, py, pz: V) {
	px, py, pz = x, y, z
	for _ in 0 ..< rounds {
		f := probe_gradient(p, px, py, pz)
		l2 := f.x * f.x + f.y * f.y + f.z * f.z
		s := f.d * safe_inverse(l2)
		px, py, pz = px - f.x * s, py - f.y * s, pz - f.z * s
	}
	return
}

@(private)
interval_of :: proc "contextless" (p: ^Probe, region: ^Box_Batch, store: [^]V) -> (lo, hi: V) {
	interval_kernel(p.builder.code[:], raw_data(p.builder.constants), region, store)
	at := (len(p.builder.code) - 1) * INTERVAL_STRIDE
	return store[at], store[at + 1]
}

@(private)
nearest_on :: proc(field, surface: ^Probe, bounds: core.Aabb) -> (best: f32) {
	best = FAR
	size := bounds.max - bounds.min
	half := max(size.x, size.y, size.z) * 0.5 * 1.001 + 1e-4
	cells := make([dynamic]Gap_Cell, 0, 256)
	defer delete(cells)
	next := make([dynamic]Gap_Cell, 0, 256)
	defer delete(next)
	seeds: [W]Gap_Seed
	for &s in seeds {
		s.d = FAR
	}
	store := make([]V, max(len(field.builder.code), len(surface.builder.code)) * INTERVAL_STRIDE)
	defer delete(store)
	append(&cells, Gap_Cell{(bounds.min + bounds.max) * 0.5, -FAR})
	for _ in 0 ..< GAP_LEVELS {
		half *= 0.5
		clear(&next)
		for cell in cells {
			if cell.near > best {
				continue
			}
			for from := 0; from < 8; from += W {
				x, y, z: [W]f32
				for lane in 0 ..< W {
					o := from + lane
					x[lane] = cell.centre.x + (half if o & 1 != 0 else -half)
					y[lane] = cell.centre.y + (half if o & 2 != 0 else -half)
					z[lane] = cell.centre.z + (half if o & 4 != 0 else -half)
				}
				vx, vy, vz := transmute(V)x, transmute(V)y, transmute(V)z
				region := Box_Batch{vx, vy, vz, V(half), V(half), V(half)}
				slo, shi := interval_of(surface, &region, raw_data(store))
				reach := simd.lanes_le(slo, V(1e-4)) & simd.lanes_ge(shi, V(-1e-4))
				if simd.reduce_max(reach) == 0 {
					continue
				}
				flo, _ := interval_of(field, &region, raw_data(store))
				keep := reach & simd.lanes_le(flo, V(best))
				if simd.reduce_max(keep) == 0 {
					continue
				}
				px, py, pz := project_onto(surface, vx, vy, vz, 3)
				rest := simd.abs(probe_distance(surface, px, py, pz))
				d := probe_distance(field, px, py, pz)
				near := transmute([W]f32)flo
				kept := transmute([W]u32)keep
				good := transmute([W]u32)simd.lanes_lt(rest, V(1e-3))
				ds := transmute([W]f32)d
				qx, qy, qz := transmute([W]f32)px, transmute([W]f32)py, transmute([W]f32)pz
				for lane in 0 ..< W {
					if kept[lane] == 0 {
						continue
					}
					append(&next, Gap_Cell{{x[lane], y[lane], z[lane]}, near[lane]})
					if good[lane] != 0 && ds[lane] < seeds[W - 1].d {
						insert_seed(&seeds, {{qx[lane], qy[lane], qz[lane]}, ds[lane]}, half)
						best = min(best, ds[lane])
					}
				}
			}
		}
		if len(next) > GAP_CELLS {
			slice.sort_by(next[:], proc(a, b: Gap_Cell) -> bool {return a.near < b.near})
			resize(&next, GAP_CELLS)
		}
		cells, next = next, cells
		if len(cells) == 0 {
			break
		}
	}
	if best >= FAR {
		return
	}
	return polish_seeds(field, surface, &seeds, best)
}

@(private)
insert_seed :: proc "contextless" (seeds: ^[W]Gap_Seed, s: Gap_Seed, spacing: f32) {
	at := W - 1
	for q, i in seeds {
		d := q.at - s.at
		if q.d < FAR && d.x * d.x + d.y * d.y + d.z * d.z < spacing * spacing {
			if s.d >= q.d {
				return
			}
			at = i
			break
		}
	}
	seeds[at] = s
	for i := at; i > 0 && seeds[i].d < seeds[i - 1].d; i -= 1 {
		seeds[i], seeds[i - 1] = seeds[i - 1], seeds[i]
	}
}

@(private)
polish_seeds :: proc "contextless" (field, surface: ^Probe, seeds: ^[W]Gap_Seed, so_far: f32) -> f32 {
	x, y, z: [W]f32
	for i in 0 ..< W {
		s := seeds[i] if seeds[i].d < FAR else seeds[0]
		x[i], y[i], z[i] = s.at.x, s.at.y, s.at.z
	}
	px, py, pz := transmute(V)x, transmute(V)y, transmute(V)z
	low := V(so_far)
	apart := V(FAR)
	for _ in 0 ..< GAP_POLISH {
		d := probe_distance(field, px, py, pz)
		low = simd.min(low, d)
		qx, qy, qz := project_onto(field, px, py, pz, 4)
		rest := simd.abs(probe_distance(field, qx, qy, qz))
		span := length3(px - qx, py - qy, pz - qz)
		apart = simd.select(simd.lanes_lt(rest, V(1e-4)) & simd.lanes_ge(d, V(0)), simd.min(apart, span), apart)
		nx, ny, nz := project_onto(surface, qx, qy, qz, 4)
		ok := simd.lanes_lt(simd.abs(probe_distance(surface, nx, ny, nz)), V(1e-4))
		px, py, pz = simd.select(ok, nx, px), simd.select(ok, ny, py), simd.select(ok, nz, pz)
	}
	lowest := simd.reduce_min(low)
	if lowest < 0 {
		return lowest
	}
	witness := simd.reduce_min(apart)
	return witness if witness < FAR else lowest
}

gap :: proc(a, b: ^core.Tape, ma, mb: core.Mat4) -> f32 {
	if a == nil || b == nil || !usable(a.bounds) || !usable(b.bounds) {
		return FAR
	}
	ma, mb := ma, mb
	pa, pb: Probe
	probe_make(&pa, a, 1, &ma)
	defer probe_free(&pa)
	probe_make(&pb, b, 1, &mb)
	defer probe_free(&pb)
	if !pa.ok || !pb.ok {
		return FAR
	}
	ab := nearest_on(&pa, &pb, core.aabb_transform(b.bounds, mb))
	ba := nearest_on(&pb, &pa, core.aabb_transform(a.bounds, ma))
	r := min(ab, ba)
	return r if math.abs(r) > 1e-5 else 0
}
