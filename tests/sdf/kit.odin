package test_sdf

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import "z:core"

Kit :: struct {
	instrs: [dynamic]core.Instr,
	params: [dynamic]f32,
	points: u16,
	dists:  u16,
	bounds: core.Aabb,
	lip:    f32,
}

Rigid :: struct {
	rot: matrix[3, 3]f64,
	at:  [3]f64,
}

UNIT :: Rigid{matrix[3, 3]f64{1, 0, 0, 0, 1, 0, 0, 0, 1}, {}}

kit_make :: proc(half: core.Vec3) -> (k: Kit) {
	k.instrs = make([dynamic]core.Instr)
	k.params = make([dynamic]f32)
	k.points = 1
	k.bounds = {-half, half}
	k.lip = 1
	return
}

kit_free :: proc(k: ^Kit) {
	delete(k.instrs)
	delete(k.params)
}

kit_tape :: proc(k: ^Kit) -> core.Tape {
	return {k.instrs[:], k.params[:], int(k.points), int(k.dists), k.bounds, k.lip}
}

push :: proc(k: ^Kit, op: core.Tape_Op, out, a, b: u16, count: int, label: int, params: ..f32) {
	append(&k.instrs, core.Instr{op = op, material = core.Material_Id(label), node = core.Node_Id(label), out = out, a = a, b = b, count = u16(count), param = u32(len(k.params))})
	append(&k.params, ..params)
}

point :: proc(k: ^Kit, op: core.Tape_Op, a: u16, params: ..f32) -> u16 {
	out := k.points
	k.points += 1
	push(k, op, out, a, 0, 0, 0, ..params)
	return out
}

placed :: proc(k: ^Kit, r: Rigid, a: u16 = 0) -> u16 {
	inv := linalg.transpose(r.rot)
	t := inv * -r.at
	return point(
		k,
		.Point_Rigid,
		a,
		f32(inv[0, 0]),
		f32(inv[0, 1]),
		f32(inv[0, 2]),
		f32(inv[1, 0]),
		f32(inv[1, 1]),
		f32(inv[1, 2]),
		f32(inv[2, 0]),
		f32(inv[2, 1]),
		f32(inv[2, 2]),
		f32(t.x),
		f32(t.y),
		f32(t.z),
	)
}

moved :: proc(k: ^Kit, x, y, z: f64) -> u16 {
	r := UNIT
	r.at = {x, y, z}
	return placed(k, r)
}

shape :: proc(k: ^Kit, op: core.Tape_Op, at: u16, label: int, params: ..f32) -> u16 {
	return shape_n(k, op, at, 0, label, ..params)
}

shape_n :: proc(k: ^Kit, op: core.Tape_Op, at: u16, count, label: int, params: ..f32) -> u16 {
	out := k.dists
	k.dists += 1
	push(k, op, out, at, 0, count, label, ..params)
	return out
}

join :: proc(k: ^Kit, op: core.Tape_Op, a, b: u16, r: f32 = 0) -> u16 {
	push(k, op, a, a, b, 0, 0, r)
	return a
}

change :: proc(k: ^Kit, op: core.Tape_Op, a: u16, r: f32) -> u16 {
	push(k, op, a, a, 0, 0, 0, r)
	return a
}

rotation :: proc(axis: [3]f64, angle: f64) -> matrix[3, 3]f64 {
	n := linalg.normalize(axis)
	s, c := math.sin(angle), math.cos(angle)
	t := 1 - c
	return {
		t * n.x * n.x + c, t * n.x * n.y - s * n.z, t * n.x * n.z + s * n.y,
		t * n.x * n.y + s * n.z, t * n.y * n.y + c, t * n.y * n.z - s * n.x,
		t * n.x * n.z - s * n.y, t * n.y * n.z + s * n.x, t * n.z * n.z + c,
	}
}

random_rigid :: proc(spread: f64) -> Rigid {
	axis := [3]f64{rand.float64_range(-1, 1), rand.float64_range(-1, 1), rand.float64_range(-1, 1)}
	if linalg.length(axis) < 1e-3 {
		axis = {0, 0, 1}
	}
	return {rotation(axis, rand.float64_range(-3, 3)), {rand.float64_range(-spread, spread), rand.float64_range(-spread, spread), rand.float64_range(-spread, spread)}}
}

random_point :: proc(spread: f32) -> core.Vec3 {
	return {rand.float32_range(-spread, spread), rand.float32_range(-spread, spread), rand.float32_range(-spread, spread)}
}

seed :: proc(t: ^testing.T, s: u64) {
	rand.reset(s)
}

Manifold_Report :: struct {
	triangles:  int,
	open:       int,
	repeated:   int,
	degenerate: int,
	fans:       int,
}

Half_Edge :: struct {
	to:   int,
	next: int,
}

count_to :: proc(edges: []Half_Edge, to: int) -> (count, first: int) {
	first = -1
	for e, i in edges {
		if e.to == to {
			first = i if first < 0 else first
			count += 1
		}
	}
	return
}

manifold :: proc(m: ^core.Mesh) -> (r: Manifold_Report) {
	ids := make(map[core.Vec3]int, len(m.vertices))
	defer delete(ids)
	corner := make([]int, len(m.indices))
	defer delete(corner)
	for i, k in m.indices {
		p := m.vertices[i].pos + 0
		at, found := ids[p]
		if !found {
			at = len(ids)
			ids[p] = at
		}
		corner[k] = at
	}
	from := make([]int, len(ids) + 1)
	defer delete(from)
	for t := 0; t < len(corner); t += 3 {
		c := [3]int{corner[t], corner[t + 1], corner[t + 2]}
		r.triangles += 1
		if c[0] == c[1] || c[1] == c[2] || c[0] == c[2] {
			r.degenerate += 1
			continue
		}
		for v in c {
			from[v + 1] += 1
		}
	}
	for v in 0 ..< len(ids) {
		from[v + 1] += from[v]
	}
	edges := make([]Half_Edge, from[len(ids)])
	defer delete(edges)
	filled := make([]int, len(ids))
	defer delete(filled)
	for t := 0; t < len(corner); t += 3 {
		c := [3]int{corner[t], corner[t + 1], corner[t + 2]}
		if c[0] == c[1] || c[1] == c[2] || c[0] == c[2] {
			continue
		}
		for k in 0 ..< 3 {
			a := c[k]
			edges[from[a] + filled[a]] = {c[(k + 1) % 3], c[(k + 2) % 3]}
			filled[a] += 1
		}
	}
	for a in 0 ..< len(ids) {
		around := edges[from[a]:from[a + 1]]
		if len(around) == 0 {
			continue
		}
		for e, i in around {
			ahead, first := count_to(around, e.to)
			back, _ := count_to(edges[from[e.to]:from[e.to + 1]], a)
			if first != i || (a > e.to && back > 0) {
				continue
			}
			if ahead != back {
				r.open += 1
			} else if ahead != 1 {
				r.repeated += 1
			}
		}
		begin := around[len(around) - 1].to
		at, count := begin, 0
		for {
			_, i := count_to(around, at)
			count += 1
			if i < 0 || around[i].next == begin || count > len(around) {
				break
			}
			at = around[i].next
		}
		if count != len(around) {
			r.fans += 1
		}
	}
	return
}

expect_closed :: proc(t: ^testing.T, m: ^core.Mesh, what: string, loc := #caller_location) -> bool {
	r := manifold(m)
	return testing.expectf(t, r.open == 0 && r.repeated == 0 && r.degenerate == 0 && r.fans == 0, "%s: %v", what, r, loc = loc)
}
