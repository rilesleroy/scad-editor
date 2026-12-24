package tools

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"

term_value :: proc(s: ^core.Session, t: core.Check_Term) -> (f64, bool) {
	switch t.fn {
	case .None:
		return t.constant, true
	case .Gap, .Overlap:
		a, b := part_named(s.scene, t.a), part_named(s.scene, t.b)
		if a < 0 || b < 0 {
			return 0, false
		}
		if t.fn == .Gap {
			v := parts_gap(s, a, b)
			return v, v < max(f64)
		}
		return parts_overlap(s, a, b), true
	case .Volume, .Mass, .Area, .Size_X, .Size_Y, .Size_Z:
		i := part_named(s.scene, t.a)
		if i < 0 {
			return 0, false
		}
		#partial switch t.fn {
		case .Volume, .Mass, .Area:
			total: f64
			for k in members_of(s.scene, i) {
				p := &s.scene.parts[k]
				m := part_measure(s, p)
				switch t.fn {
				case .Volume:
					total += m.volume
				case .Area:
					total += m.area
				case .Mass:
					total += part_grams(s, p)
				case .None, .Gap, .Overlap, .Size_X, .Size_Y, .Size_Z, .Drc_Errors, .Voltage:
				}
			}
			return total, true
		case:
			b := part_measure(s, &s.scene.parts[i]).bounds
			axis := int(t.fn) - int(core.Query_Fn.Size_X)
			return f64(b.max[axis] - b.min[axis]), true
		}
	case .Drc_Errors:
		for &b in s.scene.boards {
			if b.name == t.a {
				return f64(len(ecad.drc(&b, context.temp_allocator))), true
			}
		}
	case .Voltage:
		for &b in s.scene.boards {
			net := t.a
			for p in b.probes {
				if p.name == t.a {
					net = p.net
				}
			}
			known := false
			for n in b.nets {
				known |= n.name == net
			}
			if !known {
				continue
			}
			r := ecad.simulate_dc(&b, context.temp_allocator)
			if !r.ok {
				return 0, false
			}
			for name, i in r.names {
				if (name == net || name == t.a || name == fmt.tprintf("V(%s)", net)) && i < len(r.values) && len(r.values[i]) > 0 {
					return r.values[i][len(r.values[i]) - 1], true
				}
			}
		}
	}
	return 0, false
}

compare_values :: proc(op: core.Expr_Op, a, b: f64) -> bool {
	near := abs(a - b) <= max(1e-6, 1e-4 * max(abs(a), abs(b)))
	#partial switch op {
	case .Lt:
		return a < b
	case .Le:
		return a <= b || near
	case .Gt:
		return a > b
	case .Ge:
		return a >= b || near
	case .Eq:
		return near
	case .Ne:
		return !near
	}
	return false
}

run_check_queries :: proc(s: ^core.Session) {
	if s.scene == nil {
		return
	}
	for &c in s.scene.checks {
		if c.done {
			continue
		}
		a, x := term_value(s, c.lhs)
		b, y := term_value(s, c.rhs)
		if !x || !y {
			continue
		}
		c.got, c.want = a, b
		c.pass = compare_values(c.op, a, b)
		c.done = true
	}
}

query_unit :: proc(fn: core.Query_Fn) -> string {
	switch fn {
	case .Gap, .Size_X, .Size_Y, .Size_Z:
		return " mm"
	case .Overlap, .Volume:
		return " mm3"
	case .Area:
		return " mm2"
	case .Mass:
		return " g"
	case .Voltage:
		return " V"
	case .None, .Drc_Errors:
	}
	return ""
}

OP_WORDS := #partial [core.Expr_Op]string {
	.Lt = "<",
	.Le = "<=",
	.Gt = ">",
	.Ge = ">=",
	.Eq = "==",
	.Ne = "!=",
}

check_line :: proc(c: ^core.Check_Out) -> string {
	unit := query_unit(c.lhs.fn if c.lhs.fn != .None else c.rhs.fn)
	if !c.done {
		return fmt.tprintf("%s could not be measured", c.name)
	}
	return fmt.tprintf("%s %s: %s%s, needs %s %s%s", c.name, "passes" if c.pass else "fails", number_text(math.round(c.got * 1000) / 1000), unit, OP_WORDS[c.op], number_text(c.want), unit)
}

