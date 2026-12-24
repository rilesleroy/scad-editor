package test_ecad

import "core:math"
import "core:testing"
import "core:time"
import "z:core"
import "z:ecad"

drop_board :: proc(b: ^core.Board_Out) {
	delete(b.comps)
	delete(b.nets)
	delete(b.traces)
	delete(b.vias)
	delete(b.zones)
	delete(b.holes)
	delete(b.sources)
}

run_drc :: proc(b: core.Board_Out) -> []ecad.Violation {
	r: Rig
	out := rig(&r, b)
	list := ecad.drc(out)
	defer rig_end(&r)
	return list
}

drop_list :: proc(list: []ecad.Violation) {
	for v in list {
		delete(v.message)
	}
	delete(list)
}

expect_rule :: proc(t: ^testing.T, b: core.Board_Out, rule: string, want: int, loc := #caller_location) {
	list := run_drc(b)
	defer drop_list(list)
	got := count_rule(list, rule)
	testing.expectf(t, got == want, "%s: %d, want %d; all: %v", rule, got, want, list, loc = loc)
}

expect_clean :: proc(t: ^testing.T, b: core.Board_Out, loc := #caller_location) {
	list := run_drc(b)
	defer drop_list(list)
	testing.expectf(t, len(list) == 0, "unexpected: %v", list, loc = loc)
}

@(test)
drc_clearance_and_short :: proc(t: ^testing.T) {
	for gap in ([?]f32{0.16, 0.1501, 0.14, 0.05, -0.1}) {
		b := board_new(30, 30)
		defer drop_board(&b)
		x := net(&b, "A")
		y := net(&b, "B")
		trace(&b, x, 0.2, 0, {-5, 0}, {5, 0})
		trace(&b, y, 0.2, 0, {-5, 0.2 + gap}, {5, 0.2 + gap})
		if gap > 0.15 {
			expect_clean(t, b)
		} else {
			expect_rule(t, b, "clearance" if gap > 0 else "short", 1)
		}
	}
	b := board_new(30, 30)
	defer drop_board(&b)
	x := net(&b, "A")
	y := net(&b, "B")
	trace(&b, x, 0.2, 0, {-5, 0}, {5, 0})
	trace(&b, y, 0.2, 1, {0, -5}, {0, 5})
	expect_clean(t, b)
	via(&b, y, {3, 0.5})
	expect_rule(t, b, "short", 0)
	expect_rule(t, b, "clearance", 1)
	via(&b, y, {-3, 0.1})
	expect_rule(t, b, "short", 1)
}

@(test)
drc_pads :: proc(t: ^testing.T) {
	b := board_new(30, 30)
	defer drop_board(&b)
	part(&b, "R1", "0402", {0, 0}, 90)
	part(&b, "R2", "0402", {0, 5}, 90)
	x := net(&b, "A", "R1.2", "R2.1")
	y := net(&b, "B", "R1.1")
	trace(&b, x, 0.2, 0, {0, 0.51}, {0, 4.49})
	expect_clean(t, b)
	trace(&b, y, 0.2, 0, {0, -0.51}, {0.6, -0.51}, {0.6, 2})
	expect_clean(t, b)
	trace(&b, y, 0.2, 0, {0.6, 2}, {0.3, 2})
	expect_rule(t, b, "clearance", 1)
	trace(&b, y, 0.2, 0, {-3, 4.49}, {0, 4.49})
	expect_rule(t, b, "short", 2)
}

