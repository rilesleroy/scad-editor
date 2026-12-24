package tools

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:lang"

Call :: struct {
	s:    ^core.Session,
	d:    ^core.Document,
	args: []core.Arg,
	err:  string,
}

begin :: proc(s: ^core.Session, args: []core.Arg) -> Call {
	return {s = s, d = &s.doc, args = args}
}

complain :: proc(c: ^Call, message: string) {
	if c.err == "" {
		c.err = message
	}
}

has :: proc(c: ^Call, name: string) -> bool {
	_, ok := core.arg_get(c.args, name)
	return ok
}

arg_text :: proc(c: ^Call, name: string, fallback := "") -> string {
	v, ok := core.arg_get(c.args, name)
	if ok {
		if t, is_text := v.(string); is_text {
			return t
		}
	}
	return fallback
}

arg_bool :: proc(c: ^Call, name: string, fallback := false) -> bool {
	v, ok := core.arg_get(c.args, name)
	if ok {
		if t, is_bool := v.(bool); is_bool {
			return t
		}
	}
	return fallback
}

text_number :: proc(c: ^Call, name, text: string) -> f64 {
	if q, ok := parse_quantity(text, .None); ok {
		return q.value
	}
	e, parsed := lang.parse_expr(c.d, text)
	if parsed {
		if v, ok := lang.eval_number(c.d, e); ok && finite(v) {
			return v
		}
	}
	complain(c, fmt.tprintf("I could not work out the value of %s from \"%s\".", name, text))
	return 0
}

arg_num :: proc(c: ^Call, name: string, fallback: f64 = 0) -> f64 {
	v, ok := core.arg_get(c.args, name)
	if !ok {
		return fallback
	}
	#partial switch x in v {
	case f64:
		return x
	case string:
		return text_number(c, name, x)
	}
	return fallback
}

arg_vec :: proc(c: ^Call, name: string, fallback := [3]f64{}) -> [3]f64 {
	v, ok := core.arg_get(c.args, name)
	if !ok {
		return fallback
	}
	out := [3]f64{0, 0, fallback[2]}
	#partial switch x in v {
	case []f64:
		for i in 0 ..< min(3, len(x)) {
			out[i] = x[i]
		}
	case []string:
		for i in 0 ..< min(3, len(x)) {
			out[i] = text_number(c, name, x[i])
		}
	case string:
		complain(c, fmt.tprintf("%s needs plain numbers here, but got \"%s\".", name, x))
	}
	return out
}

arg_vec_len :: proc(c: ^Call, name: string) -> int {
	v, _ := core.arg_get(c.args, name)
	#partial switch x in v {
	case []f64:
		return len(x)
	case []string:
		return len(x)
	}
	return 0
}

arg_list :: proc(c: ^Call, name: string) -> []string {
	v, _ := core.arg_get(c.args, name)
	#partial switch x in v {
	case []string:
		return x
	case string:
		return strings.fields(x, context.temp_allocator)
	}
	return nil
}

arg_node :: proc(c: ^Call, name: string, accept: Kinds) -> core.Node_Id {
	if c.err != "" {
		return core.NONE_NODE
	}
	if has(c, name) {
		id, err := resolve_ref(c.s, arg_text(c, name), accept)
		complain(c, err)
		return id
	}
	found := current_nodes(c.s, accept)
	if len(found) == 1 {
		return found[0]
	}
	if len(found) > 1 {
		complain(c, ambiguous(c.d, name, found))
		return core.NONE_NODE
	}
	return only_node(c, name, accept)
}

only_node :: proc(c: ^Call, name: string, accept: Kinds) -> core.Node_Id {
	sets := [2]Kinds{accept & {.Part, .Board}, accept}
	for set in sets {
		if set == {} {
			continue
		}
		all := nodes_of(c.d, core.ROOT, set)
		if len(all) == 1 {
			return all[0]
		}
		if len(all) > 1 {
			complain(c, fmt.tprintf("Say which %s to use for %s. There is %s.", accept_noun(accept), name, candidate_list(c.d, all)))
			return core.NONE_NODE
		}
	}
	complain(c, fmt.tprintf("There is no %s in the model yet.", accept_noun(accept)))
	return core.NONE_NODE
}

candidate_list :: proc(d: ^core.Document, ids: []core.Node_Id) -> string {
	names := make([]string, len(ids), context.temp_allocator)
	for id, i in ids {
		names[i] = name_of(d, id) if name_of(d, id) != "" else candidate_text(d, id)
	}
	return list_text(names, 8)
}

