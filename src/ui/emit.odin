package ui

import "core:math"
import "z:core"

Text_Leaf :: struct {
	text:  string,
	style: Text_Style,
	align: f32,
	wrap:  bool,
	first: i32,
	count: i32,
	tween: bool,
}

Paint_Proc :: #type proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint)

Paint :: struct {
	draw:    Paint_Proc,
	v:       [8]f32,
	color:   Color,
	color2:  Color,
	text:    string,
	text2:   string,
	floats:  []f32,
	strings: []string,
	any:     rawptr,
	icon:    Icon,
	mode:    u8,
	on:      bool,
	off:     bool,
}

Pending_View :: struct {
	view: core.Viewport,
}

@(private)
wrap_leaf :: proc(c: ^Ctx, b: ^Box) {
	t := &c.texts[b.text]
	if !t.wrap {
		return
	}
	width := b.size.x - b.pad.x - b.pad.z
	t.first = i32(len(c.lines))
	t.count = i32(wrap_lines(c, t.text, t.style, width, &c.lines))
	b.inner.y = f32(t.count) * line_height(t.style)
	b.inner_min.y = b.inner.y
}

@(private)
clips_kids :: #force_inline proc(f: Flags) -> bool {
	return f & {.Clip, .Scroll_X, .Scroll_Y} != {}
}

@(private)
animate :: proc(c: ^Ctx) {
	boxes := c.boxes[:]
	snap_all := c.snap_next || c.reduced_motion
	window := Vec4{0, 0, c.size.x, c.size.y}
	clear(&c.focusables)
	enter_step := 1 - math.exp(-24 * c.dt)
	for i in 0 ..< len(boxes) {
		b := &boxes[i]
		s := b.state
		to := Vec4{b.pos.x, b.pos.y, b.size.x, b.size.y}
		s.to = to
		if s.x != to || s.v != {} {
			if snap_all || b.fresh || .Snap in b.flags {
				s.x = to
				s.v = {}
			} else if spring_step_array(&s.x, &s.v, to, OMEGA, c.dt, c.decay) {
				c.moving = true
			}
		}
		if s.enter < 1 {
			if c.reduced_motion {
				s.enter = 1
			} else if approach(&s.enter, 1, enter_step) {
				c.moving = true
			}
		}
		if i == 0 {
			s.abs = to
			s.vis = s.x
			b.vis = s.vis
			b.clip_vis = window
			b.clip_to = window
			b.alpha = 1
			continue
		}
		p := &boxes[b.parent]
		b.alpha = p.alpha * s.enter * b.fade
		b.layer = p.layer
		if .Glass in p.flags || b.z > 0 {
			b.layer = .Overlay
		}
		if b.attach == .Window || b.attach == .Anchor {
			b.clip_vis = window
			b.clip_to = window
			from := c.surfaces[b.surface].origin
			s.abs = to
			s.vis = s.x
			if from != nil {
				s.abs.xy += from.abs.xy
				s.vis.xy += from.vis.xy
			}
		} else {
			b.clip_vis = p.clip_vis
			b.clip_to = p.clip_to
			if clips_kids(p.flags) {
				b.clip_vis = rect_cut(p.clip_vis, p.vis)
				b.clip_to = rect_cut(p.clip_to, p.state.abs)
			}
			shift := p.shift if .Pinned not_in b.flags else Vec2{}
			s.abs = to
			s.abs.xy += p.state.abs.xy + shift
			s.vis = s.x
			s.vis.xy += p.vis.xy + shift
		}
		b.vis = s.vis
		s.z = b.z
		if b.flags & {.Scroll_X, .Scroll_Y} != {} && s.content != s.content_was {
			s.content_was = s.content
			c.moving = true
		}
		if .Focus in b.flags && .Disabled not_in b.flags {
			append(&c.focusables, Focusable{s.id, b.scroll_id, s.abs, b.z})
		}
		if .Modal in b.flags {
			c.next_scope_z = max(c.next_scope_z, b.z)
		}
	}
}