run_run_checks :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	only := core.NONE_NODE
	if has(&c, "name") {
		id, err := resolve_ref(s, arg_text(&c, "name"), {.Check})
		if err != "" {
			return fail(err)
		}
		only = id
	}
	if len(s.scene.checks) == 0 {
		return fail("There are no checks yet. Add one with add_check, such as gap(case, main) > 0.3.")
	}
	run_check_queries(s)
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "checks")
	total, failed := 0, 0
	first := ""
	for &k in s.scene.checks {
		if only != core.NONE_NODE && k.node != only {
			continue
		}
		total += 1
		if !k.done || !k.pass {
			failed += 1
			if first == "" {
				first = check_line(&k)
			}
		}
		json_open(&j, '{')
		json_str(&j, "name", k.name)
		json_num(&j, "id", f64(k.node))
		json_bool(&j, "done", k.done)
		json_bool(&j, "pass", k.pass)
		json_num(&j, "got", k.got)
		json_str(&j, "op", OP_WORDS[k.op])
		json_num(&j, "want", k.want)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_num(&j, "failed", f64(failed))
	json_close(&j, '}')
	if total == 1 {
		return answer(fmt.tprintf("%s.", first if first != "" else check_line(check_of(s, only))), json_text(&j), only)
	}
	if failed == 0 {
		return answer(fmt.tprintf("All %d checks pass.", total), json_text(&j))
	}
	return answer(fmt.tprintf("%d of %d checks fail. %s.", failed, total, first), json_text(&j))
}

check_of :: proc(s: ^core.Session, id: core.Node_Id) -> ^core.Check_Out {
	for &k in s.scene.checks {
		if id == core.NONE_NODE || k.node == id {
			return &k
		}
	}
	return &s.scene.checks[0]
}

run_add_check :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, "check1")), "check")
	if err != "" {
		return fail(err)
	}
	text := arg_text(&c, "cond")
	e, ok := lang.parse_expr(d, text)
	if !ok {
		return failf("I could not read the condition \"%s\". Write a comparison such as gap(case, main) > 0.3 or mass(arm) < 50.", text)
	}
	#partial switch d.exprs[e].op {
	case .Lt, .Le, .Gt, .Ge, .Eq, .Ne, .And:
	case:
		return failf("\"%s\" is not a comparison. Write one such as gap(case, main) > 0.3 or mass(arm) < 50.", text)
	}
	id := core.add_node(d, core.ROOT, .Check, name)
	core.set_prop(d, id, .Cond, e)
	rebuild(s)
	run_check_queries(s)
	tail := ""
	for &k in s.scene.checks {
		if k.node == id && k.done {
			tail = fmt.tprintf(" It %s now.", "passes" if k.pass else "fails")
			if !k.pass {
				break
			}
		}
	}
	return node_result(s, fmt.tprintf("Added the check %s: %s.%s", name, lang.print_expr(d, e, context.temp_allocator), tail), id)
}

arg_part :: proc(c: ^Call, name: string) -> int {
	if fold(arg_text(c, name)) == "model" {
		if i := implicit_part(c.s.scene); i >= 0 {
			return i
		}
	}
	id := arg_node(c, name, {.Part, .Board, .Comp})
	if c.err != "" {
		if has(c, name) && !is_pronoun(arg_text(c, name)) {
			return -1
		}
		i := implicit_part(c.s.scene)
		solid := 0
		for &p in c.s.scene.parts {
			solid += 1 if solid_part(&p) else 0
		}
		if i >= 0 && solid == 1 {
			c.err = ""
			return i
		}
		return -1
	}
	i := part_of_node(c.s.scene, id)
	if i < 0 {
		complain(c, fmt.tprintf("%s has no geometry to measure.", capital(display_name(c.d, id))))
	}
	return i
}

rounded :: proc(v: f64) -> string {
	m := abs(v)
	if m >= 1000 {
		return number_text(math.round(v))
	}
	if m >= 10 {
		return number_text(math.round(v * 10) / 10)
	}
	return number_text(math.round(v * 1000) / 1000)
}

