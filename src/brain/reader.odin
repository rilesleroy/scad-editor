package brain

import "core:strings"
import "z:core"
import "z:tools"

Label :: enum u8 {
	None,
	Radius,
	Diameter,
	Height,
	Width,
	Length,
	Deep,
	Thick,
	Wall,
	Angle,
	Sides,
	Low,
	High,
	Step,
	Spacing,
	Edge,
	Radius_A,
	Radius_B,
	Pins,
	Layers,
	Teeth,
	Bore,
	Sink,
	Clearance,
	Corner,
	Outer,
	Inner,
	Ring,
	Taken,
}

Label_Word :: struct {
	word:      string,
	label:     Label,
	adjective: bool,
}

LABEL_WORDS := [?]Label_Word {
	{"radius", .Radius, false},
	{"rad", .Radius, false},
	{"r", .Radius, false},
	{"diameter", .Diameter, false},
	{"diam", .Diameter, false},
	{"dia", .Diameter, false},
	{"d", .Diameter, false},
	{"across", .Diameter, true},
	{"height", .Height, false},
	{"h", .Height, false},
	{"tall", .Height, true},
	{"high", .Height, true},
	{"width", .Width, false},
	{"w", .Width, false},
	{"wide", .Width, true},
	{"length", .Length, false},
	{"long", .Length, true},
	{"depth", .Deep, false},
	{"deep", .Deep, true},
	{"thickness", .Thick, false},
	{"thick", .Thick, true},
	{"wall", .Wall, false},
	{"walls", .Wall, false},
	{"walled", .Wall, false},
	{"angle", .Angle, false},
	{"sides", .Sides, false},
	{"sided", .Sides, true},
	{"min", .Low, false},
	{"minimum", .Low, false},
	{"max", .High, false},
	{"maximum", .High, false},
	{"step", .Step, false},
	{"steps", .Step, false},
	{"apart", .Spacing, true},
	{"spacing", .Spacing, false},
	{"spaced", .Spacing, false},
	{"pitch", .Spacing, false},
	{"every", .Spacing, false},
	{"inset", .Edge, false},
	{"r1", .Radius_A, false},
	{"r2", .Radius_B, false},
	{"pin", .Pins, true},
	{"pins", .Pins, true},
	{"way", .Pins, true},
	{"layer", .Layers, true},
	{"layers", .Layers, true},
	{"teeth", .Teeth, true},
	{"tooth", .Teeth, true},
	{"bore", .Bore, false},
	{"countersink", .Sink, false},
	{"countersunk", .Sink, false},
	{"clearance", .Clearance, false},
	{"gap", .Clearance, false},
}

Quantity :: struct {
	token: int,
	value: f64,
	unit:  Unit,
	label: Label,
	used:  bool,
}

Ref :: struct {
	text:  string,
	token: int,
	count: int,
	node:  core.Node_Id,
	named: bool,
	kind:  core.Kind,
	maybe: []core.Node_Id,
	inside: bool,
}

Reader :: struct {
	b:          ^Brain,
	s:          ^core.Session,
	d:          ^core.Document,
	g:          ^Segment,
	tokens:     []Token,
	quantities: [dynamic]Quantity,
	refs:       [dynamic]Ref,
	dims:       [3]f64,
	dim_count:  int,
	dim_token:  int,
	at:         [3]f64,
	at_count:   int,
	at_mask:    [3]bool,
	count:      int,
	claimed:    []bool,
	settled:    []bool,
	last:       int,
}

label_of :: proc(low: string) -> (Label_Word, bool) {
	for l in LABEL_WORDS {
		if l.word == low {
			return l, true
		}
	}
	return {}, false
}

is_word :: proc(r: ^Reader, i: int, words: ..string) -> bool {
	return i >= 0 && i < len(r.tokens) && r.tokens[i].kind == .Word && one_of(r.tokens[i].low, words)
}

find_word :: proc(r: ^Reader, words: ..string) -> int {
	for t, i in r.tokens {
		if t.kind == .Word && one_of(t.low, words) {
			return i
		}
	}
	return -1
}

