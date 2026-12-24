package ui

import "base:intrinsics"
import "core:math"
import "z:core"

Button_Kind :: enum u8 {
	Flat,
	Primary,
	Glass,
	Ghost,
	Danger,
}

leaf :: proc(c: ^Ctx, id: Id, auto: bool, w, h: Size, inner: Vec2, flags: Flags, draw: Paint_Proc) -> (index: i32, s: ^State, p: ^Paint) {
	index, s = box_make(c, id, auto, flags)
	b := &c.boxes[index]
	b.sz = {w, h}
	b.inner = inner
	b.inner_min = inner
	p = paint_of(c, index, draw)
	return
}

@(private)
is_disabled :: #force_inline proc(c: ^Ctx, i: i32) -> bool {
	return .Disabled in c.boxes[i].flags
}

@(private)
in_glass :: proc(c: ^Ctx) -> bool {
	i := current(c)
	for i > 0 {
		if .Glass in c.boxes[i].flags {
			return true
		}
		i = c.boxes[i].parent
	}
	return false
}

@(private)
off_factor :: #force_inline proc(p: ^Paint) -> f32 {
	return 0.38 if p.off else 1
}

label :: proc(c: ^Ctx, s: string, kind := Text_Kind.Body, col := Color{}, w := Size{}, align: f32 = 0, tabular := false, key := "", loc := #caller_location) {
	t := text_style(c, kind)
	if col.a > 0 {
		t.color = col
	}
	t.tabular = tabular
	id, auto := container_id(c, key, loc)
	styled_label(c, s, t, w, align, false, id, auto)
}

paragraph :: proc(c: ^Ctx, s: string, kind := Text_Kind.Body, col := Color{}, w := Size{}, key := "", loc := #caller_location) {
	t := text_style(c, kind)
	if col.a > 0 {
		t.color = col
	}
	id, auto := container_id(c, key, loc)
	styled_label(c, s, t, w, 0, true, id, auto)
}

styled_label :: proc(c: ^Ctx, s: string, t: Text_Style, w: Size, align: f32, wrap: bool, id: Id, auto: bool) {
	i, _ := box_make(c, id, auto)
	kept := keep_text(c, s, t.upper)
	b := &c.boxes[i]
	b.text = i32(len(c.texts))
	wide: f32
	if wrap {
		from := 0
		for k in 0 ..= len(kept) {
			if k == len(kept) || kept[k] == '\n' {
				wide = max(wide, measure(c, kept[from:k], t))
				from = k + 1
			}
		}
	} else {
		wide = measure(c, kept, t)
	}
	b.inner = {math.ceil(wide), line_height(t)}
	b.inner_min = {min(wide, 24), b.inner.y}
	b.sz.x = w
	leaf_text := push_raw(&c.texts)
	leaf_text^ = {
		text  = kept,
		style = t,
		align = align,
		wrap  = wrap,
	}
}

heading :: proc(c: ^Ctx, number: int, title: string, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	_, _, p := leaf(c, id, auto, FILL, px(34), {}, {}, paint_heading)
	b := scratch_bytes(&c.scratch, 2)
	n := clamp(number, 0, 99)
	b[0] = u8('0' + n / 10)
	b[1] = u8('0' + n % 10)
	p.text = string(b)
	p.text2 = keep_text(c, title, true)
}

@(private)
paint_heading :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	t := text_style(c, .Label)
	t.tabular = true
	r := b.vis
	draw_text_in(c, p.text, {r.x, r.y, 24, r.w - 1}, t)
	t.tabular = false
	draw_text_in(c, p.text2, {r.x + 26, r.y, r.z - 26, r.w - 1}, t, c.theme.text)
	draw_rect(c, {r.x, r.y + r.w - 1, r.z, 1}, c.theme.line)
}

separator :: proc(c: ^Ctx, loc := #caller_location) {
	i, _, p := leaf(c, hash_loc(seed(c), loc), true, {}, {}, {}, {.No_Exit}, paint_separator)
	vertical := c.boxes[c.boxes[i].parent].dir == .Row
	c.boxes[i].sz = {px(1), FILL} if vertical else {FILL, px(1)}
	p.color = c.theme.line
}

@(private)
paint_separator :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	draw_rect(c, b.vis, p.color)
}

button :: proc(c: ^Ctx, text: string, kind := Button_Kind.Flat, icon := Icon.None, w := Size{}, disabled := false, on := false) -> bool {
	return button_signal(c, text, kind, icon, w, disabled, on).clicked
}

button_signal :: proc(c: ^Ctx, text: string, kind := Button_Kind.Flat, icon := Icon.None, w := Size{}, disabled := false, on := false) -> Signal {
	kind := kind
	if kind == .Glass && in_glass(c) {
		kind = .Ghost
	}
	t := button_text(c)
	kept := keep_text(c, visible_label(text))
	h := c.metrics.glass if kind == .Glass else c.metrics.control
	wide := measure(c, kept, t)
	inner := wide + (28 if kind == .Glass else 2 * (c.metrics.pad + 2))
	if icon != .None {
		inner += c.metrics.icon + (6 if len(kept) > 0 else 0)
	}
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, w, px(h), {math.ceil(inner), h}, flags, paint_button)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	p.text = kept
	p.icon = icon
	p.mode = u8(kind)
	p.off = is_disabled(c, i)
	p.v[0] = lit(c, s, on)
	p.v[1] = wide
	if kind == .Glass {
		glass_leaf(c, i, s, h * 0.5)
	}
	return g
}

