package test_app

import "core:math/rand"
import "core:strings"
import "core:testing"
import "z:app"
import "z:brain"
import "z:core"
import "z:platform"
import "z:tools"
import "z:zcad"

open_example :: proc(i: int) {
	app.open_source(app.the_app, app.EXAMPLES[i].name, app.EXAMPLES[i].source)
}

steps_failed :: proc() -> string {
	for l in app.the_app.thread.lines {
		if l.kind == .Error || (l.kind == .Step && !l.ok) {
			return l.text
		}
	}
	return ""
}

@(test)
a_sentence_makes_a_part :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	before := strings.clone(source_now(), context.allocator)
	defer delete(before)
	prompt(b, "add a 20x10x5 box and drill a 3mm hole through it")
	now := source_now()
	testing.expectf(t, strings.contains(now, "box([20, 10, 5]"), "%s", now)
	testing.expectf(t, strings.contains(now, "r=1.5") || strings.contains(now, "cylinder(1.5"), "%s", now)
	testing.expect_value(t, steps_failed(), "")
	testing.expect_value(t, app.undo_depth(a), 2)
	testing.expect(t, app.thread_undo_line(a) >= 0)
	app.do_undo(a)
	app.do_undo(a)
	settle(b)
	testing.expect_value(t, source_now(), before)
	app.do_redo(a)
	testing.expect(t, strings.contains(source_now(), "box([20, 10, 5]"))
}

@(test)
every_suggestion_works_offline :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	a := app.the_app
	for round in 0 ..= len(app.EXAMPLES) {
		pick := core.NONE_NODE
		open := proc(round: int) {
			if round == len(app.EXAMPLES) {
				app.new_project(app.the_app)
			} else {
				open_example(round)
			}
		}
		open(round)
		tick(b, 2)
		for chosen in ([2]bool{false, true}) {
			if chosen {
				if round == len(app.EXAMPLES) {
					continue
				}
				pick = a.session.scene.parts[0].node
				app.select_node(a, pick)
			}
			list := app.suggestions(a)
			kept := make([dynamic]string)
			for s in list {
				append(&kept, strings.clone(s))
			}
			for s in kept {
				open(round)
				tick(b, 2)
				if chosen {
					app.select_node(a, a.session.scene.parts[0].node)
				}
				before := strings.clone(source_now())
				defer delete(before)
				app.send_prompt(a, s)
				settle(b)
				if strings.has_prefix(s, "Set ") {
					testing.expectf(t, source_now() != before && !strings.contains(s, "_"), "%v %q changed nothing", round, s)
					testing.expectf(t, strings.contains(s, " mm") && len(a.thread.lines) > 1, "%q", s)
				}
				testing.expectf(t, steps_failed() == "", "%v %q: %s", round, s, steps_failed())
				testing.expectf(t, len(a.thread.lines) > 1 && !a.thread.running, "%v %q gave no answer", round, s)
				delete(s)
			}
			delete(kept)
		}
	}
}

@(test)
a_slider_drag_is_one_undo_step :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	a.show_adjust = true
	settle(b)
	yaw := a.rig.camera.yaw
	drag(b, {1219, 145}, {1300, 145}, 30)
	settle(b)
	testing.expect_value(t, a.rig.camera.yaw, yaw)
	testing.expect_value(t, app.undo_depth(a), 1)
	testing.expectf(t, a.session.scene.params[0].value > 50, "value %v", a.session.scene.params[0].value)
	testing.expect(t, !a.gesture)
	app.do_undo(a)
	testing.expect_value(t, a.session.scene.params[0].value, 46)
	drag(b, {1219, 158}, {1300, 158}, 10)
	testing.expect_value(t, a.rig.camera.yaw, yaw)
}

