package test_sdf

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import "z:core"
import "z:sdf"

POINTS :: 4000

compare :: proc(t: ^testing.T, name: string, k: ^Kit, spread: f32, tolerance: f64, reference: proc(p: P3) -> f64, loc := #caller_location) {
	tape := kit_tape(k)
	worst, inside, outside := 0.0, 0, 0
	at: core.Vec3
	for _ in 0 ..< POINTS {
		p := random_point(spread)
		want := reference({f64(p.x), f64(p.y), f64(p.z)})
		got := f64(sdf.eval(&tape, p))
		if want < 0 {
			inside += 1
		} else {
			outside += 1
		}
		if abs(got - want) > worst {
			worst = abs(got - want)
			at = p
		}
	}
	testing.expectf(t, worst < tolerance, "%s is off by %v at %v: got %v want %v", name, worst, at, sdf.eval(&tape, at), reference({f64(at.x), f64(at.y), f64(at.z)}), loc = loc)
	testing.expectf(t, inside > 20 && outside > 20, "%s sampled %d inside, %d outside", name, inside, outside, loc = loc)
}

single :: proc(op: core.Tape_Op, count: int, params: ..f32) -> Kit {
	k := kit_make({50, 50, 50})
	shape_n(&k, op, 0, count, 1, ..params)
	return k
}

flat_shape :: proc(op: core.Tape_Op, count: int, half: f32, params: ..f32) -> Kit {
	k := kit_make({50, 50, 50})
	d := shape_n(&k, op, 0, count, 1, ..params)
	push(&k, .Extrude_Cap, d, d, 0, 0, 1, half)
	return k
}

@(test)
box_matches :: proc(t: ^testing.T) {
	seed(t, 1)
	k := single(.Box, 0, 5, 3, 2, 0)
	defer kit_free(&k)
	compare(t, "box", &k, 8, 2e-5, proc(p: P3) -> f64 {return box_distance(p, {5, 3, 2}, 0)})
	r := single(.Box, 0, 5, 3, 2, 0.75)
	defer kit_free(&r)
	compare(t, "rounded box", &r, 8, 2e-5, proc(p: P3) -> f64 {return box_distance(p, {5, 3, 2}, 0.75)})
}

@(test)
round_solids_match :: proc(t: ^testing.T) {
	seed(t, 2)
	a := single(.Sphere, 0, 4)
	defer kit_free(&a)
	compare(t, "sphere", &a, 7, 2e-5, proc(p: P3) -> f64 {return len3(p) - 4})
	b := single(.Cylinder, 0, 4, 3, 0)
	defer kit_free(&b)
	compare(t, "cylinder", &b, 7, 2e-5, proc(p: P3) -> f64 {return cylinder_distance(p, 4, 3, 0)})
	c := single(.Cylinder, 0, 4, 3, 0.5)
	defer kit_free(&c)
	compare(t, "rounded cylinder", &c, 7, 2e-5, proc(p: P3) -> f64 {return cylinder_distance(p, 4, 3, 0.5)})
	d := single(.Capsule, 0, -2, 1, 0, 3, -1, 2, 1.5)
	defer kit_free(&d)
	compare(t, "capsule", &d, 7, 2e-5, proc(p: P3) -> f64 {return capsule_distance(p, {-2, 1, 0}, {3, -1, 2}, 1.5)})
	e := single(.Torus, 0, 4, 1.25)
	defer kit_free(&e)
	compare(t, "torus", &e, 7, 2e-5, proc(p: P3) -> f64 {return len2({len2(p.xy) - 4, p.z}) - 1.25})
	f := single(.Capsule, 0, 1, 1, 1, 1, 1, 1, 3)
	defer kit_free(&f)
	compare(t, "point capsule", &f, 7, 2e-5, proc(p: P3) -> f64 {return len3(p - {1, 1, 1}) - 3})
}

@(test)
cones_match :: proc(t: ^testing.T) {
	seed(t, 3)
	a := single(.Cone, 0, 4, 1.5, 3)
	defer kit_free(&a)
	compare(t, "cone", &a, 7, 3e-5, proc(p: P3) -> f64 {return cone_distance(p, 4, 1.5, 3)})
	b := single(.Cone, 0, 0, 5, 2)
	defer kit_free(&b)
	compare(t, "pointed cone", &b, 7, 3e-5, proc(p: P3) -> f64 {return cone_distance(p, 0, 5, 2)})
	c := single(.Cone, 0, 3, 3, 3)
	defer kit_free(&c)
	compare(t, "straight cone", &c, 7, 3e-5, proc(p: P3) -> f64 {return cylinder_distance(p, 3, 3, 0)})
}