run_measure :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	what := arg_text(&c, "what", "gap" if has(&c, "b") else "size")
	if (what == "gap" || what == "overlap" || what == "distance") && (!has(&c, "a") || !has(&c, "b")) {
		return failf("Measuring %s needs both a and b.", what)
	}
	if fold(arg_text(&c, "a")) != "model" && has(&c, "a") && what == "size" {
		id, err := resolve_ref(s, arg_text(&c, "a"), BODIES + {.Board, .Comp})
		if err != "" {
			return fail(err)
		}
		if kind_of(c.d, id) in PLACED {
			b, ok := node_bounds(s, id)
			if !ok {
				return failf("I could not build %s to measure it.", display_name(c.d, id))
			}
			return size_answer(display_name(c.d, id), b, id)
		}
	}
	a := arg_part(&c, "a")
	if c.err != "" {
		return fail(c.err)
	}
	p := &s.scene.parts[a]
	j := json_make()
	json_open(&j, '{')
	json_str(&j, "what", what)
	json_str(&j, "a", p.name)
	message: string
	switch what {
	case "gap", "overlap", "distance":
		b := arg_part(&c, "b")
		if c.err != "" {
			return fail(c.err)
		}
		q := &s.scene.parts[b]
		if a == b {
			return fail("Pick two different parts to compare.")
		}
		json_str(&j, "b", q.name)
		switch what {
		case "gap":
			v := parts_gap(s, a, b)
			if v == max(f64) {
				return failf("%s or %s has no geometry to measure.", p.name, q.name)
			}
			json_num(&j, "mm", v)
			if v < 0 {
				message = fmt.tprintf("%s and %s overlap by up to %s mm.", p.name, q.name, rounded(-v))
			} else if v < 0.0005 {
				message = fmt.tprintf("%s and %s touch.", p.name, q.name)
			} else {
				message = fmt.tprintf("The gap between %s and %s is %s mm.", p.name, q.name, rounded(v))
			}
		case "overlap":
			v := parts_overlap(s, a, b)
			json_num(&j, "mm3", v)
			message = fmt.tprintf("%s and %s share %s mm3.", p.name, q.name, rounded(v)) if v > 0.001 else fmt.tprintf("%s and %s do not overlap.", p.name, q.name)
		case:
			u, v := part_center(s, p), part_center(s, q)
			r := linalg.length(u - v)
			json_num(&j, "mm", r)
			message = fmt.tprintf("The centres of %s and %s are %s mm apart.", p.name, q.name, rounded(r))
		}
	case "size":
		return size_answer(p.name, part_measure(s, p).bounds, p.node)
	case:
		volume, area, mass: f64
		for k in members_of(s.scene, a) {
			m := part_measure(s, &s.scene.parts[k])
			volume += m.volume
			area += m.area
			mass += part_grams(s, &s.scene.parts[k])
		}
		json_num(&j, "volume_mm3", volume)
		json_num(&j, "area_mm2", area)
		json_num(&j, "mass_g", mass)
		switch what {
		case "volume":
			message = fmt.tprintf("%s has a volume of %s mm3.", p.name, rounded(volume))
		case "area":
			message = fmt.tprintf("%s has a surface area of %s mm2.", p.name, rounded(area))
		case:
			message = fmt.tprintf("%s weighs %s g.", p.name, rounded(mass))
		}
	}
	json_close(&j, '}')
	return answer(message, json_text(&j), p.node)
}

part_center :: proc(s: ^core.Session, p: ^core.Part_Out) -> [3]f64 {
	m := part_measure(s, p)
	q := p.xform * core.Vec4{f32(m.center.x), f32(m.center.y), f32(m.center.z), 1}
	return {f64(q.x), f64(q.y), f64(q.z)}
}

