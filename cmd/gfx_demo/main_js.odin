#+build js
package main

import "core:fmt"
import "vendor:wgpu"
import "../../src/gfx"

page_shot := 6

main :: proc() {
	instance := wgpu.CreateInstance(nil)
		surface := wgpu.InstanceCreateSurface(
			instance,
			&{nextInChain = &wgpu.SurfaceSourceCanvasHTMLSelector{sType = .SurfaceSourceCanvasHTMLSelector, selector = "#canvas"}},
		)
		gfx.init(&stage.r, instance, surface, {1440, 900}, proc(r: ^gfx.Renderer) {
			fmt.println("ready", r.state, r.error)
			if r.state == .Ready {
				meshes()
			}
		})
}

@(export)
demo_shot :: proc "c" (index: i32) {
	page_shot = int(index)
}

@(export)
demo_frame :: proc "c" () -> i32 {
	context = stage.r.ctx
	if stage.r.state != .Ready || page_shot >= len(SHOTS) {
		return -1
	}
	SHOTS[page_shot].run()
	gfx.frame(&stage.r, &stage.list)
	s := &stage.r.stats
	if !s.skipped {
		fmt.println(SHOTS[page_shot].name, "cpu", s.cpu_ms, "passes", s.passes, "draws", s.draws, "errors", s.errors, stage.r.error)
	}
	free_all(context.temp_allocator)
	return i32(s.frames)
}
