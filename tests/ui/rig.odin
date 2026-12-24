package test_ui

import "core:testing"
import "z:core"
import "z:ui"

Rig :: struct {
	c:      ui.Ctx,
	in_:    core.Input,
	fonts:  [core.Font_Id]core.Font,
	glyphs: []core.Glyph,
	list:   ^core.Draw_List,
}

Build :: #type proc(c: ^ui.Ctx, user: rawptr)

make_glyphs :: proc() -> []core.Glyph {
	g := make([]core.Glyph, 0x500 - 32)
	for &x, i in g {
		x.advance = 0.5
		x.size = {0.5, 0.7} if i > 0 else {}
		x.offset = {0, -0.7}
		x.uv = {f32(i), 0, 1, 1}
	}
	g['i' - 32].advance = 0.25
	for i in 0x300 - 32 ..< 0x370 - 32 {
		g[i].advance = 0
	}
	return g
}

rig_make :: proc(allocator := context.allocator) -> ^Rig {
	r := new(Rig)
	r.glyphs = make_glyphs()
	for &f in r.fonts {
		f = {
			ascent  = 0.8,
			descent = 0.2,
			line    = 1.2,
			first   = 32,
			glyphs  = r.glyphs,
		}
	}
	ui.init(&r.c, {.Regular = &r.fonts[.Regular], .Medium = &r.fonts[.Medium], .Mono = &r.fonts[.Mono]}, allocator)
	r.in_.size = {800, 600}
	r.in_.scale = 1
	r.in_.dt = 1.0 / 60
	r.in_.mouse = {-1e6, -1e6}
	return r
}

rig_free :: proc(r: ^Rig) {
	ui.destroy(&r.c)
	delete(r.glyphs)
	free(r)
}

step :: proc(r: ^Rig, build: Build, user: rawptr = nil) {
	r.in_.time += f64(r.in_.dt)
	ui.begin(&r.c, &r.in_)
	build(&r.c, user)
	r.list = ui.end(&r.c)
	r.in_.pressed = {}
	r.in_.released = {}
	r.in_.keys_pressed = {}
	r.in_.text = ""
	r.in_.wheel = {}
	r.in_.pinch = 0
}

steps :: proc(r: ^Rig, n: int, build: Build, user: rawptr = nil) {
	for _ in 0 ..< n {
		step(r, build, user)
	}
}

move :: proc(r: ^Rig, p: core.Vec2) {
	r.in_.mouse = p
}

press :: proc(r: ^Rig) {
	r.in_.pressed += {.Left}
	r.in_.down += {.Left}
}

release :: proc(r: ^Rig) {
	r.in_.released += {.Left}
	r.in_.down -= {.Left}
}

click :: proc(r: ^Rig, p: core.Vec2, build: Build, user: rawptr = nil) {
	move(r, p)
	step(r, build, user)
	press(r)
	step(r, build, user)
	release(r)
	step(r, build, user)
	step(r, build, user)
}

key :: proc(r: ^Rig, k: core.Key_Code, build: Build, user: rawptr = nil, mods: bit_set[core.Mod] = {}) {
	r.in_.keys_pressed = {k}
	r.in_.mods = mods
	step(r, build, user)
	r.in_.mods = {}
}

type_text :: proc(r: ^Rig, s: string, build: Build, user: rawptr = nil) {
	r.in_.text = s
	step(r, build, user)
}

centre :: proc(v: core.Vec4) -> core.Vec2 {
	return {v.x + v.z * 0.5, v.y + v.w * 0.5}
}

near :: proc(t: ^testing.T, a, b, tolerance: f32, loc := #caller_location) {
	testing.expectf(t, abs(a - b) <= tolerance, "%v is not within %v of %v", a, tolerance, b, loc = loc)
}
