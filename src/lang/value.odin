package lang

import "core:fmt"
import "core:math"
import "z:core"

MAX_DIAGS :: 200
MAX_LENGTH :: 1e6

@(private)
Tag :: enum u8 {
	Bad,
	Num,
	Bool,
	Text,
	Word,
	Pin,
	Vec,
}

@(private)
Value :: struct {
	tag:   Tag,
	text:  core.Str_Id,
	pin:   core.Str_Id,
	num:   f64,
	items: []Value,
}

@(private)
Global_State :: enum u8 {
	Waiting,
	Running,
	Done,
}

@(private)
Global :: struct {
	node:  core.Node_Id,
	state: Global_State,
	value: Value,
}

@(private)
Binding :: struct {
	name:     core.Str_Id,
	previous: int,
	value:    Value,
}

@(private)
Slot :: struct {
	global:   u32,
	def:      core.Node_Id,
	material: u32,
}

@(private)
slot_of :: #force_inline proc(e: ^Eval, name: core.Str_Id) -> ^Slot {
	return &e.slots[int(name) / 5]
}

@(private)
say :: proc(e: ^Eval, severity: core.Severity, code: string, format: string, args: ..any) {
	if e.quiet > 0 || len(e.scene.diags) >= MAX_DIAGS {
		return
	}
	for x, i in e.scene.diags {
		if x.node == e.node && x.code == code && e.diag_keys[i] == e.field {
			return
		}
	}
	n := e.d.nodes[e.node]
	append(&e.diag_keys, e.field)
	append(
		&e.scene.diags,
		core.Diag {
			severity = severity,
			node = e.node,
			begin = n.src_begin,
			end = n.src_end,
			code = code,
			message = fmt.aprintf(format, ..args, allocator = e.arena),
		},
	)
}

@(private)
fail :: proc(e: ^Eval, code: string, format: string, args: ..any) {
	say(e, .Error, code, format, ..args)
}

@(private)
name_text :: #force_inline proc(e: ^Eval, id: core.Str_Id) -> string {
	return core.str(e.d, id)
}

@(private)
bind :: proc(e: ^Eval, name: core.Str_Id, value: Value) {
	append(&e.bindings, Binding{name, e.env, value})
	e.env = len(e.bindings) - 1
}

@(private)
lookup :: proc(e: ^Eval, name: core.Str_Id) -> (Value, bool) {
	for i := e.env; i >= 0; i = e.bindings[i].previous {
		if e.bindings[i].name == name {
			return e.bindings[i].value, true
		}
	}
	index := slot_of(e, name).global
	if index == 0 {
		return {}, false
	}
	return global_value(e, int(index - 1)), true
}

@(private)
global_value :: proc(e: ^Eval, index: int) -> Value {
	g := &e.globals[index]
	switch g.state {
	case .Done:
		return g.value
	case .Running:
		node := e.node
		e.node = g.node
		fail(e, "cycle", "'%s' depends on itself", name_text(e, e.d.nodes[g.node].name))
		e.node = node
		return {}
	case .Waiting:
	}
	g.state = .Running
	node, env := e.node, e.env
	e.node, e.env = g.node, -1
	value := definition(e, g.node)
	e.node, e.env = node, env
	g = &e.globals[index]
	g.state = .Done
	g.value = value
	return value
}

@(private)
definition :: proc(e: ^Eval, id: core.Node_Id) -> Value {
	expr := core.get_prop(e.d, id, .Value)
	if expr == core.NONE_EXPR {
		fail(e, "missing", "%s needs a value", core.KINDS[e.d.nodes[id].kind].word)
		return {}
	}
	return value_of(e, expr)
}

@(private)
number_value :: #force_inline proc(v: f64) -> Value {
	return {tag = .Num, num = v}
}

@(private)
bool_value :: #force_inline proc(v: bool) -> Value {
	return {tag = .Bool, num = 1 if v else 0}
}

@(private)
unknown_name :: proc(e: ^Eval, name: core.Str_Id) {
	word := name_text(e, name)
	c := closest_make(word)
	for i := e.env; i >= 0; i = e.bindings[i].previous {
		closest_try(&c, name_text(e, e.bindings[i].name))
	}
	for g in e.globals {
		closest_try(&c, name_text(e, e.d.nodes[g.node].name))
	}
	if c.best != "" {
		fail(e, "unknown", "unknown name '%s'; did you mean '%s'?", word, c.best)
	} else {
		fail(e, "unknown", "unknown name '%s'", word)
	}
}

