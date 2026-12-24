package zcad

import "base:runtime"
import "z:core"

decode :: proc(data: []u8, allocator := context.allocator) -> (Project, Error) {
	p: Project
	err := read_project(&p, data, allocator)
	if err != nil {
		project_free(&p)
		return {}, err
	}
	return p, nil
}

@(private)
read_project :: proc(p: ^Project, data: []u8, allocator: runtime.Allocator) -> Error {
	when ODIN_ENDIAN != .Little {
		return .Unsupported_Machine
	}
	if len(data) < size_of(Header) {
		if len(data) >= 4 && data[0] != 'Z' {
			return .Bad_Magic
		}
		return .Too_Small
	}
	h: Header
	runtime.mem_copy_non_overlapping(&h, raw_data(data), size_of(Header))
	if h.magic != MAGIC {
		return .Bad_Magic
	}
	if h.version != VERSION {
		return .Bad_Version
	}
	if h.size != u64(len(data)) {
		return .Bad_Size
	}
	if h.checksum != checksum(data) {
		return .Bad_Checksum
	}
	parts: [Section_Id][]u8
	floor := u64(align_up(size_of(Header)))
	for s, id in h.sections {
		if s.id != id || s.stride != STRIDES[id] || s.offset % ALIGN != 0 || s.offset < floor || s.offset > h.size || s.count > (h.size - s.offset) / u64(s.stride) {
			return .Bad_Section
		}
		size := s.count * u64(s.stride)
		parts[id] = data[int(s.offset):][:int(size)]
		floor = s.offset + size
	}
	p.backing = data
	p.doc.nodes = copied(core.Node, parts[.Nodes], allocator)
	p.doc.props = copied(core.Prop, parts[.Props], allocator)
	p.doc.exprs = copied(core.Expr, parts[.Exprs], allocator)
	p.doc.text = copied(u8, parts[.Text], allocator)
	p.doc.revision = max(h.revision, 1)
	starts := make([]u64, len(p.doc.text) / 64 + 1, allocator)
	defer delete(starts, allocator)
	read_text(&p.doc, starts, allocator) or_return
	read_exprs(&p.doc, starts, allocator) or_return
	read_nodes(&p.doc, starts, allocator) or_return
	read_meshes(p, parts[.Meshes], parts[.Vertices], parts[.Indices], allocator) or_return
	read_chat(p, &h, parts[.Chat], parts[.Strings], allocator) or_return
	if len(parts[.Camera]) != size_of(Camera_Record) {
		return .Bad_Camera
	}
	c := records(Camera_Record, parts[.Camera], 0)
	for v in ([7]f32{c.target.x, c.target.y, c.target.z, c.yaw, c.pitch, c.distance, c.fov}) {
		if v - v != 0 {
			return .Bad_Camera
		}
	}
	if c.ortho > 1 {
		return .Bad_Camera
	}
	p.camera = {c.target, c.yaw, c.pitch, c.distance, c.fov, c.ortho == 1}
	return nil
}

@(private)
copied :: proc($T: typeid, data: []u8, allocator: runtime.Allocator) -> [dynamic]T {
	n := len(data) / size_of(T)
	out := make([dynamic]T, n, n + n / 4 + 16, allocator)
	copy(bytes_of(out[:]), data)
	return out
}

@(private)
records :: #force_inline proc "contextless" ($T: typeid, data: []u8, index: int) -> (r: T) {
	runtime.mem_copy_non_overlapping(&r, raw_data(data[index * size_of(T):][:size_of(T)]), size_of(T))
	return
}

@(private)
read_text :: proc(d: ^core.Document, starts: []u64, allocator: runtime.Allocator) -> Error {
	n := len(d.text)
	if n < 4 || d.text[0] | d.text[1] | d.text[2] | d.text[3] != 0 || u64(n) > u64(max(u32)) {
		return .Bad_Text
	}
	count := 0
	for at := 4; at < n; {
		if n - at < 5 {
			return .Bad_Text
		}
		size := u64(d.text[at]) | u64(d.text[at + 1]) << 8 | u64(d.text[at + 2]) << 16 | u64(d.text[at + 3]) << 24
		if size == 0 || size > u64(n - at - 4) {
			return .Bad_Text
		}
		starts[at / 64] |= 1 << uint(at % 64)
		at += 4 + int(size)
		count += 1
	}
	d.interned = make(map[u64]core.Str_Id, count + count / 2 + 16, allocator)
	for at := 4; at < n; {
		id := core.Str_Id(at)
		s := core.str(d, id)
		h := text_hash(s)
		for {
			other, found := d.interned[h]
			if !found {
				break
			}
			if core.str(d, other) == s {
				return .Bad_Text
			}
			h += 1
		}
		d.interned[h] = id
		at += 4 + len(s)
	}
	return nil
}

