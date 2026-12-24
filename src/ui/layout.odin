package ui

import "base:runtime"
import "core:math"
import "z:core"

Size_Kind :: enum u8 {
	Fit,
	Fixed,
	Percent,
	Grow,
}

Size :: struct {
	kind:  Size_Kind,
	value: f32,
	min:   f32,
	max:   f32,
}

FILL :: Size {
	kind  = .Grow,
	value = 1,
}

px :: #force_inline proc(v: f32) -> Size {
	return {.Fixed, v, 0, 0}
}

grow :: #force_inline proc(weight: f32 = 1, min: f32 = 0, max: f32 = 0) -> Size {
	return {.Grow, weight, min, max}
}

fit :: #force_inline proc(min: f32 = 0, max: f32 = 0) -> Size {
	return {.Fit, 0, min, max}
}

pct :: #force_inline proc(v: f32, min: f32 = 0, max: f32 = 0) -> Size {
	return {.Percent, v / 100, min, max}
}

all :: #force_inline proc(v: f32) -> Vec4 {
	return {v, v, v, v}
}

xy :: #force_inline proc(x, y: f32) -> Vec4 {
	return {x, y, x, y}
}

Dir :: enum u8 {
	Row,
	Column,
	Stack,
}

Align :: enum u8 {
	Start,
	Center,
	End,
	Stretch,
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Between,
}

Attach_To :: enum u8 {
	None,
	Parent,
	Window,
	Anchor,
}

Attach :: struct {
	to:     Attach_To,
	anchor: Vec2,
	pivot:  Vec2,
	offset: Vec2,
	id:     Id,
}

Style :: struct {
	w:           Size,
	h:           Size,
	pad:         Vec4,
	gap:         f32,
	line_gap:    f32,
	align:       Align,
	justify:     Justify,
	wrap:        bool,
	bg:          Color,
	line:        Color,
	border:      f32,
	radius:      f32,
	glow:        Color,
	glow_radius: f32,
	fade:        f32,
	flags:       Flags,
	at:          Attach,
}

Surface :: struct {
	bg:          Color,
	line:        Color,
	border:      f32,
	radius:      f32,
	glow:        Color,
	glow_radius: f32,
	press:       f32,
	attach:      Attach,
	origin:      ^State,
	merge:       u32,
	solid:       bool,
}

Box :: struct {
	state:      ^State,
	parent:     i32,
	first:      i32,
	last:       i32,
	next:       i32,
	end:        i32,
	count:      i32,
	surface:    i32,
	text:       i32,
	paint:      i32,
	run:        i32,
	flags:      Flags,
	dir:        Dir,
	align:      Align,
	justify:    Justify,
	wrap:       bool,
	broken:     bool,
	fresh:      bool,
	z:          u8,
	attach:     Attach_To,
	layer:      core.Layer,
	scroll_id:  Id,
	popup_id:   Id,
	sz:         [2]Size,
	pad:        Vec4,
	gap:        f32,
	line_gap:   f32,
	inner:      Vec2,
	inner_min:  Vec2,
	sum:        Vec2,
	big:        Vec2,
	min_sum:    Vec2,
	min_big:    Vec2,
	nat:        Vec2,
	low:        Vec2,
	size:       Vec2,
	pos:        Vec2,
	shift:      Vec2,
	vis:        Vec4,
	clip_vis:   Vec4,
	clip_to:    Vec4,
	clip:       u32,
	alpha:      f32,
	fade:       f32,
}

at_window :: proc(anchor: Vec2, offset := Vec2{}) -> Attach {
	return {.Window, anchor, anchor, offset, NO_ID}
}

at_parent :: proc(anchor: Vec2, offset := Vec2{}) -> Attach {
	return {.Parent, anchor, anchor, offset, NO_ID}
}

at_bottom :: proc(margin: f32 = 16) -> Attach {
	return at_window({0.5, 1}, {0, -margin})
}

at_top :: proc(margin: f32 = 16) -> Attach {
	return at_window({0.5, 0}, {0, margin})
}

at_left :: proc(margin: f32 = 16) -> Attach {
	return at_window({0, 0.5}, {margin, 0})
}

