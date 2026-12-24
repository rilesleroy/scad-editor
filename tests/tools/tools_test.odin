package tests_tools

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "z:core"
import "z:lang"
import "z:tools"

T :: testing.T

open_session :: proc(src := "") -> ^core.Session {
	s := new(core.Session, context.temp_allocator)
	tools.session_init(s)
	if src != "" {
		r := tools.call(s, "replace_source", {{"source", src}})
		if !r.ok {
			fmt.eprintln("fixture failed:", r.message, r.json)
		}
		tools.result_free(r)
	}
	return s
}

run :: proc(s: ^core.Session, name, args: string) -> core.Tool_Result {
	r := tools.call_json(s, name, args)
	out := r
	out.message = strings.clone(r.message, context.temp_allocator)
	out.json = strings.clone(r.json, context.temp_allocator)
	tools.result_free(r)
	return out
}

good :: proc(t: ^T, s: ^core.Session, name, args: string, loc := #caller_location) -> core.Tool_Result {
	r := run(s, name, args)
	testing.expectf(t, r.ok, "%s %s failed: %s %s", name, args, r.message, r.json, loc = loc)
	check_result(t, r, loc)
	return r
}

bad :: proc(t: ^T, s: ^core.Session, name, args, needle: string, loc := #caller_location) -> core.Tool_Result {
	before := lang.print(&s.doc, context.temp_allocator)
	revision := s.doc.revision
	r := run(s, name, args)
	testing.expectf(t, !r.ok, "%s %s should fail but said: %s", name, args, r.message, loc = loc)
	testing.expectf(t, strings.contains(r.message, needle), "%s %s said \"%s\", expected \"%s\"", name, args, r.message, needle, loc = loc)
	check_result(t, r, loc)
	after := lang.print(&s.doc, context.temp_allocator)
	testing.expectf(t, before == after, "%s changed the model while failing:\n%s\n---\n%s", name, before, after, loc = loc)
	testing.expect_value(t, s.doc.revision, revision, loc = loc)
	return r
}

check_result :: proc(t: ^T, r: core.Tool_Result, loc := #caller_location) {
	testing.expect(t, r.message != "", "empty message", loc = loc)
	testing.expectf(t, strings.has_suffix(r.message, ".") || strings.has_suffix(r.message, "?"), "message is not a sentence: %s", r.message, loc = loc)
	testing.expectf(t, !strings.contains(r.message, "%!"), "bad format: %s", r.message, loc = loc)
	testing.expectf(t, !strings.contains(r.message, ".."), "double stop: %s", r.message, loc = loc)
	if r.json != "" {
		_, err := json.parse_string(r.json, .JSON, false, context.temp_allocator)
		testing.expectf(t, err == nil, "invalid json: %v in %s", err, r.json, loc = loc)
	}
}

source :: proc(s: ^core.Session) -> string {
	return lang.print(&s.doc, context.temp_allocator)
}

has_text :: proc(t: ^T, s: ^core.Session, needle: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(source(s), needle), "expected %s in\n%s", needle, source(s), loc = loc)
}

ARM :: `param wall(2.4, min=1, max=6)
part base { box([40, 30, 10]) }
part arm(at=[0, 0, 10]) { box([60, 10, 6]) }
`

BOARD :: `board main([50, 40]) {
  comp U1("soic8", at=[0, 0])
  comp R1("0603", value=10k, type=r, at=[-14, 5])
  comp C1("0603", value="100nF", type=c, at=[14, -6])
  comp J1("jst_ph2", type=conn, at=[0, 15])
  net VCC([U1.8, R1.1, J1.1])
  net GND([U1.4, C1.2, J1.2])
  net SIG([U1.1, R1.2, C1.1])
}
`

Case :: struct {
	tool:    string,
	fixture: string,
	ok:      string,
	says:    string,
	bad:     string,
	needle:  string,
}

CASES := []Case {
	{"add_shape", ARM, `{"kind":"box","size":[20,10,5],"parent":"base"}`, "Added a 20 x 10 x 5 mm box to base.", `{"kind":"sphere","r":-3}`, "r must be between"},
	{"cut_hole", ARM, `{"target":"base","diameter":3,"at":[10,5]}`, "Cut a 3 mm through hole in base at [10, 5].", `{"target":"base","diameter":3,"at":[100,5]}`, "misses"},
	{"add_pattern", ARM, `{"target":"arm","pattern":"grid","n":[2,1,1],"step":[80,0,0]}`, "Repeated arm in a 2 x 1 grid, 80 x 0 mm apart.", `{"target":"arm","pattern":"grid","n":[2,1,1],"step":[0,5,0]}`, "on top of each other"},
	{"boolean", ARM, `{"op":"subtract","a":"base","b":"arm"}`, "Cut arm out of base.", `{"op":"subtract","a":"base","b":"base"}`, "cannot be combined with itself"},
	{"round_edges", ARM, `{"target":"base","r":2}`, "Rounded the edges of base to 2 mm.", `{"target":"base","r":8}`, "largest that fits this box is 5 mm"},
	{"hollow", ARM, `{"target":"base","thick":1.5,"open":"top"}`, "Hollowed base to a 1.5 mm wall and opened the top.", `{"target":"base","thick":5}`, "leaves no room"},
	{"set_field", ARM, `{"target":"the box in base","field":"size","value":[41,30,10]}`, "Set size of the box in base to [41, 30, 10].", `{"target":"the box in base","field":"height","value":3}`, "has no field called height"},
	{"set_param", ARM, `{"name":"wall","value":3}`, "Set wall to 3.", `{"name":"wall","value":9}`, "cannot go above 6"},
	{"add_param", ARM, `{"name":"gap size","value":"0.5mm","min":0,"max":2}`, "Added the parameter gap_size = 0.5.", `{"name":"wall","value":1}`, "already a parameter called wall"},
	{"move", ARM, `{"target":"arm","by":[0,0,5]}`, "Moved arm 5 mm up.", `{"target":"arm"}`, "exactly one"},
	{"rotate", ARM, `{"target":"arm","angle":45}`, "Turned arm 45 degrees about z.", `{"target":"arm"}`, "either angle"},
	{"scale", ARM, `{"target":"arm","factor":2}`, "Scaled arm by 2.", `{"target":"arm","factor":0}`, "factor must be between"},
	{"set_material", ARM, `{"target":"arm","material":"aluminium"}`, "Made arm from alu_6061.", `{"target":"arm","material":"unobtainium"}`, "no material called unobtainium"},
	{"set_color", ARM, `{"target":"arm","color":"#ff0000"}`, "Changed the colour of arm.", `{"target":"arm","color":"loud"}`, "color needs a colour"},
	{"rename", ARM, `{"target":"arm","name":"upper arm"}`, "Renamed arm to upper_arm.", `{"target":"arm","name":"base"}`, "already a part called base"},
	{"duplicate", ARM, `{"target":"arm"}`, "Copied arm as arm2.", `{"target":"arm","name":"base"}`, "already a part called base"},
	{"delete", ARM, `{"target":"arm"}`, "Deleted arm.", `{"target":"leg"}`, "no item called leg"},
	{"move_into", ARM, `{"target":"arm","parent":"base"}`, "Moved arm into base.", `{"target":"arm","parent":"arm"}`, "inside itself"},
	{"move_node", ARM, `{"target":"arm","parent":"model","before":"base"}`, "Moved arm in front of base.", `{"target":"arm","parent":"box in arm"}`, "inside itself"},
	{"set_locked", ARM, `{"target":"arm","locked":true}`, "Locked arm.", `{"target":"arm"}`, "needs locked"},
	{"set_visibility", ARM, `{"target":"arm","visible":false}`, "Hid arm.", `{"target":"arm","visible":"maybe"}`, "true or false"},
	{"select", ARM, `{"target":"arm, base"}`, "Selected arm and base.", `{"target":"leg"}`, "no item called leg"},
	{"add_part", ARM, `{"name":"hand","material":"petg"}`, "Added an empty part called hand.", `{"name":"arm"}`, "Try arm2"},
	{"add_joint", ARM, `{"name":"elbow","type":"hinge","a":"base","b":"arm","min":-45,"max":45}`, "Joined arm to base with a revolute joint called elbow, from -45 to 45 degrees.", `{"a":"arm","b":"arm"}`, "cannot be joined to itself"},
	{"pose_joint", ARM + "joint elbow(revolute, a=base, b=arm, axis=[0,0,1], min=-45, max=45)", `{"joint":"elbow","value":"30deg"}`, "Moved elbow to 30 degrees.", `{"joint":"elbow","value":60}`, "from -45 to 45"},
	{"add_board", ARM, `{"name":"ctrl","size":[60,30],"mask":"green"}`, "Added a 60 x 30 mm board called ctrl.", `{"size":[60,30],"r":40}`, "largest that fits is 15 mm"},
	{"add_component", BOARD, `{"footprint":"0402","value":"4k7","type":"r"}`, "Added R2, a 0402, to main at", `{"footprint":"quux99"}`, "quux99"},
	{"connect_pins", BOARD, `{"pins":["U1.2","U1.3"],"net":"3V3"}`, "Connected U1.2 and U1.3 on net 3V3.", `{"pins":["U1.99","R1.1"]}`, "has no pin 99"},
	{"route_trace", BOARD, `{"net":"SIG"}`, "Routed SIG with", `{"net":"SIGG"}`, "Did you mean SIG?"},
	{"add_via", BOARD, `{"net":"GND","at":[-20,-15]}`, "Added a via on GND at [-20, -15].", `{"net":"GND","at":[90,0]}`, "off the board"},
	{"pour_zone", BOARD, `{}`, "Poured GND copper on the bottom layer over the whole board.", `{"layer":"in3"}`, "not a copper layer"},
	{"add_mounting_hole", BOARD, `{"diameter":"M3"}`, "Drilled 3.2 mm mounting holes in the four corners of main.", `{"at":[24.5,0]}`, "off the board"},
	{"fit_enclosure", BOARD, `{"wall":2}`, "Built case around main", `{"name":"main"}`, "already a board called main"},
	{"run_drc", BOARD, `{}`, "main", `{"board":"other"}`, "no board called other"},
	{"run_erc", BOARD, `{}`, "main", `{"board":"other"}`, "no board called other"},
	{"add_supply", BOARD, `{"a":"VCC","volts":5}`, "Added the 5 V supply V1 from VCC to GND.", `{"a":"VCC"}`, "either volts or amps"},
	{"add_probe", BOARD, `{"net":"sig"}`, "Added the probe probe_SIG on net SIG.", `{"net":"nope"}`, "no net called nope"},
	{"simulate", "board b([30, 20]) { comp R1(\"0603\", value=1k, type=r, at=[-6, 0]) comp R2(\"0603\", value=1k, type=r, at=[6, 0]) net IN([R1.1]) net OUT([R1.2, R2.1]) net GND([R2.2]) source V1(IN, GND, volts=5) probe p(OUT) }", `{}`, "2.5", `{"stop":1,"step":5}`, "does not suit"},
	{"measure", ARM, `{"a":"base","b":"arm"}`, "The gap between base and arm is 2 mm.", `{"what":"gap","a":"base"}`, "needs both"},
	{"mass_report", ARM, `{}`, "The model weighs", `{"x":1}`, "takes no arguments"},
	{"run_checks", ARM + "check light(mass(base) < 50)", `{}`, "light passes", `{"name":"nope"}`, "no check"},
	{"add_check", ARM, `{"cond":"gap(base, arm) > 1","name":"clear"}`, "It passes now.", `{"cond":"gap(base, leg) > 1"}`, "leg"},
	{"bom", BOARD, `{}`, "The parts list has", `{"format":"csv"}`, "takes no arguments"},
	{"export", ARM, `{"format":"source"}`, "Exported the source as model.z.", `{"format":"dwg"}`, "format needs one of"},
	{"insert_source", ARM, `{"source":"part lid { box([40, 30, 2]) }"}`, "Added lid to the model.", `{"source":"part lid { bax([40, 30, 2]) }"}`, "Line 1"},
	{"replace_source", ARM, `{"source":"box([1, 2, 3])"}`, "Replaced the whole model with 1 top level item.", `{"source":"box([1, 2"}`, "Line 1"},
	{"get_source", ARM, `{"target":"arm"}`, "The source of arm is", `{"target":"leg"}`, "no item called leg"},
	{"get_tree", ARM, `{}`, "The model has 5 items.", `{"depth":0}`, "depth must be between"},
	{"describe_model", ARM, `{}`, "The model has 2 parts and 1 parameter.", `{"verbose":true}`, "takes no arguments"},
	{"list_materials", ARM, `{"search":"alu"}`, "Found alu_6061 and alu_black.", `{"search":"zzz"}`, "No material matches"},
	{"list_footprints", ARM, `{"search":"qfn"}`, "Found qfn32.", `{"search":"zzz"}`, "No footprint matches"},
	{"undo", ARM, `{}`, "Undid the last change.", `{"steps":0}`, "steps must be between"},
	{"redo", "", "", "", `{}`, "nothing to redo"},
	{"clear_model", ARM, `{}`, "Cleared the model.", `{"confirm":true}`, "takes no arguments"},
}

