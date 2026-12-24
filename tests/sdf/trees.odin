package test_sdf

import "core:math/rand"
import "z:core"

size_between :: proc(lo, hi: f32) -> f32 {
	return rand.float32_range(lo, hi)
}

random_leaf :: proc(k: ^Kit, label: int, base: u16, exact: bool) -> u16 {
	at := base
	switch rand.int_max(4) {
	case 0:
		r := random_rigid(5)
		at = placed(k, r, base)
	case 1:
		r := UNIT
		r.at = {rand.float64_range(-5, 5), rand.float64_range(-5, 5), rand.float64_range(-5, 5)}
		at = placed(k, r, base)
	case 2:
		at = point(k, .Point_Mirror, base, rand.float32_range(-1, 1), rand.float32_range(-1, 1), 0.3)
		at = placed(k, random_rigid(4), at)
	}
	s := size_between
	switch rand.int_max(16 if !exact else 13) {
	case 0, 1:
		return shape(k, .Box, at, label, s(1, 5), s(1, 5), s(1, 5), 0)
	case 2:
		return shape(k, .Box, at, label, s(2, 5), s(2, 5), s(2, 5), s(0.2, 1.8))
	case 3:
		return shape(k, .Sphere, at, label, s(1, 5))
	case 4, 5:
		return shape(k, .Cylinder, at, label, s(1, 4), s(1, 6), 0)
	case 6:
		return shape(k, .Cylinder, at, label, s(2, 4), s(2, 6), s(0.2, 1.5))
	case 7:
		return shape(k, .Cone, at, label, s(1, 4), s(0, 3), s(1, 5))
	case 8:
		return shape(k, .Capsule, at, label, s(-4, 0), s(-3, 3), s(-3, 3), s(0, 4), s(-3, 3), s(-3, 3), s(0.8, 3))
	case 9:
		return shape(k, .Torus, at, label, s(3, 5), s(0.8, 2))
	case 10:
		return shape_n(k, .Prism, at, rand.int_range(3, 9), label, s(1.5, 4), s(1, 5))
	case 11:
		return shape(k, .Wedge, at, label, s(1.5, 5), s(1, 4), s(1.5, 5))
	case 12:
		d := shape_n(k, .Star2, at, rand.int_range(3, 7), label, s(3, 5), s(1.2, 2.5))
		push(k, .Extrude_Cap, d, d, at, 0, label, s(1, 4))
		return d
	case 13:
		return shape(k, .Ellipsoid, at, label, s(1.5, 5), s(1.5, 5), s(1.5, 5))
	case 14:
		half := s(2, 5)
		q := point(k, .Point_Extrude, at, s(-0.2, 0.2), half, s(0.4, 1.4))
		d := shape(k, .Rect2, q, label, s(1.5, 4), s(1.5, 4), s(0, 1))
		push(k, .Extrude_Cap, d, d, at, 0, label, half)
		return d
	}
	q := point(k, .Point_Revolve, at, s(2.5, 5))
	return shape(k, .Slot2, q, label, s(1, 2), s(0.8, 1))
}

random_tree :: proc(leaves: int, exact: bool) -> Kit {
	k := kit_make({16, 16, 16})
	acc := random_leaf(&k, 1, 0, exact)
	for i in 1 ..< leaves {
		b := random_leaf(&k, i + 1, 0, exact)
		blend := size_between(0.1, 0.6) if rand.int_max(3) == 0 else 0
		choices := [5]core.Tape_Op{.Union, .Union, .Subtract, .Subtract, .Intersect}
		op := choices[rand.int_max(5)]
		if op == .Intersect && rand.int_max(3) != 0 {
			op = .Union
		}
		join(&k, op, acc, b, blend)
		if rand.int_max(8) == 0 {
			change(&k, .Offset, acc, size_between(-0.3, 0.5))
		}
	}
	if rand.int_max(8) == 0 {
		change(&k, .Shell, acc, size_between(0.8, 1.5))
	}
	return k
}
