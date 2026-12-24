package views

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:gfx"
import "z:ui"

BOARD_IDS :: u64(0x5649_4550_0000_0000)
MAX_LAYERS :: 8

Pcb_Panel :: enum int {
	Layers,
	Checks,
	Parts,
	Scope,
}

Pcb_Hit :: struct {
	node:  core.Node_Id,
	comp:  int,
	pad:   int,
	net:   int,
	layer: int,
	width: f32,
	kind:  core.Kind,
}

Bom_Row :: struct {
	first:  i32,
	qty:    int,
	refs:   string,
	value:  string,
	pack:   string,
	price:  f64,
}

Issue :: struct {
	using v:  ecad.Violation,
	electric: bool,
}

Pcb :: struct {
	board:      int,
	version:    u32,
	scene:      ^core.Scene,
	built:      bool,
	flat:       bool,
	eye:        Orbit,
	saved:      Orbit,
	framed:     bool,
	size:       core.Vec2,
	layers:     u32,
	show:       struct {
		comps, silk, rats, marks, boxes, names: bool,
	},
	split:      f32,
	open:       ui.Spring(f32),
	panel:      int,
	panel_open: bool,
	panel_set:  bool,
	hover:      Pcb_Hit,
	at:         core.Vec2,
	at_ok:      bool,
	net:        int,
	list_net:   int,
	mesh_net:   [MAX_LAYERS]int,
	mesh_flip:  [MAX_LAYERS]bool,
	ready:      u32,
	base_ready: bool,
	items:      [dynamic]core.Draw_Item,
	comp_part:  [dynamic]i32,
	rats:       [][2]core.Vec2,
	courts:     [][4]core.Vec2,
	issues:     []Issue,
	focus:      int,
	bom:        []Bom_Row,
	sim:        ecad.Sim_Result,
	traces:     [dynamic][]f32,
	series:     [dynamic]ui.Series,
	sim_done:   bool,
	stop_ms:    f64,
	arena:      virtual.Arena,
	builds:     int,
}

@(private)
pcb_init :: proc(p: ^Pcb) {
	p.items.allocator = context.allocator
	p.comp_part.allocator = context.allocator
	p.traces.allocator = context.allocator
	p.series.allocator = context.allocator
	p.layers = 0xffffffff
	p.show = {
		comps = true,
		silk  = true,
		marks = true,
		rats  = true,
		names = true,
	}
	p.net = -1
	p.list_net = -1
	p.focus = -1
	p.hover = NO_HIT
	p.stop_ms = 5
}

@(private)
pcb_free :: proc(p: ^Pcb) {
	delete(p.items)
	delete(p.comp_part)
	delete(p.traces)
	delete(p.series)
	virtual.arena_destroy(&p.arena)
}

NO_HIT :: Pcb_Hit {
	comp  = -1,
	pad   = -1,
	net   = -1,
	layer = -1,
}

LAYER_COLORS :: [MAX_LAYERS]core.Color {
	{0.90, 0.36, 0.30, 1},
	{0.93, 0.76, 0.36, 1},
	{0.45, 0.78, 0.52, 1},
	{0.80, 0.55, 0.88, 1},
	{0.42, 0.80, 0.82, 1},
	{0.88, 0.56, 0.38, 1},
	{0.66, 0.70, 0.78, 1},
	{0.35, 0.58, 0.95, 1},
}

layer_color :: proc(layer, count: int) -> core.Color {
	colors := LAYER_COLORS
	if layer == count - 1 && count > 1 {
		return colors[MAX_LAYERS - 1]
	}
	return colors[clamp(layer, 0, MAX_LAYERS - 1)]
}

@(private)
layer_name :: proc(layer, count: int) -> string {
	if layer == 0 {
		return "Top copper"
	}
	if layer == count - 1 {
		return "Bottom copper"
	}
	names := [6]string{"Inner 1", "Inner 2", "Inner 3", "Inner 4", "Inner 5", "Inner 6"}
	return names[clamp(layer - 1, 0, 5)]
}

@(private)
layer_seen :: #force_inline proc(p: ^Pcb, layer: int) -> bool {
	return p.layers & (1 << u32(clamp(layer, 0, 31))) != 0
}

@(private)
comp_covers :: proc(q: ^core.Comp_Out, at: core.Vec2) -> bool {
	if at.x < q.court[0].x || at.y < q.court[0].y || at.x > q.court[1].x || at.y > q.court[1].y {
		return false
	}
	shape, ok := ecad.court_shape(q)
	return !ok || ecad.shape_point(shape, at) <= 0
}

court_corners :: proc(q: ^core.Comp_Out) -> (out: [4]core.Vec2) {
	shape, ok := ecad.court_shape(q)
	if !ok {
		lo, hi := q.court[0], q.court[1]
		return {lo, {hi.x, lo.y}, hi, {lo.x, hi.y}}
	}
	x := shape.u * (shape.h.x + shape.r)
	y := core.Vec2{-shape.u.y, shape.u.x} * (shape.h.y + shape.r)
	return {shape.c - x - y, shape.c + x - y, shape.c + x + y, shape.c - x + y}
}

inside_loop :: proc(points: []core.Vec2, p: core.Vec2) -> (inside: bool) {
	k := len(points) - 1
	for q, i in points {
		o := points[k]
		if (q.y > p.y) != (o.y > p.y) && p.x < (o.x - q.x) * (p.y - q.y) / (o.y - q.y) + q.x {
			inside = !inside
		}
		k = i
	}
	return
}

