#+build amd64
package sdf

import "core:sys/info"

FAST :: "avx,avx2,bmi,bmi2,popcnt"

@(private, enable_target_feature = FAST)
distance_fast :: proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, points, dists: [^]V, n: int) -> [^]V {
	return distance_run(code, constants, input, points, dists, n)
}

@(private, enable_target_feature = FAST)
gradient_fast :: proc "contextless" (code: []Instruction, constants: [^]f32, input: Point_Ptr, store: [^]V, n: int) -> Gradient_Ptr {
	return gradient_run(code, constants, input, store, n)
}

@(private, enable_target_feature = FAST)
interval_fast :: proc "contextless" (code: []Instruction, constants: [^]f32, region: ^Box_Batch, store: [^]V) {
	interval_run(code, constants, region, store)
}

@(private, enable_target_feature = FAST)
build_fast :: proc(m: ^Mesher, w: ^Worker, job: ^Work) {
	build_block(m, w, job)
}

@(private, enable_target_feature = FAST)
stitch_fast :: proc(m: ^Mesher, w: ^Worker, b: ^Block) {
	stitch_block(m, w, b)
}

@(init, private)
kernels_pick :: proc "contextless" () {
	need := info.CPU_Features{.avx2, .bmi1, .bmi2, .popcnt}
	if need <= info.cpu_features() {
		distance_kernel = distance_fast
		gradient_kernel = gradient_fast
		interval_kernel = interval_fast
		build_kernel = build_fast
		stitch_kernel = stitch_fast
	}
}
