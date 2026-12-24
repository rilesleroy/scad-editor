package views

import "core:math"
import "core:slice"
import "z:core"

CARD_W :: f32(172)
CARD_H :: f32(132)
CHIP_H :: f32(46)
OUT_W :: f32(212)
OUT_H :: f32(172)
HEAD_H :: f32(24)
FOOT_H :: f32(26)
GAP_X :: f32(64)
GAP_Y :: f32(18)
BLOCK_GAP :: f32(44)
SHELF_GAP :: f32(120)
FRAME_PAD :: f32(24)
PORT_STEP :: f32(13)
GRID_FROM :: 6

Shape :: enum u8 {
	Chip,
	Body,
	Output,
}

Card :: struct {
	item:       i32,
	rect:       core.Vec4,
	from:       core.Vec2,
	root:       i32,
	frame:      i32,
	shape:      Shape,
	born:       bool,
	first_port: i32,
	ports:      i32,
}

Port :: struct {
	card: i32,
	name: string,
	net:  i32,
	at:   core.Vec2,
	left: bool,
}

Frame :: struct {
	rect:  core.Vec4,
	owner: i32,
	title: string,
}

Wire :: struct {
	a:     i32,
	b:     i32,
	net:   i32,
	board: i32,
}

Joint_Link :: struct {
	from:  i32,
	joint: i32,
	child: bool,
}

@(private)
Block :: struct {
	shown:  bool,
	size:   core.Vec2,
	kids_h: f32,
	grid:   core.Vec2,
	cols:   i32,
	leaves: i32,
	card:   i32,
	shape:  Shape,
	cell:   core.Vec2,
}

Plan :: struct {
	cards:   [dynamic]Card,
	card_of: [dynamic]i32,
	frames:  [dynamic]Frame,
	ports:   [dynamic]Port,
	wires:   [dynamic]Wire,
	joints:  [dynamic]Joint_Link,
	bounds:  core.Vec4,
	blocks:  [dynamic]Block,
	roots:   [dynamic]Root,
	order:   [dynamic]i32,
}

@(private)
Root :: struct {
	item:   i32,
	first:  i32,
	joints: i32,
	size:   core.Vec2,
	side:   f32,
}

plan_init :: proc(p: ^Plan) {
	p.cards.allocator = context.allocator
	p.card_of.allocator = context.allocator
	p.frames.allocator = context.allocator
	p.ports.allocator = context.allocator
	p.wires.allocator = context.allocator
	p.joints.allocator = context.allocator
	p.blocks.allocator = context.allocator
	p.roots.allocator = context.allocator
	p.order.allocator = context.allocator
}

plan_free :: proc(p: ^Plan) {
	delete(p.cards)
	delete(p.card_of)
	delete(p.frames)
	delete(p.ports)
	delete(p.wires)
	delete(p.joints)
	delete(p.blocks)
	delete(p.roots)
	delete(p.order)
}

only_parts :: proc(t: ^Tree, at: i32) -> bool {
	#partial switch t.items[at].kind {
	case .For, .If, .Group, .Grid, .Polar, .Mirror:
	case:
		return false
	}
	found := false
	for q := t.items[at].first; q >= 0; q = t.items[q].next {
		#partial switch t.items[q].kind {
		case .Part, .Board, .Comp:
			found = true
		case .Joint, .Param, .Let, .Check, .Net, .Trace, .Via, .Zone, .Hole, .Material:
		case:
			if !only_parts(t, q) {
				return false
			}
			found = true
		}
	}
	return found
}

is_quiet :: proc(t: ^Tree, at: i32) -> bool {
	it := &t.items[at]
	#partial switch it.kind {
	case .Net, .Trace, .Via, .Zone, .Hole:
		return true
	case .Grid, .For, .Polar, .Group, .If, .Mirror:
		if it.kids == 0 {
			return false
		}
		for q := it.first; q >= 0; q = t.items[q].next {
			#partial switch t.items[q].kind {
			case .Net, .Trace, .Via, .Zone, .Hole, .Param, .Let:
			case:
				return false
			}
		}
		return true
	}
	return false
}

