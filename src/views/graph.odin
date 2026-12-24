package views

import "core:math"
import "core:math/linalg"
import "z:core"
import "z:ui"

MIN_ZOOM :: f32(0.03)
MAX_ZOOM :: f32(3)
MAX_THUMBS :: 360
THUMB_LIGHT :: f32(1.9)

Graph :: struct {
	using plan:   Plan,
	version:      u32,
	folds:        u32,
	old:          map[u64]core.Vec2,
	keys:         [dynamic]u64,
	morph:        ui.Spring(f32),
	at:           ui.Spring(core.Vec2),
	zoom:         ui.Spring(f32),
	size:         core.Vec2,
	placed:       bool,
	items:        [dynamic]core.Draw_Item,
	lit:          [dynamic]bool,
	hover:        i32,
	hover_net:    i32,
	hover_board:  i32,
	layouts:      int,
	drawn:        int,
}

@(private)
graph_init :: proc(g: ^Graph) {
	plan_init(&g.plan)
	g.old = make(map[u64]core.Vec2)
	g.items.allocator = context.allocator
	g.keys.allocator = context.allocator
	g.lit.allocator = context.allocator
	g.hover = -1
	g.hover_net = -1
	g.zoom.x = 0
	g.zoom.to = 0
	g.morph.x = 1
	g.morph.to = 1
}

@(private)
graph_free :: proc(g: ^Graph) {
	plan_free(&g.plan)
	delete(g.old)
	delete(g.keys)
	delete(g.items)
	delete(g.lit)
}

graph_layout :: proc(v: ^State, s: ^core.Session) -> bool {
	g := &v.graph
	t := &v.tree
	if g.layouts > 0 && g.version == t.version && g.folds == t.fold_version {
		return false
	}
	clear(&g.old)
	k := g.morph.x
	for &card in g.cards {
		if int(card.item) < len(g.keys) {
			g.old[g.keys[card.item]] = card.from + (core.Vec2{card.rect.x, card.rect.y} - card.from) * k
		}
	}
	for q in t.carried {
		if at, ok := g.old[q.from]; ok {
			g.old[q.to] = at
		}
	}
	had := len(g.old) > 0
	g.version = t.version
	g.folds = t.fold_version
	g.layouts += 1
	plan_build(&g.plan, t, s.scene)
	resize(&g.keys, len(t.items))
	for &it, i in t.items {
		g.keys[i] = it.key
	}
	moved := false
	for &card in g.cards {
		to := core.Vec2{card.rect.x, card.rect.y}
		card.from = to
		if !had {
			continue
		}
		if at, ok := g.old[t.items[card.item].key]; ok {
			card.from = at
			moved |= at != to
			continue
		}
		card.born = true
		moved = true
		for q := t.items[card.item].parent; q >= 0; q = t.items[q].parent {
			if at, ok := g.old[t.items[q].key]; ok {
				card.from = at
				break
			}
		}
	}
	if moved {
		g.morph = {
			x  = 0,
			to = 1,
		}
	}
	g.hover = -1
	return true
}

card_rect :: #force_inline proc(g: ^Graph, i: i32) -> core.Vec4 {
	card := &g.cards[i]
	k := g.morph.x
	return {card.from.x + (card.rect.x - card.from.x) * k, card.from.y + (card.rect.y - card.from.y) * k, card.rect.z, card.rect.w}
}

graph_scale :: #force_inline proc(g: ^Graph) -> f32 {
	return math.exp(g.zoom.x)
}

to_screen :: #force_inline proc(g: ^Graph, p: core.Vec2) -> core.Vec2 {
	return (p - g.at.x) * graph_scale(g) + g.size * 0.5
}

to_world :: #force_inline proc(g: ^Graph, p: core.Vec2) -> core.Vec2 {
	return (p - g.size * 0.5) / graph_scale(g) + g.at.x
}

@(private)
rect_screen :: #force_inline proc(g: ^Graph, r: core.Vec4) -> core.Vec4 {
	z := graph_scale(g)
	a := to_screen(g, {r.x, r.y})
	return {a.x, a.y, r.z * z, r.w * z}
}

@(private)
fold_box :: proc(r: core.Vec4, touch: bool) -> core.Vec4 {
	h := f32(22) if touch else 11
	return {r.x - h, r.y + r.w * 0.5 - h, h * 2, h * 2}
}

graph_hit :: proc(v: ^State, point: core.Vec2, touch := false) -> (card: i32, fold: bool) {
	g := &v.graph
	card = -1
	for i in 0 ..< i32(len(g.cards)) {
		r := rect_screen(g, card_rect(g, i))
		if !ui.rect_has({r.x - 24, r.y, r.z + 24, r.w}, point) {
			continue
		}
		it := &v.tree.items[g.cards[i].item]
		if graph_scale(g) > 0.2 && it.kids > 0 && ui.rect_has(fold_box(r, touch), point) {
			return i, true
		}
		if ui.rect_has(r, point) {
			card = i
		}
	}
	return
}

