package tests_brain

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"
import "z:brain"
import "z:core"
import "z:lang"
import "z:tools"

T :: testing.T

Reply :: struct {
	status: int,
	body:   string,
	error:  string,
}

Sent :: struct {
	method:  string,
	url:     string,
	body:    string,
	headers: string,
}

@(thread_local)
replies: [dynamic]Reply
@(thread_local)
sent: [dynamic]Sent
@(thread_local)
delivered: int
@(thread_local)
polls: int
@(thread_local)
clock: f64
@(thread_local)
jev_key: string
@(thread_local)
llm_key: string
@(thread_local)
llm_model: string
@(thread_local)
openai_key: string
@(thread_local)
openai_model: string
@(thread_local)
llm_provider: string

fake_start :: proc(req: core.Http_Request) -> u32 {
	a := context.temp_allocator
	b := strings.builder_make(a)
	for h in req.headers {
		fmt.sbprintf(&b, "%s: %s\n", h.name, h.value)
	}
	append(&sent, Sent{strings.clone(req.method, a), strings.clone(req.url, a), strings.clone(string(req.body), a), strings.to_string(b)})
	return u32(len(sent))
}

fake_poll :: proc(id: u32) -> (core.Http_Response, bool) {
	polls += 1
	if polls % 2 == 1 {
		return {id = id}, true
	}
	if delivered >= len(replies) {
		return {}, false
	}
	r := replies[delivered]
	delivered += 1
	return {id = id, status = r.status, body = transmute([]u8)r.body, error = r.error, done = true}, true
}

fake_secret :: proc(name: string) -> string {
	switch name {
	case brain.JEV_SECRET:
		return jev_key
	case brain.LLM_SECRET:
		return llm_key
	case brain.LLM_MODEL_SECRET:
		return llm_model
	case brain.OPENAI_SECRET:
		return openai_key
	case brain.OPENAI_MODEL_SECRET:
		return openai_model
	case brain.LLM_PROVIDER_SECRET:
		return llm_provider
	}
	return ""
}

fake_now :: proc() -> f64 {
	clock += 0.25
	return clock
}

Rig :: struct {
	b:    brain.Brain,
	s:    core.Session,
	host: core.Host,
}

open_rig :: proc(source := "", answers: []Reply = nil, jev := "", llm := "", openai := "") -> ^Rig {
	replies = make([dynamic]Reply, context.temp_allocator)
	append(&replies, ..answers)
	sent = make([dynamic]Sent, context.temp_allocator)
	delivered, polls, clock = 0, 0, 0
	jev_key, llm_key, llm_model = jev, llm, ""
	openai_key, openai_model, llm_provider = openai, "", ""
	g := new(Rig)
	g.host = {
		http_start = fake_start,
		http_poll  = fake_poll,
		secret_get = fake_secret,
		now        = fake_now,
	}
	brain.init(&g.b, &g.host)
	tools.session_init(&g.s)
	if source != "" {
		r := tools.call(&g.s, "replace_source", {{"source", source}})
		if !r.ok {
			fmt.eprintln("fixture failed:", r.message, r.json)
		}
		tools.result_free(r)
	}
	return g
}

close_rig :: proc(g: ^Rig) {
	brain.destroy(&g.b)
	tools.session_free(&g.s)
	free(g)
}

settle :: proc(g: ^Rig) -> (brain.Phase, string) {
	for _ in 0 ..< 4000 {
		if !brain.busy(&g.b) {
			break
		}
		brain.tick(&g.b, &g.s)
	}
	return brain.status(&g.b)
}

ask :: proc(g: ^Rig, prompt: string) -> (brain.Phase, string) {
	brain.submit(&g.b, &g.s, prompt)
	return settle(g)
}

source_of :: proc(g: ^Rig) -> string {
	return lang.print(&g.s.doc, context.temp_allocator)
}

expect_source :: proc(t: ^T, g: ^Rig, needles: ..string, loc := #caller_location) {
	text := source_of(g)
	for n in needles {
		_, note := brain.status(&g.b)
		testing.expectf(t, strings.contains(text, n), "expected %q in\n%s\n(%s)", n, text, note, loc = loc)
	}
}

valid_json :: proc(t: ^T, text: string, loc := #caller_location) {
	_, err := json.parse_string(text, .JSON, false, context.temp_allocator)
	testing.expectf(t, err == nil, "invalid json: %v in %s", err, text[:min(len(text), 600)], loc = loc)
}

count_kind :: proc(g: ^Rig, kind: core.Kind) -> int {
	return len(tools.nodes_of(&g.s.doc, core.ROOT, {kind}))
}
