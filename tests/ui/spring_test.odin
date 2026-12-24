package test_ui

import "core:math"
import "core:testing"
import "z:core"
import "z:ui"

@(test)
spring_settles_without_overshoot_at_every_rate :: proc(t: ^testing.T) {
	results: [4]f32
	for hz, k in ([4]int{30, 60, 120, 240}) {
		s := ui.Spring(f32){x = 0, to = 100}
		previous: f32
		for i in 1 ..= hz / 5 {
			ui.spring_step(&s, 1 / f32(hz))
			testing.expect(t, s.x <= 100)
			testing.expect(t, s.x >= previous)
			previous = s.x
			if i * 10 == hz {
				results[k] = s.x
			}
		}
		testing.expectf(t, abs(s.x - 100) <= 1, "%d Hz ended at %v", hz, s.x)
	}
	for v in results[1:] {
		near(t, v, results[0], 0.01)
	}
}

@(test)
spring_retarget_never_crosses :: proc(t: ^testing.T) {
	s := ui.Spring(f32){to = 100}
	for _ in 0 ..< 4 {
		ui.spring_step(&s, 1.0 / 60)
	}
	s.to = s.x + 2
	for _ in 0 ..< 60 {
		ui.spring_step(&s, 1.0 / 60)
		testing.expect(t, s.x <= s.to)
	}
	testing.expect(t, s.x == s.to)
	testing.expect(t, s.v == 0)
}

@(test)
spring_vectors_and_rest :: proc(t: ^testing.T) {
	a := ui.Spring(core.Vec2){to = {10, -4}}
	b := ui.Spring(core.Vec4){to = {1, 0.5, 0.25, 1}}
	moving := true
	n := 0
	for moving && n < 200 {
		moving = ui.spring_step(&a, 1.0 / 60)
		moving = ui.spring_step(&b, 1.0 / 60) || moving
		n += 1
	}
	testing.expect(t, n < 60)
	testing.expect(t, a.x == a.to && b.x == b.to)
}

@(test)
ease_matches_curve_ends :: proc(t: ^testing.T) {
	testing.expect(t, ui.ease(0) == 0 && ui.ease(1) == 1)
	previous: f32
	for i in 1 ..= 50 {
		v := ui.ease(f32(i) / 50)
		testing.expect(t, v >= previous)
		previous = v
	}
	testing.expect(t, ui.ease(0.3) > 0.5)
}

@(test)
reduced_motion_snaps :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.c.reduced_motion = true
	w: f32 = 100
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		if ui.row(c, {gap = 10}) {
			ui.row_begin(c, {w = ui.px((^f32)(user)^), h = ui.px(20)}, "a")
			ui.end_container(c)
			ui.row_begin(c, {w = ui.px(50), h = ui.px(20)}, "b")
			ui.end_container(c)
			(^f32)(user)^ += 0
		}
	}
	steps(r, 4, build, &w)
	w = 300
	step(r, build, &w)
	steps(r, 3, build, &w)
	testing.expect(t, !ui.animating(&r.c))
}

@(test)
idle_context_sleeps :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	build :: proc(c: ^ui.Ctx, user: rawptr) {
		ui.button(c, "One")
		ui.label(c, "Hello")
	}
	steps(r, 60, build)
	testing.expect(t, !ui.animating(&r.c))
	testing.expect(t, ui.wake_after(&r.c) == math.F32_MAX)
	move(r, {10, 10})
	steps(r, 2, build)
	testing.expect(t, ui.animating(&r.c))
	steps(r, 60, build)
	testing.expect(t, !ui.animating(&r.c))
}
