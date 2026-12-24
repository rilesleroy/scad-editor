package app

import "core:math"
import "core:strings"
import "z:brain"
import "z:core"
import "z:gfx"
import "z:platform"
import "z:tools"
import "z:ui"
import "z:views"

MAIN_VIEW :: core.View_Id(1)
COMPACT_WIDTH :: f32(700)

Mode :: enum int {
	Model,
	Pcb,
	Ast,
}

Sheet :: enum u8 {
	None,
	Menu,
	Export,
	Examples,
	Settings,
	Adjust,
	Inspect,
	Views,
}

Request :: struct {
	tool:  string,
	args:  []core.Arg,
	quiet: bool,
	live:  bool,
}

Joint_Drag :: struct {
	on:    bool,
	node:  core.Node_Id,
	value: f32,
}

Ruler :: struct {
	on:     bool,
	count:  int,
	points: [2]core.Vec3,
}

App :: struct {
	host:            ^core.Host,
	renderer:        ^gfx.Renderer,
	gui:             ui.Ctx,
	session:         core.Session,
	mind:            brain.Brain,
	panes:           views.State,
	meshes:          Meshes,
	rig:             Rig,
	thread:          Thread,
	prompt:          ui.Text,
	prompt_id:       ui.Id,
	focus_prompt:    bool,
	name:            string,
	name_edit:       ui.Text,
	naming:          bool,
	mode:            int,
	seen_mode:       int,
	compact:         bool,
	sheet:           Sheet,
	lifted:          bool,
	show_adjust:     bool,
	hide_inspect:    bool,
	context_open:    bool,
	context_at:      core.Vec2,
	context_node:    core.Node_Id,
	section:         Section,
	ruler:           Ruler,
	boxes:           bool,
	no_grid:         bool,
	ortho_default:   bool,
	isolate:         [dynamic]core.Node_Id,
	poses:           [dynamic]core.Mat4,
	shown:           [dynamic]bool,
	items:           [dynamic]core.Draw_Item,
	hover:           core.Node_Id,
	hover_part:      int,
	hover_at:        core.Vec2,
	joint_drag:      Joint_Drag,
	queue:           [dynamic]Request,
	gesture:         bool,
	gesture_touched: bool,
	gesture_seen:    f64,
	view_rect:       core.Vec4,
	free_rect:       core.Vec4,
	bar_rect:        core.Vec4,
	cam_reset:       bool,
	cam_check:       bool,
	speech:          core.Speech_State,
	speech_level:    f32,
	speech_partial:  string,
	palette:         Palette,
	inspect:         Inspect,
	keys:            [KEY_COUNT]ui.Text,
	key_known:       [KEY_COUNT]bool,
	keys_read:       bool,
	previous:        Previous,
	opened:          u64,
	opened_lines:    int,
	saved_revision:  u64,
	autosaved_revision: u64,
	autosaved_meshes: int,
	stored_meshes: u64,
	guest: bool,
	store_told: bool,
	store_toast: u64,
	online_told: bool,
	autosave_at:     f64,
	dirty_chat:      bool,
	wake_at:         f64,
	seen_revision:   u64,
	ready:           bool,
}

the_app: ^App

callbacks :: proc() -> platform.App_Callbacks {
	return {init = init, frame = frame, wants_frame = wants_frame, shutdown = shutdown}
}

init :: proc(host: ^core.Host, renderer: ^gfx.Renderer) {
	if the_app != nil {
		shutdown()
	}
	a := new(App)
	the_app = a
	a.host = host
	a.renderer = renderer
	ui.init(&a.gui, {.Regular = gfx.font(.Regular), .Medium = gfx.font(.Medium), .Mono = gfx.font(.Mono)})
	ui.set_host(&a.gui, host)
	tools.session_init(&a.session)
	tools.export_sink_set(&a.session, export_to_host, a)
	brain.init(&a.mind, host)
	views.init(&a.panes)
	meshes_init(&a.meshes, renderer)
	rig_set(&a.rig, HOME)
	a.name = strings.clone("Untitled")
	a.hover_part = -1
	a.cam_reset = true
	a.gui.time = now_of(a)
	settings_load(a)
	a.rig.camera.ortho = a.ortho_default
	start_project(a)
	a.ready = true
}

