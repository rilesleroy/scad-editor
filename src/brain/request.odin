package brain

import "core:fmt"
import "core:strings"
import "z:core"

MAX_TRIES :: 5

@(private)
seconds :: proc(b: ^Brain) -> f64 {
	if b.host != nil && b.host.now != nil {
		return b.host.now()
	}
	return f64(b.ticks) / 60
}

@(private)
start_request :: proc(b: ^Brain, kind: Request_Kind, method, url: string, headers: []core.Http_Header, body: []u8) {
	b.request = {
		kind    = kind,
		method  = method,
		url     = url,
		headers = headers,
		body    = body,
		give_up = seconds(b) + JEV_PATIENCE,
	}
	b.request.id = b.host.http_start({method, url, headers, body})
	b.request.waiting = true
}

@(private)
retry_wait :: proc(tries: int) -> f64 {
	return f64(uint(1) << uint(min(tries, 5)))
}

@(private)
tick_request :: proc(b: ^Brain, s: ^core.Session) -> bool {
	q := &b.request
	if q.kind == .None || !online(b) {
		request_failed(b, s, 0, "", b.host.refusal(.Online) if online_refused(b) else "The connection was lost.")
		return true
	}
	if !q.waiting {
		if seconds(b) < q.retry_at {
			return false
		}
		q.id = b.host.http_start({q.method, q.url, q.headers, q.body})
		q.waiting = true
		return false
	}
	response, known := b.host.http_poll(q.id)
	quick := q.kind == .Jev_Models || q.kind == .Jev_Route || q.kind == .Jev_Params
	if known && !response.done {
		if quick && seconds(b) >= q.give_up {
			append(&b.stale, q.id)
			q.waiting = false
			request_failed(b, s, 0, "", "")
			return true
		}
		return false
	}
	q.waiting = false
	status := known ? response.status : 0
	body := known ? strings.clone(string(response.body), scratch(b)) : ""
	problem := known ? strings.clone(response.error, scratch(b)) : "The connection was lost."
	if status >= 200 && status < 300 && problem == "" {
		kind := q.kind
		b.request = {}
		switch kind {
		case .Jev_Models:
			jev_models_done(b, s, body)
		case .Jev_Route:
			jev_route_done(b, s, body)
		case .Jev_Params:
			jev_params_done(b, s, body)
		case .Llm_Models:
			llm_models_done(b, s, body)
		case .Llm_Message:
			llm_message_done(b, s, body)
		case .None:
		}
		return true
	}
	transient := status == 0 || status == 408 || status == 409 || status == 429 && json_string_at(body, "error", "code") != "insufficient_quota" || status >= 500
	limit := quick ? 2 : MAX_TRIES
	q.tries += 1
	if transient && q.tries < limit {
		q.retry_at = seconds(b) + retry_wait(q.tries - 1)
		reason := status == 429 ? "Rate limited" : status == 0 ? "No connection" : "The service is busy"
		b.note = fmt.aprintf("%s. Trying again.", reason, allocator = scratch(b))
		return true
	}
	request_failed(b, s, status, body, problem)
	return true
}

@(private)
request_failed :: proc(b: ^Brain, s: ^core.Session, status: int, body, problem: string) {
	kind := b.request.kind
	switch kind {
	case .Jev_Models, .Jev_Route, .Jev_Params:
		b.request = {}
		if status == 401 || status == 402 || status == 403 {
			b.jev.refused = key_mark(b)
		}
		b.jev.problem = jev_problem(status)
		if kind == .Jev_Params {
			b.segments[b.at].jev_filled = true
			set_phase(b, .Filling, describe_tool(b.segments[b.at].class))
			return
		}
		b.jev.asked = true
		escalate(b, s)
	case .Llm_Models, .Llm_Message:
		if llm_recover(b, status, body) {
			return
		}
		b.request = {}
		fail_with(b, llm_problem(b.llm.provider, status, body, problem))
	case .None:
		b.request = {}
		fail_with(b, problem)
	}
}
