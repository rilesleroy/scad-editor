package tools

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "z:core"
import "z:lang"
import "z:sdf"

measure_words :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	k := kind_of(d, id)
	noun := core.KINDS[k].word
	size_field, sized := core.field_of(k, .Size)
	if sized && k != .Board {
		if v, ok := prop_vec(d, id, .Size); ok {
			flat := [3]f64{v.x, v.y, v.z}
			n := 2 if size_field.type == .Vec2 else 3
			return fmt.tprintf("%s mm %s", vector_text(flat[:n], " x "), noun)
		}
		return noun
	}
	words := []struct {
		key:  core.Key,
		word: string,
	} {
		{.R, "radius"},
		{.R1, "radius"},
		{.R2, "second radius"},
		{.H, "height"},
	}
	parts := make([dynamic]string, 0, 4, context.temp_allocator)
	for w in words {
		if f, ok := core.field_of(k, w.key); !ok || !f.req {
			continue
		}
		if v, ok := prop_num(d, id, w.key); ok {
			append(&parts, fmt.tprintf("%s %s mm", w.word, number_text(v)))
		}
	}
	if len(parts) == 0 {
		return noun
	}
	return fmt.tprintf("%s of %s", noun, list_text(parts[:]))
}

default_parent :: proc(c: ^Call) -> core.Node_Id {
	if has(c, "parent") {
		id, err := resolve_ref(c.s, arg_text(c, "parent"), CONTAINERS)
		complain(c, err)
		return id
	}
	near := c.s.selection[:]
	last := state_of(c.s).last
	built := scene_has_solids(c.s.scene)
	if len(near) == 0 && last != core.NONE_NODE && !built {
		near = {last}
	}
	for id in near {
		if !alive(c.d, id) {
			continue
		}
		if part := enclosing(c.d, id, {.Part, .Def}); part != core.NONE_NODE {
			return part
		}
		if kind_of(c.d, id) in PLACED {
			return core.ROOT
		}
	}
	parts := nodes_of(c.d, core.ROOT, {.Part})
	if len(parts) == 1 && !built {
		return parts[0]
	}
	return core.ROOT
}

SIDE_GAP :: 10

measurable :: proc(p: ^core.Part_Out) -> bool {
	if !solid_part(p) || core.aabb_empty(p.tape.bounds) {
		return false
	}
	for i in 0 ..< 3 {
		if !(abs(p.tape.bounds.min[i]) < 1e5) || !(abs(p.tape.bounds.max[i]) < 1e5) {
			return false
		}
	}
	return true
}

scene_has_solids :: proc(scene: ^core.Scene) -> bool {
	if scene != nil {
		for &p in scene.parts {
			if measurable(&p) {
				return true
			}
		}
	}
	return false
}

steady :: proc(b: core.Aabb) -> core.Aabb {
	out := b
	for i in 0 ..< 3 {
		out.min[i] = math.round(b.min[i] * 100) / 100
		out.max[i] = math.round(b.max[i] * 100) / 100
	}
	return out
}

box_holds :: proc(outer, inner: core.Aabb) -> bool {
	for i in 0 ..< 3 {
		if inner.min[i] < outer.min[i] - 0.02 || inner.max[i] > outer.max[i] + 0.02 {
			return false
		}
	}
	return true
}

place_clear :: proc(s: ^core.Session, id, parent: core.Node_Id, loose: bool) -> string {
	d := &s.doc
	if s.scene == nil || (parent != core.ROOT && kind_of(d, parent) != .Part) {
		return ""
	}
	shape, ok := node_bounds(s, id)
	if !ok {
		return ""
	}
	shape = steady(shape)
	home := core.Mat4(1)
	if parent != core.ROOT {
		i := part_of_node(s.scene, parent)
		if i >= 0 {
			home = s.scene.parts[i].xform
			own := &s.scene.parts[i]
			if measurable(own) {
				b := steady(part_measure(s, own).bounds)
				if box_holds(b, shape) {
					mid := (b.min + b.max - shape.min - shape.max) / 2
					set_position(d, id, {f64(mid.x), f64(mid.y), f64(b.max.z - shape.min.z)})
					return fmt.tprintf("on top of %s", display_name(d, parent))
				}
			}
		} else {
			for key in ([]core.Key{.At, .Rot, .Scale}) {
				if core.get_prop(d, parent, key) != core.NONE_EXPR {
					return ""
				}
			}
		}
	}
	placed := core.aabb_transform(shape, home)
	all := core.EMPTY_AABB
	hidden := loose
	mains := 0
	name := "the model"
	for &p in s.scene.parts {
		if !measurable(&p) {
			continue
		}
		local := p.tape.bounds if p.kind == .Component else part_measure(s, &p).bounds
		b := steady(core.aabb_transform(local, p.xform))
		core.aabb_add(&all, b.min)
		core.aabb_add(&all, b.max)
		hidden |= box_holds(b, placed)
		if p.kind != .Component {
			mains += 1
			if alive(d, p.node) {
				name = display_name(d, p.node)
			}
		}
	}
	if !hidden || core.aabb_empty(all) {
		return ""
	}
	shift := core.Vec3{math.ceil(all.max.x) + SIDE_GAP - placed.min.x, (all.min.y + all.max.y - placed.min.y - placed.max.y) / 2, all.min.z - placed.min.z}
	move := linalg.matrix4_inverse_f32(home) * core.Vec4{shift.x, shift.y, shift.z, 0}
	set_position(d, id, {math.round(f64(move.x) * 1000) / 1000, math.round(f64(move.y) * 1000) / 1000, math.round(f64(move.z) * 1000) / 1000})
	return fmt.tprintf("beside %s", name if mains == 1 else "the model")
}

