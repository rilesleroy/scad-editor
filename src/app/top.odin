package app

import "core:fmt"
import "core:strings"
import "z:core"
import "z:gfx"
import "z:ui"
import "z:views"

EDGE :: f32(14)
PANEL_WIDE :: f32(312)
DEEP_GLASS :: core.Color{0.012, 0.013, 0.014, 0.78}

EXPORTS := [?]struct {
	format: string,
	title:  string,
	icon:   ui.Icon,
	board:  bool,
} {
	{"3mf", "3MF for printing", .Cube, false},
	{"stl", "STL mesh", .Cube, false},
	{"urdf", "URDF robot", .Joint, false},
	{"gerber", "Gerber layers", .Board, true},
	{"drill", "Drill file", .Board, true},
	{"bom", "Parts list", .Chip, false},
	{"source", "ZCAD source", .Tree, false},
}

build :: proc(a: ^App, c: ^ui.Ctx) {
	c.callbacks.keyboard_rect = nil
	c.toast_top = EDGE + c.metrics.control + 24
	if a.mode != a.seen_mode {
		a.seen_mode = a.mode
		if a.mode != int(Mode.Model) && !a.thread.running {
			a.thread.open = false
		}
	}
	mode := Mode(a.mode)
	if mode == .Model {
		viewport_3d(a, c)
	} else {
		sub_view(a, c, mode)
	}
	top_bar(a, c)
	if mode == .Model {
		tool_strip(a, c)
		if !a.compact {
			axis_gizmo(a, c)
			side_panel(a, c)
		}
		if a.section.on {
			section_bar(a, c)
		} else if a.ruler.on {
			ruler_bar(a, c)
		}
		context_menu(a, c)
	}
	if a.compact {
		if a.sheet != .None {
			phone_sheet(a, c)
		} else {
			command_bar(a, c)
		}
	} else {
		command_bar(a, c)
		if a.sheet == .Settings {
			open := true
			if ui.modal(c, "settings", &open, "Settings", 460) {
				if ui.scroll(c, "settings_scroll", {w = ui.FILL, h = ui.fit(0, max(c.size.y - 150, 120)), pad = {0, 0, 10 if c.size.y < 800 else 0, 0}, gap = 12}) {
					settings_body(a, c)
				}
				if ui.row(c, {w = ui.FILL, justify = .End, pad = {0, 6, 0, 0}}, "foot") {
					if ui.button(c, "Done", .Primary) {
						open = false
					}
				}
			}
			if !open {
				a.sheet = .None
			}
		}
	}
	measure_free(a, c)
	if lifted := a.compact && (a.sheet == .Adjust || a.sheet == .Inspect); lifted != a.lifted {
		a.lifted = lifted
		a.cam_check = true
	}
}

measure_free :: proc(a: ^App, c: ^ui.Ctx) {
	left, right := EDGE + c.safe.x, EDGE + c.safe.z
	top := c.safe.y + c.metrics.control + 40
	bottom := c.safe.w + c.metrics.control + 60
	if !a.compact {
		left += c.metrics.control + 24
		right += c.metrics.control + 24
		if panel_open(a) {
			right += PANEL_WIDE - c.metrics.control
		}
	}
	if len(a.thread.lines) == 0 {
		bottom += 24
	}
	if a.thread.open && a.bar_rect.w > 100 {
		bottom = clamp(c.size.y - a.bar_rect.y + EDGE, bottom, c.size.y * 0.5)
	}
	if a.compact && a.sheet != .None {
		bottom = c.size.y * 0.52
	}
	a.free_rect = {left, top, max(c.size.x - left - right, 60), max(c.size.y - top - bottom, 60)}
}

view_env :: proc(a: ^App) -> views.Env {
	return {
		mesh_of = proc(hash: u64) -> u64 {
			a := the_app
			if a == nil {
				return 0
			}
			for w in a.meshes.wants {
				if w.hash == hash {
					return mesh_shown(&a.meshes, w)
				}
			}
			return hash if hash in a.meshes.entries else 0
		},
		put_mesh = proc(id: u64, m: ^core.Mesh) {
			if the_app != nil && the_app.renderer != nil {
				gfx.mesh_put(the_app.renderer, id, m)
			}
		},
		time = f32(a.gui.time),
		touch = a.gui.input.is_touch,
	}
}

