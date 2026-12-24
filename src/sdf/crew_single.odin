#+build js, wasi, freestanding
package sdf

import "base:runtime"

Lock :: struct {}

@(private)
locked_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	l := (^Locked_Allocator)(data)
	return l.inner.procedure(l.inner.data, mode, size, alignment, old, old_size, loc)
}

@(private)
relax :: #force_inline proc "contextless" () {}

Crew :: struct {
	count: int,
	job:   proc(data: rawptr, worker, item: int),
	data:  rawptr,
	limit: int,
	next:  int,
}

@(private)
crew_cores :: proc() -> int {
	return 1
}

@(private)
crew_start :: proc(c: ^Crew, workers: int) {}

@(private)
crew_stop :: proc(c: ^Crew) {}

@(private)
crew_begin :: proc(c: ^Crew, job: proc(data: rawptr, worker, item: int), data: rawptr, count: int, wake: bool) {
	c.job, c.data, c.limit, c.next = job, data, count, 0
}

@(private)
crew_take :: proc(c: ^Crew) -> bool {
	if c.next >= c.limit {
		return false
	}
	c.next += 1
	c.job(c.data, 0, c.next - 1)
	return true
}

@(private)
crew_settled :: proc(c: ^Crew) -> bool {
	return c.next >= c.limit
}

@(private)
crew_cancel :: proc(c: ^Crew) {
	c.limit = 0
}
