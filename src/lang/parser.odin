package lang

import "base:runtime"
import "core:fmt"
import "z:core"

MAX_NODE_DEPTH :: 64
MAX_EXPR_DEPTH :: 64
MAX_EXPR_HEIGHT :: 192
MAX_PARSE_DIAGS :: 64
MAX_SOURCE :: 64 << 20

@(private)
CACHE_SIZE :: 512

@(private)
Cached_Id :: struct {
	hash: u64,
	id:   core.Str_Id,
}

@(private)
Parser :: struct {
	d:          ^core.Document,
	src:        string,
	diags:      ^[dynamic]core.Diag,
	allocator:  runtime.Allocator,
	pos:        int,
	tok:        Token,
	prev_end:   u32,
	node:       core.Node_Id,
	node_depth: int,
	expr_depth: int,
	errors:     int,
	last_error: u32,
	scratch:    [dynamic]u8,
	cache:      [CACHE_SIZE]Cached_Id,
}

parse :: proc(d: ^core.Document, src: string, diags: ^[dynamic]core.Diag) -> bool {
	revision := d.revision
	if d.nodes.allocator.procedure == nil {
		core.doc_init(d)
	} else {
		clear(&d.nodes)
		clear(&d.props)
		clear(&d.exprs)
		clear(&d.text)
		clear(&d.interned)
		append(&d.nodes, core.Node{}, core.Node{kind = .Root})
		append(&d.props, core.Prop{})
		append(&d.exprs, core.Expr{})
		append(&d.text, 0, 0, 0, 0)
	}
	estimate := min(len(src), MAX_SOURCE)
	reserve(&d.nodes, estimate / 32 + 64)
	reserve(&d.props, estimate / 16 + 64)
	reserve(&d.exprs, estimate / 6 + 64)
	reserve(&d.text, estimate / 8 + 256)
	p: Parser
	parser_begin(&p, d, src, diags)
	defer delete(p.scratch)
	statements(&p, core.ROOT, false)
	d.nodes[core.ROOT].src_end = u32(min(len(src), MAX_SOURCE))
	d.revision = revision + 1
	return p.errors == 0
}

parse_into :: proc(d: ^core.Document, parent: core.Node_Id, src: string, diags: ^[dynamic]core.Diag) -> (first: core.Node_Id, ok: bool) {
	if d.nodes.allocator.procedure == nil {
		core.doc_init(d)
	}
	p: Parser
	parser_begin(&p, d, src, diags)
	defer delete(p.scratch)
	if parent == core.NONE_NODE || int(parent) >= len(d.nodes) || .Dead in d.nodes[parent].flags || !core.KINDS[d.nodes[parent].kind].children {
		report(&p, "parent", 0, 0, "this node cannot hold children")
		return core.NONE_NODE, false
	}
	for up := parent; up != core.NONE_NODE && p.node_depth <= MAX_NODE_DEPTH; up = d.nodes[up].parent {
		p.node_depth += 1
	}
	nodes, props, exprs := len(d.nodes), len(d.props), len(d.exprs)
	last := d.nodes[parent].last_child
	statements(&p, parent, false)
	if p.errors == 0 && len(d.nodes) == nodes {
		report(&p, "empty", 0, 0, "nothing to add")
	}
	if p.errors > 0 {
		resize(&d.nodes, nodes)
		resize(&d.props, props)
		resize(&d.exprs, exprs)
		d.nodes[parent].last_child = last
		if last == core.NONE_NODE {
			d.nodes[parent].first_child = core.NONE_NODE
		} else {
			d.nodes[last].next = core.NONE_NODE
		}
		return core.NONE_NODE, false
	}
	d.revision += 1
	return core.Node_Id(nodes), true
}

parse_expr :: proc(d: ^core.Document, src: string) -> (core.Expr_Id, bool) {
	if d.nodes.allocator.procedure == nil {
		core.doc_init(d)
	}
	p: Parser
	parser_begin(&p, d, src, nil)
	defer delete(p.scratch)
	exprs := len(d.exprs)
	id, _ := expression(&p)
	if id == core.NONE_EXPR || p.errors > 0 || p.tok.kind != .Eof {
		resize(&d.exprs, exprs)
		return core.NONE_EXPR, false
	}
	return id, true
}

