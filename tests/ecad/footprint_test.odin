package test_ecad

import "core:math"
import "core:strings"
import "core:testing"
import "z:core"
import "z:ecad"
import "z:sdf"

EXTRA_NAMES := [?]string {
	"QFN-32", "qfn32", "QFN_16", "qfn-32-1ep_5x5mm_p0.5mm_ep3.1x3.1mm", "qfn56", "qfn64", "SOIC-8", "so16", "soic28", "TSSOP-20", "tssop8", "msop10",
	"lqfp32", "LQFP-64", "lqfp100", "lqfp144", "tqfp44", "bga100", "bga48", "BGA-256", "bga17", "USB-C", "usb_c", "jst_ph 3", "JST-SH-6", "jst_ph5", "jst_sh2",
	"header_1x06", "header 2x5", "header_2x10", "pin_header_1x4", "screw terminal 3", "R_0402_1005Metric", "c0603", "LED-0603", "led 5mm", "electrolytic_8x10", "electrolytic4", "inductor_6",
	"ESP32-WROOM", "Motor Driver", "tactile switch", "DC Barrel", "SOT-23-5", "sot_223", "SOD-123", "Crystal 3225",
}

rotated_bounds :: proc(p: core.Pad) -> (lo, hi: core.Vec2) {
	c, s := abs(math.cos(p.rot)), abs(math.sin(p.rot))
	e := core.Vec2{p.size.x * c + p.size.y * s, p.size.x * s + p.size.y * c} / 2
	return p.at - e, p.at + e
}

@(test)
every_footprint_is_sane :: proc(t: ^testing.T) {
	names := make([dynamic]string)
	defer delete(names)
	append(&names, ..ecad.footprint_names())
	append(&names, ..EXTRA_NAMES[:])
	for name in names {
		r: Rig
		b := board_new(100, 100)
		part(&b, "X1", name, {3, -2}, 0)
		defer delete(b.comps)
		out := rig(&r, b)
		defer rig_end(&r)
		for d in r.scene.diags {
			testing.expectf(t, false, "%s: %s", name, d.message)
		}
		if len(r.scene.diags) > 0 {
			continue
		}
		c := out.comps[0]
		testing.expectf(t, c.pad_count >= 2, "%s has %d pads", name, c.pad_count)
		testing.expect(t, len(r.scene.parts) == 1)
		for a, i in out.pads {
			testing.expectf(t, a.size.x > 0.1 && a.size.y > 0.1, "%s pad %s size", name, a.name)
			alo, ahi := rotated_bounds(a)
			testing.expectf(t, alo.x >= c.court[0].x && alo.y >= c.court[0].y && ahi.x <= c.court[1].x && ahi.y <= c.court[1].y, "%s pad %s leaves the courtyard", name, a.name)
			if a.through {
				testing.expectf(t, a.drill > 0 && a.drill <= min(a.size.x, a.size.y), "%s pad %s drill", name, a.name)
			}
			for e in out.pads[i + 1:] {
				elo, ehi := rotated_bounds(e)
				gap := max(alo.x - ehi.x, elo.x - ahi.x, alo.y - ehi.y, elo.y - ahi.y)
				testing.expectf(t, gap > 0.09, "%s pads %s and %s are %.3f apart", name, a.name, e.name, gap)
			}
		}
		tape := &r.scene.parts[0].tape
		testing.expectf(t, len(tape.instrs) > 0 && len(tape.instrs) < 120, "%s tape has %d instructions", name, len(tape.instrs))
		box := tape.bounds
		size := box.max - box.min
		inside, material_seen := 0, false
		leaks := 0
		far: core.Vec3
		for i in 0 ..< 900 {
			u := core.Vec3{f32(i * 7919 % 4001) / 4000, f32(i * 6007 % 3989) / 3988, f32(i * 5003 % 3967) / 3966}
			p := box.min + size * u
			d, m, _ := sdf.eval_label(tape, p)
			testing.expectf(t, d == d, "%s NaN distance", name)
			if d < 0 {
				inside += 1
				material_seen ||= m != 0
			}
			q := p
			axis := i % 3
			q[axis] = box.min[axis] - 0.002 if i % 2 == 0 else box.max[axis] + 0.002
			if sdf.eval(tape, q) < -0.001 {
				leaks += 1
				far = q
			}
		}
		testing.expectf(t, leaks == 0, "%s leaves its bounds %d times, near %v", name, leaks, far)
		testing.expectf(t, inside > 10 && material_seen, "%s is hollow (%d)", name, inside)
		testing.expectf(t, c.bounds.min.z < 0.8 + 0.06 && c.bounds.max.z > 0.9, "%s seat", name)
	}
}

