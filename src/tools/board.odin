package tools

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"

board_out :: proc(s: ^core.Session, node: core.Node_Id) -> ^core.Board_Out {
	ensure_scene(s)
	if s.scene == nil {
		return nil
	}
	for &b in s.scene.boards {
		if b.node == node {
			return &b
		}
	}
	return nil
}

arg_board :: proc(c: ^Call) -> core.Node_Id {
	if !has(c, "board") && len(nodes_of(c.d, core.ROOT, {.Board})) == 0 {
		complain(c, "There is no board yet. Add one with add_board.")
		return core.NONE_NODE
	}
	return arg_node(c, "board", {.Board})
}

top_layer :: proc() -> int {
	return 0
}

bottom_layer :: proc(b: ^core.Board_Out) -> int {
	return max(1, b.layers) - 1
}

layer_word :: proc(b: ^core.Board_Out, layer: int) -> string {
	if layer <= 0 {
		return "top"
	}
	if layer >= bottom_layer(b) {
		return "bottom"
	}
	return fmt.tprintf("in%d", layer)
}

arg_layer :: proc(c: ^Call, board: core.Node_Id, fallback := "top") -> string {
	word := fold(arg_text(c, "layer", fallback))
	layers, _ := prop_num(c.d, board, .Layers)
	n := max(1, int(layers))
	switch word {
	case "top", "front", "fcu", "component", "1":
		return "top"
	case "bottom", "back", "bcu", "solder":
		if n < 2 {
			complain(c, fmt.tprintf("%s has one copper layer, so there is no bottom copper.", display_name(c.d, board)))
		}
		return "bottom"
	}
	digits := strings.trim_left(word, "inerlayu.c")
	if v, ok := strconv.parse_u64_of_base(digits, 10); ok && v >= 1 && int(v) <= n - 2 {
		return fmt.tprintf("in%d", v)
	}
	if n > 2 {
		complain(c, fmt.tprintf("\"%s\" is not a copper layer here. Use top, bottom or in1 to in%d.", arg_text(c, "layer"), n - 2))
	} else {
		complain(c, fmt.tprintf("\"%s\" is not a copper layer here. Use top%s.", arg_text(c, "layer"), " or bottom" if n == 2 else ""))
	}
	return "top"
}

run_add_board :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, "main")), "board")
	if err != "" {
		return fail(err)
	}
	id := core.add_node(d, core.ROOT, .Board, name)
	if has(&c, "size") {
		put(&c, id, .Size, "size")
	} else {
		f, _ := core.field_of(.Board, .Size)
		core.set_prop(d, id, .Size, core.vec(d, f.default, f.default))
	}
	put(&c, id, .R, "r")
	put(&c, id, .Thick, "thick")
	put(&c, id, .Layers, "layers")
	put(&c, id, .Clearance, "clearance")
	if has(&c, "mask") {
		m, problem := material_named(s, arg_text(&c, "mask"))
		if problem != "" {
			m, problem = material_named(s, strings.concatenate({"mask_", arg_text(&c, "mask")}, context.temp_allocator))
		}
		complain(&c, problem)
		core.set_prop(d, id, .Mask, name_expr(d, m))
	}
	put_place(&c, id)
	if c.err != "" {
		return fail(c.err)
	}
	size, ok := prop_vec(d, id, .Size)
	if r, known := prop_num(d, id, .R); ok && known && r > min(size.x, size.y) / 2 {
		return failf("A corner radius of %s mm does not fit. The largest that fits is %s mm.", number_text(r), number_text(min(size.x, size.y) / 2))
	}
	choose_only(s, id)
	return node_result(s, fmt.tprintf("Added a %s x %s mm board called %s.", number_text(size.x), number_text(size.y), name), id)
}

