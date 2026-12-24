package grove

import "core:fmt"
import "core:strings"
import "core:testing"

SAMPLE :: `import "core:fmt"
import "gfx"

// How fast things go.
@tweak(0, 10)
SPEED : f32 : 3.5

TABLE :: #run make_table()

Kind :: enum u8 {
    Rock,
    Paper = 4,
}

Shape :: union {int, ^Enemy}

Enemy :: struct {
    pos: [2]f32,
    using base: Base,
    // hit points
    hp: int = 100,
    kind: Kind,
    tags: map[string][dynamic]int,
}

Base :: struct {
    id: int,
    scale: f32 = 1,
}

make_table :: proc() -> [4]f32 {
    out: [4]f32
    for &out {
        it = f32(it_index) * 0.5
    }
    return out
}

swap :: proc(a: $T, b: T) -> (x: T, y: T) {
    return b, a
}

update :: proc(enemies: []Enemy, dt: f32 = 0.1, args: ..any) -> bool {
    enemies := enemies
    for e, i in enemies {
        if e.hp <= 0 && !(i == 2 || i == 3) {
            continue
        } else if n := len(enemies); n > 3 {
            break
        } else {
            fmt.println("hi", e.pos.x, args = nil)
        }
    }
    #reverse for x in enemies {
        x.hp -= 1
    }
    for i := 0; i < 10; i += 1 {
        #partial switch enemies[i].kind {
        case .Rock, .Paper:
            enemies[i].hp = -(-3) - (4 - 5)
        case:
            defer fmt.println("x")
        }
    }
    a, b := swap(1, 2)
    a, b = b, a
    s: Shape = 3
    switch v in s {
    case int:
        fmt.println(v)
    case ^Enemy:
        v^.hp = v.hp if v.hp > 3 else 7
    }
    p := &enemies[0]
    q := cast(f32)p.hp + transmute(f32)u32(3)
    r := s.(int) or_else 4
    e := Enemy{pos = {1, 2}, kind = .Rock}
    f := proc(x: int) -> int {
        return x * 2
    }
    g := enemies[1:]
    return a <= b
}
`

@(private = "file")
expect_same :: proc(t: ^testing.T, a, b: string, loc := #caller_location) {
	if a == b { testing.expect(t, true); return }
	la, lb := strings.split_lines(a, context.temp_allocator), strings.split_lines(b, context.temp_allocator)
	for i in 0 ..< max(len(la), len(lb)) {
		x := la[i] if i < len(la) else "<end>"
		y := lb[i] if i < len(lb) else "<end>"
		if x != y { testing.expectf(t, false, "line %d:\n  %q\n  %q", i + 1, x, y, loc = loc); return }
	}
}
@(private = "file")
sample :: proc(t: ^testing.T) -> ^DB {
	db := db_new_module()
	begin(db, "test", "define")
	_, e := define(db, SAMPLE)
	testing.expect_value(t, e, "")
	commit(db)
	testing.expect_value(t, verify(db), "")
	return db
}
@(private = "file")
text :: proc(db: ^DB) -> string { return source_of(db, db.root) }

@(private = "file")
blame_line :: proc(s, err: string) -> string {
	n := 0
	for c in err { if c < '0' || c > '9' { break }; n = n * 10 + int(c - '0') }
	l := strings.split_lines(s, context.temp_allocator)
	return l[n - 1] if n > 0 && n <= len(l) else ""
}

@(test)
round_trip_text :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	expect_same(t, strings.trim_space(SAMPLE), text(db))
	// parse(print(tree)) prints the same again
	db2 := db_new_module(); defer db_destroy(db2)
	begin(db2, "test", "define")
	_, e := define(db2, text(db))
	testing.expect_value(t, e, "")
	commit(db2)
	expect_same(t, text(db), text(db2))
}

@(test)
round_trip_binary :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	bytes := encode(db); defer delete(bytes)
	db2, e := decode(bytes)
	testing.expect_value(t, e, "")
	defer db_destroy(db2)
	expect_same(t, text(db), text(db2))
	again := encode(db2); defer delete(again)
	testing.expect(t, string(bytes) == string(again), "encoding is deterministic")
	testing.expect_value(t, len(db2.history), len(db.history))
}

