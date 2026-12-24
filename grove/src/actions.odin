package grove

// Every edit that makes sense at a node, enumerated. The editor's palette shows
// this list to people; the MCP server hands the same list to agents. For a
// decision model it is a discrete action space in which no move can produce a
// malformed program.

import "core:fmt"
import "core:strconv"
import "core:strings"

Action :: struct {
	label: string,
	group: string,
	op:    Op,
	input: bool, // needs free text (a name); not offered to decision models
}

legal_actions :: proc(db: ^DB, id: Id, with_input := false) -> []Action {
	out := make([dynamic]Action, context.temp_allocator)
	n := get(db, id)
	if n.kind == .Invalid { return nil }
	slot, fixed, has_slot := slot_of(db, id)
	p := get(db, n.parent)

	act :: proc(out: ^[dynamic]Action, group, label: string, op: Op, input := false) { append(out, Action{label, group, op, input}) }

	if has_slot && !(p.kind == .Param && p.name == "" && n.kind == .Empty) {
		#partial switch slot.cat {
		case .Expr, .Type:
			fill_names(db, id, slot.cat, &out)
			if slot.cat == .Expr { fill_values(db, id, &out) }
		case .Stmt:
			if n.kind == .Hole {
				for s in STATEMENTS { act(&out, "fill", s.label, Op{kind = .Replace, target = id, source = s.source}) }
				fill_calls(db, id, .Replace, &out)
				fill_assigns(db, id, .Replace, &out)
			}
		}
	}

	// Change in place
	#partial switch n.kind {
	case .Binary:
		group: []string
		switch binary_prec(n.text) {
		case 5: group = {"==", "!=", "<", "<=", ">", ">="}
		case 3, 4: group = {"&&", "||"}
		case 2: group = {"..<", "..="}
		case: group = {"+", "-", "*", "/", "%"}
		}
		for o in group { if o != n.text { act(&out, "change", fmt.tprintf("operator %s", o), Op{kind = .Set_Text, target = id, source = o}) } }
		if n.text != "in" && n.text != "not_in" && binary_prec(n.text) != 2 {
			act(&out, "change", "swap sides", Op{kind = .Replace, target = id, source = fmt.tprintf("(%s) %s (%s)", flat_of(db, n.kids[1]), n.text, flat_of(db, n.kids[0]))})
		}
		act(&out, "change", "keep left", Op{kind = .Unwrap, target = n.kids[0]})
		act(&out, "change", "keep right", Op{kind = .Unwrap, target = n.kids[1]})
	case .Assign:
		for o in ([]string{"=", "+=", "-=", "*=", "/="}) { if o != n.text { act(&out, "change", fmt.tprintf("operator %s", o), Op{kind = .Set_Text, target = id, source = o}) } }
	case .Literal:
		if v, ok := strconv.parse_i64(n.text); ok {
			for d in ([]i64{v + 1, v - 1, v * 2, v / 2}) { if d != v { act(&out, "change", fmt.tprintf("%d", d), Op{kind = .Set_Text, target = id, source = fmt.tprintf("%d", d)}) } }
		} else if f, fok := strconv.parse_f64(n.text); fok {
			for d in ([]f64{f * 2, f / 2, f * 1.1, f * 0.9}) { s := fmt.tprintf("%.4g", d); act(&out, "change", s, Op{kind = .Set_Text, target = id, source = s}) }
		}
	case .Unary: act(&out, "change", "remove operator", Op{kind = .Unwrap, target = n.kids[0]})
	case .If:
		if get(db, n.kids[3]).kind == .Empty { act(&out, "change", "add else", Op{kind = .Replace, target = n.kids[3], source = "{}"}) }
	case .For_In:
		act(&out, "change", "toggle reverse", Op{kind = .Set_Flag, target = id, source = "reverse"})
		act(&out, "change", "toggle by reference", Op{kind = .Set_Flag, target = n.kids[2], source = "by_ref"})
	}

	// Add children
	shape := SHAPES[n.kind]
	if shape.has_rest {
		#partial switch shape.rest.cat {
		case .Stmt: act(&out, "add", "statement hole", Op{kind = .Insert, target = id, index = -1, source = "???"})
		case .Case: act(&out, "add", "case", Op{kind = .Insert, target = id, index = -1, source = "case ???:"})
		case .Expr: if n.kind != .Tuple && n.kind != .Index { act(&out, "add", shape.rest.name, Op{kind = .Insert, target = id, index = -1, source = "???"}) }
		case .Param:
			// Results are usually unnamed, and a list cannot mix the two styles.
			at, _, _ := position(db, id)
			bare := at == 1 && (len(n.kids) == 0 || get(db, n.kids[0]).name == "")
			act(&out, "add", "result" if at == 1 else "parameter", Op{kind = .Insert, target = id, index = -1, source = "???" if bare else fmt.tprintf("%s: ???", fresh_name(db, id, "p"))})
		case .Field: act(&out, "add", "field", Op{kind = .Insert, target = id, index = -1, source = fmt.tprintf("%s: ???", fresh_name(db, id, "field"))})
		case .Member: act(&out, "add", "member", Op{kind = .Insert, target = id, index = -1, source = fresh_name(db, id, "Member")})
		case .Type: act(&out, "add", "variant", Op{kind = .Insert, target = id, index = -1, source = "???"})
		case .Decl:
			act(&out, "add", "proc", Op{kind = .Insert, target = id, index = -1, source = fmt.tprintf("%s :: proc() {{\n}}", fresh_name(db, id, "new_proc"))})
			act(&out, "add", "struct", Op{kind = .Insert, target = id, index = -1, source = fmt.tprintf("%s :: struct {{\n}}", fresh_name(db, id, "New_Struct"))})
			act(&out, "add", "enum", Op{kind = .Insert, target = id, index = -1, source = fmt.tprintf("%s :: enum {{\n}}", fresh_name(db, id, "New_Enum"))})
			act(&out, "add", "constant", Op{kind = .Insert, target = id, index = -1, source = fmt.tprintf("%s :: ???", fresh_name(db, id, "NEW_CONST"))})
		}
	}

	if !has_slot { return out[:] }

	// Wrap
	if slot.cat == .Expr && n.kind != .Hole && n.kind != .Empty && n.kind != .Arg && n.kind != .Key_Value && !is_type_name(db, id) {
		for o in ([]string{"+", "-", "*", "/", "==", "<", ">", "&&", "||"}) {
			act(&out, "wrap", fmt.tprintf("… %s ???", o), Op{kind = .Wrap, target = id, source = fmt.tprintf("%s %s ???", SELF, o)})
		}
		act(&out, "wrap", "-…", Op{kind = .Wrap, target = id, source = "-" + SELF})
		act(&out, "wrap", "!…", Op{kind = .Wrap, target = id, source = "!" + SELF})
		act(&out, "wrap", "???(…)", Op{kind = .Wrap, target = id, source = "???(" + SELF + ")"})
		act(&out, "wrap", "…[???]", Op{kind = .Wrap, target = id, source = SELF + "[???]"})
		act(&out, "wrap", "… if ??? else ???", Op{kind = .Wrap, target = id, source = SELF + " if ??? else ???"})
		act(&out, "wrap", "#run …", Op{kind = .Wrap, target = id, source = "#run (" + SELF + ")"})
		list := make([dynamic]Id, context.temp_allocator)
		using_fields(db, type_target(db, type_of(db, id)), &list, 0)
		for f in list { act(&out, "wrap", fmt.tprintf("….%s", get(db, f).name), Op{kind = .Wrap, target = id, source = fmt.tprintf("%s.%s", SELF, get(db, f).name)}) }
	}
	if slot.cat == .Type && n.kind != .Hole && n.kind != .Empty {
		for w in ([]string{"^", "[]", "[dynamic]", "[???]"}) { act(&out, "wrap", fmt.tprintf("%s…", w), Op{kind = .Wrap, target = id, source = fmt.tprintf("%s%s", w, SELF)}) }
	}
	if slot.cat == .Stmt && n.kind != .Hole {
		act(&out, "wrap", "if ??? { … }", Op{kind = .Wrap, target = id, source = "if ??? { " + SELF + " }"})
		act(&out, "wrap", "for ??? { … }", Op{kind = .Wrap, target = id, source = "for ??? { " + SELF + " }"})
		act(&out, "wrap", "{ … }", Op{kind = .Wrap, target = id, source = "{ " + SELF + " }"})
		if n.kind == .If { act(&out, "change", "unwrap body", Op{kind = .Unwrap, target = n.kids[2]}) }
		if n.kind == .For || n.kind == .For_In { act(&out, "change", "unwrap body", Op{kind = .Unwrap, target = n.kids[1]}) }
	}

	// Lists: insert beside, reorder, delete
	if !fixed && slot.cat != .Note {
		if slot.cat == .Stmt { act(&out, "add", "statement after", Op{kind = .Insert_After, target = id, source = "???"}) }
		i, _, _ := position(db, id)
		lo := len(SHAPES[p.kind].fixed)
		if i > lo { act(&out, "move", "move up", Op{kind = .Move, target = id, dest = p.id, index = i - lo - 1}) }
		if i < len(p.kids) - 1 { act(&out, "move", "move down", Op{kind = .Move, target = id, dest = p.id, index = i - lo + 1}) }
	}
	if !(n.kind == .Hole && (fixed || must_keep(db, id))) && !(slot.cat == .Binding && must_keep(db, id)) && !(n.kind == .Empty) && !(fixed && slot.cat == .Params && len(n.kids) == 0) { act(&out, "delete", "delete", Op{kind = .Delete, target = id}) }

	if with_input {
		if shape.named && n.kind != .Note { act(&out, "rename", "rename…", Op{kind = .Rename, target = id}, true) }
		if at := layout_target(db, id); at != NONE {
			f := get(db, at).flags
			if .Stacked not_in f { act(&out, "layout", "one item per line", Op{kind = .Set_Flag, target = id, source = "stack"}) }
			if .Flat not_in f && !holds_comment(db, at) { act(&out, "layout", "on one line", Op{kind = .Set_Flag, target = id, source = "flatten"}) }
			if f & LAYOUT != {} { act(&out, "layout", "automatic", Op{kind = .Set_Flag, target = id, source = "auto_layout"}) }
		}
		if n.kind == .Const || n.kind == .Var || n.kind == .Field { act(&out, "note", "add note…", Op{kind = .Set_Note, target = id}, true) }
	}
	return out[:]
}

