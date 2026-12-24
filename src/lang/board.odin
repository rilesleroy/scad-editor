package lang

import "core:math"
import "core:strings"
import "z:core"

@(private)
Comp_Ref :: struct {
	name:  core.Str_Id,
	scope: int,
}

@(private)
Pins_Ref :: struct {
	net:   int,
	name:  core.Str_Id,
	scope: int,
	node:  core.Node_Id,
}

@(private)
Net_Use :: struct {
	name: core.Str_Id,
	node: core.Node_Id,
	list: enum u8 {
		Trace,
		Via,
		Zone,
	},
	at:   int,
}

@(private)
Board_Build :: struct {
	out:   core.Board_Out,
	comps: [dynamic]Comp_Ref,
	pins:  [dynamic]Pins_Ref,
	uses:  [dynamic]Net_Use,
}

@(private)
emit_board :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) {
	n := &e.d.nodes[id]
	world, local := split_world(e, f)
	if local.scale != 1 || local.turned {
		e.field = .Scale
		fail(e, "misplaced", "a board cannot be scaled or mirrored")
	}
	outer := e.b
	b: Builder
	builder_begin(e, &b, world)
	e.b = &b
	build: Board_Build
	build.comps.allocator = e.arena
	build.pins.allocator = e.arena
	build.uses.allocator = e.arena
	out := &build.out
	out.comps.allocator = e.arena
	out.pads.allocator = e.arena
	out.nets.allocator = e.arena
	out.traces.allocator = e.arena
	out.vias.allocator = e.arena
	out.zones.allocator = e.arena
	out.holes.allocator = e.arena
	out.sources.allocator = e.arena
	out.probes.allocator = e.arena
	size := get_vec(e, id, .Size, 2, true)
	out.node = id
	out.name = unique_part_name(e, name_text(e, n.name) if n.name != core.NONE_STR else "board")
	out.size = {f32(size.x), f32(size.y)}
	out.radius = f32(round_limit(e, id, .R, min(size.x, size.y) * 0.5))
	out.thick = f32(get_number(e, id, .Thick))
	out.layers = int(get_number(e, id, .Layers))
	out.clearance = f32(get_number(e, id, .Clearance))
	if has(e, id, .Mask) {
		out.mask = material_id(e, get_name(e, id, .Mask))
	} else {
		out.mask, _ = core.find_material(e.scene.materials[:], "mask_black")
	}
	out.xform = xform_mat4(world)
	half := f64(out.thick) * 0.5
	frame := Frame {
		xf   = UNIT,
		half = half,
	}
	inner := ctx^
	inner.sketch = true
	flat := Sketch_Frame {
		xf = UNIT,
	}
	inner.flat = &flat
	inner.half = half
	inner.board = &build
	e.board = &build
	defer e.board = nil
	inner.material = out.mask
	shape := emit_children(e, id, &frame, &inner, 0)
	e.node = id
	e.field = .None
	out.custom_outline = shape.some
	if shape.some {
		out.size = {f32(shape.box.hi.x - shape.box.lo.x), f32(shape.box.hi.y - shape.box.lo.y)}
	} else {
		h := size * 0.5
		shape = leaf(e, {{-h.x, -h.y, -half}, {h.x, h.y, half}})
		emit(e, .Rect2, shape.reg, 0, 0, 0, out.mask, h.x, h.y, f64(out.radius))
	}
	shape.box.lo.z, shape.box.hi.z = -half, half
	out.outline = take_tape(e, &b, shape)
	for hole in out.holes {
		e.node = hole.node
		g := child_frame(&frame, {IDENTITY, {f64(hole.at.x), f64(hole.at.y), 0}, 1, false})
		p := frame_point(e, &g)
		cut := leaf(e, {})
		emit(e, .Circle2, cut.reg, p, 0, 0, out.mask, f64(hole.d) * 0.5)
		shape = combine(e, .Subtract, shape, cut, 0)
		frame_end(e, &g)
	}
	e.node = id
	emit(e, .Extrude_Cap, shape.reg, shape.reg, 0, 0, 0, half)
	link_board(e, &build)
	part := core.Part_Out {
		name     = out.name,
		kind     = .Board,
		node     = id,
		material = out.mask,
		joint    = -1,
		board    = len(e.scene.boards),
		hash     = board_hash(out),
		hidden   = .Hidden in n.flags,
	}
	append(&e.part_refs, Part_Ref{n.name, ctx.scope})
	if e.capture != nil {
		if is_wanted(e.capture, id) {
			solid := ctx^
			solid.sketch = false
			capture(e, id, shape, &solid)
		}
		capture_part(e, &b, shape, id, xform_mat4(world))
	}
	finish_part(e, &b, shape, part, world)
	append(&e.scene.boards, build.out)
	e.b = outer
}

