package zcad_tests

import "core:math/rand"
import "core:testing"
import "z:core"
import "z:lang"
import "z:zcad"

SOURCE := string(#load("../../assets/examples/gripper.z"))
BOARD := string(#load("../../assets/examples/board.z"))

sample_mesh :: proc(size: int) -> (m: core.Mesh) {
	for i in 0 ..< size {
		x := f32(i)
		append(&m.vertices, core.Vertex{pos = {x, x * 0.5, -x}, material = u32(i % 5), normal = {0, 0, 1}, node = u32(i % 3)})
	}
	for i in 0 ..< size / 3 * 6 {
		append(&m.indices, u32(i * 7 % size))
	}
	m.bounds = {{0, 0, -f32(size)}, {f32(size), f32(size), 0}}
	return
}

sample :: proc(t: ^testing.T, src: string, mesh_size := 30) -> (p: zcad.Project) {
	testing.expect(t, lang.parse(&p.doc, src, nil))
	append(&p.meshes, zcad.Cached_Mesh{0x1234567890abcdef, sample_mesh(mesh_size), true})
	append(&p.meshes, zcad.Cached_Mesh{7, {}, false})
	append(&p.meshes, zcad.Cached_Mesh{99, sample_mesh(12), false})
	append(&p.chat, zcad.Chat_Line{true, "make a gripper"})
	append(&p.chat, zcad.Chat_Line{false, ""})
	append(&p.chat, zcad.Chat_Line{false, "Fertig: zwei Finger ✓"})
	p.camera = {{1, 2, 3}, 0.5, -0.25, 300, 0.9, true}
	p.name = "Gripper"
	return
}

@(test)
round_trip :: proc(t: ^testing.T) {
	for src in ([2]string{SOURCE, BOARD}) {
		p := sample(t, src)
		defer zcad.project_free(&p)
		data := zcad.encode(&p)
		defer delete(data)
		q, err := zcad.decode(data)
		defer zcad.project_free(&q)
		testing.expect_value(t, err, zcad.Error.None)
		before := lang.print(&p.doc)
		defer delete(before)
		after := lang.print(&q.doc)
		defer delete(after)
		testing.expect_value(t, after, before)
		testing.expect_value(t, len(q.doc.nodes), len(p.doc.nodes))
		testing.expect_value(t, q.doc.revision, p.doc.revision)
		testing.expect_value(t, q.name, "Gripper")
		testing.expect(t, q.camera == p.camera)
		testing.expect_value(t, len(q.chat), 3)
		for c, i in q.chat {
			testing.expect(t, c == p.chat[i])
		}
		testing.expect_value(t, len(q.meshes), 3)
		for &m, i in q.meshes {
			o := &p.meshes[i]
			testing.expect(t, m.hash == o.hash && m.mesh.bounds == o.mesh.bounds && len(m.mesh.vertices) == len(o.mesh.vertices) && len(m.mesh.indices) == len(o.mesh.indices))
			for v, k in m.mesh.vertices {
				testing.expect(t, v == o.mesh.vertices[k])
			}
			for v, k in m.mesh.indices {
				testing.expect(t, v == o.mesh.indices[k])
			}
		}
		first := uintptr(raw_data(q.meshes[0].mesh.vertices))
		testing.expect(t, first >= uintptr(raw_data(data)) && first < uintptr(raw_data(data)) + uintptr(len(data)))
		again := zcad.encode(&q)
		defer delete(again)
		testing.expect(t, string(again) == string(data))
	}
}

@(test)
decoded_documents_can_be_edited :: proc(t: ^testing.T) {
	p := sample(t, SOURCE)
	defer zcad.project_free(&p)
	data := zcad.encode(&p)
	defer delete(data)
	q, err := zcad.decode(data)
	defer zcad.project_free(&q)
	testing.expect_value(t, err, zcad.Error.None)
	text := len(q.doc.text)
	core.intern(&q.doc, "palm")
	testing.expect_value(t, len(q.doc.text), text)
	for _ in 0 ..< 200 {
		_, ok := lang.parse_into(&q.doc, core.ROOT, "part extra(mat=steel) { box([1, 2, 3], note=\"new text\") }", nil)
		testing.expect(t, ok)
	}
	s := lang.evaluate(&q.doc)
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.parts), 204)
}

