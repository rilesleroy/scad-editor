package views

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:time"
import "z:core"
import "z:ecad"
import "z:gfx"
import "z:lang"
import "z:sdf"
import "z:ui"

MAX_SLOTS :: 256 when ODIN_ARCH == .wasm32 else 640
SLOT_IDS :: u64(0x5649_4557_0000_0000)
ASK_LIMIT :: 48
THUMB_CELLS :: 44
WEB :: ODIN_ARCH == .wasm32
FINE_CELLS :: 88
MESH_BUDGET :: 4.0

Body_State :: enum u8 {
	Unknown,
	Asked,
	Known,
	Missing,
}

Body :: struct {
	version: u32,
	state:   Body_State,
	hash:    u64,
	tape:    core.Tape,
	xform:   core.Mat4,
	part:    core.Node_Id,
	slot:    i32,
	slot_hash: u64,
}

Slot :: struct {
	hash:   u64,
	stamp:  u32,
	ready:  bool,
	empty:  bool,
	bounds: core.Aabb,
	volume: f64,
	area:   f64,
	mass:   f64,
	center: [3]f64,
	tris:   int,
}

Job :: struct {
	key:  u64,
	hash: u64,
	fine: bool,
	part: i32,
}

Shown :: struct {
	mesh:   u64,
	bounds: core.Aabb,
	xform:  core.Mat4,
	part:   core.Node_Id,
	exact:  bool,
	none:   bool,
}

Shots :: struct {
	bodies:  map[u64]Body,
	index:   map[u64]i32,
	slots:   [dynamic]Slot,
	ask:     [dynamic]core.Node_Id,
	ask_key: [dynamic]u64,
	queue:   [dynamic]Job,
	mesher:  sdf.Mesher,
	active:  Job,
	busy:    bool,
	frame:   u32,
	version: u32,
	budget:  f64,
	arena:   virtual.Arena,
	made:    int,
}

@(private)
shots_init :: proc(q: ^Shots) {
	q.bodies = make(map[u64]Body)
	q.index = make(map[u64]i32)
	q.slots.allocator = context.allocator
	q.ask.allocator = context.allocator
	q.ask_key.allocator = context.allocator
	q.queue.allocator = context.allocator
	q.budget = MESH_BUDGET
	sdf.mesher_init(&q.mesher)
}

@(private)
shots_free :: proc(q: ^Shots) {
	sdf.mesher_free(&q.mesher)
	delete(q.bodies)
	delete(q.index)
	delete(q.slots)
	delete(q.ask)
	delete(q.ask_key)
	delete(q.queue)
	virtual.arena_destroy(&q.arena)
}

@(private)
shots_begin :: proc(v: ^State, s: ^core.Session, env: Env) {
	q := &v.shots
	q.frame += 1
	clear(&q.ask)
	clear(&q.ask_key)
	clear(&q.queue)
	if q.version == v.tree.version {
		return
	}
	q.version = v.tree.version
	virtual.arena_free_all(&q.arena)
	for moved in v.tree.carried {
		if b, ok := q.bodies[moved.from]; ok {
			q.bodies[moved.to] = b
			delete_key(&q.bodies, moved.from)
		}
	}
	if len(q.bodies) > 2 * len(v.tree.items) + 512 {
		for key in q.bodies {
			if key not_in v.tree.index {
				append(&q.ask_key, key)
			}
		}
		for key in q.ask_key {
			delete_key(&q.bodies, key)
		}
		clear(&q.ask_key)
	}
}

@(private)
has_body :: proc(k: core.Kind) -> bool {
	#partial switch k {
	case .Param, .Let, .Material, .Check, .Joint, .Net, .Trace, .Via, .Zone, .Hole, .Source, .Probe, .None, .Root, .Children:
		return false
	}
	return true
}

