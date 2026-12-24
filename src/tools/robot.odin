package tools

import "core:fmt"
import "z:core"
import "z:lang"

run_add_part :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, "part1")), "part")
	if err != "" {
		return fail(err)
	}
	loose := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	if arg_bool(&c, "wrap") {
		if has(&c, "target") {
			id := arg_node(&c, "target", PLACED)
			append(&loose, id)
		} else {
			append(&loose, ..geometry_children(d, core.ROOT))
		}
		if c.err != "" {
			return fail(c.err)
		}
		if len(loose) == 0 {
			return fail("There are no loose shapes to wrap into a part.")
		}
	} else if has(&c, "target") {
		return fail("target only applies with wrap set to true.")
	}
	before := core.NONE_NODE
	if len(loose) > 0 && d.nodes[loose[0]].parent == core.ROOT {
		before = loose[0]
	}
	id := insert_node(d, core.ROOT, .Part, name, before)
	for x in loose {
		relocate(d, x, id)
	}
	put_material(&c, id)
	put(&c, id, .Color, "color")
	put(&c, id, .Buy, "buy")
	put_place(&c, id)
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, id)
	if len(loose) > 0 {
		return node_result(s, fmt.tprintf("Made the part %s from %s.", name, plural(len(loose), "shape")), id)
	}
	return node_result(s, fmt.tprintf("Added an empty part called %s.", name), id)
}

joint_parent_of :: proc(d: ^core.Document, part: string) -> (core.Node_Id, string) {
	for j in nodes_of(d, core.ROOT, {.Joint}) {
		if prop_word(d, j, .B) == part {
			return j, prop_word(d, j, .A)
		}
	}
	return core.NONE_NODE, ""
}

joint_unit :: proc(type: string) -> string {
	return "mm" if type == "prismatic" else "degrees"
}

run_add_joint :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	type := arg_text(&c, "type", "revolute")
	a, first := resolve_ref(s, arg_text(&c, "a"), {.Part, .Board})
	b, second := resolve_ref(s, arg_text(&c, "b"), {.Part, .Board})
	complain(&c, first)
	complain(&c, second)
	if c.err != "" {
		return fail(c.err)
	}
	if a == b {
		return failf("%s cannot be joined to itself.", capital(display_name(d, a)))
	}
	parent, child := name_of(d, a), name_of(d, b)
	if j, holder := joint_parent_of(d, child); j != core.NONE_NODE {
		return failf("%s already hangs from %s by the joint %s. A part can have only one parent, so delete that joint first or swap a and b.", child, holder, name_of(d, j))
	}
	up := parent
	for _ in 0 ..< 1000 {
		_, holder := joint_parent_of(d, up)
		if holder == "" {
			break
		}
		if holder == child {
			return failf("%s already carries %s, so this joint would close a loop. Swap a and b.", child, parent)
		}
		up = holder
	}
	name, err := fresh_name(d, arg_text(&c, "name", unique_name(d, fmt.tprintf("%s_joint", child))), "joint")
	if err != "" {
		return fail(err)
	}
	id := core.add_node(d, core.ROOT, .Joint, name)
	core.set_prop(d, id, .Type, core.ident(d, type))
	core.set_prop(d, id, .A, name_expr(d, parent))
	core.set_prop(d, id, .B, name_expr(d, child))
	if has(&c, "axis") {
		if arg_vec(&c, "axis") == {} {
			return fail("The joint axis must not be zero.")
		}
		put(&c, id, .Axis, "axis")
	} else {
		core.set_prop(d, id, .Axis, core.vec(d, 0, 0, 1))
	}
	put(&c, id, .At, "at")
	low, _ := core_default(.Joint, .Min)
	high, _ := core_default(.Joint, .Max)
	if type == "prismatic" {
		low, high = 0, 50
	}
	limited := type == "revolute" || type == "prismatic"
	if !limited && (has(&c, "min") || has(&c, "max")) {
		return failf("%s joint has no limits.", capital(article(type)))
	}
	if limited {
		low, high = arg_num(&c, "min", min(low, arg_num(&c, "max", high))), arg_num(&c, "max", max(high, arg_num(&c, "min", low)))
		if low > high {
			return failf("The lower limit %s is above the upper limit %s.", number_text(low), number_text(high))
		}
		core.set_prop(d, id, .Min, core.num(d, low))
		core.set_prop(d, id, .Max, core.num(d, high))
	}
	if has(&c, "value") {
		v := arg_num(&c, "value")
		if type == "fixed" && v != 0 {
			return fail("A fixed joint cannot have a position.")
		}
		if limited && (v < low || v > high) {
			return failf("The position %s is outside %s to %s %s.", number_text(v), number_text(low), number_text(high), joint_unit(type))
		}
		core.set_prop(d, id, .Value, core.num(d, v))
	}
	if c.err != "" {
		return fail(c.err)
	}
	choose_only(s, id)
	range := fmt.tprintf(", from %s to %s %s", number_text(low), number_text(high), joint_unit(type)) if limited else ""
	return node_result(s, fmt.tprintf("Joined %s to %s with a %s joint called %s%s.", child, parent, type, name, range), id)
}

run_pose_joint :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	d := c.d
	joint := core.NONE_NODE
	if has(&c, "joint") {
		id, err := resolve_ref(s, arg_text(&c, "joint"), {.Joint})
		if err != "" {
			part, missed := resolve_ref(s, arg_text(&c, "joint"), {.Part})
			if missed == "" {
				id, _ = joint_parent_of(d, name_of(d, part))
				if id != core.NONE_NODE {
					err = ""
				}
			}
		}
		complain(&c, err)
		joint = id
	} else {
		joint = arg_node(&c, "joint", {.Joint})
	}
	if c.err != "" {
		return fail(c.err)
	}
	v := arg_num(&c, "value")
	name := name_of(d, joint)
	type := prop_word(d, joint, .Type)
	if type == "fixed" {
		return failf("%s is a fixed joint, so it cannot move.", name)
	}
	if type != "continuous" {
		low, a := prop_num(d, joint, .Min)
		high, b := prop_num(d, joint, .Max)
		if a && b && (v < low || v > high) {
			return failf("%s moves from %s to %s %s, so it cannot reach %s.", name, number_text(low), number_text(high), joint_unit(type), number_text(v))
		}
	}
	if c.err != "" {
		return fail(c.err)
	}
	raw, _ := core.arg_get(args, "value")
	core.set_prop(d, joint, .Value, value_expr(&c, "value", .Number, raw))
	return node_result(s, fmt.tprintf("Moved %s to %s %s.", name, lang.print_expr(d, core.get_prop(d, joint, .Value), context.temp_allocator), joint_unit(type)), joint)
}
