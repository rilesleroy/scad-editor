package brain

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:tools"

Template :: struct {
	class: string,
	label: string,
	build: proc(t: ^Sheet),
}

TEMPLATES := [?]Template {
	{"template:rover", "Build a rover", build_rover},
	{"template:robot_arm", "Build a robot arm", build_arm},
	{"template:gripper", "Build a gripper", build_gripper},
	{"template:motor_bracket", "Build a motor bracket", build_bracket},
	{"template:sensor_mount", "Build a sensor mount", build_sensor_mount},
	{"template:wheel", "Build a wheel", build_wheel},
	{"template:gear_hub", "Build a gear", build_gear},
	{"template:led_board", "Build an LED board", build_led_board},
	{"template:motor_driver", "Build a motor driver board", build_motor_driver},
	{"template:enclosure", "Build a box with a lid", build_box},
}

TOOL_LABELS := [?][2]string {
	{"add_shape", "Add a shape"},
	{"cut_hole", "Cut a hole"},
	{"add_pattern", "Repeat it in a pattern"},
	{"boolean", "Join, cut or intersect shapes"},
	{"round_edges", "Round the edges"},
	{"hollow", "Hollow it out"},
	{"set_field", "Change a size"},
	{"set_param", "Set a parameter"},
	{"add_param", "Add a parameter"},
	{"move", "Move it"},
	{"rotate", "Rotate it"},
	{"scale", "Scale it"},
	{"set_material", "Change the material"},
	{"set_color", "Change the colour"},
	{"move_into", "Move it into another part"},
	{"add_supply", "Add a power supply"},
	{"add_probe", "Add a voltage probe"},
	{"rename", "Rename it"},
	{"duplicate", "Copy it"},
	{"delete", "Delete it"},
	{"set_visibility", "Show or hide it"},
	{"select", "Select it"},
	{"add_part", "Add a part"},
	{"add_joint", "Join two parts"},
	{"pose_joint", "Move a joint"},
	{"add_board", "Add a circuit board"},
	{"add_component", "Add a component"},
	{"connect_pins", "Connect pins"},
	{"route_trace", "Route copper"},
	{"add_via", "Add a via"},
	{"pour_zone", "Pour copper"},
	{"add_mounting_hole", "Add mounting holes"},
	{"fit_enclosure", "Build an enclosure for the board"},
	{"run_drc", "Check the board rules"},
	{"run_erc", "Check the circuit"},
	{"simulate", "Simulate the circuit"},
	{"measure", "Measure"},
	{"mass_report", "Report the mass"},
	{"run_checks", "Run the checks"},
	{"add_check", "Add a check"},
	{"bom", "List the parts to buy"},
	{"export", "Export a file"},
	{"get_source", "Show the source"},
	{"get_tree", "Show the model tree"},
	{"describe_model", "Describe the model"},
	{"list_materials", "List materials"},
	{"list_footprints", "List footprints"},
	{"undo", "Undo"},
	{"redo", "Redo"},
	{"clear_model", "Clear the model"},
	{"insert_source", "Insert source"},
}

describe_tool :: proc(class: string) -> string {
	for t in TEMPLATES {
		if t.class == class {
			return t.label
		}
	}
	for l in TOOL_LABELS {
		if l[0] == class {
			return l[1]
		}
	}
	text, _ := strings.replace_all(class, "_", " ", context.temp_allocator)
	return text
}

Sheet :: struct {
	r:    ^Reader,
	b:    strings.Builder,
	mat:  string,
	name: string,
	used: [dynamic]string,
	board: string,
	problem: string,
	dims:  int,
	count: int,
}

template_source :: proc(r: ^Reader, class: string) -> (source, board, problem: string) {
	t := Sheet{r = r, b = strings.builder_make(context.temp_allocator)}
	t.used = make([dynamic]string, context.temp_allocator)
	t.mat, _, _, _ = find_material_phrase(r.tokens)
	t.name = name_after(r, "called", "named")
	for x in TEMPLATES {
		if x.class == class {
			x.build(&t)
			break
		}
	}
	check_sheet(&t, class)
	return strings.to_string(t.b), t.board, t.problem
}

@(private)
check_sheet :: proc(t: ^Sheet, class: string) {
	if t.problem != "" {
		return
	}
	left := ""
	for q in t.r.quantities {
		tok := t.r.tokens[q.token]
		if !q.used && !(tok.spoken && tok.num == 1 && tok.unit == .None) && !in_a_name(t.r, q.token) {
			left = q.unit == .Length ? fmt.tprintf("%s mm", number_text(q.value)) : number_text(q.value)
			break
		}
	}
	if left == "" && t.r.dim_count > t.dims {
		left = number_text(t.r.dims[t.dims])
	}
	if left == "" && t.r.at_count > 0 {
		left = "the position"
	}
	if left == "" && t.r.count > 1 && t.r.count != t.count {
		left = number_text(f64(t.r.count))
	}
	if left != "" {
		what := strings.trim_prefix(describe_tool(class), "Build ")
		t.problem = fmt.tprintf("I cannot use %s when I build %s, so I did not build it. Leave it out, or say what it measures.", left, what)
	}
}

@(private)
within :: proc(t: ^Sheet, v, low, high: f64) -> f64 {
	if (v < low || v > high) && t.problem == "" {
		t.problem = fmt.tprintf("%s is outside what I can build here. Use %s to %s.", number_text(v), number_text(math.round(low * 100) / 100), number_text(math.round(high * 100) / 100))
	}
	return clamp(v, low, high)
}

