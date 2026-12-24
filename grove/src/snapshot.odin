package grove

// A small CPU rasteriser for frames, so that an agent on a machine without a
// display can still look at what the program draws.

import "core:math"
import "core:slice"
import gfx "../runtime/gfx"
import rl "vendor:raylib"

FONT_DATA :: #load("../assets/JetBrainsMono-Regular.ttf")
FONT_BASE :: 64

@(private = "file")
glyphs: [^]rl.GlyphInfo

@(private = "file")
Canvas :: struct { px: []gfx.Color, w, h: int }

@(private = "file")
blend :: proc(c: ^Canvas, x, y: int, color: gfx.Color, cover: f32) {
	if x < 0 || y < 0 || x >= c.w || y >= c.h || cover <= 0 { return }
	p := &c.px[y * c.w + x]
	a := clamp(cover, 0, 1) * f32(color.a) / 255
	for i in 0 ..< 3 { p[i] = u8(f32(p[i]) + (f32(color[i]) - f32(p[i])) * a + 0.5) }
}
// Fill every pixel whose signed distance to a shape is negative, with a one
// pixel soft edge.
@(private = "file")
fill :: proc(c: ^Canvas, lo, hi: gfx.Vec2, color: gfx.Color, shape: $S, dist: proc(s: S, p: gfx.Vec2) -> f32) {
	x0, y0 := max(int(lo.x) - 1, 0), max(int(lo.y) - 1, 0)
	x1, y1 := min(int(hi.x) + 2, c.w), min(int(hi.y) + 2, c.h)
	for y in y0 ..< y1 { for x in x0 ..< x1 { blend(c, x, y, color, 0.5 - dist(shape, {f32(x) + 0.5, f32(y) + 0.5})) } }
}

