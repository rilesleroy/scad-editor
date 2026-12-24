package app

import "core:strings"
import "z:brain"
import "z:core"
import "z:ui"

BAR_WIDE :: f32(660)

param_title :: proc(a: ^App, p: core.Param_Out) -> string {
	same := 0
	for other in a.session.scene.params {
		same += int(strings.equal_fold(other.label, p.label))
	}
	if same == 1 && p.label != p.name && strings.contains(p.label, " ") {
		return p.label
	}
	plain, _ := strings.replace_all(p.name, "_", " ", context.temp_allocator)
	return plain
}

expr_mentions :: proc(d: ^core.Document, x: core.Expr_Id, name: string) -> bool {
	for at := x; at != core.NONE_EXPR; at = d.exprs[at].next {
		e := d.exprs[at]
		if e.op == .Ident && core.str(d, e.str) == name || expr_mentions(d, e.a, name) || expr_mentions(d, e.b, name) || expr_mentions(d, e.c, name) {
			return true
		}
	}
	return false
}

joint_slides :: proc(d: ^core.Document, n: core.Node) -> bool {
	for at := n.first_prop; at != core.NONE_PROP; at = d.props[at].next {
		if d.props[at].key == .Type {
			return core.str(d, d.exprs[d.props[at].expr].str) == "prismatic"
		}
	}
	return false
}

param_unit :: proc(d: ^core.Document, name: string, depth := 0) -> string {
	for n in d.nodes {
		if .Dead in n.flags {
			continue
		}
		for at := n.first_prop; at != core.NONE_PROP; at = d.props[at].next {
			p := d.props[at]
			if !expr_mentions(d, p.expr, name) {
				continue
			}
			if n.kind == .Let || n.kind == .Param {
				inner := core.str(d, n.name)
				if p.key == .Value && depth < 4 && inner != name {
					if unit := param_unit(d, inner, depth + 1); unit != "" {
						return unit
					}
				}
				continue
			}
			if n.kind == .Joint && (p.key == .Value || p.key == .Min || p.key == .Max) {
				return " mm" if joint_slides(d, n) else " degrees"
			}
			f, known := core.field_of(n.kind, p.key)
			if !known {
				continue
			}
			if p.key == .Rot || f.type == .Angle {
				return " degrees"
			}
			if p.key == .At || p.key == .Size || f.type == .Length || f.type == .Points2 {
				return " mm"
			}
		}
	}
	return ""
}

suggestions :: proc(a: ^App) -> []string {
	out := make([dynamic]string, 0, 6, context.temp_allocator)
	scene := a.session.scene
	if scene == nil || len(scene.parts) == 0 {
		append(&out, "Add a 60x40x20 box", "Add a cylinder 30 mm wide and 50 mm tall", "Add a 50x30 board")
		return out[:]
	}
	id := selected(a)
	if id != core.NONE_NODE && a.session.doc.nodes[id].kind == .Part && core.str(&a.session.doc, a.session.doc.nodes[id].name) != "" {
		metal := false
		for p in scene.parts {
			if p.node == id && int(p.material) < len(scene.materials) {
				metal = strings.has_prefix(scene.materials[p.material].name, "alu")
			}
		}
		append(&out, "Make it steel" if metal else "Make it aluminium", "Move it up 10 mm", "Duplicate it", "How heavy is it?")
		return out[:]
	}
	printed := false
	for p in scene.parts {
		printed = printed || (p.kind == .Printed && !p.hidden)
	}
	for p in scene.params {
		if p.is_number && p.max > p.min && !drives_joint(a, p.name) {
			v := p.value + (p.max - p.min) * 0.25
			if v > p.max {
				v = p.min + (p.max - p.min) * 0.25
			}
			if p.step > 0 {
				v = p.min + f64(int((v - p.min) / p.step + 0.5)) * p.step
			}
			append(&out, strings.concatenate({"Set ", param_title(a, p), " to ", number_short(v), param_unit(&a.session.doc, p.name)}, context.temp_allocator))
			break
		}
	}
	if len(scene.boards) > 0 {
		append(&out, "Check the board")
	}
	append(&out, "How heavy is it?", "Add a 20x10x5 box")
	append(&out, "Export an STL" if printed else "Export the gerbers")
	return out[:]
}

submit_prompt :: proc(a: ^App) {
	text := strings.clone(ui.text_string(&a.prompt), context.temp_allocator)
	if strings.trim_space(text) == "" {
		return
	}
	ui.text_clear(&a.prompt)
	send_prompt(a, text)
}

