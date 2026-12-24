package brain

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:tools"

Call :: struct {
	tool: string,
	def:  ^core.Tool,
	args: [dynamic]core.Arg,
}

Fill :: struct {
	calls:   [dynamic]Call,
	ask:     string,
	missing: string,
	options: [dynamic]Choice,
}

add_call :: proc(f: ^Fill, tool: string) -> ^Call {
	def, _ := tools.find(tool)
	append(&f.calls, Call{tool = tool, def = def, args = make([dynamic]core.Arg, 0, 6, context.temp_allocator)})
	return &f.calls[len(f.calls) - 1]
}

param_named :: proc(t: ^core.Tool, name: string) -> ^core.Tool_Param {
	if t == nil {
		return nil
	}
	for &p in t.params {
		if p.name == name {
			return &p
		}
	}
	return nil
}

put_arg :: proc(c: ^Call, value: core.Value, names: ..string) -> bool {
	if c == nil || value == nil {
		return false
	}
	if text, is_text := value.(string); is_text && text == "" {
		return false
	}
	for name in names {
		if c.def != nil && param_named(c.def, name) == nil {
			continue
		}
		for &a in c.args {
			if a.name == name {
				a.value = value
				return true
			}
		}
		append(&c.args, core.Arg{name, value})
		return true
	}
	return false
}

vector :: proc(v: [3]f64, count := 3) -> []f64 {
	out := make([]f64, count, context.temp_allocator)
	for &x, i in out {
		x = round_value(v[i])
	}
	return out
}

node_ref :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	if id == core.NONE_NODE {
		return ""
	}
	name := core.str(d, d.nodes[id].name)
	if name != "" {
		count := 0
		for n in d.nodes {
			if .Dead not_in n.flags && n.name != core.NONE_STR && strings.equal_fold(core.str(d, n.name), name) {
				count += 1
			}
		}
		if count == 1 && !tools.is_pronoun(name) {
			return name
		}
	}
	return fmt.tprintf("#%d", u32(id))
}

ref_text :: proc(r: ^Reader, i: int) -> string {
	if i < 0 || i >= len(r.refs) {
		return ""
	}
	if r.refs[i].named || r.refs[i].node == core.NONE_NODE {
		return r.refs[i].text
	}
	return node_ref(r.d, r.refs[i].node)
}

GENERIC_NOUNS := [?]string {
	"edge", "edges", "corner", "corners", "wall", "walls", "height", "width", "length", "depth", "size", "radius", "diameter", "thickness", "middle", "center", "centre", "top", "bottom", "left", "right", "side", "sides", "back",
	"front", "colour", "color", "material", "board", "pcb", "model", "whole", "thing", "things", "part", "parts", "object", "body", "end", "ends", "whole", "selected", "selection", "current", "position", "origin", "x", "y", "z",
	"other", "last", "first", "hole", "holes", "shape", "same", "name", "scene", "design", "angle", "rotation", "everything", "item", "surface", "face", "outside", "inside", "way", "ground", "floor", "value", "scale", "new", "one",
}

@(private)
unknown_noun :: proc(r: ^Reader) -> string {
	for t, i in r.tokens {
		if t.kind != .Word || !is_word(r, i - 1, "the", "my", "our") || one_of(t.low, GENERIC_NOUNS[:]) {
			continue
		}
		if _, ok := label_of(t.low); ok {
			continue
		}
		if _, ok := shape_of(t.low); ok {
			continue
		}
		if _, ok := colour_of(t.low); ok || is_material_word(t.low) || is_net_word(t.low) {
			continue
		}
		return t.raw
	}
	return ""
}

@(private)
has_pronoun :: proc(r: ^Reader) -> bool {
	return says(r, "it", "that", "this", "them", "these", "those", "selected", "selection")
}

@(private)
extra_of :: proc(g: ^Segment, name: string) -> (core.Value, bool) {
	for i := len(g.extra) - 1; i >= 0; i -= 1 {
		if g.extra[i].name == name {
			return g.extra[i].value, true
		}
	}
	return nil, false
}

find_target :: proc(r: ^Reader, f: ^Fill, accept: tools.Kinds, skip := -1, name := "target") -> (node: core.Node_Id, text: string, ok: bool) {
	if v, given := extra_of(r.g, name); given {
		if s, is_text := v.(string); is_text {
			id, _ := tools.resolve_ref(r.s, s, accept)
			return id, s, true
		}
	}
	for ref, i in r.refs {
		if i == skip {
			continue
		}
		if ref.node != core.NONE_NODE {
			id := tools.adapt_to(r.d, ref.node, accept)
			if id != core.NONE_NODE {
				if id == ref.node {
					return id, ref_text(r, i), true
				}
				return id, node_ref(r.d, id), true
			}
			continue
		}
		if len(ref.maybe) > 1 {
			ask_which(r, f, fmt.tprintf("Which %s do you mean?", ref.text), ref.maybe, name)
			return core.NONE_NODE, "", false
		}
		if ref.named || len(r.refs) == 1 {
			return core.NONE_NODE, ref.text, true
		}
	}
	current := tools.current_nodes(r.s, accept)
	if len(current) == 1 && (has_pronoun(r) || unknown_noun(r) == "") {
		return current[0], "", true
	}
	sets := [2]tools.Kinds{accept & {.Part, .Board}, accept}
	candidates: []core.Node_Id
	for set in sets {
		if set == {} {
			continue
		}
		candidates = tools.nodes_of(r.d, core.ROOT, set)
		if len(candidates) > 0 {
			break
		}
	}
	if len(candidates) == 1 && unknown_noun(r) == "" {
		return candidates[0], "", true
	}
	if len(candidates) == 0 {
		return core.NONE_NODE, "", true
	}
	noun := unknown_noun(r)
	ask_which(r, f, noun != "" ? fmt.tprintf("There is nothing called %s. Which one do you mean?", noun) : "Which one do you mean?", candidates, name)
	return core.NONE_NODE, "", false
}

@(private)
ask_which :: proc(r: ^Reader, f: ^Fill, question: string, candidates: []core.Node_Id, name: string) {
	f.ask = question
	f.missing = name
	clear(&f.options)
	for id in candidates[:min(len(candidates), 6)] {
		label := tools.display_name(r.d, id)
		if tools.name_of(r.d, id) == "" {
			label = fmt.tprintf("%s #%d", label, u32(id))
			if owner := tools.enclosing(r.d, id, {.Part, .Board}); owner != core.NONE_NODE {
				label = fmt.tprintf("%s in %s", label, tools.name_of(r.d, owner))
			}
		}
		append(&f.options, Choice{kind = .Argument, label = label, arg = {name, node_ref(r.d, id)}})
	}
}

@(private)
put_target :: proc(r: ^Reader, f: ^Fill, c: ^Call, accept: tools.Kinds, names: ..string) -> core.Node_Id {
	id, text, ok := find_target(r, f, accept)
	if ok {
		if text == "" && has_pronoun(r) && len(tools.current_nodes(r.s, accept)) == 1 {
			text = "it"
		}
		put_arg(c, text, ..names)
	}
	return id
}

fill_segment :: proc(b: ^Brain, s: ^core.Session, g: ^Segment) -> (f: Fill) {
	f.calls = make([dynamic]Call, 0, 4, context.temp_allocator)
	f.options = make([dynamic]Choice, 0, 6, context.temp_allocator)
	r := read_segment(b, s, g)
	if strings.has_prefix(g.class, TEMPLATE_PREFIX) {
		c := add_call(&f, "insert_source")
		source, board := template_source(&r, g.class)
		put_arg(c, source, "source")
		if board != "" {
			route := add_call(&f, "route_trace")
			put_arg(route, board, "board")
		}
	} else {
		fill_tool(&f, &r, g.class)
	}
	for &c in f.calls {
		for x in g.extra {
			if param_named(c.def, x.name) != nil && (x.name != "target" || len(f.calls) == 1) {
				put_arg(&c, x.value, x.name)
			}
		}
	}
	return
}

