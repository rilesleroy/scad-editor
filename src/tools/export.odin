package tools

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"
import "z:sdf"

TEXT_LIMIT :: 200_000

emit_file :: proc(s: ^core.Session, name: string, data: []u8) {
	st := state_of(s)
	append(&st.files, Export_File{strings.clone(name, st.allocator), slice.clone(data, st.allocator)})
}

finish_export :: proc(s: ^core.Session, what: string, text := "") -> core.Tool_Result {
	st := state_of(s)
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "files")
	names := make([]string, len(st.files), context.temp_allocator)
	for f, i in st.files {
		names[i] = f.name
		json_open(&j, '{')
		json_str(&j, "name", f.name)
		json_num(&j, "bytes", f64(len(f.data)))
		if st.sink != nil {
			path, ok := st.sink(st.sink_user, f.name, f.data)
			if !ok {
				return failf("I made %s but could not save it.", f.name)
			}
			if path != "" {
				names[i] = path
				json_str(&j, "path", path)
			}
		}
		json_close(&j, '}')
	}
	json_close(&j, ']')
	if text != "" && len(text) <= TEXT_LIMIT {
		json_str(&j, "text", text)
	}
	json_close(&j, '}')
	return answer(fmt.tprintf("Exported %s as %s.", what, list_text(names, 6)), json_text(&j))
}

export_mesh :: proc(p: ^core.Part_Out, quality: string) -> core.Mesh {
	target := 128
	switch quality {
	case "draft":
		target = 64
	case "fine":
		target = 256
	}
	return sdf.mesh_now(&p.tape, {cell = sdf.auto_cell(p.tape.bounds, target), threads = 1, max_triangles = 4_000_000})
}

exportable :: proc(s: ^core.Session, only: int) -> []int {
	out := make([dynamic]int, 0, 16, context.temp_allocator)
	for &p, i in s.scene.parts {
		if only >= 0 {
			if i == only && solid_part(&p) {
				append(&out, i)
			}
			continue
		}
		if p.kind == .Printed && !p.hidden && solid_part(&p) {
			append(&out, i)
		}
	}
	return out[:]
}

run_export :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result {
	c := begin(s, args)
	files_clear(state_of(s))
	format := arg_text(&c, "format")
	quality := arg_text(&c, "quality", "normal")
	base := arg_text(&c, "name", "model")
	if clean := to_identifier(base); clean != "" {
		base = clean
	} else {
		return failf("\"%s\" cannot be used as a file name.", base)
	}
	switch format {
	case "source":
		src := lang.print(c.d, context.temp_allocator)
		emit_file(s, fmt.tprintf("%s.z", base), transmute([]u8)src)
		return finish_export(s, "the source", src)
	case "bom":
		csv := ecad.bom_csv(s.scene, context.temp_allocator)
		emit_file(s, fmt.tprintf("%s_bom.csv", base), transmute([]u8)csv)
		return finish_export(s, "the parts list", csv)
	case "gerber", "drill":
		one := c
		if has(&c, "target") {
			one.args = {{"board", arg_text(&c, "target")}}
		}
		board := arg_board(&one)
		if one.err != "" {
			return fail(one.err)
		}
		b := board_out(s, board)
		if b == nil {
			return fail("That board does not build yet.")
		}
		return export_board(s, b, format == "gerber")
	}
	only := -1
	if has(&c, "target") {
		only = arg_part(&c, "target")
		if c.err != "" {
			return fail(c.err)
		}
	}
	if format == "urdf" {
		if only >= 0 {
			return fail("URDF describes the whole robot, so it takes no target.")
		}
		return export_urdf(s, base, quality)
	}
	list := exportable(s, only)
	if len(list) == 0 {
		return fail("There is no visible printed part to export.")
	}
	meshes := make([]core.Mesh, len(list), context.temp_allocator)
	defer for &m in meshes {
		core.mesh_destroy(&m)
	}
	triangles := 0
	for i, k in list {
		meshes[k] = export_mesh(&s.scene.parts[i], quality)
		triangles += len(meshes[k].indices) / 3
	}
	if triangles == 0 {
		return fail("The parts have no surface to export.")
	}
	if format == "3mf" {
		parts := make([]sdf.Export_Part, len(list), context.temp_allocator)
		for i, k in list {
			p := &s.scene.parts[i]
			color := core.Vec3{0.5, 0.5, 0.5}
			if int(p.material) < len(s.scene.materials) {
				color = s.scene.materials[p.material].color
			}
			parts[k] = {p.name, &meshes[k], p.xform, color}
		}
		data := sdf.write_3mf(parts, context.allocator)
		defer delete(data)
		emit_file(s, fmt.tprintf("%s.3mf", base), data)
		return finish_export(s, plural(len(list), "part"))
	}
	for i, k in list {
		p := &s.scene.parts[i]
		if len(meshes[k].indices) == 0 {
			continue
		}
		data := sdf.write_stl(&meshes[k], context.allocator)
		defer delete(data)
		emit_file(s, fmt.tprintf("%s.stl", p.name), data)
	}
	return finish_export(s, plural(len(list), "part"))
}