@(private)
shot_want :: proc(v: ^State, s: ^core.Session, at: i32, fine := false) -> (out: Shown) {
	q := &v.shots
	it := &v.tree.items[at]
	if !has_body(it.kind) {
		out.none = true
		return
	}
	b := q.bodies[it.key] or_else Body{slot = -1}
	if b.version != v.tree.version {
		b.version = v.tree.version
		b.state = .Unknown
		b.tape = {}
	}
	if b.state == .Unknown {
		learn_body(v, s, it, &b)
	}
	switch b.state {
	case .Unknown:
		if len(q.ask) < ASK_LIMIT {
			append(&q.ask, it.node)
			append(&q.ask_key, it.key)
		}
	case .Known:
		h := mix_key(b.hash, 0xF1 if fine else 0x7A)
		slot, found := q.index[h]
		if !found && !fine {
			slot, found = q.index[mix_key(b.hash, 0xF1)]
		}
		if found && q.slots[slot].ready {
			b.slot = slot
			b.slot_hash = q.slots[slot].hash
			out.exact = true
		} else if len(q.queue) < 256 {
			append(&q.queue, Job{it.key, h, fine, -1})
		}
	case .Asked, .Missing:
		out.none = b.state == .Missing
	}
	if !out.none && b.slot >= 0 && int(b.slot) < len(q.slots) && q.slots[b.slot].hash == b.slot_hash && q.slots[b.slot].ready {
		k := &q.slots[b.slot]
		k.stamp = q.frame
		if k.empty {
			out.none = true
		} else {
			out.mesh = SLOT_IDS + u64(b.slot)
			out.bounds = k.bounds
		}
	}
	out.xform = b.xform
	out.part = b.part
	q.bodies[it.key] = b
	return
}

part_mesh :: proc(v: ^State, s: ^core.Session, env: Env, part: int) -> u64 {
	p := &s.scene.parts[part]
	if env.mesh_of != nil {
		if id := env.mesh_of(p.hash); id != 0 {
			return id
		}
	}
	q := &v.shots
	h := mix_key(p.hash, 0xFA57)
	if at, found := q.index[h]; found {
		k := &q.slots[at]
		k.stamp = q.frame
		return 0 if k.empty else SLOT_IDS + u64(at)
	}
	if len(q.queue) < 256 {
		append(&q.queue, Job{0, h, false, i32(part)})
	}
	return 0
}

@(private)
slot_of :: proc(v: ^State, at: i32, fine: bool) -> ^Slot {
	b, ok := v.shots.bodies[v.tree.items[at].key]
	if !ok || b.state != .Known {
		return nil
	}
	slot, found := v.shots.index[mix_key(b.hash, 0xF1 if fine else 0x7A)]
	if !found || !v.shots.slots[slot].ready {
		return nil
	}
	return &v.shots.slots[slot]
}

@(private)
learn_body :: proc(v: ^State, s: ^core.Session, it: ^Item, b: ^Body) {
	if s.scene == nil {
		b.state = .Missing
		return
	}
	if it.part >= 0 && int(it.part) < len(s.scene.parts) {
		p := &s.scene.parts[it.part]
		b.hash = p.hash
		b.tape = p.tape
		b.xform = p.xform
		b.part = p.node
		b.state = .Known
		if it.kind == .Comp && it.board >= 0 && it.comp >= 0 {
			board := &s.scene.boards[it.board]
			b.hash = mix_key(b.hash, text_key(board.comps[it.comp].footprint) ~ u64(board.mask) << 32)
		}
	}
	if it.kind == .Part && b.state == .Unknown || it.kind == .Comp && it.part < 0 {
		b.state = .Missing
	}
}

@(private)
thicken :: proc(t: ^core.Tape) {
	n := len(t.instrs)
	if n == 0 || t.instrs[n - 1].op != .Extrude_Cap || int(t.instrs[n - 1].param) != len(t.params) - 1 {
		return
	}
	size := t.bounds.max - t.bounds.min
	thin := 0
	for k in 1 ..< 3 {
		if size[k] < size[thin] {
			thin = k
		}
	}
	half := max(size.x, size.y, size.z) * 0.02
	last := &t.params[len(t.params) - 1]
	if !(half > last^) || !(half < 1e7) {
		return
	}
	last^ = half
	mid := (t.bounds.min[thin] + t.bounds.max[thin]) * 0.5
	t.bounds.min[thin] = mid - half
	t.bounds.max[thin] = mid + half
}

@(private)
ask_tapes :: proc(v: ^State, s: ^core.Session) {
	q := &v.shots
	got := lang.node_tapes(&s.doc, q.ask[:], virtual.arena_allocator(&q.arena))
	for key in q.ask_key {
		b := q.bodies[key]
		b.state = .Missing
		q.bodies[key] = b
	}
	for g in got {
		at := item_of(&v.tree, g.node)
		if at < 0 {
			continue
		}
		b := q.bodies[v.tree.items[at].key]
		b.state = .Known
		b.hash = g.hash
		b.tape = g.tape
		thicken(&b.tape)
		b.xform = g.xform
		b.part = g.part
		q.bodies[v.tree.items[at].key] = b
	}
}

