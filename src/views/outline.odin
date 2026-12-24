package views

import "core:strings"
import "z:core"
import "z:gfx"
import "z:lang"
import "z:ui"

Drop_Zone :: enum u8 {
	None,
	Before,
	Into,
	After,
}

Outline :: struct {
	rows:     [dynamic]i32,
	keep:     [dynamic]bool,
	query:    ui.Text,
	asked:    [64]u8,
	asked_n:  int,
	version:  u32,
	folds:    u32,
	built:    bool,
	hits:     int,
	dragging: core.Node_Id,
	press:    core.Node_Id,
	target:   i32,
	zone:     Drop_Zone,
	detail:   Orbit,
	detail_of: u64,
	items:    [1]core.Draw_Item,
	builds:   int,
	follow:   int,
}

@(private)
outline_free :: proc(o: ^Outline) {
	delete(o.rows)
	delete(o.keep)
	ui.text_free(&o.query)
}

@(private)
same_fold :: proc(a, b: u8) -> bool {
	low :: proc(x: u8) -> u8 {
		return x + 32 if x >= 'A' && x <= 'Z' else x
	}
	return low(a) == low(b)
}

find_fold :: proc(s, sub: string) -> bool {
	if len(sub) == 0 {
		return true
	}
	outer: for i in 0 ..= len(s) - len(sub) {
		for k in 0 ..< len(sub) {
			if !same_fold(s[i + k], sub[k]) {
				continue outer
			}
		}
		return true
	}
	return false
}

outline_rows :: proc(v: ^State, query: string) {
	o := &v.outline
	t := &v.tree
	q := query[:min(len(query), len(o.asked))]
	if o.built && o.version == t.version && o.folds == t.fold_version && string(o.asked[:o.asked_n]) == q {
		return
	}
	o.built = true
	o.builds += 1
	o.version = t.version
	o.folds = t.fold_version
	o.asked_n = copy(o.asked[:], q)
	o.hits = 0
	clear(&o.rows)
	if o.rows.allocator.procedure == nil {
		o.rows.allocator = v.allocator
		o.keep.allocator = v.allocator
	}
	resize(&o.keep, len(t.items))
	if len(q) == 0 {
		for &it, i in t.items {
			o.keep[i] = it.parent < 0 || o.keep[it.parent] && is_open(t, it.parent)
			if o.keep[i] {
				append(&o.rows, i32(i))
			}
		}
		return
	}
	#reverse for &it, i in t.items {
		hit := find_fold(it.title, q) || find_fold(core.KINDS[it.kind].word, q)
		if hit {
			o.hits += 1
		}
		o.keep[i] = hit
		if hit {
			continue
		}
		for k := it.first; k >= 0; k = t.items[k].next {
			if o.keep[k] {
				o.keep[i] = true
				break
			}
		}
	}
	for keep, i in o.keep {
		if keep {
			append(&o.rows, i32(i))
		}
	}
}

@(private)
can_hide :: proc(k: core.Kind) -> bool {
	#partial switch core.KINDS[k].category {
	case .Solid, .Sketch, .Boolean, .Modifier, .Pattern:
		return true
	}
	#partial switch k {
	case .Part, .Board, .Comp, .Group, .Use:
		return true
	}
	return false
}

is_within :: proc(t: ^Tree, at, top: i32) -> bool {
	return at >= top && at < top + t.items[top].size
}

drop_place :: proc(t: ^Tree, drag, target: i32, zone: Drop_Zone) -> (parent, before: core.Node_Id, ok: bool) {
	if drag < 0 || target < 0 || zone == .None || is_within(t, target, drag) {
		return
	}
	it := &t.items[target]
	if zone == .Into {
		if !core.KINDS[it.kind].children {
			return
		}
		return it.node, core.NONE_NODE, !(t.items[drag].parent == target && t.items[drag].next < 0)
	}
	parent = t.items[it.parent].node if it.parent >= 0 else core.ROOT
	if zone == .Before {
		before = it.node
		return parent, before, t.items[drag].next != target
	}
	next := it.next
	if next == drag {
		return
	}
	before = t.items[next].node if next >= 0 else core.NONE_NODE
	return parent, before, true
}