@(private = "file")
Snippet :: struct { label, source: string }
@(private = "file")
STATEMENTS := []Snippet{
	{"if", "if ??? {}"}, {"if else", "if ??? {} else {}"}, {"for each", "for ??? {}"}, {"for range", "for 0..<??? {}"},
	{"variable", "value := ???"}, {"assign", "??? = ???"}, {"call", "???()"}, {"return", "return"}, {"return value", "return ???"},
	{"switch", "switch ??? { case ???: }"}, {"defer", "defer ???"}, {"break", "break"}, {"continue", "continue"},
}

@(private = "file")
is_type_name :: proc(db: ^DB, id: Id) -> bool {
	n := get(db, id)
	if n.kind == .Ident { return is_builtin_type(n.text) }
	if n.kind == .Ref { d := get(db, n.ref); return d.kind == .Import || (d.kind == .Const && get(db, d.kids[1]).kind >= .Struct) }
	return n.kind >= .Struct || n.kind == .Proc
}

fresh_name :: proc(db: ^DB, id: Id, base: string) -> string {
	for i in 0 ..< 1000 {
		name := base if i == 0 else fmt.tprintf("%s_%d", base, i + 1)
		clash := false
		for k in get(db, id).kids { if get(db, k).name == name { clash = true } }
		if !clash { return name }
	}
	return base
}

