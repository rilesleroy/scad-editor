package platform_tests

import "core:math"
import "core:testing"
import sdl "vendor:sdl3"
import "z:core"
import "z:platform"

near :: proc(a, b: f32) -> bool {
	return math.abs(a - b) < 1e-3
}

fresh :: proc() -> (s: platform.Input_State) {
	platform.input_init(&s)
	s.input.size = {800, 600}
	return
}

@(test)
no_pointer_is_far_off_screen :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	testing.expect_value(t, s.input.mouse, core.Vec2{-1e6, -1e6})
	platform.input_mouse_move(&s, {10, 20})
	testing.expect_value(t, s.input.mouse, core.Vec2{10, 20})
	testing.expect_value(t, s.input.delta, core.Vec2{})
	platform.input_mouse_move(&s, {13, 24})
	testing.expect_value(t, s.input.delta, core.Vec2{3, 4})
	platform.input_mouse_leave(&s)
	platform.input_end_frame(&s)
	testing.expect_value(t, s.input.mouse, core.Vec2{-1e6, -1e6})
}

@(test)
sdl_wheel_up_becomes_negative_points :: proc(t: ^testing.T) {
	platform.state.input = fresh()
	s := &platform.state.input
	defer platform.input_free(s)
	event: sdl.Event
	event.wheel.type = .MOUSE_WHEEL
	event.wheel.y = 1
	event.wheel.x = 0.5
	platform.window_event(&event)
	testing.expect_value(t, s.input.wheel.y, -platform.WHEEL_NOTCH_POINTS)
	testing.expect_value(t, s.input.wheel.x, 0.5 * platform.WHEEL_NOTCH_POINTS)
	event.wheel.y = -3
	platform.window_event(&event)
	testing.expect(t, s.input.wheel.y > 0, "turning the wheel towards the user scrolls to the end")

	platform.input_end_frame(s)
	pinch: sdl.Event
	pinch.pinch.type = .PINCH_UPDATE
	pinch.pinch.scale = 1.1
	platform.window_event(&pinch)
	testing.expect(t, near(s.input.pinch, 0.1))

	platform.input_end_frame(s)
	key: sdl.Event
	key.key.type = .KEY_DOWN
	key.key.key = sdl.K_BACKSPACE
	key.key.down = true
	platform.window_event(&key)
	platform.input_end_frame(s)
	key.key.repeat = true
	platform.window_event(&key)
	testing.expect(t, .Backspace in s.input.keys_pressed, "repeats count as presses")

	copied: sdl.Event
	copied.motion.type = .MOUSE_MOTION
	copied.motion.which = sdl.TOUCH_MOUSEID
	copied.motion.x = 50
	platform.window_event(&copied)
	testing.expect_value(t, s.input.mouse, platform.NO_POINTER)
}

@(test)
browser_wheel_modes :: proc(t: ^testing.T) {
	cases := [?]struct {
		delta: core.Vec2,
		mode:  int,
		want:  core.Vec2,
	} {
		{{0, 100}, 0, {0, 100}},
		{{-7, -40}, 0, {-7, -40}},
		{{0, 3}, 1, {0, 100}},
		{{0, 1}, 2, {0, 600}},
		{{-1, 0}, 2, {-800, 0}},
	}
	for c in cases {
		s := fresh()
		platform.input_browser_wheel(&s, c.delta, c.mode, false)
		testing.expectf(t, near(s.input.wheel.x, c.want.x) && near(s.input.wheel.y, c.want.y), "%v gave %v", c, s.input.wheel)
		testing.expect_value(t, s.input.pinch, 0)
	}
}

@(test)
browser_zoom_wheel_is_a_pinch :: proc(t: ^testing.T) {
	s := fresh()
	platform.input_browser_wheel(&s, {0, -10}, 0, true)
	testing.expect(t, near(s.input.pinch, math.exp(f32(0.1)) - 1))
	testing.expect_value(t, s.input.wheel, core.Vec2{})
	platform.input_browser_wheel(&s, {0, 10}, 0, true)
	testing.expect(t, near(s.input.pinch, 0))
}

@(test)
first_finger_drives_the_pointer :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	platform.input_mouse_move(&s, {5, 5})
	platform.input_end_frame(&s)
	platform.input_touch(&s, 7, {100, 100}, .Down)
	testing.expect(t, s.input.is_touch)
	testing.expect(t, .Left in s.input.pressed && .Left in s.input.down)
	testing.expect_value(t, s.input.mouse, core.Vec2{100, 100})
	testing.expect_value(t, s.input.delta, core.Vec2{})
	platform.input_end_frame(&s)
	platform.input_touch(&s, 7, {110, 105}, .Move)
	testing.expect_value(t, s.input.delta, core.Vec2{10, 5})
	platform.input_touch(&s, 7, {110, 105}, .Up)
	testing.expect(t, .Left in s.input.released && .Left not_in s.input.down)
	testing.expect_value(t, s.input.mouse, core.Vec2{110, 105})
	platform.input_end_frame(&s)
	testing.expect_value(t, s.input.mouse, platform.NO_POINTER)
	testing.expect(t, s.input.is_touch, "touch stays until a mouse moves")
	platform.input_mouse_move(&s, {1, 1})
	testing.expect(t, !s.input.is_touch)
}

