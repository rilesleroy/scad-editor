package grove

// Text to tree. People and models are both good at typing `a + b*c`, so text is
// accepted as an input method; it is converted to nodes on the spot and never
// stored. The grammar is Odin plus:
//
//   ???                a hole
//   @note(args) decl   notes with arguments
//   #run expr          compile-time execution
//   field: T = value   struct field defaults
//   for items { it }   implicit loop names; `for &items` iterates by reference

import "core:fmt"
import "core:odin/tokenizer"
import "core:strings"

Parser :: struct {
	db:       ^DB,
	toks:     []tokenizer.Token,
	at:       int,
	no_brace: bool, // `{` starts a block, not a compound literal
	comments: [dynamic]string,
	err:      string,
	depth:    int,
}

Tk :: tokenizer.Token_Kind
SELF :: "__self__" // stands for an existing node in wrap templates

@(private = "file", thread_local)
scan_error: string

parser_make :: proc(db: ^DB, src: string) -> Parser {
	p := Parser{db = db}
	p.comments.allocator = context.temp_allocator
	scan_error = ""
	t: tokenizer.Tokenizer
	tokenizer.init(&t, src, "", proc(pos: tokenizer.Pos, msg: string, args: ..any) {
		if scan_error == "" { scan_error = fmt.tprintf("%d:%d: %s", pos.line, pos.column, fmt.tprintf(msg, ..args)) }
	})
	t.flags += {.Insert_Semicolon}
	toks := make([dynamic]tokenizer.Token, context.temp_allocator)
	for {
		tok := tokenizer.scan(&t)
		append(&toks, tok)
		if tok.kind == .EOF { break }
	}
	p.toks = toks[:]
	p.err = scan_error
	p.at = -1
	next(&p)
	return p
}

@(private = "file")
fail :: proc(p: ^Parser, format: string, args: ..any) -> Id {
	if p.err == "" {
		t := p.toks[min(p.at, len(p.toks) - 1)]
		p.err = fmt.tprintf("%d:%d: %s", t.pos.line, t.pos.column, fmt.tprintf(format, ..args))
	}
	p.at = len(p.toks) - 1 // jump to EOF so every loop ends
	return add(p.db, .Hole)
}
@(private = "file")
cur :: proc(p: ^Parser) -> tokenizer.Token { return p.toks[min(p.at, len(p.toks) - 1)] }
@(private = "file")
is :: proc(p: ^Parser, k: Tk) -> bool { return cur(p).kind == k }
@(private = "file")
peek :: proc(p: ^Parser, n: int) -> tokenizer.Token {
	at, left := p.at, n
	for at < len(p.toks) - 1 && left > 0 { at += 1; if p.toks[at].kind != .Comment { left -= 1 } }
	return p.toks[at]
}
@(private = "file")
next :: proc(p: ^Parser) -> tokenizer.Token {
	old := cur(p) if p.at >= 0 else {}
	if p.at < len(p.toks) - 1 { p.at += 1 }
	for p.at < len(p.toks) - 1 && p.toks[p.at].kind == .Comment {
		append(&p.comments, p.toks[p.at].text)
		p.at += 1
	}
	return old
}
@(private = "file")
allow :: proc(p: ^Parser, k: Tk) -> bool { if is(p, k) { next(p); return true }; return false }
@(private = "file")
expect :: proc(p: ^Parser, k: Tk) -> tokenizer.Token {
	if is(p, k) { return next(p) }
	fail(p, "expected '%s', got '%s'", tokenizer.to_string(k), describe(cur(p)))
	return {}
}
@(private = "file")
describe :: proc(t: tokenizer.Token) -> string {
	if t.kind == .EOF { return "end of input" }
	if t.kind == .Semicolon && t.text == "\n" { return "newline" }
	return t.text if t.text != "" else tokenizer.to_string(t.kind)
}
@(private = "file")
skip_newlines :: proc(p: ^Parser) { for is(p, .Semicolon) && cur(p).text == "\n" { next(p) } }
@(private = "file")
is_hole :: proc(p: ^Parser) -> bool { return is(p, .Question) && peek(p, 1).kind == .Question && peek(p, 2).kind == .Question }
@(private = "file")
empty :: proc(p: ^Parser) -> Id { return add(p.db, .Empty) }

@(private = "file")
flush_comments :: proc(p: ^Parser, out: ^[dynamic]Id, count := -1) {
	n := len(p.comments) if count < 0 else count
	for c in p.comments[:n] {
		text := c
		if strings.has_prefix(text, "/*") { text = strings.trim_suffix(text[2:], "*/") } else { text = strings.trim_prefix(text, "//") }
		for line in strings.split_lines(text, context.temp_allocator) {
			append(out, add(p.db, .Comment, text = strings.trim_space(line)))
		}
	}
	remove_range(&p.comments, 0, n)
}

