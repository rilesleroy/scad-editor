#+build js
package gfx

import "base:builtin"
import "core:sync"

LOD_SLICE_MS :: 3.0

@(private)
Lod_Hands :: struct {}

@(private)
lod_call_hands :: proc(c: ^Lod_Crew) {}

@(private)
lod_pump :: proc(c: ^Lod_Crew) {
	if len(c.queue) == 0 {
		return
	}
	if sync.atomic_load(&c.queue[0].done) || lod_work(c.queue[0], LOD_SLICE_MS) {
		builtin.ordered_remove(&c.queue, 0)
	}
	c.waiting = len(c.queue) > 0
}

@(private)
lod_send_home :: proc(c: ^Lod_Crew) {}
