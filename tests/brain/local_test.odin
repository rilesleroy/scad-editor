package tests_brain

import "core:fmt"
import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"
import "z:lang"
import "z:tools"

@(test)
compound_prompt_builds_a_plate :: proc(t: ^T) {
	g := open_rig()
	defer close_rig(g)
	phase, note := ask(g, "add a box 60 by 40 by 5 and drill four 3mm holes in the corners")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	expect_source(t, g, "[60, 40, 5]")
	testing.expect_value(t, len(brain.steps(&g.b)), 5)
	for st in brain.steps(&g.b) {
		testing.expectf(t, st.result.ok, "%s: %s", st.tool, st.result.message)
		testing.expect(t, st.source == .Router && st.confidence > 0.4)
	}
	before := source_of(g)
	phase, note = ask(g, "undo")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, source_of(g) != before)
	testing.expect_value(t, count_kind(g, .Cylinder), 0)
}

@(test)
references_follow_the_last_item :: proc(t: ^T) {
	g := open_rig()
	defer close_rig(g)
	ask(g, "add a cylinder 20mm tall 5mm radius")
	expect_source(t, g, "cylinder(r=5, h=20")
	ask(g, "make it 5mm taller")
	expect_source(t, g, "h=25")
	ask(g, "move it 10 to the right")
	expect_source(t, g, "at=[10, 0")
	ask(g, "make it aluminium")
	expect_source(t, g, "alu_6061")
	ask(g, "call it post")
	testing.expect(t, core.find_named(&g.s.doc, "post") != core.NONE_NODE)
}

@(test)
missing_details_ask :: proc(t: ^T) {
	g := open_rig("part a { box([10, 10, 10]) } part b(at=[30, 0, 0]) { box([10, 10, 10]) }")
	defer close_rig(g)
	phase, note := ask(g, "delete the sprocket")
	testing.expectf(t, phase == .Need_Choice, "%v %s", phase, note)
	options := brain.choices(&g.b)
	testing.expect(t, len(options) == 3)
	brain.choose(&g.b, &g.s, 1)
	phase, note = settle(g)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, core.find_named(&g.s.doc, "b") == core.NONE_NODE)
	testing.expect(t, core.find_named(&g.s.doc, "a") != core.NONE_NODE)
}

@(test)
nonsense_changes_nothing :: proc(t: ^T) {
	g := open_rig("part a { box([10, 10, 10]) }")
	defer close_rig(g)
	before := source_of(g)
	for p in ([]string{"what is the capital of france", "order me a pizza", "tell me a joke", "wibble wobble", "scrap the sprocket flange"}) {
		phase, _ := ask(g, p)
		testing.expectf(t, phase != .Done, "%s was done", p)
		testing.expect_value(t, source_of(g), before)
	}
}

@(test)
works_without_a_host :: proc(t: ^T) {
	g := open_rig()
	defer close_rig(g)
	empty: core.Host
	for h in ([]^core.Host{nil, &empty}) {
		g.b.host = h
		phase, _ := ask(g, "add a sphere of radius 12")
		testing.expect_value(t, phase, brain.Phase.Done)
		phase, _ = ask(g, "design a walking hexapod with compliant legs")
		testing.expect_value(t, phase, brain.Phase.Need_Choice)
		testing.expect(t, len(brain.choices(&g.b)) == 6)
		brain.choose(&g.b, &g.s, 5)
		phase, _ = settle(g)
		testing.expect_value(t, phase, brain.Phase.Failed)
	}
}

@(test)
typed_source_is_inserted :: proc(t: ^T) {
	g := open_rig()
	defer close_rig(g)
	phase, note := ask(g, "part knob { cylinder(r=8, h=6) }")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, core.find_named(&g.s.doc, "knob") != core.NONE_NODE)
}

