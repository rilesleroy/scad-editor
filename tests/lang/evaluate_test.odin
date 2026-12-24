package lang_tests

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "z:core"
import "z:lang"

run :: proc(t: ^testing.T, src: string, loc := #caller_location) -> ^core.Scene {
	d := load(t, src, loc)
	defer core.doc_destroy(&d)
	return lang.evaluate(&d)
}

clean :: proc(t: ^testing.T, src: string, loc := #caller_location) -> ^core.Scene {
	s := run(t, src, loc)
	for x in s.diags {
		testing.expectf(t, false, "%s: %s", x.code, x.message, loc = loc)
	}
	return s
}

check_bounds :: proc(t: ^testing.T, tape: ^core.Tape, steps: int, slack: f32, loc := #caller_location) {
	testing.expect(t, len(tape.instrs) > 0 && tape.point_regs >= 1 && tape.dist_regs >= 1, loc = loc)
	for ins in tape.instrs {
		testing.expect(t, int(ins.param) <= len(tape.params), loc = loc)
	}
	box := tape.bounds
	size := box.max - box.min
	pad := max(size.x, size.y, size.z) * 0.12 + 0.5
	found := core.EMPTY_AABB
	n := f32(steps - 1)
	for i in 0 ..< steps {
		for j in 0 ..< steps {
			for k in 0 ..< steps {
				u := core.Vec3{f32(i), f32(j), f32(k)} / n
				p := box.min - pad + (size + 2 * pad) * u
				if reference(tape, p) <= 0 {
					core.aabb_add(&found, p)
				}
			}
		}
	}
	for a in 0 ..< 3 {
		testing.expectf(t, found.min[a] >= box.min[a] - 1e-3 && found.max[a] <= box.max[a] + 1e-3, "surface leaves its bounds: %v in %v", found, box, loc = loc)
		cell := (size[a] + 2 * pad) / n
		if slack < 1e8 {
			testing.expectf(t, found.min[a] <= box.min[a] + cell + slack && found.max[a] >= box.max[a] - cell - slack, "bounds are loose: %v in %v", found, box, loc = loc)
		}
	}
}

dist :: proc(s: ^core.Scene, part: int, p: core.Vec3) -> f32 {
	return reference(&s.parts[part].tape, p)
}

near :: proc(t: ^testing.T, got, want: f32, tolerance: f32 = 1e-3, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= tolerance, "got %v, want %v", got, want, loc = loc)
}

near3 :: proc(t: ^testing.T, got, want: core.Vec3, tolerance: f32 = 1e-3, loc := #caller_location) {
	testing.expectf(t, linalg.length(got - want) <= tolerance, "got %v, want %v", got, want, loc = loc)
}

