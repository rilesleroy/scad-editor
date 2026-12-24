package grove

// Binding names to nodes, and just enough type inference to bind fields and
// enum members and to rank completions. The Odin compiler remains the judge of
// whether a program is correct; when inference is unsure it says nothing.

import "core:strings"

// Every declaration visible from `from`, innermost first. Shadowed names are
// included after the names that shadow them.
visible :: proc(db: ^DB, from: Id, out: ^[dynamic]Id) {
	child := from
	at := get(db, from).parent
	for at != NONE {
		n := get(db, at)
		#partial switch n.kind {
		case .Block:
			index := len(n.kids)
			for k, i in n.kids { if k == child { index = i } }
			#reverse for k in n.kids[:index] { declared_by(db, k, out) }
			for k in n.kids[index:] { if get(db, k).kind == .Const && k != child { append(out, k) } }
		case .Proc:
			for list in n.kids[:2] {
				for p in get(db, list).kids {
					pn := get(db, p)
					if pn.kind != .Param { continue }
					if pn.name != "" { append(out, p) }
					if .Using in pn.flags { using_fields(db, type_target(db, declared_type(db, p)), out, 0) }
				}
				polys(db, list, out)
			}
		case .For_In:
			if child == kid(db, at, 1) { for b in n.kids[2:] { if get(db, b).kind == .Binding { append(out, b) } } }
		case .Type_Switch:
			if child != kid(db, at, 1) { append(out, n.kids[0]) }
		case .For_C, .If, .Switch:
			if child != kid(db, at, 0) { declared_by(db, n.kids[0], out) }
		case .Module:
			for k in n.kids { if k != child || get(db, k).kind == .Const { kind := get(db, k).kind; if kind == .Const || kind == .Var || kind == .Import { append(out, k) } } }
		}
		child = at
		at = n.parent
	}
}
@(private = "file")
declared_by :: proc(db: ^DB, stmt: Id, out: ^[dynamic]Id) {
	n := get(db, stmt)
	#partial switch n.kind {
	case .Var, .Const: append(out, stmt)
	case .Destructure: for b in n.kids[1:] { if get(db, b).kind == .Binding { append(out, b) } }
	case .Using:
		t := type_of(db, n.kids[0], 0)
		using_fields(db, type_target(db, t), out, 0)
	}
}
@(private = "file")
polys :: proc(db: ^DB, id: Id, out: ^[dynamic]Id) {
	n := get(db, id)
	if n.kind == .Poly { append(out, id) }
	for k in n.kids { polys(db, k, out) }
}
using_fields :: proc(db: ^DB, strukt: Id, out: ^[dynamic]Id, depth: int) {
	n := get(db, strukt)
	if n.kind != .Struct || depth > 8 { return }
	for f in n.kids {
		fn := get(db, f)
		if fn.kind != .Field { continue }
		append(out, f)
		if .Using in fn.flags { using_fields(db, type_target(db, fn.kids[0]), out, depth + 1) }
	}
}

lookup :: proc(db: ^DB, from: Id, name: string) -> Id {
	list := make([dynamic]Id, 0, 128, context.temp_allocator)
	visible(db, from, &list)
	for id in list { if get(db, id).name == name { return id } }
	return NONE
}

// ---------------------------------------------------------------------------
// Types. A type is represented by the node that spells it. Literals and
// builtins have no node, so those return NONE and callers fall back to names.

Ty :: struct {
	node: Id,     // type expression, or NONE
	name: string, // "int", "f32", "string", "bool", "float", ... when there is no node
	refs: int,    // extra levels of ^ added by & (negative never occurs)
}