@(test)
posing_does_not_mesh :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	a := app.the_app
	source := "part base { box([40, 40, 10]) } part arm(at=[0, 0, 20]) { box([10, 60, 8]) } joint turn(revolute, a=base, b=arm, axis=[0, 0, 1], at=[0, 0, 20], min=-90, max=90, value=10)"
	app.open_source(a, "arm", source)
	a.show_adjust = true
	settle(b)
	built := a.meshes.built
	revision := a.session.doc.revision
	b.input.mouse = {1270, 145}
	tick(b, 2)
	b.input.pressed = {.Left}
	b.input.down = {.Left}
	tick(b)
	for _ in 0 ..< 20 {
		b.input.mouse.x += 4
		tick(b)
	}
	testing.expect(t, a.joint_drag.on)
	testing.expect_value(t, a.session.doc.revision, revision)
	testing.expect(t, a.poses[1] != a.session.scene.parts[1].xform)
	during := a.poses[1]
	b.input.released = {.Left}
	b.input.down = {}
	tick(b, 2)
	settle(b)
	testing.expect_value(t, app.undo_depth(a), 1)
	testing.expect_value(t, a.meshes.built, built)
	for i in 0 ..< 4 {
		for k in 0 ..< 4 {
			testing.expectf(t, abs(a.session.scene.parts[1].xform[i, k] - during[i, k]) < 0.02, "%v %v", a.session.scene.parts[1].xform, during)
		}
	}
}

@(test)
an_idle_app_sleeps :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	testing.expect(t, settle(b) < 600)
	for _ in 0 ..< 600 {
		b.clock += 0.25
		testing.expect(t, !app.callbacks().wants_frame())
	}
}

@(test)
work_is_kept_between_runs :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	prompt(b, "add a 20x10x5 box")
	app.set_name(app.the_app, "My robot")
	settle(b)
	source := strings.clone(source_now(), context.allocator)
	defer delete(source)
	lines := len(app.the_app.thread.lines)
	camera := app.the_app.rig.camera
	app.callbacks().shutdown()
	start(b)
	a := app.the_app
	testing.expect_value(t, source_now(), source)
	testing.expect_value(t, a.name, "My robot")
	testing.expect_value(t, len(a.thread.lines), lines)
	testing.expect_value(t, a.thread.lines[1].tool, "add_shape")
	testing.expect_value(t, a.rig.camera, camera)
	tick(b)
	for w in a.meshes.wants {
		testing.expect_value(t, app.quality_of(&a.meshes, w.hash), app.Quality.Fine)
	}
	testing.expect_value(t, len(a.items), len(a.session.scene.parts))
	testing.expect_value(t, a.meshes.built, 0)
}

@(test)
a_saved_project_opens_equal :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	for x, i in app.EXAMPLES {
		open_example(i)
		settle(b)
		key(b, .S, {.Ctrl})
		first := strings.clone(source_now(), context.allocator)
		data, found := b.files[app.file_name_for(x.name, ".zcad")]
		testing.expectf(t, found, "%s was not saved", x.name)
		app.new_project(app.the_app)
		tick(b)
		b.input.dropped = data
		b.input.dropped_name = "some/folder/thing.zcad"
		tick(b)
		testing.expect_value(t, source_now(), first)
		testing.expect_value(t, app.the_app.name, x.name)
		for w in app.the_app.meshes.wants {
			testing.expectf(t, app.quality_of(&app.the_app.meshes, w.hash) == .Fine, "%s has no mesh on the first frame", x.name)
		}
		delete(first)
	}
}

@(test)
bad_files_leave_the_model_alone :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	good := app.project_bytes(a, app.PROJECT_MESHES)
	defer delete(good)
	source := strings.clone(source_now(), context.allocator)
	defer delete(source)
	testing.expect(t, !app.open_bytes(a, "a.z", transmute([]u8)string("part { box(")))
	testing.expect(t, !app.open_bytes(a, "a.png", {0x89, 'P', 'N', 'G', 0, 1, 2, 3}))
	testing.expect(t, !app.open_bytes(a, "a.zcad", good[:40]))
	testing.expect(t, !app.open_bytes(a, "a.zcad", good[:len(good) / 2]))
	testing.expect(t, !app.open_bytes(a, "empty", nil))
	testing.expect_value(t, source_now(), source)
	state := rand.create(3)
	context.random_generator = rand.default_random_generator(&state)
	bad := make([]u8, len(good))
	defer delete(bad)
	for _ in 0 ..< 60 {
		copy(bad, good)
		for _ in 0 ..< 6 {
			bad[rand.int_max(min(len(bad), 6000))] = u8(rand.int_max(256))
		}
		app.open_bytes(a, "broken.zcad", bad)
		tick(b)
		free_all(context.temp_allocator)
	}
}

