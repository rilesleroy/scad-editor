package ui

import "core:math"

text_field :: proc(c: ^Ctx, key: string, t: ^Text, placeholder := "", w := FILL, icon := Icon.None, secret := false, disabled := false) -> (out: Edit_Result) {
	h := c.metrics.control
	flags := Flags{.Hit, .Focus, .Drag_X, .Text_Input}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, key), false, w, px(h), {120, h}, flags, paint_field)
	ensure_text(c, t)
	if c.focus == s.id {
		c.editing = s.id
	}
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Text
	}
	lead: f32 = 30 if icon != .None else 10
	inner := Vec4{s.abs.x + lead, s.abs.y, max(0, s.abs.z - lead - 10), s.abs.w}
	style := field_style(c)
	view := Edit_View{style, nil, false, 1}
	shown := text_string(t)
	if secret {
		shown = stars(c, len(t.data))
	}
	if g.focused {
		out.focused = true
		c.text_focus = s.id
		c.text_rect = s.abs
		if .Enter in c.keys && len(c.typed) == 0 {
			c.keys -= {.Enter}
			out.submitted = true
			c.committed = true
		}
		if .Escape in c.keys {
			c.keys -= {.Escape}
			out.cancelled = true
			set_focus(c, NO_ID)
		}
		if edit_keys(c, t, &view) {
			out.changed = true
		}
		if secret {
			shown = stars(c, len(t.data))
			index := index_at(c, shown, style, c.mouse.x - inner.x + t.scroll.x)
			if g.pressed || (g.held && c.moved) {
				move_caret(t, index, !g.pressed)
			}
		} else {
			edit_mouse(c, t, &view, {c.mouse.x - inner.x + t.scroll.x, 0}, g)
			shown = text_string(t)
		}
		x := caret_x(c, shown, style, t.caret)
		if x - t.scroll.x > inner.z - 2 {
			t.scroll.x = x - inner.z + 2
		}
		if x < t.scroll.x {
			t.scroll.x = x
		}
		total := measure(c, shown, style)
		t.scroll.x = clamp(t.scroll.x, 0, max(0, total - inner.z + 2))
	} else {
		t.scroll.x = 0
	}
	p.any = t
	p.text = scratch_string(&c.scratch, shown)
	p.text2 = keep_text(c, placeholder)
	p.icon = icon
	p.on = g.focused
	p.off = is_disabled(c, i)
	p.v[0] = lit(c, s, g.focused)
	p.v[1] = lead
	return
}

@(private)
ensure_text :: proc(c: ^Ctx, t: ^Text) {
	if t.data.allocator.procedure == nil {
		text_init(t, c.allocator)
		t.goal = -1
	}
}

@(private)
field_style :: proc(c: ^Ctx) -> Text_Style {
	t := text_style(c, .Body)
	t.size = c.metrics.text
	return t
}

@(private)
stars :: proc(c: ^Ctx, n: int) -> string {
	b := scratch_bytes(&c.scratch, n)
	for &x in b {
		x = '*'
	}
	return string(b)
}

@(private)
paint_field :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	t := (^Text)(p.any)
	draw_outline(c, r, with_alpha(mix(mix(theme.line, theme.text, 0.5 * s.hover), theme.accent, p.v[0]), fade), 1, 2, with_alpha(theme.panel, 0.25 * p.v[0]))
	lead := p.v[1]
	if p.icon != .None {
		draw_icon(c, p.icon, {r.x + 8, r.y + (r.w - 14) * 0.5, 14, 14}, with_alpha(mix(theme.muted, theme.text, p.v[0]), fade))
	}
	inner := Vec4{r.x + lead, r.y, max(0, r.z - lead - 10), r.w}
	style := field_style(c)
	list := &c.lists[c.cur]
	append(&list.clips, rect_cut(b.clip_vis, {inner.x - 1, inner.y, inner.z + 3, inner.w}))
	c.pen.clip = u32(len(list.clips) - 1)
	if len(p.text) == 0 && len(p.text2) > 0 {
		draw_text_in(c, p.text2, inner, style, with_alpha(theme.muted, 0.7 * fade))
	}
	line := Line{0, i32(len(p.text)), i32(len(p.text)), 0}
	inner.x -= t.scroll.x
	paint_edit_line(c, t, s, p.text, inner, style, p.on, 0, line, 0, 0)
}

Area_Options :: struct {
	min_lines:       int,
	max_lines:       int,
	submit_on_enter: bool,
	bare:            bool,
	mono:            bool,
	w:               Size,
}

AREA :: Area_Options {
	min_lines       = 1,
	max_lines       = 8,
	submit_on_enter = true,
	w               = FILL,
}

