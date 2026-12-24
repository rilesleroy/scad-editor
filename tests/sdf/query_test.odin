package test_sdf

import "core:hash"
import "core:math"
import "core:math/linalg"
import "core:math/linalg/glsl"
import "core:strings"
import "core:testing"
import "z:core"
import "z:sdf"

mat_of :: proc(r: Rigid) -> (m: core.Mat4) {
	m = core.Mat4(1)
	for i in 0 ..< 3 {
		for j in 0 ..< 3 {
			m[i, j] = f32(r.rot[i, j])
		}
		m[i, 3] = f32(r.at[i])
	}
	return
}

@(test)
rays_hit_spheres :: proc(t: ^testing.T) {
	seed(t, 60)
	k := single(.Sphere, 0, 4)
	defer kit_free(&k)
	k.bounds = {-4, 4}
	tape := kit_tape(&k)
	hits, misses := 0, 0
	for _ in 0 ..< 3000 {
		o := linalg.normalize(random_point(1)) * 12
		d := linalg.normalize(random_point(6) - o)
		b := linalg.dot(o, d)
		s := b * b - linalg.dot(o, o) + 16
		hit, dist := sdf.raycast(&tape, o, d * 3, 100)
		if s > 1e-2 {
			hits += 1
			want := -b - math.sqrt(s)
			testing.expectf(t, hit && abs(dist - want) < 2e-3, "hit %v at %v want %v", hit, dist, want)
		} else if s < -1e-2 {
			misses += 1
			testing.expect(t, !hit)
		}
	}
	testing.expect(t, hits > 200 && misses > 200)
	hit, dist := sdf.raycast(&tape, {}, {1, 0, 0}, 5)
	testing.expect(t, hit && dist == 0)
	hit, _ = sdf.raycast(&tape, {0, 0, 10}, {0, 0, -1}, 5)
	testing.expect(t, !hit)
	hit, _ = sdf.raycast(&tape, {0, 0, 10}, {}, 5)
	testing.expect(t, !hit)
}

@(test)
rays_hit_random_trees :: proc(t: ^testing.T) {
	seed(t, 61)
	points: [1500]core.Vec3
	depths: [1500]f32
	for _ in 0 ..< 30 {
		k := random_tree(5, true)
		defer kit_free(&k)
		tape := kit_tape(&k)
		for _ in 0 ..< 40 {
			o := linalg.normalize(random_point(1)) * 30
			d := linalg.normalize(random_point(8) - o)
			hit, dist := sdf.raycast(&tape, o, d, 100)
			first := f32(-1)
			for &p, i in points {
				p = o + d * (f32(i) * 0.04)
			}
			sdf.eval_points(&tape, points[:], depths[:])
			for p, i in points {
				if max(abs(p.x), abs(p.y), abs(p.z)) <= 16 && depths[i] < -1e-3 {
					first = f32(i) * 0.04
					break
				}
			}
			if first >= 0 {
				testing.expectf(t, hit && dist <= first + 1e-2, "hit %v at %v but inside at %v", hit, dist, first)
			}
			if hit {
				testing.expect(t, abs(sdf.eval(&tape, o + d * dist)) < 1e-2)
			}
		}
	}
}

@(test)
normals_match :: proc(t: ^testing.T) {
	seed(t, 62)
	k := single(.Torus, 0, 5, 1.5)
	defer kit_free(&k)
	tape := kit_tape(&k)
	for _ in 0 ..< 500 {
		p := random_point(8)
		r := math.sqrt(p.x * p.x + p.y * p.y)
		if r < 0.5 {
			continue
		}
		ring := core.Vec3{p.x / r * 5, p.y / r * 5, 0}
		if linalg.length(p - ring) < 0.1 {
			continue
		}
		testing.expect(t, linalg.dot(linalg.normalize(p - ring), sdf.normal(&tape, p)) > 0.9999)
	}
}