component_value :: proc(d: ^core.Document, v: core.Value) -> core.Expr_Id {
	#partial switch x in v {
	case f64:
		return core.num(d, x)
	case string:
		text := strings.trim_space(x)
		if e, ok := lang.parse_expr(d, text); ok && d.exprs[e].op == .Num {
			return e
		}
		return core.text(d, text)
	}
	return core.text(d, arg_as_text(v))
}

designator :: proc(footprint, type, value: string) -> string {
	switch type {
	case "r":
		return "R"
	case "c":
		return "C"
	case "l":
		return "L"
	case "d", "led":
		return "D"
	case "q":
		return "Q"
	case "ic":
		return "U"
	case "conn":
		return "J"
	case "xtal":
		return "Y"
	case "sw":
		return "SW"
	}
	f := lower(footprint)
	pairs := []struct {
		word, prefix: string,
	} {
		{"led", "D"},
		{"sod", "D"},
		{"sma", "D"},
		{"sot", "Q"},
		{"dpak", "Q"},
		{"usb", "J"},
		{"jst", "J"},
		{"header", "J"},
		{"screw", "J"},
		{"terminal", "J"},
		{"barrel", "J"},
		{"qwiic", "J"},
		{"crystal", "Y"},
		{"tact", "SW"},
		{"button", "SW"},
		{"switch", "SW"},
		{"electro", "C"},
		{"inductor", "L"},
	}
	for p in pairs {
		if strings.contains(f, p.word) {
			return p.prefix
		}
	}
	if len(f) > 0 && f[0] >= '0' && f[0] <= '9' {
		v := lower(strings.trim_space(value))
		if strings.has_suffix(v, "f") || strings.has_suffix(v, "u") || strings.has_suffix(v, "n") || strings.has_suffix(v, "p") {
			return "C"
		}
		if strings.has_suffix(v, "h") {
			return "L"
		}
		return "R"
	}
	return "U"
}

next_designator :: proc(d: ^core.Document, prefix: string) -> string {
	for i in 1 ..< 100000 {
		name := fmt.tprintf("%s%d", prefix, i)
		if core.find_named(d, name) == core.NONE_NODE {
			return name
		}
	}
	return prefix
}

comp_out :: proc(b: ^core.Board_Out, node: core.Node_Id) -> ^core.Comp_Out {
	for &x in b.comps {
		if x.node == node {
			return &x
		}
	}
	return nil
}

free_spot :: proc(b: ^core.Board_Out, node: core.Node_Id) -> (core.Vec2, bool) {
	me := comp_out(b, node)
	if me == nil {
		return {}, false
	}
	low, high := me.court[0] - me.at, me.court[1] - me.at
	size := high - low
	margin: f32 = 0.5
	best := core.Vec2{}
	best_score := max(f32)
	found := false
	limit := b.size / 2 - margin
	step := max(0.5, min(b.size.x, b.size.y) / 60)
	nx, ny := int(b.size.x / step) + 1, int(b.size.y / step) + 1
	for iy in 0 ..= ny {
		for ix in 0 ..= nx {
			p := core.Vec2{math.round((-limit.x + f32(ix) * step) * 2) / 2, math.round((-limit.y + f32(iy) * step) * 2) / 2}
			lo, hi := p + low, p + high
			if lo.x < -limit.x || lo.y < -limit.y || hi.x > limit.x || hi.y > limit.y {
				continue
			}
			score := p.x * p.x + p.y * p.y
			if score >= best_score {
				continue
			}
			clear_here := true
			for &o in b.comps {
				if o.node == node || o.side != me.side {
					continue
				}
				if lo.x < o.court[1].x + margin && hi.x > o.court[0].x - margin && lo.y < o.court[1].y + margin && hi.y > o.court[0].y - margin {
					clear_here = false
					break
				}
			}
			for h in b.holes {
				if !clear_here {
					break
				}
				q := core.Vec2{clamp(h.at.x, lo.x, hi.x), clamp(h.at.y, lo.y, hi.y)} - h.at
				if q.x * q.x + q.y * q.y < (h.d / 2 + margin) * (h.d / 2 + margin) {
					clear_here = false
				}
			}
			if clear_here {
				best, best_score, found = p, score, true
			}
		}
	}
	return best, found && size.x > 0
}

