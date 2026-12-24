package grove

// Tree to text. One walker serves two projections:
//   display  what people and agents read, including holes, notes and #run
//   lower    Odin for the compiler, with the Jai features rewritten away
// Every piece of output remembers the node it came from. That is what lets the
// editor hit-test code, and what maps compiler errors back onto the tree.

import "core:strings"

Class :: enum u8 { Punct, Keyword, Name, Use, Type, Proc, Number, String, Comment, Note, Hole, Unknown, Field, Package, Ghost }

Piece :: struct {
	text:  string,
	class: Class,
	node:  Id,
	line:  int,
	col:   int, // in runes
}
Row :: struct {
	first:  int, // piece index
	count:  int,
	indent: int,
	node:   Id, // the statement, declaration or field that starts here
	width:  int,
}
// The same tree in different clothes. Only .Odin is ever parsed or compiled;
// the others exist for the reader.
Style :: enum { Odin, Bare, C, Nodes }

View :: struct {
	db:      ^DB,
	lower:   bool,
	flat:    bool,
	plain:   bool, // ignore layout stored in the tree
	style:   Style,
	hints:   bool, // write the wanted type next to each hole
	baked:   map[Id]string, // #run results: node -> Odin literal
	running: Id, // evaluating this #run: print its expression, not its result
	tweaks:  bool, // lower @tweak constants to variables
	pieces:  [dynamic]Piece,
	rows:    [dynamic]Row,
	extents: map[Id][2]int, // node -> [first, last) pieces
	indent:  int,
	col:     int,
	owner:   Id,
}

WRAP :: 96

view_make :: proc(db: ^DB, lower := false, allocator := context.allocator) -> View {
	v := View{db = db, lower = lower}
	v.pieces.allocator = allocator
	v.rows.allocator = allocator
	v.extents.allocator = allocator
	new_row(&v, NONE)
	return v
}
view_destroy :: proc(v: ^View) {
	delete(v.pieces); delete(v.rows); delete(v.extents)
	v^ = {}
}

@(private = "file")
new_row :: proc(v: ^View, node: Id) {
	if n := len(v.rows); n > 0 && v.rows[n - 1].count == 0 && v.rows[n - 1].node == NONE {
		v.rows[n - 1].node = node
		v.rows[n - 1].indent = v.indent
	} else {
		append(&v.rows, Row{first = len(v.pieces), indent = v.indent, node = node})
	}
	v.col = v.indent * 4
}
@(private = "file")
put :: proc(v: ^View, text: string, class: Class, node: Id) {
	if text == "" { return }
	w := strings.rune_count(text)
	append(&v.pieces, Piece{text, class, node, len(v.rows) - 1, v.col})
	row := &v.rows[len(v.rows) - 1]
	row.count += 1
	v.col += w
	row.width = v.col
}
@(private = "file")
br :: proc(v: ^View, node: Id) { if v.flat { put(v, " ", .Punct, node) } else { new_row(v, node) } }