@(test)
faceted_solids_match :: proc(t: ^testing.T) {
	seed(t, 4)
	a := single(.Prism, 6, 4, 3)
	defer kit_free(&a)
	compare(t, "hexagon", &a, 7, 3e-5, proc(p: P3) -> f64 {return prism_distance(p, 6, 4, 3)})
	b := single(.Prism, 3, 2, 3)
	defer kit_free(&b)
	compare(t, "triangle", &b, 7, 3e-5, proc(p: P3) -> f64 {return prism_distance(p, 3, 2, 3)})
	c := single(.Prism, 17, 4, 1)
	defer kit_free(&c)
	compare(t, "seventeen sides", &c, 7, 3e-5, proc(p: P3) -> f64 {return prism_distance(p, 17, 4, 1)})
	d := single(.Wedge, 0, 5, 2, 3)
	defer kit_free(&d)
	compare(t, "wedge", &d, 7, 3e-5, proc(p: P3) -> f64 {return wedge_distance(p, {5, 2, 3})})
	e := single(.Plane, 0, 0.6, 0, 0.8, 1.5)
	defer kit_free(&e)
	compare(t, "plane", &e, 7, 2e-5, proc(p: P3) -> f64 {return p.x * 0.6 + p.z * 0.8 - 1.5})
}

BLOB := [7]P2{{-4, -3}, {4, -3}, {4.5, 0}, {1, 0.5}, {3, 3}, {-2, 4}, {-1, 0}}

@(test)
flat_shapes_match :: proc(t: ^testing.T) {
	seed(t, 5)
	a := flat_shape(.Rect2, 0, 3, 4, 2, 0.5)
	defer kit_free(&a)
	compare(t, "rect", &a, 7, 2e-5, proc(p: P3) -> f64 {
		q := P2{abs(p.x) - 3.5, abs(p.y) - 1.5}
		d := max(q.x, q.y) if q.x <= 0 && q.y <= 0 else len2({max(q.x, 0), max(q.y, 0)})
		return slab_distance(d - 0.5, p.z, 3)
	})
	b := flat_shape(.Circle2, 0, 3, 4)
	defer kit_free(&b)
	compare(t, "circle", &b, 7, 2e-5, proc(p: P3) -> f64 {return cylinder_distance(p, 4, 3, 0)})
	c := flat_shape(.Slot2, 0, 3, 5, 1.5)
	defer kit_free(&c)
	compare(t, "slot", &c, 7, 2e-5, proc(p: P3) -> f64 {return slab_distance(segment_distance(p.xy, {-3.5, 0}, {3.5, 0}) - 1.5, p.z, 3)})
	d := flat_shape(.Star2, 5, 3, 5, 2)
	defer kit_free(&d)
	compare(t, "star", &d, 7, 3e-5, proc(p: P3) -> f64 {return slab_distance(star_distance(p.xy, 5, 5, 2), p.z, 3)})
	values: [15]f32
	reversed: [15]f32
	for q, i in BLOB {
		values[1 + 2 * i], values[2 + 2 * i] = f32(q.x), f32(q.y)
		reversed[13 - 2 * i], reversed[14 - 2 * i] = f32(q.x), f32(q.y)
	}
	values[0], reversed[0] = 0.5, 0.5
	blob := proc(p: P3) -> f64 {return slab_distance(polygon_distance(p.xy, BLOB[:]) - 0.5, p.z, 3)}
	e := flat_shape(.Polygon2, 7, 3, ..values[:])
	defer kit_free(&e)
	compare(t, "polygon", &e, 7, 3e-5, blob)
	f := flat_shape(.Polygon2, 7, 3, ..reversed[:])
	defer kit_free(&f)
	compare(t, "clockwise polygon", &f, 7, 3e-5, blob)
}

@(test)
ellipsoid_is_a_lower_bound :: proc(t: ^testing.T) {
	seed(t, 6)
	for axes in ([4][3]f32{{5, 3, 2}, {6, 6, 1}, {1, 1, 6}, {4, 3.9, 0.5}}) {
		k := single(.Ellipsoid, 0, axes.x, axes.y, axes.z)
		defer kit_free(&k)
		tape := kit_tape(&k)
		worst := 0.0
		at: core.Vec3
		for _ in 0 ..< 3000 {
			p := random_point(8)
			want := ellipsoid_distance({f64(p.x), f64(p.y), f64(p.z)}, {f64(axes.x), f64(axes.y), f64(axes.z)})
			got := f64(sdf.eval(&tape, p))
			testing.expect(t, (got < 0) == (want < 0) || abs(want) < 1e-4)
			if want > 0 && got - want > worst {
				worst = got - want
				at = p
			}
			if want < 0 && want - got > worst {
				worst = want - got
				at = p
			}
		}
		testing.expectf(t, worst < 1e-3, "ellipsoid %v exceeds the true distance by %v at %v", axes, worst, at)
	}
}