pin_names :: proc(b: ^core.Board_Out, comp: string) -> []string {
	out := make([dynamic]string, 0, 32, context.temp_allocator)
	for &x in b.comps {
		if x.name != comp {
			continue
		}
		outer: for p in b.pads[x.first_pad:x.first_pad + x.pad_count] {
			for o in out {
				if o == p.name {
					continue outer
				}
			}
			if p.name != "" {
				append(&out, p.name)
			}
		}
	}
	return out[:]
}

run_add_component :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	footprint := arg_text(&c, "footprint")
	value, valued := core.arg_get(args, "value")
	prefix := designator(footprint, arg_text(&c, "type"), arg_as_text(value) if valued else "")
	name, err := fresh_name(d, arg_text(&c, "name", next_designator(d, prefix)), "component")
	if err != "" {
		return fail(err)
	}
	id := core.add_node(d, board, .Comp, name)
	core.set_prop(d, id, .Kind, core.text(d, footprint))
	if valued {
		core.set_prop(d, id, .Value, component_value(d, value))
	}
	put(&c, id, .Type, "type")
	put(&c, id, .Side, "side")
	put(&c, id, .N, "n")
	put(&c, id, .Height, "height")
	put(&c, id, .Power, "power")
	put(&c, id, .Spice, "spice")
	put_place(&c, id)
	if c.err != "" {
		return fail(c.err)
	}
	placed := ""
	if !has(&c, "at") {
		core.set_prop(d, id, .At, core.vec(d, 0, 0))
		b := board_out(s, board)
		if b != nil && comp_out(b, id) != nil {
			spot, ok := free_spot(b, id)
			if !ok {
				return failf("There is no free space on %s for %s. Make the board larger or give a position with at.", display_name(d, board), article(footprint))
			}
			core.set_prop(d, id, .At, core.vec(d, f64(spot.x), f64(spot.y)))
			placed = " in free space"
		}
	}
	choose_only(s, id)
	at, _ := prop_vec(d, id, .At)
	b := board_out(s, board)
	j := json_make()
	json_open(&j, '{')
	node_json(&j, d, id, "component")
	if b != nil {
		json_open(&j, '[', "pins")
		for p in pin_names(b, name) {
			json_str(&j, "", p)
		}
		json_close(&j, ']')
	}
	json_close(&j, '}')
	return done(fmt.tprintf("Added %s, %s, to %s at %s%s.", name, article(footprint), display_name(d, board), point_text({at.x, at.y}), placed), id, json_text(&j))
}

split_pin :: proc(text: string) -> (comp, pin: string) {
	dot := strings.last_index_byte(text, '.')
	if dot < 0 {
		return text, ""
	}
	return text[:dot], text[dot + 1:]
}

