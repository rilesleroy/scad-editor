package test_app

import "core:hash"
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

kept :: proc(at := 0) -> (e: app.Kept) {
	list := app.the_app.previous.list[:]
	return list[at] if at < len(list) else {}
}

kept_source :: proc(b: ^Bench, at := 0) -> string {
	return stored_source(b, app.kept_name(kept(at).slot))
}

kept_names :: proc() -> string {
	out := make([dynamic]string, context.temp_allocator)
	for e in app.the_app.previous.list {
		append(&out, e.name)
	}
	return strings.join(out[:], ",", context.temp_allocator)
}

kept_files :: proc(b: ^Bench) -> (n: int) {
	for k in b.store {
		n += int(strings.has_prefix(k, "kept-") || k == app.LEGACY_NAME)
	}
	return
}

leave_work :: proc(b: ^Bench, name: string) {
	app.new_project(app.the_app)
	delete(make_work(b, name))
	app.new_project(app.the_app)
	settle(b)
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
			testing.expectf(t, kept().name == "My robot", "%v kept %q", way, kept().name)
			testing.expectf(t, app.previous_failed(a) == broken && app.unsaved(a) == broken, "%v broken %v", way, broken)
			testing.expectf(t, stored_source(b, app.AUTOSAVE_NAME if broken else app.kept_name(kept().slot)) == work, "%v broken %v is not on disk", way, broken)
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
	restart(b)
	settle(b)
	a := app.the_app
	testing.expect_value(t, a.name, app.EXAMPLES[2].name)
	testing.expect_value(t, kept_names(), "My robot")
	testing.expect(t, kept().at > 0)
	app.open_source(a, app.EXAMPLES[4].name, app.EXAMPLES[4].source)
	settle(b)
	testing.expect(t, kept_source(b) == work)
	app.bring_back(a)
	testing.expect(t, source_now() == work)
	restart(b)
	testing.expect(t, source_now() == work)
	testing.expect_value(t, kept_names(), "Rover,My robot")
	testing.expect_value(t, app.kept_newest(&app.the_app.previous), kept().id)
	app.new_project(app.the_app)
	settle(b)
	testing.expect_value(t, kept_names(), "My robot")
}

@(test)
untouched_things_leave_the_previous_projects_alone :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	a := app.the_app
	for x in app.EXAMPLES {
		app.open_source(a, x.name, x.source)
		settle(b)
		testing.expect_value(t, kept_names(), "My robot")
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
	testing.expect(t, stored_source(b, app.kept_name(kept().slot)) == work)
	testing.expect_value(t, app.touched(a), false)
}

@(test)
the_last_five_are_kept_newest_first :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	for name in ([?]string{"A", "B", "C", "D", "E"}) {
		leave_work(b, name)
	}
	testing.expect_value(t, kept_names(), "E,D,C,B,A")
	b.broken = true
	leave_work(b, "F")
	testing.expect_value(t, kept_names(), "F,E,D,C,B,A")
	testing.expect_value(t, kept_files(b), 5)
	leave_work(b, "G")
	testing.expect_value(t, kept_names(), "G,F,E,D,C,B,A")
	testing.expect(t, app.unsaved(app.the_app))
	b.broken = false
	for _ in 0 ..< 3 {
		b.clock += app.AUTOSAVE_RETRY + 1
		settle(b)
	}
	testing.expect(t, !app.unsaved(app.the_app))
	testing.expect_value(t, kept_names(), "G,F,E,D,C")
	testing.expect_value(t, kept_files(b), 5)
	restart(b)
	settle(b)
	testing.expect_value(t, kept_names(), "G,F,E,D,C")
	c := kept(4).id
	app.bring_back(app.the_app, c)
	settle(b)
	testing.expect_value(t, app.the_app.name, "C")
	prompt(b, "add a 7x7x7 box")
	app.new_project(app.the_app)
	settle(b)
	testing.expect_value(t, kept_names(), "C,G,F,E,D")
	testing.expect(t, strings.contains(kept_source(b), "[7, 7, 7]"))
	testing.expect_value(t, kept_files(b), 5)
}

@(test)
a_lost_index_loses_no_project :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	leave_work(b, "A")
	b.only = app.KEPT_INDEX
	leave_work(b, "B")
	b.only = ""
	restart(b)
	testing.expect_value(t, kept_names(), "A,B")
	put(&b.store, app.KEPT_INDEX, transmute([]u8)string("nonsense\n1 2\n"))
	restart(b)
	testing.expect_value(t, len(app.the_app.previous.list), 2)
}

