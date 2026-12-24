package brain

import "core:fmt"
import "core:strings"
import "z:core"
import "z:tools"

LLM_PROVIDER_SECRET :: "llm_provider"
LLM_MAX_TOKENS :: 16000
LLM_MAX_TURNS :: 24
LLM_MAX_FAILURES :: 6
RESULT_LIMIT :: 8000

Provider :: enum u8 {
	Anthropic,
	OpenAI,
}

PROVIDER_NAME := [Provider]string {
	.Anthropic = "Anthropic",
	.OpenAI    = "OpenAI",
}

PROVIDER_KEY := [Provider]string {
	.Anthropic = LLM_SECRET,
	.OpenAI    = OPENAI_SECRET,
}

PROVIDER_MODEL := [Provider]string {
	.Anthropic = LLM_MODEL_SECRET,
	.OpenAI    = OPENAI_MODEL_SECRET,
}

Llm_End :: enum u8 {
	Unreadable,
	Finished,
	Tools,
	Paused,
	Declined,
	Invalid,
	Cut_Off,
	Too_Long,
	Broken,
}

Llm_Call :: struct {
	id:       string,
	name:     string,
	input:    string,
	readable: bool,
}

Llm_Reply :: struct {
	end:     Llm_End,
	problem: string,
	text:    string,
	calls:   []Llm_Call,
	content: string,
}

Llm_Model :: struct {
	id:         string,
	line:       string,
	max_tokens: int,
	adaptive:   bool,
	effort:     bool,
	fallbacks:  bool,
	named:      bool,
}

Llm_State :: struct {
	provider:   Provider,
	model:      Llm_Model,
	system:     string,
	tool_lists: [Provider]string,
	messages:   strings.Builder,
	turns:      int,
	failures:   int,
	truncated:  int,
	plain:      bool,
	repicked:   bool,
	missing:    string,
}

@(private)
llm_reset :: proc(b: ^Brain) {
	b.llm.messages = {}
	b.llm.turns = 0
	b.llm.failures = 0
	b.llm.truncated = 0
	b.llm.repicked = false
	b.llm.missing = ""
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
	for list in b.llm.tool_lists {
		delete(list, b.allocator)
	}
	b.llm = {}
}

@(private)
llm_provider :: proc(b: ^Brain) -> (p: Provider, ok: bool) {
	anthropic := secret(b, LLM_SECRET) != ""
	openai := secret(b, OPENAI_SECRET) != ""
	if openai && (!anthropic || secret(b, LLM_PROVIDER_SECRET) == OPENAI_SECRET) {
		return .OpenAI, true
	}
	return .Anthropic, anthropic
}

@(private)
llm_headers :: proc(b: ^Brain) -> []core.Http_Header {
	return b.llm.provider == .OpenAI ? openai_headers(b) : anthropic_headers(b)
}

llm_begin :: proc(b: ^Brain, s: ^core.Session) {
	a := scratch(b)
	provider, _ := llm_provider(b)
	if provider != b.llm.provider {
		llm_forget_model(b)
		b.llm.provider = provider
	}
	b.llm.messages = strings.builder_make(a)
	b.llm.turns = 0
	b.llm.failures = 0
	b.llm.truncated = 0
	strings.write_string(&b.llm.messages, `{"role":"user","content":`)
	write_json_text(&b.llm.messages, request_context(b, s, context.temp_allocator))
	strings.write_byte(&b.llm.messages, '}')
	if b.llm.system == "" {
		b.llm.system = system_prompt(b.allocator)
	}
	if b.llm.tool_lists[provider] == "" {
		list := strings.builder_make(b.allocator)
		write_tools(&list, provider)
		b.llm.tool_lists[provider] = strings.to_string(list)
	}
	wanted := secret(b, PROVIDER_MODEL[provider])
	if b.llm.model.id == "" || wanted != "" && wanted != b.llm.model.id || wanted == "" && b.llm.model.named {
		llm_list_models(b)
		return
	}
	llm_send(b)
}