@(test)
pin_counts :: proc(t: ^testing.T) {
	Case :: struct {
		name:  string,
		pads:  int,
	}
	for c in ([?]Case{{"0402", 2}, {"sot23", 3}, {"sot23-5", 5}, {"sot23-6", 6}, {"sot223", 4}, {"soic8", 8}, {"tssop20", 20}, {"qfn32", 33}, {"qfn-40", 41}, {"motor_driver", 41}, {"lqfp48", 48}, {"bga64", 64}, {"bga17", 17}, {"usbc", 18}, {"jst_ph3", 3}, {"jst_sh4", 6}, {"header6", 6}, {"header_2x5", 10}, {"screw_terminal3", 3}, {"module", 39}}) {
		s, err := ecad.make_spec(c.name, 0, "", 0)
		testing.expectf(t, err.code == "", "%s", err.message)
		pads := make([dynamic]core.Pad, context.temp_allocator)
		{
			context.allocator = context.temp_allocator
			ecad.make_pads(&s, &pads)
		}
		testing.expectf(t, len(pads) == c.pads, "%s has %d pads, want %d", c.name, len(pads), c.pads)
	}
	free_all(context.temp_allocator)
}

@(test)
pin_argument_sets_count :: proc(t: ^testing.T) {
	s, err := ecad.make_spec("header", 7, "", 0)
	testing.expect(t, err.code == "" && s.pins == 7)
	s, err = ecad.make_spec("qfn", 24, "", 0)
	testing.expect(t, err.code == "" && s.pins == 24)
	_, err = ecad.make_spec("qfn31", 0, "", 0)
	testing.expect(t, err.code == "pin_count")
	_, err = ecad.make_spec("header999999999999", 0, "", 0)
	testing.expect(t, err.code == "pin_count")
}

@(test)
unknown_footprint_suggests :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(50, 50)
	defer delete(b.comps)
	part(&b, "U1", "qnf32")
	part(&b, "U2", "sotic8")
	part(&b, "U3", "")
	out := rig(&r, b)
	defer rig_end(&r)
	testing.expect(t, len(r.scene.diags) == 3)
	testing.expectf(t, strings.contains(r.scene.diags[0].message, "qfn32"), "%s", r.scene.diags[0].message)
	testing.expectf(t, strings.contains(r.scene.diags[1].message, "soic8"), "%s", r.scene.diags[1].message)
	testing.expect(t, r.scene.diags[0].node == 100 && r.scene.diags[0].code == "unknown_footprint")
	testing.expect(t, len(out.pads) == 0 && len(r.scene.parts) == 0)
}

