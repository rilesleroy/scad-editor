package tools

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:lang"

MATERIAL_WORDS := []struct {
	word: string,
	to:   string,
} {
	{"aluminium", "alu_6061"},
	{"aluminum", "alu_6061"},
	{"alu", "alu_6061"},
	{"al", "alu_6061"},
	{"6061", "alu_6061"},
	{"blackaluminium", "alu_black"},
	{"blackaluminum", "alu_black"},
	{"anodized", "alu_black"},
	{"anodised", "alu_black"},
	{"pla", "pla_black"},
	{"plastic", "pla_black"},
	{"blackpla", "pla_black"},
	{"whitepla", "pla_white"},
	{"blackplastic", "pla_black"},
	{"whiteplastic", "pla_white"},
	{"stainlesssteel", "stainless"},
	{"inox", "stainless"},
	{"metal", "steel"},
	{"iron", "steel"},
	{"ti", "titanium"},
	{"carbonfiber", "carbon"},
	{"carbonfibre", "carbon"},
	{"cf", "carbon"},
	{"cfrp", "carbon"},
	{"polycarbonate", "pc"},
	{"pa", "nylon"},
	{"pa12", "nylon"},
	{"polyamide", "nylon"},
	{"flexible", "tpu"},
	{"silicone", "rubber"},
	{"fiberglass", "fr4"},
	{"fibreglass", "fr4"},
	{"plywood", "wood"},
	{"oak", "wood"},
	{"acrylic", "glass"},
	{"solder", "tin"},
}

material_names :: proc(s: ^core.Session) -> []string {
	out := make([dynamic]string, 0, 48, context.temp_allocator)
	for id in nodes_of(&s.doc, core.ROOT, {.Material}) {
		append(&out, name_of(&s.doc, id))
	}
	outer: for m in core.MATERIALS {
		for o in out {
			if o == m.name {
				continue outer
			}
		}
		append(&out, m.name)
	}
	return out[:]
}

material_named :: proc(s: ^core.Session, text: string) -> (string, string) {
	names := material_names(s)
	key := fold(text)
	for n in names {
		if n == text {
			return n, ""
		}
	}
	for n in names {
		if fold(n) == key {
			return n, ""
		}
	}
	for w in MATERIAL_WORDS {
		if w.word == key {
			return w.to, ""
		}
	}
	near := closest(text, names)
	if near != "" {
		return "", fmt.tprintf("There is no material called %s. Did you mean %s?", text, near)
	}
	return "", fmt.tprintf("There is no material called %s. Use one of %s.", text, list_text(names, 40, "or"))
}

DIRECTIONS := [3][2]string{{"right", "left"}, {"back", "forward"}, {"up", "down"}}

shift_words :: proc(v: [3]f64) -> string {
	parts := make([dynamic]string, 0, 3, context.temp_allocator)
	for x, i in v {
		if x != 0 {
			append(&parts, fmt.tprintf("%s mm %s", number_text(abs(x)), DIRECTIONS[i][0 if x > 0 else 1]))
		}
	}
	if len(parts) == 0 {
		return "nowhere"
	}
	return list_text(parts[:])
}

add_component :: proc(d: ^core.Document, e: core.Expr_Id, v: f64) -> core.Expr_Id {
	if v == 0 {
		return e
	}
	x := d.exprs[e]
	if x.op == .Num {
		return core.num(d, tidy(x.num + v))
	}
	if n, ok := lang.eval_number(d, e); ok && x.op == .Neg {
		return core.num(d, tidy(n + v))
	}
	left := clone_expr(d, e)
	right := core.num(d, abs(v))
	return core.add_expr(d, {op = .Add if v > 0 else .Sub, a = left, b = right})
}

shift_node :: proc(d: ^core.Document, id: core.Node_Id, by: [3]f64) -> string {
	e := core.get_prop(d, id, .At)
	flat := kind_of(d, id) in (ELECTRONICS + SKETCHES)
	if e == core.NONE_EXPR {
		set_position(d, id, by)
		return ""
	}
	if d.exprs[e].op != .Vec {
		v, ok := prop_vec(d, id, .At)
		if !ok {
			return fmt.tprintf("The position of %s is a formula I cannot shift. Use to instead of by.", display_name(d, id))
		}
		set_position(d, id, v + by)
		return ""
	}
	items := make([dynamic]core.Expr_Id, 0, 3, context.temp_allocator)
	for x := d.exprs[e].a; x != core.NONE_EXPR; x = d.exprs[x].next {
		append(&items, x)
	}
	for len(items) < 3 && !flat {
		append(&items, core.num(d, 0))
	}
	fresh := make([]core.Expr_Id, len(items), context.temp_allocator)
	for x, i in items {
		copied := clone_expr(d, x)
		fresh[i] = add_component(d, copied, by[i] if i < 3 else 0)
		if fresh[i] == copied {
			d.exprs[copied].next = core.NONE_EXPR
		}
	}
	core.set_prop(d, id, .At, vec_items(d, fresh))
	return ""
}

