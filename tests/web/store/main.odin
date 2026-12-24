package main

import "z:core"
import "z:gfx"
import "z:platform"

NAME :: "current.zcad"

host: ^core.Host
last_failed: bool

main :: proc() {
	platform.run({init = init, frame = frame, wants_frame = wants_frame, shutdown = shutdown})
}

init :: proc(h: ^core.Host, renderer: ^gfx.Renderer) {
	host = h
}

frame :: proc(input: ^core.Input) -> ^core.Draw_List {
	last_failed = host.store_failed(NAME)
	return nil
}

wants_frame :: proc() -> bool {
	return false
}

shutdown :: proc() {
}

expected :: proc(i: int, seed: u32) -> u8 {
	x := (u32(i) + seed) * 2654435761
	return u8((x ~ (x >> 15)) >> 7)
}

@(export)
test_clash :: proc "c" () -> bool {
	context = platform.win.ctx
	return host.store_clash(NAME)
}

@(export)
test_write :: proc "c" (size: int, seed: u32) -> bool {
	context = platform.win.ctx
	data := make([]u8, size)
	defer delete(data)
	for &b, i in data {
		b = expected(i, seed)
	}
	return host.store_set(NAME, data)
}

@(export)
test_matches :: proc "c" (size: int, seed: u32) -> bool {
	context = platform.win.ctx
	data := host.store_get(NAME)
	defer delete(data)
	if len(data) != size {
		return false
	}
	for b, i in data {
		if b != expected(i, seed) {
			return false
		}
	}
	return true
}

@(export)
test_failed :: proc "c" () -> bool {
	context = platform.win.ctx
	return host.store_failed(NAME)
}

@(export)
test_frame_saw_failure :: proc "c" () -> bool {
	return last_failed
}