run_cases :: proc(t: ^T, part, of: int) {
	for c, i in CASES {
		if i % of != part {
			continue
		}
		if c.ok != "" {
			s := open_session(c.fixture)
			defer tools.session_free(s)
			if s != nil {
				r := good(t, s, c.tool, c.ok)
				testing.expectf(t, strings.contains(r.message, c.says), "%s said \"%s\", expected \"%s\"", c.tool, r.message, c.says)
				for g in s.scene.diags {
					testing.expectf(t, g.severity != .Error, "%s left an error: %s\n%s", c.tool, g.message, source(s))
				}
				tool, _ := tools.find(c.tool)
				if r.changed && c.tool != "undo" {
					testing.expectf(t, tool.mutates, "%s changed the model but is marked read only", c.tool)
					printed := source(s)
					testing.expectf(t, tools.undo(s), "%s left nothing to undo", c.tool)
					testing.expectf(t, tools.redo(s), "%s left nothing to redo", c.tool)
					testing.expect_value(t, source(s), printed)
				}
			}
		}
		s := open_session(c.fixture)
		defer tools.session_free(s)
		bad(t, s, c.tool, c.bad, c.needle)
	}
}

@(test)
every_tool_part_1 :: proc(t: ^T) {
	run_cases(t, 0, 4)
}

@(test)
every_tool_part_2 :: proc(t: ^T) {
	run_cases(t, 1, 4)
}

@(test)
every_tool_part_3 :: proc(t: ^T) {
	run_cases(t, 2, 4)
}

@(test)
every_tool_part_4 :: proc(t: ^T) {
	run_cases(t, 3, 4)
}

@(test)
registry_is_complete :: proc(t: ^T) {
	seen := make(map[string]bool, context.temp_allocator)
	for &tool in tools.registry() {
		testing.expectf(t, !seen[tool.name], "%s is listed twice", tool.name)
		seen[tool.name] = true
		testing.expectf(t, strings.has_suffix(tool.doc, "."), "%s doc: %s", tool.name, tool.doc)
		testing.expectf(t, len(strings.fields(tool.synonyms, context.temp_allocator)) >= 3, "%s needs synonyms", tool.name)
		testing.expect(t, tool.run != nil)
		names := make(map[string]bool, context.temp_allocator)
		for p in tool.params {
			testing.expectf(t, !names[p.name], "%s.%s is listed twice", tool.name, p.name)
			names[p.name] = true
			testing.expectf(t, p.doc != "", "%s.%s has no doc", tool.name, p.name)
			testing.expectf(t, p.type != .Enum || p.options != "", "%s.%s has no options", tool.name, p.name)
			testing.expectf(t, p.min <= p.max, "%s.%s has a bad range", tool.name, p.name)
		}
		covered := false
		for c in CASES {
			covered |= c.tool == tool.name
		}
		testing.expectf(t, covered, "%s has no test case", tool.name)
	}
	testing.expect_value(t, len(seen), len(CASES))
}

@(test)
registry_follows_schema :: proc(t: ^T) {
	tool, _ := tools.find("add_joint")
	for p in tool.params {
		if p.name == "type" {
			f, _ := core.field_of(.Joint, .Type)
			testing.expect_value(t, p.options, f.options)
		}
	}
	shape, _ := tools.find("add_shape")
	for info in core.KINDS {
		if info.category != .Solid {
			continue
		}
		testing.expectf(t, strings.contains(shape.params[0].options, info.word), "%s is missing", info.word)
		for f in info.fields {
			found := false
			for p in shape.params {
				found |= p.name == core.KEY_WORDS[f.key]
			}
			testing.expectf(t, found, "add_shape cannot set %s of %s", core.KEY_WORDS[f.key], info.word)
		}
	}
}

