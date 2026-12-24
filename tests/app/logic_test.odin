package test_app

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import "z:app"
import "z:core"
import "z:gfx"
import "z:sdf"
import "z:tools"
import "z:ui"

RECT :: core.Vec4{0, 0, 1440, 900}

@(test)
framing_fits_the_free_area :: proc(t: ^testing.T) {
	free := core.Vec4{60, 80, 1000, 640}
	boxes := []core.Aabb{{{-10, -10, -10}, {10, 10, 10}}, {{0, 0, 0}, {400, 3, 2}}, {{-1, -1, 0}, {1, 1, 900}}, {{100, 100, 100}, {100.2, 100.2, 100.2}}}
	for view in app.STD_VIEWS {
		for box in boxes {
			for ortho in ([2]bool{false, true}) {
				c := app.HOME
				c.yaw, c.pitch, c.ortho = view.yaw, view.pitch, ortho
				c = app.camera_framed(c, box, RECT, free)
				lo, hi, ok := app.screen_bounds(c, box, RECT)
				testing.expect(t, ok)
				testing.expectf(t, lo.x > free.x - 2 && lo.y > free.y - 2 && hi.x < free.x + free.z + 2 && hi.y < free.y + free.w + 2, "%s %v outside: %v %v", view.name, box, lo, hi)
				size := hi - lo
				testing.expectf(t, max(size.x / free.z, size.y / free.w) > 0.75, "%s %v too small: %v", view.name, box, size)
			}
		}
	}
}

@(test)
zoom_keeps_the_point_under_the_pointer :: proc(t: ^testing.T) {
	for ortho in ([2]bool{false, true}) {
		c := app.HOME
		c.ortho = ortho
		at := core.Vec2{1100, 260}
		back, _, _ := gfx.camera_basis(c)
		origin, dir := gfx.camera_ray(c, RECT, at)
		held := origin + dir * (linalg.dot(c.target - origin, back) / linalg.dot(dir, back))
		for _ in 0 ..< 20 {
			app.rig_zoom_by(&c, RECT, at, 0.11)
		}
		now, _ := gfx.camera_project(c, RECT, held)
		testing.expectf(t, linalg.length(now - at) < 0.5, "moved to %v", now)
	}
}

@(test)
pan_follows_the_pointer :: proc(t: ^testing.T) {
	c := app.HOME
	held := c.target
	app.rig_shift(&c, RECT, {120, -45})
	now, _ := gfx.camera_project(c, RECT, held)
	testing.expectf(t, linalg.length(now - core.Vec2{840, 405}) < 0.5, "at %v", now)
}

@(test)
orbit_coasts_and_stops :: proc(t: ^testing.T) {
	r: app.Rig
	app.rig_set(&r, app.HOME)
	view := ui.View{held = true, gesture = true, orbit = {10, 0}, zoom = 1}
	for _ in 0 ..< 12 {
		app.rig_gesture(&r, RECT, view, STEP)
		app.rig_step(&r, RECT, STEP, false)
	}
	released := r.camera.yaw
	n := 0
	for ; n < 400; n += 1 {
		app.rig_gesture(&r, RECT, {zoom = 1}, STEP)
		if !app.rig_step(&r, RECT, STEP, false) {
			break
		}
	}
	coast := abs(app.wrap_angle(r.camera.yaw - released))
	testing.expectf(t, coast > 0.05 && coast < 2, "coasted %v", coast)
	testing.expectf(t, n < 90, "%v frames to rest", n)
	testing.expect(t, !app.rig_moving(&r))
	for _ in 0 ..< 200 {
		app.rig_gesture(&r, RECT, {held = true, gesture = true, orbit = {3, 500}, zoom = 1}, STEP)
	}
	testing.expect(t, abs(r.camera.pitch) <= app.PITCH_LIMIT)
}

@(test)
flight_lands_exactly_on_the_short_way :: proc(t: ^testing.T) {
	r: app.Rig
	from, to := app.HOME, app.HOME
	from.yaw, to.yaw = 3.0, -3.0
	to.distance, to.target = 20, {5, 6, 7}
	app.rig_set(&r, from)
	app.rig_fly(&r, to)
	widest: f32
	frames := 0
	for app.rig_moving(&r) && frames < 300 {
		app.rig_step(&r, RECT, STEP, false)
		widest = max(widest, abs(app.wrap_angle(r.camera.yaw - 3)))
		frames += 1
	}
	testing.expect(t, r.camera == to)
	testing.expectf(t, widest < 0.3, "turned %v", widest)
	testing.expectf(t, frames < 90, "took %v frames", frames)
	app.rig_fly(&r, from)
	app.rig_step(&r, RECT, STEP, true)
	testing.expect(t, r.camera == from)
}

