package ui

import "base:runtime"
import "core:math"
import "z:core"

MAX_TOASTS :: 6
TOAST_SECONDS :: 4.0
TOAST_ACTION_SECONDS :: 12.0
TIP_DELAY :: 0.45

Toast :: struct {
	serial:   u64,
	severity: core.Severity,
	until:    f64,
	len:      int,
	bytes:    [192]u8,
	act_len:  int,
	act:      [32]u8,
}

GLASS_RADIUS :: f32(14)

glass_begin :: proc(c: ^Ctx, st := Style{}, dir := Dir.Column, key := "", loc := #caller_location) {
	st := st
	if in_glass(c) {
		st.bg = {}
	} else {
		st.flags += {.Glass, .Block}
	}
	if st.radius == 0 {
		st.radius = GLASS_RADIUS
	}
	id, auto := container_id(c, key, loc)
	open(c, dir, st, id, auto)
}

@(deferred_in = glass_scope_end)
glass :: proc(c: ^Ctx, st := Style{}, dir := Dir.Column, key := "", loc := #caller_location) -> bool {
	glass_begin(c, st, dir, key, loc)
	return true
}

@(private)
glass_scope_end :: proc(c: ^Ctx, st: Style, dir: Dir, key: string, loc: runtime.Source_Code_Location) {
	close(c)
}

capsule_begin :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) {
	st := st
	if st.pad == {} {
		st.pad = all(6)
	}
	if st.gap == 0 {
		st.gap = 4
	}
	if st.align == .Start {
		st.align = .Center
	}
	if st.radius == 0 {
		st.radius = 999
	}
	glass_begin(c, st, .Row, key, loc)
}

@(deferred_in = capsule_scope_end)
capsule :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) -> bool {
	capsule_begin(c, st, key, loc)
	return true
}

@(private)
capsule_scope_end :: proc(c: ^Ctx, st: Style, key: string, loc: runtime.Source_Code_Location) {
	close(c)
}

@(deferred_in = panel_scope_end)
panel :: proc(c: ^Ctx, st := Style{}, key := "", loc := #caller_location) -> bool {
	st := st
	if st.bg.a == 0 {
		st.bg = c.theme.bg
	}
	if st.border == 0 {
		st.border = 1
	}
	st.flags += {.Block}
	column_begin(c, st, key, loc)
	return true
}

@(private)
panel_scope_end :: proc(c: ^Ctx, st: Style, key: string, loc: runtime.Source_Code_Location) {
	close(c)
}

@(private)
popup_contains :: proc(c: ^Ctx, id, press: Id) -> bool {
	at := press
	for _ in 0 ..< 8 {
		if at == id {
			return true
		}
		if at == NO_ID {
			return false
		}
		s := state_find(c, at)
		if s == nil {
			return false
		}
		at = s.parent_popup
	}
	return false
}

popover_begin :: proc(c: ^Ctx, key: string, open_flag: ^bool, anchor := NO_ID, st := Style{}) -> bool {
	if !open_flag^ {
		return false
	}
	anchor := anchor if anchor != NO_ID else c.last_id
	id := make_id(c, key)
	old := state_find(c, id)
	fresh := old == nil || old.frame + 1 != c.frame
	if !fresh {
		outside := c.pressed_any && c.pressed_id != anchor && !popup_contains(c, id, c.press_popup)
		if outside {
			open_flag^ = false
			return false
		}
		if .Escape in c.keys && c.top_popup == id {
			c.keys -= {.Escape}
			open_flag^ = false
			c.focus = anchor
			return false
		}
	}
	st := st
	if st.pad == {} {
		st.pad = all(6)
	}
	if st.radius == 0 {
		st.radius = GLASS_RADIUS
	}
	st.flags += {.Glass, .Block, .Popup}
	if st.at.to == .None {
		st.at = at_id(anchor)
	}
	i, s := open(c, .Column, st, id, false)
	b := &c.boxes[i]
	s.parent_popup = b.popup_id
	b.popup_id = id
	b.scroll_id = NO_ID
	b.z += 1
	c.next_top_popup = id
	return true
}