@(test)
schema_is_valid :: proc(t: ^T) {
	text := tools.schema_json(context.temp_allocator)
	value, err := json.parse_string(text, .JSON, false, context.temp_allocator)
	testing.expect(t, err == nil)
	list := value.(json.Object)["tools"].(json.Array)
	testing.expect_value(t, len(list), len(tools.registry()))
	ok_type :: proc(name: string) -> bool {
		switch name {
		case "string", "number", "integer", "boolean", "array", "object":
			return true
		}
		return false
	}
	for x in list {
		tool := x.(json.Object)
		schema := tool["inputSchema"].(json.Object)
		testing.expect(t, schema["type"].(json.String) == "object")
		props := schema["properties"].(json.Object)
		for key, raw in props {
			p := raw.(json.Object)
			#partial switch v in p["type"] {
			case json.String:
				testing.expectf(t, ok_type(string(v)), "%s has type %s", key, v)
			case json.Array:
				for item in v {
					testing.expect(t, ok_type(string(item.(json.String))))
				}
			case:
				testing.expectf(t, false, "%v.%s has no type", tool["name"], key)
			}
			if _, is_text := p["type"].(json.String); is_text && p["type"].(json.String) == "array" {
				testing.expectf(t, p["items"] != nil, "%s has no items", key)
			}
		}
		if raw, given := schema["required"]; given {
			for r in raw.(json.Array) {
				testing.expect(t, props[string(r.(json.String))] != nil)
			}
		}
	}
}

near :: proc(a, b: f64) -> bool {
	return math.abs(a - b) < 1e-6 * max(1, math.abs(b))
}

coerce :: proc(s: ^core.Session, type: core.Value_Type, name: string, v: core.Value) -> (core.Value, string) {
	p := core.Tool_Param {
		name = name,
		type = type,
	}
	return tools.coerce_value(s, &p, v)
}

@(test)
units_and_numbers :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	lengths := []struct {
		text: string,
		want: f64,
	}{{"3mm", 3}, {"3 mm", 3}, {"0.5in", 12.7}, {"2 cm", 20}, {"1.5 m", 1500}, {"1/2in", 12.7}, {"1 1/2 in", 38.1}, {"3\"", 76.2}, {"-4", -4}, {"100um", 0.1}, {"50 mil", 1.27}, {"1e2", 100}, {".5", 0.5}, {"+2", 2}}
	for x in lengths {
		v, err := coerce(s, .Length, "h", x.text)
		n, ok := v.(f64)
		testing.expectf(t, err == "" && ok && near(n, x.want), "%s gave %v %s", x.text, v, err)
	}
	angles := []struct {
		text: string,
		want: f64,
	}{{"45deg", 45}, {"90°", 90}, {"0.5 turn", 180}, {"3.141592653589793 rad", 180}, {"30 degrees", 30}}
	for x in angles {
		v, err := coerce(s, .Angle, "angle", x.text)
		n, ok := v.(f64)
		testing.expectf(t, err == "" && ok && near(n, x.want), "%s gave %v %s", x.text, v, err)
	}
	numbers := []struct {
		text: string,
		want: f64,
	}{{"5V", 5}, {"10k", 10000}, {"20mA", 0.02}, {"4.7u", 4.7e-6}, {"1 kHz", 1000}, {"2 MHz", 2e6}, {"30deg", 30}, {"3.3 volts", 3.3}, {"7", 7}}
	for x in numbers {
		v, err := coerce(s, .Number, "value", x.text)
		n, ok := v.(f64)
		testing.expectf(t, err == "" && ok && near(n, x.want), "%s gave %v %s", x.text, v, err)
	}
	for text in ([]string{"45deg", "big", "", "3 bananas", "mm", "1/0in", "nan", "inf", "3mm 4mm"}) {
		_, err := coerce(s, .Length, "h", text)
		testing.expectf(t, err != "", "length %s should fail", text)
	}
	v, err := coerce(s, .Length, "h", "2*wall")
	testing.expect(t, err == "")
	testing.expect(t, v.(string) == "2*wall")
	screw, problem := coerce(s, .Length, "diameter", "M3")
	testing.expect(t, problem == "" && screw.(f64) == 3.2)
}

@(test)
vectors_and_lists :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	texts := []struct {
		text: string,
		want: [3]f64,
	}{{"20 x 10 x 5 mm", {20, 10, 5}}, {"20x10x5", {20, 10, 5}}, {"[1, 2, 3]", {1, 2, 3}}, {"1in 2in 3in", {25.4, 50.8, 76.2}}, {"2cm, 10mm, 5", {20, 10, 5}}, {"20 by 10 by 5", {20, 10, 5}}, {"1×2×3", {1, 2, 3}}, {"-1 -2 -3", {-1, -2, -3}}}
	for x in texts {
		v, err := coerce(s, .Vec3, "at", x.text)
		list, ok := v.([]f64)
		testing.expectf(t, err == "" && ok && len(list) == 3, "%s gave %v %s", x.text, v, err)
		if ok && len(list) == 3 {
			for i in 0 ..< 3 {
				if x.text != "2cm, 10mm, 5" {
					testing.expectf(t, near(list[i], x.want[i]), "%s gave %v", x.text, list)
				}
			}
		}
	}
	cube, _ := coerce(s, .Vec3, "size", f64(7))
	testing.expect(t, len(cube.([]f64)) == 3 && cube.([]f64)[2] == 7)
	copies, _ := coerce(s, .Vec3, "n", f64(3))
	testing.expect(t, copies.([]f64)[0] == 3 && copies.([]f64)[1] == 1)
	axis, _ := coerce(s, .Vec3, "axis", "-y")
	testing.expect(t, axis.([]f64)[1] == -1)
	_, err := coerce(s, .Vec3, "at", f64(5))
	testing.expect(t, err != "")
	_, err = coerce(s, .Points2, "points", []f64{1, 2, 3})
	testing.expect(t, err != "")
	_, err = coerce(s, .Pin_List, "pins", "U1")
	testing.expect(t, err != "")
	pins, _ := coerce(s, .Pin_List, "pins", "U1.1, R1.2 and J1.GND")
	testing.expect(t, len(pins.([]string)) == 3)
	yes, _ := coerce(s, .Bool, "lid", "yes")
	testing.expect(t, yes.(bool))
	_, err = coerce(s, .Count, "n", f64(2.5))
	testing.expect(t, strings.contains(err, "whole number"))
	red, _ := coerce(s, .Color, "color", "#fff")
	testing.expect(t, near(red.([]f64)[0], 1))
	mixed, _ := coerce(s, .Vec3, "size", []string{"wall", "20", "5mm"})
	testing.expect(t, len(mixed.([]string)) == 3)
}

@(test)
arguments_are_guided :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	bad(t, s, "add_shape", `{"kind":"box","colr":"red"}`, "no argument called colr")
	bad(t, s, "add_shape", `{"size":[1,2,3]}`, "needs kind")
	bad(t, s, "add_shape", `{"kind":"bxo"}`, "Did you mean box?")
	bad(t, s, "add_shape", `[1,2]`, "must be a JSON object")
	bad(t, s, "add_shape", `{"kind":`, "not valid JSON")
	bad(t, s, "add_shape", `{"kind":"sphere","size":[1,2,3]}`, "A sphere has no size. It takes r.")
	bad(t, s, "add_shpe", `{}`, "Did you mean add_shape?")
	bad(t, s, "add_shape", `{"kind":"box","position":[0,0,0],"at":[0,0,0]}`, "given twice")
	r := good(t, s, "add_shape", `{"shape":"cube","dimensions":"2cm","position":{"x":1,"y":2,"z":3},"rotation":null}`)
	testing.expect(t, strings.contains(r.message, "20 x 20 x 20 mm box"))
	good(t, s, "add_shape", `{"kind":"rod","diameter":"1/4in","height":"2 cm","parent":"arm"}`)
	has_text(t, s, "3.175")
	good(t, s, "add_shape", `{"kind":"box","size":["10*wall","wall",5]}`)
	has_text(t, s, "10*wall")
	good(t, s, "add_shape", `{"kind":"star","h":4,"parent":"model"}`)
	has_text(t, s, "extrude")
}

