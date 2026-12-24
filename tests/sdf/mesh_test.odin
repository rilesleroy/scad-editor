package test_sdf

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:slice"
import "core:testing"
import "core:time"
import "z:core"
import "z:sdf"

mesh_of :: proc(k: ^Kit, cell: f32, threads := 1) -> core.Mesh {
	tape := kit_tape(k)
	return sdf.mesh_now(&tape, {cell = cell, threads = threads})
}

expect_volume :: proc(t: ^testing.T, name: string, k: ^Kit, cell: f32, want, tolerance: f64, loc := #caller_location) {
	m := mesh_of(k, cell)
	defer core.mesh_destroy(&m)
	expect_closed(t, &m, name, loc)
	got := sdf.mass_props(&m, 1).volume
	testing.expectf(t, abs(got - want) <= want * tolerance, "%s volume %v want %v, relative error %v", name, got, want, (got - want) / want, loc = loc)
}

@(test)
volumes_match :: proc(t: ^testing.T) {
	box := single(.Box, 0, 10, 8, 5, 0)
	defer kit_free(&box)
	box.bounds = {{-10, -8, -5}, {10, 8, 5}}
	expect_volume(t, "box", &box, 0.5, 3200, 1e-6)
	sphere := single(.Sphere, 0, 10)
	defer kit_free(&sphere)
	sphere.bounds = {-10, 10}
	expect_volume(t, "sphere", &sphere, 0.5, 4.0 / 3 * math.PI * 1000, 3e-4)
	expect_volume(t, "coarse sphere", &sphere, 2.5, 4.0 / 3 * math.PI * 1000, 5e-3)
	cylinder := single(.Cylinder, 0, 10, 5, 0)
	defer kit_free(&cylinder)
	cylinder.bounds = {{-10, -10, -5}, {10, 10, 5}}
	expect_volume(t, "cylinder", &cylinder, 0.5, math.PI * 1000, 2e-4)
	torus := single(.Torus, 0, 10, 3)
	defer kit_free(&torus)
	torus.bounds = {{-13, -13, -3}, {13, 13, 3}}
	expect_volume(t, "torus", &torus, 0.4, 2 * math.PI * math.PI * 10 * 9, 5e-4)
	cone := single(.Cone, 0, 8, 2, 6)
	defer kit_free(&cone)
	cone.bounds = {{-8, -8, -6}, {8, 8, 6}}
	expect_volume(t, "cone", &cone, 0.4, math.PI * 12 / 3 * (64 + 16 + 4), 5e-4)
	ellipsoid := single(.Ellipsoid, 0, 9, 6, 4)
	defer kit_free(&ellipsoid)
	ellipsoid.bounds = {{-9, -6, -4}, {9, 6, 4}}
	expect_volume(t, "ellipsoid", &ellipsoid, 0.4, 4.0 / 3 * math.PI * 9 * 6 * 4, 1e-3)
}

@(test)
box_corners_are_exact :: proc(t: ^testing.T) {
	seed(t, 40)
	worst_axis, worst_turned := f64(0), f64(0)
	loose := 0
	for round in 0 ..< 400 {
		cell := f32(0.5)
		k := kit_make({20, 20, 20})
		defer kit_free(&k)
		r := random_rigid(3)
		if round % 2 == 0 {
			r.rot = UNIT.rot
		}
		h := P3{rand.float64_range(2, 6), rand.float64_range(2, 6), rand.float64_range(2, 6)}
		shape(&k, .Box, placed(&k, r), 1, f32(h.x), f32(h.y), f32(h.z), 0)
		m := mesh_of(&k, cell)
		defer core.mesh_destroy(&m)
		expect_closed(t, &m, "box")
		for i in 0 ..< 8 {
			c := r.at + r.rot * P3{h.x if i & 1 != 0 else -h.x, h.y if i & 2 != 0 else -h.y, h.z if i & 4 != 0 else -h.z}
			best := math.INF_F64
			for v in m.vertices {
				best = min(best, linalg.length(P3{f64(v.pos.x), f64(v.pos.y), f64(v.pos.z)} - c))
			}
			if round % 2 == 0 {
				worst_axis = max(worst_axis, best / f64(cell))
			} else {
				worst_turned = max(worst_turned, best / f64(cell))
				loose += 1 if best / f64(cell) > 0.01 else 0
			}
		}
	}
	testing.expectf(t, worst_axis < 0.001, "aligned corner misses by %v cells", worst_axis)
	testing.expectf(t, worst_turned < 0.05 && loose == 0, "turned corner misses by %v cells, %d of 1600 above 0.01", worst_turned, loose)
}