export_board :: proc(s: ^core.Session, b: ^core.Board_Out, copper: bool) -> core.Tool_Result {
	if !copper {
		text := ecad.drill(b, context.temp_allocator)
		emit_file(s, fmt.tprintf("%s.drl", b.name), transmute([]u8)text)
		return finish_export(s, fmt.tprintf("the drill file of %s", b.name), text)
	}
	layers := make([dynamic][2]string, 0, 16, context.temp_allocator)
	for i in 0 ..= bottom_layer(b) {
		word := layer_word(b, i)
		append(&layers, [2]string{word, fmt.tprintf("copper_%s", word)})
	}
	append(&layers, [2]string{"f.mask", "mask_top"}, [2]string{"b.mask", "mask_bottom"}, [2]string{"f.paste", "paste_top"}, [2]string{"b.paste", "paste_bottom"}, [2]string{"f.silk", "silk_top"}, [2]string{"b.silk", "silk_bottom"}, [2]string{"outline", "outline"})
	for layer in layers {
		text := ecad.gerber(b, layer[0], context.temp_allocator)
		if text != "" {
			emit_file(s, fmt.tprintf("%s-%s.gbr", b.name, layer[1]), transmute([]u8)text)
		}
	}
	drill := ecad.drill(b, context.temp_allocator)
	emit_file(s, fmt.tprintf("%s.drl", b.name), transmute([]u8)drill)
	return finish_export(s, fmt.tprintf("the board files of %s", b.name))
}

Pose :: matrix[4, 4]f64

to_pose :: proc(m: core.Mat4) -> (p: Pose) {
	for r in 0 ..< 4 {
		for k in 0 ..< 4 {
			p[r, k] = f64(m[r, k])
		}
	}
	return
}

joint_motion :: proc(j: ^core.Joint_Out) -> Pose {
	axis := linalg.normalize([3]f64{f64(j.axis.x), f64(j.axis.y), f64(j.axis.z)})
	origin := [3]f64{f64(j.origin.x), f64(j.origin.y), f64(j.origin.z)}
	switch j.type {
	case .Fixed:
	case .Prismatic:
		return linalg.matrix4_translate_f64(axis * f64(j.value))
	case .Revolute, .Continuous:
		return linalg.matrix4_translate_f64(origin) * linalg.matrix4_rotate_f64(f64(j.value), axis) * linalg.matrix4_translate_f64(-origin)
	}
	return 1
}

part_motion :: proc(scene: ^core.Scene, part: int) -> Pose {
	m := Pose(1)
	at := part
	for _ in 0 ..< len(scene.joints) + 1 {
		k := scene.parts[at].joint
		if k < 0 {
			break
		}
		m = joint_motion(&scene.joints[k]) * m
		at = scene.joints[k].parent
		if at < 0 {
			break
		}
	}
	return m
}

rest_pose :: proc(scene: ^core.Scene, part: int) -> Pose {
	return linalg.matrix4_inverse_f64(part_motion(scene, part)) * to_pose(scene.parts[part].xform)
}

link_origin :: proc(scene: ^core.Scene, part: int) -> [3]f64 {
	k := scene.parts[part].joint
	if k < 0 {
		return {}
	}
	o := scene.joints[k].origin
	return {f64(o.x), f64(o.y), f64(o.z)}
}

metres :: proc(v: [3]f64) -> string {
	m: [3]f64
	for x, i in v {
		m[i] = math.round(x * 1e4) / 1e7
	}
	return fmt.tprintf("%s %s %s", urdf_number(m.x), urdf_number(m.y), urdf_number(m.z))
}

urdf_number :: proc(v: f64) -> string {
	if abs(v) < 1e-15 {
		return "0"
	}
	if abs(v) < 0.1 {
		return number_text(v)
	}
	return strings.trim_right(strings.trim_right(fmt.tprintf("%.6f", v), "0"), ".")
}