@(test)
garbage_is_dropped :: proc(t: ^testing.T) {
	p := sample(t, SOURCE)
	defer zcad.project_free(&p)
	palm := core.find_named(&p.doc, "palm")
	keep := core.find_named(&p.doc, "servo")
	clean := zcad.encode(&p)
	defer delete(clean)
	for i in 0 ..< 1000 {
		core.set_prop(&p.doc, keep, .At, core.vec(&p.doc, f64(i), 0, 0))
	}
	core.remove_node(&p.doc, palm)
	data := zcad.encode(&p)
	defer delete(data)
	testing.expect(t, len(data) < len(clean))
	q, err := zcad.decode(data)
	defer zcad.project_free(&q)
	testing.expect_value(t, err, zcad.Error.None)
	testing.expect_value(t, core.find_named(&q.doc, "palm"), core.NONE_NODE)
	testing.expect_value(t, core.find_named(&q.doc, "servo"), keep)
	testing.expect(t, .Dead in q.doc.nodes[palm].flags)
}

@(test)
stale_meshes_are_left_out :: proc(t: ^testing.T) {
	p := sample(t, SOURCE)
	defer zcad.project_free(&p)
	p.meshes[0].mesh.vertices[3].node = 100000
	data := zcad.encode(&p)
	defer delete(data)
	q, err := zcad.decode(data)
	defer zcad.project_free(&q)
	testing.expect_value(t, err, zcad.Error.None)
	testing.expect_value(t, len(q.meshes), 2)
}

@(test)
empty_project :: proc(t: ^testing.T) {
	p: zcad.Project
	data := zcad.encode(&p)
	defer delete(data)
	q, err := zcad.decode(data)
	defer zcad.project_free(&q)
	testing.expect_value(t, err, zcad.Error.None)
	testing.expect_value(t, len(q.doc.nodes), 2)
	testing.expect_value(t, len(data) % 16, 0)
}

@(test)
every_truncation_is_an_error :: proc(t: ^testing.T) {
	p := sample(t, SOURCE)
	defer zcad.project_free(&p)
	data := zcad.encode(&p)
	defer delete(data)
	scratch := make([]u8, len(data))
	defer delete(scratch)
	for n in 0 ..< len(data) {
		_, err := zcad.decode(data[:n])
		testing.expect(t, err != .None)
		if n < size_of(zcad.Header) {
			continue
		}
		copy(scratch, data[:n])
		(^zcad.Header)(raw_data(scratch)).size = u64(n)
		zcad.seal(scratch[:n])
		q, again := zcad.decode(scratch[:n])
		testing.expect(t, again != .None)
		zcad.project_free(&q)
	}
	_, err := zcad.decode(nil)
	testing.expect_value(t, err, zcad.Error.Too_Small)
	_, err = zcad.decode(transmute([]u8)string("PK\x03\x04 not a project"))
	testing.expect_value(t, err, zcad.Error.Bad_Magic)
}

@(test)
every_byte_flip_is_caught :: proc(t: ^testing.T) {
	p := sample(t, "part a { box([1, 2, 3], r=0.1) }", 6)
	defer zcad.project_free(&p)
	data := zcad.encode(&p)
	defer delete(data)
	for i in 0 ..< len(data) {
		for bit in 0 ..< 8 {
			data[i] ~= 1 << uint(bit)
			q, err := zcad.decode(data)
			testing.expect(t, err != .None)
			zcad.project_free(&q)
			data[i] ~= 1 << uint(bit)
		}
	}
	q, err := zcad.decode(data)
	testing.expect_value(t, err, zcad.Error.None)
	zcad.project_free(&q)
}