text_area :: proc(c: ^Ctx, key: string, t: ^Text, placeholder := "", opt := AREA, disabled := false) -> (out: Edit_Result) {
	flags := Flags{.Hit, .Focus, .Drag_X, .Drag_Y, .Text_Input}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, key), false, opt.w, {}, {120, 0}, flags, paint_area)
	ensure_text(c, t)
	if c.focus == s.id {
		c.editing = s.id
	}
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Text
	}
	style := field_style(c)
	if opt.mono {
		style = text_style(c, .Mono)
	}
	pad := Vec2{0, 0} if opt.bare else Vec2{10, 6}
	lh := line_height(style)
	width := s.to.z - 2 * pad.x
	if s.to.z <= 0 {
		width = c.size.x
	}
	first := len(c.lines)
	wrap_lines(c, text_string(t), style, width, &c.lines)
	limit := max(opt.max_lines, 1)
	view := Edit_View{style, c.lines[first:], true, max(limit - 1, 1)}
	origin := Vec2{s.abs.x + pad.x, s.abs.y + pad.y}
	wheel: f32
	if c.wheel_id == s.id {
		wheel = c.input.wheel.y
	}
	if g.focused {
		out.focused = true
		c.text_focus = s.id
		c.text_rect = s.abs
		if .Enter in c.keys {
			c.keys -= {.Enter}
			shift := .Shift in c.input.mods
			if len(c.typed) > 0 && c.typed != "\n" && c.typed != "\r" {
				out.submitted = false
			} else if opt.submit_on_enter && !shift {
				out.submitted = true
				c.committed = true
				c.typed = ""
			} else {
				text_insert(t, "\n", true)
				c.typed = ""
				out.changed = true
			}
		}
		if .Escape in c.keys {
			c.keys -= {.Escape}
			out.cancelled = true
			set_focus(c, NO_ID)
		}
		if edit_keys(c, t, &view) {
			out.changed = true
		}
		if out.changed {
			resize(&c.lines, first)
			wrap_lines(c, text_string(t), style, width, &c.lines)
			view.lines = c.lines[first:]
		}
		edit_mouse(c, t, &view, {c.mouse.x - origin.x, c.mouse.y - origin.y + t.scroll.y}, g)
	}
	n := len(view.lines)
	visible := clamp(n, max(opt.min_lines, 1), limit)
	room := f32(visible) * lh
	total := f32(n) * lh
	row := line_of(view.lines, t.caret)
	if t.version != t.revealed || t.caret != t.last_caret {
		t.revealed = t.version
		t.last_caret = t.caret
		y := f32(row) * lh
		t.scroll.y = min(t.scroll.y, y)
		t.scroll.y = max(t.scroll.y, y + lh - room)
	}
	t.scroll.y = clamp(t.scroll.y + wheel, 0, max(0, total - room))
	b := &c.boxes[i]
	if total > room + 0.5 {
		b.scroll_id = s.id
	}
	b.inner.y = room + 2 * pad.y
	b.inner_min.y = b.inner.y
	p.any = t
	p.text = scratch_string(&c.scratch, text_string(t))
	p.text2 = keep_text(c, placeholder)
	p.on = g.focused
	p.off = is_disabled(c, i)
	p.mode = 1 if opt.bare else 0
	p.v[0] = lit(c, s, g.focused)
	p.v[1] = f32(first)
	p.v[2] = f32(n)
	p.v[3] = aux_spring(c, s, 0, t.scroll.y, OMEGA_DIRECT)
	p.v[4] = 1 if opt.mono else 0
	return
}

@(private)
paint_area :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	t := (^Text)(p.any)
	bare := p.mode == 1
	pad := Vec2{0, 0} if bare else Vec2{10, 6}
	if !bare {
		draw_outline(c, r, with_alpha(mix(mix(theme.line, theme.text, 0.5 * s.hover), theme.accent, p.v[0]), fade), 1, 2, with_alpha(theme.panel, 0.25 * p.v[0]))
	}
	style := text_style(c, .Mono) if p.v[4] > 0 else field_style(c)
	style.color = with_alpha(style.color, fade)
	lh := line_height(style)
	inner := Vec4{r.x + pad.x, r.y + pad.y, r.z - 2 * pad.x, r.w - 2 * pad.y}
	clip := rect_cut(b.clip_vis, {inner.x - 1, inner.y - 2, inner.z + 3, inner.w + 4})
	list := &c.lists[c.cur]
	append(&list.clips, clip)
	c.pen.clip = u32(len(list.clips) - 1)
	if len(p.text) == 0 && len(p.text2) > 0 {
		draw_text_in(c, p.text2, {inner.x, inner.y, inner.z, lh}, style, with_alpha(theme.muted, 0.7 * fade))
	}
	first := int(p.v[1])
	n := int(p.v[2])
	lines := c.lines[first:][:n]
	caret := line_of(lines, t.caret)
	from := max(0, int(math.floor((p.v[3] - lh) / lh)))
	for k in from ..< n {
		y := inner.y + f32(k) * lh - p.v[3]
		if y > clip.y + clip.w {
			break
		}
		paint_edit_line(c, t, s, p.text, {inner.x, y, inner.z, lh}, style, p.on, 0, lines[k], k, caret)
	}
}
