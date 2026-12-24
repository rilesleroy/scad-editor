package gfx_test

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:log"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "shapes"
import "vendor:wgpu"
import "z:core"
import "z:gfx"

lock: sync.Mutex
shared: gfx.Renderer
started: bool

Scene :: struct {
	list:     core.Draw_List,
	pixels:   []u8,
	size:     [2]int,
	captured: bool,
}

SLACK :: 2
WHITE :: core.Color{1, 1, 1, 1}
BLACK :: core.Color{0, 0, 0, 1}

material :: proc(name: string) -> core.Material_Id {
	list := core.MATERIALS
	id, _ := core.find_material(list[:], name)
	return id
}

renderer :: proc() -> ^gfx.Renderer {
	context.allocator = runtime.default_context().allocator
	if !started {
		started = true
		if gfx.init_headless(&shared, {64, 64}) {
			box := shapes.round_box({10, 10, 10}, 2, material("pla_white"), 7)
			gfx.mesh_put(&shared, 1, &box)
			for i := 0; i < len(box.indices); i += 3 {
				box.indices[i], box.indices[i + 1] = box.indices[i + 1], box.indices[i]
			}
			gfx.mesh_put(&shared, 2, &box)
			core.mesh_destroy(&box)
			shell := shapes.round_box({10, 10, 10}, 1, material("pla_white"), 7)
			inner := shapes.round_box({6, 6, 6}, 1, material("pla_white"), 7)
			for i := 0; i < len(inner.indices); i += 3 {
				inner.indices[i], inner.indices[i + 1] = inner.indices[i + 1], inner.indices[i]
			}
			shapes.append_mesh(&shell, inner, 1)
			gfx.mesh_put(&shared, 3, &shell)
			core.mesh_destroy(&shell)
			core.mesh_destroy(&inner)
			torn := shapes.round_box({10, 10, 10}, 2, material("pla_white"), 7)
			for i := len(torn.indices) - 3; i >= 0; i -= 3 {
				if torn.vertices[torn.indices[i]].pos.y < -9.9 {
					remove_range(&torn.indices, i, i + 3)
				}
			}
			gfx.mesh_put(&shared, 4, &torn)
			core.mesh_destroy(&torn)
		}
	}
	return &shared
}

adapter_text :: proc() -> string {
	if shared.adapter == nil {
		return "no adapter"
	}
	info, _ := wgpu.AdapterGetInfo(shared.adapter)
	defer wgpu.AdapterInfoFreeMembers(info)
	return fmt.tprintf("adapter %q driver %q backend %v type %v", info.device, info.description, info.backendType, info.adapterType)
}

save :: proc(s: ^Scene, name: string) {
	img := image.Image {
		width    = s.size.x,
		height   = s.size.y,
		channels = 4,
		depth    = 8,
	}
	append(&img.pixels, ..s.pixels)
	defer delete(img.pixels)
	path := fmt.tprintf("%s/gfx_%s.png", filepath.dir(os.args[0]), name)
	if err := png.save_to_file(path, &img); err != nil {
		log.errorf("cannot save %s: %v", path, err)
	}
}

begin :: proc(t: ^testing.T, s: ^Scene, size: [2]int, scale: f32 = 1) {
	sync.lock(&lock)
	r := renderer()
	testing.expectf(t, r.state == .Ready, "the renderer is %v: %v", r.state, r.error)
	gfx.resize(r, size)
	s.size = size
	s.list.scale = scale
	s.list.size = {f32(size.x), f32(size.y)} / scale
	s.list.clear = BLACK
	s.list.pointer = {-1000, -1000}
	append(&s.list.clips, core.Vec4{0, 0, s.list.size.x, s.list.size.y})
}

draw :: proc(s: ^Scene) {
	allocator := runtime.default_context().allocator
	delete(s.pixels, allocator)
	gfx.frame(&shared, &s.list)
	s.pixels = gfx.capture(&shared, allocator)
	s.captured = s.pixels != nil
	if !s.captured {
		s.pixels = make([]u8, s.size.x * s.size.y * 4, allocator)
	}
}

end :: proc(s: ^Scene) {
	delete(s.pixels, runtime.default_context().allocator)
	for p in s.list.prims {
		delete(p)
	}
	delete(s.list.clips)
	delete(s.list.viewports)
	sync.unlock(&lock)
}

add :: proc(s: ^Scene, layer: core.Layer, p: core.Prim) {
	append(&s.list.prims[layer], p)
}

at :: proc(s: ^Scene, x, y: int) -> [3]int {
	i := (y * s.size.x + x) * 4
	if i < 0 || i + 3 >= len(s.pixels) {
		return {-1, -1, -1}
	}
	return {int(s.pixels[i]), int(s.pixels[i + 1]), int(s.pixels[i + 2])}
}

