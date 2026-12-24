package app

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "z:core"
import "z:gfx"
import "z:ui"

build_items :: proc(a: ^App) {
	clear(&a.items)
	scene := a.session.scene
	if scene == nil {
		return
	}
	for w in a.meshes.wants {
		if !a.shown[w.part] {
			continue
		}
		id := mesh_shown(&a.meshes, w)
		if id == 0 {
			continue
		}
		p := &scene.parts[w.part]
		item := core.Draw_Item {
			mesh    = id,
			xform   = a.poses[w.part],
			opacity = 1,
			bounds  = p.tape.bounds,
		}
		for s in a.session.selection {
			at := part_of_node(a, s)
			if at != w.part {
				continue
			}
			item.outline = 1
			if s == p.node || a.session.doc.nodes[s].kind == .Joint {
				item.glow = 1
			} else {
				item.highlight = u32(s)
			}
		}
		if item.outline == 0 && a.hover != core.NONE_NODE && a.hover_part == w.part {
			item.outline = 0.45
		}
		item.wire_box = a.boxes || (item.outline == 1 && a.ruler.on)
		append(&a.items, item)
	}
}

viewport_3d :: proc(a: ^App, c: ^ui.Ctx) {
	view := core.Viewport {
		id         = MAIN_VIEW,
		camera     = a.rig.camera,
		grid       = !a.no_grid,
		shadows    = true,
		exposure   = 1,
		section    = section_plane(a.section),
		section_on = a.section.on,
	}
	v := ui.viewport(c, "model", view, {w = ui.FILL, h = ui.FILL, flags = {.Snap, .No_Enter, .No_Exit}})
	a.view_rect = {0, 0, c.size.x, c.size.y}
	rig_gesture(&a.rig, a.view_rect, v, c.dt)
	rig_step(&a.rig, a.view_rect, c.dt, c.reduced_motion)
	view_input(a, c, v)
	view_overlay(a, c)
}

view_input :: proc(a: ^App, c: ^ui.Ctx, v: ui.View) {
	scene := a.session.scene
	if !v.hovered || v.gesture || c.input.is_touch {
		if !v.held {
			a.hover = core.NONE_NODE
			a.hover_part = -1
		}
	} else if v.mouse != a.hover_at || rig_moving(&a.rig) || a.hover_part < 0 {
		a.hover_at = v.mouse
		p := pick_point(scene, a.poses[:], a.shown[:], a.section, a.rig.camera, a.view_rect, v.mouse)
		a.hover = scene.parts[p.part].node if p.hit else core.NONE_NODE
		a.hover_part = p.part
		if p.hit || a.ruler.on {
			c.cursor = .Hand
		}
	}
	if v.context_menu {
		p := pick_point(scene, a.poses[:], a.shown[:], a.section, a.rig.camera, a.view_rect, v.mouse)
		a.context_node = core.NONE_NODE
		if p.hit {
			a.context_node = scene.parts[p.part].node
			select_node(a, a.context_node)
		}
		a.context_at = v.mouse
		a.context_open = true
		return
	}
	if v.double_clicked && !a.ruler.on {
		p := pick_point(scene, a.poses[:], a.shown[:], a.section, a.rig.camera, a.view_rect, v.mouse)
		if p.hit {
			fly_node(a, scene.parts[p.part].node)
		} else {
			fly_all(a)
		}
		return
	}
	if !v.clicked {
		return
	}
	p := pick_point(scene, a.poses[:], a.shown[:], a.section, a.rig.camera, a.view_rect, v.mouse)
	if a.ruler.on {
		if p.hit {
			if a.ruler.count == 2 {
				a.ruler.count = 0
			}
			a.ruler.points[a.ruler.count] = p.at
			a.ruler.count += 1
		}
		return
	}
	click_node(a, p, c.input.mods & {.Ctrl, .Super, .Shift} != {})
}

