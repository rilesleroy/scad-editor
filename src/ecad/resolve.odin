package ecad

import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "z:core"

@(private)
Built :: struct {
	spec:  Spec,
	error: Spec_Error,
	pads:  []core.Pad,
	tape:  core.Tape,
	hash:  u64,
}

@(private)
Build_Key :: struct {
	name:   string,
	type:   string,
	pins:   int,
	height: f32,
}

@(private)
tape_hash :: proc(t: ^core.Tape) -> u64 {
	h := hash.fnv64a(mem.slice_to_bytes(t.instrs))
	return hash.fnv64a(mem.slice_to_bytes(t.params), h)
}

@(private)
say :: proc(s: ^core.Scene, severity: core.Severity, node: core.Node_Id, code, format: string, args: ..any) {
	append(&s.diags, core.Diag{severity = severity, node = node, code = code, message = fmt.aprintf(format, ..args)})
}

resolve :: proc(s: ^core.Scene) {
	context.allocator = virtual.arena_allocator(&s.arena)
	keep := 0
	for p in s.parts {
		if p.kind != .Component {
			s.parts[keep] = p
			keep += 1
		}
	}
	resize(&s.parts, keep)
	cache := make(map[Build_Key]int, 64, context.temp_allocator)
	list := make([dynamic]Built, 0, 64, context.temp_allocator)
	for &b, bi in s.boards {
		resolve_board(s, &b, bi, &cache, &list)
	}
}

@(private)
build_footprint :: proc(c: ^core.Comp_Out, cache: ^map[Build_Key]int, list: ^[dynamic]Built) -> ^Built {
	kind := comp_kind(c)
	key := Build_Key{c.footprint, kind, c.pins, c.height if c.height == c.height else 0}
	if at, found := cache[key]; found {
		return &list[at]
	}
	made: Built
	made.spec, made.error = make_spec(c.footprint, c.pins, kind, c.height)
	if made.error.code == "" {
		pads := make([dynamic]core.Pad, 0, made.spec.pins + 8)
		make_pads(&made.spec, &pads)
		made.pads = pads[:]
		made.tape = make_tape(&made.spec)
		made.hash = tape_hash(&made.tape)
	}
	cache[key] = len(list)
	append(list, made)
	return &list[len(list) - 1]
}

@(private)
local_court :: proc(spec: ^Spec, pads: []core.Pad) -> Rect {
	r := Rect{spec.body_at - spec.body / 2, spec.body_at + spec.body / 2}
	for p in pads {
		h := p.size / 2
		r.min = {min(r.min.x, p.at.x - h.x), min(r.min.y, p.at.y - h.y)}
		r.max = {max(r.max.x, p.at.x + h.x), max(r.max.y, p.at.y + h.y)}
	}
	return rect_grow(r, spec.margin)
}

@(private)
place :: proc "contextless" (c: ^core.Comp_Out, p: core.Vec2, co, si: f32) -> core.Vec2 {
	x := -p.x if c.side == .Bottom else p.x
	return {finite(c.at.x) + x * co - p.y * si, finite(c.at.y) + x * si + p.y * co}
}

court_shape :: proc(c: ^core.Comp_Out) -> (Shape, bool) {
	spec, err := make_spec(c.footprint, c.pins, comp_kind(c), c.height)
	if err.code != "" {
		return {}, false
	}
	pads := make([dynamic]core.Pad, 0, spec.pins + 8, context.temp_allocator)
	{
		context.allocator = context.temp_allocator
		make_pads(&spec, &pads)
	}
	return oriented_court(c, local_court(&spec, pads[:])), true
}

@(private)
oriented_court :: proc(c: ^core.Comp_Out, r: Rect) -> Shape {
	rot := finite(c.rot)
	co, si := math.cos(rot), math.sin(rot)
	return {c = place(c, (r.min + r.max) / 2, co, si), u = {co, si}, h = (r.max - r.min) / 2}
}