MOVABLE :: BODIES + Kinds{.Board, .Comp, .Via, .Hole, .Joint}

run_move :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", MOVABLE)
	if c.err != "" {
		return fail(c.err)
	}
	given := 0
	for name in ([]string{"by", "to", "onto"}) {
		given += 1 if has(&c, name) else 0
	}
	if given != 1 {
		return fail("Give exactly one of by (a shift), to (a position) or onto (something to rest it on).")
	}
	label := display_name(d, target)
	flat := kind_of(d, target) in (ELECTRONICS + SKETCHES)
	message: string
	if has(&c, "by") {
		by := arg_vec(&c, "by")
		if flat && by.z != 0 {
			return failf("%s is flat on its plane, so it can only move along x and y.", capital(label))
		}
		if c.err == "" {
			complain(&c, shift_node(d, target, by))
		}
		message = fmt.tprintf("Moved %s %s.", label, shift_words(by))
	} else if has(&c, "to") {
		core.unset_prop(d, target, .At)
		if v, _ := core.arg_get(args, "to"); true {
			e := value_expr(&c, "to", .Vec3, v)
			if c.err == "" {
				core.set_prop(d, target, .At, e)
				if flat && arg_vec_len(&c, "to") == 3 {
					p := arg_vec(&c, "to")
					set_position(d, target, p)
				}
			}
			message = fmt.tprintf("Moved %s to %s.", label, value_phrase(v))
		}
	} else {
		base, err := resolve_ref(s, arg_text(&c, "onto"), BODIES + {.Board})
		if err != "" {
			return fail(err)
		}
		if base == target || d.nodes[base].parent != d.nodes[target].parent {
			return failf("%s and %s are not side by side, so I cannot rest one on the other.", capital(label), display_name(d, base))
		}
		low, a := node_bounds(s, target)
		high, b := node_bounds(s, base)
		if !a || !b {
			return failf("I could not measure %s and %s.", label, display_name(d, base))
		}
		lift := math.round((f64(high.max.z) - f64(low.min.z)) * 1000) / 1000
		complain(&c, shift_node(d, target, {0, 0, lift}))
		message = fmt.tprintf("Rested %s on %s.", label, display_name(d, base))
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, target)
	return node_result(s, message, target)
}

run_rotate :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES + {.Board, .Comp})
	if c.err != "" {
		return fail(c.err)
	}
	if has(&c, "angle") == has(&c, "rot") {
		return fail("Give either angle (a turn about axis) or rot (the final rotation).")
	}
	label := display_name(d, target)
	flat := kind_of(d, target) in (ELECTRONICS + SKETCHES)
	if has(&c, "rot") {
		rot := arg_vec(&c, "rot")
		if flat && (rot.x != 0 || rot.y != 0) {
			return failf("%s can only turn about z.", capital(label))
		}
		put(&c, target, .Rot, "rot")
		if c.err != "" {
			return fail(c.err)
		}
		set_rotation(d, target, rot)
		choose_only(s, target)
		return node_result(s, fmt.tprintf("Set the rotation of %s to %s degrees.", label, point_text(rot[:])), target)
	}
	angle := arg_num(&c, "angle")
	axis := arg_text(&c, "axis", "z")
	if flat && axis != "z" {
		return failf("%s can only turn about z.", capital(label))
	}
	now, ok := prop_vec(d, target, .Rot)
	if !ok {
		return failf("The rotation of %s is a formula I cannot turn. Use rot instead.", label)
	}
	turn := [3]f64{}
	turn[0 if axis == "x" else (1 if axis == "y" else 2)] = angle
	next := now
	if axis == "z" {
		next.z = wrap_degrees(now.z + angle)
	} else if axis == "x" && now.y == 0 && now.z == 0 {
		next.x = wrap_degrees(now.x + angle)
	} else {
		next = rotation_angles(rotation_matrix(turn) * rotation_matrix(now))
		for &v in next {
			v = math.round(v * 1e4) / 1e4
		}
	}
	set_rotation(d, target, next)
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, target)
	return node_result(s, fmt.tprintf("Turned %s %s degrees about %s.", label, number_text(angle), axis), target)
}