@(private)
fill_tool :: proc(f: ^Fill, r: ^Reader, class: string) {
	switch class {
	case "add_shape":
		fill_shape(f, r)
	case "cut_hole", "add_mounting_hole":
		fill_hole(f, r, class)
	case "add_pattern":
		fill_pattern(f, r)
	case "boolean":
		fill_boolean(f, r)
	case "round_edges":
		c := add_call(f, class)
		put_target(r, f, c, tools.BODIES, "target")
		v, ok := take(r, .Radius, .Corner)
		if !ok {
			v, ok = take_plain(r)
		}
		if !ok {
			v, ok = take(r, .Thick, .Width, .Diameter, .Deep)
		}
		put_arg(c, ok ? v : 1.0, "r", "radius")
	case "hollow":
		c := add_call(f, class)
		put_target(r, f, c, tools.BODIES, "target")
		v, ok := take(r, .Wall, .Thick)
		if !ok {
			v, ok = take_plain(r)
		}
		put_arg(c, ok ? v : 2.0, "thick", "thickness", "wall")
		face := face_word(r)
		if face != "" && says(r, "open", "opening", "without", "remove", "no") {
			put_arg(c, face, "open")
		}
	case "set_field":
		fill_field(f, r)
	case "set_param":
		fill_param(f, r)
	case "add_param":
		fill_new_param(f, r)
	case "move":
		fill_move(f, r)
	case "rotate":
		fill_rotate(f, r)
	case "scale":
		fill_scale(f, r)
	case "set_material":
		fill_material(f, r)
	case "rename":
		c := add_call(f, class)
		name := ""
		for t, i in r.tokens {
			if t.kind == .Word && one_of(t.low, []string{"to", "called", "named", "call", "as", "name"}) {
				start := i + 1
				if t.low == "call" || t.low == "name" {
					if is_word(r, start, "it", "this", "that") {
						start += 1
					} else if len(r.refs) > 0 && r.refs[0].token <= start + 1 && r.refs[0].token >= start {
						start = r.refs[0].token + r.refs[0].count
					} else {
						continue
					}
				}
				if is_word(r, start, "a", "an", "the") {
					start += 1
				}
				if n := join_name(r, start); n != "" {
					name = n
				}
			}
		}
		if name == "" && len(r.refs) > 0 {
			name = join_name(r, r.refs[0].token + r.refs[0].count)
		}
		for i := len(r.refs) - 1; i > 0; i -= 1 {
			pop(&r.refs)
		}
		if len(r.refs) == 1 && strings.equal_fold(r.refs[0].text, name) {
			clear(&r.refs)
		}
		put_target(r, f, c, tools.EVERYTHING, "target")
		put_arg(c, name, "name")
		if name == "" && f.ask == "" {
			f.ask = "What should the new name be?"
			f.missing = "name"
		}
	case "duplicate":
		c := add_call(f, class)
		put_target(r, f, c, tools.BODIES + tools.Kinds{.Comp, .Board, .Hole}, "target")
		put_arg(c, name_after(r, "called", "named", "call"), "name")
		if r.at_count > 0 {
			put_arg(c, vector(r.at, r.at_count), "at", "to")
		} else if by, ok := read_shift(r); ok {
			put_arg(c, vector(by), "by")
		}
		for _ in 1 ..< min(r.count, 20) {
			again := add_call(f, class)
			for a in f.calls[0].args {
				if a.name != "name" {
					append(&again.args, a)
				}
			}
		}
	case "delete":
		fill_delete(f, r)
	case "set_visibility":
		fill_visibility(f, r)
	case "select":
		c := add_call(f, class)
		switch {
		case says(r, "nothing", "none", "deselect", "unselect"):
			put_arg(c, "none", "target")
		case says(r, "all", "everything") && len(r.refs) == 0:
			put_arg(c, "all", "target")
		case len(r.refs) > 1:
			names := make([]string, len(r.refs), context.temp_allocator)
			for _, i in r.refs {
				names[i] = ref_text(r, i)
			}
			put_arg(c, strings.join(names, ", ", context.temp_allocator), "target")
		case:
			put_target(r, f, c, tools.EVERYTHING, "target")
		}
	case "add_part":
		c := add_call(f, class)
		name := name_after(r, "called", "named", "call", "for")
		if name == "" {
			name = name_after(r, "part", "body")
		}
		if name == "" {
			name = tools.unique_name(r.d, "part1")
		}
		put_arg(c, name, "name")
		if m, _, _, ok := find_material_phrase(r.tokens); ok {
			put_arg(c, m, "material")
		}
		if says(r, "wrap", "into", "turn", "group", "convert") && len(r.refs) > 0 {
			put_arg(c, true, "wrap")
			put_arg(c, ref_text(r, 0), "target")
		}
	case "add_joint":
		fill_joint(f, r)
	case "pose_joint":
		fill_pose(f, r)
	case "add_board":
		fill_board(f, r)
	case "add_component":
		fill_component(f, r)
	case "connect_pins":
		fill_connect(f, r)
	case "route_trace":
		fill_trace(f, r)
	case "add_via":
		c := add_call(f, class)
		put_arg(c, net_or_default(r, f), "net")
		if r.at_count > 0 {
			put_arg(c, vector(r.at, 2), "at")
		} else {
			put_arg(c, vector({}, 2), "at")
		}
		if v, ok := take(r, .Bore); ok {
			put_arg(c, v, "drill", "hole")
		}
		if v, ok := take(r, .Diameter); ok {
			put_arg(c, v, "diameter", "d")
		} else if v, ok = take_unit(r, {.Length}); ok {
			put_arg(c, v, "diameter", "d")
		}
	case "pour_zone":
		c := add_call(f, class)
		put_arg(c, net_or_default(r, f), "net")
		put_arg(c, layer_word(r), "layer")
		if v, ok := take(r, .Clearance); ok {
			put_arg(c, v, "clearance")
		}
	case "fit_enclosure":
		c := add_call(f, class)
		if v, ok := take(r, .Wall, .Thick); ok {
			put_arg(c, v, "wall", "thick")
		}
		if v, ok := take(r, .Clearance, .Spacing); ok {
			put_arg(c, v, "gap", "clearance")
		}
		if v, ok := take_unit(r, {.Length}); ok {
			put_arg(c, v, "wall", "thick")
		}
		if m, _, _, ok := find_material_phrase(r.tokens); ok {
			put_arg(c, m, "material")
		}
		put_arg(c, name_after(r, "called", "named"), "name")
	case "simulate":
		c := add_call(f, class)
		if v, ok := take_unit(r, {.Second}); ok {
			put_arg(c, "tran", "mode")
			put_arg(c, round_value(v * 1000), "stop")
		} else if says(r, "transient", "time", "startup") {
			put_arg(c, "tran", "mode")
		}
	case "measure":
		fill_measure(f, r)
	case "add_check":
		fill_check(f, r)
	case "export":
		fill_export(f, r)
	case "get_source", "get_tree":
		c := add_call(f, class)
		if len(r.refs) > 0 && r.refs[0].node != core.NONE_NODE {
			put_arg(c, ref_text(r, 0), "target")
		}
	case "undo", "redo":
		c := add_call(f, class)
		steps := r.count
		if v, ok := take_unit(r, {.None, .Factor}); ok && steps == 0 {
			steps = int(v)
		}
		if steps > 1 {
			put_arg(c, f64(min(steps, 100)), "steps")
		}
	case "add_supply":
		fill_supply(f, r)
	case "add_probe":
		c := add_call(f, class)
		put_arg(c, net_or_default(r, f), "net")
	case "move_into":
		c := add_call(f, class)
		if len(r.refs) > 0 {
			put_arg(c, ref_text(r, len(r.refs) - 1), "parent")
			if len(r.refs) > 1 {
				put_arg(c, ref_text(r, 0), "target")
			}
		} else {
			f.ask = "Which part should it go into?"
			f.missing = "parent"
		}
	case "insert_source", "replace_source":
		add_call(f, class)
		if _, ok := extra_of(r.g, "source"); !ok {
			f.ask = "Paste the source to insert."
			f.missing = "source"
		}
	case:
		fill_generic(f, r, class)
	}
}

@(private)
fill_generic :: proc(f: ^Fill, r: ^Reader, class: string) {
	c := add_call(f, class)
	if c.def == nil {
		return
	}
	for p in c.def.params {
		if !p.req {
			continue
		}
		#partial switch p.type {
		case .Name, .Text:
			if len(r.refs) > 0 {
				put_arg(c, ref_text(r, 0), p.name)
			}
		case .Number, .Length, .Angle, .Count:
			if v, ok := take_plain(r); ok {
				put_arg(c, v, p.name)
			}
		case .Vec2, .Vec3:
			if r.at_count > 0 {
				put_arg(c, vector(r.at, r.at_count), p.name)
			} else if r.dim_count > 0 {
				put_arg(c, vector(r.dims, r.dim_count), p.name)
			}
		case .Enum:
			for w in strings.fields(p.options, context.temp_allocator) {
				if says(r, w) {
					put_arg(c, w, p.name)
				}
			}
		}
		if _, given := core.arg_get(c.args[:], p.name); !given && f.ask == "" {
			f.ask = fmt.tprintf("I still need %s.", p.doc != "" ? p.doc : p.name)
			f.missing = p.name
			for w in strings.fields(p.options, context.temp_allocator) {
				append(&f.options, Choice{kind = .Argument, label = w, arg = {p.name, w}})
			}
		}
	}
}