@(private)
resolve_board :: proc(s: ^core.Scene, b: ^core.Board_Out, board: int, cache: ^map[Build_Key]int, list: ^[dynamic]Built) {
	clear(&b.pads)
	b.mask_copper = raised_mask(s, b.mask)
	specs := make([]int, len(b.comps), context.temp_allocator)
	flat_xform := b^
	flat_xform.xform = 1
	for &c, ci in b.comps {
		built := build_footprint(&c, cache, list)
		specs[ci] = -1
		c.first_pad = len(b.pads)
		c.pad_count = 0
		c.bounds = {}
		c.court = {c.at, c.at}
		if built.error.code != "" {
			say(s, .Error, c.node, built.error.code, "%s: %s", c.name, built.error.message)
			continue
		}
		if !is_finite(c.at) || !(c.rot == c.rot) {
			say(s, .Error, c.node, "position", "%s has no usable position", c.name)
			c.at = {finite(c.at.x), finite(c.at.y)}
			c.rot = finite(c.rot)
		}
		specs[ci] = (int(uintptr(built)) - int(uintptr(raw_data(list^)))) / size_of(Built)
		rot := c.rot
		co, si := math.cos(rot), math.sin(rot)
		if abs(co) < 1e-6 {
			co = 0
		}
		if abs(si) < 1e-6 {
			si = 0
		}
		c.pad_count = len(built.pads)
		for p in built.pads {
			q := p
			q.at = place(&c, p.at, co, si)
			q.rot = rot
			q.comp = ci
			q.side = c.side
			q.net = -1
			append(&b.pads, q)
		}
		court := shape_bounds(oriented_court(&c, local_court(&built.spec, built.pads)))
		c.court = {court.min, court.max}
		c.bounds = core.aabb_transform(built.tape.bounds, comp_xform(&flat_xform, &c))
		append(
			&s.parts,
			core.Part_Out {
				name = c.name,
				kind = .Component,
				node = c.node,
				tape = built.tape,
				hash = built.hash,
				xform = comp_xform(b, &c),
				material = builtin_material("epoxy"),
				joint = -1,
				board = board,
			},
		)
	}
	names := make(map[string]int, len(b.comps) * 2, context.temp_allocator)
	for c, i in b.comps {
		key := name_key(c.name)
		if _, taken := names[key]; !taken {
			names[key] = i
		}
	}
	for &n, ni in b.nets {
		for pin in n.pins {
			at, found := names[name_key(pin.comp)]
			if !found {
				if !already_reported(s, n.node, pin.comp) {
					say(s, .Error, n.node, "unknown_component", "net %s uses %s, which is not on the board%s", n.name, pin.comp, closest_component(b, pin.comp))
				}
				continue
			}
			c := &b.comps[at]
			if specs[at] < 0 {
				continue
			}
			spec := &list[specs[at]].spec
			matched := false
			conflict := -1
			for k in 0 ..< c.pad_count {
				p := &b.pads[c.first_pad + k]
				if !pad_matches(spec, p.name, k, pin.pin) {
					continue
				}
				matched = true
				if p.net >= 0 && p.net != ni {
					conflict = p.net
					continue
				}
				p.net = ni
			}
			if !matched {
				say(s, .Error, n.node, "unknown_pin", "%s has no pin %s; it has %s", c.name, pin.pin, pin_summary(b, c))
			}
			if conflict >= 0 {
				say(s, .Error, n.node, "pin_conflict", "%s.%s is in both %s and %s", c.name, pin.pin, b.nets[conflict].name, n.name)
			}
		}
	}
}

@(private)
raised_mask :: proc(s: ^core.Scene, base: core.Material_Id) -> core.Material_Id {
	if len(s.materials) < len(core.MATERIALS) {
		return 0
	}
	mask := base
	if mask == 0 || int(mask) >= len(s.materials) {
		mask = builtin_material("mask_black")
	}
	name := strings.concatenate({s.materials[mask].name, "_over_copper"})
	if found, ok := core.find_material(s.materials[:], name); ok {
		return found
	}
	m := s.materials[mask]
	m.name = name
	m.color = m.color * 1.9 + core.Vec3{0.012, 0.012, 0.012}
	m.rough = max(m.rough * 0.85, 0.05)
	append(&s.materials, m)
	return core.Material_Id(len(s.materials) - 1)
}

@(private)
already_reported :: proc(s: ^core.Scene, node: core.Node_Id, name: string) -> bool {
	for d in s.diags {
		if d.node == node && d.severity == .Error && strings.contains(d.message, name) {
			return true
		}
	}
	return false
}

@(private)
closest_component :: proc(b: ^core.Board_Out, name: string) -> string {
	best := ""
	score := 3
	for c in b.comps {
		d := edit_distance(name_key(name), name_key(c.name))
		if d < score {
			score = d
			best = c.name
		}
	}
	if best == "" {
		return ""
	}
	return fmt.tprintf("; did you mean %s?", best)
}

@(private)
pin_summary :: proc(b: ^core.Board_Out, c: ^core.Comp_Out) -> string {
	out := strings.builder_make(context.temp_allocator)
	pads := b.pads[c.first_pad:c.first_pad + c.pad_count]
	shown := 0
	for p, i in pads {
		if p.name == "" {
			continue
		}
		repeat := false
		for q in pads[:i] {
			repeat ||= q.name == p.name
		}
		if repeat {
			continue
		}
		if shown == 12 {
			fmt.sbprintf(&out, " ... %s", pads[len(pads) - 1].name)
			break
		}
		if shown > 0 {
			strings.write_byte(&out, ' ')
		}
		strings.write_string(&out, p.name)
		shown += 1
	}
	return strings.to_string(out)
}