run_connect_pins :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	pins := arg_list(&c, "pins")
	board := core.NONE_NODE
	comps := make([]core.Node_Id, len(pins), context.temp_allocator)
	names := make([]string, len(pins), context.temp_allocator)
	for text, i in pins {
		comp, _ := split_pin(text)
		scope := board if board != core.NONE_NODE else core.ROOT
		id, err := resolve_ref(s, comp, {.Comp}, scope)
		if err != "" {
			return fail(err)
		}
		comps[i] = id
		here := enclosing(d, id, {.Board})
		if board == core.NONE_NODE {
			board = here
		}
	}
	b := board_out(s, board)
	if b == nil {
		return fail("That component is not on a board that builds.")
	}
	for text, i in pins {
		_, pin := split_pin(text)
		comp := name_of(d, comps[i])
		known := pin_names(b, comp)
		exact := ""
		for k in known {
			if k == pin {
				exact = k
			}
		}
		for k in known {
			if exact == "" && strings.equal_fold(k, pin) {
				exact = k
			}
		}
		if exact == "" {
			near := closest(pin, known)
			hint := fmt.tprintf(" Did you mean %s.%s?", comp, near) if near != "" && len(pin) > 1 else ""
			return failf("%s has no pin %s.%s Its pins are %s.", comp, pin, hint, list_text(known, 24))
		}
		names[i] = exact
	}
	nets := nodes_of(d, board, {.Net})
	wanted := arg_text(&c, "net")
	target := core.NONE_NODE
	if wanted != "" {
		key := fold(wanted)
		for n in nets {
			if fold(name_of(d, n)) == key {
				target = n
			}
		}
	}
	fresh := make([dynamic]int, 0, len(pins), context.temp_allocator)
	outer: for _, i in pins {
		comp := name_of(d, comps[i])
		for k in 0 ..< i {
			if comps[k] == comps[i] && names[k] == names[i] {
				continue outer
			}
		}
		for n in nets {
			if !net_has(d, n, comp, names[i]) {
				continue
			}
			if target == core.NONE_NODE && wanted == "" {
				target = n
			}
			if n != target {
				return failf("%s.%s is already on net %s. Delete that net first, or connect the other pins to it.", comp, names[i], name_of(d, n))
			}
			continue outer
		}
		append(&fresh, i)
	}
	if target == core.NONE_NODE && len(pins) < 2 {
		return fail("A new net needs at least two pins.")
	}
	if len(fresh) == 0 {
		return failf("Those pins are already joined on net %s.", name_of(d, target))
	}
	items := make([dynamic]core.Expr_Id, 0, 16, context.temp_allocator)
	made := target == core.NONE_NODE
	if made {
		name := wanted
		if name == "" {
			name = unique_name(d, "N1")
		}
		clean, err := fresh_name(d, name, "net")
		if err != "" {
			return fail(err)
		}
		before := core.NONE_NODE
		for n in nodes_of(d, board, {.Trace, .Via, .Zone}) {
			if d.nodes[n].parent == board {
				before = n
				break
			}
		}
		target = insert_node(d, board, .Net, clean, before)
	} else {
		e := core.get_prop(d, target, .Pins)
		if e != core.NONE_EXPR {
			for x := d.exprs[e].a; x != core.NONE_EXPR; x = d.exprs[x].next {
				append(&items, x)
			}
		}
	}
	for i in fresh {
		append(&items, pin_expr(d, name_of(d, comps[i]), names[i]))
	}
	core.set_prop(d, target, .Pins, vec_items(d, items[:]))
	put(&c, target, .W, "w")
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, target)
	labels := make([]string, len(fresh), context.temp_allocator)
	for i, k in fresh {
		labels[k] = fmt.tprintf("%s.%s", name_of(d, comps[i]), names[i])
	}
	if made {
		return node_result(s, fmt.tprintf("Connected %s on net %s.", list_text(labels, 8), name_of(d, target)), target)
	}
	return node_result(s, fmt.tprintf("Added %s to net %s.", list_text(labels, 8), name_of(d, target)), target)
}

net_has :: proc(d: ^core.Document, net: core.Node_Id, comp, pin: string) -> bool {
	e := core.get_prop(d, net, .Pins)
	if e == core.NONE_EXPR {
		return false
	}
	for x := d.exprs[e].a; x != core.NONE_EXPR; x = d.exprs[x].next {
		if d.exprs[x].op == .Pin && core.str(d, d.exprs[x].str) == comp && d.exprs[x].a != core.NONE_EXPR {
			p := d.exprs[d.exprs[x].a]
			text := core.str(d, p.str) if p.op != .Num else number_text(p.num)
			if strings.equal_fold(text, pin) {
				return true
			}
		}
	}
	return false
}