sub_view :: proc(a: ^App, c: ^ui.Ctx, mode: Mode) {
	head := c.safe.y + c.metrics.control + 12 + EDGE * 2
	foot := c.safe.w + c.metrics.control + 24 + EDGE * 2
	if a.thread.open && len(a.thread.lines) > 0 && a.bar_rect.w > 100 {
		foot = clamp(c.size.y - a.bar_rect.y + EDGE, foot, c.size.y * 0.7)
	}
	rect := core.Vec4{c.safe.x, head, c.size.x - c.safe.x - c.safe.z, max(c.size.y - head - foot, 40)}
	act: views.Action
	#partial switch mode {
	case .Pcb:
		act = views.pcb(c, &a.panes, &a.session, view_env(a), rect)
	case .Ast:
		act = views.ast(c, &a.panes, &a.session, view_env(a), rect)
	}
	if act.tool != "" {
		request_with(a, true, false, act.tool, act.args)
	}
	if act.select != core.NONE_NODE {
		select_node(a, act.select, act.toggle)
	}
	a.hover = act.hover
	a.hover_part = part_of_node(a, act.hover) if act.hover != core.NONE_NODE else -1
	a.meshes.net = act.highlight_net if mode == .Pcb else -1
	if act.focus_3d != core.NONE_NODE {
		a.mode = int(Mode.Model)
		select_node(a, act.focus_3d)
		fly_node(a, act.focus_3d)
	}
}

top_bar :: proc(a: ^App, c: ^ui.Ctx) {
	if a.compact {
		if ui.capsule(c, {at = ui.at_window({0, 0}, {10, 8})}, "lead") {
			if ui.icon_button(c, "menu", .Menu, on = a.sheet == .Menu, tip = "Menu") {
				open_sheet(a, .None if a.sheet == .Menu else .Menu)
			}
		}
	} else {
		if ui.capsule(c, {pad = {16, 6, 8, 6}, gap = 8, at = ui.at_window({0, 0}, {EDGE, EDGE})}, "lead") {
			ui.label(c, "ZCAD", .Strong)
			ui.label(c, "/", .Muted)
			name_box(a, c)
			if unsaved(a) && touched(a) {
				ui.icon_label(c, .Warning, c.theme.alert, 14)
				ui.label(c, "Not saved", .Small, c.theme.alert)
			}
		}
	}
	if ui.capsule(c, {at = ui.at_window({0.5, 0}, {-22 if a.compact else 0, 8 if a.compact else EDGE})}, "modes") {
		if ui.tabs(c, "mode", &a.mode, {"3D", "PCB", "AST"}, {}, {} if a.compact else {.Cube, .Board, .Tree}) {
			a.meshes.net = -1
		}
	}
	if ui.capsule(c, {at = ui.at_window({1, 0}, {-10 if a.compact else -EDGE, 8 if a.compact else EDGE})}, "trail") {
		if ui.icon_button(c, "undo", .Undo, tip = "Undo", disabled = undo_depth(a) == 0) {
			do_undo(a)
		}
		if ui.icon_button(c, "redo", .Redo, tip = "Redo", disabled = redo_depth(a) == 0) {
			do_redo(a)
		}
		if !a.compact {
			ui.icon_button(c, "export", .Export, on = a.sheet == .Export, tip = "Export")
			if ui.last(c).clicked {
				a.sheet = .None if a.sheet == .Export else .Export
			}
			export_id := c.last_id
			ui.icon_button(c, "files", .Folder, on = a.sheet == .Menu || a.sheet == .Examples, tip = "Project")
			if ui.last(c).clicked {
				a.sheet = .None if a.sheet == .Menu || a.sheet == .Examples else .Menu
			}
			files_id := c.last_id
			if ui.icon_button(c, "settings", .Settings, on = a.sheet == .Settings, tip = "Settings") {
				open_sheet(a, .Settings)
			}
			below := ui.at_window({1, 0}, {-EDGE, EDGE + c.metrics.control + 26})
			menu_popover(a, c, .Export, export_id, "exports", 240, below, export_body)
			menu_popover(a, c, .Menu, files_id, "files_menu", 280, below, menu_body)
		}
	}
}

menu_popover :: proc(a: ^App, c: ^ui.Ctx, sheet: Sheet, anchor: ui.Id, key: string, wide: f32, at: ui.Attach, body: proc(a: ^App, c: ^ui.Ctx)) {
	open := a.sheet == sheet
	if ui.popover(c, key, &open, anchor, {w = ui.px(wide), bg = DEEP_GLASS, at = at}) {
		body(a, c)
	}
	if !open && a.sheet == sheet {
		a.sheet = .None
	}
}

