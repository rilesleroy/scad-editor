package tests_brain

import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"

REAL_JEV_MODELS :: #load("replies/jev_models.json", string)
REAL_JEV_TOOL :: #load("replies/jev_tool.json", string)
REAL_JEV_COMPONENT :: #load("replies/jev_component.json", string)
REAL_JEV_UNKNOWN_MODEL :: #load("replies/jev_unknown_model.json", string)
SPARE :: "stick another bracket next to the first one"
BRACKET :: "param slack(0.6) part bracket { box([10, 10, 2]) } part cup(at=[0, 0, 20]) { box([10, 10, 10]) }"

@(test)
real_jev_replies_are_read :: proc(t: ^T) {
	g := open_rig(BRACKET, {{200, REAL_JEV_MODELS, ""}, {200, REAL_JEV_TOOL, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, SPARE)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, count_kind(g, .Part), 3)
	testing.expect_value(t, len(sent), 2)
	valid_json(t, sent[1].body)
	for needle in ([]string{`"model":"test-latest"`, `"parts_in_model":"bracket, cup"`, `"parameters_in_model":"slack"`}) {
		testing.expectf(t, strings.contains(sent[1].body, needle), "%s is missing from %s", needle, sent[1].body)
	}
	testing.expect(t, !strings.contains(sent[1].body, "whole_message"))
}

@(test)
jev_names_the_component :: proc(t: ^T) {
	board :: "board main([60, 40]) {}"
	tool :: `{"answers":{"tool":{"type":"choice","choice":"add_component","confidence":0.96}}}`
	g := open_rig(board, {{200, REAL_JEV_MODELS, ""}, {200, tool, ""}, {200, REAL_JEV_COMPONENT, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, "put a green indicator light on the pcb")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, args_text(&g.b, "add_component", "type"), "led")
}

@(test)
picking_a_component_keeps_its_type :: proc(t: ^T) {
	g := open_rig("board main([60, 40]) {}")
	defer close_rig(g)
	phase, note := ask(g, "place a component on the board")
	testing.expectf(t, phase == .Need_Choice, "%v %s %v", phase, note, brain.choices(&g.b))
	testing.expectf(t, note == "Which component?", "%s", note)
	for label, i in brain.choices(&g.b) {
		if label == "capacitor" {
			brain.choose(&g.b, &g.s, i)
			break
		}
	}
	phase, _ = settle(g)
	testing.expect_value(t, phase, brain.Phase.Done)
	testing.expect_value(t, args_text(&g.b, "add_component", "type"), "c")
}

@(test)
slow_jev_is_given_up :: proc(t: ^T) {
	g := open_rig(BRACKET, jev = KEY)
	defer close_rig(g)
	g.host.http_poll = proc(id: u32) -> (core.Http_Response, bool) {
		return {id = id}, true
	}
	start := clock
	phase, note := ask(g, SPARE)
	testing.expect_value(t, phase, brain.Phase.Need_Choice)
	testing.expect(t, strings.contains(note, "TypeSafe"))
	testing.expect(t, clock - start < 8)
	testing.expect_value(t, len(sent), 1)
}

@(test)
jev_problems_are_told_once_per_key :: proc(t: ^T) {
	g := open_rig(BRACKET, {{401, `{"error":{"message":"Invalid API key"}}`, ""}, {200, REAL_JEV_MODELS, ""}, {200, REAL_JEV_TOOL, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, SPARE)
	testing.expect_value(t, phase, brain.Phase.Need_Choice)
	testing.expect(t, strings.contains(note, "did not accept the Jev key"))
	phase, note = ask(g, SPARE)
	testing.expect_value(t, phase, brain.Phase.Need_Choice)
	testing.expect(t, !strings.contains(note, "key"))
	testing.expect_value(t, len(sent), 1)
	jev_key = "another-test-key"
	phase, note = ask(g, SPARE)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, len(sent), 3)
}

@(test)
unknown_jev_model_is_survived :: proc(t: ^T) {
	g := open_rig(BRACKET, {{200, REAL_JEV_MODELS, ""}, {400, REAL_JEV_UNKNOWN_MODEL, ""}}, jev = KEY)
	defer close_rig(g)
	before := source_of(g)
	phase, note := ask(g, SPARE)
	testing.expect_value(t, phase, brain.Phase.Need_Choice)
	testing.expect(t, strings.contains(note, "could not answer"))
	testing.expect_value(t, source_of(g), before)
}

@(test)
jev_never_guesses_an_unknown_name :: proc(t: ^T) {
	g := open_rig(BRACKET, nil, jev = KEY)
	defer close_rig(g)
	for p in ([]string{"delete the sprocket", "paint the thingamajig red"}) {
		phase, _ := ask(g, p)
		testing.expectf(t, phase == .Need_Choice, "%s gave %v", p, phase)
	}
	testing.expect_value(t, len(sent), 0)
}

@(test)
shared_words_keep_their_meaning :: proc(t: ^T) {
	expect_args(t, {
		{"shift the lid 8 mm toward the back", "move", "by", "0 8 0"},
		{"make the cylinder fatter, 9mm across", "set_field", "value", "4.5"},
	})
	expect_untouched(t, {"move the lid 10"})
	scale :: `{"answers":{"tool":{"type":"choice","choice":"scale","confidence":0.8}}}`
	g := open_rig(PARTS, {{200, REAL_JEV_MODELS, ""}, {200, scale, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, "the lid is twice as big as it should be")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, args_text(&g.b, "scale", "factor"), "0.5")
}
