package brain

import "core:fmt"
import "core:strconv"
import "core:strings"
import "z:core"
import "z:tools"

Stated :: struct {
	value: f64,
	label: Label,
	unit:  Unit,
	place: bool,
	named: bool,
	found: bool,
}

Given :: struct {
	key:   string,
	value: f64,
	taken: bool,
}

Grade :: enum u8 {
	Exact,
	Derived,
}

RADIUS_KEYS := [?]string{"r", "r1", "r2", "k", "radius", "value", "cond"}
ACROSS_KEYS := [?]string{"d", "diameter", "drill", "hole", "value", "cond", "size", "bore", "w", "thick", "countersink"}
UPRIGHT_BARRED := [?]string{"r", "r1", "r2", "d", "diameter", "k", "n", "angle", "count"}
PLACE_KEYS := [?]string{"at", "to", "by", "value"}
HALF_KEYS := [?]string{"r", "r1", "r2", "radius", "value", "min", "max"}
DOUBLE_KEYS := [?]string{"d", "diameter", "value"}
SIGNED_KEYS := [?]string{"by", "angle", "value", "min", "rot"}

settle :: proc(r: ^Reader) {
	if r.last >= 0 && r.last < len(r.settled) {
		r.settled[r.last] = true
	}
}

@(private)
near :: proc(a, b: f64) -> bool {
	return abs(a - b) <= 6e-5 + 1e-6 * max(abs(a), abs(b))
}

@(private)
fits :: proc(s: Stated, g: Given, grade: Grade) -> bool {
	if grade == .Exact {
		if !near(s.value, g.value) {
			return false
		}
		if s.place {
			return one_of(g.key, PLACE_KEYS[:])
		}
		#partial switch s.label {
		case .Radius, .Radius_A, .Radius_B, .Corner:
			return one_of(g.key, RADIUS_KEYS[:])
		case .Diameter, .Bore, .Outer, .Inner:
			return one_of(g.key, ACROSS_KEYS[:])
		case .Height, .Deep:
			return !one_of(g.key, UPRIGHT_BARRED[:])
		}
		return true
	}
	if s.place {
		return false
	}
	half := one_of(g.key, HALF_KEYS[:]) && near(s.value / 2, abs(g.value))
	double := one_of(g.key, DOUBLE_KEYS[:]) && near(s.value * 2, g.value)
	opposite := one_of(g.key, SIGNED_KEYS[:]) && near(-s.value, g.value)
	#partial switch s.label {
	case .Radius, .Radius_A, .Radius_B, .Corner:
		return double
	case .Height, .Deep:
		return opposite
	case .None:
		return half || opposite || (s.unit == .Volt && near(s.value * 10, g.value))
	}
	return half || opposite
}

@(private)
text_numbers :: proc(out: ^[dynamic]Given, key, text: string) {
	if strings.has_prefix(text, "#") {
		return
	}
	for i := 0; i < len(text); {
		if !is_digit(text[i]) {
			i += 1
			continue
		}
		j, dot := i, -1
		for j < len(text) && (is_digit(text[j]) || (text[j] == '.' && dot < 0 && j + 1 < len(text) && is_digit(text[j + 1]))) {
			if text[j] == '.' {
				dot = j
			}
			j += 1
		}
		whole, _ := strconv.parse_f64(text[i:j])
		scale := 1.0
		if j < len(text) {
			switch text[j] {
			case 'p':
				scale = 1e-12
			case 'n':
				scale = 1e-9
			case 'u':
				scale = 1e-6
			case 'm':
				scale = 1e-3
			case 'k':
				scale = 1e3
			case 'M':
				scale = 1e6
			}
		}
		append(out, Given{key = key, value = whole * scale})
		if scale != 1 {
			append(out, Given{key = key, value = whole})
		}
		if dot > 0 && i > 0 {
			first, _ := strconv.parse_f64(text[i:dot])
			second, _ := strconv.parse_f64(text[dot + 1:j])
			append(out, Given{key = key, value = first}, Given{key = key, value = second})
		}
		i = j
	}
}

