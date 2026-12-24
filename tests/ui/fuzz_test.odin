package test_ui

import "core:math"
import "core:math/rand"
import "core:testing"
import "z:core"
import "z:ui"

Wild :: struct {
	p:     Panel,
	field: ui.Text,
	area:  ui.Text,
	open:  bool,
	step:  int,
	lists: int,
	bad:   f32,
}

wild :: proc(c: ^ui.Ctx, user: rawptr) {
	w := (^Wild)(user)
	nan := math.nan_f32()
	if ui.row(c, {w = ui.FILL, h = ui.FILL}) {
		panel(c, &w.p)
		if ui.scroll(c, "side") {
			ui.text_field(c, "field", &w.field, "x", icon = .Search, secret = w.step % 50 < 25)
			ui.text_area(c, "area", &w.area)
			ui.slider(c, "Bad", &w.bad, 5, 1, 0.1)
			ui.slider(c, "Nan", &w.bad, 0, nan)
			ui.sparkline(c, {nan, 1, 2, nan})
			ui.sparkline(c, {})
			ui.plot(c, "plot", {{name = "a", values = {1}}, {name = "b"}}, 0, 0)
			ui.meter(c, "m", nan, 0, 0)
			ui.dropdown(c, "none", &w.lists, {})
			if ui.canvas_begin(c, "canvas", {w = ui.FILL, h = ui.px(40)}).held {
				ui.draw_link(c, {0, 0}, {40, 40}, {1, 1, 1, 1}, {1, 1, 1, 1})
			}
			ui.draw_icon(c, .Tree, {0, 0, 20, 20}, {1, 1, 1, 1})
			ui.canvas_end(c)
			if w.step % 90 < 40 {
				ui.chat_row(c, 1, true, "héllo wörld 日本語 a very long line of text", true)
			}
		}
		l := ui.list_begin(c, "list", w.step % 400)
		for i in ui.list_next(c, &l) {
			ui.tree_row(c, i, {name = "n", detail = "d", branch = i % 2 == 0, hidden = &w.open}, &w.open)
		}
		ui.list_end(c, &l)
	}
	if ui.capsule(c, {at = ui.at_bottom()}) {
		ui.voice_button(c, "mic", 0.5, w.step % 60 < 30)
		ui.tabs(c, "t", &w.p.tab, {"a", "b", "c"})
	}
	if ui.modal(c, "modal", &w.p.modal, "Title") {
		ui.vec3(c, "v", &w.p.at)
		ui.dropdown(c, "Material", &w.p.pick, {"PLA", "PETG", "Alu"})
	}
	if w.step % 211 == 0 {
		w.p.modal = true
		ui.toast(c, "héllo")
	}
}

@(test)
random_input_never_breaks_the_frame :: proc(t: ^testing.T) {
	r := rig_make()
	defer rig_free(r)
	r.c.report_collisions = false
	w: Wild
	defer {
		ui.text_free(&w.field)
		ui.text_free(&w.area)
	}
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	touches: [2]core.Touch
	for i in 0 ..< 4000 {
		w.step = i
		if rand.float32() < 0.5 {
			move(r, {rand.float32() * 900 - 50, rand.float32() * 700 - 50})
		}
		if rand.float32() < 0.02 {
			move(r, {-1e6, -1e6})
		}
		if .Left in r.in_.down {
			if rand.float32() < 0.3 {
				release(r)
			}
		} else if rand.float32() < 0.3 {
			press(r)
		}
		if rand.float32() < 0.3 {
			r.in_.keys_pressed = {core.Key_Code(rand.int_max(len(core.Key_Code)))}
			r.in_.mods = {core.Mod(rand.int_max(4))} if rand.float32() < 0.4 else {}
		}
		if rand.float32() < 0.2 {
			r.in_.text = rand.choice([]string{"a", "é", "日本", "👨\u200d👩", " ", "7", "-", "\n", "\xff"})
		}
		if rand.float32() < 0.1 {
			r.in_.wheel = {0, rand.float32() * 400 - 200}
		}
		if i % 500 == 0 {
			r.in_.size = {rand.float32() * 1400, rand.float32() * 900}
			r.in_.is_touch = rand.float32() < 0.4
		}
		r.in_.touches = touches[:rand.int_max(3)] if r.in_.is_touch else nil
		r.in_.dt = rand.float32() * 0.05
		step(r, wild, &w)
		for layer in core.Layer {
			for p in r.list.prims[layer] {
				if int(p.clip) >= len(r.list.clips) || math.is_nan(p.rect.x + p.rect.y + p.rect.z + p.rect.w) {
					testing.expectf(t, false, "bad prim at frame %d: %v", i, p)
					return
				}
			}
		}
	}
	testing.expect(t, r.c.live < 2500)
}