graph_frame :: proc(g: ^Graph, area: core.Vec4, least: f32 = 0, most: f32 = 1.1) {
	if g.size.x <= 0 || g.size.y <= 0 || area.z <= 0 || area.w <= 0 {
		return
	}
	z := clamp(min((g.size.x - 72) / area.z, (g.size.y - 120) / area.w), max(least, MIN_ZOOM), most)
	g.zoom.to = math.ln(z)
	g.at.to = {area.x + area.z * 0.5, area.y + area.w * 0.5}
}

@(private)
graph_home :: proc(v: ^State) {
	g := &v.graph
	if len(g.cards) == 0 {
		return
	}
	graph_frame(g, g.bounds)
	if math.exp(g.zoom.to) >= 0.34 {
		return
	}
	best := i32(-1)
	for &card, i in g.cards {
		kind := v.tree.items[card.item].kind
		if card.shape == .Output && (best < 0 || kind == .Board && v.tree.items[g.cards[best].item].kind != .Board) {
			best = i32(i)
		}
	}
	if best < 0 {
		return
	}
	r := g.cards[best].rect
	z := f32(0.86) if g.size.x < 720 else 0.8
	g.zoom.to = math.ln(z)
	g.at.to = {r.x + r.z - g.size.x * (0.42 if g.size.x < 720 else 0.32) / z, r.y + r.w * 0.5}
}

@(private)
graph_center :: proc(v: ^State, card: i32) {
	g := &v.graph
	r := g.cards[card].rect
	z := math.exp(g.zoom.to)
	if z < 0.5 {
		z = 0.7
		g.zoom.to = math.ln(z)
	}
	room := g.size / z * 0.5 - {60, 90} / z
	mid := core.Vec2{r.x + r.z * 0.5, r.y + r.w * 0.5}
	if abs(mid.x - g.at.to.x) > room.x || abs(mid.y - g.at.to.y) > room.y {
		g.at.to = mid
	}
}

graph_view :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, env: Env, act: ^Action, changed, fresh: bool) {
	g := &v.graph
	t := &v.tree
	if changed && len(s.selection) > 0 {
		if at := item_of(t, s.selection[len(s.selection) - 1]); at >= 0 {
			for is_quiet(t, at) && t.items[at].parent >= 0 {
				at = t.items[at].parent
			}
			reveal(t, at)
		}
	}
	relaid := graph_layout(v, s)
	if ui.stack(c, {w = ui.FILL, h = ui.FILL, flags = {.Clip, .Snap, .Snap_Children}}, "graph") {
		g.size = ui.box_size(c)
		if g.size.x < 2 || g.size.y < 2 {
			c.moving = true
			ui.spacer(c)
			return
		}
		if !g.placed {
			g.placed = true
			graph_home(v)
			g.at.x = g.at.to
			g.zoom.x = g.zoom.to
		} else if relaid && t.fresh {
			graph_home(v)
		}
		if changed && len(s.selection) > 0 {
			at := item_of(t, s.selection[len(s.selection) - 1])
			if at >= 0 && g.card_of[at] >= 0 {
				graph_center(v, g.card_of[at])
			}
		}
		graph_step(c, g)
		gather_thumbs(v, s, env)
		view := ui.viewport(c, "canvas", {id = VIEW_GRAPH, camera = thumb_camera(g.size.y), items = g.items[:], exposure = THUMB_LIGHT}, {w = ui.FILL, h = ui.FILL, flags = {.Snap}})
		graph_input(c, v, s, act, &view)
		graph_draw(c, v, s, act)
		graph_tools(c, v)
	}
}

@(private)
graph_step :: proc(c: ^ui.Ctx, g: ^Graph) {
	if c.reduced_motion {
		g.at.x = g.at.to
		g.zoom.x = g.zoom.to
		g.morph.x = g.morph.to
		return
	}
	moving := ui.spring_step(&g.at, c.dt, 22)
	moving |= ui.spring_step(&g.zoom, c.dt, 22)
	moving |= ui.spring_step(&g.morph, c.dt, 20)
	c.moving |= moving
}