@(private)
gather :: proc(f: ^Fill) -> [dynamic]Given {
	out := make([dynamic]Given, 0, 32, context.temp_allocator)
	for c, i in f.calls {
		first, same := true, 0
		for other, k in f.calls {
			if other.tool == c.tool {
				first &&= k >= i
				same += 1
			}
		}
		if first && same > 1 {
			append(&out, Given{key = "count", value = f64(same)})
		}
		for a in c.args {
			if a.name == "color" || a.name == "source" {
				continue
			}
			switch v in a.value {
			case f64:
				append(&out, Given{key = a.name, value = v})
			case bool:
				if a.name == "corners" && v {
					append(&out, Given{key = "count", value = 4})
				}
			case string:
				text_numbers(&out, a.name, v)
			case []f64:
				for x in v {
					append(&out, Given{key = a.name, value = x})
				}
			case []string:
				for x in v {
					text_numbers(&out, a.name, x)
				}
			}
		}
	}
	return out
}

@(private)
in_a_name :: proc(r: ^Reader, token: int) -> bool {
	for ref in r.refs {
		if token >= ref.token && token < ref.token + ref.count {
			return true
		}
	}
	return false
}

@(private)
changes_model :: proc(f: ^Fill) -> bool {
	for c in f.calls {
		if c.def != nil && c.def.mutates && c.tool != "select" && c.tool != "undo" && c.tool != "redo" {
			return true
		}
	}
	return false
}

check_numbers :: proc(f: ^Fill, r: ^Reader) {
	if f.ask != "" || !changes_model(f) {
		return
	}
	list := make([dynamic]Stated, 0, 12, context.temp_allocator)
	for q in r.quantities {
		t := r.tokens[q.token]
		if r.settled[q.token] || in_a_name(r, q.token) || t.num == 1 && (t.spoken && t.unit == .None || t.unit == .Second) {
			continue
		}
		append(&list, Stated{value = q.value, label = q.label, unit = q.unit, named = q.label != .None && q.label != .Taken})
	}
	for i in 0 ..< r.dim_count {
		append(&list, Stated{value = r.dims[i], unit = .Length})
	}
	for i in 0 ..< 3 {
		if r.at_mask[i] && r.at_count > 0 {
			append(&list, Stated{value = r.at[i], unit = .Length, place = true})
		}
	}
	if len(list) == 0 {
		return
	}
	pool := gather(f)
	for grade in Grade {
		for named in ([]bool{true, false}) {
			for &s in list {
				if s.found || (s.named || s.place) != named {
					continue
				}
				for &g in pool {
					if !g.taken && fits(s, g, grade) {
						g.taken, s.found = true, true
						break
					}
				}
			}
		}
	}
	for s in list {
		if !s.found {
			ask_number(f, s)
			return
		}
	}
}

@(private)
ask_number :: proc(f: ^Fill, s: Stated) {
	unit := ""
	#partial switch s.unit {
	case .Length:
		unit = " mm"
	case .Degree:
		unit = " degrees"
	case .Volt:
		unit = " V"
	case .Percent:
		unit = " percent"
	}
	f.ask = fmt.tprintf("I am not sure what to do with %s%s, so that step was not done. Say what it measures, such as 20 mm high or 5 mm radius.", number_text(s.value), unit)
	f.missing = "number"
	clear(&f.options)
}

created_nodes :: proc(r: ^Reader, accept: tools.Kinds) -> []core.Node_Id {
	out := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	if r.b == nil {
		return out[:]
	}
	outer: for st in r.b.steps {
		if !st.result.ok || !one_of(st.tool, []string{"add_shape", "add_component", "add_part", "add_board", "duplicate"}) {
			continue
		}
		id := tools.adapt_to(r.d, st.result.node, accept)
		if id == core.NONE_NODE {
			continue
		}
		for x in out {
			if x == id {
				continue outer
			}
		}
		append(&out, id)
	}
	return out[:]
}

group_nodes :: proc(r: ^Reader, accept: tools.Kinds) -> []core.Node_Id {
	current := tools.current_nodes(r.s, accept)
	if len(current) > 1 {
		return current
	}
	if made := created_nodes(r, accept); len(made) > 1 {
		return made
	}
	return current
}

PLURAL_NOUNS := [?]string{"parts", "shapes", "pieces", "bodies", "things", "objects", "ones", "items", "solids", "components", "selected", "of"}