at_right :: proc(margin: f32 = 16) -> Attach {
	return at_window({1, 0.5}, {-margin, 0})
}

at_id :: proc(id: Id, gap: f32 = 6) -> Attach {
	return {.Anchor, {0, 1}, {0, 0}, {0, gap}, id}
}

current :: #force_inline proc(c: ^Ctx) -> i32 {
	return c.stack[len(c.stack) - 1]
}

box_make :: proc(c: ^Ctx, id: Id, auto: bool, flags: Flags = {}, float := false) -> (index: i32, s: ^State) {
	fresh: bool
	s, fresh = claim(c, id, auto)
	index = i32(len(c.boxes))
	parent := current(c)
	b := push_raw(&c.boxes)
	b^ = {}
	p := &c.boxes[parent]
	b.state = s
	b.parent = parent
	b.first = -1
	b.last = -1
	b.next = -1
	b.surface = -1
	b.text = -1
	b.paint = -1
	b.run = -1
	b.end = index + 1
	b.flags = flags
	b.fresh = fresh
	b.z = p.z
	b.scroll_id = p.scroll_id
	b.popup_id = p.popup_id
	b.fade = 1
	if .Snap_Children in p.flags {
		b.flags += {.Snap}
	}
	if .Disabled in p.flags {
		b.flags += {.Disabled}
	}
	if .No_Enter in p.flags {
		b.flags += {.No_Enter}
	}
	if .No_Exit in p.flags {
		b.flags += {.No_Exit}
	}
	if p.last >= 0 {
		c.boxes[p.last].next = index
	} else {
		p.first = index
	}
	p.last = index
	if !float {
		p.count += 1
	}
	if fresh {
		s.enter = 1
		if !p.fresh && .No_Enter not_in b.flags && c.frame > 1 {
			s.enter = ghost_take(c, s.id)
		}
	}
	return
}

surface_of :: proc(c: ^Ctx, index: i32) -> ^Surface {
	b := &c.boxes[index]
	if b.surface < 0 {
		b.surface = i32(len(c.surfaces))
		append(&c.surfaces, Surface{})
	}
	return &c.surfaces[b.surface]
}

apply_style :: proc(c: ^Ctx, index: i32, st: Style) {
	b := &c.boxes[index]
	b.sz = {st.w, st.h}
	b.pad = st.pad
	b.gap = st.gap
	b.line_gap = st.line_gap if st.line_gap != 0 else st.gap
	b.align = st.align
	b.justify = st.justify
	b.wrap = st.wrap
	b.flags += st.flags
	b.fade = 1 - st.fade
	b.attach = st.at.to
	if st.bg.a > 0 || st.border > 0 || st.glow.a > 0 || st.at.to != .None || .Glass in b.flags {
		f := surface_of(c, index)
		f.bg = st.bg
		f.line = st.line
		f.border = st.border
		f.radius = st.radius
		f.glow = st.glow
		f.glow_radius = st.glow_radius
		f.attach = st.at
		if st.border > 0 && st.line.a == 0 {
			f.line = c.theme.line
		}
		if st.at.to == .Anchor {
			f.origin = state_find(c, st.at.id)
		}
	}
}

open :: proc(c: ^Ctx, dir: Dir, st: Style, id: Id, auto: bool) -> (index: i32, s: ^State) {
	index, s = box_make(c, id, auto, st.flags, st.at.to != .None)
	c.boxes[index].dir = dir
	apply_style(c, index, st)
	append(&c.stack, index)
	append(&c.seeds, s.id)
	return
}

close :: proc(c: ^Ctx) {
	index := pop(&c.stack)
	pop(&c.seeds)
	c.boxes[index].end = i32(len(c.boxes))
}

container_id :: #force_inline proc(c: ^Ctx, key: string, loc: runtime.Source_Code_Location) -> (Id, bool) {
	if len(key) > 0 {
		return hash_string(seed(c), key), false
	}
	return hash_loc(seed(c), loc), true
}

row_begin :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	open(c, .Row, st, id, auto)
}

column_begin :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	open(c, .Column, st, id, auto)
}

stack_begin :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	open(c, .Stack, st, id, auto)
}

end_container :: proc(c: ^Ctx) {
	close(c)
}

