package test_ui

import "core:mem"
import "core:testing"
import "z:core"
import "z:ui"

Panel :: struct {
	clicks: int,
	on:     bool,
	tab:    int,
	pick:   int,
	wall:   f32,
	count:  int,
	at:     [3]f32,
	rects:  [16]core.Vec4,
	ids:    [16]ui.Id,
	commits: int,
	modal:  bool,
	open:   bool,
	inner:  int,
}

panel :: proc(c: ^ui.Ctx, user: rawptr) {
	p := (^Panel)(user)
	keep :: proc(c: ^ui.Ctx, p: ^Panel, i: int) {
		p.rects[i] = ui.last_rect(c)
		p.ids[i] = c.last_id
		if ui.committed(c) {
			p.commits += 1
			c.committed = false
		}
	}
	if ui.column(c, {w = ui.px(300), pad = ui.all(10), gap = 6}) {
		if ui.button(c, "Export", .Primary, .Export) {
			p.clicks += 1
		}
		keep(c, p, 0)
		ui.toggle(c, "Grid", &p.on)
		keep(c, p, 1)
		ui.tabs(c, "view", &p.tab, {"Graph", "Outline", "Exploded"})
		keep(c, p, 2)
		ui.slider(c, "Wall", &p.wall, 1, 6, 0.1, "mm")
		keep(c, p, 3)
		ui.number(c, "N", &p.count, 1, 0, 50)
		keep(c, p, 4)
		ui.dropdown(c, "Material", &p.pick, {"PLA", "PETG", "Alu"})
		keep(c, p, 5)
		ui.vec3(c, "at", &p.at, 0.5)
	}
}

@(test)
click_button_and_toggle :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 2.4}
	steps(r, 3, panel, &p)
	click(r, centre(p.rects[0]), panel, &p)
	testing.expect_value(t, p.clicks, 1)
	click(r, centre(p.rects[1]), panel, &p)
	testing.expect(t, p.on)
	move(r, centre(p.rects[0]))
	press(r)
	step(r, panel, &p)
	move(r, {700, 500})
	release(r)
	step(r, panel, &p)
	testing.expect_value(t, p.clicks, 1)
	move(r, centre(p.rects[0]))
	press(r)
	release(r)
	step(r, panel, &p)
	testing.expect_value(t, p.clicks, 2)
}

@(test)
tabs_switch_and_indicator_moves :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 2}
	steps(r, 3, panel, &p)
	q := p.rects[2]
	click(r, {q.x + q.z - 20, q.y + 10}, panel, &p)
	testing.expect_value(t, p.tab, 2)
	testing.expect(t, ui.animating(&r.c))
	steps(r, 40, panel, &p)
	testing.expect(t, !ui.animating(&r.c))
}

@(test)
slider_drag_fine_keys_and_typing :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 1}
	steps(r, 3, panel, &p)
	q := p.rects[3]
	low := q.y + q.w - 10
	move(r, {q.x + q.z * 0.5, low})
	press(r)
	step(r, panel, &p)
	near(t, p.wall, 3.5, 0.0001)
	move(r, {q.x + q.z * 0.5 + q.z * 0.2, low})
	step(r, panel, &p)
	near(t, p.wall, 4.5, 0.0001)
	r.in_.mods = {.Shift}
	move(r, {q.x + q.z * 0.5 + q.z * 0.6, low})
	step(r, panel, &p)
	near(t, p.wall, 4.7, 0.0001)
	r.in_.mods = {}
	move(r, {q.x + q.z * 4, low})
	step(r, panel, &p)
	near(t, p.wall, 6, 0)
	testing.expect_value(t, p.commits, 0)
	release(r)
	step(r, panel, &p)
	testing.expect_value(t, p.commits, 1)
	key(r, .Left, panel, &p)
	near(t, p.wall, 5.9, 0.0001)
	key(r, .Home, panel, &p)
	near(t, p.wall, 1, 0)
	r.in_.time += 1
	click(r, {q.x + q.z - 20, q.y + 8}, panel, &p)
	testing.expect_value(t, r.c.editing, p.ids[3])
	type_text(r, "3.27", panel, &p)
	key(r, .Enter, panel, &p)
	near(t, p.wall, 3.27, 0.0001)
	key(r, .Enter, panel, &p)
	type_text(r, "99", panel, &p)
	key(r, .Tab, panel, &p)
	step(r, panel, &p)
	near(t, p.wall, 6, 0)
	key(r, .Tab, panel, &p, {.Shift})
	key(r, .Enter, panel, &p)
	type_text(r, "2", panel, &p)
	key(r, .Escape, panel, &p)
	near(t, p.wall, 6, 0)
}