view_text :: proc(v: ^View, allocator := context.allocator, tabs := true) -> string {
	b := strings.builder_make(allocator)
	for r in v.rows {
		if r.count > 0 { for _ in 0 ..< r.indent { strings.write_string(&b, "    ") } }
		for p in v.pieces[r.first:r.first + r.count] { strings.write_string(&b, p.text) }
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

source_of :: proc(db: ^DB, id: Id, allocator := context.temp_allocator) -> string {
	v := view_make(db, false, context.temp_allocator)
	print_node(&v, id)
	return strings.trim_right_space(view_text(&v, allocator))
}
// One line, whatever the size. Used for labels and width estimates.
flat_of :: proc(db: ^DB, id: Id) -> string {
	v := view_make(db, false, context.temp_allocator)
	v.flat = true
	print_node(&v, id)
	return strings.trim_space(view_text(&v, context.temp_allocator))
}

@(private = "file")
width_of :: proc(v: ^View, ids: []Id) -> int {
	t := view_make(v.db, v.lower, context.temp_allocator)
	t.flat = true
	t.baked = v.baked
	for id in ids { print_node(&t, id); if t.col > 400 { return 400 } }
	return t.col
}

@(private = "file")
stacked :: proc(v: ^View, id: Id) -> bool { return .Stacked in get(v.db, id).flags && !v.flat && !v.lower && !v.plain }
@(private = "file")
flattened :: proc(v: ^View, id: Id) -> bool { return .Flat in get(v.db, id).flags && !v.lower && !v.plain && !holds_comment(v.db, id) }

// Braces, or in the bare style only the indentation. `flat` is restored by close.
@(private = "file")
open_body :: proc(v: ^View, id: Id) -> (was_flat: bool) {
	was_flat = v.flat
	if flattened(v, id) { v.flat = true }
	if v.style != .Bare || v.flat { put(v, "{", .Punct, id) }
	return
}
@(private = "file")
close_body :: proc(v: ^View, id: Id, was_flat: bool) {
	if v.style != .Bare || v.flat { br(v, NONE); put(v, "}", .Punct, id) }
	v.flat = was_flat
}
@(private = "file")
c_paren :: proc(v: ^View, id: Id, s: string) { if v.style == .C { put(v, s, .Punct, id) } }
@(private = "file")
hole :: proc(v: ^View, id: Id) {
	put(v, "???", .Hole, id)
	if v.hints {
		if t := type_label(v.db, expected_type(v.db, id)); t != "" { put(v, strings.concatenate({" ", t}, v.pieces.allocator), .Ghost, id) }
	}
}
@(private = "file")
wants_semicolon :: proc(db: ^DB, id: Id) -> bool {
	n := get(db, id)
	#partial switch n.kind {
	case .Comment, .Import, .Hole, .Block, .If, .When, .For, .For_C, .For_In, .Switch, .Type_Switch, .Defer: return false
	case .Const: return get(db, n.kids[1]).kind != .Proc
	}
	return true
}

// ---------------------------------------------------------------------------

BUILTIN_TYPES := []string{
	"int", "uint", "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32", "u64", "u128", "f16", "f32", "f64",
	"bool", "b8", "b16", "b32", "b64", "string", "cstring", "rune", "byte", "rawptr", "uintptr", "any", "typeid",
	"quaternion128", "complex64",
}
BUILTIN_VALUES := []string{
	"true", "false", "nil", "context", "len", "cap", "size_of", "align_of", "offset_of", "type_of", "typeid_of", "append",
	"make", "new", "free", "delete", "min", "max", "abs", "clamp", "clear", "copy", "resize", "reserve", "pop", "assert",
	"panic", "unimplemented", "unreachable", "swizzle", "raw_data", "expect_value", "unordered_remove", "ordered_remove",
	"inject_at", "soa_zip", "soa_unzip", "card", "delete_key", "append_soa", "pop_safe", "ODIN_OS", "ODIN_ARCH", "ODIN_DEBUG", "_", "?", "!",
}
is_builtin_type :: proc(s: string) -> bool { for b in BUILTIN_TYPES { if b == s { return true } }; return false }
is_builtin :: proc(s: string) -> bool {
	if is_builtin_type(s) { return true }
	for b in BUILTIN_VALUES { if b == s { return true } }
	return false
}

@(private = "file")
name_class :: proc(db: ^DB, target: Id) -> Class {
	n := get(db, target)
	#partial switch n.kind {
	case .Import: return .Package
	case .Field, .Member: return .Field
	case .Poly:   return .Type
	case .Const:
		#partial switch get(db, kid(db, target, 1)).kind {
		case .Proc: return .Proc
		case .Struct ..= .Poly: return .Type
		}
	}
	return .Use
}

@(private = "file")
is_odin_attribute :: proc(name: string) -> bool {
	switch name {
	case "private", "export", "require_results", "rodata", "static", "thread_local", "cold", "deprecated", "link_name", "optimization_mode", "disabled", "require":
		return true
	}
	return false
}

@(private = "file")
print_notes :: proc(v: ^View, id: Id) {
	for note in get(v.db, id).notes {
		n := get(v.db, note)
		start := len(v.pieces)
		if v.lower {
			if !is_odin_attribute(n.name) { continue }
			put(v, "@(", .Note, note)
			put(v, n.name, .Note, note)
			if len(n.kids) > 0 { put(v, "=", .Note, note); print_expr(v, n.kids[0], 0) }
			put(v, ")", .Note, note)
		} else {
			put(v, "@", .Note, note)
			put(v, n.name, .Note, note)
			if len(n.kids) > 0 {
				put(v, "(", .Punct, note)
				print_list(v, n.kids)
				put(v, ")", .Punct, note)
			}
		}
		v.extents[note] = {start, len(v.pieces)}
		br(v, id)
	}
}

@(private = "file")
print_list :: proc(v: ^View, ids: []Id, sep := ", ") {
	for k, i in ids {
		if i > 0 { put(v, sep, .Punct, get(v.db, k).parent) }
		print_expr(v, k, 0)
	}
}

