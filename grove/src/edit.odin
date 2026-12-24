package grove

// Structural edits. Each one keeps the tree well formed: removing a required
// child leaves a hole, and a node only goes where its slot accepts it.

import "core:fmt"
import "core:strings"

Op_Kind :: enum {
	Replace,      // target := source
	Insert,       // source into target's list at index
	Insert_After, // source after target
	Insert_Before,
	Wrap,         // source with __self__ standing for target
	Delete,
	Unwrap,       // replace the parent with target
	Rename,
	Set_Text,     // operator or literal
	Move,         // target to parent `dest` at index
	Set_Note,     // @name(args) on target, replacing one of the same name
	Clear_Note,
	Set_Flag,
}
Op :: struct {
	kind:   Op_Kind,
	target: Id,
	dest:   Id,
	index:  int,
	source: string,
}

// Some optional slots are only optional together: `x := 1` and `x: int` are
// fine, `x` alone is not. Returns why `id` cannot simply disappear.
must_keep :: proc(db: ^DB, id: Id) -> bool {
	n := get(db, id)
	p := get(db, n.parent)
	i, in_notes, ok := position(db, id)
	if !ok || in_notes { return false }
	#partial switch p.kind {
	case .Param, .Var: return get(db, p.kids[1 - i]).kind == .Empty
	case .Cast: return i == 0 && p.text != "auto_cast"
	case .Index, .Destructure: return i > 0 && len(p.kids) <= 2
	case .Tuple: return len(p.kids) <= 2
	case .For_In: return i == 2 || .Implicit in p.flags
	}
	return false
}
// An unnamed parameter or result has a type and nothing else.
@(private = "file")
is_bare_default :: proc(db: ^DB, id: Id) -> bool {
	p := get(db, get(db, id).parent)
	i, _, _ := position(db, id)
	return p.kind == .Param && p.name == "" && i == 1
}

replace_child :: proc(db: ^DB, old, new: Id) {
	parent := get(db, old).parent
	if parent == NONE { return }
	i, in_notes, ok := position(db, old)
	if !ok { return }
	p := get(db, parent)
	src := p.notes if in_notes else p.kids
	list := make([]Id, len(src), context.temp_allocator)
	copy(list, src)
	list[i] = new
	if in_notes { set_notes(db, parent, list) } else { set_kids(db, parent, list) }
	mut(db, new).parent = parent
}

splice :: proc(db: ^DB, parent: Id, at, remove: int, items: []Id) {
	src := get(db, parent).kids
	list := make([dynamic]Id, context.temp_allocator)
	append(&list, ..src[:at])
	append(&list, ..items)
	append(&list, ..src[at + remove:])
	set_kids(db, parent, list[:])
}