@(private)
put :: proc(t: ^Sheet, format: string, args: ..any) {
	fmt.sbprintf(&t.b, format, ..args)
	strings.write_byte(&t.b, '\n')
}

@(private)
nt :: proc(v: f64) -> string {
	return number_text(math.round(v * 1000) / 1000)
}

@(private)
fresh :: proc(t: ^Sheet, name: string) -> string {
	free := tools.unique_name(t.r.d, name)
	stem_end := len(name)
	for stem_end > 0 && is_digit(name[stem_end - 1]) {
		stem_end -= 1
	}
	next := 2
	for one_of(free, t.used[:]) {
		for {
			next += 1
			free = fmt.tprintf("%s%d", name[:stem_end], next)
			if tools.unique_name(t.r.d, free) == free {
				break
			}
		}
	}
	append(&t.used, free)
	return free
}

@(private)
sized :: proc(t: ^Sheet, fallback, low, high: f64, labels: ..Label) -> f64 {
	v, ok := take(t.r, ..labels)
	if !ok {
		return fallback
	}
	return within(t, v, low, high)
}

@(private)
loose_length :: proc(t: ^Sheet, fallback, low, high: f64) -> f64 {
	v, ok := take_unit(t.r, {.Length, .Mil})
	if !ok {
		return fallback
	}
	return within(t, v, low, high)
}

@(private)
material_or :: proc(t: ^Sheet, fallback: string) -> string {
	return t.mat != "" ? t.mat : fallback
}

@(private)
small_count :: proc(t: ^Sheet, fallback, low, high: int, words: ..string) -> int {
	r := t.r
	for tok, i in r.tokens {
		if tok.kind != .Number || tok.unit != .None && tok.unit != .Degree {
			continue
		}
		for k in i + 1 ..< min(len(r.tokens), i + 4) {
			if is_word(r, k, ..words) {
				for &q in r.quantities {
					if q.token == i {
						q.used = true
					}
				}
				t.count = int(tok.num)
				return int(within(t, tok.num, f64(low), f64(high)))
			}
		}
	}
	return clamp(fallback, low, high)
}

@(private)
build_rover :: proc(t: ^Sheet) {
	wheels := small_count(t, 4, 2, 8, "wheel", "wheels", "wheeled", "wd")
	if wheels % 2 == 1 {
		wheels = int(within(t, f64(wheels), f64(wheels + 1), 8))
	}
	axles := max(1, wheels / 2)
	wheel_d, has_d := 0.0, false
	for &q in t.r.quantities {
		if !q.used && q.unit == .Length {
			for k in q.token + 1 ..< min(len(t.r.tokens), q.token + 3) {
				if is_word(t.r, k, "wheel", "wheels") {
					wheel_d, has_d = q.value, true
					q.used = true
				}
			}
		}
	}
	length := sized(t, 0, 60, 1000, .Length)
	width := sized(t, 0, 40, 800, .Width)
	if t.r.dim_count >= 2 {
		length, width = within(t, t.r.dims.x, 60, 1000), within(t, t.r.dims.y, 40, 800)
		t.dims = 2
	}
	if length == 0 {
		length = loose_length(t, 180, 60, 1000)
	}
	if width == 0 {
		width = length * 0.6
	}
	if !has_d {
		wheel_d = length * (axles > 2 ? 0.26 : 0.34)
	}
	wheel_r := (has_d ? within(t, wheel_d, 10, length) : clamp(wheel_d, 10, length)) / 2
	wheel_w := wheel_r * 0.7
	height := max(length * 0.16, 16)
	z := wheel_r + height * 0.2
	chassis, deck, sensor := fresh(t, "chassis"), fresh(t, "deck"), fresh(t, "sensor_head")
	body := material_or(t, "alu_black")
	side := width / 2 + wheel_w / 2 + 3
	put(t, "part %s(mat=%s, at=[0, 0, %s]) {{", chassis, body, nt(z))
	put(t, "  subtract {{")
	put(t, "    box([%s, %s, %s], r=%s)", nt(length), nt(width), nt(height), nt(min(6, height / 4)))
	put(t, "    box([%s, %s, %s], r=%s, at=[0, 0, 3])", nt(length - 6), nt(width - 6), nt(height), nt(min(3, height / 6)))
	put(t, "  }}")
	put(t, "}}")
	deck_z := z + height / 2 + 1.75
	put(t, "part %s(mat=carbon, at=[0, 0, %s]) {{", deck, nt(deck_z))
	put(t, "  subtract {{")
	put(t, "    box([%s, %s, 3], r=1)", nt(length - 4), nt(width - 4))
	put(t, "    grid(n=[%d, %d, 1], step=[15, 15, 0]) {{ cylinder(r=1.7, h=8) }}", max(2, int((length - 24) / 15)), max(2, int((width - 24) / 15)))
	put(t, "  }}")
	put(t, "}}")
	put(t, "joint %s(fixed, a=%s, b=%s, axis=[0, 0, 1], at=[0, 0, %s])", fresh(t, "deck_mount"), chassis, deck, nt(deck_z))
	head := min(length * 0.14, 24)
	head_x := length / 2 - head
	head_z := deck_z + 1.75 + head
	put(t, "part %s(mat=pla_white, at=[%s, 0, %s]) {{", sensor, nt(head_x), nt(head_z))
	put(t, "  subtract {{")
	put(t, "    box([%s, %s, %s], r=2)", nt(head), nt(head * 2.4), nt(head))
	put(t, "    grid(n=[1, 2, 1], step=[0, %s, 0], at=[%s, 0, 0]) {{ cylinder(r=%s, h=%s, rot=[0, 90, 0]) }}", nt(head * 1.2), nt(head / 2), nt(head * 0.32), nt(head * 0.6))
	put(t, "  }}")
	put(t, "  cylinder(r=%s, h=%s, at=[0, 0, %s])", nt(head * 0.2), nt(head * 0.5), nt(-head * 0.75))
	put(t, "}}")
	put(t, "joint %s(revolute, a=%s, b=%s, axis=[0, 0, 1], at=[%s, 0, %s], min=-90, max=90, value=0)", fresh(t, "pan"), deck, sensor, nt(head_x), nt(head_z))
	span := length - wheel_r * 1.2
	for a in 0 ..< axles {
		x := axles == 1 ? 0.0 : span * (0.5 - f64(a) / f64(axles - 1))
		for s in ([]f64{1, -1}) {
			wheel := fresh(t, fmt.tprintf("wheel_%s%d", s > 0 ? "left" : "right", a + 1))
			put(t, "part %s(mat=rubber, at=[%s, %s, %s]) {{", wheel, nt(x), nt(side * s), nt(wheel_r))
			put(t, "  subtract(rot=[90, 0, 0]) {{")
			put(t, "    cylinder(r=%s, h=%s, k=%s)", nt(wheel_r), nt(wheel_w), nt(min(3, wheel_w / 4)))
			put(t, "    cylinder(r=%s, h=%s)", nt(wheel_r * 0.7), nt(wheel_w + 2))
			put(t, "  }}")
			put(t, "  subtract(rot=[90, 0, 0]) {{")
			put(t, "    cylinder(r=%s, h=%s, mat=alu_6061)", nt(wheel_r * 0.72), nt(wheel_w * 0.6))
			put(t, "    polar(n=5, r=%s) {{ cylinder(r=%s, h=%s) }}", nt(wheel_r * 0.42), nt(wheel_r * 0.16), nt(wheel_w + 2))
			put(t, "  }}")
			put(t, "  cylinder(r=%s, h=%s, rot=[90, 0, 0], at=[0, %s, 0], mat=steel)", nt(max(1.5, wheel_r * 0.08)), nt(wheel_w), nt(-s * wheel_w * 0.35))
			put(t, "}}")
			put(t, "joint %s(continuous, a=%s, b=%s, axis=[0, 1, 0], at=[%s, %s, %s])", fresh(t, fmt.tprintf("drive_%s%d", s > 0 ? "left" : "right", a + 1)), chassis, wheel, nt(x), nt(side * s), nt(wheel_r))
		}
	}
}