SHAPES := [?]string {
	"box([10, 6, 4], r=1%s)",
	"sphere(5%s)",
	"ellipsoid([12, 6, 4]%s)",
	"cylinder(r=3, h=12, k=0.5%s)",
	"cone(r1=5, r2=2, h=9%s)",
	"capsule([1, 2, 3], [-4, 5, 9], r=1.5%s)",
	"torus(r1=7, r2=1.5%s)",
	"prism(n=6, r=4, h=9%s)",
	"wedge([10, 5, 7]%s)",
	"extrude(h=7%s) { rect([10, 5], r=1) }",
	"extrude(h=7%s) { circle(4) }",
	"extrude(h=7%s) { slot([12, 4]) }",
	"extrude(h=7%s) { polygon([[0, 0], [9, 0], [2, 6]], r=0.5) }",
	"extrude(h=7%s) { star(n=5, r1=6, r2=3) }",
	"extrude(h=9, taper=0.5%s) { rect([10, 5]) }",
	"extrude(h=9, taper=1.6%s) { circle(3) }",
	"extrude(h=9, twist=70%s) { rect([10, 5]) }",
	"revolve(%s) { rect([2, 6], at=[5, 1]) }",
	"revolve(angle=70%s) { rect([2, 6], at=[5, 1]) }",
	"revolve(angle=250%s) { circle(2, at=[6, 0]) }",
	"revolve(d=4%s) { circle(2) }",
	"union(k=1%s) { box([9, 3, 3]) box([3, 9, 3]) }",
	"union(k=2%s) { box([6, 6, 3]) box([6, 6, 3], at=[6, 0, 0]) }",
	"subtract(k=0.5%s) { box([9, 5, 3]) sphere(2) }",
	"intersect(%s) { box([9, 5, 3]) sphere(4) }",
	"shell(1%s) { box([9, 5, 4]) }",
	"offset(1%s) { box([9, 5, 4]) }",
	"mirror([1, 0, 0]%s) { box([3, 4, 5], at=[4, 1, 0]) }",
	"mirror([1, 0, 0]%s) { box([3, 4, 5], at=[1, 1, 0]) }",
	"mirror([1, 1, 0]%s) { sphere(2, at=[4, 1, 0]) }",
	"grid(n=[2, 3], step=[6, 5]%s) { box([3, 2, 2]) }",
	"polar(n=5, r=7%s) { box([3, 2, 2]) }",
}

@(test)
bounds_are_safe_and_tight :: proc(t: ^testing.T) {
	PLACES := [?]string{"", "at=[3, -7, 2]", "at=[1, 2, 3], rot=[90, 0, 90]", "scale=1.7, at=[5, 0, 1]", "rot=[30, 40, 50], at=[2, 1, 0], scale=0.6"}
	for shape in SHAPES {
		for place, i in PLACES {
			args := place
			if place != "" && !strings.contains(shape, "(%s") {
				args = strings.concatenate({", ", place}, context.temp_allocator)
			}
			src, _ := strings.replace(shape, "%s", args, 1, context.temp_allocator)
			s := clean(t, src)
			defer lang.scene_free(s)
			if len(s.parts) != 1 {
				testing.expectf(t, false, "%s made %d parts", src, len(s.parts))
				continue
			}
			loose := strings.contains(shape, "k=2") || strings.contains(shape, "k=1")
			loose |= strings.contains(shape, "twist") || strings.contains(shape, "intersect") || strings.contains(shape, "r=0.5") || strings.contains(shape, "wedge")
			check_bounds(t, &s.parts[0].tape, 27, 1e9 if i == 4 else 1.7 if loose else 0.35)
			if testing.failed(t) {
				testing.expectf(t, false, "in %s", src)
				return
			}
		}
	}
}

@(test)
transforms_match_matrices :: proc(t: ^testing.T) {
	s := clean(t, "group(at=[5, 6, 7], rot=[10, 20, 30], scale=2) { group(at=[1, 0, 0], rot=45) { box([3, 4, 5], at=[1, 1, 1], rot=[0, 90, 0]) } }")
	defer lang.scene_free(s)
	turn :: proc(x, y, z: f32) -> core.Mat4 {
		r := linalg.matrix4_rotate_f32(math.to_radians(z), {0, 0, 1})
		r = r * linalg.matrix4_rotate_f32(math.to_radians(y), {0, 1, 0})
		return r * linalg.matrix4_rotate_f32(math.to_radians(x), {1, 0, 0})
	}
	m := linalg.matrix4_translate_f32({5, 6, 7}) * turn(10, 20, 30) * linalg.matrix4_scale_f32({2, 2, 2})
	m = m * linalg.matrix4_translate_f32({1, 0, 0}) * turn(0, 0, 45) * linalg.matrix4_translate_f32({1, 1, 1}) * turn(0, 90, 0)
	inverse := linalg.matrix4_inverse(m)
	for _ in 0 ..< 200 {
		p := core.Vec3{rand.float32() * 40 - 15, rand.float32() * 40 - 15, rand.float32() * 40 - 15}
		q := (inverse * core.Vec4{p.x, p.y, p.z, 1}).xyz
		near(t, dist(s, 0, p), 2 * box3(q, {1.5, 2, 2.5}, 0), 1e-3)
	}
	testing.expect_value(t, len(s.parts[0].tape.instrs), 2)
}