says :: proc(r: ^Reader, words: ..string) -> bool {
	return find_word(r, ..words) >= 0
}

@(private)
is_joiner :: proc(t: Token) -> bool {
	return t.low == "x" || t.low == "by" || t.low == "*"
}

@(private)
is_length :: proc(u: Unit) -> bool {
	return u == .Length || u == .Mil || u == .None
}

read_vector :: proc(r: ^Reader, start: int) -> (v: [3]f64, mask: [3]bool, count, end: int) {
	i := start
	axis := -1
	named := false
	scale := 0.0
	bare: [3]bool
	loop: for i < len(r.tokens) && count < 3 {
		t := r.tokens[i]
		switch {
		case t.kind == .Number && is_length(t.unit) && !r.claimed[i]:
			if t.unit == .None && i + 1 < len(r.tokens) && r.tokens[i + 1].kind == .Word && count > 0 && !named {
				if l, ok := label_of(r.tokens[i + 1].low); ok && l.adjective {
					break loop
				}
			}
			slot := axis >= 0 ? axis : count
			v[slot] = t.num
			mask[slot] = true
			bare[slot] = t.scale == 0
			if t.scale > 0 {
				scale = t.scale
			}
			axis = -1
			count += 1
			end = i + 1
		case t.low == "x" && i + 1 < len(r.tokens) && (count == 0 || named):
			axis, named = 0, true
		case t.low == "y":
			axis, named = 1, true
		case t.low == "z":
			axis, named = 2, true
		case t.low == "," || t.low == "(" || t.low == "[" || t.low == "=" || t.low == ":" || t.low == "x" || t.low == "by":
		case t.low == "and" && count > 0 && i + 1 < len(r.tokens) && (r.tokens[i + 1].kind == .Number || is_word(r, i + 1, "y", "z")):
		case:
			break loop
		}
		i += 1
	}
	if scale > 0 && scale != 1 {
		for k in 0 ..< 3 {
			if mask[k] && bare[k] {
				v[k] *= scale
			}
		}
	}
	if count == 1 && !named {
		return {}, {}, 0, start
	}
	return
}

@(private)
claim :: proc(r: ^Reader, from, to: int) {
	for i in from ..< min(to, len(r.tokens)) {
		r.claimed[i] = true
	}
}

@(private)
is_size_text :: proc(r: ^Reader, start, end: int) -> bool {
	for i in start + 1 ..< end - 1 {
		if is_joiner(r.tokens[i]) && r.tokens[i - 1].kind == .Number && r.tokens[i + 1].kind == .Number {
			return true
		}
	}
	return false
}

@(private)
read_position :: proc(r: ^Reader) {
	for t, i in r.tokens {
		start := -1
		if t.kind == .Word && (t.low == "at" || t.low == "to" || t.low == "position" || t.low == "coordinates" || t.low == "@") {
			start = i + 1
		}
		if t.low == "@" {
			start = i + 1
		}
		if start < 0 {
			continue
		}
		for is_word(r, start, "position", "coordinates", "coordinate", "point", "location", "of") {
			start += 1
		}
		v, mask, count, end := read_vector(r, start)
		if count == 0 || t.low == "to" && r.g.class != "move" && is_size_text(r, start, end) {
			continue
		}
		r.at, r.at_mask, r.at_count = v, mask, count
		claim(r, i, end)
		return
	}
	i := find_word(r, "origin")
	if i >= 0 {
		r.at, r.at_mask, r.at_count = {}, {true, true, true}, 3
	}
}

