package main

import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"
import "z:core"
import "z:sdf"

RUNS :: 15

Model :: struct {
	name:   string,
	old_ms: f64,
	volume: f64,
	edit:   int,
	shift:  f32,
	bounds: core.Aabb,
	instrs: [dynamic]core.Instr,
	params: [dynamic]f32,
	points: u16,
}

add :: proc(m: ^Model, op: core.Tape_Op, out, a, b: u16, node: int, params: ..f32) {
	append(&m.instrs, core.Instr{op = op, material = 1, node = core.Node_Id(node), out = out, a = a, b = b, param = u32(len(m.params))})
	append(&m.params, ..params)
}

moved :: proc(m: ^Model, x, y, z: f32) -> u16 {
	out := m.points
	m.points += 1
	add(m, .Point_Rigid, out, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, -x, -y, -z)
	return out
}

model :: proc(name: string, old_ms: f64, half: core.Vec3) -> Model {
	return {name = name, old_ms = old_ms, bounds = {-half, half}, points = 1}
}

rounded_volume :: proc(x, y, z, r: f64) -> f64 {
	a, b, c := x - 2 * r, y - 2 * r, z - 2 * r
	return a * b * c + 2 * r * (a * b + b * c + c * a) + math.PI * r * r * (a + b + c) + 4.0 / 3 * math.PI * r * r * r
}

enclosure :: proc() -> Model {
	m := model("rounded enclosure, 14 cuts", 12, {50, 35, 15})
	add(&m, .Box, 0, 0, 0, 1, 50, 35, 15, 4)
	add(&m, .Box, 1, 0, 0, 2, 47.5, 32.5, 12.5, 1.5)
	add(&m, .Subtract, 0, 0, 1, 0, 0)
	m.volume = rounded_volume(100, 70, 30, 4) - rounded_volume(95, 65, 25, 1.5)
	for i in 0 ..< 14 {
		x, y := f32(i % 7) * 11 - 33, f32(i / 7) * 24 - 12
		radius := f32(2 + i % 3)
		at := moved(&m, x, y, 14)
		if i == 9 {
			m.edit = len(m.params) - 3
			m.shift = 0.7
		}
		add(&m, .Cylinder, 1, at, 0, 3 + i, radius, 5, 0)
		add(&m, .Subtract, 0, 0, 1, 0, 0)
		m.volume -= math.PI * f64(radius * radius) * 2.5
	}
	return m
}

spheres :: proc() -> Model {
	m := model("union of 64 spheres", 858, {21, 21, 21})
	for i in 0 ..< 64 {
		at := moved(&m, f32(i % 4) * 10 - 15, f32(i / 4 % 4) * 10 - 15, f32(i / 16) * 10 - 15)
		out := u16(0) if i == 0 else 1
		if i == 21 {
			m.edit = len(m.params)
			m.shift = -0.4
		}
		add(&m, .Sphere, out, at, 0, i + 1, 6)
		if i > 0 {
			add(&m, .Union, 0, 0, 1, 0, 0)
		}
	}
	m.volume = 64 * 4.0 / 3 * math.PI * 216 - 144 * math.PI * (24 + 10) * 4 / 12
	return m
}

plate :: proc() -> Model {
	m := model("100x100x5 plate, 256 holes", 589, {50, 50, 2.5})
	add(&m, .Box, 0, 0, 0, 1, 50, 50, 2.5, 0)
	for i in 0 ..< 256 {
		at := moved(&m, f32(i % 16) * 6 - 45, f32(i / 16) * 6 - 45, 0)
		if i == 100 {
			m.edit = len(m.params)
			m.shift = 0.3
		}
		add(&m, .Cylinder, 1, at, 0, i + 2, 2, 5, 0)
		add(&m, .Subtract, 0, 0, 1, 0, 0)
	}
	m.volume = 50000 - 256 * math.PI * 4 * 5
	return m
}

tape_of :: proc(m: ^Model) -> core.Tape {
	return {m.instrs[:], m.params[:], int(m.points), 2, m.bounds, 1}
}

run :: proc(m: ^sdf.Mesher, t: ^core.Tape, cell: f32, threads: int) -> f64 {
	start := time.tick_now()
	sdf.mesh_begin(m, t, {cell = cell, threads = threads, max_triangles = 4_000_000})
	for !sdf.mesh_step(m, 1e9) {}
	return time.duration_milliseconds(time.tick_since(start))
}

median :: proc(times: []f64) -> f64 {
	slice.sort(times)
	return times[len(times) / 2]
}

measure :: proc(m: ^Model, cell: f32, threads: int) {
	cold, warm: [RUNS]f64
	triangles, built, total, flat := 0, 0, 0, 0
	error := 0.0
	for i in 0 ..< RUNS {
		mesher := new(sdf.Mesher)
		defer free(mesher)
		sdf.mesher_init(mesher)
		defer sdf.mesher_free(mesher)
		tape := tape_of(m)
		cold[i] = run(mesher, &tape, cell, threads)
		triangles = len(mesher.result.indices) / 3
		total = mesher.stats.bricks_built
		flat = mesher.stats.bricks_flat
		error = sdf.mass_props(&mesher.result, 1).volume / m.volume - 1
		m.params[m.edit] += m.shift
		warm[i] = run(mesher, &tape, cell, threads)
		built = mesher.stats.bricks_built
		m.params[m.edit] -= m.shift
	}
	fast := slice.min(cold[:])
	middle, edited := median(cold[:]), median(warm[:])
	fmt.printfln(
		"%-28s cell %.3f threads %d  cold %7.2f ms (best %7.2f) %6.1fx old  warm edit %6.2f ms %7.1fx old  rebuilt %d of %d bricks, %d flat  %7d tris  volume %+.4f%%",
		m.name,
		cell,
		threads,
		middle,
		fast,
		m.old_ms / middle,
		edited,
		m.old_ms / edited,
		built,
		total,
		flat,
		triangles,
		error * 100,
	)
}

main :: proc() {
	models := [3]Model{enclosure(), spheres(), plate()}
	for &m in models {
		fmt.printfln("%s: old kernel %.0f ms, exact volume %.3f", m.name, m.old_ms, m.volume)
		for target in ([3]int{48, 96, 192}) {
			cell := sdf.auto_cell(m.bounds, target)
			for threads in ([2]int{1, 4}) {
				measure(&m, cell, threads)
			}
		}
	}
}