@(private)
face_word :: proc(r: ^Reader) -> string {
	for t in r.tokens {
		switch t.low {
		case "top", "bottom", "front", "back", "left", "right":
			return t.low
		case "underside", "underneath", "base":
			return "bottom"
		case "rear", "behind":
			return "back"
		}
	}
	return ""
}

@(private)
layer_word :: proc(r: ^Reader) -> string {
	switch face_word(r) {
	case "bottom", "back":
		return "bottom"
	case "top", "front":
		return "top"
	}
	if says(r, "solder") {
		return "bottom"
	}
	return ""
}

default_size :: proc(s: Shape_Word) -> [3]f64 {
	if s.flat {
		return {60, 40, 3}
	}
	return {20, 20, 20}
}

@(private)
box_size :: proc(r: ^Reader, w: Shape_Word) -> [3]f64 {
	size := default_size(w)
	if r.dim_count == 3 {
		return r.dims
	}
	set: [3]bool
	if r.dim_count == 2 {
		size.x, size.y = r.dims.x, r.dims.y
		set.x, set.y = true, true
		if !w.flat {
			size.z = min(r.dims.x, r.dims.y) / 2
		}
	}
	long, has_long := take(r, .Length)
	wide, has_wide := take(r, .Width)
	deep, has_deep := take(r, .Deep)
	tall, has_tall := take(r, .Height)
	thick, has_thick := take(r, .Thick)
	if has_long {
		size.x, set.x = long, true
		if has_wide {
			size.y, set.y = wide, true
		}
	} else if has_wide {
		size.x, set.x = wide, true
	}
	if has_deep {
		k := !set.y ? 1 : 2
		size[k], set[k] = deep, true
	}
	if has_tall {
		size.z, set.z = tall, true
	}
	if has_thick {
		k := !set.z ? 2 : 1
		size[k], set[k] = thick, true
	}
	any_set := set.x || set.y || set.z
	for {
		v, ok := take_plain(r)
		if !ok {
			break
		}
		if !any_set && !w.flat {
			next := 0
			for q in r.quantities {
				if !q.used && q.label == .None {
					next += 1
				}
			}
			if next == 0 {
				return {v, v, v}
			}
		}
		if !any_set && w.flat {
			next := 0
			for q in r.quantities {
				if !q.used && q.label == .None {
					next += 1
				}
			}
			if next == 0 {
				return {v, v, v < 6 ? v : 3}
			}
		}
		k := !set.x ? 0 : !set.y ? 1 : !set.z ? 2 : -1
		if k < 0 {
			break
		}
		size[k], set[k] = v, true
		any_set = true
	}
	if set.x && !set.y && !w.flat {
		size.y = size.x
		if !set.z {
			size.z = size.x
		}
	}
	return size
}

@(private)
round_radius :: proc(r: ^Reader) -> (f64, bool) {
	return take(r, .Radius, .Diameter)
}

fill_shape :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_shape")
	w := Shape_Word{"box", .Box, false}
	found := false
	at := -1
	for t, i in r.tokens {
		if s, ok := shape_of(t.low); ok && t.kind == .Word {
			if found && !(w.word == "square" || w.word == "rectangle" || w.word == "hex" || w.word == "hexagon" || w.word == "triangle") {
				continue
			}
			if is_word(r, i - 1, "the", "that") && !found && !is_word(r, i - 2, "make", "create", "add") {
				continue
			}
			if found && w.kind == .Prism {
				continue
			}
			w, found, at = s, true, i
		}
	}
	if v, ok := extra_of(r.g, "kind"); ok {
		if text, is_text := v.(string); is_text {
			w = {text, core.kind_from_word(text), false}
			found = true
		}
	}
	if !found {
		if r.dim_count == 0 && len(r.quantities) == 0 {
			f.ask = "Which shape should I add?"
			f.missing = "kind"
			for kind in ([]core.Kind{.Box, .Cylinder, .Sphere, .Cone, .Torus}) {
				word := core.KINDS[kind].word
				append(&f.options, Choice{kind = .Argument, label = word, arg = {"kind", word}})
			}
			return
		}
	}
	put_arg(c, core.KINDS[w.kind].word, "kind")
	size: [3]f64
	#partial switch w.kind {
	case .Box, .Wedge, .Ellipsoid:
		if corner, ok := take(r, .Corner, .Radius); ok && w.kind == .Box {
			put_arg(c, corner, "r")
		} else if w.kind == .Box && says(r, "rounded", "round") {
			put_arg(c, 2.0, "r")
		}
		size = box_size(r, w)
		put_arg(c, vector(size), "size")
	case .Sphere:
		v := 10.0
		if x, ok := take(r, .Radius); ok {
			v = x
		} else if x, ok = take(r, .Diameter, .Width, .Height, .Length); ok {
			v = x / 2
		} else if x, ok = take_plain(r); ok {
			v = x / 2
		}
		size = {v * 2, v * 2, v * 2}
		put_arg(c, round_value(v), "r")
	case .Cylinder, .Prism:
		v, h := 10.0, w.flat ? 3.0 : 20.0
		if w.kind == .Prism {
			h = 10
		}
		if w.word == "shaft" || w.word == "rod" || w.word == "dowel" || w.word == "peg" {
			v, h = 4, 40
		}
		has_r, has_h := false, false
		if x, ok := take(r, .Radius); ok {
			v, has_r = x, true
		} else if x, ok = take(r, .Diameter, .Width); ok {
			v, has_r = x / 2, true
		}
		if x, ok := take(r, .Height, .Length, .Deep, .Thick); ok {
			h, has_h = x, true
		}
		if r.dim_count >= 2 {
			if !has_r {
				v, has_r = r.dims.x / 2, true
			}
			if !has_h {
				h, has_h = r.dims[r.dim_count - 1], true
			}
		}
		if w.kind == .Prism {
			n := 6.0
			switch w.word {
			case "triangle":
				n = 3
			case "pentagon":
				n = 5
			case "octagon":
				n = 8
			}
			if x, ok := take(r, .Sides); ok {
				n = x
			}
			put_arg(c, n, "n")
		}
		if x, ok := take_plain(r); ok {
			if !has_r {
				v, has_r = x / 2, true
			} else if !has_h {
				h, has_h = x, true
			}
		}
		if x, ok := take_plain(r); ok && !has_h {
			h, has_h = x, true
		}
		if !has_r && says(r, "thin", "slim", "skinny") {
			v = 4
		}
		if !has_h && says(r, "tall", "long") {
			h = 60
		}
		size = {v * 2, v * 2, h}
		put_arg(c, round_value(v), "r")
		put_arg(c, round_value(h), "h")
	case .Cone:
		a, b, h := 10.0, 0.0, 20.0
		if w.word == "frustum" || w.word == "funnel" {
			b = 5
		}
		if x, ok := take(r, .Radius_A, .Radius); ok {
			a = x
		} else if x, ok = take(r, .Diameter, .Width); ok {
			a = x / 2
		}
		if x, ok := take(r, .Radius_B, .Radius); ok {
			b = x
		} else if x, ok = take(r, .Diameter); ok {
			b = x / 2
		}
		if x, ok := take(r, .Height, .Length, .Deep, .Thick); ok {
			h = x
		}
		if r.dim_count >= 2 {
			a, h = r.dims.x / 2, r.dims[r.dim_count - 1]
		}
		if x, ok := take_plain(r); ok {
			h = x
		}
		size = {max(a, b) * 2, max(a, b) * 2, h}
		put_arg(c, round_value(a), "r1")
		put_arg(c, round_value(b), "r2")
		put_arg(c, round_value(h), "h")
	case .Capsule:
		v, l := 5.0, 40.0
		if x, ok := take(r, .Radius); ok {
			v = x
		} else if x, ok = take(r, .Diameter, .Width, .Thick); ok {
			v = x / 2
		}
		if x, ok := take(r, .Length, .Height, .Deep); ok {
			l = x
		} else if r.dim_count >= 2 {
			l, v = max(r.dims.x, r.dims.y), min(r.dims.x, r.dims.y) / 2
		} else if x, ok = take_plain(r); ok {
			l = x
		}
		half := max(l / 2 - v, v * 0.1)
		put_arg(c, vector({-half, 0, 0}), "a")
		put_arg(c, vector({half, 0, 0}), "b")
		put_arg(c, round_value(v), "r")
		size = {l, v * 2, v * 2}
	case .Torus:
		a, b := 15.0, 3.0
		has_a, has_b := false, false
		if x, ok := take(r, .Radius_B); ok {
			b, has_b = x, true
		} else if x, ok = take(r, .Thick); ok {
			b, has_b = x / 2, true
		}
		if x, ok := take(r, .Radius_A, .Radius); ok {
			a, has_a = x, true
		} else if x, ok = take(r, .Diameter, .Width); ok {
			a, has_a = x / 2, true
		}
		if x, ok := take(r, .Radius); ok && !has_b {
			b, has_b = x, true
		}
		if r.dim_count >= 2 {
			a, b, has_a, has_b = r.dims.x, r.dims.y, true, true
		}
		if x, ok := take_plain(r); ok {
			if !has_a {
				a, has_a = x, true
			} else if !has_b {
				b, has_b = x, true
			}
		}
		if x, ok := take_plain(r); ok && !has_b {
			b, has_b = x, true
		}
		if !has_b || b > a {
			b = min(b, a / 4)
		}
		size = {(a + b) * 2, (a + b) * 2, b * 2}
		put_arg(c, round_value(a), "r1")
		put_arg(c, round_value(b), "r2")
	}
	name := name_after(r, "called", "named", "call")
	if m, _, _, ok := find_material_phrase(r.tokens); ok {
		put_arg(c, m, "material", "mat")
	}
	onto := -1
	if r.at_count > 0 {
		put_arg(c, vector(r.at, r.at_count), "at")
	} else if len(r.refs) > 0 && r.refs[0].node != core.NONE_NODE && r.refs[0].token != at {
		ref := r.refs[0]
		before := ref.token - 1
		for before > 0 && is_word(r, before, "the", "my", "that", "this", "of", "a") {
			before -= 1
		}
		if is_word(r, before, "top", "on", "onto", "atop") {
			onto = 0
			put_arg(c, "model", "parent")
		} else if b, ok := quick_bounds(r, ref.node, false); ok {
			gap := 5.0
			if x, given := take(r, .Spacing, .Edge); given {
				gap = x
			}
			lo, hi := bounds_of(b)
			mid := (lo + hi) / 2
			p := mid
			p.z = lo.z + size.z / 2
			switch {
			case is_word(r, before, "under", "below", "beneath", "underneath"):
				p.z = lo.z - size.z / 2
			case is_word(r, before, "above", "over"):
				p.z = hi.z + size.z / 2 + gap
			case is_word(r, before, "in", "inside", "into", "within"):
				p = mid
			case is_word(r, before, "behind"):
				p.y = hi.y + size.y / 2 + gap
			case says(r, "front"):
				p.y = lo.y - size.y / 2 - gap
			case says(r, "left"):
				p.x = lo.x - size.x / 2 - gap
			case:
				p.x = hi.x + size.x / 2 + gap
			}
			put_arg(c, vector(p), "at")
			put_arg(c, "model", "parent")
		}
	}
	count := clamp(r.count, 1, 24)
	if count > 1 {
		pitch := size.x * 1.5
		if x, ok := take(r, .Spacing); ok {
			pitch = x
		}
		base := r.at_count > 0 ? r.at : [3]f64{}
		first := make([]core.Arg, len(c.args), context.temp_allocator)
		copy(first, c.args[:])
		put_arg(c, vector({base.x - pitch * f64(count - 1) / 2, base.y, base.z}), "at")
		for i in 1 ..< count {
			more := add_call(f, "add_shape")
			for a in first {
				if a.name != "name" && a.name != "at" {
					append(&more.args, a)
				}
			}
			put_arg(more, vector({base.x + pitch * (f64(i) - f64(count - 1) / 2), base.y, base.z}), "at")
		}
	}
	if name != "" && count == 1 {
		n := add_call(f, "rename")
		put_arg(n, "it", "target")
		put_arg(n, name, "name")
	}
	if onto >= 0 {
		m := add_call(f, "move")
		put_arg(m, "it", "target")
		put_arg(m, ref_text(r, onto), "onto")
	}
	for t, i in r.tokens {
		if col, ok := colour_of(t.low); ok && t.kind == .Word {
			_, first, n, has := find_material_phrase(r.tokens)
			if has && i >= first && i < first + n {
				continue
			}
			p := add_call(f, "set_color")
			if p.def == nil {
				pop(&f.calls)
				break
			}
			rgb := col.rgb
			put_arg(p, vector(rgb), "color")
			put_arg(p, "it", "target")
			break
		}
	}
}