@(private)
read_dims :: proc(r: ^Reader) {
	for i := 0; i < len(r.tokens); i += 1 {
		t := r.tokens[i]
		if t.kind != .Number || r.claimed[i] || !is_length(t.unit) {
			continue
		}
		items: [3]f64
		scales: [3]f64
		n := 1
		items[0], scales[0] = t.num, t.scale
		j := i + 1
		for n < 3 && j + 1 < len(r.tokens) {
			k := j
			if _, ok := label_of(r.tokens[k].low); ok && r.tokens[k].kind == .Word && k + 2 < len(r.tokens) && is_joiner(r.tokens[k + 1]) {
				k += 1
			}
			if !is_joiner(r.tokens[k]) && r.tokens[k].low != "," {
				break
			}
			if r.tokens[k + 1].kind != .Number || !is_length(r.tokens[k + 1].unit) || r.claimed[k + 1] {
				break
			}
			if r.tokens[k].low == "," && k + 2 < len(r.tokens) {
				if _, labelled := label_of(r.tokens[k + 2].low); labelled {
					break
				}
			}
			items[n], scales[n] = r.tokens[k + 1].num, r.tokens[k + 1].scale
			n += 1
			j = k + 2
		}
		if n < 2 {
			continue
		}
		last := 0.0
		for x in scales {
			if x > 0 {
				last = x
			}
		}
		for k in 0 ..< n {
			if scales[k] == 0 && last > 0 {
				items[k] *= last
			}
		}
		if n == 2 && is_word(r, j, "and") && j + 1 < len(r.tokens) && r.tokens[j + 1].kind == .Number && is_word(r, j + 2, "thick", "tall", "high", "deep") {
			items[2] = r.tokens[j + 1].num
			n = 3
			j += 3
		}
		r.dims, r.dim_count, r.dim_token = items, n, i
		claim(r, i, j)
		return
	}
}

MODIFIERS := [?]string{"base", "bottom", "top", "upper", "lower", "outer", "inner", "outside", "inside", "major", "minor", "tube", "ring", "corner", "edge", "overall", "total", "small", "big", "second"}

@(private)
modify_label :: proc(r: ^Reader, q: ^Quantity, at: int) {
	if q.label != .Radius && q.label != .Diameter {
		return
	}
	across := q.label == .Diameter
	scale := across ? 0.5 : 1.0
	switch {
	case is_word(r, at, "corner", "edge"):
		q.label = .Corner
	case is_word(r, at, "outer", "outside", "overall", "total"):
		q.label = .Outer
		scale = across ? 1.0 : 2.0
	case is_word(r, at, "inner", "inside"):
		q.label = .Inner
		scale = across ? 1.0 : 2.0
	case is_word(r, at, "top", "upper", "second", "small", "tube", "minor"):
		q.label = .Radius_B
	case is_word(r, at, "bottom", "base", "lower", "ring", "big", "major"):
		q.label = .Radius_A
	case:
		return
	}
	q.value *= scale
}

@(private)
end_width :: proc(r: ^Reader, i: int) -> (Label, bool) {
	if r.g.class != "add_shape" || !says(r, "cone", "frustum", "funnel", "taper", "tapered") {
		return .None, false
	}
	for side in ([]int{i + 1, i - 1}) {
		k := side
		for is_word(r, k, "at", "the", "of", "is", "a", "on", "wide") && abs(k - i) < 5 {
			k += side > i ? 1 : -1
		}
		if is_word(r, k, "top", "tip") {
			return .Radius_B, true
		}
		if is_word(r, k, "bottom", "base") {
			return .Radius_A, true
		}
	}
	return .None, false
}

@(private)
drop_old_values :: proc(r: ^Reader) {
	replacing := one_of(r.g.class, []string{"set_field", "set_param", "round_edges", "hollow"})
	for t, i in r.tokens {
		if t.kind != .Number || r.claimed[i] {
			continue
		}
		k := i
		for is_word(r, k - 1, "the", "a", "just", "at") {
			k -= 1
		}
		old := is_word(r, k - 1, "not", "was") || is_word(r, k - 1, "of") && is_word(r, k - 2, "instead") || is_word(r, k - 1, "than") && is_word(r, k - 2, "rather")
		if !old && replacing && is_word(r, k - 1, "from") && !says(r, "limit", "limits", "range", "between", "restrict") {
			for later in i + 1 ..< min(len(r.tokens), i + 4) {
				old ||= is_word(r, later, "to") && later + 1 < len(r.tokens) && r.tokens[later + 1].kind == .Number
			}
		}
		if old {
			r.claimed[i] = true
		}
	}
}