@(private)
graph_input :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action, view: ^ui.View) {
	g := &v.graph
	if view.gesture {
		slide := view.orbit + view.pan
		if slide != {} {
			g.at.x -= slide / graph_scale(g)
			g.at.to = g.at.x
			g.at.v = {}
		}
		if view.zoom != 1 {
			before := to_world(g, view.mouse)
			g.zoom.x = clamp(g.zoom.x + math.ln(view.zoom), math.ln(MIN_ZOOM), math.ln(MAX_ZOOM))
			g.zoom.to = g.zoom.x
			g.zoom.v = 0
			g.at.x += before - to_world(g, view.mouse)
			g.at.to = g.at.x
			g.at.v = {}
		}
		c.moving = true
	}
	g.hover = -1
	g.hover_net = -1
	fold := false
	if view.hovered || view.clicked || view.double_clicked {
		g.hover, fold = graph_hit(v, view.mouse, c.input.is_touch)
		if g.hover >= 0 {
			card := &g.cards[g.hover]
			it := &v.tree.items[card.item]
			act.hover = it.node
			c.cursor = .Hand
			if it.kind == .Comp && !fold {
				hover_port(g, view.mouse)
			}
		} else if graph_scale(g) > 0.3 {
			hover_wire(g, view.mouse)
		}
	}
	if g.hover_net >= 0 {
		act.highlight_net = int(g.hover_net)
		c.cursor = .Hand
	}
	if view.double_clicked {
		if g.hover >= 0 && !fold {
			act.focus_3d = v.tree.items[g.cards[g.hover].item].node
		} else if g.hover < 0 {
			graph_frame(g, g.bounds)
		}
	} else if view.clicked {
		if fold {
			at := g.cards[g.hover].item
			set_open(&v.tree, at, !is_open(&v.tree, at))
			c.moving = true
		} else if g.hover_net >= 0 && s.scene != nil && int(g.hover_board) < len(s.scene.boards) && int(g.hover_net) < len(s.scene.boards[g.hover_board].nets) {
			pick(c, v, act, s.scene.boards[g.hover_board].nets[g.hover_net].node)
		} else if g.hover >= 0 {
			pick(c, v, act, v.tree.items[g.cards[g.hover].item].node)
		} else if len(s.selection) > 0 {
			pick(c, v, act, core.NONE_NODE)
		}
	}
}

@(private)
hover_port :: proc(g: ^Graph, mouse: core.Vec2) {
	card := &g.cards[g.hover]
	z := graph_scale(g)
	if z < 0.45 {
		return
	}
	r := rect_screen(g, card_rect(g, g.hover))
	near := 9 * max(z, 0.7)
	for k in card.first_port ..< card.first_port + card.ports {
		q := &g.ports[k]
		p := core.Vec2{r.x, r.y} + q.at * z
		if q.net >= 0 && abs(p.x - mouse.x) < near * 1.8 && abs(p.y - mouse.y) < near * 0.8 {
			g.hover_net = q.net
			for w in g.wires {
				if w.a == k || w.b == k {
					g.hover_board = w.board
					return
				}
			}
			g.hover_net = -1
			return
		}
	}
}

@(private)
port_now :: #force_inline proc(g: ^Graph, port: i32) -> core.Vec2 {
	q := &g.ports[port]
	r := card_rect(g, q.card)
	return {r.x + q.at.x, r.y + q.at.y}
}

Route :: struct {
	at:   [6]core.Vec2,
	n:    int,
	seen: bool,
}

wire_route :: proc(g: ^Graph, w: ^Wire) -> (r: Route) {
	z := graph_scale(g)
	a, b := port_now(g, w.a), port_now(g, w.b)
	pa, pb := &g.ports[w.a], &g.ports[w.b]
	lane := f32(w.net % 6)
	reach := 6 + lane * 3
	sa := f32(-1) if pa.left else 1
	sb := f32(-1) if pb.left else 1
	ax := a.x + sa * reach
	bx := b.x + sb * reach
	r.at[0] = a
	r.n = 4
	gap := (b.x - a.x) * sa
	if sa != sb && gap > 0 && gap < 90 || sa == sb && abs(a.x - b.x) < 30 {
		if sa == sb {
			ax = max(ax, bx) if sa > 0 else min(ax, bx)
		} else if gap < reach * 2 {
			ax = (a.x + b.x) * 0.5
		}
		r.at[1] = {ax, a.y}
		r.at[2] = {ax, b.y}
		r.at[3] = b
	} else {
		ra, rb := card_rect(g, pa.card), card_rect(g, pb.card)
		upper := ra if ra.y <= rb.y else rb
		gy := upper.y - 4 - lane * 2.6
		if max(ra.y, rb.y) >= upper.y + upper.w {
			gy = upper.y + upper.w + 4 + lane * 2.6
		}
		r.n = 6
		r.at[1] = {ax, a.y}
		r.at[2] = {ax, gy}
		r.at[3] = {bx, gy}
		r.at[4] = {bx, b.y}
		r.at[5] = b
	}
	lo, hi := core.Vec2(math.F32_MAX), core.Vec2(-math.F32_MAX)
	for &p in r.at[:r.n] {
		p = to_screen(g, p)
		lo = {min(lo.x, p.x), min(lo.y, p.y)}
		hi = {max(hi.x, p.x), max(hi.y, p.y)}
	}
	r.seen = hi.x >= 0 && hi.y >= 0 && lo.x <= g.size.x && lo.y <= g.size.y && z > 0
	return
}