bounds_of :: proc(b: core.Aabb) -> (lo, hi: [3]f64) {
	for i in 0 ..< 3 {
		lo[i], hi[i] = f64(b.min[i]), f64(b.max[i])
	}
	return
}

quick_bounds :: proc(r: ^Reader, id: core.Node_Id, inside: bool) -> (core.Aabb, bool) {
	if id == core.NONE_NODE {
		return {}, false
	}
	d := r.d
	node := id
	offset: [3]f64
	for {
		if !(inside && node == id) {
			at, ok := tools.prop_vec(d, node, .At)
			if !ok || core.get_prop(d, node, .Rot) != core.NONE_EXPR || core.get_prop(d, node, .Scale) != core.NONE_EXPR {
				return tools.node_bounds(r.s, id, inside)
			}
			offset += at
		}
		kind := d.nodes[node].kind
		if kind == .Subtract || ((kind == .Part || kind == .Group || kind == .Shell) && d.nodes[node].first_child != core.NONE_NODE && d.nodes[node].first_child == d.nodes[node].last_child) {
			node = d.nodes[node].first_child
			if node == core.NONE_NODE {
				return {}, false
			}
			continue
		}
		if kind == .Box {
			size, ok := tools.prop_vec(d, node, .Size)
			if ok {
				a, b := offset - size / 2, offset + size / 2
				return {{f32(a.x), f32(a.y), f32(a.z)}, {f32(b.x), f32(b.y), f32(b.z)}}, true
			}
		}
		return tools.node_bounds(r.s, id, inside)
	}
}

FACE_AXES := [?]struct {
	word: string,
	u, v: int,
} {
	{"top", 0, 1},
	{"bottom", 0, 1},
	{"front", 0, 2},
	{"back", 0, 2},
	{"left", 1, 2},
	{"right", 1, 2},
}