@(private)
sort_glass :: proc(c: ^Ctx) {
	clear(&c.glasses)
	clear(&c.content_rects)
	for &b, i in c.boxes {
		if .Glass in b.flags {
			append(&c.glasses, i32(i))
		}
	}
	for g in c.glasses {
		b := &c.boxes[g]
		f := &c.surfaces[b.surface]
		f.solid = .Solid in b.flags
		if b.z == 0 {
			parent := b.parent
			for parent > 0 {
				if .Glass in c.boxes[parent].flags {
					f.solid = true
					break
				}
				parent = c.boxes[parent].parent
			}
			continue
		}
		for o in c.glasses {
			k := &c.boxes[o]
			if k.z < b.z && !c.surfaces[k.surface].solid && rect_touches(k.state.abs, b.state.abs) {
				f.solid = true
				break
			}
		}
	}
	n := len(c.glasses)
	for i in 0 ..< n {
		a := &c.boxes[c.glasses[i]]
		fa := &c.surfaces[a.surface]
		if fa.solid {
			continue
		}
		for j in 0 ..< i {
			b := &c.boxes[c.glasses[j]]
			fb := &c.surfaces[b.surface]
			if fb.solid || a.z != b.z || rect_gap(a.vis, b.vis) > MERGE_GAP {
				continue
			}
			if fb.merge == 0 {
				fb.merge = u32(b.state.id) | 1
			}
			if fa.merge == 0 {
				fa.merge = fb.merge
			} else if fa.merge != fb.merge {
				old := fa.merge
				for k in 0 ..= i {
					fk := &c.surfaces[c.boxes[c.glasses[k]].surface]
					if fk.merge == old {
						fk.merge = fb.merge
					}
				}
			}
		}
	}
}

MERGE_GAP :: f32(14)

@(private)
emit :: proc(c: ^Ctx) {
	list := &c.lists[c.cur]
	clear(&list.clips)
	clear(&list.viewports)
	for layer in core.Layer {
		clear(&list.prims[layer])
	}
	list.size = c.size
	list.scale = c.input.scale
	list.clear = c.theme.bg
	list.time = f32(math.mod(c.time, 3600))
	list.pointer = c.input.mouse
	list.reduce_transparency = c.reduced_transparency
	append(&list.clips, Vec4{0, 0, c.size.x, c.size.y})
	clear(&c.hits)
	clear(&c.deferred)
	order := &c.order[c.cur]
	resize(order, len(c.boxes))
	c.pen.recording = false
	emit_range(c, 0, i32(len(c.boxes)), 0)
	for z in 1 ..= 255 {
		if len(c.deferred) == 0 {
			break
		}
		left := 0
		for k := 0; k < len(c.deferred); k += 1 {
			at := c.deferred[k]
			b := &c.boxes[at]
			if int(b.z) == z {
				emit_range(c, at, b.end, b.z)
			} else {
				c.deferred[left] = at
				left += 1
			}
		}
		resize(&c.deferred, left)
	}
}

@(private)
prim_marks :: #force_inline proc(list: ^core.Draw_List) -> [core.Layer]u32 {
	return {.Base = u32(len(list.prims[.Base])), .Glass = u32(len(list.prims[.Glass])), .Overlay = u32(len(list.prims[.Overlay]))}
}

@(private)
clip_for_kids :: proc(c: ^Ctx, b: ^Box) -> u32 {
	list := &c.lists[c.cur]
	r := rect_cut(b.clip_vis, b.vis)
	append(&list.clips, r)
	return u32(len(list.clips) - 1)
}

