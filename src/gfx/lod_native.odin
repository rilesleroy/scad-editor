#+build !js
package gfx

import "base:builtin"
import "core:os"
import "core:sync"
import "core:thread"

LOD_THREADS :: 3

@(private)
Lod_Hands :: struct {
	threads: [LOD_THREADS]^thread.Thread,
	busy:    [LOD_THREADS]bool,
}

@(private)
lod_run :: proc(t: ^thread.Thread) {
	c := (^Lod_Crew)(t.data)
	for {
		j: ^Lod_Job
		sync.lock(&c.lock)
		if len(c.queue) > 0 {
			j = c.queue[0]
			builtin.ordered_remove(&c.queue, 0)
		} else {
			c.hands.busy[t.user_index] = false
		}
		sync.unlock(&c.lock)
		if j == nil {
			return
		}
		lod_work(j, 0)
		free_all(context.temp_allocator)
	}
}

@(private)
lod_call_hands :: proc(c: ^Lod_Crew) {
	most := clamp(os.get_processor_core_count() - 1, 1, LOD_THREADS)
	context.allocator = lod_allocator()
	sync.lock(&c.lock)
	defer sync.unlock(&c.lock)
	for i in 0 ..< most {
		if c.hands.busy[i] {
			continue
		}
		if c.hands.threads[i] != nil {
			thread.join(c.hands.threads[i])
			thread.destroy(c.hands.threads[i])
		}
		t := thread.create(lod_run)
		c.hands.threads[i] = t
		if t == nil {
			continue
		}
		t.data = c
		t.user_index = i
		c.hands.busy[i] = true
		thread.start(t)
		return
	}
}

@(private)
lod_pump :: proc(c: ^Lod_Crew) {}

@(private)
lod_send_home :: proc(c: ^Lod_Crew) {
	context.allocator = lod_allocator()
	for &t in c.hands.threads {
		if t != nil {
			thread.join(t)
			thread.destroy(t)
			t = nil
		}
	}
	c.hands = {}
}