move_action :: proc(v: ^State, act: ^Action, node, parent, before: core.Node_Id) {
	act.tool = "move_node"
	v.arg_list[0] = {"target", node_ref(v, 0, node)}
	v.arg_list[1] = {"parent", node_ref(v, 1, parent)}
	n := 2
	if before != core.NONE_NODE {
		v.arg_list[2] = {"before", node_ref(v, 2, before)}
		n = 3
	}
	act.args = v.arg_list[:n]
}

@(private)
flag_action :: proc(v: ^State, act: ^Action, tool: string, node: core.Node_Id, name: string, on: bool) {
	act.tool = tool
	v.arg_list[0] = {"target", node_ref(v, 0, node)}
	v.arg_list[1] = {name, on}
	act.args = v.arg_list[:2]
}

@(private)
outline_view :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action, changed: bool, rect: core.Vec4) {
	narrow := is_narrow(rect)
	picked := item_of(&v.tree, s.selection[len(s.selection) - 1]) if len(s.selection) > 0 else -1
	if narrow {
		if ui.column(c, {w = ui.FILL, h = ui.FILL}, "outline") {
			tree_panel(c, v, s, act, changed)
			if picked >= 0 {
				ui.separator(c)
				if ui.column(c, {w = ui.FILL, h = ui.px(max(260, (rect.w - 60) * 0.46)), flags = {.Clip}}, "inspect") {
					inspector(c, v, s, env, act, picked, true)
				}
			}
		}
		return
	}
	if ui.row(c, {w = ui.FILL, h = ui.FILL}, "outline") {
		tree_panel(c, v, s, act, changed)
		if ui.column(c, {w = ui.px(1), h = ui.FILL, bg = c.theme.line}, "edge") {}
		if ui.column(c, {w = ui.px(clamp(rect.z * 0.32, 320, 440)), h = ui.FILL, flags = {.Clip}}, "inspect") {
			if picked >= 0 {
				inspector(c, v, s, env, act, picked, false)
			} else if ui.column(c, {w = ui.FILL, pad = ui.all(20), gap = 12}, "none") {
				ui.heading(c, 1, "Inspector")
				ui.paragraph(c, "Select an item to see its fields, mass and size.", .Muted, w = ui.FILL)
			}
		}
	}
}

@(private)
tree_panel :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, changed: bool) {
	o := &v.outline
	t := &v.tree
	if ui.column(c, {w = ui.FILL, h = ui.FILL, flags = {.Clip}}, "tree") {
		if ui.row(c, {w = ui.FILL, pad = {12 + v.inset.x, 10, 12, 10}, gap = 8, align = .Center}, "find") {
			ui.text_field(c, "query", &o.query, "Search", ui.FILL, .Search)
			if o.asked_n > 0 {
				ui.label(c, ui.format_number(c, f64(o.hits), 0), .Small, c.theme.muted, tabular = true)
			}
			if ui.icon_button(c, "expand", .Plus, tip = "Expand all") {
				fold_all(t, true)
			}
			if ui.icon_button(c, "collapse", .Minus, tip = "Collapse all") {
				fold_all(t, false)
			}
		}
		if changed && len(s.selection) > 0 {
			if at := item_of(t, s.selection[len(s.selection) - 1]); at >= 0 {
				reveal(t, at)
			}
		}
		outline_rows(v, ui.text_string(&o.query))
		if len(o.rows) == 0 {
			if ui.column(c, {w = ui.FILL, pad = ui.all(24)}, "nothing") {
				ui.label(c, "Nothing matches", .Muted)
			}
			return
		}
		o.target = -1
		o.zone = .None
		l := ui.list_begin(c, "rows", len(o.rows), 0, {w = ui.FILL, h = ui.FILL, pad = {8 + v.inset.x, 0, 8, 80 + v.inset.w}})
		if changed {
			o.follow = 4
		}
		if o.follow > 0 && len(s.selection) > 0 {
			o.follow -= 1
			c.moving = true
			at := item_of(t, s.selection[len(s.selection) - 1])
			for row, i in o.rows {
				if row == at {
					ui.list_reveal(c, &l, i)
				}
			}
		}
		for i in ui.list_next(c, &l) {
			if i < len(o.rows) {
				outline_row(c, v, s, act, o.rows[i])
			}
		}
		ui.list_end(c, &l)
		if o.dragging != core.NONE_NODE {
			finish_drag(c, v, act)
		}
	}
}

