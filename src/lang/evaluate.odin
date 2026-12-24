package lang

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "z:core"

MAX_STEPS :: 400_000
MAX_LOOP :: 20_000
MAX_WALK_DEPTH :: 160
SCENE_BLOCK :: 256 << 10

@(private)
Use_Frame :: struct {
	node:  core.Node_Id,
	def:   core.Node_Id,
	env:   int,
	outer: ^Use_Frame,
	scope: int,
}

@(private)
Ctx :: struct {
	sketch:   bool,
	inside:   bool,
	in_def:   bool,
	material: core.Material_Id,
	board:    ^Board_Build,
	use:      ^Use_Frame,
	scope:    int,
	flat:     ^Sketch_Frame,
	half:     f64,
}

@(private)
Argument :: struct {
	name:  core.Str_Id,
	node:  core.Node_Id,
	value: Value,
	used:  bool,
}

@(private)
Part_Ref :: struct {
	name:  core.Str_Id,
	scope: int,
}

@(private)
Joint_Ref :: struct {
	a:     core.Str_Id,
	b:     core.Str_Id,
	scope: int,
	parts: int,
}

@(private)
Eval :: struct {
	d:          ^core.Document,
	scene:      ^core.Scene,
	arena:      runtime.Allocator,
	slots:      []Slot,
	globals:    [dynamic]Global,
	bindings:   [dynamic]Binding,
	arguments:  [dynamic]Argument,
	diag_keys:  [dynamic]core.Key,
	part_refs:  [dynamic]Part_Ref,
	part_builders: [dynamic]int,
	capture:    ^Capture,
	builders:   int,
	joint_refs: [dynamic]Joint_Ref,
	pin_texts:  [dynamic]core.Pin_Ref,
	instrs:     [dynamic]core.Instr,
	params:     [dynamic]f32,
	b:          ^Builder,
	board:      ^Board_Build,
	env:        int,
	node:       core.Node_Id,
	field:      core.Key,
	quiet:      int,
	steps:      int,
	depth:      int,
	placed:     int,
	scopes:     int,
	list_items: int,
	halted:     bool,
}

evaluate :: proc(d: ^core.Document, allocator := context.allocator) -> ^core.Scene {
	return run(d, allocator, nil)
}

@(private)
run :: proc(d: ^core.Document, allocator: runtime.Allocator, c: ^Capture) -> ^core.Scene {
	scene, err := virtual.arena_growing_bootstrap_new_by_name(core.Scene, "arena", SCENE_BLOCK)
	if err != nil {
		return nil
	}
	scene.arena.flags += {.Single_Thread}
	arena := virtual.arena_allocator(&scene.arena)
	scene.revision = d.revision
	scene.parts.allocator = arena
	scene.joints.allocator = arena
	scene.params.allocator = arena
	scene.checks.allocator = arena
	scene.boards.allocator = arena
	scene.diags.allocator = arena
	scene.materials = make([dynamic]core.Material, 0, len(core.MATERIALS) + 8, arena)
	append(&scene.materials, ..core.MATERIALS[:])
	if len(d.nodes) <= int(core.ROOT) {
		return scene
	}
	e: Eval
	eval_begin(&e, d, scene, arena, allocator)
	defer eval_end(&e, allocator)
	e.capture = c
	collect(&e)
	root: Builder
	builder_begin(&e, &root, UNIT)
	e.b = &root
	frame := Frame {
		xf = UNIT,
	}
	ctx: Ctx
	shape := emit_children(&e, core.ROOT, &frame, &ctx, 0)
	if c != nil && is_wanted(c, core.ROOT) {
		capture(&e, core.ROOT, shape, &ctx)
	}
	capture_part(&e, &root, shape, core.ROOT, core.Mat4(1))
	if shape.some {
		e.node = core.ROOT
		e.field = .None
		finish_part(&e, &root, shape, core.Part_Out{name = unique_part_name(&e, "model"), node = core.ROOT, joint = -1, board = -1}, UNIT)
	}
	resolve_joints(&e)
	if c != nil {
		capture_joints(&e)
		capture_defs(&e)
	}
	verify_checks(&e)
	return scene
}