declared_type :: proc(db: ^DB, decl: Id, depth := 0) -> Ty {
	n := get(db, decl)
	if depth > 24 { return {} }
	#partial switch n.kind {
	case .Var, .Param, .Field:
		if get(db, n.kids[0]).kind != .Empty { return named(db, n.kids[0]) }
		return type_of(db, kid(db, decl, 1), depth + 1)
	case .Const:
		if get(db, n.kids[0]).kind != .Empty { return named(db, n.kids[0]) }
		return type_of(db, n.kids[1], depth + 1)
	case .Binding:
		p := get(db, n.parent)
		#partial switch p.kind {
		case .For_In:
			items := p.kids[0]
			in_ := get(db, items)
			if n.id == p.kids[3] { return Ty{name = "int"} if get(db, type_target(db, type_of(db, items, depth + 1))).kind != .Map else elem_type(db, type_of(db, items, depth + 1)) }
			if in_.kind == .Binary && strings.has_prefix(in_.text, "..") {
				t := type_of(db, in_.kids[0], depth + 1)
				return t if t.node != NONE || t.name != "" else Ty{name = "int"}
			}
			t := type_of(db, items, depth + 1)
			target := get(db, type_target(db, t))
			if target.kind == .Map { return named(db, target.kids[0]) }
			return elem_type(db, t)
		case .Destructure:
			value := get(db, p.kids[0])
			index := -1
			for b, i in p.kids[1:] { if b == n.id { index = i } }
			if value.kind == .Tuple { return type_of(db, kid(db, value.id, index), depth + 1) }
			if value.kind == .Call {
				if pr := callee_proc(db, value.id); pr != NONE {
					if r := get(db, kid(db, get(db, pr).kids[1], index)); r.kind == .Param { return declared_type(db, r.id, depth + 1) }
				}
			}
		}
	}
	return {}
}

// A type node, reduced to a builtin name when it is just an identifier.
@(private = "file")
named :: proc(db: ^DB, type: Id) -> Ty {
	n := get(db, type)
	if n.kind == .Ident { return Ty{name = n.text} }
	if n.kind == .Variadic { return Ty{node = type} }
	return Ty{node = type}
}

// The Struct/Enum/Union/Array/... node a type finally names, looking through
// aliases, `distinct` and one level of pointer.
type_target :: proc {type_target_ty, type_target_id}
type_target_ty :: proc(db: ^DB, t: Ty) -> Id { return type_target_id(db, t.node) }
type_target_id :: proc(db: ^DB, type: Id) -> Id {
	at := type
	stripped := false
	for _ in 0 ..< 32 {
		n := get(db, at)
		#partial switch n.kind {
		case .Ref:
			d := get(db, n.ref)
			if d.kind != .Const { return NONE }
			at = d.kids[1]
		case .Distinct: at = n.kids[0]
		case .Pointer:
			if stripped { return at }
			stripped = true
			at = n.kids[0]
		case .Struct, .Enum, .Union, .Multi_Pointer, .Slice_Type, .Array, .Dyn_Array, .Map, .Bit_Set: return at
		case: return NONE
		}
	}
	return NONE
}
// Like type_target but never through a pointer: does this type *contain* a struct?
struct_of_type :: proc(db: ^DB, type: Id) -> Id {
	at := type
	for _ in 0 ..< 32 {
		n := get(db, at)
		#partial switch n.kind {
		case .Ref:
			d := get(db, n.ref)
			if d.kind != .Const { return NONE }
			at = d.kids[1]
		case .Struct: return at
		case: return NONE
		}
	}
	return NONE
}
// Does a zero value of this type differ from its default value? True for structs
// with field defaults, and for fixed arrays of them.
has_defaults :: proc(db: ^DB, type: Id, depth := 0) -> bool {
	if depth > 16 { return false }
	if a := array_of_type(db, type); a != NONE {
		length := get(db, get(db, a).kids[0])
		if length.kind == .Ident || get(db, type_target(db, length.id)).kind == .Enum { return false } // [?]T, [Enum]T
		return has_defaults(db, get(db, a).kids[1], depth + 1)
	}
	for f in get(db, struct_of_type(db, type)).kids {
		n := get(db, f)
		if n.kind == .Field && (get(db, n.kids[1]).kind != .Empty || has_defaults(db, n.kids[0], depth + 1)) { return true }
	}
	return false
}
@(private = "file")
array_of_type :: proc(db: ^DB, type: Id) -> Id {
	at := type
	for _ in 0 ..< 32 {
		n := get(db, at)
		#partial switch n.kind {
		case .Ref:
			if get(db, n.ref).kind != .Const { return NONE }
			at = get(db, n.ref).kids[1]
		case .Array: return at if .Soa not_in n.flags else NONE
		case: return NONE
		}
	}
	return NONE
}
array_parts :: proc(db: ^DB, type: Id) -> (length, elem: Id, ok: bool) {
	a := array_of_type(db, type)
	if a == NONE { return }
	return get(db, a).kids[0], get(db, a).kids[1], true
}

