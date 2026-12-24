package lang

import "base:runtime"
import "core:math/linalg"
import "z:core"

Node_Tape :: struct {
	node:  core.Node_Id,
	hash:  u64,
	tape:  core.Tape,
	xform: core.Mat4,
	part:  core.Node_Id,
}

@(private)
SKETCH_HALF :: 0.5

@(private)
Sketch_Frame :: struct {
	xf:     Xform,
	warped: bool,
}

@(private)
Want :: enum u8 {
	No,
	Wanted,
	Path,
	Wanted_Path,
	Done,
}

@(private)
Capture :: struct {
	marks:     []Want,
	out:       [dynamic]Node_Tape,
	builders:  [dynamic]int,
	open:      [dynamic]bool,
	first:     int,
	reveal:    bool,
	materials: []core.Material,
	allocator: runtime.Allocator,
}

node_tapes :: proc(d: ^core.Document, want: []core.Node_Id, allocator := context.allocator) -> []Node_Tape {
	scratch := context.allocator
	c := Capture {
		marks     = make([]Want, len(d.nodes), scratch),
		allocator = allocator,
	}
	c.out = make([dynamic]Node_Tape, 0, len(want), allocator)
	c.builders.allocator = scratch
	c.open.allocator = scratch
	defer {
		delete(c.marks, scratch)
		delete(c.builders)
		delete(c.open)
	}
	any := false
	for id in want {
		if id != core.NONE_NODE && int(id) < len(d.nodes) && .Dead not_in d.nodes[id].flags {
			c.marks[id] = .Wanted
			any = true
		}
	}
	if !any {
		return c.out[:]
	}
	scene := run(d, scratch, &c)
	defer scene_free(scene)
	if scene == nil {
		return c.out[:]
	}
	if mark_hidden_paths(d, want, c.marks) {
		c.first = len(c.out)
		c.reveal = true
		c.materials = scene.materials[:]
		again := run(d, scratch, &c)
		scene_free(again)
		c.reveal = false
		for &t in c.out[c.first:] {
			for p in scene.parts {
				if p.node == t.part {
					t.xform = p.xform
					break
				}
			}
		}
	}
	return c.out[:]
}

@(private)
is_concealed :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	at := id
	for _ in 0 ..< len(d.nodes) {
		if at == core.NONE_NODE {
			break
		}
		if .Hidden in d.nodes[at].flags {
			return true
		}
		at = d.nodes[at].parent
	}
	return false
}

@(private)
mark_hidden_paths :: proc(d: ^core.Document, want: []core.Node_Id, marks: []Want) -> (any: bool) {
	for id in want {
		if int(id) < len(marks) && marks[id] == .Wanted && !is_concealed(d, id) {
			marks[id] = .Done
		}
	}
	for id in want {
		if int(id) >= len(marks) || marks[id] != .Wanted && marks[id] != .Wanted_Path {
			continue
		}
		any = true
		at := id
		for _ in 0 ..< len(marks) {
			if at == core.NONE_NODE {
				break
			}
			#partial switch marks[at] {
			case .No, .Done:
				marks[at] = .Path
			case .Wanted:
				marks[at] = .Wanted_Path
			}
			at = d.nodes[at].parent
		}
	}
	return
}

@(private)
revealed :: #force_inline proc(e: ^Eval, id: core.Node_Id) -> bool {
	return e.capture != nil && e.capture.reveal && (e.capture.marks[id] == .Path || e.capture.marks[id] == .Wanted_Path)
}

@(private)
is_wanted :: #force_inline proc(c: ^Capture, id: core.Node_Id) -> bool {
	return c.marks[id] == .Wanted || c.marks[id] == .Wanted_Path
}