name_box :: proc(a: ^App, c: ^ui.Ctx) {
	if a.naming {
		r := ui.text_field(c, "name_edit", &a.name_edit, "Project name", ui.px(180))
		if a.focus_prompt {
			a.focus_prompt = false
			ui.focus_last(c)
			ui.text_select_all(&a.name_edit)
			return
		}
		if r.submitted || r.cancelled || !r.focused {
			if !r.cancelled {
				set_name(a, ui.text_string(&a.name_edit))
			}
			a.naming = false
		}
		return
	}
	shown := a.name
	if len(shown) > 28 {
		shown = strings.concatenate({strings.cut(shown, 0, 27), "\u2026"}, context.temp_allocator)
	}
	if ui.button(c, strings.concatenate({shown, "##name"}, context.temp_allocator), .Ghost) {
		ui.text_set(&a.name_edit, a.name)
		a.naming = true
		a.focus_prompt = true
	}
}

export_body :: proc(a: ^App, c: ^ui.Ctx) {
	boards := a.session.scene != nil && len(a.session.scene.boards) > 0
	robot := a.session.scene != nil && len(a.session.scene.joints) > 0
	empty := a.session.scene == nil || len(a.session.scene.parts) == 0
	for x in EXPORTS {
		off := empty || (x.board && !boards) || (x.format == "urdf" && !robot)
		if ui.menu_item(c, x.title, x.icon, disabled = off) {
			request_with(a, false, false, "export", {{"format", x.format}, {"name", file_name_for(a.name, "")}})
			a.sheet = .None
		}
	}
}

menu_body :: proc(a: ^App, c: ^ui.Ctx) {
	ui.toast_dismiss(c, a.previous.toast)
	if ui.menu_item(c, "New project", .Plus, "" if a.compact else "Ctrl N") {
		new_project(a)
		a.sheet = .None
	}
	if ui.menu_item(c, "Open\u2026", .Folder, "" if a.compact else "Ctrl O") {
		if a.host != nil && a.host.file_open != nil {
			a.host.file_open()
		}
		a.sheet = .None
	}
	if ui.menu_item(c, "Save project", .Check, "" if a.compact else "Ctrl S") {
		save_project(a)
		a.sheet = .None
	}
	if a.compact {
		if ui.menu_item(c, "Export\u2026", .Export) {
			a.sheet = .Export
		}
		if ui.menu_item(c, "Settings", .Settings) {
			open_sheet(a, .Settings)
		}
	}
	previous_menu(a, c)
	if ui.column(c, {w = ui.FILL, pad = {10, 10, 10, 4}}, "examples_head") {
		ui.label(c, "Examples", .Label)
	}
	for x, i in EXAMPLES {
		if ui.scope(c, i) {
			if ui.menu_item(c, x.name, selected = x.name == a.name) {
				open_source(a, x.name, x.source)
				a.sheet = .None
				a.mode = int(Mode.Pcb) if x.name == "Blinky board" && a.mode == int(Mode.Pcb) else int(Mode.Model)
			}
			ui.tooltip(c, x.about)
		}
	}
}

panel_open :: proc(a: ^App) -> bool {
	return a.show_adjust || (selected(a) != core.NONE_NODE && !a.hide_inspect)
}

side_panel :: proc(a: ^App, c: ^ui.Ctx) {
	top := EDGE * 2 + c.metrics.control + 12
	room := c.size.y - c.safe.y - c.safe.w - top - EDGE
	chosen := selected(a) != core.NONE_NODE && !a.hide_inspect
	if !panel_open(a) {
		return
	}
	st := ui.Style {
		w  = ui.px(PANEL_WIDE),
		h  = ui.fit(0, room),
		at = ui.at_window({1, 0}, {-EDGE, top}),
	}
	if ui.panel(c, st, "side") {
		if ui.scroll(c, "side_scroll", {w = ui.FILL, h = ui.fit(0, room - 2), pad = {14, 8, 14, 14}, gap = 14}) {
			number := 1
			if chosen {
				inspector(a, c, number)
				number += 1
			}
			if a.show_adjust {
				adjust_body(a, c, number, true)
			}
		}
	}
}

adjust_body :: proc(a: ^App, c: ^ui.Ctx, number: int, close: bool) {
	number := number
	params, joints := numeric_params(a), moving_joints(a)
	if params > 0 || joints == 0 {
		if ui.column(c, {w = ui.FILL, gap = 6}, "params") {
			adjust_head(a, c, number, "Parameters", close)
			if params == 0 {
				ui.paragraph(c, "Nothing to adjust yet. Ask for a parameter, for example \u201cadd a wall parameter of 2 mm\u201d.", .Small, c.theme.muted, w = ui.FILL)
			}
			param_rows(a, c)
		}
		number += 1
	}
	if joints > 0 {
		if ui.column(c, {w = ui.FILL, gap = 6}, "joints") {
			adjust_head(a, c, number, "Joints", close && params == 0)
			joint_rows(a, c)
		}
	}
}