session_of :: proc(t: ^testing.T, source: string) -> ^core.Session {
	s := new(core.Session)
	tools.session_init(s)
	doc, problem := app.parse_source(source)
	testing.expect_value(t, problem, "")
	tools.session_open(s, doc)
	return s
}

session_done :: proc(s: ^core.Session) {
	tools.session_free(s)
	free(s)
}

poses_of :: proc(s: ^core.Scene) -> [dynamic]core.Mat4 {
	out: [dynamic]core.Mat4
	app.pose_parts(s, core.NONE_NODE, 0, &out)
	return out
}

@(test)
picking_goes_through_transforms :: proc(t: ^testing.T) {
	s := session_of(t, "part low(at=[0, 0, 5]) { box([40, 40, 10]) } part high(at=[30, 0, 40], rot=[0, 0, 90]) { subtract { box([20, 10, 6]) cylinder(r=2, h=20) } }")
	defer session_done(s)
	poses := poses_of(s.scene)
	defer delete(poses)
	shown := []bool{true, true}
	p := app.pick_ray(s.scene, poses[:], shown, {}, {30, 8, 200}, {0, 0, -1})
	testing.expect(t, p.hit && s.scene.parts[p.part].name == "high")
	testing.expectf(t, abs(p.at.z - 43) < 0.02, "at %v", p.at)
	p = app.pick_ray(s.scene, poses[:], shown, {}, {30, 0, 200}, {0, 0, -1})
	testing.expectf(t, !p.hit, "went through the hole and hit %v", p.at)
	p = app.pick_ray(s.scene, poses[:], shown, {}, {10, 0, 200}, {0, 0, -1})
	testing.expect(t, p.hit && s.scene.parts[p.part].name == "low")
	p = app.pick_ray(s.scene, poses[:], {false, true}, {}, {10, 0, 200}, {0, 0, -1})
	testing.expect(t, !p.hit)
	p = app.pick_ray(s.scene, poses[:], shown, {on = true, axis = 2, at = 4}, {10, 0, 200}, {0, 0, -1})
	testing.expectf(t, p.hit && abs(p.at.z - 4) < 0.05, "cut hit %v", p.at)
	p = app.pick_ray(s.scene, poses[:], shown, {on = true, axis = 2, at = 4, flip = true}, {10, 0, -200}, {0, 0, 1})
	testing.expectf(t, p.hit && abs(p.at.z - 4) < 0.05, "flipped cut hit %v", p.at)
	p = app.pick_ray(nil, nil, nil, {}, {}, {0, 0, 1})
	testing.expect(t, !p.hit)
}

@(test)
picking_matches_the_camera :: proc(t: ^testing.T) {
	s := session_of(t, "part ball(at=[12, -7, 9]) { sphere(6) }")
	defer session_done(s)
	poses := poses_of(s.scene)
	defer delete(poses)
	for view in app.STD_VIEWS {
		for ortho in ([2]bool{false, true}) {
			c := app.HOME
			c.yaw, c.pitch, c.ortho = view.yaw, view.pitch, ortho
			at, _ := gfx.camera_project(c, RECT, {12, -7, 9})
			p := app.pick_point(s.scene, poses[:], {true}, {}, c, RECT, at)
			testing.expectf(t, p.hit && abs(linalg.length(p.at - core.Vec3{12, -7, 9}) - 6) < 0.05, "%s ortho %v missed: %v", view.name, ortho, p)
		}
	}
}

@(test)
posing_matches_a_full_evaluation :: proc(t: ^testing.T) {
	for x in app.EXAMPLES {
		s := session_of(t, x.source)
		count := len(s.scene.joints)
		for k in 0 ..< count {
			j := s.scene.joints[k]
			if j.type == .Fixed {
				continue
			}
			turn := j.type != .Prismatic
			unit := f32(math.DEG_PER_RAD) if turn else 1
			value := j.value + (0.3 if turn else 1.5)
			if j.max > j.min {
				value = math.lerp(j.min, j.max, f32(0.7))
			}
			posed: [dynamic]core.Mat4
			app.pose_parts(s.scene, j.node, value, &posed)
			name := fmt.tprintf("#%v", u32(j.node))
			r := tools.call(s, "pose_joint", {{"joint", name}, {"value", f64(value * unit)}})
			testing.expectf(t, r.ok, "%s", r.message)
			tools.result_free(r)
			for p, i in s.scene.parts {
				worst: f32
				for c in 0 ..< 4 {
					for l in 0 ..< 4 {
						worst = max(worst, abs(p.xform[l, c] - posed[i][l, c]))
					}
				}
				testing.expectf(t, worst < 0.02, "%s %s moves %s wrongly by %v", x.name, name, p.name, worst)
			}
			delete(posed)
			tools.undo(s)
		}
		session_done(s)
	}
}