@(private)
build_arm :: proc(t: ^Sheet) {
	axes := small_count(t, 4, 2, 7, "axis", "axes", "dof", "joint", "joints", "degree", "degrees", "servo", "servos")
	reach := sized(t, 0, 60, 3000, .Length, .Height)
	if reach == 0 {
		reach = loose_length(t, 260, 60, 3000)
	}
	links := axes - 1
	step := reach / f64(max(1, links))
	r := clamp(reach * 0.05, 5, 60)
	body := material_or(t, "alu_6061")
	base := fresh(t, "arm_base")
	base_h := r * 2
	put(t, "part %s(mat=alu_black, at=[0, 0, %s]) {{", base, nt(base_h / 2))
	put(t, "  subtract {{")
	put(t, "    union {{")
	put(t, "      cylinder(r=%s, h=%s, k=1)", nt(r * 2), nt(base_h))
	put(t, "      cylinder(r=%s, h=%s, at=[0, 0, %s])", nt(r * 3), nt(base_h * 0.3), nt(-base_h * 0.35))
	put(t, "    }}")
	put(t, "    polar(n=6, r=%s) {{ cylinder(r=%s, h=%s) }}", nt(r * 2.5), nt(max(1.2, r * 0.16)), nt(base_h * 2))
	put(t, "  }}")
	put(t, "}}")
	turn := fresh(t, "turntable")
	turn_h := r * 2.4
	turn_z := base_h + 0.5
	pivot := turn_z + turn_h - r * 0.9
	put(t, "part %s(mat=%s, at=[0, 0, %s]) {{", turn, body, nt(turn_z))
	put(t, "  cylinder(r=%s, h=%s, at=[0, 0, %s])", nt(r * 1.7), nt(r * 0.6), nt(r * 0.3))
	for s in ([]f64{1, -1}) {
		put(t, "  box([%s, %s, %s], r=%s, at=[0, %s, %s])", nt(r * 1.8), nt(r * 0.4), nt(turn_h), nt(r * 0.15), nt(s * r * 1.3), nt(turn_h / 2))
	}
	put(t, "}}")
	put(t, "joint %s(revolute, a=%s, b=%s, axis=[0, 0, 1], at=[0, 0, %s], min=-170, max=170, value=0)", fresh(t, "waist"), base, turn, nt(turn_z))
	parent := turn
	z := pivot
	joint_names := [?]string{"shoulder", "elbow", "wrist", "wrist_roll", "wrist_tip", "tool"}
	link_names := [?]string{"upper_arm", "forearm", "hand", "wrist_link", "tip_link", "tool_link"}
	for i in 0 ..< links {
		link := fresh(t, link_names[min(i, 5)])
		thin := r * math.pow(0.86, f64(i))
		length := step
		put(t, "part %s(mat=%s, at=[0, 0, %s]) {{", link, body, nt(z))
		put(t, "  subtract(k=0.5) {{")
		put(t, "    union(k=%s) {{", nt(thin * 0.3))
		put(t, "      cylinder(r=%s, h=%s, rot=[90, 0, 0])", nt(thin * 0.9), nt(thin * 1.6))
		put(t, "      box([%s, %s, %s], r=%s, at=[0, 0, %s])", nt(thin), nt(thin * 1.1), nt(max(length - thin * 2.2, thin)), nt(thin * 0.25), nt(length / 2))
		put(t, "    }}")
		put(t, "    cylinder(r=%s, h=%s, rot=[90, 0, 0])", nt(thin * 0.3), nt(thin * 3))
		put(t, "  }}")
		if i < links - 1 {
			next := r * math.pow(0.86, f64(i + 1))
			for s in ([]f64{1, -1}) {
				put(t, "  box([%s, %s, %s], r=%s, at=[0, %s, %s])", nt(next * 1.4), nt(next * 0.3), nt(next * 2.6), nt(next * 0.1), nt(s * next * 1.05), nt(length - next * 0.5))
			}
			put(t, "  box([%s, %s, %s], r=%s, at=[0, 0, %s])", nt(next * 1.4), nt(next * 2.4), nt(next * 0.4), nt(next * 0.1), nt(length - next * 1.6))
		} else {
			put(t, "  cylinder(r=%s, h=%s, at=[0, 0, %s])", nt(thin * 0.9), nt(thin * 0.5), nt(length - thin))
		}
		put(t, "}}")
		put(t, "joint %s(revolute, a=%s, b=%s, axis=[0, 1, 0], at=[0, 0, %s], min=-120, max=120, value=%s)", fresh(t, joint_names[min(i, 5)]), parent, link, nt(z), nt(i == 0 ? 20 : i == 1 ? 40 : 15))
		parent = link
		z += length
	}
}