// ---------------------------------------------------------------------------
// Entry points. They must run inside a transaction; the caller rolls back when
// `err` is set.

@(private = "file", rodata)
CAT_NAMES := [Cat]string{
	.Decl = "a declaration", .Stmt = "a statement", .Block = "a block", .Else = "a block or an if", .Expr = "an expression", .Type = "a type",
	.Param = "a parameter", .Params = "a parameter list", .Field = "a field", .Member = "an enum member", .Binding = "a name", .Case = "a case",
	.Simple = "a simple statement", .Note = "a note", .Body = "a block", .Text = "text",
}

parse_source :: proc(db: ^DB, src: string, cat: Cat) -> (nodes: []Id, err: string) {
	p := parser_make(db, src)
	out := make([dynamic]Id, context.temp_allocator)
	skip :: proc(p: ^Parser) { for is(p, .Semicolon) { next(p) } }
	skip(&p)
	if is(&p, .EOF) && len(p.comments) == 0 { return nil, "nothing to parse" }
	#partial switch cat {
	case .Decl, .Stmt, .Simple:
		parse_list(&p, &out, .EOF)
	case .Field:
		append(&out, ..get(db, parse_fields(&p, .Struct, .EOF)).kids)
	case .Member:
		parse_members(&p, &out, .EOF)
	case .Param:
		append(&out, ..get(db, parse_params(&p, .EOF)).kids)
	case .Params:
		append(&out, parse_params(&p, .EOF))
	case .Case:
		for is(&p, .Case) { append(&out, parse_case(&p)); skip(&p) }
	case .Block, .Body, .Else:
		if cat == .Else && is(&p, .If) { append(&out, parse_stmt(&p)) } else { append(&out, parse_block(&p)) }
	case .Binding:
		append(&out, add(db, .Binding, name = expect(&p, .Ident).text))
	case .Note:
		for is(&p, .At) { append(&out, ..parse_notes(&p)); skip(&p) }
	case .Type:
		append(&out, parse_type(&p))
	case .Expr:
		append(&out, parse_expr(&p))
		for allow(&p, .Comma) { skip_newlines(&p); if is(&p, .EOF) { break }; append(&out, parse_element(&p)) }
	}
	skip(&p)
	if p.err == "" && !is(&p, .EOF) { fail(&p, "unexpected '%s'", describe(cur(&p))) }
	if p.err != "" { return nil, p.err }
	for id in out {
		if k := get(db, id).kind; !fits(k, cat) { return nil, fmt.tprintf("%s belongs here, not a %s", CAT_NAMES[cat], strings.to_lower(fmt.tprint(k), context.temp_allocator)) }
	}
	return out[:], ""
}

@(private = "file")
parse_list :: proc(p: ^Parser, out: ^[dynamic]Id, end: Tk) {
	for {
		for is(p, .Semicolon) { next(p) }
		flush_comments(p, out)
		if is(p, end) || is(p, .EOF) || (end == .Close_Brace && is(p, .Case)) { return }
		stmts := parse_stmt_multi(p)
		flush_comments(p, out) // a trailing comment moves above its statement
		append(out, ..stmts)
		if is(p, end) || is(p, .Close_Brace) { continue }
		if is(p, .EOF) { return }
		if !is(p, .Semicolon) { fail(p, "expected a newline or ';', got '%s'", describe(cur(p))); return }
	}
}

@(private = "file")
parse_block :: proc(p: ^Parser) -> Id {
	old := p.no_brace
	p.no_brace = false
	defer p.no_brace = old
	if allow(p, .Do) { return add(p.db, .Block, kids = parse_stmt_multi(p)) }
	expect(p, .Open_Brace)
	out := make([dynamic]Id, context.temp_allocator)
	parse_list(p, &out, .Close_Brace)
	expect(p, .Close_Brace)
	return add(p.db, .Block, kids = out[:])
}

@(private = "file")
one :: proc(id: Id) -> []Id { s := make([]Id, 1, context.temp_allocator); s[0] = id; return s }
@(private = "file")
ids :: proc(list: ..Id) -> []Id { s := make([]Id, len(list), context.temp_allocator); copy(s, list); return s }

@(private = "file")
parse_stmt :: proc(p: ^Parser) -> Id {
	s := parse_stmt_multi(p)
	if len(s) != 1 { return fail(p, "expected a single statement") }
	return s[0]
}

