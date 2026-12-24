package ui

import "core:math"
import "z:core"

View :: struct {
	id:             Id,
	rect:           Vec4,
	hovered:        bool,
	held:           bool,
	clicked:        bool,
	double_clicked: bool,
	context_menu:   bool,
	gesture:        bool,
	mouse:          Vec2,
	orbit:          Vec2,
	pan:            Vec2,
	zoom:           f32,
}

viewport :: proc(c: ^Ctx, key: string, view: core.Viewport, st := Style{w = FILL, h = FILL}) -> (out: View) {
	st := st
	st.flags += {.Hit, .Drag_X, .Drag_Y}
	i, s := box_make(c, make_id(c, key), false, st.flags, st.at.to != .None)
	apply_style(c, i, st)
	g := signal(c, s, is_disabled(c, i))
	p := paint_of(c, i, paint_viewport)
	p.v[0] = f32(len(c.pending_views))
	append(&c.pending_views, Pending_View{view})
	out = {
		id             = s.id,
		rect           = s.abs,
		hovered        = g.hovered,
		held           = g.held,
		clicked        = g.clicked && (g.by_key || !c.moved),
		double_clicked = g.double_clicked,
		context_menu   = c.grab_click == s.id || (g.context_menu && c.long_pressed),
		mouse          = c.mouse - {s.abs.x, s.abs.y},
		zoom           = 1,
	}
	if g.held && c.moved {
		if .Shift in c.input.mods {
			out.pan += c.delta
		} else {
			out.orbit += c.delta
		}
		c.cursor = .Grab
	}
	if c.grab_id == s.id {
		out.pan += c.delta
		c.cursor = .Grab
	}
	over := c.hot == s.id && (c.active == NO_ID || c.active == s.id)
	if over && c.input.wheel.y != 0 {
		out.zoom *= math.exp(-c.input.wheel.y * 0.0018)
	}
	touches := c.input.touches
	if len(touches) == 2 {
		mid := (touches[0].pos + touches[1].pos) * 0.5
		if c.pinching {
			over = c.grab_id == s.id || over_viewport(c, s.id, mid)
			if over {
				out.pan += mid - c.pinch_at
			}
		}
		c.pinching = true
		c.pinch_at = mid
		over = over || over_viewport(c, s.id, mid)
	} else {
		c.pinching = false
	}
	if over && c.input.pinch != 0 {
		out.zoom *= max(0.1, 1 + c.input.pinch)
	}
	out.gesture = out.orbit != {} || out.pan != {} || out.zoom != 1
	return
}

@(private)
over_viewport :: proc(c: ^Ctx, id: Id, at: Vec2) -> bool {
	h := hit_test(c, at)
	return h != nil && h.id == id
}

@(private)
paint_viewport :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	v := c.pending_views[int(p.v[0])].view
	v.rect = b.vis
	append(&c.lists[c.cur].viewports, v)
}

canvas_begin :: proc(c: ^Ctx, key: string, st := Style{w = FILL, h = FILL}) -> Signal {
	st := st
	st.flags += {.Hit, .Clip, .Drag_X, .Drag_Y}
	i, s := open(c, .Stack, st, make_id(c, key), false)
	return signal(c, s, is_disabled(c, i))
}

canvas_end :: proc(c: ^Ctx) {
	close(c)
}

sparkline :: proc(c: ^Ctx, values: []f32, w := FILL, h: f32 = 28, col := Color{}, key := "", loc := #caller_location) {
	id, auto := container_id(c, key, loc)
	_, s, p := leaf(c, id, auto, w, px(h), {64, h}, {}, paint_spark)
	lo, hi := range_of(values)
	p.floats = keep_floats(c, values)
	p.v[0] = aux_spring(c, s, 0, lo)
	p.v[1] = aux_spring(c, s, 1, hi)
	p.color = col if col.a > 0 else c.theme.text
}

@(private)
keep_floats :: proc(c: ^Ctx, values: []f32) -> []f32 {
	out := scratch_slice(&c.scratch, f32, len(values))
	copy(out, values)
	return out
}