size_answer :: proc(label: string, b: core.Aabb, node: core.Node_Id) -> core.Tool_Result {
	size := from_vec3(b.max - b.min)
	for &v in size {
		v = math.round(v * 100) / 100
	}
	j := json_make()
	json_open(&j, '{')
	json_str(&j, "what", "size")
	json_str(&j, "a", label)
	json_vec(&j, "size_mm", size.x, size.y, size.z)
	json_vec(&j, "min", f64(b.min.x), f64(b.min.y), f64(b.min.z))
	json_vec(&j, "max", f64(b.max.x), f64(b.max.y), f64(b.max.z))
	json_close(&j, '}')
	return answer(fmt.tprintf("%s is %s mm.", capital(label), vector_text(size[:], " x ")), json_text(&j), node)
}

run_mass_report :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	total: f64
	moment: [3]f64
	heaviest, heaviest_mass := "", 0.0
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "parts")
	count := 0
	for &p in s.scene.parts {
		if !solid_part(&p) {
			continue
		}
		m := part_measure(s, &p)
		g := part_grams(s, &p)
		at := part_center(s, &p)
		total += g
		moment += at * g
		count += 1
		if g > heaviest_mass {
			heaviest, heaviest_mass = p.name, g
		}
		json_open(&j, '{')
		json_str(&j, "name", p.name)
		if int(p.material) < len(s.scene.materials) {
			json_str(&j, "material", s.scene.materials[p.material].name)
		}
		json_num(&j, "volume_mm3", m.volume)
		json_num(&j, "mass_g", g)
		json_vec(&j, "center_mm", at.x, at.y, at.z)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	if count == 0 {
		return fail("The model is empty, so there is nothing to weigh.")
	}
	center := moment / total if total > 0 else [3]f64{}
	json_num(&j, "total_g", total)
	json_vec(&j, "center_mm", center.x, center.y, center.z)
	json_close(&j, '}')
	tail := fmt.tprintf(" The heaviest part is %s at %s g.", heaviest, rounded(heaviest_mass)) if count > 1 else ""
	return answer(fmt.tprintf("The model weighs %s g.%s", rounded(total), tail), json_text(&j))
}

run_bom :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	csv := ecad.bom_csv(s.scene, context.temp_allocator)
	rows := 0
	for line in strings.split_lines(csv, context.temp_allocator) {
		rows += 1 if strings.trim_space(line) != "" else 0
	}
	rows = max(0, rows - 1)
	if rows == 0 {
		return answer("The parts list is empty.", "{\"rows\":0,\"csv\":\"\"}")
	}
	j := json_make()
	json_open(&j, '{')
	json_num(&j, "rows", f64(rows))
	json_str(&j, "csv", csv)
	json_close(&j, '}')
	return answer(fmt.tprintf("The parts list has %s.", plural(rows, "line")), json_text(&j))
}

diag_location :: proc(src: string, at: u32) -> (line, column: int) {
	line, column = 1, 1
	for i in 0 ..< min(int(at), len(src)) {
		if src[i] == '\n' {
			line += 1
			column = 1
		} else {
			column += 1
		}
	}
	return
}

source_failure :: proc(src: string, diags: []core.Diag) -> core.Tool_Result {
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "errors")
	first := ""
	for g in diags[:min(len(diags), 20)] {
		line, column := diag_location(src, g.begin)
		if first == "" {
			first = fmt.tprintf("Line %d: %s.", line, diag_text(g))
		}
		json_open(&j, '{')
		json_num(&j, "line", f64(line))
		json_num(&j, "column", f64(column))
		json_str(&j, "code", g.code)
		json_str(&j, "message", g.message)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_close(&j, '}')
	return {ok = false, message = fmt.tprintf("Nothing was changed because the source has a mistake. %s", first), json = json_text(&j)}
}

run_insert_source :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	parent := core.ROOT
	if has(&c, "parent") {
		id, err := resolve_ref(s, arg_text(&c, "parent"), CONTAINERS)
		if err != "" {
			return fail(err)
		}
		parent = id
	}
	src := arg_text(&c, "source")
	diags := make([dynamic]core.Diag, context.temp_allocator)
	first, ok := lang.parse_into(d, parent, src, &diags)
	if !ok {
		return source_failure(src, diags[:])
	}
	ids := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	started := false
	for n := d.nodes[parent].first_child; n != core.NONE_NODE; n = d.nodes[n].next {
		started |= n == first
		if started {
			append(&ids, n)
		}
	}
	choose_only(s, ..ids[:])
	names := make([]string, len(ids), context.temp_allocator)
	for id, i in ids {
		names[i] = name_of(d, id) if name_of(d, id) != "" else kind_noun(kind_of(d, id))
	}
	return node_result(s, fmt.tprintf("Added %s to %s.", list_text(names, 6), display_name(d, parent)), ids[0] if len(ids) > 0 else core.NONE_NODE)
}