@(private)
flat_at :: #force_inline proc(f: ^Frame, p: [2]f64) -> core.Vec2 {
	q := to_base(&f.xf, {p.x * f.xf.scale, p.y * f.xf.scale, 0})
	return {f32(q.x), f32(q.y)}
}

@(private)
flat_points :: proc(e: ^Eval, id: core.Node_Id, key: core.Key, f: ^Frame) -> []core.Vec2 {
	points := get_points(e, id, key)
	out := make([]core.Vec2, len(points), e.arena)
	for p, i in points {
		out[i] = flat_at(f, p)
	}
	return out
}

@(private)
get_layer :: proc(e: ^Eval, id: core.Node_Id, layers: int) -> int {
	if !has(e, id, .Layer) {
		return 0
	}
	name := get_text(e, id, .Layer)
	last := layers - 1
	switch {
	case name == "top" || name == "":
		return 0
	case name == "bottom":
		return last
	case len(name) > 2 && name[:2] == "in":
		index := 0
		for c in transmute([]u8)name[2:] {
			index = index * 10 + int(c) - '0' if is_digit(c) && index < 1000 else 10000
		}
		if index >= 1 && index < last {
			return index
		}
	}
	fail(e, "range", "there is no layer '%s' on a board with %d layers", name, layers)
	return 0
}

@(private)
board_item :: proc(e: ^Eval, id: core.Node_Id, kind: core.Kind, f: ^Frame, ctx: ^Ctx) {
	build := ctx.board
	out := &build.out
	scale := f.xf.scale
	#partial switch kind {
	case .Comp:
		comp_item(e, id, f, ctx)
	case .Net:
		net_item(e, id, ctx)
	case .Trace:
		append(&build.uses, Net_Use{get_name(e, id, .Net), id, .Trace, len(out.traces)})
		path := flat_points(e, id, .Path, f)
		if len(path) < 2 {
			e.field = .Path
			fail(e, "range", "a trace needs at least two points")
			pop(&build.uses)
			return
		}
		append(&out.traces, core.Trace_Out{node = id, layer = get_layer(e, id, out.layers), width = f32(get_number(e, id, .W) * scale), path = path})
	case .Via:
		append(&build.uses, Net_Use{get_name(e, id, .Net), id, .Via, len(out.vias)})
		v := core.Via_Out {
			node  = id,
			at    = flat_at(f, {}),
			d     = f32(get_number(e, id, .D) * scale),
			drill = f32(get_number(e, id, .Hole) * scale),
		}
		if v.drill >= v.d {
			fail(e, "range", "the drill must be smaller than the pad")
		}
		append(&out.vias, v)
	case .Zone:
		append(&build.uses, Net_Use{get_name(e, id, .Net), id, .Zone, len(out.zones)})
		z := core.Zone_Out {
			node      = id,
			layer     = get_layer(e, id, out.layers),
			clearance = f32(get_number(e, id, .Clearance)),
		}
		if has(e, id, .Points) {
			z.points = flat_points(e, id, .Points, f)
			if len(z.points) < 3 {
				e.field = .Points
				fail(e, "range", "a zone outline needs at least three points")
				z.points = nil
			}
		}
		append(&out.zones, z)
	case .Hole:
		append(&out.holes, core.Hole_Out{name = keep(e, name_text(e, e.d.nodes[id].name)), node = id, at = flat_at(f, {}), d = f32(get_number(e, id, .D) * scale)})
	case .Source:
		s := core.Source_Out {
			name     = keep(e, name_text(e, e.d.nodes[id].name)),
			node     = id,
			a        = get_text(e, id, .A),
			b        = get_text(e, id, .B),
			volts    = get_number(e, id, .Volts),
			amps     = get_number(e, id, .Amps),
			freq     = get_number(e, id, .Freq),
			duty     = get_number(e, id, .Duty),
			has_duty = has(e, id, .Duty),
		}
		append(&out.sources, s)
	case .Probe:
		append(&out.probes, core.Probe_Out{name = keep(e, name_text(e, e.d.nodes[id].name)), node = id, net = get_text(e, id, .Net)})
	}
}

