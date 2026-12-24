package brain

import "core:fmt"
import "core:mem"
import "core:strings"
import "z:core"
import "z:tools"

ACCEPT_PROB :: f32(0.42)
ACCEPT_MARGIN :: f32(0.12)
CLEAR_PROB :: f32(0.85)
OTHER_CLASS :: "@none"
DESIGN_CLASS :: "@design"
TEMPLATE_PREFIX :: "template:"
LAST_CHOICE :: "Something else"

Phase :: enum {
	Idle,
	Routing,
	Filling,
	Asking_Jev,
	Asking_Llm,
	Need_Choice,
	Done,
	Failed,
}

Source :: enum u8 {
	Router,
	Jev,
	Llm,
	User,
}

Step :: struct {
	tool:       string,
	args:       []core.Arg,
	result:     core.Tool_Result,
	confidence: f32,
	source:     Source,
	segment:    int,
}

Segment :: struct {
	text:       string,
	tokens:     []Token,
	scores:     []Score,
	class:      string,
	confidence: f32,
	sure:       bool,
	source:     Source,
	extra:      [dynamic]core.Arg,
	jev_filled: bool,
}

Choice_Kind :: enum u8 {
	Tool,
	Argument,
	Stop,
}

Choice :: struct {
	kind:  Choice_Kind,
	label: string,
	class: string,
	arg:   core.Arg,
}

Request_Kind :: enum u8 {
	None,
	Jev_Models,
	Jev_Route,
	Jev_Params,
	Llm_Models,
	Llm_Message,
}

Request :: struct {
	kind:     Request_Kind,
	id:       u32,
	tries:    int,
	waiting:  bool,
	retry_at: f64,
	method:   string,
	url:      string,
	headers:  []core.Http_Header,
	body:     []u8,
}

Brain :: struct {
	host:      ^core.Host,
	allocator: mem.Allocator,
	arena:     mem.Dynamic_Arena,
	model:     Model,
	phase:     Phase,
	note:      string,
	prompt:    string,
	segments:  [dynamic]Segment,
	at:        int,
	steps:     [dynamic]Step,
	choices:   [dynamic]Choice,
	labels:    [dynamic]string,
	request:   Request,
	jev:       Jev_State,
	llm:       Llm_State,
	recent:    [dynamic]string,
	ticks:     u64,
	stale:     [dynamic]u32,
}

init :: proc(b: ^Brain, host: ^core.Host) {
	b.host = host
	b.allocator = context.allocator
	mem.dynamic_arena_init(&b.arena, block_allocator = b.allocator, array_allocator = b.allocator, block_size = 64 * 1024, out_band_size = 16 * 1024)
	model_read(&b.model, MODEL_BYTES, b.allocator)
	b.recent = make([dynamic]string, b.allocator)
	b.stale = make([dynamic]u32, b.allocator)
	b.phase = .Idle
	reset_run(b)
}

destroy :: proc(b: ^Brain) {
	model_free(&b.model, b.allocator)
	for r in b.recent {
		delete(r, b.allocator)
	}
	delete(b.recent)
	delete(b.stale)
	delete(b.jev.model, b.allocator)
	llm_free(b)
	mem.dynamic_arena_destroy(&b.arena)
	b^ = {}
}

@(private)
scratch :: proc(b: ^Brain) -> mem.Allocator {
	return mem.dynamic_arena_allocator(&b.arena)
}

@(private)
abandon_request :: proc(b: ^Brain) {
	if b.request.kind != .None && b.request.waiting {
		append(&b.stale, b.request.id)
	}
	b.request = {}
}

@(private)
drain_stale :: proc(b: ^Brain) {
	if !online(b) {
		clear(&b.stale)
		return
	}
	for i := 0; i < len(b.stale); {
		response, known := b.host.http_poll(b.stale[i])
		if !known || response.done {
			unordered_remove(&b.stale, i)
			continue
		}
		i += 1
	}
}

