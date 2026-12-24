package brain

import "core:strings"
import "z:core"

JEV_URL :: "https://api.typesafe.ai/v1/systemone"
JEV_MODELS_URL :: "https://api.typesafe.ai/v1/models"
JEV_SECRET :: "typesafe"
JEV_MODEL_SECRET :: "typesafe_model"
JEV_MAX_LABELS :: 15

Jev_Question_Type :: enum u8 {
	Choice,
	Noul,
}

Jev_Label :: struct {
	name: string,
	doc:  string,
}

Jev_Question :: struct {
	name:         string,
	type:         Jev_Question_Type,
	instructions: string,
	labels:       []Jev_Label,
}

Jev_Answer :: struct {
	found:      bool,
	choice:     string,
	confidence: f64,
	yes:        f64,
}

jev_body :: proc(model, request, scene: string, questions: []Jev_Question, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	strings.write_string(&b, `{"model":`)
	write_json_text(&b, model)
	strings.write_string(&b, `,"state":{"request":`)
	write_json_text(&b, request)
	if scene != "" {
		write_json_pair(&b, "items_in_model", scene)
	}
	strings.write_string(&b, `},"questions":{`)
	for q, i in questions {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		write_json_text(&b, q.name)
		strings.write_string(&b, q.type == .Choice ? `:{"type":"choice","instructions":` : `:{"type":"noul","instructions":`)
		write_json_text(&b, q.instructions)
		if q.type == .Choice {
			strings.write_string(&b, `,"criteria":{`)
			for l, k in q.labels[:min(len(q.labels), JEV_MAX_LABELS)] {
				if k > 0 {
					strings.write_byte(&b, ',')
				}
				write_json_text(&b, l.name)
				strings.write_byte(&b, ':')
				if l.doc == "" {
					strings.write_string(&b, "null")
				} else {
					write_json_text(&b, l.doc)
				}
			}
			strings.write_byte(&b, '}')
		}
		strings.write_byte(&b, '}')
	}
	strings.write_string(&b, `}}`)
	return b.buf[:]
}

jev_headers :: proc(key: string, allocator := context.allocator) -> []core.Http_Header {
	out := make([]core.Http_Header, 3, allocator)
	out[0] = {"Authorization", strings.concatenate({"Bearer ", key}, allocator)}
	out[1] = {"Content-Type", "application/json"}
	out[2] = {"Accept", "application/json"}
	return out
}

jev_answer :: proc(body: string, name: string) -> (a: Jev_Answer) {
	raw, ok := json_path(body, "answers", name)
	if !ok {
		return
	}
	switch json_string_at(raw, "type") {
	case "choice":
		a.choice = json_string_at(raw, "choice")
		a.confidence, _ = json_number_at(raw, "confidence")
		a.found = a.choice != ""
	case "noul":
		a.yes, a.found = json_number_at(raw, "noul")
	}
	return
}

jev_error :: proc(body: string) -> string {
	if raw, ok := json_get(body, "error"); ok {
		if len(raw) > 0 && raw[0] == '"' {
			return json_text(raw)
		}
		return json_string_at(raw, "message")
	}
	if text := json_string_at(body, "message"); text != "" {
		return text
	}
	detail, ok := json_get(body, "detail")
	if !ok || len(detail) == 0 {
		return ""
	}
	if detail[0] == '"' {
		return json_text(detail)
	}
	items := json_items(detail)
	if first, more := json_next(&items); more {
		return json_string_at(first, "msg")
	}
	return json_string_at(detail, "message")
}

jev_pick_model :: proc(body: string, allocator := context.allocator) -> string {
	list, _ := json_get(body, "models")
	best, best_date := "", ""
	items := json_items(list)
	for raw in json_next(&items) {
		name := json_string_at(raw, "name")
		if name == "" {
			continue
		}
		if strings.has_suffix(name, "latest") {
			return strings.clone(name, allocator)
		}
		date := json_string_at(raw, "release_date")
		if best == "" || date > best_date {
			best, best_date = name, date
		}
	}
	return strings.clone(best, allocator)
}