pcb_hit :: proc(b: ^core.Board_Out, at: core.Vec2, layers: u32, comps, from_top: bool, slack: f32 = 0) -> Pcb_Hit {
	out := NO_HIT
	count := ecad.board_layers(b)
	if comps {
		best := f32(math.F32_MAX)
		for &q, i in b.comps {
			if (q.side == .Top) != from_top || !comp_covers(&q, at) {
				continue
			}
			e := linalg.abs(q.court[1] - q.court[0])
			if e.x * e.y < best {
				best = e.x * e.y
				out.comp = i
				out.node = q.node
				out.kind = .Comp
			}
		}
	}
	for &q, i in b.pads {
		layer := 0 if q.side == .Top else count - 1
		if !q.through && (layers & (1 << u32(layer)) == 0 || (q.side == .Top) != from_top && count > 1) {
			continue
		}
		s := ecad.shape_pad(&q)
		if ecad.shape_point(s, at) <= slack {
			out.pad = i
			out.net = q.net
			out.layer = layer
			if q.comp >= 0 && q.comp < len(b.comps) {
				out.comp = q.comp
				out.node = b.comps[q.comp].node
			}
			out.kind = .Comp
			return out
		}
	}
	if out.comp >= 0 {
		return out
	}
	for &q in b.vias {
		if linalg.length(q.at - at) <= q.d * 0.5 + slack {
			out.net = q.net
			out.node = q.node
			out.kind = .Via
			out.width = q.d
			return out
		}
	}
	for step in 0 ..< count {
		layer := step if from_top else count - 1 - step
		if layers & (1 << u32(layer)) == 0 {
			continue
		}
		near := f32(math.F32_MAX)
		for &q in b.traces {
			if q.layer != layer {
				continue
			}
			for i in 1 ..< len(q.path) {
				d := segment_gap(at, q.path[i - 1], q.path[i]) - max(q.width * 0.5, 0.05)
				if d <= slack && d < near {
					near = d
					out.net = q.net
					out.node = q.node
					out.kind = .Trace
					out.layer = layer
					out.width = q.width
				}
			}
		}
		if out.kind == .Trace {
			return out
		}
		for &q in b.zones {
			if q.layer == layer && (len(q.points) == 0 && on_board(b, at) || inside_loop(q.points, at)) {
				out.net = q.net
				out.node = q.node
				out.kind = .Zone
				out.layer = layer
				return out
			}
		}
	}
	return out
}

@(private)
on_board :: proc(b: ^core.Board_Out, at: core.Vec2) -> bool {
	e := ecad.board_size(b) * 0.5
	return abs(at.x) <= e.x && abs(at.y) <= e.y
}

pcb_sync :: proc(v: ^State, s: ^core.Session) {
	p := &v.pcb
	tree_sync(&v.tree, s)
	if p.built && p.version == v.tree.version && p.scene == s.scene {
		return
	}
	p.built = true
	p.builds += 1
	p.version = v.tree.version
	p.scene = s.scene
	p.ready = 0
	p.base_ready = false
	p.sim_done = false
	p.sim = {}
	p.focus = -1
	p.net = -1
	p.hover = NO_HIT
	clear(&p.traces)
	clear(&p.series)
	clear(&p.comp_part)
	virtual.arena_free_all(&p.arena)
	p.rats = nil
	p.courts = nil
	p.issues = nil
	p.bom = nil
	if s.scene == nil || len(s.scene.boards) == 0 {
		p.framed = false
		return
	}
	was := p.board
	p.board = clamp(p.board, 0, len(s.scene.boards) - 1)
	if was != p.board {
		p.framed = false
	}
	b := &s.scene.boards[p.board]
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	arena := virtual.arena_allocator(&p.arena)
	resize(&p.comp_part, len(b.comps))
	for &x in p.comp_part {
		x = -1
	}
	at := 0
	for &part, i in s.scene.parts {
		if part.kind != .Component || part.board != p.board {
			continue
		}
		for k in 0 ..< len(b.comps) {
			q := (at + k) % len(b.comps)
			if b.comps[q].node == part.node && p.comp_part[q] < 0 {
				p.comp_part[q] = i32(i)
				at = q + 1
				break
			}
		}
	}
	p.rats = ecad.ratsnest(b, arena)
	p.courts = make([][4]core.Vec2, len(b.comps), arena)
	for &q, i in b.comps {
		p.courts[i] = court_corners(&q)
	}
	drc := ecad.drc(b, arena)
	erc := ecad.erc(b, arena)
	p.issues = make([]Issue, len(drc) + len(erc), arena)
	for q, i in drc {
		p.issues[i] = {q, false}
	}
	for q, i in erc {
		p.issues[len(drc) + i] = {q, true}
	}
	p.bom = bom_rows(b, arena)
}

bom_rows :: proc(b: ^core.Board_Out, allocator: runtime.Allocator) -> []Bom_Row {
	rows := make([dynamic]Bom_Row, 0, len(b.comps), context.temp_allocator)
	refs := make([dynamic]strings.Builder, 0, len(b.comps), context.temp_allocator)
	index := make(map[[3]string]int, len(b.comps), context.temp_allocator)
	for &q, i in b.comps {
		key := [3]string{q.value, q.footprint, q.type}
		at, found := index[key]
		if !found {
			at = len(rows)
			index[key] = at
			append(&rows, Bom_Row{first = i32(i), value = q.value, pack = q.footprint})
			append(&refs, strings.builder_make(allocator))
		}
		if rows[at].qty > 0 {
			strings.write_string(&refs[at], ", ")
		}
		strings.write_string(&refs[at], q.name)
		rows[at].qty += 1
	}
	for &r, i in rows {
		r.refs = strings.to_string(refs[i])
	}
	return slice.clone(rows[:], allocator)
}

@(private)
pcb_meshes :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env) {
	p := &v.pcb
	b := &s.scene.boards[p.board]
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	send :: proc(env: Env, slot: u64, m: ^core.Mesh) {
		if env.put_mesh != nil && len(m.indices) > 0 {
			env.put_mesh(BOARD_IDS + slot, m)
		}
		core.mesh_destroy(m)
	}
	count := min(ecad.board_layers(b), MAX_LAYERS)
	if !p.base_ready {
		p.base_ready = true
		m := ecad.piece_mesh(b, .Substrate, 0, -1)
		p.ready = 1 if len(m.indices) > 0 else 0
		send(env, 0, &m)
		for side in 0 ..< 2 {
			silk := ecad.piece_mesh(b, .Silk, side, -1)
			if len(silk.indices) > 0 {
				p.ready |= 2 << u32(side)
			}
			send(env, u64(1 + side), &silk)
		}
		for &x in p.mesh_net {
			x = -2
		}
	}
	for i in 0 ..< count {
		flip := faces_away(p, i, count)
		if p.mesh_net[i] == p.net && p.mesh_flip[i] == flip {
			continue
		}
		p.mesh_flip[i] = flip
		fresh := p.mesh_net[i] == -2
		p.mesh_net[i] = p.net
		m := ecad.piece_mesh(b, .Copper, i, p.net)
		if flip {
			turn_over(&m)
		}
		pour := take_pours(b, &m)
		bit := u32(1) << u32(8 + i)
		p.ready &~= bit | bit << MAX_LAYERS
		if len(m.indices) > 0 {
			p.ready |= bit
		}
		if len(pour.indices) > 0 {
			p.ready |= bit << MAX_LAYERS
		}
		send(env, u64(8 + i), &m)
		send(env, u64(8 + MAX_LAYERS + i), &pour)
		if !fresh {
			c.moving = true
		}
	}
}