@(private)
build_gripper :: proc(t: ^Sheet) {
	opening := 0.0
	if v, ok := take(t.r, .Width, .Diameter, .Spacing); ok {
		opening = within(t, v, 5, 400)
	} else {
		opening = loose_length(t, 40, 5, 400)
	}
	t.count = 2
	jaw := max(opening * 1.2, 30)
	thick := max(opening * 0.18, 6)
	deep := max(opening * 0.45, 16)
	body := material_or(t, "alu_black")
	palm := fresh(t, "palm")
	width := opening + thick * 4 + 8
	put(t, "part %s(mat=%s) {{", palm, body)
	put(t, "  subtract {{")
	put(t, "    box([%s, %s, %s], r=2)", nt(width), nt(deep + 8), nt(thick * 2))
	put(t, "    box([%s, %s, %s], at=[0, 0, %s])", nt(width - 8), nt(deep * 0.5), nt(thick * 1.2), nt(thick * 0.6))
	put(t, "    polar(n=4, r=%s) {{ cylinder(r=1.7, h=%s) }}", nt(min(deep * 0.45, 12)), nt(thick * 6))
	put(t, "  }}")
	put(t, "}}")
	z := thick + 0.4
	for s in ([]f64{-1, 1}) {
		side := s < 0 ? "left" : "right"
		finger := fresh(t, fmt.tprintf("finger_%s", side))
		x := s * thick / 2 + s * 0.3
		put(t, "part %s(mat=alu_6061, at=[%s, 0, %s]) {{", finger, nt(x), nt(z))
		put(t, "  box([%s, %s, %s], r=1, at=[0, 0, %s])", nt(thick), nt(deep), nt(jaw), nt(jaw / 2))
		put(t, "  box([%s, %s, %s], at=[0, 0, %s])", nt(thick), nt(deep * 0.4), nt(thick), nt(-thick * 0.3))
		put(t, "  subtract {{")
		put(t, "    box([%s, %s, %s], r=0.5, at=[%s, 0, %s], mat=tpu)", nt(thick * 0.3), nt(deep * 0.9), nt(jaw * 0.5), nt(-s * thick * 0.4), nt(jaw * 0.7))
		put(t, "    grid(n=[1, 1, 5], step=[0, 0, %s], at=[%s, 0, %s]) {{ cylinder(r=%s, h=%s, rot=[90, 0, 0]) }}", nt(jaw * 0.09), nt(-s * thick * 0.57), nt(jaw * 0.7), nt(thick * 0.1), nt(deep + 4))
		put(t, "  }}")
		put(t, "}}")
		put(t, "joint %s(prismatic, a=%s, b=%s, axis=[%s, 0, 0], at=[0, 0, %s], min=0, max=%s, value=%s)", fresh(t, fmt.tprintf("slide_%s", side)), palm, finger, nt(s), nt(z), nt(opening / 2), nt(opening / 4))
	}
}

Motor_Face :: struct {
	words:   [2]string,
	face:    f64,
	pattern: f64,
	pilot:   f64,
	screw:   f64,
	servo:   bool,
}

MOTOR_FACES := [?]Motor_Face {
	{{"nema17", "stepper"}, 42.3, 31, 22.5, 3.4, false},
	{{"nema23", "nema24"}, 57, 47.14, 38.5, 5.5, false},
	{{"nema14", "nema11"}, 35.2, 26, 22.5, 3.4, false},
	{{"servo", "sg90"}, 23, 28, 12.5, 2.2, true},
	{{"mg996r", "mg995"}, 41, 49.5, 20.5, 4.4, true},
	{{"n20", "micro"}, 12, 9, 4.5, 1.8, false},
}