diags_clear :: proc(diags: ^[dynamic]core.Diag) {
	for x in diags {
		delete(x.message, diags.allocator)
	}
	clear(diags)
}

@(private)
parser_begin :: proc(p: ^Parser, d: ^core.Document, src: string, diags: ^[dynamic]core.Diag) {
	p.d = d
	p.src = src
	p.diags = diags
	p.last_error = max(u32)
	if diags != nil {
		if diags.allocator.procedure == nil {
			diags.allocator = context.allocator
		}
		p.allocator = diags.allocator
	}
	p.scratch.allocator = context.allocator
	if len(src) > MAX_SOURCE {
		p.src = ""
		report(p, "size", 0, 0, "the text is larger than 64 MB")
	}
	advance(p)
}

@(private)
report :: proc(p: ^Parser, code: string, begin, end: u32, format: string, args: ..any) {
	p.errors += 1
	if p.diags == nil || len(p.diags) >= MAX_PARSE_DIAGS || begin == p.last_error && p.errors > 1 {
		return
	}
	p.last_error = begin
	message := fmt.aprintf(format, ..args, allocator = p.allocator)
	append(p.diags, core.Diag{severity = .Error, node = p.node, begin = begin, end = max(begin, end), code = code, message = message})
}

@(private)
advance :: #force_inline proc(p: ^Parser) {
	p.prev_end = p.tok.end
	p.tok, p.pos = scan(p.src, p.pos)
	if p.tok.kind >= .Comment {
		advance_bad(p)
	}
}

@(private)
advance_bad :: proc(p: ^Parser) {
	for p.tok.kind >= .Comment {
		t := p.tok
		#partial switch t.kind {
		case .Comment:
			report(p, "comment", t.begin, t.end, "comments are not part of the language; put text in a note field")
		case .Bad_String:
			report(p, "string", t.begin, t.end, "this text is missing its closing quote")
			p.tok.kind = .String
			return
		case .Bad_Number:
			report(p, "number", t.begin, t.end, "'%s' is not a number; suffixes are p n u m k M G", clip(p.src[t.begin:t.end]))
			p.tok.kind = .Number
			p.tok.num = 0
			return
		case:
			report(p, "character", t.begin, t.end, "unexpected character")
		}
		p.tok, p.pos = scan(p.src, p.pos)
	}
}

@(private)
clip :: proc(s: string) -> string {
	return s[:min(len(s), 40)]
}

@(private)
token_text :: #force_inline proc(p: ^Parser) -> string {
	return p.src[p.tok.begin:p.tok.end]
}

@(private)
describe :: proc(p: ^Parser) -> string {
	return "the end of the text" if p.tok.kind == .Eof else clip(token_text(p))
}

@(private)
intern_hashed :: proc(p: ^Parser, h: u64, s: string) -> core.Str_Id {
	slot := &p.cache[h % CACHE_SIZE]
	if slot.hash == h && slot.id != core.NONE_STR && core.str(p.d, slot.id) == s {
		return slot.id
	}
	id := core.intern(p.d, s)
	slot^ = {h, id}
	return id
}

@(private)
string_id :: proc(p: ^Parser) -> core.Str_Id {
	t := p.tok
	end := t.end
	if end > t.begin + 1 && p.src[end - 1] == '"' {
		end -= 1
	}
	raw := p.src[t.begin + 1:max(end, t.begin + 1)]
	if !t.escaped {
		return core.intern(p.d, raw)
	}
	clear(&p.scratch)
	for i := 0; i < len(raw); i += 1 {
		c := raw[i]
		if c != '\\' || i + 1 >= len(raw) {
			append(&p.scratch, c)
			continue
		}
		i += 1
		switch raw[i] {
		case 'n':
			append(&p.scratch, '\n')
		case 't':
			append(&p.scratch, '\t')
		case 'r':
			append(&p.scratch, '\r')
		case 'x':
			if i + 2 < len(raw) {
				append(&p.scratch, hex_value(raw[i + 1]) << 4 | hex_value(raw[i + 2]))
				i += 2
			}
		case:
			append(&p.scratch, raw[i])
		}
	}
	return core.intern(p.d, string(p.scratch[:]))
}

@(private)
hex_value :: proc(c: u8) -> u8 {
	if is_digit(c) {
		return c - '0'
	}
	l := c | 0x20
	return l - 'a' + 10 if l >= 'a' && l <= 'f' else 0
}