vec_items :: proc(d: ^core.Document, items: []core.Expr_Id) -> core.Expr_Id {
	for i in 0 ..< len(items) - 1 {
		d.exprs[items[i]].next = items[i + 1]
	}
	first := items[0] if len(items) > 0 else core.NONE_EXPR
	return core.add_expr(d, {op = .Vec, a = first, num = f64(len(items))})
}

points_expr :: proc(d: ^core.Document, flat: []f64) -> core.Expr_Id {
	items := make([]core.Expr_Id, len(flat) / 2, context.temp_allocator)
	for i in 0 ..< len(items) {
		items[i] = core.vec(d, flat[i * 2], flat[i * 2 + 1])
	}
	return vec_items(d, items)
}

pin_expr :: proc(d: ^core.Document, comp, pin: string) -> core.Expr_Id {
	p := core.text(d, pin)
	id := core.intern(d, comp)
	return core.add_expr(d, {op = .Pin, str = id, a = p})
}

bool_expr :: proc(d: ^core.Document, v: bool) -> core.Expr_Id {
	return core.add_expr(d, {op = .Bool, num = 1 if v else 0})
}

name_expr :: proc(d: ^core.Document, text: string) -> core.Expr_Id {
	if is_identifier(text) && core.kind_from_word(text) == .None {
		return core.ident(d, text)
	}
	return core.text(d, text)
}

parsed_expr :: proc(c: ^Call, name, text: string) -> core.Expr_Id {
	e, ok := lang.parse_expr(c.d, text)
	if !ok {
		complain(c, fmt.tprintf("I could not read \"%s\" as a value for %s.", text, name))
		return core.NONE_EXPR
	}
	return e
}

value_expr :: proc(c: ^Call, name: string, type: core.Value_Type, value: core.Value) -> core.Expr_Id {
	d := c.d
	switch type {
	case .Number, .Length, .Angle, .Count, .Vec2, .Vec3, .Color:
		#partial switch x in value {
		case f64:
			return core.num(d, x)
		case []f64:
			return core.vec(d, ..x)
		case string:
			return parsed_expr(c, name, x)
		case []string:
			items := make([]core.Expr_Id, len(x), context.temp_allocator)
			for text, i in x {
				if q, ok := parse_quantity(text, .Length); ok {
					items[i] = core.num(d, q.value)
				} else {
					items[i] = parsed_expr(c, name, text)
				}
			}
			if c.err != "" {
				return core.NONE_EXPR
			}
			return vec_items(d, items)
		}
	case .Bool:
		#partial switch x in value {
		case bool:
			return bool_expr(d, x)
		case string:
			return parsed_expr(c, name, x)
		}
	case .Text:
		return core.text(d, arg_as_text(value))
	case .Name, .Enum:
		return name_expr(d, arg_as_text(value))
	case .Points2:
		if x, ok := value.([]f64); ok {
			return points_expr(d, x)
		}
	case .Pin_List:
		if x, ok := value.([]string); ok {
			items := make([]core.Expr_Id, len(x), context.temp_allocator)
			for text, i in x {
				dot := strings.last_index_byte(text, '.')
				items[i] = pin_expr(d, text[:dot], text[dot + 1:])
			}
			return vec_items(d, items)
		}
	case .Any:
		#partial switch x in value {
		case f64:
			return core.num(d, x)
		case bool:
			return bool_expr(d, x)
		case []f64:
			return core.vec(d, ..x)
		case []string:
			return value_expr(c, name, .Vec3, value)
		case string:
			if q, ok := parse_quantity(x, .None); ok {
				return core.num(d, q.value)
			}
			if _, _, usable := expression_value(d, x); usable {
				return parsed_expr(c, name, x)
			}
			return core.text(d, x)
		}
	}
	complain(c, fmt.tprintf("I could not use %s for %s.", value_phrase(value), name))
	return core.NONE_EXPR
}

arg_as_text :: proc(value: core.Value) -> string {
	#partial switch x in value {
	case string:
		return x
	case f64:
		return number_text(x)
	case bool:
		return "true" if x else "false"
	case []string:
		return join_values(x)
	}
	return ""
}

put :: proc(c: ^Call, id: core.Node_Id, key: core.Key, name: string) {
	if c.err != "" {
		return
	}
	v, ok := core.arg_get(c.args, name)
	if !ok {
		return
	}
	f, known := core.field_of(kind_of(c.d, id), key)
	if !known {
		complain(c, fmt.tprintf("%s has no %s.", article(kind_noun(kind_of(c.d, id))), name))
		return
	}
	e := value_expr(c, name, f.type, v)
	if c.err == "" {
		core.set_prop(c.d, id, key, e)
	}
}