@(private)
build_bracket :: proc(t: ^Sheet) {
	m := MOTOR_FACES[0]
	for f in MOTOR_FACES {
		if says(t.r, f.words[0], f.words[1]) {
			m = f
		}
	}
	for tok, i in t.r.tokens {
		if tok.low == "nema" && i + 1 < len(t.r.tokens) {
			switch t.r.tokens[i + 1].num {
			case 23:
				m = MOTOR_FACES[1]
			case 14:
				m = MOTOR_FACES[2]
			}
			for &q in t.r.quantities {
				if q.token == i + 1 {
					q.used = true
				}
			}
		}
	}
	thick := sized(t, 4, 1, 30, .Thick, .Wall)
	t.count = 4
	if v, ok := take(t.r, .Diameter, .Width); ok {
		v = within(t, v, 6, 400)
		scale := v / m.face
		m.face = v
		m.pattern *= scale
		m.pilot *= scale
	}
	name := t.name != "" ? t.name : fresh(t, "motor_bracket")
	body := material_or(t, "alu_6061")
	width := (m.servo ? m.pattern : m.face) + thick * 2 + 4
	height := (m.servo ? m.pilot + 16 : m.face) + thick + 4
	base := max(30, width * 0.7)
	put(t, "part %s(mat=%s) {{", name, body)
	put(t, "  subtract(k=0.3) {{")
	put(t, "    union {{")
	put(t, "      box([%s, %s, %s], r=%s, at=[0, 0, %s])", nt(width), nt(thick), nt(height), nt(min(1, thick / 4)), nt(height / 2))
	put(t, "      box([%s, %s, %s], r=%s, at=[0, %s, %s])", nt(width), nt(base), nt(thick), nt(min(1, thick / 4)), nt(base / 2 - thick / 2), nt(thick / 2))
	for s in ([]f64{-1, 1}) {
		put(t, "      wedge([%s, %s, %s], rot=[0, 0, 90], at=[%s, %s, %s])", nt(base * 0.7), nt(thick), nt(height * 0.6), nt(s * (width / 2 - thick / 2)), nt(base * 0.35), nt(thick + height * 0.3 - 0.5))
	}
	put(t, "    }}")
	center := thick + (height - thick) / 2
	if m.servo {
		put(t, "    box([%s, %s, %s], at=[0, 0, %s])", nt(m.face), nt(thick * 3), nt(m.pilot), nt(center))
		put(t, "    grid(n=[2, 1, 1], step=[%s, 0, 0], at=[0, 0, %s]) {{ cylinder(r=%s, h=%s, rot=[90, 0, 0]) }}", nt(m.pattern), nt(center), nt(m.screw / 2), nt(thick * 3))
	} else {
		put(t, "    cylinder(r=%s, h=%s, rot=[90, 0, 0], at=[0, 0, %s])", nt(m.pilot / 2), nt(thick * 3), nt(center))
		put(t, "    grid(n=[2, 1, 2], step=[%s, 0, %s], at=[0, 0, %s]) {{ cylinder(r=%s, h=%s, rot=[90, 0, 0]) }}", nt(m.pattern), nt(m.pattern), nt(center), nt(m.screw / 2), nt(thick * 3))
	}
	put(t, "    grid(n=[2, 1, 1], step=[%s, 0, 0], at=[0, %s, %s]) {{ cylinder(r=2.2, h=%s) }}", nt(max(width * 0.45, 12)), nt(base * 0.62), nt(thick / 2), nt(thick * 3))
	put(t, "  }}")
	put(t, "}}")
}

@(private)
build_sensor_mount :: proc(t: ^Sheet) {
	thick := sized(t, 3, 1, 20, .Thick, .Wall)
	width, height := 36.0, 36.0
	kind := 0
	if says(t.r, "ultrasonic", "sonar", "hcsr04", "sr04", "distance") {
		kind, width, height = 1, 52, 30
	} else if says(t.r, "camera", "pi", "cam", "webcam") {
		kind, width, height = 2, 34, 34
	}
	if t.r.dim_count >= 2 {
		width, height = within(t, t.r.dims.x, 10, 400), within(t, t.r.dims.y, 10, 400)
		t.dims = 2
	} else {
		width = sized(t, width, 10, 400, .Width, .Length)
		height = sized(t, height, 10, 400, .Height)
	}
	name := t.name != "" ? t.name : fresh(t, "sensor_mount")
	base := 26.0
	put(t, "part %s(mat=%s) {{", name, material_or(t, "pla_black"))
	put(t, "  subtract(k=0.3) {{")
	put(t, "    union {{")
	put(t, "      box([%s, %s, %s], r=%s, at=[0, 0, %s])", nt(width), nt(thick), nt(height), nt(min(1, thick / 4)), nt(height / 2))
	put(t, "      box([%s, %s, %s], r=%s, at=[0, %s, %s])", nt(width), nt(base), nt(thick), nt(min(1, thick / 4)), nt(base / 2 - thick / 2), nt(thick / 2))
	put(t, "    }}")
	middle := thick + (height - thick) / 2
	switch kind {
	case 1:
		put(t, "    grid(n=[2, 1, 1], step=[26, 0, 0], at=[0, 0, %s]) {{ cylinder(r=8.2, h=%s, rot=[90, 0, 0]) }}", nt(middle), nt(thick * 3))
	case 2:
		put(t, "    cylinder(r=4.5, h=%s, rot=[90, 0, 0], at=[0, 0, %s])", nt(thick * 3), nt(middle))
		put(t, "    grid(n=[2, 1, 2], step=[21, 0, 12.5], at=[0, 0, %s]) {{ cylinder(r=1.1, h=%s, rot=[90, 0, 0]) }}", nt(middle), nt(thick * 3))
	case:
		put(t, "    cylinder(r=%s, h=%s, rot=[90, 0, 0], at=[0, 0, %s])", nt(min(width, height) * 0.2), nt(thick * 3), nt(middle))
		put(t, "    grid(n=[2, 1, 2], step=[%s, 0, %s], at=[0, 0, %s]) {{ cylinder(r=1.7, h=%s, rot=[90, 0, 0]) }}", nt(width * 0.65), nt((height - thick) * 0.6), nt(middle), nt(thick * 3))
	}
	put(t, "    grid(n=[2, 1, 1], step=[%s, 0, 0], at=[0, %s, %s]) {{ cylinder(r=1.7, h=%s) }}", nt(width * 0.6), nt(base * 0.58), nt(thick / 2), nt(thick * 3))
	put(t, "  }}")
	put(t, "}}")
}

