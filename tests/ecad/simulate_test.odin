package test_ecad

import "core:math"
import "core:strings"
import "core:testing"
import "z:core"
import "z:ecad"

free_sim :: proc(r: ^ecad.Sim_Result) {
	delete(r.error)
	for n in r.names {
		delete(n)
	}
	for n in r.notes {
		delete(n)
	}
	for v in r.values {
		delete(v)
	}
	delete(r.names)
	delete(r.notes)
	delete(r.values)
	delete(r.time)
	r^ = {}
}

dc :: proc(b: core.Board_Out) -> ecad.Sim_Result {
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	return ecad.simulate_dc(out)
}

tran :: proc(b: core.Board_Out, stop, step: f64) -> ecad.Sim_Result {
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	return ecad.simulate_tran(out, stop, step)
}

near :: proc(a, b, relative: f64) -> bool {
	return abs(a - b) <= relative * max(abs(b), 1e-12)
}

@(test)
divider :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", value = "10k", type = "r")
	part(&b, "R2", "0402", {3, 0}, num = 20e3, type = "r")
	net(&b, "VIN", "R1.1")
	net(&b, "MID", "R1.2", "R2.1")
	net(&b, "GND", "R2.2")
	source(&b, "V1", "VIN", "GND", 9)
	r := dc(b)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	testing.expectf(t, near(value_of(&r, "MID"), 6, 1e-9), "%v", value_of(&r, "MID"))
	testing.expect(t, near(value_of(&r, "I(V1)"), 0.3e-3, 1e-9))
	testing.expect(t, near(value_of(&r, "I(R1)"), 0.3e-3, 1e-9))
}

@(test)
bridge_matches_nodal_solution :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	names := [5]string{"R1", "R2", "R3", "R4", "R5"}
	for v, i in ([5]f64{100, 200, 300, 400, 500}) {
		part(&b, names[i], "0402", {f32(i) * 3, 0}, num = v, type = "r")
	}
	net(&b, "IN", "R1.1", "R2.1")
	net(&b, "X", "R1.2", "R3.1", "R5.1")
	net(&b, "Y", "R2.2", "R4.1", "R5.2")
	net(&b, "0", "R3.2", "R4.2")
	source(&b, "V1", "IN", "0", 10)
	r := dc(b)
	defer free_sim(&r)
	g1, g2, g3, g4, g5 := 1.0 / 100, 1.0 / 200, 1.0 / 300, 1.0 / 400, 1.0 / 500
	a, d, o := g1 + g3 + g5, g2 + g4 + g5, -g5
	det := a * d - o * o
	x := (10 * g1 * d - o * 10 * g2) / det
	y := (a * 10 * g2 - o * 10 * g1) / det
	testing.expectf(t, r.ok && near(value_of(&r, "X"), x, 1e-9) && near(value_of(&r, "Y"), y, 1e-9), "%v %v want %v %v", value_of(&r, "X"), value_of(&r, "Y"), x, y)
}

@(test)
rc_charge :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", value = "1k", type = "r")
	part(&b, "C1", "0402", {3, 0}, value = "1uF", type = "c")
	net(&b, "IN", "R1.1")
	net(&b, "OUT", "R1.2", "C1.1")
	net(&b, "GND", "C1.2")
	source(&b, "V1", "IN", "GND", 5)
	r := tran(b, 5e-3, 5e-6)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	out := series(&r, "OUT")
	testing.expect(t, len(out) == 1001 && abs(out[0]) < 1e-3)
	for k in ([?]int{100, 200, 400, 1000}) {
		want := 5 * (1 - math.exp(-r.time[k] / 1e-3))
		testing.expectf(t, near(out[k], want, 3e-3), "t=%v %v want %v", r.time[k], out[k], want)
	}
	op := dc(b)
	defer free_sim(&op)
	testing.expect(t, near(value_of(&op, "OUT"), 5, 1e-6))
}

@(test)
rl_rise :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", num = 10, type = "r")
	part(&b, "L1", "inductor", {5, 0}, value = "10m")
	net(&b, "IN", "R1.1")
	net(&b, "MID", "R1.2", "L1.1")
	net(&b, "GND", "L1.2")
	source(&b, "V1", "IN", "GND", 1)
	r := tran(b, 5e-3, 2e-6)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	i := series(&r, "I(L1)")
	for k in ([?]int{250, 500, 1000, 2500}) {
		want := 0.1 * (1 - math.exp(-r.time[k] / 1e-3))
		testing.expectf(t, near(i[k], want, 3e-3), "%v want %v", i[k], want)
	}
}