@(private)
outline_row :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, at: i32) {
	o := &v.outline
	t := &v.tree
	it := &t.items[at]
	hidden, locked := it.hidden, it.locked
	open := is_open(t, at) || o.asked_n > 0
	row := ui.Tree_Item {
		name     = it.title,
		detail   = it.detail,
		icon     = kind_icon(it.kind),
		depth    = int(it.depth),
		branch   = it.kids > 0,
		selected = is_picked(s, it.node),
		tint     = kind_color(c, it.kind),
		locked   = &locked,
		hidden   = &hidden if can_hide(it.kind) else nil,
	}
	if it.dim {
		row.tint = ui.with_alpha(c.theme.muted, 0.4)
	}
	g := ui.tree_row(c, int(it.key & 0x7fffffffffffffff), row, &open)
	r := ui.last_rect(c)
	if g.toggled && o.asked_n == 0 {
		set_open(t, at, open)
		c.moving = true
	} else if g.changed {
		if hidden != it.hidden {
			flag_action(v, act, "set_visibility", it.node, "visible", !hidden)
		} else {
			flag_action(v, act, "set_locked", it.node, "locked", locked)
		}
	} else if g.clicked && o.dragging == core.NONE_NODE {
		pick(c, v, act, it.node)
	}
	if g.hovered {
		act.hover = it.node
	}
	if g.held && o.asked_n == 0 {
		o.press = it.node
		far := abs(c.mouse.y - c.press_pos.y) > 5
		if o.dragging == core.NONE_NODE && (c.long_pressed if c.input.is_touch else far) {
			o.dragging = it.node
			c.press_scroll = ui.NO_ID
		}
	}
	if o.dragging != core.NONE_NODE && c.mouse.y >= r.y && c.mouse.y < r.y + r.w {
		k := (c.mouse.y - r.y) / r.w
		box := core.KINDS[it.kind].children
		o.target = at
		o.zone = .Before if k < (0.28 if box else 0.5) else (.After if k > (0.72 if box else 0.5) && !(it.kids > 0 && open) else (.Into if box else .After))
	}
	if o.dragging != core.NONE_NODE && o.target == at && o.zone != .None {
		at_box := c.mouse - ui.local_mouse(c)
		x := r.x - at_box.x
		y := r.y - at_box.y
		if o.zone == .Into {
			ui.draw_outline(c, {x, y, r.z, r.w}, c.theme.accent)
		} else {
			inset := f32(it.depth) * 14 + 22
			ui.draw_rect(c, {x + inset, y - 1 if o.zone == .Before else y + r.w - 1, r.z - inset, 2}, c.theme.accent)
		}
	}
	if o.dragging == it.node {
		at_box := c.mouse - ui.local_mouse(c)
		ui.draw_rect(c, {r.x - at_box.x, r.y - at_box.y, r.z, r.w}, {1, 1, 1, 0.06})
	}
}

