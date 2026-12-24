package sdf

import "base:runtime"

ARENA_CHUNK :: 1 << 20
ARENA_ALIGN :: 32

Arena :: struct {
	chunks:    [dynamic][]u8,
	at:        int,
	used:      int,
	taken:     int,
}

Locked_Allocator :: struct {
	inner: runtime.Allocator,
	lock:  Lock,
}

@(private)
locked_allocator :: proc(l: ^Locked_Allocator) -> runtime.Allocator {
	return {locked_allocator_proc, l}
}

@(private)
arena_take :: proc(a: ^Arena, bytes: int) -> rawptr {
	size := (bytes + ARENA_ALIGN - 1) & ~int(ARENA_ALIGN - 1)
	if size == 0 {
		return nil
	}
	a.taken += size
	for a.at < len(a.chunks) {
		chunk := a.chunks[a.at]
		if a.used + size <= len(chunk) {
			p := &chunk[a.used]
			a.used += size
			return p
		}
		a.at += 1
		a.used = 0
	}
	chunk, _ := runtime.make_aligned([]u8, max(ARENA_CHUNK, size), 64)
	append(&a.chunks, chunk)
	a.at = len(a.chunks) - 1
	a.used = size
	return raw_data(chunk)
}

@(private)
arena_reset :: proc(a: ^Arena) {
	a.at, a.used, a.taken = 0, 0, 0
}

@(private)
arena_free :: proc(a: ^Arena) {
	for c in a.chunks {
		delete(c)
	}
	delete(a.chunks)
	a.chunks = {}
	arena_reset(a)
}
