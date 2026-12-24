package app

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:lang"
import "z:ui"

Inspect :: struct {
	node:     core.Node_Id,
	revision: u64,
	texts:    [core.Key]ui.Text,
	upper:    [core.Key]f64,
	focused:  core.Key,
	more:     bool,
}

inspect_free :: proc(p: ^Inspect) {
	for &t in p.texts {
		ui.text_free(&t)
	}
}

KEY_TITLES := #partial [core.Key]string {
	.At        = "Position",
	.Rot       = "Rotation",
	.Scale     = "Scale",
	.Mat       = "Material",
	.K         = "Blend",
	.R         = "Radius",
	.R1        = "Radius 1",
	.R2        = "Radius 2",
	.H         = "Height",
	.N         = "Count",
	.A         = "A",
	.B         = "B",
	.D         = "Diameter",
	.W         = "Width",
	.Thick     = "Thickness",
	.Cond      = "Condition",
	.Buy       = "Part to buy",
	.Tmax      = "Max temp",
	.Conduct   = "Conductivity",
	.Freq      = "Frequency",
}

key_title :: proc(k: core.Key) -> string {
	if KEY_TITLES[k] != "" {
		return KEY_TITLES[k]
	}
	return tool_title(core.KEY_WORDS[k])
}

node_title :: proc(a: ^App, id: core.Node_Id) -> string {
	d := &a.session.doc
	if !node_alive(a, id) {
		return ""
	}
	if name := core.str(d, d.nodes[id].name); name != "" {
		return name
	}
	return node_ref(id)
}

node_caption :: proc(a: ^App, id: core.Node_Id) -> string {
	d := &a.session.doc
	if name := core.str(d, d.nodes[id].name); name != "" {
		return name
	}
	return tool_title(core.KINDS[d.nodes[id].kind].word)
}

node_context :: proc(a: ^App, id: core.Node_Id) -> string {
	d := &a.session.doc
	kind := tool_title(core.KINDS[d.nodes[id].kind].word)
	if core.str(d, d.nodes[id].name) != "" {
		return kind
	}
	for at := d.nodes[id].parent; at != core.NONE_NODE && at != core.ROOT; at = d.nodes[at].parent {
		if name := core.str(d, d.nodes[at].name); name != "" {
			return strings.concatenate({"In ", name}, context.temp_allocator)
		}
	}
	return "In the model"
}

is_literal :: proc(d: ^core.Document, e: core.Expr_Id) -> bool {
	if e == core.NONE_EXPR || int(e) >= len(d.exprs) {
		return false
	}
	x := d.exprs[e]
	return x.op == .Num || (x.op == .Neg && is_literal(d, x.a))
}

literal_value :: proc(d: ^core.Document, e: core.Expr_Id) -> f64 {
	x := d.exprs[e]
	return -literal_value(d, x.a) if x.op == .Neg else x.num
}

literal_vector :: proc(d: ^core.Document, e: core.Expr_Id) -> (out: [3]f64, n: int, ok: bool) {
	if e == core.NONE_EXPR {
		return
	}
	if is_literal(d, e) {
		return {literal_value(d, e), 0, 0}, 1, true
	}
	if d.exprs[e].op != .Vec {
		return
	}
	for at := d.exprs[e].a; at != core.NONE_EXPR; at = d.exprs[at].next {
		if n == 3 || !is_literal(d, at) {
			return
		}
		out[n] = literal_value(d, at)
		n += 1
	}
	return out, n, n > 0
}

nice_above :: proc(v: f64) -> f64 {
	x := max(abs(v), 1)
	power := math.pow(10, math.floor(math.log10(x)))
	for step in ([4]f64{1, 2, 5, 10}) {
		if step * power >= x {
			return step * power
		}
	}
	return 10 * power
}