icon_button :: proc(c: ^Ctx, key: string, icon: Icon, kind := Button_Kind.Ghost, on := false, tip := "", disabled := false) -> bool {
	kind := kind
	if kind == .Glass && in_glass(c) {
		kind = .Ghost
	}
	h := c.metrics.glass if kind == .Glass else c.metrics.control
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, key), false, px(h), px(h), {h, h}, flags, paint_button)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	p.icon = icon
	p.mode = u8(kind)
	p.off = is_disabled(c, i)
	p.v[0] = lit(c, s, on)
	if kind == .Glass {
		glass_leaf(c, i, s, h * 0.5)
	}
	if len(tip) > 0 {
		tooltip(c, tip)
	}
	return g.clicked
}

@(private)
button_text :: proc(c: ^Ctx) -> Text_Style {
	t := text_style(c, .Strong)
	t.size = c.metrics.text
	return t
}

@(private)
glass_leaf :: proc(c: ^Ctx, i: i32, s: ^State, radius: f32) {
	f := surface_of(c, i)
	b := &c.boxes[i]
	b.flags += {.Glass}
	f.radius = radius
	f.press = s.hold
	f.bg = with_alpha(c.theme.text, 0.02 + 0.07 * s.hover)
}

@(private)
paint_button :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	kind := Button_Kind(p.mode)
	fade := off_factor(p)
	r := rect_inset(b.vis, s.hold * 0.75)
	ink := theme.text
	on := p.v[0]
	radius: f32 = 2
	if b.layer == .Overlay && kind != .Glass && r.w > 0 && b.z == 0 {
		radius = r.w * 0.5
	}
	switch kind {
	case .Flat:
		draw_outline(c, r, with_alpha(mix(theme.line, theme.text, 0.75 * s.hover), fade), 1, radius, with_alpha(theme.panel, 0.55 * s.hover + 0.45 * s.hold))
		ink = mix(theme.text, theme.accent, on)
	case .Primary:
		fill := with_alpha(mix(theme.accent, theme.text, 0.22 * s.hover - 0.1 * s.hold), fade)
		draw_glow(c, r, fill, with_alpha(theme.accent, 0.42 * s.hover * fade), 16, radius)
		ink = theme.on_accent
	case .Danger:
		draw_outline(c, r, with_alpha(theme.alert, (0.6 + 0.4 * s.hover) * fade), 1, radius, with_alpha(theme.alert, 0.16 * s.hover + 0.16 * s.hold))
		ink = theme.alert
	case .Ghost:
		a := 0.09 * s.hover + 0.08 * s.hold + 0.06 * on
		if a > 0.003 {
			draw_rect(c, r, with_alpha(theme.text, a), radius)
		}
		ink = mix(mix(theme.muted, theme.text, max(s.hover, 1 if len(p.text) > 0 else 0)), theme.accent, on)
	case .Glass:
		ink = mix(theme.text, theme.accent, on)
	}
	ink = with_alpha(ink, fade)
	side := c.metrics.icon
	if len(p.text) == 0 {
		draw_icon(c, p.icon, {r.x + (r.z - side) * 0.5, r.y + (r.w - side) * 0.5, side, side}, ink)
		return
	}
	t := button_text(c)
	wide := p.v[1]
	total := wide + (side + 6 if p.icon != .None else 0)
	room := r.z - 8
	x := r.x + max(4, (r.z - total) * 0.5)
	if p.icon != .None {
		draw_icon(c, p.icon, {x, r.y + (r.w - side) * 0.5, side, side}, ink)
		x += side + 6
		room -= side + 6
	}
	target := b.size.x - 8 - (side + 6 if p.icon != .None else 0)
	draw_text_in(c, p.text, {x, r.y, max(room, min(target, wide)), r.w}, t, ink)
}

toggle :: proc(c: ^Ctx, text: string, v: ^bool, w := FILL, disabled := false) -> bool {
	t := text_style(c, .Body)
	kept := keep_text(c, visible_label(text))
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, w, px(c.metrics.control), {math.ceil(measure(c, kept, t)) + 50, 0}, flags, paint_toggle)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	if g.clicked {
		v^ = !v^
		c.committed = true
	}
	p.text = kept
	p.off = is_disabled(c, i)
	p.v[0] = aux_spring(c, s, 0, 1 if v^ else 0)
	p.v[1] = lit(c, s, v^)
	return g.clicked
}

@(private)
paint_toggle :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	h: f32 = 24 if c.input.is_touch else 16
	w := h * 1.9
	k := Vec4{r.x + r.z - w, r.y + (r.w - h) * 0.5, w, h}
	draw_text_in(c, p.text, {r.x, r.y, r.z - w - 12, r.w}, text_style(c, .Body), with_alpha(theme.text, fade))
	on := p.v[1]
	line := mix(mix(theme.line, theme.text, 0.6 * s.hover), theme.accent, on)
	draw_outline(c, k, with_alpha(line, fade), 1, 2, with_alpha(theme.accent, 0.14 * on))
	side := h - 6
	stretch := 4 * s.hold
	travel := w - 6 - side - stretch
	draw_rect(c, {k.x + 3 + travel * p.v[0], k.y + 3, side + stretch, side}, with_alpha(mix(theme.muted, theme.accent, on), fade), 1)
}