@(private)
range_of :: proc(values: []f32) -> (lo, hi: f32) {
	lo, hi = max(f32), min(f32)
	for v in values {
		if math.is_nan(v) || math.is_inf(v) {
			continue
		}
		lo = min(lo, v)
		hi = max(hi, v)
	}
	if lo > hi {
		return 0, 1
	}
	if hi - lo < 1e-9 * max(1, abs(hi)) {
		return lo - 0.5, hi + 0.5
	}
	return
}

@(private)
paint_trace :: proc(c: ^Ctx, r: Vec4, values: []f32, lo, hi: f32, col: Color, width: f32) -> (last_point: Vec2) {
	n := len(values)
	if n == 0 || r.z <= 1 {
		return
	}
	span := max(hi - lo, 1e-12)
	y_of :: #force_inline proc(r: Vec4, v, lo, span: f32) -> f32 {
		return r.y + r.w * (1 - clamp((v - lo) / span, 0, 1))
	}
	columns := max(int(r.z / 4), 2)
	if n > columns * 6 {
		previous: Vec2
		started := false
		for k in 0 ..< columns {
			a := k * n / columns
			b := max(a + 1, (k + 1) * n / columns)
			vlo, vhi := max(f32), min(f32)
			for v in values[a:min(b, n)] {
				if !math.is_nan(v) {
					vlo = min(vlo, v)
					vhi = max(vhi, v)
				}
			}
			if vlo > vhi {
				started = false
				continue
			}
			x := r.x + r.z * (f32(k) + 0.5) / f32(columns)
			top := Vec2{x, y_of(r, vhi, lo, span)}
			bottom := Vec2{x, y_of(r, vlo, lo, span)}
			if bottom.y - top.y < 3 {
				middle := (top + bottom) * 0.5
				if started {
					draw_line(c, previous, middle, col, width)
				}
				previous = middle
				started = true
				last_point = middle
				continue
			}
			rising := started && abs(previous.y - bottom.y) < abs(previous.y - top.y)
			near, far := bottom if rising else top, top if rising else bottom
			if started {
				draw_line(c, previous, near, col, width)
			}
			draw_line(c, near, far, col, width)
			previous = far
			started = true
			last_point = far
		}
		return
	}
	previous: Vec2
	started := false
	stride := max(1, (n + columns - 1) / columns)
	for q := 0; q < n - 1 + stride; q += stride {
		k := min(q, n - 1)
		v := values[k]
		if math.is_nan(v) || math.is_inf(v) {
			started = false
			continue
		}
		at := Vec2{r.x + (r.z * f32(k) / f32(max(n - 1, 1))), y_of(r, v, lo, span)}
		if started {
			draw_line(c, previous, at, col, width)
		}
		previous = at
		started = true
		last_point = at
	}
	return
}

@(private)
paint_spark :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	r := rect_inset(b.vis, 3)
	at := paint_trace(c, r, p.floats, p.v[0], p.v[1], p.color, 1.25)
	if len(p.floats) > 0 {
		draw_disc(c, at, 2, c.theme.accent)
	}
}

Series :: struct {
	name:   string,
	values: []f32,
	color:  Color,
}

SERIES_COLORS :: [6]Color{{0.8745, 0.9451, 0.2510, 1}, {1, 1, 1, 1}, {0.45, 0.72, 0.95, 1}, {0.95, 0.55, 0.30, 1}, {0.62, 0.88, 0.66, 1}, {0.75, 0.62, 0.95, 1}}

plot :: proc(c: ^Ctx, key: string, series: []Series, x_from, x_to: f32, unit := "", x_unit := "", h: f32 = 160, w := FILL) {
	i, s := box_make(c, make_id(c, key), false, {.Hit, .Drag_X})
	b := &c.boxes[i]
	b.sz = {w, px(h)}
	b.inner = {160, h}
	g := signal(c, s)
	p := paint_of(c, i, paint_plot)
	lo, hi := max(f32), min(f32)
	for q in series {
		a, e := range_of(q.values)
		lo = min(lo, a)
		hi = max(hi, e)
	}
	if lo > hi {
		lo, hi = 0, 1
	}
	step := nice_step(hi - lo, 4)
	lo = math.floor(lo / step + 1e-4) * step
	hi = math.ceil(hi / step - 1e-4) * step
	kept := scratch_slice(&c.scratch, Series, len(series))
	colors := SERIES_COLORS
	for q, k in series {
		kept[k] = q
		kept[k].name = keep_text(c, q.name)
		kept[k].values = keep_floats(c, q.values)
		if q.color.a == 0 {
			kept[k].color = colors[k % len(colors)]
		}
	}
	p.any = raw_data(kept)
	p.mode = u8(min(len(series), 255))
	p.v[0] = aux_spring(c, s, 0, lo)
	p.v[1] = aux_spring(c, s, 1, hi)
	p.v[2] = step
	p.v[3] = x_from
	p.v[4] = x_to
	p.text = keep_text(c, unit)
	p.text2 = keep_text(c, x_unit)
	p.on = g.hovered || g.held
}