@(private)
faces_away :: proc(p: ^Pcb, layer, count: int) -> bool {
	if count < 2 || !p.flat && p.open.x <= 0.02 {
		return false
	}
	if math.sin(p.eye.camera.pitch) < 0 {
		return layer == 0
	}
	return layer == count - 1
}

@(private)
turn_over :: proc(m: ^core.Mesh) {
	for &q in m.vertices {
		q.pos.z = -q.pos.z
		q.normal.z = -q.normal.z
	}
	for i := 0; i + 2 < len(m.indices); i += 3 {
		m.indices[i], m.indices[i + 1] = m.indices[i + 1], m.indices[i]
	}
	m.bounds.min.z, m.bounds.max.z = -m.bounds.max.z, -m.bounds.min.z
}

@(private)
take_pours :: proc(b: ^core.Board_Out, m: ^core.Mesh) -> (pour: core.Mesh) {
	if len(b.zones) == 0 {
		return
	}
	kept := 0
	pour.bounds = m.bounds
	append(&pour.vertices, ..m.vertices[:])
	last := u32(0xffffffff)
	is_pour := false
	for i := 0; i + 2 < len(m.indices); i += 3 {
		node := m.vertices[m.indices[i]].node
		if node != last {
			last = node
			is_pour = false
			for &z in b.zones {
				if u32(z.node) == node {
					is_pour = true
					break
				}
			}
		}
		if is_pour {
			append(&pour.indices, m.indices[i], m.indices[i + 1], m.indices[i + 2])
			continue
		}
		m.indices[kept] = m.indices[i]
		m.indices[kept + 1] = m.indices[i + 1]
		m.indices[kept + 2] = m.indices[i + 2]
		kept += 3
	}
	resize(&m.indices, kept)
	return
}

pcb :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, rect: core.Vec4) -> (act: Action) {
	act = NO_ACTION
	context.allocator = v.allocator
	if rect.z < 2 || rect.w < 2 {
		return
	}
	pcb_sync(v, s)
	shots_begin(v, s, env)
	if ui.column(c, place_at(c, rect), "pcb") {
		if s.scene == nil || len(s.scene.boards) == 0 {
			pcb_empty(c, v, &act)
		} else {
			pcb_body(c, v, s, env, &act, rect)
		}
	}
	shots_end(c, v, s, env)
	return
}

@(private)
pcb_empty :: proc(c: ^ui.Ctx, v: ^State, act: ^Action) {
	if ui.column(c, {w = ui.FILL, h = ui.FILL, align = .Center, justify = .Center, pad = ui.all(24)}, "empty") {
		if ui.column(c, {w = ui.px(320), gap = 14}) {
			ui.heading(c, 1, "No board yet")
			ui.paragraph(c, "Add a circuit board to place components, route copper and run checks.", .Muted, w = ui.FILL)
			if ui.button(c, "Add a board", .Primary, .Board) {
				act.tool = "add_board"
				v.arg_nums[0] = 60
				v.arg_nums[1] = 40
				v.arg_list[0] = {"size", v.arg_nums[:2]}
				act.args = v.arg_list[:1]
			}
		}
	}
}

@(private)
pcb_body :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action, rect: core.Vec4) {
	p := &v.pcb
	narrow := is_narrow(rect)
	if !p.panel_set {
		p.panel_set = true
		p.panel_open = !narrow
	}
	pcb_bar(c, v, s, act, rect)
	pcb_net(v, s)
	pcb_meshes(c, v, s, env)
	if narrow {
		pcb_stage(c, v, s, env, act)
		if p.panel_open {
			ui.separator(c)
			if ui.column(c, {w = ui.FILL, h = ui.px(max(240, rect.w * 0.42)), flags = {.Clip}}, "side") {
				pcb_panel(c, v, s, act)
			}
		}
		return
	}
	if ui.row(c, {w = ui.FILL, h = ui.FILL}, "split") {
		pcb_stage(c, v, s, env, act)
		if p.panel_open {
			if ui.column(c, {w = ui.px(1), h = ui.FILL, bg = c.theme.line}, "edge") {}
			if ui.column(c, {w = ui.px(340), h = ui.FILL, flags = {.Clip}}, "side") {
				pcb_panel(c, v, s, act)
			}
		}
	}
}

@(private)
pcb_net :: proc(v: ^State, s: ^core.Session) {
	p := &v.pcb
	want := -1
	b := &s.scene.boards[p.board]
	if p.list_net >= 0 {
		want = p.list_net
	} else if p.hover.net >= 0 {
		want = p.hover.net
	} else if len(s.selection) > 0 {
		want = net_of_node(b, s.selection[len(s.selection) - 1])
	}
	p.list_net = -1
	p.net = want if want < len(b.nets) else -1
}

net_of_node :: proc(b: ^core.Board_Out, id: core.Node_Id) -> int {
	if id == core.NONE_NODE {
		return -1
	}
	for &q, i in b.nets {
		if q.node == id {
			return i
		}
	}
	for &q in b.traces {
		if q.node == id {
			return q.net
		}
	}
	for &q in b.vias {
		if q.node == id {
			return q.net
		}
	}
	for &q in b.zones {
		if q.node == id {
			return q.net
		}
	}
	return -1
}

@(private)
pcb_bar :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, rect: core.Vec4) {
	p := &v.pcb
	narrow := is_narrow(rect)
	b := &s.scene.boards[p.board]
	bar := ui.Style {
		w = ui.FILL,
		h = ui.px(c.metrics.control + 16 + v.inset.y),
		pad = {12 + v.inset.x, 8 + v.inset.y, 12 + v.inset.z, 8},
		gap = 12,
		align = .Center,
		flags = {.Block},
	}
	if ui.row(c, bar, "bar") {
		mode := 1 if p.flat else 0
		if ui.tabs(c, "mode", &mode, {"3D", "Flat"}, ui.px(150)) {
			set_flat(p, mode == 1, b)
		}
		if len(s.scene.boards) > 1 {
			names := make([]string, len(s.scene.boards), context.temp_allocator)
			for &q, i in s.scene.boards {
				names[i] = q.name
			}
			if ui.dropdown(c, "board", &p.board, names, ui.px(140)) {
				p.built = false
				p.framed = false
				c.moving = true
			}
		} else if !narrow {
			ui.label(c, b.name, .Strong)
		}
		ui.spacer(c)
		if !narrow {
			e := ecad.board_size(b)
			ui.label(c, size_two(c, e), .Small, c.theme.muted, tabular = true)
			bar_stat(c, 0, "Layers", ecad.board_layers(b))
			bar_stat(c, 1, "Parts", len(b.comps))
			bar_stat(c, 2, "Nets", len(b.nets))
		}
		if len(p.issues) > 0 {
			if ui.row(c, {gap = 6, align = .Center}, "faults") {
				ui.icon_label(c, .Warning, c.theme.alert, 14)
				ui.label(c, ui.format_number(c, f64(len(p.issues)), 0), .Strong, c.theme.alert, tabular = true)
			}
		} else if ui.row(c, {gap = 6, align = .Center}, "clean") {
			ui.icon_label(c, .Check, c.theme.muted, 14)
			if !narrow {
				ui.label(c, "Rules pass", .Small, c.theme.muted)
			}
		}
		if ui.icon_button(c, "panel", .Menu, on = p.panel_open, tip = "Show or hide the panel") {
			p.panel_open = !p.panel_open
			p.framed = false
		}
	}
	ui.separator(c)
}