@(test)
booleans :: proc(t: ^testing.T) {
	s := clean(t, "part a { subtract { box(10) sphere(3) let r(1) for x(-4, 4, 8) { sphere(r, at=[x, 4, 4]) } } } part b { intersect { box(10) sphere(6) plane([0, 0, 1], d=1) } } part c { shell(1) { box(10) } }")
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.parts), 3)
	near(t, dist(s, 0, {0, 0, 0}), 3)
	near(t, dist(s, 0, {0, 0, 4}), -1)
	near(t, dist(s, 0, {4, 4, 4}), 1)
	near(t, dist(s, 0, {-4, 4, 4}), 1)
	near(t, dist(s, 1, {0, 0, 2}), 1)
	near(t, dist(s, 1, {0, 0, 0}), -1)
	near(t, s.parts[1].tape.bounds.max.z, 1)
	near(t, dist(s, 2, {0, 0, 0}), 4)
	near(t, dist(s, 2, {0, 0, 4.5}), -0.5)
}

@(test)
labels :: proc(t: ^testing.T) {
	d := load(t, "material mine(steel, rough=0.2) part a(mat=mine) { subtract { box(10) group(mat=brass) { sphere(3) } } }")
	defer core.doc_destroy(&d)
	s := lang.evaluate(&d)
	defer lang.scene_free(s)
	part := s.parts[0]
	testing.expect_value(t, s.materials[part.material].name, "mine")
	testing.expect_value(t, s.materials[part.material].rough, 0.2)
	testing.expect_value(t, s.materials[part.material].density, 7.85)
	box, ball := part.tape.instrs[0], part.tape.instrs[1]
	testing.expect_value(t, box.material, part.material)
	testing.expect_value(t, d.nodes[box.node].kind, core.Kind.Box)
	testing.expect_value(t, s.materials[ball.material].name, "brass")
	testing.expect_value(t, d.nodes[ball.node].kind, core.Kind.Sphere)
}

@(test)
hashes :: proc(t: ^testing.T) {
	hash :: proc(t: ^testing.T, src: string) -> u64 {
		s := clean(t, src)
		defer lang.scene_free(s)
		return s.parts[0].hash
	}
	a := hash(t, "part a(at=[0, 0, 0], rot=0) { box([5, 6, 7], at=[1, 0, 0]) }")
	b := hash(t, "part a(at=[9, 8, 7], rot=33) { box([5, 6, 7], at=[1, 0, 0]) }")
	c := hash(t, "part a(at=[0, 0, 0], rot=0) { box([5, 6, 7.01], at=[1, 0, 0]) }")
	m := hash(t, "part a(at=[0, 0, 0], rot=0) { box([5, 6, 7], at=[1, 0, 0], mat=steel) }")
	testing.expect_value(t, a, b)
	testing.expect(t, a != c && a != m && c != m)
	x := hash(t, "board b(20) { comp R1(\"0402\", at=[1, 0]) }")
	y := hash(t, "board b(20, at=[0, 0, 5]) { comp R1(\"0402\", at=[1, 0]) }")
	z := hash(t, "board b(20) { comp R1(\"0402\", at=[2, 0]) }")
	testing.expect(t, x == y && x != z)
}

