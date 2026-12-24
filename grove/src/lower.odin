package grove

// Tree to a compilable Odin package. The output is a build artifact, written to
// a cache directory and thrown away; nobody edits it.

import "core:fmt"
import "core:hash"
import "core:strings"

GFX_SOURCE     :: #load("../runtime/gfx/gfx.odin", string)
SUPPORT_SOURCE :: #load("../runtime/support.odin.txt", string)

Mark :: struct { line, from, to: int, node: Id }

Lowered :: struct {
	main:     string,
	module:   string, // glue: exports, state layout, tweak table
	marks:    []Mark,
	hash:     u64,
	playable: bool, // has a @frame procedure
}

// Declarations reachable from `roots`, in file order.
closure :: proc(db: ^DB, roots: []Id) -> []Id {
	want := make(map[Id]bool, 64, context.temp_allocator)
	visit :: proc(db: ^DB, want: ^map[Id]bool, id: Id) {
		list := make([dynamic]Id, context.temp_allocator)
		collect(db, id, &list)
		for n in list {
			r := get(db, n).ref
			if r == NONE { continue }
			d := decl_of(db, r)
			if d in want { continue }
			want[d] = true
			visit(db, want, d)
		}
	}
	for r in roots { visit(db, &want, r) }
	out := make([dynamic]Id, context.temp_allocator)
	for k in get(db, db.root).kids { if want[k] { append(&out, k) } }
	return out[:]
}

@(private = "file")
print_decls :: proc(v: ^View, decls: []Id) {
	for k in decls {
		if get(v.db, k).kind == .Comment { continue }
		append(&v.rows, Row{first = len(v.pieces), node = k})
		v.col = 0
		print_stmt(v, k)
	}
}

HEADER :: "package main\n"

// Uses #run results already in `baked`.
lower_program :: proc(db: ^DB, baked: map[Id]string) -> Lowered {
	v := view_make(db, true, context.temp_allocator)
	v.baked = baked
	v.tweaks = true
	print_decls(&v, get(db, db.root).kids)
	out: Lowered
	out.main = strings.concatenate({HEADER, view_text(&v, context.temp_allocator)})
	out.marks = marks_of(&v)
	out.module, out.playable = lower_module(db)
	seed := hash.fnv64a(transmute([]u8)out.main)
	seed = hash.fnv64a(transmute([]u8)out.module, seed)
	seed = hash.fnv64a(transmute([]u8)string(GFX_SOURCE), seed)
	out.hash = hash.fnv64a(transmute([]u8)string(SUPPORT_SOURCE), seed)
	return out
}

marks_of :: proc(v: ^View) -> []Mark {
	out := make([]Mark, len(v.pieces))
	for p, i in v.pieces { out[i] = Mark{p.line + 2, p.col + 1, p.col + 1 + strings.rune_count(p.text), p.node} } // +1 for HEADER, +1 because lines count from 1
	return out
}
node_at_mark :: proc(marks: []Mark, line, col: int) -> Id {
	best := NONE
	for m in marks {
		if m.line != line { continue }
		if col >= m.from && col < m.to { return m.node }
		if m.from <= col || best == NONE { best = m.node }
	}
	return best
}

// Does the state survive a move to another process? Only if it has no pointers.
@(private = "file")
is_plain :: proc(db: ^DB, type: Id, depth := 0) -> bool {
	if depth > 32 { return false }
	n := get(db, type)
	#partial switch n.kind {
	case .Ident: return n.text != "string" && n.text != "cstring" && n.text != "rawptr" && n.text != "any" && n.text != "typeid"
	case .Selector: return true // gfx value types
	case .Ref: return is_plain(db, get(db, n.ref).kids[1], depth + 1) if get(db, n.ref).kind == .Const else false
	case .Array: return is_plain(db, n.kids[1], depth + 1)
	case .Distinct: return is_plain(db, n.kids[0], depth + 1)
	case .Enum, .Bit_Set: return true
	case .Struct: for f in n.kids { if get(db, f).kind == .Field && !is_plain(db, get(db, f).kids[0], depth + 1) { return false } }; return true
	case .Union: for t in n.kids { if !is_plain(db, t, depth + 1) { return false } }; return true
	}
	return false
}