use_project :: proc(t: ^testing.T, q: ^zcad.Project) {
	text := lang.print(&q.doc)
	delete(text)
	s := lang.evaluate(&q.doc)
	lang.scene_free(s)
	core.find_named(&q.doc, "nothing")
	total: u64
	for &m in q.meshes {
		for i in m.mesh.indices {
			total += u64(m.mesh.vertices[i].node)
		}
	}
	for c in q.chat {
		for b in transmute([]u8)c.text {
			total += u64(b)
		}
	}
	again := zcad.encode(q)
	defer delete(again)
	r, err := zcad.decode(again)
	testing.expectf(t, err == .None, "an accepted project does not encode again: %v", err)
	zcad.project_free(&r)
}

hostile :: proc(t: ^testing.T, src: string, rounds: int) {
	p := sample(t, src, 9)
	defer zcad.project_free(&p)
	data := zcad.encode(&p)
	defer delete(data)
	scratch := make([]u8, len(data))
	defer delete(scratch)
	accepted := 0
	for _ in 0 ..< rounds {
		copy(scratch, data)
		for _ in 0 ..= rand.int_max(3) {
			at := rand.int_max(len(scratch))
			switch rand.int_max(4) {
			case 0:
				scratch[at] ~= 1 << uint(rand.int_max(8))
			case 1:
				scratch[at] = u8(rand.uint32())
			case 2:
				word := rand.int_max(len(scratch) / 4 - 1) * 4
				small := u32(rand.int_max(400))
				for k in 0 ..< 4 {
					scratch[word + k] = u8(small >> uint(k * 8))
				}
			case 3:
				word := rand.int_max(len(scratch) / 4 - 1) * 4
				for k in 0 ..< 4 {
					scratch[word + k] = 0xff
				}
			}
		}
		zcad.seal(scratch)
		q, err := zcad.decode(scratch)
		if err == .None {
			accepted += 1
			use_project(t, &q)
			zcad.project_free(&q)
		}
	}
	testing.expect(t, accepted > 0 && accepted < rounds)
}

@(test)
resealed_damage_never_crashes :: proc(t: ^testing.T) {
	hostile(t, SOURCE, 12000)
}

@(test)
resealed_board_damage_never_crashes :: proc(t: ^testing.T) {
	hostile(t, BOARD, 12000)
}