put_place :: proc(c: ^Call, id: core.Node_Id) {
	flat := kind_of(c.d, id) in (ELECTRONICS + SKETCHES)
	if has(c, "at") {
		put(c, id, .At, "at")
		if flat && c.err == "" && arg_vec_len(c, "at") == 3 {
			at := arg_vec(c, "at")
			core.set_prop(c.d, id, .At, core.vec(c.d, at.x, at.y))
		}
	}
	if has(c, "rot") {
		if arg_vec_len(c, "rot") == 3 {
			rot := arg_vec(c, "rot")
			set_rotation(c.d, id, rot)
		} else {
			put(c, id, .Rot, "rot")
		}
	}
}

put_material :: proc(c: ^Call, id: core.Node_Id, name := "material") {
	if !has(c, name) || c.err != "" {
		return
	}
	m, err := material_named(c.s, arg_text(c, name))
	if err != "" {
		complain(c, err)
		return
	}
	core.set_prop(c.d, id, .Mat, name_expr(c.d, m))
}

tidy :: proc(v: f64) -> f64 {
	r := math.round(v * 1e6) / 1e6
	return 0 if r == 0 else r
}

set_rotation :: proc(d: ^core.Document, id: core.Node_Id, rot: [3]f64) {
	r := [3]f64{tidy(rot.x), tidy(rot.y), tidy(rot.z)}
	if r == {} {
		core.unset_prop(d, id, .Rot)
		return
	}
	if r.x == 0 && r.y == 0 {
		core.set_prop(d, id, .Rot, core.num(d, r.z))
		return
	}
	core.set_prop(d, id, .Rot, core.vec(d, r.x, r.y, r.z))
}

set_position :: proc(d: ^core.Document, id: core.Node_Id, at: [3]f64) {
	p := [3]f64{tidy(at.x), tidy(at.y), tidy(at.z)}
	if kind_of(d, id) in (ELECTRONICS + SKETCHES) {
		core.set_prop(d, id, .At, core.vec(d, p.x, p.y))
		return
	}
	if p == {} {
		core.unset_prop(d, id, .At)
		return
	}
	core.set_prop(d, id, .At, core.vec(d, p.x, p.y, p.z))
}

eval_vec :: proc(d: ^core.Document, e: core.Expr_Id) -> (v: [3]f64, n: int, ok: bool) {
	if e == core.NONE_EXPR {
		return
	}
	if d.exprs[e].op == .Vec {
		for c := d.exprs[e].a; c != core.NONE_EXPR; c = d.exprs[c].next {
			if n >= 3 {
				return v, n, false
			}
			v[n] = lang.eval_number(d, c) or_return
			n += 1
		}
		return v, n, n > 0
	}
	x := lang.eval_number(d, e) or_return
	return {x, x, x}, 1, true
}

prop_vec :: proc(d: ^core.Document, id: core.Node_Id, key: core.Key, fallback := [3]f64{}) -> (v: [3]f64, ok: bool) {
	e := core.get_prop(d, id, key)
	if e == core.NONE_EXPR {
		return fallback, true
	}
	n: int
	v, n, ok = eval_vec(d, e)
	if key == .Rot && ok && n == 1 {
		v = {0, 0, v.x}
	}
	if n == 1 && key == .At {
		ok = false
	}
	return
}

prop_num :: proc(d: ^core.Document, id: core.Node_Id, key: core.Key) -> (v: f64, ok: bool) {
	e := core.get_prop(d, id, key)
	if e == core.NONE_EXPR {
		f, known := core.field_of(kind_of(d, id), key)
		return f.default, known
	}
	return lang.eval_number(d, e)
}

prop_word :: proc(d: ^core.Document, id: core.Node_Id, key: core.Key) -> string {
	e := core.get_prop(d, id, key)
	if e == core.NONE_EXPR {
		return ""
	}
	x := d.exprs[e]
	#partial switch x.op {
	case .Str, .Ident:
		return core.str(d, x.str)
	case .Num:
		return number_text(x.num)
	}
	return ""
}

rotation_matrix :: proc(r: [3]f64) -> matrix[3, 3]f64 {
	sx, cx := sincos_degrees(r.x)
	sy, cy := sincos_degrees(r.y)
	sz, cz := sincos_degrees(r.z)
	rx := matrix[3, 3]f64{
		1, 0, 0,
		0, cx, -sx,
		0, sx, cx,
	}
	ry := matrix[3, 3]f64{
		cy, 0, sy,
		0, 1, 0,
		-sy, 0, cy,
	}
	rz := matrix[3, 3]f64{
		cz, -sz, 0,
		sz, cz, 0,
		0, 0, 1,
	}
	return rz * ry * rx
}

sincos_degrees :: proc(a: f64) -> (s, c: f64) {
	r := a * math.PI / 180
	return tidy(math.sin(r)) if math.mod(a, 90) == 0 else math.sin(r), tidy(math.cos(r)) if math.mod(a, 90) == 0 else math.cos(r)
}