checkbox :: proc(c: ^Ctx, text: string, v: ^bool, w := Size{}, disabled := false) -> bool {
	t := text_style(c, .Body)
	kept := keep_text(c, visible_label(text))
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, w, px(c.metrics.control), {math.ceil(measure(c, kept, t)) + 26, 0}, flags, paint_checkbox)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	if g.clicked {
		v^ = !v^
		c.committed = true
	}
	p.text = kept
	p.off = is_disabled(c, i)
	p.v[0] = aux_spring(c, s, 0, 1 if v^ else 0)
	return g.clicked
}

@(private)
paint_checkbox :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	on := p.v[0]
	k := rect_inset({r.x, r.y + (r.w - 16) * 0.5, 16, 16}, s.hold)
	draw_outline(c, k, with_alpha(mix(mix(theme.line, theme.text, 0.6 * s.hover), theme.accent, on), fade), 1, 2, with_alpha(theme.accent, on * fade))
	if on > 0.02 {
		a := Vec2{k.x + 3.5, k.y + 8.2}
		m := Vec2{k.x + 6.8, k.y + 11.4}
		e := Vec2{k.x + 12.6, k.y + 5}
		first := min(1, on * 2.5)
		ink := with_alpha(theme.on_accent, fade)
		draw_line(c, a, mix(a, m, first), ink, 1.75)
		if on > 0.4 {
			draw_line(c, m, mix(m, e, (on - 0.4) / 0.6), ink, 1.75)
		}
	}
	draw_text_in(c, p.text, {r.x + 26, r.y, r.z - 26, r.w}, text_style(c, .Body), with_alpha(theme.text, fade))
}

tabs :: proc(c: ^Ctx, key: string, index: ^int, names: []string, w := Size{}, icons: []Icon = nil) -> (changed: bool) {
	glass := in_glass(c)
	h := c.metrics.control
	i, s := open(c, .Row, {w = w, h = px(h), flags = {.Focus, .Block}}, make_id(c, key), false)
	g := signal(c, s, is_disabled(c, i))
	p := paint_of(c, i, paint_tabs)
	p.v[0] = f32(index^)
	p.on = glass
	if g.focused {
		if .Left in c.keys && index^ > 0 {
			index^ -= 1
			changed = true
		}
		if .Right in c.keys && index^ < len(names) - 1 {
			index^ += 1
			changed = true
		}
		c.keys -= {.Left, .Right}
	}
	t := button_text(c)
	for name, k in names {
		kept := keep_text(c, visible_label(name))
		wide := measure(c, kept, t)
		icon := icons[k] if k < len(icons) else Icon.None
		inner := wide + 24
		if icon != .None {
			inner += c.metrics.icon + (6 if len(kept) > 0 else 0)
		}
		j, ts, q := leaf(c, make_id(c, k), false, grow(1, inner) if w.kind != .Fit else {}, FILL, {math.ceil(inner), h}, {.Hit}, paint_tab)
		tg := signal(c, ts, is_disabled(c, j))
		if tg.clicked && index^ != k {
			index^ = k
			changed = true
		}
		if tg.hovered {
			c.cursor = .Hand
		}
		q.text = kept
		q.icon = icon
		q.v[0] = lit(c, ts, index^ == k)
		q.v[1] = wide
	}
	c.paints[c.boxes[i].paint].v[0] = f32(index^)
	c.last_id = s.id
	c.last_state = s
	if changed {
		c.committed = true
	}
	close(c)
	return
}

@(private)
paint_tabs :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	k := b.first
	for _ in 0 ..< int(p.v[0]) {
		if k < 0 {
			break
		}
		k = c.boxes[k].next
	}
	radius: f32 = b.vis.w * 0.5 if p.on else 2
	if !p.on {
		draw_outline(c, b.vis, theme.line, 1, radius)
	}
	if k < 0 {
		return
	}
	item := &c.boxes[k]
	left := item.pos.x
	right := item.pos.x + item.size.x
	forward := left >= s.aux.x
	if s.aux.y == 0 {
		s.aux.x = left
		s.aux.y = right
	}
	x0 := aux_spring(c, s, 0, left, OMEGA if forward else OMEGA_LEAD)
	x1 := aux_spring(c, s, 1, right, OMEGA_LEAD if forward else OMEGA)
	r := Vec4{b.vis.x + x0, b.vis.y, max(0, x1 - x0), b.vis.w}
	if p.on {
		draw_rect(c, rect_inset(r, 2), with_alpha(theme.text, 0.13), radius - 2)
		return
	}
	draw_rect(c, rect_inset(r, 1), with_alpha(theme.panel, 0.8), 1)
	draw_rect(c, {r.x + 1, r.y + r.w - 2, max(0, r.z - 2), 2}, theme.accent)
}

@(private)
paint_tab :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	ink := mix(theme.muted, theme.text, max(p.v[0], s.hover))
	r := b.vis
	side := c.metrics.icon
	wide := p.v[1]
	total := wide
	if p.icon != .None {
		total += side + (6 if len(p.text) > 0 else 0)
	}
	x := r.x + max(4, (r.z - total) * 0.5)
	if p.icon != .None {
		draw_icon(c, p.icon, {x, r.y + (r.w - side) * 0.5, side, side}, ink)
		x += side + 6
	}
	draw_text_in(c, p.text, {x, r.y, max(wide, 0), r.w}, button_text(c), ink)
}

slider_fraction :: proc(v, lo, hi: f64) -> f64 {
	if hi <= lo || math.is_nan(v) {
		return 0
	}
	return clamp((v - lo) / (hi - lo), 0, 1)
}

