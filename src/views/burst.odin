package views

import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:slice"
import "z:core"
import "z:gfx"
import "z:lang"
import "z:sdf"
import "z:ui"

MAX_PIECES :: 1200
CLICK_REACH :: f32(1e7)

Piece :: struct {
	item:    i32,
	part:    i32,
	node:    core.Node_Id,
	key:     u64,
	xform:   core.Mat4,
	box:     core.Aabb,
	push:    core.Vec3,
	mesh:    u64,
	cutter:  bool,
	comp:    bool,
	owner:   i32,
	volume:  f32,
	tape:    ^core.Tape,
	slide:   core.Vec3,
	parent:  i32,
}

Tag :: struct {
	piece: i32,
	left:  bool,
	rank:  f32,
	at:    core.Vec2,
	y:     f32,
	w:     f32,
}

Aim :: struct {
	mouse:  core.Vec2,
	size:   core.Vec2,
	camera: core.Camera,
	open:   f32,
	ready:  bool,
}

Burst :: struct {
	aim:     Aim,
	pieces:  [dynamic]Piece,
	items:   [dynamic]core.Draw_Item,
	tags:    [dynamic]Tag,
	trail:   [dynamic]core.Node_Id,
	amount:  f32,
	open:    ui.Spring(f32),
	level:   core.Node_Id,
	version: u32,
	built:   bool,
	framed:  bool,
	eye:     Orbit,
	size:    core.Vec2,
	hover:   i32,
	home:    core.Aabb,
	far:     core.Aabb,
	arena:   virtual.Arena,
	waiting: bool,
}

@(private)
burst_init :: proc(b: ^Burst) {
	b.pieces.allocator = context.allocator
	b.items.allocator = context.allocator
	b.tags.allocator = context.allocator
	b.trail.allocator = context.allocator
	b.level = core.ROOT
	b.amount = 0.7
	b.hover = -1
}

@(private)
burst_free :: proc(b: ^Burst) {
	delete(b.pieces)
	delete(b.items)
	delete(b.tags)
	delete(b.trail)
	virtual.arena_destroy(&b.arena)
}

@(private)
box_volume :: proc(b: core.Aabb) -> f32 {
	e := b.max - b.min
	return max(e.x, 0) * max(e.y, 0) * max(e.z, 0)
}

@(private)
box_mid :: #force_inline proc(b: core.Aabb) -> core.Vec3 {
	return (b.min + b.max) * 0.5
}

@(private)
box_shift :: #force_inline proc(b: core.Aabb, by: core.Vec3) -> core.Aabb {
	return {b.min + by, b.max + by}
}

@(private)
boxes_meet :: proc(a, b: core.Aabb, gap: f32) -> bool {
	for i in 0 ..< 3 {
		if a.min[i] >= b.max[i] + gap || b.min[i] >= a.max[i] + gap {
			return false
		}
	}
	return true
}

burst_offset :: #force_inline proc(p: ^Piece, t: f32) -> core.Vec3 {
	return p.push * t
}

@(private)
push_side :: proc(p, anchor: core.Aabb, whole: core.Vec3) -> (axis: int, side: f32) {
	away := box_mid(p) - box_mid(anchor)
	best := f32(0)
	axis, side = 2, 1
	for i in 0 ..< 3 {
		pull := away[i] / max(whole[i] * 0.5, 1e-6)
		if abs(pull) * (1.3 if i == 2 else 1) > best {
			best = abs(pull) * (1.3 if i == 2 else 1)
			axis = i
			side = 1 if pull >= 0 else -1
		}
	}
	held := boxes_meet(p, anchor, 0)
	if held {
		over := true
		for i in 0 ..< 2 {
			over &= p.min[i] >= anchor.min[i] - 1e-3 && p.max[i] <= anchor.max[i] + 1e-3
		}
		if over && p.min.z >= anchor.min.z - 1e-3 || best < 0.3 {
			return 2, 1
		}
	}
	return
}