@(private)
capture_defs :: proc(e: ^Eval) {
	outer := e.b
	defer e.b = outer
	c := e.capture
	d := e.d
	for i in 0 ..< len(d.nodes) {
		if d.nodes[i].kind != .Def || .Dead in d.nodes[i].flags {
			continue
		}
		def := core.Node_Id(i)
		for sketch in ([2]bool{false, true}) {
			if e.halted || !wants_inside(d, c, def) {
				break
			}
			b: Builder
			builder_begin(e, &b, UNIT)
			e.b = &b
			frame := Frame {
				xf   = UNIT,
				half = SKETCH_HALF,
			}
			flat := Sketch_Frame {
				xf = UNIT,
			}
			use := Use_Frame {
				def = def,
				env = -1,
			}
			e.scopes += 1
			e.depth = 0
			e.env = -1
			ctx := Ctx {
				sketch = sketch,
				in_def = true,
				use    = &use,
				scope  = e.scopes,
				flat   = &flat,
				half   = SKETCH_HALF,
			}
			shape := emit_children(e, def, &frame, &ctx, 0)
			if is_wanted(c, def) {
				capture(e, def, shape, &ctx)
			}
			capture_part(e, &b, shape, core.ROOT, xform_mat4(UNIT))
			resize(&e.instrs, b.first_instr)
			resize(&e.params, b.first_param)
		}
	}
}

@(private)
wants_inside :: proc(d: ^core.Document, c: ^Capture, def: core.Node_Id) -> bool {
	at := def
	for _ in 0 ..< len(d.nodes) {
		if is_wanted(c, at) {
			return true
		}
		if d.nodes[at].first_child != core.NONE_NODE {
			at = d.nodes[at].first_child
			continue
		}
		for at != def && d.nodes[at].next == core.NONE_NODE {
			at = d.nodes[at].parent
		}
		if at == def {
			return false
		}
		at = d.nodes[at].next
	}
	return false
}

@(private)
capture_part :: proc(e: ^Eval, b: ^Builder, shape: Shape, node: core.Node_Id, xform: core.Mat4) {
	c := e.capture
	if c == nil {
		return
	}
	for &t, i in c.out {
		if i < c.first || c.builders[i] != b.serial {
			continue
		}
		t.part = node
		t.xform = xform
		if c.open[i] {
			close_tape(&t, shape, c.allocator)
		}
	}
}

@(private)
capture_joints :: proc(e: ^Eval) {
	for &t, i in e.capture.out {
		if i < e.capture.first {
			continue
		}
		at := -1
		for index, k in e.part_builders {
			if index == e.capture.builders[i] {
				at = k
			}
		}
		if at >= 0 {
			t.xform = e.scene.parts[at].xform
		}
	}
}

@(private)
Reg_Map :: struct {
	seen: [512]bool,
	to:   [512]u16,
	used: int,
}

@(private)
reg_named :: proc(m: ^Reg_Map, reg: u16) -> u16 {
	if !m.seen[reg] {
		m.seen[reg] = true
		m.to[reg] = u16(m.used)
		m.used += 1
	}
	return m.to[reg]
}

@(private)
is_point_op :: #force_inline proc(op: core.Tape_Op) -> bool {
	return op >= .Point_Rigid && op <= .Point_Mirror
}

@(private)
is_leaf_op :: #force_inline proc(op: core.Tape_Op) -> bool {
	return op >= .Box && op <= .Star2
}

@(private)
is_pair_op :: #force_inline proc(op: core.Tape_Op) -> bool {
	return op == .Union || op == .Subtract || op == .Intersect
}