@(private)
emit_range :: proc(c: ^Ctx, from, to: i32, z: u8) {
	list := &c.lists[c.cur]
	boxes := c.boxes[:]
	order := c.order[c.cur][:]
	for i := from; i < to; {
		b := &boxes[i]
		s := b.state
		o := &order[i]
		o.mark = prim_marks(list)
		if b.z != z {
			append(&c.deferred, i)
			i = b.end
			continue
		}
		o.state = s
		o.id = s.id
		o.end = b.end
		o.z = b.z
		o.keep_quiet = .No_Exit in b.flags || s.enter < 0.05
		o.start = o.mark
		own_clip: u32
		if i > 0 && b.attach != .Window && b.attach != .Anchor {
			own_clip = boxes[b.parent].clip
		}
		b.clip = own_clip
		if clips_kids(b.flags) {
			b.clip = clip_for_kids(c, b)
		}
		reach := b.vis
		if b.surface >= 0 {
			reach = rect_inset(reach, 0)
			g := c.surfaces[b.surface].glow_radius
			reach = {reach.x - g, reach.y - g, reach.z + 2 * g, reach.w + 2 * g}
		}
		seen := rect_touches(reach, b.clip_vis) && b.alpha > 0.002
		s.seen = seen
		if !seen {
			if clips_kids(b.flags) || b.alpha <= 0.002 {
				i = b.end
				continue
			}
			i += 1
			continue
		}
		if b.flags & {.Hit, .Block, .Modal, .Scroll_X, .Scroll_Y, .Popup, .Glass} != {} {
			f := b.flags
			if .Disabled in f {
				f -= {.Hit, .Focus}
				f += {.Block}
			}
			h := push_raw(&c.hits)
			h^ = {s.id, rect_cut(s.abs, b.clip_to), rect_cut(b.vis, b.clip_vis), f, b.scroll_id, b.popup_id, b.z}
		}
		c.pen.layer = b.layer
		c.pen.clip = own_clip
		c.pen.alpha = b.alpha
		if b.surface >= 0 {
			paint_surface(c, b, s)
		}
		if .Glass in b.flags {
			c.pen.layer = .Overlay
		}
		if b.paint >= 0 {
			p := &c.paints[b.paint]
			p.draw(c, b, s, p)
		}
		if b.text >= 0 {
			paint_leaf(c, b, s, own_clip)
		}
		if b.run >= 0 {
			copy_canvas(c, b)
		}
		i += 1
	}
	finish := prim_marks(list)
	for i := from; i < to; {
		b := &boxes[i]
		o := &order[i]
		if b.z != z {
			i = b.end
			continue
		}
		if o.state != b.state {
			i += 1
			continue
		}
		o.stop = order[b.end].mark if b.end < to else finish
		if !b.state.seen && (clips_kids(b.flags) || b.alpha <= 0.002) {
			quiet_range(boxes, order, i + 1, b.end)
			i = b.end
			continue
		}
		i += 1
	}
}

@(private)
quiet_range :: proc(boxes: []Box, order: []Ordered, from, to: i32) {
	for i in from ..< to {
		order[i] = {
			state      = boxes[i].state,
			id         = boxes[i].state.id,
			end        = boxes[i].end,
			z          = boxes[i].z,
			keep_quiet = true,
		}
	}
}

@(private)
paint_surface :: proc(c: ^Ctx, b: ^Box, s: ^State) {
	f := &c.surfaces[b.surface]
	fill := f.bg
	if fill.a > 0 || s.tinted {
		if !s.tinted {
			s.tint = fill
			s.tinted = true
		} else if s.tint != fill {
			for k in 0 ..< 4 {
				if approach(&s.tint[k], fill[k], c.fade) {
					c.moving = true
				}
			}
		}
		fill = s.tint
	}
	radius := min(f.radius, min(b.vis.z, b.vis.w) * 0.5)
	if .Glass in b.flags && !f.solid {
		list := &c.lists[c.cur]
		p := push_raw(&list.prims[.Glass])
		p^ = {
			kind        = .Glass,
			clip        = c.pen.clip,
			rect        = b.vis,
			radius      = radius,
			color       = fill,
			glow        = tone(c, f.glow),
			glow_radius = f.glow_radius,
			press       = f.press,
			merge       = f.merge,
			uv          = {c.pen.alpha, 0, 0, 0},
		}
		return
	}
	if .Glass in b.flags || .Solid in b.flags {
		draw_shadow(c, {b.vis.x, b.vis.y + 6, b.vis.z, b.vis.w}, {0, 0, 0, 0.6}, 24, radius)
		draw_outline(c, b.vis, with_alpha(c.theme.line, 0.8), 1, radius, SOLID_PANEL)
		return
	}
	if fill.a <= 0.002 && f.border <= 0 && f.glow.a <= 0 {
		return
	}
	p := prim(c, .Rect)
	p.rect = b.vis
	p.radius = radius
	p.color = tone(c, fill)
	if f.border > 0 {
		p.border = f.border
		p.color2 = tone(c, f.line)
	}
	if f.glow.a > 0 {
		p.glow = tone(c, f.glow)
		p.glow_radius = f.glow_radius
	}
}