selection_chip :: proc(a: ^App, c: ^ui.Ctx, lift: f32) {
	id := selected(a)
	if !a.compact || id == core.NONE_NODE || a.thread.open || a.section.on || a.ruler.on || a.mode != int(Mode.Model) || palette_on(a) {
		return
	}
	if ui.capsule(c, {pad = {18, 6, 6, 6}, gap = 6, at = ui.at_bottom(lift)}, "chosen") {
		ui.label(c, node_caption(a, id), .Body, w = ui.fit(0, 150))
		ui.spacer(c, ui.px(4))
		if ui.button(c, "Edit", .Primary) {
			a.sheet = .Inspect
		}
		if ui.icon_button(c, "hide_it", .Eye_Off) {
			set_shown(a, id, false)
			select_node(a, core.NONE_NODE)
		}
		if ui.icon_button(c, "drop_it", .Close) {
			select_node(a, core.NONE_NODE)
		}
	}
}

command_bar :: proc(a: ^App, c: ^ui.Ctx) {
	margin := EDGE if !a.compact else 10
	wide := min(c.size.x - c.safe.x - c.safe.z - margin * 2, BAR_WIDE)
	if !a.compact {
		wide = min(wide, max(c.size.x - 2 * (GIZMO + EDGE * 2 + 10), 380))
	}
	above := c.size.y - c.safe.y - c.safe.w - c.metrics.control - 80
	room := min(above * (0.62 if a.compact else 0.52), 460)
	palette := palette_on(a)
	phase, note := brain.status(&a.mind)
	busy := brain.busy(&a.mind)
	asking := phase == .Need_Choice && a.thread.running
	history := a.thread.open && !palette && (len(a.thread.lines) > 0)
	tall := history || palette || asking || busy
	st := ui.Style {
		w      = ui.px(wide),
		pad    = {16, 14, 10, 8} if tall else {10, 8, 10, 8},
		gap    = 8,
		bg     = DEEP_GLASS if tall else {},
		radius = 26,
		at     = ui.at_bottom(margin),
	}
	picked := a.compact && selected(a) != core.NONE_NODE
	if len(a.thread.lines) == 0 && !picked && !palette && !busy && a.thread.serial == 0 && len(a.prompt.data) == 0 && a.speech != .Listening {
		chips(a, c, wide, margin + c.metrics.control + 16 + 16)
	} else {
		selection_chip(a, c, margin + c.metrics.control + 16 + 14)
	}
	if ui.glass(c, st, key = "chat") {
		a.bar_rect = c.boxes[ui.current(c)].state.to
		if palette {
			if a.palette.tool != "" {
				palette_form(a, c, room)
			} else {
				palette_list(a, c, room)
			}
		} else if history {
			history_view(a, c, room, busy, note)
		} else if busy {
			busy_row(c, note)
		}
		if asking && !palette {
			choice_rows(a, c, note)
		}
		if !(palette && a.palette.tool != "") {
			input_row(a, c, busy)
		}
	}
}

chips :: proc(a: ^App, c: ^ui.Ctx, wide, lift: f32) {
	if a.mode != int(Mode.Model) || a.section.on && a.compact || a.ruler.on && a.compact {
		return
	}
	list := suggestions(a)
	list = list[:min(len(list), 2 if a.compact else 4)]
	if ui.row(c, {w = ui.fit(0, wide), gap = 16, justify = .Center, at = ui.at_bottom(lift)}, "chips") {
		for s in list {
			if ui.button(c, s, .Glass) {
				send_prompt(a, s)
			}
		}
	}
}

busy_row :: proc(c: ^ui.Ctx, note: string) {
	if ui.row(c, {w = ui.FILL, gap = 12, align = .Center, h = ui.fit(26)}, "busy") {
		ui.progress(c, -1, ui.px(48))
		ui.label(c, note, .Muted, w = ui.FILL)
	}
}

history_view :: proc(a: ^App, c: ^ui.Ctx, room: f32, busy: bool, note: string) {
	latest := thread_undo_line(a)
	if ui.scroll(c, "thread", {w = ui.FILL, h = ui.fit(0, room), gap = 2, pad = {0, 0, 8, 0}}, follow = true) {
		for &l, i in a.thread.lines {
			if !ui.lazy_begin(c, line_key(l.serial)) {
				ui.lazy_end(c)
				continue
			}
			switch l.kind {
			case .User:
				if ui.row(c, {w = ui.FILL, pad = {0, 10 if i > 0 else 0, 0, 4}}) {
					ui.paragraph(c, l.text, .Strong, w = ui.FILL)
				}
			case .Reply:
				ui.paragraph(c, l.text, .Body, w = ui.FILL)
			case .Error:
				if ui.row(c, {w = ui.FILL, gap = 8, pad = {0, 2, 0, 2}}) {
					ui.icon_label(c, .Warning, c.theme.alert, 16)
					ui.paragraph(c, l.text, .Body, c.theme.alert, w = ui.FILL)
				}
			case .Step:
				step_row(a, c, &l, i == latest && !busy)
			}
			ui.lazy_end(c)
		}
		if busy {
			busy_row(c, note)
		}
	}
	ui.separator(c)
}

