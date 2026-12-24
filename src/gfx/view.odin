package gfx

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "vendor:wgpu"
import "z:core"

@(private)
View_Uniform :: struct {
	view_proj:    core.Mat4,
	view:         core.Mat4,
	inv_view:     core.Mat4,
	light_proj:   core.Mat4,
	contact_proj: core.Mat4,
	eye:          core.Vec4,
	light:        core.Vec4,
	section:      core.Vec4,
	size:         core.Vec4,
	proj:         core.Vec4,
	shade:        core.Vec4,
	ground:       core.Vec4,
	reach:        core.Vec4,
	accent:       core.Vec4,
}

@(private)
Gpu_Item :: struct {
	xform: core.Mat4,
	tint:  core.Vec4,
	look:  core.Vec4,
	ids:   [4]u32,
}

@(private)
Gpu_Line :: struct {
	a:     core.Vec4,
	b:     core.Vec4,
	color: core.Vec4,
}

@(private)
Show_Uniform :: struct {
	rect:   core.Vec4,
	clear:  core.Vec4,
	accent: core.Vec4,
	look:   core.Vec4,
	marked: core.Vec4,
}

@(private)
Bloom_Uniform :: struct {
	texel: core.Vec2,
	pad:   core.Vec2,
}

@(private)
Run :: struct {
	mesh:  u64,
	first: u32,
	count: u32,
	open:  bool,
}

@(private)
Order :: struct {
	item:  int,
	mesh:  u64,
	depth: f32,
	fade:  bool,
	open:  bool,
}

@(private)
View_State :: struct {
	used:          bool,
	id:            core.View_Id,
	stamp:         u64,
	size:          [2]u32,
	shadow_size:   u32,
	uniform:       Gpu_Buffer,
	items:         Gpu_Buffer,
	lines:         Gpu_Buffer,
	show:          Gpu_Buffer,
	bloom_step:    [BLOOM_LEVELS * 2]Gpu_Buffer,
	soften_step:   [2]Gpu_Buffer,
	color_ms:      Target,
	depth_ms:      Target,
	color:         Target,
	thin_depth:    Target,
	thin_normal:   Target,
	thin_z:        Target,
	occlusion_raw: Target,
	occlusion:     Target,
	mask_ms:       Target,
	mask:          Target,
	bloom:         [BLOOM_LEVELS]Target,
	shadow:        Target,
	contact:       [2]Target,
	scene_group:   wgpu.BindGroup,
	occ_group:     wgpu.BindGroup,
	blur_group:    wgpu.BindGroup,
	surface_group: wgpu.BindGroup,
	lines_group:   wgpu.BindGroup,
	bloom_group:   [BLOOM_LEVELS * 2]wgpu.BindGroup,
	soften_group:  [2]wgpu.BindGroup,
	show_group:    wgpu.BindGroup,
	gpu_items:     [dynamic]Gpu_Item,
	gpu_lines:     [dynamic]Gpu_Line,
	solid:         [dynamic]Run,
	fade:          [dynamic]Run,
	marked:        [dynamic]Run,
	noded:         [dynamic]Run,
	marked_box:    core.Vec4,
	solid_box:     core.Vec4,
	values:        View_Uniform,
	shadow_hash:   u64,
	view_hash:     u64,
	seen_hash:     u64,
	scene_hash:    u64,
	drawn_proj:    core.Mat4,
	reach:         f32,
	bounds:        core.Aabb,
	masked:        bool,
	mask_live:     bool,
	drawn:         bool,
}

LIGHT_DIR :: core.Vec3{0.36, 0.42, 0.83}

@(private)
hash_bytes :: proc(seed: u64, data: rawptr, size: int) -> u64 {
	h := seed ~ 0x9e3779b97f4a7c15
	words := size / 8
	p := ([^]u64)(data)
	for i in 0 ..< words {
		w: u64
		mem.copy(&w, &p[i], 8)
		h = (h ~ w) * 0xff51afd7ed558ccd
		h ~= h >> 32
	}
	tail := ([^]u8)(data)
	for i in words * 8 ..< size {
		h = (h ~ u64(tail[i])) * 0x100000001b3
	}
	return h ~ (h >> 29)
}

@(private)
hash_value :: proc(seed: u64, v: $T) -> u64 {
	v := v
	return hash_bytes(seed, &v, size_of(T))
}