wrap_degrees :: proc(a: f64) -> f64 {
	r := math.mod(a, 360)
	if r > 180 {
		r -= 360
	}
	if r <= -180 {
		r += 360
	}
	return r
}

run_scale :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES)
	factor := arg_num(&c, "factor", 1)
	if c.err != "" {
		return fail(c.err)
	}
	now, ok := prop_num(d, target, .Scale)
	if !ok {
		return failf("The scale of %s is a formula. Set it with set_field.", display_name(d, target))
	}
	next := tidy(now * factor)
	f, _ := core.field_of(.Box, .Scale)
	if next < f.min || next > f.max {
		return failf("That would make the scale %s, but it must stay between %s and %s.", number_text(next), number_text(f.min), number_text(f.max))
	}
	if next == 1 {
		core.unset_prop(d, target, .Scale)
	} else {
		core.set_prop(d, target, .Scale, core.num(d, next))
	}
	d.revision += 1
	choose_only(s, target)
	return node_result(s, fmt.tprintf("Scaled %s by %s.", display_name(d, target), number_text(factor)), target)
}

run_set_material :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES + {.Board})
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(d, target)
	if kind_of(d, target) == .Board {
		word := arg_text(&c, "material")
		if !strings.has_prefix(lower(word), "mask") {
			for m in core.MATERIALS {
				if m.name == strings.concatenate({"mask_", fold(word)}, context.temp_allocator) {
					word = m.name
				}
			}
		}
		m, err := material_named(s, word)
		if err != "" {
			return fail(err)
		}
		core.set_prop(d, target, .Mask, name_expr(d, m))
		choose_only(s, target)
		return node_result(s, fmt.tprintf("Set the solder mask of %s to %s.", label, m), target)
	}
	put_material(&c, target)
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, target)
	return node_result(s, fmt.tprintf("Made %s from %s.", label, prop_word(d, target, .Mat)), target)
}

run_set_color :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES + {.Material})
	if c.err != "" {
		return fail(c.err)
	}
	painted := paint_node(d, target)
	put(&c, painted, .Color, "color")
	if c.err != "" {
		return fail(c.err)
	}
	focus := target if kind_of(d, painted) == .Material else painted
	choose_only(s, focus)
	return node_result(s, fmt.tprintf("Changed the colour of %s.", display_name(d, focus)), focus)
}

paint_node :: proc(d: ^core.Document, target: core.Node_Id) -> core.Node_Id {
	if kind_of(d, target) == .Part || kind_of(d, target) == .Material {
		return target
	}
	parent := d.nodes[target].parent
	if kind_of(d, parent) == .Part && len(geometry_children(d, parent)) == 1 {
		return parent
	}
	base := ""
	for up := target; up != core.NONE_NODE && up != core.ROOT && base == ""; up = d.nodes[up].parent {
		base = prop_word(d, up, .Mat)
	}
	own := prop_word(d, target, .Mat)
	for m in nodes_of(d, core.ROOT, {.Material}) {
		if own == "" || name_of(d, m) != own {
			continue
		}
		users := 0
		for n := next_node(d, core.ROOT, core.ROOT); n != core.NONE_NODE; n = next_node(d, n, core.ROOT) {
			users += int(n != m && node_mentions(d, n, d.nodes[m].name, {.Mat, .Kind, .Mask}))
		}
		if users == 1 {
			return m
		}
	}
	name := unique_name(d, fmt.tprintf("%s_colour", core.KINDS[kind_of(d, target)].word))
	paint := core.add_node(d, core.ROOT, .Material, name)
	if base != "" {
		core.set_prop(d, paint, .Kind, name_expr(d, base))
	}
	core.set_prop(d, target, .Mat, core.ident(d, name))
	return paint
}

rename_in_expr :: proc(d: ^core.Document, e: core.Expr_Id, from, to: core.Str_Id, quoted: bool) -> (n: int) {
	if e == core.NONE_EXPR {
		return
	}
	op := d.exprs[e].op
	if (op == .Ident || op == .Pin || (op == .Str && quoted)) && d.exprs[e].str == from {
		d.exprs[e].str = to
		n += 1
	}
	if op != .Pin {
		for c := d.exprs[e].a; c != core.NONE_EXPR; c = d.exprs[c].next {
			n += rename_in_expr(d, c, from, to, quoted)
		}
	}
	n += rename_in_expr(d, d.exprs[e].b, from, to, quoted)
	n += rename_in_expr(d, d.exprs[e].c, from, to, quoted)
	return
}

