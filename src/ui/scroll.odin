package ui

import "core:math"

FLING_TIME :: f32(0.325)

List :: struct {
	id:     Id,
	count:  int,
	first:  int,
	last:   int,
	index:  int,
	row:    f32,
	pushed: bool,
	state:  ^State,
}

@(private)
scroll_update :: proc(c: ^Ctx, s: ^State, view: Vec2, content: [2]f64, axes: Flags, follow: bool) {
	flags := [2]Flag{.Scroll_X, .Scroll_Y}
	wheel := c.input.wheel if c.wheel_id == s.id else Vec2{}
	if .Scroll_Y not_in axes && wheel.x == 0 {
		wheel.x = wheel.y
	}
	touching := c.input.is_touch && c.active == s.id
	fresh := s.born == c.frame
	if wheel != {} {
		s.aux_to.w = OMEGA if max(abs(wheel.x), abs(wheel.y)) >= 40 else OMEGA_DIRECT
		s.fling = {}
	} else if s.aux_to.w == 0 {
		s.aux_to.w = OMEGA
	}
	for flag, k in flags {
		if flag not_in axes {
			continue
		}
		limit := max(0, content[k] - f64(view[k]))
		if follow && k == 1 && (fresh || s.scroll_to[k] >= s.number - 2) && !touching {
			s.scroll_to[k] = limit
			if fresh || s.number == 0 {
				s.scroll[k] = limit
			}
		}
		if k == 1 {
			s.number = limit
		}
		if touching {
			s.scroll[k] = clamp(s.scroll[k] - f64(c.delta[k]), 0, limit)
			s.scroll_to[k] = s.scroll[k]
			s.aux_v[k] = 0
			if c.dt > 0 {
				speed := -c.delta[k] / c.dt
				s.fling[k] += (speed - s.fling[k]) * (1 - math.exp(-c.dt / 0.03))
			}
			c.moving = true
			continue
		}
		if s.fling[k] != 0 {
			keep := math.exp(-c.dt / FLING_TIME)
			s.scroll[k] += f64(s.fling[k] * FLING_TIME * (1 - keep))
			s.fling[k] *= keep
			if abs(s.fling[k]) < 6 || c.reduced_motion || s.scroll[k] <= 0 || s.scroll[k] >= limit {
				s.fling[k] = 0
			}
			s.scroll[k] = clamp(s.scroll[k], 0, limit)
			s.scroll_to[k] = s.scroll[k]
			c.moving = true
			continue
		}
		s.scroll_to[k] = clamp(s.scroll_to[k] + f64(wheel[k]), 0, limit)
		s.aux[k] = f32(s.scroll[k] - s.scroll_to[k])
		if c.reduced_motion {
			s.aux[k] = 0
			s.aux_v[k] = 0
		} else if spring_step_scalar(&s.aux[k], &s.aux_v[k], 0, s.aux_to.w, c.dt) {
			c.moving = true
		}
		s.scroll[k] = clamp(s.scroll_to[k] + f64(s.aux[k]), 0, limit)
	}
}

scroll_begin :: proc(c: ^Ctx, key: string, st := Style{h = FILL, w = FILL}, follow := false, horizontal := false) -> ^State {
	st := st
	st.flags += {.Scroll_X} if horizontal else {.Scroll_Y}
	i, s := open(c, .Row if horizontal else .Column, st, make_id(c, key), false)
	b := &c.boxes[i]
	b.scroll_id = s.id
	scroll_update(c, s, {s.to.z, s.to.w}, {f64(s.content.x), f64(s.content.y)}, st.flags, follow)
	b.shift = {-f32(s.scroll.x), -f32(s.scroll.y)}
	return s
}

scroll_end :: proc(c: ^Ctx) {
	i := current(c)
	s := c.boxes[i].state
	if .Scroll_Y in c.boxes[i].flags {
		scrollbar(c, s, f64(s.content.y))
	}
	close(c)
}

@(deferred_in = scroll_area_end)
scroll :: proc(c: ^Ctx, key: string, st := Style{h = FILL, w = FILL}, follow := false, horizontal := false) -> bool {
	scroll_begin(c, key, st, follow, horizontal)
	return true
}

@(private)
scroll_area_end :: proc(c: ^Ctx, key: string, st: Style, follow, horizontal: bool) {
	scroll_end(c)
}

scroll_to :: proc(c: ^Ctx, id: Id, y: f64) {
	if s := state_find(c, id); s != nil {
		s.scroll_to.y = y
		c.moving = true
	}
}

@(private)
scrollbar :: proc(c: ^Ctx, owner: ^State, content: f64) {
	view := f64(owner.to.w)
	if view <= 1 || content <= view + 0.5 {
		return
	}
	id := hash_word(owner.id, 0xBA5)
	wide: f32 = 10
	i, s := box_make(c, id, false, {.Pinned, .Snap, .Hit, .Drag_Y, .No_Enter, .No_Exit}, true)
	apply_style(c, i, {w = px(wide), h = px(f32(view)), at = {to = .Parent, anchor = {1, 0}, pivot = {1, 0}}})
	g := signal(c, s, c.input.is_touch)
	thumb := max(24, view * view / content)
	travel := max(1, view - thumb)
	limit := content - view
	if g.held && !g.pressed && c.moved {
		owner.scroll_to.y = clamp(owner.scroll_to.y + f64(c.delta.y) * limit / travel, 0, limit)
		owner.scroll.y = owner.scroll_to.y
	} else if g.pressed {
		at := f64(c.mouse.y - s.abs.y)
		top := owner.scroll.y / limit * travel
		if at < top || at > top + thumb {
			owner.scroll_to.y = clamp((at - thumb * 0.5) / travel * limit, 0, limit)
		}
	}
	busy := g.held || owner.aux_v.y != 0 || owner.fling.y != 0 || c.wheel_id == owner.id
	show := lit(c, s, busy || (c.hot != NO_ID && rect_has(owner.abs, c.mouse)))
	p := paint_of(c, i, paint_scrollbar)
	p.v[0] = f32(owner.scroll.y / limit * travel)
	p.v[1] = f32(thumb)
	p.v[2] = show
}

