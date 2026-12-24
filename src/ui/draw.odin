package ui

import "base:runtime"
import "core:math"
import "z:core"

Run :: struct {
	box:   i32,
	first: i32,
	count: i32,
	next:  i32,
}

@(private)
prim :: #force_inline proc(c: ^Ctx, kind: core.Prim_Kind) -> ^core.Prim {
	p: ^core.Prim
	if c.pen.recording {
		p = record_prim(c)
	} else {
		p = push_raw(&c.lists[c.cur].prims[c.pen.layer])
	}
	p^ = {}
	p.kind = kind
	p.clip = c.pen.clip
	return p
}

@(private)
record_prim :: proc(c: ^Ctx) -> ^core.Prim {
	box := current(c)
	n := len(c.runs)
	at := i32(len(c.canvas))
	if n > 0 && c.runs[n - 1].box == box {
		c.runs[n - 1].count += 1
	} else {
		append(&c.runs, Run{box, at, 1, -1})
		b := &c.boxes[box]
		if b.run < 0 {
			b.run = i32(n)
		} else {
			r := b.run
			for c.runs[r].next >= 0 {
				r = c.runs[r].next
			}
			c.runs[r].next = i32(n)
		}
	}
	return push_raw(&c.canvas)
}

@(private)
tone :: #force_inline proc(c: ^Ctx, col: Color) -> Color {
	return {col.r, col.g, col.b, col.a * c.pen.alpha}
}

draw_rect :: proc(c: ^Ctx, r: Vec4, col: Color, radius: f32 = 0) {
	p := prim(c, .Rect)
	p.rect = r
	p.color = tone(c, col)
	p.radius = radius
}

draw_gradient :: proc(c: ^Ctx, r: Vec4, top, bottom: Color, radius: f32 = 0) {
	p := prim(c, .Rect)
	p.rect = r
	p.color = tone(c, top)
	p.color2 = tone(c, bottom)
	p.radius = radius
}

draw_shadow :: proc(c: ^Ctx, r: Vec4, col: Color, softness: f32, radius: f32 = 0) {
	p := prim(c, .Rect)
	p.rect = r
	p.color = tone(c, col)
	p.radius = radius
	p.softness = softness
}

draw_outline :: proc(c: ^Ctx, r: Vec4, line: Color, width: f32 = 1, radius: f32 = 0, fill := Color{}) {
	p := prim(c, .Rect)
	p.rect = r
	p.color = tone(c, fill)
	p.color2 = tone(c, line)
	p.border = width
	p.radius = radius
}

draw_glow :: proc(c: ^Ctx, r: Vec4, fill, glow: Color, glow_radius: f32, radius: f32 = 0) {
	p := prim(c, .Rect)
	p.rect = r
	p.color = tone(c, fill)
	p.glow = tone(c, glow)
	p.glow_radius = glow_radius
	p.radius = radius
}

draw_line :: proc(c: ^Ctx, a, b: Vec2, col: Color, width: f32 = 1) {
	draw_line_gradient(c, a, b, col, col, width)
}

draw_line_gradient :: proc(c: ^Ctx, a, b: Vec2, from, to: Color, width: f32 = 1) {
	p := prim(c, .Segment)
	p.rect = {a.x, a.y, b.x, b.y}
	p.color = tone(c, from)
	p.color2 = tone(c, to)
	p.border = width
}

draw_curve :: proc(c: ^Ctx, p0, p1, p2, p3: Vec2, from, to: Color, width: f32 = 1, glow := Color{}, glow_radius: f32 = 0) {
	p := prim(c, .Bezier)
	p.rect = {p0.x, p0.y, p3.x, p3.y}
	p.uv = {p1.x, p1.y, p2.x, p2.y}
	p.color = tone(c, from)
	p.color2 = tone(c, to)
	p.border = width
	p.glow = tone(c, glow)
	p.glow_radius = glow_radius
}

draw_link :: proc(c: ^Ctx, a, b: Vec2, from, to: Color, width: f32 = 1) {
	reach := max(24, abs(b.x - a.x) * 0.5)
	draw_curve(c, a, {a.x + reach, a.y}, {b.x - reach, b.y}, b, from, to, width)
}

draw_ring :: proc(c: ^Ctx, centre: Vec2, radius: f32, col: Color, width: f32 = 1, start: f32 = 0, sweep: f32 = 0) {
	p := prim(c, .Ring)
	p.rect = {centre.x - radius, centre.y - radius, radius * 2, radius * 2}
	p.uv = {start, sweep, 0, 0}
	p.color = tone(c, col)
	p.border = width
	p.radius = radius
}

draw_disc :: proc(c: ^Ctx, centre: Vec2, radius: f32, col: Color) {
	draw_rect(c, {centre.x - radius, centre.y - radius, radius * 2, radius * 2}, col, radius)
}

