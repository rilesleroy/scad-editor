package app

import "core:strings"
import "z:brain"
import "z:core"
import "z:tools"
import "z:ui"

GESTURE_REST :: 0.4

run_tool :: proc(a: ^App, name: string, args: []core.Arg, quiet := false) -> bool {
	before := undo_depth(a)
	r := tools.call(&a.session, name, args)
	defer tools.result_free(r)
	if r.changed && !a.gesture {
		a.cam_check = !quiet
	}
	if !quiet {
		thread_add(
			&a.thread,
			{
				kind = .Step,
				ok = r.ok,
				source = SOURCE_WORDS[.User],
				depth = undo_depth(a) if undo_depth(a) > before else 0,
				tool = name,
				args = args_text(args),
				text = r.message,
			},
		)
		a.thread.open = true
		a.dirty_chat = true
	} else if !r.ok {
		ui.toast(&a.gui, r.message, .Error)
	}
	return r.ok
}

clone_value :: proc(v: core.Value) -> core.Value {
	switch x in v {
	case f64:
		return x
	case bool:
		return x
	case string:
		return strings.clone(x, context.temp_allocator)
	case []f64:
		out := make([]f64, len(x), context.temp_allocator)
		copy(out, x)
		return out
	case []string:
		out := make([]string, len(x), context.temp_allocator)
		for s, i in x {
			out[i] = strings.clone(s, context.temp_allocator)
		}
		return out
	}
	return nil
}

request :: proc(a: ^App, tool: string, args: ..core.Arg) {
	request_with(a, true, false, tool, args)
}

request_live :: proc(a: ^App, tool: string, args: ..core.Arg) {
	request_with(a, true, true, tool, args)
}

request_with :: proc(a: ^App, quiet, live: bool, tool: string, args: []core.Arg) {
	kept := make([]core.Arg, len(args), context.temp_allocator)
	for x, i in args {
		kept[i] = {strings.clone(x.name, context.temp_allocator), clone_value(x.value)}
	}
	append(&a.queue, Request{strings.clone(tool, context.temp_allocator), kept, quiet, live})
}

run_queue :: proc(a: ^App) {
	for q in a.queue {
		if q.live && !a.gesture {
			tools.gesture_begin(&a.session)
			a.gesture = true
		}
		if q.live {
			a.gesture_seen = a.gui.time
		} else {
			gesture_close(a)
		}
		run_tool(a, q.tool, q.args, q.quiet)
	}
	clear(&a.queue)
}

gesture_close :: proc(a: ^App) {
	if a.gesture {
		tools.gesture_end(&a.session)
		a.gesture = false
	}
}

gesture_watch :: proc(a: ^App, input: ^core.Input) {
	if !a.gesture {
		return
	}
	idle := input.down == {} && len(input.touches) == 0
	if a.gesture_touched || (idle && a.gui.time - a.gesture_seen > GESTURE_REST) {
		gesture_close(a)
	}
	a.gesture_touched = false
}

live_edit :: proc(a: ^App, c: ^ui.Ctx, changed: bool, tool: string, args: ..core.Arg) {
	if changed {
		request_with(a, true, true, tool, args)
	}
	if ui.committed(c) {
		a.gesture_touched = true
	}
}

node_ref :: proc(id: core.Node_Id) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '#')
	strings.write_uint(&b, uint(id))
	return strings.to_string(b)
}

do_undo :: proc(a: ^App) {
	gesture_close(a)
	if tools.undo(&a.session) {
		a.cam_check = true
	}
}

do_redo :: proc(a: ^App) {
	gesture_close(a)
	if tools.redo(&a.session) {
		a.cam_check = true
	}
}

select_node :: proc(a: ^App, id: core.Node_Id, toggle := false) {
	if id == core.NONE_NODE {
		if !toggle {
			tools.choose_only(&a.session)
		}
		return
	}
	if toggle {
		for s, i in a.session.selection {
			if s == id {
				ordered_remove(&a.session.selection, i)
				return
			}
		}
		append(&a.session.selection, id)
	} else {
		tools.choose_only(&a.session, id)
	}
	a.hide_inspect = false
}

open_sheet :: proc(a: ^App, s: Sheet) {
	a.sheet = s
	if s == .Settings {
		a.keys_read = false
	}
}

fly_view :: proc(a: ^App, v: Std_View) {
	goal := rig_target(&a.rig)
	goal.yaw = STD_VIEWS[v].yaw
	goal.pitch = STD_VIEWS[v].pitch
	bounds := part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
	rig_fly(&a.rig, camera_framed(goal, bounds, a.view_rect, a.free_rect))
}