near :: proc(a, b: [3]int, slack: int) -> bool {
	return abs(a.r - b.r) <= slack && abs(a.g - b.g) <= slack && abs(a.b - b.b) <= slack
}

ink :: proc(s: ^Scene, x, y, w, h: int) -> (sum: f32, peak: int) {
	for j in y ..< y + h {
		for i in x ..< x + w {
			v := at(s, i, j).g
			sum += f32(v) / 255
			peak = max(peak, v)
		}
	}
	return
}

camera :: proc() -> core.Camera {
	return {target = {0, 0, 0}, yaw = -1, pitch = 0.4, distance = 80, fov = 0.5}
}

view :: proc(s: ^Scene, items: []core.Draw_Item) -> ^core.Viewport {
	append(&s.list.viewports, core.Viewport{id = 1, rect = {0, 0, s.list.size.x, s.list.size.y}, camera = camera(), items = items, exposure = 1})
	return &s.list.viewports[len(s.list.viewports) - 1]
}

@(test)
rect_pixels_are_exact :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {200, 120})
	defer end(&s)
	add(&s, .Base, {kind = .Rect, rect = {10, 10, 40, 30}, color = {1, 0.2, 0.2, 1}})
	add(&s, .Base, {kind = .Rect, rect = {60, 10, 40, 30}, color = {0.2, 0.2, 0.2, 1}, color2 = WHITE, border = 2})
	add(&s, .Base, {kind = .Rect, rect = {110, 10, 40, 100}, color = WHITE, color2 = BLACK})
	append(&s.list.clips, core.Vec4{10, 60, 20, 20})
	add(&s, .Base, {kind = .Rect, rect = {0, 50, 80, 60}, color = WHITE, clip = 1})
	draw(&s)
	testing.expect(t, s.captured)
	testing.expect_value(t, len(s.pixels), 200 * 120 * 4)
	testing.expect(t, near(at(&s, 30, 25), {255, 51, 51}, SLACK))
	testing.expect(t, near(at(&s, 9, 25), {0, 0, 0}, SLACK))
	testing.expect(t, near(at(&s, 10, 10), {255, 51, 51}, SLACK))
	testing.expect(t, near(at(&s, 50, 25), {0, 0, 0}, SLACK))
	testing.expect(t, near(at(&s, 61, 25), {255, 255, 255}, SLACK))
	testing.expect(t, near(at(&s, 62, 25), {51, 51, 51}, SLACK))
	testing.expect(t, at(&s, 130, 15).g > at(&s, 130, 55).g && at(&s, 130, 55).g > at(&s, 130, 105).g)
	testing.expect(t, near(at(&s, 20, 70), {255, 255, 255}, SLACK))
	testing.expect(t, near(at(&s, 9, 70), {0, 0, 0}, SLACK))
	testing.expect(t, near(at(&s, 30, 70), {0, 0, 0}, SLACK))
	testing.expect(t, near(at(&s, 20, 59), {0, 0, 0}, SLACK))
}

@(test)
fractional_scale_keeps_hairlines_and_area :: proc(t: ^testing.T) {
	for scale in ([?]f32{1, 1.25, 1.5, 2, 3}) {
		s: Scene
		begin(t, &s, {300, 300}, scale)
		defer end(&s)
		add(&s, .Base, {kind = .Rect, rect = {5.3, 7.7, 60, 1}, color = WHITE})
		add(&s, .Base, {kind = .Rect, rect = {10.4, 30.6, 40, 40}, radius = 20, color = WHITE})
		draw(&s)
		x := int(30 * scale)
		lit := 0
		for y in 0 ..< int(20 * scale) {
			v := at(&s, x, y).g
			testing.expect(t, v <= SLACK || v >= 255 - SLACK, "a hairline is never blurred")
			lit += 1 if v >= 255 - SLACK else 0
		}
		testing.expect_value(t, lit, max(int(math.floor(scale + 0.5)), 1))
		area, _ := ink(&s, 0, int(20 * scale), 300, 300 - int(20 * scale))
		want := math.PI * 400 * scale * scale
		testing.expectf(t, abs(area - want) < want * 0.01, "circle area %v wanted %v at %v", area, want, scale)
	}
}

@(test)
strokes_have_the_right_coverage :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {400, 200})
	defer end(&s)
	add(&s, .Base, {kind = .Ring, rect = {10, 10, 80, 80}, border = 4, color = WHITE})
	add(&s, .Base, {kind = .Ring, rect = {110, 10, 80, 80}, border = 4, color = WHITE, uv = {0, math.PI * 0.5, 0, 0}})
	add(&s, .Base, {kind = .Segment, rect = {220, 50, 320, 50}, border = 6, color = WHITE, color2 = {1, 0, 0, 1}})
	add(&s, .Base, {kind = .Bezier, rect = {20, 150, 180, 150}, uv = {60, 150, 120, 150}, border = 4, color = WHITE, color2 = WHITE})
	draw(&s)
	ring, _ := ink(&s, 0, 0, 100, 100)
	testing.expectf(t, abs(ring - math.TAU * 38 * 4) < 12, "ring %v", ring)
	testing.expect(t, at(&s, 176, 77).g > 200)
	testing.expect(t, near(at(&s, 123, 23), {0, 0, 0}, SLACK))
	testing.expect(t, near(at(&s, 176, 23), {0, 0, 0}, SLACK))
	testing.expect(t, at(&s, 225, 50).g > 230 && at(&s, 315, 50).g < 25 && at(&s, 315, 50).r > 250)
	line, _ := ink(&s, 10, 130, 180, 40)
	testing.expectf(t, abs(line - (160 * 4 + math.PI * 4)) < 12, "bezier %v", line)
}