spread_pieces :: proc(pieces: []Piece) {
	Seat :: struct {
		at:   i32,
		way:  i32,
		far:  f32,
	}
	n := len(pieces)
	whole := core.EMPTY_AABB
	anchor := -1
	for &p, i in pieces {
		p.push = {}
		if p.comp {
			continue
		}
		whole = core.aabb_union(whole, p.box)
		if anchor < 0 || p.volume > pieces[anchor].volume {
			anchor = i
		}
	}
	if anchor < 0 || core.aabb_empty(whole) {
		return
	}
	if root := joint_root(pieces); root >= 0 {
		anchor = root
	}
	span := whole.max - whole.min
	gap := max(span.x, span.y, span.z) * 0.08
	seats := make([dynamic]Seat, 0, n, context.temp_allocator)
	for &p, i in pieces {
		if p.comp || i == anchor {
			continue
		}
		axis, side := push_side(p.box, pieces[anchor].box, span)
		if p.slide != {} {
			for k in 0 ..< 3 {
				if abs(p.slide[k]) > abs(p.slide[axis]) {
					axis = k
				}
			}
			side = 1 if box_mid(p.box)[axis] >= box_mid(pieces[anchor].box)[axis] else -1
		}
		append(&seats, Seat{i32(i), i32(axis) * 2 + (0 if side > 0 else 1), box_mid(p.box)[axis] * side})
	}
	for _ in 0 ..< min(len(seats), 12) {
		settled := true
		for &q in seats {
			up := pieces[q.at].parent
			if up < 0 {
				continue
			}
			for &k in seats {
				if pieces[k.at].part == up && k.way == q.way && k.far >= q.far {
					q.far = k.far + 1e-3 * max(abs(k.far), 1)
					settled = false
				}
			}
		}
		if settled {
			break
		}
	}
	slice.sort_by(seats[:], proc(a, b: Seat) -> bool {
		if a.way != b.way {
			return a.way < b.way
		}
		if a.far != b.far {
			return a.far < b.far
		}
		return a.at < b.at
	})
	placed := make([dynamic]core.Aabb, 0, n, context.temp_allocator)
	append(&placed, pieces[anchor].box)
	for seat in seats {
		p := &pieces[seat.at]
		axis := int(seat.way / 2)
		side := f32(1) if seat.way % 2 == 0 else -1
		start := gap * 0.6
		if p.parent >= 0 {
			for &q in pieces {
				if q.part == p.parent && !q.comp {
					start = max(start, q.push[axis] * side + gap * 0.6)
					break
				}
			}
		}
		p.push[axis] = clear_along(p.box, placed[:], axis, side, gap, start) * side
		append(&placed, box_shift(p.box, p.push))
	}
	for &p in pieces {
		if p.comp && p.owner >= 0 {
			board := &pieces[p.owner]
			e := board.box.max - board.box.min
			up := linalg.normalize0(p.xform[2].xyz)
			tall := p.box.max - p.box.min
			lift := max(e.x, e.y, e.z) * 0.16 + (abs(up.x) * tall.x + abs(up.y) * tall.y + abs(up.z) * tall.z) * 0.35
			p.push = board.push + up * lift
		}
	}
}

@(private)
joint_root :: proc(pieces: []Piece) -> int {
	votes := make([]i32, len(pieces), context.temp_allocator)
	bodies := 0
	for &p in pieces {
		if p.comp || p.part < 0 {
			continue
		}
		bodies += 1
		at := &p
		for _ in 0 ..< len(pieces) {
			up: ^Piece
			for &q in pieces {
				if at.parent >= 0 && q.part == at.parent {
					up = &q
					break
				}
			}
			if up == nil {
				break
			}
			at = up
		}
		if at != &p {
			votes[(uintptr(at) - uintptr(raw_data(pieces))) / size_of(Piece)] += 1
		}
	}
	best := -1
	for n, i in votes {
		if int(n + 1) * 2 > bodies && (best < 0 || n > votes[best]) {
			best = i
		}
	}
	return best
}

