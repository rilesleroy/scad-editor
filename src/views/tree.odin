package views

import "core:mem/virtual"
import "core:strings"
import "z:core"
import "z:lang"
import "z:ui"

Item :: struct {
	node:   core.Node_Id,
	key:    u64,
	parent: i32,
	first:  i32,
	last:   i32,
	next:   i32,
	depth:  i32,
	kids:   i32,
	size:   i32,
	part:   i32,
	board:  i32,
	comp:   i32,
	copies: i32,
	kind:   core.Kind,
	hidden: bool,
	locked: bool,
	dim:    bool,
	title:  string,
	detail: string,
	word:   string,
}

Fold :: enum u8 {
	Default,
	Open,
	Closed,
}

Tree :: struct {
	revision: u64,
	scene:    ^core.Scene,
	total:    int,
	version:  u32,
	fold_version: u32,
	parts:    int,
	nets:     int,
	fresh:    bool,
	items:    [dynamic]Item,
	of_node:  [dynamic]i32,
	index:    map[u64]i32,
	folds:    map[u64]Fold,
	counts:   map[u64]i32,
	carried:  [dynamic]Carry,
	old_keys: [dynamic]Old_Key,
	arena:    virtual.Arena,
}

@(private)
Old_Key :: struct {
	key:  u64,
	kind: core.Kind,
}

@(private)
Carry :: struct {
	from: u64,
	to:   u64,
}

tree_init :: proc(t: ^Tree) {
	t.items.allocator = context.allocator
	t.of_node.allocator = context.allocator
	t.carried.allocator = context.allocator
	t.old_keys.allocator = context.allocator
	t.index = make(map[u64]i32)
	t.folds = make(map[u64]Fold)
	t.counts = make(map[u64]i32)
}

tree_free :: proc(t: ^Tree) {
	delete(t.items)
	delete(t.of_node)
	delete(t.carried)
	delete(t.old_keys)
	delete(t.index)
	delete(t.folds)
	delete(t.counts)
	virtual.arena_destroy(&t.arena)
}

@(private)
mix_key :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	h := (a ~ b) * 0x9E3779B97F4A7C15
	h ~= h >> 32
	h *= 0xD6E8FEB86659FD93
	return (h ~ h >> 29) | 1
}

@(private)
text_key :: proc "contextless" (s: string) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(s) {
		h = (h ~ u64(s[i])) * 0x100000001b3
	}
	return h
}

@(private)
node_text :: proc(d: ^core.Document, id: core.Str_Id) -> string {
	i := int(id)
	if i <= 0 || i + 4 > len(d.text) {
		return ""
	}
	n := int(d.text[i]) | int(d.text[i + 1]) << 8 | int(d.text[i + 2]) << 16 | int(d.text[i + 3]) << 24
	if n < 0 || i + 4 + n > len(d.text) {
		return ""
	}
	return string(d.text[i + 4:i + 4 + n])
}

tree_sync :: proc(t: ^Tree, s: ^core.Session) {
	d := &s.doc
	if t.version > 0 && t.revision == d.revision && t.scene == s.scene && t.total == len(d.nodes) {
		return
	}
	t.revision = d.revision
	t.scene = s.scene
	t.total = len(d.nodes)
	t.version += 1
	virtual.arena_free_all(&t.arena)
	clear(&t.old_keys)
	resize(&t.old_keys, len(t.of_node))
	for at, i in t.of_node {
		t.old_keys[i] = {}
		if at >= 0 && int(at) < len(t.items) {
			t.old_keys[i] = {t.items[at].key, t.items[at].kind}
		}
	}
	had := len(t.items)
	clear(&t.items)
	resize(&t.of_node, len(d.nodes))
	for &x in t.of_node {
		x = -1
	}
	tree_walk(t, d)
	tree_measure(t)
	matched := 0
	for &it in t.items {
		if it.key in t.index {
			matched += 1
		}
	}
	clear(&t.index)
	for &it, i in t.items {
		t.index[it.key] = i32(i)
	}
	clear(&t.carried)
	for &it in t.items {
		i := int(it.node)
		if i >= len(t.old_keys) || t.old_keys[i].key == 0 || t.old_keys[i].key == it.key || t.old_keys[i].kind != it.kind {
			continue
		}
		if t.old_keys[i].key not_in t.index {
			append(&t.carried, Carry{t.old_keys[i].key, it.key})
			matched += 1
		}
	}
	for q in t.carried {
		if f, ok := t.folds[q.from]; ok {
			t.folds[q.to] = f
			delete_key(&t.folds, q.from)
		}
	}
	t.fresh = had == 0 || matched * 5 < len(t.items) * 2
	if t.fresh {
		clear(&t.folds)
	}
	tree_link_scene(t, s.scene)
	for &it in t.items {
		tree_describe(t, d, s.scene, &it)
	}
}