@(private)
read_quantities :: proc(r: ^Reader) {
	taken := make([]bool, len(r.tokens), context.temp_allocator)
	last := -1
	for t, i in r.tokens {
		if t.kind == .Number && !r.claimed[i] {
			last = i
		}
	}
	trailing := false
	if last >= 0 {
		for i in last + 1 ..< min(len(r.tokens), last + 4) {
			if _, ok := label_of(r.tokens[i].low); ok && r.tokens[i].kind == .Word {
				trailing = true
				break
			}
			if !is_word(r, i, "in", "of", "a") {
				break
			}
		}
	}
	for t, i in r.tokens {
		if t.kind != .Number || r.claimed[i] {
			continue
		}
		q := Quantity{token = i, value = t.num, unit = t.unit}
		next := i + 1
		for next < len(r.tokens) && next < i + 3 && (is_word(r, next, "in", "of", "a", "more", "each") || r.tokens[next].low == "-") {
			next += 1
		}
		if next + 1 < len(r.tokens) && is_word(r, next, ..MODIFIERS[:]) {
			if l, ok := label_of(r.tokens[next + 1].low); ok && r.tokens[next + 1].kind == .Word && (!l.adjective || l.label == .Diameter) {
				next += 1
			}
		}
		after: Label_Word
		has_after := false
		if next < len(r.tokens) && r.tokens[next].kind == .Word && !taken[next] {
			after, has_after = label_of(r.tokens[next].low)
			if has_after && !after.adjective && !trailing && next + 1 < len(r.tokens) {
				k := next + 1
				for k < len(r.tokens) && k < next + 3 && (is_word(r, k, "of", "is", "to", "at") || r.tokens[k].low == "=" || r.tokens[k].low == ":") {
					k += 1
				}
				if k < len(r.tokens) && r.tokens[k].kind == .Number && !r.claimed[k] {
					has_after = false
				}
			}
			if has_after && (after.label == .Pins || after.label == .Layers || after.label == .Teeth || after.label == .Sides) && t.unit != .None {
				has_after = false
			}
		}
		if r.g.class == "add_shape" && (is_word(r, i + 1, "above", "below", "over", "under", "beneath", "behind", "beside", "away") || is_word(r, i + 1, "to", "left", "right", "in") && (is_word(r, i + 2, "of", "front") || is_word(r, i + 3, "left", "right"))) {
			q.label = .Spacing
			append(&r.quantities, q)
			continue
		}
		if is_word(r, i + 1, "from", "in", "off", "away") {
			for k in i + 1 ..< min(len(r.tokens), i + 6) {
				if is_word(r, k, "edge", "edges", "side", "sides", "border") {
					q.label = .Edge
					break
				}
			}
			if q.label == .Edge {
				append(&r.quantities, q)
				continue
			}
		}
		prev := i - 1
		for prev >= 0 && prev > i - 5 && (is_word(r, prev, "of", "is", "to", "at", "a", "an", "be", "should", "about", "around", "with", "by", "from", "the", "it") || r.tokens[prev].low == "=" || r.tokens[prev].low == ":") {
			prev -= 1
		}
		before: Label_Word
		has_before := false
		if prev >= 0 && r.tokens[prev].kind == .Word && !taken[prev] {
			before, has_before = label_of(r.tokens[prev].low)
			if has_before && (before.label == .Pins || before.label == .Teeth) {
				has_before = false
			}
		}
		if has_after && (after.adjective || !has_before) {
			q.label = after.label
			taken[next] = true
			if next > i + 1 {
				modify_label(r, &q, next - 1)
			}
		} else if has_before {
			q.label = before.label
			taken[prev] = true
			modify_label(r, &q, prev - 1)
		} else if side, ok := end_width(r, i); ok {
			q.label = side
			q.value /= 2
		}
		if q.label == .None && is_word(r, i + 1, "rounded", "corner", "corners", "round", "edge", "fillet") && t.unit == .Length {
			q.label = .Corner
		}
		if r.g.class == "cut_hole" || r.g.class == "add_mounting_hole" {
			ringed := is_word(r, i + 1, "circle", "ring", "pcd") || is_word(r, i + 1, "bolt", "diameter", "radius") && is_word(r, i + 2, "circle", "ring", "pcd")
			for k := i - 1; k >= 0 && k > i - 6; k -= 1 {
				if is_word(r, k, "circle", "ring", "pcd") {
					ringed = true
				}
				if r.tokens[k].kind != .Word || !is_word(r, k, "circle", "ring", "pcd", "bolt", "of", "a", "with", "diameter", "radius", "is", "at", "on", "in", "around") {
					break
				}
			}
			if ringed {
				q.value *= q.label == .Radius ? 2 : 1
				q.label = .Ring
			}
		}
		if q.label == .None && t.unit == .Degree {
			q.label = .Angle
		}
		append(&r.quantities, q)
	}
	i := find_word(r, "between", "from")
	if i >= 0 {
		first, second := -1, -1
		for q, k in r.quantities {
			if q.token > i && q.label != .Edge {
				if first < 0 {
					first = k
				} else if second < 0 {
					second = k
				}
			}
		}
		if first >= 0 && second >= 0 && is_word(r, r.quantities[second].token - 1, "and", "to") && r.quantities[second].token - r.quantities[first].token == 2 {
			r.quantities[first].label = .Low
			r.quantities[second].label = .High
		}
	}
}