field_words :: proc(k: core.Kind) -> string {
	names := make([dynamic]string, 0, 8, context.temp_allocator)
	for f in core.KINDS[k].fields {
		append(&names, core.KEY_WORDS[f.key])
	}
	return list_text(names[:], 20)
}

SHAPE_KEYS := []core.Key{.Size, .R, .H, .R1, .R2, .N, .A, .B, .K, .Axis, .D, .Points}

shape_problem :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	k := kind_of(d, id)
	#partial switch k {
	case .Box, .Rect:
		size, ok := prop_vec(d, id, .Size)
		r, rk := prop_num(d, id, .R)
		n := 2 if k == .Rect else 3
		if ok && rk && r > 0 {
			least := min(size.x, size.y) if n == 2 else min(size.x, size.y, size.z)
			if r > least / 2 {
				return fmt.tprintf("An edge radius of %s mm does not fit. The largest that fits this %s is %s mm.", number_text(r), core.KINDS[k].word, number_text(least / 2))
			}
		}
	case .Cylinder:
		r, a := prop_num(d, id, .R)
		h, b := prop_num(d, id, .H)
		e, x := prop_num(d, id, .K)
		if a && b && x && e > min(r, h / 2) {
			return fmt.tprintf("An edge radius of %s mm does not fit. The largest that fits this cylinder is %s mm.", number_text(e), number_text(min(r, h / 2)))
		}
	case .Torus:
		a, x := prop_num(d, id, .R1)
		b, y := prop_num(d, id, .R2)
		if x && y && b > a {
			return fmt.tprintf("The tube radius %s mm must not exceed the ring radius %s mm.", number_text(b), number_text(a))
		}
	case .Cone:
		a, x := prop_num(d, id, .R1)
		b, y := prop_num(d, id, .R2)
		if x && y && a == 0 && b == 0 {
			return "A cone needs at least one radius above zero."
		}
	case .Capsule:
		a, x := prop_vec(d, id, .A)
		b, y := prop_vec(d, id, .B)
		if x && y && a == b {
			return "The two ends of a capsule must be different points."
		}
	case .Plane:
		a, x := prop_vec(d, id, .Axis)
		if x && a == {} {
			return "The plane axis must not be zero."
		}
	}
	return ""
}

check_fields :: proc(c: ^Call, id: core.Node_Id) {
	d := c.d
	k := kind_of(d, id)
	for p := d.nodes[id].first_prop; p != core.NONE_PROP; p = d.props[p].next {
		f, ok := core.field_of(k, d.props[p].key)
		if !ok || f.min >= f.max {
			continue
		}
		param := core.Tool_Param {
			name = core.KEY_WORDS[f.key],
			type = f.type,
			min  = f.min,
			max  = f.max,
		}
		#partial switch f.type {
		case .Number, .Length, .Angle, .Count:
			if v, known := lang.eval_number(d, d.props[p].expr); known {
				complain(c, range_error(&param, v))
			}
		case .Vec2, .Vec3:
			v, n, known := eval_vec(d, d.props[p].expr)
			if known {
				for i in 0 ..< n {
					complain(c, range_error(&param, v[i]))
				}
			}
		}
	}
	complain(c, shape_problem(d, id))
}