@(private)
shape_of :: proc(it: ^Item) -> Shape {
	#partial switch it.kind {
	case .Part, .Board:
		return .Output
	case .Param, .Let, .Material, .Check, .Joint, .Source, .Probe, .Children, .Net, .Trace, .Via, .Zone, .Hole:
		return .Chip
	}
	return .Body
}

@(private)
port_count :: proc(s: ^core.Scene, it: ^Item) -> int {
	if it.kind != .Comp || s == nil || it.board < 0 || it.comp < 0 {
		return 0
	}
	b := &s.boards[it.board]
	n := 0
	pads := comp_pads(b, &b.comps[it.comp])
	for i in 0 ..< len(pads) {
		if first_pad(pads, i) {
			n += 1
		}
	}
	return n
}

@(private)
first_pad :: proc(pads: []core.Pad, i: int) -> bool {
	for k in max(0, i - 64) ..< i {
		if pads[k].name == pads[i].name {
			return false
		}
	}
	return true
}

@(private)
card_size :: proc(s: ^core.Scene, it: ^Item, shape: Shape) -> core.Vec2 {
	switch shape {
	case .Chip:
		return {CARD_W, CHIP_H}
	case .Output:
		return {OUT_W, OUT_H}
	case .Body:
	}
	n := (port_count(s, it) + 1) / 2
	return {CARD_W, clamp(f32(n) * PORT_STEP + HEAD_H + FOOT_H + 8, CARD_H, 420)}
}

plan_build :: proc(p: ^Plan, t: ^Tree, s: ^core.Scene) {
	clear(&p.cards)
	clear(&p.frames)
	clear(&p.ports)
	clear(&p.wires)
	clear(&p.joints)
	clear(&p.roots)
	clear(&p.order)
	resize(&p.card_of, len(t.items))
	resize(&p.blocks, len(t.items))
	p.bounds = {}
	for &it, i in t.items {
		b := &p.blocks[i]
		b^ = {
			card = -1,
		}
		p.card_of[i] = -1
		b.shown = (it.parent < 0 || p.blocks[it.parent].shown && is_open(t, it.parent)) && !is_quiet(t, i32(i))
		if !b.shown {
			continue
		}
		b.shape = shape_of(&it)
		if b.shape == .Body && it.kids > 0 && only_parts(t, i32(i)) {
			b.shape = .Chip
		}
		b.cell = card_size(s, &it, b.shape)
		b.card = i32(len(p.cards))
		p.card_of[i] = b.card
		append(&p.cards, Card{item = i32(i), rect = {0, 0, b.cell.x, b.cell.y}, shape = b.shape, frame = -1})
	}
	#reverse for &it, i in t.items {
		b := &p.blocks[i]
		if !b.shown {
			continue
		}
		plan_measure(p, t, &it, b)
	}
	plan_roots(p, t, s)
	plan_ports(p, t, s)
	first := true
	lo, hi: core.Vec2
	for &k in p.cards {
		a := core.Vec2{k.rect.x, k.rect.y}
		b := a + {k.rect.z, k.rect.w}
		if first {
			lo, hi = a, b
			first = false
		}
		lo = {min(lo.x, a.x), min(lo.y, a.y)}
		hi = {max(hi.x, b.x), max(hi.y, b.y)}
	}
	for &f in p.frames {
		lo = {min(lo.x, f.rect.x), min(lo.y, f.rect.y)}
		hi = {max(hi.x, f.rect.x + f.rect.z), max(hi.y, f.rect.y + f.rect.w)}
	}
	p.bounds = {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
}

@(private)
grid_columns :: proc(n: i32, cell: core.Vec2) -> i32 {
	return clamp(i32(math.round(math.sqrt(f32(n) * 1.5 * cell.y / cell.x))), 2, 64)
}

