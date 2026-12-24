package test_sdf

import "core:math"
import "core:testing"
import "core:time"
import "z:core"
import "z:sdf"

run_mesher :: proc(m: ^sdf.Mesher, k: ^Kit, s: sdf.Settings) -> core.Tape {
	tape := kit_tape(k)
	sdf.mesh_begin(m, &tape, s)
	for !sdf.mesh_step(m, 1e9) {}
	return tape
}

furthest :: proc(tape: ^core.Tape, m: ^core.Mesh) -> (worst: f32) {
	points := make([]core.Vec3, len(m.vertices))
	defer delete(points)
	for v, i in m.vertices {
		points[i] = v.pos
	}
	out := make([]f32, len(points))
	defer delete(out)
	sdf.eval_points(tape, points, out)
	for d in out {
		worst = max(worst, abs(d))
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
		far := furthest(&tape, &m.result)
		testing.expectf(t, far < 0.02, "round %d: a vertex is %v off the surface", round, far)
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
		far := furthest(&tape, &m.result)
		testing.expectf(t, far < 0.02, "round %d: a vertex is %v off the surface", round, far)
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
	testing.expect(t, m.stats.refined == 0 && m.stats.sheet && m.stats.thin > 0)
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

@(test)
hopeless_walls_are_not_refined :: proc(t: ^testing.T) {
	seed(t, 94)
	for round in 0 ..< 6 {
		k := kit_make({30, 30, 30})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3) if round > 0 else UNIT)
		shape(&k, .Wedge, q, 1, 20, 18, 1)
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		run_mesher(&m, &k, {cell = 0.8, threads = 1, no_refine = true})
		plain := m.stats
		fresh: sdf.Mesher
		sdf.mesher_init(&fresh)
		defer sdf.mesher_free(&fresh)
		run_mesher(&fresh, &k, {cell = 0.8, threads = 1})
		testing.expectf(t, fresh.stats.capped && fresh.stats.refined == 0, "round %d: refined %d capped %v", round, fresh.stats.refined, fresh.stats.capped)
		testing.expectf(t, fresh.stats.bricks_built == plain.bricks_built, "round %d: built %d bricks, %d without refining", round, fresh.stats.bricks_built, plain.bricks_built)
		testing.expectf(t, same_mesh(&m.result, &fresh.result), "round %d: the meshes differ", round)
	}
}

@(test)
walls_jump_to_the_cell_they_need :: proc(t: ^testing.T) {
	Case :: struct {
		thick: f32,
		cell:  f32,
	}
	for c in ([3]Case{{0.7, 0.5}, {0.3, 0.25}, {0.15, 0.125}}) {
		k := kit_make({30, 30, 30})
		defer kit_free(&k)
		shape(&k, .Box, moved(&k, 0, 0, 0.7913), 1, 10, 8, c.thick * 0.5, 0)
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		run_mesher(&m, &k, {cell = 1, threads = 1})
		testing.expectf(t, m.stats.cell == c.cell && m.stats.refined == 1 && !m.stats.capped, "%v thick: cell %v after %d refinements, capped %v", c.thick, m.stats.cell, m.stats.refined, m.stats.capped)
	}
}

@(test)
steps_keep_to_their_budget_while_refining :: proc(t: ^testing.T) {
	BUDGET :: 2.0
	k := kit_make({30, 30, 30})
	defer kit_free(&k)
	q := placed(&k, random_rigid(3))
	join(&k, .Subtract, shape(&k, .Box, q, 1, 14, 12, 10, 0), shape(&k, .Box, q, 1, 13.85, 11.85, 9.85, 0))
	tape := kit_tape(&k)
	whole := sdf.mesh_now(&tape, {cell = 1, threads = 1, max_triangles = 4_000_000})
	defer core.mesh_destroy(&whole)
	best := max(f64)
	for _ in 0 ..< 4 {
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		sdf.mesh_begin(&m, &tape, {cell = 1, threads = 1, max_triangles = 4_000_000})
		steps, inside := 0, 0
		worst, total := 0.0, 0.0
		for done := false; !done; {
			inside += 1 if m.phase == .Refine else 0
			from := time.tick_now()
			done = sdf.mesh_step(&m, BUDGET)
			took := time.duration_milliseconds(time.tick_since(from))
			worst = max(worst, took)
			total += took
			steps += 1
		}
		best = min(best, (worst - BUDGET) / total)
		testing.expect(t, same_mesh(&m.result, &whole))
		testing.expectf(t, m.stats.refined > 0 && inside > 3, "refined %d, %d of %d steps inside a finer level", m.stats.refined, inside, steps)
		if best < 0.1 {
			break
		}
	}
	testing.expectf(t, best < 0.1, "the longest step runs over its budget by %.2f of the whole mesh", best)
}

