package main

import "core:math"
import "core:math/linalg"
import "../../src/gfx"
import "../../tests/gfx/shapes"
import "z:core"

Stage :: struct {
	r:     gfx.Renderer,
	list:  core.Draw_List,
	items: [dynamic]core.Draw_Item,
}

stage: Stage

mat :: proc(name: string) -> core.Material_Id {
	list := core.MATERIALS
	id, _ := core.find_material(list[:], name)
	return id
}

at :: proc(x, y, z: f32) -> core.Mat4 {
	return linalg.matrix4_translate_f32({x, y, z})
}

spin :: proc(degrees: f32, axis: core.Vec3) -> core.Mat4 {
	return linalg.matrix4_rotate_f32(math.to_radians(degrees), axis)
}

put :: proc(id: u64, m: core.Mesh) {
	m := m
	gfx.mesh_put(&stage.r, id, &m)
	core.mesh_destroy(&m)
}

add :: proc(id: u64, xform: core.Mat4) -> ^core.Draw_Item {
	append(&stage.items, core.Draw_Item{mesh = id, xform = xform, opacity = 1})
	return &stage.items[len(stage.items) - 1]
}

start :: proc(size: [2]int, scale: f32) {
	gfx.resize(&stage.r, size)
	l := &stage.list
	for &p in l.prims {
		clear(&p)
	}
	clear(&l.clips)
	clear(&l.viewports)
	clear(&stage.items)
	l.scale = scale
	l.size = {f32(size.x) / scale, f32(size.y) / scale}
	append(&l.clips, core.Vec4{0, 0, l.size.x, l.size.y})
	l.clear = core.DARK.bg
	l.pointer = {-1000, -1000}
	l.reduce_transparency = false
}

text :: proc(layer: core.Layer, font: core.Font_Id, size: f32, p: core.Vec2, color: core.Color, s: string) -> f32 {
	f := gfx.font(font)
	pen := p
	pen.y = math.round(pen.y * stage.list.scale) / stage.list.scale
	for r in s {
		i := int(r) - f.first
		if i < 0 || i >= len(f.glyphs) || f.glyphs[i].advance == 0 {
			i = int('?') - f.first
		}
		g := f.glyphs[i]
		if g.size.x > 0 {
			append(&stage.list.prims[layer], core.Prim{kind = .Glyph, rect = {pen.x + g.offset.x * size, pen.y + g.offset.y * size, g.size.x * size, g.size.y * size}, uv = g.uv, color = color})
		}
		pen.x += g.advance * size
	}
	return pen.x - p.x
}

rect :: proc(layer: core.Layer, r: core.Vec4, color: core.Color, radius: f32 = 0) -> ^core.Prim {
	append(&stage.list.prims[layer], core.Prim{kind = .Rect, rect = r, color = color, radius = radius})
	return &stage.list.prims[layer][len(stage.list.prims[layer]) - 1]
}

glass :: proc(r: core.Vec4, radius: f32, press: f32 = 0, merge: u32 = 0, opacity: f32 = 1) {
	append(&stage.list.prims[.Glass], core.Prim{kind = .Glass, rect = r, radius = radius, press = press, merge = merge, uv = {opacity, 0, 0, 0}})
}

meshes :: proc() {
	put(1, shapes.round_box({38, 28, 9}, 5, mat("pla_black"), 11))
	put(2, shapes.cylinder(20, 7, 1.6, mat("alu_6061"), 12, 7))
	put(3, shapes.capsule(62, 9, mat("alu_6061"), 13))
	put(4, shapes.gear(28, 14.4, 16.4, 4, 3, mat("brass"), 14))
	put(5, shapes.cylinder(9.6, 11, 1.2, mat("pla_black"), 15))
	put(6, shapes.torus(12, 1.5, mat("rubber"), 16))
	put(7, shapes.round_box({15, 9, 1}, 0.4, mat("mask_black"), 17))
	put(8, shapes.cylinder(2.6, 2.2, 0.5, mat("stainless"), 18))
	put(9, shapes.round_box({3.4, 3.4, 0.6}, 0.2, mat("epoxy"), 19))
	put(10, shapes.round_box({0.9, 0.5, 0.3}, 0.15, mat("led"), 20))
	for name, i in ([?]string{"pla_black", "pla_white", "petg", "pc", "alu_6061", "alu_black", "stainless", "titanium", "brass", "copper", "gold", "ceramic"}) {
		put(u64(100 + i), shapes.torus(7, 5.2, mat(name), u32(100 + i)))
	}
	hollow := shapes.round_box({30, 20, 16}, 5, mat("pla_white"), 31)
	inner := shapes.round_box({26, 16, 12}, 3, mat("pla_white"), 31)
	for i := 0; i < len(inner.indices); i += 3 {
		inner.indices[i], inner.indices[i + 1] = inner.indices[i + 1], inner.indices[i]
	}
	for &v in inner.vertices {
		v.normal = -v.normal
	}
	shapes.append_mesh(&hollow, inner, 1)
	core.mesh_destroy(&inner)
	put(30, hollow)
}