// A parenthesised or braced list that breaks one-per-line when it gets long.
@(private = "file")
print_wrapped :: proc(v: ^View, owner: Id, ids: []Id, open, close: string) {
	put(v, open, .Punct, owner)
	tall := stacked(v, owner) && len(ids) > 0
	if !tall && (v.flat || flattened(v, owner) || len(ids) < 2 || v.col + width_of(v, ids) + 2 * len(ids) <= WRAP) {
		print_list(v, ids)
	} else {
		v.indent += 1
		for k in ids {
			br(v, k)
			print_expr(v, k, 0)
			put(v, ",", .Punct, owner)
		}
		v.indent -= 1
		br(v, NONE)
	}
	put(v, close, .Punct, owner)
}

print_node :: proc(v: ^View, id: Id) {
	n := get(v.db, id)
	#partial switch n.kind {
	case .Module: print_module(v)
	case .Block ..= .Using, .Const, .Var, .Destructure, .Comment, .Import: print_stmt(v, id)
	case .Param, .Params: print_params(v, id)
	case .Field, .Member: print_field(v, id)
	case .Note:
		put(v, "@", .Note, id); put(v, n.name, .Note, id)
		if len(n.kids) > 0 { put(v, "(", .Punct, id); print_list(v, n.kids); put(v, ")", .Punct, id) }
	case: print_expr(v, id, 0)
	}
}

print_module :: proc(v: ^View) {
	prev: Kind
	for k in get(v.db, v.db.root).kids {
		kind := get(v.db, k).kind
		if len(v.pieces) > 0 {
			if !(prev == .Import && kind == .Import) && prev != .Comment { append(&v.rows, Row{first = len(v.pieces)}) }
			append(&v.rows, Row{first = len(v.pieces), node = k})
			v.col = 0
		} else { new_row(v, k) }
		print_stmt(v, k)
		if v.style == .C && wants_semicolon(v.db, k) { put(v, ";", .Punct, k) }
		prev = kind
	}
}

print_block :: proc(v: ^View, id: Id) {
	start := len(v.pieces)
	n := get(v.db, id)
	if len(n.kids) == 0 { put(v, "{", .Punct, id); put(v, "}", .Punct, id); v.extents[id] = {start, len(v.pieces)}; return }
	was := open_body(v, id)
	print_body(v, n.kids)
	close_body(v, id, was)
	v.extents[id] = {start, len(v.pieces)}
}
@(private = "file")
print_body :: proc(v: ^View, stmts: []Id) {
	v.indent += 1
	for s, i in stmts {
		if v.flat && i > 0 { put(v, ";", .Punct, NONE) }
		br(v, s)
		print_stmt(v, s)
		if v.style == .C && !v.flat && wants_semicolon(v.db, s) { put(v, ";", .Punct, s) }
	}
	v.indent -= 1
}

@(private = "file")
simple :: proc(v: ^View, id: Id) { print_stmt(v, id) }