@(private)
build_wheel :: proc(t: ^Sheet) {
	width, has_w := take(t.r, .Width, .Thick, .Deep)
	bore, has_bore := take(t.r, .Bore, .Inner)
	d := 0.0
	if v, ok := take(t.r, .Radius); ok {
		d = within(t, v * 2, 5, 2000)
	} else if v, ok = take(t.r, .Outer); ok {
		d = within(t, v, 5, 2000)
	} else {
		d = sized(t, 0, 5, 2000, .Diameter, .Height)
	}
	if t.r.dim_count >= 2 {
		d = within(t, t.r.dims.x, 5, 2000)
		t.dims = 1
		if !has_w {
			width, has_w = t.r.dims.y, true
			t.dims = 2
		}
	}
	if d == 0 {
		d = loose_length(t, 65, 5, 2000)
	}
	if !has_w {
		width = d * 0.35
	}
	if !has_bore {
		bore = loose_length(t, clamp(d * 0.08, 2, 12), 0.5, d * 0.4)
	}
	r := d / 2
	bore = within(t, bore, 0.5, d * 0.4)
	width = within(t, width, 1, d * 3)
	name := t.name != "" ? t.name : fresh(t, "wheel")
	put(t, "part %s(mat=%s) {{", name, material_or(t, "pla_black"))
	put(t, "  subtract {{")
	put(t, "    cylinder(r=%s, h=%s, k=%s, mat=rubber)", nt(r), nt(width), nt(min(3, width / 4, r / 8)))
	put(t, "    cylinder(r=%s, h=%s)", nt(r * 0.8), nt(width + 2))
	put(t, "    polar(n=24, r=%s) {{ box([%s, %s, %s]) }}", nt(r), nt(r * 0.08), nt(r * 0.09), nt(width + 2))
	put(t, "  }}")
	put(t, "  subtract {{")
	put(t, "    cylinder(r=%s, h=%s)", nt(r * 0.82), nt(width * 0.7))
	put(t, "    polar(n=5, r=%s) {{ cylinder(r=%s, h=%s) }}", nt(r * 0.5), nt(r * 0.19), nt(width + 2))
	put(t, "    cylinder(r=%s, h=%s)", nt(bore / 2), nt(width + 2))
	put(t, "  }}")
	put(t, "  subtract {{")
	put(t, "    cylinder(r=%s, h=%s, k=%s)", nt(min(bore / 2 + max(2, r * 0.1), r * 0.7)), nt(width), nt(min(0.5, width / 8)))
	put(t, "    cylinder(r=%s, h=%s)", nt(bore / 2), nt(width + 2))
	put(t, "  }}")
	put(t, "}}")
}

@(private)
build_gear :: proc(t: ^Sheet) {
	teeth := small_count(t, 0, 0, 200, "teeth", "tooth", "toothed")
	if teeth == 0 {
		if v, ok := take(t.r, .Teeth); ok {
			teeth = int(v)
		}
	}
	if teeth == 0 {
		teeth = 20
	}
	teeth = int(within(t, f64(teeth), 6, 200))
	module := 1.5
	i := find_word(t.r, "module", "mod")
	if i >= 0 {
		for &q in t.r.quantities {
			if !q.used && abs(q.token - i) <= 2 {
				module = within(t, q.value, 0.2, 40)
				q.used = true
				break
			}
		}
	}
	bore, has_bore := take(t.r, .Bore, .Inner)
	thick := sized(t, 8, 0.5, 300, .Thick, .Width, .Height)
	if v, ok := take(t.r, .Diameter, .Outer); ok {
		module = v / f64(teeth + 2)
	} else if v, ok = take(t.r, .Radius); ok {
		module = v * 2 / f64(teeth + 2)
	} else if v, ok = take_unit(t.r, {.Length}); ok {
		module = v / f64(teeth + 2)
	}
	module = within(t, module, 0.2, 40)
	pitch := module * f64(teeth) / 2
	root := pitch - module * 1.25
	outer := pitch + module
	if !has_bore {
		bore = clamp(pitch * 0.25, 1, 12)
	}
	bore = has_bore ? within(t, bore, 0.5, root * 1.4) : clamp(bore, 0.5, root * 1.4)
	foot := module * 1.95
	tip := module * 0.85
	name := t.name != "" ? t.name : fresh(t, "gear")
	put(t, "part %s(mat=%s) {{", name, material_or(t, "brass"))
	put(t, "  subtract {{")
	put(t, "    union {{")
	put(t, "      cylinder(r=%s, h=%s)", nt(root + module * 0.1), nt(thick))
	put(t, "      polar(n=%d, r=%s) {{", teeth, nt(pitch))
	put(t, "        extrude(h=%s) {{", nt(thick))
	put(t, "          polygon([[%s, %s], [0, %s], [%s, %s], [%s, %s], [0, %s], [%s, %s]])", nt(root - pitch), nt(-foot / 2), nt(-module * 0.76), nt(outer - pitch), nt(-tip / 2), nt(outer - pitch), nt(tip / 2), nt(module * 0.76), nt(root - pitch), nt(foot / 2))
	put(t, "        }}")
	put(t, "      }}")
	hub := min(bore / 2 + max(2, pitch * 0.12), root * 0.9)
	put(t, "      cylinder(r=%s, h=%s, k=0.4, at=[0, 0, %s])", nt(hub), nt(thick * 1.5), nt(thick * 0.25))
	put(t, "    }}")
	put(t, "    cylinder(r=%s, h=%s)", nt(bore / 2), nt(thick * 4))
	if root > bore * 2 && root > 14 {
		spoke := (root + hub) / 2
		put(t, "    polar(n=6, r=%s) {{ cylinder(r=%s, h=%s) }}", nt(spoke), nt((root - hub) * 0.28), nt(thick * 4))
	}
	put(t, "  }}")
	put(t, "}}")
}