rotation_angles :: proc(m: matrix[3, 3]f64) -> [3]f64 {
	D :: 180 / math.PI
	s := clamp(-m[2, 0], -1, 1)
	if abs(s) > 0.9999999 {
		return {0 if s > 0 else 0, 90 if s > 0 else -90, math.atan2(-m[0, 1], m[1, 1]) * D}
	}
	return {math.atan2(m[2, 1], m[2, 2]) * D, math.asin(s) * D, math.atan2(m[1, 0], m[0, 0]) * D}
}

insert_node :: proc(d: ^core.Document, parent: core.Node_Id, kind: core.Kind, name := "", before := core.NONE_NODE) -> core.Node_Id {
	id := core.add_node(d, parent, kind, name)
	if before != core.NONE_NODE {
		core.unlink_node(d, id)
		core.link_child(d, parent, id, before)
	}
	return id
}

relocate :: proc(d: ^core.Document, id, parent: core.Node_Id, before := core.NONE_NODE) {
	core.unlink_node(d, id)
	core.link_child(d, parent, id, before)
	d.revision += 1
}

wrap_node :: proc(d: ^core.Document, id: core.Node_Id, kind: core.Kind, name := "") -> core.Node_Id {
	parent := d.nodes[id].parent
	outer := insert_node(d, parent, kind, name, id)
	relocate(d, id, outer)
	return outer
}

content_kinds :: proc(d: ^core.Document, container: core.Node_Id) -> Kinds {
	if kind_of(d, container) == .Board {
		return ELECTRONICS + PLACED
	}
	return PLACED
}

wrap_contents :: proc(d: ^core.Document, container: core.Node_Id, kind: core.Kind) -> core.Node_Id {
	outer := core.NONE_NODE
	c := d.nodes[container].first_child
	for c != core.NONE_NODE {
		next := d.nodes[c].next
		if c != outer && kind_of(d, c) in PLACED {
			if outer == core.NONE_NODE {
				outer = insert_node(d, container, kind, "", c)
			}
			relocate(d, c, outer)
		}
		c = next
	}
	return outer
}

geometry_children :: proc(d: ^core.Document, container: core.Node_Id) -> []core.Node_Id {
	out := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	for c := d.nodes[container].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		if kind_of(d, c) in PLACED {
			append(&out, c)
		}
	}
	return out[:]
}

clone_expr :: proc(d: ^core.Document, e: core.Expr_Id) -> core.Expr_Id {
	if e == core.NONE_EXPR {
		return e
	}
	x := d.exprs[e]
	first, last := core.NONE_EXPR, core.NONE_EXPR
	for c := x.a; c != core.NONE_EXPR; c = d.exprs[c].next {
		copied := clone_expr(d, c)
		if first == core.NONE_EXPR {
			first = copied
		} else {
			d.exprs[last].next = copied
		}
		last = copied
	}
	x.a = first
	x.b = clone_expr(d, x.b)
	x.c = clone_expr(d, x.c)
	x.next = core.NONE_EXPR
	return core.add_expr(d, x)
}

clone_node :: proc(d: ^core.Document, id, parent: core.Node_Id, before := core.NONE_NODE) -> core.Node_Id {
	src := d.nodes[id]
	copied := insert_node(d, parent, src.kind, core.str(d, src.name), before)
	d.nodes[copied].flags = src.flags
	for p := src.first_prop; p != core.NONE_PROP; p = d.props[p].next {
		core.set_prop(d, copied, d.props[p].key, clone_expr(d, d.props[p].expr))
	}
	for child := src.first_child; child != core.NONE_NODE; child = d.nodes[child].next {
		clone_node(d, child, copied)
	}
	return copied
}

choose_only :: proc(s: ^core.Session, ids: ..core.Node_Id) {
	clear(&s.selection)
	append(&s.selection, ..ids)
}

node_json :: proc(j: ^Json, d: ^core.Document, id: core.Node_Id, key := "") {
	json_open(j, '{', key)
	json_num(j, "id", f64(id))
	json_str(j, "kind", core.KINDS[kind_of(d, id)].word)
	if name_of(d, id) != "" {
		json_str(j, "name", name_of(d, id))
	}
	json_str(j, "source", node_source(d, id))
	json_close(j, '}')
}

node_source :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	if id == core.ROOT {
		return lang.print(d, context.temp_allocator)
	}
	return lang.print_node(d, id, context.temp_allocator)
}

node_result :: proc(s: ^core.Session, message: string, id: core.Node_Id) -> core.Tool_Result {
	j := json_make()
	node_json(&j, &s.doc, id)
	return done(message, id, json_text(&j))
}
