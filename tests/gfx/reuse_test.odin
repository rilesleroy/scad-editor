package gfx_test

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:testing"
import "core:time"
import "shapes"
import "z:core"
import "z:gfx"

dense_box :: proc(half: core.Vec3, n: int) -> (m: core.Mesh) {
	mid := n / 2
	for axis in 0 ..< 3 {
		for sign in ([2]f32{-1, 1}) {
			u, v := (axis + 1) % 3, (axis + 2) % 3
			normal: core.Vec3
			normal[axis] = sign
			for part in 0 ..< 2 {
				first, last := (0 if part == 0 else mid), (mid if part == 0 else n)
				base := u32(len(m.vertices))
				wide := u32(last - first + 1)
				for j in 0 ..= n {
					for i in first ..= last {
						p: core.Vec3
						p[axis] = sign * half[axis]
						p[u] = (f32(i) / f32(n) * 2 - 1) * half[u]
						p[v] = (f32(j) / f32(n) * 2 - 1) * half[v]
						append(&m.vertices, core.Vertex{pos = p, normal = normal, node = u32(axis * 2 + part + 1), material = u32(part)})
					}
				}
				for j in 0 ..< u32(n) {
					for i in 0 ..< wide - 1 {
						a := base + j * wide + i
						b, c, d := a + 1, a + wide + 1, a + wide
						if sign > 0 {
							append(&m.indices, a, b, c, a, c, d)
						} else {
							append(&m.indices, a, c, b, a, d, c)
						}
					}
				}
			}
		}
	}
	shapes.finish(&m)
	return
}

rough_box :: proc(half: core.Vec3, n: int, bump: f32) -> (m: core.Mesh) {
	m = dense_box(half, n)
	wide := n / 2 + 1
	moved := make(map[core.Vec3]core.Vec3, context.temp_allocator)
	for v, i in m.vertices {
		at := i % (wide * (n + 1))
		column, row := at % wide, at / wide
		part := i / (wide * (n + 1)) % 2
		if row < 2 || row > n - 2 || (row * 3 + column) % 7 != 0 {
			continue
		}
		middle := column == (wide - 1 if part == 0 else 0)
		if middle {
			along: core.Vec3
			for k in 0 ..< 3 {
				if abs(v.normal[k]) > 0.5 {
					along[(k + 1) % 3] = 1
				}
			}
			moved[v.pos] = v.pos + along * bump
		} else if column > 1 && column < wide - 2 {
			moved[v.pos] = v.pos - v.normal * bump
		}
	}
	for &v in m.vertices {
		if to, ok := moved[v.pos]; ok {
			v.pos = to
		}
	}
	return
}

same_picture :: proc(a, b: []u8) -> (worst, changed: int) {
	for v, i in a {
		d := abs(int(v) - int(b[i]))
		worst = max(worst, d)
		changed += 1 if d > 8 else 0
	}
	return
}

strayed :: proc(full, other: []u8, size: [2]int) -> (count: int) {
	for y in 0 ..< size.y {
		for x in 0 ..< size.x {
			for channel in 0 ..< 3 {
				low, high := 255, 0
				for j in max(y - 1, 0) ..= min(y + 1, size.y - 1) {
					for i in max(x - 1, 0) ..= min(x + 1, size.x - 1) {
						v := int(full[(j * size.x + i) * 4 + channel])
						low, high = min(low, v), max(high, v)
					}
				}
				v := int(other[(y * size.x + x) * 4 + channel])
				if v < low - 4 || v > high + 4 {
					count += 1
					break
				}
			}
		}
	}
	return
}

nearest_on :: proc(p, a, b, c: core.Vec3) -> f32 {
	edge :: proc(p, a, b: core.Vec3) -> f32 {
		e := b - a
		return linalg.length(a + e * clamp(linalg.dot(p - a, e) / max(linalg.dot(e, e), 1e-20), 0, 1) - p)
	}
	n := linalg.cross(b - a, c - a)
	area := linalg.dot(n, n)
	if area > 0 {
		u := linalg.dot(linalg.cross(b - a, p - a), n) / area
		v := linalg.dot(linalg.cross(p - a, c - a), n) / area
		if u >= 0 && v >= 0 && u + v <= 1 {
			return abs(linalg.dot(p - a, n)) / math.sqrt(area)
		}
	}
	return min(edge(p, a, b), edge(p, b, c), edge(p, c, a))
}