@(private = "file")
parse_notes :: proc(p: ^Parser) -> []Id {
	out := make([dynamic]Id, context.temp_allocator)
	for allow(p, .At) {
		if allow(p, .Open_Paren) { // Odin's own form: @(name, name=value)
			for !is(p, .Close_Paren) && !is(p, .EOF) {
				name := expect(p, .Ident).text
				args: []Id
				if allow(p, .Eq) { args = one(parse_expr(p)) }
				append(&out, add(p.db, .Note, name = name, kids = args))
				if !allow(p, .Comma) { break }
			}
			expect(p, .Close_Paren)
		} else {
			name := expect(p, .Ident).text
			args := make([dynamic]Id, context.temp_allocator)
			if is(p, .Open_Paren) { next(p); parse_elements(p, &args, .Close_Paren) }
			append(&out, add(p.db, .Note, name = name, kids = args[:]))
		}
		skip_newlines(p)
	}
	return out[:]
}

@(private = "file")
parse_stmt_multi :: proc(p: ^Parser) -> []Id {
	p.depth += 1
	defer p.depth -= 1
	if p.depth > 200 { return one(fail(p, "nested too deeply")) }
	db := p.db
	#partial switch cur(p).kind {
	case .At:
		notes := parse_notes(p)
		s := parse_stmt_multi(p)
		if len(s) == 0 { return one(fail(p, "a note must be followed by a declaration")) }
		set_notes(db, s[0], notes)
		return s
	case .Import:
		next(p)
		name := ""
		if is(p, .Ident) { name = next(p).text }
		path := strings.trim(expect(p, .String).text, "\"`")
		if name == "" {
			name = import_name(path)
		}
		return one(add(db, .Import, name = name, text = path))
	case .Open_Brace:
		return one(parse_block(p))
	case .If:       return one(parse_if(p))
	case .When:
		next(p)
		cond := header_expr(p)
		then := parse_block(p)
		return one(add(db, .When, kids = ids(cond, then, parse_else(p, .When))))
	case .For:      return one(parse_for(p, {}))
	case .Switch:   return one(parse_switch(p, {}))
	case .Hash:
		word := peek(p, 1).text
		if word == "partial" || word == "reverse" {
			next(p); next(p)
			if word == "partial" { return one(parse_switch(p, {.Partial})) }
			return one(parse_for(p, {.Reverse}))
		}
	case .Return:
		next(p)
		out := make([dynamic]Id, context.temp_allocator)
		if !is(p, .Semicolon) && !is(p, .Close_Brace) && !is(p, .EOF) {
			append(&out, parse_expr(p))
			for allow(p, .Comma) { skip_newlines(p); append(&out, parse_expr(p)) }
		}
		return one(add(db, .Return, kids = out[:]))
	case .Break, .Continue:
		k: Kind = .Break if next(p).kind == .Break else .Continue
		return one(add(db, k, text = next(p).text if is(p, .Ident) else ""))
	case .Fallthrough: next(p); return one(add(db, .Fallthrough))
	case .Defer:    next(p); return one(add(db, .Defer, kids = one(parse_stmt(p))))
	case .Using:
		next(p)
		return one(add(db, .Using, kids = one(parse_expr(p))))
	case .Package, .Foreign:
		return one(fail(p, "'%s' is not part of a grove codebase", cur(p).text))
	}
	return parse_simple(p)
}

@(private = "file")
is_assign_op :: proc(k: Tk) -> bool { return k == .Eq || (k > .B_Assign_Op_Begin && k < .B_Assign_Op_End) }

// Declarations, assignments and expression statements.
@(private = "file")
parse_simple :: proc(p: ^Parser) -> []Id {
	db := p.db
	lhs := make([dynamic]Id, context.temp_allocator)
	append(&lhs, parse_expr(p))
	for is(p, .Comma) { next(p); append(&lhs, parse_expr(p)) }

	if allow(p, .Colon) {
		names := make([dynamic]string, context.temp_allocator)
		for l in lhs {
			n := get(db, l)
			if n.kind != .Ident { return one(fail(p, "only names can be declared")) }
			append(&names, n.text)
		}
		type := empty(p)
		if !is(p, .Eq) && !is(p, .Colon) { type = parse_type(p) }
		if allow(p, .Colon) {
			if len(names) != 1 { return one(fail(p, "declare one constant at a time")) }
			return one(add(db, .Const, name = names[0], kids = ids(type, parse_expr(p))))
		}
		values := make([dynamic]Id, context.temp_allocator)
		if allow(p, .Eq) {
			skip_newlines(p)
			append(&values, parse_expr(p))
			for allow(p, .Comma) { append(&values, parse_expr(p)) }
		}
		if len(names) == 1 {
			if len(values) > 1 { return one(fail(p, "too many values")) }
			return one(add(db, .Var, name = names[0], kids = ids(type, values[0] if len(values) == 1 else empty(p))))
		}
		out := make([dynamic]Id, context.temp_allocator)
		if len(values) == 0 || len(values) == len(names) {
			for name, i in names {
				t := type if i == 0 else clone_tree(db, type)
				append(&out, add(db, .Var, name = name, kids = ids(t, values[i] if i < len(values) else empty(p))))
			}
			return out[:]
		}
		if get(db, type).kind != .Empty { return one(fail(p, "a multi-value declaration cannot have a type")) }
		append(&out, tuple(p, values[:]))
		for name in names { append(&out, add(db, .Binding, name = name)) }
		return one(add(db, .Destructure, kids = out[:]))
	}

	if is_assign_op(cur(p).kind) {
		op := next(p).text
		skip_newlines(p)
		rhs := make([dynamic]Id, context.temp_allocator)
		append(&rhs, parse_expr(p))
		for allow(p, .Comma) { append(&rhs, parse_expr(p)) }
		return one(add(db, .Assign, text = op, kids = ids(tuple(p, lhs[:]), tuple(p, rhs[:]))))
	}
	if len(lhs) != 1 { return one(fail(p, "expected ':' or '=' after a list of names")) }
	return one(lhs[0])
}
@(private = "file")
tuple :: proc(p: ^Parser, list: []Id) -> Id { return list[0] if len(list) == 1 else add(p.db, .Tuple, kids = list) }

