package app

import "core:strings"
import "z:core"
import "z:tools"
import "z:ui"

MAX_FORM :: 32

Palette :: struct {
	at:    int,
	tool:  string,
	texts: [MAX_FORM]ui.Text,
	picks: [MAX_FORM]int,
	last:  string,
	fresh: bool,
}

palette_free :: proc(p: ^Palette) {
	for &t in p.texts {
		ui.text_free(&t)
	}
	delete(p.last)
}

palette_on :: proc(a: ^App) -> bool {
	return strings.has_prefix(ui.text_string(&a.prompt), "/")
}

palette_open :: proc(a: ^App) {
	ui.text_set(&a.prompt, "/")
	a.palette.tool = ""
	a.palette.at = 0
	a.focus_prompt = true
	a.sheet = .None
}

palette_close :: proc(a: ^App) {
	ui.text_clear(&a.prompt)
	a.palette.tool = ""
	a.palette.at = 0
}

tool_score :: proc(t: ^core.Tool, query: string) -> int {
	if query == "" {
		return 1
	}
	title := strings.to_lower(tool_title(t.name), context.temp_allocator)
	q := strings.to_lower(strings.trim_space(query), context.temp_allocator)
	q, _ = strings.replace_all(q, "_", " ", context.temp_allocator)
	if strings.has_prefix(title, q) {
		return 100
	}
	if at := strings.index(title, q); at >= 0 {
		return 80 if at > 0 && title[at - 1] == ' ' else 50
	}
	words := strings.fields(q, context.temp_allocator)
	hay := strings.to_lower(strings.concatenate({title, " ", t.synonyms, " ", t.doc}, context.temp_allocator), context.temp_allocator)
	for w in words {
		if !strings.contains(hay, w) {
			return 0
		}
	}
	return 20 if len(words) > 0 else 1
}

palette_matches :: proc(query: string) -> []^core.Tool {
	list := tools.registry()
	out := make([dynamic]^core.Tool, 0, len(list), context.temp_allocator)
	scores := make([dynamic]int, 0, len(list), context.temp_allocator)
	for &t in list {
		score := tool_score(&t, query)
		if score == 0 {
			continue
		}
		at := len(out)
		for at > 0 && scores[at - 1] < score {
			at -= 1
		}
		inject_at(&out, at, &t)
		inject_at(&scores, at, score)
	}
	return out[:]
}

tool_icon :: proc(name: string) -> ui.Icon {
	switch name {
	case "undo":
		return .Undo
	case "redo":
		return .Redo
	case "export":
		return .Export
	case "delete", "clear_model":
		return .Trash
	case "duplicate":
		return .Copy
	case "measure", "mass_report":
		return .Ruler
	case "add_joint", "pose_joint":
		return .Joint
	case "add_board", "route_trace", "add_via", "pour_zone", "run_drc", "add_mounting_hole", "fit_enclosure":
		return .Board
	case "add_component", "connect_pins", "run_erc", "add_supply", "add_probe", "simulate", "list_footprints":
		return .Chip
	case "run_checks", "add_check":
		return .Check
	case "get_tree", "get_source", "insert_source", "replace_source", "describe_model", "move_into", "move_node", "bom", "list_materials":
		return .Tree
	case "set_locked":
		return .Lock
	case "set_visibility":
		return .Eye
	case "select":
		return .Target
	}
	return .Cube
}

palette_pick :: proc(a: ^App, t: ^core.Tool) {
	if len(t.params) == 0 {
		palette_close(a)
		request_with(a, false, false, t.name, nil)
		return
	}
	a.palette.tool = t.name
	a.palette.fresh = true
	for i in 0 ..< MAX_FORM {
		ui.text_clear(&a.palette.texts[i])
		a.palette.picks[i] = 0
	}
	for p, i in t.params {
		if i < MAX_FORM && p.name == "target" && selected(a) != core.NONE_NODE {
			ui.text_set(&a.palette.texts[i], node_title(a, selected(a)))
		}
	}
}