@(test)
slider_maths :: proc(t: ^testing.T) {
	testing.expect_value(t, ui.slider_fraction(3, 1, 5), 0.5)
	testing.expect_value(t, ui.slider_fraction(9, 1, 5), 1)
	testing.expect_value(t, ui.slider_fraction(1, 1, 1), 0)
	testing.expect_value(t, ui.slider_snap(1.24, 0, 6, 0.1), 1.2)
	testing.expect_value(t, ui.slider_snap(5.99, 0, 6, 0.4), 6)
	testing.expect_value(t, ui.slider_snap(6, 0, 6, 0.4), 6)
	testing.expect_value(t, ui.slider_snap(-4, 1, 6, 0.1), 1)
	testing.expect_value(t, ui.slider_snap(2.123456, 1, 6, 0), 2.123456)
	testing.expect_value(t, ui.decimals_for(0.05), 2)
	testing.expect_value(t, ui.decimals_for(5), 0)
	v, ok := ui.parse_number(" 2,5 mm")
	testing.expect(t, ok && v == 2.5)
	_, ok = ui.parse_number("1.2.3")
	testing.expect(t, !ok)
	_, ok = ui.parse_number("abc")
	testing.expect(t, !ok)
}

@(test)
number_field_drags_and_clamps :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 1, count = 10}
	steps(r, 3, panel, &p)
	q := centre(p.rects[4])
	move(r, q)
	press(r)
	step(r, panel, &p)
	move(r, q + {12, 0})
	step(r, panel, &p)
	testing.expect_value(t, p.count, 22)
	move(r, q + {400, 0})
	step(r, panel, &p)
	testing.expect_value(t, p.count, 50)
	release(r)
	step(r, panel, &p)
	testing.expect_value(t, p.commits, 1)
	r.in_.time += 1
	click(r, q, panel, &p)
	type_text(r, "7", panel, &p)
	key(r, .Enter, panel, &p)
	testing.expect_value(t, p.count, 7)
}

@(test)
dropdown_opens_picks_and_dismisses :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 1}
	steps(r, 3, panel, &p)
	q := centre(p.rects[5])
	click(r, q, panel, &p)
	testing.expect(t, r.c.next_top_popup != 0)
	testing.expect(t, len(r.list.prims[.Glass]) == 1)
	target: core.Vec4
	for h in r.c.hits {
		if h.z == 1 && .Hit in h.flags {
			target = h.target
		}
	}
	click(r, centre(target), panel, &p)
	testing.expect_value(t, p.pick, 2)
	testing.expect(t, r.c.next_top_popup == 0)
	r.in_.time += 1
	click(r, q, panel, &p)
	testing.expect(t, r.c.next_top_popup != 0)
	r.in_.time += 1
	click(r, q, panel, &p)
	testing.expect(t, r.c.next_top_popup == 0)
	r.in_.time += 1
	click(r, q, panel, &p)
	click(r, {700, 500}, panel, &p)
	testing.expect(t, r.c.next_top_popup == 0)
	testing.expect_value(t, p.pick, 2)
}

@(test)
focus_walks_in_order :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 1}
	steps(r, 3, panel, &p)
	for i in 0 ..< 6 {
		key(r, .Tab, panel, &p)
		testing.expect_value(t, r.c.focus, p.ids[i])
		testing.expect(t, r.c.focus_visible)
	}
	accent := false
	for q in r.list.prims[.Overlay] {
		accent = accent || q.color2.r == core.DARK.accent.r
	}
	testing.expect(t, accent)
	for i := 4; i >= 0; i -= 1 {
		key(r, .Tab, panel, &p, {.Shift})
		testing.expect_value(t, r.c.focus, p.ids[i])
	}
	key(r, .Enter, panel, &p)
	testing.expect_value(t, p.clicks, 1)
	key(r, .Tab, panel, &p, {.Shift})
	key(r, .Tab, panel, &p)
	testing.expect_value(t, r.c.focus, p.ids[0])
}

@(test)
modal_traps_focus_and_blocks :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{modal = true}
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		p := (^Panel)(user)
		if ui.button(c, "Behind") {
			p.clicks += 1
		}
		if ui.modal(c, "dialog", &p.modal, "Title") {
			if ui.button(c, "Ok") {
				p.inner += 1
			}
			p.ids[0] = c.last_id
			p.rects[0] = ui.last_rect(c)
		}
	}
	steps(r, 20, build, &p)
	key(r, .Tab, build, &p)
	testing.expect_value(t, r.c.focus, p.ids[0])
	key(r, .Tab, build, &p)
	testing.expect_value(t, r.c.focus, p.ids[0])
	click(r, centre(p.rects[0]), build, &p)
	testing.expect_value(t, p.inner, 1)
	click(r, {20, 14}, build, &p)
	testing.expect_value(t, p.clicks, 0)
	testing.expect(t, !p.modal)
	click(r, {20, 14}, build, &p)
	testing.expect_value(t, p.clicks, 1)
	p.modal = true
	steps(r, 3, build, &p)
	key(r, .Escape, build, &p)
	testing.expect(t, !p.modal)
}

