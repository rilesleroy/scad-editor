package test_ecad

import "core:math"
import "core:math/rand"
import "core:testing"
import "z:core"
import "z:ecad"

Edge_Key :: [6]i32

snap :: proc(v: core.Vec3) -> [3]i32 {
	return {i32(math.round(v.x * 1e5)), i32(math.round(v.y * 1e5)), i32(math.round(v.z * 1e5))}
}

open_edges :: proc(m: ^core.Mesh) -> int {
	edges := make(map[Edge_Key]int, len(m.indices), context.temp_allocator)
	for i := 0; i < len(m.indices); i += 3 {
		for k in 0 ..< 3 {
			a := snap(m.vertices[m.indices[i + k]].pos)
			b := snap(m.vertices[m.indices[i + (k + 1) % 3]].pos)
			if a == b {
				continue
			}
			edges[{a.x, a.y, a.z, b.x, b.y, b.z}] += 1
			edges[{b.x, b.y, b.z, a.x, a.y, a.z}] -= 1
		}
	}
	bad := 0
	for _, n in edges {
		bad += 1 if n != 0 else 0
	}
	return bad
}

mesh_volume :: proc(m: ^core.Mesh) -> f64 {
	total := 0.0
	for i := 0; i < len(m.indices); i += 3 {
		a, b, c := m.vertices[m.indices[i]].pos, m.vertices[m.indices[i + 1]].pos, m.vertices[m.indices[i + 2]].pos
		n := [3]f64{f64(b.y) * f64(c.z) - f64(b.z) * f64(c.y), f64(b.z) * f64(c.x) - f64(b.x) * f64(c.z), f64(b.x) * f64(c.y) - f64(b.y) * f64(c.x)}
		total += (f64(a.x) * n.x + f64(a.y) * n.y + f64(a.z) * n.z) / 6
	}
	return total
}

SLIVER :: 1e-4
FACING :: 0.1

Facing :: struct {
	triangles: int,
	backwards: int,
	slivers:   int,
	worst:     f64,
	at:        core.Vec3,
	longest:   f64,
}

mesh_facing :: proc(m: ^core.Mesh) -> (f: Facing) {
	wide :: proc(v: core.Vec3) -> [3]f64 {
		return {f64(v.x), f64(v.y), f64(v.z)}
	}
	dot :: proc(a, b: [3]f64) -> f64 {
		return a.x * b.x + a.y * b.y + a.z * b.z
	}
	f.worst = 1
	for i := 0; i < len(m.indices); i += 3 {
		a, b, c := &m.vertices[m.indices[i]], &m.vertices[m.indices[i + 1]], &m.vertices[m.indices[i + 2]]
		f.triangles += 1
		u, w, e := wide(b.pos) - wide(a.pos), wide(c.pos) - wide(a.pos), wide(c.pos) - wide(b.pos)
		longest := math.sqrt(max(dot(u, u), dot(w, w), dot(e, e)))
		n := [3]f64{u.y * w.z - u.z * w.y, u.z * w.x - u.x * w.z, u.x * w.y - u.y * w.x}
		double_area := math.sqrt(dot(n, n))
		if double_area <= SLIVER * longest * longest {
			f.slivers += 1
			continue
		}
		mean := wide(a.normal) + wide(b.normal) + wide(c.normal)
		facing := dot(n, mean) / (double_area * max(math.sqrt(dot(mean, mean)), 1e-12))
		if !(facing > FACING) {
			f.backwards += 1
		}
		if facing < f.worst {
			f.worst = facing
			f.at = a.pos
			f.longest = longest
		}
	}
	return
}

check_mesh :: proc(t: ^testing.T, m: ^core.Mesh, loc := #caller_location) {
	for i in m.indices {
		testing.expect(t, int(i) < len(m.vertices), loc = loc)
	}
	unnormal := 0
	for v in m.vertices {
		l := v.normal.x * v.normal.x + v.normal.y * v.normal.y + v.normal.z * v.normal.z
		unnormal += 1 if !(l > 0.9 && l < 1.1) else 0
		testing.expect(t, v.pos.x == v.pos.x && v.pos.y == v.pos.y && v.pos.z == v.pos.z, loc = loc)
	}
	f := mesh_facing(m)
	testing.expectf(t, f.backwards == 0, "backwards: %v", f, loc = loc)
	testing.expectf(t, f.slivers * 200 <= f.triangles, "slivers: %v", f, loc = loc)
	testing.expectf(t, unnormal == 0, "%d normals are not unit", unnormal, loc = loc)
}