adjust_head :: proc(a: ^App, c: ^ui.Ctx, number: int, title: string, close: bool) {
	if ui.row(c, {w = ui.FILL, align = .Center, gap = 2}, "head") {
		if ui.column(c, {w = ui.FILL}) {
			ui.heading(c, number, title)
		}
		if close {
			if ui.icon_button(c, "close", .Close, tip = "Close") {
				a.show_adjust = false
			}
		}
	}
}

tool_strip :: proc(a: ^App, c: ^ui.Ctx) {
	if a.compact && a.sheet != .None {
		return
	}
	at := ui.at_window({1, 0}, {-10, c.metrics.control + 34}) if a.compact else ui.at_left(EDGE)
	if ui.glass(c, {pad = ui.all(6), gap = 4, radius = (c.metrics.control + 12) * 0.5, at = at}, key = "strip") {
		if ui.icon_button(c, "frame", .Target, tip = "Frame, Ctrl F") {
			fly_selected(a)
		}
		ui.icon_button(c, "views", .Cube, on = a.sheet == .Views, tip = "Views")
		if ui.last(c).clicked {
			a.sheet = .None if a.sheet == .Views else .Views
		}
		views_id := c.last_id
		if ui.icon_button(c, "adjust", .Joint, on = a.show_adjust || a.sheet == .Adjust, tip = "Parameters and joints, Ctrl P") {
			if a.compact {
				a.sheet = .Adjust
			} else {
				a.show_adjust = !a.show_adjust
			}
		}
		if ui.icon_button(c, "section", .Section, on = a.section.on, tip = "Section") {
			section_toggle(a)
		}
		if ui.icon_button(c, "ruler", .Ruler, on = a.ruler.on, tip = "Measure") {
			a.ruler = {on = !a.ruler.on}
			a.section.on = false
		}
		if any_hidden(a) {
			if ui.icon_button(c, "show", .Eye, .Primary, tip = "Show everything") {
				show_everything(a)
			}
		}
		if !a.compact {
			menu_popover(a, c, .Views, views_id, "views_menu", 220, ui.at_window({0, 0.5}, {EDGE + c.metrics.control + 26, 0}), views_body)
		}
	}
}

views_body :: proc(a: ^App, c: ^ui.Ctx) {
	if ui.column(c, {w = ui.FILL, gap = 4, pad = ui.all(4)}, "views") {
		for pair in ([4][2]Std_View{{.Home, .Top}, {.Front, .Back}, {.Left, .Right}, {.Bottom, .Bottom}}) {
			if ui.scope(c, int(pair[0])) {
				if ui.row(c, {w = ui.FILL, gap = 4}) {
					for v, i in pair {
						if i == 1 && pair[0] == pair[1] {
							break
						}
						if ui.button(c, STD_VIEWS[v].name, .Flat, w = ui.FILL) {
							fly_view(a, v)
							if a.compact {
								a.sheet = .None
							}
						}
					}
				}
			}
		}
		ortho := a.rig.camera.ortho
		if ui.toggle(c, "Orthographic", &ortho) {
			set_ortho(a, ortho)
		}
		if ui.toggle(c, "Dimensions", &a.boxes) {
			settings_store(a)
		}
		grid := !a.no_grid
		if ui.toggle(c, "Grid", &grid) {
			a.no_grid = !grid
		}
	}
}

set_ortho :: proc(a: ^App, on: bool) {
	a.rig.camera.ortho = on
	a.rig.goal.ortho = on
	a.rig.from.ortho = on
}

section_toggle :: proc(a: ^App) {
	a.section.on = !a.section.on
	a.ruler = {}
	if a.section.on {
		section_centre(a)
	}
}

section_range :: proc(a: ^App) -> (lo, hi: f32) {
	b := part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
	if core.aabb_empty(b) {
		return -10, 10
	}
	return b.min[a.section.axis], b.max[a.section.axis]
}

section_centre :: proc(a: ^App) {
	lo, hi := section_range(a)
	a.section.at = (lo + hi) * 0.5
	back := a.rig.camera
	facing := [3]f32{1, 1, 1}
	facing.x = 1 if abs(wrap_angle(back.yaw)) < 1.5708 else -1
	facing.y = 1 if wrap_angle(back.yaw) > 0 else -1
	facing.z = 1 if back.pitch >= 0 else -1
	a.section.flip = facing[a.section.axis] < 0
}

