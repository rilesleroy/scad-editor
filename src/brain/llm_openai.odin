package brain

import "core:fmt"
import "core:strconv"
import "core:strings"
import "z:core"

OPENAI_URL :: "https://api.openai.com/v1/responses"
OPENAI_MODELS_URL :: "https://api.openai.com/v1/models"
OPENAI_SECRET :: "openai"
OPENAI_MODEL_SECRET :: "openai_model"

OPENAI_LINES := [?]string{"sol", "astra", "terra", "luna", ""}

@(private)
openai_headers :: proc(b: ^Brain) -> []core.Http_Header {
	a := scratch(b)
	out := make([]core.Http_Header, 2, a)
	out[0] = {"Authorization", strings.concatenate({"Bearer ", secret(b, OPENAI_SECRET)}, a)}
	out[1] = {"content-type", "application/json"}
	return out
}

@(private)
openai_rank :: proc(id: string) -> (rank: [3]int, ok: bool) {
	if !strings.has_prefix(id, "gpt-") {
		return
	}
	version, _, line := strings.partition(id[len("gpt-"):], "-")
	if line == "" && strings.has_suffix(id, "-") {
		return
	}
	major, _, minor := strings.partition(version, ".")
	rank[0] = strconv.parse_int(major, 10) or_return
	if minor != "" {
		rank[2] = strconv.parse_int(minor, 10) or_return
	}
	for known, i in OPENAI_LINES {
		if line == known {
			rank[1] = len(OPENAI_LINES) - i
			return rank, true
		}
	}
	return
}

pick_openai_model :: proc(body, wanted: string, missing := "") -> (best: string) {
	list, _ := json_get(body, "data")
	items := json_items(list)
	best_rank: [3]int
	for raw in json_next(&items) {
		id := json_string_at(raw, "id")
		if wanted != "" {
			if id == wanted {
				return id
			}
			continue
		}
		rank, ok := openai_rank(id)
		if !ok || id == missing || json_string_at(raw, "shutdown_date") != "" {
			continue
		}
		for v, i in rank {
			if v != best_rank[i] {
				if v > best_rank[i] {
					best, best_rank = id, rank
				}
				break
			}
		}
	}
	return
}

openai_body :: proc(b: ^Brain, allocator := context.allocator) -> []u8 {
	out := strings.builder_make(allocator)
	strings.write_string(&out, `{"model":`)
	write_json_text(&out, b.llm.model.id)
	fmt.sbprintf(&out, `,"store":false,"max_output_tokens":%d`, LLM_MAX_TOKENS)
	if !b.llm.plain {
		strings.write_string(&out, `,"include":["reasoning.encrypted_content"],"reasoning":{"effort":"medium"}`)
	}
	strings.write_string(&out, `,"instructions":`)
	write_json_text(&out, b.llm.system)
	strings.write_string(&out, `,"tools":`)
	strings.write_string(&out, b.llm.tool_lists[.OpenAI])
	strings.write_string(&out, `,"input":[`)
	strings.write_string(&out, strings.to_string(b.llm.messages))
	strings.write_string(&out, `]}`)
	return out.buf[:]
}

@(private)
write_openai_result :: proc(out: ^strings.Builder, id, text: string, failed: bool) {
	strings.write_string(out, `{"type":"function_call_output","call_id":`)
	write_json_text(out, id)
	strings.write_string(out, `,"output":`)
	write_json_text(out, failed ? strings.concatenate({"ERROR: ", text}, context.temp_allocator) : text)
	strings.write_byte(out, '}')
}

@(private)
rejects_reasoning :: proc(body: string) -> bool {
	param := json_string_at(body, "error", "param")
	message := strings.to_lower(json_string_at(body, "error", "message"), context.temp_allocator)
	return strings.has_prefix(param, "reasoning") || param == "include" || strings.contains(message, "encrypted content")
}

@(private)
openai_problem :: proc(status: int, code: string) -> string {
	switch code {
	case "insufficient_quota":
		return "The OpenAI account has no credit left. Add credit there, then try again."
	case "context_length_exceeded":
		return "The model is too large to send to OpenAI in one request."
	case "model_not_found":
		return "OpenAI does not offer the chosen model to this key. Pick another in settings."
	case "rate_limit_exceeded":
		return "OpenAI is rate limiting this key. Try again in a minute."
	case "server_error":
		return "OpenAI is busy. Try again in a minute."
	case "unsupported_country_region_territory":
		return "OpenAI does not serve this country or region."
	}
	switch status {
	case 403:
		return "OpenAI does not let this key do that. Check the key's permissions in your OpenAI account."
	case 404:
		return "OpenAI does not offer the chosen model to this key. Pick another in settings."
	case 413:
		return "The model is too large to send to OpenAI in one request."
	}
	return ""
}

@(private)
read_openai_reply :: proc(body: string) -> (reply: Llm_Reply) {
	output, has_output := json_get(body, "output")
	switch json_string_at(body, "status") {
	case "completed":
		reply.end = .Finished
	case "incomplete":
		switch json_string_at(body, "incomplete_details", "reason") {
		case "max_output_tokens":
			reply.end = .Cut_Off
		case "content_filter":
			reply.end = .Declined
		case:
			reply.end = .Broken
			reply.problem = "OpenAI stopped before it finished. Try again."
		}
		return
	case "failed":
		code := json_string_at(body, "error", "code")
		switch code {
		case "invalid_prompt", "bio_policy", "misalignment_policy_violation":
			reply.end = .Declined
			return
		}
		reply.end = .Broken
		reply.problem = openai_problem(0, code)
		if reply.problem == "" {
			detail := json_string_at(body, "error", "message")
			reply.problem = detail != "" ? fmt.tprintf("OpenAI could not finish: %s", clip_text(detail, 300)) : "OpenAI could not finish. Try again."
		}
		return
	case "cancelled":
		reply.end = .Broken
		reply.problem = "OpenAI stopped before it finished. Try again."
		return
	case:
		return
	}
	if !has_output || !strings.has_prefix(output, "[") {
		reply.end = .Unreadable
		return
	}
	reply.content = output
	text := strings.builder_make(context.temp_allocator)
	calls := make([dynamic]Llm_Call, context.temp_allocator)
	items := json_items(output)
	for raw in json_next(&items) {
		switch json_string_at(raw, "type") {
		case "function_call":
			input := strings.trim_space(json_string_at(raw, "arguments"))
			append(&calls, Llm_Call{json_string_at(raw, "call_id"), json_string_at(raw, "name"), input, input == "" || strings.has_prefix(input, "{")})
		case "message":
			content, _ := json_get(raw, "content")
			parts := json_items(content)
			for part in json_next(&parts) {
				switch json_string_at(part, "type") {
				case "refusal":
					reply.end = .Declined
					return
				case "output_text":
					words := strings.trim_space(json_string_at(part, "text"))
					if words != "" && strings.builder_len(text) > 0 {
						strings.write_byte(&text, ' ')
					}
					strings.write_string(&text, words)
				}
			}
		}
	}
	reply.text = strings.to_string(text)
	reply.calls = calls[:]
	if len(calls) > 0 {
		reply.end = .Tools
	}
	return
}
