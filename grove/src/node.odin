package grove

// The tree. A grove codebase is a flat table of nodes addressed by stable ids.
// Everything else (text on screen, Odin handed to the compiler, what an agent
// reads) is a projection of this table.

import "core:mem"
import "core:mem/virtual"
import "core:strings"

Id :: distinct u32
NONE :: Id(0)

// The numeric values are written to disk: append only, never reorder.
Kind :: enum u8 {
	Invalid          = 0,
	Hole             = 1, // a missing piece the programmer still owes
	Empty            = 2, // an optional slot that is deliberately absent
	Module           = 3,
	Comment          = 4,
	Import           = 5,
	Const            = 6, // name :: value    (also procs, structs, enums, unions)
	Var              = 7, // name: type = value
	Destructure      = 8, // a, b := value
	Binding          = 9, // a name introduced by for/switch/destructure
	Note             = 10, // @name(args)      from Jai
	Param            = 11,
	Field            = 12,
	Member           = 13,

	Block            = 20,
	Assign           = 21,
	If               = 22,
	When             = 23,
	For              = 24,
	For_C            = 25,
	For_In           = 26,
	Switch           = 27,
	Type_Switch      = 28,
	Case             = 29,
	Return           = 30,
	Break            = 31,
	Continue         = 32,
	Fallthrough      = 33,
	Defer            = 34,
	Using            = 35,

	Ident            = 50, // a name grove does not own: builtins, package members
	Ref              = 51, // a use of another node, by id
	Literal          = 52,
	Binary           = 53,
	Unary            = 54,
	Call             = 55,
	Arg              = 56, // name = value inside a call or compound literal
	Key_Value        = 57,
	Index            = 58,
	Slice            = 59,
	Selector         = 60,
	Enum_Lit         = 61, // .Name
	Deref            = 62,
	Assert           = 63, // x.(T)
	Compound         = 64,
	Ternary          = 65,
	Or_Else          = 66,
	Or_Return        = 67,
	Or_Break         = 68,
	Or_Continue      = 69,
	Cast             = 70,
	Run              = 71, // #run expr        from Jai
	Directive        = 72,
	Tuple            = 73,
	Undef            = 74,
	Proc             = 75,
	Params           = 76,

	Struct           = 90,
	Enum             = 91,
	Union            = 92,
	Pointer          = 93,
	Multi_Pointer    = 94,
	Slice_Type       = 95,
	Array            = 96,
	Dyn_Array        = 97,
	Map              = 98,
	Distinct         = 99,
	Bit_Set          = 100,
	Poly             = 101, // $T
	Variadic         = 102, // ..T
}

// Bit positions are written to disk as well.
Flag :: enum u8 {
	Using    = 0,
	Partial  = 1,
	Reverse  = 2,
	By_Ref   = 3,
	Implicit = 4, // `it` / `it_index` supplied by grove
	Inline   = 5,
	Soa      = 6,
	Poly     = 7, // $name: T
	Stacked  = 8, // drawn one item per line. Layout belongs to the subtree, not to a file of text.
	Flat     = 9, // drawn on one line
}
Flags :: bit_set[Flag; u16]
LAYOUT :: Flags{.Stacked, .Flat} // what the program looks like, never what it means

// A Node is plain data. `kids` and `notes` are never mutated in place; edits
// allocate a new slice, so a shallow copy of a Node is a valid snapshot of it.
Node :: struct {
	id:     Id,
	parent: Id,
	kind:   Kind,
	flags:  Flags,
	name:   string,
	text:   string,
	ref:    Id,
	kids:   []Id,
	notes:  []Id,
}

// What a slot will accept.
Cat :: enum u8 {
	Decl, Stmt, Block, Else, Expr, Type, Param, Params, Field, Member,
	Binding, Case, Simple, Note, Body, Text,
}
Slot :: struct {
	name:     string,
	cat:      Cat,
	optional: bool,
}
Shape :: struct {
	fixed:    []Slot,
	rest:     Slot, // valid when has_rest
	has_rest: bool,
	named:    bool,
}