fill_hole :: proc(f: ^Fill, r: ^Reader, class: string) {
	accept := tools.BODIES + tools.Kinds{.Board}
	node: core.Node_Id
	text: string
	ok: bool
	body := core.NONE_NODE
	for ref in r.refs {
		if ref.node != core.NONE_NODE && r.d.nodes[ref.node].kind in tools.BODIES {
			body = ref.node
		}
	}
	class := class
	if class == "add_mounting_hole" && body != core.NONE_NODE {
		class = "cut_hole"
	}
	if class == "add_mounting_hole" {
		boards := tools.nodes_of(r.d, core.ROOT, {.Board})
		if len(boards) > 0 {
			node = boards[0]
		}
		ok = true
	} else {
		if says(r, "pcb", "board") && len(r.refs) == 0 && len(tools.nodes_of(r.d, core.ROOT, {.Board})) == 1 {
			node = tools.nodes_of(r.d, core.ROOT, {.Board})[0]
			text, ok = node_ref(r.d, node), true
		} else {
			node, text, ok = find_target(r, f, accept)
		}
		if ok && node == core.NONE_NODE && text == "" {
			f.ask = "There is nothing to drill yet. Add a shape first."
			return
		}
	}
	diameter := 3.2
	sized := false
	for t in r.tokens {
		if d, screw := screw_of(t.low); screw {
			diameter, sized = d, true
			if says(r, "tap", "tapped", "tapping", "threaded", "insert") {
				diameter = math.round(d / 1.13 * 0.85 * 10) / 10
			}
		}
	}
	if v, given := take(r, .Diameter, .Bore, .Width); given {
		diameter, sized = v, true
	} else if v, given = take(r, .Radius); given {
		diameter, sized = v * 2, true
	}
	depth, has_depth := take(r, .Deep, .Height, .Length)
	edge, has_edge := take(r, .Edge)
	pitch, has_pitch := take(r, .Spacing)
	sink, has_sink := take(r, .Sink)
	if !sized {
		if v, given := take_plain(r); given {
			diameter, sized = v, true
		}
	}
	if !has_depth && says(r, "blind", "deep") {
		if v, given := take_plain(r); given {
			depth, has_depth = v, true
		}
	}
	corners := says(r, "corner", "corners") || (class == "add_mounting_hole" && r.at_count == 0)
	is_board := node != core.NONE_NODE && r.d.nodes[node].kind == .Board
	if (class == "add_mounting_hole" || is_board) && (corners || class == "add_mounting_hole") {
		c := add_call(f, "add_mounting_hole")
		put_arg(c, diameter, "diameter", "d")
		if len(tools.nodes_of(r.d, core.ROOT, {.Board})) > 1 && text != "" {
			put_arg(c, text, "board")
		}
		if r.at_count > 0 {
			put_arg(c, vector(r.at, 2), "at")
		} else {
			put_arg(c, true, "corners")
		}
		if has_edge {
			put_arg(c, edge, "inset")
		}
		return
	}
	if !ok {
		c := add_call(f, "cut_hole")
		put_arg(c, diameter, "diameter")
		return
	}
	face := face_word(r)
	if face == "left" || face == "right" || face == "back" || face == "front" {
		if !says(r, "face", "side", "wall", "end") || has_edge {
			face = ""
		}
	}
	if face == "top" {
		face = ""
	}
	count := clamp(r.count, 1, 64)
	if corners && r.count == 0 {
		count = says(r, "corner") ? 1 : 4
	}
	offsets := make([dynamic][2]f64, 0, 8, context.temp_allocator)
	placed := false
	along := 0.0
	directions := [?]string{"left", "right", "front", "back"}
	directed := false
	for w in directions {
		directed |= says(r, w)
	}
	if count > 1 || corners || has_edge || (directed && face == "") {
		b, known := quick_bounds(r, node, true)
		if known {
			lo, hi := bounds_of(b)
			axes := FACE_AXES[0]
			for a in FACE_AXES {
				if a.word == face {
					axes = a
				}
			}
			mid := [2]f64{(lo[axes.u] + hi[axes.u]) / 2, (lo[axes.v] + hi[axes.v]) / 2}
			half := [2]f64{(hi[axes.u] - lo[axes.u]) / 2, (hi[axes.v] - lo[axes.v]) / 2}
			inset := has_edge ? edge : min(diameter / 2 + max(3, diameter * 0.5), min(half.x, half.y) * 0.8)
			reach := half - inset
			placed = true
			wide := reach.x >= reach.y ? 0 : 1
			switch {
			case corners:
				spots := [4][2]f64{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}
				for i in 0 ..< count {
					append(&offsets, mid + spots[i % 4] * reach)
				}
				if count > 4 {
					resize(&offsets, 4)
				}
			case count > 1 && says(r, "circle", "ring", "around", "radially", "circular", "polar"):
				radius := min(half.x, half.y) * 0.7
				if v, given := take_plain(r); given {
					radius = v / 2
				} else if has_edge {
					radius = min(reach.x, reach.y)
				}
				for i in 0 ..< count {
					a := math.TAU * f64(i) / f64(count)
					append(&offsets, mid + [2]f64{math.cos(a), math.sin(a)} * radius)
				}
			case count > 1:
				if says(r, "vertical", "vertically", "y") {
					wide = 1
				}
				span := has_pitch ? pitch * f64(count - 1) : says(r, "ends", "end", "edges", "edge") || has_edge ? reach[wide] * 2 : min(reach[wide] * 2, 2 * half[wide] * f64(count - 1) / f64(count))
				if says(r, "together", "adjacent") || (says(r, "side") && !has_edge) {
					span = min(span, diameter * 2 * f64(count - 1))
				}
				for i in 0 ..< count {
					p := mid
					p[wide] += span * (f64(i) / f64(count - 1) - 0.5)
					append(&offsets, p)
				}
			case:
				p := mid
				if says(r, "left") {
					p.x -= reach.x
				} else if says(r, "right") {
					p.x += reach.x
				}
				if says(r, "front") {
					p.y -= reach.y
				} else if says(r, "back") {
					p.y += reach.y
				}
				if p == mid && has_edge {
					p.x -= reach.x
				}
				append(&offsets, p)
			}
			along = reach[wide]
		}
	}
	if !placed {
		if r.at_count > 0 && count > 1 {
			for i in 0 ..< count {
				step := has_pitch ? pitch : diameter * 2.5
				append(&offsets, [2]f64{r.at.x + step * f64(i), r.at.y})
			}
		} else {
			append(&offsets, [2]f64{})
		}
	}
	for p in offsets {
		c := add_call(f, "cut_hole")
		if len(offsets) > 1 && text == "" {
			put_arg(c, node_ref(r.d, node), "target")
		} else {
			put_arg(c, text, "target")
		}
		put_arg(c, round_value(diameter), "diameter", "d")
		if has_depth {
			put_arg(c, depth, "depth")
		}
		put_arg(c, face, "face")
		if has_sink {
			put_arg(c, sink, "countersink")
		} else if says(r, "countersink", "countersunk") {
			put_arg(c, diameter * 2, "countersink")
		}
		if r.at_count > 0 && len(offsets) == 1 {
			put_arg(c, vector(r.at, r.at_count), "at")
		} else if placed || r.at_count > 0 {
			put_arg(c, vector({p.x, p.y, 0}, 2), "at")
		}
	}
}

fill_pattern :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_pattern")
	node := put_target(r, f, c, tools.BODIES, "target")
	axis, has_axis := axis_word(r)
	if says(r, "mirror", "mirrored", "reflect", "symmetric", "symmetrical", "reflection") {
		put_arg(c, "mirror", "pattern", "kind")
		put_arg(c, has_axis ? axis : "x", "axis")
		return
	}
	count := r.count
	if count == 0 {
		if v, ok := take_unit(r, {.None}); ok && v == math.floor(v) && v >= 1 {
			count = int(v)
		}
	}
	if says(r, "around", "circle", "circular", "radial", "radially", "ring", "polar", "round", "bolt") {
		put_arg(c, "polar", "pattern", "kind")
		put_arg(c, f64(count > 0 ? count : 6), "count", "n")
		if v, ok := take(r, .Radius); ok {
			put_arg(c, v, "r")
		} else if v, ok = take(r, .Diameter); ok {
			put_arg(c, v / 2, "r")
		} else if v, ok = take_unit(r, {.Length}); ok {
			put_arg(c, v / (says(r, "circle") ? 2 : 1), "r")
		}
		if v, ok := take(r, .Angle); ok {
			put_arg(c, v, "angle")
		}
		return
	}
	put_arg(c, "grid", "pattern", "kind")
	n := [3]f64{1, 1, 1}
	k := has_axis ? int(axis[0] - 'x') : says(r, "vertically", "stack", "stacked", "up") ? 2 : 0
	if r.dim_count >= 2 {
		n = {r.dims.x, r.dims.y, r.dim_count == 3 ? r.dims.z : 1}
	} else {
		n[k] = f64(count > 0 ? count : 3)
	}
	put_arg(c, vector(n), "n", "count")
	step: [3]f64
	spacing, spaced := take(r, .Spacing)
	if !spaced {
		spacing, spaced = take_unit(r, {.Length})
	}
	if !spaced {
		spacing, spaced = take_plain(r)
	}
	lo, hi: [3]f64
	if !spaced {
		if b, ok := quick_bounds(r, node, false); ok {
			lo, hi = bounds_of(b)
		} else {
			hi = {16, 16, 16}
		}
	}
	for i in 0 ..< 3 {
		if n[i] > 1 {
			step[i] = spaced ? spacing : math.round((hi[i] - lo[i]) * 1.25 * 10) / 10
		}
	}
	put_arg(c, vector(step), "step", "spacing")
}

@(private)
pair_up :: proc(r: ^Reader, shapes: []core.Node_Id) {
	parent :: proc(r: ^Reader, n: core.Node_Id) -> core.Node_Id {
		return r.d.nodes[n].parent
	}
	if parent(r, shapes[0]) == parent(r, shapes[1]) {
		return
	}
	single_a := []core.Node_Id{shapes[0]}
	single_b := []core.Node_Id{shapes[1]}
	left := len(r.refs[0].maybe) > 0 ? r.refs[0].maybe : single_a
	right := len(r.refs[1].maybe) > 0 ? r.refs[1].maybe : single_b
	#reverse for x in left {
		#reverse for y in right {
			if x != y && parent(r, x) == parent(r, y) {
				shapes[0], shapes[1] = x, y
				return
			}
		}
	}
}