rename_everywhere :: proc(d: ^core.Document, id: core.Node_Id, name: string) -> (uses: int) {
	from := d.nodes[id].name
	kind := kind_of(d, id)
	to := core.intern(d, name)
	d.nodes[id].name = to
	d.revision += 1
	if from == core.NONE_STR {
		return
	}
	scope := core.ROOT
	if kind == .Comp || kind == .Net || kind == .For {
		scope = enclosing(d, d.nodes[id].parent, {.Board, .For, .Def})
		if scope == core.NONE_NODE {
			scope = core.ROOT
		}
	}
	for n := next_node(d, core.ROOT, core.ROOT); n != core.NONE_NODE; n = next_node(d, n, core.ROOT) {
		k := kind_of(d, n)
		if kind == .Def && k == .Use && d.nodes[n].name == from {
			d.nodes[n].name = to
			uses += 1
		}
		if scope != core.ROOT && !is_inside(d, n, scope) && k != .Check {
			continue
		}
		for p := d.nodes[n].first_prop; p != core.NONE_PROP; p = d.props[p].next {
			f, _ := core.field_of(k, d.props[p].key)
			uses += rename_in_expr(d, d.props[p].expr, from, to, f.type == .Name)
		}
	}
	return
}

run_rename :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", EVERYTHING)
	if c.err != "" {
		return fail(c.err)
	}
	before := display_name(d, target)
	wanted := to_identifier(arg_text(&c, "name"))
	if wanted != "" && wanted == name_of(d, target) {
		return answer(fmt.tprintf("%s already has that name.", capital(before)), "", target)
	}
	name, err := fresh_name(d, arg_text(&c, "name"), kind_noun(kind_of(d, target)))
	if err != "" && core.find_named(d, wanted) != target {
		return fail(err)
	}
	if name == "" {
		name = wanted
	}
	focus := target
	uses := 0
	if core.KINDS[kind_of(d, target)].named && kind_of(d, target) != .Use {
		uses = rename_everywhere(d, target, name)
	} else if kind_of(d, target) in PLACED {
		focus = wrap_node(d, target, .Group, name)
	} else {
		return failf("%s cannot have a name.", capital(article(kind_noun(kind_of(d, target)))))
	}
	choose_only(s, focus)
	tail := fmt.tprintf(" and updated %s", plural(uses, "reference")) if uses > 0 else ""
	return node_result(s, fmt.tprintf("Renamed %s to %s%s.", before, name, tail), focus)
}

run_duplicate :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES + {.Board, .Comp, .Hole, .Via, .Material, .Probe, .Source})
	if c.err != "" {
		return fail(c.err)
	}
	kind := kind_of(d, target)
	label := display_name(d, target)
	if has(&c, "by") && has(&c, "at") {
		return fail("Give either by or at, not both.")
	}
	movable := kind in MOVABLE
	by := arg_vec(&c, "by")
	if movable && !has(&c, "by") && !has(&c, "at") {
		width := 10.0
		if kind in (BODIES + Kinds{.Board}) {
			if b, ok := node_bounds(s, target); ok {
				width = math.ceil(f64(b.max.x - b.min.x)) + 5
			}
		} else if kind == .Comp {
			ensure_scene(s)
			for &b in s.scene.boards {
				for &x in b.comps {
					if x.node == target {
						width = math.ceil(f64(x.court[1].x-x.court[0].x)) + 1
					}
				}
			}
		} else {
			width = 5
		}
		by = {width, 0, 0}
	}
	name := ""
	if core.KINDS[kind].named && (name_of(d, target) != "" || has(&c, "name")) && kind != .Use {
		if has(&c, "name") {
			fresh, err := fresh_name(d, arg_text(&c, "name"), kind_noun(kind))
			if err != "" {
				return fail(err)
			}
			name = fresh
		} else {
			name = unique_name(d, name_of(d, target))
		}
	}
	copied := clone_node(d, target, d.nodes[target].parent, d.nodes[target].next)
	if name != "" {
		d.nodes[copied].name = core.intern(d, name)
	}
	for n in nodes_of(d, copied, {.Part, .Comp, .Group, .Union, .Subtract, .Intersect, .Shell, .Offset, .Mirror, .Grid, .Polar, .Net, .Hole, .Source, .Probe}) {
		old := name_of(d, n)
		if old == "" {
			continue
		}
		fresh := unique_name(d, old)
		from := d.nodes[n].name
		to := core.intern(d, fresh)
		d.nodes[n].name = to
		for x in nodes_of(d, copied, EVERYTHING) {
			for p := d.nodes[x].first_prop; p != core.NONE_PROP; p = d.props[p].next {
				f, _ := core.field_of(kind_of(d, x), d.props[p].key)
				rename_in_expr(d, d.props[p].expr, from, to, f.type == .Name)
			}
		}
	}
	if has(&c, "at") {
		put(&c, copied, .At, "at")
	} else if movable {
		complain(&c, shift_node(d, copied, by))
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, copied)
	return node_result(s, fmt.tprintf("Copied %s%s.", label, fmt.tprintf(" as %s", name) if name != "" else ""), copied)
}