@(private)
view_drop_sized :: proc(v: ^View_State) {
	v.mask_live = false
	v.drawn = false
	for t in ([?]^Target{&v.color_ms, &v.depth_ms, &v.color, &v.thin_depth, &v.thin_normal, &v.thin_z, &v.occlusion_raw, &v.occlusion, &v.mask_ms, &v.mask}) {
		drop_target(t)
	}
	for &t in v.bloom {
		drop_target(&t)
	}
	for g in ([?]^wgpu.BindGroup{&v.occ_group, &v.blur_group, &v.surface_group, &v.show_group}) {
		drop_group(g)
	}
	for &g in v.bloom_group {
		drop_group(&g)
	}
}

@(private)
view_drop :: proc(v: ^View_State) {
	view_drop_sized(v)
	drop_target(&v.shadow)
	drop_target(&v.contact[0])
	drop_target(&v.contact[1])
	for g in ([?]^wgpu.BindGroup{&v.scene_group, &v.lines_group, &v.soften_group[0], &v.soften_group[1]}) {
		drop_group(g)
	}
	for b in ([?]^Gpu_Buffer{&v.uniform, &v.items, &v.lines, &v.show, &v.soften_step[0], &v.soften_step[1]}) {
		drop_buffer(b)
	}
	for &b in v.bloom_step {
		drop_buffer(&b)
	}
	delete(v.gpu_items)
	delete(v.gpu_lines)
	delete(v.solid)
	delete(v.fade)
	delete(v.marked)
	delete(v.noded)
	v^ = {}
}

@(private)
view_slot :: proc(r: ^Renderer, id: core.View_Id) -> ^View_State {
	oldest: ^View_State
	for &v in r.views {
		if v.used && v.id == id && v.stamp != r.frame_index {
			v.stamp = r.frame_index
			return &v
		}
	}
	for &v in r.views {
		if !v.used {
			oldest = &v
			break
		}
		if v.stamp != r.frame_index && (oldest == nil || v.stamp < oldest.stamp) {
			oldest = &v
		}
	}
	if oldest == nil {
		return nil
	}
	if oldest.used {
		view_drop(oldest)
	}
	oldest.used = true
	oldest.id = id
	oldest.stamp = r.frame_index
	return oldest
}

@(private)
view_targets :: proc(r: ^Renderer, v: ^View_State, size: [2]u32) {
	if v.size != size || v.color.view == nil {
		view_drop_sized(v)
		v.size = size
		v.view_hash = 0
		thin := [2]u32{(size.x + 1) / 2, (size.y + 1) / 2}
		v.color_ms = make_target(r, size, HDR, 4)
		v.depth_ms = make_target(r, size, .Depth32Float, 4)
		v.color = make_target(r, size, HDR)
		v.thin_depth = make_target(r, thin, THIN_DEPTH)
		v.thin_normal = make_target(r, thin, THIN_NORMAL)
		v.thin_z = make_target(r, thin, .Depth32Float)
		v.occlusion_raw = make_target(r, thin, OCCLUSION_FORMAT)
		v.occlusion = make_target(r, thin, OCCLUSION_FORMAT)
		s := size
		for &t, i in v.bloom {
			s = {max(s.x / (4 if i == 0 else 2), 1), max(s.y / (4 if i == 0 else 2), 1)}
			t = make_target(r, s, HDR)
		}
	}
	want := u32(2048) if max(size.x, size.y) > 700 else u32(1024)
	if v.shadow.view == nil || v.shadow_size != want {
		drop_target(&v.shadow)
		drop_group(&v.occ_group)
		drop_group(&v.surface_group)
		v.shadow_size = want
		v.shadow = make_target(r, {want, want}, .Depth32Float)
		v.shadow_hash = 0
	}
	if v.contact[0].view == nil {
		for &t in v.contact {
			t = make_target(r, {CONTACT_SIZE, CONTACT_SIZE}, HDR)
		}
		for i in 0 ..< 2 {
			value := Bloom_Uniform {
				texel = core.Vec2{1.6, 0} / CONTACT_SIZE if i == 0 else core.Vec2{0, 1.6} / CONTACT_SIZE,
			}
			write_uniform(r, &v.soften_step[i], &value)
			v.soften_group[i] = make_group(r, r.layouts[.Bloom], {v.soften_step[i].handle, v.contact[i].view, r.blank.view, r.linear})
		}
	}
}

@(private)
view_mask_targets :: proc(r: ^Renderer, v: ^View_State) {
	if v.mask.view != nil {
		return
	}
	v.mask_ms = make_target(r, v.size, MASK_FORMAT, 4)
	v.mask = make_target(r, v.size, MASK_FORMAT)
	drop_group(&v.show_group)
	drop_group(&v.bloom_group[0])
}

