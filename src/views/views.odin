package views

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "z:core"
import "z:gfx"
import "z:ui"

Action :: struct {
	select:        core.Node_Id,
	toggle:        bool,
	hover:         core.Node_Id,
	tool:          string,
	args:          []core.Arg,
	focus_3d:      core.Node_Id,
	highlight_net: int,
}

Env :: struct {
	mesh_of:  proc(hash: u64) -> u64,
	put_mesh: proc(id: u64, m: ^core.Mesh),
	time:     f32,
	touch:    bool,
}

NO_ACTION :: Action {
	highlight_net = -1,
}

Tab :: enum int {
	Graph,
	Outline,
	Exploded,
}

VIEW_GRAPH :: core.View_Id(0x4752)
VIEW_BURST :: core.View_Id(0x4558)
VIEW_BOARD :: core.View_Id(0x5043)
VIEW_DETAIL :: core.View_Id(0x4445)

State :: struct {
	allocator: runtime.Allocator,
	tab:       int,
	last_tab:  int,
	inset:     core.Vec4,
	started:   bool,
	tree:      Tree,
	shots:     Shots,
	graph:     Graph,
	outline:   Outline,
	burst:     Burst,
	pcb:       Pcb,
	seen_pick: core.Node_Id,
	unfolded:  u32,
	arg_list:  [4]core.Arg,
	arg_nums:  [4]f64,
	arg_text:  [4][64]u8,
}

init :: proc(v: ^State) {
	v^ = {}
	v.allocator = context.allocator
	v.started = true
	v.last_tab = -1
	tree_init(&v.tree)
	shots_init(&v.shots)
	graph_init(&v.graph)
	burst_init(&v.burst)
	pcb_init(&v.pcb)
	v.outline.dragging = core.NONE_NODE
}

free :: proc(v: ^State) {
	if !v.started {
		return
	}
	context.allocator = v.allocator
	tree_free(&v.tree)
	shots_free(&v.shots)
	graph_free(&v.graph)
	outline_free(&v.outline)
	burst_free(&v.burst)
	pcb_free(&v.pcb)
	v^ = {}
}

@(private)
place_at :: proc(c: ^ui.Ctx, rect: core.Vec4) -> ui.Style {
	from := c.boxes[ui.current(c)].state.abs
	return {
		w = ui.px(rect.z),
		h = ui.px(rect.w),
		flags = {.Clip, .Snap, .Snap_Children},
		at = {to = .Parent, offset = {rect.x - from.x, rect.y - from.y}},
	}
}

@(private)
is_narrow :: #force_inline proc(rect: core.Vec4) -> bool {
	return rect.z < 720
}

ast :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, rect: core.Vec4) -> (act: Action) {
	act = NO_ACTION
	context.allocator = v.allocator
	if rect.z < 2 || rect.w < 2 {
		return
	}
	tree_sync(&v.tree, s)
	if v.tree.fresh && v.unfolded != v.tree.version {
		v.unfolded = v.tree.version
		unfold_budget(&v.tree, 34 if is_narrow(rect) else 64)
	}
	shots_begin(v, s, env)
	picked := s.selection[len(s.selection) - 1] if len(s.selection) > 0 else core.NONE_NODE
	changed := picked != v.seen_pick || v.tab != v.last_tab
	fresh_tab := v.tab != v.last_tab
	v.last_tab = v.tab
	v.seen_pick = picked
	if ui.column(c, place_at(c, rect), "ast") {
		ast_bar(c, v, s, rect)
		if len(v.tree.items) == 0 {
			empty_tree(c, v, &act)
		} else {
			switch Tab(clamp(v.tab, 0, 2)) {
			case .Graph:
				graph_view(c, v, s, env, &act, changed, fresh_tab)
			case .Outline:
				outline_view(c, v, s, env, &act, changed, rect)
			case .Exploded:
				burst_view(c, v, s, env, &act, changed, fresh_tab)
			}
		}
	}
	shots_end(c, v, s, env)
	return
}

