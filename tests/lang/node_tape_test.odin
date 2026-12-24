package lang_tests

import "core:math"
import "core:math/rand"
import "core:mem/virtual"
import "core:testing"
import "z:core"
import "z:lang"

tape_of :: proc(out: []lang.Node_Tape, id: core.Node_Id) -> ^lang.Node_Tape {
	for &x in out {
		if x.node == id {
			return &x
		}
	}
	return nil
}

nth :: proc(d: ^core.Document, kind: core.Kind, n := 0) -> core.Node_Id {
	left := n
	for x, i in d.nodes {
		if x.kind == kind && .Dead not_in x.flags {
			if left == 0 {
				return core.Node_Id(i)
			}
			left -= 1
		}
	}
	return core.NONE_NODE
}

free_tapes :: proc(out: []lang.Node_Tape) {
	for x in out {
		delete(x.tape.instrs)
		delete(x.tape.params)
	}
	delete(out)
}

same_field :: proc(t: ^testing.T, a, b: ^core.Tape, loc := #caller_location) {
	for _ in 0 ..< 300 {
		p: core.Vec3
		for i in 0 ..< 3 {
			p[i] = rand.float32_range(b.bounds.min[i] - 5, b.bounds.max[i] + 5)
		}
		near(t, reference(a, p), reference(b, p), 1e-3, loc)
	}
}

@(test)
node_tapes_match_finished_parts :: proc(t: ^testing.T) {
	for f in EXAMPLES {
		d := load(t, string(f.data))
		defer core.doc_destroy(&d)
		s := lang.evaluate(&d)
		defer lang.scene_free(s)
		want: [dynamic]core.Node_Id
		defer delete(want)
		for i in 0 ..< len(d.nodes) {
			append(&want, core.Node_Id(i))
		}
		arena: virtual.Arena
		testing.expect(t, virtual.arena_init_growing(&arena) == nil)
		defer virtual.arena_destroy(&arena)
		out := lang.node_tapes(&d, want[:], virtual.arena_allocator(&arena))
		testing.expect(t, len(out) > 0)
		done := make(map[core.Node_Id]bool)
		defer delete(done)
		for &p in s.parts {
			if done[p.node] {
				continue
			}
			done[p.node] = true
			x := tape_of(out, p.node)
			testing.expectf(t, x != nil, "%s: part %s has no tape", f.name, p.name)
			if x == nil {
				continue
			}
			testing.expect_value(t, x.part, p.node)
			testing.expect_value(t, x.xform, p.xform)
			testing.expect_value(t, x.tape.bounds, p.tape.bounds)
			same_field(t, &x.tape, &p.tape)
		}
		for &x in out {
			testing.expect(t, len(x.tape.instrs) > 0 && x.tape.point_regs <= 512 && x.tape.dist_regs <= 512)
			for ins in x.tape.instrs {
				testing.expect(t, int(ins.material) < len(s.materials))
			}
			check_bounds(t, &x.tape, 14, 1e9)
		}
	}
}

@(test)
node_tapes_bodies :: proc(t: ^testing.T) {
	src := `
part plate(at=[100, 0, 0], mat=steel) {
	subtract(at=[0, 0, 5]) {
		box([20, 20, 4])
		cylinder(r=3, h=10, at=[2, 0, 0])
		plane(axis=[1, 0, 0], d=-5)
		sphere(1, at=[500, 0, 0])
	}
}
`
	d := load(t, src)
	defer core.doc_destroy(&d)
	cut, hole, plane, far := nth(&d, .Subtract), nth(&d, .Cylinder), nth(&d, .Plane), nth(&d, .Sphere)
	steel, _ := core.find_material(core.MATERIALS[:], "steel")
	out := lang.node_tapes(&d, {cut, hole, plane, far, hole, 60000, 0, nth(&d, .Part)})
	defer free_tapes(out)
	testing.expect_value(t, len(out), 5)
	h := tape_of(out, hole)
	near(t, reference(&h.tape, {2, 0, 5}), -3)
	near(t, h.tape.bounds.min.z, 0)
	near(t, h.tape.bounds.max.x, 5)
	testing.expect_value(t, len(h.tape.instrs), 2)
	testing.expect_value(t, h.tape.instrs[1].material, steel)
	near(t, h.xform[0, 3], 100)
	c := tape_of(out, cut)
	testing.expect(t, reference(&c.tape, {2, 0, 5}) > 2.9 && reference(&c.tape, {8, 8, 5}) < 0)
	p := tape_of(out, plane)
	testing.expect(t, p.tape.bounds.min.x > -40 && reference(&p.tape, {-8, 0, 5}) < 0 && reference(&p.tape, {-300, 0, 5}) > 0)
	check_bounds(t, &p.tape, 20, 1)
	testing.expect(t, tape_of(out, far) != nil)
}

