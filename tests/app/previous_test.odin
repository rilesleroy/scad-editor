package test_app

import "core:strings"
import "core:testing"
import "z:app"
import "z:core"
import "z:zcad"

Entry :: enum {
	New,
	Example,
	Source,
	Project,
	Dropped,
	Shortcut,
}

enter :: proc(b: ^Bench, way: Entry, file: []u8) {
	a := app.the_app
	switch way {
	case .New:
		app.new_project(a)
	case .Example:
		app.open_source(a, app.EXAMPLES[3].name, app.EXAMPLES[3].source)
	case .Source:
		app.open_bytes(a, "other.z", transmute([]u8)string("part other() {\n  box([5, 6, 7])\n}\n"))
	case .Project:
		app.open_bytes(a, "file.zcad", file)
	case .Dropped:
		b.input.dropped = file
		b.input.dropped_name = "file.zcad"
	case .Shortcut:
		key(b, .N, {.Ctrl})
	}
	tick(b)
}

stored_source :: proc(b: ^Bench, name: string) -> string {
	p, err := zcad.decode(b.store[name])
	if err != .None {
		return ""
	}
	defer zcad.project_free(&p)
	return source_of(&p.doc)
}

make_work :: proc(b: ^Bench, name: string) -> string {
	prompt(b, "add a 20x10x5 box")
	app.set_name(app.the_app, name)
	return strings.clone(source_now(), context.allocator)
}

@(test)
every_way_in_keeps_the_work :: proc(t: ^testing.T) {
	for way in Entry {
		for broken in ([2]bool{false, true}) {
			b := bench_make()
			defer bench_free(b)
			settle(b)
			file := app.project_bytes(app.the_app, 0)
			defer delete(file)
			work := make_work(b, "My robot")
			defer delete(work)
			settle(b)
			lines := len(app.the_app.thread.lines)
			b.broken = broken
			enter(b, way, file)
			settle(b)
			a := app.the_app
			testing.expectf(t, source_now() != work, "%v did not open", way)
			testing.expectf(t, a.previous.name == "My robot", "%v kept %q", way, a.previous.name)
			testing.expectf(t, a.previous.failed == broken && app.unsaved(a) == broken, "%v broken %v", way, broken)
			testing.expectf(t, stored_source(b, app.AUTOSAVE_NAME if broken else app.PREVIOUS_NAME) == work, "%v broken %v is not on disk", way, broken)
			other := strings.clone(source_now(), context.allocator)
			defer delete(other)
			app.bring_back(a)
			settle(b)
			testing.expectf(t, source_now() == work && a.name == "My robot" && len(a.thread.lines) == lines, "%v broken %v did not come back", way, broken)
			app.bring_back(a)
			settle(b)
			testing.expectf(t, source_now() == other, "%v broken %v is not reversible", way, broken)
			app.bring_back(a)
			settle(b)
			testing.expect(t, source_now() == work)
		}
	}
}

@(test)
the_toast_brings_work_back_and_undoes_it :: proc(t: ^testing.T) {
	for size in ([2]core.Vec2{{1440, 900}, {390, 844}}) {
		b := bench_make(size)
		defer bench_free(b)
		settle(b)
		work := make_work(b, "My robot")
		defer delete(work)
		settle(b)
		app.new_project(app.the_app)
		tick(b, 30)
		a := app.the_app
		testing.expect(t, a.previous.toast != 0)
		at, found := toast_button(b)
		testing.expect(t, found)
		click(b, at)
		tick(b, 3)
		testing.expectf(t, source_now() == work, "%v: the toast did nothing", size)
		tick(b, 30)
		at, found = toast_button(b)
		testing.expect(t, found)
		click(b, at)
		tick(b, 3)
		testing.expectf(t, source_now() != work, "%v: undo did nothing", size)
	}
}

@(test)
previous_work_survives_a_restart :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	settle(b)
	app.open_source(app.the_app, app.EXAMPLES[2].name, app.EXAMPLES[2].source)
	settle(b)
	app.callbacks().shutdown()
	start(b)
	settle(b)
	a := app.the_app
	testing.expect_value(t, a.name, app.EXAMPLES[2].name)
	testing.expect_value(t, a.previous.name, "My robot")
	app.open_source(a, app.EXAMPLES[4].name, app.EXAMPLES[4].source)
	settle(b)
	testing.expect(t, stored_source(b, app.PREVIOUS_NAME) == work)
	app.bring_back(a)
	testing.expect(t, source_now() == work)
	app.callbacks().shutdown()
	start(b)
	testing.expect(t, source_now() == work)
	testing.expect_value(t, app.the_app.previous.name, app.EXAMPLES[4].name)
}

@(test)
untouched_things_leave_the_previous_project_alone :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	a := app.the_app
	for x in app.EXAMPLES {
		app.open_source(a, x.name, x.source)
		settle(b)
		testing.expectf(t, stored_source(b, app.PREVIOUS_NAME) == work, "%s took its place", x.name)
	}
	app.new_project(a)
	settle(b)
	app.open_bytes(a, "other.z", transmute([]u8)string("part other() {\n  box([5, 6, 7])\n}\n"))
	settle(b)
	app.bring_back(a)
	app.bring_back(a)
	settle(b)
	app.new_project(a)
	settle(b)
	testing.expect(t, stored_source(b, app.PREVIOUS_NAME) == work)
	testing.expect_value(t, a.previous.name, "My robot")
}

@(test)
a_store_that_recovers_takes_both :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	settle(b)
	b.broken = true
	a := app.the_app
	app.new_project(a)
	settle(b)
	testing.expect(t, a.previous.held != nil)
	testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == work)
	b.broken = false
	b.clock += app.AUTOSAVE_RETRY + 1
	testing.expect(t, app.callbacks().wants_frame())
	settle(b)
	b.clock += app.AUTOSAVE_RETRY + 1
	settle(b)
	testing.expect(t, a.previous.held == nil && !app.unsaved(a))
	testing.expect(t, stored_source(b, app.PREVIOUS_NAME) == work)
	testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == source_now())
}

@(test)
a_file_that_does_not_open_changes_nothing :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	a := app.the_app
	testing.expect(t, !app.open_bytes(a, "a.z", transmute([]u8)string("part { box(")))
	testing.expect(t, !app.open_bytes(a, "a.zcad", transmute([]u8)string("ZCAD broken")))
	testing.expect(t, a.previous.name == "" && source_now() == work)
	app.new_project(a)
	settle(b)
	empty := strings.clone(source_now(), context.allocator)
	defer delete(empty)
	put(&b.store, app.PREVIOUS_NAME, transmute([]u8)string("ZCAD broken"))
	app.bring_back(a)
	testing.expect(t, source_now() == empty)
}

@(test)
a_running_prompt_does_not_block_the_next_project :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	a := app.the_app
	app.send_prompt(a, "add a 20x10x5 box")
	app.new_project(a)
	settle(b)
	testing.expect_value(t, len(a.thread.lines), 0)
	prompt(b, "add a 20x10x5 box")
	settle(b)
	testing.expect(t, len(a.thread.lines) > 1 && len(a.session.scene.parts) == 1)
}

@(test)
a_store_that_answers_late_is_believed :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	settle(b)
	b.broken = true
	a := app.the_app
	app.new_project(a)
	settle(b)
	testing.expect(t, a.previous.failed)
	b.failing[app.PREVIOUS_NAME] = false
	put(&b.store, app.PREVIOUS_NAME, a.previous.held)
	tick(b)
	testing.expect(t, a.previous.held == nil && !a.previous.failed)
	app.bring_back(a)
	testing.expect(t, source_now() == work)
}