// A fingerprint of a type's memory meaning, built from node ids so that a pure
// rename leaves it unchanged.
@(private = "file")
type_sig :: proc(db: ^DB, type: Id, b: ^strings.Builder, depth := 0) {
	if depth > 32 { return }
	n := get(db, type)
	#partial switch n.kind {
	case .Ref:
		d := get(db, n.ref)
		value := get(db, kid(db, n.ref, 1))
		#partial switch value.kind {
		case .Struct:
			fmt.sbprintf(b, "s%d(", n.ref)
			if depth < 6 { for f in value.kids { if get(db, f).kind == .Field { fmt.sbprintf(b, "%d:", f); type_sig(db, get(db, f).kids[0], b, depth + 1); strings.write_byte(b, ',') } } }
			strings.write_byte(b, ')')
		case .Enum: fmt.sbprintf(b, "e%d(", n.ref); type_sig(db, value.kids[0], b, depth + 1); strings.write_byte(b, ')')
		case .Union: fmt.sbprintf(b, "u%d(", n.ref); for t in value.kids { type_sig(db, t, b, depth + 1); strings.write_byte(b, ',') }; strings.write_byte(b, ')')
		case: if d.kind == .Const { type_sig(db, value.id, b, depth + 1) } else { fmt.sbprintf(b, "?%d", n.ref) }
		}
	case .Struct: fmt.sbprintf(b, "a%d", n.id); for f in n.kids { if get(db, f).kind == .Field { type_sig(db, get(db, f).kids[0], b, depth + 1) } }
	case:
		fmt.sbprintf(b, "%d[%s", u8(n.kind), n.text)
		for k in n.kids { if get(db, k).kind == .Literal || !fits(get(db, k).kind, .Type) { strings.write_string(b, flat_of(db, k)) } else { type_sig(db, k, b, depth + 1) }; strings.write_byte(b, ';') }
		strings.write_byte(b, ']')
	}
}

@(private = "file")
lower_module :: proc(db: ^DB) -> (src: string, playable: bool) {
	b := strings.builder_make()
	state, init, frame := NONE, NONE, NONE
	has_frame_call :: proc(db: ^DB, id: Id) -> bool { return get(db, get(db, id).kids[1]).kind == .Proc }
	for k in get(db, db.root).kids {
		if find_note(db, k, "state") != NONE { state = k }
		if find_note(db, k, "init") != NONE && has_frame_call(db, k) { init = k }
		if find_note(db, k, "frame") != NONE && has_frame_call(db, k) { frame = k }
	}
	playable = frame != NONE
	fmt.sbprint(&b, "package main\nimport gfx__ \"gfx\"\n")
	S := get(db, state).name if state != NONE else "struct{}"
	fmt.sbprintf(&b, "@(private=\"file\") State__ :: %s\n", S)

	args :: proc(db: ^DB, id: Id) -> string { return "cast(^State__)state" if len(get(db, get(db, get(db, id).kids[1]).kids[0]).kids) > 0 else "" }
	fmt.sbprint(&b, "@(private=\"file\") init__ :: proc(state: rawptr) {\n")
	if state != NONE {
		strukt := struct_of_type(db, get(db, state).kids[1])
		if strukt != NONE && has_defaults(db, get(db, state).kids[1]) {
			fmt.sbprintf(&b, "\t(cast(^State__)state)^ = %s\n", defaults_literal(db, state, strukt))
		}
	}
	if init != NONE { fmt.sbprintf(&b, "\t%s(%s)\n", get(db, init).name, args(db, init)) }
	fmt.sbprint(&b, "}\n@(private=\"file\") frame__ :: proc(state: rawptr) {\n")
	if frame != NONE { fmt.sbprintf(&b, "\t%s(%s)\n", get(db, frame).name, args(db, frame)) }
	fmt.sbprint(&b, "}\n")

	// State layout: one entry per field of every struct the state contains.
	fmt.sbprint(&b, "@(private=\"file\") layout__ := []gfx__.Layout{\n")
	done := make(map[Id]bool, 16, context.temp_allocator)
	queue := make([dynamic]Id, context.temp_allocator)
	if state != NONE { append(&queue, state); done[state] = true }
	for i := 0; i < len(queue); i += 1 {
		d := queue[i]
		strukt := get(db, d).kids[1]
		for f in get(db, strukt).kids {
			fn := get(db, f)
			if fn.kind != .Field { continue }
			elem, count := NONE, "1"
			type := get(db, fn.kids[0])
			owner :: proc(db: ^DB, t: ^Node) -> Id { return t.ref if t.kind == .Ref && get(db, t.ref).kind == .Const && get(db, get(db, t.ref).kids[1]).kind == .Struct else NONE }
			if o := owner(db, type); o != NONE { elem = o } else if type.kind == .Array && type.flags == {} {
				if e := owner(db, get(db, type.kids[1])); e != NONE { elem = e; count = fmt.tprintf("len(%s{{}}.%s)", get(db, d).name, fn.name) }
			}
			sig := strings.builder_make(context.temp_allocator)
			type_sig(db, fn.kids[0], &sig)
			fmt.sbprintf(&b, "\t{{%d, %d, u32(offset_of(%s, %s)), size_of(type_of(%s{{}}.%s)), u32(%s), %d, 0x%x}},\n",
				d, f, get(db, d).name, fn.name, get(db, d).name, fn.name, count, elem, hash.fnv64a(sig.buf[:]))
			if elem != NONE && !done[elem] { done[elem] = true; append(&queue, elem) }
		}
	}
	fmt.sbprint(&b, "}\n@(private=\"file\") tweaks__ := []gfx__.Tweak{\n")
	for k in get(db, db.root).kids {
		if find_note(db, k, "tweak") != NONE && get(db, k).kind == .Const { fmt.sbprintf(&b, "\t{{%d, any{{&%s, typeid_of(type_of(%s))}}}},\n", k, get(db, k).name, get(db, k).name) }
	}
	plain := state == NONE || is_plain(db, get(db, state).kids[1])
	fmt.sbprintf(&b, "}}\n@(private=\"file\") module__ := gfx__.Module{{gfx__.VERSION, size_of(State__), align_of(State__), %d, %v, init__, frame__, dump__, bind__, poke__, nil, nil}}\n", state, plain)
	fmt.sbprint(&b, `@(private="file") bind__ :: proc(f: ^gfx__.Frame) { gfx__.frame = f }
@(private="file") dump__ :: proc(state: rawptr, buf: []u8) -> int { return dump_value__(buf, (cast(^State__)state)^) }
@(private="file") poke__ :: proc(id: u32, value: f64) { gfx__.set_tweak(tweaks__, id, value) }
@(export) grove_module :: proc "c" () -> ^gfx__.Module { module__.layout = layout__; module__.tweaks = tweaks__; return &module__ }
`)
	return strings.to_string(b), playable
}

