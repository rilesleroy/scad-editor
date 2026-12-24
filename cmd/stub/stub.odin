package stub

import "z:core"
import "z:gfx"
import "z:platform"

BAR_HEIGHT :: 56

list: core.Draw_List
typed: int
sent: int
host: ^core.Host

callbacks :: proc() -> platform.App_Callbacks {
	return {init = init, frame = frame, wants_frame = wants_frame, shutdown = shutdown}
}

init :: proc(h: ^core.Host, renderer: ^gfx.Renderer) {
	host = h
	if h.store_get != nil {
		saved := h.store_get("current.zcad")
		defer delete(saved)
		sent = len(saved)
	}
}

frame :: proc(input: ^core.Input) -> ^core.Draw_List {
	for &layer in list.prims {
		clear(&layer)
	}
	clear(&list.clips)
	typed += len(input.text)
	if .Enter in input.keys_pressed {
		sent += 1
		typed = 0
		if host.store_set != nil {
			host.store_set("current.zcad", make([]u8, sent, context.temp_allocator))
		}
	}
	list.size = input.size
	list.scale = input.scale
	list.clear = core.DARK.bg
	list.time = f32(input.time)
	list.pointer = input.mouse
	append(&list.clips, core.Vec4{0, 0, input.size.x, input.size.y})
	width := min(input.size.x - 32, 640)
	bar := core.Vec4{(input.size.x - width) / 2, input.size.y - input.safe.w - BAR_HEIGHT - 24, width, BAR_HEIGHT}
	rect(bar, core.DARK.panel)
	rect({bar.x + 16, bar.y + 24, min(f32(typed) * 8, width - 32), 8}, core.DARK.text)
	for i in 0 ..< min(sent, 20) {
		rect({bar.x, bar.y - 24 * f32(i + 1), width / 2, 16}, core.DARK.accent)
	}
	host.text_input(true, bar)
	return &list
}

rect :: proc(area: core.Vec4, color: core.Color) {
	append(&list.prims[.Base], core.Prim{kind = .Rect, rect = area, color = color})
}

wants_frame :: proc() -> bool {
	return false
}

shutdown :: proc() {
	for layer in list.prims {
		delete(layer)
	}
	delete(list.clips)
}