COUNTED := [?]string {
	"holes", "hole", "copies", "copy", "times", "of", "vias", "cubes", "boxes", "spheres", "cylinders", "pegs", "resistors", "capacitors", "caps", "leds", "buttons", "items", "instances", "screws", "bolts",
	"posts", "standoffs", "rods", "discs", "disks", "rings", "cones", "blocks", "balls", "wheels", "motors", "headers", "connectors", "diodes", "transistors", "mosfets", "openings", "slots", "evenly", "equally", "plates", "bars",
	"mounting", "switches", "chips", "servos", "dof", "wheeled", "fingers", "finger", "channel", "channels",
}

@(private)
read_count :: proc(r: ^Reader) {
	for &q in r.quantities {
		if (q.unit != .None && q.unit != .Factor) || q.label != .None || q.value < 1 || q.value > 1000 || q.value != f64(int(q.value)) {
			continue
		}
		if (q.unit == .Factor && one_of(r.g.class, []string{"add_pattern", "duplicate", "cut_hole", "add_component", "add_shape"})) || is_word(r, q.token + 1, "axis", "axes", "joint", "joints", "steps") {
			r.count = int(q.value)
			q.used = true
			q.label = .Taken
			return
		}
		for k in q.token + 1 ..< min(len(r.tokens), q.token + 6) {
			t := r.tokens[k]
			if t.kind == .Number && (t.unit != .None || k > q.token + 1) {
				continue
			}
			if t.kind != .Word {
				break
			}
			if one_of(t.low, COUNTED[:]) {
				if _, shaped := shape_of(t.low); r.g.class == "add_shape" && !shaped && !one_of(t.low, []string{"copies", "copy", "times", "of", "items", "instances"}) {
					break
				}
				r.count = int(q.value)
				q.used = true
				q.label = .Taken
				return
			}
			if is_word(r, k, "and", "in", "on", "at", "with", "to", "apart") {
				break
			}
		}
	}
	if says(r, "corners") && r.count == 0 {
		r.count = 0
	}
}

@(private)
new_item_word :: proc(r: ^Reader, i: int) -> bool {
	for k := i - 1; k >= 0 && k > i - 5; k -= 1 {
		if is_word(r, k, "a", "an", "another", "new", "some") {
			return true
		}
		if is_word(r, k, "the", "this", "that", "my", "on", "to", "of", "in", "from", "and") {
			return false
		}
	}
	return false
}