@(private = "file")
header_expr :: proc(p: ^Parser) -> Id {
	old := p.no_brace
	p.no_brace = true
	defer p.no_brace = old
	return parse_expr(p)
}
@(private = "file")
header_simple :: proc(p: ^Parser) -> Id {
	old := p.no_brace
	p.no_brace = true
	defer p.no_brace = old
	s := parse_simple(p)
	return s[0] if len(s) == 1 else fail(p, "expected one statement")
}

@(private = "file")
parse_if :: proc(p: ^Parser) -> Id {
	next(p)
	init := empty(p)
	cond := header_simple(p)
	if allow(p, .Semicolon) { init = cond; cond = header_expr(p) }
	then := parse_block(p)
	return add(p.db, .If, kids = ids(init, cond, then, parse_else(p, .If)))
}
@(private = "file")
parse_else :: proc(p: ^Parser, chain: Tk) -> Id {
	if is(p, .Semicolon) && cur(p).text == "\n" && peek(p, 1).kind == .Else { next(p) }
	if !allow(p, .Else) { return empty(p) }
	if is(p, chain) { return parse_stmt(p) }
	return parse_block(p)
}

@(private = "file")
parse_for :: proc(p: ^Parser, flags: Flags) -> Id {
	db := p.db
	next(p)
	if is(p, .Open_Brace) || is(p, .Do) { return add(db, .For, kids = ids(empty(p), parse_block(p)), flags = flags) }

	// for [&]a[, b] in items
	binding :: proc(p: ^Parser) -> Id {
		f: Flags
		if allow(p, .And) { f = {.By_Ref} }
		return add(p.db, .Binding, name = expect(p, .Ident).text, flags = f)
	}
	at := 0
	if peek(p, at).kind == .And { at += 1 }
	named := false
	if peek(p, at).kind == .Ident {
		if peek(p, at + 1).kind == .In { named = true }
		if peek(p, at + 1).kind == .Comma {
			at += 2
			if peek(p, at).kind == .And { at += 1 }
			named = peek(p, at).kind == .Ident && peek(p, at + 1).kind == .In
		}
	}
	if named {
		it, index := binding(p), empty(p)
		if allow(p, .Comma) { index = binding(p) }
		expect(p, .In)
		items := header_expr(p)
		return add(db, .For_In, kids = ids(items, parse_block(p), it, index), flags = flags)
	}

	init := empty(p) if is(p, .Semicolon) else header_simple(p)
	if allow(p, .Semicolon) {
		cond := empty(p) if is(p, .Semicolon) else header_expr(p)
		post := empty(p)
		if allow(p, .Semicolon) && !is(p, .Open_Brace) && !is(p, .Do) { post = header_simple(p) }
		return add(db, .For_C, kids = ids(init, cond, post, parse_block(p)), flags = flags)
	}
	id := add(db, .For, kids = ids(init, parse_block(p)), flags = flags)
	n := get(db, init)
	if (n.kind == .Binary && strings.has_prefix(n.text, "..")) || (n.kind == .Unary && n.text == "&") { make_implicit_loop(db, id) }
	return id
}

// Turn `for items {` into a For_In whose names are the implicit it/it_index.
make_implicit_loop :: proc(db: ^DB, id: Id) {
	items, body := kid(db, id, 0), kid(db, id, 1)
	by_ref: Flags
	if n := get(db, items); n.kind == .Unary && n.text == "&" { by_ref = {.By_Ref}; items = n.kids[0] }
	it := add(db, .Binding, name = "it", flags = {.Implicit} + by_ref)
	index := add(db, .Binding, name = "it_index", flags = {.Implicit})
	n := mut(db, id)
	n.kind = .For_In
	n.flags += {.Implicit}
	set_kids(db, id, ids(items, body, it, index))
}

