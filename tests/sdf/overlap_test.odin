package test_sdf

import "core:math"
import "core:testing"
import "z:core"
import "z:sdf"

cube :: proc(half: f32) -> Kit {
	k := single(.Box, 0, half, half, half, 0)
	k.bounds = {-half, half}
	return k
}

pushed :: proc(place, step: Rigid) -> core.Mat4 {
	return mat_of({place.rot * step.rot, place.at + place.rot * step.at})
}

slid :: proc(x, y, z: f64) -> Rigid {
	return {UNIT.rot, {x, y, z}}
}

@(test)
thin_overlaps_are_measured :: proc(t: ^testing.T) {
	seed(t, 80)
	k := cube(10)
	defer kit_free(&k)
	tape := kit_tape(&k)
	for depth in ([6]f64{1, 0.1, 0.02, 0.01, 0.005, 0.002}) {
		for round in 0 ..< 8 {
			place := random_rigid(20) if round > 0 else UNIT
			got := sdf.overlap(&tape, &tape, mat_of(place), pushed(place, slid(20 - depth, 0, 0)))
			want := 400 * depth
			testing.expectf(t, abs(got - want) < want * 0.01 + 400 * 2e-5, "depth %v round %d: %v want %v", depth, round, got, want)
		}
	}
}

@(test)
touching_and_apart_is_zero :: proc(t: ^testing.T) {
	seed(t, 81)
	k := cube(10)
	defer kit_free(&k)
	box := kit_tape(&k)
	b := single(.Sphere, 0, 10)
	defer kit_free(&b)
	b.bounds = {-10, 10}
	ball := kit_tape(&b)
	for round in 0 ..< 12 {
		place := random_rigid(20) if round > 0 else UNIT
		for apart in ([3]f64{0, 0.01, 0.1}) {
			testing.expectf(t, sdf.overlap(&box, &box, mat_of(place), pushed(place, slid(20 + apart, 3, -4))) == 0, "faces %v apart, round %d", apart, round)
			testing.expectf(t, sdf.overlap(&box, &ball, mat_of(place), pushed(place, slid(20 + apart, 1, 2))) == 0, "ball %v apart, round %d", apart, round)
		}
		testing.expectf(t, sdf.overlap(&box, &box, mat_of(place), pushed(place, slid(20, 20, 0))) == 0, "edges touch, round %d", round)
		testing.expectf(t, sdf.overlap(&box, &box, mat_of(place), pushed(place, slid(20, 20, 20))) == 0, "corners touch, round %d", round)
	}
}

@(test)
small_overlap_in_large_bounds :: proc(t: ^testing.T) {
	seed(t, 82)
	frame := kit_make({100, 100, 10})
	defer kit_free(&frame)
	join(&frame, .Subtract, shape(&frame, .Box, 0, 1, 100, 100, 10, 0), shape(&frame, .Box, 0, 1, 90, 90, 20, 0))
	outer := kit_tape(&frame)
	pin := kit_make({90.05, 90, 10})
	defer kit_free(&pin)
	join(&pin, .Union, shape(&pin, .Box, 0, 1, 89.5, 89.5, 10, 0), shape(&pin, .Box, moved(&pin, 89.5, 30, 2), 1, 0.55, 0.5, 0.5, 0))
	inner := kit_tape(&pin)
	for round in 0 ..< 6 {
		place := random_rigid(20) if round > 0 else UNIT
		got := sdf.overlap(&outer, &inner, mat_of(place), mat_of(place))
		testing.expectf(t, abs(got - 0.05) < 0.002, "round %d: pin overlap %v want 0.05", round, got)
		got = sdf.overlap(&outer, &inner, mat_of(place), pushed(place, slid(-0.06, 0, 0)))
		testing.expectf(t, got == 0, "round %d: pin clear by 0.01 reports %v", round, got)
	}
}

@(test)
curved_overlaps_match :: proc(t: ^testing.T) {
	seed(t, 83)
	k := single(.Sphere, 0, 10)
	defer kit_free(&k)
	k.bounds = {-10, 10}
	tape := kit_tape(&k)
	c := cube(10)
	defer kit_free(&c)
	box := kit_tape(&c)
	for depth in ([5]f64{10, 2, 0.5, 0.1, 0.02}) {
		for _ in 0 ..< 4 {
			place := random_rigid(15)
			d := 20 - depth
			want := math.PI * (40 + 2 * d - d) * (20 - d) * (20 - d) / 12
			got := sdf.overlap(&tape, &tape, mat_of(place), pushed(place, slid(d, 0, 0)))
			testing.expectf(t, abs(got - want) < want * 0.03, "lens %v deep: %v want %v", depth, got, want)
			want = math.PI * depth * depth * (30 - depth) / 3
			got = sdf.overlap(&box, &tape, mat_of(place), pushed(place, slid(0, 0, d)))
			testing.expectf(t, abs(got - want) < want * 0.03, "cap %v deep: %v want %v", depth, got, want)
		}
	}
}

@(test)
overlap_agrees_with_gap :: proc(t: ^testing.T) {
	seed(t, 84)
	hits, misses := 0, 0
	for _ in 0 ..< 60 {
		ka, kb := random_tree(3, true), random_tree(3, true)
		defer kit_free(&ka)
		defer kit_free(&kb)
		a, b := kit_tape(&ka), kit_tape(&kb)
		ma, mb := mat_of(UNIT), mat_of(random_rigid(12))
		gap := sdf.gap(&a, &b, ma, mb)
		got := sdf.overlap(&a, &b, ma, mb)
		if gap < -2e-3 {
			hits += 1
			testing.expectf(t, got > 0, "gap %v but overlap %v", gap, got)
		} else if gap > 1e-3 && gap < 1e6 {
			misses += 1
			testing.expectf(t, got == 0 || got > 1, "gap %v but overlap %v", gap, got)
		}
	}
	testing.expectf(t, hits > 10 && misses > 5, "%d overlapping, %d apart", hits, misses)
}

@(test)
blend_bulge_is_interference :: proc(t: ^testing.T) {
	seed(t, 85)
	post := kit_make({6, 6, 8})
	defer kit_free(&post)
	join(&post, .Union, shape(&post, .Cylinder, moved(&post, 0, 0, 3.1), 1, 3.2, 3.1, 0), shape(&post, .Cylinder, moved(&post, 0, 0, 0.5), 1, 5, 0.5, 0), 1.5)
	a := kit_tape(&post)
	slab := kit_make({10, 10, 1})
	defer kit_free(&slab)
	shape(&slab, .Box, 0, 1, 10, 10, 1, 0)
	b := kit_tape(&slab)
	lift := (6 - 5.2) * (6 - 5.2) / 24.0
	want := math.PI * 3.2 * 3.2 * lift
	for round in 0 ..< 6 {
		place := random_rigid(20) if round > 0 else UNIT
		got := sdf.overlap(&a, &b, mat_of(place), pushed(place, slid(0, 0, 7.2)))
		testing.expectf(t, abs(got - want) < want * 0.03, "round %d: blended post sinks %v into the slab, want %v", round, got, want)
		got = sdf.overlap(&a, &b, mat_of(place), pushed(place, slid(0, 0, 7.2 + lift + 0.005)))
		testing.expectf(t, got == 0, "round %d: slab clear of the blend reports %v", round, got)
	}
}