same_type :: proc(db: ^DB, a, b: Ty) -> bool {
	if a.name != "" && b.name != "" {
		if a.name == b.name { return true }
		num :: proc(s: string) -> int { switch s { case "integer", "float": return 2; case "int", "uint", "i32", "i64", "u8", "u32", "f32", "f64", "u16", "i16", "u64", "i8": return 1 }; return 0 }
		return (num(a.name) == 2 && num(b.name) > 0) || (num(b.name) == 2 && num(a.name) > 0)
	}
	if a.node == NONE || b.node == NONE { return false }
	return type_label(db, a) == type_label(db, b)
}

// Names in scope that could go in this slot; those with the wanted type first.
@(private = "file")
fill_names :: proc(db: ^DB, id: Id, cat: Cat, out: ^[dynamic]Action) {
	n := get(db, id)
	list := make([dynamic]Id, context.temp_allocator)
	visible(db, id, &list)
	seen := make(map[string]bool, 64, context.temp_allocator)
	want := expected_type(db, id)
	current := flat_of(db, id)
	late := make([dynamic]Action, context.temp_allocator)
	if cat == .Type { for t in ([]string{"int", "f32", "bool", "string", "u8", "f64", "rune"}) { if t != current { append(out, Action{t, "fill", Op{kind = .Replace, target = id, source = t}, false}) } } }
	for d in list {
		dn := get(db, d)
		if dn.name in seen || dn.kind == .Import { continue }
		seen[dn.name] = true
		if dn.name == current { continue }
		value := get(db, kid(db, d, 1)).kind
		type_like := dn.kind == .Poly || (dn.kind == .Const && value >= .Struct)
		if type_like != (cat == .Type) { continue }
		source, label := dn.name, dn.name
		t := declared_type(db, d)
		if dn.kind == .Const && value == .Proc {
			p, _, _ := position(db, id)
			if get(db, n.parent).kind == .Call && p == 0 { append(out, Action{label, "fill", Op{kind = .Replace, target = id, source = source}, false}); continue }
			source = call_template(db, d)
			label = source
			r := get(db, get(db, dn.kids[1]).kids[1])
			if len(r.kids) != 1 { continue }
			t = declared_type(db, r.kids[0])
		}
		a := Action{label, "fill", Op{kind = .Replace, target = id, source = source}, false}
		if cat == .Type || same_type(db, t, want) { append(out, a) } else { append(&late, a) }
	}
	append(out, ..late[:])
}