@(private)
find_component :: proc(r: ^Reader, type: string) -> core.Node_Id {
	#reverse for id in created_nodes(r, {.Comp}) {
		if tools.prop_word(r.d, id, .Type) == type {
			return id
		}
	}
	for id in tools.current_nodes(r.s, {.Comp}) {
		if r.d.nodes[id].kind == .Comp && tools.prop_word(r.d, id, .Type) == type {
			return id
		}
	}
	found := core.NONE_NODE
	for id in tools.nodes_of(r.d, core.ROOT, {.Comp}) {
		if tools.prop_word(r.d, id, .Type) != type {
			continue
		}
		if found != core.NONE_NODE {
			return core.NONE_NODE
		}
		found = id
	}
	return found
}

@(private)
likely_node :: proc(r: ^Reader, kind: core.Kind) -> (core.Node_Id, []core.Node_Id) {
	all := tools.nodes_of(r.d, core.ROOT, {kind})
	if len(all) == 0 {
		return core.NONE_NODE, nil
	}
	current := tools.current_nodes(r.s, tools.EVERYTHING)
	for id in current {
		if r.d.nodes[id].kind == kind {
			return id, all
		}
	}
	#reverse for id in created_nodes(r, tools.EVERYTHING) {
		if r.d.nodes[id].kind == kind {
			return id, all
		}
	}
	loose, count := core.NONE_NODE, 0
	for n in all {
		if r.d.nodes[n].parent == core.ROOT {
			loose = n
			count += 1
		}
	}
	if count == 1 {
		return loose, all
	}
	for id in current {
		inside, held := core.NONE_NODE, 0
		for n in all {
			for up := r.d.nodes[n].parent; up != core.NONE_NODE && up != core.ROOT; up = r.d.nodes[up].parent {
				if up == id {
					inside = n
					held += 1
					break
				}
			}
		}
		if held == 1 {
			return inside, all
		}
	}
	return core.NONE_NODE, all
}

@(private)
inside_nodes :: proc(r: ^Reader, phrase: string) -> []core.Node_Id {
	cut := strings.index(phrase, " in ")
	if cut < 0 {
		return nil
	}
	owner := core.find_named(r.d, phrase[cut + 4:])
	shape, ok := shape_of(phrase[:cut])
	if !ok || owner == core.NONE_NODE {
		return nil
	}
	return tools.nodes_of(r.d, owner, {shape.kind})
}

INSIDE_CLASSES := [?]string{"set_material", "set_field", "delete", "round_edges", "hollow", "scale", "rotate", "rename", "select", "measure", "duplicate"}

@(private)
describes_end :: proc(r: ^Reader, i: int) -> bool {
	if !one_of(r.tokens[i].low, MODIFIERS[:]) {
		return false
	}
	if r.g.class != "add_shape" {
		return is_word(r, i + 1, "radius", "diameter") && is_word(r, i + 2, "of")
	}
	if is_word(r, i + 1, "radius", "diameter", "width") || i > 0 && r.tokens[i - 1].kind == .Number {
		return true
	}
	k := i - 1
	for is_word(r, k, "the", "its") {
		k -= 1
	}
	return is_word(r, k, "at") && k > 0 && r.tokens[k - 1].kind == .Number && says(r, "cone", "frustum", "funnel", "taper", "tapered")
}