scene_free :: proc(s: ^core.Scene) {
	if s == nil {
		return
	}
	arena := s.arena
	virtual.arena_destroy(&arena)
}

eval_number :: proc(d: ^core.Document, e: core.Expr_Id) -> (f64, bool) {
	if e == core.NONE_EXPR || int(e) >= len(d.exprs) {
		return 0, false
	}
	if d.exprs[e].op == .Num {
		return d.exprs[e].num, true
	}
	scene, err := virtual.arena_growing_bootstrap_new_by_name(core.Scene, "arena", 64 << 10)
	if err != nil {
		return 0, false
	}
	defer scene_free(scene)
	arena := virtual.arena_allocator(&scene.arena)
	scene.materials.allocator = arena
	scene.diags.allocator = arena
	x: Eval
	eval_begin(&x, d, scene, arena, context.allocator)
	defer eval_end(&x, context.allocator)
	collect_globals(&x)
	x.quiet = 1
	x.node = core.ROOT
	return number_of(&x, e)
}

@(private)
eval_begin :: proc(e: ^Eval, d: ^core.Document, scene: ^core.Scene, arena, scratch: runtime.Allocator) {
	e.d = d
	e.scene = scene
	e.arena = arena
	e.env = -1
	e.node = core.ROOT
	e.slots = make([]Slot, len(d.text) / 5 + 1, scratch)
	e.globals.allocator = scratch
	e.bindings.allocator = scratch
	e.arguments.allocator = scratch
	e.diag_keys.allocator = scratch
	e.part_refs.allocator = scratch
	e.part_builders.allocator = scratch
	e.joint_refs.allocator = scratch
	e.pin_texts.allocator = scratch
	e.instrs.allocator = scratch
	e.params.allocator = scratch
}

@(private)
eval_end :: proc(e: ^Eval, scratch: runtime.Allocator) {
	delete(e.slots, scratch)
	delete(e.globals)
	delete(e.bindings)
	delete(e.arguments)
	delete(e.diag_keys)
	delete(e.part_refs)
	delete(e.part_builders)
	delete(e.joint_refs)
	delete(e.pin_texts)
	delete(e.instrs)
	delete(e.params)
}

@(private)
halt :: proc(e: ^Eval, format: string, args: ..any) {
	if e.halted {
		return
	}
	e.halted = true
	e.quiet = 0
	e.field = .None
	fail(e, "limit", format, ..args)
	e.quiet = 1
}

@(private)
collect_globals :: proc(e: ^Eval) {
	d := e.d
	for c := d.nodes[core.ROOT].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		n := &d.nodes[c]
		if n.kind != .Param && n.kind != .Let {
			continue
		}
		e.node = c
		e.field = .None
		if n.name == core.NONE_STR {
			fail(e, "name", "%s needs a name", core.KINDS[n.kind].word)
			continue
		}
		slot := slot_of(e, n.name)
		if slot.global != 0 {
			say(e, .Warning, "duplicate", "'%s' is defined more than once; the last one is used", name_text(e, n.name))
		}
		append(&e.globals, Global{node = c})
		slot.global = u32(len(e.globals))
	}
}

@(private)
collect :: proc(e: ^Eval) {
	d := e.d
	collect_globals(e)
	for &n, i in d.nodes {
		if n.kind != .Def && n.kind != .Material || .Dead in n.flags {
			continue
		}
		e.node = core.Node_Id(i)
		e.field = .None
		if n.name == core.NONE_STR {
			fail(e, "name", "%s needs a name", core.KINDS[n.kind].word)
			continue
		}
		slot := slot_of(e, n.name)
		if n.kind == .Def {
			if slot.def != core.NONE_NODE {
				say(e, .Warning, "duplicate", "def '%s' appears more than once; the last one is used", name_text(e, n.name))
			}
			slot.def = e.node
			continue
		}
		define_material(e, e.node, slot)
	}
	for i in 0 ..< len(e.globals) {
		id := e.globals[i].node
		value := global_value(e, i)
		if d.nodes[id].kind == .Param {
			param_out(e, id, value)
		}
	}
}