@(private)
as_number :: proc(e: ^Eval, v: Value) -> (f64, bool) {
	#partial switch v.tag {
	case .Num, .Bool:
		return v.num, true
	case .Word:
		unknown_name(e, v.text)
	case .Text:
		fail(e, "type", "expected a number, got the text \"%s\"", name_text(e, v.text))
	case .Pin:
		fail(e, "type", "expected a number, got %s.%s", name_text(e, v.text), name_text(e, v.pin))
	case .Vec:
		fail(e, "type", "expected a number, got a list of %d", len(v.items))
	}
	return 0, false
}

@(private)
number_of :: #force_inline proc(e: ^Eval, id: core.Expr_Id) -> (f64, bool) {
	x := &e.d.exprs[id]
	if x.op == .Num {
		return x.num, true
	}
	return as_number(e, value_of(e, id))
}

@(private)
finite :: proc(e: ^Eval, v: f64) -> Value {
	if v - v != 0 {
		fail(e, "math", "this expression has no finite value")
		return {}
	}
	return number_value(v)
}

@(private)
MAX_LIST :: 65536

@(private)
value_of :: proc(e: ^Eval, id: core.Expr_Id) -> Value {
	x := &e.d.exprs[id]
	switch x.op {
	case .None:
		return {}
	case .Num:
		return number_value(x.num)
	case .Str:
		return {tag = .Text, text = x.str}
	case .Bool:
		return bool_value(x.num != 0)
	case .Ident:
		if v, ok := lookup(e, x.str); ok {
			return v
		}
		if name_text(e, x.str) == "pi" {
			return number_value(math.PI)
		}
		return {tag = .Word, text = x.str}
	case .Pin:
		return pin_value(e, x)
	case .Vec:
		return list_value(e, x)
	case .Neg, .Not:
		a := value_of(e, x.a)
		if x.op == .Not {
			v, ok := as_number(e, a)
			return bool_value(v == 0) if ok else {}
		}
		if a.tag == .Vec {
			return scaled(e, a, -1)
		}
		v, ok := as_number(e, a)
		return number_value(-v) if ok else {}
	case .And, .Or:
		a, a_ok := number_of(e, x.a)
		if !a_ok {
			return {}
		}
		if (a != 0) == (x.op == .Or) {
			return bool_value(x.op == .Or)
		}
		b, b_ok := number_of(e, x.b)
		return bool_value(b != 0) if b_ok else {}
	case .Select:
		c, ok := number_of(e, x.a)
		if !ok {
			return {}
		}
		return value_of(e, x.b if c != 0 else x.c)
	case .Index:
		return index_value(e, x)
	case .Call:
		return call_value(e, x)
	case .Add, .Sub, .Mul, .Div, .Mod, .Pow, .Lt, .Le, .Gt, .Ge, .Eq, .Ne:
		return binary_value(e, x.op, value_of(e, x.a), value_of(e, x.b))
	}
	return {}
}

@(private)
pin_value :: proc(e: ^Eval, x: ^core.Expr) -> Value {
	pin := e.d.exprs[x.a].str
	v, bound := lookup(e, x.str)
	if !bound || v.tag != .Vec {
		return {tag = .Pin, text = x.str, pin = pin}
	}
	index := -1
	switch name_text(e, pin) {
	case "x":
		index = 0
	case "y":
		index = 1
	case "z":
		index = 2
	}
	if index < 0 || index >= len(v.items) {
		fail(e, "index", "'%s' has no .%s", name_text(e, x.str), name_text(e, pin))
		return {}
	}
	return v.items[index]
}

@(private)
list_value :: proc(e: ^Eval, x: ^core.Expr) -> Value {
	n := 0
	for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
		n += 1
	}
	e.list_items += n
	if e.list_items > MAX_LIST * 16 {
		halt(e, "the lists in this model hold too many values")
		return {}
	}
	items := make([]Value, n, e.arena)
	i := 0
	for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
		items[i] = value_of(e, c)
		if items[i].tag == .Bad {
			return {}
		}
		i += 1
	}
	return {tag = .Vec, items = items}
}

@(private)
index_value :: proc(e: ^Eval, x: ^core.Expr) -> Value {
	base := value_of(e, x.a)
	at, ok := number_of(e, x.b)
	if !ok || base.tag == .Bad {
		return {}
	}
	if base.tag == .Word {
		unknown_name(e, base.text)
		return {}
	}
	if base.tag != .Vec {
		fail(e, "type", "only a list can be indexed")
		return {}
	}
	if at < 0 || at >= f64(len(base.items)) || math.floor(at) != at {
		fail(e, "index", "index %v is outside a list of %d", at, len(base.items))
		return {}
	}
	return base.items[int(at)]
}