fill_boolean :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "boolean")
	op := "union"
	if says(r, "intersect", "intersection", "overlap", "common", "overlapping") {
		op = "intersect"
	} else if says(r, "subtract", "cut", "minus", "remove", "carve", "take", "difference", "subtracted", "punch", "away", "out", "knock") {
		op = "subtract"
	}
	if v, ok := extra_of(r.g, "op"); ok {
		if text, is_text := v.(string); is_text {
			op = text
		}
	}
	put_arg(c, op, "op")
	if v, ok := take(r, .Radius); ok {
		put_arg(c, v, "k")
	} else if v, ok = take_unit(r, {.Length}); ok {
		put_arg(c, v, "k")
	}
	shapes := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	for ref in r.refs {
		if ref.node != core.NONE_NODE && r.d.nodes[ref.node].kind in tools.BODIES {
			append(&shapes, ref.node)
		}
	}
	if len(shapes) == 2 && len(r.refs) == 2 {
		pair_up(r, shapes[:])
	}
	if len(shapes) >= 2 {
		if op == "subtract" {
			between := -1
			for i in r.refs[0].token ..< r.refs[1].token {
				if is_word(r, i, "from", "of", "in", "into", "away", "through") {
					between = i
				}
			}
			if between >= 0 {
				shapes[0], shapes[1] = shapes[1], shapes[0]
			}
		}
	} else {
		all := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
		parts := 0
		for n := r.d.nodes[core.ROOT].first_child; n != core.NONE_NODE; n = r.d.nodes[n].next {
			if r.d.nodes[n].kind in tools.BODIES {
				append(&all, n)
				parts += int(r.d.nodes[n].kind == .Part)
			}
		}
		if parts > 1 && len(all) > parts {
			#reverse for n, i in all {
				if r.d.nodes[n].kind != .Part {
					ordered_remove(&all, i)
				}
			}
		}
		if len(all) == 1 {
			inner := tools.geometry_children(r.d, all[0])
			if len(inner) > 1 {
				clear(&all)
				append(&all, ..inner)
			}
		}
		if len(shapes) == 1 {
			for n in all {
				if n != shapes[0] && (len(all) == 2 || op == "union") {
					append(&shapes, n)
				}
			}
			if op == "subtract" && len(shapes) == 2 && !says(r, "from") {
				shapes[0], shapes[1] = shapes[1], shapes[0]
			}
		} else if len(all) == 2 || (op == "union" && len(all) > 1) {
			append(&shapes, ..all[:])
		}
	}
	if len(shapes) < 2 {
		f.ask = "Name the two shapes to combine."
		f.missing = "a"
		return
	}
	put_arg(c, node_ref(r.d, shapes[0]), "a")
	rest := make([]string, len(shapes) - 1, context.temp_allocator)
	for &x, i in rest {
		x = node_ref(r.d, shapes[i + 1])
	}
	put_arg(c, strings.join(rest, ", ", context.temp_allocator), "b")
}

find_param :: proc(r: ^Reader) -> string {
	list := make([dynamic]string, 0, 16, context.temp_allocator)
	for n in r.d.nodes {
		if n.kind == .Param && .Dead not_in n.flags && n.name != core.NONE_STR {
			append(&list, strings.to_lower(core.str(r.d, n.name), context.temp_allocator))
		}
	}
	names := Names{list[:]}
	for _, i in r.tokens {
		if index, count := match_name(names, r.tokens, i); count > 0 {
			id := core.find_named(r.d, list[index], .Param)
			return core.str(r.d, r.d.nodes[id].name)
		}
	}
	for t in r.tokens {
		if t.kind != .Word || len(t.low) < 4 {
			continue
		}
		found, hits := "", 0
		for name in list {
			for piece in strings.split(name, "_", context.temp_allocator) {
				if piece == t.low || stem(piece) == stem(t.low) {
					id := core.find_named(r.d, name, .Param)
					found = core.str(r.d, r.d.nodes[id].name)
					hits += 1
					break
				}
			}
		}
		if hits == 1 {
			return found
		}
	}
	return ""
}

@(private)
identifier_token :: proc(r: ^Reader) -> string {
	for t in r.tokens {
		if t.kind == .Word && strings.index_byte(t.low, '_') > 0 {
			return t.raw
		}
	}
	return ""
}

fill_param :: proc(f: ^Fill, r: ^Reader) {
	name := find_param(r)
	if name == "" {
		if identifier_token(r) == "" && (len(r.refs) > 0 || len(tools.current_nodes(r.s, tools.BODIES)) == 1) && !says(r, "param", "parameter", "variable", "slider") {
			fill_field(f, r)
			return
		}
	}
	c := add_call(f, "set_param")
	if name == "" {
		name = identifier_token(r)
	}
	if name == "" {
		for t, i in r.tokens {
			if t.kind == .Word && !is_word(r, i, "set", "the", "to", "change", "make", "param", "parameter", "variable", "value", "slider", "of", "be", "up", "down", "turn", "adjust", "a", "is", "it") {
				name = t.raw
				break
			}
		}
	}
	put_arg(c, name, "name")
	change := read_change(r)
	if change.kind == .Add || change.kind == .Multiply {
		id := core.find_named(r.d, name, .Param)
		if id != core.NONE_NODE {
			if now, ok := tools.prop_num(r.d, id, .Value); ok {
				put_arg(c, apply_change(change, now, 1), "value")
				return
			}
		}
	}
	if change.kind == .None {
		f.ask = fmt.tprintf("What should %s be?", name != "" ? name : "the parameter")
		f.missing = "value"
		return
	}
	put_arg(c, round_value(change.value), "value")
}

fill_new_param :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_param")
	name := identifier_token(r)
	if name == "" {
		name = name_after(r, "called", "named", "parameter", "param", "variable", "slider", "for")
	}
	if len(name) > 2 && r.quantities != nil {
		for q in r.quantities {
			tail := fmt.tprintf("_%s", r.tokens[q.token].raw)
			if strings.has_suffix(name, tail) {
				name = name[:len(name) - len(tail)]
				break
			}
		}
	}
	if name == "" {
		for t, i in r.tokens {
			if t.kind == .Word && (is_word(r, i - 1, "the", "a") || r.tokens[min(i + 1, len(r.tokens) - 1)].low == "=") && !is_word(r, i, "parameter", "param", "variable", "slider", "new") {
				name = t.raw
				break
			}
		}
	}
	low, has_low := take(r, .Low)
	high, has_high := take(r, .High)
	step, has_step := take(r, .Step)
	value, has_value := 0.0, false
	for &q in r.quantities {
		if !q.used {
			value, has_value = q.value, true
			q.used = true
			break
		}
	}
	if !has_value {
		value = has_low && has_high ? (low + high) / 2 : has_low ? low : 10
	}
	if name == "" {
		f.ask = "What should the parameter be called?"
		f.missing = "name"
	}
	put_arg(c, name, "name")
	put_arg(c, value, "value")
	if has_low {
		put_arg(c, low, "min")
	}
	if has_high {
		put_arg(c, high, "max")
	}
	if has_step {
		put_arg(c, step, "step")
	}
}