@(private = "file")
parse_switch :: proc(p: ^Parser, flags: Flags) -> Id {
	db := p.db
	next(p)
	out := make([dynamic]Id, context.temp_allocator)
	kind: Kind = .Switch
	by_ref := is(p, .And) && peek(p, 1).kind == .Ident && peek(p, 2).kind == .In
	if by_ref || (is(p, .Ident) && peek(p, 1).kind == .In) {
		kind = .Type_Switch
		if by_ref { next(p) }
		append(&out, add(db, .Binding, name = next(p).text, flags = {.By_Ref} if by_ref else {}))
		next(p)
		append(&out, header_expr(p))
	} else {
		init, value := empty(p), empty(p)
		if !is(p, .Open_Brace) {
			value = header_simple(p)
			if allow(p, .Semicolon) { init = value; value = empty(p) if is(p, .Open_Brace) else header_expr(p) }
		}
		append(&out, init, value)
	}
	expect(p, .Open_Brace)
	old := p.no_brace
	p.no_brace = false
	for {
		for is(p, .Semicolon) { next(p) }
		if !is(p, .Case) { break }
		append(&out, parse_case(p))
	}
	p.no_brace = old
	expect(p, .Close_Brace)
	return add(db, kind, kids = out[:], flags = flags)
}
@(private = "file")
parse_case :: proc(p: ^Parser) -> Id {
	expect(p, .Case)
	values, body := make([dynamic]Id, context.temp_allocator), make([dynamic]Id, context.temp_allocator)
	for !is(p, .Colon) && !is(p, .EOF) {
		append(&values, parse_expr(p))
		if !allow(p, .Comma) { break }
		skip_newlines(p)
	}
	expect(p, .Colon)
	parse_list(p, &body, .Close_Brace)
	inject_at(&values, 0, add(p.db, .Block, kids = body[:]))
	return add(p.db, .Case, kids = values[:])
}

// ---------------------------------------------------------------------------
// Expressions

binary_prec :: proc(op: string) -> int {
	switch op {
	case "..", "..<", "..=":                          return 2
	case "||":                                        return 3
	case "&&":                                        return 4
	case "==", "!=", "<", ">", "<=", ">=":            return 5
	case "+", "-", "|", "~", "in", "not_in":          return 6
	case "*", "/", "%", "%%", "&", "&~", "<<", ">>":  return 7
	}
	return 0
}

parse_expr :: proc(p: ^Parser) -> Id { return parse_ternary(p) }

@(private = "file")
parse_ternary :: proc(p: ^Parser) -> Id {
	db := p.db
	left := parse_binary(p, 2)
	for {
		#partial switch cur(p).kind {
		case .Question:
			if is_hole(p) { return left }
			next(p)
			a := parse_ternary(p)
			expect(p, .Colon)
			left = add(db, .Ternary, kids = ids(left, a, parse_ternary(p)))
		case .If:
			next(p)
			cond := parse_binary(p, 2)
			expect(p, .Else)
			left = add(db, .Ternary, kids = ids(cond, left, parse_ternary(p)))
		case .Or_Else:
			next(p)
			left = add(db, .Or_Else, kids = ids(left, parse_binary(p, 2)))
		case:
			return left
		}
	}
}

@(private = "file")
parse_binary :: proc(p: ^Parser, min_prec: int) -> Id {
	p.depth += 1
	defer p.depth -= 1
	if p.depth > 200 { return fail(p, "nested too deeply") }
	left := parse_unary(p)
	for {
		op := cur(p)
		text := op.text if op.text != "" else tokenizer.to_string(op.kind)
		prec := binary_prec(text)
		if prec == 0 || prec < min_prec || is_assign_op(op.kind) { return left }
		next(p)
		skip_newlines(p)
		left = add(p.db, .Binary, text = text, kids = ids(left, parse_binary(p, prec + 1)))
	}
}

@(private = "file")
parse_unary :: proc(p: ^Parser) -> Id {
	db := p.db
	#partial switch cur(p).kind {
	case .Add, .Sub, .Not, .Xor, .And:
		op := next(p).text
		return add(db, .Unary, text = op, kids = one(parse_unary(p)))
	case .Cast, .Transmute:
		word := next(p).text
		expect(p, .Open_Paren)
		type := parse_type(p)
		expect(p, .Close_Paren)
		return add(db, .Cast, text = word, kids = ids(type, parse_unary(p)))
	case .Auto_Cast:
		next(p)
		return add(db, .Cast, text = "auto_cast", kids = ids(empty(p), parse_unary(p)))
	case .Hash:
		word := peek(p, 1).text
		if word == "run" {
			next(p); next(p)
			return add(db, .Run, kids = one(parse_unary(p)))
		}
	}
	return parse_postfix(p, parse_operand(p))
}