@(test)
mass_matches :: proc(t: ^testing.T) {
	k := kit_make({20, 20, 20})
	defer kit_free(&k)
	r := Rigid{rotation({1, 1, 0}, 0.6), {3, -2, 1}}
	shape(&k, .Box, placed(&k, r), 1, 5, 3, 2, 0)
	m := mesh_of(&k, 0.4)
	defer core.mesh_destroy(&m)
	p := sdf.mass_props(&m, 2.5)
	testing.expectf(t, abs(p.volume - 240) < 0.05, "volume %v", p.volume)
	testing.expectf(t, abs(p.area - 2 * (60 + 40 + 24)) < 0.3, "area %v", p.area)
	testing.expect(t, abs(p.mass - 2.5 * p.volume) < 1e-9)
	for i in 0 ..< 3 {
		testing.expectf(t, abs(p.center[i] - r.at[i]) < 2e-3, "centre %v", p.center)
	}
	w := 600.0 / 12
	local := matrix[3, 3]f64{w * (36 + 16), 0, 0, 0, w * (100 + 16), 0, 0, 0, w * (100 + 36)}
	want := r.rot * local * linalg.transpose(r.rot)
	got := p.inertia
	for pair in ([6][2]f64{{got[0], want[0, 0]}, {got[1], want[1, 1]}, {got[2], want[2, 2]}, {got[3], want[0, 1]}, {got[4], want[0, 2]}, {got[5], want[1, 2]}}) {
		testing.expectf(t, abs(pair[0] - pair[1]) < 5, "inertia %v want %v", pair[0], pair[1])
	}
	empty: core.Mesh
	z := sdf.mass_props(&empty, 1)
	testing.expect(t, z.volume == 0 && z.area == 0)
}

@(test)
gaps_match :: proc(t: ^testing.T) {
	seed(t, 63)
	ball := single(.Sphere, 0, 2)
	defer kit_free(&ball)
	ball.bounds = {-2, 2}
	box := single(.Box, 0, 3, 2, 1, 0)
	defer kit_free(&box)
	box.bounds = {{-3, -2, -1}, {3, 2, 1}}
	a, b := kit_tape(&ball), kit_tape(&box)
	for _ in 0 ..< 60 {
		ra, rb := random_rigid(5), random_rigid(5)
		p := linalg.transpose(rb.rot) * (ra.at - rb.at)
		want := box_distance(p, {3, 2, 1}, 0) - 2
		got := f64(sdf.gap(&a, &b, mat_of(ra), mat_of(rb)))
		if want > 0.01 {
			testing.expectf(t, abs(got - want) < 2e-3, "gap %v want %v", got, want)
		} else if want < -0.05 {
			testing.expectf(t, got < 0, "gap %v but they overlap by %v", got, want)
		}
	}
	plates := sdf.gap(&b, &b, mat_of(UNIT), mat_of({UNIT.rot, {0.5, 0.25, 2.35}}))
	testing.expectf(t, abs(plates - 0.35) < 1e-3, "plates %v", plates)
	hole := kit_make({6, 6, 2})
	defer kit_free(&hole)
	join(&hole, .Subtract, shape(&hole, .Box, 0, 1, 6, 6, 2, 0), shape(&hole, .Cylinder, 0, 1, 3, 4, 0))
	pin := single(.Cylinder, 0, 2.8, 5, 0)
	defer kit_free(&pin)
	pin.bounds = {{-2.8, -2.8, -5}, {2.8, 2.8, 5}}
	h, q := kit_tape(&hole), kit_tape(&pin)
	fit := sdf.gap(&h, &q, mat_of(UNIT), mat_of(UNIT))
	testing.expectf(t, abs(fit - 0.2) < 1e-3, "pin gap %v", fit)
	fit = sdf.gap(&h, &q, mat_of(UNIT), mat_of({UNIT.rot, {0.15, 0, 0}}))
	testing.expectf(t, abs(fit - 0.05) < 1e-3, "offset pin gap %v", fit)
	fit = sdf.gap(&h, &q, mat_of(UNIT), mat_of({UNIT.rot, {0.4, 0, 0}}))
	testing.expectf(t, fit < 0, "clashing pin gap %v", fit)
}

