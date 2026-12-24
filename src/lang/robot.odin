package lang

import "core:math"
import "core:math/linalg"
import "z:core"

@(private)
joint_out :: proc(e: ^Eval, id: core.Node_Id, f: ^Frame, ctx: ^Ctx) {
	n := &e.d.nodes[id]
	world := xform_mul(e.b.world, f.xf)
	out := core.Joint_Out {
		name   = unique_name(e, name_text(e, n.name), joint_taken),
		node   = id,
		parent = -1,
		child  = -1,
		origin = core.Vec3{f32(world.pos.x), f32(world.pos.y), f32(world.pos.z)},
		axis   = {0, 0, 1},
	}
	kind := name_text(e, get_name(e, id, .Type))
	switch kind {
	case "fixed", "":
		out.type = .Fixed
	case "revolute":
		out.type = .Revolute
	case "prismatic":
		out.type = .Prismatic
	case "continuous":
		out.type = .Continuous
	case:
		fail(e, "type", "unknown joint type '%s'; use %s", kind, field_ptr(.Joint, .Type).options)
	}
	if out.type != .Fixed || has(e, id, .Axis) {
		if axis, ok := get_axis(e, id); ok {
			turned := world.rot * axis
			out.axis = {f32(turned.x), f32(turned.y), f32(turned.z)}
		}
	}
	lo, hi, value := get_number(e, id, .Min), get_number(e, id, .Max), get_number(e, id, .Value)
	if lo > hi {
		e.field = .Min
		fail(e, "range", "min is above max")
		lo, hi = hi, lo
	}
	if (out.type == .Revolute || out.type == .Prismatic) && (value < lo || value > hi) {
		e.field = .Value
		say(e, .Warning, "range", "value %v is outside %v to %v", value, lo, hi)
		value = clamp(value, lo, hi)
	}
	unit := 1.0 if out.type == .Prismatic else math.RAD_PER_DEG
	out.min, out.max, out.value = f32(lo * unit), f32(hi * unit), f32(value * unit)
	a, b := get_name(e, id, .A), get_name(e, id, .B)
	append(&e.joint_refs, Joint_Ref{a, b, ctx.scope, len(e.scene.parts)})
	append(&e.scene.joints, out)
}

@(private)
joint_taken :: proc(e: ^Eval, name: string) -> bool {
	for j in e.scene.joints {
		if j.name == name {
			return true
		}
	}
	return false
}

@(private)
find_part :: proc(e: ^Eval, name: core.Str_Id, scope, parts: int) -> int {
	if name == core.NONE_STR {
		return -1
	}
	before, after := -1, -1
	for r, i in e.part_refs {
		if r.name != name {
			continue
		}
		if r.scope == scope {
			return i
		}
		if i < parts {
			before = i
		} else if after < 0 {
			after = i
		}
	}
	if before >= 0 {
		return before
	}
	if after >= 0 {
		return after
	}
	text := name_text(e, name)
	for p, i in e.scene.parts {
		if p.name == text {
			return i
		}
	}
	return -1
}

@(private)
unknown_part :: proc(e: ^Eval, text: string) {
	if core.find_named(e.d, text, .Part) != core.NONE_NODE && !e.halted {
		id := core.find_named(e.d, text, .Part)
		if name_text(e, e.d.nodes[id].name) == text {
			fail(e, "unknown", "part '%s' has no geometry", text)
			return
		}
	}
	c := closest_make(text)
	for p in e.scene.parts {
		closest_try(&c, p.name)
	}
	if c.best != "" {
		fail(e, "unknown", "there is no part '%s'; did you mean '%s'?", text, c.best)
	} else {
		fail(e, "unknown", "there is no part '%s'", text)
	}
}

@(private)
Pose :: struct {
	rot:   Rot,
	pos:   V3,
	state: Global_State,
}