template_is_sound :: proc(t: ^T, prompt: string, needles: ..string) {
	g := open_rig()
	defer close_rig(g)
	for round in 0 ..< 2 {
		phase, note := ask(g, prompt)
		testing.expectf(t, phase == .Done, "%s, round %d: %v %s", prompt, round, phase, note)
		for st in brain.steps(&g.b) {
			testing.expectf(t, (st.tool == "insert_source" || st.tool == "route_trace") && st.result.ok, "%s: %s %s", prompt, st.result.message, st.result.json)
			testing.expectf(t, !strings.contains(st.result.json, "\"warning"), "%s: %s", prompt, st.result.json)
		}
	}
	scene := lang.evaluate(&g.s.doc)
	defer lang.scene_free(scene)
	for d in scene.diags {
		testing.expectf(t, d.severity != .Error, "%s: %v", prompt, d)
	}
	expect_source(t, g, ..needles)
}

@(test)
templates_build :: proc(t: ^T) {
	template_is_sound(t, "make a rover", "wheel_left1", "continuous")
	template_is_sound(t, "make a six wheeled rover 240mm long", "wheel_right3")
	template_is_sound(t, "build a 5 axis robot arm", "shoulder", "elbow", "wrist")
	template_is_sound(t, "build a gripper that opens 60mm", "max=30", "prismatic")
	template_is_sound(t, "make a nema 17 motor bracket 5mm thick", "31", "motor_bracket")
	template_is_sound(t, "bracket to hold my servo", "motor_bracket")
	template_is_sound(t, "make a 80mm wheel 20mm wide", "r=40", "h=20")
	template_is_sound(t, "gear 32 teeth 6mm bore", "polar(32", "r=3")
	template_is_sound(t, "holder for a pi camera", "sensor_mount")
	template_is_sound(t, "mount for an ultrasonic sensor", "8.2")
	template_is_sound(t, "make an led board with 3 leds", "D3", "R3")
}

@(test)
board_templates_pass_their_checks :: proc(t: ^T) {
	for prompt in ([]string{"circuit with an led and resistor", "motor driver board"}) {
		g := open_rig()
		defer close_rig(g)
		ask(g, prompt)
		r := tools.call(&g.s, "run_drc", nil)
		testing.expectf(t, r.ok && strings.contains(r.json, "\"count\":0"), "%s: %s %s", prompt, r.message, r.json)
		tools.result_free(r)
		e := tools.call(&g.s, "run_erc", nil)
		testing.expectf(t, e.ok && strings.contains(e.json, "\"count\":0"), "%s: %s %s", prompt, e.message, e.json)
		tools.result_free(e)
	}
}

@(test)
lexicon_names_real_footprints :: proc(t: ^T) {
	g := open_rig()
	defer close_rig(g)
	for c in brain.COMPONENTS {
		cleared := tools.call(&g.s, "replace_source", {{"source", "board b([80, 80]) {}"}})
		tools.result_free(cleared)
		phase, note := ask(g, fmt.tprintf("add a %s to the board", c.word))
		testing.expectf(t, phase == .Done && count_kind(g, .Comp) == 1, "%s: %v %s", c.word, phase, note)
	}
}

@(test)
labels_name_real_tools :: proc(t: ^T) {
	for l in brain.TOOL_LABELS {
		_, ok := tools.find(l[0])
		testing.expectf(t, ok, "%s is not a tool", l[0])
	}
	g := open_rig()
	defer close_rig(g)
	for c in g.b.model.classes {
		if c[0] == '@' || strings.has_prefix(c, brain.TEMPLATE_PREFIX) {
			continue
		}
		_, ok := tools.find(c)
		testing.expectf(t, ok, "%s is not a tool", c)
	}
}

@(test)
parameters_answer_to_their_labels :: proc(t: ^T) {
	g := open_rig("param upper_l(140, min=80, max=220, doc=\"upper arm length\") param w(4, doc=\"wall\") part upper_arm { box([10, 10, upper_l]) } part base { box([w, 10, 10]) }")
	defer close_rig(g)
	phase, note := ask(g, "Set upper arm length to 175 mm")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	expect_source(t, g, "param upper_l(175")
	phase, note = ask(g, "change the upper arm length to 9 cm")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	expect_source(t, g, "param upper_l(90")
}
