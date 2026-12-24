package lang

import "z:core"

INDENT :: 2
WRAP :: 100

@(private)
Printer :: struct {
	d:          ^core.Document,
	out:        [dynamic]u8,
	line:       int,
	hang:       int,
	electrical: bool,
}

print :: proc(d: ^core.Document, allocator := context.allocator) -> string {
	p := Printer {
		d   = d,
		out = make([dynamic]u8, 0, len(d.nodes) * 32 + 64, allocator),
	}
	if len(d.nodes) <= int(core.ROOT) {
		return string(p.out[:])
	}
	previous := core.NONE_NODE
	for c := d.nodes[core.ROOT].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		if previous != core.NONE_NODE && (is_block(d, previous) || is_block(d, c) || group_of(d, previous) != group_of(d, c)) {
			append(&p.out, '\n')
		}
		write_node(&p, c, 0)
		append(&p.out, '\n')
		previous = c
	}
	return string(p.out[:])
}

print_node :: proc(d: ^core.Document, id: core.Node_Id, allocator := context.allocator) -> string {
	if id == core.ROOT {
		return print(d, allocator)
	}
	p := Printer {
		d   = d,
		out = make([dynamic]u8, 0, 128, allocator),
	}
	if id != core.NONE_NODE && int(id) < len(d.nodes) {
		write_node(&p, id, 0)
	}
	return string(p.out[:])
}

print_expr :: proc(d: ^core.Document, e: core.Expr_Id, allocator := context.allocator) -> string {
	p := Printer {
		d   = d,
		out = make([dynamic]u8, 0, 32, allocator),
	}
	p.hang = -1
	write_expr(&p, e, 0)
	return string(p.out[:])
}

@(private)
is_block :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	n := &d.nodes[id]
	if n.kind == .Use {
		return first_body(d, id) != core.NONE_NODE
	}
	return n.first_child != core.NONE_NODE
}

@(private)
group_of :: proc(d: ^core.Document, id: core.Node_Id) -> core.Kind {
	kind := d.nodes[id].kind
	return .Param if kind == .Let else kind
}

@(private)
is_argument :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	n := &d.nodes[id]
	if n.kind != .Param || n.first_prop == core.NONE_PROP {
		return false
	}
	p := &d.props[n.first_prop]
	if p.key != .Value || p.next != core.NONE_PROP {
		return false
	}
	name := core.str(d, n.name)
	if name == "" {
		return true
	}
	key := word_find(hash_text(name), name).key
	return is_bare_word(name) && is_word_start(name[0]) && (key == .None || field_slots[core.Kind.Use][key] < 0)
}

@(private)
first_body :: proc(d: ^core.Document, id: core.Node_Id) -> core.Node_Id {
	c := d.nodes[id].first_child
	if d.nodes[id].kind == .Use {
		for c != core.NONE_NODE && is_argument(d, c) {
			c = d.nodes[c].next
		}
	}
	return c
}

@(private)
newline :: proc(p: ^Printer, column: int) {
	append(&p.out, '\n')
	p.line = len(p.out)
	for _ in 0 ..< column {
		append(&p.out, ' ')
	}
}

@(private)
separate :: proc(p: ^Printer) {
	append(&p.out, ',')
	if p.hang >= 0 && len(p.out) - p.line > WRAP {
		newline(p, p.hang)
	} else {
		append(&p.out, ' ')
	}
}

@(private)
write_word :: proc(p: ^Printer, s: string) {
	if is_bare_word(s) {
		append(&p.out, s)
	} else {
		write_text(p, s)
	}
}

@(private)
write_text :: proc(p: ^Printer, s: string) {
	HEX := "0123456789abcdef"
	append(&p.out, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"', '\\':
			append(&p.out, '\\', c)
		case '\n':
			append(&p.out, "\\n")
		case '\t':
			append(&p.out, "\\t")
		case '\r':
			append(&p.out, "\\r")
		case 0 ..< 32, 127:
			append(&p.out, '\\', 'x', HEX[c >> 4], HEX[c & 15])
		case:
			append(&p.out, c)
		}
	}
	append(&p.out, '"')
}