nice_step :: proc(span: f32, count: int) -> f32 {
	raw := max(span, 1e-12) / f32(max(count, 1))
	base := math.pow(10, math.floor(math.log10(raw)))
	m := raw / base
	return base * (1 if m < 1.5 else (2 if m < 3.5 else (5 if m < 7.5 else 10)))
}

@(private)
paint_plot :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	series := ([^]Series)(p.any)[:p.mode]
	left: f32 = 44
	r := Vec4{b.vis.x + left, b.vis.y + 20, max(0, b.vis.z - left - 6), max(0, b.vis.w - 40)}
	lo, hi, step := p.v[0], p.v[1], p.v[2]
	t := text_style(c, .Small)
	t.tabular = true
	t.size = 11
	decimals := decimals_for(f64(step))
	first := math.ceil(lo / step - 1e-3)
	for k in 0 ..< 12 {
		v := (first + f32(k)) * step
		if v > hi + step * 0.01 {
			break
		}
		y := r.y + r.w * (1 - (v - lo) / max(hi - lo, 1e-12))
		draw_rect(c, {r.x, y - 0.5, r.z, 1}, with_alpha(theme.line, 0.4 if k > 0 else 0.9))
		draw_text_in(c, format_number(c, f64(v), min(decimals, 4)), {b.vis.x, y - 8, left - 8, 16}, t, theme.muted, 1)
	}
	draw_text_in(c, format_number(c, f64(p.v[3]), 2), {r.x, r.y + r.w + 4, 80, 14}, t, theme.muted)
	draw_text_in(c, format_number(c, f64(p.v[4]), 2, p.text2), {r.x + r.z - 100, r.y + r.w + 4, 100, 14}, t, theme.muted, 1)
	for q in series {
		paint_trace(c, r, q.values, lo, hi, q.color, 1.5)
	}
	x := r.x
	inside := p.on && c.mouse.x >= r.x && c.mouse.x <= r.x + r.z
	f := clamp((c.mouse.x - r.x) / max(r.z, 1), 0, 1)
	if inside {
		draw_rect(c, {c.mouse.x - 0.5, r.y, 1, r.w}, with_alpha(theme.text, 0.35))
		draw_text_in(c, format_number(c, f64(mix(p.v[3], p.v[4], f)), 3, p.text2), {c.mouse.x - 50, r.y + r.w + 4, 100, 14}, t, theme.text, 0.5)
	}
	for q in series {
		draw_rect(c, {x, b.vis.y + 7, 8, 2}, q.color)
		x = draw_text(c, q.name, {x + 12, b.vis.y + 12}, t, theme.muted)
		if inside && len(q.values) > 0 {
			v := q.values[int(math.round(f * f32(len(q.values) - 1)))]
			x = draw_text(c, format_number(c, f64(v), min(decimals + 1, 5), p.text), {x + 6, b.vis.y + 12}, t, theme.text)
			y := r.y + r.w * (1 - clamp((v - lo) / max(hi - lo, 1e-12), 0, 1))
			draw_disc(c, {c.mouse.x, y}, 2.5, q.color)
		}
		x += 14
	}
}

meter :: proc(c: ^Ctx, text: string, v, lo, hi: f32, warn: f32 = 0, unit := "", w := FILL) {
	_, s, p := leaf(c, make_id(c, text), false, w, px(34), {140, 34}, {}, paint_meter)
	p.text = keep_text(c, visible_label(text))
	step := nice_step(hi - lo, 100)
	p.text2 = format_number(c, f64(v), min(decimals_for(f64(step)), 4), unit)
	p.v[0] = aux_spring(c, s, 0, f32(slider_fraction(f64(v), f64(lo), f64(hi))))
	p.v[1] = lit(c, s, warn > 0 && v > warn)
	p.v[2] = f32(slider_fraction(f64(warn), f64(lo), f64(hi))) if warn > 0 else -1
}