@(private)
define_material :: proc(e: ^Eval, id: core.Node_Id, slot: ^Slot) {
	name := name_text(e, e.d.nodes[id].name)
	base := core.Material_Id(0)
	if has(e, id, .Kind) {
		base = material_id(e, get_name(e, id, .Kind))
	} else if existing, ok := core.find_material(e.scene.materials[:], name); ok {
		base = existing
	}
	m := e.scene.materials[base]
	m.name = keep(e, name)
	if has(e, id, .Color) {
		m.color = get_color(e, id, m.color)
	}
	field :: proc(e: ^Eval, id: core.Node_Id, key: core.Key, into: ^f32) {
		if has(e, id, key) {
			into^ = f32(get_number(e, id, key))
		}
	}
	field(e, id, .Metal, &m.metal)
	field(e, id, .Rough, &m.rough)
	field(e, id, .Clear, &m.clear)
	field(e, id, .Emit, &m.emit)
	field(e, id, .Density, &m.density)
	field(e, id, .Youngs, &m.youngs)
	field(e, id, .Yield, &m.yield)
	field(e, id, .Tmax, &m.tmax)
	field(e, id, .Conduct, &m.conductivity)
	append(&e.scene.materials, m)
	slot.material = u32(len(e.scene.materials))
}

@(private)
get_color :: proc(e: ^Eval, id: core.Node_Id, fallback: core.Vec3) -> core.Vec3 {
	v, _ := get_value(e, id, .Color)
	if v.tag == .Text {
		text := name_text(e, v.text)
		if len(text) == 7 && text[0] == '#' {
			c: core.Vec3
			for i in 0 ..< 3 {
				raw := f64(hex_value(text[1 + i * 2]) << 4 | hex_value(text[2 + i * 2])) / 255
				c[i] = f32(raw / 12.92 if raw <= 0.04045 else math.pow((raw + 0.055) / 1.055, 2.4))
			}
			return c
		}
	}
	if v.tag == .Bad {
		return fallback
	}
	if v.tag != .Vec || len(v.items) != 3 {
		fail(e, "type", "color needs [r, g, b] from 0 to 1 or \"#rrggbb\"")
		return fallback
	}
	c: core.Vec3
	for item, i in v.items {
		n, ok := as_number(e, item)
		if !ok {
			return fallback
		}
		if n < 0 || n > 1 {
			fail(e, "range", "color values go from 0 to 1")
		}
		c[i] = f32(clamp(n, 0, 1))
	}
	return c
}

@(private)
material_id :: proc(e: ^Eval, name: core.Str_Id) -> core.Material_Id {
	if name == core.NONE_STR {
		return 0
	}
	slot := slot_of(e, name)
	if slot.material != 0 {
		return core.Material_Id(slot.material - 1)
	}
	text := name_text(e, name)
	if m, ok := core.find_material(e.scene.materials[:], text); ok {
		slot.material = u32(m) + 1
		return m
	}
	c := closest_make(text)
	for m in e.scene.materials {
		closest_try(&c, m.name)
	}
	if c.best != "" {
		fail(e, "unknown", "unknown material '%s'; did you mean '%s'?", text, c.best)
	} else {
		fail(e, "unknown", "unknown material '%s'", text)
	}
	return 0
}