run_replace_source :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	src := arg_text(&c, "source")
	fresh: core.Document
	core.doc_init(&fresh)
	diags := make([dynamic]core.Diag, context.temp_allocator)
	if !lang.parse(&fresh, src, &diags) {
		core.doc_destroy(&fresh)
		return source_failure(src, diags[:])
	}
	state_of(s).top = max(state_of(s).top, s.doc.revision)
	core.doc_destroy(&s.doc)
	s.doc = fresh
	clear(&s.selection)
	state_of(s).last = core.NONE_NODE
	bump(s)
	return done(fmt.tprintf("Replaced the whole model with %s.", plural(child_count(&s.doc, core.ROOT), "top level item")))
}

run_clear_model :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	if s.doc.nodes[core.ROOT].first_child == core.NONE_NODE {
		return fail("The model is already empty.")
	}
	fresh: core.Document
	core.doc_init(&fresh)
	state_of(s).top = max(state_of(s).top, s.doc.revision)
	core.doc_destroy(&s.doc)
	s.doc = fresh
	clear(&s.selection)
	state_of(s).last = core.NONE_NODE
	bump(s)
	return done("Cleared the model. Undo brings it back.")
}

run_get_source :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	id := core.ROOT
	if has(&c, "target") {
		found, err := resolve_ref(s, arg_text(&c, "target"), EVERYTHING + {.Root})
		if err != "" {
			return fail(err)
		}
		id = found
	}
	src := node_source(c.d, id)
	j := json_make()
	json_open(&j, '{')
	json_num(&j, "id", f64(id))
	json_str(&j, "source", src)
	json_close(&j, '}')
	if strings.trim_space(src) == "" {
		return answer("The model is empty.", json_text(&j), id)
	}
	lines := strings.count(strings.trim_right_space(src), "\n") + 1
	return answer(fmt.tprintf("The source of %s is %s.", display_name(c.d, id), plural(lines, "line")), json_text(&j), id)
}

tree_json :: proc(j: ^Json, d: ^core.Document, id: core.Node_Id, depth: int, left: ^int) {
	left^ -= 1
	json_open(j, '{')
	json_num(j, "id", f64(id))
	json_str(j, "kind", core.KINDS[kind_of(d, id)].word)
	if name_of(d, id) != "" {
		json_str(j, "name", name_of(d, id))
	}
	if .Hidden in d.nodes[id].flags {
		json_bool(j, "hidden", true)
	}
	if .Locked in d.nodes[id].flags {
		json_bool(j, "locked", true)
	}
	if d.nodes[id].first_prop != core.NONE_PROP {
		json_open(j, '{', "fields")
		for p := d.nodes[id].first_prop; p != core.NONE_PROP; p = d.props[p].next {
			text := lang.print_expr(d, d.props[p].expr, context.temp_allocator)
			json_str(j, core.KEY_WORDS[d.props[p].key], text)
		}
		json_close(j, '}')
	}
	kids := child_count(d, id)
	if kids > 0 {
		if depth <= 0 || left^ <= 0 {
			json_num(j, "hidden_children", f64(kids))
		} else {
			json_open(j, '[', "children")
			for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
				if left^ <= 0 {
					break
				}
				tree_json(j, d, c, depth - 1, left)
			}
			json_close(j, ']')
		}
	}
	json_close(j, '}')
}