@(test)
simplified_meshes_keep_their_shape :: proc(t: ^testing.T) {
	context.allocator = runtime.default_context().allocator
	meshes := [?]core.Mesh{dense_box({20, 10, 5}, 24), shapes.torus(20, 6, 0), shapes.cylinder(12, 8, 1, 0, 1, 4), rough_box({20, 16, 12}, 24, 0.15)}
	defer for &m in meshes {
		core.mesh_destroy(&m)
	}
	for &m, which in meshes {
		for level in 0 ..< gfx.LOD_LEVELS {
			list, limit := gfx.simplified(m.vertices[:], m.indices[:], level)
			defer delete(list)
			testing.expectf(t, len(list) >= 12 && len(list) <= len(m.indices) && (level < gfx.LOD_LEVELS - 1 || which == 3 || len(list) * 2 < len(m.indices)), "mesh %d level %d has %d of %d", which, level, len(list), len(m.indices))
			if which == 0 {
				testing.expectf(t, len(list) / 3 <= 200, "a flat box keeps %d triangles", len(list) / 3)
			}
			edges := make(map[[2]core.Vec3]int)
			defer delete(edges)
			for i := 0; i < len(list); i += 3 {
				one := m.vertices[list[i]]
				for k in 0 ..< 3 {
					v := m.vertices[list[i + k]]
					testing.expect(t, v.node == one.node && v.material == one.material)
					edges[{v.pos, m.vertices[list[i + (k + 1) % 3]].pos}] += 1
				}
			}
			for e, count in edges {
				if count != 1 || edges[{e.y, e.x}] != 1 {
					testing.expectf(t, false, "mesh %d level %d is open at %v", which, level, e)
					break
				}
			}
			missed := 0
			for v, i in m.vertices {
				if i % 5 != 0 {
					continue
				}
				held := false
				for k := 0; k < len(list) && !held; k += 3 {
					a, b, c := m.vertices[list[k]], m.vertices[list[k + 1]], m.vertices[list[k + 2]]
					held = a.node == v.node && nearest_on(v.pos, a.pos, b.pos, c.pos) <= limit * 1.01 + 1e-5
				}
				missed += 0 if held else 1
			}
			testing.expectf(t, missed == 0, "mesh %d level %d loses %d points", which, level, missed)
		}
	}
}

@(test)
simplified_drawing_looks_the_same :: proc(t: ^testing.T) {
	s, full: Scene
	begin(t, &s, {400, 300})
	defer end(&s)
	context.allocator = runtime.default_context().allocator
	shown := [?]core.Mesh{dense_box({14, 10, 8}, 40), shapes.torus(14, 6, material("pla_white"))}
	defer for &m in shown {
		core.mesh_destroy(&m)
	}
	items := []core.Draw_Item{{mesh = 70, xform = 1, opacity = 1, outline = 1, glow = 1}}
	v := view(&s, items)
	v.shadows = true
	r := renderer()
	defer gfx.mesh_drop(r, 70)
	for distance, which in ([3]f32{80, 80, 320}) {
		m := &shown[min(which, 1)]
		gfx.mesh_drop(r, 70)
		r.force = true
		gfx.frame(r, &core.Draw_List{scale = 1, size = {400, 300}})
		held := r.stats.lod_held_bytes
		gfx.mesh_put(r, 70, m)
		v.camera.distance = distance
		draw(&s)
		before := r.stats.triangles
		full.pixels = s.pixels
		s.pixels = nil
		defer delete(full.pixels, runtime.default_context().allocator)
		ready := r.stats.lods_ready
		for _ in 0 ..< 2000 {
			gfx.frame(r, &s.list)
			if r.stats.lods_ready > ready {
				break
			}
			time.sleep(time.Millisecond)
		}
		testing.expect(t, r.stats.lods_ready > ready, "the simplified mesh arrives")
		testing.expect(t, r.stats.skipped, "a still picture is not redrawn for it")
		testing.expect_value(t, r.stats.lod_held_bytes, held)
		r.force = true
		draw(&s)
		testing.expectf(t, which == 1 || r.stats.triangles * 3 < before * 2, "view %d has %d of %d triangles left", which, r.stats.triangles, before)
		count := strayed(full.pixels, s.pixels, s.size)
		testing.expectf(t, count * 20000 <= s.size.x * s.size.y, "view %d has %d strayed pixels", which, count)
	}
}

@(test)
changing_meshes_are_not_simplified :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {64, 64})
	defer end(&s)
	context.allocator = runtime.default_context().allocator
	dense := dense_box({14, 10, 8}, 40)
	defer core.mesh_destroy(&dense)
	items := []core.Draw_Item{{mesh = 71, xform = 1, opacity = 1}}
	view(&s, items)
	r := renderer()
	defer gfx.mesh_drop(r, 71)
	ready := r.stats.lods_ready
	for _ in 0 ..< 12 {
		gfx.mesh_put(r, 71, &dense)
		gfx.frame(r, &s.list)
		testing.expect_value(t, r.stats.lods_building, 0)
	}
	testing.expect_value(t, r.stats.lods_ready, ready)
}