@(test)
drc_width_ring_drill :: proc(t: ^testing.T) {
	b := board_new(30, 30)
	defer drop_board(&b)
	x := net(&b, "A")
	trace(&b, x, 0.1, 0, {-5, 0}, {5, 0})
	via(&b, x, {0, 5}, 0.45, 0.3)
	expect_clean(t, b)
	trace(&b, x, 0.08, 0, {-5, 2}, {5, 2})
	expect_rule(t, b, "width", 1)
	via(&b, x, {5, 5}, 0.4, 0.3)
	expect_rule(t, b, "annular", 1)
	via(&b, x, {-5, 5}, 0.4, 0.1)
	expect_rule(t, b, "drill", 1)
	expect_rule(t, b, "drill_spacing", 0)
	via(&b, x, {0.45, 5})
	expect_rule(t, b, "drill_spacing", 1)
	via(&b, x, {0, 5})
	expect_rule(t, b, "drill_spacing", 3)
}

@(test)
drc_edge_and_holes :: proc(t: ^testing.T) {
	b := board_new(30, 30)
	b.radius = 5
	defer drop_board(&b)
	x := net(&b, "A")
	trace(&b, x, 0.2, 0, {-14.6, 0}, {-14.6, 5})
	expect_clean(t, b)
	trace(&b, x, 0.2, 0, {-14.75, -3}, {-14.75, -5})
	expect_rule(t, b, "edge", 1)
	trace(&b, x, 0.2, 0, {13.4, 13.4}, {12, 12})
	expect_rule(t, b, "edge", 2)
	trace(&b, x, 0.2, 0, {0, 0}, {0, 20})
	expect_rule(t, b, "edge", 3)
	append(&b.holes, core.Hole_Out{node = 7, at = {8, 0}, d = 3})
	expect_rule(t, b, "hole", 0)
	trace(&b, x, 0.2, 1, {6.35, -5}, {6.35, 5})
	expect_rule(t, b, "hole", 1)
}

@(test)
drc_courtyards :: proc(t: ^testing.T) {
	b := board_new(40, 40)
	defer drop_board(&b)
	part(&b, "R1", "0603", {0, 0})
	part(&b, "R2", "0603", {0, 1.5})
	part(&b, "R3", "0603", {0, 0}, 0, .Bottom)
	expect_rule(t, b, "courtyard", 0)
	part(&b, "R4", "0603", {0, -1.3})
	expect_rule(t, b, "courtyard", 1)
	c := board_new(40, 40)
	defer drop_board(&c)
	part(&c, "R1", "2512", {0, 0}, 45)
	part(&c, "R2", "0402", {2.6, -2.6}, 45)
	expect_rule(t, c, "courtyard", 0)
	part(&c, "R3", "0402", {2, 2}, 45)
	expect_rule(t, c, "courtyard", 1)
}

@(test)
connectivity_through_layers :: proc(t: ^testing.T) {
	b := board_new(40, 40)
	defer drop_board(&b)
	part(&b, "R1", "0402", {-10, 0})
	part(&b, "R2", "0402", {10, 0})
	x := net(&b, "A", "R1.2", "R2.1")
	expect_rule(t, b, "unconnected", 1)
	trace(&b, x, 0.2, 0, {-9.49, 0}, {-5, 0})
	trace(&b, x, 0.2, 1, {-5, 0}, {5, 0})
	trace(&b, x, 0.2, 0, {5, 0}, {9.49, 0})
	expect_rule(t, b, "unconnected", 1)
	via(&b, x, {-5, 0})
	expect_rule(t, b, "unconnected", 1)
	via(&b, x, {5, 0})
	expect_clean(t, b)
}

@(test)
connectivity_through_zones :: proc(t: ^testing.T) {
	b := board_new(40, 40)
	defer drop_board(&b)
	part(&b, "R1", "0402", {-10, 0})
	part(&b, "R2", "0402", {10, 0})
	g := net(&b, "GND", "R1.1", "R2.1")
	s := net(&b, "SIG", "R1.2")
	zone(&b, g, 0, 0.25)
	expect_clean(t, b)
	trace(&b, s, 0.2, 0, {0, -19.5}, {0, 0}, {0, 19.5})
	expect_rule(t, b, "unconnected", 1)
	zone(&b, g, 1, 0.25)
	expect_rule(t, b, "unconnected", 1)
	via(&b, g, {-10.51, 3})
	expect_rule(t, b, "unconnected", 1)
	via(&b, g, {12, 3})
	expect_rule(t, b, "unconnected", 0)
	b.zones[0].clearance = 0.1
	expect_rule(t, b, "zone_clearance", 1)
}