elem_type :: proc(db: ^DB, t: Ty) -> Ty {
	if t.name == "string" { return Ty{name = "rune"} }
	n := get(db, t.node)
	if n.kind == .Variadic { return named(db, n.kids[0]) }
	n = get(db, type_target(db, t.node))
	#partial switch n.kind {
	case .Slice_Type, .Dyn_Array, .Array, .Multi_Pointer, .Map: return named(db, n.kids[len(n.kids) - 1])
	}
	return {}
}

callee_proc :: proc(db: ^DB, call: Id) -> Id {
	c := get(db, kid(db, call, 0))
	if c.kind != .Ref { return NONE }
	d := get(db, c.ref)
	if d.kind != .Const { return NONE }
	return d.kids[1] if get(db, d.kids[1]).kind == .Proc else NONE
}

field_of :: proc(db: ^DB, strukt: Id, name: string) -> Id {
	list := make([dynamic]Id, context.temp_allocator)
	using_fields(db, strukt, &list, 0)
	for f in list { if get(db, f).name == name { return f } }
	return NONE
}
member_of :: proc(db: ^DB, enumeration: Id, name: string) -> Id {
	for m in get(db, enumeration).kids { if get(db, m).kind == .Member && get(db, m).name == name { return m } }
	return NONE
}

type_of :: proc(db: ^DB, expr: Id, depth := 0) -> Ty {
	if depth > 24 { return {} }
	n := get(db, expr)
	#partial switch n.kind {
	case .Ident:
		switch n.text { case "true", "false": return {name = "bool"} }
	case .Ref:
		d := get(db, n.ref)
		if d.kind == .Binding && get(db, d.parent).kind == .Type_Switch { // typed by the enclosing case
			for at := expr; at != NONE && at != d.parent; at = get(db, at).parent {
				if c := get(db, at); c.kind == .Case && c.parent == d.parent { return named(db, c.kids[1]) if len(c.kids) == 2 else type_of(db, get(db, d.parent).kids[1], depth + 1) }
			}
		}
		if d.kind == .Const && is_type_kind(get(db, d.kids[1]).kind) && get(db, d.kids[1]).kind != .Ref { return {} } // a type or proc, not a value
		return declared_type(db, n.ref, depth + 1)
	case .Literal:
		if len(n.text) == 0 { return {} }
		switch n.text[0] {
		case '"', '`': return {name = "string"}
		case '\'': return {name = "rune"}
		}
		return {name = "float" if strings.contains_any(n.text, ".") else "integer"}
	case .Binary:
		switch n.text {
		case "==", "!=", "<", ">", "<=", ">=", "&&", "||", "in", "not_in": return {name = "bool"}
		}
		l, r := type_of(db, n.kids[0], depth + 1), type_of(db, n.kids[1], depth + 1)
		if l.node != NONE { return l }
		if r.node != NONE { return r }
		return r if l.name == "integer" || l.name == "" || l.name == "float" else l
	case .Unary:
		t := type_of(db, n.kids[0], depth + 1)
		if n.text == "&" { t.refs += 1 }
		return t
	case .Deref:
		t := type_of(db, n.kids[0], depth + 1)
		if t.refs > 0 { t.refs -= 1; return t }
		if p := get(db, t.node); p.kind == .Pointer { return named(db, p.kids[0]) }
	case .Selector:
		if n.ref != NONE {
			f := get(db, n.ref)
			if f.kind == .Field { return declared_type(db, n.ref, depth + 1) }
			if f.kind == .Member { return enum_type(db, n.ref) }
		}
		// swizzles and .x/.y on arrays
		t := type_of(db, n.kids[0], depth + 1)
		if len(n.text) == 1 { return elem_type(db, t) }
	case .Enum_Lit:
		if n.ref != NONE { return enum_type(db, n.ref) }
	case .Index: return elem_type(db, type_of(db, n.kids[0], depth + 1))
	case .Slice:
		t := type_of(db, n.kids[0], depth + 1)
		return t
	case .Call:
		c := get(db, n.kids[0])
		if c.kind == .Ident {
			if is_builtin_type(c.text) { return {name = c.text} }
			switch c.text {
			case "len", "cap", "size_of": return {name = "int"}
			case "min", "max", "abs", "clamp": return type_of(db, kid(db, expr, 1), depth + 1)
			}
		}
		if pr := callee_proc(db, expr); pr != NONE {
			if r := get(db, get(db, pr).kids[1]); len(r.kids) == 1 { return declared_type(db, r.kids[0], depth + 1) }
			return {}
		}
		if c.kind == .Ref && get(db, c.ref).kind == .Const { return {node = c.id} } // conversion T(x)
	case .Compound: if get(db, n.kids[0]).kind != .Empty { return named(db, n.kids[0]) }
	case .Ternary:  return type_of(db, n.kids[1], depth + 1)
	case .Or_Else:  return type_of(db, n.kids[1], depth + 1)
	case .Cast:     if get(db, n.kids[0]).kind != .Empty { return named(db, n.kids[0]) }
	case .Assert:   if get(db, n.kids[1]).kind != .Empty { return named(db, n.kids[1]) }
	case .Run:      return type_of(db, n.kids[0], depth + 1)
	}
	return {}
}
// Enum values are typed by the enum node itself.
@(private = "file")
enum_type :: proc(db: ^DB, member: Id) -> Ty { return Ty{node = get(db, member).parent} }

