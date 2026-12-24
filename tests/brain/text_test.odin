package tests_brain

import "core:strings"
import "core:testing"
import "z:brain"

@(test)
dictation_is_cleaned :: proc(t: ^T) {
	cases := [?][2]string {
		{"um add a box", "add a box"},
		{"add you know a box", "add a box"},
		{"which plastics do you know about", "which plastics do you know about"},
		{"drill too holes five mil wide", "drill 2 holes five mil wide"},
		{"make it 20 buy 30", "make it 20 by 30"},
		{"set the wall to 2 millimeters", "set the wall to 2 millimeters"},
		{"set the wall to to millimeters", "set the wall to 2 millimeters"},
		{"move it to the left", "move it to the left"},
		{"add a hole for the cable", "add a hole for the cable"},
		{"circuit bored fifty by thirty", "circuit board fifty by thirty"},
		{"move it write five", "move it right five"},
		{"add a box comma then a sphere", "add a box, then a sphere"},
		{"", ""},
		{"um", ""},
	}
	for c in cases {
		testing.expect_value(t, brain.clean_dictation(c[0]), c[1])
	}
}

numbers_of :: proc(text: string) -> []f64 {
	raw := brain.tokenize(text)
	out := make([dynamic]f64, context.temp_allocator)
	for n in brain.normalize_numbers(raw[:]) {
		if n.kind == .Number {
			append(&out, n.num)
		}
	}
	return out[:]
}

@(test)
numbers_are_read :: proc(t: ^T) {
	Case :: struct {
		text: string,
		want: []f64,
	}
	cases := [?]Case {
		{"20x10x5", {20, 10, 5}},
		{"20 by 10 by 5", {20, 10, 5}},
		{"twenty five", {25}},
		{"one point five", {1.5}},
		{"half an inch", {12.7}},
		{"hole in the middle, half an inch", {12.7}},
		{"2 cm", {20}},
		{"1/4 inch", {6.35}},
		{"one hundred and twenty", {120}},
		{"minus five", {-5}},
		{"3.5mm", {3.5}},
	}
	for c in cases {
		got := numbers_of(c.text)
		testing.expectf(t, len(got) == len(c.want), "%s gave %v", c.text, got)
		for x, i in got[:min(len(got), len(c.want))] {
			testing.expectf(t, abs(x - c.want[i]) < 1e-9, "%s gave %v", c.text, got)
		}
	}
}

@(test)
prompts_are_split :: proc(t: ^T) {
	Case :: struct {
		text:  string,
		count: int,
	}
	cases := [?]Case {
		{"add a box and drill four 3mm holes in the corners", 2},
		{"add a box 20 by 10 and 5 thick", 1},
		{"make a cylinder, then round the edges, then make it steel", 3},
		{"cut the sphere and the cylinder out of the box", 1},
		{"measure the gap between arm and base", 1},
		{"make a 60 x 40 mm mounting plate with four holes", 2},
		{"box 30x30x5 with 3 holes and rounded corners called lid", 2},
		{"make a 50mm disc with a 6mm bore", 1},
		{"drill 4 holes with a 5mm diameter in the plate", 1},
		{"fill the box with holes", 1},
	}
	for c in cases {
		got := brain.split_steps(brain.clean_dictation(c.text))
		testing.expectf(t, len(got) == c.count, "%s split into %v", c.text, got)
	}
}

@(test)
odd_text_is_survived :: proc(t: ^T) {
	g := open_rig("part base { box([10, 10, 10]) }")
	defer close_rig(g)
	seeds := [?]string{"add a box 20x10x5", "drill 4 holes", "U1.3 to R1.2", "\"", "\\", "((((", "x x x x", "-", "1e999", "99999999999999999999999 mm", "naïve 盒子 20mm", "\x00\xff\xfe", "point point point", "half half half", "move move move", "of of of the the", "add a box 1e300x1e300x1e300", "rotate it -", "a an one", "minus", "0", "1/0 inch", "r r r 5 r", "=", ".", "5."}
	for a in seeds {
		for c in seeds {
			text := strings.concatenate({a, " ", c, a}, context.temp_allocator)
			phase, _ := ask(g, text)
			testing.expectf(t, phase == .Done || phase == .Failed || phase == .Need_Choice || phase == .Idle, "%q left the brain in %v", text, phase)
		}
	}
	long := strings.repeat("add a box and ", 3000, context.temp_allocator)
	brain.submit(&g.b, &g.s, long[:4000])
	settle(g)
}