@(private)
statements :: proc(p: ^Parser, parent: core.Node_Id, nested: bool) {
	for {
		#partial switch p.tok.kind {
		case .Eof:
			return
		case .Ident:
			statement(p, parent)
		case .R_Brace:
			if nested {
				return
			}
			report(p, "brace", p.tok.begin, p.tok.end, "there is no open {{ for this }}")
			advance(p)
		case:
			report(p, "statement", p.tok.begin, p.tok.end, "expected a kind such as box or part, found %s", describe(p))
			skip_junk(p)
		}
	}
}

@(private)
skip_junk :: proc(p: ^Parser) {
	advance(p)
	for {
		#partial switch p.tok.kind {
		case .Eof, .L_Brace, .R_Brace:
			if p.tok.kind != .L_Brace {
				return
			}
			skip_balanced(p)
		case .L_Paren, .L_Bracket:
			skip_balanced(p)
		case .Ident:
			if kind_here(p) != .None {
				return
			}
			advance(p)
		case:
			advance(p)
		}
	}
}

@(private)
skip_balanced :: proc(p: ^Parser) {
	depth := 0
	for p.tok.kind != .Eof {
		#partial switch p.tok.kind {
		case .L_Paren, .L_Brace, .L_Bracket:
			depth += 1
		case .R_Paren, .R_Brace, .R_Bracket:
			depth -= 1
		}
		advance(p)
		if depth <= 0 {
			return
		}
	}
}

@(private)
kind_here :: proc(p: ^Parser) -> core.Kind {
	kind := word_find(p.tok.hash, token_text(p)).kind
	return .None if kind == .Root else kind
}

@(private)
next_char :: #force_inline proc(p: ^Parser) -> u8 {
	i := skip_space(p.src, p.pos)
	return p.src[i] if i < len(p.src) else 0
}

@(private)
unknown_statement :: proc(p: ^Parser) {
	begin, end := p.tok.begin, p.tok.end
	word := token_text(p)
	best := suggest_kind(word)
	follow := next_char(p)
	switch {
	case follow == '=':
		report(p, "assign", begin, end, "write 'let %s(...)' or 'param %s(...)' to define a value", clip(word), clip(word))
	case best != "":
		report(p, "kind", begin, end, "unknown kind '%s'; did you mean '%s'?", clip(word), best)
	case:
		report(p, "kind", begin, end, "unknown kind '%s'", clip(word))
	}
	advance(p)
	if p.tok.kind == .Ident && kind_here(p) == .None || p.tok.kind == .String {
		advance(p)
	}
	if p.tok.kind == .L_Paren {
		skip_balanced(p)
	}
	if p.tok.kind == .L_Brace {
		skip_balanced(p)
	}
	if p.tok.kind != .Ident && p.tok.kind != .R_Brace && p.tok.kind != .Eof {
		skip_junk(p)
	}
}

@(private)
statement :: proc(p: ^Parser, parent: core.Node_Id) {
	kind := kind_here(p)
	if kind == .None {
		unknown_statement(p)
		return
	}
	d := p.d
	outer := p.node
	defer p.node = outer
	begin := p.tok.begin
	id := core.Node_Id(len(d.nodes))
	p.node = id
	append(&d.nodes, core.Node{kind = kind, src_begin = begin, parent = parent})
	up := &d.nodes[parent]
	if up.last_child == core.NONE_NODE {
		up.first_child = id
	} else {
		d.nodes[id].prev = up.last_child
		d.nodes[up.last_child].next = id
	}
	up.last_child = id
	info := &core.KINDS[kind]
	advance(p)
	if p.tok.kind == .Ident || p.tok.kind == .String {
		if info.named {
			d.nodes[id].name = name_id(p)
			advance(p)
		} else if p.tok.kind == .String || next_char(p) == '(' && kind_here(p) == .None {
			report(p, "name", p.tok.begin, p.tok.end, "%s does not take a name", info.word)
			advance(p)
		}
	}
	if p.tok.kind == .L_Paren {
		arguments(p, id, kind)
	}
	if p.tok.kind == .L_Brace {
		open := p.tok
		if !info.children {
			report(p, "children", open.begin, open.end, "%s cannot hold children", info.word)
			skip_balanced(p)
		} else if p.node_depth >= MAX_NODE_DEPTH {
			report(p, "depth", open.begin, open.end, "nested more than %d levels deep", MAX_NODE_DEPTH)
			skip_balanced(p)
		} else {
			advance(p)
			p.node_depth += 1
			statements(p, id, true)
			p.node_depth -= 1
			if p.tok.kind == .R_Brace {
				advance(p)
			} else {
				report(p, "brace", open.begin, open.end, "this {{ is never closed")
			}
		}
	}
	d.nodes[id].src_end = p.prev_end
}