shutdown :: proc() {
	a := the_app
	if a == nil {
		return
	}
	the_app = nil
	brain.cancel(&a.mind)
	brain.destroy(&a.mind)
	views.free(&a.panes)
	meshes_free(&a.meshes)
	thread_clear(&a.thread)
	delete(a.thread.lines)
	tools.session_free(&a.session)
	ui.text_free(&a.prompt)
	ui.text_free(&a.name_edit)
	for &t in a.keys {
		ui.text_free(&t)
	}
	palette_free(&a.palette)
	inspect_free(&a.inspect)
	ui.destroy(&a.gui)
	delete(a.isolate)
	delete(a.poses)
	delete(a.shown)
	delete(a.items)
	delete(a.queue)
	delete(a.name)
	previous_free(&a.previous)
	delete(a.speech_partial)
	free(a)
}

now_of :: proc(a: ^App) -> f64 {
	if a.host != nil && a.host.now != nil {
		return a.host.now()
	}
	return a.gui.time
}

thread_busy :: proc(a: ^App) -> bool {
	if !a.thread.running {
		return false
	}
	phase, _ := brain.status(&a.mind)
	return phase != .Need_Choice
}

wants_frame :: proc() -> bool {
	a := the_app
	if a == nil || !a.ready {
		return false
	}
	if a.renderer != nil && gfx.needs_frame(a.renderer) {
		return true
	}
	return(
		rig_moving(&a.rig) ||
		a.meshes.pending ||
		a.cam_reset ||
		a.cam_check ||
		a.gesture ||
		thread_busy(a) ||
		a.speech == .Listening ||
		autosave_due(a) ||
		previous_due(a) ||
		now_of(a) >= a.wake_at \
	)
}

frame :: proc(input: ^core.Input) -> ^core.Draw_List {
	a := the_app
	if a == nil {
		return nil
	}
	c := &a.gui
	view, free := a.view_rect, a.free_rect
	a.compact = input.size.x < COMPACT_WIDTH
	if len(input.dropped) > 0 {
		open_bytes(a, input.dropped_name, input.dropped)
	}
	voice_tick(a)
	thread_tick(a)
	scene_sync(a)
	ui.begin(c, input)
	shortcuts(a, c)
	build(a, c)
	list := ui.end(c)
	run_queue(a)
	gesture_watch(a, input)
	scene_sync(a)
	if (view != a.view_rect || free != a.free_rect) && a.session.scene != nil && view.z >= 2 && !a.rig.held {
		bounds := part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
		if !core.aabb_empty(bounds) && framed_well(rig_target(&a.rig), bounds, view, free) {
			a.cam_check = true
		}
	}
	frame_camera(a)
	rig_live := a.gesture || a.joint_drag.on
	budget := STEP_MS if a.rig.held || rig_live else STEP_MS * 1.5
	meshes_materials(&a.meshes, a.session.scene)
	meshes_update(&a.meshes, a.session.scene, a.shown[:], rig_live, budget)
	fill_view(a, list)
	refusal_tick(a)
	previous_tick(a)
	autosave_tick(a)
	free_wait := ui.wake_after(c)
	a.wake_at = now_of(a) + f64(free_wait) if free_wait < math.F32_MAX else math.F64_MAX
	return list
}