@(deferred_in = container_end)
row :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) -> bool {
	row_begin(c, st, key, loc)
	return true
}

@(deferred_in = container_end)
column :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) -> bool {
	column_begin(c, st, key, loc)
	return true
}

@(deferred_in = container_end)
stack :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) -> bool {
	stack_begin(c, st, key, loc)
	return true
}

@(private)
container_end :: proc(c: ^Ctx, st: Style, key: string, loc: runtime.Source_Code_Location) {
	close(c)
}

spacer :: proc(c: ^Ctx, size := FILL, loc := #caller_location) {
	i, _ := box_make(c, hash_loc(seed(c), loc), true, {.No_Enter, .No_Exit})
	b := &c.boxes[i]
	along := 0 if c.boxes[b.parent].dir == .Row else 1
	b.sz[along] = size
}

inset :: proc(c: ^Ctx) -> Vec4 {
	return c.safe
}

snap_layout :: proc(c: ^Ctx) {
	c.snap_next = true
}

box_size :: proc(c: ^Ctx) -> Vec2 {
	s := c.boxes[current(c)].state
	return {s.to.z, s.to.w}
}

local_mouse :: proc(c: ^Ctx) -> Vec2 {
	s := c.boxes[current(c)].state
	return c.mouse - {s.vis.x, s.vis.y}
}

@(private)
clamp_size :: #force_inline proc(v: f32, s: Size) -> f32 {
	out := v
	if s.max > 0 && out > s.max {
		out = s.max
	}
	return max(out, s.min)
}

@(private)
is_main :: #force_inline proc(d: Dir, axis: int) -> bool {
	return (d == .Row && axis == 0) || (d == .Column && axis == 1)
}

@(private)
natural :: proc(c: ^Ctx, axis: int) {
	boxes := c.boxes[:]
	scroll_flag := Flag.Scroll_X if axis == 0 else Flag.Scroll_Y
	#reverse for &b in boxes {
		content := b.inner[axis]
		low := b.inner_min[axis]
		if b.first >= 0 {
			if axis == 1 && b.wrap {
				h := wrapped_height(boxes, &b)
				content = max(content, h)
				low = max(low, h)
			} else if is_main(b.dir, axis) {
				gaps := b.gap * f32(max(b.count - 1, 0))
				content = max(content, b.sum[axis] + gaps)
				low = max(low, b.min_big[axis] if b.wrap else b.min_sum[axis] + gaps)
			} else {
				content = max(content, b.big[axis])
				low = max(low, b.min_big[axis])
			}
		}
		pads := b.pad[axis] + b.pad[axis + 2]
		content += pads
		low += pads
		z := b.sz[axis]
		if z.kind == .Fixed {
			b.nat[axis] = z.value
			b.low[axis] = z.value
		} else {
			if scroll_flag in b.flags || .Clip in b.flags {
				low = pads
			}
			b.nat[axis] = clamp_size(content, z)
			b.low[axis] = max(min(low, b.nat[axis]), z.min)
		}
		if b.parent >= 0 && b.attach == .None {
			p := &boxes[b.parent]
			p.sum[axis] += b.nat[axis]
			p.big[axis] = max(p.big[axis], b.nat[axis])
			p.min_sum[axis] += b.low[axis]
			p.min_big[axis] = max(p.min_big[axis], b.low[axis])
		}
	}
}

@(private)
wrapped_height :: proc(boxes: []Box, b: ^Box) -> f32 {
	total, tall: f32
	for i := b.first; i >= 0; i = boxes[i].next {
		k := &boxes[i]
		if k.attach != .None {
			continue
		}
		if k.broken {
			total += tall + b.line_gap
			tall = 0
		}
		tall = max(tall, k.nat.y)
	}
	return total + tall
}

@(private)
window_area :: proc(c: ^Ctx) -> Vec4 {
	return {c.safe.x, c.safe.y, max(0, c.size.x - c.safe.x - c.safe.z), max(0, c.size.y - c.safe.y - c.safe.w)}
}