@(private)
finish_drag :: proc(c: ^ui.Ctx, v: ^State, act: ^Action) {
	o := &v.outline
	t := &v.tree
	drag := item_of(t, o.dragging)
	parent, before, ok := drop_place(t, drag, o.target, o.zone)
	c.cursor = .Grab if ok else .Forbidden
	c.moving = true
	if .Left not_in c.input.down {
		if ok {
			move_action(v, act, o.dragging, parent, before)
		}
		o.dragging = core.NONE_NODE
		return
	}
	if drag < 0 || .Escape in c.keys {
		o.dragging = core.NONE_NODE
		return
	}
	row := -1
	for q, i in o.rows {
		if q == o.target {
			row = i
			break
		}
	}
	it := &t.items[drag]
	if ui.row(c, {at = ui.at_window({}, c.mouse + {14, 10}), pad = ui.xy(10, 6), gap = 8, bg = c.theme.bg, line = c.theme.accent if ok else c.theme.line, border = 1, align = .Center, flags = {.Snap, .No_Enter, .No_Exit}}, "ghost") {
		ui.icon_label(c, kind_icon(it.kind), kind_color(c, it.kind), 14)
		ui.label(c, it.title, .Strong)
		if ok && o.target >= 0 {
			ui.label(c, "into" if o.zone == .Into else ("above" if o.zone == .Before else "below"), .Muted)
			ui.label(c, t.items[o.target].title, .Body)
		}
	}
}

@(private)
is_literal :: proc(d: ^core.Document, e: core.Expr_Id) -> bool {
	if !expr_ok(d, e) {
		return true
	}
	#partial switch d.exprs[e].op {
	case .Num, .Str, .Bool:
		return true
	}
	return false
}

@(private)
fact :: proc(c: ^ui.Ctx, key: int, name, value: string, dim := false) {
	if ui.scope(c, key) {
		if ui.row(c, {w = ui.FILL, h = ui.px(24), align = .Center, gap = 10}) {
			ui.label(c, name, .Muted, w = ui.px(92))
			ui.label(c, value, .Body, c.theme.muted if dim else c.theme.text, ui.FILL, tabular = true)
		}
	}
}

@(private)
size_text :: proc(c: ^ui.Ctx, p: [3]f64, unit: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for x, i in p {
		if i > 0 {
			strings.write_string(&b, "  ")
		}
		strings.write_string(&b, ui.format_number(c, x, 2))
	}
	strings.write_string(&b, unit)
	return strings.to_string(b)
}