parse_type :: proc(p: ^Parser) -> Id {
	old := p.no_brace
	p.no_brace = true
	defer p.no_brace = old
	if allow(p, .Ellipsis) { return add(p.db, .Variadic, kids = one(parse_type(p))) }
	return parse_postfix(p, parse_operand(p))
}

@(private = "file")
parse_element :: proc(p: ^Parser) -> Id {
	if is(p, .Ellipsis) { next(p); return add(p.db, .Unary, text = "..", kids = one(parse_expr(p))) }
	if is(p, .Ident) && peek(p, 1).kind == .Eq {
		name := next(p).text
		next(p)
		return add(p.db, .Arg, name = name, kids = one(parse_expr(p)))
	}
	e := parse_expr(p)
	if allow(p, .Eq) { return add(p.db, .Key_Value, kids = ids(e, parse_expr(p))) }
	return e
}
@(private = "file")
parse_elements :: proc(p: ^Parser, out: ^[dynamic]Id, close: Tk) {
	old := p.no_brace
	p.no_brace = false
	defer p.no_brace = old
	for {
		skip_newlines(p)
		if is(p, close) || is(p, .EOF) { break }
		append(out, parse_element(p))
		skip_newlines(p)
		if !allow(p, .Comma) { break }
	}
	expect(p, close)
}

@(private = "file")
parse_postfix :: proc(p: ^Parser, start: Id) -> Id {
	db := p.db
	left := start
	for {
		#partial switch cur(p).kind {
		case .Open_Paren:
			next(p)
			args := make([dynamic]Id, context.temp_allocator)
			append(&args, left)
			parse_elements(p, &args, .Close_Paren)
			left = add(db, .Call, kids = args[:])
		case .Open_Bracket:
			next(p)
			old := p.no_brace
			p.no_brace = false
			low := empty(p) if is(p, .Colon) else parse_expr(p)
			if allow(p, .Colon) {
				high := empty(p) if is(p, .Close_Bracket) else parse_expr(p)
				left = add(db, .Slice, kids = ids(left, low, high))
			} else {
				args := make([dynamic]Id, context.temp_allocator)
				append(&args, left, low)
				for allow(p, .Comma) { append(&args, parse_expr(p)) }
				left = add(db, .Index, kids = args[:])
			}
			p.no_brace = old
			expect(p, .Close_Bracket)
		case .Period:
			next(p)
			if allow(p, .Open_Paren) {
				type := empty(p) if is(p, .Question) else parse_type(p)
				allow(p, .Question)
				expect(p, .Close_Paren)
				left = add(db, .Assert, kids = ids(left, type))
			} else if allow(p, .Question) {
				left = add(db, .Assert, kids = ids(left, empty(p)))
			} else {
				left = add(db, .Selector, text = expect(p, .Ident).text, kids = one(left))
			}
		case .Pointer:
			next(p)
			left = add(db, .Deref, kids = one(left))
		case .Open_Brace:
			if p.no_brace || !is_type_kind(get(db, left).kind) { return left }
			next(p)
			out := make([dynamic]Id, context.temp_allocator)
			append(&out, left)
			parse_elements(p, &out, .Close_Brace)
			left = add(db, .Compound, kids = out[:])
		case .Or_Return:   next(p); left = add(db, .Or_Return, kids = one(left))
		case .Or_Break:    next(p); left = add(db, .Or_Break, kids = one(left))
		case .Or_Continue: next(p); left = add(db, .Or_Continue, kids = one(left))
		case:
			return left
		}
	}
}

