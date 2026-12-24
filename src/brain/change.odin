package brain

import "core:math"
import "core:strings"
import "z:core"
import "z:tools"

Change_Kind :: enum u8 {
	None,
	Set,
	Add,
	Multiply,
}

Change :: struct {
	kind:  Change_Kind,
	value: f64,
	label: Label,
	unit:  Unit,
}

Comparative :: struct {
	word:  string,
	label: Label,
	sign:  f64,
}

COMPARATIVES := [?]Comparative {
	{"taller", .Height, 1},
	{"higher", .Height, 1},
	{"shorter", .Height, -1},
	{"lower", .Height, -1},
	{"wider", .Width, 1},
	{"narrower", .Width, -1},
	{"slimmer", .Width, -1},
	{"fatter", .Width, 1},
	{"longer", .Length, 1},
	{"deeper", .Deep, 1},
	{"shallower", .Deep, -1},
	{"thicker", .Thick, 1},
	{"thinner", .Thick, -1},
	{"bigger", .None, 1},
	{"larger", .None, 1},
	{"smaller", .None, -1},
	{"increase", .None, 1},
	{"raise", .None, 1},
	{"grow", .None, 1},
	{"decrease", .None, -1},
	{"reduce", .None, -1},
	{"shrink", .None, -1},
	{"extend", .Length, 1},
	{"shorten", .Length, -1},
	{"widen", .Width, 1},
	{"thicken", .Thick, 1},
	{"lengthen", .Length, 1},
	{"heighten", .Height, 1},
	{"narrow", .Width, -1},
}

@(private)
spoken_label :: proc(r: ^Reader) -> Label {
	for t in r.tokens {
		if t.kind != .Word || len(t.low) < 2 {
			continue
		}
		if l, ok := label_of(t.low); ok && l.label <= .Angle {
			return l.label
		}
	}
	return .None
}

read_change :: proc(r: ^Reader) -> (c: Change) {
	c.label = spoken_label(r)
	sign := 0.0
	for t in r.tokens {
		if t.kind != .Word {
			continue
		}
		for k in COMPARATIVES {
			if k.word == t.low {
				if c.label == .None {
					c.label = k.label
				}
				if sign == 0 || k.label != .None {
					sign = k.sign
				}
			}
		}
	}
	for t, i in r.tokens {
		if t.kind == .Number && (t.unit == .Factor || t.unit == .Percent || t.unit == .None && (is_word(r, i + 1, "as") || t.num == 0.5 && is_word(r, i + 1, "the", "its"))) {
			r.settled[i] = true
		}
		if t.kind == .Word {
			switch t.low {
			case "twice", "double", "doubled":
				if is_word(r, i - 1, "is", "are") && says(r, "should", "supposed", "ought") {
					return {.Multiply, 0.5, c.label, .None}
				}
				return {.Multiply, 2, c.label, .None}
			case "triple":
				return {.Multiply, 3, c.label, .None}
			case "halve", "halved":
				return {.Multiply, 0.5, c.label, .None}
			}
			continue
		}
		if t.kind != .Number {
			continue
		}
		if t.unit == .Factor || (is_word(r, i + 1, "as") && t.unit == .None) {
			return {.Multiply, t.num, c.label, .None}
		}
		if t.unit == .None && t.num == 0.5 && (is_word(r, i + 1, "the", "its", "as")) {
			return {.Multiply, 0.5, c.label, .None}
		}
		if t.unit == .Percent {
			if is_word(r, i - 1, "to") || (sign == 0 && !says(r, "by", "more", "less")) {
				return {.Multiply, t.num / 100, c.label, .None}
			}
			direction := sign
			if direction == 0 {
				direction = says(r, "less") ? -1 : 1
			}
			return {.Multiply, 1 + direction * t.num / 100, c.label, .None}
		}
	}
	for &q in r.quantities {
		if q.used || q.label == .Edge {
			continue
		}
		q.used = true
		c.value, c.unit = q.value, q.unit
		if q.label != .None && (q.label <= .Angle || q.label == .Radius_A || q.label == .Radius_B || q.label == .Corner || q.label == .Outer || q.label == .Inner) {
			c.label = q.label
		}
		relative := sign != 0 || is_word(r, q.token + 1, "more", "less") || is_word(r, q.token - 1, "add")
		r.settled[q.token] ||= relative
		to := is_word(r, q.token - 1, "to") || (q.token > 1 && r.tokens[q.token - 1].low == "=")
		stated := is_word(r, q.token + 1, "across") && (is_word(r, q.token - 1, "say", "about", "at") || q.token > 0 && r.tokens[q.token - 1].low == ",")
		if sign != 0 && !to && !stated {
			c.kind = .Add
			c.value = sign * abs(q.value)
			return
		}
		if is_word(r, q.token + 1, "more") || is_word(r, q.token - 1, "add") {
			c.kind = .Add
			return
		}
		if is_word(r, q.token + 1, "less") {
			c.kind = .Add
			c.value = -q.value
			return
		}
		c.kind = .Set
		return
	}
	if sign != 0 {
		small := says(r, "bit", "little", "slightly", "tad", "touch", "slight")
		large := says(r, "much", "lot", "way", "far")
		step := small ? 0.1 : large ? 0.5 : 0.2
		return {.Multiply, 1 + sign * step, c.label, .None}
	}
	return
}