@(test)
corrupt_files_are_rejected :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	bytes := encode(db); defer delete(bytes)
	for i := 0; i < len(bytes); i += 7 {
		old := bytes[i]
		bytes[i] ~= 0x55
		d, e := decode(bytes)
		testing.expectf(t, e != "" && d == nil, "flipping byte %d went unnoticed", i)
		bytes[i] = old
		d, e = decode(bytes[:i])
		testing.expectf(t, e != "" && d == nil, "truncation at %d went unnoticed", i)
		free_all(context.temp_allocator)
	}
}

@(test)
names_are_bound :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	for p in problems(db) { testing.expectf(t, false, "#%d %s: %s", p.node, flat_of(db, p.node), p.message) }
	hp := field_of(db, get(db, find_decl(db, "Enemy")).kids[1], "hp")
	testing.expect(t, hp != NONE)
	uses := len(users_of(db, hp))
	testing.expect_value(t, uses, 7)
	begin(db, "test", "rename")
	_, e := apply(db, Op{kind = .Rename, target = hp, source = "health"})
	testing.expect_value(t, e, "")
	commit(db)
	testing.expect(t, !strings.contains(text(db), ".hp"))
	testing.expect_value(t, len(db.history[len(db.history) - 1].changes), 1) // a rename touches one node
	rock := member_of(db, get(db, find_decl(db, "Kind")).kids[1], "Rock")
	testing.expect_value(t, len(users_of(db, rock)), 2)
}

@(test)
undo_and_redo :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	before := text(db)
	begin(db, "test", "delete")
	_, e := apply(db, Op{kind = .Delete, target = find_decl(db, "Base")})
	testing.expect_value(t, e, "")
	commit(db)
	testing.expect_value(t, verify(db), "")
	after := text(db)
	testing.expect(t, before != after)
	undo(db)
	expect_same(t, before, text(db))
	testing.expect_value(t, verify(db), "")
	redo(db)
	expect_same(t, after, text(db))
}

@(test)
failed_edits_change_nothing :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	before := encode(db); defer delete(before)
	target := find_decl(db, "SPEED")
	bad := []Op{
		{kind = .Replace, target = target, source = "x :: ("},
		{kind = .Replace, target = kid(db, target, 1), source = "if x {}"},
		{kind = .Rename, target = target, source = "Enemy"},
		{kind = .Rename, target = target, source = "for"},
		{kind = .Rename, target = target, source = "a b"},
		{kind = .Insert, target = target, source = "x := 1"},
		{kind = .Move, target = find_decl(db, "update"), dest = kid(db, kid(db, find_decl(db, "update"), 1), 2)},
		{kind = .Replace, target = 99999, source = "1"},
		{kind = .Delete, target = db.root},
	}
	for op in bad {
		begin(db, "test", "bad")
		_, e := apply(db, op)
		testing.expectf(t, e != "", "%v should fail", op)
		rollback(db)
	}
	after := encode(db); defer delete(after)
	testing.expect(t, string(before) == string(after))
}

@(test)
redefinition_keeps_ids :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	enemy := find_decl(db, "Enemy")
	strukt := get(db, enemy).kids[1]
	pos, hp := field_of(db, strukt, "pos"), field_of(db, strukt, "hp")
	begin(db, "test", "define")
	_, e := define(db, "Enemy :: struct {\n speed: f32,\n hp: int = 50,\n pos: [2]f32,\n using base: Base, kind: Kind,\n}")
	testing.expect_value(t, e, "")
	commit(db)
	testing.expect_value(t, verify(db), "")
	testing.expect_value(t, find_decl(db, "Enemy"), enemy)
	strukt = get(db, enemy).kids[1]
	testing.expect_value(t, field_of(db, strukt, "pos"), pos)
	testing.expect_value(t, field_of(db, strukt, "hp"), hp)
}