@(private)
paint_scrollbar :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	wide := 2 + 3 * max(s.hover, s.hold)
	r := Vec4{b.vis.x + b.vis.z - wide - 2, b.vis.y + p.v[0] + 2, wide, max(8, p.v[1] - 4)}
	draw_rect(c, r, with_alpha(c.theme.muted, 0.25 + 0.5 * p.v[2]), wide * 0.5)
}

paint_of :: proc(c: ^Ctx, box: i32, draw: Paint_Proc) -> ^Paint {
	c.boxes[box].paint = i32(len(c.paints))
	p := push_raw(&c.paints)
	p^ = {}
	p.draw = draw
	return p
}

list_begin :: proc(c: ^Ctx, key: string, count: int, row_height: f32 = 0, st := Style{h = FILL, w = FILL}, follow := false) -> (l: List) {
	st := st
	st.flags += {.Scroll_Y, .Snap_Children, .No_Enter, .No_Exit}
	i, s := open(c, .Column, st, make_id(c, key), false)
	l.id = s.id
	l.state = s
	l.count = count
	l.row = row_height if row_height > 0 else c.metrics.row
	total := f64(count) * f64(l.row)
	view := s.to.w if s.to.w > 0 else c.size.y
	scroll_update(c, s, {s.to.z, view}, {0, total}, st.flags, follow)
	l.first = clamp(int(s.scroll.y / f64(l.row)) - 1, 0, max(count - 1, 0))
	l.last = clamp(l.first + int(math.ceil(view / l.row)) + 3, 0, count)
	l.index = l.first
	b := &c.boxes[i]
	b.scroll_id = s.id
	b.gap = 0
	b.inner.y = f32(total)
	b.shift.y = -f32(s.scroll.y - f64(l.first) * f64(l.row))
	return
}

list_next :: proc(c: ^Ctx, l: ^List) -> (index: int, ok: bool) {
	if l.pushed {
		pop_id(c)
		l.pushed = false
	}
	if l.index >= l.last {
		return 0, false
	}
	index = l.index
	l.index += 1
	push_id(c, index)
	l.pushed = true
	return index, true
}

list_end :: proc(c: ^Ctx, l: ^List) {
	if l.pushed {
		pop_id(c)
		l.pushed = false
	}
	scrollbar(c, l.state, f64(l.count) * f64(l.row))
	close(c)
}

list_reveal :: proc(c: ^Ctx, l: ^List, index: int) {
	top := f64(index) * f64(l.row)
	view := f64(l.state.to.w)
	if top < l.state.scroll_to.y {
		l.state.scroll_to.y = top
		c.moving = true
	} else if top + f64(l.row) > l.state.scroll_to.y + view {
		l.state.scroll_to.y = top + f64(l.row) - view
		c.moving = true
	}
}

row_item_begin :: proc(c: ^Ctx, height: f32, selected := false, st := Style{}, loc := #caller_location) -> Signal {
	st := st
	st.w = FILL
	st.h = px(height)
	st.align = .Center
	st.flags += {.Hit, .Focus}
	i, s := open(c, .Row, st, hash_loc(seed(c), loc), true)
	g := signal(c, s, .Disabled in c.boxes[i].flags)
	p := paint_of(c, i, paint_row_back)
	p.v[0] = lit(c, s, selected)
	if g.hovered {
		c.cursor = .Hand
	}
	arrow_focus(c, g)
	return g
}

row_item_end :: proc(c: ^Ctx) {
	close(c)
}

@(private)
arrow_focus :: proc(c: ^Ctx, g: Signal) {
	if !g.focused || c.input.mods != {} {
		return
	}
	if .Down in c.keys {
		c.keys -= {.Down}
		focus_move(c, 1, true)
	} else if .Up in c.keys {
		c.keys -= {.Up}
		focus_move(c, -1, true)
	}
}

@(private)
paint_row_back :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	row_back(c, b.vis, s.hover, p.v[0], s.hold)
}

@(private)
row_back :: proc(c: ^Ctx, r: Vec4, hover, selected, hold: f32) {
	a := 0.35 * hover + 0.25 * hold + 0.55 * selected
	if a > 0.004 {
		draw_rect(c, r, with_alpha(c.theme.panel, min(a, 1)))
	}
	if selected > 0.01 {
		h := r.w * selected
		draw_rect(c, {r.x, r.y + (r.w - h) * 0.5, 2, h}, c.theme.accent)
	}
}

lazy_begin :: proc(c: ^Ctx, key: string, st := Style{w = FILL}) -> (visible: bool) {
	i, s := open(c, .Column, st, make_id(c, key), false)
	if s.born == c.frame || s.to.w <= 0 {
		return true
	}
	area := c.boxes[c.boxes[i].parent].state
	near := rect_inset(area.abs, -200)
	visible = rect_touches(s.abs, near)
	if !visible {
		c.boxes[i].sz.y = px(s.to.w)
		c.boxes[i].flags += {.No_Enter, .No_Exit, .Snap}
	}
	return
}

lazy_end :: proc(c: ^Ctx) {
	close(c)
}