mentions :: proc(d: ^core.Document, e: core.Expr_Id, name: core.Str_Id) -> bool {
	if e == core.NONE_EXPR {
		return false
	}
	x := d.exprs[e]
	if (x.op == .Ident || x.op == .Str || x.op == .Pin) && x.str == name {
		return true
	}
	if x.op != .Pin {
		for c := x.a; c != core.NONE_EXPR; c = d.exprs[c].next {
			if mentions(d, c, name) {
				return true
			}
		}
	}
	return mentions(d, x.b, name) || mentions(d, x.c, name)
}

node_mentions :: proc(d: ^core.Document, id: core.Node_Id, name: core.Str_Id, keys: []core.Key) -> bool {
	for p := d.nodes[id].first_prop; p != core.NONE_PROP; p = d.props[p].next {
		for k in keys {
			if d.props[p].key == k && mentions(d, d.props[p].expr, name) {
				return true
			}
		}
	}
	return false
}

drop_pins :: proc(d: ^core.Document, net: core.Node_Id, comp: core.Str_Id) -> (left: int, dropped: int) {
	e := core.get_prop(d, net, .Pins)
	if e == core.NONE_EXPR || d.exprs[e].op != .Vec {
		return 1, 0
	}
	keep := make([dynamic]core.Expr_Id, 0, 8, context.temp_allocator)
	for x := d.exprs[e].a; x != core.NONE_EXPR; x = d.exprs[x].next {
		if d.exprs[x].op == .Pin && d.exprs[x].str == comp {
			dropped += 1
		} else {
			append(&keep, x)
		}
	}
	if dropped > 0 && len(keep) > 0 {
		d.exprs[keep[len(keep) - 1]].next = core.NONE_EXPR
		core.set_prop(d, net, .Pins, vec_items(d, keep[:]))
	}
	return len(keep), dropped
}

delete_node :: proc(d: ^core.Document, target: core.Node_Id) -> []string {
	also := make([dynamic]string, 0, 4, context.temp_allocator)
	kind := kind_of(d, target)
	name := d.nodes[target].name
	parent := d.nodes[target].parent
	core.remove_node(d, target)
	if name != core.NONE_STR {
		doomed := make([dynamic]core.Node_Id, 0, 4, context.temp_allocator)
		#partial switch kind {
		case .Part, .Board:
			for j in nodes_of(d, core.ROOT, {.Joint, .Check}) {
				if node_mentions(d, j, name, {.A, .B, .Cond}) {
					append(&doomed, j)
				}
			}
		case .Comp:
			for net in nodes_of(d, parent, {.Net}) {
				left, dropped := drop_pins(d, net, name)
				if dropped > 0 && left == 0 {
					append(&doomed, net)
				}
			}
		case .Net:
			for n in nodes_of(d, parent, {.Trace, .Via, .Zone, .Probe, .Source}) {
				if node_mentions(d, n, name, {.Net, .A, .B}) {
					append(&doomed, n)
				}
			}
			for n in nodes_of(d, core.ROOT, {.Check}) {
				if node_mentions(d, n, name, {.Cond}) {
					append(&doomed, n)
				}
			}
		}
		for x in doomed {
			if !alive(d, x) {
				continue
			}
			append(&also, display_name(d, x) if name_of(d, x) != "" else kind_noun(kind_of(d, x)))
			for deeper in delete_node(d, x) {
				append(&also, deeper)
			}
		}
	}
	return also[:]
}

