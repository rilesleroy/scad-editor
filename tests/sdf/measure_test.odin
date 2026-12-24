package test_sdf

import "core:math"
import "core:testing"
import "z:core"
import "z:sdf"

MEASURE_CELLS :: 64

near :: proc(a, b, share: f64) -> bool {
	return abs(a - b) <= share * abs(b)
}

@(test)
sheets_are_measured_from_the_tape :: proc(t: ^testing.T) {
	seed(t, 110)
	for round in 0 ..< 8 {
		k := kit_make({32, 32, 32})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3)) if round > 0 else 0
		volume, area := 0.0, 0.0
		limit := 0.002
		switch round % 7 {
		case 0:
			shape(&k, .Box, q, 1, 25, 0.5, 0.01, 0)
			volume, area = 1, 102.04
		case 1:
			shape(&k, .Box, q, 1, 25, 20, 0.0005, 0)
			volume, area = 2, 4000.18
		case 2:
			shape(&k, .Cylinder, q, 1, 0.01, 25, 0)
			volume, area = math.PI * 0.005, math.PI * 1.0002
		case 3:
			shape(&k, .Sphere, q, 1, 0.005)
			volume, area = 4.0 / 3 * math.PI * 1.25e-7, 4 * math.PI * 2.5e-5
		case 4:
			join(&k, .Subtract, shape(&k, .Sphere, q, 1, 25), shape(&k, .Sphere, q, 1, 24.98))
			volume, area = 4.0 / 3 * math.PI * (15625 - 24.98 * 24.98 * 24.98), 4 * math.PI * (625 + 24.98 * 24.98)
		case 5:
			join(&k, .Subtract, shape(&k, .Box, q, 1, 25, 20, 0.01, 0), shape(&k, .Box, q, 1, 20, 0.2, 5, 0))
			volume, area = 39.68, 3973.216
		case 6:
			join(&k, .Subtract, shape(&k, .Box, q, 1, 10, 10, 10, 0), shape(&k, .Box, q, 1, 9.98, 9.98, 9.98, 0))
			volume, area = 8000 - 19.96 * 19.96 * 19.96, 2400 + 6 * 19.96 * 19.96
			limit = 0.04
		}
		tape := kit_tape(&k)
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		s := sdf.Settings{cell = sdf.auto_cell(tape.bounds, MEASURE_CELLS), threads = 1}
		run_mesher(&m, &k, s)
		testing.expectf(t, m.stats.sheet, "round %d: not a swollen mesh", round)
		got := sdf.mesher_props(&m, 2)
		testing.expectf(t, near(got.volume, volume, limit), "round %d: volume %v want %v", round, got.volume, volume)
		testing.expectf(t, near(got.area, area, 0.002), "round %d: area %v want %v", round, got.area, area)
		testing.expectf(t, near(got.mass, got.volume * 2, 1e-9), "round %d: mass %v", round, got.mass)
		if round % 7 != 0 {
			continue
		}
		for i := 0; i + 2 < len(m.result.indices); i += 6 {
			m.result.indices[i + 1] = m.result.indices[i]
		}
		again := sdf.mesher_props(&m, 2)
		testing.expectf(t, again == got && !near(sdf.mass_props(&m.result, 2).area, area, 0.1), "round %d: a damaged sheet mesh changes the result", round)
		direct, bounds, _ := sdf.measure(&tape, s, 2)
		testing.expect(t, direct == got && !core.aabb_empty(bounds))
	}
}