@(test)
nested_zones_do_not_short :: proc(t: ^testing.T) {
	b := board_new(40, 40)
	defer drop_board(&b)
	part(&b, "R1", "0402", {0, 0})
	part(&b, "R2", "0402", {15, 0})
	part(&b, "R3", "0402", {-15, 0})
	g := net(&b, "GND", "R2.1", "R3.1")
	v := net(&b, "V33", "R1.1")
	zone(&b, g, 0, 0.25)
	zone(&b, v, 0, 0.25, {-4, -4}, {4, -4}, {4, 4}, {-4, 4})
	expect_clean(t, b)
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	outline := ecad.outline_loops(out)
	areas: [2]f64
	for zi in 0 ..< 2 {
		region := ecad.zone_region(out, zi, outline, true)
		for tri in region.tris {
			p, q, w := region.points[tri[0]], region.points[tri[1]], region.points[tri[2]]
			areas[zi] += ((q.x - p.x) * (w.y - p.y) - (q.y - p.y) * (w.x - p.x)) / 2
		}
	}
	testing.expectf(t, areas[1] > 60 && areas[1] <= 64.01, "%v", areas)
	testing.expectf(t, areas[0] < 39.4 * 39.4 - 8.49 * 8.49 + 0.1 && areas[0] > 1460, "%v", areas)
}

@(test)
ratsnest_is_a_minimum_tree :: proc(t: ^testing.T) {
	b := board_new(60, 60)
	defer drop_board(&b)
	names := [?]string{"R1", "R2", "R3", "R4", "R5"}
	for n, i in names {
		part(&b, n, "0402", {f32(i) * 6 - 12, 0})
	}
	net(&b, "A", "R3.1", "R1.1", "R5.1", "R2.1", "R4.1")
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	lines := ecad.ratsnest(out)
	defer delete(lines)
	total := f32(0)
	for l in lines {
		d := l[1] - l[0]
		total += math.sqrt(d.x * d.x + d.y * d.y)
	}
	testing.expectf(t, len(lines) == 4 && abs(total - 24) < 1e-3, "%v", lines)
}

run_erc :: proc(b: core.Board_Out) -> []ecad.Violation {
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	return ecad.erc(out)
}

@(test)
erc_rules :: proc(t: ^testing.T) {
	good := board_new(40, 40)
	defer drop_board(&good)
	part(&good, "J1", "usbc", {0, -10})
	part(&good, "U1", "soic8", {0, 5})
	part(&good, "R1", "0402", {10, 0}, value = "330", type = "r")
	part(&good, "D1", "led_0603", {10, 5}, value = "red")
	net(&good, "VBUS", "J1.VBUS", "U1.8")
	net(&good, "GND", "J1.GND", "U1.4", "D1.K")
	net(&good, "OUT", "U1.1", "R1.1")
	net(&good, "LED", "R1.2", "D1.A")
	source(&good, "V1", "VBUS", "GND", 5)
	list := run_erc(good)
	testing.expectf(t, len(list) == 0, "%v", list)
	drop_list(list)

	bad := board_new(40, 40)
	defer drop_board(&bad)
	part(&bad, "U1", "soic8", {0, 5})
	part(&bad, "U2", "soic8", {0, 15})
	part(&bad, "R1", "0402", {10, 0}, type = "r")
	part(&bad, "R2", "0402", {14, 0}, type = "r", value = "10k")
	part(&bad, "D1", "led_0603", {10, 5})
	net(&bad, "SIG", "U1.1", "R1.1")
	net(&bad, "V5", "D1.A", "R2.1")
	net(&bad, "RET", "D1.K", "R1.2")
	net(&bad, "ALONE", "U1.2")
	source(&bad, "V1", "V5", "V5", 5)
	source(&bad, "V2", "V5", "RET", 5)
	source(&bad, "V3", "V5", "RET", 3)
	worse := run_erc(bad)
	defer drop_list(worse)
	testing.expect(t, count_rule(worse, "single_pin") == 1)
	testing.expect(t, count_rule(worse, "missing_supply") == 1)
	testing.expectf(t, count_rule(worse, "missing_ground") == 2, "%v", worse)
	testing.expect(t, count_rule(worse, "floating_pin") == 2)
	testing.expect(t, count_rule(worse, "missing_value") == 1)
	testing.expectf(t, count_rule(worse, "shorted_source") == 2, "%v", worse)
	testing.expect(t, count_rule(worse, "led_resistor") == 0)

	led := board_new(40, 40)
	defer drop_board(&led)
	part(&led, "D1", "led_0603", {10, 5})
	net(&led, "V5", "D1.A")
	net(&led, "GND", "D1.K")
	source(&led, "V1", "V5", "GND", 5)
	direct := run_erc(led)
	defer drop_list(direct)
	testing.expect(t, count_rule(direct, "led_resistor") == 1)
}