@(private)
draw_route :: proc(c: ^ui.Ctx, r: ^Route, round: f32, tone: core.Color, hot: bool) {
	width := f32(1.6) if hot else 1
	glow := ui.with_alpha(tone, 0.35) if hot else core.Color{}
	spread := f32(8) if hot else 0
	from := r.at[0]
	for i in 1 ..< r.n {
		to := r.at[i]
		if i + 1 < r.n && round > 1 {
			back := to - r.at[i - 1]
			ahead := r.at[i + 1] - to
			la, lb := abs(back.x) + abs(back.y), abs(ahead.x) + abs(ahead.y)
			k := min(round, la * 0.5, lb * 0.5)
			if k > 0.5 {
				start := to - back * (k / la)
				stop := to + ahead * (k / lb)
				ui.draw_curve(c, from, from, start, start, tone, tone, width, glow, spread)
				ui.draw_curve(c, start, start + (to - start) * 0.56, stop + (to - stop) * 0.56, stop, tone, tone, width, glow, spread)
				from = stop
				continue
			}
		}
		if from != to {
			ui.draw_curve(c, from, from, to, to, tone, tone, width, glow, spread)
		}
		from = to
	}
}

@(private)
hover_wire :: proc(g: ^Graph, mouse: core.Vec2) {
	best := f32(7)
	for &w in g.wires {
		r := wire_route(g, &w)
		if !r.seen {
			continue
		}
		for i in 1 ..< r.n {
			if d := segment_gap(mouse, r.at[i - 1], r.at[i]); d < best {
				best = d
				g.hover_net = w.net
				g.hover_board = w.board
			}
		}
	}
}

segment_gap :: proc(p, a, b: core.Vec2) -> f32 {
	d := b - a
	n := d.x * d.x + d.y * d.y
	k := clamp(((p.x - a.x) * d.x + (p.y - a.y) * d.y) / n, 0, 1) if n > 1e-12 else 0
	q := p - a - d * k
	return math.sqrt(q.x * q.x + q.y * q.y)
}

@(private)
thumb_box :: proc(r: core.Vec4, card: ^Card, z: f32) -> core.Vec4 {
	side := f32(30) if card.ports > 0 else 8
	return {r.x + side * z, r.y + (HEAD_H + 4) * z, r.z - 2 * side * z, r.w - (HEAD_H + FOOT_H + 8) * z}
}

@(private)
gather_thumbs :: proc(v: ^State, s: ^core.Session, env: Env) {
	g := &v.graph
	clear(&g.items)
	z := graph_scale(g)
	if z * CARD_W < 26 {
		return
	}
	half := g.size * 0.5
	for &card, i in g.cards {
		if card.shape == .Chip {
			continue
		}
		r := rect_screen(g, card_rect(g, i32(i)))
		if r.x > g.size.x + 40 || r.y > g.size.y + 40 || r.x + r.z < -40 || r.y + r.w < -40 {
			continue
		}
		if len(g.items) >= MAX_THUMBS {
			break
		}
		shown := shot_want(v, s, card.item, card.shape == .Output && z > 0.9)
		if shown.mesh == 0 {
			continue
		}
		box := thumb_box(r, &card, z)
		mid := core.Vec2{box.x + box.z * 0.5, box.y + box.w * 0.5}
		it := &v.tree.items[card.item]
		if it.kind == .Board && it.board >= 0 {
			shown.bounds = board_box(&s.scene.boards[it.board], shown.bounds)
		}
		item := thumb_item(&shown, mid - half, {box.z, box.w} * 0.94)
		if it.dim {
			item.opacity = 0.35
		}
		if card.born && g.morph.x < 1 {
			item.opacity *= clamp(g.morph.x, 0.01, 1)
		}
		append(&g.items, item)
		if it.kind == .Board && it.board >= 0 && z > 0.4 {
			board_comps(v, s, env, int(it.board), item)
		}
	}
}

@(private)
board_box :: proc(b: ^core.Board_Out, box: core.Aabb) -> core.Aabb {
	out := box
	for &q in b.comps {
		if box_volume(q.bounds) > 0 {
			out = core.aabb_union(out, q.bounds)
		}
	}
	return out
}