run_add_shape :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	kind := core.kind_from_word(arg_text(&c, "kind"))
	info := core.KINDS[kind]
	parent := default_parent(&c)
	if c.err != "" {
		return fail(c.err)
	}
	sketch := kind in SKETCHES
	flat_parent := kind_of(d, parent) == .Board || enclosing(d, parent, {.Extrude, .Revolve}) != core.NONE_NODE
	if !sketch && flat_parent {
		return failf("%s only takes 2D shapes, and %s is solid. Use %s.", display_name(d, parent), article(info.word), "rect, circle, polygon, slot or star")
	}
	if parent != core.ROOT && kind_of(d, parent) == .Mirror && core.get_prop(d, parent, .Axis) == core.NONE_EXPR {
		return fail("That mirror has no axis yet.")
	}
	holder := parent
	if sketch && !flat_parent {
		holder = core.add_node(d, parent, .Extrude)
		if has(&c, "h") {
			put(&c, holder, .H, "h")
		} else {
			f, _ := core.field_of(.Extrude, .H)
			core.set_prop(d, holder, .H, core.num(d, f.default))
		}
	}
	id := core.add_node(d, holder, kind)
	for key in SHAPE_KEYS {
		word := core.KEY_WORDS[key]
		f, known := core.field_of(kind, key)
		if has(&c, word) {
			if sketch && key == .H {
				continue
			}
			if !known {
				return failf("%s has no %s. It takes %s.", capital(article(info.word)), word, field_words(kind))
			}
			put(&c, id, key, word)
			if c.err == "" && f.type == .Vec2 && arg_vec_len(&c, word) == 3 {
				v := arg_vec(&c, word)
				core.set_prop(d, id, key, core.vec(d, v.x, v.y))
			}
			if c.err == "" && f.type == .Vec3 && f.min > 0 && arg_vec_len(&c, word) == 2 {
				return failf("%s needs x, y and z for %s, such as [20, 10, 5].", capital(article(info.word)), word)
			}
			continue
		}
		if !known || !f.req {
			continue
		}
		if key == .R && has(&c, "diameter") {
			core.set_prop(d, id, .R, core.num(d, arg_num(&c, "diameter") / 2))
			continue
		}
		#partial switch f.type {
		case .Vec2:
			core.set_prop(d, id, key, core.vec(d, f.default, f.default))
		case .Vec3:
			v := [3]f64{f.default, f.default, f.default}
			if kind == .Capsule {
				v = {-10, 0, 0} if key == .A else {10, 0, 0}
			}
			if key == .Axis {
				v = {0, 0, 1}
			}
			core.set_prop(d, id, key, core.vec(d, v.x, v.y, v.z))
		case .Points2:
			return failf("%s needs points, such as [[0, 0], [20, 0], [10, 15]].", capital(article(info.word)))
		case:
			core.set_prop(d, id, key, core.num(d, f.default))
		}
	}
	if has(&c, "diameter") {
		if _, known := core.field_of(kind, .R); !known || kind == .Box || kind == .Rect || kind == .Polygon {
			return failf("%s has no diameter. It takes %s.", capital(article(info.word)), field_words(kind))
		}
		if has(&c, "r") {
			return fail("Give either r or diameter, not both.")
		}
	}
	top := holder if holder != parent else id
	put_place(&c, top)
	put_material(&c, top)
	check_fields(&c, id)
	if c.err != "" {
		return fail(c.err)
	}
	spot := ""
	if !has(&c, "at") && !has(&c, "parent") && !sketch_only(d, top) && !is_cutter(d, top) && kind != .Plane {
		loose := parent == core.ROOT && !picked_loose(s)
		spot = place_clear(s, top, parent, loose)
	}
	words := measure_words(d, id)
	if top != id {
		h, _ := prop_num(d, top, .H)
		words = fmt.tprintf("%s mm thick %s", number_text(h), words)
	}
	choose_only(s, top)
	verb := "Cut" if is_cutter(d, top) else "Added"
	link := "from" if verb == "Cut" else "to"
	place := name_of(d, enclosing(d, parent, {.Part, .Def, .Board})) if parent != core.ROOT else "the model"
	if place == "" {
		place = display_name(d, parent)
	}
	if spot != "" {
		into := fmt.tprintf(" to %s,", place) if parent != core.ROOT && !strings.has_prefix(spot, "on top") else ""
		return node_result(s, fmt.tprintf("%s %s%s %s.", verb, article(words), into, spot), top)
	}
	return node_result(s, fmt.tprintf("%s %s %s %s.", verb, article(words), link, place), top)
}

sketch_only :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	return kind_of(d, id) in SKETCHES
}

picked_loose :: proc(s: ^core.Session) -> bool {
	for id in s.selection {
		if alive(&s.doc, id) && kind_of(&s.doc, id) in PLACED && enclosing(&s.doc, id, {.Part, .Def}) == core.NONE_NODE {
			return true
		}
	}
	return false
}