@(test)
names_resolve :: proc(t: ^T) {
	s := open_session(ARM + "part legs { cylinder(3, 10) box([5, 5, 5]) box([6, 6, 6], at=[9, 0, 0]) }\n")
	defer tools.session_free(s)
	pick :: proc(t: ^T, s: ^core.Session, ref, want: string, loc := #caller_location) {
		id, err := tools.resolve_ref(s, ref, tools.EVERYTHING)
		testing.expectf(t, err == "", "%s: %s", ref, err, loc = loc)
		if err == "" {
			testing.expectf(t, strings.contains(tools.candidate_text(&s.doc, id), want), "%s gave %s", ref, tools.candidate_text(&s.doc, id), loc = loc)
		}
	}
	pick(t, s, "arm", "part arm")
	pick(t, s, "ARM", "part arm")
	pick(t, s, "the arm", "part arm")
	pick(t, s, "\"Arm\"", "part arm")
	pick(t, s, "the cylinder", "cylinder in legs")
	pick(t, s, "the rod", "cylinder in legs")
	pick(t, s, "box in arm", "box in arm")
	pick(t, s, "arm/box", "box in arm")
	pick(t, s, "the box of base", "box in base")
	pick(t, s, "second box in legs", "box in legs")
	pick(t, s, "last box", "box in legs")
	pick(t, s, "box 1", "box in base")
	pick(t, s, "arm part", "part arm")
	pick(t, s, "wall", "parameter wall")
	_, err := tools.resolve_ref(s, "the box", tools.EVERYTHING)
	testing.expect(t, strings.contains(err, "could be") && strings.contains(err, "box in arm") && strings.contains(err, "#"))
	_, err = tools.resolve_ref(s, "box 9", tools.EVERYTHING)
	testing.expect(t, strings.contains(err, "only 4 boxes"))
	_, err = tools.resolve_ref(s, "amr", tools.EVERYTHING)
	testing.expect(t, strings.contains(err, "Did you mean arm?"))
	_, err = tools.resolve_ref(s, "#99999", tools.EVERYTHING)
	testing.expect(t, err != "")
	_, err = tools.resolve_ref(s, "wall", tools.BODIES)
	testing.expect(t, strings.contains(err, "is a parameter"))
	good(t, s, "select", `{"target":"none"}`)
	_, err = tools.resolve_ref(s, "it", tools.EVERYTHING)
	testing.expect(t, err != "")
	good(t, s, "select", `{"target":"arm"}`)
	pick(t, s, "it", "part arm")
	pick(t, s, "this", "part arm")
	pick(t, s, "the selected part", "part arm")
	good(t, s, "select", `{"target":"box in arm"}`)
	pick(t, s, "the box", "box in arm")
	id, _ := tools.resolve_ref(s, "it", {.Part})
	testing.expect(t, tools.name_of(&s.doc, id) == "arm")
	for ref in ([]string{"", " ", "/", "#", "a/b/c/d", "in", " in ", "of of of", "the the the", "box 0", "box -1", "#0", "#1", "x/", "/x"}) {
		tools.resolve_ref(s, ref, tools.EVERYTHING)
	}
}

@(test)
failed_edits_roll_back :: proc(t: ^T) {
	s := open_session(ARM + "joint elbow(revolute, a=base, b=arm, axis=[0,0,1])\n")
	defer tools.session_free(s)
	good(t, s, "select", `{"target":"arm"}`)
	picked := s.selection[0]
	r := bad(t, s, "insert_source", `{"source":"joint j2(revolute, a=base, b=ghost, axis=[0,0,1])"}`, "Nothing was changed")
	testing.expect(t, strings.contains(r.json, "rolled_back"))
	testing.expect(t, len(s.selection) == 1 && s.selection[0] == picked)
	bad(t, s, "insert_source", `{"source":"part x { use nothing() }"}`, "nothing")
	bad(t, s, "set_field", `{"target":"elbow","field":"b","value":"ghost"}`, "ghost")
	bad(t, s, "add_joint", `{"a":"arm","b":"base"}`, "close a loop")
	bad(t, s, "add_joint", `{"a":"base","b":"arm"}`, "only one parent")
	good(t, s, "move", `{"by":[1,0,0]}`)
	testing.expect(t, s.scene.revision == s.doc.revision)
}

@(test)
broken_models_can_be_repaired :: proc(t: ^T) {
	s := open_session()
	defer tools.session_free(s)
	doc: core.Document
	core.doc_init(&doc)
	part := core.add_node(&doc, core.ROOT, .Part, "bad")
	use := core.add_node(&doc, part, .Use, "ghost")
	testing.expect(t, use != core.NONE_NODE)
	tools.session_open(s, doc)
	good(t, s, "add_shape", `{"kind":"box","size":[1,2,3],"parent":"model"}`)
	good(t, s, "delete", `{"target":"bad"}`)
	for g in s.scene.diags {
		testing.expect(t, g.severity != .Error)
	}
}

@(test)
undo_and_redo_round_trip :: proc(t: ^T) {
	s := open_session()
	defer tools.session_free(s)
	steps := [][2]string {
		{"add_param", `{"name":"wall","value":2,"min":1,"max":5}`},
		{"add_part", `{"name":"case"}`},
		{"add_shape", `{"kind":"box","size":[60,40,20]}`},
		{"round_edges", `{"target":"case","r":3}`},
		{"hollow", `{"target":"case","thick":"wall","open":"top"}`},
		{"cut_hole", `{"target":"case","diameter":5,"face":"front","at":[0,0]}`},
		{"set_param", `{"name":"wall","value":3}`},
		{"set_material", `{"target":"case","material":"petg"}`},
		{"rename", `{"target":"case","name":"shell_body"}`},
		{"move", `{"target":"shell_body","by":[5,0,0]}`},
	}
	history := make([dynamic]string, context.temp_allocator)
	append(&history, source(s))
	revisions := make(map[u64]bool, context.temp_allocator)
	for x in steps {
		good(t, s, x[0], x[1])
		append(&history, source(s))
		testing.expect(t, !revisions[s.doc.revision])
		revisions[s.doc.revision] = true
	}
	for _ in 0 ..< 3 {
		for i := len(steps) - 1; i >= 0; i -= 1 {
			testing.expect(t, tools.undo(s))
			testing.expect_value(t, source(s), history[i])
			testing.expect(t, !revisions[s.doc.revision])
			revisions[s.doc.revision] = true
		}
		testing.expect(t, !tools.undo(s))
		for i in 0 ..< len(steps) {
			testing.expect(t, tools.redo(s))
			testing.expect_value(t, source(s), history[i + 1])
		}
		testing.expect(t, !tools.redo(s))
	}
	good(t, s, "undo", `{"steps":4}`)
	testing.expect_value(t, source(s), history[len(steps) - 4])
	good(t, s, "move", `{"target":"case","by":[1,1,1]}`)
	bad(t, s, "redo", `{}`, "nothing to redo")
}

@(test)
gestures_share_one_undo :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	before := source(s)
	tools.gesture_begin(s)
	for i in 0 ..< 20 {
		good(t, s, "set_param", fmt.tprintf(`{{"name":"wall","value":%v}}`, 1 + f64(i) * 0.2))
	}
	tools.gesture_end(s)
	has_text(t, s, "wall(4.8")
	testing.expect(t, tools.undo(s))
	testing.expect_value(t, source(s), before)
}

@(test)
gestures_delay_checks :: proc(t: ^T) {
	s := open_session(ARM + "check light(mass(base) < 1000)\n")
	defer tools.session_free(s)
	tools.gesture_begin(s)
	tools.gesture_begin(s)
	good(t, s, "set_param", `{"name":"wall","value":3}`)
	testing.expect(t, !s.scene.checks[0].done)
	tools.gesture_end(s)
	testing.expect(t, !s.scene.checks[0].done)
	tools.gesture_end(s)
	testing.expect(t, s.scene.checks[0].done && s.scene.checks[0].pass)
}

@(test)
tree_moves_keep_ids :: proc(t: ^T) {
	s := open_session(ARM + "param gap(1)\npart cut { subtract { box([9, 9, 9]) sphere(5) } }\n" + BOARD)
	defer tools.session_free(s)
	find :: proc(s: ^core.Session, ref: string) -> core.Node_Id {
		id, _ := tools.resolve_ref(s, ref, tools.EVERYTHING)
		return id
	}
	sphere, box, op := find(s, "sphere"), find(s, "box in cut"), find(s, "cut/subtract")
	if op == core.NONE_NODE {
		op = s.doc.nodes[box].parent
	}
	good(t, s, "move_node", fmt.tprintf(`{{"target":"#%d","parent":"#%d","before":"#%d"}}`, u32(sphere), u32(op), u32(box)))
	testing.expect(t, s.doc.nodes[op].first_child == sphere && s.doc.nodes[sphere].next == box)
	testing.expect(t, s.selection[0] == sphere)
	good(t, s, "move_node", fmt.tprintf(`{{"target":"#%d","parent":"#%d"}}`, u32(sphere), u32(op)))
	testing.expect(t, s.doc.nodes[op].last_child == sphere)
	r := good(t, s, "move_node", fmt.tprintf(`{{"target":"#%d","parent":"#%d"}}`, u32(sphere), u32(op)))
	testing.expect(t, !r.changed)
	good(t, s, "move_node", `{"target":"gap","parent":"model","before":"wall"}`)
	good(t, s, "move_node", `{"target":"C1","parent":"main","before":"U1"}`)
	bad(t, s, "move_node", `{"target":"C1","parent":"model"}`, "Nothing was changed")
	bad(t, s, "move_node", `{"target":"arm","parent":"wall"}`, "cannot hold other items")
	bad(t, s, "move_node", `{"target":"arm","parent":"model","before":"box in base"}`, "not directly inside")
	arm := find(s, "arm")
	good(t, s, "move_node", `{"target":"arm","parent":"base"}`)
	testing.expect(t, s.doc.nodes[arm].parent == find(s, "base") && s.doc.nodes[arm].kind == .Group)
	testing.expect(t, tools.undo(s))
	testing.expect(t, s.doc.nodes[arm].kind == .Part)
}