Slot :: struct {
	node:   core.Node_Id,
	key:    core.Key,
	index:  int,
	factor: f64,
}

SOLIDS :: tools.Kinds{.Box, .Sphere, .Ellipsoid, .Cylinder, .Cone, .Capsule, .Torus, .Prism, .Wedge, .Extrude, .Revolve, .Rect, .Circle, .Polygon, .Slot, .Star}

solid_leaf :: proc(d: ^core.Document, id: core.Node_Id, depth := 0) -> core.Node_Id {
	if id == core.NONE_NODE || depth > 24 {
		return core.NONE_NODE
	}
	if d.nodes[id].kind in SOLIDS {
		return id
	}
	for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		if found := solid_leaf(d, c, depth + 1); found != core.NONE_NODE {
			return found
		}
	}
	return core.NONE_NODE
}

@(private)
inner_kind :: proc(d: ^core.Document, id: core.Node_Id, kind: core.Kind, depth := 0) -> core.Node_Id {
	if id == core.NONE_NODE || depth > 24 {
		return core.NONE_NODE
	}
	if d.nodes[id].kind == kind {
		return id
	}
	for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		if found := inner_kind(d, c, kind, depth + 1); found != core.NONE_NODE {
			return found
		}
	}
	return core.NONE_NODE
}