capital :: proc(s: string) -> string {
	leading := false
	for w in ([]string{"the ", "a ", "an "}) {
		leading |= strings.has_prefix(s, w)
	}
	if !leading {
		return s
	}
	return strings.concatenate({strings.to_upper(s[:1], context.temp_allocator), s[1:]}, context.temp_allocator)
}

Face :: struct {
	word:   string,
	normal: [3]f64,
	rot:    [3]f64,
	u, v:   int,
	axis:   int,
}

FACES := []Face {
	{"top", {0, 0, 1}, {0, 0, 0}, 0, 1, 2},
	{"bottom", {0, 0, -1}, {180, 0, 0}, 0, 1, 2},
	{"front", {0, -1, 0}, {90, 0, 0}, 0, 2, 1},
	{"back", {0, 1, 0}, {-90, 0, 0}, 0, 2, 1},
	{"right", {1, 0, 0}, {0, 90, 0}, 1, 2, 0},
	{"left", {-1, 0, 0}, {0, -90, 0}, 1, 2, 0},
}

face_named :: proc(word: string) -> Face {
	for f in FACES {
		if f.word == word {
			return f
		}
	}
	return FACES[0]
}

to_vec3 :: proc(v: [3]f64) -> core.Vec3 {
	return {f32(v.x), f32(v.y), f32(v.z)}
}

from_vec3 :: proc(v: core.Vec3) -> [3]f64 {
	return {f64(v.x), f64(v.y), f64(v.z)}
}

plain_frame :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	return core.get_prop(d, id, .At) == core.NONE_EXPR && core.get_prop(d, id, .Rot) == core.NONE_EXPR && core.get_prop(d, id, .Scale) == core.NONE_EXPR
}

cutting_node :: proc(d: ^core.Document, target: core.Node_Id) -> core.Node_Id {
	if kind_of(d, target) == .Subtract {
		return target
	}
	if kind_of(d, target) == .Part || kind_of(d, target) == .Group || kind_of(d, target) == .Def {
		kids := geometry_children(d, target)
		if len(kids) == 1 && kind_of(d, kids[0]) == .Subtract && plain_frame(d, kids[0]) {
			return kids[0]
		}
		body := kids[0]
		if len(kids) > 1 {
			body = wrap_contents(d, target, .Union)
			if k := core.get_prop(d, target, .K); k != core.NONE_EXPR {
				core.set_prop(d, body, .K, k)
				core.unset_prop(d, target, .K)
			}
		}
		return wrap_node(d, body, .Subtract)
	}
	parent := d.nodes[target].parent
	if kind_of(d, parent) == .Subtract && d.nodes[parent].first_child == target {
		return parent
	}
	return wrap_node(d, target, .Subtract)
}