@(private)
resolve :: proc(c: ^Ctx, axis: int) {
	boxes := c.boxes[:]
	area := window_area(c)
	boxes[0].size[axis] = c.size[axis]
	for i in 0 ..< len(boxes) {
		b := &boxes[i]
		if b.attach != .None {
			ref := area[axis + 2]
			if b.attach == .Parent {
				ref = boxes[b.parent].size[axis]
			} else if .Modal in b.flags {
				ref = c.size[axis]
			}
			z := b.sz[axis]
			switch z.kind {
			case .Fixed:
				b.size[axis] = z.value
			case .Grow:
				b.size[axis] = clamp_size(ref, z)
			case .Percent:
				b.size[axis] = clamp_size(ref * z.value, z)
			case .Fit:
				b.size[axis] = max(min(b.nat[axis], ref), b.low[axis])
			}
			if b.attach == .Window {
				b.size[axis] = max(min(b.size[axis], ref), 0)
			}
		}
		if axis == 0 && b.text >= 0 {
			wrap_leaf(c, b)
		}
		if b.first >= 0 {
			resolve_children(boxes, b, axis)
		}
	}
}

@(private)
resolve_children :: proc(boxes: []Box, b: ^Box, axis: int) {
	room := max(0, b.size[axis] - b.pad[axis] - b.pad[axis + 2])
	scrolls := (.Scroll_X if axis == 0 else Flag.Scroll_Y) in b.flags
	if !is_main(b.dir, axis) {
		for i := b.first; i >= 0; i = boxes[i].next {
			k := &boxes[i]
			if k.attach != .None {
				continue
			}
			z := k.sz[axis]
			fill := room
			if b.wrap && axis == 1 {
				k.size[axis] = z.value * room if z.kind == .Percent else k.nat[axis]
				continue
			}
			switch z.kind {
			case .Fixed:
				k.size[axis] = z.value
			case .Percent:
				k.size[axis] = clamp_size(room * z.value, z)
			case .Grow:
				k.size[axis] = max(clamp_size(fill, z), k.nat[axis] if scrolls else 0)
			case .Fit:
				if b.align == .Stretch && b.dir != .Stack {
					k.size[axis] = clamp_size(fill, z)
				} else if scrolls {
					k.size[axis] = k.nat[axis]
				} else {
					k.size[axis] = max(min(k.nat[axis], room), k.low[axis])
				}
			}
		}
		return
	}
	if b.wrap && axis == 0 {
		start := b.first
		x: f32
		for i := b.first; i >= 0; i = boxes[i].next {
			k := &boxes[i]
			if k.attach != .None {
				continue
			}
			w := clamp_size(room * k.sz[0].value, k.sz[0]) if k.sz[0].kind == .Percent else min(k.nat.x, max(room, k.low.x))
			k.size.x = w
			k.broken = false
			if x > 0 && x + w > room + 0.01 {
				share_line(boxes, b, start, i, room)
				k.broken = true
				start = i
				x = 0
			}
			x += w + b.gap
		}
		share_line(boxes, b, start, -1, room)
		return
	}
	total := b.gap * f32(max(b.count - 1, 0))
	weights, slack: f32
	for i := b.first; i >= 0; i = boxes[i].next {
		k := &boxes[i]
		if k.attach != .None {
			continue
		}
		z := k.sz[axis]
		#partial switch z.kind {
		case .Percent:
			k.size[axis] = clamp_size(room * z.value, z)
		case .Grow:
			if scrolls {
				k.size[axis] = k.nat[axis]
			} else {
				weights += max(z.value, 0.0001)
				k.size[axis] = 0
				continue
			}
		case:
			k.size[axis] = k.nat[axis]
			slack += max(0, k.nat[axis] - k.low[axis])
		}
		total += k.size[axis]
	}
	if scrolls {
		return
	}
	least: f32
	if weights > 0 {
		for i := b.first; i >= 0; i = boxes[i].next {
			k := &boxes[i]
			if k.attach == .None && k.sz[axis].kind == .Grow {
				least += max(k.low[axis], k.sz[axis].min)
			}
		}
	}
	over := total + least - room
	if over > 0.01 && slack > 0 {
		cut := min(1, over / slack)
		for i := b.first; i >= 0; i = boxes[i].next {
			k := &boxes[i]
			if k.attach != .None || k.sz[axis].kind != .Fit {
				continue
			}
			d := max(0, k.nat[axis] - k.low[axis]) * cut
			k.size[axis] -= d
			total -= d
		}
	}
	if weights > 0 {
		share(boxes, b.first, -1, axis, room - total, weights)
	}
}