@(test)
fold_is_used_when_safe :: proc(t: ^testing.T) {
	s := clean(t, "part a { mirror([1, 0, 0]) { sphere(2, at=[5, 0, 0]) } } part b { mirror([1, 0, 0]) { sphere(2, at=[-5, 0, 0]) } } part c { mirror([1, 0, 0]) { sphere(2, at=[1, 0, 0]) } }")
	defer lang.scene_free(s)
	testing.expect_value(t, s.parts[0].tape.instrs[0].op, core.Tape_Op.Point_Mirror)
	testing.expect_value(t, s.parts[1].tape.instrs[0].op, core.Tape_Op.Point_Mirror)
	for x in ([2]f32{-5, 5}) {
		near(t, dist(s, 0, {x, 0, 0}), -2)
		near(t, dist(s, 1, {x, 0, 0}), -2)
	}
	near(t, dist(s, 2, {1, 0, 0}), -2)
	near(t, dist(s, 2, {-1, 0, 0}), -2)
	near(t, dist(s, 2, {-3.5, 0, 0}), 0.5)
}

@(test)
mirrored_parts_keep_rigid_poses :: proc(t: ^testing.T) {
	s := clean(t, "mirror([1, 0, 0]) { part leg(at=[10, 0, 0], rot=30) { box([6, 2, 2], at=[3, 1, 0]) } }")
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.parts), 2)
	testing.expect_value(t, s.parts[1].name, "leg2")
	a, b := s.parts[0], s.parts[1]
	near(t, linalg.determinant(b.xform), 1)
	ia, ib := linalg.matrix4_inverse(a.xform), linalg.matrix4_inverse(b.xform)
	for _ in 0 ..< 100 {
		p := core.Vec3{rand.float32() * 30, rand.float32() * 20 - 10, rand.float32() * 6 - 3}
		pa := (ia * core.Vec4{p.x, p.y, p.z, 1}).xyz
		pb := (ib * core.Vec4{-p.x, p.y, p.z, 1}).xyz
		near(t, reference(&a.tape, pa), reference(&b.tape, pb))
	}
}

@(test)
patterns :: proc(t: ^testing.T) {
	s := clean(t, "part a { grid(n=[3, 2], step=[10, 8]) { sphere(1) } } part b { polar(n=4, r=5) { sphere(1) } } part c { polar(n=3, r=5, angle=180) { sphere(1) } }")
	defer lang.scene_free(s)
	for x in ([3]f32{-10, 0, 10}) {
		for y in ([2]f32{-4, 4}) {
			near(t, dist(s, 0, {x, y, 0}), -1)
		}
	}
	for p in ([4]core.Vec3{{5, 0, 0}, {0, 5, 0}, {-5, 0, 0}, {0, -5, 0}}) {
		near(t, dist(s, 1, p), -1)
	}
	near(t, dist(s, 2, {-5, 0, 0}), -1)
	near(t, dist(s, 2, {0, 5, 0}), -1)
	testing.expect(t, dist(s, 2, {0, -5, 0}) > 1)
}

@(test)
definitions :: proc(t: ^testing.T) {
	s := clean(t, `
def peg { param r(1) param h(r*4) let top(h/2) cylinder(r=r, h=h) sphere(r, at=[0, 0, top]) children }
param r(9)
part a { use peg }
part b { use peg(2) }
part c { let q(3) use peg(h=20, r=q, at=[q, 0, 0]) { box(q, at=[10, 0, 0]) } }
def outer { param r(5) use peg(r=r) { children } }
part d { use outer { sphere(2, at=[30, 0, 0]) } }
`)
	defer lang.scene_free(s)
	near(t, s.parts[0].tape.bounds.max.z, 3)
	near(t, s.parts[1].tape.bounds.max.z, 6)
	near(t, s.parts[2].tape.bounds.max.z, 13)
	near(t, s.parts[2].tape.bounds.max.x, 14.5)
	near(t, s.parts[3].tape.bounds.max.x, 32)
	near(t, s.parts[3].tape.bounds.min.x, -5)
	testing.expect_value(t, len(s.params), 1)
}