arg_net :: proc(c: ^Call, board: core.Node_Id, fallback := "") -> core.Node_Id {
	text := arg_text(c, "net", fallback)
	nets := nodes_of(c.d, board, {.Net})
	key := fold(text)
	for n in nets {
		if fold(name_of(c.d, n)) == key {
			return n
		}
	}
	names := make([]string, len(nets), context.temp_allocator)
	for n, i in nets {
		names[i] = name_of(c.d, n)
	}
	if len(names) == 0 {
		complain(c, fmt.tprintf("%s has no nets yet. Join pins with connect_pins first.", capital(display_name(c.d, board))))
	} else if near := closest(text, names); near != "" && text != "" {
		complain(c, fmt.tprintf("There is no net called %s. Did you mean %s?", text, near))
	} else {
		complain(c, fmt.tprintf("There is no net called %s. The nets are %s.", text, list_text(names)))
	}
	return core.NONE_NODE
}

on_board :: proc(c: ^Call, board: core.Node_Id, at: [3]f64, margin: f64) {
	size, ok := prop_vec(c.d, board, .Size)
	if ok && (abs(at.x) + margin > size.x / 2 || abs(at.y) + margin > size.y / 2) {
		complain(c, fmt.tprintf("%s is off the board. %s spans x -%s to %s and y -%s to %s mm.", point_text({at.x, at.y}), capital(display_name(c.d, board)), number_text(size.x / 2), number_text(size.x / 2), number_text(size.y / 2), number_text(size.y / 2)))
	}
}

run_add_via :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	net := arg_net(&c, board)
	at := arg_vec(&c, "at")
	on_board(&c, board, at, 0)
	if c.err != "" {
		return fail(c.err)
	}
	id := core.add_node(d, board, .Via)
	core.set_prop(d, id, .Net, name_expr(d, name_of(d, net)))
	put(&c, id, .D, "diameter")
	put(&c, id, .Hole, "drill")
	put_place(&c, id)
	a, x := prop_num(d, id, .D)
	b, y := prop_num(d, id, .Hole)
	if x && y && b >= a {
		return failf("The %s mm drill must be smaller than the %s mm pad.", number_text(b), number_text(a))
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, id)
	return node_result(s, fmt.tprintf("Added a via on %s at %s.", name_of(d, net), point_text({at.x, at.y})), id)
}

run_pour_zone :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	net := arg_net(&c, board, "GND")
	layer := arg_layer(&c, board, "bottom" if max(1, int(first_num(prop_num(d, board, .Layers)))) > 1 else "top")
	if c.err != "" {
		return fail(c.err)
	}
	id := core.add_node(d, board, .Zone)
	core.set_prop(d, id, .Net, name_expr(d, name_of(d, net)))
	core.set_prop(d, id, .Layer, core.ident(d, layer))
	put(&c, id, .Points, "points")
	put(&c, id, .Clearance, "clearance")
	if v, _ := core.arg_get(args, "points"); v != nil {
		if p, ok := v.([]f64); ok && len(p) < 6 {
			return fail("A copper zone outline needs at least three points.")
		}
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, id)
	area := "inside the outline" if has(&c, "points") else "over the whole board"
	return node_result(s, fmt.tprintf("Poured %s copper on the %s layer %s.", name_of(d, net), layer, area), id)
}

first_num :: proc(v: f64, ok: bool) -> f64 {
	return v if ok else 0
}