@(private)
view_groups :: proc(r: ^Renderer, v: ^View_State) {
	l := &r.layouts
	if v.scene_group == nil {
		v.scene_group = make_group(r, l[.Scene], {v.uniform.handle, v.items.handle})
	}
	if v.occ_group == nil {
		v.occ_group = make_group(r, l[.Occlusion], {v.thin_depth.view, v.thin_normal.view, v.shadow.view, r.compare})
	}
	if v.blur_group == nil {
		v.blur_group = make_group(r, l[.Occlusion_Blur], {v.thin_depth.view, v.thin_normal.view, v.occlusion_raw.view})
	}
	if v.surface_group == nil {
		v.surface_group = make_group(
			r,
			l[.Surface],
			{
				r.materials.handle,
				r.cube_view,
				r.glow_cube_view,
				r.linear,
				v.occlusion.view,
				v.thin_depth.view,
				v.shadow.view,
				r.compare,
				v.contact[0].view,
			},
		)
	}
	if v.lines_group == nil && v.lines.handle != nil {
		v.lines_group = make_group(r, l[.Lines], {v.lines.handle})
	}
	mask := v.mask.view if v.mask.view != nil else r.blank.view
	for i in 0 ..< BLOOM_LEVELS * 2 - 1 {
		if v.bloom_group[i] != nil {
			continue
		}
		source: Target
		if i == 0 {
			source = v.color
		} else if i < BLOOM_LEVELS {
			source = v.bloom[i - 1]
		} else {
			source = v.bloom[BLOOM_LEVELS * 2 - 1 - i]
		}
		value := Bloom_Uniform {
			texel = {1 / f32(source.size.x), 1 / f32(source.size.y)},
		}
		if i >= BLOOM_LEVELS {
			value.texel *= 0.5
		}
		write_uniform(r, &v.bloom_step[i], &value)
		v.bloom_group[i] = make_group(r, l[.Bloom], {v.bloom_step[i].handle, source.view, mask, r.linear})
	}
	if v.show_group == nil {
		value: Show_Uniform
		write_uniform(r, &v.show, &value)
		v.show_group = make_group(r, l[.Composite], {v.show.handle, v.color.view, v.bloom[0].view, mask, r.linear})
	}
}

@(private)
item_bounds :: proc(it: ^core.Draw_Item, m: ^Mesh_Slot) -> core.Aabb {
	b := it.bounds
	if core.aabb_empty(b) || b.min == b.max {
		return m.bounds
	}
	return b
}

@(private)
outside_view :: proc(m: core.Mat4, b: core.Aabb) -> bool {
	out := u32(0x1f)
	for i in 0 ..< 8 {
		p := m * core.Vec4{b.min.x if i & 1 == 0 else b.max.x, b.min.y if i & 2 == 0 else b.max.y, b.min.z if i & 4 == 0 else b.max.z, 1}
		code: u32
		code |= 1 if p.x < -p.w else 0
		code |= 2 if p.x > p.w else 0
		code |= 4 if p.y < -p.w else 0
		code |= 8 if p.y > p.w else 0
		code |= 16 if p.w <= 0 else 0
		out &= code
	}
	return out != 0
}

@(private)
NO_BOX :: core.Vec4{1, 1, 0, 0}

@(private)
join_box :: proc(a, b: core.Vec4) -> core.Vec4 {
	return {min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w)}
}

@(private)
box_corner :: proc(b: core.Aabb, i: int) -> core.Vec4 {
	return {b.min.x if i & 1 == 0 else b.max.x, b.min.y if i & 2 == 0 else b.max.y, b.min.z if i & 4 == 0 else b.max.z, 1}
}

@(private)
screen_box :: proc(m: core.Mat4, b: core.Aabb) -> (box: core.Vec4) {
	box = NO_BOX
	for i in 0 ..< 8 {
		p := m * box_corner(b, i)
		if p.w <= 0 || p.z > p.w {
			return {0, 0, 1, 1}
		}
		x, y := clamp(p.x / p.w * 0.5 + 0.5, 0, 1), clamp(0.5 - p.y / p.w * 0.5, 0, 1)
		box = join_box(box, {x, y, x, y})
	}
	return
}

@(private)
scissor_box :: proc(p: Open_Pass, box: core.Vec4, room: f32) -> (pixels: int) {
	size := core.Vec2{f32(p.size.x), f32(p.size.y)}
	lo := linalg.max(linalg.floor(box.xy * size - room), core.Vec2(0))
	hi := linalg.min(linalg.ceil(box.zw * size + room), size)
	if hi.x <= lo.x || hi.y <= lo.y {
		return 0
	}
	wgpu.RenderPassEncoderSetScissorRect(p.handle, u32(lo.x), u32(lo.y), u32(hi.x - lo.x), u32(hi.y - lo.y))
	return int(hi.x - lo.x) * int(hi.y - lo.y)
}