@(test)
thread_lines_survive_packing :: proc(t: ^testing.T) {
	lines := []app.Line {
		{kind = .User, ok = true, text = "make it 3 mm"},
		{kind = .Reply, ok = true, text = "Done.\nTwo lines"},
		{kind = .Error, text = "No part called x."},
		{kind = .Step, ok = true, source = "On device", tool = "add_shape", args = "kind box", text = "Added."},
		{kind = .Step, ok = false, source = "Jev", tool = "delete", text = "It is locked."},
	}
	for l in lines {
		testing.expect_value(t, app.line_unpack(l.kind == .User, app.line_pack(l)), l)
	}
}

@(test)
keys_are_stored_and_never_drawn :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	a := app.the_app
	app.open_sheet(a, .Settings)
	settle(b)
	app.key_store(a, 1, "zq-secret-77")
	settle(b)
	testing.expect_value(t, b.secrets[app.KEY_SLOTS[1].secret], "zq-secret-77")
	testing.expect(t, a.key_known[1] && len(a.keys[1].data) == 0)
	data := app.project_bytes(a, 0)
	defer delete(data)
	testing.expect(t, !strings.contains(string(data), "zq-secret"))
	for _, kept in b.store {
		testing.expect(t, !strings.contains(string(kept), "zq-secret"))
	}
	app.key_store(a, 1, "")
	testing.expect(t, !a.key_known[1])
}

@(test)
two_design_keys_give_a_choice :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	a := app.the_app
	app.open_sheet(a, .Settings)
	settle(b)
	slot_of :: proc(secret: string) -> int {
		for slot, i in app.KEY_SLOTS {
			if slot.secret == secret {
				return i
			}
		}
		return -1
	}
	testing.expect_value(t, app.designer_secret(a), "")
	app.key_store(a, slot_of(brain.OPENAI_SECRET), "zq-secret-78")
	testing.expect_value(t, app.designer_secret(a), brain.OPENAI_SECRET)
	app.key_store(a, slot_of(brain.LLM_SECRET), "zq-secret-79")
	testing.expect_value(t, app.designer_secret(a), brain.LLM_SECRET)
	settle(b)
	b.host.secret_set(brain.LLM_PROVIDER_SECRET, brain.OPENAI_SECRET)
	app.key_store(a, slot_of(brain.OPENAI_MODEL_SECRET), "some-model")
	settle(b)
	testing.expect_value(t, app.designer_secret(a), brain.OPENAI_SECRET)
	testing.expect_value(t, brain.secret(&a.mind, brain.OPENAI_MODEL_SECRET), "some-model")
	app.key_store(a, slot_of(brain.OPENAI_SECRET), "")
	settle(b)
	testing.expect_value(t, app.designer_secret(a), brain.LLM_SECRET)
}

@(test)
dictation_lands_in_the_prompt :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	app.voice_toggle(a)
	b.partial = "add a"
	tick(b, 3)
	testing.expect_value(t, a.speech_partial, "add a")
	testing.expect(t, app.callbacks().wants_frame())
	b.final = "add a 5 mm sphere"
	app.voice_toggle(a)
	tick(b, 2)
	b.final = ""
	testing.expect_value(t, string(a.prompt.data[:]), "add a 5 mm sphere")
	key(b, .Enter)
	settle(b)
	testing.expect(t, strings.contains(source_now(), "sphere("))
	b.speech = .Unavailable
	app.voice_toggle(a)
	testing.expect_value(t, a.sheet, app.Sheet.Settings if platform.SPEECH_KEYED else app.Sheet.None)
}

@(test)
a_failing_store_is_told_and_retried :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	b.broken = true
	prompt(b, "add a 20x10x5 box")
	testing.expect(t, app.unsaved(app.the_app))
	b.broken = false
	b.clock += app.AUTOSAVE_RETRY + 1
	testing.expect(t, app.callbacks().wants_frame())
	settle(b)
	saved, err := zcad.decode(b.store[app.AUTOSAVE_NAME])
	testing.expect_value(t, err, zcad.Error.None)
	testing.expect(t, core.find_named(&saved.doc, "hub") != core.NONE_NODE)
	zcad.project_free(&saved)
}