@(test)
hostile_boards_survive :: proc(t: ^testing.T) {
	nan := math.nan_f32()
	inf := math.inf_f32(1)
	for k in 0 ..< 6 {
		b := board_new(30, 30)
		defer drop_board(&b)
		switch k {
		case 0:
			b.size = {0, 0}
			b.thick = 0
			b.layers = 0
		case 1:
			b.size = {nan, inf}
			b.radius = nan
			b.thick = nan
			b.clearance = nan
		case 2:
			b.radius = 1e9
			b.layers = 1000
		case 3:
			b.layers = 1
			b.clearance = -5
		}
		part(&b, "U1", "qfn32", {nan, 0}, nan)
		part(&b, "U2", "bga256", {1e30, inf}, inf)
		part(&b, "R1", "0402", {0, 0}, 1e12)
		part(&b, "R1", "header1000", {0, 0})
		part(&b, "", "0402", {1, 1})
		x := net(&b, "A", "R1.1", "R1.2", "U1.1", "U2.A1")
		net(&b, "")
		trace(&b, x, nan, 0, {0, 0}, {1, 1})
		trace(&b, x, 0.2, 77, {0, 0}, {1, 1})
		trace(&b, x, 0.2, -4, {0, 0}, {1, 1})
		trace(&b, 99, 0.2, 0, {0, nan}, {inf, 1}, {2, 2}, {2, 2})
		trace(&b, x, 1e20, 0, {0, 0}, {0, 0})
		trace(&b, x, 0.2, 0)
		trace(&b, x, 0.2, 0, {3, 3})
		trace(&b, x, 50, 0, {3, 3}, {3, 3})
		via(&b, x, {nan, 1})
		via(&b, x, {5, 5}, 0, 0)
		via(&b, -7, {5, 5}, 0.3, 0.9)
		via(&b, x, {6, 5}, 0.3, 0)
		append(&b.holes, core.Hole_Out{at = {0, 0}, d = 0}, core.Hole_Out{at = {inf, 0}, d = 1}, core.Hole_Out{at = {0, 0}, d = 500})
		if k == 5 {
			pop(&b.holes)
		}
		zone(&b, x, 0, nan)
		zone(&b, 1, 0, 0.2, {0, 0}, {10, 10}, {10, 0}, {0, 10})
		zone(&b, 44, 1, 1e9, {nan, 0}, {10, 10}, {10, 0})
		zone(&b, x, 1, 0.2, {0, 0}, {0, 0}, {0, 0})
		zone(&b, 1, 1, 0.2, {0, 0}, {5, 0}, {10, 0})
		source(&b, "V", "A", "nothing", f64(nan))
		r: Rig
		out := rig(&r, b)
		m := ecad.board_mesh(out, x)
		for v in m.vertices {
			testing.expect(t, v.pos.x == v.pos.x && v.pos.y == v.pos.y && v.pos.z == v.pos.z)
		}
		core.mesh_destroy(&m)
		drop_list(ecad.drc(out))
		drop_list(ecad.erc(out))
		delete(ecad.ratsnest(out))
		for layer in ([?]string{"F.Cu", "B.Cu", "F.Mask", "B.Silk", "Edge.Cuts", "In1.Cu", "nonsense", ""}) {
			delete(ecad.gerber(out, layer))
		}
		delete(ecad.drill(out))
		delete(ecad.bom_csv(&r.scene))
		s := ecad.simulate_dc(out)
		testing.expect(t, !s.ok && s.error != "")
		free_sim(&s)
		rig_end(&r)
	}
}