@(private)
build_box :: proc(t: ^Sheet) {
	size := [3]f64{80, 60, 30}
	wall, has_wall := take(t.r, .Wall, .Thick)
	if t.r.dim_count >= 2 {
		size.x, size.y = within(t, t.r.dims.x, 10, 2000), within(t, t.r.dims.y, 10, 2000)
		if t.r.dim_count == 3 {
			size.z = within(t, t.r.dims.z, 6, 2000)
		}
		t.dims = t.r.dim_count
	}
	size.x = sized(t, size.x, 10, 2000, .Length)
	size.y = sized(t, size.y, 10, 2000, .Width)
	size.z = sized(t, size.z, 6, 2000, .Height, .Deep)
	thickest := min(size.x, size.y, size.z) / 4
	wall = has_wall ? within(t, wall, 0.4, thickest) : min(2, thickest)
	body := material_or(t, "pla_black")
	case_name, lid := t.name != "" ? t.name : fresh(t, "case"), fresh(t, "lid")
	r := min(4, min(size.x, size.y, size.z) / 4)
	put(t, "part %s(mat=%s, at=[0, 0, %s]) {{", case_name, body, nt(size.z / 2))
	put(t, "  subtract {{")
	put(t, "    box([%s, %s, %s], r=%s)", nt(size.x), nt(size.y), nt(size.z), nt(r))
	put(t, "    box([%s, %s, %s], r=%s, at=[0, 0, %s])", nt(size.x - 2 * wall), nt(size.y - 2 * wall), nt(size.z), nt(max(r - wall, 0.2)), nt(wall + r))
	put(t, "    box([%s, %s, %s], at=[0, 0, %s])", nt(size.x + 2), nt(size.y + 2), nt(r * 2), nt(size.z / 2))
	put(t, "  }}")
	put(t, "}}")
	top := size.z - r + 0.2
	put(t, "part %s(mat=%s, at=[0, 0, %s]) {{", lid, body, nt(top + wall / 2))
	put(t, "  extrude(h=%s) {{ rect([%s, %s], r=%s) }}", nt(wall), nt(size.x), nt(size.y), nt(r))
	put(t, "  subtract(at=[0, 0, %s]) {{", nt(-wall / 2 - 1.5))
	put(t, "    box([%s, %s, 3])", nt(size.x - 2 * wall - 0.4), nt(size.y - 2 * wall - 0.4))
	put(t, "    box([%s, %s, 5])", nt(size.x - 4 * wall - 0.4), nt(size.y - 4 * wall - 0.4))
	put(t, "  }}")
	put(t, "}}")
	put(t, "joint %s(fixed, a=%s, b=%s, axis=[0, 0, 1], at=[0, 0, %s])", fresh(t, "lid_joint"), case_name, lid, nt(top))
}

@(private)
board_size :: proc(t: ^Sheet, least: [2]f64) -> [2]f64 {
	size := least
	if t.r.dim_count >= 2 {
		size = {within(t, t.r.dims.x, least.x, 500), within(t, t.r.dims.y, least.y, 500)}
		t.dims = 2
		return size
	}
	size.x = sized(t, size.x, least.x, 500, .Length, .Width)
	size.y = sized(t, size.y, least.y, 500, .Height, .Deep, .Width)
	return size
}

