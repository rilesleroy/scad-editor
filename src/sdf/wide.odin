package sdf

import "core:simd"

W :: 4 when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 else 8
V :: #simd[W]f32
VI :: #simd[W]i32
VU :: #simd[W]u32
Lane_Bits :: bit_set[0 ..< W]

HALF_PI :: f32(1.5707963267948966)
FAR :: f32(1e30)

@(private)
batches :: #force_inline proc "contextless" (n: int) -> int {
	return (n + W - 1) / W
}

@(private)
length2 :: #force_inline proc "contextless" (x, y: V) -> V {
	return simd.sqrt(x * x + y * y)
}

@(private)
length3 :: #force_inline proc "contextless" (x, y, z: V) -> V {
	return simd.sqrt(x * x + y * y + z * z)
}

@(private)
positive :: #force_inline proc "contextless" (x: V) -> V {
	return simd.max(x, V(0))
}

@(private)
unit_sign :: #force_inline proc "contextless" (x: V) -> V {
	return simd.select(simd.lanes_lt(x, V(0)), V(-1), V(1))
}

@(private)
saturate :: #force_inline proc "contextless" (x: V) -> V {
	return simd.min(simd.max(x, V(0)), V(1))
}

@(private)
safe_inverse :: #force_inline proc "contextless" (x: V) -> V {
	tiny := simd.lanes_lt(x, V(1e-20))
	return simd.select(tiny, V(0), V(1) / simd.max(x, V(1e-20)))
}

@(private)
sin_cos :: #force_inline proc "contextless" (x: V) -> (s, c: V) {
	quarter := simd.nearest(x * V(0.6366197723675814))
	r := x - quarter * V(1.5703125)
	r -= quarter * V(4.83751296997e-4)
	r -= quarter * V(7.54978995489e-8)
	q := cast(VI)quarter
	r2 := r * r
	sp := r + r * r2 * (V(-1.6666654611e-1) + r2 * (V(8.3321608736e-3) - r2 * V(1.9515295891e-4)))
	cp := V(1) - V(0.5) * r2 + r2 * r2 * (V(4.166664568298827e-2) + r2 * (V(-1.388731625493765e-3) + r2 * V(2.443315711809948e-5)))
	swap := simd.lanes_ne(q & VI(1), VI(0))
	s = simd.select(swap, cp, sp)
	c = simd.select(swap, sp, cp)
	s = simd.select(simd.lanes_ne(q & VI(2), VI(0)), -s, s)
	c = simd.select(simd.lanes_ne((q + VI(1)) & VI(2), VI(0)), -c, c)
	return
}

@(private)
arc_tan2 :: #force_inline proc "contextless" (y, x: V) -> V {
	ax, ay := simd.abs(x), simd.abs(y)
	steep := simd.lanes_gt(ay, ax)
	hi := simd.select(steep, ay, ax)
	lo := simd.select(steep, ax, ay)
	t := lo * safe_inverse(hi)
	big := simd.lanes_gt(t, V(0.41421356237))
	u := simd.select(big, (t - V(1)) / (t + V(1)), t)
	u2 := u * u
	r := u + u * u2 * (V(-3.33329491539e-1) + u2 * (V(1.99777106478e-1) + u2 * (V(-1.38776856032e-1) + u2 * V(8.05374449538e-2))))
	r = simd.select(big, r + V(0.7853981633974483), r)
	r = simd.select(steep, V(HALF_PI) - r, r)
	r = simd.select(simd.lanes_lt(x, V(0)), V(3.141592653589793) - r, r)
	return simd.select(simd.lanes_lt(y, V(0)), -r, r)
}

@(private)
Sample_Pattern :: struct {
	x: [SAMPLE_BATCHES]V,
	y: [SAMPLE_BATCHES]V,
	z: [SAMPLE_BATCHES]V,
}

@(private)
sample_pattern: Sample_Pattern

@(init, private)
sample_pattern_init :: proc "contextless" () {
	x := ([^]f32)(&sample_pattern.x)
	y := ([^]f32)(&sample_pattern.y)
	z := ([^]f32)(&sample_pattern.z)
	for i in 0 ..< SAMPLE_BATCHES * W {
		s := min(i, SAMPLES - 1)
		x[i] = f32(s % SIDE)
		y[i] = f32(s / SIDE % SIDE)
		z[i] = f32(s / (SIDE * SIDE))
	}
}

@(private)
any_lane :: #force_inline proc "contextless" (m: VU) -> bool {
	return simd.reduce_or(m) != 0
}

@(private)
highest :: #force_inline proc "contextless" (v: V) -> f32 {
	lanes := transmute([W]f32)v
	best := lanes[0]
	#no_bounds_check for i in 1 ..< W {
		best = lanes[i] if lanes[i] > best else best
	}
	return best
}

@(private)
lowest :: #force_inline proc "contextless" (v: V) -> f32 {
	return -highest(-v)
}