@(test)
finer_meshes_stop_at_the_triangle_cap :: proc(t: ^testing.T) {
	Case :: struct {
		radius, thick, cell: f32,
		cap:                 int,
		body:                f32,
	}
	seed(t, 95)
	for c, i in ([4]Case{{200, 0.02, 2, 0, 0}, {40, 0.02, 1, 30_000, 0}, {20, 0.2, 1, 60_000, 12}, {20, 0.2, 1, 60_000, 0}}) {
		k := kit_make(c.radius + 3)
		defer kit_free(&k)
		q := placed(&k, random_rigid(1))
		join(&k, .Subtract, shape(&k, .Sphere, q, 1, c.radius), shape(&k, .Sphere, q, 1, c.radius - c.thick))
		if c.body > 0 {
			join(&k, .Union, 0, shape(&k, .Sphere, q, 2, c.body))
		}
		m, plain: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		sdf.mesher_init(&plain)
		defer sdf.mesher_free(&plain)
		tape := run_mesher(&m, &k, {cell = c.cell, threads = 1, max_triangles = c.cap})
		limit := c.cap if c.cap > 0 else 500_000
		count := len(m.result.indices) / 3
		testing.expectf(t, count > 0 && count <= limit && count == m.stats.triangles, "case %d: %d triangles, the cap is %d", i, count, limit)
		testing.expectf(t, m.stats.capped, "case %d: not reported as capped", i)
		report := manifold(&m.result)
		testing.expectf(t, report.open == 0, "case %d: %v", i, report)
		if c.body > 0 {
			run_mesher(&plain, &k, {cell = c.cell, threads = 1, no_refine = true})
			testing.expectf(t, !m.stats.sheet && m.stats.refined == 0 && same_mesh(&m.result, &plain.result), "case %d: the coarser mesh was not kept", i)
		} else {
			r := f64(c.radius)
			far := furthest(&tape, &m.result)
			area := sdf.mass_props(&m.result, 1).area
			testing.expectf(t, m.stats.sheet && far < 0.01 * c.cell, "case %d: sheet %v, a vertex is %v off the surface", i, m.stats.sheet, far)
			testing.expectf(t, abs(area / (8 * math.PI * r * r) - 1) < 0.02, "case %d: area %v", i, area)
		}
	}
}

@(test)
sheets_and_wires_stay_visible :: proc(t: ^testing.T) {
	seed(t, 96)
	for round in 0 ..< 16 {
		k := kit_make({32, 32, 32})
		defer kit_free(&k)
		q := placed(&k, random_rigid(2)) if round >= 4 else 0
		half: core.Vec3
		switch round % 4 {
		case 0:
			half = {30, 0.5, 0.01}
		case 1:
			half = {20, 18, 0.01}
		case 2:
			half = {0.01, 0.01, 25}
		case 3:
			half = {0.01, 0.01, 0.01}
		}
		shape(&k, .Box, q, 7, half.x, half.y, half.z, 0)
		tape := kit_tape(&k)
		cell := sdf.auto_cell(tape.bounds, 192)
		m, fresh: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		sdf.mesher_init(&fresh)
		defer sdf.mesher_free(&fresh)
		run_mesher(&m, &k, {cell = cell, threads = 1})
		testing.expectf(t, len(m.result.indices) > 0 && m.stats.sheet && m.stats.capped && m.stats.refined == 0, "round %d: %v", round, m.stats)
		far := furthest(&tape, &m.result)
		testing.expectf(t, far < 0.01 * cell, "round %d: a vertex is %v off the surface", round, far)
		report := manifold(&m.result)
		testing.expectf(t, report.open == 0, "round %d: %v", round, report)
		if round < 4 {
			size := m.result.bounds.max - m.result.bounds.min
			gap := 2 * half - size
			testing.expectf(t, max(abs(gap.x), abs(gap.y), abs(gap.z)) < cell, "round %d: size %v want %v", round, size, 2 * half)
		}
		if round % 4 < 2 {
			want := f64(8 * half.x * half.y * half.z)
			got := sdf.mass_props(&m.result, 1).volume
			testing.expectf(t, abs(got / want - 1) < 0.01, "round %d: volume %v want %v", round, got, want)
		}
		tag := m.result.vertices[0]
		for v in m.result.vertices {
			testing.expect(t, v.node == tag.node && v.material == tag.material)
		}
		sdf.mesh_begin(&fresh, &tape, {cell = cell, threads = 3})
		for !sdf.mesh_step(&fresh, 0.05) {}
		testing.expectf(t, same_mesh(&m.result, &fresh.result), "round %d: steps and threads change the sheet", round)
		run_mesher(&m, &k, {cell = cell, threads = 1})
		testing.expectf(t, m.stats.sheet && same_mesh(&m.result, &fresh.result), "round %d: a second run changes the sheet", round)
	}
}