run_add_mounting_hole :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	diameter := arg_num(&c, "diameter", first_num(core_default(.Hole, .D)))
	if c.err != "" {
		return fail(c.err)
	}
	size, ok := prop_vec(d, board, .Size)
	if !ok {
		return fail("The board size is a formula I could not work out.")
	}
	corners := arg_bool(&c, "corners", !has(&c, "at"))
	points := make([dynamic][3]f64, 0, 4, context.temp_allocator)
	if corners {
		if has(&c, "at") {
			return fail("Give either at or corners, not both.")
		}
		inset := arg_num(&c, "inset", diameter / 2 + 2)
		if inset < diameter / 2 || inset * 2 >= min(size.x, size.y) {
			return failf("An inset of %s mm does not fit. Use %s to %s mm.", number_text(inset), number_text(diameter / 2), number_text(min(size.x, size.y) / 2))
		}
		for sign in ([4][2]f64{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}) {
			append(&points, [3]f64{tidy(sign.x * (size.x / 2 - inset)), tidy(sign.y * (size.y / 2 - inset)), 0})
		}
	} else {
		if !has(&c, "at") {
			return fail("Give a position with at, or set corners to true.")
		}
		append(&points, arg_vec(&c, "at"))
	}
	ids := make([dynamic]core.Node_Id, 0, 4, context.temp_allocator)
	for p in points {
		on_board(&c, board, p, diameter / 2)
		id := core.add_node(d, board, .Hole)
		core.set_prop(d, id, .D, core.num(d, diameter))
		core.set_prop(d, id, .At, core.vec(d, p.x, p.y))
		append(&ids, id)
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, ..ids[:])
	if len(ids) > 1 {
		return node_result(s, fmt.tprintf("Drilled %s mm mounting holes in the four corners of %s.", number_text(diameter), display_name(d, board)), board)
	}
	return node_result(s, fmt.tprintf("Drilled a %s mm mounting hole in %s at %s.", number_text(diameter), display_name(d, board), point_text({points[0].x, points[0].y})), ids[0])
}

core_default :: proc(k: core.Kind, key: core.Key) -> (f64, bool) {
	f, ok := core.field_of(k, key)
	return f.default, ok
}

violations_json :: proc(list: []ecad.Violation) -> string {
	j := json_make()
	json_open(&j, '{')
	json_num(&j, "count", f64(len(list)))
	json_open(&j, '[', "violations")
	for v in list[:min(len(list), 100)] {
		json_open(&j, '{')
		json_str(&j, "rule", v.rule)
		json_str(&j, "message", v.message)
		json_vec(&j, "at", f64(v.at.x), f64(v.at.y))
		json_num(&j, "layer", f64(v.layer))
		json_num(&j, "id_a", f64(v.node_a))
		json_num(&j, "id_b", f64(v.node_b))
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_close(&j, '}')
	return json_text(&j)
}

violation_message :: proc(kind, label: string, list: []ecad.Violation) -> string {
	if len(list) == 0 {
		return fmt.tprintf("%s passes the %s check.", capital(label), kind)
	}
	return fmt.tprintf("%s has %s in the %s check. First: %s.", capital(label), plural(len(list), "problem"), kind, strings.trim_suffix(list[0].message, "."))
}

run_drc_tool :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	b := board_out(s, board)
	if b == nil {
		return fail("That board does not build yet.")
	}
	list := ecad.drc(b, context.temp_allocator)
	return answer(violation_message("design rule", display_name(c.d, board), list), violations_json(list), board)
}

run_erc_tool :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	b := board_out(s, board)
	if b == nil {
		return fail("That board does not build yet.")
	}
	list := ecad.erc(b, context.temp_allocator)
	return answer(violation_message("electrical rule", display_name(c.d, board), list), violations_json(list), board)
}

run_add_supply :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	if has(&c, "volts") == has(&c, "amps") {
		return fail("Give either volts or amps for the supply.")
	}
	ends: [2]core.Node_Id
	for name, i in ([2]string{"a", "b"}) {
		one := c
		one.args = {{"net", arg_text(&c, name, "GND")}}
		ends[i] = arg_net(&one, board)
		if one.err != "" {
			return fail(one.err)
		}
	}
	if ends[0] == ends[1] {
		return fail("A supply needs two different nets.")
	}
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, "V1")), "supply")
	if err != "" {
		return fail(err)
	}
	id := core.add_node(d, board, .Source, name)
	core.set_prop(d, id, .A, name_expr(d, name_of(d, ends[0])))
	core.set_prop(d, id, .B, name_expr(d, name_of(d, ends[1])))
	put(&c, id, .Volts, "volts")
	put(&c, id, .Amps, "amps")
	put(&c, id, .Freq, "freq")
	put(&c, id, .Duty, "duty")
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, id)
	amount := fmt.tprintf("%s V", number_text(arg_num(&c, "volts"))) if has(&c, "volts") else fmt.tprintf("%s A", number_text(arg_num(&c, "amps")))
	return node_result(s, fmt.tprintf("Added the %s supply %s from %s to %s.", amount, name, name_of(d, ends[0]), name_of(d, ends[1])), id)
}