@(private)
board_comps :: proc(v: ^State, s: ^core.Session, env: Env, board: int, base: core.Draw_Item) {
	b := &s.scene.boards[board]
	if len(b.comps) > 80 {
		return
	}
	back := linalg.inverse(b.xform)
	for &p, i in s.scene.parts {
		if p.kind != .Component || p.board != board || p.hidden || len(v.graph.items) >= MAX_THUMBS {
			continue
		}
		if mesh := part_mesh(v, s, env, i); mesh != 0 {
			append(&v.graph.items, core.Draw_Item{mesh = mesh, xform = base.xform * back * p.xform, opacity = base.opacity})
		}
	}
}

kind_icon :: proc(k: core.Kind) -> ui.Icon {
	#partial switch k {
	case .Board:
		return .Board
	case .Comp:
		return .Chip
	case .Joint:
		return .Joint
	case .Subtract, .Intersect, .Shell:
		return .Section
	case .Part:
		return .Cube
	case .Param, .Let:
		return .Settings
	case .Check:
		return .Check
	case .Net, .Trace, .Source, .Probe:
		return .Graph
	case .Via, .Hole:
		return .Target
	case .Group, .Def, .Union, .If, .Zone:
		return .Folder
	case .For, .Grid, .Polar, .Mirror, .Use, .Children:
		return .Copy
	}
	return .Cube
}

@(private)
graph_draw :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, act: ^Action) {
	g := &v.graph
	t := &v.tree
	z := graph_scale(g)
	resize(&g.lit, len(t.items))
	for &x in g.lit {
		x = false
	}
	picked_net, picked_board := i32(-1), i32(-1)
	for id in s.selection {
		at := item_of(t, id)
		if at < 0 {
			continue
		}
		if t.items[at].kind == .Net {
			picked_net, picked_board = t.items[at].comp, t.items[at].board
		}
		for q := at; q >= 0; q = t.items[q].parent {
			g.lit[q] = true
		}
	}
	hair := core.Color{0.42, 0.42, 0.41, 0.55}
	for &f, i in g.frames {
		r := rect_screen(g, f.rect)
		if r.x > g.size.x || r.y > g.size.y || r.x + r.z < 0 || r.y + r.w < 0 {
			continue
		}
		fade := g.morph.x
		ui.draw_outline(c, r, ui.with_alpha(c.theme.line, 0.5 * fade), 1)
		if f.owner >= 0 {
			a := core.Vec2{r.x + r.z, r.y + r.w * 0.5}
			b := rect_screen(g, card_rect(g, f.owner))
			draw_flow(c, g, a, {b.x, b.y + b.w * 0.5}, hair, g.lit[g.cards[f.owner].item] && frame_lit(g, i32(i)))
		}
	}
	for pass in 0 ..< 2 {
		for &card, i in g.cards {
			it := &t.items[card.item]
			if it.parent < 0 || card.frame >= 0 || g.lit[card.item] != (pass == 1) {
				continue
			}
			up := g.card_of[it.parent]
			if up < 0 {
				continue
			}
			a := rect_screen(g, card_rect(g, i32(i)))
			b := rect_screen(g, card_rect(g, up))
			draw_flow(c, g, {a.x + a.z, a.y + a.w * 0.5}, {b.x, b.y + b.w * 0.5}, hair, pass == 1)
		}
	}
	for q in g.joints {
		a := rect_screen(g, card_rect(g, q.from))
		b := rect_screen(g, card_rect(g, q.joint))
		on := is_picked(s, t.items[g.cards[q.joint].item].node)
		draw_flow(c, g, {a.x + a.z, a.y + a.w * (0.62 if q.child else 0.38)}, {b.x, b.y + b.w * (0.7 if q.child else 0.3)}, {0.62, 0.52, 0.42, 0.55}, on)
	}
	if z > 0.16 {
		for pass in 0 ..< 2 {
			for &w in g.wires {
				hot := w.net == g.hover_net && w.board == g.hover_board || w.net == picked_net && w.board == picked_board
				if hot != (pass == 1) {
					continue
				}
				r := wire_route(g, &w)
				if !r.seen {
					continue
				}
				draw_route(c, &r, 9 * z if z > 0.4 else 0, c.theme.accent if hot else core.Color{0.62, 0.76, 0.90, 0.34}, hot)
			}
		}
	}
	g.drawn = 0
	for i in 0 ..< len(g.cards) {
		r := rect_screen(g, card_rect(g, i32(i)))
		if r.x > g.size.x + 20 || r.y > g.size.y + 20 || r.x + r.z < -20 || r.y + r.w < -20 {
			continue
		}
		g.drawn += 1
		draw_card(c, v, s, i32(i), r, z)
	}
}

@(private)
frame_lit :: proc(g: ^Graph, at: i32) -> bool {
	for &card in g.cards {
		if card.frame == at && g.lit[card.item] {
			return true
		}
	}
	return false
}