inspect_sync :: proc(a: ^App, id: core.Node_Id) {
	p := &a.inspect
	d := &a.session.doc
	fresh := p.node != id
	if !fresh && p.revision == d.revision {
		return
	}
	p.node = id
	p.revision = d.revision
	if fresh {
		p.focused = .None
	}
	for key in core.Key {
		e := core.get_prop(d, id, key)
		if fresh {
			p.upper[key] = nice_above(literal_value(d, e) * 2) if is_literal(d, e) else 20
		}
		if p.focused == key && !fresh {
			continue
		}
		if e == core.NONE_EXPR {
			ui.text_set(&p.texts[key], "")
			continue
		}
		ui.text_set(&p.texts[key], expr_text(d, e))
	}
}

expr_text :: proc(d: ^core.Document, e: core.Expr_Id) -> string {
	if d.exprs[e].op == .Str {
		return core.str(d, d.exprs[e].str)
	}
	return lang.print_expr(d, e, context.temp_allocator)
}

unit_of :: proc(t: core.Value_Type) -> string {
	#partial switch t {
	case .Length:
		return "mm"
	case .Angle:
		return "\u00b0"
	}
	return ""
}

geometric :: proc(k: core.Kind) -> bool {
	#partial switch core.KINDS[k].category {
	case .Solid, .Sketch, .Boolean, .Modifier, .Pattern, .Robot:
		return k != .Joint
	}
	return k == .Part || k == .Group || k == .Use || k == .Board
}

inspector :: proc(a: ^App, c: ^ui.Ctx, number: int) {
	id := selected(a)
	d := &a.session.doc
	if !node_alive(a, id) {
		return
	}
	inspect_sync(a, id)
	kind := d.nodes[id].kind
	locked := .Locked in d.nodes[id].flags
	if ui.column(c, {w = ui.FILL, gap = 6}, "inspector") {
		if !a.compact {
			if ui.row(c, {w = ui.FILL, align = .Center, gap = 2}, "head") {
				if ui.column(c, {w = ui.FILL}) {
					ui.heading(c, number, node_caption(a, id))
				}
				if ui.icon_button(c, "close", .Close, tip = "Close") {
					a.hide_inspect = true
				}
			}
		}
		if ui.row(c, {w = ui.FILL, gap = 2, align = .Center}, "actions") {
			hidden := .Hidden in d.nodes[id].flags
			ui.label(c, node_context(a, id), .Muted, w = ui.FILL)
			if ui.icon_button(c, "frame", .Target, tip = "Frame") {
				fly_node(a, id)
			}
			if ui.icon_button(c, "isolate", .Cube, on = len(a.isolate) > 0, tip = "Isolate") {
				toggle_isolate(a)
			}
			if ui.icon_button(c, "hide", .Eye_Off if hidden else .Eye, tip = "Show" if hidden else "Hide") {
				set_shown(a, id, hidden)
			}
			if ui.icon_button(c, "lock", .Lock if locked else .Unlock, on = locked, tip = "Unlock" if locked else "Lock") {
				request(a, "set_locked", {"target", node_ref(id)}, {"locked", !locked})
			}
			if ui.icon_button(c, "copy", .Copy, tip = "Duplicate") {
				request(a, "duplicate", {"target", node_ref(id)})
			}
			if ui.icon_button(c, "delete", .Trash, tip = "Delete") {
				request(a, "delete", {"target", node_ref(id)})
			}
		}
		if ui.column(c, {w = ui.FILL, gap = 6, flags = {.Disabled} if locked else {}}, "fields") {
			inspect_fields(a, c, id, kind)
		}
	}
}