@(private)
clear_along :: proc(box: core.Aabb, placed: []core.Aabb, axis: int, side, gap, start: f32) -> f32 {
	move := start
	for _ in 0 ..< len(placed) + 1 {
		shift: core.Vec3
		shift[axis] = move * side
		now := box_shift(box, shift)
		hit := false
		for q in placed {
			if boxes_meet(now, q, gap * 0.5) {
				need := q.max[axis] - box.min[axis] if side > 0 else box.max[axis] - q.min[axis]
				next := need + gap
				if next > move + 1e-4 {
					move = next
					hit = true
				}
			}
		}
		if !hit {
			break
		}
	}
	return move
}

@(private)
drill_target :: proc(t: ^Tree, at: i32) -> i32 {
	q := at
	for q >= 0 {
		it := &t.items[q]
		solid := i32(-1)
		n := 0
		for k := it.first; k >= 0; k = t.items[k].next {
			if has_body(t.items[k].kind) {
				n += 1
				solid = k
			}
		}
		if n > 1 {
			return q
		}
		if n == 0 {
			return -1
		}
		q = solid
	}
	return -1
}

can_drill :: proc(t: ^Tree, id: core.Node_Id) -> bool {
	at := item_of(t, id)
	return at >= 0 && t.items[at].kind != .Board && drill_target(t, at) >= 0
}

burst_enter :: proc(v: ^State, id: core.Node_Id) -> bool {
	b := &v.burst
	if id == core.ROOT || id == core.NONE_NODE {
		clear(&b.trail)
		b.level = core.ROOT
	} else {
		if !can_drill(&v.tree, id) {
			return false
		}
		b.level = v.tree.items[drill_target(&v.tree, item_of(&v.tree, id))].node
	}
	b.built = false
	b.framed = false
	b.open.x = 0
	b.open.v = 0
	return true
}

@(private)
burst_build :: proc(v: ^State, s: ^core.Session) {
	v.burst.aim = {}
	v.burst.hover = -1
	b := &v.burst
	t := &v.tree
	b.built = true
	b.version = t.version
	b.hover = -1
	clear(&b.pieces)
	virtual.arena_free_all(&b.arena)
	if b.level != core.ROOT && !can_drill(t, b.level) {
		b.level = core.ROOT
		b.framed = false
	}
	if s.scene == nil {
		return
	}
	if b.level == core.ROOT {
		burst_parts(b, t, s)
	} else {
		burst_ops(b, t, s)
	}
	spread_pieces(b.pieces[:])
	b.home = core.EMPTY_AABB
	b.far = core.EMPTY_AABB
	for &p in b.pieces {
		b.home = core.aabb_union(b.home, p.box)
		b.far = core.aabb_union(b.far, box_shift(p.box, p.push))
	}
}

@(private)
burst_parts :: proc(b: ^Burst, t: ^Tree, s: ^core.Session) {
	boards := make([]i32, len(s.scene.boards), context.temp_allocator)
	slice.fill(boards, -1)
	for &p, i in s.scene.parts {
		if p.hidden || len(p.tape.instrs) == 0 || len(b.pieces) >= MAX_PIECES {
			continue
		}
		piece := Piece {
			item  = item_of(t, p.node),
			part  = i32(i),
			node  = p.node,
			key   = mix_key(u64(i), text_key(p.name)),
			xform = p.xform,
			box   = core.aabb_transform(p.tape.bounds, p.xform),
			comp  = p.kind == .Component,
			owner = -1,
			tape  = &p.tape,
		}
		piece.volume = box_volume(piece.box)
		if p.board >= 0 && p.board < len(boards) {
			if p.kind == .Board {
				boards[p.board] = i32(len(b.pieces))
			} else {
				piece.owner = boards[p.board]
			}
		}
		piece.slide = axle_of(s.scene, i)
		piece.parent = -1
		if p.joint >= 0 && p.joint < len(s.scene.joints) {
			piece.parent = i32(s.scene.joints[p.joint].parent)
		}
		append(&b.pieces, piece)
	}
}