@(test)
overlaps_match :: proc(t: ^testing.T) {
	box := single(.Box, 0, 3, 2, 1, 0)
	defer kit_free(&box)
	box.bounds = {{-3, -2, -1}, {3, 2, 1}}
	b := kit_tape(&box)
	got := sdf.overlap(&b, &b, mat_of(UNIT), mat_of({UNIT.rot, {2, 1, 0.5}}))
	testing.expectf(t, abs(got - 4 * 3 * 1.5) < 0.01, "overlap %v", got)
	got = sdf.overlap(&b, &b, mat_of(UNIT), mat_of({UNIT.rot, {7, 0, 0}}))
	testing.expect_value(t, got, 0)
	ball := single(.Sphere, 0, 2)
	defer kit_free(&ball)
	ball.bounds = {-2, 2}
	s := kit_tape(&ball)
	d := 1.7
	got = sdf.overlap(&s, &s, mat_of({UNIT.rot, {1, 1, 1}}), mat_of({UNIT.rot, {1 + d, 1, 1}}))
	want := math.PI * (4 * 2 + d) * (2 * 2 - d) * (2 * 2 - d) / 12
	testing.expectf(t, abs(got - want) < want * 0.003, "lens %v want %v", got, want)
}

read_u32 :: proc(b: []u8, at: int) -> u32 {
	return u32(b[at]) | u32(b[at + 1]) << 8 | u32(b[at + 2]) << 16 | u32(b[at + 3]) << 24
}

@(test)
stl_is_well_formed :: proc(t: ^testing.T) {
	k := single(.Box, 0, 2, 3, 4, 0)
	defer kit_free(&k)
	k.bounds = {{-2, -3, -4}, {2, 3, 4}}
	m := mesh_of(&k, 0.5)
	defer core.mesh_destroy(&m)
	data := sdf.write_stl(&m)
	defer delete(data)
	count := int(read_u32(data, 80))
	testing.expect_value(t, count, len(m.indices) / 3)
	testing.expect_value(t, len(data), 84 + 50 * count)
	volume := 0.0
	for i in 0 ..< count {
		p: [4]P3
		for j in 0 ..< 4 {
			for c in 0 ..< 3 {
				p[j][c] = f64(transmute(f32)read_u32(data, 84 + i * 50 + j * 12 + c * 4))
			}
		}
		n := linalg.cross(p[2] - p[1], p[3] - p[1])
		volume += linalg.dot(p[1], n) / 6
		if linalg.length(n) > 1e-4 {
			testing.expect(t, linalg.dot(linalg.normalize(n), p[0]) > 0.999)
		}
	}
	testing.expectf(t, abs(volume - 192) < 0.01, "volume %v", volume)
}

@(test)
threemf_is_a_valid_package :: proc(t: ^testing.T) {
	k := single(.Box, 0, 2, 3, 4, 0)
	defer kit_free(&k)
	k.bounds = {{-2, -3, -4}, {2, 3, 4}}
	m := mesh_of(&k, 1)
	defer core.mesh_destroy(&m)
	placed_at := core.Mat4(1)
	placed_at = glsl.mat4Translate({1, 2, 3}) * placed_at
	data := sdf.write_3mf({{"a<b", &m, placed_at, {1, 0, 0}}, {"second", &m, core.Mat4(1), {0, 0.5, 1}}})
	defer delete(data)
	at, files := 0, 0
	model := ""
	for read_u32(data, at) == 0x04034b50 {
		crc, size := read_u32(data, at + 14), int(read_u32(data, at + 18))
		name := int(data[at + 26]) | int(data[at + 27]) << 8
		body := data[at + 30 + name:][:size]
		testing.expect_value(t, hash.crc32(body), crc)
		if string(data[at + 30:][:name]) == "3D/3dmodel.model" {
			model = string(body)
		}
		at += 30 + name + size
		files += 1
	}
	testing.expect_value(t, files, 3)
	testing.expect_value(t, read_u32(data, at), 0x02014b50)
	testing.expect_value(t, read_u32(data, len(data) - 22), 0x06054b50)
	testing.expect_value(t, int(read_u32(data, len(data) - 6)), at)
	testing.expect_value(t, strings.count(model, "<object "), 2)
	testing.expect(t, strings.contains(model, "a&lt;b"))
	testing.expect(t, strings.contains(model, "#FF0000FF"))
	testing.expect(t, strings.contains(model, "0.000000 1.000000 1.000000 2.000000 3.000000"))
}
