package test_sdf

import "core:testing"
import "z:core"
import "z:sdf"

run_mesher :: proc(m: ^sdf.Mesher, k: ^Kit, s: sdf.Settings) -> core.Tape {
	tape := kit_tape(k)
	sdf.mesh_begin(m, &tape, s)
	for !sdf.mesh_step(m, 1e9) {}
	return tape
}

furthest :: proc(tape: ^core.Tape, m: ^core.Mesh) -> (worst: f32) {
	for v in m.vertices {
		worst = max(worst, abs(sdf.eval(tape, v.pos)))
	}
	return
}

@(test)
thin_walls_are_refined :: proc(t: ^testing.T) {
	seed(t, 90)
	for round in 0 ..< 10 {
		k := kit_make({30, 30, 30})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3) if round > 1 else UNIT)
		want := f64(20 * 16 * 0.3)
		if round % 2 == 0 {
			shape(&k, .Box, q, 1, 10, 8, 0.15, 0)
		} else {
			join(&k, .Subtract, shape(&k, .Box, q, 1, 10, 8, 6, 0), shape(&k, .Box, q, 1, 9.7, 7.7, 5.7, 0))
			want = 20 * 16 * 12 - 19.4 * 15.4 * 11.4
		}
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		tape := run_mesher(&m, &k, {cell = 1, threads = 1})
		got := sdf.mass_props(&m.result, 1).volume
		report := manifold(&m.result)
		testing.expectf(t, report.open == 0 && report.repeated == 0, "round %d: %v", round, report)
		testing.expectf(t, abs(got - want) < want * 0.01, "round %d: volume %v want %v", round, got, want)
		testing.expectf(t, furthest(&tape, &m.result) < 0.02, "round %d: a vertex is %v off the surface", round, furthest(&tape, &m.result))
		testing.expectf(t, m.stats.refined > 0 && !m.stats.capped, "round %d: refined %d capped %v", round, m.stats.refined, m.stats.capped)
	}
}

@(test)
thin_voids_keep_vertices_on_the_walls :: proc(t: ^testing.T) {
	seed(t, 91)
	for round in 0 ..< 8 {
		k := kit_make({30, 30, 30})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3) if round > 0 else UNIT)
		join(&k, .Subtract, shape(&k, .Box, q, 1, 10, 8, 6, 0), shape(&k, .Box, q, 2, 8, 6, 0.15, 0))
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		tape := run_mesher(&m, &k, {cell = 1, threads = 1})
		want := f64(20 * 16 * 12 - 16 * 12 * 0.3)
		got := sdf.mass_props(&m.result, 1).volume
		testing.expectf(t, abs(got - want) < 57.6 * 0.03, "round %d: volume %v want %v", round, got, want)
		testing.expectf(t, furthest(&tape, &m.result) < 0.02, "round %d: a vertex is %v off the surface", round, furthest(&tape, &m.result))
	}
}

@(test)
refinement_reports_its_limits :: proc(t: ^testing.T) {
	seed(t, 92)
	thin := kit_make({30, 30, 30})
	defer kit_free(&thin)
	shape(&thin, .Box, placed(&thin, random_rigid(3)), 1, 10, 8, 0.15, 0)
	thick := kit_make({30, 30, 30})
	defer kit_free(&thick)
	shape(&thick, .Box, placed(&thick, random_rigid(3)), 1, 10, 8, 4, 0)
	m: sdf.Mesher
	sdf.mesher_init(&m)
	defer sdf.mesher_free(&m)
	run_mesher(&m, &thin, {cell = 1, threads = 1})
	testing.expect(t, m.stats.refined > 0 && !m.stats.capped && m.stats.cell < 1)
	run_mesher(&m, &thin, {cell = 1, threads = 1, max_triangles = 100})
	testing.expect(t, m.stats.refined == 0 && m.stats.capped)
	run_mesher(&m, &thin, {cell = 1, threads = 1, max_cells = 30000})
	testing.expect(t, m.stats.capped)
	run_mesher(&m, &thin, {cell = 1, threads = 1, no_refine = true})
	testing.expect(t, m.stats.refined == 0 && !m.stats.capped && m.stats.thin > 0)
	run_mesher(&m, &thick, {cell = 1, threads = 1})
	testing.expect(t, m.stats.refined == 0 && !m.stats.capped && m.stats.cell == 1)
}

@(test)
refined_edits_equal_full_remesh :: proc(t: ^testing.T) {
	seed(t, 93)
	for round in 0 ..< 6 {
		k := kit_make({30, 30, 30})
		defer kit_free(&k)
		join(&k, .Subtract, shape(&k, .Box, placed(&k, random_rigid(3)), 1, 10, 8, 6, 0), shape(&k, .Box, placed(&k, random_rigid(1)), 2, 6, 5, 0.12, 0))
		hole := placed(&k, random_rigid(8))
		edit := len(k.params) - 3
		join(&k, .Subtract, 0, shape(&k, .Cylinder, hole, 3, 1.5, 20, 0))
		warm: sdf.Mesher
		sdf.mesher_init(&warm)
		defer sdf.mesher_free(&warm)
		refined, reused := 0, 0
		for step in 0 ..< 8 {
			k.params[edit + step % 3] += 0.35
			run_mesher(&warm, &k, {cell = 0.8, threads = 1 if round % 2 == 0 else 3})
			fresh: sdf.Mesher
			sdf.mesher_init(&fresh)
			defer sdf.mesher_free(&fresh)
			run_mesher(&fresh, &k, {cell = 0.8, threads = 1})
			testing.expectf(t, same_mesh(&warm.result, &fresh.result), "round %d step %d: %d and %d vertices", round, step, len(warm.result.vertices), len(fresh.result.vertices))
			testing.expect_value(t, warm.stats.refined, fresh.stats.refined)
			refined += 1 if warm.stats.refined > 0 else 0
			reused += 1 if step > 0 && warm.stats.bricks_built < fresh.stats.bricks_built else 0
		}
		testing.expectf(t, refined == 8 && reused >= 6, "round %d: %d refined, %d reused", round, refined, reused)
	}
}