inspect_fields :: proc(a: ^App, c: ^ui.Ctx, id: core.Node_Id, kind: core.Kind) {
	d := &a.session.doc
	info := core.KINDS[kind]
	if at := part_of_node(a, id); at >= 0 && a.session.scene.parts[at].node == id {
		part_facts(a, c, at)
	}
	rest := 0
	for f in info.fields {
		if f.req || core.get_prop(d, id, f.key) != core.NONE_EXPR {
			field_row(a, c, id, f)
		} else {
			rest += 1
		}
	}
	if geometric(kind) {
		for f in core.UNIVERSAL {
			present := core.get_prop(d, id, f.key) != core.NONE_EXPR
			basic := f.key == .At || f.key == .Rot || (f.key == .Mat && (kind == .Part || present))
			if present || basic {
				field_row(a, c, id, f)
			} else {
				rest += 1
			}
		}
	}
	if rest > 0 {
		if ui.button(c, "Fewer fields" if a.inspect.more else "More fields", .Ghost, .Chevron_Down if a.inspect.more else .Chevron_Right) {
			a.inspect.more = !a.inspect.more
		}
		if a.inspect.more {
			for f in info.fields {
				if !f.req && core.get_prop(d, id, f.key) == core.NONE_EXPR {
					field_row(a, c, id, f)
				}
			}
			if geometric(kind) {
				for f in core.UNIVERSAL {
					basic := f.key == .At || f.key == .Rot || (f.key == .Mat && kind == .Part)
					if !basic && core.get_prop(d, id, f.key) == core.NONE_EXPR {
						field_row(a, c, id, f)
					}
				}
			}
		}
	}
}

part_facts :: proc(a: ^App, c: ^ui.Ctx, at: int) {
	p := &a.session.scene.parts[at]
	if core.aabb_empty(p.tape.bounds) {
		return
	}
	size := p.tape.bounds.max - p.tape.bounds.min
	if ui.property(c, "Size") {
		ui.label(c, fmt.tprintf("%s \u00d7 %s \u00d7 %s mm", length_text(size.x), length_text(size.y), length_text(size.z)), .Body, tabular = true)
	}
	if mesh_thin(&a.meshes, part_mesh_id(p, a.meshes.net)) {
		ui.label(c, "Walls thinner than the preview can show", .Small, w = ui.FILL)
	}
	if p.bought != "" {
		if ui.property(c, "Buy") {
			ui.label(c, p.bought, .Body, w = ui.FILL)
		}
	}
}

field_row :: proc(a: ^App, c: ^ui.Ctx, id: core.Node_Id, f: core.Field) {
	d := &a.session.doc
	p := &a.inspect
	e := core.get_prop(d, id, f.key)
	word := core.KEY_WORDS[f.key]
	title := key_title(f.key)
	if kind := d.nodes[id].kind; f.key == .R && (kind == .Box || kind == .Rect || kind == .Board || kind == .Polygon) {
		title = "Corner radius"
	}
	ref := node_ref(id)
	if f.key == .Mat {
		material_row(a, c, id)
		return
	}
	#partial switch f.type {
	case .Number, .Length, .Angle, .Count, .Any:
		if f.type == .Any && !is_literal(d, e) {
			break
		}
		if e != core.NONE_EXPR && !is_literal(d, e) {
			break
		}
		v := literal_value(d, e) if e != core.NONE_EXPR else f.default
		unit := unit_of(f.type)
		lo, hi := f.min, f.max
		if f.type == .Any || f.key == .Value || (f.type == .Number && hi <= lo) || (f.type == .Length && lo < 0) {
			if ui.property(c, title) {
				live_edit(a, c, ui.number(c, "n", &v, 1 if f.type == .Any else 0.1, unit = unit), "set_field", {"target", ref}, {"field", word}, {"value", v})
			}
			return
		}
		if f.type == .Angle && hi <= lo {
			lo, hi = -180, 180
		}
		if hi <= lo || (hi > p.upper[f.key] && f.type != .Angle) {
			hi = max(p.upper[f.key], lo + 1)
		}
		step := 1.0 if f.type == .Count || f.type == .Angle else (0.1 if hi <= 200 else 0.5)
		if hi <= 2 && f.type != .Count {
			step = 0.01
		}
		hi = max(hi, v)
		lo = min(lo, v)
		live_edit(a, c, ui.slider(c, title, &v, lo, hi, step, unit), "set_field", {"target", ref}, {"field", word}, {"value", v})
		return
	case .Vec3, .Vec2:
		v, n, ok := literal_vector(d, e)
		if e != core.NONE_EXPR && !ok {
			break
		}
		if f.key == .Rot && n == 1 {
			v = {0, 0, v[0]}
		}
		if ui.column(c, {w = ui.FILL, gap = 2}, title) {
			ui.label(c, title, .Muted)
			step := 1.0 if f.key == .Rot else (0.1 if f.key != .Axis else 1)
			unit := "" if f.key == .Axis || f.key == .N else ("\u00b0" if f.key == .Rot else "")
			if f.type == .Vec2 {
				changed, done := false, false
				if ui.row(c, {w = ui.FILL, gap = 4}) {
					changed = ui.number(c, "X", &v[0], step)
					done = ui.committed(c)
					changed = ui.number(c, "Y", &v[1], step) || changed
					done = done || ui.committed(c)
				}
				if changed {
					request_live(a, "set_field", {"target", ref}, {"field", word}, {"value", v[:2]})
				}
				a.gesture_touched = a.gesture_touched || done
			} else {
				live_edit(a, c, ui.vec3(c, "v", &v, step, unit = unit), "set_field", {"target", ref}, {"field", word}, {"value", v[:]})
			}
		}
		return
	case .Enum:
		names := strings.fields(f.options, context.temp_allocator)
		if len(names) == 0 {
			break
		}
		now := ui.text_string(&p.texts[f.key])
		at := -1
		for x, i in names {
			if x == now {
				at = i
			}
		}
		if ui.property(c, title) {
			if ui.dropdown(c, "pick", &at, names) && at >= 0 {
				request(a, "set_field", {"target", ref}, {"field", word}, {"value", names[at]})
			}
		}
		return
	case .Bool:
		on := ui.text_string(&p.texts[f.key]) == "true"
		if ui.toggle(c, title, &on) {
			request(a, "set_field", {"target", ref}, {"field", word}, {"value", on})
		}
		return
	}
	if ui.property(c, title) {
		r := ui.text_field(c, "text", &p.texts[f.key], f.doc)
		if r.focused {
			p.focused = f.key
		} else if p.focused == f.key {
			p.focused = .None
			p.revision = 0
		}
		if r.submitted || ui.committed(c) {
			text := strings.trim_space(ui.text_string(&p.texts[f.key]))
			before := expr_text(d, e) if e != core.NONE_EXPR else ""
			if text != "" && text != before {
				p.focused = .None
				request(a, "set_field", {"target", ref}, {"field", word}, {"value", text})
			}
		}
	}
}