scaling :: proc(v: f64) -> matrix[3, 3]f64 {
	return matrix[3, 3]f64{
		v, 0, 0,
		0, v, 0,
		0, 0, v,
	}
}

urdf_link :: proc(s: ^core.Session, b: ^strings.Builder, part: int) {
	scene := s.scene
	origin := link_origin(scene, part)
	p := &scene.parts[part]
	fmt.sbprintf(b, "  <link name=\"%s\">\n", p.name)
	mass: f64
	moment: [3]f64
	inertia: matrix[3, 3]f64
	Member :: struct {
		m:      f64,
		center: [3]f64,
		i:      matrix[3, 3]f64,
	}
	list := make([dynamic]Member, 0, 8, context.temp_allocator)
	members := members_of(scene, part)
	root_rest := rest_pose(scene, part)
	for k in members {
		q := &scene.parts[k]
		e := part_measure(s, q)
		grams := part_grams(s, q)
		if grams <= 0 {
			continue
		}
		rest := root_rest
		if k != part {
			rest = root_rest * linalg.matrix4_inverse_f64(to_pose(scene.boards[p.board].xform)) * to_pose(q.xform)
		}
		at := rest * [4]f64{e.center.x, e.center.y, e.center.z, 1}
		rot := matrix[3, 3]f64{
			rest[0, 0], rest[0, 1], rest[0, 2],
			rest[1, 0], rest[1, 1], rest[1, 2],
			rest[2, 0], rest[2, 1], rest[2, 2],
		}
		f := grams / max(e.volume, 1e-12)
		local := matrix[3, 3]f64{
			e.inertia[0], e.inertia[3], e.inertia[4],
			e.inertia[3], e.inertia[1], e.inertia[5],
			e.inertia[4], e.inertia[5], e.inertia[2],
		} * scaling(f)
		append(&list, Member{grams, at.xyz - origin, rot * local * linalg.transpose(rot)})
		mass += grams
		moment += (at.xyz - origin) * grams
	}
	if mass > 0 {
		center := moment / mass
		for x in list {
			r := x.center - center
			rr := linalg.dot(r, r)
			shift := matrix[3, 3]f64{
				rr - r.x * r.x, -r.x * r.y, -r.x * r.z,
				-r.x * r.y, rr - r.y * r.y, -r.y * r.z,
				-r.x * r.z, -r.y * r.z, rr - r.z * r.z,
			} * scaling(x.m)
			inertia += x.i + shift
		}
		k := 1e-9
		dust := (inertia[0, 0] + inertia[1, 1] + inertia[2, 2]) * 1e-6
		for r in 0 ..< 3 {
			for q in 0 ..< 3 {
				if abs(inertia[r, q]) < dust {
					inertia[r, q] = 0
				}
			}
		}
		fmt.sbprintf(b, "    <inertial>\n      <origin xyz=\"%s\" rpy=\"0 0 0\"/>\n      <mass value=\"%s\"/>\n", metres(center), urdf_number(mass / 1000))
		fmt.sbprintf(b, "      <inertia ixx=\"%s\" ixy=\"%s\" ixz=\"%s\" iyy=\"%s\" iyz=\"%s\" izz=\"%s\"/>\n    </inertial>\n", urdf_number(inertia[0, 0] * k), urdf_number(inertia[0, 1] * k), urdf_number(inertia[0, 2] * k), urdf_number(inertia[1, 1] * k), urdf_number(inertia[1, 2] * k), urdf_number(inertia[2, 2] * k))
	}
	if solid_part(p) {
		scale := linalg.length([3]f64{root_rest[0, 0], root_rest[1, 0], root_rest[2, 0]})
		rot := matrix[3, 3]f64{
			root_rest[0, 0], root_rest[0, 1], root_rest[0, 2],
			root_rest[1, 0], root_rest[1, 1], root_rest[1, 2],
			root_rest[2, 0], root_rest[2, 1], root_rest[2, 2],
		}
		if scale > 0 {
			rot = rot * scaling(1 / scale)
		}
		rpy := rotation_angles(rot) * math.RAD_PER_DEG
		for &v in rpy {
			v = math.round(v * 1e7) / 1e7
		}
		at := [3]f64{root_rest[0, 3], root_rest[1, 3], root_rest[2, 3]} - origin
		place := fmt.tprintf("xyz=\"%s\" rpy=\"%s %s %s\"", metres(at), urdf_number(rpy.x), urdf_number(rpy.y), urdf_number(rpy.z))
		unit := urdf_number(0.001 * scale)
		color := core.Vec3{0.5, 0.5, 0.5}
		word := "default"
		if int(p.material) < len(scene.materials) {
			color = scene.materials[p.material].color
			word = scene.materials[p.material].name
		}
		geometry := fmt.tprintf("      <origin %s/>\n      <geometry><mesh filename=\"%s.stl\" scale=\"%s %s %s\"/></geometry>\n", place, p.name, unit, unit, unit)
		fmt.sbprintf(b, "    <visual>\n%s      <material name=\"%s\"><color rgba=\"%s %s %s 1\"/></material>\n    </visual>\n", geometry, word, n3(f64(color.x)), n3(f64(color.y)), n3(f64(color.z)))
		fmt.sbprintf(b, "    <collision>\n%s    </collision>\n", geometry)
	}
	strings.write_string(b, "  </link>\n")
}