@(test)
ten_thousand_traces :: proc(t: ^testing.T) {
	for stacked in ([2]bool{false, true}) {
		b := board_new(200, 200)
		defer drop_board(&b)
		names := [?]int{net(&b, "A"), net(&b, "B")}
		for i in 0 ..< 10_000 {
			if stacked {
				trace(&b, names[i & 1], 0.2, 0, {-50, 0}, {50, 1})
			} else {
				x, y := f32(i % 100) * 1.9 - 95, f32(i / 100) * 1.9 - 95
				trace(&b, names[i & 1], 0.2, 0, {x, y}, {x + 1.2, y + 0.7})
			}
		}
		zone(&b, names[0], 0, 0.25)
		r: Rig
		out := rig(&r, b)
		start := time.tick_now()
		list := ecad.drc(out)
		if !stacked {
			m := ecad.board_mesh(out, -1)
			testing.expect(t, len(m.indices) > 100_000)
			core.mesh_destroy(&m)
			testing.expectf(t, len(list) == 0, "%d", len(list))
		} else {
			testing.expect(t, len(list) <= ecad.MAX_VIOLATIONS + 1 && len(list) > 0)
		}
		testing.expectf(t, time.tick_since(start) < 60 * time.Second, "too slow: %v", time.tick_since(start))
		drop_list(list)
		rig_end(&r)
	}
}

@(test)
damaged_pad_ranges_survive :: proc(t: ^testing.T) {
	b := export_board()
	defer drop_board(&b)
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	whole := ecad.piece_mesh(out, .Silk, 0, -1)
	defer core.mesh_destroy(&whole)
	victim := &out.comps[0]
	first, count := victim.first_pad, victim.pad_count
	total := len(out.pads)
	for range in ([?][2]int{{total - 1, -1}, {-1, 2}, {total, 1}, {total + 5, 0}, {0, total + 1}, {1, max(int)}, {max(int), max(int)}, {min(int), min(int)}, {min(int), 1}, {max(int), 1}}) {
		victim.first_pad, victim.pad_count = range[0], range[1]
		m := ecad.board_mesh(out, 0)
		testing.expect(t, len(m.indices) > 0)
		core.mesh_destroy(&m)
		silk := ecad.piece_mesh(out, .Silk, 0, -1)
		testing.expectf(t, len(silk.indices) > 0 && len(silk.indices) < len(whole.indices), "%v gives %d of %d", range, len(silk.indices), len(whole.indices))
		core.mesh_destroy(&silk)
		drop_list(ecad.drc(out))
		drop_list(ecad.erc(out))
		delete(ecad.ratsnest(out))
		for layer in ([?]string{"F.Cu", "F.Mask", "F.Paste", "F.Silk", "B.Silk"}) {
			delete(ecad.gerber(out, layer))
		}
		delete(ecad.drill(out))
		delete(ecad.bom_csv(&r.scene))
		dc := ecad.simulate_dc(out)
		free_sim(&dc)
	}
	victim.first_pad, victim.pad_count = first, count
}