@(private)
plan_measure :: proc(p: ^Plan, t: ^Tree, it: ^Item, b: ^Block) {
	b.size = b.cell
	leaves, shown: i32
	wide, tall: f32
	for q := it.first; q >= 0; q = t.items[q].next {
		k := &p.blocks[q]
		if !k.shown {
			continue
		}
		shown += 1
		if k.kids_h == 0 {
			leaves += 1
		}
	}
	if shown == 0 {
		return
	}
	if leaves > GRID_FROM {
		b.leaves = leaves
		cell: core.Vec2
		for q := it.first; q >= 0; q = t.items[q].next {
			k := &p.blocks[q]
			if k.shown && k.kids_h == 0 {
				cell = {max(cell.x, k.cell.x), max(cell.y, k.cell.y)}
			}
		}
		b.cols = grid_columns(leaves, cell)
		b.grid = grid_place(p, t, it, b, {}, -1)
		wide = b.grid.x
		tall = b.grid.y + GAP_Y
	}
	for q := it.first; q >= 0; q = t.items[q].next {
		k := &p.blocks[q]
		if !k.shown || b.cols > 0 && k.kids_h == 0 {
			continue
		}
		wide = max(wide, k.size.x)
		tall += k.size.y + GAP_Y
	}
	b.kids_h = tall - GAP_Y
	b.size = {b.cell.x + GAP_X + wide, max(b.cell.y, b.kids_h)}
}

@(private)
grid_place :: proc(p: ^Plan, t: ^Tree, it: ^Item, b: ^Block, corner: core.Vec2, root: i32) -> core.Vec2 {
	gutter := f32(56) if it.kind == .Board else GAP_Y
	frame := i32(len(p.frames))
	at := corner + {FRAME_PAD, FRAME_PAD}
	col := i32(0)
	row_h, right: f32
	for q := it.first; q >= 0; q = t.items[q].next {
		k := &p.blocks[q]
		if !k.shown || k.kids_h > 0 {
			continue
		}
		if col == b.cols {
			col = 0
			at = {corner.x + FRAME_PAD, at.y + row_h + (GAP_Y + 8 if it.kind == .Board else GAP_Y)}
			row_h = 0
		}
		if root >= 0 {
			card := &p.cards[k.card]
			card.rect.x = at.x
			card.rect.y = at.y
			card.root = root
			card.frame = frame
		}
		at.x += k.cell.x
		right = max(right, at.x)
		at.x += gutter
		row_h = max(row_h, k.cell.y)
		col += 1
	}
	size := core.Vec2{right + FRAME_PAD, at.y + row_h + FRAME_PAD} - corner
	if root >= 0 {
		append(&p.frames, Frame{rect = {corner.x, corner.y, size.x, size.y}, owner = b.card})
	}
	return size
}

@(private)
root_of :: proc(t: ^Tree, at: i32) -> i32 {
	q := at
	for q >= 0 && t.items[q].parent >= 0 {
		q = t.items[q].parent
	}
	return q
}

@(private)
part_item :: proc(t: ^Tree, s: ^core.Scene, part: int) -> i32 {
	if s == nil || part < 0 || part >= len(s.parts) {
		return -1
	}
	return item_of(t, s.parts[part].node)
}

@(private)
shown_above :: proc(p: ^Plan, t: ^Tree, at: i32) -> i32 {
	for q := at; q >= 0; q = t.items[q].parent {
		if p.card_of[q] >= 0 {
			return p.card_of[q]
		}
	}
	return -1
}