@(private)
draw_flow :: proc(c: ^ui.Ctx, g: ^Graph, a, b: core.Vec2, col: core.Color, on: bool) {
	if max(a.x, b.x) < 0 || min(a.x, b.x) > g.size.x || max(a.y, b.y) < 0 || min(a.y, b.y) > g.size.y {
		return
	}
	bend := max(abs(b.x - a.x) * 0.5, 10 * graph_scale(g))
	if on {
		ui.draw_curve(c, a, a + {bend, 0}, b - {bend, 0}, b, c.theme.accent, c.theme.accent, 1.6, ui.with_alpha(c.theme.accent, 0.35), 9)
		return
	}
	ui.draw_curve(c, a, a + {bend, 0}, b - {bend, 0}, b, col, col, 1)
}

@(private)
sized :: #force_inline proc(c: ^ui.Ctx, kind: ui.Text_Kind, size: f32) -> ui.Text_Style {
	k := ui.text_style(c, kind)
	k.size = size
	return k
}

@(private)
draw_card :: proc(c: ^ui.Ctx, v: ^State, s: ^core.Session, i: i32, r: core.Vec4, z: f32) {
	g := &v.graph
	t := &v.tree
	card := &g.cards[i]
	it := &t.items[card.item]
	on := is_picked(s, it.node)
	on_path := g.lit[card.item]
	hot := g.hover == i
	fade := f32(1)
	if card.born && g.morph.x < 1 {
		fade = clamp(g.morph.x * 1.4 - 0.4, 0, 1)
	}
	ink := f32(0.4) if it.dim else 1
	ink *= fade
	line := ui.with_alpha(c.theme.line, (0.95 if card.shape == .Output else 0.62) * fade)
	if hot {
		line = ui.with_alpha(c.theme.text, 0.7 * fade)
	}
	if on_path {
		line = c.theme.accent
	}
	if card.shape == .Chip {
		ui.draw_rect(c, r, {0.024, 0.024, 0.024, fade})
	}
	if on {
		ui.draw_glow(c, r, {}, ui.with_alpha(c.theme.accent, 0.42), 16)
	}
	if r.z < 44 {
		if card.shape != .Chip {
			ui.draw_rect(c, r, {0.13, 0.13, 0.13, 0.55 * fade})
		}
		ui.draw_outline(c, r, line, 1)
		return
	}
	ui.draw_outline(c, r, line, 1.5 if on else 1)
	if card.shape == .Chip {
		lead := max(0, 10 * z + 2) if it.kids > 0 else 0
		draw_chip(c, it, r, lead, z, ink)
		if it.kids > 0 {
			draw_fold(c, v, card.item, r, line, z)
		}
		return
	}
	full := z >= 0.5
	head := core.Vec4{r.x, r.y, r.z, HEAD_H * z}
	if full {
		pad := 8 * z
		icon := 13 * z
		ui.draw_icon(c, kind_icon(it.kind), {r.x + pad, r.y + (head.w - icon) * 0.5, icon, icon}, ui.with_alpha(kind_color(c, it.kind), ink), max(1, 1.3 * z))
		label := sized(c, .Label, 11 * z)
		word := ui.keep_text(c, it.word, true)
		x := r.x + pad + icon + 6 * z
		tail := f32(0)
		if it.copies > 1 {
			tail = 28 * z
			ui.draw_text_in(c, count_text(c, "x", int(it.copies)), {r.x + r.z - pad - tail, r.y, tail, head.w}, label, ui.with_alpha(c.theme.muted, ink), 1)
		} else if it.hidden || it.locked {
			tail = 14 * z
			ui.draw_icon(c, .Eye_Off if it.hidden else .Lock, {r.x + r.z - pad - icon, r.y + (head.w - icon) * 0.5, icon, icon}, ui.with_alpha(c.theme.muted, ink), max(1, 1.2 * z))
		}
		ui.draw_text_in(c, word, {x, r.y, r.x + r.z - pad - tail - x, head.w}, label, ui.with_alpha(c.theme.muted, ink))
		foot := core.Vec4{r.x + pad, r.y + r.w - FOOT_H * z, r.z - 2 * pad, FOOT_H * z}
		name := it.title if it.title != core.KINDS[it.kind].word else ""
		body := sized(c, .Strong, 12.5 * z)
		small := sized(c, .Small, 11.5 * z)
		used := f32(0)
		if name != "" {
			used = min(ui.measure(c, name, body) + 8 * z, foot.z)
			ui.draw_text_in(c, name, foot, body, ui.with_alpha(c.theme.text, ink))
		}
		if foot.z - used > 26 * z {
			ui.draw_text_in(c, it.detail, {foot.x + used, foot.y, foot.z - used, foot.w}, small, ui.with_alpha(c.theme.muted, ink), 1 if name != "" else 0)
		}
	} else {
		size := clamp(12.5 * z * 1.35, 8.5, 11.5)
		label := sized(c, .Strong, size)
		ui.draw_text_in(c, it.title, {r.x + 5, r.y + r.w - size - 8, r.z - 10, size + 6}, label, ui.with_alpha(c.theme.text if card.shape == .Output || it.kind == .Comp else c.theme.muted, ink))
	}
	b, known := v.shots.bodies[it.key]
	waiting := !known || b.state != .Missing && slot_of(v, card.item, false) == nil && slot_of(v, card.item, true) == nil
	if waiting || b.state == .Missing {
		box := thumb_box(r, card, z)
		size := min(22 * z, box.w * 0.6)
		pulse := 0.16 + 0.10 * math.sin(f32(math.mod(c.time, 1000)) * 5 + f32(i)) if waiting else 0.22
		ui.draw_icon(c, kind_icon(it.kind), {box.x + (box.z - size) * 0.5, box.y + (box.w - size) * 0.5, size, size}, ui.with_alpha(c.theme.muted, pulse * fade), max(1, 1.2 * z))
	}
	if card.ports > 0 && z > 0.26 {
		draw_ports(c, g, card, r, z, ink)
	}
	if it.kids > 0 {
		draw_fold(c, v, card.item, r, line, z)
	}
}