fill_field :: proc(f: ^Fill, r: ^Reader) {
	if col, ok := first_colour(r); ok && len(r.quantities) == 0 {
		c := add_call(f, "set_color")
		put_target(r, f, c, tools.BODIES + tools.Kinds{.Board}, "target")
		rgb := col.rgb
		put_arg(c, vector(rgb), "color")
		return
	}
	accept := tools.EVERYTHING - tools.Kinds{.Param, .Let, .Material, .Check}
	if r.at_count > 0 && says(r, "position", "location", "coordinates", "origin") {
		fill_move(f, r)
		return
	}
	if len(r.refs) == 0 && len(tools.current_nodes(r.s, accept)) != 1 || says(r, "param", "parameter", "variable", "slider") {
		if name := find_param(r); name != "" {
			fill_param(f, r)
			return
		}
	}
	node, text, ok := find_target(r, f, accept)
	if !ok {
		add_call(f, "set_field")
		return
	}
	if node == core.NONE_NODE {
		if text == "" {
			f.ask = "There is nothing to change yet."
			return
		}
		c := add_call(f, "set_field")
		put_arg(c, text, "target")
		change := read_change(r)
		put_arg(c, field_guess(change.label), "field")
		put_arg(c, change.value, "value")
		return
	}
	if r.d.nodes[node].kind == .Joint {
		joint := node_ref(r.d, node)
		low, has_low := take(r, .Low)
		high, has_high := take(r, .High)
		if !has_low && !has_high && says(r, "limit", "limits", "range", "between", "restrict") {
			numbers := make([dynamic]f64, 0, 4, context.temp_allocator)
			for t in r.tokens {
				if t.kind == .Number {
					append(&numbers, t.num)
				}
			}
			if len(numbers) == 2 {
				low, high = min(numbers[0], numbers[1]), max(numbers[0], numbers[1])
				has_low, has_high = true, true
			}
		}
		if has_low {
			c := add_call(f, "set_field")
			put_arg(c, joint, "target")
			put_arg(c, "min", "field")
			put_arg(c, low, "value")
		}
		if has_high {
			c := add_call(f, "set_field")
			put_arg(c, joint, "target")
			put_arg(c, "max", "field")
			put_arg(c, high, "value")
		}
		if has_low || has_high {
			return
		}
	}
	if r.d.nodes[node].kind == .Comp {
		c := add_call(f, "set_field")
		put_arg(c, node_ref(r.d, node), "target")
		for t in r.tokens {
			if one_of(t.low, FOOTPRINTS[:]) || one_of(t.raw, FOOTPRINTS[:]) {
				put_arg(c, "kind", "field")
				put_arg(c, t.low, "value")
				return
			}
		}
		if says(r, "side", "underside", "bottom") {
			put_arg(c, "side", "field")
			put_arg(c, layer_word(r), "value")
			return
		}
		put_arg(c, "value", "field")
		if v := value_text(r); v != "" {
			put_arg(c, v, "value")
			return
		}
		f.ask = "What value should it have?"
		f.missing = "value"
		return
	}
	if r.dim_count >= 2 {
		leaf := node
		if r.d.nodes[node].kind != .Board {
			leaf = solid_leaf(r.d, node)
		}
		if leaf != core.NONE_NODE {
			if field, has_size := core.field_of(r.d.nodes[leaf].kind, .Size); has_size {
				emit_field(f, r, leaf, "size", vector(r.dims, field.type == .Vec2 ? 2 : r.dim_count == 3 ? 3 : 2))
				if field.type == .Vec3 && r.dim_count == 2 {
					now, _ := tools.prop_vec(r.d, leaf, .Size)
					put_arg(&f.calls[len(f.calls) - 1], vector({r.dims.x, r.dims.y, now.z}), "value")
				}
				return
			}
		}
	}
	if r.at_count >= 2 {
		c := add_call(f, "move")
		put_arg(c, node_ref(r.d, node), "target")
		put_arg(c, vector(r.at, r.at_count), "to")
		return
	}
	many := 0
	for q in r.quantities {
		if q.label != .None && q.label <= .Angle && q.label != .Wall {
			many += 1
		}
	}
	if many > 1 {
		before := len(f.calls)
		sizes: [3]f64
		leaf := solid_leaf(r.d, node)
		boxy := leaf != core.NONE_NODE && r.d.nodes[leaf].kind == .Box
		if boxy {
			sizes, _ = tools.prop_vec(r.d, leaf, .Size)
		}
		touched := false
		for &q in r.quantities {
			slot, found := find_slot(r, node, q.label)
			if !found {
				continue
			}
			q.used = true
			if boxy && slot.index >= 0 {
				sizes[slot.index] = q.value
				touched = true
				continue
			}
			emit_slot(f, r, slot, {kind = .Set, value = q.value, label = q.label})
		}
		if touched {
			emit_field(f, r, leaf, "size", vector(sizes))
		}
		if len(f.calls) > before {
			return
		}
	}
	change := read_change(r)
	if change.kind == .None {
		c := add_call(f, "set_field")
		put_arg(c, node_ref(r.d, node), "target")
		f.ask = "What should I change it to? Give a size, such as 20 mm tall."
		f.missing = "value"
		return
	}
	if change.label == .None {
		if change.kind == .Multiply {
			c := add_call(f, "scale")
			put_arg(c, node_ref(r.d, node), "target")
			put_arg(c, round_value(change.value), "factor")
			return
		}
		leaf := solid_leaf(r.d, node)
		if change.kind == .Add && leaf != core.NONE_NODE && r.d.nodes[leaf].kind == .Box {
			now, _ := tools.prop_vec(r.d, leaf, .Size)
			emit_field(f, r, leaf, "size", vector(now + change.value))
			return
		}
		if leaf != core.NONE_NODE && r.d.nodes[leaf].kind == .Box {
			change.label = .Width
			f.ask = "Which size should change?"
			f.missing = "label"
			for x in ([]string{"width", "depth", "height"}) {
				l, _ := label_of(x)
				slot, _ := find_slot(r, node, l.label)
				now, _ := tools.prop_vec(r.d, leaf, .Size)
				now[max(slot.index, 0)] = change.value
				size := vector(now)
				append(&f.options, Choice{kind = .Argument, label = x, arg = {"value", size}})
			}
			c := add_call(f, "set_field")
			put_arg(c, node_ref(r.d, leaf), "target")
			put_arg(c, "size", "field")
			if v, given := extra_of(r.g, "value"); given {
				f.ask = ""
				clear(&f.options)
				put_arg(c, v, "value")
			}
			return
		}
		change.label = .Diameter
	}
	slot, found := find_slot(r, node, change.label)
	if !found {
		c := add_call(f, "set_field")
		put_arg(c, node_ref(r.d, node), "target")
		put_arg(c, field_guess(change.label), "field")
		put_arg(c, change.value, "value")
		return
	}
	emit_slot(f, r, slot, change)
}

@(private)
field_guess :: proc(l: Label) -> string {
	#partial switch l {
	case .Radius, .Corner:
		return "radius"
	case .Diameter:
		return "diameter"
	case .Height, .Deep, .Length:
		return "height"
	case .Width:
		return "width"
	case .Thick, .Wall:
		return "thickness"
	case .Angle:
		return "angle"
	case .Sides:
		return "n"
	}
	return "size"
}

@(private)
Direction :: struct {
	word: string,
	axis: int,
	sign: f64,
}

DIRECTIONS := [?]Direction {
	{"right", 0, 1},
	{"left", 0, -1},
	{"up", 2, 1},
	{"upwards", 2, 1},
	{"upward", 2, 1},
	{"raise", 2, 1},
	{"lift", 2, 1},
	{"higher", 2, 1},
	{"above", 2, 1},
	{"down", 2, -1},
	{"downwards", 2, -1},
	{"downward", 2, -1},
	{"lower", 2, -1},
	{"drop", 2, -1},
	{"below", 2, -1},
	{"back", 1, 1},
	{"backward", 1, 1},
	{"backwards", 1, 1},
	{"away", 1, 1},
	{"forward", 1, -1},
	{"forwards", 1, -1},
	{"front", 1, -1},
	{"closer", 1, -1},
	{"x", 0, 1},
	{"y", 1, 1},
	{"z", 2, 1},
}

read_shift :: proc(r: ^Reader) -> (by: [3]f64, ok: bool) {
	pending := Direction{}
	number := 0.0
	has_number := false
	seen := Direction{}
	for t, i in r.tokens {
		if t.kind == .Number && is_length(t.unit) {
			if pending.word != "" {
				by[pending.axis] += pending.sign * t.num
				pending = {}
				ok = true
			} else {
				number, has_number = t.num, true
			}
			continue
		}
		if t.kind != .Word {
			continue
		}
		if t.low == "back" && is_word(r, i - 1, "go", "the") {
			continue
		}
		for d in DIRECTIONS {
			if d.word != t.low {
				continue
			}
			d := d
			if d.axis == 0 && len(d.word) == 1 && is_word(r, i - 1, "negative", "minus") {
				d.sign = -1
			}
			seen = d
			if has_number {
				by[d.axis] += d.sign * number
				has_number = false
				pending = {}
				ok = true
			} else {
				pending = d
			}
			break
		}
	}
	if !ok && seen.word != "" {
		by[seen.axis] = seen.sign * (says(r, "lot", "far", "way") ? 20 : says(r, "bit", "little", "slightly", "tad", "touch", "hair") ? 2 : 5)
		return by, true
	}
	if has_number && !ok {
		return {}, false
	}
	return
}