SOLID_PANEL :: Color{0.047, 0.051, 0.054, 0.985}

@(private)
paint_leaf :: proc(c: ^Ctx, b: ^Box, s: ^State, own_clip: u32) {
	t := &c.texts[b.text]
	f := c.fonts[t.style.font]
	if f == nil || len(t.text) == 0 {
		return
	}
	ink := t.style.color
	if !s.tinted {
		s.tint = ink
		s.tinted = true
	} else if s.tint != ink {
		for k in 0 ..< 4 {
			if approach(&s.tint[k], ink[k], c.fade) {
				c.moving = true
			}
		}
	}
	ink = s.tint
	x := b.vis.x + b.pad.x
	y := b.vis.y + b.pad.y
	w := b.vis.z - b.pad.x - b.pad.z
	lh := line_height(t.style)
	if t.wrap && t.count > 0 {
		clip := b.clip_vis
		for k in 0 ..< int(t.count) {
			top := y + f32(k) * lh
			if top > clip.y + clip.w {
				break
			}
			if top + lh < clip.y {
				continue
			}
			line := c.lines[int(t.first) + k]
			lx := x + (w - line.width) * t.align
			paint_line(c, t.text[line.begin:line.end], {lx, settle_y(c, baseline_in(f, t.style, top, lh))}, t.style, ink)
		}
		return
	}
	h := b.vis.w - b.pad.y - b.pad.w
	base := settle_y(c, baseline_in(f, t.style, y, h))
	target := b.size.x - b.pad.x - b.pad.z
	text := t.text
	clipped: bool
	wide := b.inner.x
	if wide > target + 0.5 {
		text, clipped = ellipsize_to(c, t.text, t.style, target, wide)
		wide = target
	}
	lx := x + (w - wide) * t.align
	pen := paint_line(c, text, {lx, base}, t.style, ink)
	if clipped {
		paint_line(c, ellipsis_of(f), {pen, base}, t.style, ink)
	}
}

@(private)
settle_y :: #force_inline proc(c: ^Ctx, y: f32) -> f32 {
	unit := max(c.input.scale, 1)
	return math.round(y * unit) / unit
}

@(private)
shift_prim :: #force_inline proc(p: ^core.Prim, by: Vec2) {
	p.rect.xy += by
	#partial switch p.kind {
	case .Segment:
		p.rect.zw += by
	case .Bezier:
		p.rect.zw += by
		p.uv.xy += by
		p.uv.zw += by
	}
}

@(private)
copy_canvas :: proc(c: ^Ctx, b: ^Box) {
	list := &c.lists[c.cur]
	out := &list.prims[c.pen.layer]
	for r := b.run; r >= 0; r = c.runs[r].next {
		run := c.runs[r]
		for k in run.first ..< run.first + run.count {
			p := push_raw(out)
			p^ = c.canvas[k]
			p.clip = b.clip
			p.color.a *= c.pen.alpha
			p.color2.a *= c.pen.alpha
			p.glow.a *= c.pen.alpha
			shift_prim(p, b.vis.xy + b.shift)
		}
	}
}

@(private)
ghost_take :: proc(c: ^Ctx, id: Id) -> f32 {
	for &g in c.ghosts {
		if g.alive && g.id == id {
			g.alive = false
			return g.alpha
		}
	}
	return 0
}

@(private)
collect_ghosts :: proc(c: ^Ctx) {
	if c.reduced_motion || c.snap_next {
		for &g in c.ghosts {
			g.alive = false
		}
		return
	}
	order := c.order[1 - c.cur][:]
	list := &c.lists[1 - c.cur]
	skip_end := i32(0)
	skip_z: u8
	for &o, i in order {
		if o.state == nil || o.state.id != o.id || o.state.frame == c.frame {
			continue
		}
		if i32(i) < skip_end && o.z == skip_z {
			continue
		}
		if o.keep_quiet {
			continue
		}
		skip_end = o.end
		skip_z = o.z
		ghost_make(c, &o, list)
	}
}