screen_color :: proc(v: core.Vec3) -> core.Color {
	out := core.Color{0, 0, 0, 1}
	for i in 0 ..< 3 {
		x := clamp(v[i], 0, 1)
		out[i] = 12.92 * x if x <= 0.0031308 else 1.055 * math.pow(x, 1.0 / 2.4) - 0.055
	}
	return out
}

material_row :: proc(a: ^App, c: ^ui.Ctx, id: core.Node_Id) {
	scene := a.session.scene
	if scene == nil {
		return
	}
	now := ui.text_string(&a.inspect.texts[.Mat])
	if ui.column(c, {w = ui.FILL, gap = 6}, "material") {
		if ui.row(c, {w = ui.FILL, gap = 6}) {
			ui.label(c, "Material", .Muted, w = ui.FILL)
			ui.label(c, material_title(now if now != "" else "default"), .Body)
		}
		if ui.row(c, {w = ui.FILL, gap = 5, line_gap = 5, wrap = true}, "swatches") {
			for m, i in scene.materials {
				if m.name == "" || (i >= len(core.MATERIALS) && strings.contains(m.name, "#")) {
					continue
				}
				if ui.scope(c, i) {
					name := strings.concatenate({material_title(m.name), "##", m.name}, context.temp_allocator)
					if ui.swatch(c, name, screen_color(m.color), m.name == now, m.metal, m.rough) {
						request(a, "set_material", {"target", node_ref(id)}, {"material", m.name})
					}
				}
			}
		}
	}
}

material_title :: proc(name: string) -> string {
	switch name {
	case "pla_black":
		return "PLA black"
	case "pla_white":
		return "PLA white"
	case "petg", "abs", "pc", "tpu":
		return strings.to_upper(name, context.temp_allocator)
	case "alu_6061":
		return "Aluminium 6061"
	case "alu_black":
		return "Aluminium black"
	case "fr4":
		return "FR4"
	}
	return tool_title(name)
}