find_slot :: proc(r: ^Reader, target: core.Node_Id, label: Label) -> (slot: Slot, ok: bool) {
	d := r.d
	if target == core.NONE_NODE {
		return
	}
	kind := d.nodes[target].kind
	if label == .Wall {
		shell := inner_kind(d, target, .Shell)
		if shell != core.NONE_NODE {
			return {shell, .Thick, -1, 1}, true
		}
		if kind == .Board {
			return
		}
	}
	label := label
	node := target
	if kind not_in SOLIDS && kind != .Board && kind not_in tools.ELECTRONICS && kind != .Shell && kind != .Joint && kind != .Polar && kind != .Grid {
		node = solid_leaf(d, target)
		if node == core.NONE_NODE {
			return
		}
		kind = d.nodes[node].kind
	}
	#partial switch label {
	case .Inner:
		return
	case .Outer:
		label = .Diameter
	case .Radius_A:
		if kind != .Cone && kind != .Torus && kind != .Star {
			label = .Radius
		}
	}
	#partial switch kind {
	case .Box, .Wedge, .Ellipsoid, .Rect, .Slot:
		size, known := tools.prop_vec(d, node, .Size)
		if !known {
			return
		}
		#partial switch label {
		case .Width:
			return {node, .Size, 0, 1}, true
		case .Length:
			return {node, .Size, size.y > size.x ? 1 : 0, 1}, true
		case .Deep:
			return {node, .Size, 1, 1}, true
		case .Height:
			return {node, .Size, kind == .Rect || kind == .Slot ? 1 : 2, 1}, true
		case .Thick, .Wall:
			if kind == .Rect || kind == .Slot {
				parent := d.nodes[node].parent
				if d.nodes[parent].kind == .Extrude {
					return {parent, .H, -1, 1}, true
				}
				return
			}
			k := 2
			if size.x < size[k] {
				k = 0
			}
			if size.y < size[k] {
				k = 1
			}
			return {node, .Size, k, 1}, true
		case .Radius, .Corner:
			if kind == .Box || kind == .Rect {
				return {node, .R, -1, 1}, true
			}
		}
	case .Board:
		#partial switch label {
		case .Width, .Length:
			return {node, .Size, 0, 1}, true
		case .Height, .Deep:
			return {node, .Size, 1, 1}, true
		case .Thick:
			return {node, .Thick, -1, 1}, true
		case .Radius, .Corner:
			return {node, .R, -1, 1}, true
		case .Layers:
			return {node, .Layers, -1, 1}, true
		case .Clearance:
			return {node, .Clearance, -1, 1}, true
		}
	case .Sphere, .Circle:
		#partial switch label {
		case .Radius:
			return {node, .R, -1, 1}, true
		case:
			return {node, .R, -1, 0.5}, true
		}
	case .Cylinder, .Prism:
		#partial switch label {
		case .Radius:
			return {node, .R, -1, 1}, true
		case .Diameter, .Width:
			return {node, .R, -1, 0.5}, true
		case .Height, .Length, .Deep:
			return {node, .H, -1, 1}, true
		case .Sides:
			if kind == .Prism {
				return {node, .N, -1, 1}, true
			}
		case .Thick:
			rad, _ := tools.prop_num(d, node, .R)
			h, _ := tools.prop_num(d, node, .H)
			if h < rad * 2 {
				return {node, .H, -1, 1}, true
			}
			return {node, .R, -1, 0.5}, true
		case .Corner:
			if kind == .Cylinder {
				return {node, .K, -1, 1}, true
			}
		}
	case .Cone:
		#partial switch label {
		case .Radius, .Radius_A:
			return {node, .R1, -1, 1}, true
		case .Radius_B:
			return {node, .R2, -1, 1}, true
		case .Diameter, .Width:
			return {node, .R1, -1, 0.5}, true
		case .Height, .Length, .Deep, .Thick:
			return {node, .H, -1, 1}, true
		}
	case .Torus, .Star:
		#partial switch label {
		case .Radius, .Radius_A:
			return {node, .R1, -1, 1}, true
		case .Diameter, .Width:
			return {node, .R1, -1, 0.5}, true
		case .Thick:
			return {node, .R2, -1, kind == .Torus ? 0.5 : 1}, true
		case .Radius_B:
			return {node, .R2, -1, 1}, true
		}
	case .Capsule:
		#partial switch label {
		case .Radius:
			return {node, .R, -1, 1}, true
		case .Diameter, .Width, .Thick:
			return {node, .R, -1, 0.5}, true
		}
	case .Extrude:
		#partial switch label {
		case .Height, .Thick, .Deep, .Length:
			return {node, .H, -1, 1}, true
		}
	case .Shell:
		return {node, .Thick, -1, 1}, true
	case .Trace, .Net:
		return {node, .W, -1, 1}, true
	case .Hole, .Via:
		return {node, .D, -1, label == .Radius ? 2 : 1}, true
	case .Joint:
		#partial switch label {
		case .Low:
			return {node, .Min, -1, 1}, true
		case .High:
			return {node, .Max, -1, 1}, true
		}
		return {node, .Value, -1, 1}, true
	case .Polar:
		return {node, label == .Radius ? .R : .N, -1, 1}, true
	}
	return
}