@(rodata)
SHAPES := #partial #sparse [Kind]Shape {
	.Module      = {{}, {"decl", .Decl, false}, true, false},
	.Import      = {{}, {}, false, true},
	.Const       = {{{"type", .Type, true}, {"value", .Expr, false}}, {}, false, true},
	.Var         = {{{"type", .Type, true}, {"value", .Expr, true}}, {}, false, true},
	.Destructure = {{{"value", .Expr, false}}, {"name", .Binding, false}, true, false},
	.Binding     = {{}, {}, false, true},
	.Note        = {{}, {"arg", .Expr, false}, true, true},
	.Param       = {{{"type", .Type, true}, {"default", .Expr, true}}, {}, false, true},
	.Field       = {{{"type", .Type, false}, {"default", .Expr, true}}, {}, false, true},
	.Member      = {{{"value", .Expr, true}}, {}, false, true},
	.Block       = {{}, {"stmt", .Stmt, false}, true, false},
	.Assign      = {{{"target", .Expr, false}, {"value", .Expr, false}}, {}, false, false},
	.If          = {{{"init", .Simple, true}, {"cond", .Expr, false}, {"then", .Block, false}, {"else", .Else, true}}, {}, false, false},
	.When        = {{{"cond", .Expr, false}, {"then", .Block, false}, {"else", .Else, true}}, {}, false, false},
	.For         = {{{"cond", .Expr, true}, {"body", .Block, false}}, {}, false, false},
	.For_C       = {{{"init", .Simple, true}, {"cond", .Expr, true}, {"post", .Simple, true}, {"body", .Block, false}}, {}, false, false},
	.For_In      = {{{"items", .Expr, false}, {"body", .Block, false}, {"it", .Binding, true}, {"index", .Binding, true}}, {}, false, false},
	.Switch      = {{{"init", .Simple, true}, {"value", .Expr, true}}, {"case", .Case, false}, true, false},
	.Type_Switch = {{{"it", .Binding, false}, {"value", .Expr, false}}, {"case", .Case, false}, true, false},
	.Case        = {{{"body", .Block, false}}, {"match", .Expr, false}, true, false},
	.Return      = {{}, {"value", .Expr, false}, true, false},
	.Defer       = {{{"stmt", .Stmt, false}}, {}, false, false},
	.Using       = {{{"value", .Expr, false}}, {}, false, false},
	.Binary      = {{{"left", .Expr, false}, {"right", .Expr, false}}, {}, false, false},
	.Unary       = {{{"value", .Expr, false}}, {}, false, false},
	.Call        = {{{"callee", .Expr, false}}, {"arg", .Expr, false}, true, false},
	.Arg         = {{{"value", .Expr, false}}, {}, false, true},
	.Key_Value   = {{{"key", .Expr, false}, {"value", .Expr, false}}, {}, false, false},
	.Index       = {{{"value", .Expr, false}}, {"index", .Expr, false}, true, false},
	.Slice       = {{{"value", .Expr, false}, {"low", .Expr, true}, {"high", .Expr, true}}, {}, false, false},
	.Selector    = {{{"value", .Expr, false}}, {}, false, false},
	.Deref       = {{{"value", .Expr, false}}, {}, false, false},
	.Assert      = {{{"value", .Expr, false}, {"type", .Type, true}}, {}, false, false},
	.Compound    = {{{"type", .Type, true}}, {"element", .Expr, false}, true, false},
	.Ternary     = {{{"cond", .Expr, false}, {"then", .Expr, false}, {"else", .Expr, false}}, {}, false, false},
	.Or_Else     = {{{"value", .Expr, false}, {"else", .Expr, false}}, {}, false, false},
	.Or_Return   = {{{"value", .Expr, false}}, {}, false, false},
	.Or_Break    = {{{"value", .Expr, false}}, {}, false, false},
	.Or_Continue = {{{"value", .Expr, false}}, {}, false, false},
	.Cast        = {{{"type", .Type, true}, {"value", .Expr, false}}, {}, false, false},
	.Run         = {{{"value", .Expr, false}}, {}, false, false},
	.Tuple       = {{}, {"value", .Expr, false}, true, false},
	.Proc        = {{{"params", .Params, false}, {"results", .Params, false}, {"body", .Body, true}}, {}, false, false},
	.Params      = {{}, {"param", .Param, false}, true, false},
	.Struct      = {{}, {"field", .Field, false}, true, false},
	.Enum        = {{{"backing", .Type, true}}, {"member", .Member, false}, true, false},
	.Union       = {{}, {"variant", .Type, false}, true, false},
	.Pointer     = {{{"type", .Type, false}}, {}, false, false},
	.Multi_Pointer = {{{"type", .Type, false}}, {}, false, false},
	.Slice_Type  = {{{"type", .Type, false}}, {}, false, false},
	.Array       = {{{"length", .Expr, false}, {"type", .Type, false}}, {}, false, false},
	.Dyn_Array   = {{{"type", .Type, false}}, {}, false, false},
	.Map         = {{{"key", .Type, false}, {"value", .Type, false}}, {}, false, false},
	.Distinct    = {{{"type", .Type, false}}, {}, false, false},
	.Bit_Set     = {{{"of", .Expr, false}, {"backing", .Type, true}}, {}, false, false},
	.Poly        = {{{"specialization", .Type, true}}, {}, false, true},
	.Variadic    = {{{"type", .Type, false}}, {}, false, false},
}