@(private)
reset_run :: proc(b: ^Brain) {
	abandon_request(b)
	mem.dynamic_arena_free_all(&b.arena)
	a := scratch(b)
	b.segments = make([dynamic]Segment, 0, 4, a)
	b.steps = make([dynamic]Step, 0, 8, a)
	b.choices = make([dynamic]Choice, 0, 8, a)
	b.labels = make([dynamic]string, 0, 8, a)
	b.at = 0
	b.note = ""
	b.jev.asked = false
	llm_reset(b)
}

submit :: proc(b: ^Brain, s: ^core.Session, prompt: string) {
	reset_run(b)
	b.prompt = strings.clone(strings.trim_space(prompt), scratch(b))
	if b.prompt == "" {
		b.phase = .Idle
		return
	}
	set_phase(b, .Routing, "Reading your request")
}

cancel :: proc(b: ^Brain) {
	abandon_request(b)
	if b.phase != .Idle && b.phase != .Done && b.phase != .Failed {
		set_phase(b, .Failed, "Stopped.")
	}
}

status :: proc(b: ^Brain) -> (Phase, string) {
	return b.phase, b.note
}

steps :: proc(b: ^Brain) -> []Step {
	return b.steps[:]
}

choices :: proc(b: ^Brain) -> []string {
	if b.phase != .Need_Choice {
		return nil
	}
	return b.labels[:]
}

busy :: proc(b: ^Brain) -> bool {
	#partial switch b.phase {
	case .Routing, .Filling, .Asking_Jev, .Asking_Llm:
		return true
	}
	return false
}

tick :: proc(b: ^Brain, s: ^core.Session) -> (changed: bool) {
	b.ticks += 1
	if len(b.stale) > 0 {
		drain_stale(b)
	}
	switch b.phase {
	case .Idle, .Need_Choice, .Done, .Failed:
		return false
	case .Routing:
		route_prompt(b, s)
		return true
	case .Filling:
		run_segment(b, s)
		return true
	case .Asking_Jev, .Asking_Llm:
		return tick_request(b, s)
	}
	return false
}

@(private)
set_phase :: proc(b: ^Brain, phase: Phase, note: string) {
	b.phase = phase
	b.note = strings.clone(note, scratch(b))
}

@(private)
fail_with :: proc(b: ^Brain, note: string) {
	remember(b, note)
	set_phase(b, .Failed, note)
}

@(private)
finish :: proc(b: ^Brain, note: string) {
	remember(b, note)
	set_phase(b, .Done, note)
}

@(private)
remember :: proc(b: ^Brain, note: string) {
	line := fmt.aprintf("User: %s\nResult: %s", b.prompt, note[:min(len(note), 400)], allocator = b.allocator)
	append(&b.recent, line)
	if len(b.recent) > 6 {
		delete(b.recent[0], b.allocator)
		ordered_remove(&b.recent, 0)
	}
}

secret :: proc(b: ^Brain, name: string) -> string {
	if b.host == nil || b.host.secret_get == nil {
		return ""
	}
	return strings.trim_space(b.host.secret_get(name))
}

@(private)
online :: proc(b: ^Brain) -> bool {
	return b.host != nil && b.host.http_start != nil && b.host.http_poll != nil
}

@(private)
has_jev :: proc(b: ^Brain) -> bool {
	return online(b) && secret(b, JEV_SECRET) != ""
}

@(private)
has_llm :: proc(b: ^Brain) -> bool {
	return online(b) && secret(b, LLM_SECRET) != ""
}

doc_names :: proc(s: ^core.Session, allocator := context.temp_allocator) -> Names {
	d := &s.doc
	out := make([dynamic]string, 0, 32, allocator)
	for n in d.nodes {
		if .Dead in n.flags || n.name == core.NONE_STR {
			continue
		}
		#partial switch n.kind {
		case .Part, .Group, .Joint, .Board, .Def, .Union, .Subtract, .Intersect, .Shell, .Grid, .Polar, .Mirror, .Comp, .Use:
			append(&out, strings.to_lower(core.str(d, n.name), allocator))
		}
		if len(out) >= 400 {
			break
		}
	}
	return Names{out[:]}
}