run_add_probe :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	net := arg_net(&c, board)
	if c.err != "" {
		return fail(c.err)
	}
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, fmt.tprintf("probe_%s", name_of(d, net)))), "probe")
	if err != "" {
		return fail(err)
	}
	id := core.add_node(d, board, .Probe, name)
	core.set_prop(d, id, .Net, name_expr(d, name_of(d, net)))
	choose_only(s, id)
	return node_result(s, fmt.tprintf("Added the probe %s on net %s.", name, name_of(d, net)), id)
}

run_simulate :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	b := board_out(s, board)
	if b == nil {
		return fail("That board does not build yet.")
	}
	mode := arg_text(&c, "mode", "tran" if has(&c, "stop") else "dc")
	stop := arg_num(&c, "stop", 10) / 1000
	step := arg_num(&c, "step", stop * 1000 / 500) / 1000
	r: ecad.Sim_Result
	if mode == "tran" {
		if step <= 0 || stop <= 0 || step > stop || stop / step > 200000 {
			return failf("A step of %s ms does not suit a stop time of %s ms. Use between 1 and 200000 steps.", number_text(step * 1000), number_text(stop * 1000))
		}
		r = ecad.simulate_tran(b, stop, step, context.temp_allocator)
	} else {
		r = ecad.simulate_dc(b, context.temp_allocator)
	}
	if !r.ok {
		return failf("The simulation did not run: %s.", strings.trim_suffix(r.error if r.error != "" else "no solution was found", "."))
	}
	j := json_make()
	json_open(&j, '{')
	json_str(&j, "mode", mode)
	if len(r.time) > 1 {
		json_num(&j, "stop", r.time[len(r.time) - 1])
		json_num(&j, "samples", f64(len(r.time)))
	}
	json_open(&j, '[', "signals")
	words := make([dynamic]string, 0, 8, context.temp_allocator)
	for name, i in r.names {
		if i >= len(r.values) || len(r.values[i]) == 0 {
			continue
		}
		v := r.values[i]
		low, high, sum := v[0], v[0], 0.0
		for x in v {
			low, high = min(low, x), max(high, x)
			sum += x
		}
		last := v[len(v) - 1]
		json_open(&j, '{')
		json_str(&j, "name", name)
		json_num(&j, "final", last)
		if len(v) > 1 {
			json_num(&j, "min", low)
			json_num(&j, "max", high)
			json_num(&j, "mean", sum / f64(len(v)))
			json_open(&j, '[', "samples")
			count := min(len(v), 64)
			for k in 0 ..< count {
				json_num(&j, "", v[k * (len(v) - 1) / max(1, count - 1)])
			}
			json_close(&j, ']')
		}
		json_close(&j, '}')
		append(&words, fmt.tprintf("%s = %s", name, number_text(math.round(last * 1e4) / 1e4)))
	}
	json_close(&j, ']')
	json_close(&j, '}')
	lead := "Steady state" if mode == "dc" else fmt.tprintf("After %s ms", number_text(stop * 1000))
	if len(words) == 0 {
		return answer("The simulation ran, but there is nothing to read. Add a probe.", json_text(&j), board)
	}
	return answer(fmt.tprintf("%s: %s.", lead, list_text(words[:], 8)), json_text(&j), board)
}