@(test)
outer_glow_fades_to_nothing :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {200, 120})
	defer end(&s)
	add(&s, .Base, {kind = .Rect, rect = {60, 40, 80, 40}, radius = 10, color = WHITE, glow = {0, 1, 0, 1}, glow_radius = 20})
	draw(&s)
	last := 256
	for x in 141 ..< 159 {
		v := at(&s, x, 60)
		testing.expect(t, v.g <= last + 1 && v.r < 40)
		last = v.g
	}
	testing.expect(t, at(&s, 142, 60).g > 120)
	testing.expect(t, at(&s, 162, 60).g <= SLACK)
}

glyphs :: proc(s: ^Scene, id: core.Font_Id, size: f32, p: core.Vec2, text: string) {
	f := gfx.font(id)
	pen := p
	for r in text {
		g := f.glyphs[int(r) - f.first]
		add(s, .Base, {kind = .Glyph, rect = {pen.x + g.offset.x * size, pen.y + g.offset.y * size, g.size.x * size, g.size.y * size}, uv = g.uv, color = WHITE})
		pen.x += g.advance * size
	}
}

@(test)
small_text_is_legible :: proc(t: ^testing.T) {
	for scale in ([?]f32{1, 2}) {
		for size in ([?]f32{11, 12, 13, 14}) {
			s: Scene
			begin(t, &s, {int(60 * scale), int(40 * scale)}, scale)
			defer end(&s)
			glyphs(&s, .Regular, size, {10, 25}, "H")
			draw(&s)
			px := size * scale
			covered, peak := ink(&s, 0, 0, s.size.x, s.size.y)
			em := covered / (px * px)
			testing.expectf(t, em > 0.13 && em < 0.27, "H covers %v em at %v x%v", em, size, scale)
			testing.expectf(t, peak > 200, "peak %v at %v x%v", peak, size, scale)
			gap, _ := ink(&s, int((10 + 0.30 * size) * scale), int((25 - 0.62 * size) * scale), max(int(0.12 * px), 1), max(int(0.15 * px), 1))
			testing.expectf(t, gap < 0.25, "the counter of H stays open %v", gap)
		}
	}
}

@(test)
fonts_cover_the_symbols :: proc(t: ^testing.T) {
	sync.guard(&lock)
	for id in core.Font_Id {
		f := gfx.font(id)
		testing.expect(t, f.ascent > 0.6 && f.descent > 0.1 && f.line >= 1)
		for r in "AZaz09°×±µ²³ÅéüßñΩ⌀•✓…←↑→↓–—“”≤≥≈∞√▲▼⌘" {
			i := int(r) - f.first
			ok := i >= 0 && i < len(f.glyphs) && f.glyphs[i].advance > 0 && f.glyphs[i].size.x > 0
			testing.expectf(t, ok, "%v lacks %r", id, r)
		}
		testing.expect(t, f.glyphs[0].advance > 0 && f.glyphs[0].size.x == 0)
	}
	mono := gfx.font(.Mono)
	testing.expect_value(t, mono.glyphs['i' - 32].advance, mono.glyphs['W' - 32].advance)
}

checker :: proc(s: ^Scene, cell: f32 = 10) {
	for y in 0 ..< int(300 / cell) {
		for x in 0 ..< int(400 / cell) {
			if (x + y) % 2 == 0 {
				add(s, .Base, {kind = .Rect, rect = {f32(x) * cell, f32(y) * cell, cell, cell}, color = WHITE})
			}
		}
	}
}

pane :: proc(rect: core.Vec4, radius, opacity: f32, merge: u32 = 0) -> core.Prim {
	return {kind = .Glass, rect = rect, radius = radius, uv = {opacity, 0, 0, 0}, merge = merge}
}

contrast :: proc(s: ^Scene, x, y, w, h: int) -> f32 {
	mean, _ := ink(s, x, y, w, h)
	mean /= f32(w * h)
	sum: f32
	for j in y ..< y + h {
		for i in x ..< x + w {
			d := f32(at(s, i, j).g) / 255 - mean
			sum += d * d
		}
	}
	return math.sqrt(sum / f32(w * h))
}