@(private)
scaled :: proc(e: ^Eval, v: Value, by: f64) -> Value {
	items := make([]Value, len(v.items), e.arena)
	for item, i in v.items {
		if item.tag == .Vec {
			items[i] = scaled(e, item, by)
			continue
		}
		n, ok := as_number(e, item)
		if !ok {
			return {}
		}
		items[i] = finite(e, n * by)
	}
	return {tag = .Vec, items = items}
}

@(private)
binary_value :: proc(e: ^Eval, op: core.Expr_Op, a, b: Value) -> Value {
	if a.tag == .Bad || b.tag == .Bad {
		return {}
	}
	if op == .Eq || op == .Ne {
		is_text_a := a.tag == .Text || a.tag == .Word
		is_text_b := b.tag == .Text || b.tag == .Word
		if is_text_a && is_text_b {
			return bool_value((a.text == b.text) == (op == .Eq))
		}
		if is_text_a && a.tag == .Text || is_text_b && b.tag == .Text {
			return bool_value(op == .Ne)
		}
	}
	if a.tag == .Vec || b.tag == .Vec {
		return vector_value(e, op, a, b)
	}
	x, x_ok := as_number(e, a)
	y, y_ok := as_number(e, b)
	if !x_ok || !y_ok {
		return {}
	}
	#partial switch op {
	case .Add:
		return finite(e, x + y)
	case .Sub:
		return finite(e, x - y)
	case .Mul:
		return finite(e, x * y)
	case .Div, .Mod:
		if y == 0 {
			fail(e, "math", "division by zero")
			return {}
		}
		return finite(e, x / y if op == .Div else math.mod(x, y))
	case .Pow:
		return finite(e, math.pow(x, y))
	case .Lt:
		return bool_value(x < y)
	case .Le:
		return bool_value(x <= y)
	case .Gt:
		return bool_value(x > y)
	case .Ge:
		return bool_value(x >= y)
	case .Eq:
		return bool_value(x == y)
	case .Ne:
		return bool_value(x != y)
	}
	return {}
}

@(private)
vector_value :: proc(e: ^Eval, op: core.Expr_Op, a, b: Value) -> Value {
	if a.tag == .Vec && b.tag == .Vec && (op == .Add || op == .Sub) {
		if len(a.items) != len(b.items) {
			fail(e, "type", "lists of %d and %d cannot be combined", len(a.items), len(b.items))
			return {}
		}
		items := make([]Value, len(a.items), e.arena)
		for i in 0 ..< len(items) {
			items[i] = binary_value(e, op, a.items[i], b.items[i])
			if items[i].tag == .Bad {
				return {}
			}
		}
		return {tag = .Vec, items = items}
	}
	if op == .Mul && (a.tag != .Vec || b.tag != .Vec) {
		n, ok := as_number(e, b if a.tag == .Vec else a)
		return scaled(e, a if a.tag == .Vec else b, n) if ok else {}
	}
	if op == .Div && b.tag != .Vec {
		n, ok := as_number(e, b)
		if ok && n == 0 {
			fail(e, "math", "division by zero")
			return {}
		}
		return scaled(e, a, 1 / n) if ok else {}
	}
	fail(e, "type", "this operator does not work on lists")
	return {}
}

@(private)
degrees_sin_cos :: proc "contextless" (degrees: f64) -> (s, c: f64) {
	a := math.mod(degrees, 360)
	if a < 0 {
		a += 360
	}
	switch a {
	case 0:
		return 0, 1
	case 90:
		return 1, 0
	case 180:
		return 0, -1
	case 270:
		return -1, 0
	case 30, 150:
		return 0.5, math.cos(math.to_radians(a))
	case 60, 300:
		return math.sin(math.to_radians(a)), 0.5
	}
	return math.sin(math.to_radians(a)), math.cos(math.to_radians(a))
}

