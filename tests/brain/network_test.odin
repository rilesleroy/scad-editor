package tests_brain

import "core:fmt"
import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"

KEY :: "test-key-value"

MODELS :: `{"data":[
{"type":"model","id":"small-new","display_name":"S","created_at":"2026-11-01T00:00:00Z","lifecycle":"active","line":"haiku","max_input_tokens":1000000,"max_tokens":64000,"capabilities":{"effort":{"supported":true},"thinking":{"supported":true,"types":{"adaptive":{"supported":true}}}}},
{"type":"model","id":"large-new","display_name":"L","created_at":"2026-10-01T00:00:00Z","lifecycle":"active","line":"opus","max_input_tokens":1000000,"max_tokens":128000,"capabilities":{"effort":{"supported":true},"thinking":{"supported":true,"types":{"adaptive":{"supported":true}}}}},
{"type":"model","id":"large-gone","display_name":"G","created_at":"2026-12-01T00:00:00Z","lifecycle":"retired","line":"opus","max_input_tokens":1000000,"max_tokens":128000,"capabilities":{"effort":{"supported":true},"thinking":{"supported":true,"types":{"adaptive":{"supported":true}}}}},
{"type":"model","id":"large-old","display_name":"O","created_at":"2025-01-01T00:00:00Z","lifecycle":"active","line":"opus","max_input_tokens":200000,"max_tokens":8000,"capabilities":{"effort":{"supported":false},"thinking":{"supported":true,"types":{"adaptive":{"supported":false}}}}}
],"has_more":false,"first_id":"small-new","last_id":"large-old"}`

TOOL_TURN :: `{"id":"msg_1","type":"message","role":"assistant","model":"large-new","content":[{"type":"thinking","thinking":"","signature":"c2ln"},{"type":"text","text":"Building it."},{"type":"tool_use","id":"toolu_1","name":"insert_source","input":{"source":"part leg { capsule(a=[0, 0, 0], b=[0, 0, 40], r=4) }"}}],"stop_reason":"tool_use","usage":{"input_tokens":10,"output_tokens":10}}`

END_TURN :: `{"id":"msg_2","type":"message","role":"assistant","model":"large-new","content":[{"type":"text","text":"I built one leg."}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":10}}`

DESIGN :: "design a walking hexapod with compliant legs"

no_key_in_view :: proc(t: ^T, g: ^Rig, loc := #caller_location) {
	_, note := brain.status(&g.b)
	testing.expect(t, !strings.contains(note, KEY), loc = loc)
	for s in sent {
		testing.expect(t, !strings.contains(s.url, KEY) && !strings.contains(s.body, KEY), loc = loc)
	}
}

@(test)
design_goes_through_the_tool_loop :: proc(t: ^T) {
	g := open_rig("param wall(2.4)", {{200, MODELS, ""}, {200, TOOL_TURN, ""}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, note, "I built one leg.")
	testing.expect(t, core.find_named(&g.s.doc, "leg") != core.NONE_NODE)
	steps := brain.steps(&g.b)
	testing.expect_value(t, len(steps), 1)
	testing.expect(t, steps[0].source == .Llm && steps[0].tool == "insert_source")
	testing.expect_value(t, len(sent), 3)
	testing.expect(t, strings.has_prefix(sent[0].url, brain.LLM_MODELS_URL) && sent[0].method == "GET")
	for s in sent {
		testing.expect(t, strings.contains(s.headers, "x-api-key: test-key-value"))
		testing.expect(t, strings.contains(s.headers, "anthropic-version: "))
	}
	valid_json(t, sent[1].body)
	valid_json(t, sent[2].body)
	testing.expect(t, strings.contains(sent[1].body, `"model":"large-new"`))
	testing.expect(t, strings.contains(sent[1].body, "param wall(2.4)"))
	testing.expect(t, !strings.contains(sent[1].body, "temperature"))
	testing.expect(t, strings.contains(sent[2].body, `{"type":"thinking","thinking":"","signature":"c2ln"}`))
	testing.expect(t, strings.contains(sent[2].body, `"tool_use_id":"toolu_1"`))
	head := strings.index(sent[1].body, `"messages":[`)
	first := sent[1].body[:len(sent[1].body) - 2]
	testing.expect(t, head > 0 && strings.has_prefix(sent[2].body, first))
	no_key_in_view(t, g)
}

@(test)
stored_model_wins :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	llm_model = "large-old"
	ask(g, DESIGN)
	body := sent[1].body
	valid_json(t, body)
	testing.expect(t, strings.contains(body, `"model":"large-old","max_tokens":8000`))
	testing.expect(t, !strings.contains(body, "adaptive") && !strings.contains(body, "output_config"))
}