@(test)
glass_bends_and_fades :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {400, 300})
	defer end(&s)
	checker(&s)
	draw(&s)
	plain := s.pixels
	s.pixels = nil
	defer delete(plain, runtime.default_context().allocator)
	add(&s, .Glass, pane({100, 80, 200, 120}, 30, 1))
	draw(&s)
	differ := 0
	flipped := 0
	for y in 85 ..< 195 {
		for x in 102 ..< 116 {
			a, b := int(plain[(y * 400 + x) * 4]), at(&s, x, y).r
			differ += 1 if abs(a - b) > 40 else 0
			flipped += 1 if (a > 128) != (b > 90) else 0
		}
	}
	testing.expectf(t, differ > 600, "rim differs in %v pixels", differ)
	testing.expectf(t, flipped > 250, "refraction moves the checker in %v pixels", flipped)
	testing.expect(t, near(at(&s, 5, 5), {255, 255, 255}, SLACK))
	testing.expect(t, near(at(&s, 15, 5), {0, 0, 0}, SLACK))
	clear(&s.list.prims[.Glass])
	add(&s, .Glass, pane({100, 80, 200, 120}, 30, 0))
	draw(&s)
	apart := 0
	for v, i in s.pixels {
		apart = max(apart, abs(int(v) - int(plain[i])))
	}
	testing.expectf(t, apart <= 1, "opacity 0 is invisible, largest change %v", apart)
	shift: [3]f32
	for opacity, k in ([3]f32{0.25, 0.5, 1}) {
		s.list.prims[.Glass][0].uv.x = opacity
		draw(&s)
		for v, i in s.pixels {
			shift[k] += abs(f32(v) - f32(plain[i]))
		}
	}
	testing.expect(t, shift[0] > 0 && shift[0] < shift[1] && shift[1] < shift[2], "glass fades in evenly")
}

@(test)
reduced_transparency_is_frostier :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {400, 300})
	defer end(&s)
	checker(&s, 50)
	add(&s, .Glass, pane({50, 50, 300, 200}, 30, 1))
	draw(&s)
	through := contrast(&s, 100, 100, 200, 100)
	s.list.reduce_transparency = true
	draw(&s)
	frosted := contrast(&s, 100, 100, 200, 100)
	testing.expectf(t, through > 0.06, "the backdrop shows through clear glass, contrast %v", through)
	testing.expectf(t, frosted < through * 0.25, "contrast %v then %v", through, frosted)
}

@(test)
merged_glass_has_no_seam :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 120})
	defer end(&s)
	add(&s, .Base, {kind = .Rect, rect = {0, 0, 300, 120}, color = {0.6, 0.6, 0.6, 1}})
	add(&s, .Glass, pane({40, 30, 110, 60}, 30, 1, 5))
	add(&s, .Glass, pane({140, 30, 110, 60}, 30, 0.3, 5))
	draw(&s)
	biggest := 0
	for x in 72 ..< 218 {
		biggest = max(biggest, abs(at(&s, x, 60).g - at(&s, x + 1, 60).g))
	}
	testing.expectf(t, biggest <= 12, "largest step across the join is %v", biggest)
	testing.expect(t, abs(at(&s, 80, 60).g - 153) > abs(at(&s, 210, 60).g - 153) + 10)
	testing.expect_value(t, shared.stats.glass_groups, 1)
}

@(test)
pointer_lights_the_rim :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 120})
	defer end(&s)
	add(&s, .Glass, pane({40, 30, 220, 60}, 30, 1))
	draw(&s)
	before, _ := ink(&s, 200, 30, 60, 60)
	s.list.pointer = {250, 60}
	draw(&s)
	after, _ := ink(&s, 200, 30, 60, 60)
	testing.expectf(t, after > before * 1.1, "%v then %v", before, after)
	testing.expect_value(t, shared.stats.passes, 1)
}

@(test)
solid_is_lit_on_black :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {200, 200})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	view(&s, items)
	draw(&s)
	testing.expect(t, at(&s, 100, 100).g > 60)
	testing.expect(t, at(&s, 2, 2).g < 8)
	covered := 0
	for y in 0 ..< 200 {
		for x in 0 ..< 200 {
			covered += 1 if at(&s, x, y).g > 40 else 0
		}
	}
	testing.expectf(t, covered > 7000 && covered < 16000, "covered %v", covered)
	center := at(&s, 100, 100)
	items[0].mesh = 2
	draw(&s)
	testing.expect(t, near(at(&s, 100, 100), center, 4), "an inside out mesh is corrected")
	items[0].mesh = 1
	items[0].tint = {1, 0, 0, 1}
	draw(&s)
	red := at(&s, 100, 100)
	testing.expect(t, red.r > red.g * 2)
	items[0].tint = {}
	items[0].opacity = 0.3
	draw(&s)
	testing.expect(t, at(&s, 100, 100).g < center.g - 20 && at(&s, 100, 100).g > 10)
	items[0].opacity = 0
	draw(&s)
	testing.expect(t, at(&s, 100, 100).g < 12)
}