@(test)
the_same_project_is_kept_once :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	leave_work(b, "A")
	leave_work(b, "B")
	a := app.the_app
	for _ in 0 ..< 3 {
		app.bring_back(a, kept(1).id)
		app.new_project(a)
		settle(b)
		testing.expect_value(t, len(a.previous.list), 2)
	}
	testing.expect_value(t, kept_files(b), 2)
}

@(test)
large_projects_make_room_from_the_oldest :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	for name in ([?]string{"A", "B", "C"}) {
		leave_work(b, name)
	}
	p := &app.the_app.previous
	p.list[1].bytes = app.KEPT_BYTES - 1
	leave_work(b, "D")
	testing.expect_value(t, kept_names(), "D,C")
}

@(test)
the_older_file_is_still_found :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	work := make_work(b, "My robot")
	defer delete(work)
	settle(b)
	put(&b.store, app.LEGACY_NAME, b.store[app.AUTOSAVE_NAME])
	put(&b.store, app.AUTOSAVE_NAME, nil)
	restart(b)
	settle(b)
	testing.expect_value(t, kept_names(), "My robot")
	for name in ([?]string{"A", "B"}) {
		leave_work(b, name)
	}
	restart(b)
	testing.expect_value(t, kept_names(), "B,A,My robot")
	app.bring_back(app.the_app, kept(2).id)
	testing.expect(t, source_now() == work)
}

@(test)
an_unreadable_project_is_set_aside :: proc(t: ^testing.T) {
	for newer in ([2]bool{false, true}) {
		for broken in ([2]bool{false, true}) {
			b := bench_make()
			defer bench_free(b)
			settle(b)
			delete(make_work(b, "My robot"))
			settle(b)
			saved := b.store[app.AUTOSAVE_NAME]
			bad := make([]u8, len(saved) if newer else len(saved) / 2)
			defer delete(bad)
			copy(bad, saved)
			if newer {
				bad[4] += 1
			}
			put(&b.store, app.AUTOSAVE_NAME, bad)
			b.broken = broken
			restart(b)
			settle(b)
			a := app.the_app
			testing.expect_value(t, a.name, app.EXAMPLES[0].name)
			testing.expect_value(t, kept_names(), app.UNREADABLE)
			prompt(b, "add a 20x10x5 box")
			settle(b)
			where_ := app.AUTOSAVE_NAME if broken else app.kept_name(kept().slot)
			testing.expectf(t, string(b.store[where_]) == string(bad), "newer %v broken %v lost the bytes", newer, broken)
			if broken {
				testing.expect(t, app.unsaved(a))
				b.broken = false
				b.clock += app.AUTOSAVE_RETRY + 1
				settle(b)
				b.clock += app.AUTOSAVE_RETRY + 1
				settle(b)
				testing.expect(t, !app.unsaved(a))
			}
			testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == source_now())
			before := strings.clone(source_now(), context.allocator)
			defer delete(before)
			app.bring_back(a, kept().id)
			testing.expect(t, source_now() == before)
			app.kept_save_copy(a, kept().id)
			testing.expect(t, string(b.files["unreadable-project.zcad"]) == string(bad))
			restart(b)
			testing.expect_value(t, kept_names(), app.UNREADABLE)
			testing.expect(t, source_now() == before)
		}
	}
}

@(test)
the_unreadable_notice_saves_a_copy :: proc(t: ^testing.T) {
	b := bench_make({390, 844})
	defer bench_free(b)
	settle(b)
	put(&b.store, app.AUTOSAVE_NAME, transmute([]u8)string("ZCAD broken"))
	restart(b)
	tick(b, 30)
	at, found := toast_button(b)
	testing.expect(t, found)
	click(b, at)
	tick(b, 3)
	testing.expect(t, string(b.files["unreadable-project.zcad"]) == "ZCAD broken")
}