@(private)
parse_quantity :: proc(text: string) -> f64 {
	n := 0
	for n < len(text) && (is_digit(text[n]) || text[n] == '.') {
		n += 1
	}
	if n == 0 || n == 1 && text[0] == '.' {
		return 0
	}
	value, _, end, kind := scan_number(text[:n], 0)
	if kind != .Number || end != n {
		return 0
	}
	if n < len(text) {
		power := suffix_power(text[n])
		if power != 0 {
			value = value * POW10[power] if power > 0 else value / POW10[-power]
			n += 1
		}
	}
	switch text[n:] {
	case "", "F", "H", "R", "V", "A", "W", "Hz", "ohm", "ohms", "Ohm":
		return value
	}
	return 0
}

@(private)
comp_item :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) {
	build := ctx.board
	name := e.d.nodes[id].name
	base := name_text(e, name)
	if name == core.NONE_STR {
		fail(e, "name", "comp needs a name such as R1")
		base = "X"
	}
	x := &f.xf
	c := core.Comp_Out {
		node      = id,
		footprint = get_text(e, id, .Kind),
		type      = get_text(e, id, .Type),
		spice     = get_text(e, id, .Spice),
		at        = flat_at(f, {}),
		rot       = f32(math.atan2(x.rot[1, 0], x.rot[0, 0])),
		pins      = int(get_number(e, id, .N)),
		height    = f32(get_number(e, id, .Height)),
		power     = f32(get_number(e, id, .Power)),
	}
	if c.type != "" && !has_word(field_ptr(.Comp, .Type).options, c.type) {
		e.field = .Type
		fail(e, "type", "unknown component type '%s'; use %s", c.type, field_ptr(.Comp, .Type).options)
		c.type = ""
	}
	switch side := get_text(e, id, .Side); side {
	case "", "top":
	case "bottom":
		c.side = .Bottom
	case:
		e.field = .Side
		fail(e, "type", "side is top or bottom, not '%s'", side)
	}
	if v, given := get_value(e, id, .Value); given {
		#partial switch v.tag {
		case .Num:
			c.value_num = v.num
			c.value = number_text(e, v.num, true)
		case .Text, .Word:
			c.value = keep(e, name_text(e, v.text))
			c.value_num = parse_quantity(c.value)
		case .Bad:
		case:
			fail(e, "type", "value needs a number or text")
		}
	}
	c.name = unique_name(e, base, comp_taken)
	if c.name != base && ctx.scope == 0 {
		e.field = .None
		fail(e, "duplicate", "component '%s' appears more than once", base)
	}
	append(&build.comps, Comp_Ref{name, ctx.scope})
	append(&build.out.comps, c)
}

@(private)
comp_taken :: proc(e: ^Eval, name: string) -> bool {
	for c in e.board.out.comps {
		if c.name == name {
			return true
		}
	}
	return false
}

@(private)
net_index :: proc(build: ^Board_Build, name: string) -> int {
	for n, i in build.out.nets {
		if n.name == name {
			return i
		}
	}
	return -1
}

@(private)
net_item :: proc(e: ^Eval, id: core.Node_Id, ctx: ^Ctx) {
	build := ctx.board
	name := name_text(e, e.d.nodes[id].name)
	if name == "" {
		fail(e, "name", "net needs a name such as GND")
		return
	}
	index := net_index(build, name)
	if index < 0 {
		index = len(build.out.nets)
		append(&build.out.nets, core.Net_Out{name = keep(e, name), node = id})
	}
	if has(e, id, .W) {
		build.out.nets[index].width = f32(get_number(e, id, .W))
	}
	v, given := get_value(e, id, .Pins)
	if !given || v.tag == .Bad {
		return
	}
	single := [1]Value{v}
	for item, i in v.items if v.tag == .Vec else single[:] {
		comp, pin := item.text, core.NONE_STR
		text: string
		#partial switch item.tag {
		case .Pin:
			pin = item.pin
		case .Text:
			full := name_text(e, item.text)
			dot := strings.index_byte(full, '.')
			if dot > 0 && dot + 1 < len(full) {
				text = full
			}
		}
		if pin == core.NONE_STR && text == "" {
			fail(e, "type", "pin %d of net %s is not written as Component.Pin", i + 1, name)
			continue
		}
		ref := Pins_Ref{index, comp, ctx.scope, id}
		if text != "" {
			dot := strings.index_byte(text, '.')
			ref.name = core.NONE_STR
			add_pin(e, build, ref, text[:dot], text[dot + 1:])
			continue
		}
		add_pin(e, build, ref, name_text(e, comp), name_text(e, pin))
	}
}