@(private)
build_led_board :: proc(t: ^Sheet) {
	leds := t.r.count
	if leds == 0 {
		leds = small_count(t, 1, 1, 16, "led", "leds", "lights")
	}
	leds = int(within(t, f64(leds), 1, 16))
	t.count = leds
	volts := 5.0
	if v, ok := take_unit(t.r, {.Volt}); ok {
		volts = within(t, v, 2.5, 48)
	}
	ohms := math.ceil((volts - 2) / 0.01 / 10) * 10
	if v, ok := take_unit(t.r, {.Ohm}); ok {
		ohms = v
	}
	size := board_size(t, {max(24, f64(leds) * 5 + 16), 20})
	name := t.name != "" ? t.name : fresh(t, "led_board")
	d := t.r.d
	t.board = name
	put(t, "board %s([%s, %s], r=2) {{", name, nt(size.x), nt(size.y))
	j := fresh(t, "J1")
	put(t, "  comp %s(header2, value=\"%s V\", type=conn, at=[%s, 0], rot=90)", j, nt(volts), nt(-size.x / 2 + 4))
	first_d, first_r := next_index(d, "D"), next_index(d, "R")
	pitch := leds > 1 ? min(5, (size.x - 16) / f64(leds)) : 0
	power := strings.builder_make(context.temp_allocator)
	ground := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&power, "%s.1", j)
	fmt.sbprintf(&ground, "%s.2", j)
	for i in 0 ..< leds {
		x := 4 + pitch * (f64(i) - f64(leds - 1) / 2)
		put(t, "  comp R%d(\"0603\", value=%s, type=r, at=[%s, 4], rot=90)", first_r + i, engineering(ohms, .Ohm), nt(x))
		put(t, "  comp D%d(led_0603, type=led, at=[%s, -3], rot=90)", first_d + i, nt(x))
		fmt.sbprintf(&power, ", R%d.2", first_r + i)
		fmt.sbprintf(&ground, ", D%d.1", first_d + i)
	}
	vin, gnd := fresh(t, "VIN"), fresh(t, "GND")
	put(t, "  net %s([%s], w=0.4)", gnd, strings.to_string(ground))
	put(t, "  net %s([%s], w=0.4)", vin, strings.to_string(power))
	for i in 0 ..< leds {
		put(t, "  net %s([R%d.1, D%d.2])", fresh(t, fmt.tprintf("LED%d", first_d + i)), first_r + i, first_d + i)
	}
	put(t, "  zone(%s, layer=bottom)", gnd)
	put(t, "  source %s(%s, %s, volts=%s)", fresh(t, "supply"), vin, gnd, nt(volts))
	put(t, "}}")
}

@(private)
next_index :: proc(d: ^core.Document, prefix: string) -> int {
	best := 0
	for n in d.nodes {
		if .Dead in n.flags || n.name == core.NONE_STR {
			continue
		}
		s := core.str(d, n.name)
		if len(s) <= len(prefix) || s[:len(prefix)] != prefix {
			continue
		}
		v := 0
		for c in s[len(prefix):] {
			if c < '0' || c > '9' {
				v = 0
				break
			}
			v = v * 10 + int(c - '0')
			if v > 100000 {
				break
			}
		}
		best = max(best, v)
	}
	return best + 1
}

@(private)
build_motor_driver :: proc(t: ^Sheet) {
	size := board_size(t, {44, 34})
	t.count = 2
	name := t.name != "" ? t.name : fresh(t, "motor_driver")
	d := t.r.d
	u, j, c := next_index(d, "U"), next_index(d, "J"), next_index(d, "C")
	x, y := size.x / 2 - 4, size.y / 2 - 4
	t.board = name
	put(t, "board %s([%s, %s], r=2) {{", name, nt(size.x), nt(size.y))
	put(t, "  comp U%d(tssop16, value=\"DRV8833\", type=ic, at=[0, 0], rot=180, power=0.8)", u)
	put(t, "  comp J%d(header7, value=\"CONTROL\", type=conn, at=[%s, 0], rot=90)", j, nt(-x))
	put(t, "  comp J%d(header2, value=\"MOTOR A\", type=conn, at=[%s, %s], rot=90)", j + 1, nt(x), nt(-y * 0.5))
	put(t, "  comp J%d(header2, value=\"MOTOR B\", type=conn, at=[%s, %s], rot=90)", j + 2, nt(x), nt(y * 0.5))
	put(t, "  comp C%d(\"0805\", value=10u, type=c, at=[-9, 9])", c)
	put(t, "  comp C%d(\"0603\", value=100n, type=c, at=[-4, 9])", c + 1)
	put(t, "  comp C%d(\"0603\", value=2.2u, type=c, at=[-4, -9])", c + 2)
	put(t, "  comp C%d(\"0603\", value=10n, type=c, at=[2, 9])", c + 3)
	gnd, vm := fresh(t, "GND"), fresh(t, "VM")
	put(t, "  net %s([J%d.4, U%d.3, U%d.6, U%d.13, C%d.2, C%d.2, C%d.2], w=0.4)", gnd, j, u, u, u, c, c + 1, c + 2)
	put(t, "  net %s([J%d.5, U%d.12, C%d.1, C%d.1, C%d.1], w=0.4)", vm, j, u, c, c + 1, c + 3)
	put(t, "  net %s([U%d.11, C%d.2])", fresh(t, "VCP"), u, c + 3)
	inputs := [5]int{1, 16, 15, 10, 9}
	rows := [5]int{1, 2, 3, 6, 7}
	labels := [5]string{"NSLEEP", "AIN1", "AIN2", "BIN2", "BIN1"}
	for pin, i in inputs {
		put(t, "  net %s([J%d.%d, U%d.%d])", fresh(t, labels[i]), j, rows[i], u, pin)
	}
	put(t, "  net %s([U%d.14, C%d.1])", fresh(t, "VINT"), u, c + 2)
	put(t, "  net %s([U%d.2, J%d.1], w=0.4)", fresh(t, "AOUT1"), u, j + 1)
	put(t, "  net %s([U%d.4, J%d.2], w=0.4)", fresh(t, "AOUT2"), u, j + 1)
	put(t, "  net %s([U%d.7, J%d.2], w=0.4)", fresh(t, "BOUT1"), u, j + 2)
	put(t, "  net %s([U%d.5, J%d.1], w=0.4)", fresh(t, "BOUT2"), u, j + 2)
	put(t, "  zone(%s, layer=bottom)", gnd)
	put(t, "}}")
}