@(private)
class_tool :: proc(class: string) -> string {
	if strings.has_prefix(class, TEMPLATE_PREFIX) {
		return "insert_source"
	}
	return class
}

route_segment :: proc(b: ^Brain, s: ^core.Session, text: string) -> (g: Segment) {
	a := scratch(b)
	names := doc_names(s)
	raw := tokenize(text)
	tokens := normalize_numbers(raw[:], a)
	for &t in tokens {
		t.low = strings.clone(t.low, a)
		t.raw = strings.clone(t.raw, a)
	}
	correct_tokens(&b.model, tokens[:], names)
	g.text = strings.clone(text, a)
	g.tokens = tokens[:]
	g.extra = make([dynamic]core.Arg, 0, 4, a)
	scores := classify(&b.model, g.tokens, names)
	g.scores = make([]Score, min(len(scores), 24), a)
	copy(g.scores, scores)
	if len(scores) == 0 {
		g.class = DESIGN_CLASS
		return
	}
	g.class = b.model.classes[scores[0].class]
	g.confidence = scores[0].prob
	g.sure = scores[0].prob >= ACCEPT_PROB && scores[0].prob - scores[1].prob >= ACCEPT_MARGIN
	adjust_route(b, s, &g)
	known, strange := word_evidence(&b.model, g.tokens, names)
	if strange > 0 && (known == 0 || strange >= known && g.confidence < CLEAR_PROB) {
		g.sure = false
	}
	if g.class == "clear_model" && (g.confidence < CLEAR_PROB || mentions_name(g.tokens, names)) {
		g.sure = false
	}
	if g.class[0] != '@' {
		if _, ok := tools.find(class_tool(g.class)); !ok {
			g.sure = false
		}
	}
	return
}

FUNCTION_WORDS := [?]string {
	"the", "a", "an", "it", "that", "this", "them", "those", "these", "and", "or", "of", "to", "my", "on", "in", "at", "with", "for", "by", "is", "please", "some", "all", "from", "into", "onto", "up", "out",
}

@(private)
word_evidence :: proc(m: ^Model, tokens: []Token, names: Names) -> (known, strange: int) {
	for i := 0; i < len(tokens); i += 1 {
		t := tokens[i]
		if t.kind != .Word || len(t.low) < 2 || one_of(t.low, FUNCTION_WORDS[:]) {
			continue
		}
		if _, count := match_name(names, tokens, i); count > 0 {
			i += count - 1
			continue
		}
		if _, shaped := shape_of(t.low); shaped || is_refdes(t.low) || is_pin_ref(t.low) || is_net_word(t.low) {
			continue
		}
		if known_word(m, t.low) || known_word(m, stem(t.low)) || strings.contains_rune(t.low, '_') {
			known += 1
		} else if len(t.low) >= 3 {
			strange += 1
		}
	}
	return
}

@(private)
mentions_name :: proc(tokens: []Token, names: Names) -> bool {
	for i in 0 ..< len(tokens) {
		if _, count := match_name(names, tokens, i); count > 0 {
			return true
		}
	}
	return false
}

@(private)
route_prompt :: proc(b: ^Brain, s: ^core.Session) {
	clean := clean_dictation(b.prompt)
	if source_like(clean) {
		g := Segment {
			text       = b.prompt,
			class      = "insert_source",
			confidence = 1,
			sure       = true,
			extra      = make([dynamic]core.Arg, 0, 1, scratch(b)),
		}
		append(&g.extra, core.Arg{"source", b.prompt})
		append(&b.segments, g)
		set_phase(b, .Filling, "Reading source")
		return
	}
	for text in split_steps(clean) {
		append(&b.segments, route_segment(b, s, text))
	}
	if len(b.segments) == 0 {
		fail_with(b, "I did not catch anything to do.")
		return
	}
	for g in b.segments {
		if g.class == DESIGN_CLASS && g.sure && has_llm(b) {
			llm_begin(b, s)
			return
		}
	}
	b.at = 0
	next_segment(b, s)
}