render_png :: proc(f: ^gfx.Frame) -> []u8 {
	w, h := clamp(int(f.size.x), 1, 4096), clamp(int(f.size.y), 1, 4096)
	c := Canvas{make([]gfx.Color, w * h, context.temp_allocator), w, h}
	slice.fill(c.px, gfx.BLACK)
	length :: proc(v: gfx.Vec2) -> f32 { return math.sqrt(v.x * v.x + v.y * v.y) }
	Box :: struct { mid, half: gfx.Vec2, r, thick: f32 }
	box :: proc(s: Box, p: gfx.Vec2) -> f32 {
		q := gfx.Vec2{abs(p.x - s.mid.x), abs(p.y - s.mid.y)} - s.half + s.r
		d := length({max(q.x, 0), max(q.y, 0)}) + min(max(q.x, q.y), 0) - s.r
		return max(d, -d - s.thick) if s.thick > 0 else d
	}
	for cmd in f.cmds[:min(f.count, gfx.MAX_CMDS)] {
		a, b := gfx.Vec2{cmd.p[0], cmd.p[1]}, gfx.Vec2{cmd.p[2], cmd.p[3]}
		switch cmd.kind {
		case .Clear: for &p in c.px { p = {cmd.color.r, cmd.color.g, cmd.color.b, 255} }
		case .Rect:       fill(&c, a, a + b, cmd.color, Box{a + b / 2, b / 2, min(cmd.size, min(b.x, b.y) / 2), 0}, box)
		case .Rect_Lines: fill(&c, a, a + b, cmd.color, Box{a + b / 2, b / 2, 0, max(cmd.size, 1)}, box)
		case .Circle:     fill(&c, a - cmd.size, a + cmd.size, cmd.color, [3]f32{a.x, a.y, cmd.size}, proc(s: [3]f32, p: gfx.Vec2) -> f32 { return length(p - s.xy) - s.z })
		case .Ring:
			fill(&c, a - cmd.size, a + cmd.size, cmd.color, [4]f32{a.x, a.y, cmd.size, b.x}, proc(s: [4]f32, p: gfx.Vec2) -> f32 { d := length(p - s.xy); return max(d - s.z, s.z - s.w - d) })
		case .Line:
			r := cmd.size / 2
			lo, hi := gfx.Vec2{min(a.x, b.x), min(a.y, b.y)} - r, gfx.Vec2{max(a.x, b.x), max(a.y, b.y)} + r
			fill(&c, lo, hi, cmd.color, [5]f32{a.x, a.y, b.x, b.y, r}, proc(s: [5]f32, p: gfx.Vec2) -> f32 {
				a, b := gfx.Vec2{s[0], s[1]}, gfx.Vec2{s[2], s[3]}
				ab, ap := b - a, p - a
				t := clamp((ap.x * ab.x + ap.y * ab.y) / max(ab.x * ab.x + ab.y * ab.y, 1e-6), 0, 1)
				return length(ap - ab * t) - s[4]
			})
		case .Triangle:
			t := [3]gfx.Vec2{a, b, {cmd.p[4], cmd.p[5]}}
			lo := gfx.Vec2{min(t[0].x, t[1].x, t[2].x), min(t[0].y, t[1].y, t[2].y)}
			hi := gfx.Vec2{max(t[0].x, t[1].x, t[2].x), max(t[0].y, t[1].y, t[2].y)}
			fill(&c, lo, hi, cmd.color, t, proc(t: [3]gfx.Vec2, p: gfx.Vec2) -> f32 {
				area := (t[1].x - t[0].x) * (t[2].y - t[0].y) - (t[1].y - t[0].y) * (t[2].x - t[0].x)
				d := f32(-1e9)
				for i in 0 ..< 3 {
					e := t[(i + 1) % 3] - t[i]
					n := (e.x * (p.y - t[i].y) - e.y * (p.x - t[i].x)) / max(length(e), 1e-6)
					d = max(d, -n if area > 0 else n)
				}
				return d
			})
		case .Text:
			if glyphs == nil {
				data := FONT_DATA
				count: i32
				glyphs = rl.LoadFontData(raw_data(data), i32(len(data)), FONT_BASE, nil, 95, .DEFAULT, &count)
			}
			if glyphs == nil { continue }
			scale := cmd.size / FONT_BASE
			at := a
			for ch in text_of(f, cmd) {
				if ch == '\n' { at = {a.x, at.y + cmd.size * 1.3}; continue }
				g := glyphs[int(ch) - 32 if ch >= 32 && ch < 127 else int('?') - 32]
				src := ([^]u8)(g.image.data)
				gw, gh := int(g.image.width), int(g.image.height)
				if src != nil {
					// box filter from the 64px glyph
					for y in 0 ..= int(f32(gh) * scale) { for x in 0 ..= int(f32(gw) * scale) {
						sum, n: f32
						for sy in int(f32(y) / scale) ..< max(int(f32(y + 1) / scale), int(f32(y) / scale) + 1) { for sx in int(f32(x) / scale) ..< max(int(f32(x + 1) / scale), int(f32(x) / scale) + 1) {
							n += 1
							if sx < gw && sy < gh { sum += f32(src[sy * gw + sx]) }
						} }
						blend(&c, int(at.x + f32(g.offsetX) * scale) + x, int(at.y + f32(g.offsetY) * scale) + y, cmd.color, sum / max(n, 1) / 255)
					} }
				}
				at.x += f32(g.advanceX) * scale
			}
		}
	}
	img := rl.Image{raw_data(c.px), i32(w), i32(h), 1, .UNCOMPRESSED_R8G8B8A8}
	size: i32
	data := rl.ExportImageToMemory(img, ".png", &size)
	if data == nil { return nil }
	defer rl.MemFree(data)
	return slice.clone(([^]u8)(data)[:size], context.temp_allocator)
}

// The offsets come from the child process; do not trust them.
text_of :: proc(f: ^gfx.Frame, cmd: gfx.Cmd) -> string {
	from, n := int(cmd.text[0]), int(cmd.text[1])
	if from > gfx.MAX_TEXT || n > gfx.MAX_TEXT - from { return "" }
	return string(f.text[from:from + n])
}