@(test)
globals_in_any_order :: proc(t: ^testing.T) {
	s := clean(t, "part a { box(size) } let size(half*2) param half(4, max=9, doc=\"Half size\") param on(true) param tint(steel)")
	defer lang.scene_free(s)
	near(t, s.parts[0].tape.bounds.max.x, 4)
	testing.expect_value(t, len(s.params), 3)
	p := s.params[0]
	testing.expect(t, p.is_number && p.value == 4 && p.max == 9 && p.min == 0 && p.step > 0)
	testing.expect_value(t, p.label, "Half size")
	testing.expect(t, !s.params[1].is_number && !s.params[2].is_number)
}

@(test)
conditions_and_loops :: proc(t: ^testing.T) {
	s := clean(t, "param full(1) part a { for i(0, 3) { if(i % 2 == 0 && full) { box(1, at=[i*5, 0, 0]) } } if(!full) { sphere(50) } for j(3, 0) { sphere(99) } for j(3, 1, -1) { box(1, at=[0, j, 0]) } }")
	defer lang.scene_free(s)
	b := s.parts[0].tape.bounds
	near3(t, b.max, {10.5, 3.5, 0.5})
	near3(t, b.min, {-0.5, -0.5, -0.5})
}

@(test)
implicit_model :: proc(t: ^testing.T) {
	s := clean(t, "box(4) group(at=[10, 0, 0]) { part p(at=[1, 0, 0], buy=\"M3 screw\") { sphere(1) } sphere(2) }")
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.parts), 2)
	testing.expect_value(t, s.parts[0].name, "p")
	testing.expect_value(t, s.parts[0].kind, core.Part_Kind.Bought)
	testing.expect_value(t, s.parts[0].bought, "M3 screw")
	near3(t, s.parts[0].xform[3].xyz, {11, 0, 0})
	near3(t, s.parts[0].tape.bounds.max, {1, 1, 1})
	testing.expect_value(t, s.parts[1].name, "model")
	near(t, s.parts[1].tape.bounds.max.x, 12)
}

@(test)
forward_kinematics :: proc(t: ^testing.T) {
	s := clean(t, `
part base { box(4) }
part upper(at=[0, 0, 10]) { box(1) }
part lower(at=[0, 0, 20]) { box(1) }
part tip(at=[0, 0, 25]) { box(1) }
joint bend(revolute, a=upper, b=lower, axis=[0, 1, 0], at=[0, 0, 15], value=90)
joint swing(revolute, a=base, b=upper, axis=[0, 1, 0], at=[0, 0, 5], value=90)
joint push(prismatic, a=lower, b=tip, axis=[0, 0, 2], at=[0, 0, 25], min=0, max=9, value=3)
`)
	defer lang.scene_free(s)
	near3(t, s.parts[1].xform[3].xyz, {5, 0, 5})
	near3(t, s.parts[2].xform[3].xyz, {10, 0, 0})
	near3(t, s.parts[3].xform[3].xyz, {10, 0, -8})
	near3(t, s.parts[1].xform[2].xyz, {1, 0, 0})
	testing.expect_value(t, s.joints[0].parent, 1)
	testing.expect_value(t, s.joints[0].child, 2)
	near(t, s.joints[0].value, math.PI / 2)
	near3(t, s.joints[0].origin, {0, 0, 15})
	testing.expect_value(t, s.parts[2].joint, 0)
	testing.expect_value(t, s.parts[0].joint, -1)
}

@(test)
joints_in_loops_find_their_part :: proc(t: ^testing.T) {
	s := clean(t, "part body { box(4) } for i(0, 2) { joint axle(continuous, a=body, b=wheel, axis=[0, 1, 0]) part wheel(at=[i*10, 0, 0]) { sphere(1) } }")
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.joints), 3)
	for j, i in s.joints {
		testing.expect_value(t, j.child, i + 1)
		testing.expect_value(t, j.parent, 0)
	}
	testing.expect_value(t, s.joints[2].name, "axle3")
	testing.expect_value(t, s.parts[3].name, "wheel3")
}