@(test)
transforms_match :: proc(t: ^testing.T) {
	seed(t, 7)
	for _ in 0 ..< 12 {
		k := kit_make({50, 50, 50})
		defer kit_free(&k)
		first, second := random_rigid(4), random_rigid(4)
		q := placed(&k, second, placed(&k, first))
		q = point(&k, .Point_Scale, q, 1.0 / 1.5)
		d := shape(&k, .Box, q, 1, 2, 1, 3, 0)
		change(&k, .Rescale, d, 1.5)
		tape := kit_tape(&k)
		for _ in 0 ..< 200 {
			p := random_point(12)
			w := P3{f64(p.x), f64(p.y), f64(p.z)}
			w = linalg.transpose(first.rot) * (w - first.at)
			w = linalg.transpose(second.rot) * (w - second.at)
			want := box_distance(w, {3, 1.5, 4.5}, 0)
			got := f64(sdf.eval(&tape, p))
			testing.expectf(t, abs(got - want) < 5e-5, "got %v want %v", got, want)
		}
	}
}

@(test)
warped_points_match :: proc(t: ^testing.T) {
	seed(t, 8)
	mirror := kit_make({50, 50, 50})
	defer kit_free(&mirror)
	m := point(&mirror, .Point_Mirror, 0, 1, 1, 0)
	shape(&mirror, .Sphere, placed(&mirror, {UNIT.rot, {3, 1, 0}}, m), 1, 2)
	compare(t, "mirror", &mirror, 6, 3e-5, proc(p: P3) -> f64 {return min(len3(p - {3, 1, 0}), len3(p - {-1, -3, 0})) - 2})

	twist := kit_make({50, 50, 50})
	defer kit_free(&twist)
	shape(&twist, .Box, point(&twist, .Point_Twist, 0, 0.3), 1, 3, 1, 4, 0)
	compare(t, "twist", &twist, 6, 5e-5, proc(p: P3) -> f64 {
		a := p.z * 0.3
		return box_distance({p.x * math.cos(a) + p.y * math.sin(a), p.y * math.cos(a) - p.x * math.sin(a), p.z}, {3, 1, 4}, 0)
	})

	revolve := kit_make({50, 50, 50})
	defer kit_free(&revolve)
	shape(&revolve, .Rect2, point(&revolve, .Point_Revolve, 0, 4), 1, 1, 2, 0)
	compare(t, "revolve", &revolve, 7, 3e-5, proc(p: P3) -> f64 {return slab_distance(abs(len2(p.xy) - 4) - 1, p.z, 2)})

	extrude := kit_make({50, 50, 50})
	defer kit_free(&extrude)
	d := shape(&extrude, .Rect2, point(&extrude, .Point_Extrude, 0, 0.2, 3, 0.5), 1, 3, 2, 0)
	push(&extrude, .Extrude_Cap, d, d, 0, 0, 1, 3)
	compare(t, "extrude", &extrude, 6, 1e-4, proc(p: P3) -> f64 {
		h := clamp(p.z, -3, 3) + 3
		a, s := h * 0.2, 1 - 0.5 * h / 6
		q := P2{p.x * math.cos(a) + p.y * math.sin(a), p.y * math.cos(a) - p.x * math.sin(a)} / s
		u := P2{abs(q.x) - 3, abs(q.y) - 2}
		f := max(u.x, u.y) if u.x <= 0 && u.y <= 0 else len2({max(u.x, 0), max(u.y, 0)})
		return slab_distance(f, p.z, 3)
	})
}

@(test)
fields_never_overshoot :: proc(t: ^testing.T) {
	seed(t, 9)
	for _ in 0 ..< 60 {
		k := random_tree(4, true)
		defer kit_free(&k)
		tape := kit_tape(&k)
		for _ in 0 ..< 60 {
			a, b := random_point(12), random_point(12)
			da, db := sdf.eval(&tape, a), sdf.eval(&tape, b)
			if da > 0 && db <= 0 {
				testing.expectf(t, da <= linalg.length(a - b) * 1.001 + 1e-3, "claims %v but %v is inside %v away", da, b, linalg.length(a - b))
			}
			if da < 0 && db >= 0 {
				testing.expectf(t, -da <= linalg.length(a - b) * 1.001 + 1e-3, "claims %v but %v is outside %v away", da, b, linalg.length(a - b))
			}
		}
	}
	_ = rand.float32
}