@(private)
tree_walk :: proc(t: ^Tree, d: ^core.Document) {
	if len(d.nodes) <= int(core.ROOT) {
		return
	}
	t.of_node[0] = 0
	t.of_node[core.ROOT] = 0
	clear(&t.counts)
	parent := i32(-1)
	depth := i32(0)
	id := d.nodes[core.ROOT].first_child
	last_root := i32(-1)
	for {
		for id == core.NONE_NODE {
			if parent < 0 {
				t.of_node[0] = -1
				t.of_node[core.ROOT] = -1
				return
			}
			p := &t.items[parent]
			id = d.nodes[p.node].next
			parent = p.parent
			depth -= 1
		}
		if int(id) >= len(d.nodes) || t.of_node[id] >= 0 || int(d.nodes[id].kind) >= len(core.KINDS) || int(d.nodes[id].kind) < 0 {
			id = core.NONE_NODE
			continue
		}
		n := &d.nodes[id]
		if .Dead in n.flags || n.kind == .None {
			t.of_node[id] = max(i32)
			id = n.next
			continue
		}
		at := i32(len(t.items))
		t.of_node[id] = at
		it := Item {
			node   = id,
			parent = parent,
			first  = -1,
			last   = -1,
			next   = -1,
			depth  = depth,
			size   = 1,
			part   = -1,
			board  = -1,
			comp   = -1,
			kind   = n.kind,
			hidden = .Hidden in n.flags,
			locked = .Locked in n.flags,
		}
		it.dim = it.hidden
		it.title = node_text(d, n.name)
		seed := u64(0x5EED)
		sibling := last_root
		if parent >= 0 {
			p := &t.items[parent]
			seed = p.key
			it.dim |= p.dim
			sibling = p.last
			p.kids += 1
			p.last = at
			if p.first < 0 {
				p.first = at
			}
		} else {
			last_root = at
		}
		if sibling >= 0 {
			t.items[sibling].next = at
		}
		base := mix_key(mix_key(seed, u64(it.kind) + 1), text_key(it.title))
		order := t.counts[base]
		t.counts[base] = order + 1
		it.key = mix_key(base, u64(order))
		append(&t.items, it)
		if n.first_child != core.NONE_NODE {
			parent = at
			depth += 1
			id = n.first_child
		} else {
			id = n.next
		}
	}
}

@(private)
tree_measure :: proc(t: ^Tree) {
	for &x in t.of_node {
		if x == max(i32) {
			x = -1
		}
	}
	#reverse for &it in t.items {
		if it.parent >= 0 {
			t.items[it.parent].size += it.size
		}
	}
}

item_of :: proc(t: ^Tree, id: core.Node_Id) -> i32 {
	if int(id) <= 0 || int(id) >= len(t.of_node) {
		return -1
	}
	return t.of_node[id]
}