@(test)
the_palette_runs_a_tool :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	key(b, .K, {.Ctrl})
	tick(b, 3)
	type(b, "add sh")
	tick(b, 2)
	key(b, .Enter)
	testing.expect_value(t, a.palette.tool, "add_shape")
	key(b, .Escape)
	testing.expect_value(t, a.palette.tool, "")
	testing.expect(t, app.palette_on(a))
	key(b, .Escape)
	testing.expect(t, !app.palette_on(a))
	for &x in tools.registry() {
		found := false
		for m in app.palette_matches(app.tool_title(x.name)) {
			found = found || m.name == x.name
		}
		testing.expectf(t, found, "%s cannot be found", x.name)
	}
}

@(test)
clicking_selects_then_drills :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	click(b, {720, 560})
	settle(b)
	hub := app.selected(a)
	testing.expect_value(t, a.session.doc.nodes[hub].kind, core.Kind.Part)
	click(b, {720, 560})
	settle(b)
	inner := app.selected(a)
	testing.expect(t, inner != hub && app.part_of_node(a, inner) == app.part_of_node(a, hub))
	click(b, {200, 160})
	testing.expect_value(t, len(a.session.selection), 0)
	app.select_node(a, hub)
	app.toggle_isolate(a)
	tick(b)
	testing.expect(t, app.any_hidden(a))
	key(b, .Delete)
	settle(b)
	testing.expect_value(t, len(a.isolate), 0)
}

@(test)
random_input_never_crashes :: proc(t: ^testing.T) {
	for size in ([2]core.Vec2{{1440, 900}, {390, 844}}) {
		b := bench_make(size)
		state := rand.create(u64(size.x))
		context.random_generator = rand.default_random_generator(&state)
		words := []string{"/", "a", "box", " 20", "undo", "\u00e9", "make it red", "delete everything", "simulate"}
		keys := []core.Key_Code{.Enter, .Escape, .Tab, .Up, .Down, .Delete, .Backspace, .Z, .Y, .K, .G, .F, .P, .N, .S, .Num1, .Num2, .Num3, .A}
		b.input.is_touch = size.x < 700
		for _ in 0 ..< 2500 {
			switch rand.int_max(9) {
			case 0:
				b.input.pressed = {.Left} if .Left not_in b.input.down else {}
				b.input.down = {.Left}
			case 1:
				b.input.released = b.input.down
				b.input.down = {}
			case 2, 3, 4:
				b.input.mouse = {rand.float32_range(0, size.x), rand.float32_range(0, size.y)}
			case 5:
				b.input.text = words[rand.int_max(len(words))]
			case 6:
				b.input.keys_pressed = {keys[rand.int_max(len(keys))]}
				b.input.mods = {.Ctrl} if rand.int_max(2) == 0 else {}
			case 7:
				b.input.wheel = {0, rand.float32_range(-200, 200)}
			case 8:
				if rand.int_max(12) == 0 {
					open_example(rand.int_max(len(app.EXAMPLES)))
				}
			}
			tick(b)
			b.input.mods = {}
			free_all(context.temp_allocator)
		}
		bench_free(b)
	}
	testing.expect(t, true)
}

@(test)
a_resize_keeps_the_model_in_view :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	start(b)
	settle(b)
	a := app.the_app
	fits :: proc(a: ^app.App) -> bool {
		bounds := app.part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
		return app.framed_well(a.rig.camera, bounds, a.view_rect, a.free_rect)
	}
	testing.expect(t, fits(a))
	b.input.size = {390, 844}
	settle(b)
	testing.expect(t, a.compact)
	testing.expect(t, fits(a))
	near := app.rig_target(&a.rig)
	near.distance *= 0.2
	app.rig_set(&a.rig, near)
	settle(b)
	close := app.rig_target(&a.rig).distance
	b.input.size = {844, 390}
	settle(b)
	testing.expect(t, app.rig_target(&a.rig).distance == close)
}

