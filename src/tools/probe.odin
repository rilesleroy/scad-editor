package tools

import "core:math"
import "core:math/linalg"
import "z:core"
import "z:lang"
import "z:sdf"

Mass_Entry :: struct {
	volume:  f64,
	area:    f64,
	center:  [3]f64,
	inertia: [6]f64,
	bounds:  core.Aabb,
	rough:   bool,
}

probe_open :: proc(s: ^core.Session, id: core.Node_Id, inside: bool) -> (^core.Scene, bool) {
	context.allocator = context.temp_allocator
	d := core.doc_clone(&s.doc)
	probe := core.add_node(&d, core.ROOT, .Part, "probe_part")
	c := d.nodes[core.ROOT].first_child
	core.unlink_node(&d, id)
	c = d.nodes[core.ROOT].first_child
	for c != core.NONE_NODE {
		next := d.nodes[c].next
		#partial switch d.nodes[c].kind {
		case .Param, .Let, .Def, .Material:
		case:
			if c != probe {
				core.remove_node(&d, c)
			}
		}
		c = next
	}
	core.link_child(&d, probe, id)
	if d.nodes[id].kind == .Part {
		d.nodes[id].kind = .Group
		core.unset_prop(&d, id, .Color)
		core.unset_prop(&d, id, .Buy)
	}
	if inside {
		core.unset_prop(&d, id, .At)
		core.unset_prop(&d, id, .Rot)
		core.unset_prop(&d, id, .Scale)
	}
	d.nodes[id].flags -= {.Hidden}
	scene := lang.evaluate(&d, state_of(s).allocator)
	if scene == nil {
		return nil, false
	}
	for p in scene.parts {
		if len(p.tape.instrs) > 0 && !core.aabb_empty(p.tape.bounds) {
			return scene, true
		}
	}
	lang.scene_free(scene)
	return nil, false
}

probe_part :: proc(scene: ^core.Scene) -> ^core.Part_Out {
	for &p in scene.parts {
		if len(p.tape.instrs) > 0 && !core.aabb_empty(p.tape.bounds) {
			return &p
		}
	}
	return nil
}

node_bounds :: proc(s: ^core.Session, id: core.Node_Id, inside := false) -> (b: core.Aabb, ok: bool) {
	if kind_of(&s.doc, id) == .Board {
		size := prop_vec(&s.doc, id, .Size) or_return
		at := prop_vec(&s.doc, id, .At) or_return
		thick := prop_num(&s.doc, id, .Thick) or_return
		half := core.Vec3{f32(size.x), f32(size.y), f32(thick)} / 2
		c := core.Vec3{} if inside else core.Vec3{f32(at.x), f32(at.y), f32(at.z)}
		return {c - half, c + half}, true
	}
	scene := probe_open(s, id, inside) or_return
	defer lang.scene_free(scene)
	return tight_bounds(&probe_part(scene).tape), true
}

tight_bounds :: proc(t: ^core.Tape) -> core.Aabb {
	m := sdf.mesh_now(t, {cell = sdf.auto_cell(t.bounds, 32), threads = 1})
	defer core.mesh_destroy(&m)
	if len(m.vertices) == 0 {
		return t.bounds
	}
	b := core.EMPTY_AABB
	for v in m.vertices {
		core.aabb_add(&b, v.pos)
	}
	for i in 0 ..< 3 {
		b.min[i] = f32(math.round(f64(b.min[i]) * 1000) / 1000)
		b.max[i] = f32(math.round(f64(b.max[i]) * 1000) / 1000)
	}
	return b
}

part_named :: proc(scene: ^core.Scene, name: string) -> int {
	for p, i in scene.parts {
		if p.name == name {
			return i
		}
	}
	return -1
}

part_of_node :: proc(scene: ^core.Scene, id: core.Node_Id) -> int {
	for p, i in scene.parts {
		if p.node == id {
			return i
		}
	}
	return -1
}

implicit_part :: proc(scene: ^core.Scene) -> int {
	for p, i in scene.parts {
		if p.node == core.ROOT || p.name == "model" {
			return i
		}
	}
	return -1
}

mass_cell :: proc(b: core.Aabb, target := 64) -> f32 {
	return sdf.auto_cell(b, target)
}

part_bounds :: proc(s: ^core.Session, p: ^core.Part_Out) -> core.Aabb {
	return part_measure(s, p, false).bounds
}