@(private)
capture :: proc(e: ^Eval, id: core.Node_Id, shape: Shape, ctx: ^Ctx) {
	c := e.capture
	if !shape.some || e.halted || box_empty(shape.box) || ctx.sketch && ctx.flat == nil {
		return
	}
	body := e.instrs[e.b.first_instr:]
	params := e.params[e.b.first_param:]
	keep := make([]bool, len(body), context.allocator)
	defer delete(keep, context.allocator)
	points, dists: [512]bool
	dists[shape.reg] = true
	count, numbers := 0, 0
	#reverse for &x, i in body {
		live := points[x.out] if is_point_op(x.op) else dists[x.out]
		if !live {
			continue
		}
		keep[i] = true
		count += 1
		numbers += param_count(body, params, i)
		if is_point_op(x.op) {
			points[x.out] = false
			points[x.a] = true
			if ctx.sketch && (x.op == .Point_Revolve || x.op == .Point_Extrude) {
				numbers += 12
			}
			continue
		}
		dists[x.out] = false
		if is_leaf_op(x.op) {
			points[x.a] = true
			continue
		}
		dists[x.a] = true
		if is_pair_op(x.op) {
			dists[x.b] = true
		} else if x.op == .Extrude_Cap {
			points[x.b] = true
		}
	}
	if count == 0 {
		return
	}
	extra := 1 if ctx.sketch else 0
	t := Node_Tape {
		node  = id,
		part  = core.ROOT,
		xform = xform_mat4(e.b.world),
	}
	instrs := make([dynamic]core.Instr, 0, count + extra, c.allocator)
	values := make([dynamic]f32, 0, numbers + extra, c.allocator)
	rename_point, rename_dist: Reg_Map
	reg_named(&rename_point, 0)
	slab: u16
	for x, i in body {
		if !keep[i] {
			continue
		}
		y := x
		y.param = u32(len(values))
		if y.material != 0 && c.materials != nil {
			y.material = same_material(e, c.materials, y.material)
		}
		own := params[x.param:][:param_count(body, params, i)]
		if is_point_op(x.op) {
			y.a = reg_named(&rename_point, x.a)
			y.out = reg_named(&rename_point, x.out)
			if ctx.sketch && (x.op == .Point_Revolve || x.op == .Point_Extrude) {
				y.op = .Point_Rigid
				if x.op == .Point_Revolve {
					append(&values, 1, 0, 0, 0, 0, 1, 0, -1, 0, -own[0], 0, 0)
				} else {
					append(&values, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)
				}
				append(&instrs, y)
				continue
			}
		} else if is_leaf_op(x.op) {
			y.a = reg_named(&rename_point, x.a)
			y.out = reg_named(&rename_dist, x.out)
			slab = y.a
		} else {
			y.a = reg_named(&rename_dist, x.a)
			if is_pair_op(x.op) {
				y.b = reg_named(&rename_dist, x.b)
			} else if x.op == .Extrude_Cap {
				y.b = reg_named(&rename_point, x.b)
			}
			y.out = reg_named(&rename_dist, x.out)
		}
		append(&values, ..own)
		append(&instrs, y)
	}
	box := shape.box
	if ctx.sketch {
		out := reg_named(&rename_dist, shape.reg)
		append(&instrs, core.Instr{op = .Extrude_Cap, out = out, a = out, b = slab, param = u32(len(values)), node = id})
		append(&values, SKETCH_HALF)
		box = sketch_box(ctx.flat, box, ctx.half)
	}
	t.tape = {
		instrs     = instrs[:],
		params     = values[:],
		point_regs = rename_point.used,
		dist_regs  = rename_dist.used,
		lipschitz  = f32(max(1, shape.lip)),
	}
	open := false
	for i in 0 ..< 3 {
		open ||= box.lo[i] < -MAX_LENGTH || box.hi[i] > MAX_LENGTH
		t.tape.bounds.min[i] = f32(max(box.lo[i], -FAR))
		t.tape.bounds.max[i] = f32(min(box.hi[i], FAR))
	}
	t.hash = shape_hash(&t.tape)
	append(&c.out, t)
	append(&c.builders, e.b.serial)
	append(&c.open, open)
	c.marks[id] = .Done
}

@(private)
param_count :: #force_inline proc(body: []core.Instr, params: []f32, i: int) -> int {
	end := int(body[i + 1].param) if i + 1 < len(body) else len(params)
	return end - int(body[i].param)
}