@(private)
param_out :: proc(e: ^Eval, id: core.Node_Id, value: Value) {
	e.node = id
	out := core.Param_Out {
		name      = keep(e, name_text(e, e.d.nodes[id].name)),
		node      = id,
		value     = value.num,
		is_number = value.tag == .Num,
	}
	out.label = get_text(e, id, .Doc)
	if out.label == "" {
		out.label = out.name
	}
	if out.is_number {
		v := value.num
		out.min = get_number(e, id, .Min) if has(e, id, .Min) else min(0, 2 * v)
		out.max = get_number(e, id, .Max) if has(e, id, .Max) else (2 * v if v > 0 else max(out.min, 0) + (10 if v == 0 else 0))
		out.step = get_number(e, id, .Step)
		if out.max < out.min {
			e.field = .Max
			fail(e, "range", "max is below min")
			out.min, out.max = out.max, out.min
		}
		if out.step <= 0 {
			span := out.max - out.min
			out.step = math.pow(10, math.floor(math.log10(span / 50))) if span > 0 else 1
		}
		if v < out.min || v > out.max {
			e.field = .Value
			say(e, .Warning, "range", "%s = %v is outside %v to %v", out.name, v, out.min, out.max)
		}
	}
	append(&e.scene.params, out)
}

@(private)
bind_locals :: proc(e: ^Eval, id: core.Node_Id, ctx: ^Ctx) {
	if id == core.ROOT {
		return
	}
	d := e.d
	in_use := d.nodes[id].kind == .Use
	for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		n := &d.nodes[c]
		if n.kind != .Let && (n.kind != .Param || in_use) {
			continue
		}
		e.node = c
		e.field = .None
		if n.name == core.NONE_STR {
			fail(e, "name", "%s needs a name", core.KINDS[n.kind].word)
			continue
		}
		value := definition(e, c)
		bind(e, n.name, value)
		if n.kind == .Param && !ctx.in_def && e.quiet == 0 {
			known := false
			#reverse for p in e.scene.params {
				known ||= p.node == c
			}
			if !known {
				param_out(e, c, value)
			}
		}
	}
}

@(private)
release_env :: #force_inline proc(e: ^Eval, env, count: int) {
	e.env = env
	resize(&e.bindings, count)
}

@(private)
emit_children :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx, k: f64) -> (acc: Shape) {
	env, count := e.env, len(e.bindings)
	defer release_env(e, env, count)
	bind_locals(e, id, ctx)
	return emit_union(e, id, f, ctx, k)
}

@(private)
emit_union :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx, k: f64) -> (acc: Shape) {
	for c := e.d.nodes[id].first_child; c != core.NONE_NODE && !e.halted; c = e.d.nodes[c].next {
		s := emit_node(e, c, f, ctx)
		if !s.some {
			continue
		}
		if !acc.some {
			acc = s
			continue
		}
		e.node = id
		acc = combine(e, .Union, acc, s, k)
	}
	return
}

@(private)
local_xform :: proc(e: ^Eval, id: core.Node_Id, ctx: ^Ctx) -> (xf: Xform, any: bool, material: core.Material_Id) {
	xf = UNIT
	material = ctx.material
	d := e.d
	for p := d.nodes[id].first_prop; p != core.NONE_PROP; p = d.props[p].next {
		#partial switch d.props[p].key {
		case .At:
			xf.pos = get_vec(e, id, .At, 3, false)
			any = true
			if ctx.sketch && abs(xf.pos.z) > 1e-9 && ctx.board == nil {
				say(e, .Warning, "sketch", "a 2D shape ignores its z position")
			}
			if ctx.sketch {
				xf.pos.z = 0
			}
		case .Rot:
			v, _ := get_value(e, id, .Rot)
			degrees: V3
			if v.tag == .Vec {
				degrees = get_vec(e, id, .Rot, 3, false)
			} else {
				degrees.z, _ = as_number(e, v)
			}
			if ctx.sketch && (degrees.x != 0 || degrees.y != 0) {
				fail(e, "sketch", "a 2D shape can only turn about z")
				degrees.x, degrees.y = 0, 0
			}
			xf.rot = rotation_xyz(degrees)
			xf.turned = degrees != {}
			any = true
		case .Scale:
			xf.scale = get_number(e, id, .Scale)
			any = true
		case .Mat:
			material = material_id(e, get_name(e, id, .Mat))
		}
	}
	return
}

