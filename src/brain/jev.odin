package brain

import "core:fmt"
import "core:strings"
import "z:core"
import "z:tools"

JEV_ACCEPT :: 0.5
JEV_YES :: 0.8
JEV_OPEN :: "open_design"
JEV_OUTSIDE :: "not_a_cad_request"
JEV_UNSAID :: "not_said"

Jev_Next :: enum u8 {
	Route,
	Params,
}

Jev_Param :: struct {
	question: string,
	param:    string,
	type:     core.Value_Type,
	numbers:  []f64,
}

Jev_State :: struct {
	model:   string,
	asked:   bool,
	failed:  bool,
	problem: string,
	next:    Jev_Next,
	params:  [dynamic]Jev_Param,
	body:    []Jev_Question,
}

@(private)
jev_send :: proc(b: ^Brain, s: ^core.Session, questions: []Jev_Question, next: Jev_Next) {
	a := scratch(b)
	key := secret(b, JEV_SECRET)
	headers := jev_headers(key, a)
	b.jev.body = questions
	b.jev.next = next
	set_phase(b, .Asking_Jev, next == .Route ? "Choosing the right tool" : "Reading the details")
	model := secret(b, JEV_MODEL_SECRET)
	if model == "" {
		model = b.jev.model
	}
	if model == "" {
		start_request(b, .Jev_Models, "GET", JEV_MODELS_URL, headers, nil)
		return
	}
	names := doc_names(s)
	scene := strings.join(names.list[:min(len(names.list), 60)], ", ", context.temp_allocator)
	body := jev_body(model, b.segments[b.at].text, scene, questions, a)
	start_request(b, next == .Route ? .Jev_Route : .Jev_Params, "POST", JEV_URL, headers, body)
}

@(private)
jev_models_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	delete(b.jev.model, b.allocator)
	b.jev.model = jev_pick_model(body, b.allocator)
	if b.jev.model == "" {
		b.request.kind = b.jev.next == .Route ? .Jev_Route : .Jev_Params
		request_failed(b, s, 0, "", "No decision model is available.")
		return
	}
	jev_send(b, s, b.jev.body, b.jev.next)
}

jev_begin_route :: proc(b: ^Brain, s: ^core.Session) {
	a := scratch(b)
	b.jev.asked = true
	g := &b.segments[b.at]
	labels := make([dynamic]Jev_Label, 0, JEV_MAX_LABELS, a)
	for sc in g.scores {
		class := b.model.classes[sc.class]
		if class[0] == '@' || len(labels) >= JEV_MAX_LABELS - 2 {
			continue
		}
		doc := ""
		if strings.has_prefix(class, TEMPLATE_PREFIX) {
			doc = describe_tool(class)
		} else {
			def, ok := tools.find(class)
			if !ok {
				continue
			}
			doc = def.doc
		}
		name, _ := strings.replace_all(class, ":", "_", a)
		append(&labels, Jev_Label{name, doc})
	}
	append(&labels, Jev_Label{JEV_OPEN, "An open-ended design or a change that needs several steps of engineering judgement."})
	append(&labels, Jev_Label{JEV_OUTSIDE, "Not about a 3D model, a robot, a mechanism or a circuit board."})
	questions := make([]Jev_Question, 1, a)
	questions[0] = {
		name         = "tool",
		type         = .Choice,
		instructions = "The request was typed or dictated to a robot CAD program. Which operation does it ask for?",
		labels       = labels[:],
	}
	jev_send(b, s, questions, .Route)
}

@(private)
jev_route_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	g := &b.segments[b.at]
	answer := jev_answer(body, "tool")
	if !answer.found || answer.confidence < JEV_ACCEPT {
		escalate(b, s)
		return
	}
	switch answer.choice {
	case JEV_OPEN:
		g.class = DESIGN_CLASS
		g.confidence = f32(answer.confidence)
		g.sure = true
		escalate(b, s)
		return
	case JEV_OUTSIDE:
		g.class = OTHER_CLASS
		g.confidence = f32(answer.confidence)
		g.sure = true
		fail_with(b, "That is outside what I can do. I build and edit models, parts, joints and circuit boards.")
		return
	}
	for sc in g.scores {
		class := b.model.classes[sc.class]
		name, _ := strings.replace_all(class, ":", "_", context.temp_allocator)
		if class[0] != '@' && name == answer.choice {
			g.class = class
			g.confidence = f32(answer.confidence)
			g.sure = true
			g.source = .Jev
			set_phase(b, .Filling, describe_tool(class))
			return
		}
	}
	escalate(b, s)
}