@(test)
measured_inertia_matches_a_plate :: proc(t: ^testing.T) {
	seed(t, 111)
	for round in 0 ..< 3 {
		k := kit_make({40, 40, 40})
		defer kit_free(&k)
		r := random_rigid(6)
		shape(&k, .Box, placed(&k, r) if round > 0 else moved(&k, 3, -2, 1), 1, 25, 15, 0.01, 0)
		centre := r.at if round > 0 else [3]f64{3, -2, 1}
		turn := r.rot if round > 0 else UNIT.rot
		tape := kit_tape(&k)
		got, _, _ := sdf.measure(&tape, {cell = sdf.auto_cell(tape.bounds, MEASURE_CELLS), threads = 1}, 1.5)
		mass := 50 * 30 * 0.02 * 1.5
		main := [3]f64{mass * (900 + 0.0004) / 12, mass * (2500 + 0.0004) / 12, mass * (2500 + 900) / 12}
		at := 0
		for pair in ([6][2]int{{0, 0}, {1, 1}, {2, 2}, {0, 1}, {0, 2}, {1, 2}}) {
			want := 0.0
			for i in 0 ..< 3 {
				want += turn[pair[0], i] * main[i] * turn[pair[1], i]
			}
			testing.expectf(t, abs(got.inertia[at] - want) < main.z * 0.003, "round %d: inertia %d is %v want %v", round, at, got.inertia[at], want)
			at += 1
		}
		for i in 0 ..< 3 {
			testing.expectf(t, abs(got.center[i] - centre[i]) < 0.02, "round %d: centre %v want %v", round, got.center, centre)
		}
	}
}

@(test)
lost_fins_still_weigh :: proc(t: ^testing.T) {
	seed(t, 112)
	for round in 0 ..< 4 {
		k := kit_make({32, 32, 32})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3)) if round > 0 else 0
		join(&k, .Union, shape(&k, .Box, q, 1, 10, 10, 5, 0), shape(&k, .Box, q, 1, 25, 0.25, 4, 0))
		s := sdf.Settings{cell = 1.2, threads = 1, max_triangles = 4000}
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		run_mesher(&m, &k, s)
		testing.expect(t, m.stats.capped && !m.stats.sheet)
		got := sdf.mesher_props(&m, 1).volume
		testing.expectf(t, near(got, 4120, 0.002), "round %d: volume %v want 4120", round, got)
	}
}

@(test)
small_fins_do_not_cost_a_slow_measure :: proc(t: ^testing.T) {
	seed(t, 114)
	for round in 0 ..< 4 {
		k := kit_make({1600, 1600, 1600})
		defer kit_free(&k)
		q := placed(&k, random_rigid(20)) if round > 0 else 0
		join(&k, .Union, shape(&k, .Box, q, 1, 1500, 750, 60, 0), shape(&k, .Box, q, 1, 40, 1, 100, 0))
		tape := kit_tape(&k)
		s := sdf.Settings{cell = 24, threads = 1, max_triangles = 30000}
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		run_mesher(&m, &k, s)
		testing.expectf(t, m.stats.capped && !m.stats.sheet, "round %d: %v", round, m.stats)
		got := sdf.mesher_props(&m, 1)
		testing.expectf(t, got == sdf.mass_props(&m.result, 1), "round %d: the walls were cast again", round)
		testing.expectf(t, near(got.volume, 3000 * 1500 * 120, 0.01), "round %d: volume %v", round, got.volume)
		_, bounds, sure := sdf.measure(&tape, s, 1, false)
		testing.expect(t, sure && bounds == m.result.bounds)
	}
}

@(test)
overlap_of_sheets_reads_the_tape :: proc(t: ^testing.T) {
	seed(t, 113)
	for round in 0 ..< 4 {
		k, other := kit_make({32, 32, 32}), kit_make({32, 32, 32})
		defer kit_free(&k)
		defer kit_free(&other)
		r := random_rigid(3)
		q, p := placed(&k, r) if round > 0 else 0, placed(&other, r) if round > 0 else 0
		half := f32(0.01) if round < 3 else 0.05
		shape(&k, .Box, q, 1, 25, 20, half, 0)
		shape(&other, .Box, p, 1, 10, 12, 6, 0)
		a, b := kit_tape(&k), kit_tape(&other)
		mesh := sdf.mesh_now(&a, {cell = 1, threads = 1})
		defer core.mesh_destroy(&mesh)
		testing.expect(t, len(mesh.indices) > 0)
		got := sdf.overlap(&a, &b, 1, 1)
		testing.expectf(t, near(got, f64(960 * half), 0.002), "round %d: overlap %v want %v", round, got, 960 * half)
	}
}