@(private)
emit_node :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> (out: Shape) {
	n := &e.d.nodes[id]
	kind := n.kind
	#partial switch kind {
	case .None, .Root, .Param, .Let, .Def, .Material:
		return
	}
	e.steps += 1
	if e.halted || .Hidden in n.flags && kind != .Part && kind != .Board && !revealed(e, id) {
		return
	}
	e.node = id
	e.field = .None
	if e.steps > MAX_STEPS {
		halt(e, "this model repeats too many shapes")
		return
	}
	if e.depth >= MAX_WALK_DEPTH {
		halt(e, "this model is nested too deeply")
		return
	}
	if kind == .Check {
		check_out(e, id, ctx)
		return
	}
	xf, moved, material := local_xform(e, id, ctx)
	g := child_frame(f, xform_mul(f.xf, xf) if moved else f.xf)
	if !moved {
		g.share = f
	}
	e.depth += 1
	if material == ctx.material {
		out = emit_placed(e, id, kind, &g, ctx)
	} else {
		inner := ctx^
		inner.material = material
		out = emit_placed(e, id, kind, &g, &inner)
	}
	e.depth -= 1
	if e.capture != nil && out.some && is_wanted(e.capture, id) {
		capture(e, id, out, ctx)
	}
	frame_end(e, &g)
	return
}

@(private)
emit_placed :: proc(e: ^Eval, id: core.Node_Id, kind: core.Kind, f: ^Frame, ctx: ^Ctx) -> Shape {
	switch kind {
	case .Box, .Sphere, .Ellipsoid, .Cylinder, .Cone, .Capsule, .Torus, .Prism, .Wedge, .Plane:
		if ctx.sketch {
			fail(e, "sketch", "%s is solid; this place holds 2D shapes", core.KINDS[kind].word)
			return {}
		}
		return emit_solid(e, id, f, ctx.material)
	case .Rect, .Circle, .Polygon, .Slot, .Star:
		if !ctx.sketch {
			fail(e, "sketch", "%s is 2D; put it inside extrude, revolve or board", core.KINDS[kind].word)
			return {}
		}
		return emit_sketch(e, id, f, ctx.material)
	case .Extrude, .Revolve:
		if ctx.sketch {
			fail(e, "sketch", "%s is solid; this place holds 2D shapes", core.KINDS[kind].word)
			return {}
		}
		return emit_extrude(e, id, f, ctx) if kind == .Extrude else emit_revolve(e, id, f, ctx)
	case .Group, .Union:
		return emit_children(e, id, f, ctx, get_number(e, id, .K) * f.xf.scale)
	case .Subtract, .Intersect:
		return emit_boolean(e, id, f, ctx)
	case .Shell, .Offset:
		return emit_modifier(e, id, f, ctx)
	case .Mirror:
		return emit_mirror(e, id, f, ctx)
	case .Grid:
		return emit_grid(e, id, f, ctx)
	case .Polar:
		return emit_polar(e, id, f, ctx)
	case .Use:
		return emit_use(e, id, f, ctx)
	case .Children:
		return emit_passed(e, id, f, ctx)
	case .For:
		return emit_for(e, id, f, ctx)
	case .If:
		v, given := get_value(e, id, .Cond)
		if !given {
			return {}
		}
		c, ok := as_number(e, v)
		return emit_children(e, id, f, ctx, 0) if ok && c != 0 else {}
	case .Part, .Board, .Joint:
		if ctx.sketch || ctx.inside {
			fail(e, "misplaced", "%s cannot be inside a %s", core.KINDS[kind].word, "board or sketch" if ctx.sketch else "boolean, shell or offset")
			return {}
		}
		e.placed += 1
		#partial switch kind {
		case .Part:
			emit_part(e, id, f, ctx)
		case .Board:
			emit_board(e, id, f, ctx)
		case .Joint:
			joint_out(e, id, f, ctx)
		}
	case .Comp, .Net, .Trace, .Via, .Zone, .Hole, .Source, .Probe:
		if ctx.board == nil || ctx.inside {
			fail(e, "misplaced", "%s belongs inside a board", core.KINDS[kind].word)
			return {}
		}
		e.placed += 1
		board_item(e, id, kind, f, ctx)
	case .None, .Root, .Param, .Let, .Def, .Material, .Check:
	}
	return {}
}