part_measure :: proc(s: ^core.Session, p: ^core.Part_Out, weigh := true) -> Mass_Entry {
	st := state_of(s)
	if e, ok := st.masses[p.hash]; ok && p.hash != 0 && !(e.rough && weigh) {
		return e
	}
	e := Mass_Entry {
		bounds = p.tape.bounds,
	}
	if len(p.tape.instrs) > 0 && !core.aabb_empty(p.tape.bounds) {
		props, bounds, sure := sdf.measure(&p.tape, {cell = mass_cell(p.tape.bounds), threads = 1}, 1, weigh)
		if !sure {
			e.rough = true
			e.bounds = {} if core.aabb_empty(bounds) else bounds
		} else if props.volume > 0 && !core.aabb_empty(bounds) {
			e.volume = props.volume
			e.area = props.area
			e.center = props.center
			e.inertia = props.inertia
			e.bounds = bounds
		} else {
			e.bounds = {}
		}
	}
	if p.hash != 0 {
		if len(st.masses) > 512 {
			clear(&st.masses)
		}
		st.masses[p.hash] = e
	}
	return e
}

density_of :: proc(scene: ^core.Scene, p: ^core.Part_Out) -> f64 {
	i := int(p.material)
	if i >= 0 && i < len(scene.materials) {
		return f64(scene.materials[i].density)
	}
	return 1
}

part_grams :: proc(s: ^core.Session, p: ^core.Part_Out) -> f64 {
	return part_measure(s, p).volume * density_of(s.scene, p) / 1000
}

solid_part :: proc(p: ^core.Part_Out) -> bool {
	return len(p.tape.instrs) > 0
}

members_of :: proc(scene: ^core.Scene, index: int) -> []int {
	out := make([dynamic]int, 0, 8, context.temp_allocator)
	p := &scene.parts[index]
	if solid_part(p) {
		append(&out, index)
	}
	if p.kind == .Board {
		for &q, i in scene.parts {
			if q.kind == .Component && q.board == p.board && solid_part(&q) {
				append(&out, i)
			}
		}
	}
	return out[:]
}

member_xform :: proc(scene: ^core.Scene, holder, member: int) -> core.Mat4 {
	p, q := &scene.parts[holder], &scene.parts[member]
	if holder == member || p.board < 0 || p.board >= len(scene.boards) {
		return q.xform
	}
	return p.xform * linalg.matrix4_inverse_f32(scene.boards[p.board].xform) * q.xform
}

xform_hash :: proc(m: core.Mat4) -> u64 {
	h: u64 = 14695981039346656037
	flat := transmute([16]u32)m
	for v in flat {
		h = (h ~ u64(v)) * 1099511628211
	}
	return h
}

Pair_Key :: [4]u64

pair_known :: proc(m: ^map[Pair_Key]f64, key: Pair_Key) -> (f64, bool) {
	if key[0] == 0 || key[1] == 0 {
		return 0, false
	}
	return m[key]
}

pair_keep :: proc(m: ^map[Pair_Key]f64, key: Pair_Key, v: f64) {
	if len(m) > 512 {
		clear(m)
	}
	m[key] = v
}

parts_gap :: proc(s: ^core.Session, a, b: int) -> f64 {
	st := state_of(s)
	best := max(f64)
	for i in members_of(s.scene, a) {
		for k in members_of(s.scene, b) {
			p, q := &s.scene.parts[i], &s.scene.parts[k]
			mp, mq := member_xform(s.scene, a, i), member_xform(s.scene, b, k)
			key := Pair_Key{p.hash, q.hash, xform_hash(mp), xform_hash(mq)}
			v, known := pair_known(&st.gaps, key)
			if !known {
				v = f64(sdf.gap(&p.tape, &q.tape, mp, mq))
				pair_keep(&st.gaps, key, v)
			}
			best = min(best, v)
		}
	}
	return best
}

parts_overlap :: proc(s: ^core.Session, a, b: int) -> f64 {
	st := state_of(s)
	total: f64
	for i in members_of(s.scene, a) {
		for k in members_of(s.scene, b) {
			p, q := &s.scene.parts[i], &s.scene.parts[k]
			mp, mq := member_xform(s.scene, a, i), member_xform(s.scene, b, k)
			key := Pair_Key{p.hash, q.hash, xform_hash(mp), xform_hash(mq)}
			v, known := pair_known(&st.overlaps, key)
			if !known {
				v = sdf.overlap(&p.tape, &q.tape, mp, mq)
				pair_keep(&st.overlaps, key, v)
			}
			total += v
		}
	}
	return total
}