@(private)
call_value :: proc(e: ^Eval, x: ^core.Expr) -> Value {
	name := name_text(e, x.str)
	word := word_find(hash_text(name), name)
	if word.query != .None && word.fn == .None {
		fail(e, "query", "%s() only works inside check", name)
		return {}
	}
	if word.fn == .None {
		c := closest_make(name)
		for text in FN_WORDS {
			closest_try(&c, text)
		}
		if c.best != "" {
			fail(e, "unknown", "unknown function '%s'; did you mean '%s'?", name, c.best)
		} else {
			fail(e, "unknown", "unknown function '%s'", name)
		}
		return {}
	}
	args: [3]f64
	n := 0
	if word.fn == .Len {
		v := value_of(e, x.a) if x.a != core.NONE_EXPR else {}
		if v.tag != .Vec {
			if v.tag != .Bad || x.a == core.NONE_EXPR {
				fail(e, "type", "len() needs a list")
			}
			return {}
		}
		return number_value(f64(len(v.items)))
	}
	if word.fn == .Min || word.fn == .Max {
		return extreme_value(e, x, word.fn == .Max)
	}
	for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
		if n >= len(args) {
			n += 1
			break
		}
		ok: bool
		args[n], ok = number_of(e, c)
		if !ok {
			return {}
		}
		n += 1
	}
	want := 1
	#partial switch word.fn {
	case .Atan2:
		want = 2
	case .Clamp, .Lerp:
		want = 3
	}
	if n != want {
		fail(e, "arguments", "%s() takes %d value%s", name, want, "" if want == 1 else "s")
		return {}
	}
	a := args[0]
	switch word.fn {
	case .Sin:
		s, _ := degrees_sin_cos(a)
		return finite(e, s)
	case .Cos:
		_, c := degrees_sin_cos(a)
		return finite(e, c)
	case .Tan:
		s, c := degrees_sin_cos(a)
		return finite(e, s / c)
	case .Asin:
		return finite(e, math.to_degrees(math.asin(a)))
	case .Acos:
		return finite(e, math.to_degrees(math.acos(a)))
	case .Atan:
		return finite(e, math.to_degrees(math.atan(a)))
	case .Atan2:
		return finite(e, math.to_degrees(math.atan2(a, args[1])))
	case .Sqrt:
		return finite(e, math.sqrt(a))
	case .Abs:
		return number_value(abs(a))
	case .Floor:
		return number_value(math.floor(a))
	case .Ceil:
		return number_value(math.ceil(a))
	case .Round:
		return number_value(math.round(a))
	case .Clamp:
		return number_value(max(args[1], min(args[2], a)))
	case .Lerp:
		return finite(e, a + (args[1] - a) * args[2])
	case .None, .Min, .Max, .Len:
	}
	return {}
}

@(private)
extreme_value :: proc(e: ^Eval, x: ^core.Expr, largest: bool) -> Value {
	best := 0.0
	n := 0
	for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
		v := value_of(e, c)
		single := [1]Value{v}
		for item in v.items if v.tag == .Vec else single[:] {
			k, ok := as_number(e, item)
			if !ok {
				return {}
			}
			if n == 0 || (k > best) == largest {
				best = k
			}
			n += 1
		}
	}
	if n == 0 {
		fail(e, "arguments", "min() and max() need at least one value")
		return {}
	}
	return number_value(best)
}

@(private)
has :: #force_inline proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> bool {
	return core.get_prop(e.d, id, key) != core.NONE_EXPR
}

@(private)
get_value :: proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> (v: Value, given: bool) {
	expr := core.get_prop(e.d, id, key)
	kind := e.d.nodes[id].kind
	e.field = key
	if expr == core.NONE_EXPR {
		field := field_ptr(kind, key)
		if field != nil && field.req {
			fail(e, "missing", "%s needs '%s': %s", core.KINDS[kind].word, core.KEY_WORDS[key], field.doc)
		}
		return {}, false
	}
	return value_of(e, expr), true
}

@(private)
limited :: proc(e: ^Eval, id: core.Node_Id, key: core.Key, value: f64) -> f64 {
	field := field_ptr(e.d.nodes[id].kind, key)
	v := value
	if v - v != 0 {
		fail(e, "math", "%s has no finite value", core.KEY_WORDS[key])
		v = 0
	}
	if field == nil {
		return v
	}
	lo, hi := field.min, field.max
	if lo == 0 && hi == 0 {
		lo, hi = -max(f64), max(f64)
		if field.type == .Length || field.type == .Vec3 || field.type == .Vec2 {
			lo, hi = -MAX_LENGTH, MAX_LENGTH
		}
	}
	if v < lo || v > hi {
		fail(e, "range", "%s = %v is outside %v to %v", core.KEY_WORDS[key], v, lo, hi)
		v = clamp(v, lo, hi)
	}
	if field.type == .Count {
		v = math.round(v)
	}
	return v
}