@(private)
axle_of :: proc(s: ^core.Scene, part: int) -> core.Vec3 {
	for &j in s.joints {
		if j.type != .Continuous || j.child != part && j.parent != part {
			continue
		}
		if j.parent == part {
			hubs := 0
			for &k in s.joints {
				hubs += 1 if k.parent == part else 0
			}
			if hubs != 1 {
				return {}
			}
		}
		return j.axis
	}
	return {}
}

@(private)
burst_ops :: proc(b: ^Burst, t: ^Tree, s: ^core.Session) {
	at := item_of(t, b.level)
	if at < 0 {
		return
	}
	it := &t.items[at]
	ids := make([dynamic]core.Node_Id, 0, it.kids, context.temp_allocator)
	for q := it.first; q >= 0 && len(ids) < MAX_PIECES; q = t.items[q].next {
		if has_body(t.items[q].kind) {
			append(&ids, t.items[q].node)
		}
	}
	got := lang.node_tapes(&s.doc, ids[:], virtual.arena_allocator(&b.arena))
	for id, order in ids {
		for &g in got {
			if g.node != id || len(g.tape.instrs) == 0 {
				continue
			}
			q := item_of(t, id)
			piece := Piece {
				item   = q,
				part   = -1,
				node   = id,
				key    = t.items[q].key,
				xform  = g.xform,
				box    = core.aabb_transform(g.tape.bounds, g.xform),
				cutter = it.kind == .Subtract && order > 0 || it.kind == .Intersect,
				owner  = -1,
				parent = -1,
				tape   = &g.tape,
			}
			piece.volume = box_volume(piece.box)
			if it.kind == .Subtract && order == 0 {
				piece.volume = math.F32_MAX
			}
			append(&b.pieces, piece)
			break
		}
	}
}

burst_pick :: proc(b: ^Burst, camera: core.Camera, rect: core.Vec4, point: core.Vec2) -> i32 {
	context.allocator = context.temp_allocator
	origin, dir := gfx.camera_ray(camera, rect, point)
	best := i32(-1)
	near := f32(math.F32_MAX)
	for &p, i in b.pieces {
		if p.tape == nil {
			continue
		}
		start := origin - burst_offset(&p, b.open.x)
		back := linalg.inverse(p.xform)
		o := (back * core.Vec4{start.x, start.y, start.z, 1}).xyz
		d := (back * core.Vec4{dir.x, dir.y, dir.z, 0}).xyz
		stretch := linalg.length(d)
		if !(stretch > 1e-9) || !ray_meets(p.tape.bounds, o, d) {
			continue
		}
		hit, far := sdf.raycast(p.tape, o, d, CLICK_REACH)
		if hit && far / stretch < near {
			near = far / stretch
			best = i32(i)
		}
	}
	return best
}

@(private)
ray_meets :: proc(b: core.Aabb, o, d: core.Vec3) -> bool {
	lo, hi := f32(0), f32(math.F32_MAX)
	for i in 0 ..< 3 {
		if abs(d[i]) < 1e-12 {
			if o[i] < b.min[i] || o[i] > b.max[i] {
				return false
			}
			continue
		}
		x := (b.min[i] - o[i]) / d[i]
		y := (b.max[i] - o[i]) / d[i]
		lo = max(lo, min(x, y))
		hi = min(hi, max(x, y))
	}
	return lo <= hi
}

@(private)
burst_view :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action, changed, fresh: bool) {
	b := &v.burst
	if !b.built || b.version != v.tree.version {
		burst_build(v, s)
	}
	if fresh {
		b.open = {}
	}
	b.open.to = b.amount
	if c.reduced_motion {
		b.open.x = b.open.to
	} else if ui.spring_step(&b.open, c.dt, 11 if abs(b.open.to - b.open.x) > 0.2 else 24) {
		c.moving = true
	}
	if ui.stack(c, {w = ui.FILL, h = ui.FILL, flags = {.Clip, .Snap, .Snap_Children}}, "burst") {
		b.size = ui.box_size(c)
		if b.size.x < 2 || b.size.y < 2 {
			c.moving = true
			ui.spacer(c)
			return
		}
		if !b.framed && len(b.pieces) > 0 {
			b.framed = true
			burst_fit(b)
			b.eye.ready = false
		}
		orbit_step(c, &b.eye)
		burst_items(v, s, env)
		view := ui.viewport(c, "view", {id = VIEW_BURST, camera = b.eye.camera, items = b.items[:], exposure = 1, shadows = false})
		burst_input(c, v, s, act, &view)
		burst_lines(c, b, s)
		burst_labels(c, v, s, act)
		burst_tools(c, v, s, act)
	}
}