@(test)
second_finger_releases_and_pinches :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	platform.input_touch(&s, 1, {100, 100}, .Down)
	platform.input_end_frame(&s)
	platform.input_touch(&s, 2, {200, 100}, .Down)
	testing.expect(t, .Left in s.input.released, "the second finger releases Left")
	testing.expect(t, .Left not_in s.input.down)
	testing.expect_value(t, s.input.pinch, 0)
	platform.input_begin_frame(&s)
	testing.expect_value(t, len(s.input.touches), 2)
	platform.input_end_frame(&s)
	platform.input_touch(&s, 2, {210, 100}, .Move)
	testing.expect(t, near(s.input.pinch, 0.1))
	platform.input_touch(&s, 2, {221, 100}, .Move)
	testing.expect(t, near(s.input.pinch, 0.21), "moves inside one frame compound")
	platform.input_end_frame(&s)
	testing.expect_value(t, s.input.pinch, 0)
	platform.input_touch(&s, 1, {100, 100}, .Up)
	platform.input_touch(&s, 2, {300, 100}, .Move)
	testing.expect_value(t, s.input.pinch, 0)
	testing.expect(t, .Left not_in s.input.down, "the remaining finger does not press")
	platform.input_touch(&s, 2, {300, 100}, .Up)
	platform.input_begin_frame(&s)
	testing.expect_value(t, len(s.input.touches), 0)
}

@(test)
cancelled_touch_does_not_click_where_it_was :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	platform.input_touch(&s, 1, {100, 100}, .Down)
	platform.input_end_frame(&s)
	platform.input_touch(&s, 1, {100, 100}, .Cancel)
	testing.expect(t, .Left in s.input.released)
	testing.expect_value(t, s.input.mouse, platform.NO_POINTER)
}

@(test)
dropped_files_arrive_one_per_frame :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	for name in ([?]string{"a.z", "b.z"}) {
		data := make([]u8, 1)
		data[0] = name[0]
		platform.input_drop(&s, name, data)
	}
	for name in ([?]string{"a.z", "b.z", ""}) {
		platform.input_begin_frame(&s)
		testing.expect_value(t, s.input.dropped_name, name)
		testing.expect_value(t, len(s.input.dropped), 1 if name != "" else 0)
		platform.input_end_frame(&s)
	}
}

@(test)
a_slow_frame_keeps_the_order_of_events :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	platform.input_mouse_move(&s, {10, 10})
	platform.input_button(&s, .Left, true)
	platform.input_button(&s, .Left, false)
	platform.input_key(&s, .A, true)
	platform.input_text(&s, "a")
	platform.input_key(&s, .A, false)
	platform.input_text(&s, "b")
	platform.input_key(&s, .Enter, true)
	platform.input_key(&s, .Enter, false)
	platform.input_text(&s, "c")
	platform.input_key(&s, .A, true, {.Ctrl})
	platform.input_key(&s, .A, false, {.Ctrl})
	platform.input_key(&s, .None, false)
	platform.input_key(&s, .Backspace, true)
	platform.input_key(&s, .Backspace, true)
	platform.input_mouse_move(&s, {50, 50})
	platform.input_button(&s, .Left, true)
	platform.input_mouse_move(&s, {70, 50})
	platform.input_button(&s, .Left, false)
	Seen :: struct {
		mouse:    core.Vec2,
		pressed:  bool,
		released: bool,
		text:     string,
		keys:     bit_set[core.Key_Code],
		mods:     bit_set[core.Mod],
	}
	want := [?]Seen {
		{mouse = {10, 10}, pressed = true, released = true},
		{mouse = {10, 10}, text = "ab", keys = {.A}},
		{mouse = {10, 10}, keys = {.Enter}},
		{mouse = {10, 10}, text = "c"},
		{mouse = {10, 10}, keys = {.A}, mods = {.Ctrl}},
		{mouse = {50, 50}, keys = {.Backspace}},
		{mouse = {50, 50}, pressed = true},
		{mouse = {70, 50}, released = true},
	}
	for w, n in want {
		testing.expect(t, platform.input_pending(&s))
		platform.input_begin_frame(&s)
		i := s.input
		got := Seen{i.mouse, .Left in i.pressed, .Left in i.released, i.text, i.keys_pressed, i.mods}
		testing.expectf(t, got == w, "frame %v: got %v, want %v", n, got, w)
		platform.input_end_frame(&s)
	}
	testing.expect(t, !platform.input_pending(&s))
}

@(test)
command_release_frees_every_key :: proc(t: ^testing.T) {
	s := fresh()
	defer platform.input_free(&s)
	platform.input_key(&s, .Backspace, true, {.Super})
	platform.input_end_frame(&s)
	platform.input_key(&s, .None, false)
	testing.expect(t, s.input.keys_down == {}, "macOS browsers send no key up while Command is held")
}