// Apply one edit. Returns the node the edit is "about", for selection.
apply :: proc(db: ^DB, op: Op) -> (focus: Id, err: string) {
	t := get(db, op.target)^ // a copy: parsing below can move the table
	if t.kind == .Invalid { return NONE, fmt.tprintf("there is no node #%d", op.target) }
	slot, fixed, has_slot := slot_of(db, op.target)
	shape := SHAPES[t.kind]

	switch op.kind {
	case .Replace:
		if !has_slot { return NONE, "the module itself cannot be replaced" }
		if is_bare_default(db, op.target) { return NONE, "an unnamed parameter cannot have a default" }
		nodes, e := parse_source(db, op.source, slot.cat)
		if e != "" { return NONE, e }
		if len(nodes) == 1 { return graft(db, op.target, nodes[0]), "" }
		if fixed { return NONE, fmt.tprintf("the %s slot holds exactly one node", slot.name) }
		i, in_notes, _ := position(db, op.target)
		if in_notes { return NONE, "replace one note at a time" }
		splice(db, t.parent, i, 1, nodes)
		return nodes[0], ""

	case .Insert:
		if !shape.has_rest { return NONE, fmt.tprintf("a %v has no list to insert into", t.kind) }
		nodes, e := parse_source(db, op.source, shape.rest.cat)
		if e != "" { return NONE, e }
		lo, hi := len(shape.fixed), len(t.kids)
		at := hi if op.index < 0 else min(lo + op.index, hi)
		splice(db, op.target, at, 0, nodes)
		return nodes[0], ""

	case .Insert_After, .Insert_Before:
		if !has_slot || fixed || slot.cat == .Note { return NONE, "this node is not in a list" }
		nodes, e := parse_source(db, op.source, slot.cat)
		if e != "" { return NONE, e }
		i, _, _ := position(db, op.target)
		splice(db, t.parent, i + 1 if op.kind == .Insert_After else i, 0, nodes)
		return nodes[0], ""

	case .Wrap:
		if !has_slot { return NONE, "the module cannot be wrapped" }
		nodes, e := parse_source(db, op.source, slot.cat)
		if e != "" { return NONE, e }
		if len(nodes) != 1 { return NONE, "a wrapper must be a single node" }
		self := find_self(db, nodes[0])
		if self == NONE { return NONE, "the wrapper has no " + SELF }
		if self == nodes[0] { return op.target, "" }
		inner, _, _ := slot_of(db, self)
		if !fits(t.kind, inner.cat) { return NONE, fmt.tprintf("a %v does not fit there", t.kind) }
		replace_child(db, op.target, nodes[0])
		replace_child(db, self, op.target)
		return nodes[0], ""

	case .Unwrap:
		p := get(db, t.parent)^
		if p.kind == .Invalid { return NONE, "nothing to unwrap" }
		outer, outer_fixed, ok := slot_of(db, t.parent)
		if !ok { return NONE, "nothing to unwrap" }
		if t.kind == .Block && !outer_fixed && outer.cat == .Stmt { // splice the statements in
			i, _, _ := position(db, p.id)
			if len(t.kids) == 0 { return NONE, "the block is empty" }
			first := t.kids[0]
			splice(db, p.parent, i, 1, t.kids)
			return first, ""
		}
		if !fits(t.kind, outer.cat) { return NONE, fmt.tprintf("a %v cannot replace its parent", t.kind) }
		replace_child(db, p.id, op.target)
		return op.target, ""

	case .Delete:
		if !has_slot { return NONE, "the module cannot be deleted" }
		i, in_notes, _ := position(db, op.target)
		parent := t.parent
		if in_notes {
			list := make([dynamic]Id, context.temp_allocator)
			for n in get(db, parent).notes { if n != op.target { append(&list, n) } }
			set_notes(db, parent, list[:])
			return parent, ""
		}
		keep := must_keep(db, op.target)
		if keep && slot.cat == .Binding { return NONE, "this name is needed here" }
		optional := slot.optional && !keep
		if fixed || keep {
			if t.kind == .Hole && !optional { return op.target, "" }
			new: Id
			#partial switch slot.cat {
			case .Block:  new = add(db, .Block)
			case .Params: new = add(db, .Params)
			case: new = add(db, .Empty if optional else .Hole)
			}
			replace_child(db, op.target, new)
			return new if !optional else parent, ""
		}
		splice(db, parent, i, 1, nil)
		kids := get(db, parent).kids
		lo := len(SHAPES[get(db, parent).kind].fixed)
		if len(kids) > lo { return kids[clamp(i, lo, len(kids) - 1)], "" }
		return parent, ""

	case .Rename:
		target := op.target
		if t.ref != NONE { target = t.ref }
		n := get(db, target)
		if !SHAPES[n.kind].named { return NONE, fmt.tprintf("a %v has no name", n.kind) }
		if !is_identifier(op.source) { return NONE, fmt.tprintf("'%s' is not a valid name", op.source) }
		if is_builtin(op.source) || is_keyword(op.source) { return NONE, fmt.tprintf("'%s' is reserved", op.source) }
		for sib in get(db, n.parent).kids {
			s := get(db, sib)
			if sib != target && s.name == op.source && s.kind != .Comment && s.kind != .Arg { return NONE, fmt.tprintf("'%s' already exists here (#%d)", op.source, sib) }
		}
		mut(db, target).name = str(db, op.source)
		if .Implicit in n.flags { // naming `it` makes the loop explicit
			loop := n.parent
			mut(db, loop).flags -= {.Implicit}
			for b in get(db, loop).kids[2:] { mut(db, b).flags -= {.Implicit} }
		}
		return op.target, ""

	case .Set_Text:
		#partial switch t.kind {
		case .Binary:
			if binary_prec(op.source) == 0 { return NONE, fmt.tprintf("'%s' is not a binary operator", op.source) }
		case .Unary:
			switch op.source { case "-", "+", "!", "~", "&": case: return NONE, "not a unary operator" }
		case .Assign:
			switch op.source { case "=", "+=", "-=", "*=", "/=", "%=", "%%=", "&=", "|=", "~=", "&~=", "<<=", ">>=", "&&=", "||=": case: return NONE, "not an assignment operator" }
		case .Literal:
			nodes, e := parse_source(db, op.source, .Expr)
			if e != "" { return NONE, e }
			return graft(db, op.target, nodes[0]), ""
		case .Comment:
			mut(db, op.target).text = str(db, strings.trim_space(strings.split_lines(op.source, context.temp_allocator)[0]))
			return op.target, ""
		case .Import:
			if strings.contains_any(op.source, "\"\n\\") { return NONE, "not an import path" }
		case: return NONE, fmt.tprintf("a %v has no text", t.kind)
		}
		mut(db, op.target).text = str(db, op.source)
		return op.target, ""

	case .Move:
		if !has_slot || fixed { return NONE, "this node is not in a list" }
		d := get(db, op.dest)
		ds := SHAPES[d.kind]
		if d.kind == .Invalid || !ds.has_rest { return NONE, "the destination has no list" }
		if is_within(db, op.dest, op.target) { return NONE, "a node cannot move inside itself" }
		if !fits(t.kind, ds.rest.cat) { return NONE, fmt.tprintf("a %v cannot go there", t.kind) }
		i, _, _ := position(db, op.target)
		splice(db, t.parent, i, 1, nil)
		n := len(get(db, op.dest).kids)
		at := n if op.index < 0 else min(len(ds.fixed) + op.index, n)
		splice(db, op.dest, at, 0, {op.target})
		mut(db, op.target).parent = op.dest
		return op.target, ""

	case .Set_Note, .Clear_Note:
		if t.kind != .Const && t.kind != .Var && t.kind != .Field { return NONE, "notes go on declarations and fields" }
		name := strings.trim_prefix(strings.trim_space(op.source), "@")
		new := NONE
		if op.kind == .Set_Note {
			nodes, e := parse_source(db, strings.concatenate({"@", name}, context.temp_allocator), .Note)
			if e != "" { return NONE, e }
			new = nodes[0]
			name = get(db, new).name
		}
		list := make([dynamic]Id, context.temp_allocator)
		for n in t.notes { if get(db, n).name != name { append(&list, n) } }
		if new != NONE { append(&list, new) }
		set_notes(db, op.target, list[:])
		return op.target, ""

	case .Set_Flag:
		f: Flag
		switch op.source {
		case "using": f = .Using
		case "partial": f = .Partial
		case "reverse": f = .Reverse
		case "by_ref": f = .By_Ref
		case "inline": f = .Inline
		case "stack", "flatten", "auto_layout":
			at := layout_target(db, op.target)
			if at == NONE { return NONE, "nothing here can be laid out differently" }
			n := mut(db, at)
			n.flags -= LAYOUT
			if op.source == "stack" { n.flags += {.Stacked} }
			if op.source == "flatten" {
				if holds_comment(db, at) { return NONE, "a comment needs its own line" }
				n.flags += {.Flat}
			}
			return op.target, ""
		case: return NONE, "unknown flag"
		}
		mut(db, op.target).flags ~= {f}
		return op.target, ""
	}
	return NONE, "unknown edit"
}