@(private)
good_name :: #force_inline proc "contextless" (starts: []u64, text: int, id: core.Str_Id) -> bool {
	return id == core.NONE_STR || int(id) < text && starts[int(id) / 64] >> uint(int(id) % 64) & 1 == 1
}

@(private)
read_exprs :: proc(d: ^core.Document, starts: []u64, allocator: runtime.Allocator) -> Error {
	n := len(d.exprs)
	if n < 1 || d.exprs[0] != {} || u64(n) > u64(max(u32)) {
		return .Bad_Expression
	}
	Depth :: struct {
		own:  u16,
		list: u16,
		used: bool,
	}
	depths := make([]Depth, n, allocator)
	defer delete(depths, allocator)
	text := len(d.text)
	for i in 1 ..< n {
		e := &d.exprs[i]
		if u8(e.op) == 0 || u8(e.op) > u8(max(core.Expr_Op)) || e.num - e.num != 0 || !good_name(starts, text, e.str) {
			return .Bad_Expression
		}
		deepest: u16
		for link in ([4]core.Expr_Id{e.a, e.b, e.c, e.next}) {
			if link == core.NONE_EXPR {
				continue
			}
			if int(link) >= i || depths[link].used {
				return .Bad_Expression
			}
			depths[link].used = true
		}
		deepest = max(depths[e.a].list, depths[e.b].list, depths[e.c].list) + 1
		if deepest > MAX_EXPR_DEPTH {
			return .Bad_Expression
		}
		depths[i].own = deepest
		depths[i].list = max(deepest, depths[e.next].list)
	}
	if len(d.props) < 1 || d.props[0].key != .None || d.props[0].expr != core.NONE_EXPR || d.props[0].next != core.NONE_PROP {
		return .Bad_Property
	}
	for i in 1 ..< len(d.props) {
		p := &d.props[i]
		if u16(p.key) == 0 || u16(p.key) > u16(max(core.Key)) || p.expr == core.NONE_EXPR || int(p.expr) >= n || depths[p.expr].used {
			return .Bad_Property
		}
		if p.next != core.NONE_PROP && (int(p.next) != i + 1 || i + 1 >= len(d.props)) {
			return .Bad_Property
		}
		depths[p.expr].used = true
	}
	return nil
}

@(private)
read_nodes :: proc(d: ^core.Document, starts: []u64, allocator: runtime.Allocator) -> Error {
	n := len(d.nodes)
	if n < 2 || u64(n) > u64(max(u32)) || d.nodes[0] != {} || d.nodes[1].kind != .Root || d.nodes[1].parent != core.NONE_NODE {
		return .Bad_Node
	}
	taken := make([]bool, len(d.props), allocator)
	defer delete(taken, allocator)
	text := len(d.text)
	KNOWN :: core.Node_Flags{.Hidden, .Locked, .Dead}
	live := 0
	for i in 1 ..< n {
		x := &d.nodes[i]
		id := core.Node_Id(i)
		if x.flags - KNOWN != {} || !good_name(starts, text, x.name) || u16(x.kind) > u16(max(core.Kind)) {
			return .Bad_Node
		}
		if .Dead in x.flags {
			if x^ != {flags = {.Dead}} {
				return .Bad_Node
			}
			continue
		}
		live += 1
		if x.kind == .None || (x.kind == .Root) != (id == core.ROOT) {
			return .Bad_Node
		}
		for link in ([5]core.Node_Id{x.parent, x.first_child, x.last_child, x.next, x.prev}) {
			if int(link) >= n {
				return .Bad_Node
			}
		}
		if (x.first_child == core.NONE_NODE) != (x.last_child == core.NONE_NODE) || (x.parent == core.NONE_NODE) != (id == core.ROOT) {
			return .Bad_Node
		}
		if x.first_child != core.NONE_NODE && (d.nodes[x.first_child].parent != id || d.nodes[x.first_child].prev != core.NONE_NODE || d.nodes[x.last_child].parent != id || d.nodes[x.last_child].next != core.NONE_NODE) {
			return .Bad_Node
		}
		if x.next != core.NONE_NODE && (d.nodes[x.next].prev != id || d.nodes[x.next].parent != x.parent) {
			return .Bad_Node
		}
		if x.prev != core.NONE_NODE && (d.nodes[x.prev].next != id || d.nodes[x.prev].parent != x.parent) {
			return .Bad_Node
		}
		if int(x.first_prop) >= len(d.props) {
			return .Bad_Property
		}
		for q := x.first_prop; q != core.NONE_PROP; q = d.props[q].next {
			if taken[q] {
				return .Bad_Property
			}
			taken[q] = true
		}
	}
	at := core.ROOT
	depth, reached := 0, 1
	for {
		x := &d.nodes[at]
		if x.first_child != core.NONE_NODE {
			at = x.first_child
			depth += 1
			reached += 1
			if depth > MAX_NODE_DEPTH || reached > live {
				return .Bad_Node
			}
			continue
		}
		for at != core.ROOT && d.nodes[at].next == core.NONE_NODE {
			at = d.nodes[at].parent
			depth -= 1
		}
		if at == core.ROOT {
			break
		}
		at = d.nodes[at].next
		reached += 1
		if reached > live {
			return .Bad_Node
		}
	}
	return nil if reached == live else .Bad_Node
}