is_type_kind :: proc(k: Kind) -> bool {
	#partial switch k {
	case .Struct ..= .Variadic, .Ident, .Ref, .Selector, .Call, .Proc: return true
	}
	return false
}
is_expr_kind :: proc(k: Kind) -> bool {
	#partial switch k {
	case .Ident ..= .Proc, .Struct ..= .Variadic: return true
	}
	return false
}

fits :: proc(k: Kind, cat: Cat) -> bool {
	if k == .Hole { return cat != .Note && cat != .Text && cat != .Params && cat != .Block && cat != .Body && cat != .Else && cat != .Case }
	switch cat {
	case .Decl:    return k == .Const || k == .Var || k == .Import || k == .Comment
	case .Stmt:
		#partial switch k {
		case .Const, .Var, .Destructure, .Comment, .Block ..= .Type_Switch, .Return ..= .Using,
		     .Call, .Or_Return, .Or_Break, .Or_Continue, .Or_Else, .Directive, .Ident, .Ref: return true
		}
	case .Simple:  return k == .Var || k == .Destructure || k == .Assign || k == .Call
	case .Block:   return k == .Block
	case .Body:    return k == .Block
	case .Else:    return k == .Block || k == .If || k == .When
	case .Expr:    return is_expr_kind(k) && k != .Params
	case .Type:    return is_type_kind(k)
	case .Param:   return k == .Param
	case .Params:  return k == .Params
	case .Field:   return k == .Field || k == .Comment
	case .Member:  return k == .Member || k == .Comment
	case .Binding: return k == .Binding
	case .Case:    return k == .Case
	case .Note:    return k == .Note
	case .Text:
	}
	return false
}

// ---------------------------------------------------------------------------
// Database

Change :: struct {
	id:     Id,
	before: Node, // kind == .Invalid means "did not exist"
	after:  Node,
}
Revision :: struct {
	seq:     u64,
	time:    i64, // unix seconds
	author:  string,
	label:   string,
	changes: []Change,
}

DB :: struct {
	arena:    virtual.Arena,
	alloc:    mem.Allocator,
	nodes:    [dynamic]Node, // index == id
	root:     Id,
	revision: u64,
	history:  [dynamic]Revision,
	cursor:   int, // history[:cursor] is applied, history[cursor:] can be redone
	spans:    [dynamic]Span, // where each node lives in the file, for the byte view
	sections: [dynamic]Section,
	path:     string,

	in_txn:   bool,
	dirty:    map[Id]Node,
	base_len: int,
	author:   string,
	label:    string,
}

db_create :: proc() -> ^DB {
	db := new(DB)
	_ = virtual.arena_init_growing(&db.arena, 1 * mem.Megabyte)
	db.alloc = virtual.arena_allocator(&db.arena)
	db.nodes = make([dynamic]Node, 1, 1024)
	return db
}

db_new_module :: proc() -> ^DB {
	db := db_create()
	begin(db, "grove", "create")
	db.root = add(db, .Module)
	commit(db)
	return db
}

db_destroy :: proc(db: ^DB) {
	if db == nil { return }
	delete(db.nodes)
	delete(db.history)
	delete(db.spans)
	delete(db.sections)
	delete(db.dirty)
	virtual.arena_destroy(&db.arena)
	free(db)
}

@(private = "file", thread_local)
invalid_node: Node