popover_end :: proc(c: ^Ctx) {
	close(c)
}

@(deferred_in_out = popover_scope_end)
popover :: proc(c: ^Ctx, key: string, open_flag: ^bool, anchor := NO_ID, st := Style{}) -> bool {
	return popover_begin(c, key, open_flag, anchor, st)
}

@(private)
popover_scope_end :: proc(c: ^Ctx, key: string, open_flag: ^bool, anchor: Id, st: Style, shown: bool) {
	if shown {
		close(c)
	}
}

modal_begin :: proc(c: ^Ctx, key: string, open_flag: ^bool, title := "", width: f32 = 420, dismiss := true) -> bool {
	if !open_flag^ {
		return false
	}
	id := make_id(c, key)
	old := state_find(c, id)
	fresh := old == nil || old.frame + 1 != c.frame
	if !fresh && dismiss {
		if (.Escape in c.keys && c.top_popup == id) || c.clicked_id == id {
			c.keys -= {.Escape}
			open_flag^ = false
			return false
		}
	}
	scrim := Style {
		w       = FILL,
		h       = FILL,
		pad     = all(16),
		align   = .Center,
		justify = .Center,
		bg      = {0, 0, 0, 0.62},
		flags   = {.Modal, .Popup, .Block},
		at      = at_window({0, 0}),
	}
	i, s := open(c, .Stack, scrim, id, false)
	b := &c.boxes[i]
	s.parent_popup = b.popup_id
	b.popup_id = id
	b.scroll_id = NO_ID
	b.z += 10
	c.next_top_popup = id
	open(c, .Column, {w = grow(1, 0, width), pad = all(20), gap = 12, flags = {.Solid, .Block}, radius = 2, bg = SOLID_PANEL}, make_id(c, "panel"), false)
	if len(title) > 0 {
		styled_label(c, title, text_style(c, .Title), {}, 0, false, make_id(c, "title"), false)
	}
	return true
}

modal_end :: proc(c: ^Ctx) {
	close(c)
	close(c)
}

@(deferred_in_out = modal_scope_end)
modal :: proc(c: ^Ctx, key: string, open_flag: ^bool, title := "", width: f32 = 420, dismiss := true) -> bool {
	return modal_begin(c, key, open_flag, title, width, dismiss)
}

@(private)
modal_scope_end :: proc(c: ^Ctx, key: string, open_flag: ^bool, title: string, width: f32, dismiss: bool, shown: bool) {
	if shown {
		modal_end(c)
	}
}

dropdown :: proc(c: ^Ctx, key: string, index: ^int, options: []string, w := FILL, disabled := false) -> (changed: bool) {
	h := c.metrics.control
	t := text_style(c, .Body)
	wide: f32 = 60
	if w.kind == .Fit {
		for o in options {
			wide = max(wide, measure(c, visible_label(o), t))
		}
	}
	flags := Flags{.Hit, .Focus}
	if disabled {
		flags += {.Disabled}
	}
	i, s, p := leaf(c, make_id(c, key), false, w, px(h), {math.ceil(wide) + 40, h}, flags, paint_dropdown)
	g := signal(c, s, is_disabled(c, i))
	if g.hovered {
		c.cursor = .Hand
	}
	if g.clicked {
		s.open = !s.open
	}
	if g.focused && !s.open {
		step := 0
		if .Up in c.keys {
			step = -1
		}
		if .Down in c.keys {
			step = 1
		}
		if step != 0 {
			c.keys -= {.Up, .Down}
			next := clamp(index^ + step, 0, len(options) - 1)
			changed = next != index^
			index^ = next
		}
	}
	p.text = keep_text(c, visible_label(options[index^])) if index^ >= 0 && index^ < len(options) else ""
	p.v[0] = lit(c, s, s.open)
	p.v[1] = aux_spring(c, s, 0, 1 if s.open else 0)
	p.off = is_disabled(c, i)
	push_id(c, key)
	room := max(160, s.to.z)
	if popover_begin(c, "menu", &s.open, s.id, {w = fit(room), h = fit(0, 320), flags = {.Scroll_Y}}) {
		menu := c.boxes[current(c)].state
		b := &c.boxes[current(c)]
		b.scroll_id = menu.id
		scroll_update(c, menu, {menu.to.z, menu.to.w}, {f64(menu.content.x), f64(menu.content.y)}, {.Scroll_Y}, false)
		b.shift.y = -f32(menu.scroll.y)
		for o, k in options {
			push_id(c, k)
			if menu_item(c, o, selected = k == index^) {
				changed = index^ != k
				index^ = k
				s.open = false
				c.focus = s.id
			}
			if menu.born == c.frame && k == index^ && c.focus_visible {
				c.focus = c.last_id
			}
			pop_id(c)
		}
		popover_end(c)
	}
	pop_id(c)
	c.last_id = s.id
	c.last_state = s
	c.last_signal = g
	if changed {
		c.committed = true
	}
	return
}