robot :: proc() {
	add(1, at(0, 0, 9))
	for x in ([2]f32{-31, 31}) {
		for y in ([2]f32{-21, 21}) {
			add(8, at(x, y, 19))
		}
	}
	add(2, at(-12, 0, 25))
	add(6, at(-12, 0, 32.5))
	add(5, at(-12, 0, 40))
	lift := at(-12, 0, 52) * spin(-32, {0, 1, 0})
	add(3, lift * at(31, 0, 0) * spin(90, {0, 1, 0}))
	add(4, lift * at(0, 13, 0) * spin(90, {1, 0, 0}))
	add(4, lift * at(62, 13, 0) * spin(90, {1, 0, 0}))
	add(5, lift * at(62, 0, 0) * spin(90, {1, 0, 0}))
	add(7, at(20, 0, 19.2))
	add(9, at(18, 0, 20.6))
	add(10, at(28, 5, 20.4))
	add(10, at(28, 2, 20.4))
}

camera := core.Camera{target = {6, 0, 40}, yaw = -0.95, pitch = 0.33, distance = 330, fov = 0.5}

view :: proc(r: core.Vec4) -> ^core.Viewport {
	append(&stage.list.viewports, core.Viewport{id = 1, rect = r, camera = camera, items = stage.items[:], grid = true, shadows = true, exposure = 1})
	return &stage.list.viewports[len(stage.list.viewports) - 1]
}

shot_product :: proc() {
	start({1600, 1000}, 1)
	robot()
	view({0, 0, 1600, 1000})
}

shot_materials :: proc() {
	start({1600, 900}, 1)
	for i in 0 ..< 12 {
		add(u64(100 + i), at((f32(i % 6) - 2.5) * 29, (0.5 - f32(i / 6)) * 30, 0) * spin(62, {1, 0, 0}) * spin(20, {0, 1, 0}))
	}
	v := view({0, 0, 1600, 900})
	v.camera = {target = {0, 0, 0}, yaw = -math.PI * 0.5, pitch = 0.62, distance = 300, fov = 0.5}
	v.grid = false
}

width :: proc(id: core.Font_Id, size: f32, s: string) -> (w: f32) {
	f := gfx.font(id)
	for r in s {
		w += f.glyphs[int(r) - f.first].advance * size
	}
	return
}

label :: proc(layer: core.Layer, p: core.Vec2, color: core.Color, s: string) {
	text(layer, .Medium, 12, p, color, s)
}