@(private)
jev_begin_params :: proc(b: ^Brain, s: ^core.Session, f: ^Fill) -> bool {
	if !has_jev(b) || b.jev.failed || len(f.calls) != 1 || f.calls[0].def == nil || f.calls[0].tool == "insert_source" {
		return false
	}
	a := scratch(b)
	g := &b.segments[b.at]
	c := &f.calls[0]
	questions := make([dynamic]Jev_Question, 0, 6, a)
	b.jev.params = make([dynamic]Jev_Param, 0, 6, a)
	for &p in c.def.params {
		if len(questions) >= 6 {
			break
		}
		_, given := core.arg_get(c.args[:], p.name)
		if given && p.name != f.missing {
			continue
		}
		q := Jev_Question {
			name         = strings.clone(p.name, a),
			instructions = fmt.aprintf("For the operation \"%s\": %s. What does the request say?", c.def.doc, p.doc, allocator = a),
		}
		entry := Jev_Param{question = q.name, param = q.name, type = p.type}
		labels := make([dynamic]Jev_Label, 0, JEV_MAX_LABELS, a)
		#partial switch p.type {
		case .Enum:
			options := strings.fields(p.options, context.temp_allocator)
			if len(options) >= JEV_MAX_LABELS {
				continue
			}
			for o in options {
				append(&labels, Jev_Label{name = strings.clone(o, a)})
			}
		case .Name:
			if !p.req && p.name != f.missing {
				continue
			}
			if p.name == f.missing {
				for o in f.options {
					if text, is_text := o.arg.value.(string); is_text && len(labels) < JEV_MAX_LABELS - 1 {
						append(&labels, Jev_Label{name = strings.clone(text, a), doc = strings.clone(o.label, a)})
					}
				}
			}
		case .Number, .Length, .Angle, .Count:
			if !p.req {
				continue
			}
			numbers := make([dynamic]f64, 0, 8, a)
			for t in g.tokens {
				if t.kind == .Number && len(numbers) < JEV_MAX_LABELS - 1 {
					append(&numbers, t.num)
					append(&labels, Jev_Label{name = number_text(t.num, a)})
				}
			}
			entry.numbers = numbers[:]
		case .Bool:
			q.type = .Noul
			q.instructions = fmt.aprintf("Does the request ask for this: %s?", p.doc, allocator = a)
			append(&questions, q)
			append(&b.jev.params, entry)
			continue
		}
		if len(labels) == 0 {
			continue
		}
		append(&labels, Jev_Label{JEV_UNSAID, "The request does not say."})
		q.labels = labels[:]
		append(&questions, q)
		append(&b.jev.params, entry)
	}
	if len(questions) == 0 {
		return false
	}
	jev_send(b, s, questions[:], .Params)
	return true
}

@(private)
jev_params_done :: proc(b: ^Brain, s: ^core.Session, body: string) {
	g := &b.segments[b.at]
	g.jev_filled = true
	a := scratch(b)
	for p in b.jev.params {
		answer := jev_answer(body, p.question)
		if !answer.found {
			continue
		}
		if p.type == .Bool {
			if answer.yes >= JEV_YES {
				append(&g.extra, core.Arg{p.param, true})
			}
			continue
		}
		if answer.choice == JEV_UNSAID || answer.confidence < JEV_ACCEPT {
			continue
		}
		if len(p.numbers) > 0 {
			for v in p.numbers {
				if number_text(v) == answer.choice {
					append(&g.extra, core.Arg{p.param, v})
					break
				}
			}
			continue
		}
		append(&g.extra, core.Arg{p.param, strings.clone(answer.choice, a)})
	}
	set_phase(b, .Filling, describe_tool(g.class))
}