print_stmt :: proc(v: ^View, id: Id) {
	db := v.db
	n := get(db, id)
	start := len(v.pieces)
	defer v.extents[id] = {start, len(v.pieces)}
	k := n.kids
	#partial switch n.kind {
	case .Hole:
		// A missing statement does nothing, so the program still runs around it.
		if !v.lower { hole(v, id) }
	case .Comment:
		if !v.lower { put(v, "//" if n.text == "" else "// ", .Comment, id); put(v, n.text, .Comment, id) }
	case .Import:
		put(v, "import ", .Keyword, id)
		if v.lower || n.name != import_name(n.text) { put(v, n.name, .Package, id); put(v, " ", .Punct, id) }
		put(v, strings.concatenate({"\"", n.text, "\""}, v.pieces.allocator), .String, id)
	case .Const:
		print_notes(v, id)
		if v.lower && lower_const(v, id) { return }
		if v.style == .C { c_const(v, id); return }
		put(v, n.name, name_class(db, id) if name_class(db, id) != .Use else .Name, id)
		put(v, " :", .Punct, id)
		if get(db, k[0]).kind != .Empty { put(v, " ", .Punct, id); print_expr(v, k[0], 0); put(v, " ", .Punct, id) }
		put(v, ": ", .Punct, id)
		print_expr(v, k[1], 0)
	case .Var:
		print_notes(v, id)
		typed := get(db, k[0]).kind != .Empty
		if v.style == .C { c_named(v, id, n.name, .Name, k[0], k[1]); return }
		put(v, n.name, .Name, id)
		if typed { put(v, ": ", .Punct, id); print_expr(v, k[0], 0) }
		if get(db, k[1]).kind != .Empty {
			put(v, " = " if typed else " := ", .Punct, id)
			print_expr(v, k[1], 0)
		} else if v.lower && typed {
			if has_defaults(db, k[0]) { put(v, " = ", .Punct, id); print_defaults(v, k[0], nil) }
		}
	case .Destructure:
		for b, i in k[1:] {
			if i > 0 { put(v, ", ", .Punct, id) }
			print_binding(v, b)
		}
		put(v, " := ", .Punct, id)
		print_expr(v, k[0], 0)
	case .Assign:
		print_expr(v, k[0], 0)
		put(v, " ", .Punct, id); put(v, n.text, .Punct, id); put(v, " ", .Punct, id)
		print_expr(v, k[1], 0)
	case .Block:
		print_block(v, id)
	case .If, .When:
		put(v, "if " if n.kind == .If else "when ", .Keyword, id)
		o := 1 if n.kind == .If else 0
		c_paren(v, id, "(")
		if n.kind == .If && get(db, k[0]).kind != .Empty { simple(v, k[0]); put(v, "; ", .Punct, id) }
		print_expr(v, k[o], 0)
		c_paren(v, id, ")")
		put(v, " ", .Punct, id)
		print_block(v, k[o + 1])
		if e := get(db, k[o + 2]); e.kind != .Empty {
			if v.style == .Bare && !v.flat && !flattened(v, k[o + 1]) { new_row(v, NONE); put(v, "else ", .Keyword, id) } else { put(v, " else ", .Keyword, id) }
			print_stmt(v, k[o + 2])
		}
	case .For:
		bare := get(db, k[0]).kind == .Empty
		put(v, "for " if v.style != .C else "for (;;) " if bare else "while (", .Keyword, id)
		if !bare { print_expr(v, k[0], 0); c_paren(v, id, ")"); put(v, " ", .Punct, id) }
		print_block(v, k[1])
	case .For_C:
		put(v, "for ", .Keyword, id)
		c_paren(v, id, "(")
		if get(db, k[0]).kind != .Empty { simple(v, k[0]) }
		put(v, "; ", .Punct, id)
		if get(db, k[1]).kind != .Empty { print_expr(v, k[1], 0) }
		put(v, "; ", .Punct, id)
		if get(db, k[2]).kind != .Empty { simple(v, k[2]); if v.style != .C { put(v, " ", .Punct, id) } }
		c_paren(v, id, ") ")
		print_block(v, k[3])
	case .For_In:
		if .Reverse in n.flags { put(v, "#reverse ", .Keyword, id) }
		put(v, "for ", .Keyword, id)
		c_paren(v, id, "(")
		if .Implicit in n.flags && !v.lower && v.style != .C {
			if .By_Ref in get(db, k[2]).flags { put(v, "&", .Punct, id) }
		} else {
			print_binding(v, k[2])
			if get(db, k[3]).kind != .Empty { put(v, ", ", .Punct, id); print_binding(v, k[3]) }
			put(v, " in " if v.style != .C else " : ", .Keyword, id)
		}
		print_expr(v, k[0], 0)
		c_paren(v, id, ")")
		put(v, " ", .Punct, id)
		print_block(v, k[1])
	case .Switch, .Type_Switch:
		if .Partial in n.flags { put(v, "#partial ", .Keyword, id) }
		put(v, "switch ", .Keyword, id)
		c_paren(v, id, "(")
		if n.kind == .Type_Switch {
			print_binding(v, k[0]); put(v, " in ", .Keyword, id); print_expr(v, k[1], 0); put(v, " ", .Punct, id)
		} else {
			if get(db, k[0]).kind != .Empty { simple(v, k[0]); put(v, "; ", .Punct, id) }
			if get(db, k[1]).kind != .Empty { print_expr(v, k[1], 0); if v.style != .C { put(v, " ", .Punct, id) } }
		}
		c_paren(v, id, ") ")
		was := open_body(v, id)
		for c, i in k[2:] {
			if v.flat && i > 0 { put(v, ";", .Punct, id) }
			br(v, c)
			cs := len(v.pieces)
			cn := get(db, c)
			put(v, "case", .Keyword, c)
			if len(cn.kids) > 1 { put(v, " ", .Punct, c); print_list(v, cn.kids[1:]) }
			put(v, ":", .Punct, c)
			if len(cn.kids) > 0 {
				bs := len(v.pieces)
				print_body(v, get(db, cn.kids[0]).kids)
				v.extents[cn.kids[0]] = {bs, len(v.pieces)}
			}
			v.extents[c] = {cs, len(v.pieces)}
		}
		close_body(v, id, was)
	case .Return:
		put(v, "return", .Keyword, id)
		if len(k) > 0 { put(v, " ", .Punct, id); print_list(v, k) }
	case .Break, .Continue:
		put(v, "break" if n.kind == .Break else "continue", .Keyword, id)
		if n.text != "" { put(v, " ", .Punct, id); put(v, n.text, .Use, id) }
	case .Fallthrough: put(v, "fallthrough", .Keyword, id)
	case .Defer: put(v, "defer ", .Keyword, id); print_stmt(v, k[0])
	case .Using: put(v, "using ", .Keyword, id); print_expr(v, k[0], 0)
	case: print_expr(v, id, 0)
	}
}
@(private = "file")
print_binding :: proc(v: ^View, id: Id) {
	n := get(v.db, id)
	start := len(v.pieces)
	if n.kind == .Hole { hole(v, id) } else {
		if .By_Ref in n.flags { put(v, "&", .Punct, id) }
		put(v, n.name, .Name, id)
	}
	v.extents[id] = {start, len(v.pieces)}
}