click_node :: proc(a: ^App, p: Pick, toggle: bool) {
	if !p.hit {
		if !toggle {
			select_node(a, core.NONE_NODE)
			a.thread.open = false
		}
		return
	}
	part := &a.session.scene.parts[p.part]
	target := part.node
	now := selected(a)
	drilled := now != core.NONE_NODE && part_of_node(a, now) == p.part
	if !toggle && drilled && len(a.session.selection) == 1 && p.node != part.node && p.node != now && part.kind == .Printed {
		target = p.node
	}
	if !node_alive(a, target) || target == core.ROOT {
		target = p.node if node_alive(a, p.node) else core.NONE_NODE
	}
	select_node(a, target, toggle)
}

view_overlay :: proc(a: ^App, c: ^ui.Ctx) {
	if !a.ruler.on && !a.boxes {
		return
	}
	if ui.stack(c, {w = ui.FILL, h = ui.FILL, flags = {.Snap, .No_Enter, .No_Exit}, at = ui.at_window({0, 0})}, "overlay") {
		from := core.Vec2{c.safe.x, c.safe.y}
		if a.boxes && a.session.scene != nil {
			at := part_of_node(a, selected(a))
			for p, i in a.session.scene.parts {
				if p.kind != .Component && i < len(a.shown) && a.shown[i] && (at < 0 || at == i) {
					size_tag(a, c, i, from)
				}
			}
		}
		if a.ruler.on {
			ruler_overlay(a, c, from)
		}
	}
}

snap_point :: proc(c: ^ui.Ctx, p: core.Vec2) -> core.Vec2 {
	s := max(c.input.scale, 1)
	return {math.round(p.x * s) / s, math.round(p.y * s) / s}
}

tag :: proc(c: ^ui.Ctx, at: core.Vec2, text: string, strong := false) {
	style := ui.text_style(c, .Small)
	style.tabular = true
	wide := math.ceil(ui.measure(c, text, style)) + 14
	r := core.Vec4{0, 0, wide, 22}
	corner := snap_point(c, at - {wide * 0.5, 11})
	r.x, r.y = corner.x, corner.y
	ui.draw_rect(c, r, {0.0039, 0.0039, 0.0039, 0.86}, 2)
	ui.draw_outline(c, r, c.theme.accent if strong else c.theme.line, 1, 2)
	ui.draw_text_in(c, text, r, style, c.theme.text, 0.5)
}

size_tag :: proc(a: ^App, c: ^ui.Ctx, part: int, from: core.Vec2) {
	b := a.session.scene.parts[part].tape.bounds
	if core.aabb_empty(b) {
		return
	}
	top := core.Vec3{(b.min.x + b.max.x) * 0.5, (b.min.y + b.max.y) * 0.5, b.max.z}
	m := a.poses[part]
	at, visible := gfx.camera_project(a.rig.camera, a.view_rect, (m * core.Vec4{top.x, top.y, top.z, 1}).xyz)
	if !visible {
		return
	}
	d := b.max - b.min
	tag(c, at - from - {0, 18}, fmt.tprintf("%s \u00d7 %s \u00d7 %s mm", length_text(d.x), length_text(d.y), length_text(d.z)))
}

length_text :: proc(v: f32) -> string {
	places := 1 if abs(v) >= 100 else 2
	scale := math.pow(10, f64(places))
	return number_short(math.round(f64(v) * scale) / scale)
}

ruler_overlay :: proc(a: ^App, c: ^ui.Ctx, from: core.Vec2) {
	spots: [2]core.Vec2
	for i in 0 ..< a.ruler.count {
		at, visible := gfx.camera_project(a.rig.camera, a.view_rect, a.ruler.points[i])
		if !visible {
			return
		}
		spots[i] = at - from
	}
	if a.ruler.count == 2 {
		ui.draw_line(c, spots[0], spots[1], {0, 0, 0, 0.7}, 4)
		ui.draw_line(c, spots[0], spots[1], c.theme.accent, 1.5)
	}
	for i in 0 ..< a.ruler.count {
		ui.draw_disc(c, spots[i], 5, c.theme.on_accent)
		ui.draw_disc(c, spots[i], 3.5, c.theme.accent)
	}
	if a.ruler.count == 2 {
		tag(c, (spots[0] + spots[1]) * 0.5, fmt.tprintf("%s mm", length_text(linalg.length(a.ruler.points[1] - a.ruler.points[0]))), true)
	}
}

GIZMO :: f32(76)