@(private)
source_like :: proc(text: string) -> bool {
	t := strings.trim_space(text)
	word_end := 0
	for word_end < len(t) && t[word_end] >= 'a' && t[word_end] <= 'z' {
		word_end += 1
	}
	if word_end == 0 || core.kind_from_word(t[:word_end]) == .None {
		return false
	}
	open := strings.index_byte(t, '(')
	brace := strings.index_byte(t, '{')
	if open < 0 && brace < 0 {
		return false
	}
	first := open < 0 ? brace : brace < 0 ? open : min(open, brace)
	last := t[len(t) - 1]
	return (last == ')' || last == '}') && len(strings.fields(t[:first], context.temp_allocator)) <= 2
}

@(private)
next_segment :: proc(b: ^Brain, s: ^core.Session) {
	if b.at >= len(b.segments) {
		finish(b, closing_note(b))
		return
	}
	g := &b.segments[b.at]
	if g.sure && g.class != DESIGN_CLASS && g.class != OTHER_CLASS {
		set_phase(b, .Filling, describe_tool(g.class))
		return
	}
	escalate(b, s)
}

@(private)
escalate :: proc(b: ^Brain, s: ^core.Session) {
	g := &b.segments[b.at]
	open_ended := g.class == DESIGN_CLASS && g.sure
	if !open_ended && has_jev(b) && !b.jev.failed && g.source == .Router && !b.jev.asked {
		jev_begin_route(b, s)
		return
	}
	if has_llm(b) {
		llm_begin(b, s)
		return
	}
	if g.class == OTHER_CLASS && g.sure {
		fail_with(b, "That is outside what I can do. I build and edit models, parts, joints and circuit boards.")
		return
	}
	offer_tools(b, s, open_ended ? "That is an open design. Add an Anthropic key for it, or start from one of these." : "I am not sure what you mean. Pick one.")
}

@(private)
closing_note :: proc(b: ^Brain) -> string {
	if len(b.steps) == 0 {
		return "Done."
	}
	parts := make([dynamic]string, 0, 8, context.temp_allocator)
	for st in b.steps {
		if st.result.message == "" || len(parts) > 0 && parts[len(parts) - 1] == st.result.message {
			continue
		}
		append(&parts, st.result.message)
	}
	return strings.join(parts[:], " ", context.temp_allocator)
}

@(private)
clear_choices :: proc(b: ^Brain) {
	clear(&b.choices)
	clear(&b.labels)
}

@(private)
add_choice :: proc(b: ^Brain, c: Choice) {
	a := scratch(b)
	c := c
	c.label = strings.clone(c.label, a)
	c.class = strings.clone(c.class, a)
	c.arg = clone_arg(c.arg, a)
	append(&b.choices, c)
	append(&b.labels, c.label)
}

@(private)
offer_tools :: proc(b: ^Brain, s: ^core.Session, note: string) {
	clear_choices(b)
	g := &b.segments[b.at]
	if g.class == DESIGN_CLASS {
		for t in TEMPLATES[:5] {
			add_choice(b, {kind = .Tool, label = describe_tool(t.class), class = t.class})
		}
	} else {
		for sc in g.scores {
			class := b.model.classes[sc.class]
			if class[0] == '@' || (sc.prob < 0.02 && len(b.choices) >= 2) {
				continue
			}
			if _, ok := tools.find(class_tool(class)); !ok {
				continue
			}
			add_choice(b, {kind = .Tool, label = describe_tool(class), class = class})
			if len(b.choices) >= 4 {
				break
			}
		}
	}
	add_choice(b, {kind = .Stop, label = LAST_CHOICE})
	set_phase(b, .Need_Choice, note)
}