@(private)
tree_link_scene :: proc(t: ^Tree, s: ^core.Scene) {
	t.parts = 0
	t.nets = 0
	if s == nil {
		return
	}
	for &p, i in s.parts {
		if p.kind != .Component {
			t.parts += 1
		}
		at := item_of(t, p.node)
		if at < 0 {
			continue
		}
		it := &t.items[at]
		it.copies += 1
		if it.part < 0 {
			it.part = i32(i)
		}
	}
	for &b, bi in s.boards {
		t.nets += len(b.nets)
		if at := item_of(t, b.node); at >= 0 {
			t.items[at].board = i32(bi)
		}
		for &q, ci in b.comps {
			if at := item_of(t, q.node); at >= 0 && t.items[at].comp < 0 {
				t.items[at].board = i32(bi)
				t.items[at].comp = i32(ci)
			}
		}
		for &n, ni in b.nets {
			if at := item_of(t, n.node); at >= 0 && t.items[at].comp < 0 {
				t.items[at].board = i32(bi)
				t.items[at].comp = i32(ni)
			}
		}
	}
}

@(private)
expr_ok :: proc(d: ^core.Document, e: core.Expr_Id) -> bool {
	return e != core.NONE_EXPR && int(e) < len(d.exprs)
}

@(private)
is_measure :: proc(k: core.Value_Type) -> bool {
	#partial switch k {
	case .Number, .Length, .Angle:
		return true
	}
	return false
}

@(private)
short_expr :: proc(b: ^strings.Builder, d: ^core.Document, e: core.Expr_Id, room: int, gap := ", ") {
	if !expr_ok(d, e) {
		return
	}
	x := &d.exprs[e]
	#partial switch x.op {
	case .Str, .Ident:
		strings.write_string(b, clip_text(node_text(d, x.str), room))
		return
	case .Vec:
		start := strings.builder_len(b^)
		first := true
		for q := x.a; expr_ok(d, q); q = d.exprs[q].next {
			if strings.builder_len(b^) - start > room {
				strings.write_string(b, " ..")
				return
			}
			if !first {
				strings.write_string(b, gap)
			}
			first = false
			short_expr(b, d, q, room / 2, gap)
		}
		return
	}
	text := lang.print_expr(d, e, b.buf.allocator)
	strings.write_string(b, clip_text(text, room))
}

@(private)
clip_text :: proc(s: string, room: int) -> string {
	if len(s) <= room {
		return s
	}
	n := max(room, 1)
	for n > 0 && s[n] & 0xC0 == 0x80 {
		n -= 1
	}
	return s[:n]
}

@(private)
tree_describe :: proc(t: ^Tree, d: ^core.Document, s: ^core.Scene, it: ^Item) {
	arena := virtual.arena_allocator(&t.arena)
	it.word = core.KINDS[it.kind].word
	it.title = strings.clone(it.title, arena) if it.title != "" else core.KINDS[it.kind].word
	b := strings.builder_make(0, 48, arena)
	info := &core.KINDS[it.kind]
	if it.kind == .Part && it.part >= 0 && int(s.parts[it.part].material) < len(s.materials) {
		name := s.materials[s.parts[it.part].material].name
		if s.parts[it.part].bought != "" {
			name = s.parts[it.part].bought
		}
		if it.copies > 1 {
			strings.write_byte(&b, 'x')
			strings.write_int(&b, int(it.copies))
			strings.write_byte(&b, ' ')
		}
		write_words(&b, name)
		it.detail = strings.to_string(b)
		return
	}
	if it.kind == .Comp && it.board >= 0 && it.comp >= 0 {
		it.detail = strings.clone(s.boards[it.board].comps[it.comp].value, arena)
		it.word = strings.clone(s.boards[it.board].comps[it.comp].footprint, arena)
		return
	}
	limit := 0
	for p := d.nodes[it.node].first_prop; p != core.NONE_PROP && int(p) < len(d.props) && limit < 24; p = d.props[p].next {
		limit += 1
		key := d.props[p].key
		#partial switch key {
		case .At, .Rot, .Scale, .Mat, .Note, .Doc, .Min, .Max, .Step, .Pins, .Path, .Points:
			if !(it.kind == .For && key == .Step) {
				continue
			}
		}
		if strings.builder_len(b) > 30 {
			break
		}
		if strings.builder_len(b) > 0 {
			strings.write_string(&b, "  ")
		}
		first := len(info.fields) > 0 && info.fields[0].key == key
		bare := it.kind == .Joint || it.kind == .Comp || it.kind == .Material || key == .Size || key == .Value || key == .N
		if !bare && !(first && !is_measure(info.fields[0].type)) {
			strings.write_string(&b, core.KEY_WORDS[key])
			strings.write_byte(&b, '=')
		}
		short_expr(&b, d, d.props[p].expr, 26, " x " if key == .Size || key == .N else ", ")
		if it.kind == .Param || it.kind == .Let || it.kind == .Check {
			break
		}
	}
	if it.kind == .Net && s != nil && it.board >= 0 && it.comp >= 0 && int(it.comp) < len(s.boards[it.board].nets) {
		if strings.builder_len(b) > 0 {
			strings.write_string(&b, "  ")
		}
		strings.write_int(&b, len(s.boards[it.board].nets[it.comp].pins))
		strings.write_string(&b, " pins")
	}
	it.detail = strings.to_string(b)
}