@(test)
empty_parts_stay_empty :: proc(t: ^testing.T) {
	seed(t, 97)
	for round in 0 ..< 6 {
		k := kit_make({12, 12, 12})
		defer kit_free(&k)
		q := placed(&k, random_rigid(2)) if round >= 3 else 0
		grows := [3]f32{0, 0.01, 0.4}
		grow := grows[round % 3]
		join(&k, .Subtract, shape(&k, .Box, q, 1, 5, 5, 0.3, 0), shape(&k, .Box, q, 1, 5 + grow, 5 + grow, 0.3 + grow, 0))
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		run_mesher(&m, &k, {cell = 0.3, threads = 1})
		testing.expectf(t, len(m.result.indices) == 0 && !m.stats.sheet && !m.stats.capped, "round %d: %v", round, m.stats)
	}
}

@(test)
first_meshes_keep_to_the_cap :: proc(t: ^testing.T) {
	seed(t, 98)
	k := kit_make(23)
	defer kit_free(&k)
	q := placed(&k, random_rigid(1))
	shape(&k, .Sphere, q, 1, 20)
	hole := placed(&k, random_rigid(4))
	edit := len(k.params) - 3
	join(&k, .Subtract, 0, shape(&k, .Cylinder, hole, 2, 4, 30, 0))
	free, m, stepped: sdf.Mesher
	sdf.mesher_init(&free)
	defer sdf.mesher_free(&free)
	sdf.mesher_init(&m)
	defer sdf.mesher_free(&m)
	sdf.mesher_init(&stepped)
	defer sdf.mesher_free(&stepped)
	run_mesher(&free, &k, {cell = 0.5, threads = 1})
	whole := free.stats.triangles
	testing.expect(t, !free.stats.capped && free.stats.cell == 0.5)
	for cap in ([5]int{whole, whole - 1, whole / 3, whole / 9, 1000}) {
		run_mesher(&m, &k, {cell = 0.5, threads = 1, max_triangles = cap})
		testing.expectf(t, m.stats.triangles > cap / 3 && m.stats.triangles <= cap, "%d triangles under a cap of %d", m.stats.triangles, cap)
		testing.expectf(t, m.stats.capped == (cap < whole) && (m.stats.cell == 0.5) == (cap == whole), "cap %d of %d: cell %v capped %v", cap, whole, m.stats.cell, m.stats.capped)
		tape := run_mesher(&free, &k, {cell = m.stats.cell, threads = 1, max_triangles = whole * 4})
		testing.expectf(t, same_mesh(&m.result, &free.result), "cap %d: not the mesh of cell %v", cap, m.stats.cell)
		sdf.mesh_begin(&stepped, &tape, {cell = 0.5, threads = 3, max_triangles = cap})
		for !sdf.mesh_step(&stepped, 0.2) {}
		testing.expectf(t, same_mesh(&m.result, &stepped.result), "cap %d: steps and threads change the mesh", cap)
	}
	for _ in 0 ..< 4 {
		k.params[edit] += 0.4
		run_mesher(&m, &k, {cell = 0.5, threads = 1, max_triangles = whole / 3})
		fresh: sdf.Mesher
		sdf.mesher_init(&fresh)
		defer sdf.mesher_free(&fresh)
		run_mesher(&fresh, &k, {cell = 0.5, threads = 1, max_triangles = whole / 3})
		testing.expect(t, same_mesh(&m.result, &fresh.result) && m.stats.cell == fresh.stats.cell)
	}
}

@(test)
fast_meshes_show_no_scraps :: proc(t: ^testing.T) {
	seed(t, 99)
	for round in 0 ..< 12 {
		k := kit_make({32, 32, 32})
		defer kit_free(&k)
		q := placed(&k, random_rigid(3))
		thick := [3]f32{0.02, 0.2, 0.5}
		half := thick[round % 3] * 0.5
		shape(&k, .Box, q, 1, 28, 20, half, 0)
		m: sdf.Mesher
		sdf.mesher_init(&m)
		defer sdf.mesher_free(&m)
		tape := kit_tape(&k)
		run_mesher(&m, &k, {cell = sdf.auto_cell(tape.bounds, 44), threads = 1, no_refine = true})
		want := f64(2 * (56 * 40 + 2 * half * 96))
		got := sdf.mass_props(&m.result, 1).area
		testing.expectf(t, m.stats.refined == 0 && abs(got / want - 1) < 0.03, "round %d: area %v want %v", round, got, want)
	}
}