@(test)
substrate_is_closed :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(60, 30)
	b.radius = 2
	defer {
		delete(b.comps)
		delete(b.holes)
		delete(b.vias)
	}
	for x in ([2]f32{-26, 26}) {
		for y in ([2]f32{-11, 11}) {
			append(&b.holes, core.Hole_Out{node = 9, at = {x, y}, d = 3.2})
		}
	}
	part(&b, "J1", "header_2x5", {0, 5}, 30)
	for i in 0 ..< 60 {
		via(&b, -1, {-20 + f32(i % 20) * 2, -8 + f32(i / 20) * 2})
	}
	out := rig(&r, b)
	defer rig_end(&r)
	m := ecad.substrate_mesh(out)
	defer core.mesh_destroy(&m)
	check_mesh(t, &m)
	testing.expectf(t, open_edges(&m) == 0, "%d open edges", open_edges(&m))
	want := (60.0 * 30 - (4 - math.PI) * 4 - 4 * math.PI * 2.56 - 60 * math.PI * 0.0225 - 10 * math.PI * 0.25) * 1.6
	got := mesh_volume(&m)
	testing.expectf(t, abs(got - want) < want * 0.001, "volume %.4f want %.4f", got, want)
	testing.expect(t, abs(m.bounds.max.z - 0.8) < 1e-6 && abs(m.bounds.min.x + 30) < 1e-5)
}

@(test)
overlapping_and_edge_drills_stay_closed :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(20, 20)
	defer delete(b.holes)
	for at in ([?]core.Vec2{{0, 0}, {1, 0}, {1, 0.4}, {0, 0}, {10, 3}, {-10, -10}, {4, 10}, {4.4, 10}, {30, 0}}) {
		append(&b.holes, core.Hole_Out{node = 9, at = at, d = 2})
	}
	out := rig(&r, b)
	defer rig_end(&r)
	m := ecad.substrate_mesh(out)
	defer core.mesh_destroy(&m)
	testing.expectf(t, open_edges(&m) == 0, "%d open edges", open_edges(&m))
	v := mesh_volume(&m)
	testing.expectf(t, v > 0.94 * 640 && v < 0.99 * 640, "%f", v)
}

@(test)
zone_matches_distance_field :: proc(t: ^testing.T) {
	for seed in 1 ..= 12 {
		state := rand.create(u64(seed))
		context.random_generator = rand.default_random_generator(&state)
		r: Rig
		b := board_new(40, 40)
		b.radius = 3
		defer {
			delete(b.comps)
			delete(b.nets)
			delete(b.traces)
			delete(b.vias)
			delete(b.zones)
		}
		part(&b, "U1", "qfn32", {6, 6}, f32(seed) * 15)
		part(&b, "J1", "header4", {-8, -8}, 90)
		g := net(&b, "GND", "U1.33", "J1.1")
		s := net(&b, "SIG", "U1.1", "J1.2")
		at := core.Vec2{}
		for _ in 0 ..< 120 {
			next := core.Vec2{rand.float32_range(-19, 19), rand.float32_range(-19, 19)}
			mid := core.Vec2{at.x, next.y}
			trace(&b, s if rand.float32() < 0.8 else g, 0.25, 0, at, at + (next - at) * 0.2, {at.x + (next - at).x * 0.2, mid.y * 0.3})
			via(&b, s if rand.float32() < 0.5 else g, next)
			at = next
		}
		if seed % 2 == 0 {
			zone(&b, g, 0, 0.2)
		} else {
			zone(&b, g, 0, 0.2, {-25, -10}, {10, -15}, {15, 12}, {0, 2}, {-12, 18})
		}
		out := rig(&r, b)
		outline := ecad.outline_loops(out)
		region := ecad.zone_region(out, 0, outline, true)
		broken := 0
		for i in 0 ..< len(region.points) {
			broken += 1 if (region.next[i] < 0) != (region.prev[i] < 0) else 0
		}
		testing.expectf(t, broken == 0, "seed %d: %d loose ends", seed, broken)
		area := 0.0
		for tri in region.tris {
			p, q, w := region.points[tri[0]], region.points[tri[1]], region.points[tri[2]]
			a := (q.x - p.x) * (w.y - p.y) - (q.y - p.y) * (w.x - p.x)
			testing.expectf(t, a > -1e-6, "seed %d: triangle area %g", seed, a)
			area += a / 2
		}
		loops := 0.0
		for i in 0 ..< len(region.points) {
			if j := region.next[i]; j >= 0 {
				p, q := region.points[i], region.points[j]
				loops += (p.x * q.y - p.y * q.x) / 2
			}
		}
		testing.expectf(t, abs(area - loops) < 1e-4 * max(loops, 1), "seed %d: triangles cover %f, loops enclose %f", seed, area, loops)
		wrong := 0
		for _ in 0 ..< 1500 {
			p := core.Vec2{rand.float32_range(-20, 20), rand.float32_range(-20, 20)}
			d := max(f32)
			for &tr in out.traces {
				if tr.net != g {
					for k in 1 ..< len(tr.path) {
						d = min(d, ecad.shape_point(ecad.shape_segment(tr.path[k - 1], tr.path[k], tr.width / 2), p) - 0.2)
					}
				}
			}
			for &pad in out.pads {
				if pad.net != g {
					d = min(d, ecad.shape_point(ecad.shape_pad(&pad), p) - 0.2)
				} else if pad.drill > 0 {
					d = min(d, ecad.shape_point(ecad.shape_disc(pad.at, pad.drill / 2), p))
				}
			}
			for v in out.vias {
				d = min(d, ecad.shape_point(ecad.shape_disc(v.at, v.d / 2), p) - 0.2) if v.net != g else min(d, ecad.shape_point(ecad.shape_disc(v.at, 0.15), p))
			}
			d = min(d, -ecad.shape_point({u = {1, 0}, h = {17, 17}, r = 3}, p) - 0.3)
			if len(out.zones[0].points) > 0 {
				edge := max(f32)
				loop := out.zones[0].points
				for k in 0 ..< len(loop) {
					edge = min(edge, ecad.shape_point(ecad.shape_segment(loop[k], loop[(k + 1) % len(loop)], 0), p))
				}
				d = min(d, edge if ecad.point_in_loop(p, loop) else -edge)
			}
			if abs(d) < 0.045 {
				continue
			}
			covered := false
			for tri in region.tris {
				q: [3]core.Vec2
				for k in 0 ..< 3 {
					q[k] = {f32(region.points[tri[k]].x), f32(region.points[tri[k]].y)}
				}
				c0 := (q[1].x - q[0].x) * (p.y - q[0].y) - (q[1].y - q[0].y) * (p.x - q[0].x)
				c1 := (q[2].x - q[1].x) * (p.y - q[1].y) - (q[2].y - q[1].y) * (p.x - q[1].x)
				c2 := (q[0].x - q[2].x) * (p.y - q[2].y) - (q[0].y - q[2].y) * (p.x - q[2].x)
				if c0 >= 0 && c1 >= 0 && c2 >= 0 {
					covered = true
					break
				}
			}
			wrong += 1 if covered != (d > 0) else 0
		}
		testing.expectf(t, wrong == 0, "seed %d: %d of 1500 samples disagree", seed, wrong)
		rig_end(&r)
	}
}