closed_trees :: proc(t: ^testing.T, start: u64, rounds: int) {
	seed(t, start)
	bad, meshed := 0, 0
	for round in 0 ..< rounds {
		k := random_tree(rand.int_range(1, 9), false)
		defer kit_free(&k)
		m := mesh_of(&k, rand.float32_range(0.25, 0.8))
		defer core.mesh_destroy(&m)
		if len(m.indices) == 0 {
			continue
		}
		meshed += 1
		r := manifold(&m)
		if r.open + r.repeated + r.degenerate + r.fans > 0 {
			bad += 1
			testing.expectf(t, false, "round %d: %v", round, r)
		}
		testing.expectf(t, sdf.mass_props(&m, 1).volume > 0, "round %d is inside out", round)
	}
	testing.expectf(t, bad == 0 && meshed * 4 > rounds * 3, "%d of %d trees are not closed", bad, meshed)
}

@(test)
random_trees_are_closed_1 :: proc(t: ^testing.T) {
	closed_trees(t, 41, 100)
}

@(test)
random_trees_are_closed_2 :: proc(t: ^testing.T) {
	closed_trees(t, 141, 100)
}

@(test)
random_trees_are_closed_3 :: proc(t: ^testing.T) {
	closed_trees(t, 241, 100)
}

@(test)
random_trees_are_closed_4 :: proc(t: ^testing.T) {
	closed_trees(t, 341, 100)
}

Facing :: struct {
	wrong, total:       f64,
	wrong_count, count: int,
}

count_facing :: proc(f: ^Facing, m: ^core.Mesh, cell: f32) {
	for i := 0; i < len(m.indices); i += 3 {
		a, b, c := m.vertices[m.indices[i]], m.vertices[m.indices[i + 1]], m.vertices[m.indices[i + 2]]
		n := linalg.cross(b.pos - a.pos, c.pos - a.pos)
		l := linalg.length(n)
		sizable := l >= cell * cell * 0.02
		f.total += f64(l)
		f.count += 1 if sizable else 0
		if linalg.dot(n, a.normal + b.normal + c.normal) < 0 {
			f.wrong += f64(l)
			f.wrong_count += 1 if sizable else 0
		}
	}
}

facing_trees :: proc(t: ^testing.T, start: u64) {
	seed(t, start)
	f: Facing
	far := 0
	for _ in 0 ..< 60 {
		k := random_tree(5, false)
		defer kit_free(&k)
		m := mesh_of(&k, 0.4)
		defer core.mesh_destroy(&m)
		tape := kit_tape(&k)
		count_facing(&f, &m, 0.4)
		for i := 0; i < len(m.vertices); i += 17 {
			if abs(sdf.eval(&tape, m.vertices[i].pos)) > 0.3 {
				far += 1
			}
		}
	}
	testing.expectf(t, f.wrong < f.total * 0.001, "%v of the area faces inward", f.wrong / f.total)
	testing.expectf(t, f64(f.wrong_count) < f64(f.count) * 0.001, "%d of %d triangles face inward", f.wrong_count, f.count)
	testing.expectf(t, far < 20, "%d vertices are off the surface", far)
}

@(test)
triangles_face_outward_1 :: proc(t: ^testing.T) {
	facing_trees(t, 42)
}

@(test)
triangles_face_outward_2 :: proc(t: ^testing.T) {
	facing_trees(t, 1019)
}

@(test)
triangles_face_outward_3 :: proc(t: ^testing.T) {
	facing_trees(t, 20261224)
}

@(test)
machined_parts_face_outward :: proc(t: ^testing.T) {
	seed(t, 48)
	f: Facing
	for round in 0 ..< 90 {
		k := kit_make({20, 20, 20})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3))
		switch round % 3 {
		case 0:
			shape(&k, .Box, q, 1, 5, 4, 3, 0)
		case 1:
			shape(&k, .Cylinder, q, 1, 5, 3, 0)
		case 2:
			join(&k, .Subtract, shape(&k, .Box, q, 1, 5, 4, 3, 0), shape(&k, .Cylinder, q, 2, 2, 5, 0))
		}
		m := mesh_of(&k, 0.5)
		defer core.mesh_destroy(&m)
		count_facing(&f, &m, 0.5)
	}
	testing.expectf(t, f.wrong < f.total * 0.0002, "%v of the area faces inward", f.wrong / f.total)
	testing.expectf(t, f64(f.wrong_count) < f64(f.count) * 0.0002, "%d of %d triangles face inward", f.wrong_count, f.count)
}