@(private)
size_two :: proc(c: ^ui.Ctx, e: core.Vec2) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, ui.format_number(c, f64(e.x), 1))
	strings.write_string(&b, " x ")
	strings.write_string(&b, ui.format_number(c, f64(e.y), 1))
	strings.write_string(&b, " mm")
	return strings.to_string(b)
}

@(private)
set_flat :: proc(p: ^Pcb, flat: bool, b: ^core.Board_Out) {
	if p.flat == flat {
		return
	}
	p.flat = flat
	if flat {
		p.saved = p.eye
		p.eye.to.yaw = camera_nearest_yaw(p.eye.camera.yaw, -math.PI / 2)
		p.eye.to.pitch = math.PI / 2
		p.eye.to.ortho = true
		pcb_fit(p, b)
		p.eye.ready = false
	} else {
		p.eye.to = p.saved.to
		p.eye.ready = false
		pcb_fit(p, b)
	}
}

@(private)
pcb_fit :: proc(p: ^Pcb, b: ^core.Board_Out) {
	e := ecad.board_size(b) * 0.5
	k := &p.eye.to
	k.fov = 0.42
	half := ecad.board_thickness(b) * 0.5
	q := stack_of(p, b)
	q.open = 0 if p.flat else p.split
	top := outer_lift(q, 1.5, .Top) + half
	corners := make([dynamic]core.Vec3, 0, 16 + len(b.comps) * 8, context.temp_allocator)
	box_corners(&corners, {{-e.x, -e.y, -top}, {e.x, e.y, top}})
	if !p.flat && p.show.comps {
		for &c in b.comps {
			if box_volume(c.bounds) > 0 {
				box_corners(&corners, box_shift(c.bounds, {0, 0, outer_lift(q, 1.5, c.side)}))
			}
		}
	}
	wide := p.size.x >= 720
	fit_boxes(k, corners[:], p.size, {max(p.size.x - (150 if wide else 40), 60), max(p.size.y - 190, 60)})
}

@(private)
pcb_look :: proc(p: ^Pcb, yaw, pitch: f32, b: ^core.Board_Out) {
	p.eye.to.yaw = camera_nearest_yaw(p.eye.camera.yaw, yaw)
	p.eye.to.pitch = pitch
	pcb_fit(p, b)
}

@(private)
Stack :: struct {
	count: int,
	step:  f32,
	open:  f32,
}

@(private)
stack_of :: proc(p: ^Pcb, b: ^core.Board_Out) -> Stack {
	count := min(ecad.board_layers(b), MAX_LAYERS)
	e := ecad.board_size(b)
	return {count, max(e.x, e.y) * 0.85 / f32(count + 3), p.open.x}
}

@(private)
layer_lift :: proc(q: Stack, layer: int) -> f32 {
	level := f32(q.count - 1) * 0.5 - f32(layer)
	level += 0.5 if level >= 0 else -0.5
	return level * q.step * q.open
}

@(private)
outer_lift :: proc(q: Stack, extra: f32, side: core.Side) -> f32 {
	z := (f32(q.count) * 0.5 + extra) * q.step * q.open
	return z if side == .Top else -z
}

@(private)
raise :: proc(z: f32) -> core.Mat4 {
	return linalg.matrix4_translate_f32({0, 0, z})
}

@(private)
pcb_items :: proc(v: ^State, s: ^core.Session, env: Env) {
	p := &v.pcb
	b := &s.scene.boards[p.board]
	clear(&p.items)
	q := stack_of(p, b)
	if p.ready & 1 != 0 {
		item := core.Draw_Item {
			mesh    = BOARD_IDS,
			xform   = raise(-4 if p.flat else 0),
			opacity = 1,
		}
		if p.flat {
			item.tint = {0.012, 0.013, 0.014, 1}
		} else {
			item.opacity = 1 - 0.8 * clamp(q.open * 4, 0, 1)
		}
		append(&p.items, item)
	}
	for i in 0 ..< q.count {
		layer := q.count - 1 - i
		if !layer_seen(p, layer) {
			continue
		}
		for pour in 0 ..< 2 {
			if p.ready & (1 << u32(8 + pour * MAX_LAYERS + layer)) == 0 {
				continue
			}
			item := core.Draw_Item {
				mesh    = BOARD_IDS + 8 + u64(pour * MAX_LAYERS + layer),
				xform   = raise(layer_lift(q, layer)),
				opacity = 1,
			}
			if p.flat {
				item.xform = linalg.matrix4_translate_f32({0, 0, f32(i) * 0.1}) * linalg.matrix4_scale_f32({1, 1, 0.02})
				item.tint = layer_color(layer, q.count)
				item.tint.a = 0.97
				dim := f32(0.45) if p.net >= 0 else 1
				item.opacity = (0.1 if pour == 1 else 0.85) * dim
				if p.net >= 0 {
					item.tint.a = 0.75
				}
			} else if q.open > 0.02 {
				item.tint = layer_color(layer, q.count)
				item.tint.a = 0.8 * clamp(q.open * 3, 0, 1)
				if pour == 1 {
					item.opacity = 1 - 0.7 * clamp(q.open * 3, 0, 1)
				}
			}
			append(&p.items, item)
		}
	}
	for side in core.Side {
		if !p.show.silk || p.ready & (2 << u32(side)) == 0 || p.flat && side == .Bottom {
			continue
		}
		item := core.Draw_Item {
			mesh    = BOARD_IDS + 1 + u64(side),
			xform   = raise(outer_lift(q, 0.5, side)),
			opacity = 1,
		}
		if p.flat {
			item.opacity = 0.7
		}
		append(&p.items, item)
	}
	if p.flat || !p.show.comps {
		return
	}
	back := linalg.inverse(b.xform)
	for &k, i in b.comps {
		if i >= len(p.comp_part) || p.comp_part[i] < 0 {
			continue
		}
		part := &s.scene.parts[p.comp_part[i]]
		if part.hidden {
			continue
		}
		mesh := part_mesh(v, s, env, int(p.comp_part[i]))
		if mesh == 0 {
			continue
		}
		touched := p.net >= 0 && comp_has_net(b, &k, p.net)
		on := is_picked(s, k.node)
		append(&p.items, core.Draw_Item{mesh = mesh, xform = raise(outer_lift(q, 1.5, k.side)) * back * part.xform, opacity = 1, outline = 1 if on || p.hover.comp == i else (0.45 if touched else 0), glow = 0.8 if on else 0})
	}
}