// Read access. Unknown ids give a zero node rather than a crash, because ids
// arrive from agents and from other processes.
get :: proc(db: ^DB, id: Id) -> ^Node {
	if id == NONE || int(id) >= len(db.nodes) {
		invalid_node = {}
		return &invalid_node
	}
	return &db.nodes[id]
}
alive :: proc(db: ^DB, id: Id) -> bool { return get(db, id).kind != .Invalid }

kid :: proc(db: ^DB, id: Id, i: int) -> Id {
	n := get(db, id)
	return n.kids[i] if i >= 0 && i < len(n.kids) else NONE
}

str :: proc(db: ^DB, s: string) -> string { return strings.clone(s, db.alloc) if s != "" else "" }

// ---------------------------------------------------------------------------
// Transactions. All writes go through `mut`, which records the old value once.

begin :: proc(db: ^DB, author, label: string) {
	assert(!db.in_txn)
	db.in_txn = true
	db.author = str(db, author)
	db.label = str(db, label)
	db.base_len = len(db.nodes)
	clear(&db.dirty)
}

mut :: proc(db: ^DB, id: Id) -> ^Node {
	assert(db.in_txn && id != NONE)
	n := &db.nodes[id]
	if id not_in db.dirty { db.dirty[id] = n^ }
	return n
}

add :: proc(db: ^DB, kind: Kind, name := "", text := "", kids: []Id = nil, flags: Flags = {}) -> Id {
	id := Id(len(db.nodes))
	append(&db.nodes, Node{})
	db.dirty[id] = Node{}
	n := &db.nodes[id]
	n^ = Node{id = id, kind = kind, flags = flags, name = str(db, name), text = str(db, text)}
	if len(kids) > 0 { set_kids(db, id, kids) }
	return id
}

set_kids :: proc(db: ^DB, id: Id, kids: []Id) {
	list := make([]Id, len(kids), db.alloc)
	copy(list, kids)
	mut(db, id).kids = list
	for k in kids { if get(db, k).parent != id { mut(db, k).parent = id } }
}
set_notes :: proc(db: ^DB, id: Id, notes: []Id) {
	list := make([]Id, len(notes), db.alloc)
	copy(list, notes)
	mut(db, id).notes = list
	for k in notes { if get(db, k).parent != id { mut(db, k).parent = id } }
}

rollback :: proc(db: ^DB) {
	assert(db.in_txn)
	for id, before in db.dirty { if int(id) < db.base_len { db.nodes[id] = before } }
	resize(&db.nodes, db.base_len)
	clear(&db.dirty)
	db.in_txn = false
}

HISTORY_LIMIT :: 2000

// Finish an edit. Nodes that fell out of the tree are deleted, dangling uses
// turn back into plain names, and the difference becomes one history entry.
commit :: proc(db: ^DB) -> bool {
	assert(db.in_txn)
	settle(db)
	changes := make([dynamic]Change, 0, len(db.dirty), context.temp_allocator)
	for id, before in db.dirty {
		after := db.nodes[id]
		if !node_equal(before, after) { append(&changes, Change{id, before, after}) }
	}
	db.in_txn = false
	clear(&db.dirty)
	if len(changes) == 0 { return false }
	sort_changes(changes[:])
	list := make([]Change, len(changes), db.alloc)
	copy(list, changes[:])
	db.revision += 1
	resize(&db.history, db.cursor)
	append(&db.history, Revision{db.revision, now_unix(), db.author, db.label, list})
	if len(db.history) > HISTORY_LIMIT { ordered_remove(&db.history, 0) }
	db.cursor = len(db.history)
	return true
}

node_equal :: proc(a, b: Node) -> bool {
	if a.kind == .Invalid && b.kind == .Invalid { return true }
	if a.kind != b.kind || a.parent != b.parent || a.flags != b.flags || a.ref != b.ref ||
	   a.name != b.name || a.text != b.text || len(a.kids) != len(b.kids) || len(a.notes) != len(b.notes) {
		return false
	}
	for k, i in a.kids { if k != b.kids[i] { return false } }
	for k, i in a.notes { if k != b.notes[i] { return false } }
	return true
}

settle :: proc(db: ^DB) {
	for _ in 0 ..< 4 {
		sweep(db)
		if !resolve_all(db) { break }
	}
}