@(private)
ast_bar :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, rect: core.Vec4) {
	narrow := is_narrow(rect)
	high := c.metrics.control + 16
	bar := ui.Style {
		w = ui.FILL,
		h = ui.px(high + v.inset.y),
		pad = {12 + v.inset.x, 8 + v.inset.y, 12 + v.inset.z, 8},
		gap = 14,
		align = .Center,
		bg = c.theme.bg,
		flags = {.Block},
	}
	if ui.row(c, bar, "bar") {
		ui.tabs(c, "tabs", &v.tab, {"Graph", "Outline", "Exploded"}, ui.FILL if narrow else {}, {} if narrow else {.Graph, .Tree, .Explode})
		if !narrow {
			ui.spacer(c)
			bar_stat(c, 0, "Items", len(v.tree.items))
			if s.scene != nil {
				bar_stat(c, 1, "Parts", v.tree.parts)
				bar_stat(c, 2, "Joints", len(s.scene.joints))
				bar_stat(c, 3, "Nets", v.tree.nets)
			}
		}
	}
	ui.separator(c)
}

@(private)
bar_stat :: proc(c: ^ui.Ctx, key: int, name: string, n: int) {
	if ui.scope(c, key) {
		if ui.row(c, {gap = 7, align = .Center}) {
			ui.label(c, name, .Label)
			ui.label(c, ui.format_number(c, f64(n), 0), .Label, c.theme.text, tabular = true)
		}
	}
}

@(private)
empty_tree :: proc(c: ^ui.Ctx, v: ^State, act: ^Action) {
	if ui.column(c, {w = ui.FILL, h = ui.FILL, align = .Center, justify = .Center, pad = ui.all(24)}, "empty") {
		if ui.column(c, {w = ui.px(300), gap = 14}) {
			ui.heading(c, 1, "Empty model")
			ui.paragraph(c, "Parts, joints and boards appear here as you make them.", .Muted, w = ui.FILL)
			if ui.button(c, "Add a part", .Primary, .Plus) {
				act.tool = "add_shape"
				v.arg_list[0] = {"shape", "box"}
				act.args = v.arg_list[:1]
			}
		}
	}
}

@(private)
pick :: proc(c: ^ui.Ctx, v: ^State, act: ^Action, id: core.Node_Id) {
	if id == core.NONE_NODE || id == core.ROOT {
		act.tool = "select"
		v.arg_list[0] = {"target", "none"}
		act.args = v.arg_list[:1]
		return
	}
	act.select = id
	act.toggle = c.input.mods & {.Shift, .Ctrl, .Super} != {}
}

@(private)
node_ref :: proc(v: ^State, slot: int, id: core.Node_Id) -> string {
	if id == core.ROOT {
		return "model"
	}
	b := &v.arg_text[slot]
	n := len(b)
	x := u32(id)
	for {
		n -= 1
		b[n] = u8('0' + x % 10)
		x /= 10
		if x == 0 {
			break
		}
	}
	n -= 1
	b[n] = '#'
	return string(b[n:])
}

@(private)
is_picked :: proc(s: ^core.Session, id: core.Node_Id) -> bool {
	for p in s.selection {
		if p == id {
			return true
		}
	}
	return false
}

@(private)
Orbit :: struct {
	camera: core.Camera,
	to:     core.Camera,
	speed:  [6]f32,
	ready:  bool,
}

@(private)
orbit_step :: proc(c: ^ui.Ctx, o: ^Orbit) {
	if !o.ready || c.reduced_motion {
		o.camera = o.to
		o.speed = {}
		o.ready = true
		return
	}
	near := 1e-4 * max(o.to.distance, 1)
	step :: proc(c: ^ui.Ctx, x, v: ^f32, to, near: f32) {
		if abs(x^ - to) < near && abs(v^) < near * 20 {
			x^ = to
			v^ = 0
			return
		}
		ui.spring_step_unit(x, v, to, 26, c.dt)
		c.moving = true
	}
	for k in 0 ..< 3 {
		step(c, &o.camera.target[k], &o.speed[k], o.to.target[k], near)
	}
	step(c, &o.camera.yaw, &o.speed[3], o.to.yaw, 1e-4)
	step(c, &o.camera.pitch, &o.speed[4], o.to.pitch, 1e-4)
	step(c, &o.camera.distance, &o.speed[5], o.to.distance, near)
	o.camera.fov = o.to.fov
	o.camera.ortho = o.to.ortho
}