slider_snap :: proc(v, lo, hi, step: f64) -> f64 {
	if hi <= lo || math.is_nan(v) {
		return lo
	}
	if step <= 0 {
		return clamp(v, lo, hi)
	}
	n := math.round((v - lo) / step)
	last_step := math.floor((hi - lo) / step + 1e-9)
	if v >= hi {
		return hi
	}
	out := lo + min(n, last_step) * step
	d := max(decimals_for(step), decimals_for(lo) if abs(lo) < 1e9 else 0)
	p := math.pow(10, f64(d))
	return clamp(math.round(out * p) / p, lo, hi)
}

slider :: proc(c: ^Ctx, text: string, v: ^$T, lo, hi: T, step: T = 0, unit := "", w := FILL, disabled := false) -> bool where intrinsics.type_is_numeric(T) {
	x := f64(v^)
	st := f64(step)
	when intrinsics.type_is_integer(T) {
		st = max(st, 1)
	}
	if slider_f64(c, text, &x, f64(lo), f64(hi), st, unit, w, disabled) {
		v^ = T(x)
		return true
	}
	return false
}

@(private)
VALUE_WIDE :: f32(84)

slider_f64 :: proc(c: ^Ctx, text: string, v: ^f64, lo, hi, step: f64, unit := "", w := FILL, disabled := false) -> (changed: bool) {
	h := c.metrics.slider
	flags := Flags{.Hit, .Focus, .Drag_X}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, w, px(h), {160, h}, flags, paint_slider)
	g := signal(c, s, is_disabled(c, i))
	r := s.abs
	value_box := Vec4{r.x + r.z - VALUE_WIDE, r.y, VALUE_WIDE, h * 0.5}
	key_step := step if step > 0 else (hi - lo) / 100
	before := v^
	decimals := decimals_for(step) if step > 0 else 2
	if c.editing != s.id {
		on_value := rect_has(value_box, c.mouse)
		if g.hovered {
			c.cursor = .Text if on_value && !g.held else .Resize_X
		}
		if g.pressed {
			if c.click_count <= 1 {
				c.edit_start = v^
			}
			c.drag_value = v^
			if !c.input.is_touch && !on_value && c.mouse.y > r.y + h * 0.45 && r.z > 0 {
				c.drag_value = lo + (hi - lo) * f64(clamp((c.mouse.x - r.x) / r.z, 0, 1))
				v^ = slider_snap(c.drag_value, lo, hi, step)
			}
		} else if g.held && c.moved && r.z > 0 {
			rate := 0.1 if .Shift in c.input.mods else 1.0
			c.drag_value = clamp(c.drag_value + f64(c.delta.x / r.z) * (hi - lo) * rate, lo, hi)
			v^ = slider_snap(c.drag_value, lo, hi, step)
		}
		if g.double_clicked || g.by_key || (g.clicked && on_value && !c.moved) {
			if g.double_clicked {
				v^ = c.edit_start
			}
			number_open(c, s, v^, decimals)
		} else if c.input.is_touch && g.clicked && !c.moved && r.z > 0 {
			v^ = slider_snap(lo + (hi - lo) * f64(clamp((c.mouse.x - r.x) / r.z, 0, 1)), lo, hi, step)
			c.committed = v^ != c.edit_start
		} else if g.released && v^ != c.edit_start {
			c.committed = true
		}
		if g.focused && !g.held && c.editing != s.id {
			if number_keys(c, v, lo, hi, key_step) {
				c.committed = true
			}
		}
	}
	number_edit(c, s, g, v, lo, hi, value_box, 1)
	f := f32(slider_fraction(v^, lo, hi))
	shown := aux_spring(c, s, 0, f, OMEGA_DIRECT if g.held else OMEGA)
	number := v^
	if !g.held && shown != f {
		number = lo + (hi - lo) * f64(shown)
	}
	p.text = keep_text(c, visible_label(text))
	p.text2 = format_number(c, number, decimals, unit)
	p.v[0] = shown
	p.v[1] = lit(c, s, g.held || (g.focused && c.focus_visible) || c.editing == s.id)
	ticks := (hi - lo) / step if step > 0 else 10
	p.v[2] = f32(ticks) if ticks >= 1 && ticks <= 24 else 10
	p.on = c.editing == s.id
	p.off = is_disabled(c, i)
	return v^ != before
}

@(private)
number_keys :: proc(c: ^Ctx, v: ^f64, lo, hi, step: f64) -> bool {
	before := v^
	n: f64
	big := 10.0 if .Shift in c.input.mods else 1.0
	if .Left in c.keys || .Down in c.keys {
		n -= big
	}
	if .Right in c.keys || .Up in c.keys {
		n += big
	}
	if .Page_Down in c.keys {
		n -= 10
	}
	if .Page_Up in c.keys {
		n += 10
	}
	if n != 0 {
		p := math.pow(10, f64(min(decimals_for(step) + 2, 9)))
		v^ = clamp(math.round((v^ + n * step) * p) / p, lo, hi)
	}
	if .Home in c.keys && lo > -1e300 {
		v^ = lo
	}
	if .End in c.keys && hi < 1e300 {
		v^ = hi
	}
	used := c.keys & {.Left, .Right, .Up, .Down, .Page_Up, .Page_Down, .Home, .End}
	if used != {} {
		c.keys -= used
		c.focus_visible = true
	}
	return v^ != before
}

@(private)
number_open :: proc(c: ^Ctx, s: ^State, v: f64, decimals: int) {
	text := format_number(c, v, decimals)
	text_set(&c.number_text, text)
	text_select_all(&c.number_text)
	c.editing = s.id
	c.focus = s.id
	c.edit_start = v
	s.aux_v.z = 0
}