@(test)
board_mesh_layers_and_highlight :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(40, 30)
	defer {
		delete(b.comps)
		delete(b.nets)
		delete(b.traces)
		delete(b.vias)
		delete(b.zones)
	}
	part(&b, "R1", "0402", {-5, 0})
	part(&b, "D1", "led_0603", {5, 0}, 45, .Bottom)
	part(&b, "J1", "header4", {0, 8})
	v := net(&b, "V33", "R1.1", "J1.1")
	g := net(&b, "GND", "R1.2", "D1.1", "J1.2")
	trace(&b, v, 0.3, 0, {-5.51, 0}, {-5.51, 8}, {-3.81, 8})
	trace(&b, g, 0.3, 1, {5, 0}, {5, 5}, {-1.27, 8})
	via(&b, g, {2, 2})
	zone(&b, g, 1, 0.25)
	out := rig(&r, b)
	defer rig_end(&r)
	m := ecad.board_mesh(out, -1)
	defer core.mesh_destroy(&m)
	check_mesh(t, &m)
	lit := core.find_material(core.MATERIALS[:], "led") or_else 0
	silk := core.find_material(core.MATERIALS[:], "silk") or_else 0
	gold := core.find_material(core.MATERIALS[:], "gold") or_else 0
	counts: [3]int
	raised := 0
	for x in m.vertices {
		counts[0] += 1 if x.material == u32(lit) else 0
		counts[1] += 1 if x.material == u32(silk) else 0
		counts[2] += 1 if x.material == u32(gold) else 0
		raised += 1 if x.material == u32(out.mask_copper) else 0
	}
	testing.expectf(t, counts[0] == 0 && counts[1] > 50 && counts[2] > 100 && raised > 40, "%v %d", counts, raised)
	h := ecad.board_mesh(out, v)
	defer core.mesh_destroy(&h)
	testing.expect(t, len(h.vertices) == len(m.vertices))
	glow_nodes := 0
	for x in h.vertices {
		if x.material == u32(lit) {
			glow_nodes += 1
			testing.expect(t, x.node == 2000 || x.node == 100 || x.node == 102)
		}
	}
	testing.expect(t, glow_nodes > 40)
	testing.expect(t, m.bounds.max.z > 0.8 && m.bounds.max.z < 0.9 && m.bounds.min.z < -0.8)
}