@(private)
orbit_drag :: proc(o: ^Orbit, view: ^ui.View, zoom: f32, turn: bool) {
	_, basis_right, basis_up := gfx.camera_basis(o.to)
	if turn && view.orbit != {} {
		o.to.yaw -= view.orbit.x * 0.0085
		o.to.pitch = clamp(o.to.pitch + view.orbit.y * 0.0085, -1.5707, 1.5707)
		o.camera.yaw = o.to.yaw
		o.camera.pitch = o.to.pitch
		o.speed[3] = 0
		o.speed[4] = 0
	}
	slide := view.pan
	if !turn {
		slide += view.orbit
	}
	if slide != {} && view.rect.w > 0 {
		per := points_to_world(o.to, view.rect.w)
		move := (basis_right * -slide.x + basis_up * slide.y) * per
		o.to.target += move
		o.camera.target += move
	}
	if zoom != 1 && view.rect.w > 0 {
		before := points_to_world(o.to, view.rect.w)
		o.to.distance = clamp(o.to.distance / zoom, 0.5, 1e6)
		after := points_to_world(o.to, view.rect.w)
		from := view.mouse - {view.rect.z, view.rect.w} * 0.5
		o.to.target += (basis_right * from.x - basis_up * from.y) * (before - after)
	}
}

fit_boxes :: proc(k: ^core.Camera, corners: []core.Vec3, size, room: core.Vec2) {
	if len(corners) == 0 {
		return
	}
	lo, hi := corners[0], corners[0]
	for p in corners {
		lo = {min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z)}
		hi = {max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z)}
	}
	k.target = (lo + hi) * 0.5
	_, right, up := gfx.camera_basis(k^)
	near, far := f32(0), max(linalg.length(hi - lo), 1) * 24
	edge: core.Vec4
	for _ in 0 ..< 3 {
		near = 0
		far = max(linalg.length(hi - lo), 1) * 24
		for _ in 0 ..< 26 {
			k.distance = (near + far) * 0.5
			fits := true
			edge = {1e9, 1e9, -1e9, -1e9}
			for p in corners {
				at, ok := gfx.camera_project(k^, {0, 0, size.x, size.y}, p)
				if !ok {
					fits = false
					break
				}
				edge = {min(edge.x, at.x), min(edge.y, at.y), max(edge.z, at.x), max(edge.w, at.y)}
			}
			if fits && edge.z - edge.x <= room.x && edge.w - edge.y <= room.y {
				far = k.distance
			} else {
				near = k.distance
			}
		}
		k.distance = far
		off := core.Vec2{(edge.x + edge.z - size.x) * 0.5, (edge.y + edge.w - size.y) * 0.5}
		if abs(off.x) + abs(off.y) > 4 * (size.x + size.y) {
			return
		}
		k.target += (right * off.x - up * off.y) * points_to_world(k^, size.y)
	}
}

@(private)
box_corners :: proc(out: ^[dynamic]core.Vec3, b: core.Aabb) {
	for i in 0 ..< 8 {
		append(out, core.Vec3{b.max.x if i & 1 != 0 else b.min.x, b.max.y if i & 2 != 0 else b.min.y, b.max.z if i & 4 != 0 else b.min.z})
	}
}

@(private)
points_to_world :: proc(k: core.Camera, height: f32) -> f32 {
	return 2 * math.tan((k.fov if k.fov > 0 else gfx.DEFAULT_FOV) * 0.5) * k.distance / max(height, 1)
}

@(private)
camera_nearest_yaw :: proc(from, to: f32) -> f32 {
	turn := f32(math.TAU)
	return to + math.round((from - to) / turn) * turn
}