@(private)
STILL_PIXELS :: f32(1.0 / 16)

@(private)
barely_moved :: proc(was, now: core.Mat4, b: core.Aabb, size: [2]u32) -> bool {
	if core.aabb_empty(b) {
		return false
	}
	mid, half := (b.min + b.max) * 0.5, (b.max - b.min) * 0.5
	reach := linalg.length(half)
	wide := core.Aabb{{mid.x - reach * 1.6, mid.y - reach * 1.6, b.min.z}, {mid.x + reach * 1.6, mid.y + reach * 1.6, b.max.z}}
	screen := core.Vec2{f32(size.x), f32(size.y)} * 0.5
	for box in ([2]core.Aabb{b, wide}) {
		for i in 0 ..< 8 {
			p, q := was * box_corner(box, i), now * box_corner(box, i)
			if p.w <= 0 || q.w <= 0 {
				return false
			}
			d := (p.xy / p.w - q.xy / q.w) * screen
			if !(linalg.dot(d, d) < STILL_PIXELS * STILL_PIXELS) {
				return false
			}
		}
	}
	return true
}

@(private)
srgb_color :: proc(c: core.Color) -> core.Vec4 {
	return {to_linear(clamp(c.r, 0, 1)), to_linear(clamp(c.g, 0, 1)), to_linear(clamp(c.b, 0, 1)), clamp(c.a, 0, 1)}
}

@(private)
push_box :: proc(lines: ^[dynamic]Gpu_Line, b: core.Aabb, m: core.Mat4, px: f32) {
	corner :: proc(b: core.Aabb, m: core.Mat4, i: int) -> core.Vec3 {
		return (m * core.Vec4{b.min.x if i & 1 == 0 else b.max.x, b.min.y if i & 2 == 0 else b.max.y, b.min.z if i & 4 == 0 else b.max.z, 1}).xyz
	}
	accent := srgb_color(ACCENT)
	size := b.max - b.min
	pad := max(size.x, size.y, size.z) * 0.012
	box := core.Aabb{b.min - pad, b.max + pad}
	for i in 0 ..< 8 {
		for axis in uint(0) ..< 3 {
			j := i ~ (1 << axis)
			p, q := corner(box, m, i), corner(box, m, j)
			if i < j {
				c := accent
				c.a = 0.28
				append(lines, Gpu_Line{{p.x, p.y, p.z, px}, {q.x, q.y, q.z, 0}, c})
			}
			length := linalg.length(q - p)
			if length <= 0 {
				continue
			}
			tick := min(length * 0.5, linalg.length((m * core.Vec4{size.x, size.y, size.z, 0}).xyz) * 0.055)
			e := p + (q - p) * (tick / length)
			append(lines, Gpu_Line{{p.x, p.y, p.z, px * 1.8}, {e.x, e.y, e.z, 0}, accent})
		}
	}
}

@(private)
view_collect :: proc(r: ^Renderer, v: ^View_State, vp: ^core.Viewport, view_proj: core.Mat4, back, eye: core.Vec3, scale: f32) {
	clear(&v.gpu_items)
	clear(&v.gpu_lines)
	clear(&v.solid)
	clear(&v.fade)
	clear(&v.marked)
	clear(&v.noded)
	clear(&r.scratch_items)
	v.bounds = core.EMPTY_AABB
	v.masked = false
	v.marked_box = NO_BOX
	v.solid_box = NO_BOX
	r.collect_index += 1
	unit_px := f32(v.size.y) / max(2 * camera_extent(vp.camera, 1).y, 1e-12)
	for &it, i in vp.items {
		m, found := &r.meshes[it.mesh]
		if !found || it.opacity <= 0.004 {
			continue
		}
		world := core.aabb_transform(m.bounds, it.xform)
		v.bounds = core.aabb_union(v.bounds, world)
		if it.wire_box {
			push_box(&v.gpu_lines, item_bounds(&it, m), it.xform, scale)
		}
		r.stats.items += 1
		pick := lod_level(m, lod_pick(&it.xform, world, back, eye, vp.camera.ortho, unit_px))
		if m.stamp != r.collect_index {
			m.stamp = r.collect_index
			m.pick = pick
		}
		m.pick = min(m.pick, pick)
		center := (world.min + world.max) * 0.5
		det := linalg.determinant(core.Mat3(it.xform))
		append(
			&r.scratch_items,
			Order {
				item = i,
				mesh = it.mesh,
				depth = linalg.dot(eye - center, back),
				fade = it.opacity < 0.996,
				open = !m.closed || det < 0,
			},
		)
	}
	slice.sort_by(r.scratch_items[:], proc(a, b: Order) -> bool {
		if a.fade != b.fade {
			return b.fade
		}
		if a.fade {
			return a.depth > b.depth if a.depth != b.depth else a.item < b.item
		}
		if a.open != b.open {
			return b.open
		}
		return a.mesh < b.mesh if a.mesh != b.mesh else a.item < b.item
	})
	for o in r.scratch_items {
		it := &vp.items[o.item]
		at := u32(len(v.gpu_items))
		det := linalg.determinant(core.Mat3(it.xform))
		append(
			&v.gpu_items,
			Gpu_Item {
				xform = it.xform,
				tint = srgb_color(it.tint),
				look = {it.outline, it.glow, clamp(it.opacity, 0, 1), 0},
				ids = {it.highlight, 1 if det < 0 else 0, 0, 0},
			},
		)
		one := Run{o.mesh, at, 1, o.open}
		box := screen_box(view_proj * it.xform, r.meshes[o.mesh].bounds)
		if it.outline > 0 || it.glow > 0 {
			append(&v.marked, one)
		}
		if it.highlight != 0 {
			append(&v.noded, one)
		}
		if it.outline > 0 || it.glow > 0 || it.highlight != 0 {
			v.masked = true
			v.marked_box = join_box(v.marked_box, box)
		}
		list := &v.fade if o.fade else &v.solid
		if !o.fade {
			v.solid_box = join_box(v.solid_box, box)
			if len(list) > 0 {
				last := &list[len(list) - 1]
				if last.mesh == o.mesh && last.open == o.open {
					last.count += 1
					continue
				}
			}
		}
		append(list, one)
	}
	for run in v.solid {
		if run.count == 1 && outside_view(view_proj * v.gpu_items[run.first].xform, r.meshes[run.mesh].bounds) {
			r.stats.culled += 1
		}
	}
}