@(private)
burst_fit :: proc(b: ^Burst) {
	k := b.eye.to
	if k.fov == 0 {
		k = {
			yaw   = -0.95,
			pitch = 0.5,
			fov   = 0.42,
		}
	}
	corners := make([dynamic]core.Vec3, 0, len(b.pieces) * 16, context.temp_allocator)
	for &p in b.pieces {
		box_corners(&corners, p.box)
		box_corners(&corners, box_shift(p.box, p.push * max(b.amount, 0.35)))
	}
	wide := b.size.x >= 720
	fit_boxes(&k, corners[:], b.size, {max(b.size.x - (420 if wide else 130), 80), max(b.size.y - 190, 80)})
	b.eye.to = k
}

@(private)
burst_items :: proc(v: ^State, s: ^core.Session, env: Env) {
	b := &v.burst
	clear(&b.items)
	b.waiting = false
	for &p, i in b.pieces {
		if p.part >= 0 {
			p.mesh = part_mesh(v, s, env, int(p.part))
		} else {
			shown := shot_want(v, s, p.item, true)
			p.mesh = shown.mesh
		}
		if p.mesh == 0 {
			b.waiting = true
			continue
		}
		off := burst_offset(&p, b.open.x)
		on := is_picked(s, p.node)
		item := core.Draw_Item {
			mesh    = p.mesh,
			xform   = linalg.matrix4_translate_f32(off) * p.xform,
			opacity = 0.34 if p.cutter else 1,
			outline = 1 if on || b.hover == i32(i) else 0,
			glow    = 0.8 if on else 0,
		}
		if p.cutter {
			item.tint = {0.92, 0.93, 0.95, 0.75}
		}
		append(&b.items, item)
	}
}

@(private)
burst_input :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, view: ^ui.View) {
	b := &v.burst
	zoom := view.zoom
	if view.hovered && c.input.wheel.y != 0 && c.input.mods & {.Ctrl, .Super} == {} {
		zoom /= math.exp(-c.input.wheel.y * 0.0018)
		b.amount = clamp(b.amount + c.input.wheel.y * 0.0012, 0, 1)
		c.moving = true
	}
	if view.gesture {
		orbit_drag(&b.eye, view, zoom, true)
		c.moving = true
	}
	if view.hovered && !view.held || view.clicked || view.double_clicked {
		aim := Aim{view.mouse, b.size, b.eye.camera, b.open.x, true}
		if aim != b.aim || int(b.hover) >= len(b.pieces) {
			b.aim = aim
			b.hover = burst_pick(b, b.eye.camera, {0, 0, b.size.x, b.size.y}, view.mouse)
		}
		if b.hover >= 0 {
			act.hover = b.pieces[b.hover].node
			c.cursor = .Hand
		}
	} else {
		b.hover = -1
		b.aim = {}
	}
	if view.double_clicked {
		if b.hover >= 0 {
			burst_enter(v, b.pieces[b.hover].node)
			b.hover = -1
		} else {
			burst_fit(b)
		}
		c.moving = true
	} else if view.clicked {
		if b.hover >= 0 {
			pick(c, v, act, b.pieces[b.hover].node)
		} else if len(s.selection) > 0 {
			pick(c, v, act, core.NONE_NODE)
		}
	}
}

@(private)
draw_dashes :: proc(c: ^ui.Ctx, a, b: core.Vec2, col: core.Color, dash: f32 = 4) {
	d := b - a
	n := math.sqrt(d.x * d.x + d.y * d.y)
	if n < 1 || n > 1e5 {
		return
	}
	u := d / n
	step := max(dash, n / 200)
	for x := f32(0); x < n; x += step * 2 {
		ui.draw_line(c, a + u * x, a + u * min(x + step, n), col)
	}
}