fly_all :: proc(a: ^App) {
	bounds := part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
	rig_fly(&a.rig, camera_framed(rig_target(&a.rig), bounds, a.view_rect, a.free_rect))
}

fly_node :: proc(a: ^App, id: core.Node_Id) {
	at := part_of_node(a, id)
	if at < 0 {
		fly_all(a)
		return
	}
	bounds := part_bounds(a.session.scene, a.poses[:], a.shown[:], at)
	rig_fly(&a.rig, camera_framed(rig_target(&a.rig), bounds, a.view_rect, a.free_rect))
}

fly_selected :: proc(a: ^App) {
	if id := selected(a); id != core.NONE_NODE {
		fly_node(a, id)
	} else {
		fly_all(a)
	}
}

toggle_isolate :: proc(a: ^App) {
	if len(a.isolate) > 0 {
		clear(&a.isolate)
		return
	}
	for id in a.session.selection {
		if at := part_of_node(a, id); at >= 0 {
			append(&a.isolate, a.session.scene.parts[at].node)
		}
	}
}

set_shown :: proc(a: ^App, id: core.Node_Id, visible: bool) {
	request(a, "set_visibility", {"target", node_ref(id)}, {"visible", visible})
}

show_everything :: proc(a: ^App) {
	clear(&a.isolate)
	if a.session.scene == nil {
		return
	}
	last := core.NONE_NODE
	for p in a.session.scene.parts {
		if p.hidden && p.node != last {
			set_shown(a, p.node, true)
			last = p.node
		}
	}
}

any_hidden :: proc(a: ^App) -> bool {
	if len(a.isolate) > 0 {
		return true
	}
	if a.session.scene != nil {
		for p in a.session.scene.parts {
			if p.hidden {
				return true
			}
		}
	}
	return false
}

shortcuts :: proc(a: ^App, c: ^ui.Ctx) {
	typing := ui.wants_keyboard(c)
	editing := typing && !(c.focus == a.prompt_id && len(a.prompt.data) == 0)
	if ui.command_pressed(c, .K) {
		palette_open(a)
	}
	if ui.command_pressed(c, .S) {
		save_project(a)
	}
	if ui.command_pressed(c, .O) && a.host != nil && a.host.file_open != nil {
		a.host.file_open()
	}
	if ui.command_pressed(c, .N) {
		new_project(a)
	}
	if ui.command_pressed(c, .Num1) {
		a.mode = int(Mode.Model)
	}
	if ui.command_pressed(c, .Num2) {
		a.mode = int(Mode.Pcb)
	}
	if ui.command_pressed(c, .Num3) {
		a.mode = int(Mode.Ast)
	}
	if ui.command_pressed(c, .F) {
		fly_selected(a)
	}
	if ui.command_pressed(c, .P) {
		a.show_adjust = !a.show_adjust
	}
	if !editing {
		if ui.command_pressed(c, .Z) {
			do_undo(a)
		}
		if ui.command_pressed(c, .Z, true) || ui.command_pressed(c, .Y) {
			do_redo(a)
		}
		if ui.command_pressed(c, .G) {
			toggle_isolate(a)
		}
		if selected(a) != core.NONE_NODE && ui.key_pressed(c, .Delete) {
			request(a, "delete", {"target", node_ref(selected(a))})
		}
	}
	if !typing && c.focus == ui.NO_ID && a.sheet == .None {
		typed := len(c.input.text) > 0 && c.input.mods & {.Ctrl, .Super, .Alt} == {}
		if typed {
			ui.text_insert(&a.prompt, c.input.text)
			c.input.text = ""
			a.focus_prompt = true
			if ui.key_pressed(c, .Enter) {
				submit_prompt(a)
			}
		}
	}
	if .Escape in c.keys && a.sheet == .None && !a.context_open && !typing && !palette_on(a) {
		c.keys -= {.Escape}
		escape(a)
	}
}

escape :: proc(a: ^App) {
	phase, _ := brain.status(&a.mind)
	switch {
	case a.ruler.on:
		a.ruler = {}
	case a.thread.running && phase != .Need_Choice:
		brain.cancel(&a.mind)
	case a.thread.open:
		a.thread.open = false
	case a.section.on:
		a.section.on = false
	case len(a.isolate) > 0:
		clear(&a.isolate)
	case:
		tools.choose_only(&a.session)
	}
}