@(private)
resolve_joints :: proc(e: ^Eval) {
	s := e.scene
	if len(s.joints) == 0 {
		return
	}
	for &j, i in s.joints {
		r := e.joint_refs[i]
		e.node = j.node
		for key, side in ([2]core.Key{.A, .B}) {
			name := r.a if side == 0 else r.b
			index := find_part(e, name, r.scope, r.parts)
			e.field = key
			if index < 0 && name != core.NONE_STR {
				unknown_part(e, name_text(e, name))
			}
			if side == 0 {
				j.parent = index
			} else {
				j.child = index
			}
		}
		if j.child < 0 {
			continue
		}
		e.field = .B
		if j.child == j.parent {
			fail(e, "joint", "a joint needs two different parts")
			j.parent = -1
			continue
		}
		if s.parts[j.child].joint >= 0 {
			fail(e, "joint", "part '%s' already moves with joint '%s'", s.parts[j.child].name, s.joints[s.parts[j.child].joint].name)
			continue
		}
		s.parts[j.child].joint = i
	}
	poses := make([]Pose, len(s.parts), e.arena)
	chain := make([]int, len(s.parts), e.arena)
	for i in 0 ..< len(s.parts) {
		depth := 0
		at := i
		for at >= 0 && poses[at].state == .Waiting {
			poses[at].state = .Running
			chain[depth] = at
			depth += 1
			joint := s.parts[at].joint
			at = s.joints[joint].parent if joint >= 0 else -1
		}
		base := Pose {
			rot = IDENTITY,
		}
		if at >= 0 {
			if poses[at].state == .Running {
				e.node = s.joints[s.parts[at].joint].node
				e.field = .None
				fail(e, "joint", "these joints form a loop")
				s.parts[at].joint = -1
			} else {
				base = poses[at]
			}
		}
		for k := depth - 1; k >= 0; k -= 1 {
			part := chain[k]
			if s.parts[part].joint >= 0 {
				base = joint_pose(base, s.joints[s.parts[part].joint])
			} else {
				base = {
					rot = IDENTITY,
				}
			}
			base.state = .Done
			poses[part] = base
		}
	}
	for &p, i in s.parts {
		if p.joint < 0 {
			continue
		}
		move := xform_mat4({poses[i].rot, poses[i].pos, 1, true})
		p.xform = move * p.xform
		if p.board >= 0 {
			s.boards[p.board].xform = p.xform
		}
	}
}

@(private)
joint_pose :: proc(base: Pose, j: core.Joint_Out) -> Pose {
	origin := V3{f64(j.origin.x), f64(j.origin.y), f64(j.origin.z)}
	axis := V3{f64(j.axis.x), f64(j.axis.y), f64(j.axis.z)}
	rot := IDENTITY
	pos: V3
	switch j.type {
	case .Fixed:
	case .Prismatic:
		pos = axis * f64(j.value)
	case .Revolute, .Continuous:
		rot = rotation_about(linalg.normalize(axis), f64(j.value))
		pos = origin - rot * origin
	}
	return {base.rot * rot, base.pos + base.rot * pos, .Done}
}

@(private)
check_out :: proc(e: ^Eval, id: core.Node_Id, ctx: ^Ctx) {
	if e.quiet > 0 {
		return
	}
	expr := core.get_prop(e.d, id, .Cond)
	e.field = .Cond
	if expr == core.NONE_EXPR {
		fail(e, "missing", "check needs a condition such as mass(case) < 50")
		return
	}
	check_split(e, id, expr)
}

@(private)
check_split :: proc(e: ^Eval, id: core.Node_Id, expr: core.Expr_Id) {
	x := e.d.exprs[expr]
	if x.op == .And {
		check_split(e, id, x.a)
		check_split(e, id, x.b)
		return
	}
	name := e.d.nodes[id].name
	out := core.Check_Out {
		name = keep(e, name_text(e, name)) if name != core.NONE_STR else print_expr(e.d, expr, e.arena),
		node = id,
		op   = x.op,
	}
	#partial switch x.op {
	case .Lt, .Le, .Gt, .Ge, .Eq, .Ne:
		ok_l, ok_r: bool
		out.lhs, ok_l = check_term(e, x.a)
		out.rhs, ok_r = check_term(e, x.b)
		if !ok_l || !ok_r {
			return
		}
	case:
		if has_query(e, expr) {
			fail(e, "check", "a check compares two values, joined with && when there are several")
			return
		}
		v, ok := number_of(e, expr)
		if !ok {
			return
		}
		out.op = .Ne
		out.lhs.constant = v
	}
	if out.lhs.fn == .None && out.rhs.fn == .None {
		out.done = true
		out.got, out.want = out.lhs.constant, out.rhs.constant
		v := binary_value(e, out.op, number_value(out.got), number_value(out.want))
		out.pass = v.num != 0
	}
	append(&e.scene.checks, out)
}