@(private)
paint_meter :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	r := b.vis
	t := number_style(c)
	draw_text_in(c, p.text, {r.x, r.y, r.z - VALUE_WIDE, 20}, text_style(c, .Muted))
	ink := mix(theme.text, theme.alert, p.v[1])
	draw_text_in(c, p.text2, {r.x + r.z - VALUE_WIDE, r.y, VALUE_WIDE, 20}, t, ink, 1)
	n := clamp(int(r.z / 6), 4, 64)
	unit := r.z / f32(n)
	for k in 0 ..< n {
		f := clamp(p.v[0] * f32(n) - f32(k), 0, 1)
		draw_rect(c, {r.x + f32(k) * unit, r.y + 23, unit - 2, 6}, mix(with_alpha(theme.line, 0.45), ink, f))
	}
	if p.v[2] >= 0 {
		draw_rect(c, {r.x + r.z * p.v[2] - 1, r.y + 20, 1, 12}, theme.alert)
	}
}

Column :: struct {
	title: string,
	w:     f32,
	fixed: bool,
	align: f32,
	mono:  bool,
}

Table :: struct {
	using list: List,
	columns:    []Column,
}

table_begin :: proc(c: ^Ctx, key: string, columns: []Column, count: int, st := Style{w = FILL, h = FILL}) -> (t: Table) {
	open(c, .Column, st, make_id(c, key), false)
	kept := scratch_slice(&c.scratch, Column, len(columns))
	titles := scratch_slice(&c.scratch, string, len(columns))
	for q, k in columns {
		kept[k] = q
		titles[k] = keep_text(c, q.title, true)
	}
	t.columns = kept
	_, _, p := leaf(c, make_id(c, "head"), false, FILL, px(26), {}, {.No_Exit}, paint_cells)
	p.any = raw_data(kept)
	p.strings = titles
	p.on = true
	t.list = list_begin(c, "rows", count)
	return
}

table_next :: proc(c: ^Ctx, t: ^Table) -> (index: int, ok: bool) {
	return list_next(c, &t.list)
}

table_row :: proc(c: ^Ctx, t: ^Table, cells: []string, selected := false, tint := Color{}) -> Signal {
	i, s, p := leaf(c, make_id(c, "row"), false, FILL, px(t.row), {}, {.Hit, .Focus}, paint_cells)
	g := signal(c, s, is_disabled(c, i))
	arrow_focus(c, g)
	if g.hovered {
		c.cursor = .Hand
	}
	kept := scratch_slice(&c.scratch, string, min(len(cells), len(t.columns)))
	for &q, k in kept {
		q = keep_text(c, cells[k])
	}
	p.any = raw_data(t.columns)
	p.strings = kept
	p.color = tint
	p.v[0] = lit(c, s, selected)
	return g
}

table_end :: proc(c: ^Ctx, t: ^Table) {
	list_end(c, &t.list)
	close(c)
}

@(private)
paint_cells :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	columns := ([^]Column)(p.any)[:len(p.strings)]
	r := b.vis
	style := text_style(c, .Label) if p.on else text_style(c, .Body)
	if !p.on {
		row_back(c, r, s.hover, p.v[0], s.hold)
		style.size = 13
	}
	fixed, weights: f32
	for q in columns {
		if q.fixed {
			fixed += q.w
		} else {
			weights += max(q.w, 0.0001)
		}
	}
	room := max(0, r.z - 16 - fixed - 12 * f32(max(len(columns) - 1, 0)))
	x := r.x + 8
	for q, k in columns {
		w := q.w if q.fixed else room * max(q.w, 0.0001) / max(weights, 0.0001)
		t := style
		if q.mono && !p.on {
			t = text_style(c, .Mono)
			t.size = 12
		}
		t.tabular = !p.on
		draw_text_in(c, p.strings[k], {x, r.y, w, r.w}, t, p.color, q.align)
		x += w + 12
	}
	draw_rect(c, {r.x, r.y + r.w - 1, r.z, 1}, with_alpha(theme.line, 1 if p.on else 0.35))
}