run_get_tree :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	id := core.ROOT
	if has(&c, "target") {
		found, err := resolve_ref(s, arg_text(&c, "target"), EVERYTHING + {.Root})
		if err != "" {
			return fail(err)
		}
		id = found
	}
	j := json_make()
	left := 4000
	tree_json(&j, c.d, id, int(arg_num(&c, "depth", 32)), &left)
	count := len(nodes_of(c.d, id, EVERYTHING))
	if count == 0 && id == core.ROOT {
		return answer("The model is empty.", json_text(&j), id)
	}
	return answer(fmt.tprintf("%s has %s.", capital(display_name(c.d, id)), plural(count, "item")), json_text(&j), id)
}

run_describe_model :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	scene := s.scene
	j := json_make()
	json_open(&j, '{')
	counts: [core.Part_Kind]int
	json_open(&j, '[', "parts")
	for &p in scene.parts {
		counts[p.kind] += 1
		if p.kind == .Component {
			continue
		}
		b := p.tape.bounds
		if core.aabb_empty(b) {
			b = {}
		}
		json_open(&j, '{')
		json_str(&j, "name", p.name)
		json_num(&j, "id", f64(p.node))
		json_str(&j, "kind", lower(fmt.tprint(p.kind)))
		if int(p.material) < len(scene.materials) {
			json_str(&j, "material", scene.materials[p.material].name)
		}
		json_vec(&j, "size_mm", f64(b.max.x - b.min.x), f64(b.max.y - b.min.y), f64(b.max.z - b.min.z))
		at := p.xform * core.Vec4{0, 0, 0, 1}
		json_vec(&j, "at", f64(at.x), f64(at.y), f64(at.z))
		if p.hidden {
			json_bool(&j, "hidden", true)
		}
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_open(&j, '[', "joints")
	for x in scene.joints {
		unit := 1.0 if x.type == .Prismatic else math.DEG_PER_RAD
		json_open(&j, '{')
		json_str(&j, "name", x.name)
		json_str(&j, "type", lower(fmt.tprint(x.type)))
		if x.parent >= 0 {
			json_str(&j, "a", scene.parts[x.parent].name)
		}
		if x.child >= 0 {
			json_str(&j, "b", scene.parts[x.child].name)
		}
		json_num(&j, "min", f64(x.min) * unit)
		json_num(&j, "max", f64(x.max) * unit)
		json_num(&j, "value", f64(x.value) * unit)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_open(&j, '[', "params")
	for x in scene.params {
		json_open(&j, '{')
		json_str(&j, "name", x.name)
		if x.is_number {
			json_num(&j, "value", x.value)
			json_num(&j, "min", x.min)
			json_num(&j, "max", x.max)
		}
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_open(&j, '[', "boards")
	for &b in scene.boards {
		json_open(&j, '{')
		json_str(&j, "name", b.name)
		json_num(&j, "id", f64(b.node))
		json_vec(&j, "size_mm", f64(b.size.x), f64(b.size.y))
		json_num(&j, "layers", f64(b.layers))
		json_open(&j, '[', "components")
		for &x in b.comps {
			json_open(&j, '{')
			json_str(&j, "name", x.name)
			json_str(&j, "footprint", x.footprint)
			if x.value != "" {
				json_str(&j, "value", x.value)
			}
			json_vec(&j, "at", f64(x.at.x), f64(x.at.y))
			json_num(&j, "pins", f64(x.pad_count))
			json_close(&j, '}')
		}
		json_close(&j, ']')
		json_open(&j, '[', "nets")
		for n in b.nets {
			json_open(&j, '{')
			json_str(&j, "name", n.name)
			json_open(&j, '[', "pins")
			for p in n.pins {
				json_str(&j, "", fmt.tprintf("%s.%s", p.comp, p.pin))
			}
			json_close(&j, ']')
			json_close(&j, '}')
		}
		json_close(&j, ']')
		json_num(&j, "traces", f64(len(b.traces)))
		json_num(&j, "vias", f64(len(b.vias)))
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_open(&j, '[', "checks")
	for &x in scene.checks {
		json_open(&j, '{')
		json_str(&j, "name", x.name)
		json_bool(&j, "done", x.done)
		json_bool(&j, "pass", x.pass)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_open(&j, '[', "problems")
	errors := 0
	for g in scene.diags {
		if g.severity == .Error {
			errors += 1
		}
		if g.severity != .Info {
			json_str(&j, "", g.message)
		}
	}
	json_close(&j, ']')
	json_open(&j, '[', "selection")
	for id in s.selection {
		json_str(&j, "", candidate_text(&s.doc, id))
	}
	json_close(&j, ']')
	json_close(&j, '}')
	if s.doc.nodes[core.ROOT].first_child == core.NONE_NODE {
		return answer("The model is empty.", json_text(&j))
	}
	words := make([dynamic]string, 0, 6, context.temp_allocator)
	solids := counts[.Printed] + counts[.Bought]
	pairs := []struct {
		n:    int,
		word: string,
	}{{solids, "part"}, {len(scene.joints), "joint"}, {len(scene.boards), "board"}, {counts[.Component], "component"}, {len(scene.params), "parameter"}, {len(scene.checks), "check"}}
	for p in pairs {
		if p.n > 0 {
			append(&words, plural(p.n, p.word))
		}
	}
	tail := fmt.tprintf(" It has %s to fix.", plural(errors, "error")) if errors > 0 else ""
	if len(words) == 0 {
		return answer(fmt.tprintf("The model has no solid parts yet.%s", tail), json_text(&j))
	}
	return answer(fmt.tprintf("The model has %s.%s", list_text(words[:]), tail), json_text(&j))
}

run_list_materials :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	key := fold(arg_text(&c, "search"))
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "materials")
	names := make([dynamic]string, 0, 32, context.temp_allocator)
	list := s.scene.materials[:]
	if len(list) == 0 {
		list = core.MATERIALS[:]
	}
	alias := ""
	for w in MATERIAL_WORDS {
		if w.word == key {
			alias = w.to
		}
	}
	for m in list {
		if key != "" && !strings.contains(fold(m.name), key) && m.name != alias {
			continue
		}
		append(&names, m.name)
		json_open(&j, '{')
		json_str(&j, "name", m.name)
		json_num(&j, "density_g_cm3", math.round(f64(m.density) * 1000) / 1000)
		json_num(&j, "youngs_gpa", math.round(f64(m.youngs) * 1000) / 1000)
		json_num(&j, "yield_mpa", f64(m.yield))
		json_num(&j, "max_temp_c", f64(m.tmax))
		json_num(&j, "conductivity_w_mk", math.round(f64(m.conductivity) * 1000) / 1000)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_close(&j, '}')
	if len(names) == 0 {
		return failf("No material matches \"%s\". Leave search out to see them all.", arg_text(&c, "search"))
	}
	return answer(fmt.tprintf("The materials are %s.", list_text(names[:], 40)) if key == "" else fmt.tprintf("Found %s.", list_text(names[:], 40)), json_text(&j))
}

run_list_footprints :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	key := fold(arg_text(&c, "search"))
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "footprints")
	names := make([dynamic]string, 0, 64, context.temp_allocator)
	for n in ecad.footprint_names() {
		if key != "" && !strings.contains(fold(n), key) {
			continue
		}
		append(&names, n)
		json_str(&j, "", n)
	}
	json_close(&j, ']')
	json_close(&j, '}')
	if len(names) == 0 {
		return failf("No footprint matches \"%s\". Leave search out to see them all.", arg_text(&c, "search"))
	}
	return answer(fmt.tprintf("The footprints are %s.", list_text(names[:], 60)) if key == "" else fmt.tprintf("Found %s.", list_text(names[:], 60)), json_text(&j))
}

run_undo :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	return history_steps(s, args, undo, "undo", "Undid")
}

run_redo :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	return history_steps(s, args, redo, "redo", "Redid")
}

history_steps :: proc(s: ^core.Session, args: []core.Arg, step: proc(s: ^core.Session) -> bool, word, past: string) -> core.Tool_Result {
	c := begin(s, args)
	wanted := int(arg_num(&c, "steps", 1))
	n := 0
	for n < wanted && step(s) {
		n += 1
	}
	if n == 0 {
		return failf("There is nothing to %s.", word)
	}
	return done(fmt.tprintf("%s %s.", past, plural(n, "change") if n > 1 else "the last change"))
}