Cap_Case :: struct {
	name:   string,
	want:   string,
	change: proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item),
}

CAP_CASES := [?]Cap_Case {
	{"as_tested", "[[146, 145, 142, 255], [145, 144, 141, 255], [145, 144, 142, 255], [120, 119, 117, 255], [146, 145, 142, 255], [146, 145, 142, 255], [145, 144, 141, 255], [120, 119, 117, 255], [145, 145, 142, 255], [146, 145, 142, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {}},
	{"blue_background", "[[146, 145, 142, 255], [145, 144, 141, 255], [145, 144, 142, 255], [120, 119, 117, 255], [146, 145, 142, 255], [146, 145, 142, 255], [145, 144, 141, 255], [120, 119, 117, 255], [145, 145, 142, 255], [146, 145, 142, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {l.clear = {0, 0, 1, 1}}},
	{"no_section", "[[155, 154, 151, 255], [154, 153, 150, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255], [155, 154, 151, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {v.section_on = false}},
	{"open_mesh", "[[146, 145, 142, 255], [145, 144, 141, 255], [145, 144, 142, 255], [120, 119, 117, 255], [146, 145, 142, 255], [146, 145, 142, 255], [145, 144, 141, 255], [120, 119, 117, 255], [145, 145, 142, 255], [146, 145, 142, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {it.mesh = 4}},
	{"half_opacity", "[[92, 91, 89, 255], [91, 90, 88, 255], [91, 91, 89, 255], [73, 72, 71, 255], [92, 91, 89, 255], [92, 91, 89, 255], [91, 91, 89, 255], [73, 72, 71, 255], [92, 91, 89, 255], [92, 91, 89, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {it.opacity = 0.5}},
	{"turned_camera", "[[130, 130, 128, 255], [129, 129, 127, 255], [129, 129, 127, 255], [129, 129, 128, 255], [130, 129, 128, 255], [130, 130, 128, 255], [129, 129, 127, 255], [129, 129, 128, 255], [130, 129, 128, 255], [130, 130, 128, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {
			v.camera.yaw = -1.2
			v.camera.pitch = 0.3
		}},
	{"tilted_plane", "[[161, 160, 157, 255], [160, 159, 156, 255], [161, 160, 156, 255], [141, 140, 136, 255], [161, 160, 157, 255], [161, 160, 157, 255], [161, 160, 156, 255], [142, 141, 138, 255], [161, 160, 157, 255], [161, 160, 157, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {v.section = {0.2, -1, 0.1, 0}}},
	{"ortho", "[[146, 145, 142, 255], [145, 144, 141, 255], [145, 144, 142, 255], [120, 119, 117, 255], [146, 145, 142, 255], [146, 145, 142, 255], [145, 144, 141, 255], [120, 119, 117, 255], [145, 145, 142, 255], [146, 145, 142, 255]]", proc(l: ^core.Draw_List, v: ^core.Viewport, it: ^core.Draw_Item) {v.camera.ortho = true}},
}

explain_cap :: proc(s: ^Scene) {
	context.allocator = context.temp_allocator
	v := &s.list.viewports[0]
	view_before, clear_before, item_before := v^, s.list.clear, v.items[0]
	log.errorf("cap: %s, errors %v %q", adapter_text(), shared.stats.errors, shared.error)
	for c in CAP_CASES {
		v^ = view_before
		v.items[0] = item_before
		v.items[0].mesh = 1
		s.list.clear = clear_before
		c.change(&s.list, v, &v.items[0])
		draw(s)
		row: [10][4]u8
		for &p, i in row {
			copy(p[:], s.pixels[(150 * s.size.x + 130 + i * 4) * 4:][:4])
		}
		log.errorf("cap: %s\n\tgot  %v\n\twant %s", c.name, row, c.want)
		save(s, fmt.tprintf("cap_%s", c.name))
	}
	v^ = view_before
	v.items[0] = item_before
	s.list.clear = clear_before
}

@(test)
section_shows_a_cap :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.camera = {yaw = -math.PI * 0.5, pitch = 0, distance = 80, fov = 0.5}
	v.section = {0, -1, 0, 0}
	v.section_on = true
	draw(&s)
	lines, faces := 0, 0
	for x in 130 ..< 170 {
		g := at(&s, x, 150).g
		lines += 1 if g < 125 else 0
		faces += 1 if g > 130 else 0
	}
	if !testing.expectf(t, lines >= 2 && faces > 20, "hatched cap: %v dark %v bright", lines, faces) {
		explain_cap(&s)
	}
	items[0].mesh = 3
	draw(&s)
	wall := 0
	for x in 80 ..< 110 {
		wall = max(wall, at(&s, x, 150).g)
	}
	testing.expectf(t, wall > 130, "the wall is capped %v", wall)
	hatched := contrast(&s, 125, 125, 50, 50)
	testing.expectf(t, hatched < 0.05, "the cavity stays open %v", hatched)
	v.section_on = false
	draw(&s)
	closed := contrast(&s, 125, 125, 50, 50)
	testing.expectf(t, closed < 0.05, "no hatch without a section %v", closed)
}

@(test)
cut_solids_hide_the_background :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.camera = {yaw = -1.2, pitch = 0.3, distance = 80, fov = 0.5}
	v.section = {0, -1, 0, 0}
	v.section_on = true
	draw(&s)
	black := s.pixels
	s.pixels = nil
	defer delete(black, runtime.default_context().allocator)
	s.list.clear = {0, 0, 1, 1}
	draw(&s)
	testing.expect(t, at(&s, 10, 10).b > 250)
	leaks, worst, seam := 0, 0, 0
	for y in 78 ..< 200 {
		for x in 95 ..< 228 {
			i := (y * 300 + x) * 4 + 2
			leak := abs(int(s.pixels[i]) - int(black[i]))
			leaks += 1 if leak > SLACK else 0
			worst = max(worst, leak)
		}
		seam = max(seam, abs(at(&s, 224, y).g - at(&s, 200, y).g))
	}
	testing.expect(t, seam > 40, "the checked area includes the edge between the cap and a side face")
	testing.expectf(t, leaks == 0, "the background shows through %v pixels, by up to %v; one lost sample of four is 64; %s", leaks, worst, adapter_text())
}

@(test)
highlight_follows_the_cut :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1, highlight = 7}}
	v := view(&s, items)
	v.camera = {yaw = -1.2, pitch = 0.3, distance = 80, fov = 0.5}
	v.section = {0, -1, 0, 0}
	v.section_on = true
	draw(&s)
	rows := 0
	for y in 100 ..< 180 {
		for x in 76 ..< 92 {
			p := at(&s, x, y)
			if p.g > 90 && p.r > 70 && p.b * 2 < p.g {
				rows += 1
				break
			}
		}
	}
	testing.expectf(t, rows >= 76, "the outline follows the cap along %v of 80 rows", rows)
}