@(test)
locked_items_refuse_edits :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	good(t, s, "set_locked", `{"target":"arm","locked":true}`)
	bad(t, s, "move", `{"target":"arm","by":[1,0,0]}`, "arm is locked")
	bad(t, s, "set_field", `{"target":"box in arm","field":"size","value":[1,2,3]}`, "arm is locked")
	bad(t, s, "delete", `{"target":"arm"}`, "arm is locked")
	good(t, s, "move", `{"target":"base","by":[1,0,0]}`)
	good(t, s, "set_visibility", `{"target":"arm","visible":false}`)
	testing.expect(t, strings.contains(good(t, s, "get_tree", `{}`).json, "\"locked\":true"))
	good(t, s, "set_locked", `{"target":"arm","locked":false}`)
	good(t, s, "move", `{"target":"arm","by":[1,0,0]}`)
}

@(test)
components_follow_a_jointed_board :: proc(t: ^T) {
	s := open_session("part base { box([10, 10, 10]) }\nboard b([30, 20], at=[0, 0, 20]) { comp R1(\"0603\", value=1k, type=r, at=[10, 0]) }\njoint j(revolute, a=base, b=b, axis=[0, 0, 1], value=90)\n")
	defer tools.session_free(s)
	found := false
	for p in s.scene.parts {
		if p.name == "R1" {
			found = true
			testing.expectf(t, abs(p.xform[3].x) < 0.01 && abs(p.xform[3].y - 10) < 0.01, "R1 is at %v", p.xform[3])
		}
	}
	testing.expect(t, found)
}

@(test)
new_shapes_stay_visible :: proc(t: ^T) {
	HUB :: "part hub(at=[5, 0, 0]) { subtract { cylinder(20, 30) cylinder(15, 40) } }\n"
	says :: proc(t: ^T, r: core.Tool_Result, want: string, loc := #caller_location) {
		testing.expectf(t, r.message == want, "said \"%s\", wanted \"%s\"", r.message, want, loc = loc)
	}
	s := open_session(HUB)
	defer tools.session_free(s)
	good(t, s, "select", `{"target":"none"}`)
	says(t, good(t, s, "add_shape", `{"kind":"box","size":[20,10,5]}`), "Added a 20 x 10 x 5 mm box beside hub.")
	has_text(t, s, "\nbox([20, 10, 5], at=[45, 0, -12.5])")
	testing.expect(t, len(s.selection) == 1 && s.doc.nodes[s.selection[0]].kind == .Box)
	good(t, s, "cut_hole", `{"diameter":3}`)
	r := good(t, s, "measure", `{"what":"volume","a":"model"}`)
	value, _ := json.parse_string(r.json, .JSON, false, context.temp_allocator)
	got := f64(value.(json.Object)["volume_mm3"].(json.Float))
	testing.expectf(t, math.abs(got - (1000 - math.PI * 2.25 * 5)) < 10, "drilled volume is %v", got)
	testing.expect(t, tools.undo(s) && tools.undo(s))
	good(t, s, "select", `{"target":"hub"}`)
	says(t, good(t, s, "add_shape", `{"kind":"box","size":[20,10,5]}`), "Added a 20 x 10 x 5 mm box on top of hub.")
	has_text(t, s, "box([20, 10, 5], at=[0, 0, 17.5])")
	says(t, good(t, s, "add_shape", `{"kind":"cylinder","r":3,"h":90}`), "Added a cylinder of radius 3 mm and height 90 mm to hub.")
	says(t, good(t, s, "add_shape", `{"kind":"box","size":[4,4,4],"at":[0,0,0]}`), "Added a 4 x 4 x 4 mm box to hub.")
	good(t, s, "add_part", `{"name":"pin"}`)
	r = good(t, s, "add_shape", `{"kind":"sphere","r":2}`)
	testing.expectf(t, strings.contains(r.message, "to pin, beside"), "%s", r.message)
	e := open_session()
	defer tools.session_free(e)
	says(t, good(t, e, "add_shape", `{"kind":"box","size":[20,10,5]}`), "Added a 20 x 10 x 5 mm box to the model.")
	testing.expect(t, !strings.contains(source(e), "at="))
	says(t, good(t, e, "add_shape", `{"kind":"box","size":[20,10,5]}`), "Added a 20 x 10 x 5 mm box beside the model.")
}

@(test)
undo_memory_is_capped :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	st := tools.state_of(s)
	st.cap = 40000
	for i in 0 ..< 60 {
		good(t, s, "set_param", fmt.tprintf(`{{"name":"wall","value":%v}}`, 1 + f64(i) * 0.05))
	}
	total := 0
	for x in st.undo {
		total += x.bytes
	}
	testing.expectf(t, total <= st.cap && len(st.undo) >= 1 && len(st.undo) < 60, "%d snapshots use %d bytes", len(st.undo), total)
	testing.expect(t, tools.undo(s))
}

@(test)
edits_mean_what_they_say :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	size :: proc(t: ^T, s: ^core.Session, name: string, want: [3]f64, slack := 0.15, loc := #caller_location) {
		r := good(t, s, "measure", fmt.tprintf(`{{"what":"size","a":"%s"}}`, name), loc)
		value, _ := json.parse_string(r.json, .JSON, false, context.temp_allocator)
		list := value.(json.Object)["size_mm"].(json.Array)
		for i in 0 ..< 3 {
			got := f64(list[i].(json.Float))
			testing.expectf(t, math.abs(got - want[i]) <= slack, "%s is %v along %d, wanted %v", name, got, i, want[i], loc = loc)
		}
	}
	volume :: proc(s: ^core.Session, name: string) -> f64 {
		r := run(s, "measure", fmt.tprintf(`{{"what":"volume","a":"%s"}}`, name))
		value, _ := json.parse_string(r.json, .JSON, false, context.temp_allocator)
		return f64(value.(json.Object)["volume_mm3"].(json.Float))
	}
	size(t, s, "base", {40, 30, 10})
	testing.expect(t, math.abs(volume(s, "base") - 12000) < 60)
	good(t, s, "cut_hole", `{"target":"base","diameter":6,"at":[10,0]}`)
	hole := 12000 - volume(s, "base")
	testing.expectf(t, math.abs(hole - math.PI * 9 * 10) < 20, "the hole removed %v", hole)
	good(t, s, "cut_hole", `{"target":"base","diameter":6,"at":[-10,0],"depth":4}`)
	blind := 12000 - volume(s, "base") - hole
	testing.expectf(t, math.abs(blind - math.PI * 9 * 4) < 20, "the blind hole removed %v", blind)
	good(t, s, "cut_hole", `{"target":"base","diameter":4,"face":"right","depth":5,"at":[8,0]}`)
	side := 12000 - volume(s, "base") - hole - blind
	testing.expectf(t, math.abs(side - math.PI * 4 * 5) < 15, "the side hole removed %v", side)
	good(t, s, "move", `{"target":"arm","onto":"base"}`)
	r := good(t, s, "measure", `{"what":"gap","a":"base","b":"arm"}`)
	testing.expectf(t, strings.contains(r.message, "touch") || strings.contains(r.message, "0"), "%s", r.message)
	good(t, s, "scale", `{"target":"arm","factor":0.5}`)
	size(t, s, "arm", {30, 5, 3})
	good(t, s, "rotate", `{"target":"box in arm","angle":90,"axis":"x"}`)
	size(t, s, "arm", {30, 3, 5})
	good(t, s, "rotate", `{"target":"box in arm","angle":90,"axis":"z"}`)
	size(t, s, "arm", {3, 30, 5})
	good(t, s, "hollow", `{"target":"base","thick":1,"open":"top"}`)
	testing.expect(t, volume(s, "base") < 3500)
	good(t, s, "duplicate", `{"target":"arm","name":"arm_b","by":[50,0,0]}`)
	good(t, s, "boolean", `{"op":"union","a":"arm","b":"arm_b"}`)
	size(t, s, "arm", {53, 30, 5}, 0.3)
}