@(private)
shots_end :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env) {
	q := &v.shots
	if len(q.ask) > 0 {
		ask_tapes(v, s)
		c.moving = true
	}
	if !q.busy && len(q.queue) == 0 {
		return
	}
	start := time.tick_now()
	next := 0
	landed := false
	for {
		left := q.budget - time.duration_milliseconds(time.tick_since(start))
		if left <= 0 {
			break
		}
		if !q.busy {
			for next < len(q.queue) && (q.queue[next].hash in q.index) {
				next += 1
			}
			if next >= len(q.queue) {
				break
			}
			job := q.queue[next]
			next += 1
			job_start(v, s, env, job)
			continue
		}
		if sdf.mesh_step(&q.mesher, left) {
			q.busy = false
			m := sdf.mesh_result(&q.mesher)
			job_finish(v, s, env, m)
			landed = true
		}
	}
	if q.busy || landed || next < len(q.queue) {
		c.moving = true
	}
}

fine_cells :: proc(scene: ^core.Scene, p: ^core.Part_Out) -> int {
	if p.kind == .Component {
		return 56 when WEB else 80
	}
	solid := 0
	for &q in scene.parts {
		if q.kind != .Component && len(q.tape.instrs) > 0 {
			solid += 1
		}
	}
	when WEB {
		return 128 if solid <= 2 else 88
	} else {
		return 192 if solid <= 2 else (160 if solid <= 8 else 128)
	}
}

@(private)
job_start :: proc(v: ^State, s: ^core.Session, env: Env, job: Job) {
	q := &v.shots
	q.active = job
	if job.part >= 0 {
		p := &s.scene.parts[job.part]
		size := p.tape.bounds.max - p.tape.bounds.min
		long := max(size.x, size.y, size.z)
		if p.kind == .Board && p.board >= 0 && p.board < len(s.scene.boards) {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			m := ecad.board_mesh(&s.scene.boards[p.board], -1)
			defer core.mesh_destroy(&m)
			store_mesh(v, s, env, &m, 0)
			return
		}
		if len(p.tape.instrs) == 0 || !(long > 0) || long > 1e7 {
			m: core.Mesh
			store_mesh(v, s, env, &m, 0)
			return
		}
		sdf.mesh_begin(&q.mesher, &p.tape, {cell = sdf.auto_cell(p.tape.bounds, fine_cells(s.scene, p)), threads = 1})
		q.busy = true
		return
	}
	at, found := v.tree.index[job.key]
	if !found {
		return
	}
	it := &v.tree.items[at]
	b := q.bodies[job.key]
	if it.kind == .Board && it.board >= 0 {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		m := ecad.board_mesh(&s.scene.boards[it.board], -1)
		defer core.mesh_destroy(&m)
		store_mesh(v, s, env, &m, 0)
		return
	}
	size := b.tape.bounds.max - b.tape.bounds.min
	long := max(size.x, size.y, size.z)
	if len(b.tape.instrs) == 0 || !(long > 0) || long > 1e7 {
		m: core.Mesh
		store_mesh(v, s, env, &m, 0)
		return
	}
	cell := sdf.auto_cell(b.tape.bounds, FINE_CELLS if job.fine else THUMB_CELLS)
	sdf.mesh_begin(&q.mesher, &b.tape, {cell = cell, threads = 1, no_refine = !job.fine})
	q.busy = true
}

@(private)
job_finish :: proc(v: ^State, s: ^core.Session, env: Env, m: ^core.Mesh) {
	at, found := v.tree.index[v.shots.active.key]
	if found && v.shots.active.part < 0 {
		it := &v.tree.items[at]
		if it.kind == .Comp && it.board >= 0 && it.comp >= 0 {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			coupon := coupon_mesh(&s.scene.boards[it.board], int(it.comp), m)
			defer core.mesh_destroy(&coupon)
			store_mesh(v, s, env, &coupon, 0)
			return
		}
	}
	density := f32(0)
	if len(m.vertices) > 0 && s.scene != nil {
		id := int(m.vertices[len(m.vertices) / 2].material)
		if id < len(s.scene.materials) {
			density = s.scene.materials[id].density
		}
	}
	store_mesh(v, s, env, m, density)
}

@(private)
store_mesh :: proc(v: ^State, s: ^core.Session, env: Env, m: ^core.Mesh, density: f32) {
	q := &v.shots
	at := i32(-1)
	if len(q.slots) < MAX_SLOTS {
		at = i32(len(q.slots))
		append(&q.slots, Slot{})
	} else {
		oldest := max(u32)
		for &k, i in q.slots {
			if k.stamp < oldest {
				oldest = k.stamp
				at = i32(i)
			}
		}
		delete_key(&q.index, q.slots[at].hash)
	}
	k := &q.slots[at]
	k^ = {
		hash   = q.active.hash,
		stamp  = q.frame,
		ready  = true,
		empty  = len(m.indices) == 0,
		bounds = m.bounds,
		tris   = len(m.indices) / 3,
	}
	if density > 0 {
		r := sdf.mesher_props(&q.mesher, density, sdf.MEASURE_QUICK)
		k.volume = r.volume
		k.area = r.area
		k.mass = r.mass / 1000
		k.center = r.center
	}
	q.index[k.hash] = at
	q.made += 1
	if !k.empty && env.put_mesh != nil {
		env.put_mesh(SLOT_IDS + u64(at), m)
	}
}

