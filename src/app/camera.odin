package app

import "core:math"
import "core:math/linalg"
import "z:core"
import "z:gfx"
import "z:ui"

PITCH_LIMIT :: f32(1.553)
ORBIT_RATE :: f32(0.0075)
SPIN_TIME :: f32(0.16)
SPIN_REST :: f32(0.02)
ZOOM_RATE :: f32(26)
FLY_OMEGA :: f32(15)
FLY_REST :: 2e-4
FLY_REST_SPEED :: 3e-3
DISTANCE_MIN :: f32(0.5)
DISTANCE_MAX :: f32(200000)

HOME :: core.Camera {
	yaw      = -0.95,
	pitch    = 0.48,
	distance = 200,
	fov      = 0.6,
}

Rig :: struct {
	camera:  core.Camera,
	from:    core.Camera,
	goal:    core.Camera,
	fly:     ui.Spring(f32),
	flying:  bool,
	spin:    core.Vec2,
	slide:   core.Vec2,
	zoom:    f32,
	anchor:  core.Vec2,
	held:    bool,
}

Std_View :: enum u8 {
	Home,
	Front,
	Back,
	Left,
	Right,
	Top,
	Bottom,
}

STD_VIEWS := [Std_View]struct {
	name:  string,
	yaw:   f32,
	pitch: f32,
} {
	.Home   = {"Home", HOME.yaw, HOME.pitch},
	.Front  = {"Front", -math.PI * 0.5, 0},
	.Back   = {"Back", math.PI * 0.5, 0},
	.Left   = {"Left", math.PI, 0},
	.Right  = {"Right", 0, 0},
	.Top    = {"Top", -math.PI * 0.5, PITCH_LIMIT},
	.Bottom = {"Bottom", -math.PI * 0.5, -PITCH_LIMIT},
}

rig_units_per_point :: proc(c: core.Camera, rect: core.Vec4) -> f32 {
	half := gfx.camera_extent(c, 1)
	reach := half.y if c.ortho else half.y * c.distance
	return 2 * reach / max(rect.w, 1)
}

rig_shift :: proc(c: ^core.Camera, rect: core.Vec4, points: core.Vec2) {
	_, right, up := gfx.camera_basis(c^)
	unit := rig_units_per_point(c^, rect)
	c.target += (up * points.y - right * points.x) * unit
}

rig_turn :: proc(c: ^core.Camera, points: core.Vec2) {
	c.yaw = wrap_angle(c.yaw - points.x * ORBIT_RATE)
	c.pitch = clamp(c.pitch + points.y * ORBIT_RATE, -PITCH_LIMIT, PITCH_LIMIT)
}

rig_zoom_by :: proc(c: ^core.Camera, rect: core.Vec4, at: core.Vec2, log_zoom: f32) {
	from_centre := at - core.Vec2{rect.z, rect.w} * 0.5
	before := rig_units_per_point(c^, rect)
	c.distance = clamp(c.distance * math.exp(-log_zoom), DISTANCE_MIN, DISTANCE_MAX)
	after := rig_units_per_point(c^, rect)
	_, right, up := gfx.camera_basis(c^)
	c.target += (right * from_centre.x - up * from_centre.y) * (before - after)
}

wrap_angle :: proc(a: f32) -> f32 {
	out := math.mod(a, math.TAU)
	if out > math.PI {
		out -= math.TAU
	}
	if out < -math.PI {
		out += math.TAU
	}
	return out
}

rig_gesture :: proc(r: ^Rig, rect: core.Vec4, v: ui.View, dt: f32) {
	if v.gesture {
		r.flying = false
	}
	turning := v.orbit != {}
	if turning {
		rig_turn(&r.camera, v.orbit)
	}
	if v.pan != {} {
		rig_shift(&r.camera, rect, v.pan)
	}
	if v.zoom != 1 && v.zoom > 0 {
		r.zoom = clamp(r.zoom + math.ln(v.zoom), -4, 4)
		r.anchor = v.mouse
	}
	r.held = v.held || v.pan != {}
	if r.held && dt > 0 {
		blend := 1 - math.exp(-dt / 0.03)
		r.spin += (v.orbit / dt - r.spin) * blend
		r.slide += (v.pan / dt - r.slide) * blend
	}
}