draw_polyline :: proc(c: ^Ctx, points: []Vec2, col: Color, width: f32 = 1, closed := false) {
	for i in 1 ..< len(points) {
		draw_line(c, points[i - 1], points[i], col, width)
	}
	if closed && len(points) > 2 {
		draw_line(c, points[len(points) - 1], points[0], col, width)
	}
}

draw_text :: proc(c: ^Ctx, s: string, at: Vec2, t: Text_Style, col := Color{}, align: f32 = 0) -> f32 {
	x := at.x
	if align != 0 {
		x -= measure(c, s, t) * align
	}
	return paint_line(c, s, {x, at.y}, t, col if col.a > 0 else t.color)
}

@(private)
baseline_in :: #force_inline proc(f: ^core.Font, t: Text_Style, top, height: f32) -> f32 {
	return top + (height + (f.ascent - f.descent) * t.size) * 0.5
}

draw_text_in :: proc(c: ^Ctx, s: string, r: Vec4, t: Text_Style, col := Color{}, align: f32 = 0) {
	f := c.fonts[t.font]
	if f == nil || len(s) == 0 {
		return
	}
	full := measure(c, s, t)
	cut, clipped := ellipsize_to(c, s, t, r.z, full)
	x := r.x
	if align != 0 && !clipped {
		x += (r.z - full) * align
	}
	y := baseline_in(f, t, r.y, r.w)
	if !c.pen.recording {
		y = math.round(y * c.input.scale) / max(c.input.scale, 1) if c.input.scale >= 1 else y
	}
	colour := col if col.a > 0 else t.color
	pen := paint_line(c, cut, {x, y}, t, colour)
	if clipped {
		paint_line(c, ellipsis_of(f), {pen, y}, t, colour)
	}
}

@(private)
paint_line :: proc(c: ^Ctx, s: string, at: Vec2, t: Text_Style, col: Color) -> f32 {
	t := t
	f := c.fonts[t.font]
	x := at.x
	if f == nil || len(s) == 0 {
		return x
	}
	ink := tone(c, col)
	if ink.a <= 0.002 {
		return x + measure(c, s, t)
	}
	digit := digit_advance(f)
	size := t.size
	out: ^[dynamic]core.Prim
	if !c.pen.recording {
		out = &c.lists[c.cur].prims[c.pen.layer]
		need := len(out) + len(s)
		if need > cap(out) {
			reserve(out, max(need, cap(out) * 2, 1024))
		}
	}
	for i := 0; i < len(s); {
		r, n := next_rune(s, i)
		i += n
		g := glyph_of(f, r)
		if g == nil {
			continue
		}
		w := g.advance * size
		shift: f32
		if t.tabular && r >= '0' && r <= '9' {
			shift = (digit * size - w) * 0.5
			w = digit * size
		}
		if g.size.x > 0 {
			p: ^core.Prim
			if out != nil {
				k := len(out)
				(^runtime.Raw_Dynamic_Array)(out).len = k + 1
				p = &raw_data(out^)[k]
			} else {
				p = record_prim(c)
			}
			p^ = {
				kind  = .Glyph,
				clip  = c.pen.clip,
				rect  = {x + shift + g.offset.x * size, at.y + g.offset.y * size, g.size.x * size, g.size.y * size},
				uv    = g.uv,
				color = ink,
			}
		}
		x += w + t.tracking
	}
	return x
}

Icon :: enum u8 {
	None,
	Mic,
	Send,
	Plus,
	Minus,
	Eye,
	Eye_Off,
	Lock,
	Unlock,
	Cube,
	Board,
	Graph,
	Tree,
	Explode,
	Undo,
	Redo,
	Export,
	Play,
	Stop,
	Search,
	Close,
	Chevron_Right,
	Chevron_Down,
	Warning,
	Check,
	Menu,
	Settings,
	Folder,
	Ruler,
	Section,
	Target,
	Joint,
	Chip,
	Chat,
	Copy,
	Trash,
}

@(private)
Glyph_Pen :: struct {
	c:      ^Ctx,
	origin: Vec2,
	unit:   f32,
	turn:   Vec2,
	col:    Color,
	width:  f32,
}

@(private)
at_pen :: #force_inline proc(g: ^Glyph_Pen, x, y: f32) -> Vec2 {
	dx, dy := x - 12, y - 12
	return g.origin + Vec2{dx * g.turn.x - dy * g.turn.y, dx * g.turn.y + dy * g.turn.x} * g.unit
}

@(private)
path :: proc(g: ^Glyph_Pen, points: ..Vec2) {
	for i in 1 ..< len(points) {
		draw_line(g.c, at_pen(g, points[i - 1].x, points[i - 1].y), at_pen(g, points[i].x, points[i].y), g.col, g.width)
	}
}