palette_list :: proc(a: ^App, c: ^ui.Ctx, room: f32) {
	query := ui.text_string(&a.prompt)[1:]
	if query != a.palette.last {
		delete(a.palette.last)
		a.palette.last = strings.clone(query)
		a.palette.at = 0
	}
	matches := palette_matches(query)
	if len(matches) == 0 {
		ui.label(c, "No tool matches. Press Escape to go back.", .Muted)
		if ui.key_pressed(c, .Escape) {
			palette_close(a)
		}
		return
	}
	moved := false
	if ui.key_pressed(c, .Down) {
		a.palette.at += 1
		moved = true
	}
	if ui.key_pressed(c, .Up) {
		a.palette.at -= 1
		moved = true
	}
	a.palette.at = clamp(a.palette.at, 0, len(matches) - 1)
	if ui.key_pressed(c, .Escape) {
		palette_close(a)
		return
	}
	if ui.key_pressed(c, .Enter) {
		palette_pick(a, matches[a.palette.at])
		return
	}
	high := c.metrics.control + 4
	l := ui.list_begin(c, "tools", len(matches), high, {w = ui.FILL, h = ui.px(min(room, high * f32(len(matches))))})
	if moved {
		ui.list_reveal(c, &l, a.palette.at)
	}
	for i in ui.list_next(c, &l) {
		t := matches[i]
		g := ui.row_item_begin(c, l.row, i == a.palette.at, {gap = 12, pad = {10, 0, 10, 0}, align = .Center, radius = 8})
		ui.icon_label(c, tool_icon(t.name), c.theme.text if i == a.palette.at else c.theme.muted)
		ui.label(c, tool_title(t.name), .Body, w = ui.px(124 if a.compact else 156))
		ui.label(c, t.doc, .Small, c.theme.muted, w = ui.FILL)
		ui.row_item_end(c)
		if g.clicked {
			palette_pick(a, t)
		}
	}
	ui.list_end(c, &l)
}

palette_form :: proc(a: ^App, c: ^ui.Ctx, room: f32) {
	t, ok := tools.find(a.palette.tool)
	if !ok {
		palette_close(a)
		return
	}
	run := false
	back := ui.key_pressed(c, .Escape)
	if ui.row(c, {w = ui.FILL, gap = 8, align = .Center}, "form_head") {
		ui.icon_label(c, tool_icon(t.name), c.theme.text)
		ui.label(c, tool_title(t.name), .Strong, w = ui.FILL)
		if ui.icon_button(c, "form_close", .Close, tip = "Back to the tools") {
			back = true
		}
	}
	ui.paragraph(c, t.doc, .Small, c.theme.muted, w = ui.FILL)
	missing := false
	if ui.scroll(c, "form", {w = ui.FILL, h = ui.fit(0, max(room - 120, 120)), gap = 4}) {
		for p, i in t.params {
			if i >= MAX_FORM {
				break
			}
			if ui.scope(c, i) {
				if ui.row(c, {w = ui.FILL, gap = 10, align = .Center}) {
					title := arg_title(p.name)
					if p.req {
						title = strings.concatenate({title, " *"}, context.temp_allocator)
					}
					ui.label(c, title, .Muted, w = ui.px(104))
					#partial switch p.type {
					case .Enum:
						ui.dropdown(c, "pick", &a.palette.picks[i], enum_options(p.options, p.req))
					case .Bool:
						ui.dropdown(c, "pick", &a.palette.picks[i], {"Default", "Yes", "No"})
					case:
						r := ui.text_field(c, "text", &a.palette.texts[i], p.doc)
						if a.palette.fresh {
							a.palette.fresh = false
							ui.focus_last(c)
						}
						run = run || r.submitted
						missing = missing || (p.req && strings.trim_space(ui.text_string(&a.palette.texts[i])) == "")
					}
				}
			}
		}
	}
	if ui.row(c, {w = ui.FILL, gap = 8, justify = .End, align = .Center}, "form_foot") {
		if ui.button(c, "Back", .Ghost) {
			back = true
		}
		run = ui.button(c, "Run", .Primary, .Play, disabled = missing) || run
	}
	if back {
		ui.text_set(&a.prompt, "/")
		a.palette.tool = ""
		a.focus_prompt = true
		return
	}
	if run && !missing {
		args := form_args(a, t)
		name := t.name
		palette_close(a)
		request_with(a, false, false, name, args)
	}
}

arg_title :: proc(name: string) -> string {
	key := core.key_from_word(name)
	return key_title(key) if key != .None else tool_title(name)
}

enum_options :: proc(options: string, req: bool) -> []string {
	words := strings.fields(options, context.temp_allocator)
	if req {
		return words
	}
	out := make([]string, len(words) + 1, context.temp_allocator)
	out[0] = "Default"
	copy(out[1:], words)
	return out
}

form_args :: proc(a: ^App, t: ^core.Tool) -> []core.Arg {
	out := make([dynamic]core.Arg, 0, len(t.params), context.temp_allocator)
	for p, i in t.params {
		if i >= MAX_FORM {
			break
		}
		at := a.palette.picks[i]
		#partial switch p.type {
		case .Enum:
			names := enum_options(p.options, p.req)
			if at >= 0 && at < len(names) && (p.req || at > 0) {
				append(&out, core.Arg{p.name, names[at]})
			}
		case .Bool:
			if at > 0 {
				append(&out, core.Arg{p.name, at == 1})
			}
		case:
			text := strings.trim_space(ui.text_string(&a.palette.texts[i]))
			if text != "" {
				append(&out, core.Arg{p.name, text})
			}
		}
	}
	return out[:]
}