@(test)
boards :: proc(t: ^testing.T) {
	s := clean(t, `
def pair { param x(0) comp R("0402", value=4.7k, at=[x, 0], type=r) net MID([R.1]) }
board b([40, 20], r=2, at=[0, 0, 5], layers=4, mask=mask_green) {
  group(at=[5, 0], rot=90) {
    comp U1(soic8, value=NE555, at=[1, 0], rot=[0, 0, 10], side=bottom, power=0.2)
    trace(MID, [[0, 0], [2, 0]], w=0.4, layer=in2)
    via(MID, at=[2, 0], d=0.8, hole=0.4)
  }
  use pair(x=-5)
  use pair(x=-8)
  zone(MID, layer=bottom, points=[[0, 0], [5, 0], [5, 5]])
  hole MH(3, at=[-17, 7])
  net VCC([U1.8])
  source bat(MID, VCC, volts=5, freq=1k, duty=0.5)
  probe out(MID)
}
part lid(at=[0, 0, 20]) { box(3) }
joint stay(fixed, a=lid, b=b)
`)
	defer lang.scene_free(s)
	b := s.boards[0]
	u := b.comps[0]
	near(t, u.at.x, 5)
	near(t, u.at.y, 1)
	near(t, u.rot, math.to_radians(f32(100)))
	testing.expect(t, u.side == .Bottom && u.footprint == "soic8" && u.value == "NE555")
	testing.expect_value(t, b.comps[1].name, "R")
	testing.expect_value(t, b.comps[2].name, "R2")
	testing.expect_value(t, b.comps[2].value, "4.7k")
	testing.expect_value(t, len(b.nets), 2)
	testing.expect_value(t, len(b.nets[0].pins), 2)
	testing.expect_value(t, b.nets[0].pins[0].comp, "R")
	testing.expect_value(t, b.nets[0].pins[1].comp, "R2")
	testing.expect_value(t, b.traces[0].layer, 2)
	near(t, b.traces[0].path[1].y, 2)
	near(t, b.traces[0].path[1].x, 5)
	near(t, b.vias[0].drill, 0.4)
	testing.expect_value(t, b.zones[0].layer, 3)
	testing.expect_value(t, len(b.zones[0].points), 3)
	testing.expect(t, b.sources[0].has_duty && b.sources[0].freq == 1000)
	testing.expect_value(t, s.materials[b.mask].name, "mask_green")
	part := s.parts[0]
	testing.expect(t, part.kind == .Board && part.board == 0 && part.name == "b" && part.joint == 0)
	near(t, part.xform[3].z, 5)
	near(t, dist(s, 0, {-17, 7, 0}), 1.5)
	near(t, dist(s, 0, {0, 0, 0}), -0.8)
	near(t, reference(&b.outline, {-17, 7, 0}), -3)
	testing.expect(t, !b.custom_outline)
}

@(test)
joints_carry_boards :: proc(t: ^testing.T) {
	s := clean(t, `
part base { box(10) }
part arm(at=[0, 0, 20]) { box([40, 10, 4]) }
board fixed_one([10, 10], at=[-50, 0, 0]) { comp R1("0402", at=[1, 0]) }
board moving([20, 10], at=[30, 0, 25]) { comp R2("0402", at=[5, 0]) }
joint turn(revolute, a=base, b=arm, at=[0, 0, 20], axis=[0, 0, 1], value=90)
joint lift(prismatic, a=arm, b=moving, axis=[0, 0, 1], value=7)
`)
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.boards), 2)
	for p in s.parts {
		if p.board >= 0 {
			testing.expect_value(t, s.boards[p.board].xform, p.xform)
		}
	}
	still := s.boards[0].xform * core.Vec4{1, 0, 0, 1}
	near(t, still.x, -49)
	at := s.boards[1].xform * core.Vec4{5, 0, 0, 1}
	near(t, at.x, 0)
	near(t, at.y, 35)
	near(t, at.z, 32)
}