sweep :: proc(db: ^DB) {
	seen := make([]bool, len(db.nodes), context.temp_allocator)
	mark :: proc(db: ^DB, seen: []bool, id: Id) {
		if id == NONE || seen[id] { return }
		seen[id] = true
		n := db.nodes[id]
		for k in n.kids { mark(db, seen, k) }
		for k in n.notes { mark(db, seen, k) }
	}
	mark(db, seen, db.root)
	for i in 1 ..< len(db.nodes) {
		if !seen[i] || db.nodes[i].kind == .Invalid || db.nodes[i].ref == NONE { continue }
		target := db.nodes[i].ref
		if int(target) < len(db.nodes) && seen[target] && db.nodes[target].kind != .Invalid { continue }
		label := get(db, target).name
		n := mut(db, Id(i))
		if label != "" { n.text = label }
		n.ref = NONE
		if n.kind == .Ref { n.kind = .Ident }
	}
	for i in 1 ..< len(db.nodes) {
		if !seen[i] && db.nodes[i].kind != .Invalid { mut(db, Id(i))^ = Node{} }
	}
}

undo :: proc(db: ^DB) -> (rev: Revision, ok: bool) {
	if db.cursor <= 0 || db.in_txn { return }
	db.cursor -= 1
	rev = db.history[db.cursor]
	for c in rev.changes { db.nodes[c.id] = c.before }
	db.revision += 1
	return rev, true
}
redo :: proc(db: ^DB) -> (rev: Revision, ok: bool) {
	if db.cursor >= len(db.history) || db.in_txn { return }
	rev = db.history[db.cursor]
	db.cursor += 1
	for c in rev.changes { db.nodes[c.id] = c.after }
	db.revision += 1
	return rev, true
}

// ---------------------------------------------------------------------------
// Navigation

// Index of `id` in its parent, and whether it is in the notes list.
position :: proc(db: ^DB, id: Id) -> (index: int, in_notes: bool, ok: bool) {
	p := get(db, get(db, id).parent)
	for k, i in p.kids { if k == id { return i, false, true } }
	for k, i in p.notes { if k == id { return i, true, true } }
	return -1, false, false
}

slot_at :: proc(db: ^DB, parent: Id, index: int) -> (slot: Slot, fixed: bool, ok: bool) {
	shape := SHAPES[get(db, parent).kind]
	if index >= 0 && index < len(shape.fixed) { return shape.fixed[index], true, true }
	if shape.has_rest { return shape.rest, false, true }
	return {}, false, false
}
slot_of :: proc(db: ^DB, id: Id) -> (slot: Slot, fixed: bool, ok: bool) {
	i, in_notes := position(db, id) or_return
	if in_notes { return Slot{"note", .Note, false}, false, true }
	return slot_at(db, get(db, id).parent, i)
}

is_within :: proc(db: ^DB, id, ancestor: Id) -> bool {
	for at := id; at != NONE; at = get(db, at).parent { if at == ancestor { return true } }
	return false
}

// The top-level declaration that contains `id`.
decl_of :: proc(db: ^DB, id: Id) -> Id {
	at := id
	for at != NONE && get(db, at).parent != db.root { at = get(db, at).parent }
	return at
}

find_note :: proc(db: ^DB, id: Id, name: string) -> Id {
	for n in get(db, id).notes { if get(db, n).name == name { return n } }
	return NONE
}

find_decl :: proc(db: ^DB, name: string) -> Id {
	for k in get(db, db.root).kids { if get(db, k).name == name && get(db, k).kind != .Comment { return k } }
	return NONE
}

// Every node below and including `id`, parents first.
collect :: proc(db: ^DB, id: Id, out: ^[dynamic]Id) {
	if id == NONE { return }
	append(out, id)
	for k in get(db, id).notes { collect(db, k, out) }
	for k in get(db, id).kids { collect(db, k, out) }
}

users_of :: proc(db: ^DB, id: Id, allocator := context.temp_allocator) -> []Id {
	out := make([dynamic]Id, allocator)
	for n in db.nodes { if n.kind != .Invalid && n.ref == id { append(&out, n.id) } }
	return out[:]
}

label_of :: proc(db: ^DB, id: Id) -> string {
	n := get(db, id)
	if n.ref != NONE { return get(db, n.ref).name }
	return n.name if n.name != "" else n.text
}