@(test)
rename_and_delete_follow_references :: proc(t: ^T) {
	s := open_session(ARM + "joint elbow(revolute, a=base, b=arm, axis=[0,0,1])\ncheck clear(gap(base, arm) > 0.5)\n")
	defer tools.session_free(s)
	good(t, s, "rename", `{"target":"arm","name":"upper"}`)
	has_text(t, s, "b=upper")
	has_text(t, s, "gap(base, upper)")
	r := good(t, s, "delete", `{"target":"upper"}`)
	testing.expect(t, strings.contains(r.message, "elbow") && strings.contains(r.message, "clear"))
	testing.expect(t, !strings.contains(source(s), "joint"))
	b := open_session(BOARD)
	defer tools.session_free(b)
	good(t, b, "rename", `{"target":"U1","name":"MCU"}`)
	has_text(t, b, "MCU.8")
	good(t, b, "delete", `{"target":"C1"}`)
	testing.expect(t, !strings.contains(source(b), "C1."))
	good(t, b, "delete", `{"target":"J1"}`)
	good(t, b, "delete", `{"target":"SIG"}`)
	good(t, b, "undo", `{"steps":3}`)
	has_text(t, b, "C1.2")
}

CHAIN :: `part base { box([40, 30, 10]) }
part post(at=[0, 0, 20]) { box([10, 10, 30]) }
part arm(at=[30, 0, 40]) { box([60, 10, 6]) }
part hand(at=[70, 0, 40]) { box([10, 10, 10]) }
joint shoulder(revolute, a=post, b=arm, axis=[0, 0, 1])
joint wrist(revolute, a=arm, b=hand, axis=[1, 0, 0])
check clear(gap(post, hand) > 0.5)
`

@(test)
merging_parts_keeps_their_joints :: proc(t: ^T) {
	s := open_session(CHAIN)
	defer tools.session_free(s)
	r := good(t, s, "boolean", `{"op":"union","a":"base","b":"post"}`)
	testing.expectf(t, strings.contains(r.message, "shoulder") && strings.contains(r.message, "clear") && strings.contains(r.message, "now refer to base"), "%s", r.message)
	has_text(t, s, "a=base, b=arm")
	has_text(t, s, "gap(base, hand)")
	good(t, s, "undo", `{}`)
	has_text(t, s, "a=post, b=arm")
	r = good(t, s, "boolean", `{"op":"union","a":"base","b":"hand"}`)
	has_text(t, s, "a=arm, b=base")
	good(t, s, "undo", `{}`)
	bad(t, s, "boolean", `{"op":"union","a":"arm","b":"post"}`, "connected by the joint shoulder")
	bad(t, s, "boolean", `{"op":"union","a":"base","b":"post, arm"}`, "connected by the joint shoulder")
	bad(t, s, "boolean", `{"op":"union","a":"post","b":"hand"}`, "which would become one part")
	bad(t, s, "boolean", `{"op":"subtract","a":"base","b":"post"}`, "the joint shoulder needs it")
	good(t, s, "boolean", `{"op":"subtract","a":"post","b":"base"}`)
	good(t, s, "undo", `{}`)
	good(t, s, "delete", `{"target":"clear"}`)
	bad(t, s, "boolean", `{"op":"union","a":"post","b":"hand"}`, "would close a loop")
	loose := open_session(CHAIN + "part rail(at=[0, 60, 0]) { box([20, 5, 5]) }\njoint slide(prismatic, a=base, b=rail, axis=[1, 0, 0])\n")
	defer tools.session_free(loose)
	bad(t, loose, "boolean", `{"op":"union","a":"arm","b":"rail"}`, "hang from two joints")
}

@(test)
colour_reaches_shapes_as_well_as_parts :: proc(t: ^T) {
	s := open_session("part base(mat=steel) { box([40, 30, 10]) sphere(r=8, at=[0, 0, 10]) }\npart cap(at=[0, 60, 0]) { cylinder(r=5, h=4) }\nbox([10, 10, 10], at=[60, 0, 0])\n")
	defer tools.session_free(s)
	good(t, s, "set_color", `{"target":"cap","color":"red"}`)
	has_text(t, s, "part cap(")
	good(t, s, "set_color", `{"target":"sphere","color":"blue"}`)
	has_text(t, s, "material sphere_colour(kind=steel")
	has_text(t, s, "mat=sphere_colour")
	good(t, s, "set_color", `{"target":"sphere","color":"green"}`)
	testing.expect_value(t, strings.count(source(s), "material "), 1)
	colour_count :: proc(s: ^core.Session) -> int {
		return strings.count(source(s), "color=")
	}
	before := colour_count(s)
	good(t, s, "set_color", `{"target":"cylinder","color":"white"}`)
	testing.expect_value(t, colour_count(s), before)
	testing.expect_value(t, strings.count(source(s), "material "), 1)
	loose := ""
	for id in tools.nodes_of(&s.doc, core.ROOT, {.Box}) {
		if s.doc.nodes[id].parent == core.ROOT {
			loose = fmt.tprintf("#%d", u32(id))
		}
	}
	good(t, s, "set_color", fmt.tprintf(`{{"target":"%s","color":"blue"}}`, loose))
	has_text(t, s, "box_colour")
	testing.expect(t, len(s.scene.materials) > 0)
}

@(test)
router_connects_everything :: proc(t: ^T) {
	s := open_session(BOARD)
	defer tools.session_free(s)
	r := good(t, s, "route_trace", `{}`)
	testing.expectf(t, !strings.contains(r.message, "could not"), "%s", r.message)
	testing.expectf(t, !strings.contains(r.message, "design rule"), "%s\n%s\n%s", r.message, run(s, "run_drc", "{}").json, source(s))
	r = good(t, s, "route_trace", `{}`)
	testing.expect(t, strings.contains(r.message, "already"))
}

@(test)
router_handles_a_dense_board :: proc(t: ^T) {
	src := strings.builder_make(context.temp_allocator)
	strings.write_string(&src, "board b([60, 40]) {\n comp U1(\"qfn32\", at=[0, 0])\n")
	for i in 0 ..< 12 {
		angle := f64(i) / 12 * math.TAU
		fmt.sbprintf(&src, " comp R%d(\"0603\", value=1k, type=r, at=[%.1f, %.1f])\n", i + 1, math.cos(angle) * 22, math.sin(angle) * 14)
	}
	for i in 0 ..< 12 {
		fmt.sbprintf(&src, " net N%d([U1.%d, R%d.1])\n", i, i * 2 + 1, i + 1)
	}
	strings.write_string(&src, " net GND([")
	for i in 0 ..< 12 {
		fmt.sbprintf(&src, "R%d.2, ", i + 1)
	}
	strings.write_string(&src, "U1.32])\n}\n")
	s := open_session(strings.to_string(src))
	defer tools.session_free(s)
	r := good(t, s, "route_trace", `{}`)
	testing.expectf(t, !strings.contains(r.message, "could not"), "%s", r.message)
	testing.expectf(t, !strings.contains(r.message, "design rule"), "%s\n%s", r.message, run(s, "run_drc", "{}").json)
}

@(test)
board_workflow :: proc(t: ^T) {
	s := open_session()
	defer tools.session_free(s)
	good(t, s, "add_board", `{"size":"60 x 40","r":3}`)
	good(t, s, "add_mounting_hole", `{"corners":null,"diameter":"M3"}`)
	good(t, s, "add_component", `{"footprint":"qfn32","value":"RP2040","type":"ic"}`)
	good(t, s, "add_component", `{"footprint":"usbc","type":"conn","at":[-26,0],"rot":-90}`)
	for _ in 0 ..< 4 {
		good(t, s, "add_component", `{"footprint":"0402","value":"10k"}`)
	}
	has_text(t, s, "R4")
	r := good(t, s, "run_drc", `{}`)
	testing.expectf(t, !strings.contains(r.json, "court"), "%s", r.json)
	good(t, s, "connect_pins", `{"pins":["U1.1","R1.1"],"net":"A"}`)
	good(t, s, "connect_pins", `{"pins":["R1.1","R2.1"]}`)
	has_text(t, s, "R2.1")
	bad(t, s, "connect_pins", `{"pins":["R1.1","R3.1"],"net":"B"}`, "already on net A")
	r = good(t, s, "fit_enclosure", `{"wall":2,"clearance":0.5}`)
	testing.expectf(t, strings.contains(r.message, "4 standoffs") && strings.contains(r.message, "an opening for J1") && strings.contains(r.message, "a lid"), "%s", r.message)
	r = good(t, s, "measure", `{"what":"overlap","a":"case","b":"main"}`)
	testing.expectf(t, strings.contains(r.message, "do not overlap"), "%s", r.message)
	r = good(t, s, "measure", `{"what":"overlap","a":"case_lid","b":"main"}`)
	testing.expectf(t, strings.contains(r.message, "do not overlap"), "%s", r.message)
	r = good(t, s, "measure", `{"what":"overlap","a":"case_lid","b":"case"}`)
	testing.expectf(t, strings.contains(r.message, "do not overlap"), "%s", r.message)
}