@(test)
board_with_custom_outline :: proc(t: ^testing.T) {
	s := clean(t, "board ring(60) { subtract { circle(20) circle(8) } comp R1(\"0402\", at=[14, 0]) }")
	defer lang.scene_free(s)
	b := s.boards[0]
	testing.expect(t, b.custom_outline)
	near(t, b.size.x, 40)
	near(t, reference(&b.outline, {0, 0, 0}), 8)
	near(t, reference(&s.parts[0].tape, {14, 0, 0}), -0.8)
}

@(test)
checks :: proc(t: ^testing.T) {
	s := clean(t, "param most(50) part a { box(1) } part b { box(1, at=[9, 0, 0]) } check all(gap(a, b) > 2 && mass(a) <= most*2 && 3 < size_x(b)) check(1 + 1 == 2) check(false) check bad(2 > 3)")
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.checks), 6)
	c := s.checks[0]
	testing.expect(t, c.name == "all" && c.lhs.fn == .Gap && c.lhs.a == "a" && c.lhs.b == "b" && c.op == .Gt && c.rhs.constant == 2 && !c.done)
	testing.expect(t, s.checks[1].lhs.fn == .Mass && s.checks[1].rhs.constant == 100)
	testing.expect(t, s.checks[2].rhs.fn == .Size_X && s.checks[2].lhs.constant == 3)
	testing.expect(t, s.checks[3].done && s.checks[3].pass && s.checks[3].name == "1 + 1 == 2")
	testing.expect(t, s.checks[4].done && !s.checks[4].pass)
	testing.expect(t, s.checks[5].done && !s.checks[5].pass)
}