@(private)
draw_ports :: proc(c: ^ui.Ctx, g: ^Graph, card: ^Card, r: core.Vec4, z, ink: f32) {
	style := sized(c, .Small, 8.5 * z)
	for k in card.first_port ..< card.first_port + card.ports {
		q := &g.ports[k]
		p := core.Vec2{r.x, r.y} + q.at * z
		hot := q.net >= 0 && q.net == g.hover_net
		col := c.theme.accent if hot else ui.with_alpha(core.Color{0.62, 0.76, 0.90, 1}, ink * (0.9 if q.net >= 0 else 0.35))
		size := max(2, 2.4 * z)
		ui.draw_rect(c, {p.x - size, p.y - size, size * 2, size * 2}, col)
		if z >= 0.72 {
			box := core.Vec4{p.x + 6 * z, p.y - 6 * z, 34 * z, 12 * z}
			if !q.left {
				box.x = p.x - 40 * z
			}
			ui.draw_text_in(c, q.name, box, style, col if hot else ui.with_alpha(c.theme.muted, ink * 0.85), 0 if q.left else 1)
		}
	}
}

@(private)
draw_chip :: proc(c: ^ui.Ctx, it: ^Item, whole: core.Vec4, lead, z, ink: f32) {
	r := core.Vec4{whole.x + lead, whole.y, whole.z - lead, whole.w}
	if z < 0.42 {
		if whole.z > 44 {
			size := clamp(12.5 * z * 1.35, 8.5, 11)
			ui.draw_text_in(c, it.title, {r.x + 5, r.y, r.z - 10, r.w}, sized(c, .Small, size), ui.with_alpha(c.theme.muted, ink))
		}
		return
	}
	pad := 9 * z
	icon := 13 * z
	mid := r.y + r.w * 0.5
	ui.draw_icon(c, kind_icon(it.kind), {r.x + pad, mid - icon * 0.5, icon, icon}, ui.with_alpha(kind_color(c, it.kind), ink), max(1, 1.3 * z))
	x := r.x + pad + icon + 9 * z
	label := sized(c, .Label, 9.5 * z)
	ui.draw_text_in(c, ui.keep_text(c, core.KINDS[it.kind].word, true), {x, r.y + 5 * z, r.x + r.z - pad - x, 14 * z}, label, ui.with_alpha(c.theme.muted, ink))
	body := sized(c, .Strong, 12.5 * z)
	row := core.Vec4{x, r.y + 20 * z, r.x + r.z - pad - x, 18 * z}
	used := min(ui.measure(c, it.title, body) + 8 * z, row.z)
	ui.draw_text_in(c, it.title, row, body, ui.with_alpha(c.theme.text, ink))
	if row.z - used > 20 * z {
		ui.draw_text_in(c, it.detail, {row.x + used, row.y, row.z - used, row.w}, sized(c, .Small, 11.5 * z), ui.with_alpha(c.theme.muted, ink), 1)
	}
}

@(private)
draw_fold :: proc(c: ^ui.Ctx, v: ^State, at: i32, r: core.Vec4, line: core.Color, z: f32) {
	if z < 0.3 {
		return
	}
	open := is_open(&v.tree, at)
	size := clamp(16 * z, 11, 18)
	if open {
		q := core.Vec4{r.x - size * 0.5, r.y + (r.w - size) * 0.5, size, size}
		ui.draw_outline(c, q, line, 1, 0, c.theme.bg)
		ui.draw_icon(c, .Minus, ui.rect_inset(q, size * 0.22), c.theme.muted, 1.2)
		return
	}
	style := sized(c, .Small, clamp(10.5 * z, 8, 12))
	text := count_text(c, "+", int(v.tree.items[at].kids))
	w := ui.measure(c, text, style) + 8
	q := core.Vec4{r.x - w * 0.5, r.y + (r.w - size) * 0.5, w, size}
	ui.draw_outline(c, q, line, 1, 0, c.theme.bg)
	ui.draw_text_in(c, text, q, style, c.theme.text, 0.5)
}