// The promise made to decision models: no listed action is ever refused, and
// none leaves a malformed tree or a tree that does not survive the disk.
@(test)
every_legal_action_is_legal :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	tried := 0
	list := make([dynamic]Id); defer delete(list)
	collect(db, db.root, &list)
	for id in list {
		for a in legal_actions(db, id) {
			begin(db, "test", a.label)
			_, e := apply(db, a.op)
			testing.expectf(t, e == "", "%s on #%d (%v `%s`): %s", a.label, id, get(db, id).kind, flat_of(db, id), e)
			if e == "" {
				settle(db)
				v := verify(db)
				testing.expectf(t, v == "", "%s on #%d (%v `%s`): %s", a.label, id, get(db, id).kind, flat_of(db, id), v)
				s := text(db)
				tried += 1
				if tried % 3 == 0 {
					d2 := db_new_module()
					begin(d2, "t", "t")
					_, e2 := parse_source(d2, s, .Decl)
					testing.expectf(t, e2 == "", "%s on #%d (%v) prints unparsable text: %s\n%s", a.label, id, get(db, id).kind, e2, blame_line(s, e2))
					rollback(d2)
					db_destroy(d2)
				}
			}
			rollback(db)
		}
		free_all(context.temp_allocator)
	}
	fmt.println("legal actions tried:", tried)
	testing.expect(t, tried > 3000)
}

@(test)
lowering_removes_extensions :: proc(t: ^testing.T) {
	db := sample(t); defer db_destroy(db)
	baked: map[Id]string; defer delete(baked)
	for n in db.nodes { if n.kind == .Run { baked[n.id] = "[4]f32{0, 0.5, 1, 1.5}" } }
	l := lower_program(db, baked)
	testing.expect(t, strings.contains(l.main, "TABLE: "))
	testing.expect(t, strings.contains(l.main, "for &it, it_index in out"))
	testing.expect(t, strings.contains(l.main, "hp: int,"))
	testing.expect(t, strings.contains(l.main, "kind = .Rock, base = Base{scale = 1}, hp = 100}"))
	testing.expect(t, !strings.contains(l.main, "@tweak"))
}

// Layout is stored in the tree but means nothing: every arrangement must read
// back as the same program and compile to the same bytes.
@(test)
layout_never_changes_meaning :: proc(t: ^testing.T) {
	db := sample(t)
	defer db_destroy(db)
	hash_before, lowered := content_hash(db), lowered_text(db)
	want := plain_text(db)
	ids := make([dynamic]Id, context.temp_allocator)
	collect(db, db.root, &ids)
	tried := 0
	for source in ([]string{"stack", "flatten"}) {
		for id in ids {
			if layout_target(db, id) != id { continue }
			begin(db, "test", "layout")
			_, err := apply(db, Op{kind = .Set_Flag, target = id, source = source})
			if err != "" { rollback(db); continue }
			commit(db)
			tried += 1
			testing.expect_value(t, content_hash(db), hash_before)
		}
		testing.expect_value(t, lowered_text(db), lowered)
		again := db_new_module()
		defer db_destroy(again)
		begin(again, "test", "reparse")
		_, err := define(again, source_of(db, db.root))
		testing.expectf(t, err == "", "%s layout does not parse: %s\n%s", source, err, source_of(db, db.root))
		commit(again)
		testing.expect_value(t, plain_text(again), want)
	}
	testing.expectf(t, tried > 40, "only %d layouts tried", tried)

	// Each style shows every node that the first one shows.
	base := view_make(db, false, context.temp_allocator)
	print_module(&base)
	for style in Style {
		v := view_make(db, false, context.temp_allocator)
		v.style = style
		print_module(&v)
		for id in base.extents { _, ok := v.extents[id]; testing.expectf(t, ok, "%v hides #%d %v", style, id, get(db, id).kind) }
	}
}
@(private = "file")
plain_text :: proc(db: ^DB) -> string {
	v := view_make(db, false, context.temp_allocator)
	v.plain = true
	print_module(&v)
	return view_text(&v, context.temp_allocator)
}
@(private = "file")
lowered_text :: proc(db: ^DB) -> string {
	v := view_make(db, true, context.temp_allocator)
	print_module(&v)
	return view_text(&v, context.temp_allocator)
}