@(test)
ages_read_well :: proc(t: ^testing.T) {
	now := i64(10_000_000_000)
	testing.expect_value(t, app.age_text(0, now), "Earlier")
	testing.expect_value(t, app.age_text(now + 500, now), "Just now")
	testing.expect_value(t, app.age_text(now - 120_000, now), "2 min ago")
	testing.expect_value(t, app.age_text(now - 7_200_000, now), "2 h ago")
	testing.expect_value(t, app.age_text(now - 90_000_000, now), "Yesterday")
	testing.expect_value(t, app.age_text(now - 86_400_000 * 9, now), "9 days ago")
	e, ok := app.kept_read("3 0 a b 1798099559 4608 My robot")
	testing.expect(t, ok && e.at == 1798099559000 && e.name == "My robot" && e.slot == 3)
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
	testing.expect(t, kept().held != nil)
	testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == work)
	b.broken = false
	b.clock += app.AUTOSAVE_RETRY + 1
	testing.expect(t, app.callbacks().wants_frame())
	settle(b)
	b.clock += app.AUTOSAVE_RETRY + 1
	settle(b)
	testing.expect(t, kept().held == nil && !app.unsaved(a))
	testing.expect(t, kept_source(b) == work)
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
	testing.expect(t, len(a.previous.list) == 0 && source_now() == work)
	app.new_project(a)
	settle(b)
	empty := strings.clone(source_now(), context.allocator)
	defer delete(empty)
	put(&b.store, app.kept_name(kept().slot), transmute([]u8)string("ZCAD broken"))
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
	testing.expect(t, app.previous_failed(a))
	note(&b.failing, app.kept_name(kept().slot), false)
	put(&b.store, app.kept_name(kept().slot), kept().held)
	tick(b)
	testing.expect(t, kept().held == nil && !app.previous_failed(a))
	app.bring_back(a)
	testing.expect(t, source_now() == work)
}

@(test)
two_windows_keep_both_projects :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	delete(make_work(b, "Shared"))
	settle(b)
	switch_window(b)
	settle(b)
	testing.expect_value(t, app.the_app.name, "Shared")
	testing.expect(t, !app.the_app.guest)
	switch_window(b)
	first := make_work(b, "First")
	defer delete(first)
	settle(b)
	testing.expect(t, !app.the_app.guest)
	switch_window(b)
	second := make_work(b, "Second")
	defer delete(second)
	settle(b)
	testing.expect(t, app.the_app.guest && !app.unsaved(app.the_app))
	testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == first)
	testing.expect(t, kept_source(b) == second)
	for _ in 0 ..< 6 {
		prompt(b, "add a 7x7x7 box")
		settle(b)
		switch_window(b)
		prompt(b, "add a 6x6x6 box")
		settle(b)
		switch_window(b)
		testing.expect_value(t, kept_files(b), 1)
	}
	mine := strings.clone(source_now(), context.allocator)
	defer delete(mine)
	testing.expect(t, kept_source(b) == mine)
	switch_window(b)
	testing.expect(t, !app.the_app.guest)
	theirs := strings.clone(source_now(), context.allocator)
	defer delete(theirs)
	testing.expect(t, stored_source(b, app.AUTOSAVE_NAME) == theirs)
	restart(b)
	settle(b)
	testing.expect(t, source_now() == theirs)
	testing.expect_value(t, kept_names(), "Second")
	app.bring_back(app.the_app)
	testing.expect(t, source_now() == mine)
}

@(test)
two_windows_share_one_list :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	switch_window(b)
	settle(b)
	for name in ([?]string{"A", "B"}) {
		switch_window(b)
		leave_work(b, name)
		b.clock += 2
	}
	for _ in 0 ..< 2 {
		switch_window(b)
		restart(b)
		settle(b)
		testing.expectf(t, strings.contains(kept_names(), "A") && strings.contains(kept_names(), "B"), "%s", kept_names())
	}
	for name in ([?]string{"C", "D", "E", "F", "G", "H", "I"}) {
		switch_window(b)
		leave_work(b, name)
		testing.expectf(t, strings.contains(kept_names(), name), "%s: %s", name, kept_names())
	}
	restart(b)
	settle(b)
	for name in ([?]string{"I", "H", "G", "F", "E"}) {
		testing.expectf(t, strings.contains(kept_names(), name), "%s: %s", name, kept_names())
	}
	testing.expectf(t, kept_files(b) <= 6, "%v files, %s", kept_files(b), kept_names())
}

@(test)
a_second_window_only_looking_changes_nothing :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	delete(make_work(b, "Shared"))
	settle(b)
	bare := app.project_bytes(app.the_app, 0)
	defer delete(bare)
	put(&b.store, app.AUTOSAVE_NAME, bare)
	delete(b.host.store_get(app.AUTOSAVE_NAME))
	switch_window(b)
	settle(b)
	testing.expect(t, stamp_of(app.AUTOSAVE_NAME) != hash.fnv64a(bare), "missing meshes are added")
	switch_window(b)
	delete(b.host.store_get(app.AUTOSAVE_NAME))
	before := stamp_of(app.AUTOSAVE_NAME)
	switch_window(b)
	restart(b)
	settle(b)
	testing.expect_value(t, stamp_of(app.AUTOSAVE_NAME), before)
	switch_window(b)
	prompt(b, "add a 7x7x7 box")
	settle(b)
	testing.expect(t, !app.the_app.guest && len(app.the_app.previous.list) == 0)
}