@(test)
lc_rings_at_resonance :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "L1", "inductor", {5, 0}, value = "1m")
	part(&b, "C1", "0402", value = "1u", type = "c")
	net(&b, "IN", "L1.1")
	net(&b, "OUT", "L1.2", "C1.1")
	net(&b, "GND", "C1.2")
	source(&b, "V1", "IN", "GND", 1)
	r := tran(b, 4e-3, 1e-6)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	out := series(&r, "OUT")
	first, last := 0.0, 0.0
	crossings := 0
	peak := 0.0
	for k in 1 ..< len(out) {
		if k > 3000 {
			peak = max(peak, out[k])
		}
		if out[k - 1] < 1 && out[k] >= 1 {
			at := r.time[k - 1] + (1 - out[k - 1]) / (out[k] - out[k - 1]) * 1e-6
			if crossings == 0 {
				first = at
			}
			last = at
			crossings += 1
		}
	}
	freq := f64(crossings - 1) / (last - first)
	want := 1 / (math.TAU * math.sqrt(1e-9))
	testing.expectf(t, near(freq, want, 2e-3), "%v Hz want %v", freq, want)
	testing.expectf(t, near(peak, 2, 0.02), "peak %v", peak)
}

@(test)
diode_and_led_drops :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", num = 1000, type = "r")
	part(&b, "D1", "sod123", {5, 0}, value = "1N4148")
	part(&b, "R2", "0402", {0, 5}, num = 300, type = "r")
	part(&b, "D2", "led_0603", {5, 5}, value = "red")
	part(&b, "D3", "sod123", {5, 9}, value = "1N4148")
	net(&b, "V5", "R1.1", "R2.1", "D3.K")
	net(&b, "A", "R1.2", "D1.A")
	net(&b, "L", "R2.2", "D2.A")
	net(&b, "GND", "D1.K", "D2.K", "D3.A")
	source(&b, "V1", "V5", "GND", 5)
	r := dc(b)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	v := value_of(&r, "A")
	testing.expectf(t, v > 0.6 && v < 0.75, "diode %v", v)
	testing.expect(t, near((5 - v) / 1000, value_of(&r, "I(D1)"), 1e-3))
	led := value_of(&r, "L")
	testing.expectf(t, led > 1.95 && led < 2.05, "led %v", led)
	testing.expect(t, abs(value_of(&r, "I(D3)")) < 1e-6)
}

@(test)
half_wave_rectifier :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", num = 1000, type = "r")
	part(&b, "D1", "sod123", {5, 0})
	net(&b, "AC", "D1.A")
	net(&b, "OUT", "D1.K", "R1.1")
	net(&b, "GND", "R1.2")
	source(&b, "V1", "AC", "GND", 10, 50)
	r := tran(b, 40e-3, 20e-6)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	out, ac := series(&r, "OUT"), series(&r, "AC")
	peak, low := 0.0, 0.0
	for v, k in out {
		peak = max(peak, v)
		low = min(low, v)
		if ac[k] > 2 {
			testing.expect(t, ac[k] - v > 0.4 && ac[k] - v < 0.85)
		}
	}
	testing.expectf(t, peak > 9.2 && peak < 9.5 && low > -1e-3, "%v %v", peak, low)
}

@(test)
square_wave_duty :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "R1", "0402", num = 1000, type = "r")
	part(&b, "C1", "0402", {3, 0}, value = "10u", type = "c")
	net(&b, "PWM", "R1.1")
	net(&b, "OUT", "R1.2", "C1.1")
	net(&b, "GND", "C1.2")
	source(&b, "V1", "PWM", "GND", 5, 10e3, 0.3)
	r := tran(b, 100e-3, 2e-6)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	pwm := series(&r, "PWM")
	high := 0
	for v in pwm {
		high += 1 if v > 2.5 else 0
	}
	testing.expectf(t, abs(f64(high) / f64(len(pwm)) - 0.3) < 0.001, "%d of %d", high, len(pwm))
	out := series(&r, "OUT")
	testing.expectf(t, near(out[len(out) - 1], 1.5, 0.02), "%v", out[len(out) - 1])
}

@(test)
transistors :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "Q1", "sot23", value = "MMBT3904")
	part(&b, "RB", "0402", {3, 0}, num = 430e3, type = "r")
	part(&b, "RC", "0402", {6, 0}, num = 1000, type = "r")
	part(&b, "Q2", "sot23", {0, 5}, value = "2N7002")
	part(&b, "RD", "0402", {6, 5}, num = 1000, type = "r")
	part(&b, "Q3", "sot23", {0, 9}, value = "AO3401")
	part(&b, "RL", "0402", {6, 9}, num = 100, type = "r")
	net(&b, "V5", "RB.1", "RC.1", "RD.1", "Q2.1", "Q3.2")
	net(&b, "B", "RB.2", "Q1.1")
	net(&b, "C", "RC.2", "Q1.3")
	net(&b, "D", "RD.2", "Q2.3")
	net(&b, "LOAD", "Q3.3", "RL.1")
	net(&b, "GND", "Q1.2", "Q2.2", "RL.2", "Q3.1")
	source(&b, "V1", "V5", "GND", 5)
	r := dc(b)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	vbe := value_of(&r, "B")
	ib := (5 - vbe) / 430e3
	testing.expectf(t, vbe > 0.6 && vbe < 0.75, "vbe %v", vbe)
	testing.expectf(t, near(value_of(&r, "C"), 5 - 1000 * ib * 200, 0.01), "vc %v want %v", value_of(&r, "C"), 5 - 200e3 * ib)
	testing.expectf(t, value_of(&r, "D") < 0.02, "vd %v", value_of(&r, "D"))
	testing.expectf(t, value_of(&r, "LOAD") > 4.95, "load %v", value_of(&r, "LOAD"))
}