@(test)
selection_draws_lime :: proc(t: ^testing.T) {
	lime :: proc(s: ^Scene) -> (n: int) {
		for i := 0; i < len(s.pixels); i += 4 {
			r, g, b := int(s.pixels[i]), int(s.pixels[i + 1]), int(s.pixels[i + 2])
			n += 1 if g > 90 && r > 70 && b * 2 < g else 0
		}
		return
	}
	s: Scene
	begin(t, &s, {240, 240})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	view(&s, items)
	draw(&s)
	testing.expect_value(t, lime(&s), 0)
	items[0].outline = 1
	draw(&s)
	outline := lime(&s)
	testing.expectf(t, outline > 300 && outline < 2500, "outline %v", outline)
	items[0].outline = 0
	items[0].highlight = 7
	draw(&s)
	testing.expect(t, lime(&s) > 300, "a node highlight has an edge")
	items[0].highlight = 8
	draw(&s)
	testing.expect_value(t, lime(&s), 0)
	items[0].highlight = 0
	items[0].wire_box = true
	draw(&s)
	testing.expect(t, lime(&s) > 60, "wire box")
	items[0].wire_box = false
	items[0].glow = 1
	draw(&s)
	halo := at(&s, 38, 120)
	testing.expectf(t, halo.g > 12 && halo.g > halo.b, "glow outside the solid %v", halo)
	items[0].glow = 0
	draw(&s)
	testing.expect_value(t, lime(&s), 0)
}

@(test)
ground_catches_a_shadow :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {300, 300})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.camera.pitch = 0.9
	rect := core.Vec4{0, 0, 300, 300}
	light: [2][32]int
	for on in 0 ..< 2 {
		v.shadows = on == 1
		draw(&s)
		for &value, i in light[on] {
			turn := f32(i) / 32 * math.TAU
			p, ok := gfx.camera_project(v.camera, rect, {math.cos(turn) * 16, math.sin(turn) * 16, -10})
			testing.expect(t, ok)
			value = at(&s, int(p.x), int(p.y)).g
		}
	}
	away := math.atan2(gfx.LIGHT_DIR.y, gfx.LIGHT_DIR.x) + math.PI
	shade, open, unlit: int
	for i in 0 ..< 3 {
		dark := int(math.round((away + f32(i - 1) * 0.3) / math.TAU * 32)) %% 32
		clear := int(math.round((away + 1.4 + f32(i) * 0.2) / math.TAU * 32)) %% 32
		shade += light[1][dark]
		open += light[1][clear]
		unlit += light[0][clear]
	}
	testing.expectf(t, open > shade * 2, "open ground %v, ground opposite the light %v", open, shade)
	testing.expectf(t, open > unlit * 2, "open ground %v, without shadows %v", open, unlit)
}