@(private)
share_line :: proc(boxes: []Box, b: ^Box, from, to: i32, room: f32) {
	total, weights: f32
	n := 0
	for i := from; i >= 0 && i != to; i = boxes[i].next {
		k := &boxes[i]
		if k.attach != .None {
			continue
		}
		n += 1
		if k.sz[0].kind == .Grow {
			weights += max(k.sz[0].value, 0.0001)
		} else {
			total += k.size.x
		}
	}
	if weights > 0 {
		share(boxes, from, to, 0, room - total - b.gap * f32(n - 1), weights)
	}
}

@(private)
share :: proc(boxes: []Box, from, to: i32, axis: int, free, total: f32) {
	room, weights := max(free, 0), total
	for i := from; i >= 0 && i != to; i = boxes[i].next {
		if boxes[i].attach == .None && boxes[i].sz[axis].kind == .Grow {
			boxes[i].size[axis] = -1
		}
	}
	for pass := 0; pass < 16; pass += 1 {
		fixed := false
		unit := max(room, 0) / max(weights, 0.0001)
		for want_min in ([2]bool{true, false}) {
			for i := from; i >= 0 && i != to; i = boxes[i].next {
				k := &boxes[i]
				z := k.sz[axis]
				if k.attach != .None || z.kind != .Grow || k.size[axis] >= 0 {
					continue
				}
				w := max(z.value, 0.0001)
				low := max(k.low[axis], z.min)
				v := unit * w
				if want_min && v < low {
					v = low
				} else if !want_min && z.max > 0 && v > z.max {
					v = z.max
				} else {
					continue
				}
				k.size[axis] = v
				room -= v
				weights -= w
				fixed = true
			}
			if fixed {
				break
			}
		}
		if !fixed {
			for i := from; i >= 0 && i != to; i = boxes[i].next {
				k := &boxes[i]
				if k.attach == .None && k.sz[axis].kind == .Grow && k.size[axis] < 0 {
					k.size[axis] = unit * max(k.sz[axis].value, 0.0001)
				}
			}
			return
		}
	}
	for i := from; i >= 0 && i != to; i = boxes[i].next {
		if boxes[i].size[axis] < 0 {
			boxes[i].size[axis] = 0
		}
	}
}

@(private)
place :: proc(c: ^Ctx) {
	boxes := c.boxes[:]
	for i in 0 ..< len(boxes) {
		b := &boxes[i]
		if b.attach != .None {
			place_float(c, b)
		}
		if b.first >= 0 {
			place_children(boxes, b)
		}
	}
}

@(private)
place_float :: proc(c: ^Ctx, b: ^Box) {
	f := &c.surfaces[b.surface]
	a := f.attach
	area := window_area(c)
	if .Modal in b.flags {
		area = {0, 0, c.size.x, c.size.y}
	}
	switch b.attach {
	case .None:
	case .Parent:
		p := &c.boxes[b.parent]
		b.pos = a.anchor * p.size - a.pivot * b.size + a.offset
	case .Window:
		b.pos = Vec2{area.x, area.y} + a.anchor * Vec2{area.z, area.w} - a.pivot * b.size + a.offset
	case .Anchor:
		r := Vec4{c.mouse.x, c.mouse.y, 0, 0}
		if f.origin != nil {
			r = f.origin.abs
		}
		p := Vec2{r.x, r.y} + a.anchor * Vec2{r.z, r.w} - a.pivot * b.size + a.offset
		if p.y + b.size.y > area.y + area.w - 4 {
			above := r.y - a.offset.y - b.size.y
			if above >= area.y {
				p.y = above
			}
		}
		p.x = max(area.x + 4, min(p.x, area.x + area.z - b.size.x - 4))
		p.y = max(area.y + 4, min(p.y, area.y + area.w - b.size.y - 4))
		b.pos = p
		if f.origin != nil {
			b.pos -= {f.origin.abs.x, f.origin.abs.y}
		}
	}
}

