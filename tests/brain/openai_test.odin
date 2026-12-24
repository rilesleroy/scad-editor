package tests_brain

import "core:fmt"
import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"

OPENAI_MODELS :: `{"object":"list","data":[
{"id":"gpt-9.4-sol-healthcare","object":"model","created":1900000009,"owned_by":"system","shutdown_date":null},
{"id":"gpt-image-9","object":"model","created":1900000008,"owned_by":"system","shutdown_date":null},
{"id":"gpt-live-9","object":"model","created":1900000007,"owned_by":"system","shutdown_date":null},
{"id":"gpt-9.3-astra","object":"model","created":1900000006,"owned_by":"system","shutdown_date":null},
{"id":"gpt-9.3-sol-2030-01-01","object":"model","created":1900000005,"owned_by":"system","shutdown_date":null},
{"id":"gpt-9.10-sol","object":"model","created":1900000004,"owned_by":"system","shutdown_date":"2030-06-01"},
{"id":"gpt-9.1-sol","object":"model","created":1900000001,"owned_by":"system","shutdown_date":null},
{"id":"gpt-9.2-sol","object":"model","created":1900000002,"owned_by":"system","shutdown_date":null},
{"id":"gpt-9-luna","object":"model","created":1900000003,"owned_by":"system","shutdown_date":null},
{"id":"gpt-8.9-sol","object":"model","created":1900000010,"owned_by":"system","shutdown_date":null},
{"id":"gpt-7o","object":"model","created":1700000000,"owned_by":"system","shutdown_date":null},
{"id":"text-embedding-9","object":"model","created":1900000011,"owned_by":"system","shutdown_date":null}
]}`

REAL_OPENAI_TOOL :: #load("replies/openai_tool.json", string)
REAL_OPENAI_MEASURE :: #load("replies/openai_measure.json", string)
OPENAI_END :: `{"id":"resp_9","object":"response","status":"completed","model":"test-model","error":null,"incomplete_details":null,"output":[{"id":"msg_9","type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"I built a stand.","annotations":[]}]}]}`

openai_error :: proc(status: int, code: string) -> Reply {
	return {status, fmt.tprintf(`{{"error":{{"message":"secret detail sk-abc","type":"t","param":null,"code":"%s"}}}}`, code), ""}
}

ask_openai :: proc(t: ^T, answers: []Reply, want: string, requests: int, loc := #caller_location) {
	g := open_rig("param wall(2.4)", answers, openai = KEY)
	defer close_rig(g)
	before := source_of(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Failed, "%v %s", phase, note, loc = loc)
	testing.expectf(t, strings.contains(note, want) && strings.contains(note, "OpenAI"), "%q is not in %q", want, note, loc = loc)
	testing.expectf(t, !strings.contains(note, "sk-abc") && !strings.contains(note, "Anthropic"), "%s", note, loc = loc)
	testing.expect_value(t, len(sent), requests, loc = loc)
	testing.expect_value(t, source_of(g), before, loc = loc)
	no_key_in_view(t, g)
}

@(test)
openai_goes_through_the_tool_loop :: proc(t: ^T) {
	g := open_rig("param wall(2.4)", {{200, OPENAI_MODELS, ""}, {200, REAL_OPENAI_TOOL, ""}, {200, REAL_OPENAI_MEASURE, ""}, {200, OPENAI_END, ""}}, openai = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, note, "I built a stand.")
	testing.expect(t, core.find_named(&g.s.doc, "phone_stand") != core.NONE_NODE)
	steps := brain.steps(&g.b)
	testing.expect_value(t, len(steps), 2)
	testing.expect(t, steps[0].source == .Llm && steps[0].tool == "insert_source" && steps[1].tool == "measure")
	testing.expect_value(t, len(sent), 4)
	testing.expect_value(t, sent[0].url, brain.OPENAI_MODELS_URL)
	for s in sent {
		testing.expect(t, strings.contains(s.headers, "Authorization: Bearer test-key-value"))
		testing.expect(t, !strings.contains(s.headers, "anthropic"))
	}
	for s in sent[1:] {
		testing.expect_value(t, s.url, brain.OPENAI_URL)
		valid_json(t, s.body)
		for needle in ([]string{`"model":"gpt-9.2-sol"`, `"store":false`, `"include":["reasoning.encrypted_content"]`, `{"type":"function","name":"insert_source","description":`, `"strict":false`}) {
			testing.expectf(t, strings.contains(s.body, needle), "%s is missing", needle)
		}
		testing.expect(t, !strings.contains(s.body, "input_schema") && !strings.contains(s.body, `"strict":true`))
	}
	output, _ := brain.json_get(REAL_OPENAI_TOOL, "output")
	items := brain.json_items(output)
	kept := 0
	for raw in brain.json_next(&items) {
		testing.expect(t, strings.contains(sent[2].body, raw) && strings.contains(sent[3].body, raw))
		kept += 1
	}
	testing.expect(t, kept >= 3)
	testing.expect(t, strings.contains(sent[2].body, `{"type":"function_call_output","call_id":"call_insert_source","output":"Added phone_stand`))
	testing.expect(t, strings.contains(sent[3].body, `"call_id":"call_measure"`))
	testing.expect(t, strings.has_prefix(sent[2].body, sent[1].body[:len(sent[1].body) - 2]))
	no_key_in_view(t, g)
}