@(private = "file")
parse_operand :: proc(p: ^Parser) -> Id {
	db := p.db
	t := cur(p)
	#partial switch t.kind {
	case .Ident, .Context, .Typeid:
		next(p)
		return add(db, .Ident, text = t.text)
	case .Integer, .Float, .Imag, .Rune, .String:
		next(p)
		return add(db, .Literal, text = t.text)
	case .Undef: next(p); return add(db, .Undef)
	case .Question:
		if is_hole(p) { next(p); next(p); next(p); return add(db, .Hole) }
	case .Period:
		next(p)
		return add(db, .Enum_Lit, text = expect(p, .Ident).text)
	case .Open_Paren:
		next(p)
		old := p.no_brace
		p.no_brace = false
		skip_newlines(p)
		e := parse_expr(p)
		skip_newlines(p)
		p.no_brace = old
		expect(p, .Close_Paren)
		return e // grouping is implied by the tree
	case .Open_Brace:
		if p.no_brace { break }
		next(p)
		out := make([dynamic]Id, context.temp_allocator)
		append(&out, empty(p))
		parse_elements(p, &out, .Close_Brace)
		return add(db, .Compound, kids = out[:])
	case .Hash:
		next(p)
		word := next(p).text
		switch word {
		case "force_inline":
			id := parse_operand(p)
			if get(db, id).kind == .Proc { mut(db, id).flags += {.Inline} }
			return id
		case "soa":
			id := parse_operand(p)
			#partial switch get(db, id).kind {
			case .Array, .Slice_Type, .Dyn_Array: mut(db, id).flags += {.Soa}
			case: return fail(p, "#soa needs an array type")
			}
			return id
		}
		return add(db, .Directive, text = word)
	case .Pointer: next(p); return add(db, .Pointer, kids = one(parse_type(p)))
	case .Open_Bracket:
		next(p)
		if allow(p, .Close_Bracket) { return add(db, .Slice_Type, kids = one(parse_type(p))) }
		if is(p, .Pointer) { next(p); expect(p, .Close_Bracket); return add(db, .Multi_Pointer, kids = one(parse_type(p))) }
		if is(p, .Dynamic) { next(p); expect(p, .Close_Bracket); return add(db, .Dyn_Array, kids = one(parse_type(p))) }
		length: Id
		if is(p, .Question) && !is_hole(p) { next(p); length = add(db, .Ident, text = "?") } else {
			old := p.no_brace
			p.no_brace = false
			length = parse_expr(p)
			p.no_brace = old
		}
		expect(p, .Close_Bracket)
		return add(db, .Array, kids = ids(length, parse_type(p)))
	case .Map:
		next(p)
		expect(p, .Open_Bracket)
		key := parse_type(p)
		expect(p, .Close_Bracket)
		return add(db, .Map, kids = ids(key, parse_type(p)))
	case .Distinct: next(p); return add(db, .Distinct, kids = one(parse_type(p)))
	case .Dollar:
		next(p)
		name := expect(p, .Ident).text
		spec := parse_type(p) if allow(p, .Quo) else empty(p)
		return add(db, .Poly, name = name, kids = one(spec))
	case .Bit_Set:
		next(p)
		expect(p, .Open_Bracket)
		of := parse_expr(p)
		backing := empty(p)
		if allow(p, .Semicolon) { backing = parse_type(p) }
		expect(p, .Close_Bracket)
		return add(db, .Bit_Set, kids = ids(of, backing))
	case .Struct:
		next(p)
		if !is(p, .Open_Brace) { return fail(p, "struct parameters and directives are not supported yet") }
		next(p)
		return parse_fields(p, .Struct, .Close_Brace)
	case .Union:
		next(p)
		expect(p, .Open_Brace)
		out := make([dynamic]Id, context.temp_allocator)
		for {
			skip_newlines(p)
			if is(p, .Close_Brace) || is(p, .EOF) { break }
			append(&out, parse_type(p))
			skip_newlines(p)
			if !allow(p, .Comma) { break }
		}
		clear(&p.comments)
		expect(p, .Close_Brace)
		return add(db, .Union, kids = out[:])
	case .Enum:
		next(p)
		out := make([dynamic]Id, context.temp_allocator)
		append(&out, empty(p) if is(p, .Open_Brace) else parse_type(p))
		expect(p, .Open_Brace)
		parse_members(p, &out, .Close_Brace)
		expect(p, .Close_Brace)
		return add(db, .Enum, kids = out[:])
	case .Proc:
		next(p)
		conv := strings.trim(next(p).text, "\"") if is(p, .String) else ""
		expect(p, .Open_Paren)
		params := parse_params(p, .Close_Paren)
		expect(p, .Close_Paren)
		results := add(db, .Params)
		if allow(p, .Arrow_Right) {
			if is(p, .Not) { next(p); set_kids(db, results, one(add(db, .Param, kids = ids(add(db, .Ident, text = "!"), empty(p))))) } else if allow(p, .Open_Paren) {
				results = parse_params(p, .Close_Paren)
				expect(p, .Close_Paren)
			} else {
				set_kids(db, results, one(add(db, .Param, kids = ids(parse_type(p), empty(p)))))
			}
		}
		body := empty(p)
		if is(p, .Open_Brace) && !p.no_brace { body = parse_block(p) } else if is(p, .Undef) { next(p) }
		return add(db, .Proc, text = conv, kids = ids(params, results, body))
	}
	return fail(p, "expected an expression, got '%s'", describe(t))
}