@(private)
comp_has_net :: proc(b: ^core.Board_Out, q: ^core.Comp_Out, net: int) -> bool {
	for &pad in comp_pads(b, q) {
		if pad.net == net {
			return true
		}
	}
	return false
}

@(private)
pcb_stage :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action) {
	p := &v.pcb
	b := &s.scene.boards[p.board]
	p.open.to = 0 if p.flat else p.split
	if c.reduced_motion {
		p.open.x = p.open.to
	} else if ui.spring_step(&p.open, c.dt, 22) {
		c.moving = true
	}
	if ui.stack(c, {w = ui.FILL, h = ui.FILL, flags = {.Clip, .Snap, .Snap_Children}}, "stage") {
		size := ui.box_size(c)
		if size.x < 2 || size.y < 2 {
			c.moving = true
			ui.spacer(c)
			return
		}
		if size != p.size {
			p.size = size
			p.framed = false
		}
		if !p.framed {
			p.framed = true
			if p.eye.to.fov == 0 {
				p.eye.to.yaw = -1.15
				p.eye.to.pitch = 0.72
			}
			pcb_fit(p, b)
			p.eye.ready = false
		}
		orbit_step(c, &p.eye)
		pcb_items(v, s, env)
		view := ui.viewport(c, "view", {id = VIEW_BOARD, camera = p.eye.camera, items = p.items[:], exposure = 0.85 if p.flat else 1.15})
		pcb_input(c, v, s, act, &view, b)
		pcb_overlay(c, v, s, b)
		pcb_readout(c, v, b)
		pcb_tools(c, v, b)
	}
}

@(private)
pcb_point :: proc(p: ^Pcb, b: ^core.Board_Out, mouse: core.Vec2) -> (at: core.Vec2, top, ok: bool) {
	o, d := gfx.camera_ray(p.eye.camera, {0, 0, p.size.x, p.size.y}, mouse)
	if abs(d.z) < 1e-4 {
		return
	}
	top = d.z < 0
	z := ecad.board_thickness(b) * (0.5 if top else -0.5)
	t := (z - o.z) / d.z
	if t < 0 && !p.eye.camera.ortho {
		return
	}
	return (o + d * t).xy, top, true
}

@(private)
pcb_input :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, view: ^ui.View, b: ^core.Board_Out) {
	p := &v.pcb
	if view.gesture {
		orbit_drag(&p.eye, view, view.zoom, !p.flat)
		if view.zoom != 1 {
			p.eye.camera.target = p.eye.to.target
			p.eye.camera.distance = p.eye.to.distance
		}
		c.moving = true
	}
	p.at_ok = false
	old := p.hover
	if view.hovered && !view.held || view.clicked {
		at, top, ok := pcb_point(p, b, view.mouse)
		p.at = at
		p.at_ok = ok && linalg.length(at) < 1e5
		p.hover = NO_HIT
		if p.at_ok {
			slack := points_to_world(p.eye.camera, p.size.y) * (10 if c.input.is_touch else 3)
			p.hover = pcb_hit(b, at, p.layers, p.show.comps || p.flat, top, slack)
			if p.hover.kind == .Zone && !view.clicked {
				p.hover.net = -1 if !p.flat else p.hover.net
			}
		}
		if p.hover.node != core.NONE_NODE {
			act.hover = p.hover.node
			c.cursor = .Hand
		}
	} else if !view.held {
		p.hover = NO_HIT
	}
	if old.net != p.hover.net || old.comp != p.hover.comp {
		c.moving = true
	}
	if p.net >= 0 {
		act.highlight_net = p.net
	}
	if view.double_clicked {
		if p.hover.node == core.NONE_NODE {
			pcb_fit(p, b)
		} else {
			p.eye.to.target = {p.at.x, p.at.y, 0}
			p.eye.to.distance = max(p.eye.to.distance * 0.45, 4)
		}
		c.moving = true
	} else if view.clicked {
		h := &p.hover
		if h.pad >= 0 && h.net >= 0 && h.net < len(b.nets) && is_picked(s, h.node) {
			pick(c, v, act, b.nets[h.net].node)
		} else if h.node != core.NONE_NODE {
			pick(c, v, act, h.node)
		} else if len(s.selection) > 0 {
			pick(c, v, act, core.NONE_NODE)
		}
	}
}

