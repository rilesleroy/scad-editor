package tests_brain

import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"

PARTS :: `param wall(2.4, min=1, max=8)
part base { box([90, 60, wall]) }
part lid(at=[0, 0, 40]) { box([60, 40, wall]) }
part arm(at=[0, 90, 0]) { box([80, 12, 8]) }
box([20, 20, 20], at=[120, 0, 0])
cylinder(r=8, h=20, at=[160, 0, 0])`

@(private)
Expected :: struct {
	prompt: string,
	tool:   string,
	key:    string,
	value:  string,
}

@(private)
args_text :: proc(b: ^brain.Brain, tool, key: string) -> string {
	out := strings.builder_make(context.temp_allocator)
	for st in brain.steps(b) {
		if st.tool != tool {
			continue
		}
		for a in st.args {
			if a.name != key {
				continue
			}
			if strings.builder_len(out) > 0 {
				strings.write_string(&out, "; ")
			}
			switch v in a.value {
			case f64:
				strings.write_f64(&out, v, 'g')
			case bool:
				strings.write_string(&out, v ? "true" : "false")
			case string:
				strings.write_string(&out, v)
			case []f64:
				for x, i in v {
					if i > 0 {
						strings.write_byte(&out, ' ')
					}
					strings.write_f64(&out, x, 'g')
				}
			case []string:
				strings.write_string(&out, strings.join(v, " ", context.temp_allocator))
			}
		}
	}
	text, _ := strings.remove_all(strings.to_string(out), "+", context.temp_allocator)
	return text
}

@(private)
pick :: proc(g: ^Rig, names: ..string) {
	clear(&g.s.selection)
	for n in names {
		append(&g.s.selection, core.find_named(&g.s.doc, n))
	}
}

@(private)
expect_args :: proc(t: ^T, cases: []Expected, source := PARTS, loc := #caller_location) {
	for c in cases {
		g := open_rig(source)
		phase, note := ask(g, c.prompt)
		got := args_text(&g.b, c.tool, c.key)
		testing.expectf(t, phase == .Done && got == c.value, "%s: %s.%s is %q, not %q (%v %s)", c.prompt, c.tool, c.key, got, c.value, phase, note, loc = loc)
		close_rig(g)
		free_all(context.temp_allocator)
	}
}

@(private)
expect_untouched :: proc(t: ^T, prompts: []string, source := PARTS, loc := #caller_location) {
	for p in prompts {
		g := open_rig(source)
		before := source_of(g)
		phase, note := ask(g, p)
		testing.expectf(t, phase != .Done, "%s was done: %s", p, note, loc = loc)
		testing.expectf(t, source_of(g) == before, "%s changed the model", p, loc = loc)
		close_rig(g)
		free_all(context.temp_allocator)
	}
}

@(test)
stated_sizes_are_used :: proc(t: ^T) {
	expect_args(t, {
		{"drop a cone in, 10mm base radius, 20mm high", "add_shape", "r1", "10"},
		{"drop a cone in, 10mm base radius, 20mm high", "add_shape", "h", "20"},
		{"add a cone 12mm tall with a base radius of 7", "add_shape", "h", "12"},
		{"add a cone with bottom diameter 30 and height 25", "add_shape", "r1", "15"},
		{"make a 5mm thick disc 60mm across", "add_shape", "r", "30"},
		{"add a 20mm cube 15mm above the lid", "add_shape", "size", "20 20 20"},
		{"cube of side 15", "add_shape", "size", "15 15 15"},
		{"a tube 20mm diameter 2mm wall 50 long", "cut_hole", "diameter", "16"},
		{"round plate 60mm diameter 4 thick", "add_shape", "r", "30"},
		{"make the box 30mm tall", "set_field", "value", "20 20 30"},
	})
}

@(test)
unplaced_numbers_ask :: proc(t: ^T) {
	expect_untouched(t, {
		"add a sphere 10mm radius 20mm high",
		"add a box 30 diameter",
		"add a cube 10mm wide 20mm deep 30mm high 40mm radius 50mm bore",
		"pyramid 20mm base 30mm high",
	})
}