step_row :: proc(a: ^App, c: ^ui.Ctx, l: ^Line, undoable: bool) {
	if ui.row(c, {w = ui.FILL, gap = 10, align = .Start, pad = {0, 3, 0, 3}}) {
		if ui.column(c, {pad = {0, 2, 0, 0}}) {
			ui.icon_label(c, tool_icon(l.tool) if l.ok else .Warning, c.theme.muted if l.ok else c.theme.alert, 16)
		}
		if ui.column(c, {w = ui.FILL, gap = 2}) {
			if ui.row(c, {w = ui.FILL, gap = 10, align = .Center}) {
				ui.label(c, tool_title(l.tool), .Body)
				ui.label(c, l.args, .Small, c.theme.muted, w = ui.FILL)
				ui.label(c, l.source, .Small, c.theme.muted)
			}
			if l.text != "" {
				ui.paragraph(c, l.text, .Small, c.theme.muted if l.ok else c.theme.alert, w = ui.FILL)
			}
		}
		if undoable {
			if ui.button(c, "Undo", .Flat) {
				do_undo(a)
			}
		}
	}
}

choice_rows :: proc(a: ^App, c: ^ui.Ctx, note: string) {
	if ui.column(c, {w = ui.FILL, gap = 6, pad = {0, 2, 0, 4}}, "choices") {
		ui.paragraph(c, note, .Body, w = ui.FILL)
		if ui.row(c, {w = ui.FILL, gap = 6, line_gap = 6, wrap = true}) {
			for text, i in brain.choices(&a.mind) {
				if ui.scope(c, i) {
					if ui.button(c, text, .Flat) {
						brain.choose(&a.mind, &a.session, i)
						a.thread.running = true
						return
					}
				}
			}
		}
	}
}

input_row :: proc(a: ^App, c: ^ui.Ctx, busy: bool) {
	if ui.row(c, {w = ui.FILL, gap = 4, align = .End}, "input") {
		if len(a.thread.lines) > 0 && !palette_on(a) {
			if ui.icon_button(c, "history", .Chevron_Down if a.thread.open else .Chat, tip = "Hide the conversation" if a.thread.open else "Show the conversation") {
				a.thread.open = !a.thread.open
			}
		} else if ui.icon_button(c, "tools", .Search, tip = "All tools, Ctrl K") {
			if palette_on(a) {
				palette_close(a)
			} else {
				palette_open(a)
			}
		}
		if ui.row(c, {w = ui.FILL, h = ui.fit(c.metrics.control), align = .Center, pad = {4, 0, 4, 0}}, "well") {
			if a.speech == .Listening {
				ui.paragraph(c, a.speech_partial if a.speech_partial != "" else "Listening\u2026", .Body, c.theme.text if a.speech_partial != "" else c.theme.muted, w = ui.FILL)
			} else {
				opt := ui.AREA
				opt.bare = true
				opt.max_lines = 6
				hint := "Describe a change" if a.compact else "Describe a part, a joint or a circuit"
				if palette_on(a) {
					hint = "Find a tool"
				}
				r := ui.text_area(c, "prompt", &a.prompt, hint, opt)
				a.prompt_id = c.last_id
				if a.focus_prompt && !a.naming {
					a.focus_prompt = false
					ui.focus_last(c)
				}
				if r.submitted && !busy && !palette_on(a) {
					submit_prompt(a)
				}
			}
		}
		if a.host != nil && a.host.speech_poll != nil && !palette_on(a) {
			if ui.voice_button(c, "mic", a.speech_level, a.speech == .Listening) {
				voice_toggle(a)
			}
			ui.tooltip(c, "Stop dictation" if a.speech == .Listening else "Dictate")
		}
		if busy {
			if ui.icon_button(c, "stop", .Stop, .Primary, tip = "Stop") {
				brain.cancel(&a.mind)
			}
		} else if !palette_on(a) {
			empty := strings.trim_space(ui.text_string(&a.prompt)) == ""
			if ui.icon_button(c, "send", .Send, .Ghost if empty else .Primary, tip = "Send", disabled = empty) {
				submit_prompt(a)
			}
		}
	}
}

line_key :: proc(serial: int) -> string {
	return strings.concatenate({"line", number_short(f64(serial))}, context.temp_allocator)
}