rig_step :: proc(r: ^Rig, rect: core.Vec4, dt: f32, snap: bool) -> (moving: bool) {
	if r.flying {
		more := ui.spring_step(&r.fly, dt, FLY_OMEGA) && !snap && !(abs(1 - r.fly.x) < FLY_REST && abs(r.fly.v) < FLY_REST_SPEED)
		r.camera = camera_between(r.from, r.goal, r.fly.x if more else 1)
		r.flying = more
		r.spin, r.slide, r.zoom = {}, {}, 0
		return true
	}
	if r.zoom != 0 {
		part := 1 - math.exp(-ZOOM_RATE * dt)
		step := r.zoom if snap || abs(r.zoom) < 0.0008 else r.zoom * part
		rig_zoom_by(&r.camera, rect, r.anchor, step)
		r.zoom -= step
		moving = true
	}
	if r.held {
		return true
	}
	if snap {
		r.spin, r.slide = {}, {}
	}
	keep := math.exp(-dt / SPIN_TIME)
	if linalg.length(r.spin) * ORBIT_RATE > SPIN_REST {
		rig_turn(&r.camera, r.spin * SPIN_TIME * (1 - keep))
		r.spin *= keep
		moving = true
	} else {
		r.spin = {}
	}
	if linalg.length(r.slide) > 4 {
		rig_shift(&r.camera, rect, r.slide * SPIN_TIME * (1 - keep))
		r.slide *= keep
		moving = true
	} else {
		r.slide = {}
	}
	return
}

rig_moving :: proc(r: ^Rig) -> bool {
	return r.flying || r.zoom != 0 || r.spin != {} || r.slide != {}
}

rig_fly :: proc(r: ^Rig, goal: core.Camera) {
	r.from = r.camera
	r.goal = goal
	r.fly = {x = 0, v = 0, to = 1}
	r.flying = true
	r.spin, r.slide, r.zoom = {}, {}, 0
}

rig_set :: proc(r: ^Rig, c: core.Camera) {
	r^ = {
		camera = c,
		goal   = c,
	}
}

rig_target :: proc(r: ^Rig) -> core.Camera {
	return r.goal if r.flying else r.camera
}

camera_between :: proc(a, b: core.Camera, t: f32) -> (c: core.Camera) {
	c = b
	if t >= 1 {
		return
	}
	turn := wrap_angle(b.yaw - a.yaw)
	c.yaw = wrap_angle(a.yaw + turn * t)
	c.pitch = a.pitch + (b.pitch - a.pitch) * t
	c.target = a.target + (b.target - a.target) * t
	c.distance = math.exp(math.lerp(math.ln(max(a.distance, 1e-3)), math.ln(max(b.distance, 1e-3)), t))
	return
}

bounds_corner :: proc(b: core.Aabb, i: int) -> core.Vec3 {
	return {b.min.x if i & 1 == 0 else b.max.x, b.min.y if i & 2 == 0 else b.max.y, b.min.z if i & 4 == 0 else b.max.z}
}

screen_bounds :: proc(c: core.Camera, bounds: core.Aabb, rect: core.Vec4) -> (lo, hi: core.Vec2, ok: bool) {
	lo, hi = core.Vec2(math.F32_MAX), core.Vec2(-math.F32_MAX)
	for i in 0 ..< 8 {
		at, visible := gfx.camera_project(c, rect, bounds_corner(bounds, i))
		if !visible {
			return
		}
		lo = {min(lo.x, at.x), min(lo.y, at.y)}
		hi = {max(hi.x, at.x), max(hi.y, at.y)}
	}
	return lo, hi, true
}

camera_framed :: proc(c: core.Camera, bounds: core.Aabb, rect, free: core.Vec4) -> core.Camera {
	out := c
	if core.aabb_empty(bounds) || rect.z <= 1 || rect.w <= 1 {
		return out
	}
	area := free if free.z > 40 && free.w > 40 else rect
	gfx.camera_fit(&out, bounds, rect.z / rect.w)
	middle := core.Vec2{area.x + area.z * 0.5, area.y + area.w * 0.5}
	back, _, _ := gfx.camera_basis(c)
	centre := (bounds.min + bounds.max) * 0.5
	deep: f32
	for i in 0 ..< 8 {
		deep = max(deep, linalg.dot(bounds_corner(bounds, i) - centre, back))
	}
	if c.ortho {
		deep = 0
	}
	for _ in 0 ..< 24 {
		lo, hi, ok := screen_bounds(out, bounds, rect)
		if !ok {
			break
		}
		size := hi - lo
		grow := max(size.x / area.z, size.y / area.w) / 0.86
		near := 1 if c.ortho else clamp((out.distance - deep) / out.distance, 0.01, 1)
		rig_shift(&out, rect, (middle - (lo + hi) * 0.5) * near)
		if grow > 1e-3 {
			out.distance = clamp(deep + max(out.distance - deep, 0.02) * grow, DISTANCE_MIN, DISTANCE_MAX)
		}
	}
	return out
}