@(private)
name_id :: proc(p: ^Parser) -> core.Str_Id {
	if p.tok.kind == .String {
		return string_id(p)
	}
	return intern_hashed(p, p.tok.hash, token_text(p))
}

@(private)
add_prop :: #force_inline proc(d: ^core.Document, node: core.Node_Id, last: core.Prop_Id, key: core.Key, expr: core.Expr_Id) -> core.Prop_Id {
	id := core.Prop_Id(len(d.props))
	append(&d.props, core.Prop{key = key, expr = expr})
	if last == core.NONE_PROP {
		d.nodes[node].first_prop = id
	} else {
		d.props[last].next = id
	}
	return id
}

@(private)
add_argument_node :: proc(p: ^Parser, parent: core.Node_Id, name: core.Str_Id, expr: core.Expr_Id, begin: u32) {
	d := p.d
	id := core.Node_Id(len(d.nodes))
	append(&d.nodes, core.Node{kind = .Param, name = name, src_begin = begin, src_end = p.prev_end})
	core.link_child(d, parent, id)
	add_prop(d, id, core.NONE_PROP, .Value, expr)
}

@(private)
arguments :: proc(p: ^Parser, node: core.Node_Id, kind: core.Kind) {
	open := p.tok
	info := &core.KINDS[kind]
	free_names := kind == .Use || kind == .Def
	last := core.NONE_PROP
	seen: bit_set[core.Key;u128]
	positional := 0
	advance(p)
	for {
		#partial switch p.tok.kind {
		case .R_Paren:
			advance(p)
			return
		case .Eof, .L_Brace, .R_Brace:
			report(p, "paren", open.begin, open.end, "this ( is never closed")
			return
		case .Comma:
			report(p, "argument", p.tok.begin, p.tok.end, "expected a value before this comma")
			advance(p)
			continue
		}
		begin := p.tok
		key := core.Key.None
		name := core.NONE_STR
		named, usable := false, true
		if p.tok.kind == .Ident && assign_follows(p) {
			word := token_text(p)
			key = word_find(p.tok.hash, word).key
			named = true
			if field_slots[kind][key] < 0 || key == .None {
				key = .None
				if free_names {
					name = intern_hashed(p, p.tok.hash, word)
				} else {
					unknown_field(p, info, word)
					usable = false
				}
			}
			advance(p)
			advance(p)
		} else if positional < len(info.fields) {
			key = info.fields[positional].key
			positional += 1
		} else if kind != .Use {
			if len(info.fields) == 0 {
				report(p, "argument", begin.begin, begin.end, "%s takes no unnamed values", info.word)
			} else {
				report(p, "argument", begin.begin, begin.end, "%s takes at most %d unnamed values; write key=value", info.word, len(info.fields))
			}
			usable = false
		}
		value := raw_text_value(p, kind, key)
		if value == core.NONE_EXPR {
			value, _ = expression(p)
		}
		if value == core.NONE_EXPR {
			recover_argument(p)
		} else if usable && key == .None {
			add_argument_node(p, node, name, value, begin.begin)
		} else if usable && key in seen {
			report(p, "duplicate", begin.begin, begin.end, "%s is given twice", core.KEY_WORDS[key])
		} else if usable {
			seen += {key}
			last = add_prop(p.d, node, last, key, value)
		}
		#partial switch p.tok.kind {
		case .Comma:
			advance(p)
		case .R_Paren, .Eof, .L_Brace, .R_Brace:
		case:
			if starts_line(p) && p.tok.kind == .Ident && kind_here(p) != .None {
				report(p, "paren", open.begin, open.end, "this ( is never closed")
				return
			}
			if value != core.NONE_EXPR {
				report(p, "argument", p.tok.begin, p.tok.end, "expected , or ) but found %s", describe(p))
				if p.tok.kind == .Ident && assign_follows(p) {
					continue
				}
			}
			recover_argument(p)
			if p.tok.kind == .Comma {
				advance(p)
			}
		}
	}
}