// The node whose layout is meant when `id` is selected: itself, the body it
// introduces, or the closest thing around it with items to arrange.
layout_target :: proc(db: ^DB, id: Id) -> Id {
	for at := id; at != NONE; at = get(db, at).parent {
		n := get(db, at)
		#partial switch n.kind {
		case .Call, .Compound: if len(n.kids) > 1 { return at }
		case .Union, .Struct, .Block: if len(n.kids) > 0 { return at }
		case .Params: if len(n.kids) > 0 && get(db, n.parent).kids[0] == at { return at } // not results
		case .Enum: return at
		case .Binary: return at
		case .Const:
			v := get(db, n.kids[1])
			#partial switch v.kind {
			case .Proc: return v.kids[2] if get(db, v.kids[2]).kind == .Block else NONE
			case .Struct, .Enum, .Union, .Call, .Compound, .Binary: return v.id
			}
			return NONE
		case .Proc: if get(db, n.kids[2]).kind == .Block { return n.kids[2] }
		case .If: return n.kids[2]
		case .For, .For_In: return n.kids[1]
		case .For_C: return n.kids[3]
		case .Module: return NONE
		}
	}
	return NONE
}
holds_comment :: proc(db: ^DB, id: Id) -> bool {
	n := get(db, id)
	if n.kind == .Comment { return true }
	for k in n.kids { if holds_comment(db, k) { return true } }
	return false
}

@(private = "file")
find_self :: proc(db: ^DB, id: Id) -> Id {
	n := get(db, id)
	if n.kind == .Ident && n.text == SELF { return id }
	for k in n.kids { if s := find_self(db, k); s != NONE { return s } }
	return NONE
}

is_identifier :: proc(s: string) -> bool {
	if s == "" { return false }
	for r, i in s {
		letter := r == '_' || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
		if !letter && !(i > 0 && r >= '0' && r <= '9') { return false }
	}
	return true
}
is_keyword :: proc(s: string) -> bool {
	switch s {
	case "import", "foreign", "package", "typeid", "when", "where", "if", "else", "for", "switch", "in", "not_in", "do", "case", "break",
	     "continue", "fallthrough", "defer", "return", "proc", "struct", "union", "enum", "bit_set", "bit_field", "map", "dynamic", "auto_cast",
	     "cast", "transmute", "distinct", "using", "context", "or_else", "or_return", "or_break", "or_continue", "asm", "matrix":
		return true
	}
	return false
}