@(test)
net_indices_and_diagnostics :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(50, 50)
	defer {
		delete(b.comps)
		delete(b.nets)
	}
	part(&b, "J1", "usbc", {0, 0})
	part(&b, "R1", "0402", {10, 0}, type = "r", value = "5.1k")
	part(&b, "D1", "led_0603", {15, 0})
	part(&b, "U1", "esp32_wroom", {-15, 0})
	vbus := net(&b, "VBUS", "J1.VBUS", "R1.1", "U1.3V3")
	gnd := net(&b, "GND", "J1.GND", "J1.shield", "D1.K", "U1.GND", "R1.1")
	dp := net(&b, "DP", "J1.D+", "J9.1", "R1.7", "U1.GPIO21")
	cc := net(&b, "CC", "J1.A5")
	out := rig(&r, b)
	defer rig_end(&r)
	pads := out.pads[:out.comps[0].pad_count]
	n: [4]int
	for p in pads {
		if p.net >= 0 {
			n[p.net] += 1
		}
	}
	testing.expectf(t, n[vbus] == 2 && n[gnd] == 6 && n[dp] == 2 && n[cc] == 1, "%v", n)
	d1 := out.comps[2]
	testing.expect(t, out.pads[d1.first_pad].net == gnd && out.pads[d1.first_pad + 1].net == -1)
	u1 := out.comps[3]
	grounds := 0
	for p in out.pads[u1.first_pad:u1.first_pad + u1.pad_count] {
		grounds += 1 if p.net == gnd else 0
	}
	testing.expect(t, grounds == 4)
	testing.expect(t, out.pads[u1.first_pad + 32].net == dp)
	codes: [3]int
	for d in r.scene.diags {
		switch d.code {
		case "pin_conflict":
			codes[0] += 1
		case "unknown_component":
			codes[1] += 1
		case "unknown_pin":
			codes[2] += 1
		}
	}
	testing.expectf(t, codes == {1, 1, 1}, "%v", codes)
}

@(test)
bottom_side_mirrors :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(50, 50)
	defer delete(b.comps)
	part(&b, "U1", "soic8", {5, 3}, 0, .Top)
	part(&b, "U2", "soic8", {5, 3}, 0, .Bottom)
	part(&b, "U3", "soic8", {5, 3}, 90, .Bottom)
	out := rig(&r, b)
	defer rig_end(&r)
	for i in 0 ..< 8 {
		top, bottom, turned := out.pads[i], out.pads[8 + i], out.pads[16 + i]
		testing.expect(t, abs((top.at.x - 5) + (bottom.at.x - 5)) < 1e-5 && abs(top.at.y - bottom.at.y) < 1e-5)
		testing.expect(t, bottom.side == .Bottom && top.side == .Top)
		rel := bottom.at - core.Vec2{5, 3}
		want := core.Vec2{5 - rel.y, 3 + rel.x}
		testing.expect(t, abs(turned.at.x - want.x) < 1e-4 && abs(turned.at.y - want.y) < 1e-4)
	}
	for i in 1 ..< 3 {
		c := &out.comps[i]
		m := r.scene.parts[i].xform
		for p, k in out.pads[c.first_pad:c.first_pad + 8] {
			local := out.pads[k].at - core.Vec2{5, 3}
			w := m * core.Vec4{local.x, local.y, 0, 1}
			testing.expectf(t, abs(w.x - p.at.x) < 1e-4 && abs(w.y - p.at.y) < 1e-4 && w.z < -0.8, "%v %v", w, p.at)
		}
		up := m * core.Vec4{0, 0, 1, 0}
		testing.expect(t, up.z < -0.999)
		testing.expect(t, c.bounds.max.z < 0 && c.bounds.min.z < -2)
	}
}

@(test)
resolve_is_repeatable :: proc(t: ^testing.T) {
	r: Rig
	b := board_new(50, 50)
	defer delete(b.comps)
	part(&b, "R1", "0402")
	part(&b, "R2", "0402", {5, 5})
	rig(&r, b)
	defer rig_end(&r)
	h := r.scene.parts[0].hash
	materials := len(r.scene.materials)
	testing.expect(t, h != 0 && r.scene.parts[1].hash == h)
	ecad.resolve(&r.scene)
	testing.expect(t, len(r.scene.parts) == 2 && len(r.scene.boards[0].pads) == 4 && r.scene.parts[0].hash == h && len(r.scene.materials) == materials)
	testing.expect(t, r.scene.boards[0].mask_copper != 0)
	lone := ecad.comp_tape(&r.scene.boards[0].comps[0])
	testing.expect(t, len(lone.instrs) == len(r.scene.parts[0].tape.instrs))
	delete(lone.instrs)
	delete(lone.params)
}