@(private)
read_refs :: proc(r: ^Reader) {
	names := doc_names(r.s)
	making := one_of(r.g.class, []string{"add_shape", "add_component", "add_board"})
	for i := 0; i < len(r.tokens); i += 1 {
		t := r.tokens[i]
		if t.kind != .Word || t.low == "" {
			continue
		}
		if index, count := match_name(names, r.tokens, i); count > 0 {
			if names_follow(i > 0 ? r.tokens[i - 1].low : "") && !is_word(r, i - 1, "rename") {
				continue
			}
			if count == 1 && describes_end(r, i) {
				continue
			}
			node := core.find_named(r.d, names.list[index])
			append(&r.refs, Ref{text = core.str(r.d, r.d.nodes[node].name), token = i, count = count, node = node, named = true})
			i += count - 1
			continue
		}
		if is_refdes(t.low) && !making {
			append(&r.refs, Ref{text = strings.to_upper(t.low, context.temp_allocator), token = i, count = 1})
			continue
		}
		if making && !is_word(r, i - 1, "the") {
			continue
		}
		if part, is_part := component_of(t.low); is_part && !making && is_word(r, i - 1, "the", "that", "this", "my") {
			if id := find_component(r, part.type); id != core.NONE_NODE {
				append(&r.refs, Ref{text = tools.name_of(r.d, id), token = i, count = 1, node = id, named = true})
				continue
			}
		}
		if r.g.class == "add_pattern" && is_word(r, i, "pattern") {
			continue
		}
		s, shaped := shape_of(t.low)
		if !shaped && !is_word(r, i, "hole", "holes", "cut", "pattern", "joint", "board", "pcb", "via", "trace", "zone") {
			continue
		}
		if new_item_word(r, i) || (!shaped && is_word(r, i, "cut", "hole", "holes") && !is_word(r, i - 1, "the", "that", "this", "last", "first", "second")) {
			continue
		}
		if t.low == "board" || t.low == "pcb" {
			boards := tools.nodes_of(r.d, core.ROOT, {.Board})
			if len(boards) != 1 {
				continue
			}
			append(&r.refs, Ref{text = tools.display_name(r.d, boards[0]), token = i, count = 1, node = boards[0], named = tools.name_of(r.d, boards[0]) != ""})
			continue
		}
		phrase := shaped ? core.KINDS[s.kind].word : t.low
		first := i
		if is_word(r, i - 1, "first", "second", "third", "last", "latest", "newest") {
			phrase = strings.concatenate({r.tokens[i - 1].low, " ", phrase}, context.temp_allocator)
			first = i - 1
		}
		if shaped && one_of(r.g.class, INSIDE_CLASSES[:]) && is_word(r, i + 1, "in", "of", "inside", "on") {
			k := i + 2
			for is_word(r, k, "the", "my") {
				k += 1
			}
			if k < len(r.tokens) {
				if index, count := match_name(names, r.tokens, k); count > 0 {
					owner := core.find_named(r.d, names.list[index])
					phrase = strings.concatenate({phrase, " in ", core.str(r.d, r.d.nodes[owner].name)}, context.temp_allocator)
					append(&r.refs, Ref{text = phrase, token = first, count = k + count - first, inside = true})
					i = k + count - 1
					continue
				}
			}
		}
		append(&r.refs, Ref{text = phrase, token = first, count = i - first + 1, kind = shaped && first == i ? s.kind : .None})
	}
	for &ref in r.refs {
		if ref.node != core.NONE_NODE {
			continue
		}
		id, problem := tools.resolve_ref(r.s, ref.text, tools.EVERYTHING)
		if problem == "" {
			ref.node = id
		} else if ref.inside {
			ref.maybe = inside_nodes(r, ref.text)
		} else if ref.kind != .None {
			ref.node, ref.maybe = likely_node(r, ref.kind)
		}
	}
	#reverse for ref, i in r.refs {
		if ref.node == core.NONE_NODE && !ref.named && len(ref.maybe) == 0 && len(r.refs) > 1 {
			ordered_remove(&r.refs, i)
		}
	}
}

read_segment :: proc(b: ^Brain, s: ^core.Session, g: ^Segment) -> (r: Reader) {
	r.b, r.s, r.d, r.g = b, s, &s.doc, g
	r.tokens = g.tokens
	r.claimed = make([]bool, len(r.tokens), context.temp_allocator)
	r.settled = make([]bool, len(r.tokens), context.temp_allocator)
	r.last = -1
	r.quantities = make([dynamic]Quantity, 0, 8, context.temp_allocator)
	r.refs = make([dynamic]Ref, 0, 4, context.temp_allocator)
	drop_old_values(&r)
	read_position(&r)
	read_dims(&r)
	read_quantities(&r)
	read_count(&r)
	read_refs(&r)
	return
}