// Put `new` where `old` is, but keep the ids of everything that still
// corresponds. Uses elsewhere keep pointing at the same params and fields,
// live state survives (it is matched by field id), and history stays small.
graft :: proc(db: ^DB, old, new: Id) -> Id {
	if old == new { return old }
	o, n := get(db, old)^, get(db, new)^
	same := o.kind == n.kind || (o.kind == .Ref && n.kind == .Ident) || (o.kind == .For_In && n.kind == .For)
	if !same {
		replace_child(db, old, new)
		return new
	}
	m := mut(db, old)
	// Refs are rebound by name at commit, in the scope of the new position.
	m.kind = n.kind; m.flags = n.flags | (o.flags & LAYOUT); // new content, same arrangement
	 m.name = n.name; m.text = n.text; m.ref = n.ref
	set_kids(db, old, match_children(db, o.kids, n.kids, len(SHAPES[n.kind].fixed)))
	if len(n.notes) > 0 || len(o.notes) > 0 { set_notes(db, old, match_children(db, o.notes, n.notes, 0)) }
	return old
}

@(private = "file")
match_children :: proc(db: ^DB, old, new: []Id, fixed: int) -> []Id {
	out := make([]Id, len(new), context.temp_allocator)
	used := make([]bool, len(old), context.temp_allocator)
	take :: proc(db: ^DB, out: []Id, used: []bool, old, new: []Id, i, j: int) {
		used[j] = true
		out[i] = graft_detached(db, old[j], new[i])
	}
	for i in 0 ..< min(fixed, len(old), len(new)) { take(db, out, used, old, new, i, i) }
	same :: proc(db: ^DB, a, b: Id) -> bool { return get(db, a).kind == get(db, b).kind && flat_of(db, a) == flat_of(db, b) }
	// unchanged prefix and suffix, then by name, then in order by kind
	lo := min(fixed, len(old), len(new))
	for lo < len(old) && lo < len(new) && same(db, old[lo], new[lo]) { take(db, out, used, old, new, lo, lo); lo += 1 }
	eo, en := len(old), len(new)
	for eo > lo && en > lo && same(db, old[eo - 1], new[en - 1]) { eo -= 1; en -= 1; take(db, out, used, old, new, en, eo) }
	for i in lo ..< en {
		name := get(db, new[i]).name
		if name == "" || out[i] != NONE { continue }
		for j in lo ..< eo { if !used[j] && get(db, old[j]).name == name && get(db, old[j]).kind == get(db, new[i]).kind { take(db, out, used, old, new, i, j); break } }
	}
	for i in lo ..< en {
		if out[i] != NONE { continue }
		if SHAPES[get(db, new[i]).kind].named { out[i] = new[i]; continue } // a new name is a new thing
		for j in lo ..< eo { if !used[j] && get(db, old[j]).kind == get(db, new[i]).kind { take(db, out, used, old, new, i, j); break } }
		if out[i] == NONE { out[i] = new[i] }
	}
	return out
}
@(private = "file")
graft_detached :: proc(db: ^DB, old, new: Id) -> Id {
	if get(db, old).kind != get(db, new).kind && !(get(db, old).kind == .Ref && get(db, new).kind == .Ident) && !(get(db, old).kind == .For_In && get(db, new).kind == .For) { return new }
	return graft(db, old, new)
}

// Add or update top-level declarations from source, matched by name.
define :: proc(db: ^DB, src: string) -> (ids: []Id, err: string) {
	nodes, e := parse_source(db, src, .Decl)
	if e != "" { return nil, e }
	out := make([dynamic]Id, context.temp_allocator)
	pending := make([dynamic]Id, context.temp_allocator)
	for n in nodes {
		nn := get(db, n)
		if nn.kind == .Comment { append(&pending, n); continue }
		old := find_decl(db, nn.name)
		if old != NONE {
			// Comments directly above belong to the declaration: refresh them.
			i, _, _ := position(db, old)
			first := i
			for first > 0 && get(db, get(db, db.root).kids[first - 1]).kind == .Comment { first -= 1 }
			if len(pending) > 0 { splice(db, db.root, first, i - first, pending[:]) }
			append(&out, graft(db, old, n))
		} else {
			append(&pending, n)
			at := len(get(db, db.root).kids)
			if nn.kind == .Import { at = 0; for k, i in get(db, db.root).kids { if get(db, k).kind == .Import { at = i + 1 } } }
			splice(db, db.root, at, 0, pending[:])
			append(&out, n)
		}
		clear(&pending)
	}
	if len(pending) > 0 { splice(db, db.root, len(get(db, db.root).kids), 0, pending[:]) }
	return out[:], ""
}