@(test)
plates_with_holes_are_built :: proc(t: ^T) {
	for source in ([]string{"", PARTS, #load("../../assets/examples/default.z", string)}) {
		g := open_rig(source)
		defer close_rig(g)
		cylinders := count_kind(g, .Cylinder)
		phase, note := ask(g, "make a 60 x 40 mm mounting plate with four holes")
		testing.expectf(t, phase == .Done, "%v %s", phase, note)
		testing.expect_value(t, args_text(&g.b, "add_shape", "size"), "60 40 3")
		testing.expect_value(t, count_kind(g, .Cylinder), cylinders + 4)
	}
	g := open_rig()
	defer close_rig(g)
	phase, note := ask(g, "add a 50mm disc 4 thick with 2 holes 3mm on a 40mm circle")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, args_text(&g.b, "cut_hole", "at"), "20 0; -20 0")
	expect_args(t, {
		{"make a 60x40x3 plate with 4 holes and rounded corners called deck", "add_shape", "r", "1"},
		{"make a 60x40x3 plate with 4 holes and rounded corners called deck", "rename", "name", "deck"},
		{"box 40x40x10 with a 5mm hole", "cut_hole", "diameter", "5"},
		{"add a 50mm disc 4 thick with 2 holes 3mm on a 40mm circle", "cut_hole", "diameter", "3; 3"},
	})
}

@(test)
sizes_stay_with_their_part :: proc(t: ^T) {
	g := open_rig(PARTS)
	defer close_rig(g)
	ask(g, "make the box 6mm tall")
	expect_source(t, g, "param wall(2.4", "[20, 20, 6]")
	ask(g, "make the lid 5mm thick")
	expect_source(t, g, "param wall(2.4", "[60, 40, 5]")
}

@(test)
combining_uses_the_selection :: proc(t: ^T) {
	for p in ([]string{"union these two", "fuse those parts"}) {
		g := open_rig(PARTS)
		defer close_rig(g)
		before := source_of(g)
		pick(g, "lid")
		phase, note := ask(g, p)
		testing.expectf(t, phase == .Need_Choice, "%s: %v %s", p, phase, note)
		testing.expect_value(t, source_of(g), before)
		pick(g, "lid", "arm")
		phase, note = ask(g, p)
		testing.expectf(t, phase == .Done, "%s: %v %s", p, phase, note)
		testing.expect(t, core.find_named(&g.s.doc, "base") != core.NONE_NODE)
	}
}

@(test)
off_topic_questions_are_declined :: proc(t: ^T) {
	g := open_rig(PARTS)
	defer close_rig(g)
	for p in ([]string{"what is the capital of france", "how wide is the amazon river", "how many legs does a spider have", "whats the weight of an elephant", "where is paris"}) {
		phase, note := ask(g, p)
		testing.expectf(t, phase != .Done, "%s was answered: %s", p, note)
	}
}

@(test)
names_are_read :: proc(t: ^T) {
	expect_args(t, {
		{"add a parameter called width set to 40", "add_param", "name", "width"},
		{"new param tolerance 0.2", "add_param", "name", "tolerance"},
		{"add a variable fit equal to 0.15", "add_param", "name", "fit"},
		{"new parameter: rail length, 200mm", "add_param", "name", "rail_length"},
		{"call the lid top cover", "rename", "name", "top_cover"},
		{"rename arm as boom", "rename", "name", "boom"},
	})
	for p in ([]string{"call this one bracket", "call this bracket", "name it bracket"}) {
		g := open_rig(PARTS)
		defer close_rig(g)
		pick(g, "arm")
		phase, note := ask(g, p)
		testing.expectf(t, phase == .Done && core.find_named(&g.s.doc, "bracket") != core.NONE_NODE && core.find_named(&g.s.doc, "arm") == core.NONE_NODE, "%s: %v %s", p, phase, note)
	}
}

@(test)
them_means_the_new_items :: proc(t: ^T) {
	board := "board main([60, 40]) { comp U1(sot23, type=\"q\") }"
	for p in ([]string{"add a 10k resistor and a red led and connect them", "add a red led and a 330 ohm resistor and wire them together"}) {
		g := open_rig(board)
		defer close_rig(g)
		phase, note := ask(g, p)
		testing.expectf(t, phase == .Done, "%s: %v %s", p, phase, note)
		pins := args_text(&g.b, "connect_pins", "pins")
		testing.expectf(t, strings.contains(pins, "D1.") && strings.contains(pins, "R1.") && !strings.contains(pins, "U1."), "%s: %s", p, pins)
	}
	g := open_rig()
	defer close_rig(g)
	phase, note := ask(g, "add two boxes 10mm wide and merge them")
	testing.expectf(t, phase == .Done && count_kind(g, .Union) == 1, "%v %s", phase, note)
}

@(test)
colour_goes_to_everything_named :: proc(t: ^T) {
	expect_args(t, {
		{"color the box blue", "set_color", "color", "0.03 0.12 0.8"},
		{"make the lid and the arm red", "set_color", "target", "lid; arm"},
	})
	g := open_rig(PARTS)
	defer close_rig(g)
	phase, note := ask(g, "make everything blue")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	painted := args_text(&g.b, "set_color", "target")
	for name in ([]string{"base", "lid", "arm"}) {
		testing.expectf(t, strings.contains(painted, name), "%s was not painted: %s", name, painted)
	}
}