shot_ui :: proc(scale: f32) {
	start({int(1200 * scale), int(760 * scale)}, scale)
	t := core.DARK
	pen := f32(40)
	for size in ([?]f32{11, 12, 13, 14, 17, 22, 34, 56}) {
		pen += size * 1.45
		text(.Base, .Regular, size, {40, pen}, t.text, "Mounting plate 60 x 40 mm, 4 holes")
		if size < 23 {
			text(.Base, .Medium, size, {420, pen}, t.text, "SECTION 02")
			text(.Base, .Mono, size, {600, pen}, t.muted, "r=3.25mm 4.7uF 10k 0x1F")
		}
	}
	label(.Base, {40, 420}, t.muted, "← ↑ → ↓ ↗ ° × ± µ Ω ⌀ • ✓ … ≤ ≥ ≈ ∞ √ ▲ ▼ ⌘ ⇧ é ü ñ ß Å “quoted” – —")
	rect(.Base, {40, 440, 1120, 1}, t.line)
	x := f32(40)
	for r in ([?]f32{0, 4, 12, 30}) {
		p := rect(.Base, {x, 470, 120, 60}, t.panel, r)
		p.border = 1
		p.color2 = t.line
		x += 140
	}
	g := rect(.Base, {x, 470, 120, 60}, {0.25, 0.26, 0.27, 1}, 12)
	g.color2 = {0.06, 0.06, 0.07, 1}
	x += 150
	a := rect(.Base, {x, 480, 110, 40}, t.accent, 20)
	a.glow = {t.accent.r, t.accent.g, t.accent.b, 0.7}
	a.glow_radius = 26
	text(.Base, .Medium, 13, {x + 34, 504.5}, t.on_accent, "Create")
	x += 160
	soft := rect(.Base, {x, 480, 90, 40}, {1, 1, 1, 0.8}, 10)
	soft.softness = 8
	rings := &stage.list.prims[.Base]
	append(rings, core.Prim{kind = .Ring, rect = {40, 570, 60, 60}, border = 2, color = t.line})
	append(rings, core.Prim{kind = .Ring, rect = {40, 570, 60, 60}, border = 2, color = t.accent, uv = {-math.PI * 0.5, 4.1, 0, 0}, glow = {t.accent.r, t.accent.g, t.accent.b, 0.6}, glow_radius = 10})
	append(rings, core.Prim{kind = .Ring, rect = {120, 570, 60, 60}, border = 8, color = t.text, uv = {0, 1.6, 0, 0}})
	append(rings, core.Prim{kind = .Segment, rect = {210, 580, 330, 620}, border = 1, color = t.text, color2 = t.text})
	append(rings, core.Prim{kind = .Segment, rect = {210, 600, 330, 640}, border = 6, color = t.accent, color2 = {1, 0.2, 0.2, 1}})
	append(rings, core.Prim{kind = .Bezier, rect = {380, 575, 560, 640}, uv = {470, 575, 470, 640}, border = 1.5, color = t.line, color2 = t.accent})
	append(rings, core.Prim{kind = .Bezier, rect = {380, 640, 560, 575}, uv = {470, 640, 470, 575}, border = 2, color = t.accent, color2 = t.accent, glow = {t.accent.r, t.accent.g, t.accent.b, 0.55}, glow_radius = 14})
	append(rings, core.Prim{kind = .Bezier, rect = {620, 640, 740, 640}, uv = {900, 540, 460, 540}, border = 3, color = t.text, color2 = t.muted})
	append(&stage.list.clips, core.Vec4{800, 570, 90, 60})
	hidden := rect(.Base, {780, 590, 200, 80}, t.alert, 14)
	hidden.clip = 1
	for i in 0 ..< 24 {
		rect(.Base, {920 + f32(i) * 4.25, 570, 1, 60}, t.muted)
	}
	text(.Base, .Medium, 40, {40, 716}, t.text, "ZCAD")
	glowing := len(stage.list.prims[.Base])
	text(.Base, .Medium, 40, {170, 716}, t.accent, "Armed ✓")
	for &p in stage.list.prims[.Base][glowing:] {
		p.glow = {t.accent.r, t.accent.g, t.accent.b, 0.5}
		p.glow_radius = 14
	}
}

checker :: proc(w, h, cell: f32) {
	for y in 0 ..< int(h / cell) + 1 {
		for x in 0 ..< int(w / cell) + 1 {
			on := (x + y) % 2 == 0
			rect(.Base, {f32(x) * cell, f32(y) * cell, cell, cell}, {0.9, 0.9, 0.9, 1} if on else {0.08, 0.08, 0.09, 1})
		}
	}
}

shot_glass :: proc() {
	start({1200, 700}, 1)
	checker(400, 700, 20)
	g := rect(.Base, {400, 0, 400, 700}, {0.95, 0.35, 0.1, 1})
	g.color2 = {0.1, 0.2, 0.9, 1}
	pen := f32(30)
	for pen < 700 {
		text(.Base, .Medium, 26, {410, pen}, {1, 1, 1, 1}, "Refraction bends the text")
		text(.Base, .Regular, 15, {820, pen}, core.DARK.text, "The quick brown fox jumps over the lazy dog 0123")
		pen += 34
	}
	for column in 0 ..< 3 {
		x := f32(column) * 400
		glass({x + 60, 60, 280, 64}, 32)
		glass({x + 60, 160, 120, 120}, 30)
		glass({x + 220, 160, 64, 64}, 32, 1)
		glass({x + 60, 320, 280, 180}, 34)
		glass({x + 60, 540, 90, 56}, 28, 0, u32(column + 1))
		glass({x + 146, 540, 56, 56}, 28, 0, u32(column + 1))
		glass({x + 212, 540, 56, 56}, 28, 0, u32(column + 1), 1)
		glass({x + 290, 540, 56, 56}, 28, 0, 0, 0.35)
	}
	stage.list.pointer = {280, 330}
}