@(private)
inspector :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action, at: i32, narrow: bool) {
	o := &v.outline
	t := &v.tree
	d := &s.doc
	it := &t.items[at]
	shown := shot_want(v, s, at, true)
	slot := slot_of(v, at, true)
	if ui.scroll(c, "body", {w = ui.FILL, h = ui.FILL}) {
		if ui.column(c, {w = ui.FILL, pad = {16, 14, 16 + v.inset.z, 80 + v.inset.w}, gap = 12}, "page") {
			if ui.row(c, {w = ui.FILL, gap = 10, align = .Center}, "title") {
				ui.icon_label(c, kind_icon(it.kind), kind_color(c, it.kind), 18)
				if ui.column(c, {w = ui.FILL, gap = 1}) {
					ui.label(c, core.KINDS[it.kind].word, .Label)
					ui.label(c, it.title, .Title, w = ui.FILL)
				}
				if ui.button(c, "Show in 3D", .Flat, .Cube) {
					act.focus_3d = it.node
				}
			}
			if shown.mesh != 0 && !narrow {
				if ui.stack(c, {w = ui.FILL, h = ui.px(220), line = c.theme.line, border = 1, flags = {.Clip}}, "look") {
					size := ui.box_size(c)
					if o.detail_of != it.key && slot != nil {
						o.detail_of = it.key
						k := core.Camera{yaw = THUMB_YAW, pitch = THUMB_PITCH, fov = 0.5}
						gfx.camera_fit(&k, core.aabb_transform(shown.bounds, shown.xform), max(size.x, 1) / max(size.y, 1))
						o.detail.to = k
						o.detail.ready = false
					}
					orbit_step(c, &o.detail)
					o.items[0] = {mesh = shown.mesh, xform = shown.xform, opacity = 1}
					view := ui.viewport(c, "view", {id = VIEW_DETAIL, camera = o.detail.camera, items = o.items[:], exposure = 1.7})
					if view.gesture {
						orbit_drag(&o.detail, &view, view.zoom, true)
						c.moving = true
					}
				}
			}
			index := 1
			if d.nodes[it.node].first_prop != core.NONE_PROP {
				ui.heading(c, index, "Fields", "h1")
				index += 1
				if ui.column(c, {w = ui.FILL}, "fields") {
					n := 0
					for p := d.nodes[it.node].first_prop; p != core.NONE_PROP && int(p) < len(d.props) && n < 40; p = d.props[p].next {
						field_row(c, v, d, n, p)
						n += 1
					}
				}
			}
			if it.kind != .Comp && it.kind != .Board && slot != nil && !slot.empty {
				ui.heading(c, index, "Body", "h2")
				index += 1
				if ui.column(c, {w = ui.FILL}, "facts") {
					e := slot.bounds.max - slot.bounds.min
					fact(c, 0, "Size", size_text(c, {f64(e.x), f64(e.y), f64(e.z)}, " mm"))
					if slot.volume > 0 {
						fact(c, 1, "Volume", ui.format_number(c, slot.volume / 1000, 2, " cm3"))
						fact(c, 2, "Mass", ui.format_number(c, slot.mass, 2, " g"))
						fact(c, 3, "Surface", ui.format_number(c, slot.area / 100, 1, " cm2"))
						fact(c, 4, "Centre", size_text(c, slot.center, " mm"))
					}
					if it.copies > 1 {
						fact(c, 5, "Copies", ui.format_number(c, f64(it.copies), 0))
					}
				}
			}
			if it.kind == .Comp && it.board >= 0 && it.comp >= 0 && s.scene != nil {
				comp_facts(c, s, it, act, index)
				index += 1
			}
			ui.heading(c, index, "Order", "h3")
			if ui.row(c, {w = ui.FILL, gap = 8}, "order") {
				back := sibling_before(t, at)
				if ui.button(c, "Move up", disabled = back < 0) {
					parent, before, ok := drop_place(t, at, back, .Before)
					if ok {
						move_action(v, act, it.node, parent, before)
					}
				}
				if ui.button(c, "Move down", disabled = it.next < 0) {
					parent, before, ok := drop_place(t, at, it.next, .After)
					if ok {
						move_action(v, act, it.node, parent, before)
					}
				}
				if ui.button(c, "Parent", .Ghost, disabled = it.parent < 0) {
					pick(c, v, act, t.items[it.parent].node)
				}
			}
		}
	}
}

@(private)
sibling_before :: proc(t: ^Tree, at: i32) -> i32 {
	last := i32(-1)
	for q := t.items[t.items[at].parent].first if t.items[at].parent >= 0 else 0; q >= 0 && q != at; q = t.items[q].next {
		last = q
	}
	return last
}

@(private)
field_row :: proc(c: ^ui.Ctx, v: ^State, d: ^core.Document, i: int, p: core.Prop_Id) {
	e := d.props[p].expr
	b := strings.builder_make(context.temp_allocator)
	short_expr(&b, d, e, 60)
	if ui.scope(c, i) {
		if ui.row(c, {w = ui.FILL, h = ui.px(24), align = .Center, gap = 10}) {
			ui.label(c, core.KEY_WORDS[d.props[p].key], .Muted, w = ui.px(92))
			ui.label(c, strings.to_string(b), .Mono, w = ui.FILL)
			if !is_literal(d, e) && d.exprs[e].op != .Vec {
				if x, ok := lang.eval_number(d, e); ok {
					ui.label(c, ui.format_number(c, x, 3), .Body, c.theme.text, tabular = true)
				}
			}
		}
	}
}

@(private)
comp_facts :: proc(c: ^ui.Ctx, s: ^core.Session, it: ^Item, act: ^Action, index: int) {
	b := &s.scene.boards[it.board]
	q := &b.comps[it.comp]
	ui.heading(c, index, "Pins", "h4")
	if ui.column(c, {w = ui.FILL}, "pins") {
		pads := comp_pads(b, q)
		for &pad, k in pads[:min(len(pads), 64)] {
			linked := pad.net >= 0 && pad.net < len(b.nets)
			fact(c, k, pad.name, b.nets[pad.net].name if linked else "not connected", !linked)
		}
	}
}