@(private)
count_text :: proc(c: ^ui.Ctx, mark: string, n: int) -> string {
	digits: [24]u8
	at := len(digits)
	x := n
	for {
		at -= 1
		digits[at] = u8('0' + x % 10)
		x /= 10
		if x == 0 {
			break
		}
	}
	at -= 1
	digits[at] = mark[0]
	return ui.keep_text(c, string(digits[at:]))
}

@(private)
graph_tools :: proc(c: ^ui.Ctx, v: ^State) {
	g := &v.graph
	narrow := g.size.x < 720
	if ui.capsule(c, {at = ui.at_parent({0.5, 1}, {0, -16 - v.inset.w}), gap = 2, align = .Center, flags = {.Block}}, "tools") {
		if ui.icon_button(c, "out", .Minus, tip = "Zoom out") {
			g.zoom.to = max(g.zoom.to - 0.35, math.ln(MIN_ZOOM))
		}
		if !narrow {
			ui.label(c, ui.format_number(c, f64(math.round(math.exp(g.zoom.to) * 100)), 0, "%"), .Small, c.theme.muted, ui.px(44), 0.5, true)
		}
		if ui.icon_button(c, "in", .Plus, tip = "Zoom in") {
			g.zoom.to = min(g.zoom.to + 0.35, math.ln(MAX_ZOOM))
		}
		if ui.icon_button(c, "fit", .Target, tip = "Show everything") {
			graph_frame(g, g.bounds)
		}
		if ui.button(c, "Collapse", .Ghost) {
			fold_all(&v.tree, false)
			t := &v.tree
			t.fresh = true
		}
		if ui.button(c, "Expand", .Ghost) {
			fold_all(&v.tree, true)
			t := &v.tree
			t.fresh = true
		}
	}
	if !narrow && g.size.y > 360 {
		minimap(c, v)
	}
}

@(private)
minimap :: proc(c: ^ui.Ctx, v: ^State) {
	g := &v.graph
	w := f32(196)
	h := f32(124)
	st := ui.Style {
		w = ui.px(w),
		h = ui.px(h),
		at = ui.at_parent({1, 1}, {-16 - v.inset.z, -16 - v.inset.w}),
		bg = {0.0039, 0.0039, 0.0039, 0.92},
		line = c.theme.line,
		border = 1,
		flags = {.Block, .Snap},
	}
	hit := ui.canvas_begin(c, "map", st)
	defer ui.canvas_end(c)
	pad := f32(10)
	k := min((w - 2 * pad) / max(g.bounds.z, 1), (h - 2 * pad) / max(g.bounds.w, 1))
	off := core.Vec2{(w - g.bounds.z * k) * 0.5 - g.bounds.x * k, (h - g.bounds.w * k) * 0.5 - g.bounds.y * k}
	step := max(1, len(g.cards) / 900)
	for i := 0; i < len(g.cards); i += step {
		r := card_rect(g, i32(i))
		on := g.lit[g.cards[i].item]
		if !on && step > 1 && g.cards[i].frame >= 0 {
			continue
		}
		col := c.theme.accent if on else (core.Color{0.66, 0.66, 0.64, 0.75} if g.cards[i].shape == .Output else core.Color{0.42, 0.42, 0.42, 0.55})
		ui.draw_rect(c, {r.x * k + off.x, r.y * k + off.y, max(r.z * k, 1), max(r.w * k, 1)}, col)
	}
	if step > 1 {
		for &f in g.frames {
			ui.draw_rect(c, {f.rect.x * k + off.x, f.rect.y * k + off.y, max(f.rect.z * k, 1), max(f.rect.w * k, 1)}, {0.42, 0.42, 0.42, 0.4})
		}
	}
	a := to_world(g, {}) * k + off
	b := to_world(g, g.size) * k + off
	a = {clamp(a.x, 1, w - 2), clamp(a.y, 1, h - 2)}
	b = {clamp(b.x, 2, w - 1), clamp(b.y, 2, h - 1)}
	ui.draw_outline(c, {a.x, a.y, b.x - a.x, b.y - a.y}, ui.with_alpha(c.theme.text, 0.8), 1, 0, {1, 1, 1, 0.04})
	if hit.held {
		g.at.to = (ui.local_mouse(c) - off) / k
		c.moving = true
	}
}