@(private)
burst_lines :: proc(c: ^ui.Ctx, b: ^Burst, s: ^core.Session) {
	if b.open.x < 0.02 {
		return
	}
	rect := core.Vec4{0, 0, b.size.x, b.size.y}
	fade := clamp(b.open.x * 4, 0, 1)
	comps := 0
	for &p in b.pieces {
		comps += 1 if p.comp else 0
	}
	for &p, i in b.pieces {
		if p.push == {} {
			continue
		}
		home := box_mid(p.box)
		from := home
		if p.comp && p.owner >= 0 {
			from += burst_offset(&b.pieces[p.owner], b.open.x)
			from -= linalg.normalize0(p.xform[2].xyz) * linalg.length(p.box.max - p.box.min) * 0.1
		}
		a, ok_a := gfx.camera_project(b.eye.camera, rect, from)
		q, ok_b := gfx.camera_project(b.eye.camera, rect, home + burst_offset(&p, b.open.x))
		if !ok_a || !ok_b {
			continue
		}
		on := b.hover == i32(i) || is_picked(s, p.node)
		col := c.theme.accent if on else ui.with_alpha(c.theme.muted, (0.28 if p.comp && comps > 24 else 0.5) * fade)
		draw_dashes(c, a, q, col)
	}
}

place_tags :: proc(tags: []Tag, top, bottom, step: f32) {
	slice.sort_by(tags, proc(a, b: Tag) -> bool {
		if a.at.y != b.at.y {
			return a.at.y < b.at.y
		}
		return a.piece < b.piece
	})
	last := top - step
	for &g in tags {
		g.y = max(g.at.y, last + step)
		last = g.y
	}
	limit := bottom
	#reverse for &g in tags {
		g.y = min(g.y, limit)
		limit = g.y - step
	}
}