@(private)
write_node :: proc(p: ^Printer, id: core.Node_Id, column: int) {
	d := p.d
	n := &d.nodes[id]
	info := &core.KINDS[n.kind]
	p.line = len(p.out)
	for _ in 0 ..< column {
		append(&p.out, ' ')
	}
	append(&p.out, info.word)
	if n.name != core.NONE_STR {
		append(&p.out, ' ')
		write_word(p, core.str(d, n.name))
	}
	p.hang = column + INDENT * 2
	write_arguments(p, id, info)
	body := first_body(d, id)
	if body == core.NONE_NODE {
		if info.children && n.kind != .Use {
			append(&p.out, " {}")
		}
		return
	}
	append(&p.out, " {\n")
	for c := body; c != core.NONE_NODE; c = d.nodes[c].next {
		write_node(p, c, column + INDENT)
		append(&p.out, '\n')
	}
	for _ in 0 ..< column {
		append(&p.out, ' ')
	}
	append(&p.out, '}')
}

@(private)
positional_limit :: proc(info: ^core.Kind_Info) -> int {
	if len(info.fields) == 0 || !info.fields[0].req {
		return 0
	}
	required := 0
	for f in info.fields {
		required += 1 if f.req else 0
	}
	if required > 1 && len(core.KEY_WORDS[info.fields[0].key]) <= 2 {
		return 0
	}
	if len(info.fields) > 1 && info.fields[1].req && info.fields[1].type == .Points2 {
		return 2
	}
	return 1
}

@(private)
write_arguments :: proc(p: ^Printer, id: core.Node_Id, info: ^core.Kind_Info) {
	d := p.d
	n := &d.nodes[id]
	limit := positional_limit(info)
	index := 0
	open := false
	if n.kind == .Use {
		for c := n.first_child; c != core.NONE_NODE && is_argument(d, c); c = d.nodes[c].next {
			if open {
				separate(p)
			} else {
				append(&p.out, '(')
			}
			open = true
			if d.nodes[c].name != core.NONE_STR {
				append(&p.out, core.str(d, d.nodes[c].name))
				append(&p.out, '=')
			}
			write_expr(p, d.props[d.nodes[c].first_prop].expr, 0)
		}
	}
	for q := n.first_prop; q != core.NONE_PROP; q = d.props[q].next {
		prop := &d.props[q]
		if open {
			separate(p)
		} else {
			append(&p.out, '(')
		}
		open = true
		if index >= limit || info.fields[index].key != prop.key {
			limit = 0
			append(&p.out, core.KEY_WORDS[prop.key])
			append(&p.out, '=')
		}
		index += 1
		p.electrical = info.category == .Electronics && (prop.key == .Value || prop.key == .Freq)
		field := field_ptr(n.kind, prop.key)
		value := &d.exprs[prop.expr]
		plain := field != nil && (field.type == .Text || field.type == .Name) && value.op == .Num
		if plain {
			append(&p.out, '(')
		}
		write_expr(p, prop.expr, 0)
		if plain {
			append(&p.out, ')')
		}
		p.electrical = false
	}
	if open {
		append(&p.out, ')')
	}
}

@(private)
OP_TEXT := #partial [core.Expr_Op]string {
	.Add = " + ",
	.Sub = " - ",
	.Mul = "*",
	.Div = "/",
	.Mod = "%",
	.Pow = "^",
	.Lt  = " < ",
	.Le  = " <= ",
	.Gt  = " > ",
	.Ge  = " >= ",
	.Eq  = " == ",
	.Ne  = " != ",
	.And = " && ",
	.Or  = " || ",
}