@(private = "file")
parse_params :: proc(p: ^Parser, close: Tk) -> Id {
	db := p.db
	out := make([dynamic]Id, context.temp_allocator)
	pending := make([dynamic]Id, context.temp_allocator) // names (or bare types) awaiting a type
	old := p.no_brace
	p.no_brace = false
	defer p.no_brace = old
	flush :: proc(p: ^Parser, pending, out: ^[dynamic]Id) { // bare types: proc(int, string)
		for t in pending { append(out, add(p.db, .Param, kids = ids(t, empty(p)))) }
		clear(pending)
	}
	flags: Flags
	for {
		skip_newlines(p)
		if is(p, close) || is(p, .EOF) { break }
		if allow(p, .Using) { flags += {.Using} }
		if is(p, .Hash) { return fail(p, "parameter directives are not supported yet") }
		append(&pending, parse_type(p))
		if allow(p, .Colon) {
			type := empty(p) if is(p, .Eq) else parse_type(p)
			value := parse_expr(p) if allow(p, .Eq) else empty(p)
			for name, i in pending {
				n := get(db, name)
				f := flags
				text := n.text
				if n.kind == .Poly { f += {.Poly}; text = n.name } else if n.kind != .Ident { return fail(p, "expected a parameter name") }
				t, v := type, value
				if i > 0 { t, v = use_poly(db, clone_tree(db, type)), clone_tree(db, value) }
				append(&out, add(db, .Param, name = text, kids = ids(t, v), flags = f))
			}
			clear(&pending)
			flags = {}
		}
		skip_newlines(p)
		if !allow(p, .Comma) { break }
	}
	flush(p, &pending, &out)
	return add(db, .Params, kids = out[:])
}

@(private = "file")
parse_fields :: proc(p: ^Parser, kind: Kind, close: Tk) -> Id {
	db := p.db
	out := make([dynamic]Id, context.temp_allocator)
	old := p.no_brace
	p.no_brace = false
	defer p.no_brace = old
	for {
		for is(p, .Semicolon) { next(p) }
		flush_comments(p, &out)
		if is(p, close) || is(p, .EOF) { break }
		notes := parse_notes(p)
		flags: Flags
		if allow(p, .Using) { flags = {.Using} }
		names := make([dynamic]string, context.temp_allocator)
		append(&names, expect(p, .Ident).text)
		for allow(p, .Comma) { append(&names, expect(p, .Ident).text) }
		expect(p, .Colon)
		type := parse_type(p)
		value := parse_expr(p) if allow(p, .Eq) else empty(p)
		flush_comments(p, &out)
		for name, i in names {
			t, v := type, value
			if i > 0 { t, v = clone_tree(db, type), clone_tree(db, value) }
			f := add(db, .Field, name = name, kids = ids(t, v), flags = flags)
			if i == 0 && len(notes) > 0 { set_notes(db, f, notes) }
			append(&out, f)
		}
		if !allow(p, .Comma) && !is(p, .Semicolon) { break }
	}
	for is(p, .Semicolon) { next(p) }
	flush_comments(p, &out)
	if close != .EOF { expect(p, close) }
	return add(db, kind, kids = out[:])
}

@(private = "file")
parse_members :: proc(p: ^Parser, out: ^[dynamic]Id, close: Tk) {
	for {
		for is(p, .Semicolon) { next(p) }
		flush_comments(p, out)
		if is(p, close) || is(p, .EOF) { break }
		name := expect(p, .Ident).text
		value := parse_expr(p) if allow(p, .Eq) else empty(p)
		append(out, add(p.db, .Member, name = name, kids = one(value)))
		if !allow(p, .Comma) && !is(p, .Semicolon) { break }
	}
	for is(p, .Semicolon) { next(p) }
	flush_comments(p, out)
}

clone_tree :: proc(db: ^DB, id: Id) -> Id {
	n := get(db, id)^
	kids := make([]Id, len(n.kids), context.temp_allocator)
	for k, i in n.kids { kids[i] = clone_tree(db, k) }
	notes := make([]Id, len(n.notes), context.temp_allocator)
	for k, i in n.notes { notes[i] = clone_tree(db, k) }
	out := add(db, n.kind, n.name, n.text, kids, n.flags)
	mut(db, out).ref = n.ref
	if len(notes) > 0 { set_notes(db, out, notes) }
	return out
}

import_name :: proc(path: string) -> string {
	i := strings.last_index_any(path, "/:")
	return path[i + 1:]
}

// `a, b: $T` declares T once; the later copies only use it.
@(private = "file")
use_poly :: proc(db: ^DB, id: Id) -> Id {
	n := get(db, id)^
	if n.kind == .Poly { return add(db, .Ident, text = n.name) }
	for k, i in n.kids { if r := use_poly(db, k); r != k { splice(db, id, i, 1, {r}) } }
	return id
}