@(private = "file")
fill_values :: proc(db: ^DB, id: Id, out: ^[dynamic]Action) {
	want := expected_type(db, id)
	target := get(db, type_target(db, want))
	put :: proc(out: ^[dynamic]Action, id: Id, s: string) { append(out, Action{s, "fill", Op{kind = .Replace, target = id, source = s}, false}) }
	if target.kind == .Enum { for m in target.kids[1:] { if get(db, m).kind == .Member { put(out, id, fmt.tprintf(".%s", get(db, m).name)) } } }
	if get(db, id).kind != .Hole { return }
	switch want.name {
	case "bool": put(out, id, "true"); put(out, id, "false"); put(out, id, "??? == ???"); put(out, id, "??? < ???"); put(out, id, "??? && ???")
	case "string": put(out, id, `""`)
	case: if target.kind != .Enum { put(out, id, "0"); put(out, id, "1"); put(out, id, "??? + ???"); put(out, id, "??? * ???") }
	}
	if want.name == "int" || want.name == "integer" { put(out, id, "len(???)") }
}

call_template :: proc(db: ^DB, decl: Id) -> string {
	pr := get(db, get(db, decl).kids[1])
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, get(db, decl).name)
	strings.write_byte(&b, '(')
	first := true
	for p in get(db, pr.kids[0]).kids {
		if get(db, get(db, p).kids[1]).kind != .Empty { break }
		if !first { strings.write_string(&b, ", ") }
		first = false
		strings.write_string(&b, "???")
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

@(private = "file")
fill_calls :: proc(db: ^DB, id: Id, kind: Op_Kind, out: ^[dynamic]Action) {
	list := make([dynamic]Id, context.temp_allocator)
	visible(db, id, &list)
	for d in list {
		dn := get(db, d)
		if dn.kind != .Const || get(db, dn.kids[1]).kind != .Proc { continue }
		s := call_template(db, d)
		append(out, Action{s, "fill", Op{kind = kind, target = id, source = s}, false})
	}
}
@(private = "file")
fill_assigns :: proc(db: ^DB, id: Id, kind: Op_Kind, out: ^[dynamic]Action) {
	list := make([dynamic]Id, context.temp_allocator)
	visible(db, id, &list)
	for d in list {
		dn := get(db, d)
		if dn.kind == .Var {
			s := fmt.tprintf("%s = ???", dn.name)
			append(out, Action{s, "fill", Op{kind = kind, target = id, source = s}, false})
		}
		if dn.kind == .Param || dn.kind == .Var {
			fields := make([dynamic]Id, context.temp_allocator)
			using_fields(db, type_target(db, declared_type(db, d)), &fields, 0)
			for f in fields {
				s := fmt.tprintf("%s.%s = ???", dn.name, get(db, f).name)
				append(out, Action{s, "fill", Op{kind = kind, target = id, source = s}, false})
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Problems the tree itself can see, without the compiler.

Severity :: enum { Hint, Hole, Error }
Problem :: struct {
	node:     Id,
	severity: Severity,
	message:  string,
	origin:   string, // "tree", "compiler", "#run", "runtime", "test"
}

problems :: proc(db: ^DB, allocator := context.temp_allocator) -> []Problem {
	out := make([dynamic]Problem, allocator)
	names := make(map[string]Id, 64, context.temp_allocator)
	states, frames := 0, 0
	for k in get(db, db.root).kids {
		n := get(db, k)
		if n.kind == .Comment || n.name == "" { continue }
		if other, dup := names[n.name]; dup { append(&out, Problem{k, .Error, fmt.aprintf("'%s' is declared twice (also #%d)", n.name, other, allocator = allocator), "tree"}) }
		names[n.name] = k
		if find_note(db, k, "state") != NONE { states += 1 }
		if find_note(db, k, "frame") != NONE { frames += 1 }
	}
	if states > 1 { append(&out, Problem{db.root, .Error, "only one struct can be @state", "tree"}) }
	if frames > 1 { append(&out, Problem{db.root, .Error, "only one procedure can be @frame", "tree"}) }
	order := make([dynamic]Id, 0, len(db.nodes), context.temp_allocator)
	collect(db, db.root, &order) // reading order, so "the first hole" is the first one on screen
	for id in order {
		n := get(db, id)
		#partial switch n.kind {
		case .Hole:
			slot, _, _ := slot_of(db, n.id)
			append(&out, Problem{n.id, .Hint if slot.cat == .Stmt else .Hole, fmt.aprintf("missing %s", slot.name, allocator = allocator), "tree"})
		case .Ident:
			if !is_builtin(n.text) { append(&out, Problem{n.id, .Error, fmt.aprintf("nothing is named '%s' here", n.text, allocator = allocator), "tree"}) }
		case .Ref:
			// Uses are bound by id, but Odin binds by name: catch the cases where those differ.
			t := get(db, n.ref)
			if t.kind != .Poly && lookup(db, n.id, t.name) != n.ref {
				append(&out, Problem{n.id, .Error, fmt.aprintf("'%s' means #%d, but another '%s' is closer", t.name, n.ref, t.name, allocator = allocator), "tree"})
			}
		}
	}
	return out[:]
}