run_cut_hole :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES + {.Board})
	diameter := arg_num(&c, "diameter")
	depth := arg_num(&c, "depth")
	sink := arg_num(&c, "countersink")
	through := arg_bool(&c, "through", !has(&c, "depth"))
	given := arg_vec(&c, "at")
	if c.err != "" {
		return fail(c.err)
	}
	if diameter <= 0 {
		return fail("The hole diameter must be above zero.")
	}
	if kind_of(d, target) == .Board {
		id := core.add_node(d, target, .Hole)
		core.set_prop(d, id, .D, core.num(d, diameter))
		core.set_prop(d, id, .At, core.vec(d, given.x, given.y))
		choose_only(s, id)
		return node_result(s, fmt.tprintf("Drilled a %s mm hole in %s at %s.", number_text(diameter), display_name(d, target), point_text({given.x, given.y})), id)
	}
	for is_cutter(d, target) {
		target = d.nodes[target].parent
		target = enclosing(d, target, {.Subtract})
	}
	if sink != 0 && sink <= diameter {
		return failf("The countersink must be wider than the %s mm hole.", number_text(diameter))
	}
	inside := kind_of(d, target) in Kinds{.Part, .Subtract, .Group}
	if inside && len(geometry_children(d, target)) == 0 {
		return failf("%s is empty, so there is nothing to cut.", display_name(d, target))
	}
	scene, solid := probe_open(s, target, inside)
	if !solid {
		return failf("I could not build %s to find its surface.", display_name(d, target))
	}
	defer lang.scene_free(scene)
	tape := &probe_part(scene).tape
	lo, hi := from_vec3(tape.bounds.min), from_vec3(tape.bounds.max)
	size := hi - lo
	face := face_named(arg_text(&c, "face", "top"))
	at := (lo + hi) / 2
	if has(&c, "at") {
		if arg_vec_len(&c, "at") == 2 {
			at[face.u], at[face.v] = given.x, given.y
		} else {
			at[face.u], at[face.v] = given[face.u], given[face.v]
		}
	}
	reach := size[face.axis] + 10
	hit := false
	entry := -max(f64)
	offsets := [?][2]f64{{0, 0}, {1, 0}, {-1, 0}, {0, 1}, {0, -1}, {0.7, 0.7}, {-0.7, 0.7}, {0.7, -0.7}, {-0.7, -0.7}}
	sign := face.normal[face.axis]
	middle := (lo[face.axis] + hi[face.axis]) / 2
	for o, i in offsets {
		p := at
		p[face.u] += o.x * diameter * 0.49
		p[face.v] += o.y * diameter * 0.49
		p[face.axis] = middle + sign * reach
		found, dist := sdf.raycast(tape, to_vec3(p), to_vec3(-face.normal), f32(reach * 2))
		if found {
			hit = true
			entry = max(entry, reach - f64(dist))
		}
		if found && i == 0 {
			break
		}
	}
	if !hit {
		return failf("A hole at %s misses %s, which spans %s to %s mm.", point_text({at[face.u], at[face.v]}), display_name(d, target), point_text(lo[:]), point_text(hi[:]))
	}
	narrow := min(size[face.u], size[face.v])
	if diameter >= narrow {
		return failf("A %s mm hole is too wide for %s, which is %s mm across there.", number_text(diameter), display_name(d, target), number_text(tidy(narrow)))
	}
	label := display_name(d, target)
	holder := cutting_node(d, target)
	cylinder := core.add_node(d, holder, .Cylinder)
	core.set_prop(d, cylinder, .R, core.num(d, tidy(diameter / 2)))
	place := at
	if through {
		core.set_prop(d, cylinder, .H, core.num(d, tidy(size[face.axis] + 2)))
		place[face.axis] = middle
	} else {
		core.set_prop(d, cylinder, .H, core.num(d, tidy(depth + 1)))
		place[face.axis] = middle + sign * (entry + (1 - depth) / 2)
	}
	for &x in place {
		x = f64(i64(x * 1000 + (0.5 if x >= 0 else -0.5))) / 1000
	}
	set_position(d, cylinder, place)
	flat_rot := face.rot
	if face.axis == 2 {
		flat_rot = {}
	}
	set_rotation(d, cylinder, flat_rot)
	extra := ""
	if sink > 0 {
		h := (sink - diameter) / 2
		cone := core.add_node(d, holder, .Cone)
		over := 0.1
		core.set_prop(d, cone, .R1, core.num(d, tidy(diameter / 2)))
		core.set_prop(d, cone, .R2, core.num(d, tidy(sink / 2 + over)))
		core.set_prop(d, cone, .H, core.num(d, tidy(h + over)))
		where_at := at
		where_at[face.axis] = middle + sign * (entry + over - (h + over) / 2)
		set_position(d, cone, where_at)
		set_rotation(d, cone, face.rot)
		extra = fmt.tprintf(" with a %s mm countersink", number_text(sink))
	}
	choose_only(s, cylinder)
	deep := "through hole" if through else fmt.tprintf("hole %s mm deep", number_text(depth))
	return node_result(s, fmt.tprintf("Cut a %s mm %s%s in %s at %s.", number_text(diameter), deep, extra, label, point_text({at[face.u], at[face.v]})), cylinder)
}

