package brain

import "core:fmt"
import "core:strings"
import "z:core"
import "z:tools"

LLM_URL :: "https://api.anthropic.com/v1/messages"
LLM_MODELS_URL :: "https://api.anthropic.com/v1/models?limit=1000"
LLM_VERSION :: "2026-10-21"
LLM_FALLBACK_BETA :: "server-side-fallback-2026-07-01"
LLM_SECRET :: "anthropic"
LLM_MODEL_SECRET :: "anthropic_model"
LLM_MAX_TOKENS :: 16000
LLM_MAX_TURNS :: 24
LLM_MAX_FAILURES :: 6
RESULT_LIMIT :: 8000

Llm_Model :: struct {
	id:         string,
	line:       string,
	max_tokens: int,
	adaptive:   bool,
	effort:     bool,
	fallbacks:  bool,
}

Llm_State :: struct {
	model:      Llm_Model,
	system:     string,
	tool_list:  string,
	messages:   strings.Builder,
	turns:      int,
	failures:   int,
	truncated:  int,
	plain:      bool,
	repicked:   bool,
}

@(private)
llm_reset :: proc(b: ^Brain) {
	b.llm.messages = {}
	b.llm.turns = 0
	b.llm.failures = 0
	b.llm.truncated = 0
	b.llm.repicked = false
}

@(private)
llm_forget_model :: proc(b: ^Brain) {
	delete(b.llm.model.id, b.allocator)
	delete(b.llm.model.line, b.allocator)
	b.llm.model = {}
}

@(private)
llm_free :: proc(b: ^Brain) {
	llm_forget_model(b)
	delete(b.llm.system, b.allocator)
	delete(b.llm.tool_list, b.allocator)
	b.llm = {}
}

@(private)
llm_headers :: proc(b: ^Brain) -> []core.Http_Header {
	a := scratch(b)
	out := make([dynamic]core.Http_Header, 0, 6, a)
	append(&out, core.Http_Header{"x-api-key", strings.clone(secret(b, LLM_SECRET), a)})
	append(&out, core.Http_Header{"anthropic-version", LLM_VERSION})
	append(&out, core.Http_Header{"content-type", "application/json"})
	when ODIN_OS == .JS {
		append(&out, core.Http_Header{"anthropic-dangerous-direct-browser-access", "true"})
	}
	if b.llm.model.fallbacks && !b.llm.plain {
		append(&out, core.Http_Header{"anthropic-beta", LLM_FALLBACK_BETA})
	}
	return out[:]
}

llm_begin :: proc(b: ^Brain, s: ^core.Session) {
	a := scratch(b)
	b.llm.messages = strings.builder_make(a)
	b.llm.turns = 0
	b.llm.failures = 0
	b.llm.truncated = 0
	strings.write_string(&b.llm.messages, `{"role":"user","content":`)
	write_json_text(&b.llm.messages, request_context(b, s, context.temp_allocator))
	strings.write_byte(&b.llm.messages, '}')
	if b.llm.system == "" {
		b.llm.system = system_prompt(b.allocator)
		list := strings.builder_make(b.allocator)
		write_tools(&list)
		b.llm.tool_list = strings.to_string(list)
	}
	wanted := secret(b, LLM_MODEL_SECRET)
	if b.llm.model.id == "" || (wanted != "" && wanted != b.llm.model.id) {
		set_phase(b, .Asking_Llm, "Choosing a model")
		start_request(b, .Llm_Models, "GET", LLM_MODELS_URL, llm_headers(b), nil)
		return
	}
	llm_send(b)
}

LINE_RANK := [?]string{"opus", "sonnet", "fable"}

@(private)
model_from :: proc(raw: string) -> (m: Llm_Model) {
	m.id = json_string_at(raw, "id")
	m.line = json_string_at(raw, "line")
	limit, _ := json_number_at(raw, "max_tokens")
	m.max_tokens = int(limit)
	m.adaptive = json_true_at(raw, "capabilities", "thinking", "types", "adaptive", "supported")
	m.effort = json_true_at(raw, "capabilities", "effort", "supported")
	m.fallbacks = one_of(m.line, LINE_RANK[:])
	return
}

pick_model :: proc(body, wanted: string) -> (best: Llm_Model) {
	list, _ := json_get(body, "data")
	items := json_items(list)
	best_rank := -1
	best_date := ""
	for raw in json_next(&items) {
		m := model_from(raw)
		if m.id == "" {
			continue
		}
		if wanted != "" && m.id == wanted {
			return m
		}
		state := json_string_at(raw, "lifecycle")
		if state != "" && state != "active" {
			continue
		}
		rank := 0
		for line, i in LINE_RANK {
			if m.line == line {
				rank = len(LINE_RANK) - i
			}
		}
		if m.adaptive && m.effort {
			rank += 10
		}
		date := json_string_at(raw, "created_at")
		if rank > best_rank || (rank == best_rank && date > best_date) {
			best, best_rank, best_date = m, rank, date
		}
	}
	return
}

