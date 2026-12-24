package test_ui

import "core:testing"
import "z:core"
import "z:ui"

Rects :: struct {
	r:    [16]core.Vec4,
	vis:  [16]core.Vec4,
	n:    int,
	flag: bool,
	mode: int,
}

mark :: proc(c: ^ui.Ctx, key: string, st: ui.Style, out: ^Rects, i: int) {
	ui.row_begin(c, st, key)
	s := c.boxes[c.stack[len(c.stack) - 1]].state
	out.r[i] = s.abs
	out.vis[i] = s.vis
	ui.end_container(c)
}

@(test)
grow_fixed_percent_and_fit :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: Rects
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		o := (^Rects)(user)
		if ui.row(c, {w = ui.px(500), h = ui.px(100), pad = ui.all(10), gap = 10, align = .Center}) {
			mark(c, "a", {w = ui.px(80), h = ui.px(20)}, o, 0)
			mark(c, "b", {w = ui.grow(1), h = ui.FILL}, o, 1)
			mark(c, "c", {w = ui.grow(2, 0, 100), h = ui.pct(50)}, o, 2)
			if ui.row(c, {pad = ui.all(5)}) {
				mark(c, "d", {w = ui.px(30), h = ui.px(30)}, o, 3)
			}
		}
	}
	steps(r, 3, build, &out)
	testing.expect_value(t, out.r[0], core.Vec4{10, 40, 80, 20})
	testing.expect_value(t, out.r[1], core.Vec4{100, 10, 230, 80})
	testing.expect_value(t, out.r[2], core.Vec4{340, 30, 100, 40})
	testing.expect_value(t, out.r[3], core.Vec4{455, 35, 30, 30})
}

@(test)
justify_between_and_end :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: Rects
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		o := (^Rects)(user)
		if ui.row(c, {w = ui.px(300), justify = .Between}) {
			mark(c, "a", {w = ui.px(50), h = ui.px(10)}, o, 0)
			mark(c, "b", {w = ui.px(50), h = ui.px(10)}, o, 1)
			mark(c, "c", {w = ui.px(50), h = ui.px(10)}, o, 2)
		}
		if ui.column(c, {w = ui.px(300), h = ui.px(100), justify = .End, align = .End}) {
			mark(c, "d", {w = ui.px(50), h = ui.px(10)}, o, 3)
		}
	}
	steps(r, 3, build, &out)
	testing.expect_value(t, out.r[1].x, 125)
	testing.expect_value(t, out.r[2].x, 250)
	testing.expect_value(t, out.r[3], core.Vec4{250, 100, 50, 10})
}

@(test)
wrap_breaks_lines :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: Rects
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		o := (^Rects)(user)
		if ui.column(c, {w = ui.px(200)}) {
			if ui.row(c, {w = ui.FILL, gap = 10, line_gap = 5, wrap = true}) {
				names := [5]string{"a", "b", "c", "d", "e"}
				for name, i in names {
					mark(c, name, {w = ui.px(60), h = ui.px(20)}, o, i)
				}
			}
			mark(c, "after", {w = ui.px(10), h = ui.px(10)}, o, 5)
		}
	}
	steps(r, 3, build, &out)
	testing.expect_value(t, out.r[2], core.Vec4{140, 0, 60, 20})
	testing.expect_value(t, out.r[3], core.Vec4{0, 25, 60, 20})
	testing.expect_value(t, out.r[4], core.Vec4{70, 25, 60, 20})
	testing.expect_value(t, out.r[5].y, 45)
}

@(test)
text_wraps_and_drives_height :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: Rects
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		o := (^Rects)(user)
		if ui.column(c, {w = ui.px(100)}) {
			ui.paragraph(c, "aaaa bbbb cccc dddd eeee ffff", w = ui.FILL)
			mark(c, "after", {w = ui.px(10), h = ui.px(10)}, o, 0)
		}
	}
	steps(r, 3, build, &out)
	testing.expect_value(t, out.r[0].y, 40)
	lines: [dynamic]ui.Line
	defer delete(lines)
	style := ui.Text_Style{.Regular, 10, 0, 1.4, {1, 1, 1, 1}, false, false}
	n := ui.wrap_lines(&r.c, "one two\nabcdefghijkl", style, 30, &lines)
	testing.expect_value(t, n, 4)
	testing.expect_value(t, lines[3].end, 20)
	cut, clipped := ui.ellipsize(&r.c, "abcdefghij", style, 30)
	testing.expect(t, clipped)
	testing.expect_value(t, cut, "abc")
}

@(test)
reflow_is_continuous :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	out: Rects
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		o := (^Rects)(user)
		if ui.row(c, {gap = 10}) {
			if o.flag {
				mark(c, "new", {w = ui.px(200), h = ui.px(20)}, o, 0)
			}
			mark(c, "a", {w = ui.px(100), h = ui.px(20)}, o, 1)
			mark(c, "b", {w = ui.px(100) if !o.flag else ui.px(160), h = ui.px(20)}, o, 2)
		}
	}
	steps(r, 5, build, &out)
	testing.expect_value(t, out.vis[1].x, 0)
	out.flag = true
	previous := out.vis
	biggest: f32
	for i in 0 ..< 30 {
		step(r, build, &out)
		if i > 0 {
			for k in 1 ..= 2 {
				d := out.vis[k].x - previous[k].x
				testing.expect(t, d >= 0)
				biggest = max(biggest, d)
			}
			near(t, out.vis[2].x - out.vis[1].x, 110, 0.05)
		}
		previous = out.vis
	}
	testing.expectf(t, biggest <= 210 * 0.25, "largest step %v", biggest)
	near(t, out.vis[1].x, 210, 0.01)
	near(t, out.vis[2].z, 160, 0.01)
}