@(private)
coupon_mesh :: proc(b: ^core.Board_Out, comp: int, body: ^core.Mesh) -> core.Mesh {
	from := &b.comps[comp]
	co, si := math.cos(from.rot), math.sin(from.rot)
	half := core.Vec2{}
	mini: core.Board_Out
	mini.xform = 1
	mini.thick = 0.8
	mini.layers = 2
	mini.mask = b.mask
	mini.mask_copper = b.mask_copper
	mini.clearance = b.clearance
	mini.comps = make([dynamic]core.Comp_Out, 0, 1, context.temp_allocator)
	pads := comp_pads(b, from)
	mini.pads = make([dynamic]core.Pad, 0, len(pads), context.temp_allocator)
	for pad in pads {
		p := pad
		d := p.at - from.at
		p.at = {d.x * co + d.y * si, -d.x * si + d.y * co}
		if from.side == .Bottom {
			p.at.x = -p.at.x
		}
		p.rot = 0
		p.net = -1
		p.comp = 0
		p.side = .Top
		half = linalg.max(half, linalg.abs(p.at) + p.size * 0.5)
		append(&mini.pads, p)
	}
	one := from^
	one.name = ""
	one.at = {}
	one.rot = 0
	one.side = .Top
	one.first_pad = 0
	one.pad_count = len(mini.pads)
	append(&mini.comps, one)
	half = linalg.max(half, linalg.max(linalg.abs(body.bounds.min.xy), linalg.abs(body.bounds.max.xy)))
	if len(body.vertices) == 0 && half == {} {
		half = {1, 1}
	}
	edge := max(0.5, 0.12 * max(half.x, half.y))
	mini.size = half * 2 + 2 * edge
	mini.thick = clamp(max(half.x, half.y) * 0.14, 0.1, 0.8)
	mini.radius = edge * 0.6
	m := ecad.board_mesh(&mini, -1)
	place := ecad.comp_xform(&mini, &mini.comps[0])
	base := u32(len(m.vertices))
	reserve(&m.vertices, len(m.vertices) + len(body.vertices))
	reserve(&m.indices, len(m.indices) + len(body.indices))
	for q in body.vertices {
		p := q
		p.pos = (place * core.Vec4{q.pos.x, q.pos.y, q.pos.z, 1}).xyz
		p.normal = (place * core.Vec4{q.normal.x, q.normal.y, q.normal.z, 0}).xyz
		core.aabb_add(&m.bounds, p.pos)
		append(&m.vertices, p)
	}
	for i in body.indices {
		append(&m.indices, i + base)
	}
	return m
}

THUMB_YAW :: f32(-1.02)
THUMB_PITCH :: f32(0.56)

@(private)
thumb_camera :: proc(height: f32) -> core.Camera {
	k := core.Camera {
		yaw   = THUMB_YAW,
		pitch = THUMB_PITCH,
		fov   = gfx.DEFAULT_FOV,
		ortho = true,
	}
	k.distance = height * 0.5 / math.tan(gfx.DEFAULT_FOV * 0.5)
	return k
}

@(private)
thumb_item :: proc(shown: ^Shown, center, room: core.Vec2) -> core.Draw_Item {
	_, right, up := gfx.camera_basis({yaw = THUMB_YAW, pitch = THUMB_PITCH})
	turn := shown.xform
	turn[3] = {0, 0, 0, 1}
	mid := (shown.bounds.min + shown.bounds.max) * 0.5
	half := (shown.bounds.max - shown.bounds.min) * 0.5
	reach: core.Vec2
	for i in 0 ..< 3 {
		axis := turn[i].xyz * half[i]
		reach.x += abs(linalg.dot(axis, right))
		reach.y += abs(linalg.dot(axis, up))
	}
	scale := min(room.x * 0.5 / max(reach.x, 1e-5), room.y * 0.5 / max(reach.y, 1e-5))
	at := right * center.x - up * center.y
	m := linalg.matrix4_translate_f32(at) * linalg.matrix4_scale_f32({scale, scale, scale}) * turn * linalg.matrix4_translate_f32(-mid)
	return {mesh = shown.mesh, xform = m, opacity = 1}
}