@(private)
emit_for :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> (acc: Shape) {
	name := e.d.nodes[id].name
	if name == core.NONE_STR {
		fail(e, "name", "for needs a name for its counter")
	}
	from := get_number(e, id, .From)
	to := get_number(e, id, .To)
	step := get_number(e, id, .Step)
	if step == 0 {
		fail(e, "range", "step cannot be 0")
		return
	}
	count := math.floor((to - from) / step + 1e-9) + 1
	if count > MAX_LOOP {
		halt(e, "this loop runs %v times; the limit is %d", count, MAX_LOOP)
		return
	}
	inner := ctx^
	for i in 0 ..< int(max(count, 0)) {
		if e.halted {
			break
		}
		e.steps += 1
		if e.steps > MAX_STEPS {
			halt(e, "this model repeats too many shapes")
			break
		}
		env, bindings := e.env, len(e.bindings)
		if name != core.NONE_STR {
			bind(e, name, number_value(from + f64(i) * step))
		}
		e.scopes += 1
		inner.scope = e.scopes
		s := emit_children(e, id, f, &inner, 0)
		release_env(e, env, bindings)
		e.node = id
		if s.some {
			acc = combine(e, .Union, acc, s, 0) if acc.some else s
		}
	}
	return
}

@(private)
emit_use :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	d := e.d
	name := d.nodes[id].name
	if name == core.NONE_STR {
		fail(e, "name", "use needs the name of a def")
		return {}
	}
	def := slot_of(e, name).def
	if def == core.NONE_NODE {
		c := closest_make(name_text(e, name))
		for n in d.nodes {
			if n.kind == .Def && .Dead not_in n.flags {
				closest_try(&c, name_text(e, n.name))
			}
		}
		if c.best != "" {
			fail(e, "unknown", "there is no def '%s'; did you mean '%s'?", name_text(e, name), c.best)
		} else {
			fail(e, "unknown", "there is no def '%s'", name_text(e, name))
		}
		return {}
	}
	for u := ctx.use; u != nil; u = u.outer {
		if u.def == def {
			fail(e, "recursion", "def '%s' uses itself", name_text(e, name))
			return {}
		}
	}
	first := len(e.arguments)
	defer resize(&e.arguments, first)
	for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		if d.nodes[c].kind == .Param {
			e.node = c
			value := definition(e, c)
			append(&e.arguments, Argument{d.nodes[c].name, c, value, false})
		}
	}
	env, count := e.env, len(e.bindings)
	defer release_env(e, env, count)
	e.scopes += 1
	use := Use_Frame{id, def, env, ctx.use, ctx.scope}
	inner := ctx^
	inner.use = &use
	inner.in_def = true
	inner.scope = e.scopes
	e.env = -1
	index := 0
	for c := d.nodes[def].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		n := &d.nodes[c]
		if n.kind != .Param && n.kind != .Let || n.name == core.NONE_STR {
			continue
		}
		given := false
		if n.kind == .Param {
			unnamed := 0
			for i in first ..< len(e.arguments) {
				a := &e.arguments[i]
				if a.name == n.name || a.name == core.NONE_STR && unnamed == index {
					a.used = true
					if a.value.tag != .Bad {
						bind(e, n.name, a.value)
						given = true
					}
				}
				unnamed += 1 if a.name == core.NONE_STR else 0
			}
			index += 1
		}
		if !given {
			e.node = c
			e.field = .None
			bind(e, n.name, definition(e, c))
		}
	}
	for i in first ..< len(e.arguments) {
		a := e.arguments[i]
		if a.used {
			continue
		}
		e.node = a.node
		e.field = .None
		c := closest_make(name_text(e, a.name))
		for q := d.nodes[def].first_child; q != core.NONE_NODE; q = d.nodes[q].next {
			if d.nodes[q].kind == .Param {
				closest_try(&c, name_text(e, d.nodes[q].name))
			}
		}
		switch {
		case a.name == core.NONE_STR:
			fail(e, "arguments", "def '%s' takes %d values", name_text(e, name), index)
		case c.best != "":
			fail(e, "arguments", "def '%s' has no param '%s'; did you mean '%s'?", name_text(e, name), name_text(e, a.name), c.best)
		case:
			fail(e, "arguments", "def '%s' has no param '%s'", name_text(e, name), name_text(e, a.name))
		}
	}
	return emit_union(e, def, f, &inner, 0)
}