@(private)
get_number :: proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> f64 {
	v, given := get_value(e, id, key)
	fallback := field_ptr(e.d.nodes[id].kind, key)
	if !given {
		return fallback.default if fallback != nil else 0
	}
	n, ok := as_number(e, v)
	if !ok {
		return fallback.default if fallback != nil else 0
	}
	return limited(e, id, key, n)
}

@(private)
get_vec :: proc(e: ^Eval, id: core.Node_Id, key: core.Key, want: int, spread: bool) -> [3]f64 {
	field := field_ptr(e.d.nodes[id].kind, key)
	out: [3]f64 = field.default if field != nil else 0
	v, given := get_value(e, id, key)
	if !given || v.tag == .Bad {
		return out
	}
	if v.tag != .Vec {
		n, ok := as_number(e, v)
		if !ok {
			return out
		}
		if !spread {
			fail(e, "type", "%s needs a list of %d numbers", core.KEY_WORDS[key], want)
			return out
		}
		return limited(e, id, key, n)
	}
	planar := key == .At || key == .Axis || key == .N || key == .Step
	if len(v.items) != want && !(planar && len(v.items) == 2) {
		fail(e, "type", "%s needs %d numbers, got %d", core.KEY_WORDS[key], want, len(v.items))
		return out
	}
	for i in 0 ..< min(3, len(v.items)) {
		n, ok := as_number(e, v.items[i])
		if !ok {
			return out
		}
		out[i] = limited(e, id, key, n)
	}
	return out
}

@(private)
get_name :: proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> core.Str_Id {
	expr := core.get_prop(e.d, id, key)
	e.field = key
	if expr != core.NONE_EXPR {
		x := &e.d.exprs[expr]
		if x.op == .Str {
			return x.str
		}
		if x.op == .Ident {
			v, bound := lookup(e, x.str)
			if bound && (v.tag == .Text || v.tag == .Word) {
				return v.text
			}
			return x.str
		}
	}
	v, given := get_value(e, id, key)
	if !given || v.tag == .Bad {
		return core.NONE_STR
	}
	if v.tag == .Text || v.tag == .Word {
		return v.text
	}
	fail(e, "type", "%s needs a name", core.KEY_WORDS[key])
	return core.NONE_STR
}

@(private)
get_text :: proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> string {
	if !has(e, id, key) {
		field := field_ptr(e.d.nodes[id].kind, key)
		if field != nil && field.req {
			get_value(e, id, key)
		}
		return ""
	}
	expr := core.get_prop(e.d, id, key)
	if e.d.exprs[expr].op == .Num {
		return number_text(e, e.d.exprs[expr].num, false)
	}
	return keep(e, name_text(e, get_name(e, id, key)))
}

@(private)
number_text :: proc(e: ^Eval, v: f64, engineering: bool) -> string {
	out := make([dynamic]u8, 0, 24, e.arena)
	append_number(&out, v, engineering)
	return string(out[:])
}

@(private)
keep :: proc(e: ^Eval, s: string) -> string {
	if s == "" {
		return ""
	}
	out := make([]u8, len(s), e.arena)
	copy(out, s)
	return string(out)
}

@(private)
get_points :: proc(e: ^Eval, id: core.Node_Id, key: core.Key) -> [][2]f64 {
	v, given := get_value(e, id, key)
	if !given || v.tag == .Bad {
		return nil
	}
	if v.tag == .Word {
		unknown_name(e, v.text)
		return nil
	}
	if v.tag != .Vec {
		fail(e, "type", "%s needs a list of [x, y] points", core.KEY_WORDS[key])
		return nil
	}
	out := make([][2]f64, len(v.items), e.arena)
	for item, i in v.items {
		if item.tag != .Vec || len(item.items) != 2 {
			fail(e, "type", "point %d of %s is not [x, y]", i + 1, core.KEY_WORDS[key])
			return nil
		}
		for k in 0 ..< 2 {
			n, ok := as_number(e, item.items[k])
			if !ok {
				return nil
			}
			if abs(n) > MAX_LENGTH {
				fail(e, "range", "point %d of %s is out of range", i + 1, core.KEY_WORDS[key])
				n = clamp(n, -MAX_LENGTH, MAX_LENGTH)
			}
			out[i][k] = n
		}
	}
	return out
}