run_add_pattern :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES)
	if c.err != "" {
		return fail(c.err)
	}
	kind := core.kind_from_word(arg_text(&c, "pattern", "grid"))
	owners := []struct {
		name: string,
		kind: core.Kind,
	} {
		{"n", .Grid},
		{"step", .Grid},
		{"count", .Polar},
		{"r", .Polar},
		{"angle", .Polar},
		{"axis", .Mirror},
	}
	for a in args {
		for o in owners {
			if o.name == a.name && o.kind != kind {
				return failf("%s belongs to a %s pattern, not %s.", a.name, core.KINDS[o.kind].word, article(core.KINDS[kind].word))
			}
		}
	}
	label := display_name(d, target)
	outer: core.Node_Id
	if kind_of(d, target) == .Part {
		if len(geometry_children(d, target)) == 0 {
			return failf("%s is empty, so there is nothing to repeat.", label)
		}
		outer = wrap_contents(d, target, kind)
	} else {
		outer = wrap_node(d, target, kind)
	}
	message: string
	#partial switch kind {
	case .Grid:
		if !has(&c, "n") {
			return fail("A grid needs n, the copies along x, y and z, such as [3, 2, 1].")
		}
		n := arg_vec(&c, "n", {1, 1, 1})
		if arg_vec_len(&c, "n") == 2 {
			n.z = 1
		}
		total := 1.0
		for v in n {
			if c.err == "" && (v < 1 || v != f64(int(v))) {
				return failf("n needs whole numbers of at least 1, but got %s.", point_text(n[:]))
			}
			total *= v
		}
		if total > 10000 {
			return failf("%s copies are too many. Keep the total at 10000 or fewer.", number_text(total))
		}
		if !has(&c, "step") {
			return fail("A grid needs step, the spacing between copies in mm, such as [20, 15, 0].")
		}
		step := arg_vec(&c, "step")
		axes := [3]string{"x", "y", "z"}
		for v, i in n {
			if v > 1 && step[i] == 0 && c.err == "" {
				return failf("step along %s is 0, so the copies would sit on top of each other.", axes[i])
			}
		}
		core.set_prop(d, outer, .N, core.vec(d, n.x, n.y, n.z))
		if v, _ := core.arg_get(args, "step"); arg_vec_len(&c, "step") == 3 {
			core.set_prop(d, outer, .Step, value_expr(&c, "step", .Vec3, v))
		} else {
			core.set_prop(d, outer, .Step, core.vec(d, step.x, step.y, step.z))
		}
		message = fmt.tprintf("Repeated %s in a %s grid, %s apart.", label, vector_text(n[:3 if n.z > 1 else 2], " x "), fmt.tprintf("%s mm", vector_text(step[:3 if n.z > 1 else 2], " x ")))
	case .Polar:
		if !has(&c, "count") {
			return fail("A polar pattern needs count, the number of copies.")
		}
		put(&c, outer, .N, "count")
		put(&c, outer, .R, "r")
		put(&c, outer, .Angle, "angle")
		message = fmt.tprintf("Repeated %s %s times around z.", label, number_text(arg_num(&c, "count")))
	case .Mirror:
		axis := arg_vec(&c, "axis", {1, 0, 0})
		if axis == {} {
			return fail("The mirror axis must not be zero.")
		}
		core.set_prop(d, outer, .Axis, core.vec(d, axis.x, axis.y, axis.z))
		message = fmt.tprintf("Mirrored %s across the plane facing %s.", label, axis_words(axis))
	}
	check_fields(&c, outer)
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, outer)
	return node_result(s, message, outer)
}

axis_words :: proc(a: [3]f64) -> string {
	for name, i in ([]string{"x", "y", "z"}) {
		rest := a
		rest[i] = 0
		if rest == {} && a[i] != 0 {
			return name if a[i] > 0 else fmt.tprintf("-%s", name)
		}
	}
	return point_text({a.x, a.y, a.z})
}

part_to_group :: proc(d: ^core.Document, part, parent: core.Node_Id, before := core.NONE_NODE) -> core.Node_Id {
	d.nodes[part].kind = .Group
	for f in core.KINDS[.Part].fields {
		if _, shared := core.field_of(.Group, f.key); !shared {
			core.unset_prop(d, part, f.key)
		}
	}
	relocate(d, part, parent, before)
	return part
}