@(private)
view_uniform :: proc(r: ^Renderer, v: ^View_State, vp: ^core.Viewport, scale: f32) {
	u := &v.values
	cam := vp.camera
	aspect := f32(v.size.x) / f32(v.size.y)
	back, right, up := camera_basis(cam)
	eye := camera_eye(cam)
	extent := camera_extent(cam, aspect)
	u.view = view_matrix(cam)
	u.view_proj = proj_matrix(cam, aspect) * u.view
	u.inv_view = {
		right.x, up.x, back.x, eye.x,
		right.y, up.y, back.y, eye.y,
		right.z, up.z, back.z, eye.z,
		0, 0, 0, 1,
	}
	view_collect(r, v, vp, u.view_proj, back, eye, scale)
	b := v.bounds
	if core.aabb_empty(b) {
		reach := cam.distance * 0.3
		b = {cam.target - reach, cam.target + reach}
		b.min.z = min(b.min.z, 0)
	}
	size := b.max - b.min
	radius := max(linalg.length(size) * 0.5, 1e-3)
	center := (b.min + b.max) * 0.5
	light := linalg.normalize(LIGHT_DIR)
	lx := linalg.normalize(linalg.cross(core.Vec3{0, 0, 1}, light))
	ly := linalg.cross(light, lx)
	lo, hi := core.Vec3(max(f32)), core.Vec3(min(f32))
	for i in 0 ..< 8 {
		p := core.Vec3{b.min.x if i & 1 == 0 else b.max.x, b.min.y if i & 2 == 0 else b.max.y, b.min.z if i & 4 == 0 else b.max.z}
		q := core.Vec3{linalg.dot(p, lx), linalg.dot(p, ly), -linalg.dot(p, light)}
		lo = linalg.min(lo, q)
		hi = linalg.max(hi, q)
	}
	span := max(hi.x - lo.x, hi.y - lo.y) * 0.5 * 1.08 + 1e-4
	mx, my := (lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5
	near, far := lo.z - radius * 0.05, hi.z + radius * 3
	depth := far - near
	u.light_proj = {
		lx.x / span, lx.y / span, lx.z / span, -mx / span,
		ly.x / span, ly.y / span, ly.z / span, -my / span,
		-light.x / depth, -light.y / depth, -light.z / depth, -near / depth,
		0, 0, 0, 1,
	}
	ground := b.min.z - radius * 0.0015
	contact_height := max(radius * 0.55, 1e-3)
	contact := max(size.x, size.y) * 0.5 * 1.25 + radius * 0.25
	u.contact_proj = {
		1 / contact, 0, 0, -center.x / contact,
		0, 1 / contact, 0, -center.y / contact,
		0, 0, 0, 0.5,
		0, 0, 0, 1,
	}
	texel := span * 2 / f32(v.shadow_size)
	v.reach = span * 2
	u.eye = {eye.x, eye.y, eye.z, 1 if cam.ortho else 0}
	u.light = {light.x, light.y, light.z, math.sin(cam.yaw)}
	n := linalg.length(vp.section.xyz)
	u.section = vp.section / n if n > 1e-6 else {0, 0, 1, max(f32)}
	u.size = {f32(v.size.x), f32(v.size.y), scale, extent.y * 2 * (1 if cam.ortho else max(cam.distance, 1e-3)) / f32(v.size.y)}
	u.proj = {extent.x, extent.y, camera_near(cam), radius * 3.2}
	u.shade = {1 if vp.grid else 0, 1 if vp.section_on && n > 1e-6 else 0, 1 if vp.shadows else 0, radius * 0.16}
	u.ground = {center.x, center.y, math.cos(cam.yaw), ground}
	u.reach = {contact_height, texel * 1.4, 0.032, depth * 0.11 / (span * 2)}
	u.accent = srgb_color(ACCENT)
}

@(private)
bind_scene :: proc(pass: wgpu.RenderPassEncoder, v: ^View_State) {
	wgpu.RenderPassEncoderSetBindGroup(pass, 0, v.scene_group)
}

@(private)
draw_runs :: proc(r: ^Renderer, p: Open_Pass, v: ^View_State, runs: []Run, pipe, open_pipe: Pipe, cull: bool, skip_open := false) {
	cast_px := f32(v.shadow_size) / max(v.reach, 1e-12)
	current := Pipe.Prefilter
	for &run in runs {
		m, found := &r.meshes[run.mesh]
		if !found || (skip_open && run.open) {
			continue
		}
		if cull && run.count == 1 && outside_view(v.values.view_proj * v.gpu_items[run.first].xform, m.bounds) {
			continue
		}
		want := open_pipe if run.open else pipe
		if want != current {
			wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[want])
			current = want
		}
		level := m.pick
		if !cull {
			grow: f32
			for &it in v.gpu_items[run.first:][:run.count] {
				grow = max(grow, linalg.length(it.xform[0].xyz), linalg.length(it.xform[1].xyz), linalg.length(it.xform[2].xyz))
			}
			level = lod_level(m, cast_px * grow)
		}
		indices := bind_mesh(p.handle, m, level)
		wgpu.RenderPassEncoderDrawIndexed(p.handle, indices, run.count, 0, 0, run.first)
		count_draw(r, p.kind, int(indices / 3) * int(run.count))
	}
}