@(test)
panels_do_not_redraw_the_model :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {400, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1, outline = 1}}
	v := view(&s, items)
	v.shadows = true
	v.grid = true
	add(&s, .Glass, pane({40, 220, 200, 60}, 20, 1))
	add(&s, .Overlay, {kind = .Rect, rect = {60, 240, 4, 20}, color = WHITE})
	draw(&s)
	draw(&s)
	r := renderer()
	for i in 0 ..< 6 {
		s.list.prims[.Overlay][0].rect.x += 3
		s.list.prims[.Glass][0].rect.w += 0.5
		gfx.frame(r, &s.list)
		testing.expect(t, !r.stats.skipped)
		for kind in gfx.Pass {
			if kind != .Final {
				testing.expectf(t, r.stats.pass[kind].passes == 0, "%v runs in panel frame %d", kind, i)
			}
		}
	}
}

@(test)
glass_blurs_only_what_it_shows :: proc(t: ^testing.T) {
	for scale in ([?]f32{1, 3}) {
		s: Scene
		begin(t, &s, {1600, 1200}, scale)
		defer end(&s)
		for i in 0 ..< 40 {
			for j in 0 ..< 30 {
				k := i * 7 + j * 11
				add(&s, .Base, {kind = .Rect, rect = core.Vec4{f32(i) * 40, f32(j) * 40, 32, 32} / scale, color = {f32(k % 3) * 0.5, f32(k % 5) * 0.25, f32(k % 2), 1}})
			}
		}
		add(&s, .Glass, pane({10, 10, 60, 30}, 15, 1))
		draw(&s)
		r := renderer()
		whole := 0
		for level in uint(1) ..= gfx.BLUR_LEVELS {
			whole += (1600 >> level) * (1200 >> level)
		}
		testing.expectf(t, r.stats.pass[.Blur].pixels * 3 < whole, "blurs %d of %d pixels", r.stats.pass[.Blur].pixels, whole)
		for part in ([?]core.Vec4{{0.42, 0.4, 0.13, 0.054}, {0.86, 0.93, 0.13, 0.054}, {0.1, 0.1, 0.5, 0.25}}) {
			spot := part * core.Vec4{s.list.size.x, s.list.size.y, s.list.size.x, s.list.size.y}
			for reduced in ([?]bool{false, true}) {
				s.list.reduce_transparency = reduced
				s.list.prims[.Glass][0] = pane(spot, 20, 1)
				r.force = true
				draw(&s)
				testing.expect(t, r.stats.pass[.Blur].passes > 0)
				moved := s.pixels
				s.pixels = nil
				defer delete(moved, runtime.default_context().allocator)
				s.list.prims[.Glass][0] = pane({-500, -500, 2600, 2200}, 20, 1)
				r.force = true
				gfx.frame(r, &s.list)
				testing.expect(t, r.stats.pass[.Blur].pixels * 4 > whole * 3)
				s.list.prims[.Glass][0] = pane(spot, 20, 1)
				draw(&s)
				testing.expect_value(t, r.stats.pass[.Blur].passes, 0)
				worst, _ := same_picture(moved, s.pixels)
				testing.expectf(t, worst <= 1, "glass at %v scale %v reduced %v differs by %d from a full blur", spot, scale, reduced, worst)
			}
		}
	}
}

@(test)
tiny_camera_moves_wait_for_a_pixel :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {400, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.shadows = true
	v.grid = true
	draw(&s)
	r := renderer()
	drawn := 0
	for _ in 0 ..< 40 {
		v.camera.yaw += 1e-5
		gfx.frame(r, &s.list)
		drawn += r.stats.views_drawn
		if r.stats.views_drawn == 0 {
			testing.expect(t, gfx.needs_frame(r), "a skipped move asks for one more frame")
		}
	}
	testing.expectf(t, drawn >= 1 && drawn <= 4, "%d of 40 tiny moves are drawn", drawn)
	draw(&s)
	draw(&s)
	testing.expect(t, r.stats.skipped)
	testing.expect(t, !gfx.needs_frame(r))
	settled := s.pixels
	s.pixels = nil
	defer delete(settled, runtime.default_context().allocator)
	r.force = true
	draw(&s)
	worst, _ := same_picture(settled, s.pixels)
	testing.expect_value(t, worst, 0)
	v.camera.yaw += 0.01
	gfx.frame(r, &s.list)
	testing.expect_value(t, r.stats.views_drawn, 1)
}