run_meshes :: proc(m: ^app.Meshes, scene: ^core.Scene, live := false, most := 4000) -> int {
	for i in 0 ..< most {
		app.meshes_update(m, scene, nil, live, 20)
		if !m.pending {
			return i
		}
	}
	return most
}

@(test)
coarse_meshes_come_first :: proc(t: ^testing.T) {
	s := session_of(t, app.EXAMPLES[3].source)
	defer session_done(s)
	m: app.Meshes
	app.meshes_init(&m, nil)
	defer app.meshes_free(&m)
	seen_fine := false
	for _ in 0 ..< 20000 {
		app.meshes_update(&m, s.scene, nil, false, 0.5)
		fine, none := 0, 0
		for w in m.wants {
			switch app.quality_of(&m, w.hash) {
			case .None:
				none += 1
			case .Coarse:
			case .Fine:
				fine += 1
			}
		}
		testing.expect(t, fine == 0 || none == 0)
		seen_fine = seen_fine || fine > 0
		if !m.pending {
			break
		}
	}
	testing.expect(t, seen_fine && !m.pending)
	built := m.built
	run_meshes(&m, s.scene)
	testing.expect_value(t, m.built, built)
}

@(test)
the_old_mesh_stays_until_the_new_one_is_ready :: proc(t: ^testing.T) {
	s := session_of(t, app.EXAMPLES[0].source)
	defer session_done(s)
	m: app.Meshes
	app.meshes_init(&m, nil)
	defer app.meshes_free(&m)
	run_meshes(&m, s.scene)
	old := m.wants[0].hash
	r := tools.call(s, "set_param", {{"name", "width"}, {"value", 70.0}})
	testing.expect(t, r.ok)
	tools.result_free(r)
	app.meshes_want(&m, s.scene, nil)
	testing.expect(t, m.wants[0].hash != old)
	testing.expect_value(t, app.mesh_shown(&m, m.wants[0]), old)
	run_meshes(&m, s.scene, true)
	testing.expect_value(t, app.mesh_shown(&m, m.wants[0]), m.wants[0].hash)
	testing.expect_value(t, app.quality_of(&m, m.wants[0].hash), app.Quality.Coarse)
	run_meshes(&m, s.scene)
	testing.expect_value(t, app.quality_of(&m, m.wants[0].hash), app.Quality.Fine)
}

@(test)
the_cache_stays_inside_its_limit :: proc(t: ^testing.T) {
	s := session_of(t, app.EXAMPLES[0].source)
	defer session_done(s)
	m: app.Meshes
	app.meshes_init(&m, nil)
	defer app.meshes_free(&m)
	m.cap = 6 << 20
	for i in 0 ..< 25 {
		r := tools.call(s, "set_param", {{"name", "width"}, {"value", 45.0 + f64(i)}})
		tools.result_free(r)
		run_meshes(&m, s.scene, true)
	}
	run_meshes(&m, s.scene)
	sum := 0
	for _, e in m.entries {
		sum += e.bytes
	}
	testing.expect_value(t, sum, m.bytes)
	testing.expectf(t, m.bytes <= m.cap || len(m.entries) <= 2, "%v bytes in %v meshes", m.bytes, len(m.entries))
	testing.expect_value(t, app.quality_of(&m, m.wants[0].hash), app.Quality.Fine)
}

@(test)
gestures_never_break_the_camera :: proc(t: ^testing.T) {
	r: app.Rig
	app.rig_set(&r, app.HOME)
	state := rand.create(7)
	context.random_generator = rand.default_random_generator(&state)
	for i in 0 ..< 20000 {
		v := ui.View {
			held    = rand.int_max(2) == 0,
			gesture = true,
			orbit   = {rand.float32_range(-300, 300), rand.float32_range(-300, 300)},
			pan     = {rand.float32_range(-300, 300), rand.float32_range(-300, 300)},
			zoom    = rand.float32_range(0.01, 8),
			mouse   = {rand.float32_range(-10, 1500), rand.float32_range(-10, 950)},
		}
		app.rig_gesture(&r, RECT, v, STEP if i % 3 > 0 else 0)
		app.rig_step(&r, RECT, STEP, i % 50 == 0)
	}
	c := r.camera
	for x in ([6]f32{c.yaw, c.pitch, c.distance, c.target.x, c.target.y, c.target.z}) {
		testing.expectf(t, !math.is_nan(x) && !math.is_inf(x), "%v", c)
	}
	testing.expect(t, c.distance >= app.DISTANCE_MIN && c.distance <= app.DISTANCE_MAX)
}

@(test)
mesh_cells_stay_sane :: proc(t: ^testing.T) {
	testing.expect(t, sdf.auto_cell({{0, 0, 0}, {60, 60, 40}}, app.COARSE_CELLS) > 0.3)
}