@(private)
starts_line :: proc(p: ^Parser) -> bool {
	for i := int(p.tok.begin) - 1; i >= 0 && is_space(p.src[i]); i -= 1 {
		if p.src[i] == '\n' {
			return true
		}
	}
	return false
}

@(private)
assign_follows :: #force_inline proc(p: ^Parser) -> bool {
	i := skip_space(p.src, p.pos)
	return i < len(p.src) && p.src[i] == '=' && !(i + 1 < len(p.src) && p.src[i + 1] == '=')
}

@(private)
unknown_field :: proc(p: ^Parser, info: ^core.Kind_Info, word: string) {
	c := closest_make(word)
	for f in info.fields {
		closest_try(&c, core.KEY_WORDS[f.key])
	}
	for f in core.UNIVERSAL {
		closest_try(&c, core.KEY_WORDS[f.key])
	}
	if c.best != "" {
		report(p, "field", p.tok.begin, p.tok.end, "%s has no field '%s'; did you mean '%s'?", info.word, clip(word), c.best)
		return
	}
	list: [dynamic]u8
	list.allocator = context.allocator
	defer delete(list)
	for f in info.fields {
		if len(list) > 0 {
			append(&list, ", ")
		}
		append(&list, core.KEY_WORDS[f.key])
	}
	if len(list) == 0 {
		append(&list, "at, rot, scale, mat, note")
	}
	report(p, "field", p.tok.begin, p.tok.end, "%s has no field '%s'; it has %s", info.word, clip(word), string(list[:]))
}

@(private)
raw_text_value :: proc(p: ^Parser, kind: core.Kind, key: core.Key) -> core.Expr_Id {
	if p.tok.kind != .Number || key == .None {
		return core.NONE_EXPR
	}
	field := field_ptr(kind, key)
	if field == nil || field.type != .Text && field.type != .Name {
		return core.NONE_EXPR
	}
	follow := next_char(p)
	if follow != ',' && follow != ')' {
		return core.NONE_EXPR
	}
	id := core.intern(p.d, token_text(p))
	advance(p)
	return core.add_expr(p.d, {op = .Str, str = id})
}

@(private)
recover_argument :: proc(p: ^Parser) {
	for {
		#partial switch p.tok.kind {
		case .Comma, .R_Paren, .Eof, .L_Brace, .R_Brace:
			return
		case .L_Paren, .L_Bracket:
			skip_balanced(p)
		case:
			advance(p)
		}
	}
}

@(private)
expr_error :: proc(p: ^Parser) -> (core.Expr_Id, int) {
	report(p, "expression", p.tok.begin, p.tok.end, "expected a value but found %s", describe(p))
	return core.NONE_EXPR, 0
}

@(private)
new_expr :: #force_inline proc(p: ^Parser, e: core.Expr) -> core.Expr_Id {
	id := core.Expr_Id(len(p.d.exprs))
	append(&p.d.exprs, e)
	return id
}

@(private)
expression :: proc(p: ^Parser) -> (id: core.Expr_Id, height: int) {
	if p.expr_depth >= MAX_EXPR_DEPTH {
		report(p, "depth", p.tok.begin, p.tok.end, "this expression is nested too deeply")
		return core.NONE_EXPR, 0
	}
	p.expr_depth += 1
	defer p.expr_depth -= 1
	id, height = binary(p, 1)
	if id == core.NONE_EXPR || p.tok.kind != .Question {
		return
	}
	advance(p)
	yes, yes_height := expression(p)
	if yes == core.NONE_EXPR {
		return yes, 0
	}
	if p.tok.kind != .Colon {
		report(p, "expression", p.tok.begin, p.tok.end, "expected : in cond ? a : b")
		return core.NONE_EXPR, 0
	}
	advance(p)
	no, no_height := expression(p)
	if no == core.NONE_EXPR {
		return no, 0
	}
	return new_expr(p, {op = .Select, a = id, b = yes, c = no}), 1 + max(height, yes_height, no_height)
}