@(private = "file")
defaults_literal :: proc(db: ^DB, decl, strukt: Id) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s{{", get(db, decl).name)
	for f in get(db, strukt).kids {
		fn := get(db, f)
		if fn.kind != .Field { continue }
		w := view_make(db, true, context.temp_allocator)
		if get(db, fn.kids[1]).kind != .Empty { print_expr(&w, fn.kids[1], 0) } else if has_defaults(db, fn.kids[0]) { print_defaults(&w, fn.kids[0], nil) } else { continue }
		fmt.sbprintf(&b, "%s = %s, ", fn.name, strings.trim_space(view_text(&w, context.temp_allocator)))
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

// A program that evaluates expressions and prints each value as an Odin literal
// (`#run`, eval), or runs one @test procedure chosen by its first argument.
lower_probe :: proc(db: ^DB, exprs: []Id, tests: []Id, baked: map[Id]string) -> Lowered {
	roots := make([dynamic]Id, context.temp_allocator)
	append(&roots, ..exprs)
	v := view_make(db, true, context.temp_allocator)
	v.baked = baked
	decls := closure(db, roots[:])
	if len(tests) > 0 {
		all := make([dynamic]Id, context.temp_allocator)
		append(&all, ..tests)
		reach := closure(db, tests)
		wanted := make(map[Id]bool, 64, context.temp_allocator)
		for d in reach { wanted[d] = true }
		for d in tests { wanted[d] = true }
		clear(&all)
		for k in get(db, db.root).kids { if wanted[k] { append(&all, k) } }
		decls = all[:]
	}
	print_decls(&v, decls)
	append(&v.rows, Row{first = len(v.pieces)})
	v.col = 0
	emit :: proc(v: ^View, s: string) { append(&v.pieces, Piece{s, .Punct, NONE, len(v.rows) - 1, v.col}); v.rows[len(v.rows) - 1].count += 1; v.col += strings.rune_count(s) }
	emit(&v, "main :: proc() {")
	if len(tests) > 0 {
		append(&v.rows, Row{first = len(v.pieces)}); v.col = 0
		emit(&v, "switch probe_index__() {")
		for t, i in tests {
			append(&v.rows, Row{first = len(v.pieces)}); v.col = 0
			emit(&v, fmt.tprintf("case %d: %s()", i, get(db, t).name))
		}
		emit(&v, "}")
	}
	for e in exprs {
		append(&v.rows, Row{first = len(v.pieces)})
		v.col = 0
		emit(&v, fmt.tprintf("probe__(%d, ", e))
		value := e
		if n := get(db, e); n.kind == .Run { value = n.kids[0] }
		print_expr(&v, value, 0)
		emit(&v, ")")
	}
	append(&v.rows, Row{first = len(v.pieces)}); v.col = 0
	emit(&v, "}")
	out: Lowered
	out.main = strings.concatenate({HEADER, view_text(&v, context.temp_allocator)})
	out.marks = marks_of(&v)
	out.hash = hash.fnv64a(transmute([]u8)out.main, 0x9e3779b97f4a7c15)
	out.hash = hash.fnv64a(transmute([]u8)string(SUPPORT_SOURCE), out.hash)
	return out
}