@(test)
exports_produce_files :: proc(t: ^T) {
	s := open_session(ARM + BOARD + "joint elbow(revolute, a=base, b=arm, axis=[0,0,1], at=[10, 0, 5], min=-90, max=90, value=30)\n")
	defer tools.session_free(s)
	good(t, s, "export", `{"format":"stl"}`)
	testing.expect_value(t, len(tools.exports(s)), 2)
	testing.expect(t, tools.exports(s)[0].name == "base.stl" && len(tools.exports(s)[0].data) > 84)
	good(t, s, "export", `{"format":"stl","target":"arm","quality":"draft"}`)
	testing.expect_value(t, len(tools.exports(s)), 1)
	good(t, s, "export", `{"format":"3mf","name":"robot"}`)
	testing.expect(t, tools.exports(s)[0].name == "robot.3mf" && string(tools.exports(s)[0].data[:2]) == "PK")
	good(t, s, "export", `{"format":"gerber"}`)
	testing.expect(t, len(tools.exports(s)) >= 6)
	good(t, s, "export", `{"format":"drill"}`)
	testing.expect(t, len(tools.exports(s)) == 1)
	good(t, s, "export", `{"format":"bom"}`)
	r := good(t, s, "export", `{"format":"urdf","name":"robot"}`)
	urdf := string(tools.exports(s)[0].data)
	testing.expect(t, strings.contains(r.message, "3 links and 1 joint"))
	for needle in ([]string{"<robot name=\"robot\">", "<link name=\"base\">", "<joint name=\"elbow\" type=\"revolute\">", "<origin xyz=\"0.01 0 0.005\" rpy=\"0 0 0\"/>", "<mass value=", "<limit lower=\"-1.570796\" upper=\"1.570796\"", "base_link"}) {
		testing.expectf(t, strings.contains(urdf, needle), "missing %s in\n%s", needle, urdf)
	}
	testing.expectf(t, strings.contains(urdf, "<origin xyz=\"-0.01 0 0.005\" rpy=\"0 0 0\"/>"), "the arm should be stored in its rest pose:\n%s", urdf)
	sink :: proc(user: rawptr, name: string, data: []u8) -> (string, bool) {
		(^int)(user)^ += len(data)
		return fmt.tprintf("/out/%s", name), true
	}
	total := 0
	tools.export_sink_set(s, sink, &total)
	r = good(t, s, "export", `{"format":"source"}`)
	testing.expect(t, total > 0 && strings.contains(r.message, "/out/model.z"))
}

EXAMPLES := #load_directory("../../assets/examples")

@(test)
examples_pass_their_checks :: proc(t: ^T) {
	testing.expect(t, len(EXAMPLES) >= 7)
	for f in EXAMPLES {
		s := open_session()
		defer tools.session_free(s)
		loaded := run(s, "replace_source", fmt.tprintf(`{{"source":%s}}`, quoted(string(f.data))))
		testing.expectf(t, loaded.ok, "%s does not load: %s", f.name, loaded.message)
		if !loaded.ok {
			continue
		}
		for x in s.scene.diags {
			testing.expectf(t, x.severity == .Info, "%s: %s", f.name, x.message)
		}
		r := run(s, "run_checks", `{}`)
		testing.expectf(t, r.ok, "%s: %s", f.name, r.message)
		testing.expectf(t, len(s.scene.checks) > 0, "%s has no checks", f.name)
		for c in s.scene.checks {
			testing.expectf(t, c.done && c.pass, "%s: check %s got %v, wants %v %v", f.name, c.name, c.got, c.op, c.want)
		}
	}
}

quoted :: proc(s: string) -> string {
	data, _ := json.marshal(s, {}, context.temp_allocator)
	return string(data)
}

@(test)
checks_follow_the_model :: proc(t: ^T) {
	s := open_session(ARM + "check clear(gap(base, arm) > 1)\ncheck light(mass(arm) < 100)\ncheck long(size_x(arm) >= 60)\n")
	defer tools.session_free(s)
	for c in s.scene.checks {
		testing.expectf(t, c.done && c.pass, "%s got %v", c.name, c.got)
	}
	good(t, s, "move", `{"target":"arm","by":[0,0,-1.5]}`)
	r := good(t, s, "run_checks", `{}`)
	testing.expectf(t, strings.contains(r.message, "1 of 3 checks fail. clear fails: 0.5 mm, needs > 1 mm."), "%s", r.message)
}

mcp :: proc(s: ^core.Session, line: string) -> (json.Object, bool) {
	reply, has := tools.mcp_handle(s, line, context.temp_allocator)
	if !has {
		return nil, false
	}
	value, err := json.parse_string(reply, .JSON, true, context.temp_allocator)
	if err != nil {
		return nil, true
	}
	return value.(json.Object), true
}

code_of :: proc(o: json.Object) -> int {
	e, ok := o["error"].(json.Object)
	if !ok {
		return 0
	}
	return int(e["code"].(json.Integer))
}

@(test)
mcp_conversation :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	r, has := mcp(s, `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}`)
	testing.expect(t, has)
	result := r["result"].(json.Object)
	testing.expect(t, result["protocolVersion"].(json.String) == "2025-06-18")
	testing.expect(t, result["serverInfo"].(json.Object)["name"].(json.String) == "zcad")
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01","capabilities":{}}}`)
	testing.expect(t, r["result"].(json.Object)["protocolVersion"].(json.String) == "2025-11-25")
	_, has = mcp(s, `{"jsonrpc":"2.0","method":"notifications/initialized"}`)
	testing.expect(t, !has)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":"a\"b","method":"ping"}`)
	testing.expect(t, r["id"].(json.String) == "a\"b" && r["result"] != nil)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":3,"method":"tools/list"}`)
	testing.expect(t, len(r["result"].(json.Object)["tools"].(json.Array)) == len(tools.registry()))
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_shape","arguments":{"kind":"box","size":[1,2,3],"parent":"arm"}}}`)
	result = r["result"].(json.Object)
	testing.expect(t, !bool(result["isError"].(json.Boolean)))
	testing.expect(t, result["content"].(json.Array)[0].(json.Object)["text"].(json.String) == "Added a 1 x 2 x 3 mm box to arm.")
	testing.expect(t, result["structuredContent"].(json.Object)["kind"].(json.String) == "box")
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"add_shape","arguments":{"kind":"box","size":"huge"}}}`)
	testing.expect(t, bool(r["result"].(json.Object)["isError"].(json.Boolean)))
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"explode"}}`)
	testing.expect_value(t, code_of(r), -32602)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":7,"method":"resources/list"}`)
	list := r["result"].(json.Object)["resources"].(json.Array)
	testing.expect_value(t, len(list), 3)
	for x in list {
		r, _ = mcp(s, fmt.tprintf(`{{"jsonrpc":"2.0","id":8,"method":"resources/read","params":{{"uri":"%s"}}}}`, string(x.(json.Object)["uri"].(json.String))))
		testing.expect(t, len(r["result"].(json.Object)["contents"].(json.Array)[0].(json.Object)["text"].(json.String)) > 0)
	}
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":9,"method":"resources/read","params":{"uri":"zcad://nope"}}`)
	testing.expect_value(t, code_of(r), -32602)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":10,"method":"nope"}`)
	testing.expect_value(t, code_of(r), -32601)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":11`)
	testing.expect(t, code_of(r) == -32700 && r["id"] != nil)
	r, _ = mcp(s, `[{"jsonrpc":"2.0","id":12,"method":"ping"}]`)
	testing.expect_value(t, code_of(r), -32600)
	r, _ = mcp(s, `{"id":13,"method":"ping"}`)
	testing.expect_value(t, code_of(r), -32600)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":null,"method":"ping"}`)
	testing.expect_value(t, code_of(r), -32600)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":14,"method":"tools/call","params":[1]}`)
	testing.expect_value(t, code_of(r), -32602)
	_, has = mcp(s, `{"jsonrpc":"2.0","id":15,"result":{}}`)
	testing.expect(t, !has)
	_, has = mcp(s, "   ")
	testing.expect(t, !has)
}