type_label :: proc(db: ^DB, t: Ty) -> string {
	s := t.name
	if t.node != NONE {
		n := get(db, t.node)
		if (n.kind == .Enum || n.kind == .Struct) && get(db, n.parent).kind == .Const { s = get(db, n.parent).name } else { s = flat_of(db, t.node) }
	}
	for _ in 0 ..< t.refs { s = strings.concatenate({"^", s}, context.temp_allocator) }
	return s
}

// What type does the surrounding code want in this position?
expected_type :: proc(db: ^DB, id: Id) -> Ty {
	n := get(db, id)
	p := get(db, n.parent)
	index, _, ok := position(db, id)
	if !ok { return {} }
	#partial switch p.kind {
	case .Var, .Const, .Param, .Field:
		if index == 1 && get(db, p.kids[0]).kind != .Empty { return named(db, p.kids[0]) }
	case .Assign: if index == 1 { return type_of(db, p.kids[0]) }
	case .Binary:
		switch p.text {
		case "&&", "||": return {name = "bool"}
		case "..<", "..=": return {name = "int"}
		}
		if t := type_of(db, p.kids[1 - index]); t.node != NONE || t.name != "" { return t }
		if binary_prec(p.text) == 5 || strings.has_suffix(p.text, "in") { return {} } // a comparison says nothing about its sides
		return expected_type(db, p.id)
	case .Unary: return {name = "bool"} if p.text == "!" else expected_type(db, p.id)
	case .If, .When, .For, .For_C: return {name = "bool"}
	case .Ternary: return {name = "bool"} if index == 0 else expected_type(db, p.id)
	case .Case:
		if index > 0 {
			sw := get(db, p.parent)
			if sw.kind == .Switch { return type_of(db, sw.kids[1]) }
		}
	case .Arg:
		f := get(db, p.ref)
		if f.kind == .Field || f.kind == .Param { return declared_type(db, f.id) }
	case .Call:
		if index > 0 {
			if pr := callee_proc(db, p.id); pr != NONE {
				if a := get(db, kid(db, get(db, pr).kids[0], index - 1)); a.kind == .Param { return declared_type(db, a.id) }
			}
		}
	case .Compound:
		if index > 0 { return elem_type(db, compound_type(db, p.id)) }
	case .Index:
		if index == 1 {
			t := get(db, type_target(db, type_of(db, p.kids[0])))
			if t.kind == .Array || t.kind == .Map { if l := get(db, t.kids[0]); l.kind == .Ref && get(db, type_target(db, t.kids[0])).kind == .Enum { return {node = t.kids[0]} } }
			return {name = "int"}
		}
	case .Key_Value:
		if index == 1 { return elem_type(db, compound_type(db, p.parent)) }
		t := get(db, type_target(db, compound_type(db, p.parent)))
		if t.kind == .Array { return {node = t.kids[0]} }
	case .Return:
		at := p.parent
		for at != NONE && get(db, at).kind != .Proc { at = get(db, at).parent }
		if at != NONE { if r := get(db, kid(db, get(db, at).kids[1], index)); r.kind == .Param { return declared_type(db, r.id) } }
	case .Run: return expected_type(db, p.id)
	}
	return {}
}
@(private = "file")
compound_type :: proc(db: ^DB, id: Id) -> Ty {
	t := kid(db, id, 0)
	return named(db, t) if get(db, t).kind != .Empty else expected_type(db, id)
}