@(private)
number_style :: proc(c: ^Ctx) -> Text_Style {
	t := text_style(c, .Body)
	t.size = c.metrics.text - 1
	t.tracking = 0
	t.tabular = true
	return t
}

@(private)
number_edit :: proc(c: ^Ctx, s: ^State, g: Signal, v: ^f64, lo, hi: f64, r: Vec4, align: f32) {
	finish := c.blur_id == s.id
	if c.editing == s.id {
		c.text_focus = s.id
		c.text_rect = r
		if .Escape in c.keys {
			c.keys -= {.Escape}
			c.editing = NO_ID
			return
		}
		if .Enter in c.keys {
			c.keys -= {.Enter}
			c.editing = NO_ID
			c.focus_visible = true
			finish = true
		} else {
			t := &c.number_text
			view := Edit_View{number_style(c), nil, false, 1}
			edit_keys(c, t, &view)
			wide := measure(c, text_string(t), view.style)
			x := c.mouse.x - r.x - max(0, r.z - wide) * align
			if rect_has(r, c.press_pos) {
				edit_mouse(c, t, &view, {x, 0}, g)
			}
		}
	}
	if finish {
		if x, ok := parse_number(text_string(&c.number_text)); ok {
			x = clamp(x, lo, hi)
			if x != v^ {
				v^ = x
				c.committed = true
			}
		}
		c.blur_id = NO_ID
	}
}

@(private)
paint_slider :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	top := r.w * 0.5
	active := p.v[1]
	draw_text_in(c, p.text, {r.x, r.y, r.z - VALUE_WIDE - 4, top}, text_style(c, .Body), with_alpha(mix(theme.muted, theme.text, max(s.hover, active)), fade))
	value := Vec4{r.x + r.z - VALUE_WIDE, r.y, VALUE_WIDE, top}
	t := number_style(c)
	if p.on {
		draw_rect(c, {value.x, value.y + value.w - 1, value.z, 1}, theme.accent)
		text := text_string(&c.number_text)
		paint_edit_line(c, &c.number_text, s, text, value, t, true, 1, {0, i32(len(text)), i32(len(text)), 0}, 0, 0)
	} else {
		draw_text_in(c, p.text2, value, t, with_alpha(theme.text, fade), 1)
	}
	y := r.y + r.w * 0.72
	ticks := int(p.v[2])
	for k in 0 ..= ticks {
		x := r.x + (r.z - 1) * f32(k) / f32(ticks)
		draw_rect(c, {x, y + 5, 1, 3}, with_alpha(theme.line, (0.55 + 0.45 * s.hover) * fade))
	}
	draw_rect(c, {r.x, y - 0.5, r.z, 1}, with_alpha(theme.line, fade))
	x := r.x + r.z * p.v[0]
	ink := with_alpha(mix(theme.text, theme.accent, active), fade)
	draw_rect(c, {r.x, y - 1, max(0, x - r.x), 2}, ink)
	touch: f32 = 2 if c.input.is_touch else 1
	w := (3 + 2 * max(s.hover, s.hold)) * touch
	h := (11 + 3 * s.hover - 2 * s.hold) * touch
	k := Vec4{clamp(x - w * 0.5, r.x, r.x + r.z - w), y - h * 0.5, w, h}
	draw_glow(c, k, ink, with_alpha(theme.accent, 0.5 * active * fade), 12, 1)
}

number :: proc(c: ^Ctx, text: string, v: ^$T, step: T = 1, lo := T(0), hi := T(0), unit := "", w := FILL, disabled := false) -> bool where intrinsics.type_is_numeric(T) {
	x := f64(v^)
	a, b := f64(lo), f64(hi)
	if lo == hi {
		a, b = math.INF_F64 * -1, math.INF_F64
		when intrinsics.type_is_integer(T) {
			a, b = f64(min(T)), f64(max(T))
		}
	}
	if number_f64(c, text, &x, f64(step), a, b, unit, w, disabled) {
		v^ = T(x)
		return true
	}
	return false
}

number_f64 :: proc(c: ^Ctx, text: string, v: ^f64, step, lo, hi: f64, unit := "", w := FILL, disabled := false) -> (changed: bool) {
	h := c.metrics.control
	flags := Flags{.Hit, .Focus, .Drag_X}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, w, px(h), {72, h}, flags, paint_number)
	c.boxes[i].inner_min.x = 44
	g := signal(c, s, is_disabled(c, i))
	before := v^
	decimals := decimals_for(step)
	kept := keep_text(c, visible_label(text))
	prefix := measure(c, kept, text_style(c, .Label))
	field := number_field_rect(s.abs, prefix)
	if c.editing != s.id {
		if g.hovered {
			c.cursor = .Resize_X
		}
		if g.pressed {
			c.edit_start = v^
			c.drag_value = v^
		} else if g.held && c.moved {
			rate := 0.1 if .Shift in c.input.mods else 1.0
			c.drag_value = clamp(c.drag_value + f64(c.delta.x) * step * rate, lo, hi)
			fine := step * rate
			v^ = clamp(math.round(c.drag_value / fine) * fine, lo, hi)
			p10 := math.pow(10, f64(decimals_for(fine)))
			v^ = math.round(v^ * p10) / p10
		}
		if g.released && c.moved && v^ != c.edit_start {
			c.committed = true
		}
		if g.clicked && !c.moved || g.by_key {
			number_open(c, s, v^, max(decimals, shown_decimals(v^, decimals)))
		} else if g.focused && !g.held {
			if number_keys(c, v, lo, hi, step) {
				c.committed = true
			}
		}
	}
	number_edit(c, s, g, v, lo, hi, field, 0)
	if s.born == c.frame {
		s.number = v^
	}
	if v^ != s.number {
		jump := f32(s.number - v^)
		s.aux[0] = 0 if g.held || math.is_inf(jump) || math.is_nan(jump) else s.aux[0] + jump
		s.number = v^
	}
	if s.aux[0] != 0 || s.aux_v[0] != 0 {
		aux_spring(c, s, 0, 0)
	}
	p.text = kept
	p.text2 = format_number(c, v^ + f64(s.aux[0]), shown_decimals(v^, decimals), unit)
	p.v[0] = lit(c, s, g.held || c.editing == s.id)
	p.v[1] = prefix
	p.on = c.editing == s.id
	p.off = is_disabled(c, i)
	return v^ != before
}