@(private)
LEVEL_SELECT :: 0
@(private)
LEVEL_UNARY :: 7
@(private)
LEVEL_POWER :: 8
@(private)
LEVEL_POSTFIX :: 9

@(private)
expr_level :: proc(e: ^core.Expr) -> int {
	switch e.op {
	case .Select:
		return LEVEL_SELECT
	case .Or:
		return 1
	case .And:
		return 2
	case .Eq, .Ne:
		return 3
	case .Lt, .Le, .Gt, .Ge:
		return 4
	case .Add, .Sub:
		return 5
	case .Mul, .Div, .Mod:
		return 6
	case .Neg, .Not:
		return LEVEL_UNARY
	case .Num:
		return LEVEL_UNARY if transmute(u64)e.num >> 63 != 0 else LEVEL_POSTFIX
	case .Pow:
		return LEVEL_POWER
	case .None, .Str, .Bool, .Ident, .Pin, .Vec, .Call, .Index:
		return LEVEL_POSTFIX
	}
	return LEVEL_POSTFIX
}

@(private)
write_expr :: proc(p: ^Printer, id: core.Expr_Id, floor: int) {
	d := p.d
	if id == core.NONE_EXPR || int(id) >= len(d.exprs) {
		append(&p.out, '0')
		return
	}
	e := &d.exprs[id]
	level := expr_level(e)
	wrapped := level < floor
	if wrapped {
		append(&p.out, '(')
	}
	switch e.op {
	case .None:
		append(&p.out, '0')
	case .Num:
		append_number(&p.out, e.num, p.electrical)
	case .Str:
		write_text(p, core.str(d, e.str))
	case .Bool:
		append(&p.out, "true" if e.num != 0 else "false")
	case .Ident:
		write_word(p, core.str(d, e.str))
	case .Pin:
		write_word(p, core.str(d, e.str))
		append(&p.out, '.')
		pin := core.str(d, d.exprs[e.a].str)
		if is_bare_pin(pin) {
			append(&p.out, pin)
		} else {
			write_text(p, pin)
		}
	case .Vec:
		append(&p.out, '[')
		write_list(p, e.a)
		append(&p.out, ']')
	case .Call:
		append(&p.out, core.str(d, e.str))
		append(&p.out, '(')
		write_list(p, e.a)
		append(&p.out, ')')
	case .Neg:
		append(&p.out, '-')
		if d.exprs[e.a].op == .Num {
			append(&p.out, '(')
			write_expr(p, e.a, 0)
			append(&p.out, ')')
		} else {
			write_expr(p, e.a, LEVEL_UNARY)
		}
	case .Not:
		append(&p.out, '!')
		write_expr(p, e.a, LEVEL_UNARY)
	case .Pow:
		write_expr(p, e.a, LEVEL_POSTFIX)
		append(&p.out, '^')
		write_expr(p, e.b, LEVEL_UNARY)
	case .Index:
		write_expr(p, e.a, LEVEL_POSTFIX)
		append(&p.out, '[')
		write_expr(p, e.b, 0)
		append(&p.out, ']')
	case .Select:
		write_expr(p, e.a, 1)
		append(&p.out, " ? ")
		write_expr(p, e.b, 0)
		append(&p.out, " : ")
		write_expr(p, e.c, 0)
	case .Add, .Sub, .Mul, .Div, .Mod, .Lt, .Le, .Gt, .Ge, .Eq, .Ne, .And, .Or:
		write_expr(p, e.a, level)
		append(&p.out, OP_TEXT[e.op])
		write_expr(p, e.b, level + 1)
	}
	if wrapped {
		append(&p.out, ')')
	}
}

@(private)
write_list :: proc(p: ^Printer, first: core.Expr_Id) {
	d := p.d
	for x := first; x != core.NONE_EXPR; x = d.exprs[x].next {
		if x != first {
			separate(p)
		}
		write_expr(p, x, 0)
	}
}