@(private)
emit_passed :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) -> Shape {
	use := ctx.use
	if use == nil {
		fail(e, "misplaced", "children only works inside a def")
		return {}
	}
	env, count := e.env, len(e.bindings)
	defer release_env(e, env, count)
	e.env = use.env
	inner := ctx^
	inner.use = use.outer
	inner.in_def = use.outer != nil
	inner.scope = use.scope
	bind_locals(e, use.node, &inner)
	return emit_union(e, use.node, f, &inner, 0)
}

@(private)
split_world :: proc(e: ^Eval, f: ^Frame) -> (world: Xform, local: Xform) {
	world = xform_mul(e.b.world, f.xf)
	local = UNIT
	local.scale = world.scale
	world.scale = 1
	if world.turned && linalg.determinant(world.rot) < 0 {
		flip := Rot{-1, 0, 0, 0, 1, 0, 0, 0, 1}
		world.rot = world.rot * flip
		local.rot = flip
		local.turned = true
	}
	return
}

@(private)
part_taken :: proc(e: ^Eval, name: string) -> bool {
	for p in e.scene.parts {
		if p.name == name {
			return true
		}
	}
	return false
}

@(private)
unique_part_name :: proc(e: ^Eval, base: string) -> string {
	return unique_name(e, base, part_taken)
}

@(private)
unique_name :: proc(e: ^Eval, base: string, taken: proc(e: ^Eval, name: string) -> bool) -> string {
	if base == "" || !taken(e, base) {
		return keep(e, base)
	}
	out := make([dynamic]u8, 0, len(base) + 8, e.arena)
	append(&out, base)
	if is_digit(base[len(base) - 1]) {
		append(&out, '_')
	}
	size := len(out)
	for i in 2 ..< 1_000_000 {
		resize(&out, size)
		append_number(&out, f64(i))
		if !taken(e, string(out[:])) {
			break
		}
	}
	return string(out[:])
}