@(test)
openai_model_choice :: proc(t: ^T) {
	testing.expect_value(t, brain.pick_openai_model(OPENAI_MODELS, ""), "gpt-9.2-sol")
	testing.expect_value(t, brain.pick_openai_model(OPENAI_MODELS, "", "gpt-9.2-sol"), "gpt-9.1-sol")
	testing.expect_value(t, brain.pick_openai_model(OPENAI_MODELS, "gpt-9-luna"), "gpt-9-luna")
	testing.expect_value(t, brain.pick_openai_model(OPENAI_MODELS, "gpt-9.10-sol"), "gpt-9.10-sol")
	testing.expect_value(t, brain.pick_openai_model(OPENAI_MODELS, "nothing"), "")
	testing.expect_value(t, brain.pick_openai_model(`{"data":[{"id":"gpt-10"},{"id":"gpt-9-sol"},{"id":"gpt-"},{"id":"gpt-11-"},{"id":"gpt-x-sol"}]}`, ""), "gpt-10")
	testing.expect_value(t, brain.pick_openai_model(`{"data":[{"id":"gpt-image-9"},{"id":"gpt-7o"}]}`, ""), "")
	ask_openai(t, {{200, `{"data":[{"id":"gpt-image-9"}]}`, ""}}, "Type a model name", 1)
}

@(test)
named_openai_model_is_used :: proc(t: ^T) {
	g := open_rig("", {{200, OPENAI_MODELS, ""}, {200, OPENAI_END, ""}, {200, OPENAI_MODELS, ""}, {200, OPENAI_MODELS, ""}, {200, OPENAI_END, ""}}, openai = KEY)
	defer close_rig(g)
	openai_model = "gpt-9-luna"
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, strings.contains(sent[1].body, `"model":"gpt-9-luna"`))
	openai_model = "gpt-typo"
	phase, note = ask(g, DESIGN)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expectf(t, strings.contains(note, "gpt-typo") && strings.contains(note, "OpenAI"), "%s", note)
	openai_model = ""
	phase, note = ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, strings.contains(sent[4].body, `"model":"gpt-9.2-sol"`))
}

@(test)
one_of_two_keys_is_used :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {200, END_TURN, ""}, {200, OPENAI_MODELS, ""}, {200, OPENAI_END, ""}, {200, MODELS, ""}, {200, END_TURN, ""}}, llm = KEY, openai = KEY)
	defer close_rig(g)
	for choice, i in ([]string{"", brain.OPENAI_SECRET, brain.LLM_SECRET}) {
		llm_provider = choice
		phase, note := ask(g, DESIGN)
		testing.expectf(t, phase == .Done, "%v %s", phase, note)
		testing.expect_value(t, sent[len(sent) - 1].url, i == 1 ? brain.OPENAI_URL : brain.LLM_URL)
		valid_json(t, sent[len(sent) - 1].body)
	}
	testing.expect_value(t, len(sent), 6)
}

@(test)
the_only_key_is_used_whatever_was_chosen :: proc(t: ^T) {
	g := open_rig("", {{200, MODELS, ""}, {200, END_TURN, ""}}, llm = KEY)
	defer close_rig(g)
	llm_provider = brain.OPENAI_SECRET
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect_value(t, sent[1].url, brain.LLM_URL)
}

@(test)
openai_problems_are_named :: proc(t: ^T) {
	models := Reply{200, OPENAI_MODELS, ""}
	ask_openai(t, {openai_error(401, "invalid_api_key")}, "did not accept the key", 1)
	ask_openai(t, {models, openai_error(401, "invalid_api_key")}, "did not accept the key", 2)
	ask_openai(t, {models, openai_error(403, "")}, "permissions", 2)
	ask_openai(t, {models, openai_error(404, "model_not_found"), models, openai_error(404, "model_not_found")}, "does not offer the chosen model", 4)
	ask_openai(t, {models, openai_error(429, "insufficient_quota")}, "no credit left", 2)
	slow, busy, off := openai_error(429, "rate_limit_exceeded"), openai_error(503, ""), Reply{0, "", "Could not connect"}
	ask_openai(t, {models, slow, slow, slow, slow, slow}, "rate limiting", 1 + brain.MAX_TRIES)
	ask_openai(t, {models, busy, busy, busy, busy, busy}, "busy", 1 + brain.MAX_TRIES)
	ask_openai(t, {off, off, off, off, off}, "could not reach OpenAI: Could not connect", brain.MAX_TRIES)
	ask_openai(t, {models, openai_error(400, "context_length_exceeded")}, "too large", 2)
}