@(private)
add_pin :: proc(e: ^Eval, build: ^Board_Build, ref: Pins_Ref, comp, pin: string) {
	append(&build.pins, ref)
	append(&e.pin_texts, core.Pin_Ref{keep(e, comp), keep(e, pin)})
}

@(private)
link_board :: proc(e: ^Eval, build: ^Board_Build) {
	out := &build.out
	first := len(e.pin_texts) - len(build.pins)
	counts := make([]int, len(out.nets), e.arena)
	for p in build.pins {
		counts[p.net] += 1
	}
	for &n, i in out.nets {
		n.pins = make([]core.Pin_Ref, counts[i], e.arena)
		counts[i] = 0
	}
	for p, i in build.pins {
		text := e.pin_texts[first + i]
		index := -1
		for c, k in build.comps {
			if p.name != core.NONE_STR && c.name == p.name && (c.scope == p.scope || index < 0) {
				index = k
			}
		}
		if index < 0 {
			for c, k in out.comps {
				if c.name == text.comp {
					index = k
				}
			}
		}
		if index < 0 {
			e.node = p.node
			e.field = .Pins
			c := closest_make(text.comp)
			for x in out.comps {
				closest_try(&c, x.name)
			}
			if c.best != "" {
				fail(e, "unknown", "there is no component '%s'; did you mean '%s'?", text.comp, c.best)
			} else {
				fail(e, "unknown", "there is no component '%s'", text.comp)
			}
		} else {
			text.comp = out.comps[index].name
		}
		n := &out.nets[p.net]
		n.pins[counts[p.net]] = text
		counts[p.net] += 1
	}
	resize(&e.pin_texts, first)
	for u in build.uses {
		if u.name == core.NONE_STR {
			continue
		}
		name := name_text(e, u.name)
		index := net_index(build, name)
		if index < 0 {
			e.node = u.node
			e.field = .Net
			say(e, .Warning, "net", "net '%s' has no pins; add net %s([...])", name, name)
			index = len(out.nets)
			append(&out.nets, core.Net_Out{name = keep(e, name), node = u.node})
		}
		switch u.list {
		case .Trace:
			out.traces[u.at].net = index
		case .Via:
			out.vias[u.at].net = index
		case .Zone:
			out.zones[u.at].net = index
		}
	}
	for s in out.sources {
		e.node = s.node
		for name, i in ([2]string{s.a, s.b}) {
			e.field = .A if i == 0 else .B
			if name != "" && net_index(build, name) < 0 {
				fail(e, "unknown", "there is no net '%s'", name)
			}
		}
	}
	for p in out.probes {
		e.node = p.node
		e.field = .Net
		if p.net != "" && net_index(build, p.net) < 0 {
			fail(e, "unknown", "there is no net '%s'", p.net)
		}
	}
}

@(private)
board_hash :: proc(b: ^core.Board_Out) -> u64 {
	h := FNV_SEED
	text :: proc(h: u64, s: string) -> u64 {
		return hash_bytes(h, transmute([]u8)s)
	}
	numbers :: proc(h: u64, values: ..f32) -> u64 {
		return hash_bytes(h, raw_bytes(values))
	}
	h = numbers(h, b.size.x, b.size.y, b.radius, b.thick, f32(b.layers), b.clearance, f32(b.mask))
	for c in b.comps {
		h = text(h, c.name)
		h = text(h, c.footprint)
		h = text(h, c.value)
		h = text(h, c.type)
		h = numbers(h, c.at.x, c.at.y, c.rot, f32(c.side), f32(c.pins), c.height, f32(c.node))
	}
	for n in b.nets {
		h = text(h, n.name)
		h = numbers(h, n.width)
		for p in n.pins {
			h = text(h, p.comp)
			h = text(h, p.pin)
		}
	}
	for t in b.traces {
		h = numbers(h, f32(t.net), f32(t.layer), t.width, f32(t.node))
		h = hash_bytes(h, raw_bytes(t.path))
	}
	for v in b.vias {
		h = numbers(h, f32(v.net), v.at.x, v.at.y, v.d, v.drill, f32(v.node))
	}
	for z in b.zones {
		h = numbers(h, f32(z.net), f32(z.layer), z.clearance, f32(z.node))
		h = hash_bytes(h, raw_bytes(z.points))
	}
	for x in b.holes {
		h = numbers(h, x.at.x, x.at.y, x.d, f32(x.node))
	}
	return h
}
