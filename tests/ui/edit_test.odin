package test_ui

import "core:testing"
import "z:core"
import "z:ui"

board: [64]u8
board_len: int

set_clip :: proc(s: string) {
	board_len = copy(board[:], s)
}

get_clip :: proc() -> string {
	return string(board[:board_len])
}

Doc :: struct {
	t:    ui.Text,
	out:  ui.Edit_Result,
	submits: int,
	rect: core.Vec4,
}

field :: proc(c: ^ui.Ctx, user: rawptr) {
	d := (^Doc)(user)
	d.out = ui.text_field(c, "name", &d.t, w = ui.px(300))
	d.rect = ui.last_rect(c)
	if d.out.submitted {
		d.submits += 1
	}
}

area :: proc(c: ^ui.Ctx, user: rawptr) {
	d := (^Doc)(user)
	opt := ui.AREA
	opt.w = ui.px(120)
	opt.max_lines = 3
	d.out = ui.text_area(c, "prompt", &d.t, "Say", opt)
	d.rect = ui.last_rect(c)
	if d.out.submitted {
		d.submits += 1
	}
}

@(test)
typing_multibyte_and_moving :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	d: Doc
	defer ui.text_free(&d.t)
	steps(r, 3, field, &d)
	click(r, centre(d.rect), field, &d)
	testing.expect(t, d.out.focused && ui.wants_keyboard(&r.c))
	type_text(r, "héllo", field, &d)
	type_text(r, " 日本", field, &d)
	testing.expect_value(t, ui.text_string(&d.t), "héllo 日本")
	key(r, .Left, field, &d)
	testing.expect_value(t, d.t.caret, 10)
	key(r, .Backspace, field, &d)
	testing.expect_value(t, ui.text_string(&d.t), "héllo 本")
	key(r, .Home, field, &d)
	key(r, .Right, field, &d)
	key(r, .Right, field, &d)
	testing.expect_value(t, d.t.caret, 3)
	key(r, .Right, field, &d, {.Ctrl})
	testing.expect_value(t, d.t.caret, 7)
	key(r, .Left, field, &d, {.Alt})
	testing.expect_value(t, d.t.caret, 0)
	key(r, .End, field, &d, {.Shift})
	lo, hi := ui.text_selection(&d.t)
	testing.expect(t, lo == 0 && hi == 10)
	type_text(r, "x", field, &d)
	testing.expect_value(t, ui.text_string(&d.t), "x")
	key(r, .Enter, field, &d)
	testing.expect_value(t, d.submits, 1)
}

@(test)
clusters_move_as_one :: proc(t: ^testing.T) {
	s := "e\u0301👨\u200d👩x🇫🇷🇩🇪"
	i := ui.next_stop(s, 0)
	testing.expect_value(t, i, 3)
	j := ui.next_stop(s, i)
	testing.expect_value(t, s[j:j + 1], "x")
	testing.expect_value(t, ui.previous_stop(s, j), i)
	testing.expect_value(t, ui.previous_stop(s, i), 0)
	f := ui.next_stop(s, j + 1)
	testing.expect_value(t, f, j + 9)
	testing.expect_value(t, ui.previous_stop(s, len(s)), f)
	testing.expect_value(t, ui.previous_stop(s, f), j + 1)
}

@(test)
clipboard_and_undo :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.c.callbacks.clipboard_get = get_clip
	r.c.callbacks.clipboard_set = set_clip
	d: Doc
	defer ui.text_free(&d.t)
	steps(r, 3, field, &d)
	click(r, centre(d.rect), field, &d)
	for ch in ([]string{"o", "n", "e", " ", "t", "w", "o"}) {
		type_text(r, ch, field, &d)
	}
	key(r, .Z, field, &d, {.Ctrl})
	testing.expect_value(t, ui.text_string(&d.t), "one ")
	key(r, .Z, field, &d, {.Ctrl})
	testing.expect_value(t, ui.text_string(&d.t), "")
	key(r, .Z, field, &d, {.Ctrl, .Shift})
	key(r, .Y, field, &d, {.Ctrl})
	testing.expect_value(t, ui.text_string(&d.t), "one two")
	key(r, .A, field, &d, {.Super})
	key(r, .X, field, &d, {.Super})
	testing.expect_value(t, ui.text_string(&d.t), "")
	testing.expect_value(t, get_clip(), "one two")
	key(r, .V, field, &d, {.Super})
	key(r, .V, field, &d, {.Super})
	testing.expect_value(t, ui.text_string(&d.t), "one twoone two")
	key(r, .Backspace, field, &d, {.Alt})
	testing.expect_value(t, ui.text_string(&d.t), "one twoone ")
	set_clip("a\nb\x00c")
	key(r, .V, field, &d, {.Ctrl})
	testing.expect_value(t, ui.text_string(&d.t), "one twoone a bc")
}

@(test)
area_wraps_moves_and_submits :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	d: Doc
	defer ui.text_free(&d.t)
	steps(r, 3, area, &d)
	start := d.rect.w
	click(r, centre(d.rect), area, &d)
	type_text(r, "aaaa bbbb cccc dddd", area, &d)
	steps(r, 3, area, &d)
	testing.expect_value(t, d.rect.w, start + 20)
	key(r, .Up, area, &d)
	testing.expect_value(t, d.t.caret, 4)
	key(r, .Home, area, &d)
	testing.expect_value(t, d.t.caret, 0)
	key(r, .Down, area, &d)
	testing.expect_value(t, d.t.caret, 15)
	key(r, .End, area, &d)
	key(r, .Enter, area, &d, {.Shift})
	type_text(r, "x", area, &d)
	key(r, .Enter, area, &d, {.Shift})
	key(r, .Enter, area, &d, {.Shift})
	testing.expect_value(t, ui.text_string(&d.t), "aaaa bbbb cccc dddd\nx\n\n")
	steps(r, 3, area, &d)
	testing.expect_value(t, d.rect.w, start + 40)
	testing.expect(t, d.t.scroll.y > 0)
	r.in_.keys_pressed = {.Enter}
	r.in_.text = "漢"
	step(r, area, &d)
	testing.expect_value(t, d.submits, 0)
	key(r, .Enter, area, &d)
	testing.expect_value(t, d.submits, 1)
}

@(test)
mouse_selects_words_and_ranges :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	d: Doc
	defer ui.text_free(&d.t)
	step(r, field, &d)
	ui.text_set(&d.t, "alpha beta")
	steps(r, 3, field, &d)
	at := core.Vec2{d.rect.x + 10 + 7 * 7, d.rect.y + 10}
	move(r, at)
	press(r)
	step(r, field, &d)
	release(r)
	step(r, field, &d)
	press(r)
	step(r, field, &d)
	lo, hi := ui.text_selection(&d.t)
	testing.expect(t, lo == 6 && hi == 10)
	release(r)
	step(r, field, &d)
	r.in_.time += 1
	move(r, {d.rect.x + 10, at.y})
	press(r)
	step(r, field, &d)
	move(r, {d.rect.x + 10 + 21, at.y})
	step(r, field, &d)
	lo, hi = ui.text_selection(&d.t)
	testing.expect(t, lo == 0 && hi == 3)
	release(r)
	step(r, field, &d)
}