@(private)
shown_decimals :: proc(v: f64, decimals: int) -> int {
	p := math.pow(10, f64(decimals))
	if abs(v) < 1e9 && abs(math.round(v * p) - v * p) > 1e-6 * max(1, abs(v)) {
		return min(decimals + 1, 6)
	}
	return decimals
}

@(private)
number_field_rect :: proc(r: Vec4, prefix: f32) -> Vec4 {
	x: f32 = 8 + (prefix + 8 if prefix > 0 else 0)
	return {r.x + x, r.y, max(0, r.z - x - 8), r.w}
}

@(private)
paint_number :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	line := mix(mix(theme.line, theme.text, 0.6 * s.hover), theme.accent, p.v[0])
	draw_outline(c, r, with_alpha(line, fade), 1, 2, with_alpha(theme.panel, 0.3 * s.hover))
	if len(p.text) > 0 {
		draw_text_in(c, p.text, {r.x + 8, r.y, p.v[1] + 1, r.w}, text_style(c, .Label), with_alpha(theme.muted, fade))
	}
	field := number_field_rect(r, p.v[1])
	t := number_style(c)
	if p.on {
		text := text_string(&c.number_text)
		paint_edit_line(c, &c.number_text, s, text, field, t, true, 0, {0, i32(len(text)), i32(len(text)), 0}, 0, 0)
		return
	}
	draw_text_in(c, p.text2, field, t, with_alpha(theme.text, fade))
}

vec3 :: proc(c: ^Ctx, key: string, v: ^[3]$T, step: T = 0.1, lo := T(0), hi := T(0), unit := "", w := FILL) -> (changed: bool) {
	names := [3]string{"X", "Y", "Z"}
	open(c, .Row, {w = w, gap = 4}, make_id(c, key), false)
	done := false
	for name, k in names {
		if number(c, name, &v[k], step, lo, hi, unit) {
			changed = true
		}
		done = done || c.committed
	}
	c.committed = done
	close(c)
	return
}

property_begin :: proc(c: ^Ctx, name: string) {
	open(c, .Row, {w = FILL, gap = 8, align = .Center, h = fit(c.metrics.control)}, make_id(c, name), false)
	t := text_style(c, .Muted)
	styled_label(c, visible_label(name), t, pct(36), 0, false, make_id(c, "name"), false)
	open(c, .Row, {w = FILL, gap = 4, align = .Center}, make_id(c, "value"), false)
}

property_end :: proc(c: ^Ctx) {
	close(c)
	close(c)
}

@(deferred_in = property_scope_end)
property :: proc(c: ^Ctx, name: string) -> bool {
	property_begin(c, name)
	return true
}

@(private)
property_scope_end :: proc(c: ^Ctx, name: string) {
	property_end(c)
}

key_hint :: proc(c: ^Ctx, text: string, loc := #caller_location) {
	t := text_style(c, .Small)
	t.color = c.theme.muted
	kept := keep_text(c, text)
	_, _, p := leaf(c, hash_loc(seed(c), loc), true, {}, px(20), {math.ceil(measure(c, kept, t)) + 12, 20}, {}, paint_key_hint)
	p.text = kept
}

@(private)
paint_key_hint :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	draw_outline(c, b.vis, c.theme.line, 1, 2)
	draw_text_in(c, p.text, b.vis, text_style(c, .Small), c.theme.muted, 0.5)
}

progress :: proc(c: ^Ctx, fraction: f32, w := FILL, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	_, s, p := leaf(c, id, auto, w, px(4), {80, 4}, {}, paint_progress)
	p.on = fraction < 0
	p.v[0] = aux_spring(c, s, 0, clamp(fraction, 0, 1))
	if p.on {
		c.moving = true
	}
}

@(private)
paint_progress :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	r := Vec4{b.vis.x, b.vis.y + b.vis.w * 0.5 - 1, b.vis.z, 2}
	draw_rect(c, r, with_alpha(c.theme.line, 0.8))
	if p.on {
		t := f32(math.mod(c.time, 1.2) / 1.2)
		a := ease(clamp(t * 1.4 - 0.4, 0, 1))
		e := ease(clamp(t * 1.4, 0, 1))
		if c.reduced_motion {
			a, e = 0.3, 0.7
		}
		draw_rect(c, {r.x + r.z * a, r.y, r.z * (e - a), r.w}, c.theme.accent)
		return
	}
	if p.v[0] > 0 {
		draw_rect(c, {r.x, r.y, r.z * p.v[0], r.w}, c.theme.accent)
	}
}

