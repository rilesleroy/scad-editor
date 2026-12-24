package test_sdf

import "core:math"
import "core:math/rand"
import "core:testing"
import "z:core"
import "z:sdf"

pair :: proc(op: core.Tape_Op, k: f32) -> Kit {
	kit := kit_make({50, 50, 50})
	a := shape(&kit, .Sphere, moved(&kit, -1.5, 0, 0), 1, 3)
	b := shape(&kit, .Box, moved(&kit, 1.5, 0.5, 0), 2, 2, 2, 2, 0)
	join(&kit, op, a, b, k)
	return kit
}

operands :: proc(p: P3) -> (a, b: f64) {
	return len3(p - {-1.5, 0, 0}) - 3, box_distance(p - {1.5, 0.5, 0}, {2, 2, 2}, 0)
}

smooth :: proc(a, b, k: f64) -> f64 {
	h := max(4 * k - abs(a - b), 0) / (4 * k)
	return min(a, b) - h * h * k
}

@(test)
sharp_booleans_match :: proc(t: ^testing.T) {
	seed(t, 20)
	a := pair(.Union, 0)
	defer kit_free(&a)
	compare(t, "union", &a, 6, 2e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return min(x, y)
	})
	b := pair(.Subtract, 0)
	defer kit_free(&b)
	compare(t, "subtract", &b, 6, 2e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return max(x, -y)
	})
	c := pair(.Intersect, 0)
	defer kit_free(&c)
	compare(t, "intersect", &c, 6, 2e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return max(x, y)
	})
}

@(test)
smooth_booleans_match :: proc(t: ^testing.T) {
	seed(t, 21)
	a := pair(.Union, 0.5)
	defer kit_free(&a)
	compare(t, "smooth union", &a, 6, 3e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return smooth(x, y, 0.5)
	})
	b := pair(.Subtract, 0.5)
	defer kit_free(&b)
	compare(t, "smooth subtract", &b, 6, 3e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return -smooth(-x, y, 0.5)
	})
	c := pair(.Intersect, 0.5)
	defer kit_free(&c)
	compare(t, "smooth intersect", &c, 6, 3e-5, proc(p: P3) -> f64 {
		x, y := operands(p)
		return -smooth(-x, -y, 0.5)
	})
}

@(test)
modifiers_match :: proc(t: ^testing.T) {
	seed(t, 22)
	a := single(.Box, 0, 4, 3, 2, 0)
	defer kit_free(&a)
	change(&a, .Offset, 0, 0.7)
	compare(t, "offset", &a, 7, 2e-5, proc(p: P3) -> f64 {return box_distance(p, {4, 3, 2}, 0) - 0.7})
	b := single(.Box, 0, 4, 3, 2, 0)
	defer kit_free(&b)
	change(&b, .Shell, 0, 0.6)
	compare(t, "shell", &b, 5, 2e-5, proc(p: P3) -> f64 {
		d := box_distance(p, {4, 3, 2}, 0)
		return max(d, -(d + 0.6))
	})
}

@(test)
smooth_union_is_continuous :: proc(t: ^testing.T) {
	seed(t, 23)
	k := pair(.Union, 0.8)
	defer kit_free(&k)
	tape := kit_tape(&k)
	for _ in 0 ..< 200 {
		p, q := random_point(5), random_point(5)
		last := sdf.eval(&tape, p)
		last_slope := f32(0)
		steps := 200
		length := math.sqrt((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y) + (p.z - q.z) * (p.z - q.z))
		for i in 1 ..= steps {
			d := sdf.eval(&tape, p + (q - p) * f32(i) / f32(steps))
			slope := (d - last) / (length / f32(steps))
			testing.expectf(t, abs(slope) < 1.02, "slope %v exceeds one", slope)
			last, last_slope = d, slope
		}
	}
}

@(test)
blend_thickness_is_k :: proc(t: ^testing.T) {
	kit := kit_make({50, 50, 50})
	defer kit_free(&kit)
	a := shape(&kit, .Plane, 0, 1, 1, 0, 0, 0)
	b := shape(&kit, .Plane, 0, 1, 1, 0, 0, 0)
	join(&kit, .Union, a, b, 0.75)
	tape := kit_tape(&kit)
	testing.expect(t, abs(sdf.eval(&tape, {0.75, 0, 0})) < 1e-6)
}

@(test)
labels_follow_the_surface :: proc(t: ^testing.T) {
	a := pair(.Union, 0)
	defer kit_free(&a)
	tape := kit_tape(&a)
	_, m, n := sdf.eval_label(&tape, {-4.4, 0, 0})
	testing.expect_value(t, m, core.Material_Id(1))
	testing.expect_value(t, n, core.Node_Id(1))
	_, m, _ = sdf.eval_label(&tape, {3.4, 0.5, 0})
	testing.expect_value(t, m, core.Material_Id(2))
	b := pair(.Subtract, 0)
	defer kit_free(&b)
	tape = kit_tape(&b)
	_, m, _ = sdf.eval_label(&tape, {-0.45, 0.5, 0})
	testing.expect_value(t, m, core.Material_Id(2))
	_, m, _ = sdf.eval_label(&tape, {-4.4, 0, 0})
	testing.expect_value(t, m, core.Material_Id(1))
}

@(test)
grid_equals_single_points :: proc(t: ^testing.T) {
	seed(t, 24)
	for _ in 0 ..< 25 {
		k := random_tree(6, false)
		defer kit_free(&k)
		tape := kit_tape(&k)
		n := [3]int{rand.int_range(1, 14), rand.int_range(1, 14), rand.int_range(1, 14)}
		out := make([]f32, n.x * n.y * n.z)
		defer delete(out)
		origin := random_point(6)
		sdf.eval_grid(&tape, origin, 0.37, n, out)
		for z in 0 ..< n.z {
			for y in 0 ..< n.y {
				for x in 0 ..< n.x {
					p := core.Vec3{origin.x + f32(x) * 0.37, origin.y + f32(y) * 0.37, origin.z + f32(z) * 0.37}
					testing.expect_value(t, out[(z * n.y + y) * n.x + x], sdf.eval(&tape, p))
				}
			}
		}
	}
}

@(test)
empty_tapes_are_far_away :: proc(t: ^testing.T) {
	tape: core.Tape
	testing.expect(t, sdf.eval(&tape, {1, 2, 3}) > 1e20)
	d, _, _ := sdf.eval_label(&tape, {1, 2, 3})
	testing.expect(t, d > 1e20)
	out: [8]f32
	sdf.eval_grid(&tape, {}, 1, {2, 2, 2}, out[:])
	testing.expect(t, out[7] > 1e20)
	hit, _ := sdf.raycast(&tape, {}, {0, 0, 1}, 10)
	testing.expect(t, !hit)
}