@(private)
plan_roots :: proc(p: ^Plan, t: ^Tree, s: ^core.Scene) {
	host := make([]i32, len(t.items), context.temp_allocator)
	slice.fill(host, -1)
	values := 0
	for q := i32(0); q >= 0 && len(t.items) > 0; q = t.items[q].next {
		if !p.blocks[q].shown {
			continue
		}
		#partial switch t.items[q].kind {
		case .Param, .Let, .Material, .Check:
			values += 1
			host[q] = -2
		case .Joint:
			if s == nil {
				continue
			}
			for &j in s.joints {
				if j.node == t.items[q].node {
					home := root_of(t, part_item(t, s, j.child))
					if home >= 0 && p.blocks[home].shown && t.items[home].kind != .Joint {
						host[q] = home
					}
					break
				}
			}
		}
	}
	if values > 0 {
		cols := i32(1) if values <= 5 else (i32(2) if values <= 14 else grid_columns(i32(values), {CARD_W, CHIP_H}))
		rows := (i32(values) + cols - 1) / cols
		append(&p.roots, Root{item = -1, first = cols, size = {f32(cols) * (CARD_W + GAP_Y) - GAP_Y + 2 * FRAME_PAD, f32(rows) * (CHIP_H + 10) - 10 + 2 * FRAME_PAD}})
	}
	for q := i32(0); q >= 0 && len(t.items) > 0; q = t.items[q].next {
		if !p.blocks[q].shown || host[q] != -1 {
			continue
		}
		r := Root {
			item = q,
			size = p.blocks[q].size,
		}
		append(&p.roots, r)
	}
	slot := make([]i32, len(t.items), context.temp_allocator)
	for &r, i in p.roots {
		if r.item >= 0 {
			slot[r.item] = i32(i)
		}
	}
	for q := i32(0); q >= 0 && len(t.items) > 0; q = t.items[q].next {
		if host[q] >= 0 {
			r := &p.roots[slot[host[q]]]
			r.joints += 1
			r.side = CARD_W + GAP_X
			r.size.y = max(r.size.y, f32(r.joints) * (CHIP_H + GAP_Y) - GAP_Y)
		}
	}
	area, tallest: f32
	for &r in p.roots {
		area += (r.size.x + r.side + SHELF_GAP) * (r.size.y + BLOCK_GAP)
		tallest = max(tallest, r.size.y)
	}
	target := max(tallest, math.sqrt(area / 1.55))
	x := f32(0)
	from := 0
	for from < len(p.roots) {
		to := from
		high, wide, side: f32
		for to < len(p.roots) {
			r := &p.roots[to]
			if to > from && high + r.size.y > target {
				break
			}
			high += r.size.y + BLOCK_GAP
			wide = max(wide, r.size.x)
			side = max(side, r.side)
			to += 1
		}
		y := f32(0)
		for k in from ..< to {
			r := &p.roots[k]
			place_root(p, t, r, host, x + wide, y)
			y += r.size.y + BLOCK_GAP
		}
		x += wide + side + SHELF_GAP
		from = to
	}
	if s == nil {
		return
	}
	for &j in s.joints {
		at := item_of(t, j.node)
		if at < 0 || p.card_of[at] < 0 {
			continue
		}
		if a := shown_above(p, t, part_item(t, s, j.parent)); a >= 0 {
			append(&p.joints, Joint_Link{a, p.card_of[at], false})
		}
		if b := shown_above(p, t, part_item(t, s, j.child)); b >= 0 {
			append(&p.joints, Joint_Link{b, p.card_of[at], true})
		}
	}
}

@(private)
place_root :: proc(p: ^Plan, t: ^Tree, r: ^Root, host: []i32, right, top: f32) {
	if r.item < 0 {
		corner := core.Vec2{right - r.size.x, top}
		frame := i32(len(p.frames))
		append(&p.frames, Frame{{corner.x, corner.y, r.size.x, r.size.y}, -1, "Values"})
		n := i32(0)
		for q := i32(0); q >= 0; q = t.items[q].next {
			if host[q] != -2 {
				continue
			}
			card := &p.cards[p.card_of[q]]
			card.rect.x = corner.x + FRAME_PAD + f32(n % r.first) * (CARD_W + GAP_Y)
			card.rect.y = corner.y + FRAME_PAD + f32(n / r.first) * (CHIP_H + 10)
			card.root = p.card_of[q]
			card.frame = frame
			n += 1
		}
		return
	}
	last := r.item + t.items[r.item].size
	root := p.card_of[r.item]
	head := &p.cards[root]
	head.rect.x = right - head.rect.z
	head.rect.y = top + (r.size.y - head.rect.w) * 0.5
	head.root = root
	for i in r.item ..< last {
		b := &p.blocks[i]
		if !b.shown || b.kids_h == 0 {
			continue
		}
		card := p.cards[b.card]
		edge := card.rect.x - GAP_X
		y := card.rect.y + (card.rect.w - b.kids_h) * 0.5
		it := &t.items[i]
		if b.cols > 0 {
			grid_place(p, t, it, b, {edge - b.grid.x, y}, root)
			y += b.grid.y + GAP_Y
		}
		for q := it.first; q >= 0; q = t.items[q].next {
			k := &p.blocks[q]
			if !k.shown || b.cols > 0 && k.kids_h == 0 {
				continue
			}
			c := &p.cards[k.card]
			c.rect.x = edge - c.rect.z
			c.rect.y = y + (k.size.y - c.rect.w) * 0.5
			c.root = root
			y += k.size.y + GAP_Y
		}
	}
	y := top + (r.size.y - (f32(r.joints) * (CHIP_H + GAP_Y) - GAP_Y)) * 0.5
	if r.joints == 0 {
		return
	}
	for q := i32(0); q >= 0; q = t.items[q].next {
		if host[q] != r.item {
			continue
		}
		c := &p.cards[p.card_of[q]]
		c.rect.x = right + GAP_X
		c.rect.y = y
		c.root = p.card_of[q]
		y += CHIP_H + GAP_Y
	}
}