// ---------------------------------------------------------------------------

// Bind every unbound name that can be bound. Runs at each commit, so a use
// written before its declaration connects as soon as the declaration appears.
resolve_all :: proc(db: ^DB) -> (changed: bool) {
	for i := 1; i < len(db.nodes); i += 1 {
		id := Id(i)
		n := db.nodes[i]
		#partial switch n.kind {
		case .Ident:
			if is_builtin(n.text) { continue }
			if t := lookup(db, id, n.text); t != NONE && t != id {
				m := mut(db, id)
				m.kind = .Ref; m.ref = t; m.text = ""
				changed = true
			}
		case .Selector:
			// Bound uses are checked again too: the type of the base may have changed.
			name := label_of(db, id)
			t := NONE
			if base := get(db, n.kids[0]); base.kind == .Ref && get(db, base.ref).kind == .Const { t = member_of(db, type_target(db, base.id), name) }
			if t == NONE { t = field_of(db, type_target(db, type_of(db, n.kids[0])), name) }
			if t != NONE && t != n.ref { bind(db, id, t); changed = true }
		case .Enum_Lit:
			e := type_target(db, expected_type(db, id))
			if s := get(db, e); s.kind == .Bit_Set { e = type_target(db, s.kids[0]) }
			if t := member_of(db, e, label_of(db, id)); t != NONE && t != n.ref { bind(db, id, t); changed = true }
		case .Arg:
			p := get(db, n.parent)
			name := label_of(db, id)
			t := NONE
			if p.kind == .Compound { t = field_of(db, type_target(db, compound_type(db, p.id)), name) } else if p.kind == .Call {
				if pr := callee_proc(db, p.id); pr != NONE { for a in get(db, get(db, pr).kids[0]).kids { if get(db, a).name == name { t = a } } }
			}
			if t != NONE && t != n.ref { mut(db, id).ref = t; changed = true }
		case .For:
			// `for items {` and `while cond {` look alike in text; the type decides.
			c := get(db, n.kids[0])
			if c.kind == .Empty || c.kind == .Hole { continue }
			t := type_of(db, c.id)
			iterable := t.name == "string"
			#partial switch get(db, type_target(db, t)).kind { case .Array, .Slice_Type, .Dyn_Array, .Map: iterable = true }
			if get(db, t.node).kind == .Variadic { iterable = true }
			if iterable { make_implicit_loop(db, id); changed = true }
		}
	}
	return
}
@(private = "file")
bind :: proc(db: ^DB, id, target: Id) { m := mut(db, id); m.ref = target; m.text = "" }