@(test)
ic_power_is_a_load :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	part(&b, "U1", "soic8", power = 0.5)
	part(&b, "U2", "soic8", {0, 8})
	part(&b, "R1", "0402", {8, 0}, num = 1, type = "r")
	net(&b, "V5", "R1.1")
	net(&b, "VDD", "R1.2", "U1.8", "U2.8")
	net(&b, "GND", "U1.4", "U2.4")
	net(&b, "NC", "U1.1", "U2.1")
	source(&b, "V1", "V5", "GND", 5)
	r := dc(b)
	defer free_sim(&r)
	testing.expectf(t, r.ok, "%s", r.error)
	testing.expect(t, near(value_of(&r, "VDD"), 5, 1e-6))
	b.nets[1].name = "5V"
	r2 := dc(b)
	defer free_sim(&r2)
	testing.expectf(t, near(value_of(&r2, "I(V1)"), 5.0 / 51, 1e-6), "%v", value_of(&r2, "I(V1)"))
	text := strings.join(r2.notes, "; ", context.temp_allocator)
	testing.expectf(t, strings.contains(text, "U1") && strings.contains(text, "open circuits: U2"), "%s", text)
	free_all(context.temp_allocator)
}

expect_error :: proc(t: ^testing.T, r: ecad.Sim_Result, part: string, loc := #caller_location) {
	r := r
	testing.expectf(t, !r.ok && strings.contains(r.error, part), "ok=%v error=%q wanted %q", r.ok, r.error, part, loc = loc)
	free_sim(&r)
}

@(test)
simulation_errors_are_clear :: proc(t: ^testing.T) {
	b := board_new(20, 20)
	defer drop_board(&b)
	expect_error(t, dc(b), "ground")
	net(&b, "GND")
	expect_error(t, dc(b), "nothing to simulate")
	part(&b, "C1", "0402", value = "1u", type = "c")
	part(&b, "C2", "0402", {3, 0}, value = "1u", type = "c")
	net(&b, "IN", "C1.1")
	net(&b, "MID", "C1.2", "C2.1")
	b.nets[0].pins = b.nets[0].pins
	b.comps[1].type = "c"
	net(&b, "0", "C2.2")
	source(&b, "V1", "IN", "GND", 5)
	expect_error(t, dc(b), "MID")
	source(&b, "V2", "IN", "GND", 3)
	expect_error(t, dc(b), "V2")
	pop(&b.sources)
	source(&b, "V3", "GND", "GND", 3)
	expect_error(t, dc(b), "shorted")
	pop(&b.sources)
	source(&b, "V4", "nope", "GND", 3)
	expect_error(t, dc(b), "nope")
	pop(&b.sources)
	expect_error(t, tran(b, 0, 1), "stop")
	expect_error(t, tran(b, 1, 1e-9), "steps")
	b.comps[0].value = "purple"
	expect_error(t, dc(b), "C1 needs a value")
}

@(test)
value_parsing :: proc(t: ^testing.T) {
	Case :: struct {
		text: string,
		want: f64,
	}
	for c in ([?]Case{{"10k", 1e4}, {"4k7", 4700}, {"4.7uF", 4.7e-6}, {"100nF", 1e-7}, {"2R2", 2.2}, {"1M", 1e6}, {"5m", 5e-3}, {"22pF", 22e-12}, {"330", 330}, {"1e-6", 1e-6}, {"0", 0}, {"-3.3", -3.3}, {"10 kOhm", 1e4}}) {
		v, ok := ecad.parse_value(c.text)
		testing.expectf(t, ok && near(v, c.want, 1e-9), "%s gives %v", c.text, v)
	}
	for bad in ([?]string{"", "red", "k10", ".", "-"}) {
		_, ok := ecad.parse_value(bad)
		testing.expectf(t, !ok, "%q parsed", bad)
	}
	Supply :: struct {
		text: string,
		want: f64,
	}
	for c in ([?]Supply{{"V33", 3.3}, {"+3V3", 3.3}, {"3V3", 3.3}, {"5V", 5}, {"V5", 5}, {"VBUS", 5}, {"+12V", 12}, {"V12", 12}, {"1V8", 1.8}, {"VCC_3V3", 3.3}}) {
		v, ok := ecad.supply_from_name(c.text)
		testing.expectf(t, ok && near(v, c.want, 1e-6), "%s gives %v", c.text, v)
	}
	for bad in ([?]string{"SDA", "VIN", "GND", "IO21", "D5", ""}) {
		_, ok := ecad.supply_from_name(bad)
		testing.expectf(t, !ok, "%q", bad)
	}
}