@(test)
hostile_links_are_rejected :: proc(t: ^testing.T) {
	Damage :: struct {
		change: proc(h: ^zcad.Header, base: [^]u8),
		want:   zcad.Error,
	}
	node :: proc(h: ^zcad.Header, base: [^]u8, i: int) -> ^core.Node {
		return &([^]core.Node)(base[h.sections[.Nodes].offset:])[i]
	}
	prop :: proc(h: ^zcad.Header, base: [^]u8, i: int) -> ^core.Prop {
		return &([^]core.Prop)(base[h.sections[.Props].offset:])[i]
	}
	expr :: proc(h: ^zcad.Header, base: [^]u8, i: int) -> ^core.Expr {
		return &([^]core.Expr)(base[h.sections[.Exprs].offset:])[i]
	}
	cases := [?]Damage {
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 3).next = 3}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 3).first_child = 2}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {
				a, b := node(h, base, 4), node(h, base, 5)
				a^ = {kind = .Box, parent = 5, first_child = 5, last_child = 5}
				b^ = {kind = .Box, parent = 4, first_child = 4, last_child = 4}
				node(h, base, 2).next = 0
				node(h, base, 1).last_child = 2
			}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 3).kind = core.Kind(9999)}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 3).name = 5}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 1).flags = {.Dead}}, .Bad_Node},
		{proc(h: ^zcad.Header, base: [^]u8) {node(h, base, 3).first_prop = 1 << 30}, .Bad_Property},
		{proc(h: ^zcad.Header, base: [^]u8) {prop(h, base, 1).next = 1}, .Bad_Property},
		{proc(h: ^zcad.Header, base: [^]u8) {prop(h, base, 1).key = core.Key(500)}, .Bad_Property},
		{proc(h: ^zcad.Header, base: [^]u8) {prop(h, base, 1).expr = 1 << 20}, .Bad_Property},
		{proc(h: ^zcad.Header, base: [^]u8) {prop(h, base, 1).expr = prop(h, base, 2).expr}, .Bad_Property},
		{proc(h: ^zcad.Header, base: [^]u8) {expr(h, base, 4).a = 4}, .Bad_Expression},
		{proc(h: ^zcad.Header, base: [^]u8) {expr(h, base, 4).next = 9}, .Bad_Expression},
		{proc(h: ^zcad.Header, base: [^]u8) {expr(h, base, 4).op = core.Expr_Op(77)}, .Bad_Expression},
		{proc(h: ^zcad.Header, base: [^]u8) {expr(h, base, 1).num = transmute(f64)max(u64)}, .Bad_Expression},
		{proc(h: ^zcad.Header, base: [^]u8) {(^u32)(base[h.sections[.Indices].offset:])^ = 5000}, .Bad_Mesh},
		{proc(h: ^zcad.Header, base: [^]u8) {(^core.Vertex)(base[h.sections[.Vertices].offset:]).pos.y = transmute(f32)max(u32)}, .Bad_Mesh},
		{proc(h: ^zcad.Header, base: [^]u8) {(^zcad.Mesh_Record)(base[h.sections[.Meshes].offset:]).vertex_count = max(u64)}, .Bad_Mesh},
		{proc(h: ^zcad.Header, base: [^]u8) {(^zcad.Chat_Record)(base[h.sections[.Chat].offset:]).length = max(u64) - 2}, .Bad_Chat},
		{proc(h: ^zcad.Header, base: [^]u8) {(^zcad.Camera_Record)(base[h.sections[.Camera].offset:]).ortho = 2}, .Bad_Camera},
		{proc(h: ^zcad.Header, base: [^]u8) {base[h.sections[.Text].offset + 7] = 0xff}, .Bad_Text},
		{proc(h: ^zcad.Header, base: [^]u8) {h.name_length = max(u64)}, .Bad_Chat},
		{proc(h: ^zcad.Header, base: [^]u8) {h.sections[.Nodes].count = max(u64) / 2}, .Bad_Section},
		{proc(h: ^zcad.Header, base: [^]u8) {h.sections[.Props].offset = max(u64) - 15}, .Bad_Section},
		{proc(h: ^zcad.Header, base: [^]u8) {h.sections[.Props].offset += 8}, .Bad_Section},
		{proc(h: ^zcad.Header, base: [^]u8) {h.version = 2}, .Bad_Version},
	}
	for c, i in cases {
		p := sample(t, SOURCE)
		defer zcad.project_free(&p)
		data := zcad.encode(&p)
		defer delete(data)
		c.change((^zcad.Header)(raw_data(data)), raw_data(data))
		zcad.seal(data)
		q, err := zcad.decode(data)
		testing.expectf(t, err == c.want, "case %d gave %v, want %v", i, err, c.want)
		zcad.project_free(&q)
	}
}

@(test)
unaligned_input_still_decodes :: proc(t: ^testing.T) {
	p := sample(t, SOURCE)
	defer zcad.project_free(&p)
	data := zcad.encode(&p)
	defer delete(data)
	shifted := make([]u8, len(data) + 1)
	defer delete(shifted)
	copy(shifted[1:], data)
	q, err := zcad.decode(shifted[1:])
	defer zcad.project_free(&q)
	testing.expect_value(t, err, zcad.Error.None)
	testing.expect_value(t, q.meshes[0].mesh.vertices[5].pos.x, 5)
}
