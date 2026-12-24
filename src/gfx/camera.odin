package gfx

import "core:math"
import "core:math/linalg"
import "z:core"

DEFAULT_FOV :: f32(0.6)

camera_basis :: proc(c: core.Camera) -> (back, right, up: core.Vec3) {
	cp, sp := math.cos(c.pitch), math.sin(c.pitch)
	cy, sy := math.cos(c.yaw), math.sin(c.yaw)
	back = {cp * cy, cp * sy, sp}
	right = {-sy, cy, 0}
	up = linalg.cross(back, right)
	return
}

camera_eye :: proc(c: core.Camera) -> core.Vec3 {
	back, _, _ := camera_basis(c)
	return c.target + back * max(c.distance, 1e-3)
}

view_matrix :: proc(c: core.Camera) -> core.Mat4 {
	back, right, up := camera_basis(c)
	eye := camera_eye(c)
	return {
		right.x, right.y, right.z, -linalg.dot(right, eye),
		up.x, up.y, up.z, -linalg.dot(up, eye),
		back.x, back.y, back.z, -linalg.dot(back, eye),
		0, 0, 0, 1,
	}
}

camera_extent :: proc(c: core.Camera, aspect: f32) -> (half: core.Vec2) {
	fov := clamp(c.fov if c.fov > 0 else DEFAULT_FOV, 0.02, 2.8)
	half.y = math.tan(fov * 0.5)
	if c.ortho {
		half.y *= max(c.distance, 1e-3)
	}
	half.x = half.y * max(aspect, 1e-3)
	return
}

camera_near :: proc(c: core.Camera) -> f32 {
	return max(c.distance, 1e-3) * 0.01
}

proj_matrix :: proc(c: core.Camera, aspect: f32) -> core.Mat4 {
	half := camera_extent(c, aspect)
	if c.ortho {
		depth := max(c.distance, 1e-3) * 100 + 1000
		return {
			1 / half.x, 0, 0, 0,
			0, 1 / half.y, 0, 0,
			0, 0, 0.5 / depth, 0.5,
			0, 0, 0, 1,
		}
	}
	return {
		1 / half.x, 0, 0, 0,
		0, 1 / half.y, 0, 0,
		0, 0, 0, camera_near(c),
		0, 0, -1, 0,
	}
}

camera_ray :: proc(c: core.Camera, rect: core.Vec4, point: core.Vec2) -> (origin, dir: core.Vec3) {
	w, h := max(rect.z, 1e-3), max(rect.w, 1e-3)
	half := camera_extent(c, w / h)
	x := ((point.x - rect.x) / w * 2 - 1) * half.x
	y := (1 - (point.y - rect.y) / h * 2) * half.y
	back, right, up := camera_basis(c)
	eye := camera_eye(c)
	if c.ortho {
		return eye + right * x + up * y, -back
	}
	return eye, linalg.normalize(right * x + up * y - back)
}

camera_project :: proc(c: core.Camera, rect: core.Vec4, p: core.Vec3) -> (point: core.Vec2, visible: bool) {
	clip := proj_matrix(c, max(rect.z, 1e-3) / max(rect.w, 1e-3)) * view_matrix(c) * core.Vec4{p.x, p.y, p.z, 1}
	if clip.w <= 1e-6 {
		return {}, false
	}
	return {rect.x + (clip.x / clip.w * 0.5 + 0.5) * rect.z, rect.y + (0.5 - clip.y / clip.w * 0.5) * rect.w}, true
}

camera_fit :: proc(c: ^core.Camera, b: core.Aabb, aspect: f32) {
	if core.aabb_empty(b) {
		return
	}
	c.target = (b.min + b.max) * 0.5
	radius := max(linalg.length(b.max - b.min) * 0.5, 0.1)
	fov := c.fov if c.fov > 0 else DEFAULT_FOV
	half := math.tan(fov * 0.5) * min(1, max(aspect, 1e-3))
	c.distance = radius * 1.12 / (half if c.ortho else math.sin(math.atan(half)))
}