@(test)
openai_endings_are_told_apart :: proc(t: ^T) {
	models := Reply{200, OPENAI_MODELS, ""}
	refusal :: `{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"No."}]}]}`
	ask_openai(t, {models, {200, refusal, ""}}, "declined", 2)
	ask_openai(t, {models, {200, `{"status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[]}`, ""}}, "declined", 2)
	ask_openai(t, {models, {200, `{"status":"failed","error":{"code":"invalid_prompt","message":"x"},"output":[]}`, ""}}, "declined", 2)
	ask_openai(t, {models, {200, `{"status":"failed","error":{"code":"server_error","message":"x"},"output":[]}`, ""}}, "busy", 2)
	cut, _ := strings.replace(REAL_OPENAI_TOOL, `"status": "completed",
 "model"`, `"status":"incomplete","model"`, 1, context.temp_allocator)
	cut, _ = strings.replace(cut, `"incomplete_details": null`, `"incomplete_details":{"reason":"max_output_tokens"}`, 1, context.temp_allocator)
	ask_openai(t, {models, {200, cut, ""}, {200, cut, ""}}, "smaller pieces", 3)
	valid_json(t, sent[2].body)
	for body in ([]string{"", "{", "null", "[]", "<html>", `{"status":"completed"}`, `{"status":"completed","output":{}}`, `{"status":"queued","output":[]}`}) {
		ask_openai(t, {models, {200, body, ""}}, "could not read", 2)
	}
}

@(test)
bad_openai_tool_input_is_sent_back :: proc(t: ^T) {
	turn :: `{"status":"completed","output":[{"type":"function_call","call_id":"a","name":"add_shape","arguments":"{\"kind\": bo"},{"type":"function_call","call_id":"b","name":"no_such_tool","arguments":"{}"},{"type":"function_call","call_id":"c","name":"add_shape","arguments":"box"},{"type":"function_call","call_id":"d","name":"add_shape","arguments":"{\"kind\":\"sphere\",\"r\":4}"},{"type":"function_call","call_id":"e","name":"get_tree","arguments":""}]}`
	g := open_rig("", {{200, OPENAI_MODELS, ""}, {200, turn, ""}, {200, OPENAI_END, ""}}, openai = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	body := sent[2].body
	valid_json(t, body)
	testing.expect(t, strings.contains(body, `INVALID_JSON`))
	testing.expect_value(t, strings.count(body, `"output":"ERROR: `), 3)
	testing.expect_value(t, strings.count(body, `"type":"function_call_output"`), 5)
	testing.expect_value(t, count_kind(g, .Sphere), 1)
}

@(test)
openai_reasoning_is_dropped_when_rejected :: proc(t: ^T) {
	no :: `{"error":{"message":"Unsupported parameter: 'reasoning.effort' is not supported with this model.","type":"invalid_request_error","param":"reasoning.effort","code":"unsupported_parameter"}}`
	g := open_rig("", {{200, OPENAI_MODELS, ""}, {400, no, ""}, {200, OPENAI_END, ""}}, openai = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, strings.contains(sent[1].body, `"reasoning":{`) && !strings.contains(sent[2].body, `"reasoning":{`) && !strings.contains(sent[2].body, `"include"`))
	valid_json(t, sent[2].body)
}

@(test)
missing_openai_model_is_replaced :: proc(t: ^T) {
	g := open_rig("", {{200, OPENAI_MODELS, ""}, openai_error(404, "model_not_found"), {200, OPENAI_MODELS, ""}, {200, OPENAI_END, ""}}, openai = KEY)
	defer close_rig(g)
	phase, note := ask(g, DESIGN)
	testing.expectf(t, phase == .Done, "%v %s", phase, note)
	testing.expect(t, strings.contains(sent[3].body, `"model":"gpt-9.1-sol"`))
}

@(test)
stopping_openai_says_so :: proc(t: ^T) {
	g := open_rig("", {{200, OPENAI_MODELS, ""}}, openai = KEY)
	defer close_rig(g)
	brain.submit(&g.b, &g.s, DESIGN)
	for len(sent) == 0 {
		brain.tick(&g.b, &g.s)
	}
	brain.cancel(&g.b)
	phase, note := brain.status(&g.b)
	testing.expect_value(t, phase, brain.Phase.Failed)
	testing.expect_value(t, note, "Stopped waiting for OpenAI. Nothing was changed.")
	for _ in 0 ..< 4 {
		brain.tick(&g.b, &g.s)
	}
	testing.expect_value(t, delivered, 1)
	testing.expect_value(t, len(sent), 1)
}