@(private)
arc :: proc(g: ^Glyph_Pen, x, y, r: f32, start: f32 = 0, sweep: f32 = 0) {
	draw_ring(g.c, at_pen(g, x, y), r * g.unit + g.width * 0.5, g.col, g.width, start * math.RAD_PER_DEG, sweep * math.RAD_PER_DEG)
}

@(private)
bend :: proc(g: ^Glyph_Pen, a, b, d, e: Vec2) {
	draw_curve(g.c, at_pen(g, a.x, a.y), at_pen(g, b.x, b.y), at_pen(g, d.x, d.y), at_pen(g, e.x, e.y), g.col, g.col, g.width)
}

@(private)
frame_box :: proc(g: ^Glyph_Pen, x, y, w, h: f32, radius: f32 = 1) {
	o := at_pen(g, x, y)
	half := g.width * 0.5
	draw_outline(g.c, {o.x - half, o.y - half, w * g.unit + g.width, h * g.unit + g.width}, g.col, g.width, radius * g.unit)
}

draw_icon :: proc(c: ^Ctx, icon: Icon, r: Vec4, col: Color, width: f32 = 1.5, turn: f32 = 0) {
	side := min(r.z, r.w)
	g := Glyph_Pen{c, {r.x + r.z * 0.5, r.y + r.w * 0.5}, side / 24, {1, 0}, col, width}
	if turn != 0 {
		g.turn = {math.cos(turn), math.sin(turn)}
	}
	switch icon {
	case .None:
	case .Mic:
		frame_box(&g, 9, 3, 6, 11, 3)
		arc(&g, 12, 11, 7, 0, 180)
		path(&g, {12, 18}, {12, 21})
		path(&g, {8.5, 21}, {15.5, 21})
	case .Send:
		path(&g, {12, 20}, {12, 4.5})
		path(&g, {5.5, 11}, {12, 4.5}, {18.5, 11})
	case .Plus:
		path(&g, {12, 5}, {12, 19})
		path(&g, {5, 12}, {19, 12})
	case .Minus:
		path(&g, {5, 12}, {19, 12})
	case .Eye, .Eye_Off:
		bend(&g, {2.5, 12}, {6.5, 4.5}, {17.5, 4.5}, {21.5, 12})
		bend(&g, {2.5, 12}, {6.5, 19.5}, {17.5, 19.5}, {21.5, 12})
		arc(&g, 12, 12, 3)
		if icon == .Eye_Off {
			path(&g, {4, 20}, {20, 4})
		}
	case .Lock:
		frame_box(&g, 5, 11, 14, 9, 1)
		path(&g, {8, 11}, {8, 8})
		path(&g, {16, 11}, {16, 8})
		arc(&g, 12, 8, 4, 180, 180)
	case .Unlock:
		frame_box(&g, 5, 11, 14, 9, 1)
		path(&g, {8, 11}, {8, 7})
		arc(&g, 12, 7, 4, 180, 160)
	case .Cube:
		path(&g, {12, 3}, {20, 7.5}, {20, 16.5}, {12, 21}, {4, 16.5}, {4, 7.5}, {12, 3})
		path(&g, {4, 7.5}, {12, 12}, {20, 7.5})
		path(&g, {12, 12}, {12, 21})
	case .Board:
		frame_box(&g, 3.5, 5, 17, 14, 1)
		frame_box(&g, 9.5, 9.5, 5, 5, 0.5)
		path(&g, {3.5, 12}, {9.5, 12})
		path(&g, {14.5, 11}, {17.5, 11}, {17.5, 8})
		path(&g, {12, 14.5}, {12, 19})
	case .Graph:
		arc(&g, 5.5, 12, 2.5)
		arc(&g, 18.5, 6, 2.5)
		arc(&g, 18.5, 18, 2.5)
		bend(&g, {8, 12}, {12, 12}, {12, 6}, {16, 6})
		bend(&g, {8, 12}, {12, 12}, {12, 18}, {16, 18})
	case .Tree:
		path(&g, {4, 5}, {12, 5})
		path(&g, {6.5, 5}, {6.5, 19}, {10, 19})
		path(&g, {6.5, 12}, {10, 12})
		path(&g, {12, 12}, {20, 12})
		path(&g, {12, 19}, {20, 19})
	case .Explode:
		frame_box(&g, 9, 9, 6, 6, 0.5)
		path(&g, {7, 7}, {3.5, 3.5})
		path(&g, {3.5, 7}, {3.5, 3.5}, {7, 3.5})
		path(&g, {17, 7}, {20.5, 3.5})
		path(&g, {17, 3.5}, {20.5, 3.5}, {20.5, 7})
		path(&g, {7, 17}, {3.5, 20.5})
		path(&g, {3.5, 17}, {3.5, 20.5}, {7, 20.5})
		path(&g, {17, 17}, {20.5, 20.5})
		path(&g, {17, 20.5}, {20.5, 20.5}, {20.5, 17})
	case .Undo:
		path(&g, {8, 4.5}, {4, 8.5}, {8, 12.5})
		path(&g, {4, 8.5}, {14, 8.5})
		arc(&g, 14, 13.5, 5, -90, 180)
		path(&g, {14, 18.5}, {9, 18.5})
	case .Redo:
		path(&g, {16, 4.5}, {20, 8.5}, {16, 12.5})
		path(&g, {20, 8.5}, {10, 8.5})
		arc(&g, 10, 13.5, 5, 90, 180)
		path(&g, {10, 18.5}, {15, 18.5})
	case .Export:
		path(&g, {12, 15}, {12, 3.5})
		path(&g, {7.5, 8}, {12, 3.5}, {16.5, 8})
		path(&g, {4, 14}, {4, 20}, {20, 20}, {20, 14})
	case .Play:
		path(&g, {7.5, 4.5}, {19, 12}, {7.5, 19.5}, {7.5, 4.5})
	case .Stop:
		o := at_pen(&g, 6.5, 6.5)
		draw_rect(c, {o.x, o.y, 11 * g.unit, 11 * g.unit}, col, 1)
	case .Search:
		arc(&g, 10.5, 10.5, 6)
		path(&g, {15, 15}, {20, 20})
	case .Close:
		path(&g, {6, 6}, {18, 18})
		path(&g, {18, 6}, {6, 18})
	case .Chevron_Right:
		path(&g, {9, 6}, {15, 12}, {9, 18})
	case .Chevron_Down:
		path(&g, {6, 9}, {12, 15}, {18, 9})
	case .Warning:
		path(&g, {12, 4}, {21, 19.5}, {3, 19.5}, {12, 4})
		path(&g, {12, 10}, {12, 14})
		path(&g, {12, 16.8}, {12, 17})
	case .Check:
		path(&g, {5, 12.5}, {10, 17.5}, {19.5, 7})
	case .Menu:
		path(&g, {4, 7}, {20, 7})
		path(&g, {4, 12}, {20, 12})
		path(&g, {4, 17}, {20, 17})
	case .Settings:
		path(&g, {3.5, 8}, {13, 8})
		path(&g, {18, 8}, {20.5, 8})
		arc(&g, 15.5, 8, 2.5)
		path(&g, {3.5, 16}, {6, 16})
		path(&g, {11, 16}, {20.5, 16})
		arc(&g, 8.5, 16, 2.5)
	case .Folder:
		path(&g, {3.5, 19}, {3.5, 5.5}, {9.5, 5.5}, {11.5, 8}, {20.5, 8}, {20.5, 19}, {3.5, 19})
	case .Ruler:
		frame_box(&g, 3, 8.5, 18, 7, 0.5)
		for i in 0 ..< 5 {
			x := 6 + f32(i) * 3
			path(&g, {x, 8.5}, {x, 11.5 if i % 2 == 0 else 10.5})
		}
	case .Section:
		frame_box(&g, 5, 5, 14, 14, 0.5)
		path(&g, {3, 21}, {21, 3})
	case .Target:
		arc(&g, 12, 12, 6)
		path(&g, {12, 2.5}, {12, 8.5})
		path(&g, {12, 15.5}, {12, 21.5})
		path(&g, {2.5, 12}, {8.5, 12})
		path(&g, {15.5, 12}, {21.5, 12})
	case .Joint:
		arc(&g, 12, 12, 3.5)
		path(&g, {14.5, 9.5}, {20, 4})
		path(&g, {9.5, 14.5}, {4, 20})
	case .Chip:
		frame_box(&g, 7, 7, 10, 10, 0.5)
		for i in 0 ..< 3 {
			v := 9 + f32(i) * 3
			path(&g, {3.5, v}, {7, v})
			path(&g, {17, v}, {20.5, v})
		}
	case .Chat:
		path(&g, {4, 5}, {20, 5}, {20, 16}, {11, 16}, {7, 20}, {7, 16}, {4, 16}, {4, 5})
	case .Copy:
		frame_box(&g, 8.5, 8.5, 11, 11, 0.5)
		path(&g, {5, 15.5}, {5, 5}, {15.5, 5})
	case .Trash:
		path(&g, {4, 6.5}, {20, 6.5})
		path(&g, {6, 6.5}, {7, 20}, {17, 20}, {18, 6.5})
		path(&g, {9, 6.5}, {9, 3.5}, {15, 3.5}, {15, 6.5})
	}
}