@(test)
turned_boxes_keep_their_volume :: proc(t: ^testing.T) {
	seed(t, 49)
	worst := 0.0
	for _ in 0 ..< 60 {
		k := kit_make({20, 20, 20})
		defer kit_free(&k)
		shape(&k, .Box, placed(&k, random_rigid(3)), 1, 5, 4, 3, 0)
		m := mesh_of(&k, 0.5)
		defer core.mesh_destroy(&m)
		worst = max(worst, abs(sdf.mass_props(&m, 1).volume / 480 - 1))
	}
	testing.expectf(t, worst < 5e-4, "turned box volume is off by %v", worst)
}

@(test)
creases_split_and_curves_stay_smooth :: proc(t: ^testing.T) {
	k := single(.Cylinder, 0, 6, 4, 0)
	defer kit_free(&k)
	k.bounds = {{-6, -6, -4}, {6, 6, 4}}
	m := mesh_of(&k, 0.5)
	defer core.mesh_destroy(&m)
	rim := 0
	for v in m.vertices {
		r := math.sqrt(v.pos.x * v.pos.x + v.pos.y * v.pos.y)
		side := core.Vec3{v.pos.x / r, v.pos.y / r, 0} if r > 0 else {}
		cap := core.Vec3{0, 0, 1 if v.pos.z > 0 else -1}
		ds, dc := linalg.dot(v.normal, side), linalg.dot(v.normal, cap)
		testing.expectf(t, max(ds, dc) > 0.999, "normal %v at %v belongs to neither face", v.normal, v.pos)
		if abs(abs(v.pos.z) - 4) < 1e-3 && r > 5.9 {
			rim += 1
		}
	}
	testing.expect(t, rim > 100)
	ball := single(.Sphere, 0, 6)
	defer kit_free(&ball)
	ball.bounds = {-6, 6}
	s := mesh_of(&ball, 0.5)
	defer core.mesh_destroy(&s)
	for v in s.vertices {
		testing.expect(t, linalg.dot(linalg.normalize(v.pos), v.normal) > 0.9999)
	}
	ids := make(map[core.Vec3]int)
	defer delete(ids)
	for v in s.vertices {
		testing.expect(t, v.pos not_in ids)
		ids[v.pos] = 1
	}
}

@(test)
labels_reach_the_mesh :: proc(t: ^testing.T) {
	k := pair(.Subtract, 0)
	defer kit_free(&k)
	k.bounds = {-5, 5}
	tape := kit_tape(&k)
	m := mesh_of(&k, 0.3)
	defer core.mesh_destroy(&m)
	counts: [3]int
	for i := 0; i < len(m.indices); i += 3 {
		a := m.vertices[m.indices[i]]
		for j in 1 ..< 3 {
			testing.expect_value(t, m.vertices[m.indices[i + j]].material, a.material)
			testing.expect_value(t, m.vertices[m.indices[i + j]].node, a.node)
		}
		counts[a.material] += 1
		c := (a.pos + m.vertices[m.indices[i + 1]].pos + m.vertices[m.indices[i + 2]].pos) / 3
		_, material, _ := sdf.eval_label(&tape, c)
		if u32(material) != a.material {
			counts[0] += 1
		}
	}
	testing.expectf(t, counts[1] > 100 && counts[2] > 100 && counts[0] < 60, "labels %v", counts)
}

same_mesh :: proc(a, b: ^core.Mesh) -> bool {
	return(
		slice.equal(slice.to_bytes(a.vertices[:]), slice.to_bytes(b.vertices[:])) &&
		slice.equal(a.indices[:], b.indices[:]) &&
		(a.bounds == b.bounds || len(a.indices) == 0) \
	)
}