export_urdf :: proc(s: ^core.Session, base, quality: string) -> core.Tool_Result {
	scene := s.scene
	links := make([dynamic]int, 0, 16, context.temp_allocator)
	roots := make([dynamic]int, 0, 4, context.temp_allocator)
	for &p, i in scene.parts {
		if p.kind == .Component || !solid_part(&p) {
			continue
		}
		append(&links, i)
		if p.joint < 0 || scene.joints[p.joint].parent < 0 {
			append(&roots, i)
		}
	}
	if len(links) == 0 {
		return fail("There are no parts to put in a robot description.")
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "<?xml version=\"1.0\"?>\n<robot name=\"%s\">\n", base)
	world := ""
	if len(roots) > 1 {
		world = "base_link"
		for part_named(scene, world) >= 0 {
			world = strings.concatenate({world, "_"}, context.temp_allocator)
		}
		fmt.sbprintf(&b, "  <link name=\"%s\"/>\n", world)
	}
	for i in links {
		urdf_link(s, &b, i)
	}
	if world != "" {
		for i in roots {
			at := link_origin(scene, i)
			fmt.sbprintf(&b, "  <joint name=\"%s_mount\" type=\"fixed\">\n    <origin xyz=\"%s\" rpy=\"0 0 0\"/>\n    <parent link=\"%s\"/>\n    <child link=\"%s\"/>\n  </joint>\n", scene.parts[i].name, metres(at), world, scene.parts[i].name)
		}
	}
	joints := 0
	for &j in scene.joints {
		if j.parent < 0 || j.child < 0 {
			continue
		}
		joints += 1
		at := link_origin(scene, j.child) - link_origin(scene, j.parent)
		type := lower(fmt.tprint(j.type))
		fmt.sbprintf(&b, "  <joint name=\"%s\" type=\"%s\">\n    <origin xyz=\"%s\" rpy=\"0 0 0\"/>\n    <parent link=\"%s\"/>\n    <child link=\"%s\"/>\n", j.name, type, metres(at), scene.parts[j.parent].name, scene.parts[j.child].name)
		if j.type != .Fixed {
			axis := linalg.normalize([3]f64{f64(j.axis.x), f64(j.axis.y), f64(j.axis.z)})
			fmt.sbprintf(&b, "    <axis xyz=\"%s %s %s\"/>\n", number_text(tidy(axis.x)), number_text(tidy(axis.y)), number_text(tidy(axis.z)))
		}
		if j.type == .Revolute || j.type == .Prismatic {
			k := 0.001 if j.type == .Prismatic else 1.0
			fmt.sbprintf(&b, "    <limit lower=\"%s\" upper=\"%s\" effort=\"10\" velocity=\"3.14\"/>\n", urdf_number(f64(j.min) * k), urdf_number(f64(j.max) * k))
		}
		strings.write_string(&b, "  </joint>\n")
	}
	strings.write_string(&b, "</robot>\n")
	text := strings.to_string(b)
	emit_file(s, fmt.tprintf("%s.urdf", base), transmute([]u8)text)
	for i in links {
		m := export_mesh(&scene.parts[i], quality)
		defer core.mesh_destroy(&m)
		data := sdf.write_stl(&m, context.allocator)
		defer delete(data)
		emit_file(s, fmt.tprintf("%s.stl", scene.parts[i].name), data)
	}
	return finish_export(s, fmt.tprintf("the robot with %s and %s", plural(len(links), "link"), plural(joints, "joint")), text)
}