@(test)
the_thread_never_covers_the_model :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	start(b)
	settle(b)
	a := app.the_app
	prompt(b, "make a 60 x 40 mm mounting plate with four holes")
	settle(b)
	testing.expect(t, len(a.thread.lines) > 4)
	for size in ([2]core.Vec2{{1440, 900}, {390, 844}}) {
		b.input.size = size
		settle(b)
		bounds := app.part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
		_, hi, ok := app.screen_bounds(a.rig.camera, bounds, a.view_rect)
		testing.expect(t, ok && app.framed_well(a.rig.camera, bounds, a.view_rect, a.free_rect))
		testing.expectf(t, hi.y < a.bar_rect.y + 20, "%v: model ends at %v, thread starts at %v", size, hi.y, a.bar_rect.y)
	}
}

@(test)
any_project_name_exports :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	start(b)
	settle(b)
	a := app.the_app
	for name in ([4]string{"board", "part", "../up", "\u6a5f\u68b0"}) {
		testing.expectf(t, app.run_tool(a, "export", {{"format", "source"}, {"name", name}}), "%q does not export", name)
	}
}

@(test)
switching_views_folds_the_thread :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	start(b)
	settle(b)
	a := app.the_app
	prompt(b, "add a 20x10x5 box")
	settle(b)
	testing.expect(t, a.thread.open)
	key(b, .Num3, {.Ctrl})
	settle(b)
	testing.expect(t, a.mode == int(app.Mode.Ast))
	testing.expect(t, !a.thread.open)
	prompt(b, "how heavy is it?")
	settle(b)
	testing.expect(t, a.thread.open)
}

@(test)
a_wall_too_thin_to_show_is_noted :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	start(b)
	a := app.the_app
	thin := "part shell(mat=steel) {\n  subtract() {\n    box([40, 2, 2])\n    box([39.98, 1.98, 1.98])\n  }\n}\n"
	testing.expect(t, app.open_source(a, "thin", thin))
	settle(b)
	testing.expect(t, app.mesh_thin(&a.meshes, app.part_mesh_id(&a.session.scene.parts[0], a.meshes.net)))
	b.clock += 2
	settle(b)
	app.callbacks().shutdown()
	start(b)
	a = app.the_app
	tick(b)
	testing.expect_value(t, a.meshes.built, 0)
	testing.expect(t, app.mesh_thin(&a.meshes, app.part_mesh_id(&a.session.scene.parts[0], a.meshes.net)))
	app.open_source(a, app.EXAMPLES[0].name, app.EXAMPLES[0].source)
	settle(b)
	testing.expect(t, !app.mesh_thin(&a.meshes, app.part_mesh_id(&a.session.scene.parts[0], a.meshes.net)))
}

@(test)
the_robot_arm_bends_without_touching :: proc(t: ^testing.T) {
	s := session_of(t, app.EXAMPLES[3].source)
	defer {
		tools.session_free(s)
		free(s)
	}
	set :: proc(t: ^testing.T, s: ^core.Session, name: string, value: f64) {
		r := tools.call(s, "set_param", {{"name", name}, {"value", value}})
		testing.expect(t, r.ok, r.message)
		tools.result_free(r)
	}
	Pose :: struct {
		param: string,
		a, b:  string,
		at:    [3]f64,
	}
	for lengths in ([2][2]f64{{140, 120}, {80, 75}}) {
		set(t, s, "upper_l", lengths[0])
		set(t, s, "fore_l", lengths[1])
		for pose in ([?]Pose{{"shoulder_pitch", "turret", "upper_arm", {-90, 28, 100}}, {"elbow_pitch", "upper_arm", "forearm", {-100, 72, 100}}, {"wrist_pitch", "forearm", "wrist", {-100, 48, 100}}}) {
			for v in pose.at {
				set(t, s, pose.param, v)
				r := tools.call(s, "measure", {{"what", "overlap"}, {"a", pose.a}, {"b", pose.b}})
				testing.expectf(t, r.ok && strings.contains(r.message, "do not overlap"), "%v %s %v: %s", lengths, pose.param, v, r.message)
				tools.result_free(r)
			}
		}
	}
}