edit_rounds :: proc(t: ^testing.T, start: u64, rounds: int, one_thread: bool) {
	seed(t, start)
	for round in 0 ..< rounds {
		warm: sdf.Mesher
		sdf.mesher_init(&warm)
		defer sdf.mesher_free(&warm)
		k := random_tree(8, false)
		defer kit_free(&k)
		reused := 0
		for step in 0 ..< 12 {
			for {
				i := rand.int_max(len(k.instrs))
				ins := k.instrs[i]
				if ins.op == .Point_Rigid {
					k.params[int(ins.param) + 9 + rand.int_max(3)] += rand.float32_range(-1, 1)
					break
				}
				if ins.op == .Box || ins.op == .Cylinder || ins.op == .Sphere {
					k.params[ins.param] *= rand.float32_range(0.8, 1.2)
					break
				}
			}
			tape := kit_tape(&k)
			sdf.mesh_begin(&warm, &tape, {cell = 0.4, threads = 1 if one_thread else 1 + round % 3})
			for !sdf.mesh_step(&warm, 1e9) {}
			fresh: sdf.Mesher
			sdf.mesher_init(&fresh)
			defer sdf.mesher_free(&fresh)
			sdf.mesh_begin(&fresh, &tape, {cell = 0.4, threads = 1})
			for !sdf.mesh_step(&fresh, 1e9) {}
			if step > 0 && warm.stats.bricks_built < fresh.stats.bricks_built {
				reused += 1
			}
			testing.expectf(t, same_mesh(sdf.mesh_result(&warm), sdf.mesh_result(&fresh)), "round %d step %d: %d and %d vertices", round, step, len(warm.result.vertices), len(fresh.result.vertices))
		}
		testing.expectf(t, reused > 5, "round %d reused bricks in %d of 11 edits", round, reused)
	}
}

@(test)
edits_equal_full_remesh :: proc(t: ^testing.T) {
	edit_rounds(t, 43, 12, false)
}

@(test)
earlier_bricks_leave_no_trace :: proc(t: ^testing.T) {
	edit_rounds(t, 30143, 1, true)
	edit_rounds(t, 30132, 1, true)
}

@(test)
steps_equal_one_shot :: proc(t: ^testing.T) {
	seed(t, 44)
	for round in 0 ..< 8 {
		k := random_tree(8, false)
		defer kit_free(&k)
		tape := kit_tape(&k)
		whole := mesh_of(&k, 0.3)
		defer core.mesh_destroy(&whole)
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		if round % 2 == 1 {
			other := random_tree(6, false)
			defer kit_free(&other)
			before := kit_tape(&other)
			sdf.mesh_begin(&m, &before, {cell = 0.3, threads = 1 + round % 4})
			for _ in 0 ..< round {
				sdf.mesh_step(&m, 0.05)
			}
		}
		sdf.mesh_begin(&m, &tape, {cell = 0.3, threads = 1 + round % 4})
		steps := 1
		for !sdf.mesh_step(&m, 0.05) {
			steps += 1
		}
		testing.expect(t, steps > 1 || len(whole.indices) == 0)
		testing.expectf(t, same_mesh(sdf.mesh_result(&m), &whole), "round %d after %d steps", round, steps)
	}
}

@(test)
threads_do_not_change_the_mesh :: proc(t: ^testing.T) {
	seed(t, 45)
	for _ in 0 ..< 6 {
		k := random_tree(8, false)
		defer kit_free(&k)
		one := mesh_of(&k, 0.3, 1)
		defer core.mesh_destroy(&one)
		many := mesh_of(&k, 0.3, 6)
		defer core.mesh_destroy(&many)
		testing.expect(t, same_mesh(&one, &many))
	}
}

run_plain :: proc(k: ^Kit, cell: f32, no_prune, no_flat: bool, no_refine := false) -> core.Mesh {
	m: sdf.Mesher
	sdf.mesher_init(&m)
	defer sdf.mesher_free(&m)
	m.no_prune, m.no_flat = no_prune, no_flat
	tape := kit_tape(k)
	sdf.mesh_begin(&m, &tape, {cell = cell, threads = 1, no_refine = no_refine})
	for !sdf.mesh_step(&m, 1e9) {}
	r := m.result
	m.result = {}
	return r
}