@(test)
rate_limits_are_retried :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {429, `{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}`, ""}, {529, "", ""}, {0, "", "timed out"}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, len(sent), 5)
	testing.expect_value(t, sent[1].body, sent[4].body)
	testing.expect(t, clock > 6)
}

@(test)
lasting_rate_limit_is_reported :: proc(t: ^T) {
	busy := Reply{429, `{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}`, ""}
	g := open_rig("", {{200, MODELS, ""}, busy, busy, busy, busy, busy, busy}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect(t, strings.contains(note, "rate limiting"))
	testing.expect_value(t, len(sent), 1 + brain.MAX_TRIES)
}

@(test)
bad_key_is_reported_once :: proc(t: ^T) {
	g := open_rig("", {{401, `{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}`, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect(t, strings.contains(note, "key"))
	testing.expect_value(t, len(sent), 1)
	no_key_in_view(t, g)
}

@(test)
refusal_is_reported :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {200, `{"type":"message","role":"assistant","content":[],"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"}}`, ""}}, llm = KEY)
	defer close_rig(g)
	before := source_of(g)
	phase, note := ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect(t, strings.contains(note, "declined"))
	testing.expect_value(t, source_of(g), before)
}

@(test)
cut_off_reply_runs_nothing :: proc(t: ^T) {
	cut, _ := strings.replace(TOOL_TURN, `"stop_reason":"tool_use"`, `"stop_reason":"max_tokens"`, 1, context.temp_allocator)
	g := open_rig("", {{200, MODELS, ""}, {200, cut, ""}, {200, cut, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect(t, strings.contains(note, "smaller pieces"))
	testing.expect(t, core.find_named(&g.s.doc, "leg") == core.NONE_NODE)
	testing.expect_value(t, len(sent), 3)
	valid_json(t, sent[2].body)
}

@(test)
bad_tool_input_is_sent_back :: proc(t: ^T) {
	turn :: `{"type":"message","role":"assistant","content":[{"type":"tool_use","id":"a","name":"add_shape","input":"{\"kind\": bo"},{"type":"tool_use","id":"b","name":"no_such_tool","input":{}},{"type":"tool_use","id":"c","name":"add_shape","input":{"kind":"banana"}},{"type":"tool_use","id":"d","name":"add_shape","input":{"kind":"sphere","r":4}}],"stop_reason":"tool_use"}`
	g := open_rig("", {{200, MODELS, ""}, {200, turn, ""}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	body := sent[2].body
	valid_json(t, body)
	testing.expect(t, strings.contains(body, `INVALID_JSON`))
	testing.expect_value(t, strings.count(body, `"is_error":true`), 3)
	testing.expect_value(t, strings.count(body, `"type":"tool_result"`), 4)
	testing.expect_value(t, count_kind(g, .Sphere), 1)
}

@(test)
endless_loops_stop :: proc(t: ^T) {
	list := make([dynamic]Reply, context.temp_allocator)
	append(&list, Reply{200, MODELS, ""})
	for i in 0 ..< 40 {
		append(&list, Reply{200, fmt.tprintf(`{{"content":[{{"type":"tool_use","id":"t%d","name":"get_tree","input":{{}}}}],"stop_reason":"tool_use"}}`, i), ""})
	}
	g := open_rig("", list[:], llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect(t, strings.contains(note, "too many steps"))
	testing.expect_value(t, len(sent), 1 + brain.LLM_MAX_TURNS)
}

@(test)
garbage_replies_are_survived :: proc(t: ^T) {
	for body in ([]string{"", "{", "null", "[]", `{"content":`, `{"content":{},"stop_reason":"tool_use"}`, `{"content":[{"type":"tool_use"}],"stop_reason":"tool_use"}`, `{"content":[1,2,"\ud800"],"stop_reason":"end_turn"}`, "<html>"}) {
		g := open_rig("", {{200, MODELS, ""}, {200, body, ""}, {200, END_TURN, ""}}, llm = KEY)
		defer close_rig(g)
		phase, _ := ask(g, DESIGN)
		testing.expectf(t, phase == .Done || phase == .Failed, "%q left %v", body, phase)
	}
	for body in ([]string{"", "{", `{"data":[]}`, `{"data":[{}]}`}) {
		g := open_rig("", {{200, body, ""}}, llm = KEY)
		defer close_rig(g)
		phase, _ := ask(g, DESIGN)
		testing.expectf(t, phase == .Failed, "%q left %v", body, phase)
	}
}

@(test)
fallback_field_is_dropped_when_rejected :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {400, `{"type":"error","error":{"type":"invalid_request_error","message":"fallbacks: not permitted"}}`, ""}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, strings.contains(sent[1].body, `"fallbacks"`) && !strings.contains(sent[2].body, `"fallbacks"`))
	testing.expect(t, strings.contains(sent[1].headers, "anthropic-beta") && !strings.contains(sent[2].headers, "anthropic-beta"))
}

@(test)
stopping_drains_the_request :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}}, llm = KEY)
	defer close_rig(g)
	brain.submit(&g.b, &g.s, DESIGN)
	brain.tick(&g.b, &g.s)
	testing.expect_value(t, len(sent), 1)
	brain.cancel(&g.b)
	for _ in 0 ..< 4 {
		brain.tick(&g.b, &g.s)
	}
	phase, _ := brain.status(&g.b)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect_value(t, delivered, 1)
	testing.expect_value(t, len(sent), 1)
}

JEV_MODELS :: `{"models":[{"name":"m-1","description":"","release_date":"2026-01-01"},{"name":"m-2","description":"","release_date":"2026-05-01"}]}`
UNCLEAR :: "yeet zorp the lid"
LID :: "part lid { box([10, 10, 2]) } part cup(at=[0, 0, 20]) { box([10, 10, 10]) }"

@(test)
jev_picks_the_tool :: proc(t: ^T) {
	g := open_rig(LID, {{200, JEV_MODELS, ""}, {200, `{"model":"m-2","answers":{"tool":{"type":"choice","choice":"delete","confidence":0.93,"probabilities":{"delete":0.93}}},"usage":{"input_tokens":1}}`, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, UNCLEAR)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, core.find_named(&g.s.doc, "lid") == core.NONE_NODE)
	testing.expect(t, core.find_named(&g.s.doc, "cup") != core.NONE_NODE)
	testing.expect_value(t, brain.steps(&g.b)[0].source, brain.Source.Jev)
	testing.expect_value(t, sent[0].url, brain.JEV_MODELS_URL)
	testing.expect_value(t, sent[1].url, brain.JEV_URL)
	valid_json(t, sent[1].body)
	testing.expect(t, strings.contains(sent[1].body, `"model":"m-2"`))
	testing.expect(t, strings.contains(sent[1].body, `"delete":`))
	testing.expect(t, strings.contains(sent[1].headers, "Authorization: Bearer test-key-value"))
	no_key_in_view(t, g)
}

@(test)
jev_trouble_falls_back :: proc(t: ^T) {
	for r in ([]Reply{{401, `{"error":"bad key"}`, ""}, {422, `{"detail":[{"msg":"bad question"}]}`, ""}, {200, "{}", ""}, {200, `{"answers":{"tool":{"type":"choice","choice":"delete","confidence":0.2}}}`, ""}}) {
		g := open_rig(LID, {{200, JEV_MODELS, ""}, r}, jev = KEY)
		defer close_rig(g)
		before := source_of(g)
		phase, _ := ask(g, UNCLEAR)
		testing.expectf(t, phase == .Need_Choice, "%v gave %v", r, phase)
		testing.expect_value(t, source_of(g), before)
		testing.expect_value(t, len(sent), 2)
	}
}

@(test)
jev_hands_open_design_to_the_llm :: proc(t: ^T) {
	g := open_rig(LID, {{200, JEV_MODELS, ""}, {200, `{"answers":{"tool":{"type":"choice","choice":"open_design","confidence":0.9}}}`, ""}, {200, MODELS, ""}, {200, END_TURN, ""}}, jev = KEY, llm = KEY)
	defer close_rig(g)
	phase, note := ask(g, UNCLEAR)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, len(sent), 4)
}

@(test)
direct_commands_never_use_the_network :: proc(t: ^T) {
	g := open_rig(LID, nil, jev = KEY, llm = KEY)
	defer close_rig(g)
	for p in ([]string{"add a box 20x10x5", "move the lid up 10", "delete the lid", "undo"}) {
		phase, note := ask(g, p)
		testing.expectf(t, phase == .Done, "%s: %v %s", p, phase, note)
	}
	testing.expect_value(t, len(sent), 0)
}

@(test)
jev_fills_a_missing_target :: proc(t: ^T) {
	g := open_rig(LID, {{200, JEV_MODELS, ""}, {200, `{"answers":{"tool":{"type":"choice","choice":"delete","confidence":0.9}}}`, ""}, {200, `{"answers":{"target":{"type":"choice","choice":"cup","confidence":0.8}}}`, ""}}, jev = KEY)
	defer close_rig(g)
	phase, note := ask(g, "yeet zorp the vessel")
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, len(sent), 3)
	valid_json(t, sent[2].body)
	testing.expect(t, strings.contains(sent[2].body, `"cup"`) && strings.contains(sent[2].body, `"lid"`))
	testing.expect(t, core.find_named(&g.s.doc, "cup") == core.NONE_NODE)
	testing.expect(t, core.find_named(&g.s.doc, "lid") != core.NONE_NODE)
	no_key_in_view(t, g)
}