@(test)
exit_animation_finishes_and_frees :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	on := true
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if (^bool)(user)^ {
			ui.button(c, "Gone")
		}
		ui.button(c, "Stay")
	}
	steps(r, 30, build, &on)
	prims := len(r.list.prims[.Base])
	on = false
	step(r, build, &on)
	testing.expect_value(t, ui.ghost_count(&r.c), 1)
	testing.expect_value(t, len(r.list.prims[.Base]), prims)
	steps(r, 30, build, &on)
	testing.expect_value(t, ui.ghost_count(&r.c), 0)
	testing.expect(t, len(r.list.prims[.Base]) < prims)
	testing.expect(t, !ui.animating(&r.c))
	live := r.c.live
	steps(r, ui.KEEP_FRAMES + 20, build, &on)
	testing.expect_value(t, r.c.live, live - 1)
}

@(test)
moving_button_stays_clickable :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	S :: struct {
		wide:   f32,
		clicks: int,
	}
	s := S{0, 0}
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		s := (^S)(user)
		if ui.row(c) {
			ui.row_begin(c, {w = ui.px(s.wide), h = ui.px(10)}, "pad")
			ui.end_container(c)
			if ui.button(c, "Hit", w = ui.px(60)) {
				s.clicks += 1
			}
		}
	}
	steps(r, 20, build, &s)
	s.wide = 400
	step(r, build, &s)
	move(r, {430, 14})
	press(r)
	step(r, build, &s)
	release(r)
	step(r, build, &s)
	testing.expect_value(t, s.clicks, 1)
	steps(r, 40, build, &s)
	s.wide = 0
	step(r, build, &s)
	move(r, {390, 14})
	press(r)
	step(r, build, &s)
	release(r)
	step(r, build, &s)
	testing.expect_value(t, s.clicks, 2)
}

@(test)
clip_limits_prims_and_hits :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	clicks := 0
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.scroll(c, "area", {w = ui.px(200), h = ui.px(100)}) {
			for i in 0 ..< 20 {
				ui.push_id(c, i)
				if ui.button(c, "Row", w = ui.px(150)) {
					(^int)(user)^ += 1
				}
				ui.pop_id(c)
			}
		}
	}
	steps(r, 5, build, &clicks)
	for layer in core.Layer {
		for p in r.list.prims[layer] {
			clip := r.list.clips[p.clip]
			testing.expect(t, clip.w <= 100)
		}
	}
	click(r, {50, 150}, build, &clicks)
	testing.expect_value(t, clicks, 0)
	click(r, {50, 50}, build, &clicks)
	testing.expect_value(t, clicks, 1)
	move(r, {50, 50})
	r.in_.wheel = {0, 200}
	step(r, build, &clicks)
	first := scroll_of(r)
	testing.expect(t, first > 0 && first < 200)
	steps(r, 40, build, &clicks)
	near(t, scroll_of(r), 200, 0.01)
	r.in_.wheel = {0, 99999}
	steps(r, 60, build, &clicks)
	near(t, scroll_of(r), 20 * 28 - 100, 0.01)
}

scroll_of :: proc(r: ^Rig) -> f32 {
	for b in r.c.boxes {
		if .Scroll_Y in b.flags {
			return f32(b.state.scroll.y)
		}
	}
	return -1
}

@(test)
touch_drag_scrolls_and_flings :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.in_.is_touch = true
	clicks := 0
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.scroll(c, "area", {w = ui.px(200), h = ui.px(200)}) {
			for i in 0 ..< 40 {
				ui.push_id(c, i)
				if ui.button(c, "Row", w = ui.px(150)) {
					(^int)(user)^ += 1
				}
				ui.pop_id(c)
			}
		}
	}
	steps(r, 3, build, &clicks)
	move(r, {50, 150})
	press(r)
	step(r, build, &clicks)
	for i in 1 ..= 8 {
		move(r, {50, 150 - f32(i) * 12})
		step(r, build, &clicks)
	}
	near(t, scroll_of(r), 96, 13)
	release(r)
	r.in_.mouse = {-1e6, -1e6}
	step(r, build, &clicks)
	at := scroll_of(r)
	steps(r, 30, build, &clicks)
	testing.expect(t, scroll_of(r) > at + 50)
	testing.expect_value(t, clicks, 0)
}

@(test)
long_list_is_constant_time :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	S :: struct {
		n:     int,
		built: int,
		first: int,
	}
	s := S{100_000, 0, 0}
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		s := (^S)(user)
		s.built = 0
		l := ui.list_begin(c, "list", s.n, 20)
		s.first = l.first
		for i in ui.list_next(c, &l) {
			g := ui.row_item_begin(c, 20, i == 7)
			_ = g
			ui.label(c, "row")
			ui.row_item_end(c)
			s.built += 1
		}
		ui.list_end(c, &l)
	}
	steps(r, 3, build, &s)
	testing.expect(t, s.built < 45)
	move(r, {100, 100})
	r.in_.wheel = {0, 1_000_000}
	step(r, build, &s)
	steps(r, 60, build, &s)
	testing.expect_value(t, s.first, 49_999)
	testing.expect(t, s.built < 45)
	testing.expect(t, r.c.live < 1500)
	r.in_.wheel = {0, 1e9}
	step(r, build, &s)
	steps(r, 60, build, &s)
	testing.expect(t, s.first > 99_900)
}