swatch :: proc(c: ^Ctx, name: string, col: Color, selected := false, metal: f32 = 0, rough: f32 = 0.5) -> bool {
	side := max(c.metrics.control, 32)
	i, s, p := leaf(c, make_id(c, name), false, px(side), px(side), {side, side}, {.Hit, .Focus}, paint_swatch)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	p.color = col
	p.v[0] = aux_spring(c, s, 0, 1 if selected else 0)
	p.v[1] = metal
	p.v[2] = rough
	tooltip(c, visible_label(name))
	return g.clicked
}

@(private)
paint_swatch :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	on := p.v[0]
	draw_outline(c, b.vis, with_alpha(mix(theme.line, theme.accent, on), max(0.6 * s.hover, on)), 1, 2)
	r := rect_inset(b.vis, 3 + s.hold)
	base := p.color
	shine := (1 - p.v[2]) * (0.35 + 0.35 * p.v[1])
	draw_gradient(c, r, mix(base, Color{1, 1, 1, base.a}, shine), mix(base, Color{0, 0, 0, base.a}, 0.18 + 0.4 * p.v[1]), 1)
	draw_outline(c, r, {1, 1, 1, 0.1}, 1, 1)
}

voice_button :: proc(c: ^Ctx, key: string, level: f32, listening: bool, disabled := false) -> bool {
	glass := !in_glass(c)
	h := c.metrics.glass if glass else c.metrics.control
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, key), false, {}, px(h), {h * 1.9 if listening else h, h}, flags, paint_voice)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	p.v[0] = lit(c, s, listening)
	p.v[1] = aux_spring(c, s, 0, clamp(level, 0, 1) if listening else 0, OMEGA_LEAD)
	p.off = is_disabled(c, i)
	if listening {
		c.moving = true
	}
	if glass {
		glass_leaf(c, i, s, h * 0.5)
		f := surface_of(c, i)
		f.glow = with_alpha(c.theme.accent, 0.5 * p.v[0])
		f.glow_radius = 14
	}
	return g.clicked
}

@(private)
paint_voice :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	on := p.v[0]
	side := c.metrics.icon
	if .Glass not_in b.flags && s.hover + s.hold + on > 0.003 {
		draw_rect(c, r, with_alpha(theme.text, 0.09 * s.hover + 0.08 * s.hold + 0.05 * on), r.w * 0.5)
	}
	if on < 0.995 {
		ink := with_alpha(mix(theme.muted, theme.text, s.hover), fade * (1 - on))
		draw_icon(c, .Mic, {r.x + (r.z - side) * 0.5, r.y + (r.w - side) * 0.5, side, side}, ink)
	}
	if on > 0.005 {
		N :: 7
		gap: f32 = 4
		x := r.x + r.z * 0.5 - gap * (N - 1) * 0.5
		for k in 0 ..< N {
			t := f32(k) - (N - 1) * 0.5
			shape := 1 - 0.18 * abs(t)
			wave := 0.55 + 0.45 * f32(math.sin(c.time * 11 + f64(k) * 1.7)) if !c.reduced_motion else 0.8
			h := 3 + (r.w * 0.55 - 3) * p.v[1] * shape * wave
			cx := x + f32(k) * gap
			draw_line(c, {cx, r.y + (r.w - h) * 0.5}, {cx, r.y + (r.w + h) * 0.5}, with_alpha(theme.accent, on * fade), 2)
		}
	}
}

chat_row :: proc(c: ^Ctx, key: int, from_user: bool, text: string, pending := false, name := "") {
	st := Style{w = FILL, gap = 4, pad = {0, 6, 0, 6}}
	open(c, .Column, st, make_id(c, key), false)
	who := name if len(name) > 0 else ("You" if from_user else "ZCAD")
	t := text_style(c, .Label)
	t.color = c.theme.muted if from_user else c.theme.text
	styled_label(c, who, t, {}, 0, false, make_id(c, "who"), false)
	if len(text) > 0 {
		body := text_style(c, .Body)
		body.color = c.theme.text if from_user else mix(c.theme.text, c.theme.muted, 0.35)
		styled_label(c, text, body, FILL, 0, true, make_id(c, "text"), false)
	}
	if pending {
		progress(c, -1, px(64), "pending")
	}
	close(c)
}

log_row :: proc(c: ^Ctx, key: int, tag, text: string, severity := core.Severity.Info) {
	open(c, .Row, {w = FILL, gap = 10, pad = {0, 3, 0, 3}}, make_id(c, key), false)
	t := text_style(c, .Label)
	body := text_style(c, .Small)
	switch severity {
	case .Info:
	case .Warning:
		t.color = c.theme.text
	case .Error:
		t.color = c.theme.alert
		body.color = c.theme.text
	}
	styled_label(c, tag, t, px(64), 0, false, make_id(c, "tag"), false)
	styled_label(c, text, body, FILL, 0, true, make_id(c, "text"), false)
	close(c)
}

Tree_Item :: struct {
	name:     string,
	detail:   string,
	icon:     Icon,
	depth:    int,
	branch:   bool,
	selected: bool,
	tint:     Color,
	hidden:   ^bool,
	locked:   ^bool,
}

Tree_Signal :: struct {
	using signal: Signal,
	toggled:      bool,
	changed:      bool,
}