scene_sync :: proc(a: ^App) {
	scene := a.session.scene
	if a.seen_revision != a.session.doc.revision {
		a.seen_revision = a.session.doc.revision
		#reverse for id, i in a.isolate {
			if !node_alive(a, id) {
				ordered_remove(&a.isolate, i)
			}
		}
		a.hover = core.NONE_NODE
		a.hover_part = -1
	}
	pose_parts(scene, a.joint_drag.node if a.joint_drag.on else core.NONE_NODE, a.joint_drag.value, &a.poses)
	clear(&a.shown)
	if scene == nil {
		return
	}
	for &p in scene.parts {
		append(&a.shown, !p.hidden && isolated(a, scene, &p))
	}
}

isolated :: proc(a: ^App, scene: ^core.Scene, p: ^core.Part_Out) -> bool {
	if len(a.isolate) == 0 {
		return true
	}
	for id in a.isolate {
		if p.node == id {
			return true
		}
		if p.kind == .Component && p.board >= 0 && p.board < len(scene.boards) && scene.boards[p.board].node == id {
			return true
		}
	}
	return false
}

node_alive :: proc(a: ^App, id: core.Node_Id) -> bool {
	d := &a.session.doc
	return id != core.NONE_NODE && int(id) < len(d.nodes) && .Dead not_in d.nodes[id].flags && d.nodes[id].kind != .None
}

part_of_node :: proc(a: ^App, id: core.Node_Id) -> int {
	scene := a.session.scene
	if scene == nil {
		return -1
	}
	at := id
	for _ in 0 ..< 256 {
		if !node_alive(a, at) {
			return -1
		}
		for &p, i in scene.parts {
			if p.node == at {
				return i
			}
		}
		for &j in scene.joints {
			if j.node == at {
				return j.child
			}
		}
		at = a.session.doc.nodes[at].parent
	}
	return -1
}

selected :: proc(a: ^App) -> core.Node_Id {
	n := len(a.session.selection)
	return a.session.selection[n - 1] if n > 0 else core.NONE_NODE
}

is_selected :: proc(a: ^App, id: core.Node_Id) -> bool {
	for s in a.session.selection {
		if s == id {
			return true
		}
	}
	return false
}

frame_camera :: proc(a: ^App) {
	if a.view_rect.z < 2 || a.session.scene == nil {
		return
	}
	bounds := part_bounds(a.session.scene, a.poses[:], a.shown[:], -1)
	if a.cam_reset {
		a.cam_reset = false
		a.cam_check = false
		start := HOME
		start.ortho = a.rig.camera.ortho
		rig_set(&a.rig, camera_framed(start, bounds, a.view_rect, a.free_rect))
		return
	}
	if a.cam_check && !a.thread.running {
		a.cam_check = false
		if !core.aabb_empty(bounds) && !framed_well(rig_target(&a.rig), bounds, a.view_rect, a.free_rect) {
			rig_fly(&a.rig, camera_framed(rig_target(&a.rig), bounds, a.view_rect, a.free_rect))
		}
	}
}

framed_well :: proc(c: core.Camera, bounds: core.Aabb, rect, free: core.Vec4) -> bool {
	lo, hi, ok := screen_bounds(c, bounds, rect)
	if !ok {
		return false
	}
	slack := core.Vec2{free.z, free.w} * 0.06
	inside := lo.x >= free.x - slack.x && lo.y >= free.y - slack.y && hi.x <= free.x + free.z + slack.x && hi.y <= free.y + free.w + slack.y
	size := hi - lo
	return inside && max(size.x / free.z, size.y / free.w) > 0.28
}

forget_views :: proc(a: ^App) {
	clear(&a.isolate)
	a.joint_drag = {}
	a.section.on = false
	a.ruler = {}
	a.hover = core.NONE_NODE
	a.hover_part = -1
	a.context_open = false
	a.hide_inspect = false
	a.meshes.net = -1
	a.seen_revision = 0
}

fill_view :: proc(a: ^App, list: ^core.Draw_List) {
	if list == nil {
		return
	}
	for &v in list.viewports {
		if v.id != MAIN_VIEW {
			continue
		}
		build_items(a)
		v.items = a.items[:]
		v.camera = a.rig.camera
	}
}