@(private)
pcb_overlay :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, b: ^core.Board_Out) {
	p := &v.pcb
	rect := core.Vec4{0, 0, p.size.x, p.size.y}
	eye := p.eye.camera
	half := ecad.board_thickness(b) * 0.5
	below := math.sin(eye.pitch) < 0
	mm := 1 / max(points_to_world(eye, p.size.y), 1e-6)
	stack := stack_of(p, b)
	count := stack.count
	e := ecad.board_size(b)
	lift := layer_lift(stack, 0) + half
	at :: proc(eye: core.Camera, rect: core.Vec4, q: core.Vec2, z: f32) -> core.Vec2 {
		out, _ := gfx.camera_project(eye, rect, {q.x, q.y, z})
		return out
	}
	if p.show.rats {
		for q in p.rats {
			ui.draw_line(c, at(eye, rect, q[0], lift), at(eye, rect, q[1], lift), {1, 1, 1, 0.75})
			ui.draw_disc(c, at(eye, rect, q[0], lift), 2, {1, 1, 1, 0.9})
			ui.draw_disc(c, at(eye, rect, q[1], lift), 2, {1, 1, 1, 0.9})
		}
	}
	for &q, i in b.comps {
		on := p.hover.comp == i || is_picked(s, q.node)
		if !p.show.boxes && !p.flat && !on || (q.side == .Bottom) != below {
			continue
		}
		z := outer_lift(stack, 1.5, q.side) + (-half if q.side == .Bottom else half)
		corners := p.courts[i]
		points: [4]core.Vec2
		mid: core.Vec2
		for k in 0 ..< 4 {
			points[k] = at(eye, rect, corners[k], z)
			mid += points[k] * 0.25
		}
		col := c.theme.accent if on else ui.with_alpha(c.theme.muted, 0.5)
		if on || p.show.boxes || p.flat {
			ui.draw_polyline(c, points[:], col, 1, true)
		}
		if p.show.boxes && !p.flat {
			top: [4]core.Vec2
			rise := max(abs(q.bounds.max.z), abs(q.bounds.min.z)) - half
			for k in 0 ..< 4 {
				top[k] = at(eye, rect, corners[k], z + (rise if q.side == .Top else -rise))
				ui.draw_line(c, points[k], top[k], ui.with_alpha(col, col.a * 0.6))
			}
			ui.draw_polyline(c, top[:], col, 1, true)
		}
	}
	if p.show.names && stack.open < 0.05 {
		pcb_names(c, p, b, eye, rect, lift, mm, below)
	}
	if p.show.marks {
		alert := c.theme.alert
		for &q, i in p.issues {
			if !math.is_nan(q.at.x) && (!q.electric || q.at != {}) {
				m := at(eye, rect, q.at, lift)
				on := p.focus == i
				size := f32(9) if on else 6
				ui.draw_ring(c, m, size, alert, 1.5)
				ui.draw_line(c, m - {size + 4, 0}, m - {size - 2, 0}, alert)
				ui.draw_line(c, m + {size - 2, 0}, m + {size + 4, 0}, alert)
				ui.draw_line(c, m - {0, size + 4}, m - {0, size - 2}, alert)
				ui.draw_line(c, m + {0, size - 2}, m + {0, size + 4}, alert)
			}
		}
	}
	if p.open.x > 0.25 && p.size.x > 300 {
		style := ui.text_style(c, .Small)
		fade := clamp((p.open.x - 0.25) * 4, 0, 1)
		for layer in 0 ..< count {
			z := layer_lift(stack, layer)
			best := core.Vec2{-1, 0}
			for k in 0 ..< 4 {
				q := at(eye, rect, {e.x * (0.5 if k & 1 != 0 else -0.5), e.y * (0.5 if k & 2 != 0 else -0.5)}, z)
				if q.x > best.x {
					best = q
				}
			}
			col := ui.with_alpha(layer_color(layer, count), fade)
			ui.draw_line(c, best + {4, 0}, best + {22, 0}, col)
			ui.draw_text(c, layer_name(layer, count), best + {28, 4}, style, ui.with_alpha(c.theme.text, fade))
		}
	}
}

@(private)
pad_covered :: proc(b: ^core.Board_Out, eye: core.Camera, at: core.Vec3) -> bool {
	back, _, _ := gfx.camera_basis(eye)
	dir := back if eye.ortho else linalg.normalize(gfx.camera_eye(eye) - at)
	for &q in b.comps {
		if box_volume(q.bounds) > 0 && ray_meets(q.bounds, at + dir * 0.05, dir) {
			return true
		}
	}
	return false
}

@(private)
pcb_names :: proc(c: ^ui.Ctx, p: ^Pcb, b: ^core.Board_Out, eye: core.Camera, rect: core.Vec4, lift, mm: f32, below: bool) {
	style := ui.text_style(c, .Small)
	steep := abs(math.sin(eye.pitch))
	if steep < 0.35 {
		return
	}
	shown := 0
	for &q in b.pads {
		if (q.side == .Bottom) != below && !q.through || shown > 500 {
			continue
		}
		size := min(q.size.x, q.size.y) * mm
		if size < (15 if p.flat else 22) {
			continue
		}
		at, ok := gfx.camera_project(eye, rect, {q.at.x, q.at.y, -lift if below else lift})
		if !ok || at.x < -20 || at.y < -20 || at.x > p.size.x + 20 || at.y > p.size.y + 20 {
			continue
		}
		if !p.flat && p.show.comps && pad_covered(b, eye, {q.at.x, q.at.y, -lift if below else lift}) {
			continue
		}
		shown += 1
		name := q.name
		style.size = clamp(size * 0.34, 7, 13)
		w := max(ui.measure(c, name, style) + 6, style.size + 4)
		h := style.size + 4
		lit := p.net >= 0 && q.net == p.net
		ui.draw_rect(c, {at.x - w * 0.5, at.y - h * 0.5, w, h}, c.theme.accent if lit else {0, 0, 0, 0.72})
		ui.draw_text_in(c, name, {at.x - w * 0.5, at.y - h * 0.5, w, h}, style, c.theme.on_accent if lit else c.theme.text, 0.5)
	}
	if !p.flat || p.show.silk {
		return
	}
	for &q, i in b.comps {
		if (q.side == .Bottom) != below {
			continue
		}
		e := linalg.abs(q.court[1] - q.court[0]) * mm
		if max(e.x, e.y) < 26 {
			continue
		}
		corners := p.courts[i]
		top, left := f32(1e9), f32(1e9)
		right := f32(-1e9)
		for k in corners {
			at, _ := gfx.camera_project(eye, rect, {k.x, k.y, lift})
			top = min(top, at.y)
			left = min(left, at.x)
			right = max(right, at.x)
		}
		style.size = 11
		ui.draw_text(c, q.name, {(left + right) * 0.5, top - 4}, style, ui.with_alpha(c.theme.text, 0.9), 0.5)
	}
}