@(private)
paint_dropdown :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	theme := &c.theme
	fade := off_factor(p)
	r := b.vis
	draw_outline(c, r, with_alpha(mix(mix(theme.line, theme.text, 0.6 * s.hover), theme.accent, p.v[0]), fade), 1, 2, with_alpha(theme.panel, 0.4 * s.hover))
	draw_text_in(c, p.text, {r.x + 10, r.y, r.z - 36, r.w}, text_style(c, .Body), with_alpha(theme.text, fade))
	draw_icon(c, .Chevron_Down, {r.x + r.z - 24, r.y + (r.w - 14) * 0.5, 14, 14}, with_alpha(theme.muted, fade), 1.25, p.v[1] * math.PI)
}

toast :: proc(c: ^Ctx, text: string, severity := core.Severity.Info, action := "") -> u64 {
	slot := 0
	for t, i in c.toasts {
		if t.serial == 0 {
			slot = i
			break
		}
		if t.serial < c.toasts[slot].serial {
			slot = i
		}
	}
	c.toast_serial += 1
	t := &c.toasts[slot]
	t.serial = c.toast_serial
	t.severity = severity
	t.until = c.time + (TOAST_SECONDS if severity == .Info else TOAST_SECONDS * 1.75)
	t.len = min(len(text), len(t.bytes))
	for t.len > 0 && t.len < len(text) && text[t.len] & 0xC0 == 0x80 {
		t.len -= 1
	}
	copy(t.bytes[:t.len], text)
	t.act_len = copy(t.act[:], action)
	if t.act_len > 0 {
		t.until = c.time + TOAST_ACTION_SECONDS
	}
	c.settle = 2
	return t.serial
}

toast_acted :: proc(c: ^Ctx, id: u64) -> bool {
	if id == 0 || c.toast_act != id {
		return false
	}
	c.toast_act = 0
	return true
}

toast_dismiss :: proc(c: ^Ctx, id: u64) {
	for &t in c.toasts {
		if id != 0 && t.serial == id {
			t.serial = 0
			c.settle = 2
		}
	}
}