@(private)
depth_target :: proc(view: wgpu.TextureView, clear: f32, keep: bool, load := false) -> wgpu.RenderPassDepthStencilAttachment {
	return {
		view = view,
		depthLoadOp = .Load if load else .Clear,
		depthStoreOp = .Store if keep else .Discard,
		depthClearValue = clear,
	}
}

@(private)
draw_screen :: proc(r: ^Renderer, p: Open_Pass, pipe: Pipe, groups: ..wgpu.BindGroup) {
	wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[pipe])
	for g, i in groups {
		wgpu.RenderPassEncoderSetBindGroup(p.handle, u32(i), g)
	}
	wgpu.RenderPassEncoderDraw(p.handle, 3, 1, 0, 0)
	count_draw(r, p.kind, 1)
}

@(private)
view_prepare :: proc(r: ^Renderer, v: ^View_State, vp: ^core.Viewport, size: [2]u32, scale: f32) -> (dirty: bool) {
	view_targets(r, v, size)
	h := hash_value(1, r.mesh_version)
	h = hash_value(h, r.material_version)
	h = hash_value(h, vp.section)
	h = hash_value(h, vp.section_on)
	h = hash_value(h, vp.shadows)
	h = hash_value(h, vp.grid)
	h = hash_value(h, scale)
	for &it in vp.items {
		h = hash_bytes(h, &it.xform, size_of(it.xform))
		h = hash_value(h, it.mesh)
		h = hash_value(h, [4]f32{it.tint.r, it.tint.g, it.tint.b, it.tint.a})
		h = hash_value(h, [4]f32{it.outline, it.glow, it.opacity, 1 if it.wire_box else 0})
		h = hash_value(h, it.highlight)
		h = hash_value(h, it.bounds)
	}
	scene := h
	h = hash_value(h, vp.camera)
	seen := v.seen_hash
	v.seen_hash = h
	if v.drawn && !r.force {
		if h == v.view_hash {
			return false
		}
		if scene == v.scene_hash && h != seen {
			next := proj_matrix(vp.camera, f32(v.size.x) / f32(v.size.y)) * view_matrix(vp.camera)
			if barely_moved(v.drawn_proj, next, v.bounds, v.size) {
				r.lagging = true
				return false
			}
		}
	}
	v.view_hash = h
	v.scene_hash = scene
	view_uniform(r, v, vp, scale)
	v.drawn_proj = v.values.view_proj
	write_uniform(r, &v.uniform, &v.values)
	if len(v.gpu_items) == 0 {
		append(&v.gpu_items, Gpu_Item{})
	}
	if reserve_buffer(r, &v.items, {.Storage}, len(v.gpu_items) * size_of(Gpu_Item)) {
		drop_group(&v.scene_group)
	}
	write_buffer(r, &v.items, v.gpu_items[:])
	if len(v.gpu_lines) > 0 {
		if reserve_buffer(r, &v.lines, {.Storage}, len(v.gpu_lines) * size_of(Gpu_Line)) {
			drop_group(&v.lines_group)
		}
		write_buffer(r, &v.lines, v.gpu_lines[:])
	}
	if v.masked {
		view_mask_targets(r, v)
	}
	view_groups(r, v)
	return true
}