@(private)
pcb_readout :: proc(c: ^ui.Ctx, v: ^State, b: ^core.Board_Out) {
	p := &v.pcb
	if p.size.x < 300 {
		return
	}
	narrow := p.size.x < 720
	if ui.row(c, {at = ui.at_parent({0, 0}, {14 + v.inset.x, 12}), gap = 14, align = .Center, flags = {.Snap, .Snap_Children}}, "read") {
		if p.at_ok && !c.input.is_touch {
			if ui.row(c, {gap = 5, align = .Center, flags = {.Snap_Children}}, "xy") {
				ui.label(c, "X", .Label)
				ui.label(c, ui.format_number(c, f64(p.at.x), 2), .Mono, w = ui.px(54), tabular = true)
				ui.label(c, "Y", .Label)
				ui.label(c, ui.format_number(c, f64(p.at.y), 2), .Mono, w = ui.px(54), tabular = true)
			}
		}
		h := &p.hover
		if h.comp >= 0 && h.comp < len(b.comps) {
			ui.label(c, b.comps[h.comp].name, .Strong)
			if !narrow {
				ui.label(c, b.comps[h.comp].value, .Muted)
			}
			if h.pad >= 0 && h.pad < len(b.pads) {
				ui.label(c, b.pads[h.pad].name, .Body)
			}
		}
		if p.net >= 0 && p.net < len(b.nets) {
			ui.label(c, "Net", .Label)
			ui.label(c, b.nets[p.net].name, .Strong, c.theme.accent)
		}
		if h.width > 0 {
			ui.label(c, ui.format_number(c, f64(h.width), 2, " mm"), .Muted, tabular = true)
		}
		if h.layer >= 0 && h.kind != .Comp && !narrow {
			ui.label(c, layer_name(h.layer, ecad.board_layers(b)), .Muted)
		}
	}
}

@(private)
pcb_tools :: proc(c: ^ui.Ctx, v: ^State, b: ^core.Board_Out) {
	p := &v.pcb
	if ui.glass(c, {at = ui.at_parent({0.5, 1}, {0, -14 - (v.inset.w if !p.panel_open || p.size.x >= 720 else 0)}), pad = {8, 4, 8, 4}, gap = 4, align = .Center, flags = {.Block}}, .Row, "tools") {
		if !p.flat {
			if ui.button(c, "Top", .Ghost) {
				pcb_look(p, -math.PI / 2, 1.5707, b)
			}
			if ui.button(c, "Bottom", .Ghost) {
				pcb_look(p, -math.PI / 2, -1.5707, b)
			}
			if ui.button(c, "Iso", .Ghost) {
				pcb_look(p, -1.15, 0.72, b)
			}
			shown := p.split * 100
			if ui.slider(c, "X-ray", &shown, 0, 100, 1, "%", ui.px(clamp(p.size.x - 262, 112, 220))) {
				p.split = shown / 100
				pcb_fit(p, b)
				c.moving = true
			}
		} else {
			count := min(ecad.board_layers(b), MAX_LAYERS)
			for i in 0 ..< count {
				if ui.scope(c, i) {
					on := layer_seen(p, i)
					if ui.button(c, "Top" if i == 0 else ("Bottom" if i == count - 1 else layer_name(i, count)), .Ghost, on = on) {
						p.layers ~= 1 << u32(i)
					}
					r := ui.last_rect(c)
					o := c.mouse - ui.local_mouse(c)
					ui.draw_rect(c, {r.x - o.x + 8, r.y - o.y + r.w - 5, r.z - 16, 2}, ui.with_alpha(layer_color(i, count), 1 if on else 0.25))
				}
			}
			if ui.icon_button(c, "fit", .Target, tip = "Show the whole board") {
				pcb_fit(p, b)
				c.moving = true
			}
		}
	}
}

@(private)
pcb_panel :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action) {
	p := &v.pcb
	b := &s.scene.boards[p.board]
	if ui.column(c, {w = ui.FILL, h = ui.FILL}, "panel") {
		if ui.column(c, {w = ui.FILL, pad = {12, 10, 12, 8}}, "head") {
			ui.tabs(c, "which", &p.panel, {"Layers", "Checks", "Parts", "Scope"}, ui.FILL)
		}
		switch Pcb_Panel(clamp(p.panel, 0, 3)) {
		case .Layers:
			panel_layers(c, v, s, b, act)
		case .Checks:
			panel_checks(c, v, b, act)
		case .Parts:
			panel_parts(c, v, s, b, act)
		case .Scope:
			panel_scope(c, v, b, act)
		}
	}
}

@(private)
panel_layers :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, b: ^core.Board_Out, act: ^Action) {
	p := &v.pcb
	if ui.scroll(c, "layers") {
		if ui.column(c, {w = ui.FILL, pad = {14, 8, 14, 40 + v.inset.w}, gap = 8}, "page") {
			ui.heading(c, 1, "Copper")
			count := min(ecad.board_layers(b), MAX_LAYERS)
			for i in 0 ..< count {
				if ui.scope(c, i) {
					if ui.row(c, {w = ui.FILL, gap = 10, align = .Center}) {
						if ui.column(c, {w = ui.px(3), h = ui.px(16), bg = layer_color(i, count)}) {}
						on := layer_seen(p, i)
						if ui.toggle(c, layer_name(i, count), &on) {
							p.layers ~= 1 << u32(i)
						}
					}
				}
			}
			ui.heading(c, 2, "Show")
			ui.toggle(c, "Components", &p.show.comps)
			ui.toggle(c, "Silkscreen", &p.show.silk)
			ui.toggle(c, "Pin names", &p.show.names)
			ui.toggle(c, "Boxes and courtyards", &p.show.boxes)
			ui.toggle(c, "Unrouted links", &p.show.rats)
			ui.toggle(c, "Rule markers", &p.show.marks)
			ui.heading(c, 3, "Nets")
			if len(b.nets) == 0 {
				ui.label(c, "No nets yet", .Muted)
			}
			high := c.metrics.row * f32(min(len(b.nets), 14))
			if len(b.nets) > 0 {
				l := ui.list_begin(c, "nets", len(b.nets), 0, {w = ui.FILL, h = ui.px(high)})
				for i in ui.list_next(c, &l) {
					q := &b.nets[i]
					row := ui.row_item_begin(c, l.row, is_picked(s, q.node), {pad = ui.xy(8, 0), gap = 10, align = .Center})
					ui.label(c, q.name, .Body, c.theme.accent if p.net == i else c.theme.text, ui.FILL)
					ui.label(c, ui.format_number(c, f64(len(q.pins)), 0, " pins"), .Small, c.theme.muted, tabular = true)
					ui.row_item_end(c)
					if row.hovered {
						p.list_net = i
						c.moving = c.moving || p.net != i
					}
					if row.clicked {
						pick(c, v, act, q.node)
					}
				}
				ui.list_end(c, &l)
			}
		}
	}
}