@(private)
sketch_box :: proc(flat: ^Sketch_Frame, box: Box3, half: f64) -> Box3 {
	if flat.warped {
		out := box
		out.lo.z, out.hi.z = -SKETCH_HALF, SKETCH_HALF
		return box_turned(&flat.xf, out)
	}
	n := axis_z(&flat.xf)
	thin := V3{abs(n.x), abs(n.y), abs(n.z)} * (half - SKETCH_HALF)
	return {box.lo + thin, box.hi - thin}
}

@(private)
same_material :: proc(e: ^Eval, known: []core.Material, id: core.Material_Id) -> core.Material_Id {
	m := e.scene.materials[id]
	if int(id) < len(known) && known[id] == m {
		return id
	}
	named := core.Material_Id(0)
	for k, i in known {
		if k == m {
			return core.Material_Id(i)
		}
		if k.name == m.name {
			named = core.Material_Id(i)
		}
	}
	return named
}

@(private)
shape_hash :: proc(t: ^core.Tape) -> u64 {
	h := FNV_SEED
	for x in t.instrs {
		words := [3]u64 {
			u64(x.op) | u64(x.material) << 8 | u64(x.out) << 24 | u64(x.a) << 40,
			u64(x.b) | u64(x.count) << 16 | u64(x.param) << 32,
			0,
		}
		h = hash_bytes(h, raw_bytes(words[:2]))
	}
	return hash_bytes(h, raw_bytes(t.params))
}

@(private)
close_tape :: proc(t: ^Node_Tape, shape: Shape, allocator: runtime.Allocator) {
	limit := box_center({}, 50)
	if shape.some && !box_empty(shape.box) {
		limit = shape.box
		for i in 0 ..< 3 {
			if limit.lo[i] < -MAX_LENGTH || limit.hi[i] > MAX_LENGTH {
				limit.lo[i], limit.hi[i] = max(limit.lo[i], -500), min(limit.hi[i], 500)
			}
		}
		limit = box_grow(limit, 1 + 0.05 * linalg.length(limit.hi - limit.lo))
	}
	box: Box3
	for i in 0 ..< 3 {
		box.lo[i], box.hi[i] = f64(t.tape.bounds.min[i]), f64(t.tape.bounds.max[i])
	}
	center, half := (limit.lo + limit.hi) * 0.5, (limit.hi - limit.lo) * 0.5
	n, m := len(t.tape.instrs), len(t.tape.params)
	last := t.tape.instrs[n - 1]
	instrs := make([]core.Instr, n + 3, allocator)
	params := make([]f32, m + 17, allocator)
	copy(instrs, t.tape.instrs)
	copy(params, t.tape.params)
	delete(t.tape.instrs, allocator)
	delete(t.tape.params, allocator)
	p, r := u16(t.tape.point_regs), u16(t.tape.dist_regs)
	material := core.Material_Id(0)
	for x in instrs[:n] {
		material = x.material if is_leaf_op(x.op) else material
	}
	instrs[n] = {op = .Point_Rigid, out = p, param = u32(m), node = t.node}
	instrs[n + 1] = {op = .Box, material = material, out = r, a = p, param = u32(m + 12), node = t.node}
	instrs[n + 2] = {op = .Intersect, out = last.out, a = last.out, b = r, param = u32(m + 16), node = t.node}
	extra := [17]f32{1, 0, 0, 0, 1, 0, 0, 0, 1, f32(-center.x), f32(-center.y), f32(-center.z), f32(half.x), f32(half.y), f32(half.z), 0, 0}
	copy(params[m:], extra[:])
	box = box_meet(box, limit)
	for i in 0 ..< 3 {
		t.tape.bounds.min[i], t.tape.bounds.max[i] = f32(box.lo[i]), f32(box.hi[i])
	}
	t.tape.instrs, t.tape.params = instrs, params
	t.tape.point_regs += 1
	t.tape.dist_regs += 1
	t.hash = shape_hash(&t.tape)
}