merge_references :: proc(d: ^core.Document, a: core.Node_Id, others: []core.Node_Id, kind: core.Kind) -> (note: string, problem: string) {
	keep := name_of(d, a)
	is_merged :: proc(d: ^core.Document, others: []core.Node_Id, name: string) -> bool {
		for b in others {
			if name != "" && name_of(d, b) == name {
				return true
			}
		}
		return false
	}
	changed := make([dynamic]string, 0, 4, context.temp_allocator)
	holder := core.NONE_NODE
	joints := nodes_of(d, core.ROOT, {.Joint})
	for j in joints {
		first, second := prop_word(d, j, .A), prop_word(d, j, .B)
		first_gone, second_gone := is_merged(d, others, first), is_merged(d, others, second)
		label := display_name(d, j)
		if (first_gone || first == keep) && (second_gone || second == keep) {
			return "", fmt.tprintf("%s and %s are connected by the joint %s, so they move separately. Delete that joint first to combine them.", capital(first), second, label)
		}
		if kind == .Subtract && (first_gone || second_gone) {
			return "", fmt.tprintf("Cutting uses up %s, but the joint %s needs it. Delete that joint first, or cut with a copy.", first_gone ? first : second, label)
		}
		if second_gone || second == keep {
			if holder != core.NONE_NODE {
				return "", fmt.tprintf("The combined part would hang from two joints, %s and %s. Delete one of them first.", display_name(d, holder), label)
			}
			holder = j
		}
		if first_gone || second_gone {
			append(&changed, label)
		}
	}
	checks := nodes_of(d, core.ROOT, {.Check})
	to := d.nodes[a].name
	for n in checks {
		for b in others {
			if d.nodes[b].name == core.NONE_STR || !node_mentions(d, n, d.nodes[b].name, {.Cond}) {
				continue
			}
			label := display_name(d, n)
			if kind == .Subtract {
				return "", fmt.tprintf("Cutting uses up %s, but %s measures it. Delete that check first, or cut with a copy.", name_of(d, b), label)
			}
			if to != core.NONE_STR && node_mentions(d, n, to, {.Cond}) {
				return "", fmt.tprintf("%s compares %s with %s, which would become one part. Delete that check first.", capital(label), name_of(d, b), keep)
			}
			rename_in_expr(d, core.get_prop(d, n, .Cond), d.nodes[b].name, to, false)
			append(&changed, label)
		}
	}
	for j in joints {
		for b in others {
			for key in ([]core.Key{.A, .B}) {
				if prop_word(d, j, key) == name_of(d, b) {
					core.set_prop(d, j, key, name_expr(d, keep))
				}
			}
		}
	}
	up := keep
	for _ in 0 ..< len(joints) {
		_, up = joint_parent_of(d, up)
		if up == "" {
			break
		}
		if up == keep {
			return "", fmt.tprintf("A chain of joints leads from %s back to the parts it would absorb, so combining them would close a loop. Delete one of those joints first.", keep)
		}
	}
	if len(changed) == 0 {
		return "", ""
	}
	return fmt.tprintf(" %s now %s %s.", capital(list_text(changed[:])), len(changed) == 1 ? "refers to" : "refer to", keep), ""
}

run_boolean :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	kind := core.kind_from_word(arg_text(&c, "op"))
	a := arg_node(&c, "a", BODIES)
	names := strings.split_multi(arg_text(&c, "b"), {",", " and ", ";"}, context.temp_allocator)
	others := make([dynamic]core.Node_Id, 0, 4, context.temp_allocator)
	for n in names {
		if strings.trim_space(n) == "" {
			continue
		}
		id, err := resolve_ref(s, n, BODIES)
		complain(&c, err)
		append(&others, id)
	}
	if c.err != "" {
		return fail(c.err)
	}
	if len(others) == 0 {
		return fail("Name at least one other part or shape for b.")
	}
	label := display_name(d, a)
	labels := make([]string, len(others), context.temp_allocator)
	for b, i in others {
		labels[i] = display_name(d, b)
		if b == a {
			return failf("%s cannot be combined with itself.", label)
		}
		if is_inside(d, b, a) || is_inside(d, a, b) {
			return failf("%s and %s are one inside the other, so they cannot be combined.", label, labels[i])
		}
	}
	whole := kind_of(d, a) == .Part
	for b, i in others {
		if (kind_of(d, b) == .Part) != whole || (!whole && d.nodes[b].parent != d.nodes[a].parent) {
			return failf("%s and %s are not side by side. Use two parts, or two shapes in the same part.", label, labels[i])
		}
	}
	outer: core.Node_Id
	moved := ""
	if whole {
		if len(geometry_children(d, a)) == 0 {
			return failf("%s is empty.", label)
		}
		problem: string
		moved, problem = merge_references(d, a, others[:], kind)
		if problem != "" {
			return fail(problem)
		}
		if !plain_frame(d, a) {
			inner := core.add_node(d, core.ROOT, .Part, "")
			for key in ([]core.Key{.At, .Rot, .Scale}) {
				if e := core.get_prop(d, a, key); e != core.NONE_EXPR {
					core.set_prop(d, inner, key, e)
					core.unset_prop(d, a, key)
				}
			}
			for g in geometry_children(d, a) {
				relocate(d, g, inner)
			}
			part_to_group(d, inner, a)
		}
		kids := geometry_children(d, a)
		body := kids[0]
		if len(kids) > 1 {
			body = wrap_contents(d, a, .Union)
		}
		outer = body if kind_of(d, body) == kind && plain_frame(d, body) else wrap_node(d, body, kind)
		for b in others {
			part_to_group(d, b, outer)
		}
	} else {
		parent := d.nodes[a].parent
		if kind_of(d, a) == kind && plain_frame(d, a) && name_of(d, a) == "" {
			outer = a
		} else if kind_of(d, parent) == .Subtract && d.nodes[parent].first_child == a && kind == .Subtract {
			return failf("%s is already cut by %s.", label, list_text(labels))
		} else {
			outer = wrap_node(d, a, kind)
		}
		for b in others {
			relocate(d, b, outer)
		}
	}
	put(&c, outer, .K, "k")
	if c.err != "" {
		return fail(c.err)
	}
	focus := a if whole else outer
	choose_only(s, focus)
	message: string
	#partial switch kind {
	case .Union:
		message = fmt.tprintf("Joined %s to %s.", list_text(labels), label)
	case .Subtract:
		message = fmt.tprintf("Cut %s out of %s.", list_text(labels), label)
	case:
		message = fmt.tprintf("Kept only where %s and %s overlap.", label, list_text(labels))
	}
	return node_result(s, strings.concatenate({message, moved}, context.temp_allocator), focus)
}