@(test)
unchanged_frames_cost_nothing :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {200, 200})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.shadows = true
	add(&s, .Overlay, {kind = .Rect, rect = {10, 10, 20, 20}, color = WHITE})
	draw(&s)
	gfx.frame(&shared, &s.list)
	testing.expect(t, shared.stats.skipped)
	testing.expect_value(t, shared.stats.passes, 0)
	s.list.prims[.Overlay][0].rect.x = 12
	gfx.frame(&shared, &s.list)
	testing.expect_value(t, shared.stats.passes, 1)
	testing.expect_value(t, shared.stats.views_reused, 1)
	v.camera.yaw += 0.1
	gfx.frame(&shared, &s.list)
	testing.expect_value(t, shared.stats.pass[.Shadow].passes, 0)
	testing.expect_value(t, shared.stats.pass[.Main].passes, 1)
	items[0].xform = linalg.matrix4_translate_f32({1, 0, 0})
	gfx.frame(&shared, &s.list)
	testing.expect_value(t, shared.stats.pass[.Shadow].passes, 1)
	s.list.prims[.Base] = make([dynamic]core.Prim)
	add(&s, .Base, {kind = .Rect, rect = {50, 10, 20, 20}, color = WHITE})
	gfx.frame(&shared, &s.list)
	testing.expect_value(t, shared.stats.pass[.Main].passes, 0)
	testing.expect_value(t, shared.stats.pass[.Canvas].passes, 1)
}

@(test)
moving_frames_do_not_allocate :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {160, 120})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1, outline = 1, wire_box = true}}
	v := view(&s, items)
	v.shadows = true
	add(&s, .Glass, pane({20, 20, 80, 40}, 20, 1))
	add(&s, .Overlay, {kind = .Rect, rect = {10, 10, 20, 20}, color = WHITE})
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, runtime.default_context().allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	r: gfx.Renderer
	testing.expect(t, gfx.init_headless(&r, {160, 120}))
	box := shapes.round_box({10, 10, 10}, 2, 0)
	gfx.mesh_put(&r, 1, &box)
	core.mesh_destroy(&box)
	for _ in 0 ..< 8 {
		v.camera.yaw += 0.05
		gfx.frame(&r, &s.list)
	}
	before := track.total_allocation_count
	for i in 0 ..< 20 {
		v.camera.yaw += 0.05
		items[0].xform = linalg.matrix4_translate_f32({f32(i), 0, 0})
		s.list.prims[.Overlay][0].rect.x += 1
		gfx.frame(&r, &s.list)
		testing.expect(t, !r.stats.skipped)
	}
	testing.expect_value(t, track.total_allocation_count, before)
	gfx.destroy(&r)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
odd_sizes_are_safe :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {1, 1})
	defer end(&s)
	items := []core.Draw_Item{{mesh = 1, xform = 1, opacity = 1, wire_box = true, glow = 1, outline = 1}, {mesh = 999, xform = 1, opacity = 1}}
	v := view(&s, items)
	v.shadows = true
	v.grid = true
	add(&s, .Glass, pane({-50, -50, 400, 400}, 900, 1))
	add(&s, .Glass, pane({0, 0, 0, 0}, 3, 1))
	add(&s, .Overlay, {kind = .Rect, rect = {0, 0, -5, 0}, color = WHITE, clip = 77})
	add(&s, .Overlay, {kind = .Bezier, rect = {3, 3, 3, 3}, uv = {3, 3, 3, 3}, border = 0, color = WHITE, color2 = WHITE})
	for size in ([?][2]int{{1, 1}, {0, 0}, {-4, 10}, {3, 700}, {700, 3}, {333, 217}, {0, 5}, {64, 64}}) {
		gfx.resize(&shared, size)
		s.size = size
		for rect in ([?]core.Vec4{{0, 0, f32(size.x), f32(size.y)}, {-40, -30, 90, 80}, {5000, 0, 60, 60}, {0, 0, 0, 0}, {10, 10, -20, 4}, {0, 0, math.nan_f32(), 10}}) {
			v.rect = rect
			gfx.frame(&shared, &s.list)
		}
	}
	for camera in ([?]core.Camera{{}, {distance = 1e-6, fov = 1}, {distance = 1e7, fov = 0.1, ortho = true}, {target = {0, 0, 0}, distance = 5, fov = 1}}) {
		v.rect = {0, 0, 64, 64}
		v.camera = camera
		gfx.frame(&shared, &s.list)
	}
	draw(&s)
	testing.expect(t, s.captured)
	testing.expect_value(t, len(s.pixels), 64 * 64 * 4)
	testing.expect_value(t, shared.stats.errors, 0)
	testing.expect_value(t, shared.state, gfx.State.Ready)
}