@(private)
toasts_build :: proc(c: ^Ctx) {
	any: bool
	for &t in c.toasts {
		if t.serial != 0 && c.time >= t.until {
			t.serial = 0
		}
		any = any || t.serial != 0
	}
	if !any && c.frame > 1 {
		s := state_find(c, TOAST_ID)
		if s == nil || c.frame - s.frame > 30 {
			return
		}
	}
	i, _ := open(c, .Column, {gap = 8, align = .Center, at = at_top(max(c.toast_top, 16))}, TOAST_ID, false)
	c.boxes[i].z = 200
	previous: u64
	for _ in 0 ..< MAX_TOASTS {
		pick := -1
		for t, k in c.toasts {
			if t.serial > previous && (pick < 0 || t.serial < c.toasts[pick].serial) {
				pick = k
			}
		}
		if pick < 0 {
			break
		}
		t := &c.toasts[pick]
		previous = t.serial
		c.wake = min(c.wake, f32(t.until - c.time))
		id := hash_word(TOAST_ID, t.serial)
		open(c, .Row, {gap = 10, pad = {14, 10, 18, 10}, align = .Center, w = fit(0, 520), radius = 20, flags = {.Glass, .Block, .Hit}}, id, false)
		g := signal(c, state_find(c, id))
		if g.clicked {
			t.serial = 0
		}
		icon := Icon.Check if t.severity == .Info else Icon.Warning
		_, _, p := leaf(c, make_id(c, "icon"), false, px(16), px(16), {}, {}, paint_icon_leaf)
		p.icon = icon
		p.color = c.theme.alert if t.severity == .Error else c.theme.text
		styled_label(c, string(t.bytes[:t.len]), text_style(c, .Body), {}, 0, true, make_id(c, "text"), false)
		if t.act_len > 0 {
			if g.hovered {
				t.until = max(t.until, c.time + 2)
			}
			if button(c, string(t.act[:t.act_len])) {
				c.toast_act = t.serial
				t.serial = 0
				c.settle = 2
			}
		}
		close(c)
	}
	close(c)
}

@(private)
TOAST_ID :: Id(0x70A57)
@(private)
TIP_ID :: Id(0x71B)

icon_label :: proc(c: ^Ctx, icon: Icon, col := Color{}, size: f32 = 16, loc := #caller_location) {
	_, _, p := leaf(c, hash_loc(seed(c), loc), true, px(size), px(size), {}, {}, paint_icon_leaf)
	p.icon = icon
	p.color = col if col.a > 0 else c.theme.muted
}

@(private)
paint_icon_leaf :: proc(c: ^Ctx, b: ^Box, s: ^State, p: ^Paint) {
	draw_icon(c, p.icon, b.vis, p.color)
}

tooltip :: proc(c: ^Ctx, text: string) {
	g := c.last_signal
	by_focus := g.focused && c.focus_visible
	if (!g.hovered && !by_focus) || c.input.is_touch || c.active != NO_ID || len(text) == 0 {
		return
	}
	if c.tip_id != g.id {
		c.tip_id = g.id
		c.tip_start = c.time
		if c.time - c.tip_warm < 0.25 {
			c.tip_start = c.time - TIP_DELAY
		}
	}
	c.tip_shown = true
	c.tip_text = keep_text(c, text)
	c.tip_beside = c.boxes[current(c)].dir == .Column
}

@(private)
tooltip_build :: proc(c: ^Ctx) {
	if !c.tip_shown {
		c.tip_id = NO_ID
		return
	}
	left := TIP_DELAY - (c.time - c.tip_start)
	if left > 0 {
		c.wake = min(c.wake, f32(left))
		return
	}
	c.tip_warm = c.time
	at := at_id(c.tip_id, 8)
	if owner := state_find(c, c.tip_id); c.tip_beside && owner != nil {
		if owner.abs.x + owner.abs.z * 0.5 < c.size.x * 0.5 {
			at = {.Anchor, {1, 0.5}, {0, 0.5}, {12, 0}, c.tip_id}
		} else {
			at = {.Anchor, {0, 0.5}, {1, 0.5}, {-12, 0}, c.tip_id}
		}
	}
	i, _ := open(c, .Row, {pad = {8, 5, 8, 5}, radius = 2, bg = SOLID_PANEL, border = 1, w = fit(0, 320), at = at}, TIP_ID, false)
	c.boxes[i].z = 210
	styled_label(c, c.tip_text, text_style(c, .Small), {}, 0, true, make_id(c, "text"), false)
	close(c)
}