fill_move :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "move")
	onto := -1
	for ref, i in r.refs {
		if ref.node == core.NONE_NODE || i == 0 && len(r.refs) == 1 && !has_pronoun(r) {
			continue
		}
		before := ref.token - 1
		for before > 0 && is_word(r, before, "the", "my", "that", "of", "top") {
			before -= 1
		}
		if is_word(r, before, "on", "onto", "atop") {
			onto = i
		}
	}
	if onto >= 0 {
		put_arg(c, ref_text(r, onto), "onto")
		ordered_remove(&r.refs, onto)
		put_target(r, f, c, tools.MOVABLE, "target")
		return
	}
	put_target(r, f, c, tools.MOVABLE, "target")
	if r.at_count > 0 {
		put_arg(c, vector(r.at, r.at_count), "to")
		return
	}
	if by, ok := read_shift(r); ok {
		put_arg(c, vector(by), "by")
		return
	}
	if len(r.refs) > 1 && r.refs[1].node != core.NONE_NODE {
		if b, ok := quick_bounds(r, r.refs[1].node, false); ok {
			lo, hi := bounds_of(b)
			if says(r, "center", "centre", "middle", "inside", "into", "align", "line") {
				put_arg(c, vector((lo + hi) / 2), "to")
				return
			}
			half := [3]f64{5, 5, 5}
			if own, fine := quick_bounds(r, r.refs[0].node, false); fine {
				a, z := bounds_of(own)
				half = (z - a) / 2
			}
			p := (lo + hi) / 2
			p.x = hi.x + half.x + 5
			put_arg(c, vector(p), "to")
			return
		}
	}
	if says(r, "center", "centre", "middle", "zero", "home") {
		put_arg(c, vector({}), "to")
		return
	}
	if v, ok := take_plain(r); ok {
		put_arg(c, vector({v, 0, 0}), "by")
		return
	}
	if f.ask == "" {
		f.ask = "Which way should it move?"
		f.missing = "by"
		for d in ([]struct {
				word: string,
				by:   [3]f64,
			}{{"right 10 mm", {10, 0, 0}}, {"left 10 mm", {-10, 0, 0}}, {"up 10 mm", {0, 0, 10}}, {"down 10 mm", {0, 0, -10}}}) {
			append(&f.options, Choice{kind = .Argument, label = d.word, arg = {"by", vector(d.by)}})
		}
		if _, given := extra_of(r.g, "by"); given {
			f.ask = ""
			clear(&f.options)
		}
	}
}

fill_rotate :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "rotate")
	node := put_target(r, f, c, tools.BODIES + tools.Kinds{.Board, .Comp, .Joint}, "target")
	if node != core.NONE_NODE && r.d.nodes[node].kind == .Joint {
		clear(&f.calls)
		fill_pose(f, r)
		return
	}
	angle := 90.0
	if says(r, "around", "flip", "upside", "over", "backwards") && !says(r, "axis") {
		angle = 180
	}
	if v, ok := take(r, .Angle); ok {
		angle = v
	} else if v, ok = take_unit(r, {.Turn}); ok {
		angle = v
	} else if v, ok = take_plain(r, {.None}); ok {
		angle = v
	} else if says(r, "bit", "little", "slightly") {
		angle = 10
	} else if says(r, "quarter") {
		angle = 90
	}
	if says(r, "clockwise", "cw", "right") && !says(r, "counter", "anti", "anticlockwise", "counterclockwise", "ccw") {
		angle = -angle
	}
	axis, ok := axis_word(r)
	if !ok {
		axis = "z"
		if says(r, "pitch", "tilt", "forward", "forwards", "backward", "backwards", "up", "down", "over", "flip", "upside") {
			axis = "x"
		} else if says(r, "side", "roll") {
			axis = "y"
		}
	}
	put_arg(c, angle, "angle")
	put_arg(c, axis, "axis")
}

fill_scale :: proc(f: ^Fill, r: ^Reader) {
	change := read_change(r)
	if change.kind != .Multiply && change.kind != .None && (change.label != .None || change.unit == .Length) {
		for &q in r.quantities {
			q.used = false
		}
		fill_field(f, r)
		return
	}
	c := add_call(f, "scale")
	put_target(r, f, c, tools.BODIES, "target")
	factor := 1.2
	#partial switch change.kind {
	case .Multiply:
		factor = change.value
		for t, i in r.tokens {
			if t.kind == .Number && t.unit == .Percent && is_word(r, find_word(r, "scale"), "scale") && t.num > 100 {
				factor = t.num / 100
			}
			if t.kind == .Number && t.unit == .Factor && says(r, "smaller", "shrink", "reduce") && t.num > 1 {
				factor = 1 / t.num
			}
			_ = i
		}
	case .Set, .Add:
		factor = abs(change.value)
		if factor == 0 {
			factor = 1
		}
	}
	if factor <= 0 {
		factor = 0.1
	}
	put_arg(c, round_value(factor), "factor")
}

@(private)
first_colour :: proc(r: ^Reader) -> (Colour_Word, bool) {
	for t in r.tokens {
		if t.kind == .Word {
			if c, ok := colour_of(t.low); ok {
				return c, true
			}
		}
	}
	return {}, false
}

fill_material :: proc(f: ^Fill, r: ^Reader) {
	accept := tools.BODIES + tools.Kinds{.Board}
	name, _, _, ok := find_material_phrase(r.tokens)
	colour, coloured := first_colour(r)
	if !ok {
		for m in core.MATERIALS {
			if m.name != "default" && says(r, m.name) {
				name, ok = m.name, true
			}
		}
	}
	if !ok && coloured {
		c := add_call(f, "set_color")
		if c.def != nil {
			put_target(r, f, c, accept, "target")
			rgb := colour.rgb
			put_arg(c, vector(rgb), "color")
			return
		}
		clear(&f.calls)
	}
	c := add_call(f, "set_material")
	put_target(r, f, c, accept, "target")
	if ok {
		put_arg(c, name, "material")
		if coloured && name != "pla_black" && name != "pla_white" && name != "alu_black" && !(colour.word == "gold" && name == "gold") {
			p := add_call(f, "set_color")
			put_target(r, f, p, accept, "target")
			rgb := colour.rgb
			put_arg(p, vector(rgb), "color")
			if p.def == nil {
				pop(&f.calls)
			}
		}
		return
	}
	if f.ask == "" {
		f.ask = "Which material?"
		f.missing = "material"
		for m in ([]string{"pla_black", "pla_white", "petg", "alu_6061", "steel", "tpu"}) {
			append(&f.options, Choice{kind = .Argument, label = m, arg = {"material", m}})
		}
		if _, given := extra_of(r.g, "material"); given {
			f.ask = ""
			clear(&f.options)
		}
	}
}

fill_delete :: proc(f: ^Fill, r: ^Reader) {
	if says(r, "everything", "all") && len(r.refs) == 0 {
		add_call(f, "clear_model")
		return
	}
	found := 0
	for ref, i in r.refs {
		if ref.node == core.NONE_NODE && !ref.named && len(r.refs) > 1 {
			continue
		}
		c := add_call(f, "delete")
		put_arg(c, ref_text(r, i), "target")
		found += 1
	}
	if found > 0 {
		return
	}
	c := add_call(f, "delete")
	if says(r, "hole", "holes") {
		holes := tools.nodes_of(r.d, core.ROOT, {.Subtract})
		if len(holes) > 0 {
			last := r.d.nodes[holes[len(holes) - 1]].last_child
			if last != core.NONE_NODE {
				put_arg(c, node_ref(r.d, last), "target")
				return
			}
		}
	}
	put_target(r, f, c, tools.EVERYTHING - tools.Kinds{.Param, .Let, .Material}, "target")
}

fill_visibility :: proc(f: ^Fill, r: ^Reader) {
	visible := !says(r, "hide", "invisible", "conceal", "off")
	only := find_word(r, "only", "just", "but", "except", "isolate")
	if only >= 0 && len(r.refs) > 0 {
		all := add_call(f, "set_visibility")
		put_arg(all, "all", "target")
		put_arg(all, says(r, "but", "except") ? visible : false, "visible")
		for _, i in r.refs {
			c := add_call(f, "set_visibility")
			put_arg(c, ref_text(r, i), "target")
			put_arg(c, says(r, "but", "except") ? !visible : true, "visible")
		}
		return
	}
	if says(r, "everything", "all") && len(r.refs) == 0 {
		c := add_call(f, "set_visibility")
		put_arg(c, "all", "target")
		put_arg(c, visible, "visible")
		return
	}
	if len(r.refs) > 1 {
		for _, i in r.refs {
			c := add_call(f, "set_visibility")
			put_arg(c, ref_text(r, i), "target")
			put_arg(c, visible, "visible")
		}
		return
	}
	c := add_call(f, "set_visibility")
	put_target(r, f, c, tools.BODIES + tools.Kinds{.Board, .Comp}, "target")
	put_arg(c, visible, "visible")
}