tree_row :: proc(c: ^Ctx, key: int, item: Tree_Item, expanded: ^bool) -> (out: Tree_Signal) {
	h := c.metrics.row
	i, s, p := leaf(c, make_id(c, key), false, FILL, px(h), {160, h}, {.Hit, .Focus}, paint_tree_row)
	g := signal(c, s, is_disabled(c, i))
	out.signal = g
	if g.hovered {
		c.cursor = .Hand
	}
	r := s.abs
	left := f32(item.depth) * 14 + 4
	arrow := item.branch && c.mouse.x < r.x + left + 18
	slot := max(h, 22)
	x := r.x + r.z
	if item.hidden != nil {
		x -= slot
		if g.clicked && !g.by_key && c.mouse.x >= x {
			item.hidden^ = !item.hidden^
			out.changed = true
			out.clicked = false
		}
	}
	if item.locked != nil {
		x -= slot
		if out.clicked && !g.by_key && c.mouse.x >= x {
			item.locked^ = !item.locked^
			out.changed = true
			out.clicked = false
		}
	}
	if expanded != nil && item.branch {
		if (out.clicked && !g.by_key && arrow) || g.double_clicked {
			expanded^ = !expanded^
			out.toggled = true
			out.clicked = false
		}
		if g.focused {
			if (.Right in c.keys && !expanded^) || (.Left in c.keys && expanded^) {
				expanded^ = !expanded^
				out.toggled = true
				c.keys -= {.Left, .Right}
			}
		}
	}
	arrow_focus(c, g)
	p.text = keep_text(c, item.name)
	p.text2 = keep_text(c, item.detail)
	p.icon = item.icon
	p.color = item.tint if item.tint.a > 0 else c.theme.muted
	p.on = item.branch
	p.v[0] = lit(c, s, item.selected)
	p.v[1] = left
	p.v[2] = aux_spring(c, s, 0, 1 if expanded != nil && expanded^ else 0)
	p.v[3] = -1 if item.hidden == nil else (1 if item.hidden^ else 0)
	p.v[4] = -1 if item.locked == nil else (1 if item.locked^ else 0)
	p.v[5] = slot
	return
}

@(private)
paint_tree_row :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	r := b.vis
	row_back(c, r, s.hover, p.v[0], s.hold)
	x := r.x + p.v[1]
	if p.on {
		draw_icon(c, .Chevron_Right, {x, r.y + (r.w - 12) * 0.5, 12, 12}, mix(theme.muted, theme.text, s.hover), 1.25, p.v[2] * math.PI * 0.5)
	}
	x += 18
	dim: f32 = 0.45 if p.v[3] > 0 else 1
	if p.icon != .None {
		draw_icon(c, p.icon, {x, r.y + (r.w - 14) * 0.5, 14, 14}, with_alpha(p.color, dim), 1.25)
		x += 20
	}
	right := r.x + r.z
	slot := p.v[5]
	icons := [2]Icon{.Eye, .Unlock}
	marked := [2]Icon{.Eye_Off, .Lock}
	for k in 0 ..< 2 {
		v := p.v[3 + k]
		if v < 0 {
			continue
		}
		right -= slot
		a: f32 = 1 if v > 0 else s.hover * 0.8
		if a > 0.01 {
			draw_icon(c, marked[k] if v > 0 else icons[k], {right + (slot - 14) * 0.5, r.y + (r.w - 14) * 0.5, 14, 14}, with_alpha(theme.muted, a), 1.25)
		}
	}
	t := text_style(c, .Body)
	t.size = c.metrics.text - 1
	room := max(0, right - x - 6)
	wide := min(measure(c, p.text, t), room)
	draw_text_in(c, p.text, {x, r.y, room, r.w}, t, with_alpha(theme.text, dim))
	if len(p.text2) > 0 && room - wide > 40 {
		draw_text_in(c, p.text2, {x + wide + 10, r.y, room - wide - 10, r.w}, text_style(c, .Small), with_alpha(theme.muted, dim), 1)
	}
}

menu_item :: proc(c: ^Ctx, text: string, icon := Icon.None, hint := "", selected := false, disabled := false) -> bool {
	t := text_style(c, .Body)
	kept := keep_text(c, visible_label(text))
	h := c.metrics.control
	inner := measure(c, kept, t) + 24 + (24 if icon != .None else 0) + (measure(c, hint, text_style(c, .Small)) + 24 if len(hint) > 0 else 0) + (22 if selected else 0)
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, text), false, FILL, px(h), {math.ceil(inner), h}, flags, paint_menu_item)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	arrow_focus(c, g)
	p.text = kept
	p.text2 = keep_text(c, hint)
	p.icon = icon
	p.on = selected
	p.off = is_disabled(c, i)
	return g.clicked
}

@(private)
paint_menu_item :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	a := 0.1 * s.hover + 0.06 * s.hold
	if a > 0.003 {
		draw_rect(c, r, with_alpha(theme.text, a), 6)
	}
	x := r.x + 12
	if p.icon != .None {
		draw_icon(c, p.icon, {x - 2, r.y + (r.w - 16) * 0.5, 16, 16}, with_alpha(mix(theme.muted, theme.text, s.hover), fade))
		x += 24
	}
	right := r.x + r.z - 12
	if p.on {
		draw_icon(c, .Check, {right - 14, r.y + (r.w - 14) * 0.5, 14, 14}, theme.accent)
		right -= 20
	}
	if len(p.text2) > 0 {
		draw_text_in(c, p.text2, {x, r.y, right - x, r.w}, text_style(c, .Small), with_alpha(theme.muted, fade), 1)
	}
	draw_text_in(c, p.text, {x, r.y, right - x, r.w}, text_style(c, .Body), with_alpha(theme.text, fade))
}