drives_joint :: proc(a: ^App, name: string) -> bool {
	for j in a.session.scene.joints {
		if j.type != .Fixed && joint_param(a, j.node) == name {
			return true
		}
	}
	return false
}

numeric_params :: proc(a: ^App) -> (n: int) {
	if a.session.scene != nil {
		for p in a.session.scene.params {
			if p.is_number && !drives_joint(a, p.name) {
				n += 1
			}
		}
	}
	return
}

repeated_joint :: proc(a: ^App, at: int) -> bool {
	for i in 0 ..< at {
		if a.session.scene.joints[i].node == a.session.scene.joints[at].node {
			return true
		}
	}
	return false
}

moving_joints :: proc(a: ^App) -> (n: int) {
	if a.session.scene != nil {
		for j, i in a.session.scene.joints {
			if j.type != .Fixed && !repeated_joint(a, i) {
				n += 1
			}
		}
	}
	return
}

param_rows :: proc(a: ^App, c: ^ui.Ctx) {
	if ui.scope(c, "params") {
		for p in a.session.scene.params {
			if !p.is_number || drives_joint(a, p.name) {
				continue
			}
			title := tool_title(p.label if p.label != "" else p.name)
			key := strings.concatenate({title, "##", p.name}, context.temp_allocator)
			v := p.value
			changed: bool
			if p.max > p.min {
				changed = ui.slider(c, key, &v, p.min, p.max, p.step)
				live_edit(a, c, changed, "set_param", {"name", p.name}, {"value", v})
			} else if ui.property(c, key) {
				changed = ui.number(c, "n", &v, p.step if p.step > 0 else 0.1)
				live_edit(a, c, changed, "set_param", {"name", p.name}, {"value", v})
			}
		}
	}
}

joint_param :: proc(a: ^App, id: core.Node_Id) -> string {
	d := &a.session.doc
	e := core.get_prop(d, id, .Value)
	if e == core.NONE_EXPR || d.exprs[e].op != .Ident {
		return ""
	}
	name := core.str(d, d.exprs[e].str)
	for p in a.session.scene.params {
		if p.name == name {
			return name
		}
	}
	return ""
}

joint_formula :: proc(a: ^App, id: core.Node_Id) -> bool {
	d := &a.session.doc
	e := core.get_prop(d, id, .Value)
	return e != core.NONE_EXPR && !is_literal(d, e)
}

joint_rows :: proc(a: ^App, c: ^ui.Ctx) {
	if ui.scope(c, "joints") {
		for j, i in a.session.scene.joints {
			if j.type == .Fixed || repeated_joint(a, i) {
				continue
			}
			turn := j.type != .Prismatic
			unit := f32(math.DEG_PER_RAD) if turn else 1
			lo, hi := j.min * unit, j.max * unit
			if hi <= lo {
				reach := f32(180) if turn else 50
				lo, hi = -reach, reach
			}
			now := a.joint_drag.value if a.joint_drag.on && a.joint_drag.node == j.node else j.value
			v := clamp(math.round(now * unit * 10) / 10, lo, hi)
			title := strings.concatenate({tool_title(j.name), "##", j.name}, context.temp_allocator)
			driver := joint_param(a, j.node)
			fixed := driver == "" && joint_formula(a, j.node)
			changed := ui.slider(c, title, &v, lo, hi, 0.5 if turn else 0.1, "\u00b0" if turn else "mm", disabled = fixed)
			if driver != "" {
				live_edit(a, c, changed, "set_param", {"name", driver}, {"value", f64(v)})
				continue
			}
			if changed {
				a.joint_drag = {true, j.node, v / unit}
			}
			if ui.committed(c) && a.joint_drag.on && a.joint_drag.node == j.node {
				request(a, "pose_joint", {"joint", node_ref(j.node)}, {"value", f64(a.joint_drag.value * unit)})
				a.joint_drag.on = false
			}
		}
	}
}