@(test)
custom_outline_is_traced :: proc(t: ^testing.T) {
	instrs := [?]core.Instr{{op = .Rect2, out = 0, a = 0, param = 0}, {op = .Circle2, out = 1, a = 0, param = 3}, {op = .Subtract, out = 2, a = 0, b = 1, param = 4}}
	params := [?]f32{20, 10, 0, 4, 0}
	b := board_new(40, 20)
	b.custom_outline = true
	b.outline = {instrs = instrs[:], params = params[:], point_regs = 1, dist_regs = 3, bounds = {{-20, -10, -0.8}, {20, 10, 0.8}}, lipschitz = 1}
	loops := ecad.outline_loops(&b)
	testing.expectf(t, len(loops) == 2, "%d loops", len(loops))
	area := f32(0)
	for l in loops {
		area += ecad.loop_area(l)
	}
	want := f32(800 - math.PI * 16)
	testing.expectf(t, abs(area - want) < 1, "%f want %f", area, want)
	m := ecad.substrate_mesh(&b)
	defer core.mesh_destroy(&m)
	testing.expect(t, open_edges(&m) == 0)
	testing.expectf(t, abs(m.bounds.max.x - 20) < 0.02 && abs(m.bounds.max.y - 10) < 0.02, "%v", m.bounds)
	free_all(context.temp_allocator)
}

@(test)
pieces_rebuild_the_board :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(40, 30)
	b.layers = 4
	defer drop_board(&b)
	part(&b, "R1", "0402", {-5, 0})
	part(&b, "D1", "led_0603", {5, 0}, 45, .Bottom)
	part(&b, "J1", "header4", {0, 8})
	v := net(&b, "V33", "R1.1", "J1.1")
	g := net(&b, "GND", "R1.2", "D1.1", "J1.2")
	trace(&b, v, 0.3, 0, {-5.51, 0}, {-5.51, 8}, {-3.81, 8})
	trace(&b, v, 0.3, 2, {-3.81, 8}, {-10, 0})
	trace(&b, g, 0.3, 3, {5, 0}, {5, 5}, {-1.27, 8})
	via(&b, g, {2, 2})
	zone(&b, g, 1, 0.25)
	out := rig(&r, b)
	defer rig_end(&r)
	whole := ecad.board_mesh(out, v)
	defer core.mesh_destroy(&whole)
	total := 0
	for piece in ecad.Board_Piece {
		for layer in -1 ..= 5 {
			m := ecad.piece_mesh(out, piece, layer, v)
			defer core.mesh_destroy(&m)
			check_mesh(t, &m)
			exists := piece == .Substrate || piece == .Copper && layer >= 0 && layer < 4 || piece == .Silk && (layer == 0 || layer == 1)
			testing.expectf(t, (len(m.indices) > 0) == exists, "%v %d has %d indices", piece, layer, len(m.indices))
			if piece == .Copper && exists {
				z := 0.8 - 1.6 * f32(layer) / 3
				testing.expectf(t, m.bounds.min.z > z - 0.06 && m.bounds.max.z < z + 0.06, "layer %d at %v", layer, m.bounds)
			}
			if piece == .Substrate && layer == 0 || piece == .Copper && (layer == 0 || layer == 3) || piece == .Silk && exists {
				total += len(m.indices)
			}
		}
	}
	testing.expectf(t, total == len(whole.indices), "pieces %d whole %d", total, len(whole.indices))
}

@(test)
every_footprint_mesh_faces_outward :: proc(t: ^testing.T) {
	names := ecad.footprint_names()
	total: Facing
	for name in names {
		for angle in ([?]f32{0, 37}) {
			r: Rig
			b := board_new(120, 120)
			part(&b, "U1", name, {3, -2}, angle)
			part(&b, "U2", name, {-1, 4}, angle + 90, .Bottom)
			g := net(&b, "GND")
			trace(&b, g, 0.25, 0, {-50, -50}, {-30, -50}, {-20, -40}, {-20, 40})
			via(&b, g, {-20, 40})
			zone(&b, g, 0, 0.2)
			out := rig(&r, b)
			m := ecad.board_mesh(out, -1)
			f := mesh_facing(&m)
			total.triangles += f.triangles
			total.slivers += f.slivers
			testing.expectf(t, f.backwards == 0, "%s at %v: %v", name, angle, f)
			testing.expectf(t, f.slivers * 200 <= f.triangles, "%s at %v: %v", name, angle, f)
			core.mesh_destroy(&m)
			rig_end(&r)
			drop_board(&b)
		}
	}
	testing.expectf(t, total.triangles > 100_000 && total.slivers == 0, "%v", total)
}