@(private)
binary_op :: #force_inline proc "contextless" (kind: Token_Kind) -> (op: core.Expr_Op, level: int) {
	#partial switch kind {
	case .Or:
		return .Or, 1
	case .And:
		return .And, 2
	case .Eq:
		return .Eq, 3
	case .Ne:
		return .Ne, 3
	case .Lt:
		return .Lt, 4
	case .Le:
		return .Le, 4
	case .Gt:
		return .Gt, 4
	case .Ge:
		return .Ge, 4
	case .Plus:
		return .Add, 5
	case .Minus:
		return .Sub, 5
	case .Star:
		return .Mul, 6
	case .Slash:
		return .Div, 6
	case .Percent:
		return .Mod, 6
	}
	return .None, 0
}

@(private)
binary :: proc(p: ^Parser, floor: int) -> (id: core.Expr_Id, height: int) {
	id, height = unary(p)
	if id == core.NONE_EXPR {
		return
	}
	for {
		op, level := binary_op(p.tok.kind)
		if level < floor || op == .None {
			return
		}
		at := p.tok
		advance(p)
		right, right_height := binary(p, level + 1)
		if right == core.NONE_EXPR {
			return right, 0
		}
		id = new_expr(p, {op = op, a = id, b = right})
		height = 1 + max(height, right_height)
		if height > MAX_EXPR_HEIGHT {
			report(p, "depth", at.begin, at.end, "this expression is too long")
			return core.NONE_EXPR, 0
		}
	}
}

@(private)
unary :: proc(p: ^Parser) -> (id: core.Expr_Id, height: int) {
	if p.tok.kind != .Minus && p.tok.kind != .Not && p.tok.kind != .Plus {
		return power(p)
	}
	if p.expr_depth >= MAX_EXPR_DEPTH {
		report(p, "depth", p.tok.begin, p.tok.end, "this expression is nested too deeply")
		return core.NONE_EXPR, 0
	}
	sign := p.tok.kind
	advance(p)
	literal := p.tok.kind == .Number
	p.expr_depth += 1
	id, height = unary(p)
	p.expr_depth -= 1
	if id == core.NONE_EXPR || sign == .Plus {
		return
	}
	if sign == .Minus && literal && p.d.exprs[id].op == .Num {
		p.d.exprs[id].num = -p.d.exprs[id].num
		return
	}
	return new_expr(p, {op = .Neg if sign == .Minus else .Not, a = id}), height + 1
}

@(private)
power :: proc(p: ^Parser) -> (id: core.Expr_Id, height: int) {
	id, height = postfix(p)
	if id == core.NONE_EXPR || p.tok.kind != .Caret {
		return
	}
	if p.expr_depth >= MAX_EXPR_DEPTH {
		report(p, "depth", p.tok.begin, p.tok.end, "this expression is nested too deeply")
		return core.NONE_EXPR, 0
	}
	advance(p)
	p.expr_depth += 1
	exponent, exponent_height := unary(p)
	p.expr_depth -= 1
	if exponent == core.NONE_EXPR {
		return exponent, 0
	}
	return new_expr(p, {op = .Pow, a = id, b = exponent}), 1 + max(height, exponent_height)
}

@(private)
pin_follows :: #force_inline proc(p: ^Parser) -> bool {
	if p.pos + 1 >= len(p.src) || p.src[p.pos] != '.' {
		return false
	}
	c := p.src[p.pos + 1]
	return is_word_char(c) || c == '"'
}

@(private)
pin_name :: proc(p: ^Parser) -> core.Str_Id {
	p.pos += 1
	if p.src[p.pos] == '"' {
		advance(p)
		id := string_id(p)
		advance(p)
		return id
	}
	begin := p.pos
	i := begin
	for i < len(p.src) && is_word_char(p.src[i]) {
		i += 1
	}
	if i < len(p.src) && (p.src[i] == '+' || p.src[i] == '-') {
		k := skip_space(p.src, i + 1)
		if k >= len(p.src) || p.src[k] == ',' || p.src[k] == ']' {
			i += 1
		}
	}
	p.tok.end = u32(i)
	p.pos = i
	name := p.src[begin:i]
	advance(p)
	return intern_hashed(p, hash_text(name), name)
}