run_delete :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	targets := make([dynamic]core.Node_Id, 0, 4, context.temp_allocator)
	if has(&c, "target") && !is_pronoun(arg_text(&c, "target")) {
		append(&targets, arg_node(&c, "target", EVERYTHING))
	} else {
		append(&targets, ..current_nodes(s, EVERYTHING))
		if len(targets) == 0 {
			return fail("Nothing is selected. Name what to delete.")
		}
	}
	if c.err != "" {
		return fail(c.err)
	}
	labels := make([dynamic]string, 0, 4, context.temp_allocator)
	also := make([dynamic]string, 0, 4, context.temp_allocator)
	for id in targets {
		if !alive(d, id) {
			continue
		}
		append(&labels, display_name(d, id))
		top := id
		for {
			p := d.nodes[top].parent
			if p == core.ROOT || p == core.NONE_NODE {
				break
			}
			k := kind_of(d, p)
			only := d.nodes[p].first_child == top && d.nodes[p].last_child == top
			base := k == .Subtract && d.nodes[p].first_child == top
			if base || (only && k in (Kinds{.Union, .Subtract, .Intersect, .Shell, .Offset, .Mirror, .Grid, .Polar, .Extrude, .Revolve, .Group, .For, .If}) && name_of(d, p) == "") {
				top = p
				continue
			}
			break
		}
		for a in delete_node(d, top) {
			append(&also, a)
		}
	}
	clear(&s.selection)
	state_of(s).last = core.NONE_NODE
	tail := fmt.tprintf(" along with %s", list_text(also[:], 6)) if len(also) > 0 else ""
	return done(fmt.tprintf("Deleted %s%s.", list_text(labels[:], 6), tail))
}

run_set_visibility :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	visible := arg_bool(&c, "visible", true)
	if fold(arg_text(&c, "target")) == "all" || fold(arg_text(&c, "target")) == "everything" {
		for n in nodes_of(d, core.ROOT, BODIES + {.Board, .Comp}) {
			if visible {
				d.nodes[n].flags -= {.Hidden}
			} else if d.nodes[n].parent == core.ROOT {
				d.nodes[n].flags += {.Hidden}
			}
		}
		return done("Showed everything." if visible else "Hid everything.")
	}
	target := arg_node(&c, "target", BODIES + {.Board, .Comp})
	if c.err != "" {
		return fail(c.err)
	}
	if visible {
		d.nodes[target].flags -= {.Hidden}
	} else {
		d.nodes[target].flags += {.Hidden}
	}
	return done(fmt.tprintf("%s %s.", "Showed" if visible else "Hid", display_name(d, target)), target)
}

run_select :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	text := arg_text(&c, "target", "none")
	if fold(text) == "none" || fold(text) == "nothing" {
		clear(&s.selection)
		state_of(s).last = core.NONE_NODE
		return answer("Cleared the selection.")
	}
	picked := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	if fold(text) == "all" || fold(text) == "everything" {
		for n := c.d.nodes[core.ROOT].first_child; n != core.NONE_NODE; n = c.d.nodes[n].next {
			if kind_of(c.d, n) in (BODIES + Kinds{.Board}) {
				append(&picked, n)
			}
		}
		if len(picked) == 0 {
			return fail("The model is empty, so there is nothing to select.")
		}
	} else {
		id, err := resolve_ref(s, text, EVERYTHING)
		if err == "" {
			append(&picked, id)
		} else {
			parts := strings.split_multi(text, {",", " and ", ";"}, context.temp_allocator)
			if len(parts) < 2 {
				return fail(err)
			}
			for p in parts {
				if strings.trim_space(p) == "" {
					continue
				}
				one, e := resolve_ref(s, p, EVERYTHING)
				if e != "" {
					return fail(e)
				}
				append(&picked, one)
			}
		}
	}
	choose_only(s, ..picked[:])
	names := make([]string, len(picked), context.temp_allocator)
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "selected")
	for id, i in picked {
		names[i] = display_name(c.d, id)
		node_json(&j, c.d, id)
	}
	json_close(&j, ']')
	json_close(&j, '}')
	return answer(fmt.tprintf("Selected %s.", list_text(names)), json_text(&j), picked[0])
}

FIELD_NICKNAMES := []struct {
	word: string,
	key:  core.Key,
} {
	{"material", .Mat},
	{"position", .At},
	{"rotation", .Rot},
	{"radius", .R},
	{"height", .H},
	{"width", .W},
	{"thickness", .Thick},
	{"diameter", .D},
	{"footprint", .Kind},
	{"spacing", .Step},
	{"copies", .N},
	{"count", .N},
	{"blend", .K},
	{"parent", .A},
	{"child", .B},
	{"condition", .Cond},
	{"colour", .Color},
	{"text", .Note},
}