chrome :: proc(w, h: f32) {
	t := core.DARK
	text(.Base, .Medium, 15, {28, 38}, t.text, "ZCAD")
	label(.Base, {w * 0.5 - 70, 38}, t.text, "3D")
	label(.Base, {w * 0.5 - 14, 38}, t.muted, "PCB")
	label(.Base, {w * 0.5 + 52, 38}, t.muted, "AST")
	rect(.Base, {w * 0.5 - 70, 48, 16, 1}, t.accent)
	label(.Base, {w - 150, 38}, t.muted, "gripper_arm.zcad")
	label(.Base, {28, h - 32}, t.muted, "12 PARTS  •  184 g")
	bar := core.Vec4{w * 0.5 - 330, h - 104, 660, 60}
	glass(bar, 30)
	text(.Glass, .Regular, 15, {bar.x + 28, bar.y + 35.5}, {1, 1, 1, 0.92}, "Make the base 10 mm wider and add a cable slot")
	knob := rect(.Glass, {bar.x + bar.z - 50, bar.y + 10, 40, 40}, t.accent, 20)
	knob.glow = {t.accent.r, t.accent.g, t.accent.b, 0.35}
	knob.glow_radius = 18
	text(.Glass, .Medium, 17, {bar.x + bar.z - 36, bar.y + 36}, t.on_accent, "↑")
	for name, i in ([?]string{"Move", "Section", "Explode"}) {
		x := w - 116
		y := h * 0.5 - 90 + f32(i) * 58
		glass({x, y, 88, 44}, 22, 1 if i == 1 else 0, 9)
		text(.Glass, .Medium, 13, {math.round(x + 44 - width(.Medium, 13, name) * 0.5), y + 26.5}, t.accent if i == 1 else t.text, name)
	}
	stage.list.pointer = {w - 60, h * 0.5}
}

shot_app :: proc(scale: f32) {
	start({int(1440 * scale), int(900 * scale)}, scale)
	robot()
	view({0, 0, 1440, 900})
	chrome(1440, 900)
}

shot_reduced :: proc() {
	shot_app(1)
	stage.list.reduce_transparency = true
}

shot_section :: proc() {
	start({1600, 1000}, 1)
	robot()
	v := view({0, 0, 1600, 1000})
	v.section = {0, -1, 0, 0}
	v.section_on = true
}

shot_shell :: proc() {
	start({1200, 800}, 1)
	add(30, at(0, 0, 16))
	add(4, at(0, 0, 16))
	v := view({0, 0, 1200, 800})
	v.camera = {target = {0, 0, 15}, yaw = -1.0, pitch = 0.5, distance = 150, fov = 0.5}
	v.section = {0, -0.94, 0.34, 3}
	v.section_on = true
}

shot_select :: proc() {
	start({1600, 1000}, 1)
	robot()
	stage.items[0].highlight = 11
	stage.items[5].outline = 1
	stage.items[5].wire_box = true
	arm := &stage.items[8]
	arm.outline = 1
	arm.glow = 1
	stage.items[7].opacity = 0.35
	stage.items[9].tint = {1, 0.21, 0.21, 0.7}
	view({0, 0, 1600, 1000})
}

shot_ortho :: proc() {
	start({1000, 700}, 1)
	robot()
	v := view({0, 0, 500, 700})
	v.camera.ortho = true
	v.camera.pitch = math.PI * 0.5
	v.camera.yaw = -math.PI * 0.5
	v.camera.distance = 230
	w := view({500, 0, 500, 700})
	w.id = 2
	w.camera.ortho = true
	w.camera.pitch = 0
	w.camera.yaw = -math.PI * 0.5
	w.camera.distance = 230
	w.items[0].wire_box = true
	rect(.Base, {500, 0, 1, 700}, core.DARK.line)
}

Shot :: struct {
	name: string,
	run:  proc(),
}

SHOTS := [?]Shot {
	{"product", shot_product},
	{"materials", shot_materials},
	{"ui_1x", proc() {shot_ui(1)}},
	{"ui_2x", proc() {shot_ui(2)}},
	{"ui_1_5x", proc() {shot_ui(1.5)}},
	{"glass", shot_glass},
	{"app", proc() {shot_app(1)}},
	{"app_2x", proc() {shot_app(2)}},
	{"app_reduced", shot_reduced},
	{"section", shot_section},
	{"shell", shot_shell},
	{"select", shot_select},
	{"ortho", shot_ortho},
}