axis_gizmo :: proc(a: ^App, c: ^ui.Ctx) {
	st := ui.Style {
		w     = ui.px(GIZMO),
		h     = ui.px(GIZMO),
		at    = ui.at_window({0, 1}, {14, -14}),
		flags = {.Snap},
	}
	g := ui.canvas_begin(c, "gizmo", st)
	defer ui.canvas_end(c)
	_, right, up := gfx.camera_basis(a.rig.camera)
	back := linalg.cross(right, up)
	Spoke :: struct {
		at:    core.Vec2,
		depth: f32,
		axis:  int,
		neg:   bool,
	}
	spokes: [6]Spoke
	centre := core.Vec2(GIZMO * 0.5)
	for i in 0 ..< 6 {
		axis: core.Vec3
		axis[i % 3] = 1 if i < 3 else -1
		spokes[i] = {centre + {linalg.dot(axis, right), -linalg.dot(axis, up)} * 26, linalg.dot(axis, back), i % 3, i >= 3}
	}
	for i in 1 ..< 6 {
		for k := i; k > 0 && spokes[k].depth < spokes[k - 1].depth; k -= 1 {
			spokes[k], spokes[k - 1] = spokes[k - 1], spokes[k]
		}
	}
	names := [3]string{"X", "Y", "Z"}
	corner := ui.last_rect(c)
	local := g.mouse - {corner.x, corner.y}
	near := -1
	if g.hovered {
		best := f32(14)
		for s, i in spokes {
			if d := linalg.length(s.at - local); d < best {
				best, near = d, i
			}
		}
	}
	for s, i in spokes {
		lift := 0.45 + 0.55 * clamp(s.depth * 0.5 + 0.5, 0, 1)
		col := ui.with_alpha(c.theme.text, lift)
		if i == near {
			col = c.theme.accent
		}
		if s.neg {
			ui.draw_ring(c, s.at, 3.5, ui.with_alpha(col, lift * 0.6), 1)
			continue
		}
		ui.draw_line(c, centre, s.at + linalg.normalize0(centre - s.at) * 8, ui.with_alpha(col, lift * 0.8), 1.5)
		style := ui.text_style(c, .Small)
		ui.draw_text_in(c, names[s.axis], {s.at.x - 8, s.at.y - 8, 16, 16}, style, col, 0.5)
	}
	if g.clicked && near >= 0 {
		views := [6]Std_View{.Right, .Back, .Top, .Left, .Front, .Bottom}
		fly_view(a, views[spokes[near].axis + (3 if spokes[near].neg else 0)])
	}
}

context_menu :: proc(a: ^App, c: ^ui.Ctx) {
	st := ui.Style{w = ui.px(220), bg = DEEP_GLASS, at = {to = .Window, offset = a.context_at - {c.safe.x, c.safe.y}}}
	st.at.offset.x = min(st.at.offset.x, c.size.x - 236)
	st.at.offset.y = min(st.at.offset.y, c.size.y - 300)
	if ui.popover(c, "context", &a.context_open, st = st) {
		id := a.context_node
		if id != core.NONE_NODE {
			if ui.menu_item(c, "Frame", .Target, "Ctrl F") {
				fly_node(a, id)
				a.context_open = false
			}
			if ui.menu_item(c, "Show everything" if len(a.isolate) > 0 else "Isolate", .Eye, "Ctrl G") {
				toggle_isolate(a)
				a.context_open = false
			}
			if ui.menu_item(c, "Hide", .Eye_Off) {
				set_shown(a, id, false)
				a.context_open = false
			}
			if ui.menu_item(c, "Duplicate", .Copy) {
				request(a, "duplicate", {"target", node_ref(id)})
				a.context_open = false
			}
			ui.separator(c)
			if ui.menu_item(c, "Delete", .Trash, "Del") {
				request(a, "delete", {"target", node_ref(id)})
				a.context_open = false
			}
			return
		}
		if ui.menu_item(c, "Frame everything", .Target) {
			fly_all(a)
			a.context_open = false
		}
		if ui.menu_item(c, "Show everything", .Eye, disabled = !any_hidden(a)) {
			show_everything(a)
			a.context_open = false
		}
	}
}