run_set_field :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", EVERYTHING)
	if c.err != "" {
		return fail(c.err)
	}
	kind := kind_of(d, target)
	word := lower(arg_text(&c, "field"))
	key := core.key_from_word(word)
	if _, direct := core.field_of(kind, key); !direct {
		for n in FIELD_NICKNAMES {
			if _, fits := core.field_of(kind, n.key); fits && n.word == word {
				key = n.key
			}
		}
	}
	f, known := core.field_of(kind, key)
	label := display_name(d, target)
	raw, _ := core.arg_get(args, "value")
	if word == "name" {
		return run_rename(s, {{"target", fmt.tprintf("#%d", u32(target))}, {"name", arg_as_text(raw)}})
	}
	if !known || key == .None {
		names := make([dynamic]string, 0, 16, context.temp_allocator)
		for x in core.KINDS[kind].fields {
			append(&names, core.KEY_WORDS[x.key])
		}
		for x in core.UNIVERSAL {
			append(&names, core.KEY_WORDS[x.key])
		}
		return failf("%s has no field called %s. It has %s.", capital(label), arg_text(&c, "field"), list_text(names[:], 30))
	}
	clearing := false
	if text, is_text := raw.(string); is_text && (fold(text) == "none" || fold(text) == "default") && f.type != .Enum && f.type != .Text {
		if f.req {
			return failf("%s is required on %s, so it cannot be cleared.", core.KEY_WORDS[key], article(core.KINDS[kind].word))
		}
		clearing = true
	}
	if clearing {
		core.unset_prop(d, target, key)
		d.revision += 1
	} else if key == .Mat || key == .Mask {
		m, err := material_named(s, arg_as_text(raw))
		if err != "" {
			return fail(err)
		}
		core.set_prop(d, target, key, name_expr(d, m))
	} else if key == .Cond {
		e := parsed_expr(&c, "cond", arg_as_text(raw))
		if c.err == "" {
			core.set_prop(d, target, key, e)
		}
	} else {
		p := core.Tool_Param {
			name    = core.KEY_WORDS[key],
			type    = f.type,
			options = f.options,
			min     = f.min,
			max     = f.max,
		}
		if key == .At && kind in (ELECTRONICS + SKETCHES) {
			p.type = .Vec2
		}
		v, err := coerce_value(s, &p, raw)
		if err != "" {
			return fail(err)
		}
		e: core.Expr_Id
		if kind == .Comp && key == .Value {
			e = component_value(d, v)
		} else {
			e = value_expr(&c, p.name, p.type, v)
		}
		if c.err == "" {
			core.set_prop(d, target, key, e)
			check_fields(&c, target)
		}
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, target)
	if clearing {
		return node_result(s, fmt.tprintf("Reset %s of %s to its default.", core.KEY_WORDS[key], label), target)
	}
	text := lang.print_expr(d, core.get_prop(d, target, key), context.temp_allocator)
	return node_result(s, fmt.tprintf("Set %s of %s to %s.", core.KEY_WORDS[key], label, text), target)
}

run_set_param :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	id, err := resolve_ref(s, arg_text(&c, "name"), {.Param})
	if err != "" {
		return fail(err)
	}
	raw, _ := core.arg_get(args, "value")
	name := name_of(d, id)
	e := value_expr(&c, name, .Any, raw)
	if c.err != "" {
		return fail(c.err)
	}
	old := core.get_prop(d, id, .Value)
	if d.exprs[e].op == .Str && old != core.NONE_EXPR && d.exprs[old].op != .Str {
		return failf("%s needs a number, but got %s.", name, value_phrase(raw))
	}
	if v, ok := lang.eval_number(d, e); ok {
		low, a := prop_num(d, id, .Min)
		high, b := prop_num(d, id, .Max)
		if core.get_prop(d, id, .Min) != core.NONE_EXPR && a && v < low {
			return failf("%s cannot go below %s, but got %s.", name, number_text(low), number_text(v))
		}
		if core.get_prop(d, id, .Max) != core.NONE_EXPR && b && v > high {
			return failf("%s cannot go above %s, but got %s.", name, number_text(high), number_text(v))
		}
	}
	core.set_prop(d, id, .Value, e)
	return node_result(s, fmt.tprintf("Set %s to %s.", name, lang.print_expr(d, e, context.temp_allocator)), id)
}