@(private)
borrowed :: proc($T: typeid, data: []u8, allocator: runtime.Allocator) -> [dynamic]T {
	n := len(data) / size_of(T)
	if uintptr(raw_data(data)) % align_of(T) != 0 {
		out := make([dynamic]T, n, allocator)
		copy(bytes_of(out[:]), data)
		return out
	}
	raw := runtime.Raw_Dynamic_Array {
		data      = raw_data(data),
		len       = n,
		cap       = n,
		allocator = runtime.nil_allocator(),
	}
	return transmute([dynamic]T)raw
}

@(private)
read_meshes :: proc(p: ^Project, meshes, vertices, indices: []u8, allocator: runtime.Allocator) -> Error {
	count := len(meshes) / size_of(Mesh_Record)
	p.meshes = make([dynamic]Cached_Mesh, 0, count, allocator)
	total_vertices := u64(len(vertices) / size_of(core.Vertex))
	total_indices := u64(len(indices) / size_of(u32))
	nodes := u32(len(p.doc.nodes))
	next_vertex, next_index: u64
	for i in 0 ..< count {
		r := records(Mesh_Record, meshes, i)
		thin := r.index_count & THIN_MESH != 0
		r.index_count &~= THIN_MESH
		if r.first_vertex != next_vertex || r.first_index != next_index || r.vertex_count > total_vertices - next_vertex || r.index_count > total_indices - next_index {
			return .Bad_Mesh
		}
		next_vertex += r.vertex_count
		next_index += r.index_count
		append(&p.meshes, Cached_Mesh{hash = r.hash, thin = thin})
		m := &p.meshes[i].mesh
		m.bounds = r.bounds
		m.vertices = borrowed(core.Vertex, vertices[int(r.first_vertex) * size_of(core.Vertex):][:int(r.vertex_count) * size_of(core.Vertex)], allocator)
		m.indices = borrowed(u32, indices[int(r.first_index) * size_of(u32):][:int(r.index_count) * size_of(u32)], allocator)
		if !good_mesh(m, nodes) {
			return .Bad_Mesh
		}
	}
	return nil if next_vertex == total_vertices && next_index == total_indices else .Bad_Mesh
}

@(private)
INFINITE :: u32(0x7f800000)

@(private)
good_mesh :: proc(m: ^core.Mesh, nodes: u32) -> bool {
	if len(m.indices) % 3 != 0 {
		return false
	}
	for bits in transmute([6]u32)m.bounds {
		if bits & INFINITE == INFINITE {
			return false
		}
	}
	highest: u32
	#no_bounds_check for i in 0 ..< len(m.indices) {
		highest = max(highest, m.indices[i])
	}
	if len(m.indices) > 0 && u64(highest) >= u64(len(m.vertices)) {
		return false
	}
	material, node, wild: u32
	#no_bounds_check for i in 0 ..< len(m.vertices) {
		v := &m.vertices[i]
		material = max(material, v.material)
		node = max(node, v.node)
		for bits in transmute([3]u32)v.pos {
			wild |= u32(bits & INFINITE == INFINITE)
		}
		for bits in transmute([3]u32)v.normal {
			wild |= u32(bits & INFINITE == INFINITE)
		}
	}
	return material <= u32(max(u16)) && (node < nodes || len(m.vertices) == 0) && wild == 0
}

@(private)
read_chat :: proc(p: ^Project, h: ^Header, lines, strings: []u8, allocator: runtime.Allocator) -> Error {
	size := u64(len(strings))
	if h.name_offset > size || h.name_length > size - h.name_offset {
		return .Bad_Chat
	}
	p.name = string(strings[int(h.name_offset):][:int(h.name_length)])
	count := len(lines) / size_of(Chat_Record)
	p.chat = make([dynamic]Chat_Line, 0, count, allocator)
	for i in 0 ..< count {
		r := records(Chat_Record, lines, i)
		if r.offset > size || r.length > size - r.offset || r.from_user > 1 {
			return .Bad_Chat
		}
		append(&p.chat, Chat_Line{r.from_user == 1, string(strings[int(r.offset):][:int(r.length)])})
	}
	return nil
}