choose :: proc(b: ^Brain, s: ^core.Session, index: int) {
	if b.phase != .Need_Choice || index < 0 || index >= len(b.choices) || b.at >= len(b.segments) {
		return
	}
	c := b.choices[index]
	g := &b.segments[b.at]
	switch c.kind {
	case .Stop:
		clear_choices(b)
		fail_with(b, "Tell me in other words what to change.")
	case .Tool:
		g.class = c.class
		g.source = .User
		g.confidence = 1
		g.sure = true
		clear_choices(b)
		set_phase(b, .Filling, describe_tool(g.class))
	case .Argument:
		append(&g.extra, c.arg)
		clear_choices(b)
		set_phase(b, .Filling, describe_tool(g.class))
	}
}

@(private)
clone_value :: proc(v: core.Value, a: mem.Allocator) -> core.Value {
	switch x in v {
	case f64:
		return x
	case bool:
		return x
	case string:
		return strings.clone(x, a)
	case []f64:
		out := make([]f64, len(x), a)
		copy(out, x)
		return out
	case []string:
		out := make([]string, len(x), a)
		for t, i in x {
			out[i] = strings.clone(t, a)
		}
		return out
	}
	return nil
}

@(private)
clone_arg :: proc(arg: core.Arg, a: mem.Allocator) -> core.Arg {
	return {strings.clone(arg.name, a), clone_value(arg.value, a)}
}

@(private)
clone_args :: proc(args: []core.Arg, a: mem.Allocator) -> []core.Arg {
	out := make([]core.Arg, len(args), a)
	for x, i in args {
		out[i] = clone_arg(x, a)
	}
	return out
}

@(private)
take_result :: proc(b: ^Brain, r: core.Tool_Result) -> core.Tool_Result {
	a := scratch(b)
	out := r
	out.message = strings.clone(r.message, a)
	out.json = strings.clone(r.json, a)
	tools.result_free(r)
	return out
}

@(private)
call_tool :: proc(b: ^Brain, s: ^core.Session, tool: string, args: []core.Arg, g: ^Segment) -> bool {
	kept := clone_args(args, scratch(b))
	r := take_result(b, tools.call(s, tool, kept))
	append(&b.steps, Step{tool = strings.clone(tool, scratch(b)), args = kept, result = r, confidence = g.confidence, source = g.source, segment = b.at})
	return r.ok
}

@(private)
run_segment :: proc(b: ^Brain, s: ^core.Session) {
	g := &b.segments[b.at]
	fill := fill_segment(b, s, g)
	if fill.ask != "" && len(fill.options) > 0 {
		if !g.jev_filled && g.source == .Jev && jev_begin_params(b, s, &fill) {
			return
		}
		clear_choices(b)
		for o in fill.options {
			add_choice(b, o)
		}
		add_choice(b, {kind = .Stop, label = LAST_CHOICE})
		set_phase(b, .Need_Choice, fill.ask)
		return
	}
	if fill.ask != "" {
		if has_llm(b) {
			llm_begin(b, s)
			return
		}
		fail_with(b, fill.ask)
		return
	}
	if !g.jev_filled && g.source == .Jev && jev_begin_params(b, s, &fill) {
		return
	}
	grouped := len(fill.calls) > 1
	if grouped {
		tools.gesture_begin(s)
	}
	ok := true
	for c in fill.calls {
		ok = call_tool(b, s, c.tool, c.args[:], g)
		if !ok {
			break
		}
	}
	if grouped {
		tools.gesture_end(s)
	}
	if !ok {
		last := b.steps[len(b.steps) - 1]
		fail_with(b, last.result.message)
		return
	}
	b.at += 1
	b.jev.asked = false
	next_segment(b, s)
}