@(private)
llm_list_models :: proc(b: ^Brain) {
	set_phase(b, .Asking_Llm, "Choosing a model")
	start_request(b, .Llm_Models, "GET", b.llm.provider == .OpenAI ? OPENAI_MODELS_URL : LLM_MODELS_URL, llm_headers(b), nil)
}

@(private)
llm_models_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	wanted := secret(b, PROVIDER_MODEL[b.llm.provider])
	m: Llm_Model
	if b.llm.provider == .OpenAI {
		m.id = pick_openai_model(body, wanted, b.llm.missing)
		if m.id == "" {
			fail_with(b, wanted != "" ? fmt.tprintf("OpenAI does not offer a model called %s to this key. Check the name in settings.", clip_text(wanted, 60)) : "I could not tell which OpenAI model to use. Type a model name in settings.")
			return
		}
	} else {
		m = pick_model(body, wanted)
	}
	if m.id == "" {
		fail_with(b, "This key has no models available.")
		return
	}
	llm_forget_model(b)
	b.llm.model = m
	b.llm.model.id = strings.clone(m.id, b.allocator)
	b.llm.model.named = wanted != "" && wanted == m.id
	b.llm.model.line = strings.clone(m.line, b.allocator)
	b.llm.plain = false
	llm_send(b)
}

@(private)
llm_send :: proc(b: ^Brain) {
	set_phase(b, .Asking_Llm, b.llm.turns == 0 ? "Designing" : "Continuing the design")
	if b.llm.provider == .OpenAI {
		start_request(b, .Llm_Message, "POST", OPENAI_URL, llm_headers(b), openai_body(b, scratch(b)))
	} else {
		start_request(b, .Llm_Message, "POST", LLM_URL, llm_headers(b), llm_body(b, scratch(b)))
	}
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
	if b.llm.provider == .OpenAI && status == 400 && !b.llm.plain && rejects_reasoning(body) {
		b.llm.plain = true
		llm_send(b)
		return true
	}
	gone := status == 404 || b.llm.provider == .OpenAI && status == 403 && json_string_at(body, "error", "code") == "model_not_found"
	if gone && !b.llm.repicked && secret(b, PROVIDER_MODEL[b.llm.provider]) == "" {
		b.llm.repicked = true
		b.llm.missing = strings.clone(b.llm.model.id, scratch(b))
		llm_forget_model(b)
		llm_list_models(b)
		return true
	}
	return false
}