@(private)
encode_thin :: proc(r: ^Renderer, v: ^View_State, cut: bool) {
	depth := depth_target(v.thin_z.view, 0, false)
	thin := open_pass(r, .Prepass, v.thin_depth.size, {color_target(v.thin_depth.view), color_target(v.thin_normal.view)}, &depth)
	bind_scene(thin.handle, v)
	draw_runs(r, thin, v, v.solid[:], .Prepass_Front if cut else .Prepass, .Prepass_Cut, true)
	if cut {
		draw_runs(r, thin, v, v.solid[:], .Prepass_Cap, .Prepass_Cut, true, true)
	}
	close_pass(r, thin)
	raw := open_pass(r, .Occlusion, v.occlusion.size, {color_target(v.occlusion_raw.view, {1, 1, 1, 1})})
	raw_pixels := scissor_box(raw, v.solid_box, 4)
	if raw_pixels > 0 {
		draw_screen(r, raw, .Occlusion, v.scene_group, v.occ_group)
	}
	close_pass(r, raw, raw_pixels)
	blur := open_pass(r, .Occlusion, v.occlusion.size, {color_target(v.occlusion.view, {1, 1, 1, 1})})
	blur_pixels := scissor_box(blur, v.solid_box, 4)
	if blur_pixels > 0 {
		draw_screen(r, blur, .Occlusion_Blur, v.scene_group, v.blur_group)
	}
	close_pass(r, blur, blur_pixels)
}

@(private)
encode_main :: proc(r: ^Renderer, v: ^View_State, cut, floor: bool) {
	depth := depth_target(v.depth_ms.view, 0, len(v.noded) > 0)
	p := open_pass(r, .Main, v.size, {color_target(v.color_ms.view, {}, v.color.view)}, &depth)
	bind_scene(p.handle, v)
	wgpu.RenderPassEncoderSetBindGroup(p.handle, 1, v.surface_group)
	if cut {
		draw_runs(r, p, v, v.solid[:], .Surface_Front, .Surface_Cut, true)
		draw_runs(r, p, v, v.solid[:], .Edge_Front, .Edge, true)
		draw_runs(r, p, v, v.solid[:], .Surface_Cap, .Surface_Cut, true, true)
		draw_runs(r, p, v, v.solid[:], .Edge_Cap, .Edge, true, true)
	} else {
		draw_runs(r, p, v, v.solid[:], .Surface, .Surface_Open, true)
	}
	if floor {
		wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[.Floor])
		wgpu.RenderPassEncoderDraw(p.handle, 4, 1, 0, 0)
		count_draw(r, .Main, 2)
	}
	for i in 0 ..< len(v.fade) {
		one := v.fade[i:i + 1]
		if cut {
			for pipe in ([4]Pipe{.Fade_Depth_Cut, .Fade_Depth_Edge, .Fade_Cut, .Fade_Edge}) {
				draw_runs(r, p, v, one, pipe, pipe, true)
			}
		} else {
			draw_runs(r, p, v, one, .Fade_Depth, .Fade_Depth, true)
			draw_runs(r, p, v, one, .Fade, .Fade, true)
		}
	}
	if len(v.gpu_lines) > 0 {
		wgpu.RenderPassEncoderSetBindGroup(p.handle, 1, v.lines_group)
		wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[.Line_Near])
		wgpu.RenderPassEncoderDraw(p.handle, 6, u32(len(v.gpu_lines)), 0, 0)
		count_draw(r, .Main, len(v.gpu_lines) * 2)
	}
	close_pass(r, p)
}