@(private)
place_children :: proc(boxes: []Box, b: ^Box) {
	if b.wrap && b.dir == .Row {
		y := b.pad.y
		from := b.first
		for from >= 0 {
			tall, wide: f32
			n := 0
			to := from
			for to >= 0 {
				k := &boxes[to]
				if k.attach == .None {
					if k.broken && n > 0 {
						break
					}
					tall = max(tall, k.size.y)
					wide += k.size.x
					n += 1
				}
				to = k.next
			}
			place_run(boxes, b, from, to, n, wide, y, tall)
			y += tall + b.line_gap
			from = to
		}
		b.state.content = {b.size.x, y - b.line_gap + b.pad.w}
		return
	}
	main := 0 if b.dir == .Row else 1
	if b.dir == .Stack {
		extent: Vec2
		for i := b.first; i >= 0; i = boxes[i].next {
			k := &boxes[i]
			if k.attach != .None {
				continue
			}
			room := b.size - {b.pad.x + b.pad.z, b.pad.y + b.pad.w} - k.size
			k.pos.x = b.pad.x + room.x * justify_factor(b.justify)
			k.pos.y = b.pad.y + room.y * align_factor(b.align)
			extent.x = max(extent.x, k.pos.x + k.size.x + b.pad.z)
			extent.y = max(extent.y, k.pos.y + k.size.y + b.pad.w)
		}
		b.state.content = extent
		return
	}
	cross := 1 - main
	used, widest: f32
	n := 0
	for i := b.first; i >= 0; i = boxes[i].next {
		k := &boxes[i]
		if k.attach == .None {
			used += k.size[main]
			widest = max(widest, k.size[cross])
			n += 1
		}
	}
	space := b.size[main] - b.pad[main] - b.pad[main + 2] - used - b.gap * f32(max(n - 1, 0))
	pen := b.pad[main]
	gap := b.gap
	if space > 0 {
		if b.justify == .Between {
			if n > 1 {
				gap += space / f32(n - 1)
			}
		} else {
			pen += space * justify_factor(b.justify)
		}
	}
	room := b.size[cross] - b.pad[cross] - b.pad[cross + 2]
	for i := b.first; i >= 0; i = boxes[i].next {
		k := &boxes[i]
		if k.attach != .None {
			continue
		}
		k.pos[main] = pen
		k.pos[cross] = b.pad[cross] + max(0, room - k.size[cross]) * align_factor(b.align)
		pen += k.size[main] + gap
	}
	b.state.content[main] = pen - (gap if n > 0 else 0) + b.pad[main + 2]
	b.state.content[cross] = widest + b.pad[cross] + b.pad[cross + 2]
}

@(private)
place_run :: proc(boxes: []Box, b: ^Box, from, to: i32, n: int, wide, y, tall: f32) {
	space := b.size.x - b.pad.x - b.pad.z - wide - b.gap * f32(max(n - 1, 0))
	pen := b.pad.x
	gap := b.gap
	if space > 0 {
		if b.justify == .Between {
			if n > 1 {
				gap += space / f32(n - 1)
			}
		} else {
			pen += space * justify_factor(b.justify)
		}
	}
	for i := from; i >= 0 && i != to; i = boxes[i].next {
		k := &boxes[i]
		if k.attach != .None {
			continue
		}
		if b.align == .Stretch || k.sz.y.kind == .Grow {
			k.size.y = tall
		}
		k.pos = {pen, y + (tall - k.size.y) * align_factor(b.align)}
		pen += k.size.x + gap
	}
}

@(private)
align_factor :: #force_inline proc(a: Align) -> f32 {
	return 0.5 if a == .Center else (1 if a == .End else 0)
}

@(private)
justify_factor :: #force_inline proc(a: Justify) -> f32 {
	return 0.5 if a == .Center else (1 if a == .End else 0)
}

@(private)
layout :: proc(c: ^Ctx) {
	natural(c, 0)
	resolve(c, 0)
	natural(c, 1)
	resolve(c, 1)
	place(c)
	unit := max(c.input.scale, 1)
	for &b in c.boxes {
		b.pos = {math.round(b.pos.x * unit) / unit, math.round(b.pos.y * unit) / unit}
	}
}