@(private)
llm_models_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	m := pick_model(body, secret(b, LLM_MODEL_SECRET))
	if m.id == "" {
		fail_with(b, "This key has no models available.")
		return
	}
	llm_forget_model(b)
	b.llm.model = m
	b.llm.model.id = strings.clone(m.id, b.allocator)
	b.llm.model.line = strings.clone(m.line, b.allocator)
	b.llm.plain = false
	llm_send(b)
}

llm_body :: proc(b: ^Brain, allocator := context.allocator) -> []u8 {
	m := &b.llm.model
	out := strings.builder_make(allocator)
	strings.write_string(&out, `{"model":`)
	write_json_text(&out, m.id)
	limit := LLM_MAX_TOKENS
	if m.max_tokens > 0 {
		limit = min(limit, m.max_tokens)
	}
	fmt.sbprintf(&out, `,"max_tokens":%d`, limit)
	if m.adaptive {
		strings.write_string(&out, `,"thinking":{"type":"adaptive"}`)
	}
	if m.effort {
		strings.write_string(&out, `,"output_config":{"effort":"medium"}`)
	}
	if m.fallbacks && !b.llm.plain {
		strings.write_string(&out, `,"fallbacks":"default"`)
	}
	strings.write_string(&out, `,"system":[{"type":"text","text":`)
	write_json_text(&out, b.llm.system)
	strings.write_string(&out, `,"cache_control":{"type":"ephemeral"}}],"tools":`)
	strings.write_string(&out, b.llm.tool_list)
	strings.write_string(&out, `,"messages":[`)
	strings.write_string(&out, strings.to_string(b.llm.messages))
	strings.write_string(&out, `]}`)
	return out.buf[:]
}

@(private)
llm_send :: proc(b: ^Brain) {
	set_phase(b, .Asking_Llm, b.llm.turns == 0 ? "Designing" : "Continuing the design")
	start_request(b, .Llm_Message, "POST", LLM_URL, llm_headers(b), llm_body(b, scratch(b)))
}

@(private)
llm_recover :: proc(b: ^Brain, status: int, body: string) -> bool {
	if b.request.kind != .Llm_Message {
		return false
	}
	if status == 400 && b.llm.model.fallbacks && !b.llm.plain && strings.contains(strings.to_lower(body, context.temp_allocator), "fallback") {
		b.llm.plain = true
		llm_send(b)
		return true
	}
	if status == 404 && !b.llm.repicked && secret(b, LLM_MODEL_SECRET) == "" {
		b.llm.repicked = true
		llm_forget_model(b)
		set_phase(b, .Asking_Llm, "Choosing a model")
		start_request(b, .Llm_Models, "GET", LLM_MODELS_URL, llm_headers(b), nil)
		return true
	}
	return false
}

@(private)
llm_problem :: proc(status: int, body, problem: string) -> string {
	detail := json_string_at(body, "error", "message")
	switch status {
	case 0:
		return problem != "" ? fmt.tprintf("I could not reach Anthropic: %s", problem) : "I could not reach Anthropic."
	case 401, 403:
		return "Anthropic did not accept the key. Check it in settings."
	case 402:
		return "The Anthropic account needs billing set up."
	case 404:
		return "The chosen model is not available to this key. Pick another in settings."
	case 413:
		return "The model is too large to send in one request."
	case 429:
		return "Anthropic is rate limiting this key. Try again in a minute."
	case 500 ..= 599:
		return "Anthropic is busy. Try again in a minute."
	}
	if detail != "" {
		return fmt.tprintf("Anthropic refused the request: %s", detail)
	}
	return fmt.tprintf("Anthropic returned status %d.", status)
}

@(private)
llm_text :: proc(content: string) -> string {
	out := strings.builder_make(context.temp_allocator)
	items := json_items(content)
	for raw in json_next(&items) {
		if json_string_at(raw, "type") != "text" {
			continue
		}
		text := strings.trim_space(json_string_at(raw, "text"))
		if text == "" {
			continue
		}
		if strings.builder_len(out) > 0 {
			strings.write_byte(&out, ' ')
		}
		strings.write_string(&out, text)
	}
	return strings.to_string(out)
}

@(private)
write_tool_result :: proc(out: ^strings.Builder, id, text: string, failed: bool) {
	if strings.builder_len(out^) > 0 {
		strings.write_byte(out, ',')
	}
	strings.write_string(out, `{"type":"tool_result","tool_use_id":`)
	write_json_text(out, id)
	strings.write_string(out, `,"content":`)
	write_json_text(out, text)
	if failed {
		strings.write_string(out, `,"is_error":true`)
	}
	strings.write_byte(out, '}')
}