@(private)
has_query :: proc(e: ^Eval, id: core.Expr_Id) -> bool {
	if id == core.NONE_EXPR {
		return false
	}
	x := e.d.exprs[id]
	if x.op == .Call {
		name := name_text(e, x.str)
		if word_find(hash_text(name), name).query != .None {
			return true
		}
		for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
			if has_query(e, c) {
				return true
			}
		}
		return false
	}
	#partial switch x.op {
	case .Num, .Str, .Bool, .Ident, .Pin, .Vec, .None:
		return false
	}
	return has_query(e, x.a) || has_query(e, x.b) || has_query(e, x.c)
}

@(private)
check_term :: proc(e: ^Eval, id: core.Expr_Id) -> (t: core.Check_Term, ok: bool) {
	x := e.d.exprs[id]
	if x.op == .Call {
		word := name_text(e, x.str)
		t.fn = word_find(hash_text(word), word).query
	}
	if t.fn == .None {
		if has_query(e, id) {
			fail(e, "check", "compare a query such as mass(case) directly with a value")
			return
		}
		t.constant, ok = number_of(e, id)
		return
	}
	names: [2]string
	count := 0
	for c := x.a; c != core.NONE_EXPR; c = e.d.exprs[c].next {
		if count < 2 {
			names[count] = query_name(e, c) or_return
		}
		count += 1
	}
	want := 2 if t.fn == .Gap || t.fn == .Overlap else 1
	if count != want {
		fail(e, "arguments", "%s() takes %d name%s", QUERY_WORDS[t.fn], want, "" if want == 1 else "s")
		return
	}
	t.a, t.b = names[0], names[1]
	return t, true
}

@(private)
query_name :: proc(e: ^Eval, id: core.Expr_Id) -> (string, bool) {
	x := e.d.exprs[id]
	#partial switch x.op {
	case .Ident:
		v, bound := lookup(e, x.str)
		if bound && (v.tag == .Text || v.tag == .Word) {
			return keep(e, name_text(e, v.text)), true
		}
		return keep(e, name_text(e, x.str)), true
	case .Str:
		return keep(e, name_text(e, x.str)), true
	case .Pin:
		return print_expr(e.d, id, e.arena), true
	}
	fail(e, "check", "queries take part, board or net names")
	return "", false
}

@(private)
verify_checks :: proc(e: ^Eval) {
	for c in e.scene.checks {
		e.node = c.node
		e.field = .Cond
		for t in ([2]core.Check_Term{c.lhs, c.rhs}) {
			switch t.fn {
			case .None:
			case .Gap, .Overlap:
				verify_part(e, t.a)
				verify_part(e, t.b)
			case .Volume, .Mass, .Area, .Size_X, .Size_Y, .Size_Z:
				verify_part(e, t.a)
			case .Drc_Errors:
				found := false
				for b in e.scene.boards {
					found ||= b.name == t.a
				}
				if !found {
					fail(e, "unknown", "there is no board '%s'", t.a)
				}
			case .Voltage:
				found := false
				for b in e.scene.boards {
					for n in b.nets {
						found ||= n.name == t.a
					}
					for p in b.probes {
						found ||= p.name == t.a
					}
				}
				if !found {
					fail(e, "unknown", "there is no net or probe '%s'", t.a)
				}
			}
		}
	}
}

@(private)
verify_part :: proc(e: ^Eval, name: string) {
	for p in e.scene.parts {
		if p.name == name {
			return
		}
	}
	for b in e.scene.boards {
		for c in b.comps {
			if c.name == name {
				return
			}
		}
	}
	unknown_part(e, name)
}