@(private = "file")
print_params :: proc(v: ^View, id: Id) {
	db := v.db
	n := get(db, id)
	start := len(v.pieces)
	defer v.extents[id] = {start, len(v.pieces)}
	if n.kind == .Hole { hole(v, id); return }
	if n.kind == .Param {
		if .Using in n.flags { put(v, "using ", .Keyword, id) }
		if v.style == .C { c_named(v, id, n.name, .Name, n.kids[0], n.kids[1]); return }
		if .Poly in n.flags { put(v, "$", .Punct, id) }
		put(v, n.name, .Name, id)
		typed, valued := get(db, n.kids[0]).kind != .Empty, get(db, n.kids[1]).kind != .Empty
		if typed { if n.name != "" { put(v, ": ", .Punct, id) }; print_expr(v, n.kids[0], 0) }
		if valued { put(v, " = " if typed else " := ", .Punct, id); print_expr(v, n.kids[1], 0) }
		return
	}
	if stacked(v, id) && len(n.kids) > 0 {
		v.indent += 1
		for k in n.kids { br(v, k); print_params(v, k); put(v, ",", .Punct, id) }
		v.indent -= 1
		br(v, NONE)
		return
	}
	for k, i in n.kids {
		if i > 0 { put(v, ", ", .Punct, id) }
		print_params(v, k)
	}
}

// C puts the type first. The tree does not care which comes first.
@(private = "file")
c_named :: proc(v: ^View, id: Id, name: string, class: Class, type, value: Id) {
	if get(v.db, type).kind != .Empty { print_expr(v, type, 0) } else { put(v, "auto", .Keyword, id) }
	if name != "" { put(v, " ", .Punct, id); put(v, name, class, id) }
	if get(v.db, value).kind != .Empty { put(v, " = ", .Punct, id); print_expr(v, value, 0) }
}
@(private = "file")
c_const :: proc(v: ^View, id: Id) {
	db := v.db
	n := get(db, id)
	value := get(db, n.kids[1])
	#partial switch value.kind {
	case .Proc:
		results := get(db, value.kids[1])
		start := len(v.pieces)
		if len(results.kids) == 0 { put(v, "void", .Type, id) } else if len(results.kids) == 1 { print_params(v, results.id) } else { put(v, "(", .Punct, id); print_params(v, results.id); put(v, ")", .Punct, id) }
		put(v, " ", .Punct, id)
		put(v, n.name, .Proc, id)
		put(v, "(", .Punct, value.id); print_params(v, value.kids[0]); put(v, ")", .Punct, value.id)
		if get(db, value.kids[2]).kind == .Block { put(v, " ", .Punct, value.id); print_block(v, value.kids[2]) }
		v.extents[value.id] = {start, len(v.pieces)}
	case .Struct, .Enum:
		start := len(v.pieces)
		put(v, "struct " if value.kind == .Struct else "enum ", .Keyword, value.id)
		put(v, n.name, .Type, id)
		if value.kind == .Enum && get(db, value.kids[0]).kind != .Empty { put(v, " : ", .Punct, id); print_expr(v, value.kids[0], 0) }
		put(v, " ", .Punct, id)
		print_items(v, value.id, value.kids if value.kind == .Struct else value.kids[1:])
		v.extents[value.id] = {start, len(v.pieces)}
	case:
		put(v, "const ", .Keyword, id)
		c_named(v, id, n.name, .Name, n.kids[0], n.kids[1])
	}
}
@(private = "file")
print_items :: proc(v: ^View, id: Id, items: []Id) {
	if len(items) == 0 { put(v, "{", .Punct, id); put(v, "}", .Punct, id); return }
	was := open_body(v, id)
	v.indent += 1
	for f in items { br(v, f); print_field(v, f) }
	v.indent -= 1
	close_body(v, id, was)
}

