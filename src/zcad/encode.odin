package zcad

import "core:hash"
import "z:core"

@(private)
Packer :: struct {
	d:     ^core.Document,
	nodes: []core.Node,
	props: [dynamic]core.Prop,
	exprs: [dynamic]core.Expr,
	text:  [dynamic]u8,
	names: []core.Str_Id,
	stack: [dynamic]core.Expr_Id,
}

encode :: proc(p: ^Project, allocator := context.allocator) -> []u8 {
	blank: core.Document
	d := &p.doc
	if len(d.nodes) <= int(core.ROOT) || len(d.exprs) == 0 || len(d.props) == 0 || len(d.text) < 4 {
		core.doc_init(&blank, context.allocator)
		d = &blank
	}
	defer if d == &blank {
		core.doc_destroy(&blank)
	}
	k := Packer {
		d = d,
	}
	pack(&k)
	defer {
		delete(k.nodes)
		delete(k.props)
		delete(k.exprs)
		delete(k.text)
		delete(k.names)
		delete(k.stack)
	}
	vertices, indices, letters := 0, 0, len(p.name)
	meshes := make([dynamic]^Cached_Mesh, 0, len(p.meshes))
	defer delete(meshes)
	for &m in p.meshes {
		if good_mesh(&m.mesh, u32(len(k.nodes))) {
			append(&meshes, &m)
		}
	}
	for m in meshes {
		vertices += len(m.mesh.vertices)
		indices += len(m.mesh.indices)
	}
	for c in p.chat {
		letters += len(c.text)
	}
	counts := [Section_Id]int {
		.Nodes    = len(k.nodes),
		.Props    = len(k.props),
		.Exprs    = len(k.exprs),
		.Text     = len(k.text),
		.Meshes   = len(meshes),
		.Vertices = vertices,
		.Indices  = indices,
		.Chat     = len(p.chat),
		.Strings  = letters,
		.Camera   = 1,
	}
	at := align_up(size_of(Header))
	header := Header {
		magic    = MAGIC,
		version  = VERSION,
		revision = d.revision,
	}
	for count, id in counts {
		header.sections[id] = {id, STRIDES[id], u64(at), u64(count)}
		at = align_up(at + count * int(STRIDES[id]))
	}
	header.size = u64(at)
	header.name_length = u64(len(p.name))
	out, err := make_aligned([]u8, at, ALIGN, allocator)
	if err != nil {
		return nil
	}
	place :: proc(out: []u8, s: Section, skip: int, data: []u8) {
		copy(out[int(s.offset) + skip * int(s.stride):], data)
	}
	place(out, header.sections[.Nodes], 0, bytes_of(k.nodes))
	place(out, header.sections[.Props], 0, bytes_of(k.props[:]))
	place(out, header.sections[.Exprs], 0, bytes_of(k.exprs[:]))
	place(out, header.sections[.Text], 0, k.text[:])
	first_vertex, first_index := 0, 0
	for m, i in meshes {
		record := [1]Mesh_Record{{m.hash, u64(first_vertex), u64(len(m.mesh.vertices)), u64(first_index), u64(len(m.mesh.indices)) | (THIN_MESH if m.thin else 0), m.mesh.bounds}}
		place(out, header.sections[.Meshes], i, bytes_of(record[:]))
		place(out, header.sections[.Vertices], first_vertex, bytes_of(m.mesh.vertices[:]))
		place(out, header.sections[.Indices], first_index, bytes_of(m.mesh.indices[:]))
		first_vertex += len(m.mesh.vertices)
		first_index += len(m.mesh.indices)
	}
	place(out, header.sections[.Strings], 0, transmute([]u8)p.name)
	letter := len(p.name)
	for c, i in p.chat {
		record := [1]Chat_Record{{u64(letter), u64(len(c.text)), 1 if c.from_user else 0}}
		place(out, header.sections[.Chat], i, bytes_of(record[:]))
		place(out, header.sections[.Strings], letter, transmute([]u8)c.text)
		letter += len(c.text)
	}
	c := p.camera
	camera := [1]Camera_Record{{c.target, c.yaw, c.pitch, c.distance, c.fov, 1 if c.ortho else 0}}
	for &v in ([^]f32)(&camera)[:7] {
		v = v if v - v == 0 else 0
	}
	place(out, header.sections[.Camera], 0, bytes_of(camera[:]))
	(^Header)(raw_data(out))^ = header
	seal(out)
	return out
}