@(test)
pruning_keeps_the_surface :: proc(t: ^testing.T) {
	seed(t, 46)
	for round in 0 ..< 80 {
		k := random_tree(rand.int_range(1, 9), false)
		defer kit_free(&k)
		for no_refine in ([2]bool{true, false}) {
			if !no_refine && round >= 8 {
				continue
			}
			a := run_plain(&k, 0.45, false, true, no_refine)
			defer core.mesh_destroy(&a)
			b := run_plain(&k, 0.45, true, true, no_refine)
			defer core.mesh_destroy(&b)
			ma, mb := manifold(&a), manifold(&b)
			testing.expectf(t, ma.triangles == mb.triangles, "round %d: %d and %d triangles", round, ma.triangles, mb.triangles)
			if len(b.indices) == 0 {
				continue
			}
			va, vb := sdf.mass_props(&a, 1), sdf.mass_props(&b, 1)
			testing.expectf(t, abs(va.volume - vb.volume) <= 1e-4 * vb.area, "round %d: volume %v and %v", round, va.volume, vb.volume)
		}
	}
}

@(test)
awkward_tapes_do_not_crash :: proc(t: ^testing.T) {
	empty: core.Tape
	m := sdf.mesh_now(&empty, {})
	testing.expect(t, len(m.indices) == 0)
	core.mesh_destroy(&m)
	zero := kit_make({1, 1, 1})
	defer kit_free(&zero)
	shape(&zero, .Box, 0, 1, 0, 0, 0, 0)
	z := mesh_of(&zero, 0.1)
	expect_closed(t, &z, "zero box")
	core.mesh_destroy(&z)
	nan := transmute(f32)u32(0x7fc00000)
	odd := kit_make({5, 5, 5})
	defer kit_free(&odd)
	a := shape(&odd, .Sphere, placed(&odd, {UNIT.rot, {math.nan_f64(), 0, 0}}), 1, nan)
	b := shape(&odd, .Capsule, 0, 1, 1, 1, 1, 1, 1, 1, 2)
	join(&odd, .Union, a, b, nan)
	o := mesh_of(&odd, 0.3)
	expect_closed(t, &o, "odd")
	testing.expect(t, len(o.indices) > 0)
	core.mesh_destroy(&o)
	wild := kit_make({5, 5, 5})
	defer kit_free(&wild)
	push(&wild, .Union, 40, 90, 91, 0, 0, 0.5)
	push(&wild, .Polygon2, 41, 77, 0, 1, 0, 0, 1, 2)
	push(&wild, .Subtract, 40, 41, 40, 0, 0, 0)
	w := mesh_of(&wild, 0.3)
	testing.expect(t, len(w.indices) == 0)
	core.mesh_destroy(&w)
	append(&wild.instrs, core.Instr{op = .Box, param = 100000})
	w = mesh_of(&wild, 0.3)
	testing.expect(t, len(w.indices) == 0)
	core.mesh_destroy(&w)
	flat := single(.Sphere, 0, 3)
	defer kit_free(&flat)
	flat.bounds = {{1, 1, 1}, {-1, -1, -1}}
	f := mesh_of(&flat, 0)
	testing.expect(t, len(f.indices) == 0)
	core.mesh_destroy(&f)
}

@(test)
open_solids_are_capped :: proc(t: ^testing.T) {
	k := kit_make({8, 8, 8})
	defer kit_free(&k)
	a := shape(&k, .Plane, 0, 1, 0, 0, 1, 2)
	b := shape(&k, .Cylinder, 0, 2, 3, 100, 0)
	join(&k, .Subtract, a, b)
	m := mesh_of(&k, 0.5)
	defer core.mesh_destroy(&m)
	expect_closed(t, &m, "half space")
	want := (16.5 * 16.5 - math.PI * 9) * 10.25
	got := sdf.mass_props(&m, 1).volume
	testing.expectf(t, abs(got - want) < want * 0.002, "volume %v want %v", got, want)
}

@(test)
cell_limits_hold :: proc(t: ^testing.T) {
	k := single(.Sphere, 0, 10)
	defer kit_free(&k)
	k.bounds = {-10, 10}
	fine := mesh_of(&k, 0.1)
	defer core.mesh_destroy(&fine)
	tape := kit_tape(&k)
	capped := sdf.mesh_now(&tape, {cell = 0.1, max_cells = 50000, threads = 1})
	defer core.mesh_destroy(&capped)
	testing.expect(t, len(capped.indices) * 10 < len(fine.indices))
	expect_closed(t, &capped, "capped")
	base := sdf.auto_cell({-10, 10}, 96)
	testing.expect(t, base > 20.0 / 96 * 0.8 && base < 20.0 / 96 * 1.25)
	testing.expect_value(t, sdf.auto_cell({-10.05, 10.05}, 96), base)
	_ = time.now
}