section_bar :: proc(a: ^App, c: ^ui.Ctx) {
	wide := min(c.size.x - 28, 460)
	top := c.metrics.control + 12 + EDGE * 2
	at := ui.at_window({0.5, 0}, {0, top})
	if a.compact {
		wide = c.size.x - 20
		at = ui.at_bottom(c.metrics.control + 12 + 24)
		if a.sheet != .None {
			return
		}
	}
	if ui.glass(c, {w = ui.px(wide), pad = {8, 6, 8, 6}, gap = 10, align = .Center, radius = 26, at = at}, .Row, key = "section_bar") {
		if ui.tabs(c, "axis", &a.section.axis, {"X", "Y", "Z"}) {
			section_centre(a)
		}
		lo, hi := section_range(a)
		if hi > lo {
			a.section.at = clamp(a.section.at, lo, hi)
			ui.slider(c, "Cut", &a.section.at, lo, hi, 0.1, "mm")
		}
		if ui.icon_button(c, "flip", .Undo, tip = "Cut the other side") {
			a.section.flip = !a.section.flip
		}
		if ui.icon_button(c, "done", .Close, tip = "Done") {
			a.section.on = false
		}
	}
}

ruler_bar :: proc(a: ^App, c: ^ui.Ctx) {
	at := ui.at_window({0.5, 0}, {0, c.metrics.control + 12 + EDGE * 2})
	if a.compact {
		at = ui.at_bottom(c.metrics.control + 12 + 24)
		if a.sheet != .None {
			return
		}
	}
	if ui.capsule(c, {pad = {16, 6, 6, 6}, gap = 10, at = at}, "ruler_bar") {
		switch a.ruler.count {
		case 0:
			ui.label(c, "Pick the first point", .Body)
		case 1:
			ui.label(c, "Pick the second point", .Body)
		case:
			d := a.ruler.points[1] - a.ruler.points[0]
			ui.label(c, fmt.tprintf("X %s   Y %s   Z %s", length_text(abs(d.x)), length_text(abs(d.y)), length_text(abs(d.z))), .Body, tabular = true)
		}
		if ui.icon_button(c, "done", .Close, tip = "Done") {
			a.ruler = {}
		}
	}
}

phone_sheet :: proc(a: ^App, c: ^ui.Ctx) {
	room := c.size.y * 0.5
	if a.sheet == .Settings || a.sheet == .Menu {
		room = c.size.y - c.safe.y - c.safe.w - 90
	}
	if ui.panel(c, {w = ui.px(c.size.x - c.safe.x - c.safe.z), h = ui.fit(0, room), at = ui.at_bottom(0)}, "sheet") {
		titles := [Sheet]string {
			.None     = "",
			.Menu     = "Project",
			.Export   = "Export",
			.Examples = "Examples",
			.Settings = "Settings",
			.Adjust   = "Adjust",
			.Inspect  = "Selection",
			.Views    = "View",
		}
		if ui.row(c, {w = ui.FILL, pad = {16, 4, 6, 4}, align = .Center}, "sheet_head") {
			title := titles[a.sheet]
			if id := selected(a); a.sheet == .Inspect && node_alive(a, id) {
				title = node_caption(a, id)
			}
			ui.label(c, title, .Strong, w = ui.FILL)
			if ui.icon_button(c, "sheet_close", .Close) {
				a.sheet = .None
			}
		}
		if ui.scroll(c, "sheet_scroll", {w = ui.FILL, h = ui.fit(0, room - c.metrics.control - 8), pad = {16, 0, 16, 16 + c.safe.w}, gap = 8}) {
			switch a.sheet {
			case .None:
			case .Menu, .Examples:
				if ui.row(c, {w = ui.FILL, gap = 8, align = .Center}, "name_row") {
					if !a.naming {
						ui.text_set(&a.name_edit, a.name)
					}
					r := ui.text_field(c, "phone_name", &a.name_edit, "Project name")
					if a.naming && (r.submitted || !r.focused) {
						set_name(a, ui.text_string(&a.name_edit))
					}
					a.naming = r.focused
					if unsaved(a) && touched(a) {
						ui.label(c, "Not saved", .Small, c.theme.alert)
					}
				}
				menu_body(a, c)
			case .Export:
				export_body(a, c)
			case .Settings:
				settings_body(a, c)
			case .Adjust:
				adjust_body(a, c, 1, false)
			case .Inspect:
				if selected(a) == core.NONE_NODE {
					a.sheet = .None
				} else {
					inspector(a, c, 1)
				}
			case .Views:
				views_body(a, c)
			}
		}
	}
	if ui.key_pressed(c, .Escape) {
		a.sheet = .None
	}
}