@(private)
view_encode :: proc(r: ^Renderer, v: ^View_State, vp: ^core.Viewport) {
	cut := v.values.shade.y > 0.5
	floor := vp.shadows || vp.grid
	h := hash_value(2, r.mesh_version)
	h = hash_value(h, v.values.section)
	h = hash_value(h, cut)
	h = hash_value(h, floor)
	for run in v.solid {
		h = hash_value(h, run.mesh)
		for &it in v.gpu_items[run.first:][:run.count] {
			h = hash_bytes(h, &it.xform, size_of(it.xform))
		}
	}
	if h != v.shadow_hash || r.force {
		v.shadow_hash = h
		if vp.shadows {
			depth := depth_target(v.shadow.view, 1, true)
			p := open_pass(r, .Shadow, v.shadow.size, {}, &depth)
			bind_scene(p.handle, v)
			pipe := Pipe.Shadow_Cut if cut else Pipe.Shadow
			draw_runs(r, p, v, v.solid[:], pipe, pipe, false)
			close_pass(r, p)
		} else {
			v.shadow_hash = 0
		}
		if floor {
			p := open_pass(r, .Contact, v.contact[0].size, {color_target(v.contact[0].view)})
			bind_scene(p.handle, v)
			draw_runs(r, p, v, v.solid[:], .Contact, .Contact, false)
			close_pass(r, p)
			for i in 0 ..< 2 {
				q := open_pass(r, .Contact, v.contact[0].size, {color_target(v.contact[1 - i].view)})
				draw_screen(r, q, .Soften, v.soften_group[i])
				close_pass(r, q)
			}
		}
	}
	encode_thin(r, v, cut)
	encode_main(r, v, cut, floor)
	if v.masked {
		depth := depth_target(v.depth_ms.view, 0, false, len(v.noded) > 0)
		p := open_pass(r, .Mask, v.size, {color_target(v.mask_ms.view, {}, v.mask.view)}, &depth)
		bind_scene(p.handle, v)
		node := Pipe.Mask_Node_Cut if cut else Pipe.Mask_Node
		draw_runs(r, p, v, v.marked[:], .Mask_All_Cut if cut else .Mask_All, .Mask_All_Cut if cut else .Mask_All_Open, true)
		draw_runs(r, p, v, v.noded[:], node, node, true)
		close_pass(r, p)
		v.mask_live = true
	} else if v.mask_live {
		v.mask_live = false
		p := open_pass(r, .Mask, v.mask.size, {color_target(v.mask.view)})
		close_pass(r, p)
	}
	for i in 0 ..< BLOOM_LEVELS {
		p := open_pass(r, .Bloom, v.bloom[i].size, {color_target(v.bloom[i].view)})
		draw_screen(r, p, .Bright if i == 0 else .Down, v.bloom_group[i])
		close_pass(r, p)
	}
	for i in 0 ..< BLOOM_LEVELS - 1 {
		to := BLOOM_LEVELS - 2 - i
		p := open_pass(r, .Bloom, v.bloom[to].size, {color_target(v.bloom[to].view, {}, nil, true)})
		draw_screen(r, p, .Up, v.bloom_group[BLOOM_LEVELS + i])
		close_pass(r, p)
	}
	v.drawn = true
	r.stats.views_drawn += 1
}

@(private)
view_show :: proc(r: ^Renderer, p: Open_Pass, v: ^View_State, vp: ^core.Viewport, scale: f32) {
	lo := linalg.max(linalg.round(vp.rect.xy * scale), core.Vec2(0))
	hi := linalg.min(linalg.round((vp.rect.xy + vp.rect.zw) * scale), core.Vec2{f32(p.size.x), f32(p.size.y)})
	if hi.x <= lo.x || hi.y <= lo.y {
		return
	}
	wgpu.RenderPassEncoderSetScissorRect(p.handle, u32(lo.x), u32(lo.y), u32(hi.x - lo.x), u32(hi.y - lo.y))
	draw_screen(r, p, .Composite, v.show_group)
}

@(private)
view_show_values :: proc(r: ^Renderer, v: ^View_State, vp: ^core.Viewport, clear_color: core.Color, scale: f32) {
	corner := linalg.round(vp.rect.xy * scale)
	size := linalg.max(linalg.round(vp.rect.zw * scale), core.Vec2(1))
	near := core.Vec2(2 * scale + 2 / r.governor_state.scale) / size
	value := Show_Uniform {
		rect   = {corner.x, corner.y, size.x, size.y},
		clear  = clear_color,
		accent = ACCENT,
		look   = {vp.exposure if vp.exposure > 0 else 1, 1 if v.masked else 0, scale, 0},
		marked = {v.marked_box.x - near.x, v.marked_box.y - near.y, v.marked_box.z + near.x, v.marked_box.w + near.y},
	}
	write_uniform(r, &v.show, &value)
}
