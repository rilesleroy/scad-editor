package app

import "core:math"
import "core:math/linalg"
import "z:core"
import "z:gfx"
import "z:sdf"

Pick :: struct {
	hit:  bool,
	part: int,
	node: core.Node_Id,
	at:   core.Vec3,
	dist: f32,
}

Section :: struct {
	on:   bool,
	axis: int,
	flip: bool,
	at:   f32,
}

section_plane :: proc(s: Section) -> (plane: core.Vec4) {
	side: f32 = -1 if s.flip else 1
	plane[s.axis] = side
	plane.w = s.at * side
	return
}

clip_to_section :: proc(s: Section, origin, dir: core.Vec3) -> (from, to: f32) {
	to = math.F32_MAX
	if !s.on {
		return
	}
	plane := section_plane(s)
	above := linalg.dot(plane.xyz, origin) - plane.w
	slope := linalg.dot(plane.xyz, dir)
	if above > 0 {
		if slope >= -1e-9 {
			return 0, -1
		}
		return -above / slope, to
	}
	if slope > 1e-9 {
		to = -above / slope
	}
	return
}

ray_box :: proc(b: core.Aabb, origin, dir: core.Vec3) -> (near: f32, hit: bool) {
	lo, hi := f32(0), f32(math.F32_MAX)
	for i in 0 ..< 3 {
		if abs(dir[i]) < 1e-12 {
			if origin[i] < b.min[i] || origin[i] > b.max[i] {
				return 0, false
			}
			continue
		}
		a := (b.min[i] - origin[i]) / dir[i]
		c := (b.max[i] - origin[i]) / dir[i]
		lo = max(lo, min(a, c))
		hi = min(hi, max(a, c))
	}
	return lo, lo <= hi
}

pick_ray :: proc(scene: ^core.Scene, poses: []core.Mat4, shown: []bool, section: Section, origin, dir: core.Vec3) -> (best: Pick) {
	best.part = -1
	best.dist = math.F32_MAX
	if scene == nil {
		return
	}
	from, to := clip_to_section(section, origin, dir)
	if from > to {
		return
	}
	start := origin + dir * from
	for &p, i in scene.parts {
		if len(p.tape.instrs) == 0 || (i < len(shown) && !shown[i]) {
			continue
		}
		m := poses[i] if i < len(poses) else p.xform
		back := linalg.inverse(m)
		o := (back * core.Vec4{start.x, start.y, start.z, 1}).xyz
		d := (back * core.Vec4{dir.x, dir.y, dir.z, 0}).xyz
		stretch := linalg.length(d)
		if !(stretch > 1e-12) {
			continue
		}
		near, touches := ray_box(p.tape.bounds, o, d)
		if !touches || near + from >= best.dist {
			continue
		}
		hit, local := sdf.raycast(&p.tape, o, d, 1e7)
		if !hit {
			continue
		}
		dist := from + local / stretch
		if dist >= best.dist || dist > to {
			continue
		}
		best = {
			hit  = true,
			part = i,
			at   = origin + dir * dist,
			dist = dist,
		}
	}
	if best.hit {
		p := &scene.parts[best.part]
		m := poses[best.part] if best.part < len(poses) else p.xform
		local := (linalg.inverse(m) * core.Vec4{best.at.x, best.at.y, best.at.z, 1}).xyz
		_, _, best.node = sdf.eval_label(&p.tape, local)
		if best.node == core.NONE_NODE {
			best.node = p.node
		}
	}
	return
}

pick_point :: proc(scene: ^core.Scene, poses: []core.Mat4, shown: []bool, section: Section, camera: core.Camera, rect: core.Vec4, point: core.Vec2) -> Pick {
	origin, dir := gfx.camera_ray(camera, rect, point)
	if camera.ortho {
		origin -= dir * camera.distance * 50
	}
	return pick_ray(scene, poses, shown, section, origin, dir)
}

pose_parts :: proc(scene: ^core.Scene, joint: core.Node_Id, value: f32, out: ^[dynamic]core.Mat4) {
	clear(out)
	if scene == nil {
		return
	}
	resize(out, len(scene.parts))
	for &p, i in scene.parts {
		out[i] = p.xform
	}
	if joint == core.NONE_NODE {
		return
	}
	for &p, i in scene.parts {
		at := i
		if p.kind == .Component {
			for &q, k in scene.parts {
				if q.kind == .Board && q.board == p.board {
					at = k
				}
			}
		}
		old, new, moved := frames_of(scene, at, joint, value)
		if moved {
			out[i] = new * linalg.inverse(old) * p.xform
		}
	}
}

frames_of :: proc(scene: ^core.Scene, part: int, joint: core.Node_Id, value: f32) -> (old, new: core.Mat4, moved: bool) {
	old, new = core.Mat4(1), core.Mat4(1)
	at := part
	for _ in 0 ..= len(scene.joints) {
		if at < 0 || at >= len(scene.parts) {
			return
		}
		k := scene.parts[at].joint
		if k < 0 || k >= len(scene.joints) {
			return
		}
		j := &scene.joints[k]
		was := joint_motion(j, j.value)
		old = was * old
		if j.node == joint {
			new = joint_motion(j, value) * new
			moved = true
		} else {
			new = was * new
		}
		at = j.parent
	}
	return
}

joint_motion :: proc(j: ^core.Joint_Out, value: f32) -> core.Mat4 {
	axis := linalg.normalize0(j.axis)
	switch j.type {
	case .Fixed:
	case .Prismatic:
		return linalg.matrix4_translate(j.axis * value)
	case .Revolute, .Continuous:
		return linalg.matrix4_translate(j.origin) * linalg.matrix4_rotate(value, axis) * linalg.matrix4_translate(-j.origin)
	}
	return core.Mat4(1)
}

part_bounds :: proc(scene: ^core.Scene, poses: []core.Mat4, shown: []bool, only: int) -> core.Aabb {
	out := core.EMPTY_AABB
	if scene == nil {
		return out
	}
	for &p, i in scene.parts {
		if len(p.tape.instrs) == 0 || (only >= 0 && i != only) || (i < len(shown) && !shown[i]) {
			continue
		}
		m := poses[i] if i < len(poses) else p.xform
		out = core.aabb_union(out, core.aabb_transform(p.tape.bounds, m))
	}
	return out
}