@(private)
emit_part :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) {
	n := &e.d.nodes[id]
	world, local := split_world(e, f)
	outer := e.b
	b: Builder
	builder_begin(e, &b, world)
	e.b = &b
	frame := Frame {
		xf = local,
	}
	inner := ctx^
	if has(e, id, .Color) {
		m := e.scene.materials[ctx.material]
		m.color = get_color(e, id, m.color)
		append(&e.scene.materials, m)
		inner.material = core.Material_Id(len(e.scene.materials) - 1)
	}
	shape := emit_children(e, id, &frame, &inner, get_number(e, id, .K) * local.scale)
	if e.capture != nil {
		if is_wanted(e.capture, id) {
			capture(e, id, shape, &inner)
		}
		capture_part(e, &b, shape, id, xform_mat4(world))
	}
	e.node = id
	e.field = .None
	if shape.some && !box_empty(shape.box) {
		base := name_text(e, n.name) if n.name != core.NONE_STR else "part"
		if e.quiet == 0 && ctx.scope == 0 && part_taken(e, base) {
			say(e, .Warning, "duplicate", "part '%s' appears more than once", base)
		}
		part := core.Part_Out {
			name     = unique_part_name(e, base),
			node     = id,
			material = inner.material,
			joint    = -1,
			board    = -1,
			bought   = get_text(e, id, .Buy),
			hidden   = .Hidden in n.flags,
		}
		part.kind = .Bought if part.bought != "" else .Printed
		append(&e.part_refs, Part_Ref{n.name, ctx.scope})
		finish_part(e, &b, shape, part, world)
	} else {
		say(e, .Warning, "empty", "part '%s' has no geometry yet", name_text(e, n.name))
		resize(&e.instrs, b.first_instr)
		resize(&e.params, b.first_param)
	}
	e.b = outer
}

@(private)
take_tape :: proc(e: ^Eval, b: ^Builder, shape: Shape) -> (t: core.Tape) {
	t.instrs = make([]core.Instr, len(e.instrs) - b.first_instr, e.arena)
	t.params = make([]f32, len(e.params) - b.first_param, e.arena)
	copy(t.instrs, e.instrs[b.first_instr:])
	copy(t.params, e.params[b.first_param:])
	t.point_regs = b.points.peak
	t.dist_regs = b.dists.peak
	t.lipschitz = f32(max(1, shape.lip))
	box := shape.box
	for i in 0 ..< 3 {
		if box.lo[i] < -MAX_LENGTH || box.hi[i] > MAX_LENGTH {
			e.field = .None
			fail(e, "unbounded", "this shape has no end; cut the plane with a solid")
			box.lo[i] = max(box.lo[i], -500)
			box.hi[i] = min(box.hi[i], 500)
			if box.lo[i] > box.hi[i] {
				box.lo[i], box.hi[i] = -500, 500
			}
		}
		t.bounds.min[i] = f32(box.lo[i])
		t.bounds.max[i] = f32(box.hi[i])
	}
	return
}

@(private)
finish_part :: proc(e: ^Eval, b: ^Builder, shape: Shape, part: core.Part_Out, world: Xform) {
	p := part
	p.tape = take_tape(e, b, shape)
	p.xform = xform_mat4(world)
	h := hash_bytes(FNV_SEED, raw_bytes(p.tape.instrs))
	h = hash_bytes(h, raw_bytes(p.tape.params))
	p.hash = part.hash ~ h
	if len(e.part_refs) <= len(e.scene.parts) {
		append(&e.part_refs, Part_Ref{core.NONE_STR, 0})
	}
	append(&e.scene.parts, p)
	append(&e.part_builders, b.serial)
	resize(&e.instrs, b.first_instr)
	resize(&e.params, b.first_param)
}

@(private)
raw_bytes :: proc "contextless" (s: []$T) -> []u8 {
	return ([^]u8)(raw_data(s))[:len(s) * size_of(T)]
}

@(private)
hash_bytes :: proc "contextless" (seed: u64, data: []u8) -> u64 {
	h := seed ~ u64(len(data)) * 0x9e3779b97f4a7c15
	rest := data
	for len(rest) >= 8 {
		h = (h ~ (^u64)(raw_data(rest))^) * 0xff51afd7ed558ccd
		h ~= h >> 32
		rest = rest[8:]
	}
	for c in rest {
		h = (h ~ u64(c)) * FNV_PRIME
	}
	h ~= h >> 29
	h *= 0xbf58476d1ce4e5b9
	return h ~ h >> 32
}
