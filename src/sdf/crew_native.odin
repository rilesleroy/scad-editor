#+build !js
#+build !wasi
#+build !freestanding
package sdf

import "base:runtime"
import "core:os"
import "core:sync"
import "core:thread"

Lock :: sync.Mutex

@(private)
locked_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	l := (^Locked_Allocator)(data)
	sync.mutex_lock(&l.lock)
	defer sync.mutex_unlock(&l.lock)
	return l.inner.procedure(l.inner.data, mode, size, alignment, old, old_size, loc)
}

@(private)
relax :: #force_inline proc "contextless" () {
	sync.cpu_relax()
}

MAX_CREW :: 32

Crew :: struct {
	threads: [MAX_CREW]^thread.Thread,
	members: [MAX_CREW]Crew_Member,
	count:   int,
	job:     proc(data: rawptr, worker, item: int),
	data:    rawptr,
	limit:   int,
	next:    int,
	busy:    int,
	ticket:  sync.Futex,
	quit:    bool,
}

Crew_Member :: struct {
	crew:   ^Crew,
	worker: int,
}

@(private)
crew_cores :: proc() -> int {
	return max(1, os.get_processor_core_count())
}

@(private)
crew_start :: proc(c: ^Crew, workers: int) {
	want := clamp(workers - 1, 0, MAX_CREW)
	if c.count == want {
		return
	}
	crew_stop(c)
	c.quit = false
	c.count = want
	for i in 0 ..< want {
		c.members[i] = {c, i + 1}
		c.threads[i] = thread.create_and_start_with_poly_data(&c.members[i], crew_main, context)
	}
}

@(private)
crew_stop :: proc(c: ^Crew) {
	if c.count == 0 {
		return
	}
	crew_cancel(c)
	sync.atomic_store(&c.quit, true)
	sync.atomic_add(&c.ticket, 1)
	sync.futex_broadcast(&c.ticket)
	for i in 0 ..< c.count {
		thread.join(c.threads[i])
		thread.destroy(c.threads[i])
	}
	c.count = 0
}

@(private)
crew_main :: proc(m: ^Crew_Member) {
	c := m.crew
	seen := sync.Futex(0)
	for {
		for spin in 0 ..= 4000 {
			if sync.atomic_load(&c.ticket) != seen {
				break
			}
			if spin == 4000 {
				sync.futex_wait(&c.ticket, u32(seen))
				break
			}
			sync.cpu_relax()
		}
		now := sync.atomic_load(&c.ticket)
		if now == seen {
			continue
		}
		seen = now
		if sync.atomic_load(&c.quit) {
			return
		}
		crew_work(c, m.worker)
	}
}

@(private)
crew_work :: proc(c: ^Crew, worker: int) {
	sync.atomic_add(&c.busy, 1)
	for {
		if sync.atomic_load(&c.next) >= sync.atomic_load(&c.limit) {
			break
		}
		item := sync.atomic_add(&c.next, 1)
		if item >= sync.atomic_load(&c.limit) {
			break
		}
		c.job(c.data, worker, item)
	}
	sync.atomic_sub(&c.busy, 1)
}

@(private)
crew_begin :: proc(c: ^Crew, job: proc(data: rawptr, worker, item: int), data: rawptr, count: int, wake: bool) {
	crew_cancel(c)
	c.job = job
	c.data = data
	sync.atomic_store(&c.next, 0)
	sync.atomic_store(&c.limit, count)
	if wake && c.count > 0 {
		sync.atomic_add(&c.ticket, 1)
		sync.futex_broadcast(&c.ticket)
	}
}

@(private)
crew_take :: proc(c: ^Crew) -> bool {
	if sync.atomic_load(&c.next) >= c.limit {
		return false
	}
	item := sync.atomic_add(&c.next, 1)
	if item >= c.limit {
		return false
	}
	c.job(c.data, 0, item)
	return true
}

@(private)
crew_settled :: proc(c: ^Crew) -> bool {
	return sync.atomic_load(&c.next) >= c.limit && sync.atomic_load(&c.busy) == 0
}

@(private)
crew_cancel :: proc(c: ^Crew) {
	sync.atomic_store(&c.limit, 0)
	for sync.atomic_load(&c.busy) != 0 {
		sync.cpu_relax()
	}
}