@(private)
ghost_make :: proc(c: ^Ctx, o: ^Ordered, list: ^core.Draw_List) {
	total: u32
	for layer in core.Layer {
		if o.stop[layer] < o.start[layer] || int(o.stop[layer]) > len(list.prims[layer]) {
			return
		}
		total += o.stop[layer] - o.start[layer]
	}
	if total == 0 {
		return
	}
	for &g in c.ghosts {
		if g.alive {
			continue
		}
		g.id = o.id
		g.alive = true
		g.alpha = 1
		clear(&g.clips)
		clear(&g.remap)
		previous := max(u32)
		for layer in core.Layer {
			clear(&g.prims[layer])
			n := int(o.stop[layer] - o.start[layer])
			if n == 0 {
				continue
			}
			resize(&g.prims[layer], n)
			copy(g.prims[layer][:], list.prims[layer][o.start[layer]:o.stop[layer]])
			for &p in g.prims[layer] {
				if p.clip != previous {
					previous = p.clip
					append(&g.clips, list.clips[p.clip])
				}
				p.clip = u32(len(g.clips) - 1)
			}
		}
		c.moving = true
		return
	}
}

@(private)
emit_ghosts :: proc(c: ^Ctx) {
	list := &c.lists[c.cur]
	decay := math.exp(-26 * c.dt)
	for &g in c.ghosts {
		if !g.alive {
			continue
		}
		g.alpha *= decay
		if g.alpha < 0.02 {
			g.alive = false
			continue
		}
		c.moving = true
		base := u32(len(list.clips))
		for r in g.clips {
			append(&list.clips, r)
		}
		for layer in core.Layer {
			for q in g.prims[layer] {
				p := push_raw(&list.prims[layer])
				p^ = q
				p.clip += base
				if p.kind == .Glass {
					p.uv.x *= g.alpha
					p.glow.a *= g.alpha
					continue
				}
				p.color.a *= g.alpha
				p.color2.a *= g.alpha
				p.glow.a *= g.alpha
			}
		}
	}
}

ghost_count :: proc(c: ^Ctx) -> (n: int) {
	for g in c.ghosts {
		if g.alive {
			n += 1
		}
	}
	return
}

@(private)
paint_focus_ring :: proc(c: ^Ctx) {
	s := state_find(c, c.focus) if c.focus != NO_ID else nil
	on := c.focus_visible && c.text_focus != c.focus && s != nil && s.frame == c.frame && s.seen
	if on {
		c.ring.to = {s.vis.x - 3, s.vis.y - 3, s.vis.z + 6, s.vis.w + 6}
		if c.ring_alpha <= 0.02 || c.reduced_motion {
			c.ring.x = c.ring.to
			c.ring.v = {}
		} else if spring_step(&c.ring, c.dt, OMEGA_LEAD) {
			c.moving = true
		}
	}
	if approach(&c.ring_alpha, 1 if on else 0, 1 if c.reduced_motion else c.fade) {
		c.moving = true
	}
	if c.ring_alpha <= 0.01 {
		return
	}
	c.pen = {false, .Overlay, 0, c.ring_alpha}
	p := prim(c, .Rect)
	p.rect = c.ring.x
	p.border = 1.5
	p.radius = 3
	p.color2 = tone(c, c.theme.accent)
	p.glow = tone(c, with_alpha(c.theme.accent, 0.35))
	p.glow_radius = 8
}

end :: proc(c: ^Ctx) -> ^core.Draw_List {
	toasts_build(c)
	tooltip_build(c)
	c.boxes[0].end = i32(len(c.boxes))
	c.cur = 1 - c.cur
	layout(c)
	animate(c)
	sort_glass(c)
	collect_ghosts(c)
	emit(c)
	emit_ghosts(c)
	paint_focus_ring(c)
	if .Left not_in c.input.down {
		c.active = NO_ID
	}
	if c.active != NO_ID {
		s := state_find(c, c.active)
		if s == nil || s.frame != c.frame {
			c.active = NO_ID
		}
	}
	if c.focus != NO_ID {
		s := state_find(c, c.focus)
		if s == nil || s.frame != c.frame {
			c.focus = NO_ID
			c.editing = NO_ID
		}
	}
	if c.text_focus != c.text_on {
		c.text_on = c.text_focus
		if c.callbacks.text_input != nil {
			c.callbacks.text_input(c.text_on != NO_ID, c.text_rect)
		}
	}
	sweep_states(c)
	return &c.lists[c.cur]
}