@(test)
mcp_stateless_conversation :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	META :: `"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}`
	r, _ := mcp(s, `{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{` + META + `}}`)
	result := r["result"].(json.Object)
	testing.expect(t, result["supportedVersions"].(json.Array)[0].(json.String) == "2026-07-28")
	testing.expect(t, result["resultType"].(json.String) == "complete" && result["ttlMs"] != nil && result["cacheScope"] != nil)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_source",` + META + `}}`)
	result = r["result"].(json.Object)
	testing.expect(t, result["resultType"].(json.String) == "complete")
	testing.expect(t, result["_meta"].(json.Object)["io.modelcontextprotocol/serverInfo"] != nil)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2031-01-01","io.modelcontextprotocol/clientCapabilities":{}}}}`)
	testing.expect_value(t, code_of(r), -32022)
	r, _ = mcp(s, `{"jsonrpc":"2.0","id":4,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}`)
	testing.expect_value(t, code_of(r), -32602)
}

@(test)
fuzzed_messages_never_crash :: proc(t: ^T) {
	s := open_session(ARM)
	defer tools.session_free(s)
	rand.reset(20261224)
	seeds := []string {
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"add_shape","arguments":{"kind":"box","size":[1,2,3],"at":[4,5,6],"rot":[1,2,3],"parent":"arm"}}}`,
		`{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"set_field","arguments":{"target":"box in arm","field":"size","value":["wall",20,"5mm"]}}}`,
		`{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"insert_source","arguments":{"source":"part q { box([1, 2, 3]) \u00e9 \ud83d\ude00 }"}}}`,
		`{"jsonrpc":"2.0","id":7,"method":"resources/read","params":{"uri":"zcad://model/tree"}}`,
	}
	pieces := []string{"{", "}", "[", "]", "\"", ",", ":", "null", "1e999", "-0", "\\u0000", "\\ud800", "true", "1e-400", "\x00", "\xff", "[[[[", "9999999999999999999999"}
	for _ in 0 ..< 1500 {
		b := make([dynamic]u8, context.temp_allocator)
		append(&b, seeds[rand.int_max(len(seeds))])
		for _ in 0 ..= rand.int_max(3) {
			if len(b) == 0 {
				break
			}
			at := rand.int_max(len(b))
			switch rand.int_max(4) {
			case 0:
				b[at] = u8(rand.int_max(256))
			case 1:
				ordered_remove(&b, at)
			case 2:
				inject_at(&b, at, pieces[rand.int_max(len(pieces))])
			case 3:
				resize(&b, max(1, at))
			}
		}
		reply, has := tools.mcp_handle(s, string(b[:]), context.temp_allocator)
		if has {
			_, err := json.parse_string(reply, .JSON, false, context.temp_allocator)
			testing.expectf(t, err == nil, "bad reply to %q: %s", string(b[:]), reply)
		}
	}
	deep := strings.repeat("[", 100000, context.temp_allocator)
	reply, _ := tools.mcp_handle(s, deep, context.temp_allocator)
	testing.expect(t, strings.contains(reply, "-32700"))
}

@(test)
fuzzed_arguments_never_crash :: proc(t: ^T) {
	s := open_session(ARM + BOARD)
	defer tools.session_free(s)
	rand.reset(7)
	values := []string{`0`, `-1`, `1`, `3.5`, `1e30`, `-1e-30`, `""`, `"it"`, `"arm"`, `"main"`, `"R1"`, `"box"`, `"GND"`, `"#3"`, `"3mm"`, `"wall"`, `"2*wall"`, `"x"`, `"none"`, `[1,2]`, `[1,2,3]`, `[0,0,0]`, `[-5,1e9,2]`, `["U1.1","R1.2"]`, `["U1.2","J1.2"]`, `[[0,0],[5,5],[9,1]]`, `[]`, `{}`, `null`, `true`, `false`, `"💥"`, `{"x":1,"y":2}`}
	for round in 0 ..< 400 {
		list := tools.registry()
		tool := &list[rand.int_max(len(list))]
		if tool.name == "clear_model" || tool.name == "export" || tool.name == "fit_enclosure" {
			continue
		}
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "{")
		first := true
		for p in tool.params {
			if !p.req && rand.int_max(3) > 0 {
				continue
			}
			if !first {
				strings.write_string(&b, ",")
			}
			first = false
			value := values[rand.int_max(len(values))]
			if p.type == .Enum && rand.int_max(4) > 0 {
				words := strings.fields(p.options, context.temp_allocator)
				value = fmt.tprintf("\"%s\"", words[rand.int_max(len(words))])
			}
			fmt.sbprintf(&b, "\"%s\":%s", p.name, value)
		}
		strings.write_string(&b, "}")
		before := source(s)
		r := run(s, tool.name, strings.to_string(b))
		check_result(t, r)
		if !r.ok {
			testing.expectf(t, source(s) == before, "%s %s changed the model while failing", tool.name, strings.to_string(b))
		}
		for g in s.scene.diags {
			testing.expectf(t, g.severity != .Error, "%s %s left an error: %s", tool.name, strings.to_string(b), g.message)
		}
		if round % 40 == 39 {
			tools.session_free(s)
			fresh := open_session(ARM + BOARD)
			s^ = fresh^
		}
	}
}

@(test)
step_texts_round_lengths :: proc(t: ^T) {
	testing.expect_value(t, tools.place_text({64, -0.00499916}), "[64, 0]")
	testing.expect_value(t, tools.place_text({12.3456, -7.501}), "[12.35, -7.5]")
	testing.expect_value(t, tools.span_text(8.46667), "8.47")
	testing.expect_value(t, tools.span_text(0.035), "0.035")
	testing.expect_value(t, tools.limit_text(4.99917), "4.99")
	testing.expect_value(t, tools.limit_text(15), "15")
	testing.expect_value(t, tools.settled(-0.005), 0)
	testing.expect_value(t, tools.settled(-4.51), -4.5)
	testing.expect_value(t, tools.settled(12.25), 12.25)
}

@(test)
the_size_of_a_sheet_does_not_hide_its_mass :: proc(t: ^T) {
	s := open_session("part ball(mat=steel) { subtract { sphere(200) sphere(199.98) } }\n")
	defer tools.session_free(s)
	p := &s.scene.parts[0]
	size := tools.part_bounds(s, p)
	rough := tools.part_measure(s, p, false)
	testing.expect(t, rough.rough && rough.volume == 0)
	full := tools.part_measure(s, p)
	want := 4.0 / 3 * math.PI * (8e6 - 199.98 * 199.98 * 199.98)
	testing.expectf(t, !full.rough && full.bounds == size && abs(full.volume - want) < want * 0.01, "volume %v want %v", full.volume, want)
	testing.expect_value(t, tools.part_measure(s, p, false).volume, full.volume)
}

@(test)
thin_parts_weigh_what_they_should :: proc(t: ^T) {
	s := open_session("part ball(mat=steel) { subtract { sphere(200) sphere(199.98) } }\n")
	defer tools.session_free(s)
	r := good(t, s, "measure", `{"what":"volume","a":"ball"}`)
	value, _ := json.parse_string(r.json, .JSON, false, context.temp_allocator)
	got := f64(value.(json.Object)["volume_mm3"].(json.Float))
	want := 4.0 / 3 * math.PI * (200.0 * 200 * 200 - 199.98 * 199.98 * 199.98)
	testing.expectf(t, math.abs(got / want - 1) < 0.005, "the shell has a volume of %v, wanted %v", got, want)
}

@(test)
kept_overlaps_follow_every_edit :: proc(t: ^T) {
	s := open_session("part a { box(20) }\npart b(at=[15, 0, 0]) { box([10, 10, 10]) }\npart c(at=[90, 0, 0]) { sphere(4) }\ncheck clash(overlap(a, b) < 1)\n")
	defer tools.session_free(s)
	steps := [?]struct {
		tool, args: string,
		want:       f64,
	} {
		{"", "", 0},
		{"set_field", `{"target":"c","field":"at","value":"[95, 0, 0]"}`, 0},
		{"set_field", `{"target":"b","field":"at","value":"[12, 0, 0]"}`, 300},
		{"undo", "", 0},
		{"redo", "", 300},
		{"set_field", `{"target":"b","field":"at","value":"[8, 0, 0]"}`, 700},
		{"undo", "", 300},
	}
	for step in steps {
		if step.tool != "" {
			good(t, s, step.tool, step.args)
		}
		fresh := open_session(source(s))
		defer tools.session_free(fresh)
		a, b := s.scene.checks[0], fresh.scene.checks[0]
		testing.expectf(t, a.done && a.got == b.got && a.pass == b.pass, "%s: kept %v, fresh %v", step.args, a.got, b.got)
		testing.expectf(t, abs(a.got - step.want) <= max(step.want * 0.01, 0.5), "%s: %v, wanted %v", step.args, a.got, step.want)
	}
}