@(test)
ten_thousand_prims_are_one_draw :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {800, 600})
	defer end(&s)
	for i in 0 ..< 10000 {
		add(&s, .Overlay, {kind = .Rect, rect = {f32(i % 100) * 8, f32(i / 100) * 6, 6, 4}, color = {1, 0.5, 0, 1}, radius = 1})
	}
	draw(&s)
	testing.expect_value(t, shared.stats.draws, 2)
	testing.expect_value(t, shared.stats.prims, 10000)
	testing.expect(t, near(at(&s, 99 * 8 + 3, 99 * 6 + 2), {255, 128, 0}, SLACK))
	testing.expect(t, near(at(&s, 3, 2), {255, 128, 0}, SLACK))
}

@(test)
bad_meshes_are_rejected :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {64, 64})
	defer end(&s)
	context.allocator = runtime.default_context().allocator
	before := shared.stats.rejected_meshes
	bad := shapes.round_box({1, 1, 1}, 0.1, 0)
	defer core.mesh_destroy(&bad)
	bad.indices[4] = 9999999
	gfx.mesh_put(&shared, 50, &bad)
	testing.expect(t, !gfx.mesh_has(&shared, 50))
	testing.expect_value(t, shared.stats.rejected_meshes, before + 1)
	bad.indices[4] = 0
	gfx.mesh_put(&shared, 50, &bad)
	testing.expect(t, gfx.mesh_has(&shared, 50))
	empty: core.Mesh
	gfx.mesh_put(&shared, 50, &empty)
	testing.expect(t, !gfx.mesh_has(&shared, 50))
	gfx.mesh_drop(&shared, 50)
}

@(test)
picking_matches_drawing :: proc(t: ^testing.T) {
	rect := core.Vec4{20, 30, 640, 360}
	for ortho in ([2]bool{false, true}) {
		c := core.Camera{target = {3, -4, 9}, yaw = 0.7, pitch = -0.3, distance = 120, fov = 0.8, ortho = ortho}
		p := core.Vec3{12, 6, -5}
		point, ok := gfx.camera_project(c, rect, p)
		testing.expect(t, ok)
		origin, dir := gfx.camera_ray(c, rect, point)
		miss := linalg.length(linalg.cross(p - origin, dir))
		testing.expectf(t, miss < 0.01, "ray misses by %v", miss)
		testing.expect(t, linalg.dot(p - origin, dir) > 0)
	}
}

@(test)
governor_lowers_and_recovers :: proc(t: ^testing.T) {
	g := gfx.Governor{scale = 1}
	for _ in 0 ..< 200 {
		gfx.governor_step(&g, 16.6, 40, true)
	}
	testing.expect_value(t, g.scale, f32(0.5))
	for _ in 0 ..< 100 {
		gfx.governor_step(&g, 16.6, 15, true)
	}
	testing.expect_value(t, g.scale, f32(0.5))
	for _ in 0 ..< 600 {
		gfx.governor_step(&g, 16.6, 5, true)
	}
	testing.expect_value(t, g.scale, f32(1))
}

@(test)
missing_or_lost_device_is_survivable :: proc(t: ^testing.T) {
	s: Scene
	begin(t, &s, {32, 32})
	defer end(&s)
	context.allocator = runtime.default_context().allocator
	only :: proc(backends: wgpu.InstanceBackendFlags) -> wgpu.Instance {
		extras := wgpu.InstanceExtras {
			sType    = .InstanceExtras,
			backends = backends,
		}
		return wgpu.CreateInstance(&{nextInChain = &extras})
	}
	FOREIGN :: wgpu.InstanceBackendFlags{.DX12} when ODIN_OS == .Darwin else wgpu.InstanceBackendFlags{.Metal}
	r: gfx.Renderer
	usual := only(wgpu.InstanceBackendFlags_Primary)
	testing.expect(t, gfx.init_headless(&r, {32, 32}, usual), "the same path succeeds with the usual backends")
	gfx.destroy(&r)
	wgpu.InstanceRelease(usual)
	foreign_instance := only(FOREIGN)
	testing.expect(t, foreign_instance != nil)
	defer wgpu.InstanceRelease(foreign_instance)
	testing.expect(t, !gfx.init_headless(&r, {32, 32}, foreign_instance))
	testing.expect_value(t, r.state, gfx.State.Failed)
	testing.expectf(t, strings.has_prefix(r.error, "No graphics adapter"), "error is %q", r.error)
	box := shapes.round_box({1, 1, 1}, 0.1, 0)
	defer core.mesh_destroy(&box)
	gfx.mesh_put(&r, 1, &box)
	gfx.frame(&r, &s.list)
	testing.expect(t, gfx.capture(&r) == nil)
	gfx.destroy(&r)
	before := shared.state
	shared.state = .Lost
	gfx.frame(&shared, &s.list)
	testing.expect(t, gfx.capture(&shared) == nil)
	testing.expect(t, !gfx.needs_frame(&shared))
	shared.state = before
}