plural_words :: proc(r: ^Reader) -> (plural: bool, wanted: int) {
	plural = says(r, "them", "these", "those", "both")
	if says(r, "both") {
		wanted = 2
	}
	for t, i in r.tokens {
		if t.kind != .Number || t.unit != .None || t.num < 2 || t.num > 24 || t.num != f64(int(t.num)) {
			continue
		}
		if is_word(r, i - 1, "these", "those", "both", "all") || is_word(r, i - 1, "the") && t.spoken || is_word(r, i + 1, ..PLURAL_NOUNS[:]) {
			if one_of(r.g.class, []string{"add_shape", "add_component", "duplicate", "add_pattern", "cut_hole"}) {
				continue
			}
			plural, wanted = true, int(t.num)
			r.settled[i] = true
			for &q in r.quantities {
				if q.token == i {
					q.used, q.label = true, .Taken
				}
			}
		}
	}
	return
}

EACH_CLASSES := [?]string{"set_material", "set_field", "delete", "set_visibility", "round_edges", "hollow", "move", "rotate", "scale", "duplicate", "cut_hole"}
EACH_KINDS :: tools.EVERYTHING - tools.Kinds{.Param, .Let, .Material, .Check}

@(private)
listed_nodes :: proc(r: ^Reader) -> []core.Node_Id {
	if len(r.refs) < 2 || !one_of(r.g.class, []string{"set_material", "round_edges", "hollow", "scale", "rotate", "set_field"}) {
		return nil
	}
	out := make([dynamic]core.Node_Id, 0, len(r.refs), context.temp_allocator)
	for ref, i in r.refs {
		if ref.node == core.NONE_NODE {
			return nil
		}
		if i > 0 {
			joined := false
			for k in r.refs[i - 1].token + r.refs[i - 1].count ..< ref.token {
				if is_word(r, k, "and") || r.tokens[k].low == "," {
					joined = true
				} else if !is_word(r, k, "the", "my", "also", "both") {
					return nil
				}
			}
			if !joined {
				return nil
			}
		}
		append(&out, ref.node)
	}
	return out[:]
}

fill_each :: proc(b: ^Brain, s: ^core.Session, g: ^Segment) -> (f: Fill, done: bool) {
	if !one_of(g.class, EACH_CLASSES[:]) {
		return
	}
	if _, given := extra_of(g, "target"); given {
		return
	}
	hinted := false
	for t in g.tokens {
		hinted ||= t.kind == .Word && one_of(t.low, []string{"them", "these", "those", "both", "everything", "all", "and"}) || t.low == "," || t.kind == .Number && t.unit == .None && t.num >= 2
	}
	if !hinted {
		return
	}
	r := read_segment(b, s, g)
	plural, wanted := plural_words(&r)
	whole := says(&r, "everything") || says(&r, "all") && !says(&r, "edges", "corners", "around", "way", "them", "these", "those", "holes", "sides", "over")
	listed := listed_nodes(&r)
	if len(listed) < 2 && (!plural && !whole || len(r.refs) > 0) {
		return
	}
	group := len(listed) > 1 ? listed : group_nodes(&r, EACH_KINDS)
	if len(listed) > 1 {
		wanted = 0
	} else if whole && !plural {
		if !one_of(g.class, []string{"set_material", "move", "scale", "rotate", "round_edges", "hollow"}) {
			return
		}
		group = side_by_side(&r, core.NONE_NODE)
		if (g.class == "scale" || g.class == "rotate") && len(group) > 1 {
			f.ask = fmt.tprintf("I can only %s one part at a time. Which one?", g.class)
			f.missing = "target"
			f.options = make([dynamic]Choice, 0, 6, context.temp_allocator)
			for id in group[:min(6, len(group))] {
				append(&f.options, Choice{kind = .Argument, label = tools.display_name(r.d, id), arg = {"target", node_ref(r.d, id)}})
			}
			return f, true
		}
	}
	if wanted > 0 && len(group) != wanted {
		f.ask = fmt.tprintf("You said %d, but %d %s selected. Select them first, or name them.", wanted, len(group), len(group) == 1 ? "is" : "are")
		f.missing = "target"
		return f, true
	}
	if len(group) < 2 {
		return
	}
	f.calls = make([dynamic]Call, 0, 8, context.temp_allocator)
	for id in group {
		one := g^
		one.extra = make([dynamic]core.Arg, 0, len(g.extra) + 1, context.temp_allocator)
		append(&one.extra, ..g.extra[:])
		append(&one.extra, core.Arg{"target", node_ref(r.d, id)})
		part := fill_one(b, s, &one)
		if part.ask != "" {
			return part, true
		}
		append(&f.calls, ..part.calls[:])
	}
	return f, true
}