@(private)
param_ident :: proc(d: ^core.Document, e: core.Expr_Id) -> string {
	if e == core.NONE_EXPR || d.exprs[e].op != .Ident {
		return ""
	}
	name := core.str(d, d.exprs[e].str)
	if core.find_named(d, name, .Param) != core.NONE_NODE {
		return name
	}
	return ""
}

@(private)
owned_param :: proc(d: ^core.Document, e: core.Expr_Id, value: f64) -> string {
	name := param_ident(d, e)
	if name == "" {
		return ""
	}
	id := core.find_named(d, name, .Param)
	if low, ok := tools.prop_num(d, id, .Min); ok && core.get_prop(d, id, .Min) != core.NONE_EXPR && value < low {
		return ""
	}
	if high, ok := tools.prop_num(d, id, .Max); ok && core.get_prop(d, id, .Max) != core.NONE_EXPR && value > high {
		return ""
	}
	uses := 0
	for n in d.nodes {
		if .Dead in n.flags {
			continue
		}
		for p := n.first_prop; p != core.NONE_PROP; p = d.props[p].next {
			uses += count_name(d, d.props[p].expr, d.nodes[id].name)
		}
	}
	return uses == 1 ? name : ""
}

@(private)
count_name :: proc(d: ^core.Document, e: core.Expr_Id, name: core.Str_Id, depth := 0) -> (n: int) {
	if e == core.NONE_EXPR || depth > 60 {
		return
	}
	x := d.exprs[e]
	n += int(x.op == .Ident && x.str == name)
	for c := x.a; c != core.NONE_EXPR; c = d.exprs[c].next {
		n += count_name(d, c, name, depth + 1)
	}
	return n + count_name(d, x.b, name, depth + 1) + count_name(d, x.c, name, depth + 1)
}

@(private)
round_value :: proc(v: f64) -> f64 {
	return math.round(v * 1e4) / 1e4
}

@(private)
apply_change :: proc(c: Change, now, factor: f64) -> f64 {
	switch c.kind {
	case .Set:
		return round_value(c.value * factor)
	case .Add:
		return round_value(now + c.value * factor)
	case .Multiply:
		return round_value(now * c.value)
	case .None:
	}
	return now
}

@(private)
emit_slot :: proc(f: ^Fill, r: ^Reader, slot: Slot, c: Change) -> bool {
	d := r.d
	e := core.get_prop(d, slot.node, slot.key)
	if slot.index < 0 {
		now, _ := tools.prop_num(d, slot.node, slot.key)
		next := apply_change(c, now, slot.factor)
		if name := owned_param(d, e, next); name != "" {
			call := add_call(f, "set_param")
			put_arg(call, name, "name")
			put_arg(call, next, "value")
			return true
		}
		return emit_field(f, r, slot.node, core.KEY_WORDS[slot.key], next)
	}
	now, _ := tools.prop_vec(d, slot.node, slot.key)
	next := apply_change(c, now[slot.index], slot.factor)
	touched: [3]bool
	touched[slot.index] = true
	now[slot.index] = next
	if e != core.NONE_EXPR && d.exprs[e].op == .Vec {
		at := d.exprs[e].a
		for _ in 0 ..< slot.index {
			if at != core.NONE_EXPR {
				at = d.exprs[at].next
			}
		}
		if name := owned_param(d, at, next); name != "" {
			call := add_call(f, "set_param")
			put_arg(call, name, "name")
			put_arg(call, next, "value")
			return true
		}
	}
	return emit_vec(f, r, slot.node, slot.key, now, touched)
}