@(private)
postfix :: proc(p: ^Parser) -> (id: core.Expr_Id, height: int) {
	id, height = primary(p)
	for id != core.NONE_EXPR && p.tok.kind == .L_Bracket {
		advance(p)
		index, index_height := expression(p)
		if index == core.NONE_EXPR {
			return index, 0
		}
		if p.tok.kind != .R_Bracket {
			report(p, "expression", p.tok.begin, p.tok.end, "expected ] but found %s", describe(p))
			return core.NONE_EXPR, 0
		}
		id, height = component(p, new_expr(p, {op = .Index, a = id, b = index}), 1 + max(height, index_height))
		if height > MAX_EXPR_HEIGHT {
			report(p, "depth", p.tok.begin, p.tok.end, "this expression is too long")
			return core.NONE_EXPR, 0
		}
	}
	return
}

@(private)
component :: proc(p: ^Parser, base: core.Expr_Id, height: int) -> (core.Expr_Id, int) {
	if !pin_follows(p) {
		advance(p)
		return base, height
	}
	at := p.tok
	name := core.str(p.d, pin_name(p))
	index := -1
	switch name {
	case "x":
		index = 0
	case "y":
		index = 1
	case "z":
		index = 2
	}
	if index < 0 {
		report(p, "expression", at.begin, at.end, "only .x .y and .z can follow a value")
		return core.NONE_EXPR, 0
	}
	n := new_expr(p, {op = .Num, num = f64(index)})
	return new_expr(p, {op = .Index, a = base, b = n}), height + 1
}

@(private)
primary :: proc(p: ^Parser) -> (id: core.Expr_Id, height: int) {
	t := p.tok
	#partial switch t.kind {
	case .Number:
		advance(p)
		return new_expr(p, {op = .Num, num = t.num}), 1
	case .String:
		name := string_id(p)
		if pin_follows(p) {
			pin := pin_name(p)
			a := new_expr(p, {op = .Str, str = pin})
			return new_expr(p, {op = .Pin, str = name, a = a}), 2
		}
		advance(p)
		return new_expr(p, {op = .Str, str = name}), 1
	case .Ident:
		word := token_text(p)
		if word == "true" || word == "false" {
			advance(p)
			return new_expr(p, {op = .Bool, num = 1 if word == "true" else 0}), 1
		}
		name := intern_hashed(p, t.hash, word)
		if pin_follows(p) {
			pin := pin_name(p)
			a := new_expr(p, {op = .Str, str = pin})
			return new_expr(p, {op = .Pin, str = name, a = a}), 2
		}
		advance(p)
		if p.tok.kind != .L_Paren || !is_word_start(word[0]) {
			return new_expr(p, {op = .Ident, str = name}), 1
		}
		first, count, tallest, ok := sequence(p, .R_Paren)
		if !ok {
			return core.NONE_EXPR, 0
		}
		advance(p)
		return new_expr(p, {op = .Call, str = name, a = first, num = f64(count)}), tallest + 1
	case .L_Paren:
		advance(p)
		id, height = expression(p)
		if id == core.NONE_EXPR {
			return
		}
		if p.tok.kind != .R_Paren {
			report(p, "expression", p.tok.begin, p.tok.end, "expected ) but found %s", describe(p))
			return core.NONE_EXPR, 0
		}
		return component(p, id, height)
	case .L_Bracket:
		first, count, tallest, ok := sequence(p, .R_Bracket)
		if !ok {
			return core.NONE_EXPR, 0
		}
		return component(p, new_expr(p, {op = .Vec, a = first, num = f64(count)}), tallest + 1)
	}
	return expr_error(p)
}

@(private)
sequence :: proc(p: ^Parser, close: Token_Kind) -> (first: core.Expr_Id, count: int, tallest: int, ok: bool) {
	open := p.tok
	advance(p)
	last := core.NONE_EXPR
	for p.tok.kind != close {
		if p.tok.kind == .Eof || p.tok.kind == .L_Brace || p.tok.kind == .R_Brace {
			report(p, "bracket", open.begin, open.end, "this %s is never closed", p.src[open.begin:open.end])
			return
		}
		id, height := expression(p)
		if id == core.NONE_EXPR {
			return
		}
		if last == core.NONE_EXPR {
			first = id
		} else {
			p.d.exprs[last].next = id
		}
		last = id
		count += 1
		tallest = max(tallest, height)
		if p.tok.kind == .Comma {
			advance(p)
		} else if p.tok.kind != close {
			report(p, "bracket", p.tok.begin, p.tok.end, "expected , or %s but found %s", "]" if close == .R_Bracket else ")", describe(p))
			return
		}
	}
	return first, count, tallest, true
}