@(test)
collisions_are_counted :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.c.report_collisions = false
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		ui.button(c, "Same")
		ui.button(c, "Same")
		ui.button(c, "Same##2")
		for _ in 0 ..< 3 {
			ui.label(c, "loop")
		}
	}
	step(r, build)
	testing.expect_value(t, r.c.collisions, 1)
	testing.expect_value(t, r.c.live, 8)
}

@(test)
toast_and_tooltip_time_out :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		ui.icon_button(c, "x", .Close, tip = "Close it")
	}
	steps(r, 2, build)
	ui.toast(&r.c, "Saved")
	steps(r, 2, build)
	testing.expect(t, len(r.list.prims[.Glass]) == 1)
	testing.expect(t, ui.animating(&r.c))
	steps(r, 300, build)
	testing.expect(t, len(r.list.prims[.Glass]) == 0)
	move(r, {10, 10})
	steps(r, 10, build)
	base := len(r.list.prims[.Overlay])
	steps(r, 40, build)
	testing.expect(t, len(r.list.prims[.Overlay]) > base)
	steps(r, 40, build)
	testing.expect(t, !ui.animating(&r.c))
}

@(test)
glass_merges_and_never_stacks :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.row(c, {gap = 8}) {
			ui.button(c, "A", .Glass)
			ui.button(c, "B", .Glass)
		}
		if ui.capsule(c, {at = ui.at_bottom(20)}) {
			ui.button(c, "C", .Glass)
			ui.icon_button(c, "d", .Plus, .Glass)
		}
	}
	steps(r, 10, build)
	glass := r.list.prims[.Glass][:]
	testing.expect_value(t, len(glass), 3)
	testing.expect(t, glass[0].merge != 0 && glass[0].merge == glass[1].merge)
	testing.expect(t, glass[2].merge != glass[0].merge)
	near(t, glass[0].uv.x, 1, 0.05)
	for p in r.list.prims[.Base] {
		testing.expect(t, p.kind != .Glyph)
	}
}

@(test)
touch_targets_are_large :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.in_.is_touch = true
	p := Panel{wall = 1}
	steps(r, 3, panel, &p)
	for h in r.c.hits {
		if .Hit in h.flags {
			testing.expect(t, h.target.w >= 44)
		}
	}
}

@(test)
safe_area_and_keyboard_lift_floats :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.in_.safe = {0, 40, 0, 30}
	rect: core.Vec4
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.capsule(c, {at = ui.at_bottom(10)}) {
			(^core.Vec4)(user)^ = c.boxes[c.stack[len(c.stack) - 1]].state.abs
			ui.button(c, "Go")
		}
	}
	steps(r, 3, build, &rect)
	near(t, rect.y + rect.w, 560, 0.5)
	r.c.callbacks.keyboard_rect = proc() -> core.Vec4 {
		return {0, 350, 800, 250}
	}
	steps(r, 3, build, &rect)
	near(t, rect.y + rect.w, 340, 0.5)
}

@(test)
viewport_reports_gestures :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: ui.View
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		(^ui.View)(user)^ = ui.viewport(c, "model", {id = 1})
	}
	steps(r, 3, build, &out)
	testing.expect_value(t, len(r.list.viewports), 1)
	testing.expect_value(t, r.list.viewports[0].rect, core.Vec4{0, 0, 800, 600})
	move(r, {400, 300})
	press(r)
	step(r, build, &out)
	move(r, {420, 310})
	step(r, build, &out)
	testing.expect_value(t, out.orbit, core.Vec2{20, 10})
	release(r)
	step(r, build, &out)
	testing.expect(t, !out.clicked)
	r.in_.wheel = {0, -100}
	step(r, build, &out)
	testing.expect(t, out.zoom > 1)
	touches := [2]core.Touch{{1, {300, 300}}, {2, {500, 300}}}
	r.in_.is_touch = true
	r.in_.touches = touches[:]
	r.in_.mouse = {-1e6, -1e6}
	step(r, build, &out)
	touches[0].pos.x += 20
	touches[1].pos.x += 40
	r.in_.pinch = 0.1
	step(r, build, &out)
	near(t, out.pan.x, 30, 0.01)
	near(t, out.zoom, 1.1, 0.001)
}