@(private)
write_words :: proc(b: ^strings.Builder, s: string) {
	for i in 0 ..< len(s) {
		strings.write_byte(b, ' ' if s[i] == '_' else s[i])
	}
}

fold_default :: proc(it: ^Item) -> bool {
	return it.size <= 24
}

is_open :: proc(t: ^Tree, at: i32) -> bool {
	it := &t.items[at]
	if it.kids == 0 {
		return false
	}
	switch t.folds[it.key] {
	case .Open:
		return true
	case .Closed:
		return false
	case .Default:
	}
	return fold_default(it)
}

set_open :: proc(t: ^Tree, at: i32, open: bool) {
	t.folds[t.items[at].key] = .Open if open else .Closed
	t.fold_version += 1
}

fold_all :: proc(t: ^Tree, open: bool) {
	for &it in t.items {
		if it.kids > 0 {
			t.folds[it.key] = .Open if open else .Closed
		}
	}
	t.fold_version += 1
}

reveal :: proc(t: ^Tree, at: i32) {
	for q := t.items[at].parent; q >= 0; q = t.items[q].parent {
		if !is_open(t, q) {
			set_open(t, q, true)
		}
	}
}

unfold_budget :: proc(t: ^Tree, budget: int) {
	shown := 0
	for q := i32(0); q >= 0 && len(t.items) > 0; q = t.items[q].next {
		shown += 1 if shape_of(&t.items[q]) != .Chip else 0
	}
	for &it in t.items {
		if it.kids > 0 {
			t.folds[it.key] = .Closed
		}
	}
	deepest := i32(0)
	for &it in t.items {
		deepest = max(deepest, it.depth)
	}
	for level in 0 ..= min(deepest, 6) {
		for &it, i in t.items {
			if it.depth != level || it.kids == 0 || it.kind == .Def {
				continue
			}
			if it.parent >= 0 && !is_open(t, it.parent) {
				continue
			}
			cost := 0
			for q := it.first; q >= 0; q = t.items[q].next {
				if !is_quiet(t, q) {
					cost += 1
				}
			}
			if it.kind == .Board {
				cost = min(cost, 24)
			}
			if shown + cost > budget {
				continue
			}
			shown += cost
			set_open(t, i32(i), true)
		}
	}
	t.fold_version += 1
}

kind_color :: proc(c: ^ui.Ctx, k: core.Kind) -> core.Color {
	#partial switch core.KINDS[k].category {
	case .Electronics:
		return {0.62, 0.76, 0.90, 1}
	case .Robot:
		return {0.93, 0.72, 0.52, 1}
	case .Boolean, .Modifier:
		return {0.86, 0.86, 0.84, 1}
	}
	return c.theme.muted
}