@(private)
pack :: proc(k: ^Packer) {
	d := k.d
	k.nodes = make([]core.Node, len(d.nodes))
	k.props = make([dynamic]core.Prop, 0, len(d.props))
	k.exprs = make([dynamic]core.Expr, 0, len(d.exprs))
	k.text = make([dynamic]u8, 0, len(d.text))
	k.names = make([]core.Str_Id, len(d.text) / 5 + 1)
	append(&k.props, core.Prop{})
	append(&k.exprs, core.Expr{})
	append(&k.text, 0, 0, 0, 0)
	at := core.ROOT
	for {
		n := d.nodes[at]
		k.nodes[at] = n
		k.nodes[at].flags -= {.Dead}
		if n.first_child != core.NONE_NODE {
			at = n.first_child
			continue
		}
		for at != core.ROOT && d.nodes[at].next == core.NONE_NODE {
			at = d.nodes[at].parent
		}
		if at == core.ROOT {
			break
		}
		at = d.nodes[at].next
	}
	for &n, i in k.nodes {
		if i == 0 {
			n = {}
			continue
		}
		if n.kind == .None {
			n = {
				flags = {.Dead},
			}
			continue
		}
		n.name = pack_name(k, n.name)
		pack_props(k, &n)
	}
	k.nodes[core.ROOT].parent = core.NONE_NODE
}

@(private)
pack_name :: proc(k: ^Packer, id: core.Str_Id) -> core.Str_Id {
	if id == core.NONE_STR {
		return id
	}
	slot := &k.names[int(id) / 5]
	if slot^ == core.NONE_STR {
		s := core.str(k.d, id)
		n := u32(len(s))
		slot^ = core.Str_Id(len(k.text))
		append(&k.text, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24))
		append(&k.text, s)
	}
	return slot^
}

@(private)
pack_props :: proc(k: ^Packer, n: ^core.Node) {
	source := n.first_prop
	n.first_prop = core.NONE_PROP
	last := core.NONE_PROP
	for q := source; q != core.NONE_PROP; q = k.d.props[q].next {
		p := k.d.props[q]
		if p.key == .None || p.expr == core.NONE_EXPR {
			continue
		}
		expr := pack_expr(k, p.expr)
		id := core.Prop_Id(len(k.props))
		append(&k.props, core.Prop{key = p.key, expr = expr})
		if last == core.NONE_PROP {
			n.first_prop = id
		} else {
			k.props[last].next = id
		}
		last = id
	}
}

@(private)
pack_expr :: proc(k: ^Packer, id: core.Expr_Id) -> core.Expr_Id {
	if id == core.NONE_EXPR {
		return id
	}
	e := k.d.exprs[id]
	out := core.Expr {
		num = e.num if e.num - e.num == 0 else 0,
		op  = e.op,
		str = pack_name(k, e.str),
	}
	if e.op == .Vec || e.op == .Call {
		base := len(k.stack)
		for c := e.a; c != core.NONE_EXPR; c = k.d.exprs[c].next {
			append(&k.stack, c)
		}
		for len(k.stack) > base {
			item := pack_expr(k, pop(&k.stack))
			k.exprs[item].next = out.a
			out.a = item
		}
	} else {
		out.a = pack_expr(k, e.a)
		out.b = pack_expr(k, e.b)
		out.c = pack_expr(k, e.c)
	}
	at := core.Expr_Id(len(k.exprs))
	append(&k.exprs, out)
	return at
}

@(private)
text_hash :: #force_inline proc(s: string) -> u64 {
	return hash.fnv64a(transmute([]u8)s)
}