@(private)
emit_vec :: proc(f: ^Fill, r: ^Reader, node: core.Node_Id, key: core.Key, value: [3]f64, touched: [3]bool) -> bool {
	d := r.d
	kind := d.nodes[node].kind
	count := kind == .Board || kind == .Rect || kind == .Slot ? 2 : 3
	items := make([]string, count, context.temp_allocator)
	plain := true
	e := core.get_prop(d, node, key)
	at := core.NONE_EXPR
	if e != core.NONE_EXPR && d.exprs[e].op == .Vec {
		at = d.exprs[e].a
	}
	for i in 0 ..< count {
		items[i] = number_text(round_value(value[i]))
		if at != core.NONE_EXPR {
			if !touched[i] && d.exprs[at].op != .Num {
				items[i] = expr_text(d, at)
				plain = false
			}
			at = d.exprs[at].next
		}
	}
	if plain {
		return emit_field(f, r, node, core.KEY_WORDS[key], vector(value, count))
	}
	return emit_field(f, r, node, core.KEY_WORDS[key], items)
}

@(private)
emit_field :: proc(f: ^Fill, r: ^Reader, node: core.Node_Id, field: string, value: core.Value) -> bool {
	call := add_call(f, "set_field")
	put_arg(call, node_ref(r.d, node), "target")
	put_arg(call, field, "field")
	put_arg(call, value, "value")
	return true
}

expr_text :: proc(d: ^core.Document, e: core.Expr_Id) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_expr(&b, d, e, 0)
	return strings.to_string(b)
}

@(private)
write_expr :: proc(b: ^strings.Builder, d: ^core.Document, e: core.Expr_Id, depth: int) {
	if e == core.NONE_EXPR || depth > 40 {
		strings.write_string(b, "0")
		return
	}
	x := d.exprs[e]
	infix := ""
	#partial switch x.op {
	case .Num:
		strings.write_string(b, number_text(x.num))
	case .Bool:
		strings.write_string(b, x.num != 0 ? "true" : "false")
	case .Str:
		write_json_text(b, core.str(d, x.str))
	case .Ident:
		strings.write_string(b, core.str(d, x.str))
	case .Neg:
		strings.write_string(b, "-(")
		write_expr(b, d, x.a, depth + 1)
		strings.write_byte(b, ')')
	case .Not:
		strings.write_string(b, "!(")
		write_expr(b, d, x.a, depth + 1)
		strings.write_byte(b, ')')
	case .Add:
		infix = "+"
	case .Sub:
		infix = "-"
	case .Mul:
		infix = "*"
	case .Div:
		infix = "/"
	case .Mod:
		infix = "%"
	case .Pow:
		infix = "^"
	case .Lt:
		infix = "<"
	case .Le:
		infix = "<="
	case .Gt:
		infix = ">"
	case .Ge:
		infix = ">="
	case .Eq:
		infix = "=="
	case .Ne:
		infix = "!="
	case .And:
		infix = "&&"
	case .Or:
		infix = "||"
	case .Select:
		strings.write_byte(b, '(')
		write_expr(b, d, x.a, depth + 1)
		strings.write_string(b, " ? ")
		write_expr(b, d, x.b, depth + 1)
		strings.write_string(b, " : ")
		write_expr(b, d, x.c, depth + 1)
		strings.write_byte(b, ')')
	case .Vec, .Call:
		if x.op == .Call {
			strings.write_string(b, core.str(d, x.str))
		}
		strings.write_byte(b, x.op == .Vec ? '[' : '(')
		first := true
		for k := x.a; k != core.NONE_EXPR; k = d.exprs[k].next {
			if !first {
				strings.write_string(b, ", ")
			}
			first = false
			write_expr(b, d, k, depth + 1)
		}
		strings.write_byte(b, x.op == .Vec ? ']' : ')')
	case .Index:
		write_expr(b, d, x.a, depth + 1)
		strings.write_byte(b, '[')
		write_expr(b, d, x.b, depth + 1)
		strings.write_byte(b, ']')
	}
	if infix != "" {
		strings.write_byte(b, '(')
		write_expr(b, d, x.a, depth + 1)
		strings.write_byte(b, ' ')
		strings.write_string(b, infix)
		strings.write_byte(b, ' ')
		write_expr(b, d, x.b, depth + 1)
		strings.write_byte(b, ')')
	}
}
