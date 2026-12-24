package tools

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"

Opening :: struct {
	comp: string,
	at:   [3]f64,
	size: [3]f64,
}

n3 :: proc(v: f64) -> string {
	return number_text(math.round(v * 1000) / 1000)
}

is_connector :: proc(c: ^core.Comp_Out) -> bool {
	if c.type == "conn" || c.type == "sw" {
		return true
	}
	f := lower(c.footprint)
	for w in ([]string{"usb", "typec", "jst", "header", "screw", "terminal", "barrel", "dcjack", "qwiic"}) {
		if strings.contains(f, w) {
			return true
		}
	}
	return false
}

run_fit_enclosure :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	board := arg_board(&c)
	if c.err != "" {
		return fail(c.err)
	}
	wall := arg_num(&c, "wall", 2)
	gap := arg_num(&c, "clearance", 0.5)
	lid := arg_bool(&c, "lid", true)
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, "case")), "case")
	if err != "" {
		return fail(err)
	}
	material := ""
	if has(&c, "material") {
		m, problem := material_named(s, arg_text(&c, "material"))
		complain(&c, problem)
		material = fmt.tprintf("mat=%s", m)
	}
	b := board_out(s, board)
	if b == nil {
		return fail("That board does not build yet.")
	}
	if b.custom_outline {
		return fail("This only fits rectangular boards for now. Give the board a size without outline shapes.")
	}
	if c.err != "" {
		return fail(c.err)
	}
	thick := f64(ecad.board_thickness(b))
	above, below := 0.0, 0.0
	for &x in b.comps {
		above = max(above, f64(x.bounds.max.z) - thick / 2)
		below = max(below, -thick / 2 - f64(x.bounds.min.z))
	}
	standoff := arg_num(&c, "standoff", max(4, math.ceil(below + 1)))
	if standoff < below {
		return failf("Parts reach %s mm below the board, so the standoffs must be at least %s mm.", n3(below), n3(below))
	}
	headroom := 4.0
	inner := [2]f64{f64(b.size.x) + 2 * gap, f64(b.size.y) + 2 * gap}
	outer := inner + 2 * wall
	floor_z := -thick / 2 - standoff
	base_z := floor_z - wall
	rim_z := thick / 2 + above + headroom
	height := rim_z - base_z
	inner_r := f64(b.radius) + gap if b.radius > 0 else 0
	outer_r := max(inner_r + wall, wall)
	openings := make([dynamic]Opening, 0, 8, context.temp_allocator)
	skipped := make([dynamic]string, 0, 4, context.temp_allocator)
	half := [2]f64{f64(b.size.x) / 2, f64(b.size.y) / 2}
	for &x in b.comps {
		if !is_connector(&x) {
			continue
		}
		lo, hi := [2]f64{f64(x.court[0].x), f64(x.court[0].y)}, [2]f64{f64(x.court[1].x), f64(x.court[1].y)}
		room := [4]f64{half.x - hi.x, half.x + lo.x, half.y - hi.y, half.y + lo.y}
		side := 0
		for v, i in room {
			if v < room[side] {
				side = i
			}
		}
		if room[side] > 4 {
			append(&skipped, x.name)
			continue
		}
		along := 1 if side < 2 else 0
		across := 1 - along
		tall := f64(x.bounds.max.z - x.bounds.min.z) + 1
		low := f64(x.bounds.min.z) - 0.5
		if x.side == .Top {
			low = max(low, thick / 2 - 0.5)
			tall = f64(x.bounds.max.z) + 0.5 - low
		}
		sign := 1.0 if side % 2 == 0 else -1.0
		o := Opening {
			comp = x.name,
		}
		o.size[along] = hi[along] - lo[along] + 1
		o.size[across] = wall + gap + 2
		o.size.z = tall
		o.at[along] = (hi[along] + lo[along]) / 2
		o.at[across] = sign * (half[across] + (gap + wall) / 2 + 0.5)
		o.at.z = low + tall / 2
		append(&openings, o)
	}
	src := strings.builder_make(context.temp_allocator)
	head := fmt.tprintf("(%s)", material) if material != "" else ""
	fmt.sbprintf(&src, "part %s%s {{\n subtract {{\n  union {{\n   subtract {{\n", name, head)
	fmt.sbprintf(&src, "    extrude(h=%s, at=[0, 0, %s]) {{ rect([%s, %s], r=%s) }}\n", n3(height), n3(base_z + height / 2), n3(outer.x), n3(outer.y), n3(outer_r))
	cavity := rim_z - floor_z + 1
	fmt.sbprintf(&src, "    extrude(h=%s, at=[0, 0, %s]) {{ rect([%s, %s], r=%s) }}\n   }}\n", n3(cavity), n3(floor_z + cavity / 2), n3(inner.x), n3(inner.y), n3(inner_r))
	posts := 0
	pilots := strings.builder_make(context.temp_allocator)
	for h in b.holes {
		pilot := f64(h.d) * 0.39
		post := max(f64(h.d) / 2 + 1.2, pilot + 1.2)
		fmt.sbprintf(&src, "   cylinder(r=%s, h=%s, at=[%s, %s, %s])\n", n3(post), n3(standoff + 0.2), n3(f64(h.at.x)), n3(f64(h.at.y)), n3(floor_z + standoff / 2 - 0.1))
		fmt.sbprintf(&pilots, "  cylinder(r=%s, h=%s, at=[%s, %s, %s])\n", n3(pilot), n3(standoff + 0.5), n3(f64(h.at.x)), n3(f64(h.at.y)), n3(floor_z + standoff / 2 + 0.25))
		posts += 1
	}
	if len(b.holes) == 0 {
		leg := min(6, f64(min(b.size.x, b.size.y)) / 6)
		for sign in ([4][2]f64{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}) {
			fmt.sbprintf(&src, "   box([%s, %s, %s], at=[%s, %s, %s])\n", n3(leg), n3(leg), n3(standoff + 0.2), n3(sign.x * (inner.x / 2 - leg / 2 + 0.1)), n3(sign.y * (inner.y / 2 - leg / 2 + 0.1)), n3(floor_z + standoff / 2 - 0.1))
		}
	}
	strings.write_string(&src, "  }\n")
	strings.write_string(&src, strings.to_string(pilots))
	for o in openings {
		fmt.sbprintf(&src, "  box([%s, %s, %s], at=[%s, %s, %s])\n", n3(o.size.x), n3(o.size.y), n3(o.size.z), n3(o.at.x), n3(o.at.y), n3(o.at.z))
	}
	strings.write_string(&src, " }\n}\n")
	lid_name := ""
	if lid {
		lid_name = unique_name(d, fmt.tprintf("%s_lid", name))
		lip := 3.0
		play := 0.2
		lip_wall := max(1.2, wall * 0.6)
		lip_out := inner - 2 * play
		lip_in := lip_out - 2 * lip_wall
		fmt.sbprintf(&src, "part %s%s {{\n union {{\n", lid_name, head)
		fmt.sbprintf(&src, "  extrude(h=%s, at=[0, 0, %s]) {{ rect([%s, %s], r=%s) }}\n", n3(wall), n3(rim_z + wall / 2), n3(outer.x), n3(outer.y), n3(outer_r))
		fmt.sbprintf(&src, "  subtract(at=[0, 0, %s]) {{\n   extrude(h=%s) {{ rect([%s, %s], r=%s) }}\n   extrude(h=%s) {{ rect([%s, %s], r=%s) }}\n  }}\n }}\n}}\n", n3(rim_z - lip / 2 + 0.1), n3(lip + 0.2), n3(lip_out.x), n3(lip_out.y), n3(max(0, inner_r - play)), n3(lip + 1), n3(lip_in.x), n3(lip_in.y), n3(max(0, inner_r - play - lip_wall)))
	}
	diags := make([dynamic]core.Diag, context.temp_allocator)
	first, ok := lang.parse_into(d, core.ROOT, strings.to_string(src), &diags)
	if !ok {
		return source_failure(strings.to_string(src), diags[:])
	}
	made := make([dynamic]core.Node_Id, 0, 2, context.temp_allocator)
	started := false
	for n := d.nodes[core.ROOT].first_child; n != core.NONE_NODE; n = d.nodes[n].next {
		started |= n == first
		if !started {
			continue
		}
		append(&made, n)
		for key in ([]core.Key{.At, .Rot}) {
			if e := core.get_prop(d, board, key); e != core.NONE_EXPR {
				core.set_prop(d, n, key, clone_expr(d, e))
			}
		}
	}
	choose_only(s, ..made[:])
	j := json_make()
	json_open(&j, '{')
	json_str(&j, "case", name)
	if lid {
		json_str(&j, "lid", lid_name)
	}
	json_vec(&j, "outside_mm", outer.x, outer.y, height + (wall if lid else 0))
	json_num(&j, "standoffs", f64(posts))
	json_num(&j, "standoff_mm", standoff)
	json_open(&j, '[', "openings")
	labels := make([]string, len(openings), context.temp_allocator)
	for o, i in openings {
		json_str(&j, "", o.comp)
		labels[i] = o.comp
	}
	json_close(&j, ']')
	json_open(&j, '[', "connectors_away_from_edges")
	for x in skipped {
		json_str(&j, "", x)
	}
	json_close(&j, ']')
	json_close(&j, '}')
	with := make([dynamic]string, 0, 4, context.temp_allocator)
	if lid {
		append(&with, "a lid")
	}
	if posts > 0 {
		append(&with, plural(posts, "standoff"))
	} else {
		append(&with, "corner ledges")
	}
	if len(openings) > 0 {
		append(&with, fmt.tprintf("%s for %s", "an opening" if len(openings) == 1 else "openings", list_text(labels, 6)))
	}
	return done(fmt.tprintf("Built %s around %s, %s mm outside, with %s.", name, display_name(d, board), fmt.tprintf("%s x %s x %s", n3(outer.x), n3(outer.y), n3(height + (wall if lid else 0))), list_text(with[:])), made[0], json_text(&j))
}
