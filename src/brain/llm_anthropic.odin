package brain

import "core:fmt"
import "core:strings"
import "z:core"

LLM_URL :: "https://api.anthropic.com/v1/messages"
LLM_MODELS_URL :: "https://api.anthropic.com/v1/models?limit=1000"
LLM_VERSION :: "2026-10-21"
LLM_FALLBACK_BETA :: "server-side-fallback-2026-07-01"
LLM_SECRET :: "anthropic"
LLM_MODEL_SECRET :: "anthropic_model"

@(private)
anthropic_headers :: proc(b: ^Brain) -> []core.Http_Header {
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
	strings.write_string(&out, b.llm.tool_lists[.Anthropic])
	strings.write_string(&out, `,"messages":[`)
	strings.write_string(&out, strings.to_string(b.llm.messages))
	strings.write_string(&out, `]}`)
	return out.buf[:]
}

@(private)
anthropic_text :: proc(content: string) -> string {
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
write_anthropic_result :: proc(out: ^strings.Builder, id, text: string, failed: bool) {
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
read_anthropic_reply :: proc(body: string) -> (reply: Llm_Reply) {
	content, has_content := json_get(body, "content")
	reason := json_string_at(body, "stop_reason")
	if !has_content || reason == "" {
		return
	}
	reply.content = content
	reply.text = anthropic_text(content)
	switch reason {
	case "refusal":
		reply.end = .Declined
	case "schema_enforcement_failed":
		reply.end = .Invalid
	case "max_tokens":
		reply.end = .Cut_Off
	case "model_context_window_exceeded":
		reply.end = .Too_Long
	case "pause_turn":
		reply.end = .Paused
	case "tool_use":
		reply.end = .Tools
	case:
		reply.end = .Finished
	}
	if reply.end != .Tools {
		return
	}
	calls := make([dynamic]Llm_Call, context.temp_allocator)
	items := json_items(content)
	for raw in json_next(&items) {
		if json_string_at(raw, "type") != "tool_use" {
			continue
		}
		input, _ := json_get(raw, "input")
		append(&calls, Llm_Call{json_string_at(raw, "id"), json_string_at(raw, "name"), input, strings.has_prefix(input, "{")})
	}
	reply.calls = calls[:]
	return
}