@(private = "file")
print_field :: proc(v: ^View, id: Id) {
	db := v.db
	n := get(db, id)
	start := len(v.pieces)
	defer v.extents[id] = {start, len(v.pieces)}
	#partial switch n.kind {
	case .Hole:    if !v.lower { hole(v, id) }; return
	case .Comment: print_stmt(v, id); return
	}
	print_notes(v, id)
	if .Using in n.flags { put(v, "using ", .Keyword, id) }
	if v.style == .C && n.kind == .Field {
		c_named(v, id, n.name, .Field, n.kids[0], n.kids[1])
		put(v, ";", .Punct, id)
		return
	}
	put(v, n.name, .Field, id)
	if n.kind == .Field {
		put(v, ": ", .Punct, id)
		print_expr(v, n.kids[0], 0)
		// Odin has no field defaults; grove writes them at each construction site.
		if !v.lower && get(db, n.kids[1]).kind != .Empty { put(v, " = ", .Punct, id); print_expr(v, n.kids[1], 0) }
	} else if get(db, n.kids[0]).kind != .Empty {
		put(v, " = ", .Punct, id)
		print_expr(v, n.kids[0], 0)
	}
	put(v, ",", .Punct, id)
}

@(private = "file")
prec_of :: proc(n: ^Node) -> int {
	#partial switch n.kind {
	case .Ternary, .Or_Else: return 1
	case .Binary:      return binary_prec(n.text)
	case .Unary, .Cast, .Run: return 8
	case .Proc, .Struct, .Enum, .Union: return 9
	}
	return 10
}