@(private)
plan_ports :: proc(p: ^Plan, t: ^Tree, s: ^core.Scene) {
	if s == nil {
		return
	}
	for &k, ci in p.cards {
		it := &t.items[k.item]
		if it.kind != .Comp || it.board < 0 || it.comp < 0 {
			continue
		}
		b := &s.boards[it.board]
		pads := comp_pads(b, &b.comps[it.comp])
		n := port_count(s, it)
		half := (n + 1) / 2
		k.first_port = i32(len(p.ports))
		k.ports = i32(n)
		room := k.rect.w - HEAD_H - FOOT_H
		at := 0
		for &q, i in pads {
			if !first_pad(pads, i) {
				continue
			}
			left := at < half
			side := half if left else n - half
			row := at if left else n - 1 - at
			step := min(room / f32(max(side, 1)), 22)
			y := HEAD_H + room * 0.5 + (f32(row) - f32(side - 1) * 0.5) * step
			append(&p.ports, Port{i32(ci), q.name, i32(q.net), {0 if left else k.rect.z, y}, left})
			at += 1
		}
	}
	for &b, bi in s.boards {
		for ni in 0 ..< len(b.nets) {
			clear(&p.order)
			for &q, i in p.ports {
				if q.net == i32(ni) && t.items[p.cards[q.card].item].board == i32(bi) {
					append(&p.order, i32(i))
				}
			}
			chain_ports(p, i32(ni), i32(bi))
		}
	}
}

port_at :: proc(p: ^Plan, port: i32) -> core.Vec2 {
	q := &p.ports[port]
	r := p.cards[q.card].rect
	return {r.x + q.at.x, r.y + q.at.y}
}

@(private)
turn_back :: proc(p: ^Plan, port: i32, dx: f32) -> f32 {
	left := p.ports[port].left
	if left && dx > 0 || !left && dx < 0 {
		return 0
	}
	return CARD_W * 1.2
}

@(private)
chain_ports :: proc(p: ^Plan, net, board: i32) {
	n := len(p.order)
	if n < 2 || n > 400 {
		return
	}
	for done in 1 ..< n {
		best := f32(math.F32_MAX)
		pick, link := done, 0
		for i in done ..< n {
			a := port_at(p, p.order[i])
			for k in max(0, done - 12) ..< done {
				d := port_at(p, p.order[k]) - a
				far := abs(d.x) + abs(d.y) + turn_back(p, p.order[k], d.x) + turn_back(p, p.order[i], -d.x)
				if far < best {
					best = far
					pick, link = i, k
				}
			}
		}
		append(&p.wires, Wire{p.order[link], p.order[pick], net, board})
		p.order[done], p.order[pick] = p.order[pick], p.order[done]
	}
}

comp_pads :: proc(b: ^core.Board_Out, q: ^core.Comp_Out) -> []core.Pad {
	from := clamp(q.first_pad, 0, len(b.pads))
	return b.pads[from:clamp(from + q.pad_count, from, len(b.pads))]
}