@(test)
node_tapes_sketches :: proc(t: ^testing.T) {
	src := `
extrude(h=30, at=[0, 0, 50]) { circle(4, at=[10, 0, 0]) }
extrude(h=30, twist=90, at=[0, 0, 100], rot=[90, 0, 0]) { rect([6, 2], at=[1, 0, 0]) }
revolve(d=5, at=[0, 0, -50]) { subtract { circle(3) circle(1) } }
def ring(r=7) { circle(r) }
def lump(r=2) { sphere(r, at=[9, 0, 0]) }
`
	d := load(t, src)
	defer core.doc_destroy(&d)
	ids := [?]core.Node_Id{nth(&d, .Circle), nth(&d, .Rect), nth(&d, .Subtract), nth(&d, .Circle, 3), nth(&d, .Sphere)}
	out := lang.node_tapes(&d, ids[:])
	defer free_tapes(out)
	testing.expect_value(t, len(out), 5)
	at := [5]core.Vec3{{10, 0, 50}, {1, 0, 100}, {5, 0, -48}, {0, 0, 0}, {9, 0, 0}}
	low := [5]core.Vec3{{6, -4, 49.5}, {-2, -0.5, 99}, {2, -0.5, -53}, {-7, -7, -0.5}, {7, -2, -2}}
	high := [5]core.Vec3{{14, 4, 50.5}, {4, 0.5, 101}, {8, 0.5, -47}, {7, 7, 0.5}, {11, 2, 2}}
	for id, i in ids {
		x := tape_of(out, id)
		if !testing.expectf(t, x != nil, "sketch %d is missing", i) {
			continue
		}
		testing.expectf(t, reference(&x.tape, at[i]) < 0, "sketch %d is in the wrong place", i)
		for a in 0 ..< 3 {
			near(t, x.tape.bounds.min[a], low[i][a])
			near(t, x.tape.bounds.max[a], high[i][a])
		}
		check_bounds(t, &x.tape, 32, 0.1)
	}
}

@(test)
node_tapes_placement :: proc(t: ^testing.T) {
	src := `
def leg(h=10) { cylinder(r=2, h=h) }
part table {
	mirror([1, 0, 0]) { use leg(h=30, at=[20, 0, 0]) }
	for i(0, 3) { box(1, at=[i * 5, 0, 0]) }
	group(scale=2) { sphere(3, at=[1, 0, 0]) }
}
part arm(at=[0, 0, 40]) { capsule([0, 0, 0], [30, 0, 0], r=3) }
joint hinge(revolute, a=table, b=arm, at=[0, 0, 40], axis=[0, 0, 1], value=90)
group { sphere(3, at=[1, 0, 0]) }
group { sphere(6, at=[2, 0, 0]) }
`
	d := load(t, src)
	defer core.doc_destroy(&d)
	hidden := nth(&d, .Sphere, 1)
	d.nodes[hidden].flags += {.Hidden}
	before := len(d.nodes)
	ids := [?]core.Node_Id{nth(&d, .Cylinder), nth(&d, .Box), nth(&d, .Capsule), nth(&d, .Sphere), hidden, nth(&d, .Sphere, 2), nth(&d, .Mirror), nth(&d, .For), nth(&d, .Group, 1)}
	out := lang.node_tapes(&d, ids[:])
	defer free_tapes(out)
	testing.expect_value(t, len(d.nodes), before)
	leg := tape_of(out, ids[0])
	near(t, leg.tape.bounds.max.z - leg.tape.bounds.min.z, 30)
	near(t, leg.tape.bounds.min.x, 18)
	near(t, tape_of(out, ids[1]).tape.bounds.max.x, 0.5)
	arm := tape_of(out, ids[2])
	tip := arm.xform * core.Vec4{30, 0, 0, 1}
	near(t, tip.y, 30)
	near(t, tip.z, 40)
	testing.expect_value(t, tape_of(out, hidden).part, core.ROOT)
	near(t, tape_of(out, hidden).tape.bounds.max.x, 4)
	testing.expect_value(t, tape_of(out, ids[3]).hash, tape_of(out, ids[5]).hash)
	testing.expect(t, tape_of(out, hidden).hash != tape_of(out, ids[5]).hash)
	near(t, tape_of(out, ids[6]).tape.bounds.min.x, -22)
	near(t, tape_of(out, ids[7]).tape.bounds.max.x, 15.5)
	testing.expect(t, tape_of(out, ids[8]) == nil)
	testing.expect(t, math.abs(leg.xform[0, 0] - 1) < 1e-6)
}

@(test)
node_tapes_survive_anything :: proc(t: ^testing.T) {
	empty: core.Document
	none := lang.node_tapes(&empty, {0, 1, 2, 99})
	testing.expect_value(t, len(none), 0)
	free_tapes(none)
	for seed in 0 ..< 60 {
		f := EXAMPLES[seed % len(EXAMPLES)]
		d := load(t, string(f.data))
		defer core.doc_destroy(&d)
		for _ in 0 ..< 6 {
			id := core.Node_Id(1 + rand.int_max(len(d.nodes) - 1))
			switch rand.int_max(3) {
			case 0:
				d.nodes[id].flags += {.Hidden}
			case 1:
				if id != core.ROOT && .Dead not_in d.nodes[id].flags {
					core.remove_node(&d, id)
				}
			case 2:
				#partial switch d.nodes[id].kind {
				case .Box, .Sphere, .Cylinder:
					d.nodes[id].kind = .Circle
				case .Circle, .Rect:
					d.nodes[id].kind = .Plane
				}
			}
		}
		want: [24]core.Node_Id
		for &w in want {
			w = core.Node_Id(rand.int_max(len(d.nodes) + 3))
		}
		out := lang.node_tapes(&d, want[:])
		for &x in out {
			for ins in x.tape.instrs {
				testing.expect(t, int(ins.param) <= len(x.tape.params) && int(ins.out) < max(x.tape.point_regs, x.tape.dist_regs))
			}
			reference(&x.tape, {1, 2, 3})
		}
		free_tapes(out)
	}
}