print_expr :: proc(v: ^View, id: Id, min_prec: int) {
	db := v.db
	n := get(db, id)
	k := n.kids
	start := len(v.pieces)
	defer v.extents[id] = {start, len(v.pieces)}
	parens := prec_of(n) < min_prec
	if parens { put(v, "(", .Punct, id) }
	defer if parens { put(v, ")", .Punct, id) }

	#partial switch n.kind {
	case .Hole:  hole(v, id)
	case .Empty:
	case .Ident:
		c: Class = .Unknown
		if is_builtin_type(n.text) { c = .Type } else if is_builtin(n.text) { c = .Keyword }
		put(v, n.text, c, id)
	case .Ref:
		target := get(db, n.ref)
		put(v, target.name, name_class(db, n.ref), id)
	case .Literal:
		c: Class = .Number
		if len(n.text) > 0 && (n.text[0] == '"' || n.text[0] == '`' || n.text[0] == '\'') { c = .String }
		put(v, n.text, c, id)
	case .Binary:
		p := prec_of(n)
		print_expr(v, k[0], p)
		if stacked(v, id) { // break after the operator, where Odin allows it
			put(v, " ", .Punct, id); put(v, n.text, .Punct, id)
			v.indent += 1
			br(v, k[1])
			print_expr(v, k[1], p + 1)
			v.indent -= 1
			return
		}
		if p == 2 { put(v, n.text, .Punct, id) } else {
			put(v, " ", .Punct, id); put(v, n.text, .Punct, id); put(v, " ", .Punct, id)
		}
		print_expr(v, k[1], p + 1)
	case .Unary:
		put(v, n.text, .Punct, id)
		print_expr(v, k[0], 9 if get(db, k[0]).kind == .Unary else 8) // -(-x), never --x
	case .Call:
		print_expr(v, k[0], 10)
		print_wrapped(v, id, k[1:], "(", ")")
	case .Arg:
		put(v, label_of(db, id), .Field, id)
		put(v, " = ", .Punct, id)
		print_expr(v, k[0], 0)
	case .Key_Value:
		print_expr(v, k[0], 0); put(v, " = ", .Punct, id); print_expr(v, k[1], 0)
	case .Index:
		print_expr(v, k[0], 10)
		put(v, "[", .Punct, id); print_list(v, k[1:]); put(v, "]", .Punct, id)
	case .Slice:
		print_expr(v, k[0], 10)
		put(v, "[", .Punct, id); print_expr(v, k[1], 0); put(v, ":", .Punct, id); print_expr(v, k[2], 0); put(v, "]", .Punct, id)
	case .Selector:
		print_expr(v, k[0], 10)
		put(v, ".", .Punct, id)
		class: Class = .Field
		if t := get(db, k[0]); t.kind == .Ref && get(db, t.ref).kind == .Import && get(db, id).parent != NONE {
			pn := get(db, n.parent)
			class = .Proc if pn.kind == .Call && pn.kids[0] == id else .Type
		}
		put(v, get(db, n.ref).name if n.ref != NONE else n.text, class, id)
	case .Enum_Lit:
		put(v, ".", .Punct, id); put(v, get(db, n.ref).name if n.ref != NONE else n.text, .Field, id)
	case .Deref:
		if v.style == .C { put(v, "*", .Punct, id) }
		print_expr(v, k[0], 10)
		if v.style != .C { put(v, "^", .Punct, id) }
	case .Assert:
		print_expr(v, k[0], 10)
		put(v, ".", .Punct, id)
		if get(db, k[1]).kind == .Empty { put(v, "?", .Punct, id) } else { put(v, "(", .Punct, id); print_expr(v, k[1], 0); put(v, ")", .Punct, id) }
	case .Compound:
		if v.lower {
			// Positional literals already name every field; `T{}` and `T{a = 1}` get the rest.
			if has_defaults(db, k[0]) && (len(k) == 1 || get(db, k[1]).kind == .Arg) {
				print_defaults(v, k[0], k[1:])
				return
			}
		}
		print_expr(v, k[0], 10)
		print_wrapped(v, id, k[1:], "{", "}")
	case .Ternary:
		if v.style == .C { print_expr(v, k[0], 2); put(v, " ? ", .Punct, id); print_expr(v, k[1], 2); put(v, " : ", .Punct, id); print_expr(v, k[2], 1); return }
		print_expr(v, k[1], 2); put(v, " if ", .Keyword, id); print_expr(v, k[0], 2); put(v, " else ", .Keyword, id); print_expr(v, k[2], 1)
	case .Or_Else:
		print_expr(v, k[0], 1); put(v, " or_else ", .Keyword, id); print_expr(v, k[1], 2)
	case .Or_Return:   print_expr(v, k[0], 10); put(v, " or_return", .Keyword, id)
	case .Or_Break:    print_expr(v, k[0], 10); put(v, " or_break", .Keyword, id)
	case .Or_Continue: print_expr(v, k[0], 10); put(v, " or_continue", .Keyword, id)
	case .Cast:
		put(v, n.text, .Keyword, id)
		if get(db, k[0]).kind != .Empty { put(v, "(", .Punct, id); print_expr(v, k[0], 0); put(v, ")", .Punct, id) } else { put(v, " ", .Punct, id) }
		print_expr(v, k[1], 8)
	case .Run:
		if v.lower {
			if lit, ok := v.baked[id]; ok && v.running != id { put(v, lit, .Ghost, id) } else { print_expr(v, k[0], 10) }
		} else {
			put(v, "#run ", .Note, id)
			print_expr(v, k[0], 8)
		}
	case .Directive: put(v, "#", .Keyword, id); put(v, n.text, .Keyword, id)
	case .Tuple:  print_list(v, k)
	case .Undef:  put(v, "---", .Punct, id)
	case .Proc:
		if .Inline in n.flags { put(v, "#force_inline ", .Keyword, id) }
		put(v, "proc", .Keyword, id)
		if n.text != "" { put(v, " \"", .String, id); put(v, n.text, .String, id); put(v, "\" ", .String, id) }
		put(v, "(", .Punct, id); print_params(v, k[0]); put(v, ")", .Punct, id)
		if r := get(db, k[1]); len(r.kids) > 0 {
			put(v, " -> ", .Punct, id)
			single := len(r.kids) == 1 && get(db, r.kids[0]).name == ""
			if !single { put(v, "(", .Punct, id) }
			print_params(v, k[1])
			if !single { put(v, ")", .Punct, id) }
		}
		if get(db, k[2]).kind == .Block { put(v, " ", .Punct, id); print_block(v, k[2]) }
	case .Struct, .Enum:
		put(v, "struct" if n.kind == .Struct else "enum", .Keyword, id)
		put(v, " ", .Punct, id)
		items := k
		if n.kind == .Enum {
			if get(db, k[0]).kind != .Empty { print_expr(v, k[0], 0); put(v, " ", .Punct, id) }
			items = k[1:]
		}
		print_items(v, id, items)
	case .Union:
		put(v, "union ", .Keyword, id)
		print_wrapped(v, id, k, "{", "}")
	case .Pointer:
		if v.style != .C { put(v, "^", .Punct, id) }
		print_expr(v, k[0], 0)
		if v.style == .C { put(v, "*", .Punct, id) }
	case .Multi_Pointer: put(v, "[^]", .Punct, id); print_expr(v, k[0], 0)
	case .Slice_Type, .Dyn_Array, .Array:
		if .Soa in n.flags { put(v, "#soa", .Keyword, id) }
		if v.style == .C { print_expr(v, k[len(k) - 1], 0) }
		#partial switch n.kind {
		case .Slice_Type: put(v, "[]", .Punct, id)
		case .Dyn_Array:  put(v, "[dynamic]", .Punct, id)
		case .Array:      put(v, "[", .Punct, id); print_expr(v, k[0], 0); put(v, "]", .Punct, id)
		}
		if v.style != .C { print_expr(v, k[len(k) - 1], 0) }
	case .Map: put(v, "map", .Keyword, id); put(v, "[", .Punct, id); print_expr(v, k[0], 0); put(v, "]", .Punct, id); print_expr(v, k[1], 0)
	case .Distinct: put(v, "distinct ", .Keyword, id); print_expr(v, k[0], 0)
	case .Bit_Set:
		put(v, "bit_set", .Keyword, id); put(v, "[", .Punct, id); print_expr(v, k[0], 0)
		if get(db, k[1]).kind != .Empty { put(v, "; ", .Punct, id); print_expr(v, k[1], 0) }
		put(v, "]", .Punct, id)
	case .Poly:
		put(v, "$", .Punct, id); put(v, n.name, .Type, id)
		if get(db, k[0]).kind != .Empty { put(v, "/", .Punct, id); print_expr(v, k[0], 0) }
	case .Variadic: put(v, "..", .Punct, id); print_expr(v, k[0], 0)
	case .Param, .Params: print_params(v, id)
	case .Field, .Member: print_field(v, id)
	case .Binding: print_binding(v, id)
	case .Case: put(v, "case", .Keyword, id); if len(k) > 1 { put(v, " ", .Punct, id); print_list(v, k[1:]) }; put(v, ":", .Punct, id); print_body(v, get(db, k[0]).kids)
	case .Const, .Var, .Destructure, .Comment, .Import, .Block ..= .Type_Switch, .Return ..= .Using: print_stmt(v, id)
	}
}

