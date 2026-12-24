package sdf

@(private)
distance_kernel: Distance_Proc = distance_base
@(private)
gradient_kernel: Gradient_Proc = gradient_base
@(private)
interval_kernel: Interval_Proc = interval_base
@(private)
build_kernel: proc(m: ^Mesher, w: ^Worker, job: ^Work) = build_base
@(private)
stitch_kernel: proc(m: ^Mesher, w: ^Worker, b: ^Block) = stitch_base

@(private)
build_base :: proc(m: ^Mesher, w: ^Worker, job: ^Work) {
	build_block(m, w, job)
}

@(private)
stitch_base :: proc(m: ^Mesher, w: ^Worker, b: ^Block) {
	stitch_block(m, w, b)
}