@(private)
burst_labels :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action) {
	b := &v.burst
	t := &v.tree
	clear(&b.tags)
	if len(b.pieces) == 0 {
		return
	}
	rect := core.Vec4{0, 0, b.size.x, b.size.y}
	narrow := b.size.x < 720
	style := ui.text_style(c, .Small)
	step := f32(22)
	top := f32(64)
	bottom := b.size.y - 96 - v.inset.w
	room := int(max((bottom - top) / step, 0))
	lo, hi := b.size.x, f32(0)
	for &p, i in b.pieces {
		for k in 0 ..< 8 {
			q := core.Vec3{p.box.max.x if k & 1 != 0 else p.box.min.x, p.box.max.y if k & 2 != 0 else p.box.min.y, p.box.max.z if k & 4 != 0 else p.box.min.z}
			if corner, seen := gfx.camera_project(b.eye.camera, rect, q + burst_offset(&p, b.open.x)); seen {
				lo = min(lo, corner.x)
				hi = max(hi, corner.x)
			}
		}
		at, ok := gfx.camera_project(b.eye.camera, rect, box_mid(p.box) + burst_offset(&p, b.open.x))
		if !ok || at.x < 0 || at.y < 0 || at.x > b.size.x || at.y > b.size.y {
			continue
		}
		on := b.hover == i32(i) || is_picked(s, p.node)
		rank := (p.volume if p.volume < 1e30 else 1e30) * (0.02 if p.comp else 1)
		if on {
			rank = math.F32_MAX
		}
		append(&b.tags, Tag{piece = i32(i), at = at, rank = rank, left = at.x < b.size.x * 0.5})
	}
	slice.sort_by(b.tags[:], proc(a, b: Tag) -> bool {
		if a.left != b.left {
			return a.left
		}
		if a.rank != b.rank {
			return a.rank > b.rank
		}
		return a.piece < b.piece
	})
	most := min(room, 5 if narrow else 14)
	split := len(b.tags)
	for g, i in b.tags {
		if !g.left {
			split = i
			break
		}
	}
	sides := [2][]Tag{b.tags[:split], b.tags[split:]}
	for list, k in sides {
		side := list[:min(len(list), most)]
		place_tags(side, top, bottom, step)
		widest := f32(0)
		for &g in side {
			p := &b.pieces[g.piece]
			name := t.items[p.item].title if p.item >= 0 else "model"
			if p.part >= 0 && s.scene != nil && int(p.part) < len(s.scene.parts) {
				name = s.scene.parts[p.part].name
			}
			widest = max(widest, min(ui.measure(c, name, style), 92 if narrow else 180))
		}
		for &g in side {
			p := &b.pieces[g.piece]
			name := t.items[p.item].title if p.item >= 0 else "model"
			if p.part >= 0 && s.scene != nil && int(p.part) < len(s.scene.parts) {
				name = s.scene.parts[p.part].name
			}
			name = ui.keep_text(c, name)
			g.w = min(ui.measure(c, name, style), 92 if narrow else 180)
			margin := f32(10) if narrow else 24
			x := max(lo - 44 - g.w, margin + v.inset.x)
			if k == 1 {
				x = min(hi + 44, b.size.x - margin - v.inset.z - widest)
			}
			on := b.hover == g.piece || is_picked(s, p.node)
			fade := clamp(b.open.x * 3, 0.35, 1)
			col := c.theme.accent if on else ui.with_alpha(c.theme.text, 0.86 * fade)
			line := c.theme.accent if on else ui.with_alpha(c.theme.muted, 0.42 * fade)
			box := core.Vec4{x, g.y - 10, g.w, 20}
			start := core.Vec2{x + g.w + 7, g.y} if k == 0 else core.Vec2{x - 7, g.y}
			elbow := core.Vec2{start.x + (18 if k == 0 else -18), g.y}
			ui.draw_line(c, start, elbow, line)
			ui.draw_line(c, elbow, g.at, line)
			ui.draw_disc(c, g.at, 2, line)
			ui.draw_text_in(c, name, box, style, col)
		}
	}
}

@(private)
burst_tools :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action) {
	b := &v.burst
	t := &v.tree
	narrow := b.size.x < 720
	clear(&b.trail)
	for q := item_of(t, b.level) if b.level != core.ROOT else -1; q >= 0; q = t.items[q].parent {
		append(&b.trail, t.items[q].node)
	}
	slice.reverse(b.trail[:])
	if ui.row(c, {at = ui.at_parent({0, 0}, {10 + v.inset.x, 10}), align = .Center, gap = 2, flags = {.Block, .Snap}}, "trail") {
		if ui.button(c, "Model", .Ghost, on = b.level == core.ROOT) && b.level != core.ROOT {
			burst_enter(v, core.ROOT)
		}
		for id, i in b.trail {
			at := item_of(t, id)
			if at < 0 || narrow && i + 1 < len(b.trail) && i > 0 {
				continue
			}
			if ui.scope(c, i) {
				ui.icon_label(c, .Chevron_Right, c.theme.line, 12)
				if ui.button(c, t.items[at].title, .Ghost, on = i + 1 == len(b.trail)) && i + 1 < len(b.trail) {
					burst_enter(v, id)
					break
				}
			}
		}
	}
	if ui.glass(c, {w = ui.px(min(b.size.x - 20, 460)), at = ui.at_parent({0.5, 1}, {0, -16 - v.inset.w}), pad = {10, 4, 10, 4}, gap = 8, align = .Center, flags = {.Block}}, .Row, "tools") {
		if ui.icon_button(c, "whole", .Cube, tip = "Put together") {
			b.amount = 0
		}
		shown := b.amount * 100
		if ui.slider(c, "Explode", &shown, 0, 100, 1, "%") {
			b.amount = shown / 100
		}
		if ui.icon_button(c, "apart", .Explode, tip = "Pull apart") {
			b.amount = 1
		}
		if ui.icon_button(c, "fit", .Target, tip = "Show everything") {
			burst_fit(b)
			c.moving = true
		}
	}
}