// The default value of a type: T{given..., every missing field that has one},
// or [N]T{0..<N = default of T}.
print_defaults :: proc(v: ^View, type: Id, given: []Id) {
	db := v.db
	print_expr(v, type, 10)
	put(v, "{", .Punct, type)
	defer put(v, "}", .Punct, type)
	if length, elem, ok := array_parts(db, type); ok {
		put(v, "0..<", .Punct, type)
		print_expr(v, length, 3)
		put(v, " = ", .Punct, type)
		print_defaults(v, elem, nil)
		return
	}
	first := true
	for g in given {
		if !first { put(v, ", ", .Punct, type) }
		first = false
		print_expr(v, g, 0)
	}
	for f in get(db, struct_of_type(db, type)).kids {
		fn := get(db, f)
		if fn.kind != .Field { continue }
		taken := false
		for g in given { if label_of(db, g) == fn.name { taken = true } }
		explicit := get(db, fn.kids[1]).kind != .Empty
		if taken || !(explicit || has_defaults(db, fn.kids[0])) { continue }
		if !first { put(v, ", ", .Punct, type) }
		first = false
		put(v, fn.name, .Field, f); put(v, " = ", .Punct, f)
		if explicit { print_expr(v, fn.kids[1], 0) } else { print_defaults(v, fn.kids[0], nil) }
	}
}

@(private = "file")
lower_const :: proc(v: ^View, id: Id) -> bool {
	db := v.db
	n := get(db, id)
	value := get(db, n.kids[1])
	as_var := false
	if v.tweaks && find_note(db, id, "tweak") != NONE { as_var = true }
	if value.kind == .Run {
		// Aggregates cannot be indexed as Odin constants, so they become data.
		lit, ok := v.baked[value.id]
		if !ok || v.running == value.id || strings.contains_rune(lit, '{') { as_var = true }
	}
	if !as_var { return false }
	put(v, n.name, .Name, id)
	put(v, ": ", .Punct, id)
	print_expr(v, n.kids[0], 0)
	put(v, " = ", .Punct, id)
	print_expr(v, n.kids[1], 0)
	return true
}