@(test)
steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	r := rig_make(mem.tracking_allocator(&track))
	defer rig_free(r)
	p := Panel{wall = 2, open = true}
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		panel(c, user)
		p := (^Panel)(user)
		if p.modal {
			ui.label(c, "extra")
		}
		cols := [2]ui.Column{{title = "Ref", w = 60, fixed = true}, {title = "Value", w = 1}}
		tb := ui.table_begin(c, "bom", cols[:], 1000)
		for i in ui.table_next(c, &tb) {
			_ = i
			ui.table_row(c, &tb, {"R1", "10k"})
		}
		ui.table_end(c, &tb)
	}
	cycle :: proc(r: ^Rig, p: ^Panel, build: Build) {
		for i in 0 ..< 60 {
			move(r, {f32(i) * 9, f32(i) * 7})
			if i % 7 == 0 {
				press(r)
			} else if i % 7 == 3 {
				release(r)
			}
			p.modal = i % 20 < 10
			r.in_.wheel = {0, 13}
			step(r, build, p)
		}
		release(r)
		move(r, {790, 590})
		steps(r, 60, build, p)
	}
	for _ in 0 ..< 20 {
		cycle(r, &p, build)
	}
	before := track.total_allocation_count
	cycle(r, &p, build)
	testing.expect_value(t, track.total_allocation_count, before)
	testing.expect(t, before > 0)
}

@(test)
dropdown_works_from_the_keyboard :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	p := Panel{wall = 1}
	steps(r, 3, panel, &p)
	for _ in 0 ..< 6 {
		key(r, .Tab, panel, &p)
	}
	key(r, .Enter, panel, &p)
	testing.expect(t, r.c.next_top_popup != 0)
	key(r, .Down, panel, &p)
	step(r, panel, &p)
	key(r, .Down, panel, &p)
	key(r, .Down, panel, &p)
	key(r, .Enter, panel, &p)
	testing.expect_value(t, p.pick, 2)
	steps(r, 2, panel, &p)
	testing.expect(t, r.c.next_top_popup == 0)
	testing.expect_value(t, r.c.focus, p.ids[5])
	key(r, .Enter, panel, &p)
	step(r, panel, &p)
	key(r, .Escape, panel, &p)
	testing.expect(t, r.c.next_top_popup == 0)
	testing.expect_value(t, p.pick, 2)
}

@(test)
touch_scroll_over_slider_keeps_value :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.in_.is_touch = true
	v: f32 = 3
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.scroll(c, "area", {w = ui.px(200), h = ui.px(200)}) {
			for i in 0 ..< 20 {
				ui.push_id(c, i)
				ui.slider(c, "Wall", (^f32)(user), 0, 10, 0.1)
				ui.pop_id(c)
			}
		}
	}
	steps(r, 3, build, &v)
	move(r, {150, 145})
	press(r)
	step(r, build, &v)
	for i in 1 ..= 6 {
		move(r, {150, 145 - f32(i) * 10})
		step(r, build, &v)
	}
	release(r)
	step(r, build, &v)
	testing.expect_value(t, v, 3)
	testing.expect(t, scroll_of(r) > 30)
	r.in_.time += 1
	steps(r, 120, build, &v)
	near(t, r.c.boxes[0].state.vis.z, 800, 0)
	click(r, {150, 100}, build, &v)
	near(t, v, 7.5, 0.001)
}

@(test)
right_click_differs_from_pan :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: ui.View
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		(^ui.View)(user)^ = ui.viewport(c, "model", {id = 1})
	}
	steps(r, 3, build, &out)
	move(r, {400, 300})
	r.in_.pressed = {.Right}
	r.in_.down = {.Right}
	step(r, build, &out)
	move(r, {430, 300})
	step(r, build, &out)
	testing.expect_value(t, out.pan, core.Vec2{30, 0})
	r.in_.released = {.Right}
	r.in_.down = {}
	step(r, build, &out)
	testing.expect(t, !out.context_menu)
	r.in_.pressed = {.Right}
	r.in_.down = {.Right}
	step(r, build, &out)
	r.in_.released = {.Right}
	r.in_.down = {}
	step(r, build, &out)
	testing.expect(t, out.context_menu)
}

@(test)
toast_action_reports_once :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	build :: proc(c: ^ui.Ctx, user: rawptr) {
	}
	steps(r, 2, build)
	id := ui.toast(&r.c, "Kept arm", .Info, "Bring back")
	steps(r, 60, build)
	testing.expect(t, !ui.toast_acted(&r.c, id))
	at: core.Vec2
	for h in r.c.hits {
		if .Focus in h.flags {
			at = {h.vis.x + h.vis.z * 0.5, h.vis.y + h.vis.w * 0.5}
		}
	}
	testing.expect(t, at != {})
	click(r, at, build)
	testing.expect(t, ui.toast_acted(&r.c, id))
	testing.expect(t, !ui.toast_acted(&r.c, id))
}