@(private)
panel_checks :: proc(c: ^ui.Ctx, v: ^State, b: ^core.Board_Out, act: ^Action) {
	p := &v.pcb
	if ui.scroll(c, "checks") {
		if ui.column(c, {w = ui.FILL, pad = {14, 8, 14, 40 + v.inset.w}, gap = 8}, "page") {
			ui.heading(c, 1, "Rule checks")
			if len(p.issues) == 0 {
				if ui.row(c, {gap = 8, align = .Center}) {
					ui.icon_label(c, .Check, c.theme.accent, 16)
					ui.label(c, "Every rule passes", .Body)
				}
			}
			for &q, i in p.issues {
				if i >= 200 {
					ui.label(c, ui.format_number(c, f64(len(p.issues) - i), 0, " more"), .Muted)
					break
				}
				if ui.scope(c, i) {
					ui.log_row(c, i, "ERC" if q.electric else "DRC", q.message, .Error)
					if ui.row(c, {gap = 6}) {
						if ui.button(c, "Show", .Ghost, .Target) {
							p.focus = i
							p.eye.to.target = {q.at.x, q.at.y, 0}
							p.eye.to.distance = max(max(ecad.board_size(b).x, ecad.board_size(b).y) * 0.9, 8)
							if q.node_a != core.NONE_NODE {
								pick(c, v, act, q.node_a)
							}
							c.moving = true
						}
					}
				}
			}
			if len(p.rats) > 0 {
				ui.heading(c, 2, "Unrouted")
				ui.label(c, ui.format_number(c, f64(len(p.rats)), 0, " links to route"), .Muted)
				if ui.button(c, "Route all", .Flat, .Graph) {
					act.tool = "route_trace"
					act.args = nil
				}
			}
		}
	}
}

@(private)
panel_parts :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, b: ^core.Board_Out, act: ^Action) {
	p := &v.pcb
	if ui.column(c, {w = ui.FILL, h = ui.FILL, pad = {10, 4, 10, v.inset.w}}, "parts") {
		if len(p.bom) == 0 {
			ui.label(c, "No components yet", .Muted)
			return
		}
		cols := [4]ui.Column{{title = "Qty", w = 30, fixed = true, align = 1}, {title = "Ref", w = 1.2}, {title = "Value", w = 1.5}, {title = "Package", w = 1.1}}
		t := ui.table_begin(c, "bom", cols[:], len(p.bom))
		for i in ui.table_next(c, &t) {
			q := &p.bom[i]
			node := b.comps[q.first].node
			g := ui.table_row(c, &t, {ui.format_number(c, f64(q.qty), 0), q.refs, q.value, q.pack}, is_picked(s, node))
			if g.hovered {
				act.hover = node
			}
			if g.clicked {
				pick(c, v, act, node)
			}
		}
		ui.table_end(c, &t)
	}
}

@(private)
run_scope :: proc(v: ^State, b: ^core.Board_Out) {
	p := &v.pcb
	p.sim_done = true
	clear(&p.traces)
	clear(&p.series)
	if len(b.sources) == 0 {
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	arena := virtual.arena_allocator(&p.arena)
	stop := p.stop_ms / 1000
	p.sim = ecad.simulate_tran(b, stop, stop / 400, arena)
	if !p.sim.ok {
		return
	}
	tints := [6]core.Color{{1, 1, 1, 1}, {0.62, 0.76, 0.90, 1}, {0.93, 0.72, 0.52, 1}, {0.45, 0.78, 0.52, 1}, {0.80, 0.55, 0.88, 1}, {0.7, 0.7, 0.66, 1}}
	add :: proc(p: ^Pcb, k: int, name: string, tint: core.Color, arena: runtime.Allocator) {
		row := make([]f32, len(p.sim.values[k]), arena)
		for x, i in p.sim.values[k] {
			row[i] = f32(x)
		}
		append(&p.traces, row)
		append(&p.series, ui.Series{name = name, values = row, color = tint})
	}
	for &q in b.probes {
		for name, k in p.sim.names {
			if len(p.series) < len(tints) && k < len(p.sim.values) && name == q.net {
				add(p, k, q.net, tints[len(p.series)], arena)
				break
			}
		}
	}
	for &q in b.sources {
		for name, k in p.sim.names {
			if len(p.series) < len(tints) && k < len(p.sim.values) && name == q.a {
				add(p, k, q.a, tints[len(p.series)], arena)
				break
			}
		}
	}
	for name, k in p.sim.names {
		if len(p.series) >= 3 || k >= len(p.sim.values) {
			break
		}
		if strings.has_prefix(name, "I(") {
			continue
		}
		known := false
		for &q in p.series {
			known |= q.name == name
		}
		if !known {
			add(p, k, name, tints[len(p.series)], arena)
		}
	}
}

@(private)
panel_scope :: proc(c: ^ui.Ctx, v: ^State, b: ^core.Board_Out, act: ^Action) {
	p := &v.pcb
	if !p.sim_done {
		run_scope(v, b)
	}
	if ui.scroll(c, "scope") {
		if ui.column(c, {w = ui.FILL, pad = {14, 8, 14, 40 + v.inset.w}, gap = 10}, "page") {
			ui.heading(c, 1, "Simulation")
			if len(b.sources) == 0 {
				ui.paragraph(c, "Add a supply to the board to simulate it.", .Muted, w = ui.FILL)
				return
			}
			if ui.slider(c, "Length", &p.stop_ms, 0.1, 100, 0.1, "ms") {
				c.moving = true
			}
			if ui.committed(c) {
				p.sim_done = false
			}
			if !p.sim.ok {
				ui.log_row(c, 1, "Scope", p.sim.error, .Error)
				return
			}
			for &q, i in p.series {
				if ui.scope(c, i) {
					ui.plot(c, "trace", p.series[i:i + 1], 0, f32(p.stop_ms), "V", "ms", 130)
				}
				if len(q.values) == 0 {
					continue
				}
				lo, hi := slice.min(q.values), slice.max(q.values)
				if ui.scope(c, 100 + i) {
					if ui.row(c, {w = ui.FILL, gap = 14, align = .Center}) {
						ui.label(c, q.name, .Strong, w = ui.FILL)
						ui.label(c, "Min", .Label)
						ui.label(c, ui.format_number(c, f64(lo), 3, " V"), .Body, tabular = true)
						ui.label(c, "Max", .Label)
						ui.label(c, ui.format_number(c, f64(hi), 3, " V"), .Body, tabular = true)
					}
				}
			}
			if len(b.probes) == 0 {
				ui.paragraph(c, "Select a net and add a probe to plot it here.", .Muted, w = ui.FILL)
			}
			if p.net >= 0 && p.net < len(b.nets) {
				if ui.button(c, "Probe this net", .Flat, .Plus) {
					act.tool = "add_probe"
					v.arg_list[0] = {"net", node_ref(v, 0, b.nets[p.net].node)}
					act.args = v.arg_list[:1]
				}
			}
		}
	}
}