run_round_edges :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES)
	r := arg_num(&c, "r")
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(d, target)
	ROUNDABLE :: Kinds{.Box, .Rect, .Cylinder, .Polygon}
	found := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	if kind_of(d, target) in ROUNDABLE {
		append(&found, target)
	} else {
		for n in nodes_of(d, target, ROUNDABLE) {
			inner := n
			cut := false
			for inner != target && inner != core.NONE_NODE {
				p := d.nodes[inner].parent
				cut |= kind_of(d, p) == .Subtract && d.nodes[p].first_child != inner
				inner = p
			}
			if !cut {
				append(&found, n)
			}
		}
	}
	if len(found) == 0 {
		return failf("%s has no box, cylinder, rectangle or polygon edges to round.", capital(label))
	}
	for n in found {
		key := core.Key.K if kind_of(d, n) == .Cylinder else core.Key.R
		if v, _ := core.arg_get(args, "r"); v != nil {
			core.set_prop(d, n, key, value_expr(&c, "r", .Length, v))
		}
		check_fields(&c, n)
		if c.err != "" {
			return fail(c.err)
		}
	}
	choose_only(s, target)
	if r == 0 {
		return node_result(s, fmt.tprintf("Made the edges of %s sharp.", label), target)
	}
	return node_result(s, fmt.tprintf("Rounded the edges of %s to %s mm.", label, number_text(r)), target)
}

run_hollow :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES)
	thick := arg_num(&c, "thick", 2)
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(d, target)
	body := target
	if kind_of(d, target) == .Part {
		kids := geometry_children(d, target)
		if len(kids) == 0 {
			return failf("%s is empty, so there is nothing to hollow.", label)
		}
		body = kids[0]
		if len(kids) == 1 && kind_of(d, body) == .Subtract && plain_frame(d, body) && d.nodes[body].first_child != core.NONE_NODE {
			body = d.nodes[body].first_child
		} else if len(kids) > 1 {
			body = wrap_contents(d, target, .Union)
		}
	}
	if kind_of(d, body) == .Shell {
		return failf("%s is already hollow. Set thick on it instead.", capital(label))
	}
	b, ok := node_bounds(s, body)
	if !ok {
		return failf("I could not build %s to hollow it.", label)
	}
	size := from_vec3(b.max - b.min)
	least := min(size.x, size.y, size.z)
	if thick * 2 >= least {
		return failf("A %s mm wall leaves no room inside %s. The wall must be under %s mm.", number_text(thick), label, number_text(tidy(least / 2)))
	}
	open := arg_text(&c, "open", "none")
	if open != "none" && thick * 4 > least {
		thickest := number_text(tidy(least / 4))
		return failf("With an open face the wall must be %s mm or less for %s.", thickest, label)
	}
	shell := wrap_node(d, body, .Shell)
	wall := core.num(d, thick)
	if v, given := core.arg_get(args, "thick"); given {
		wall = value_expr(&c, "thick", .Length, v)
	}
	core.set_prop(d, shell, .Thick, wall)
	result := shell
	tail := ""
	if open != "none" {
		face := face_named(open)
		cut := wrap_node(d, shell, .Subtract)
		group := core.add_node(d, cut, .Group)
		shift := face.normal * thick * 2
		set_position(d, group, shift)
		inner := core.add_node(d, group, .Offset)
		core.set_prop(d, inner, .R, core.num(d, -thick))
		clone_node(d, body, inner)
		result = cut
		tail = fmt.tprintf(" and opened the %s", open)
	}
	focus := target if kind_of(d, target) == .Part else result
	choose_only(s, focus)
	if c.err != "" {
		return fail(c.err)
	}
	return node_result(s, fmt.tprintf("Hollowed %s to a %s mm wall%s.", label, number_text(thick), tail), focus)
}
