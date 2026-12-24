package core

import "core:hash"
import "core:strings"

Node_Id :: distinct u32
Expr_Id :: distinct u32
Prop_Id :: distinct u32
Str_Id :: distinct u32

NONE_NODE :: Node_Id(0)
NONE_EXPR :: Expr_Id(0)
NONE_PROP :: Prop_Id(0)
NONE_STR :: Str_Id(0)
ROOT :: Node_Id(1)

Node_Flag :: enum u16 {
	Hidden,
	Locked,
	Dead,
}
Node_Flags :: bit_set[Node_Flag;u16]

Node :: struct {
	kind:        Kind,
	flags:       Node_Flags,
	name:        Str_Id,
	parent:      Node_Id,
	first_child: Node_Id,
	last_child:  Node_Id,
	next:        Node_Id,
	prev:        Node_Id,
	first_prop:  Prop_Id,
	src_begin:   u32,
	src_end:     u32,
}

Prop :: struct {
	key:  Key,
	_:    u16,
	expr: Expr_Id,
	next: Prop_Id,
}

Expr_Op :: enum u8 {
	None,
	Num,
	Str,
	Bool,
	Ident,
	Pin,
	Vec,
	Neg,
	Not,
	Add,
	Sub,
	Mul,
	Div,
	Mod,
	Pow,
	Lt,
	Le,
	Gt,
	Ge,
	Eq,
	Ne,
	And,
	Or,
	Select,
	Call,
	Index,
}

Expr :: struct {
	num:  f64,
	op:   Expr_Op,
	_:    [3]u8,
	str:  Str_Id,
	a:    Expr_Id,
	b:    Expr_Id,
	c:    Expr_Id,
	next: Expr_Id,
}

Document :: struct {
	nodes:    [dynamic]Node,
	props:    [dynamic]Prop,
	exprs:    [dynamic]Expr,
	text:     [dynamic]u8,
	interned: map[u64]Str_Id,
	revision: u64,
}

doc_init :: proc(d: ^Document, allocator := context.allocator) {
	d.nodes = make([dynamic]Node, 0, 256, allocator)
	d.props = make([dynamic]Prop, 0, 512, allocator)
	d.exprs = make([dynamic]Expr, 0, 1024, allocator)
	d.text = make([dynamic]u8, 0, 4096, allocator)
	d.interned = make(map[u64]Str_Id, 256, allocator)
	append(&d.nodes, Node{})
	append(&d.nodes, Node{kind = .Root})
	append(&d.props, Prop{})
	append(&d.exprs, Expr{})
	append(&d.text, 0, 0, 0, 0)
	d.revision = 1
}

doc_destroy :: proc(d: ^Document) {
	delete(d.nodes)
	delete(d.props)
	delete(d.exprs)
	delete(d.text)
	delete(d.interned)
	d^ = {}
}

doc_clone :: proc(src: ^Document, allocator := context.allocator) -> (d: Document) {
	d.nodes = make([dynamic]Node, len(src.nodes), allocator)
	d.props = make([dynamic]Prop, len(src.props), allocator)
	d.exprs = make([dynamic]Expr, len(src.exprs), allocator)
	d.text = make([dynamic]u8, len(src.text), allocator)
	copy(d.nodes[:], src.nodes[:])
	copy(d.props[:], src.props[:])
	copy(d.exprs[:], src.exprs[:])
	copy(d.text[:], src.text[:])
	d.interned = make(map[u64]Str_Id, len(src.interned) * 2, allocator)
	for k, v in src.interned {
		d.interned[k] = v
	}
	d.revision = src.revision
	return
}

intern :: proc(d: ^Document, s: string) -> Str_Id {
	if len(s) == 0 {
		return NONE_STR
	}
	h := hash.fnv64a(transmute([]u8)s)
	for {
		id, found := d.interned[h]
		if !found {
			break
		}
		if str(d, id) == s {
			return id
		}
		h += 1
	}
	id := Str_Id(len(d.text))
	n := u32(len(s))
	append(&d.text, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24))
	append(&d.text, s)
	d.interned[h] = id
	return id
}

str :: proc(d: ^Document, id: Str_Id) -> string {
	if id == NONE_STR {
		return ""
	}
	i := int(id)
	n := int(d.text[i]) | int(d.text[i + 1]) << 8 | int(d.text[i + 2]) << 16 | int(d.text[i + 3]) << 24
	return string(d.text[i + 4:i + 4 + n])
}

add_node :: proc(d: ^Document, parent: Node_Id, kind: Kind, name := "") -> Node_Id {
	id := Node_Id(len(d.nodes))
	append(&d.nodes, Node{kind = kind, name = intern(d, name)})
	link_child(d, parent, id)
	d.revision += 1
	return id
}