take :: proc(r: ^Reader, labels: ..Label) -> (f64, bool) {
	r.last = -1
	for l in labels {
		for &q in r.quantities {
			if !q.used && q.label == l {
				q.used = true
				r.last = q.token
				return q.value, true
			}
		}
	}
	return 0, false
}

peek :: proc(r: ^Reader, label: Label) -> (f64, bool) {
	for q in r.quantities {
		if !q.used && q.label == label {
			return q.value, true
		}
	}
	return 0, false
}

plain_numbers :: proc(r: ^Reader) -> []f64 {
	out := make([dynamic]f64, 0, 4, context.temp_allocator)
	for &q in r.quantities {
		if !q.used && q.label == .None && is_length(q.unit) {
			q.used = true
			append(&out, q.value)
		}
	}
	return out[:]
}

take_plain :: proc(r: ^Reader, units: bit_set[Unit] = {.None, .Length, .Mil}) -> (f64, bool) {
	r.last = -1
	for pass in 0 ..< 2 {
		for &q in r.quantities {
			if q.used || q.label != .None || q.unit not_in units || (pass == 0 && q.unit == .None && units != {.None}) {
				continue
			}
			q.used = true
			r.last = q.token
			return q.value, true
		}
	}
	return 0, false
}

take_unit :: proc(r: ^Reader, units: bit_set[Unit]) -> (f64, bool) {
	r.last = -1
	for &q in r.quantities {
		if !q.used && q.unit in units {
			q.used = true
			r.last = q.token
			return q.value, true
		}
	}
	return 0, false
}

axis_word :: proc(r: ^Reader) -> (string, bool) {
	for t, i in r.tokens {
		if t.kind != .Word {
			continue
		}
		switch t.low {
		case "x", "y", "z":
			if i + 1 < len(r.tokens) && r.tokens[i + 1].kind == .Number && i > 0 && r.tokens[i - 1].kind == .Number {
				continue
			}
			return t.low, true
		case "vertical", "vertically":
			return "z", true
		}
	}
	return "", false
}

NAME_ENDERS := [?]string{"at", "with", "and", "in", "on", "to", "that", "which", "from", "for", "of", "is", "a", "an", "the", "between", "by", "made", "please", "having", "using", "where", "should", "now", "instead", "equal", "equals", "set", "so", "then", "near", "next", "if"}

name_after :: proc(r: ^Reader, words: ..string) -> string {
	for t, i in r.tokens {
		if t.kind != .Word || !one_of(t.low, words) {
			continue
		}
		start := i + 1
		for start < len(r.tokens) && (is_word(r, start, "it", "this", "that", "as", "a", "an", "the", "part", "called", "named", "to") || r.tokens[start].low == ":") {
			start += 1
		}
		name := join_name(r, start)
		if name != "" {
			return name
		}
	}
	return ""
}

number_in_name :: proc(r: ^Reader, i: int) -> bool {
	t := r.tokens[i]
	if t.si || t.unit != .None || is_joiner(t) || t.num < 0 || t.num != f64(int(t.num)) || t.num > 9999 {
		return false
	}
	if i + 1 < len(r.tokens) {
		if _, labelled := label_of(r.tokens[i + 1].low); labelled || is_joiner(r.tokens[i + 1]) {
			return false
		}
	}
	return true
}

join_name :: proc(r: ^Reader, start: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in start ..< min(len(r.tokens), start + 4) {
		t := r.tokens[i]
		if t.kind == .Punct || (t.kind == .Number && i == start) || (t.kind == .Word && one_of(t.low, NAME_ENDERS[:])) {
			break
		}
		if t.kind == .Number && !number_in_name(r, i) {
			break
		}
		if i > start {
			strings.write_byte(&sb, '_')
		}
		piece := t.kind == .Number && t.spoken ? number_text(t.num) : t.raw
		for c in piece {
			if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' {
				strings.write_rune(&sb, c)
			}
		}
	}
	return strings.to_string(sb)
}