@(test)
problems_are_reported :: proc(t: ^testing.T) {
	cases := [?][2]string {
		{"box(wal) param wall(3)", "unknown"},
		{"let a(b) let b(a) box(a)", "cycle"},
		{"def a { use b } def b { use a } use a", "recursion"},
		{"def a { use a } use a", "recursion"},
		{"use nothing", "unknown"},
		{"def a { param r(1) sphere(r) } use a(q=3)", "arguments"},
		{"def a { param r(1) sphere(r) } use a(1, 2)", "arguments"},
		{"sphere(-3)", "range"},
		{"sphere(0)", "range"},
		{"box([1, 2])", "type"},
		{"box(\"big\")", "type"},
		{"cylinder(r=2)", "missing"},
		{"circle(3)", "sketch"},
		{"extrude(4) { sphere(2) }", "sketch"},
		{"extrude(4) { circle(2, rot=[10, 0, 0]) }", "sketch"},
		{"extrude(4) { extrude(3) { circle(2) } }", "sketch"},
		{"for i(0, 1e9) { box(1) }", "limit"},
		{"for i(0, 9999) { for j(0, 9999) { box(1) } }", "limit"},
		{"grid(n=[1000, 1000, 1000], step=[1, 1, 1]) { box(1) }", "limit"},
		{"for i(0, 9999) { for j(0, 9999) { let x(i) } }", "limit"},
		{"for i(0, 5, 0) { box(1) }", "range"},
		{"box(1/0)", "math"},
		{"box(sqrt(-1))", "math"},
		{"box(foo(1))", "unknown"},
		{"box(mass(a))", "query"},
		{"box([1, 2, 3][7])", "index"},
		{"sphere(2, mat=unobtanium)", "unknown"},
		{"plane([0, 0, 1])", "unbounded"},
		{"plane([0, 0, 0])", "range"},
		{"subtract { box(1) part a { box(1) } }", "misplaced"},
		{"comp R1(\"0402\")", "misplaced"},
		{"children", "misplaced"},
		{"board b(9) { sphere(2) }", "sketch"},
		{"board b(9) { net N([U1.1]) }", "unknown"},
		{"board b(9) { net N([U1]) }", "type"},
		{"board b(9) { comp U1(soic8) comp U1(soic8) }", "duplicate"},
		{"board b(9) { trace(N, [[1, 2]]) }", "range"},
		{"board b(9) { via(N) }", "net"},
		{"board b(9) { trace(N, [[1, 2], [3, 4]], layer=in1) }", "range"},
		{"part a { box(1) } joint j(revolute, a=a, b=zz, axis=[0, 0, 1])", "unknown"},
		{"part a { box(1) } joint j(revolute, a=a, b=a, axis=[0, 0, 1])", "joint"},
		{"part a { box(1) } part b { box(1) } joint j(fixed, a=a, b=b) joint k(fixed, a=b, b=a)", "joint"},
		{"part a { box(1) } part b { box(1) } joint j(fixed, a=a, b=b) joint k(fixed, a=a, b=b)", "joint"},
		{"part a { box(1) } part b { box(1) } joint j(wobbly, a=a, b=b)", "type"},
		{"part a { }", "empty"},
		{"part a { box(1) } part a { box(2) }", "duplicate"},
		{"part a { box(1) } check c(gap(a, b) > 1)", "unknown"},
		{"part a { box(1) } check c(mass(a)*2 > 1)", "check"},
		{"part a { box(1) } check c(mass(a) > 1 || mass(a) < 3)", "check"},
		{"check c(voltage(N) > 1)", "unknown"},
		{"polygon([[0, 0], [1, 1]])", "sketch"},
		{"extrude(3) { polygon([[0, 0], [1, 1]]) }", "range"},
		{"extrude(3) { polygon([1, 2, 3]) }", "type"},
		{"revolve() { circle(2, at=[-9, 0]) }", "range"},
		{"intersect { box(1) box(1, at=[9, 0, 0]) }", "empty"},
		{"box(1, at=[1e9, 0, 0])", "range"},
		{"param a(5, max=3)", "range"},
		{"let a([1, 2] + [1, 2, 3]) box(a)", "type"},
	}
	for c in cases {
		d := load(t, c[0])
		defer core.doc_destroy(&d)
		s := lang.evaluate(&d)
		defer lang.scene_free(s)
		found := false
		for x in s.diags {
			found ||= x.code == c[1]
			testing.expect(t, x.message != "" && int(x.end) <= len(c[0]))
		}
		testing.expectf(t, found, "%s should report %s, got %v", c[0], c[1], s.diags[:])
	}
}

@(test)
missing_document_is_empty :: proc(t: ^testing.T) {
	d: core.Document
	s := lang.evaluate(&d)
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.parts), 0)
	testing.expect(t, len(s.materials) == len(core.MATERIALS))
	lang.scene_free(nil)
}

@(test)
twist_and_taper_raise_lipschitz :: proc(t: ^testing.T) {
	s := clean(t, "part a { extrude(20, twist=180) { rect([20, 4]) } } part b { extrude(20, taper=0.4) { circle(5) } } part c { extrude(20) { circle(5) } }")
	defer lang.scene_free(s)
	testing.expect_value(t, s.parts[2].tape.lipschitz, 1)
	for i in 0 ..< 2 {
		tape := &s.parts[i].tape
		steepest: f32
		size := tape.bounds.max - tape.bounds.min
		for _ in 0 ..< 20000 {
			p := tape.bounds.min + size * core.Vec3{rand.float32(), rand.float32(), rand.float32()}
			d := reference(tape, p)
			for a in 0 ..< 3 {
				q := p
				q[a] += 0.01
				steepest = max(steepest, abs(reference(tape, q) - d) * 100)
			}
		}
		testing.expectf(t, steepest <= tape.lipschitz * 1.02 && steepest * 4 >= tape.lipschitz, "slope %v, lipschitz %v", steepest, tape.lipschitz)
	}
}