link_child :: proc(d: ^Document, parent, id: Node_Id, before := NONE_NODE) {
	n := &d.nodes[id]
	p := &d.nodes[parent]
	n.parent = parent
	if before == NONE_NODE {
		n.prev = p.last_child
		n.next = NONE_NODE
		if p.last_child != NONE_NODE {
			d.nodes[p.last_child].next = id
		} else {
			p.first_child = id
		}
		p.last_child = id
		return
	}
	b := &d.nodes[before]
	n.next = before
	n.prev = b.prev
	if b.prev != NONE_NODE {
		d.nodes[b.prev].next = id
	} else {
		p.first_child = id
	}
	b.prev = id
}

unlink_node :: proc(d: ^Document, id: Node_Id) {
	n := &d.nodes[id]
	if n.parent == NONE_NODE {
		return
	}
	p := &d.nodes[n.parent]
	if n.prev != NONE_NODE {
		d.nodes[n.prev].next = n.next
	} else {
		p.first_child = n.next
	}
	if n.next != NONE_NODE {
		d.nodes[n.next].prev = n.prev
	} else {
		p.last_child = n.prev
	}
	n.parent = NONE_NODE
	n.next = NONE_NODE
	n.prev = NONE_NODE
}

remove_node :: proc(d: ^Document, id: Node_Id) {
	if id == NONE_NODE || id == ROOT {
		return
	}
	unlink_node(d, id)
	mark_dead(d, id)
	d.revision += 1
}

@(private)
mark_dead :: proc(d: ^Document, id: Node_Id) {
	d.nodes[id].flags += {.Dead}
	for c := d.nodes[id].first_child; c != NONE_NODE; c = d.nodes[c].next {
		mark_dead(d, c)
	}
}

get_prop :: proc(d: ^Document, id: Node_Id, key: Key) -> Expr_Id {
	for p := d.nodes[id].first_prop; p != NONE_PROP; p = d.props[p].next {
		if d.props[p].key == key {
			return d.props[p].expr
		}
	}
	return NONE_EXPR
}

set_prop :: proc(d: ^Document, id: Node_Id, key: Key, expr: Expr_Id) {
	last := NONE_PROP
	for p := d.nodes[id].first_prop; p != NONE_PROP; p = d.props[p].next {
		if d.props[p].key == key {
			d.props[p].expr = expr
			d.revision += 1
			return
		}
		last = p
	}
	np := Prop_Id(len(d.props))
	append(&d.props, Prop{key = key, expr = expr})
	if last == NONE_PROP {
		d.nodes[id].first_prop = np
	} else {
		d.props[last].next = np
	}
	d.revision += 1
}

unset_prop :: proc(d: ^Document, id: Node_Id, key: Key) {
	last := NONE_PROP
	for p := d.nodes[id].first_prop; p != NONE_PROP; p = d.props[p].next {
		if d.props[p].key == key {
			if last == NONE_PROP {
				d.nodes[id].first_prop = d.props[p].next
			} else {
				d.props[last].next = d.props[p].next
			}
			d.revision += 1
			return
		}
		last = p
	}
}

add_expr :: proc(d: ^Document, e: Expr) -> Expr_Id {
	id := Expr_Id(len(d.exprs))
	append(&d.exprs, e)
	return id
}

num :: proc(d: ^Document, v: f64) -> Expr_Id {
	return add_expr(d, {op = .Num, num = v})
}

text :: proc(d: ^Document, s: string) -> Expr_Id {
	id := intern(d, s)
	return add_expr(d, {op = .Str, str = id})
}

ident :: proc(d: ^Document, s: string) -> Expr_Id {
	id := intern(d, s)
	return add_expr(d, {op = .Ident, str = id})
}

vec :: proc(d: ^Document, items: ..f64) -> Expr_Id {
	first, last := NONE_EXPR, NONE_EXPR
	for v in items {
		e := num(d, v)
		if first == NONE_EXPR {
			first = e
		} else {
			d.exprs[last].next = e
		}
		last = e
	}
	return add_expr(d, {op = .Vec, a = first, num = f64(len(items))})
}

find_named :: proc(d: ^Document, name: string, kind := Kind.None) -> Node_Id {
	for n, i in d.nodes {
		if .Dead in n.flags || n.name == NONE_STR || n.kind == .None {
			continue
		}
		if (kind == .None || n.kind == kind) && strings.equal_fold(str(d, n.name), name) {
			return Node_Id(i)
		}
	}
	return NONE_NODE
}