run_add_param :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	name, err := fresh_name(d, arg_text(&c, "name"), "parameter")
	if err != "" {
		return fail(err)
	}
	before := core.NONE_NODE
	for n := d.nodes[core.ROOT].first_child; n != core.NONE_NODE; n = d.nodes[n].next {
		if kind_of(d, n) != .Param && kind_of(d, n) != .Let {
			before = n
			break
		}
	}
	id := insert_node(d, core.ROOT, .Param, name, before)
	put(&c, id, .Value, "value")
	put(&c, id, .Min, "min")
	put(&c, id, .Max, "max")
	put(&c, id, .Step, "step")
	put(&c, id, .Doc, "label")
	if c.err != "" {
		return fail(c.err)
	}
	if v, ok := prop_num(d, id, .Value); ok {
		low, high := arg_num(&c, "min", v), arg_num(&c, "max", v)
		if low > high {
			return failf("The minimum %s is above the maximum %s.", number_text(low), number_text(high))
		}
		if v < low || v > high {
			return failf("The value %s is outside %s to %s.", number_text(v), number_text(low), number_text(high))
		}
	}
	return node_result(s, fmt.tprintf("Added the parameter %s = %s.", name, lang.print_expr(d, core.get_prop(d, id, .Value), context.temp_allocator)), id)
}

run_move_into :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", BODIES)
	parent, err := resolve_ref(s, arg_text(&c, "parent"), CONTAINERS)
	complain(&c, err)
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(d, target)
	if is_inside(d, parent, target) {
		return failf("%s cannot go inside itself.", capital(label))
	}
	if d.nodes[target].parent == parent {
		return failf("%s is already in %s.", capital(label), display_name(d, parent))
	}
	if kind_of(d, target) == .Part {
		if parent == core.ROOT {
			return failf("%s is already at the top of the model.", capital(label))
		}
		target = part_to_group(d, target, parent)
	} else {
		relocate(d, target, parent)
	}
	choose_only(s, target)
	return node_result(s, fmt.tprintf("Moved %s into %s.", label, display_name(d, parent)), target)
}

run_move_node :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	target := arg_node(&c, "target", EVERYTHING)
	parent, err := resolve_ref(s, arg_text(&c, "parent"), EVERYTHING + {.Root})
	complain(&c, err)
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(d, target)
	place := display_name(d, parent)
	if is_inside(d, parent, target) {
		return failf("%s cannot go inside itself.", capital(label))
	}
	if !core.KINDS[kind_of(d, parent)].children {
		return failf("%s cannot hold other items. Choose a part, group, boolean, board or \"model\".", capital(place))
	}
	before := core.NONE_NODE
	if has(&c, "before") {
		before, err = resolve_ref(s, arg_text(&c, "before"), EVERYTHING)
		complain(&c, err)
		if c.err != "" {
			return fail(c.err)
		}
		if d.nodes[before].parent != parent {
			return failf("%s is not directly inside %s, so nothing can go in front of it there.", capital(display_name(d, before)), place)
		}
	}
	stays := d.nodes[target].parent == parent
	if stays && (before == target || d.nodes[target].next == before) {
		return answer(fmt.tprintf("%s is already there.", capital(label)), "", target)
	}
	if kind_of(d, target) == .Part && !stays && parent != core.ROOT {
		part_to_group(d, target, parent, before)
	} else {
		relocate(d, target, parent, before)
	}
	choose_only(s, target)
	switch {
	case before != core.NONE_NODE:
		return node_result(s, fmt.tprintf("Moved %s in front of %s.", label, display_name(d, before)), target)
	case stays:
		return node_result(s, fmt.tprintf("Moved %s to the end of %s.", label, place), target)
	}
	return node_result(s, fmt.tprintf("Moved %s into %s.", label, place), target)
}

run_set_locked :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	target := arg_node(&c, "target", EVERYTHING)
	locked := arg_bool(&c, "locked", true)
	if c.err != "" {
		return fail(c.err)
	}
	label := display_name(c.d, target)
	if (.Locked in c.d.nodes[target].flags) == locked {
		return answer(fmt.tprintf("%s is already %s.", capital(label), "locked" if locked else "unlocked"), "", target)
	}
	if locked {
		c.d.nodes[target].flags += {.Locked}
	} else {
		c.d.nodes[target].flags -= {.Locked}
	}
	return done(fmt.tprintf("%s %s.", "Locked" if locked else "Unlocked", label), target)
}