@(private)
clip_text :: proc(s: string, limit: int) -> string {
	if len(s) <= limit {
		return s
	}
	end := limit
	for end > 0 && s[end] & 0xc0 == 0x80 {
		end -= 1
	}
	return fmt.tprintf("%s ... %d more characters", s[:end], len(s) - end)
}

@(private)
input_args :: proc(b: ^Brain, input: string) -> []core.Arg {
	a := scratch(b)
	args := make([]core.Arg, 1, a)
	args[0] = {"json", strings.clone(clip_text(input, 2000), a)}
	return args
}

@(private)
llm_finish :: proc(b: ^Brain, text: string) {
	changed := 0
	for st in b.steps {
		if st.result.changed {
			changed += 1
		}
	}
	if text != "" {
		finish(b, text)
	} else {
		finish(b, changed > 0 ? closing_note(b) : "Done. Nothing needed to change.")
	}
}

@(private)
llm_message_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	content, has_content := json_get(body, "content")
	reason := json_string_at(body, "stop_reason")
	if !has_content || reason == "" {
		fail_with(b, "Anthropic sent a reply I could not read.")
		return
	}
	text := llm_text(content)
	switch reason {
	case "refusal":
		fail_with(b, "The model declined this request. Try describing the part in other words.")
		return
	case "schema_enforcement_failed":
		b.llm.failures += 1
		if b.llm.failures > 2 {
			fail_with(b, "The model could not produce a valid edit. Try a smaller request.")
			return
		}
		llm_send(b)
		return
	case "max_tokens", "model_context_window_exceeded":
		b.llm.truncated += 1
		if b.llm.truncated > 1 || reason != "max_tokens" {
			fail_with(b, "The design was too long for one reply. Ask for it in smaller pieces.")
			return
		}
		strings.write_string(&b.llm.messages, `,{"role":"user","content":"Your reply was cut off before it finished, and nothing in it was run. Build this in smaller steps, one part per insert_source call."}`)
		llm_send(b)
		return
	case "pause_turn":
		llm_append(b, content)
		b.llm.turns += 1
		if b.llm.turns >= LLM_MAX_TURNS {
			fail_with(b, "I stopped after too many steps. What was built so far is kept.")
			return
		}
		llm_send(b)
		return
	case "tool_use":
	case:
		llm_finish(b, text)
		return
	}
	results := strings.builder_make(context.temp_allocator)
	items := json_items(content)
	failed := 0
	count := 0
	for raw in json_next(&items) {
		if json_string_at(raw, "type") != "tool_use" {
			continue
		}
		count += 1
		id := json_string_at(raw, "id")
		name := json_string_at(raw, "name")
		input, has_input := json_get(raw, "input")
		if !has_input || len(input) == 0 || input[0] != '{' {
			bad := strings.builder_make(context.temp_allocator)
			strings.write_string(&bad, `{"INVALID_JSON":`)
			write_json_text(&bad, has_input ? clip_text(input, 400) : "")
			strings.write_byte(&bad, '}')
			write_tool_result(&results, id, strings.to_string(bad), true)
			failed += 1
			continue
		}
		r := take_result(b, tools.call_json(s, name, input))
		append(&b.steps, Step{tool = strings.clone(name, scratch(b)), args = input_args(b, input), result = r, confidence = 1, source = .Llm, segment = b.at})
		if !r.ok {
			failed += 1
		}
		answer := r.json == "" ? r.message : strings.concatenate({r.message, "\n", r.json}, context.temp_allocator)
		write_tool_result(&results, id, clip_text(answer, RESULT_LIMIT), !r.ok)
	}
	if count == 0 {
		llm_finish(b, text)
		return
	}
	b.llm.failures = failed == count ? b.llm.failures + 1 : 0
	b.llm.turns += 1
	if b.llm.turns >= LLM_MAX_TURNS || b.llm.failures >= LLM_MAX_FAILURES {
		fail_with(b, b.llm.failures >= LLM_MAX_FAILURES ? "The model kept making edits that did not work, so I stopped. Try a smaller request." : "I stopped after too many steps. What was built so far is kept.")
		return
	}
	llm_append(b, content)
	strings.write_string(&b.llm.messages, `,{"role":"user","content":[`)
	strings.write_string(&b.llm.messages, strings.to_string(results))
	strings.write_string(&b.llm.messages, `]}`)
	llm_send(b)
}

@(private)
llm_append :: proc(b: ^Brain, content: string) {
	strings.write_string(&b.llm.messages, `,{"role":"assistant","content":`)
	strings.write_string(&b.llm.messages, content)
	strings.write_byte(&b.llm.messages, '}')
}