@(test)
step_texts_show_short_numbers :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	for text in ([?]string{"add a 60x40x5 plate and drill a 6mm hole through it", "add a cylinder 12 mm radius 30 mm high", "move it 10 mm left", "hollow it with a 2 mm wall", "round the edges by 1 mm"}) {
		prompt(b, text)
	}
	drilled := false
	steps := 0
	for l in app.the_app.thread.lines {
		if l.kind != .Step {
			continue
		}
		steps += 1
		drilled |= strings.contains(l.text, "Cut a 6 mm through hole") && strings.contains(l.text, ", 0].")
		places := -1
		for r in l.text {
			switch {
			case r == '.':
				places = 0
			case r >= '0' && r <= '9' && places >= 0:
				places += 1
				testing.expectf(t, places <= 2, "%q", l.text)
			case:
				places = -1
			}
		}
	}
	testing.expectf(t, drilled && steps >= 5, "%v steps, drilled %v", steps, drilled)
	rest := source_now()
	for {
		at := strings.index(rest, "at=[")
		if at < 0 {
			break
		}
		rest = rest[at + 4:]
		end := strings.index_byte(rest, ']')
		for part in strings.split(rest[:end], ",", context.temp_allocator) {
			dot := strings.index_byte(part, '.')
			testing.expectf(t, dot < 0 || len(part) - dot <= 3, "at=[%s]", rest[:end])
		}
	}
}

toasts :: proc() -> string {
	out := make([dynamic]string, context.temp_allocator)
	for &t in app.the_app.gui.toasts {
		if t.serial != 0 {
			append(&out, string(t.bytes[:t.len]))
		}
	}
	return strings.join(out[:], " | ", context.temp_allocator)
}

@(test)
refusals_are_told :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	b.refused = {.Store, .File, .Speech, .Keys}
	b.broken = true
	settle(b)
	testing.expect_value(t, toasts(), "")
	b.input.text = "add a 10x10x10 box"
	tick(b)
	key(b, .Enter)
	told := false
	for _ in 0 ..< 200 {
		tick(b)
		told |= strings.contains(toasts(), "Refused here.")
	}
	testing.expect(t, told, "work that is not kept is told")
	b.clock += 15
	settle(b)
	testing.expect_value(t, toasts(), "")
	prompt(b, "add a 12x12x12 box")
	b.clock += 15
	settle(b)
	testing.expect_value(t, toasts(), "")
	app.save_project(app.the_app)
	testing.expectf(t, strings.contains(toasts(), "was sent to your downloads. Refused here.") && !strings.contains(toasts(), "Saved"), "%s", toasts())
	b.clock += 15
	settle(b)
	b.refused = {.Copy}
	tick(b)
	testing.expect(t, strings.contains(toasts(), "Refused here."), toasts())
	b.refused = {}
	b.clock += 15
	settle(b)
	app.save_project(app.the_app)
	testing.expect(t, strings.contains(toasts(), "Saved "), toasts())
}

@(test)
a_clash_is_not_told_as_a_refusal :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	b.refused = {.Store}
	settle(b)
	prompt(b, "add a 10x10x10 box")
	b.clock += 15
	settle(b)
	note(&b.failing, app.AUTOSAVE_NAME, true)
	note(&b.clashed, app.AUTOSAVE_NAME, true)
	tick(b)
	testing.expectf(t, strings.contains(toasts(), "both are kept") && !strings.contains(toasts(), "Refused here."), "%s", toasts())
}

@(test)
a_page_without_services_says_so :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	b.host.secret_set(brain.OPENAI_SECRET, "zq-secret-81")
	settle(b)
	testing.expect_value(t, toasts(), "")
	b.refused = {.Online}
	tick(b)
	testing.expect_value(t, toasts(), "Refused here.")
	b.clock += 15
	settle(b)
	prompt(b, "design a walking robot with four legs")
	_, note := brain.status(&app.the_app.mind)
	testing.expectf(t, strings.contains(note, "Refused here.") && !strings.contains(note, "key"), "%q", note)
	testing.expect_value(t, toasts(), "")
	app.open_sheet(app.the_app, .Settings)
	settle(b)
}