@(private)
llm_problem :: proc(provider: Provider, status: int, body, problem: string) -> string {
	name := PROVIDER_NAME[provider]
	if provider == .OpenAI {
		if text := openai_problem(status, json_string_at(body, "error", "code")); text != "" {
			return text
		}
	}
	detail := json_string_at(body, "error", "message")
	switch status {
	case 0:
		return problem != "" ? fmt.tprintf("I could not reach %s: %s", name, problem) : fmt.tprintf("I could not reach %s.", name)
	case 401, 403:
		return fmt.tprintf("%s did not accept the key. Check it in settings.", name)
	case 402:
		return fmt.tprintf("The %s account needs billing set up.", name)
	case 404:
		return "The chosen model is not available to this key. Pick another in settings."
	case 413:
		return "The model is too large to send in one request."
	case 429:
		return fmt.tprintf("%s is rate limiting this key. Try again in a minute.", name)
	case 500 ..= 599:
		return fmt.tprintf("%s is busy. Try again in a minute.", name)
	}
	if detail != "" {
		return fmt.tprintf("%s refused the request: %s", name, detail)
	}
	return fmt.tprintf("%s returned status %d.", name, status)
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
	openai := b.llm.provider == .OpenAI
	reply := openai ? read_openai_reply(body) : read_anthropic_reply(body)
	who := openai ? "OpenAI" : "The model"
	switch reply.end {
	case .Unreadable:
		fail_with(b, fmt.tprintf("%s sent a reply I could not read.", PROVIDER_NAME[b.llm.provider]))
		return
	case .Broken:
		fail_with(b, reply.problem)
		return
	case .Declined:
		fail_with(b, fmt.tprintf("%s declined this request. Try describing the part in other words.", who))
		return
	case .Invalid:
		b.llm.failures += 1
		if b.llm.failures > 2 {
			fail_with(b, fmt.tprintf("%s could not produce a valid edit. Try a smaller request.", who))
			return
		}
		llm_send(b)
		return
	case .Cut_Off, .Too_Long:
		b.llm.truncated += 1
		if b.llm.truncated > 1 || reply.end == .Too_Long {
			fail_with(b, openai ? "The design was too long for one OpenAI reply. Ask for it in smaller pieces." : "The design was too long for one reply. Ask for it in smaller pieces.")
			return
		}
		strings.write_string(&b.llm.messages, `,{"role":"user","content":"Your reply was cut off before it finished, and nothing in it was run. Build this in smaller steps, one part per insert_source call."}`)
		llm_send(b)
		return
	case .Paused:
		llm_append(b, reply.content)
		b.llm.turns += 1
		if b.llm.turns >= LLM_MAX_TURNS {
			fail_with(b, "I stopped after too many steps. What was built so far is kept.")
			return
		}
		llm_send(b)
		return
	case .Finished:
		llm_finish(b, reply.text)
		return
	case .Tools:
	}
	if len(reply.calls) == 0 {
		llm_finish(b, reply.text)
		return
	}
	results := strings.builder_make(context.temp_allocator)
	failed := 0
	for c in reply.calls {
		if !c.readable {
			bad := strings.builder_make(context.temp_allocator)
			strings.write_string(&bad, `{"INVALID_JSON":`)
			write_json_text(&bad, clip_text(c.input, 400))
			strings.write_byte(&bad, '}')
			llm_result(b, &results, c.id, strings.to_string(bad), true)
			failed += 1
			continue
		}
		r := take_result(b, tools.call_json(s, c.name, c.input))
		append(&b.steps, Step{tool = strings.clone(c.name, scratch(b)), args = input_args(b, c.input), result = r, confidence = 1, source = .Llm, segment = b.at})
		if !r.ok {
			failed += 1
		}
		answer := r.json == "" ? r.message : strings.concatenate({r.message, "\n", r.json}, context.temp_allocator)
		llm_result(b, &results, c.id, clip_text(answer, RESULT_LIMIT), !r.ok)
	}
	b.llm.failures = failed == len(reply.calls) ? b.llm.failures + 1 : 0
	b.llm.turns += 1
	if b.llm.failures >= LLM_MAX_FAILURES {
		fail_with(b, fmt.tprintf("%s kept making edits that did not work, so I stopped. Try a smaller request.", who))
		return
	}
	if b.llm.turns >= LLM_MAX_TURNS {
		fail_with(b, "I stopped after too many steps. What was built so far is kept.")
		return
	}
	llm_append(b, reply.content)
	strings.write_string(&b.llm.messages, openai ? "," : `,{"role":"user","content":[`)
	strings.write_string(&b.llm.messages, strings.to_string(results))
	strings.write_string(&b.llm.messages, openai ? "" : `]}`)
	llm_send(b)
}

@(private)
llm_result :: proc(b: ^Brain, out: ^strings.Builder, id, text: string, failed: bool) {
	if strings.builder_len(out^) > 0 {
		strings.write_byte(out, ',')
	}
	if b.llm.provider == .OpenAI {
		write_openai_result(out, id, text, failed)
	} else {
		write_anthropic_result(out, id, text, failed)
	}
}

@(private)
llm_append :: proc(b: ^Brain, content: string) {
	if b.llm.provider == .OpenAI {
		items := json_items(content)
		for raw in json_next(&items) {
			strings.write_byte(&b.llm.messages, ',')
			strings.write_string(&b.llm.messages, raw)
		}
		return
	}
	strings.write_string(&b.llm.messages, `,{"role":"assistant","content":`)
	strings.write_string(&b.llm.messages, content)
	strings.write_byte(&b.llm.messages, '}')
}
