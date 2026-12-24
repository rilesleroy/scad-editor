package grove

// The visual editor. It holds no private copy of anything: every edit is a
// transaction on the .grove file, and changes made by agents arrive through the
// same file.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:sync"
import "core:unicode/utf8"
import gfx "../runtime/gfx"
import rl "vendor:raylib"

ME :: "you"

Mode :: enum { None, Replace, After, Before, Inside, Rename, Note, Palette, Comment }
Tab  :: enum { Problems, History, Console, Bytes, Odin }
Side :: enum { Outline, Tree }

Job :: struct {
	bytes:  []u8,
	path:   string,
	result: Build,
	done:   bool,
	thread: ^thread.Thread,
}

Choice :: struct { label, detail, insert: string, action: int }

Editor :: struct {
	path:       string,
	db:         ^DB,
	view:       View,
	view_arena: virtual.Arena,
	style:      Style,
	keys:       []u64, // per piece: which token of which node it is
	pos:        []Vec, // per piece: where it is drawn now, in columns and rows
	alpha:      []f32,
	sel_box:    Rect,  // drawn selection, relative to the top left of the code
	line_h:     f32,
	drawn_at:   f64,   // when the view was last rebuilt
	arena:      virtual.Arena, // problems and completions
	bytes:      []u8, // the file as it is on disk, for the byte view
	sel:        Id,
	hover:      Id,
	pointing:   bool, // the mouse, not the keyboard, was used last
	reveal:     bool,

	mode:       Mode,
	input:      Field,
	choices:    [dynamic]Choice,
	choice:     int,
	chosen:     bool, // the person moved in the list, so Enter takes the entry
	error:      string,
	error_until: f64,
	search:     Field,

	job:        ^Job,
	built:      Build,
	built_db:   ^DB, // the tree `built` describes
	stale:      bool,
	player:     Player,
	fault:      [dynamic]Problem, // a crash of the running program
	problems:   []Problem,
	paused:     bool,
	play_focus: bool,
	reloads:    int,
	loaded:     u64, // hash of the build that is running
	reload_at:  f64,

	flash:      map[Id]f64, // nodes changed by someone else, and when
	notice:     string,
	notice_at:  f64,
	tweaking:   Id,
	tweak:      f64,
	settled:    Id, // a slider that was let go this frame
	settled_to: f64,

	left, right, bottom: f32,
	tab:        Tab,
	side:       Side,
	checked_at: f64,
	uses_at:    int,
	found:      bool, // the search was answered this frame
	outline_goal: Id,
}
ed: Editor

editor_main :: proc(path: string, shot := "", frames := 0, script := "") -> int {
	if !os.exists(path) {
		if e := create_project(path); e != "" { fmt.eprintln(e); return 1 }
	}
	ed.path = path
	ed.left, ed.right, ed.bottom = 250, 420, 190
	ed.line_h = LINE_H
	if !reload() { return 1 }
	rl.SetTraceLogLevel(.WARNING)
	rl.SetConfigFlags({.WINDOW_HIGHDPI, .WINDOW_RESIZABLE, .MSAA_4X_HINT, .VSYNC_HINT})
	rl.InitWindow(1440, 900, strings.clone_to_cstring(fmt.tprintf("%s — grove", os.base(path))))
	if !rl.IsWindowReady() {
		fmt.eprintln("grove: could not open a window; this machine offers no display with OpenGL 3.3.")
		fmt.eprintln("The commands that need no window still work: see grove help.")
		return 1
	}
	defer rl.CloseWindow()
	rl.SetWindowMinSize(900, 560)
	rl.SetExitKey(.KEY_NULL)
	rl.SetTargetFPS(60)
	ui_init()
	ok: bool
	ed.player, ok = player_open(path, "editor")
	if !ok { say("cannot create shared memory; the program will not run") }
	defer player_close(&ed.player)
	ed.stale = true
	ed.reveal = true

	for n := 0; !rl.WindowShouldClose(); n += 1 {
		if ed.checked_at + 0.15 < rl.GetTime() { ed.checked_at = rl.GetTime(); watch_file() }
		pump_builds()
		rl.BeginDrawing()
		rl.ClearBackground(BLACK)
		ui_begin()
		frame()
		ui_end()
		if shot != "" && n >= frames {
			img := rl.LoadImageFromScreen()
			rl.EndDrawing()
			rl.ExportImage(img, strings.clone_to_cstring(shot, context.temp_allocator))
			return 0
		}
		rl.EndDrawing()
		free_all(context.temp_allocator)
	}
	return 0
}

first_decl :: proc() -> Id {
	for k in get(ed.db, ed.db.root).kids { if find_note(ed.db, k, "frame") != NONE { return k } }
	kids := get(ed.db, ed.db.root).kids
	return kids[0] if len(kids) > 0 else ed.db.root
}

say :: proc(format: string, args: ..any) {
	delete(ed.error)
	ed.error = fmt.aprintf(format, ..args)
	ed.error_until = rl.GetTime() + 5
}

// ---------------------------------------------------------------------------
// Keeping up with the file

adopt_db :: proc(db: ^DB) {
	if ed.db != nil && ed.db != ed.built_db { db_destroy(ed.db) }
	ed.db = db
	delete(ed.bytes)
	ed.bytes, _ = os.read_entire_file(ed.path, context.allocator)
	virtual.arena_destroy(&ed.arena)
	_ = virtual.arena_init_growing(&ed.arena)
	rebuild_view()
	ed.stale = true
	refresh_problems()
	clear(&ed.choices) // they pointed into the tree that was just replaced
	if ed.mode != .None && alive(db, ed.sel) { complete() }
}
// Project the tree again. Each token is recognised by its node, so after an
// edit, a change of layout or a change of style it glides to its new place.
rebuild_view :: proc() {
	Was :: struct { pos: Vec, alpha: f32 }
	was := make(map[u64]Was, len(ed.keys) * 2, context.temp_allocator)
	for k, i in ed.keys { was[k] = {ed.pos[i], ed.alpha[i]} }
	first := len(ed.keys) == 0
	virtual.arena_destroy(&ed.view_arena)
	_ = virtual.arena_init_growing(&ed.view_arena)
	alloc := virtual.arena_allocator(&ed.view_arena)
	ed.view = view_make(ed.db, false, alloc)
	ed.view.style = ed.style
	ed.view.hints = true
	print_module(&ed.view)
	v := &ed.view
	ed.keys, ed.pos, ed.alpha = make([]u64, len(v.pieces), alloc), make([]Vec, len(v.pieces), alloc), make([]f32, len(v.pieces), alloc)
	seen := make(map[u64]u64, len(v.pieces) * 2, context.temp_allocator)
	for p, i in v.pieces {
		k := hash.fnv64a(transmute([]u8)strings.trim_space(p.text)) ~ (u64(p.node) * 0x9E3779B97F4A7C15)
		n := seen[k]
		seen[k] = n + 1
		k += n * 0xD6E8FEB86659FD93
		ed.keys[i] = k
		ed.pos[i], ed.alpha[i] = {f32(p.col), f32(p.line)}, 1 if first else 0
		if w, ok := was[k]; ok { ed.pos[i], ed.alpha[i] = w.pos, w.alpha }
	}
	ed.drawn_at = rl.GetTime() if rl.IsWindowReady() else 0
}
set_style :: proc(s: Style) {
	if ed.style == s { return }
	ed.style = s
	rebuild_view()
	ed.reveal = true
}

refresh_problems :: proc() {
	out := make([dynamic]Problem, virtual.arena_allocator(&ed.arena))
	append(&out, ..problems(ed.db, virtual.arena_allocator(&ed.arena)))
	for p in ed.built.problems { if p.origin != "tree" && (p.node == NONE || alive(ed.db, p.node)) { append(&out, p) } }
	for p in ed.fault { if p.node == NONE || alive(ed.db, p.node) { append(&out, p) } }
	ed.problems = out[:]
}

reload :: proc() -> bool {
	db, err := load(ed.path)
	if err != "" { if ed.db == nil { fmt.eprintln(err) } else { say("%s", err) }; return false }
	// If the selected node is gone, fall back to the closest ancestor that is left.
	keep := ed.sel
	for ed.db != nil && keep != NONE && !alive(db, keep) { keep = get(ed.db, keep).parent }
	moved := keep != ed.sel
	adopt_db(db)
	ed.sel = keep if keep != NONE && keep != db.root else first_decl()
	if moved && ed.mode != .None { close_popup(); say("that node was just removed") }
	return true
}

watch_file :: proc() {
	rev, ok := peek_revision(ed.path)
	if !ok || rev == ed.db.revision { return }
	seen := ed.db.revision
	if !reload() { return }
	for r in ed.db.history[:ed.db.cursor] {
		if r.seq <= seen || r.author == ME { continue }
		for c in r.changes { if alive(ed.db, c.id) { ed.flash[c.id] = rl.GetTime() } }
		delete(ed.notice)
		ed.notice = fmt.aprintf("%s: %s", r.author, r.label)
		ed.notice_at = rl.GetTime()
	}
}

// One edit by the person at the keyboard.
do_op :: proc(op: Op, label: string) -> bool { return do_ops({op}, label) }
do_ops :: proc(ops: []Op, label: string) -> bool {
	Args :: struct { ops: []Op, focus: Id }
	a := Args{ops = ops}
	db, _, err := transact(ed.path, ME, label, 0, &a, proc(db: ^DB, data: rawptr) -> string {
		a := cast(^Args)data
		for op in a.ops {
			focus, e := apply(db, op)
			if e != "" { return e }
			a.focus = focus
		}
		return ""
	})
	if err != "" { say("%s", err); db_destroy(db); return false }
	db_destroy(db)
	if !reload() { return false }
	if alive(ed.db, a.focus) { ed.sel = a.focus }
	ed.reveal = true
	return true
}
travel :: proc(forward: bool) {
	db, revs, err := time_travel(ed.path, 1, forward)
	if err != "" { say("%s", err); db_destroy(db); return }
	say("%s: %s (%s)", "Redid" if forward else "Undid", revs[0].label, revs[0].author)
	at := NONE
	for c in revs[0].changes { if alive(db, c.id) && get(db, c.id).kind != .Module { at = c.id; break } }
	db_destroy(db)
	if !reload() { return }
	if alive(ed.db, at) { ed.sel = at }
	ed.reveal = true
}

// ---------------------------------------------------------------------------
// Building in the background, hot reload, crashes

pump_builds :: proc() {
	if ed.job != nil && sync.atomic_load(&ed.job.done) {
		j := ed.job
		thread.join(j.thread)
		thread.destroy(j.thread)
		delete(j.bytes)
		ed.built = j.result
		ed.job = nil
		free(j)
		if ed.built.ok {
			clear(&ed.fault)
			if ed.built.playable {
				was := ed.player.running
				same := was && ed.loaded == ed.built.hash // only the layout changed, or nothing
				if !same && player_load(&ed.player, ed.built.lib) { ed.loaded = ed.built.hash }
				if !same && was { ed.reloads += 1; ed.reload_at = rl.GetTime() }
			}
		}
		refresh_problems()
	}
	if ed.job == nil && ed.stale {
		ed.stale = false
		j := new(Job)
		j.bytes = encode(ed.db)
		j.path = ed.path
		ed.job = j
		j.thread = thread.create_and_start_with_poly_data(j, proc(j: ^Job) {
			db, err := decode(j.bytes)
			if err == "" {
				db.path = str(db, j.path)
				j.result = build(db)
				db_destroy(db)
			}
			free_all(context.temp_allocator)
			sync.atomic_store(&j.done, true)
		})
	}
	if ed.player.running && !player_alive(&ed.player) {
		append(&ed.fault, crash_problem(player_log(&ed.player), ed.built.marks, "runtime"))
		refresh_problems()
		ed.tab = .Problems
		if p := ed.fault[len(ed.fault) - 1]; alive(ed.db, p.node) && ed.mode == .None { ed.sel = p.node; ed.reveal = true }
	}
}

restart :: proc() {
	if !ed.player.running && ed.built.ok && ed.built.playable { clear(&ed.fault); player_load(&ed.player, ed.built.lib); refresh_problems() }
	player_reset(&ed.player)
	ed.paused = false
}

// ---------------------------------------------------------------------------
// Layout

HEAD :: f32(34) // the path above the code

frame :: proc() {
	w, h := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
	ui.modal = {}
	if d := rl.GetMouseDelta(); d.x != 0 || d.y != 0 || rl.IsMouseButtonPressed(.LEFT) { ed.pointing = true } else if rl.GetKeyPressed() != .KEY_NULL { ed.pointing = false }
	if ed.mode != .None { ui.modal = popup_rect(w, h) }
	TOP, HINTS :: f32(40), f32(33)
	splitter("left", {ed.left, TOP, 1, h - TOP - HINTS}, &ed.left, true, 1, 160, w * 0.35)
	splitter("right", {w - ed.right, TOP, 1, h - TOP - HINTS}, &ed.right, true, -1, 260, w * 0.5)
	splitter("bottom", {ed.left + 1, h - HINTS - ed.bottom, w - ed.left - ed.right - 2, 1}, &ed.bottom, false, -1, 60, h * 0.6)

	top_bar({0, 0, w, TOP})
	side_panel({0, TOP, ed.left, h - TOP - HINTS})
	mid := Rect{ed.left + 1, TOP, w - ed.left - ed.right - 2, h - TOP - HINTS - ed.bottom}
	crumbs({mid.x, mid.y, mid.width, HEAD})
	code_panel({mid.x, mid.y + HEAD, mid.width, mid.height - HEAD})
	bottom_panel({mid.x, mid.y + mid.height + 1, mid.width, ed.bottom - 1})
	px := w - ed.right + 1
	ph := min((ed.right - 1) * 600 / 960 + 46, (h - TOP) * 0.62)
	program_panel({px, TOP, ed.right - 1, ph})
	inspector({px, TOP + ph, ed.right - 1, h - TOP - HINTS - ph})
	hint_bar({0, h - HINTS, w, HINTS})
	if ed.mode != .None { popup() } else { keys() }
	if id := ed.settled; id != NONE {
		ed.settled = NONE
		if keep := ed.sel; alive(ed.db, id) {
			do_op(Op{kind = .Replace, target = kid(ed.db, id, 1), source = fmt.tprintf("%v", f32(ed.settled_to))}, fmt.tprintf("tweak %s", get(ed.db, id).name))
			if alive(ed.db, keep) { ed.sel = keep }
			ed.reveal = false
		}
	}
}

top_bar :: proc(r: Rect) {
	box({r.x, r.y + r.height - 1, r.width, 1}, LINE)
	B :: f32(23)
	y := r.y + 8
	x := r.x + 10
	name := fmt.tprintf("%s  r%d", strings.trim_suffix(os.base(ed.path), ".grove"), ed.db.revision)
	nw := text_width(name, SMALL) + 20
	cell({x, y, nw, B}, EDGE)
	draw_text(name, {x + 10, y + 5}, TEXT, SMALL)
	x += nw
	if button("Undo", {x, y, 52, B}, enabled = ed.db.cursor > 0) { travel(false) }
	if button("Redo", {x + 52, y, 52, B}, enabled = ed.db.cursor < len(ed.db.history)) { travel(true) }
	x += 120

	// The same tree, drawn four ways.
	for s in Style {
		label := STYLE_NAMES[s]
		w := text_width(label, SMALL) + 20
		if button(label, {x, y, w, B}, ed.style == s) { set_style(s) }
		x += w
	}
	x += 18

	// One honest line about what is running.
	holes, errors := 0, 0
	for p in ed.problems { if p.severity == .Error { errors += 1 }; if p.severity == .Hole { holes += 1 } }
	color, status := LIME, ""
	last := ", running the last good build" if ed.player.running else ""
	switch {
	case len(ed.fault) > 0: color, status = RED, "program crashed; fix it or restart"
	case errors > 0: color, status = RED, fmt.tprintf("%d error%s%s", errors, "" if errors == 1 else "s", last)
	case holes > 0: color, status = YELLOW, fmt.tprintf("%d hole%s left%s", holes, "" if holes == 1 else "s", last)
	case ed.job != nil: color, status = DIM, "building"
	case ed.built.ok: status = fmt.tprintf("built in %.0f ms", ed.built.millis)
	case: color, status = DIM, "not built"
	}
	box({x, y + 8, 8, 8}, color)
	x += 16
	x += draw_text(status, {x, y + 5}, TEXT, SMALL) + 20
	if ed.reloads > 0 && rl.GetTime() - ed.reload_at < 4 {
		s := ed.player.shared
		draw_text(fmt.tprintf("hot reloaded, %d fields kept%s", s.kept, fmt.tprintf(", %d reset", s.dropped) if s.dropped > 0 else ""), {x, y + 5}, fade(LIME, f32(4 - (rl.GetTime() - ed.reload_at))), SMALL)
	}
	if ed.notice != "" && rl.GetTime() - ed.notice_at < 8 {
		s := fit(ed.notice, 400, SMALL)
		a := f32(min(1, 8 - (rl.GetTime() - ed.notice_at)))
		tw := text_width(s, SMALL)
		nr := Rect{r.width - tw - 32, y, tw + 22, B}
		box(nr, fade(BLACK, a))
		cell(nr, fade(AGENT, a))
		draw_text(s, {nr.x + 11, y + 5}, fade(AGENT, a), SMALL)
	}
}

@(rodata)
STYLE_NAMES := [Style]string{.Odin = "Odin", .Bare = "Bare", .C = "C", .Nodes = "Nodes"}

decl_mark :: proc(db: ^DB, id: Id) -> (string, Col) {
	n := get(db, id)
	#partial switch n.kind {
	case .Import: return "import", CLASS_COLORS[.Package]
	case .Var: return "var", CLASS_COLORS[.Name]
	case .Const:
		#partial switch get(db, n.kids[1]).kind {
		case .Proc: return "proc", CLASS_COLORS[.Proc]
		case .Struct: return "struct", CLASS_COLORS[.Type]
		case .Enum: return "enum", CLASS_COLORS[.Type]
		case .Union: return "union", CLASS_COLORS[.Type]
		}
		return "const", CLASS_COLORS[.Number]
	}
	return "", DIM
}

side_panel :: proc(r: Rect) {
	half := (r.width - 16) / 2
	if button("Outline", {r.x + 8, r.y + 8, half, 24}, ed.side == .Outline) { ed.side = .Outline }
	if button("Tree", {r.x + 8 + half, r.y + 8, half, 24}, ed.side == .Tree) { ed.side = .Tree }
	db := ed.db
	top := r.y + 40
	if ed.side == .Outline {
		sr := Rect{r.x + 8, top, r.width - 16, 26}
		id := uid("search")
		if _, c := press(id, sr); c { ui.focus = id }
		if rl.IsMouseButtonPressed(.LEFT) && !hovering(sr) && ui.focus == id { ui.focus = 0 }
		cell(sr, YELLOW if ui.focus == id else LINE)
		field_draw(&ed.search, sr, "find", ui.focus == id)
		top += 36
	}
	list := Rect{r.x, top, r.width, r.y + r.height - top}
	push_clip(list)
	defer pop_clip()
	if ed.side == .Outline {
		needle := field_str(&ed.search)
		shown := make([dynamic]Id, context.temp_allocator)
		for k in get(db, db.root).kids {
			n := get(db, k)
			if n.kind == .Comment || n.kind == .Hole { continue }
			if !matches(n.name, needle) { continue }
			append(&shown, k)
		}
		if ui.focus == uid("search") && rl.IsKeyPressed(.ENTER) && len(shown) > 0 { select(shown[0]); field_set(&ed.search, ""); ed.found = true }
		sid := uid("outline")
		off := scroll_region(sid, list, f32(len(shown)) * ROW + 12)
		here := decl_of(db, ed.sel)
		for k, i in shown {
			y := list.y + f32(i) * ROW - off
			if k == here && ed.outline_goal != here { ed.outline_goal = here; scroll_to(sid, f32(i) * ROW, list.height) }
			if y < list.y - ROW || y > list.y + list.height { continue }
			row := Rect{list.x + 8, y, list.width - 17, ROW}
			_, clicked := press(uid("decl", int(k)), row)
			if k == here { box(row, BLUE) }
			cell(row)
			mark, color := decl_mark(db, k)
			if f, ok := flash_of(k); ok { box({row.x, y, 3, ROW}, fade(AGENT, f)) }
			worst := Severity.Hint
			for p in ed.problems { if p.node != NONE && is_within(db, p.node, k) { worst = max(worst, p.severity) } }
			label := fit(get(db, k).name, row.width - 72, SMALL)
			draw_text(label, {row.x + 10, y + 5}, TEXT, SMALL)
			if worst != .Hint { box({row.x + row.width - 20 - text_width(mark, SMALL), y + 7, 8, 8}, RED if worst == .Error else YELLOW) }
			draw_text(mark, {row.x + row.width - 8 - text_width(mark, SMALL), y + 5}, color, SMALL)
			if clicked { select(k) }
		}
		if len(shown) == 0 { draw_text("no declarations" if needle == "" else "no match", {list.x + 16, list.y + 6}, FAINT, SMALL) }
		return
	}

	// Tree: the path to the selection stays open, everything else is folded.
	Row_ :: struct { id: Id, level: int, open: bool }
	rows := make([dynamic]Row_, context.temp_allocator)
	walk :: proc(rows: ^[dynamic]Row_, db: ^DB, id: Id, level: int) {
		if get(db, id).kind == .Empty { return }
		open := is_within(db, ed.sel, id)
		append(rows, Row_{id, level, open})
		if !open { return }
		for k in get(db, id).notes { walk(rows, db, k, level + 1) }
		for k in get(db, id).kids { walk(rows, db, k, level + 1) }
	}
	walk(&rows, db, db.root, 0)
	sid := uid("tree")
	off := scroll_region(sid, list, f32(len(rows)) * ROW + 12)
	for row, i in rows {
		y := list.y + f32(i) * ROW - off
		if row.id == ed.sel && ed.reveal { scroll_to(sid, f32(i) * ROW, list.height) }
		if y < list.y - ROW || y > list.y + list.height { continue }
		in_ := f32(row.level) * 11
		rr := Rect{list.x + 8 + in_, y, list.width - 17 - in_, ROW}
		hover, clicked := press(uid("node", int(row.id)), rr)
		if row.id == ed.sel { box(rr, BLUE) } else if row.open { box(rr, RAISED) }
		if hover { ed.hover = row.id }
		cell(rr)
		n := get(db, row.id)
		x := rr.x + 6
		if len(n.kids) + len(n.notes) > 0 { draw_text("▾" if row.open else "▸", {x, y + 4}, FAINT, SMALL) }
		x += 13
		x += draw_text(fmt.tprintf("%v", n.kind), {x, y + 5}, YELLOW if n.kind == .Hole else TEXT if row.id == ed.sel else DIM, SMALL) + 7
		if l := label_of(db, row.id); l != "" { draw_text(fit(l, rr.x + rr.width - x - 4, SMALL), {x, y + 5}, TEXT, SMALL) }
		if clicked { select(row.id) }
	}
}

select :: proc(id: Id, reveal := true) {
	if !alive(ed.db, id) { return }
	ed.sel = id
	ed.reveal = reveal
	ed.uses_at = 0
}

flash_of :: proc(id: Id) -> (f32, bool) {
	t, ok := ed.flash[id]
	if !ok { return 0, false }
	a := 1 - f32(rl.GetTime() - t) / 5
	return a, a > 0
}

crumbs :: proc(r: Rect) {
	db := ed.db
	path := make([dynamic]Id, context.temp_allocator)
	for at := ed.sel; at != NONE; at = get(db, at).parent { append(&path, at) }
	x := r.x + 14
	push_clip(r)
	defer pop_clip()
	name :: proc(db: ^DB, id: Id) -> string {
		n := get(db, id)
		if n.kind == .Module { return "module" }
		slot, _, _ := slot_of(db, id)
		l := label_of(db, id)
		if l == "" { l = slot.name if slot.name != "stmt" && slot.name != "" else strings.to_lower(fmt.tprint(n.kind), context.temp_allocator) }
		return fit(l, 150, SMALL)
	}
	total := f32(0)
	for id in path { total += text_width(name(db, id), SMALL) + 16 }
	skip := max(0, total - r.width + 30)
	x -= skip
	#reverse for id, i in path {
		s := name(db, id)
		w := text_width(s, SMALL)
		rr := Rect{x - 8, r.y + 5, w + 16, 21}
		hover, clicked := press(uid("crumb", int(id)), rr)
		if hover { ed.hover = id }
		if i == 0 { box(rr, BLUE) }
		cell(rr)
		draw_text(s, {x, r.y + 9}, TEXT, SMALL)
		x += w + 16
		if clicked { select(id) }
	}
}

LINE_H :: f32(23)
GUTTER :: f32(58)

// Where a node is drawn, relative to the first character of the code.
extent_rect :: proc(id: Id) -> (r: Rect, one_line, ok: bool) {
	v := &ed.view
	e := v.extents[id] or_return
	if e[1] <= e[0] || e[1] > len(v.pieces) { return }
	cw, lh := char_width(CODE), ed.line_h
	a, b := v.pieces[e[0]], v.pieces[e[1] - 1]
	if a.line == b.line { return {f32(a.col) * cw - 2, f32(a.line) * lh + 1, f32(b.col + strings.rune_count(b.text) - a.col) * cw + 4, lh - 2}, true, true }
	left, right := 100000, 0
	for i in a.line ..= b.line { if v.rows[i].count > 0 { left = min(left, v.rows[i].indent * 4); right = max(right, v.rows[i].width) } }
	return {f32(left) * cw - 6, f32(a.line) * lh, f32(right - left) * cw + 12, f32(b.line - a.line + 1) * lh}, false, true
}

code_panel :: proc(r: Rect) {
	db, v := ed.db, &ed.view
	cw := char_width(CODE)
	sid := uid("code")
	push_clip(r)
	defer pop_clip()
	want_h: f32 = 32 if ed.style == .Nodes else LINE_H
	ed.line_h += (want_h - ed.line_h) * ease(18)
	if abs(want_h - ed.line_h) < 0.1 { ed.line_h = want_h }
	lh := ed.line_h
	off := scroll_region(sid, r, f32(len(v.rows)) * lh + r.height * 0.5)
	x0 := r.x + GUTTER

	if len(get(db, db.root).kids) == 0 {
		draw_text("An empty codebase.", {x0, r.y + 40}, TEXT)
		draw_text("Press o to write the first declaration, or let an agent start:", {x0, r.y + 70}, DIM)
		draw_text(fmt.tprintf("grove mcp %s", ed.path), {x0, r.y + 96}, CLASS_COLORS[.String])
		return
	}
	if ed.reveal {
		if e, ok := v.extents[ed.sel]; ok && e[0] < len(v.pieces) { scroll_to(sid, f32(v.pieces[e[0]].line) * want_h, r.height) }
		ed.reveal = false
	}

	// What is under the pointer?
	hovered := NONE
	if hovering(r) && ui.active == 0 || ui.active == uid("codeclick") {
		line := int((ui.mouse.y - r.y + off) / lh)
		if line >= 0 && line < len(v.rows) && ui.mouse.y >= r.y {
			row := v.rows[line]
			col := int((ui.mouse.x - x0) / cw)
			for p in v.pieces[row.first:row.first + row.count] { if col >= p.col && col < p.col + strings.rune_count(p.text) { hovered = p.node } }
			if hovered == NONE { hovered = row.node }
		}
	}
	first := max(0, int(off / lh))
	last := min(len(v.rows), first + int(r.height / lh) + 2)
	page := Vec{x0, r.y - off}
	place :: proc(b: Rect, page: Vec) -> Rect { return {b.x + page.x, b.y + page.y, b.width, b.height} }

	// Changes by others glow for a few seconds.
	for i in first ..< last {
		best: f32
		for p in v.pieces[v.rows[i].first:v.rows[i].first + v.rows[i].count] { if a, ok := flash_of(p.node); ok { best = max(best, a) } }
		if best > 0 { box({r.x, page.y + f32(i) * lh, r.width, lh}, fade(AGENT, best * 0.16)); box({r.x, page.y + f32(i) * lh, 3, lh}, fade(AGENT, best)) }
		for k in 1 ..< v.rows[i].indent { box({x0 + f32(k * 4) * cw, page.y + f32(i) * lh, 1, lh}, RAISED) }
	}

	// The selection is one box that travels.
	if to, one, ok := extent_rect(ed.sel); ok {
		if ed.sel_box.width == 0 { ed.sel_box = to }
		ed.sel_box = rect_toward(ed.sel_box, to, ease(28))
		b := place(ed.sel_box, page)
		box(b, fade(BLUE, 0.95 if one else 0.32))
		outline(b, fade(EDGE, 0.9 if one else 0.45))
		box({b.x - 2, b.y, 2, min(b.height, lh)}, GREEN)
	}
	if ed.style == .Nodes { draw_nodes(page, first, last) }

	target := get(db, ed.sel).ref if get(db, ed.sel).ref != NONE else ed.sel
	target_name := get(db, target).name
	near := v.extents[decl_of(db, ed.sel)]
	k := ease(16)
	for p, i in v.pieces {
		to := Vec{f32(p.col), f32(p.line)}
		at := ed.pos[i] + (to - ed.pos[i]) * k
		if abs(at.x - to.x) + abs(at.y - to.y) < 0.01 { at = to }
		ed.pos[i] = at
		ed.alpha[i] += (1 - ed.alpha[i]) * k
		y := page.y + at.y * lh
		if y < r.y - lh || y > r.y + r.height { continue }
		x := x0 + at.x * cw
		w := f32(strings.rune_count(p.text)) * cw
		ty := y + (lh - CODE) / 2
		if p.class == .Hole { outline({x - 2, ty - 3, w + 4, CODE + 6}, YELLOW) }
		draw_text(p.text, {x, ty}, fade(CLASS_COLORS[p.class], ed.alpha[i]))
		if p.class == .Punct || p.class == .Hole || p.class == .Ghost || p.class == .Comment || p.node == NONE || strings.trim_space(p.text) == "" { continue }
		used := target_name != "" && p.node != ed.sel && p.class != .Keyword && (p.node == target || get(db, p.node).ref == target) && p.text == target_name
		if used { box({x, ty + CODE + 1, w, 2}, YELLOW) } else if i >= near[0] && i < near[1] && ed.style != .Nodes { box({x, ty + CODE + 2, f32(strings.rune_count(strings.trim_right_space(p.text))) * cw, 1}, fade(OCHRE, 0.85 * ed.alpha[i])) }
	}

	for i in first ..< last {
		row := v.rows[i]
		y := page.y + f32(i) * lh
		if row.node != NONE && row.count > 0 {
			s := fmt.tprintf("%d", row.node)
			draw_text(s, {r.x + GUTTER - 18 - text_width(s, SMALL), y + (lh - SMALL) / 2}, YELLOW if row.node == ed.sel else fade(FAINT, 0.7), SMALL)
		}
		decorate_row(i, x0 + f32(row.width + 1) * cw, y, r)
	}
	for p in ed.problems {
		if p.severity != .Error || p.node == NONE { continue }
		e, ok := v.extents[p.node]
		if !ok || e[1] <= e[0] || e[1] > len(v.pieces) { continue }
		a, b := v.pieces[e[0]], v.pieces[e[1] - 1]
		if a.line < first || a.line >= last { continue }
		y := page.y + f32(a.line) * lh
		right := b.col + strings.rune_count(b.text) if a.line == b.line else v.rows[a.line].width
		for x := x0 + f32(a.col) * cw; x < x0 + f32(right) * cw; x += 4 { box({x, y + lh - 3 + (1 if int(x / 4) % 2 == 0 else 0), 3, 2}, RED) }
		msg := p.message
		if nl := strings.index_byte(msg, '\n'); nl > 0 { msg = msg[:nl] }
		mx := x0 + f32(v.rows[a.line].width) * cw + 18
		draw_text(fit(msg, r.x + r.width - mx - 20, SMALL), {mx, y + (lh - SMALL) / 2}, RED, SMALL)
	}

	if hovered != NONE {
		ed.hover = hovered
		if ed.pointing && ui.mouse.x > x0 - 20 { if b, _, ok := extent_rect(hovered); ok { glow(place(b, page)) } }
	}
	if hovering(r) && ui.active == 0 && rl.IsMouseButtonPressed(.LEFT) {
		ed.play_focus = false
		ui.focus = 0
		ui.active = uid("codeclick")
		if hovered != NONE {
			if command_down() && get(db, hovered).ref != NONE { select(get(db, hovered).ref) } else if hovered == ed.sel { open(.Replace) } else { select(hovered, false) }
		}
	}
}

// The tree drawn as what it is: a box per node, nested.
draw_nodes :: proc(page: Vec, first, last: int) {
	db, v := ed.db, &ed.view
	a := f32(clamp((rl.GetTime() - ed.drawn_at) * 5, 0, 1))
	for id, e in v.extents {
		if e[1] <= e[0] || e[1] > len(v.pieces) || v.pieces[e[0]].line > last || v.pieces[e[1] - 1].line < first { continue }
		b, one, _ := extent_rect(id)
		slot, _, _ := slot_of(db, id)
		c := fade(OCHRE, 0.8)
		#partial switch slot.cat {
		case .Type: c = fade(CLASS_COLORS[.Type], 0.6)
		case .Stmt, .Decl, .Block, .Field, .Param, .Member, .Case: c = LINE
		}
		if one { // deeper boxes sit inside shallower ones
			depth := 0
			for at := id; at != NONE; at = get(db, at).parent { s, _, _ := slot_of(db, at); if s.cat != .Expr && s.cat != .Type { break }; depth += 1 }
			d := min(f32(depth) * 1.6, 8)
			b = {b.x + 1, b.y + d, b.width - 2, b.height - 2 * d}
		}
		outline({b.x + page.x, b.y + page.y, b.width, b.height}, fade(c, a * f32(c.a) / 255))
	}
}

// Live values at the end of a line: #run results and @tweak sliders.
decorate_row :: proc(i: int, x, y: f32, r: Rect) -> f32 {
	v, db := &ed.view, ed.db
	x := x
	row := v.rows[i]
	for p in v.pieces[row.first:row.first + row.count] {
		if n := get(db, p.node); n.kind == .Run && p.class == .Note {
			if s, ok := ed.built.baked[p.node]; ok {
				s := s
				if len(s) > 400 { s = s[:400] }
				x += draw_text(fit(fmt.tprintf("= %s", s), r.x + r.width - x - 20, SMALL), {x + 6, y + (ed.line_h - SMALL) / 2}, CLASS_COLORS[.Ghost], SMALL) + 12
			}
		}
	}
	if row.node == NONE || row.count == 0 { return x }
	n := get(db, row.node)
	if n.kind != .Const || v.pieces[row.first].class == .Note { return x }
	note := find_note(db, row.node, "tweak")
	if note == NONE { return x }
	w := min(150, r.x + r.width - x - 30)
	if w > 50 { tweak_slider(row.node, {x + 10, y + (ed.line_h - 18) / 2, w, 18}, "") }
	return x + w + 20
}

number_in :: proc(db: ^DB, id: Id) -> (v: f64, ok: bool) {
	n := get(db, id)
	if n.kind == .Unary && n.text == "-" { v, ok = number_in(db, n.kids[0]); return -v, ok }
	if n.kind != .Literal { return }
	return strconv.parse_f64(n.text)
}

tweak_slider :: proc(id: Id, r: Rect, label: string) {
	db := ed.db
	note := find_note(db, id, "tweak")
	value, ok := number_in(db, kid(db, id, 1))
	if !ok { return }
	lo, lo_ok := number_in(db, kid(db, note, 0))
	hi, hi_ok := number_in(db, kid(db, note, 1))
	if !lo_ok { lo = min(0, value * 2) }
	if !hi_ok { hi = max(1, value * 2) }
	shown := ed.tweak if ed.tweaking == id else value
	dragging, released := slider(uid("tweak", int(id) + int(r.x)), r, &shown, lo, hi)
	if dragging {
		whole := !strings.contains(get(db, kid(db, id, 1)).text, ".") && hi - lo >= 20
		step := math.pow(10, math.floor(math.log10(max((hi - lo) / 200, 1e-9))))
		shown = math.round(shown) if whole else math.round(shown / step) * step
		ed.tweaking = id
		ed.tweak = shown
		player_poke(&ed.player, id, shown) // takes effect in the running program right away
	}
	draw_text(label, {r.x + 7, r.y + (r.height - SMALL) / 2}, TEXT, SMALL)
	vs := fmt.tprintf("%v", f32(shown))
	draw_text(vs, {r.x + r.width - 7 - text_width(vs, SMALL), r.y + (r.height - SMALL) / 2}, TEXT, SMALL)
	if released && ed.tweaking == id {
		ed.tweaking = NONE
		// Committing swaps the tree, so it waits until this frame is drawn.
		if shown != value { ed.settled, ed.settled_to = id, shown }
	}
}

// ---------------------------------------------------------------------------
// The running program

to_col :: proc(c: gfx.Color) -> Col { return Col(c) }

program_panel :: proc(r: Rect) {
	head := Rect{r.x, r.y, r.width, 38}
	alive_ := ed.player.running
	if button("Play" if ed.paused else "Pause", {r.x + 8, r.y + 8, 56, 22}, enabled = alive_, salt = 1) { ed.paused = !ed.paused }
	if button("Restart", {r.x + 64, r.y + 8, 68, 22}, enabled = ed.built.ok && ed.built.playable) { restart() }
	screen := Rect{r.x + 8, r.y + head.height, r.width - 16, r.height - head.height - 8}
	scale := min(screen.width / 960, screen.height / 600)
	view := Rect{math.round(screen.x + (screen.width - 960 * scale) / 2), screen.y, 960 * scale, 600 * scale}
	if hovering(view) && rl.IsMouseButtonPressed(.LEFT) { ed.play_focus = true; ui.focus = 0 }
	if ed.play_focus { s := "Esc returns the keyboard"; draw_text(s, {r.x + r.width - 12 - text_width(s, SMALL), r.y + 13}, YELLOW, SMALL) }

	if ed.player.shared == nil || (!alive_ && ed.player.generation == 0) {
		box(view, BLACK)
		msg := "building" if ed.job != nil else "mark a procedure with @frame to run it here"
		draw_text(msg, {view.x + (view.width - text_width(msg, SMALL)) / 2, view.y + view.height / 2 - 8}, DIM, SMALL)
		return
	}
	in_ := Input{size = {960, 600}, dt = clamp(rl.GetFrameTime(), 1.0 / 240, 1.0 / 20)}
	in_.mouse = {(ui.mouse.x - view.x) / scale, (ui.mouse.y - view.y) / scale}
	if ed.play_focus {
		KEYS := [gfx.Key]rl.KeyboardKey{.Left = .LEFT, .Right = .RIGHT, .Up = .UP, .Down = .DOWN, .Space = .SPACE, .Enter = .ENTER, .W = .W, .A = .A, .S = .S, .D = .D, .R = .R, .P = .P}
		for k, g in KEYS { if rl.IsKeyDown(k) { in_.keys += {g} }; if rl.IsKeyPressed(k) { in_.pressed += {g} } }
	}
	if hovering(view) { in_.button = rl.IsMouseButtonDown(.LEFT); in_.clicked = rl.IsMouseButtonPressed(.LEFT) }
	if !ed.paused { player_step(&ed.player, in_) }

	push_clip(view)
	draw_frame(player_frame(&ed.player), view, scale)
	pop_clip()
	outline({view.x - 1, view.y - 1, view.width + 2, view.height + 2}, YELLOW if ed.play_focus else LINE)
	if ed.player.crashed {
		box(view, fade(BLACK, 0.75))
		s := "crashed"
		draw_text(s, {view.x + (view.width - text_width(s)) / 2, view.y + view.height / 2 - 20}, RED)
		s = "the editor and your code are fine"
		draw_text(s, {view.x + (view.width - text_width(s, SMALL)) / 2, view.y + view.height / 2 + 4}, DIM, SMALL)
	}
}

draw_frame :: proc(f: ^gfx.Frame, view: Rect, k: f32) {
	at :: proc(v: Rect, k, x, y: f32) -> Vec { return {v.x + x * k, v.y + y * k} }
	box(view, {0, 0, 0, 255})
	for c in f.cmds[:min(f.count, gfx.MAX_CMDS)] {
		col := to_col(c.color)
		a := at(view, k, c.p[0], c.p[1])
		switch c.kind {
		case .Clear:      box(view, Col{col.r, col.g, col.b, 255})
		case .Rect:
			rr := Rect{a.x, a.y, c.p[2] * k, c.p[3] * k}
			if c.size <= 0 { box(rr, col) } else { rl.DrawRectangleRounded(rr, min(1, 2 * c.size * k / max(min(rr.width, rr.height), 1)), 6, col) }
		case .Rect_Lines: rl.DrawRectangleLinesEx({a.x, a.y, c.p[2] * k, c.p[3] * k}, max(c.size * k, 1), col)
		case .Circle:     rl.DrawCircleV(a, c.size * k, col)
		case .Ring:       rl.DrawRing(a, max(c.size - c.p[2], 0) * k, c.size * k, 0, 360, 48, col)
		case .Line:       rl.DrawLineEx(a, at(view, k, c.p[2], c.p[3]), max(c.size * k, 1), col)
		case .Triangle:
			b, d := at(view, k, c.p[2], c.p[3]), at(view, k, c.p[4], c.p[5])
			if (b.x - a.x) * (d.y - a.y) - (b.y - a.y) * (d.x - a.x) > 0 { b, d = d, b } // raylib wants one winding
			rl.DrawTriangle(a, b, d, col)
		case .Text: draw_text(text_of(f, c), a, col, c.size * k)
		}
	}
}

// ---------------------------------------------------------------------------
// Inspector

inspector :: proc(r: Rect) {
	box({r.x, r.y, r.width, 1}, LINE)
	db := ed.db
	push_clip(r)
	defer pop_clip()
	n := get(db, ed.sel)
	sid := uid("inspector")
	off := scroll_region(sid, r, ui.scroll[uid("inspector-height")])
	x := r.x + 14
	y := r.y + 12 - off
	start := y
	w := r.width - 28
	pair :: proc(x: f32, y: ^f32, w: f32, key, value: string, c := TEXT) {
		draw_text(key, {x, y^ + 1}, DIM, SMALL)
		draw_text(fit(value, w - 84, SMALL), {x + 84, y^ + 1}, c, SMALL)
		y^ += 20
	}
	title := fmt.tprintf("%v", n.kind)
	draw_text(title, {x, y}, TEXT)
	draw_text(fmt.tprintf("#%d", ed.sel), {x + text_width(title) + 10, y + 2}, FAINT, SMALL)
	y += 28
	slot, _, ok := slot_of(db, ed.sel)
	if l := label_of(db, ed.sel); l != "" { pair(x, &y, w, "name" if n.name != "" || n.ref != NONE else "text", l) }
	if ok { pair(x, &y, w, "slot", fmt.tprintf("%s of %v", slot.name, get(db, n.parent).kind)) }
	if slot.cat == .Expr {
		if t := type_label(db, type_of(db, ed.sel)); t != "" { pair(x, &y, w, "type", t, CLASS_COLORS[.Type]) }
		if t := type_label(db, expected_type(db, ed.sel)); t != "" { pair(x, &y, w, "expected", t, CLASS_COLORS[.Type]) }
	}
	if int(ed.sel) < len(db.spans) { sp := db.spans[ed.sel]; if sp.length > 0 { pair(x, &y, w, "on disk", fmt.tprintf("%d bytes at 0x%x", sp.length, sp.offset)) } }

	head :: proc(x: f32, y: ^f32, s: string) { y^ += 8; draw_text(s, {x, y^}, FAINT, SMALL); y^ += 20 }
	link :: proc(x: f32, y: ^f32, w: f32, id: Id, key, value: string, c: Col) {
		rr := Rect{x - 6, y^ - 2, w + 12, 20}
		hover, clicked := press(uid(key, int(id) + 7), rr)
		if hover && id != NONE { ed.hover = id }
		kx := draw_text(key, {x, y^ + 1}, DIM, SMALL)
		tx := max(84, kx + 10)
		draw_text(fit(value, w - tx, SMALL), {x + tx, y^ + 1}, c, SMALL)
		if clicked { select(id) }
		y^ += 20
	}

	tweaks := make([dynamic]Id, context.temp_allocator)
	for k in get(db, db.root).kids { if find_note(db, k, "tweak") != NONE { append(&tweaks, k) } }
	if len(tweaks) > 0 {
		head(x, &y, "tweaks")
		for t in tweaks {
			tweak_slider(t, {x, y, w, 22}, get(db, t).name)
			y += 22
		}
	}

	if len(n.kids) > 0 && n.kind != .Module {
		head(x, &y, "children")
		for k, i in n.kids[:min(len(n.kids), 40)] {
			s, _, _ := slot_at(db, ed.sel, i)
			kn := get(db, k)
			link(x, &y, w, k, s.name, "(none)" if kn.kind == .Empty else headline(db, k), FAINT if kn.kind == .Empty else YELLOW if kn.kind == .Hole else TEXT)
		}
	}
	target := n.ref if n.ref != NONE else ed.sel
	if get(db, target).name != "" {
		users := users_of(db, target)
		head(x, &y, fmt.tprintf("%d use%s", len(users), "" if len(users) == 1 else "s"))
		if n.ref != NONE { link(x, &y, w, target, "defined", headline(db, target), TEXT) }
		for u in users[:min(len(users), 40)] {
			stmt := u
			for { s, _, has := slot_of(db, stmt); if !has || s.cat == .Stmt || s.cat == .Decl || s.cat == .Field { break }; stmt = get(db, stmt).parent }
			link(x, &y, w, u, get(db, decl_of(db, u)).name, headline(db, stmt), TEXT)
		}
	}
	ui.scroll[uid("inspector-height")] = y - start + 24
}

// ---------------------------------------------------------------------------
// Bottom panel

bottom_panel :: proc(r: Rect) {
	x := r.x + 8
	for t in Tab {
		label := fmt.tprint(t)
		if t == .Problems && len(ed.problems) > 0 { label = fmt.tprintf("Problems %d", len(ed.problems)) }
		w := text_width(label, SMALL) + 20
		if button(label, {x, r.y + 8, w, 22}, ed.tab == t) { ed.tab = t }
		x += w
	}
	body := Rect{r.x, r.y + 38, r.width, r.height - 38}
	push_clip(body)
	defer pop_clip()
	db := ed.db
	switch ed.tab {
	case .Problems:
		if len(ed.problems) == 0 { draw_text("nothing to fix", {body.x + 16, body.y + 4}, FAINT, SMALL) }
		off := scroll_region(uid("problems"), body, f32(len(ed.problems)) * ROW + 8)
		for p, i in ed.problems {
			y := body.y + f32(i) * ROW - off
			row := Rect{body.x + 8, y, body.width - 17, ROW}
			_, clicked := press(uid("problem", i), row)
			cell(row)
			c := RED if p.severity == .Error else YELLOW if p.severity == .Hole else DIM
			box({row.x + 8, y + ROW / 2 - 4, 8, 8}, c)
			where_ := get(db, decl_of(db, p.node)).name if p.node != NONE else p.origin
			ox := draw_text(where_, {row.x + 24, y + 5}, DIM, SMALL)
			msg, _ := strings.replace_all(p.message, "\n", "  ", context.temp_allocator)
			draw_text(fit(msg, row.width - ox - 44, SMALL), {row.x + 36 + ox, y + 5}, TEXT, SMALL)
			if clicked && p.node != NONE { select(p.node) }
		}
	case .History:
		off := scroll_region(uid("history"), body, f32(len(db.history)) * ROW + 8)
		for i in 0 ..< len(db.history) {
			at := len(db.history) - 1 - i
			h := db.history[at]
			y := body.y + f32(i) * ROW - off
			if y < body.y - ROW || y > body.y + body.height { continue }
			row := Rect{body.x + 8, y, body.width - 17, ROW}
			_, clicked := press(uid("rev", at), row)
			if at == db.cursor - 1 { box(row, BLUE) }
			cell(row)
			a := f32(1) if at < db.cursor else 0.4
			draw_text(fmt.tprintf("r%d", h.seq), {row.x + 10, y + 5}, TEXT if at == db.cursor - 1 else fade(DIM, a), SMALL)
			ax := draw_text(fit(h.author, 140, SMALL), {row.x + 58, y + 5}, TEXT if at == db.cursor - 1 else fade(YELLOW if h.author == ME else AGENT, a), SMALL)
			draw_text(fit(h.label, row.width - 270 - ax, SMALL), {row.x + 72 + ax, y + 5}, fade(TEXT, a), SMALL)
			s := fmt.tprintf("%d node%s  %s", len(h.changes), "" if len(h.changes) == 1 else "s", ago(h.time)) if at < db.cursor else "undone"
			draw_text(s, {row.x + row.width - 10 - text_width(s, SMALL), y + 5}, TEXT if at == db.cursor - 1 else fade(DIM, a), SMALL)
			if clicked { for c in h.changes { if alive(db, c.id) && get(db, c.id).kind != .Module { select(c.id); break } } }
		}
	case .Console:
		lines := strings.split_lines(strings.trim_space(player_log(&ed.player)) if ed.player.shared != nil else "", context.temp_allocator)
		if len(lines) > 400 { lines = lines[len(lines) - 400:] }
		off := scroll_region(uid("console"), body, f32(len(lines)) * 18 + 8)
		if len(lines) == 1 && lines[0] == "" { draw_text("nothing printed yet; use fmt.println", {body.x + 16, body.y + 4}, FAINT, SMALL) }
		for l, i in lines { draw_text(fit(l, body.width - 30, SMALL), {body.x + 16, body.y + 4 + f32(i) * 18 - off}, TEXT, SMALL) }
	case .Bytes: bytes_view(body)
	case .Odin:
		d := decl_of(db, ed.sel)
		v := view_make(db, true, context.temp_allocator)
		v.baked = ed.built.baked
		v.tweaks = true
		if d != NONE { print_stmt(&v, d) }
		off := scroll_region(uid("odin"), body, f32(len(v.rows) + 1) * 18 + 14)
		draw_text("what the compiler receives for this declaration", {body.x + 16, body.y + 2 - off}, FAINT, SMALL)
		for row, i in v.rows { for p in v.pieces[row.first:row.first + row.count] {
			px := body.x + 16 + f32(p.col) * char_width(SMALL)
			if px < body.x + body.width { draw_text(p.text[:min(len(p.text), 300)], {px, body.y + 22 + f32(i) * 18 - off}, CLASS_COLORS[p.class] if p.class != .Ghost else TEXT, SMALL) }
		} }
	}
}

// The file itself: sections across the top, then hex with the record of the
// selected node marked and decoded.
bytes_view :: proc(r: Rect) {
	db := ed.db
	x := r.x + 16
	total := f32(max(len(ed.bytes), 1))
	bar := Rect{x, r.y + 4, r.width - 32, 14}
	colors := [4]Col{CLASS_COLORS[.Field], LIME, OCHRE, AGENT}
	cell(bar)
	lx := x
	for s, i in db.sections {
		sx := bar.x + bar.width * f32(s.offset) / total
		box({sx, bar.y, max(2, bar.width * f32(s.length) / total), bar.height}, fade(colors[i % 4], 0.65))
		box({lx, r.y + 26, 8, 8}, colors[i % 4])
		lx += 13
		lx += draw_text(fmt.tprintf("%s %d B", s.tag, s.length), {lx, r.y + 23}, DIM, SMALL) + 16
	}
	sp := db.spans[ed.sel] if int(ed.sel) < len(db.spans) else Span{}
	if sp.length == 0 { return }
	mx := bar.x + bar.width * f32(sp.offset) / total
	box({mx - 1, bar.y - 3, 3, bar.height + 6}, TEXT)

	cw := char_width(SMALL)
	per := 16
	rows := int((r.height - 44) / 17)
	at := max(0, (sp.offset / per - max(0, (rows - (sp.length + per - 1) / per) / 2)) * per)
	y := r.y + 44
	for _ in 0 ..< rows {
		if at >= len(ed.bytes) { break }
		draw_text(fmt.tprintf("%06x", at), {x, y}, FAINT, SMALL)
		for i in 0 ..< per {
			if at + i >= len(ed.bytes) { break }
			b := ed.bytes[at + i]
			on := at + i >= sp.offset && at + i < sp.offset + sp.length
			bx := x + cw * f32(9 + i * 3)
			if on { box({bx - cw * 0.5, y - 2, cw * 3, 17}, BLUE) }
			draw_text(fmt.tprintf("%02x", b), {bx, y}, TEXT if on else DIM if b != 0 else LINE, SMALL)
		}
		at += per
		y += 17
	}
	n := get(db, ed.sel)
	dx := x + cw * 60
	if dx + 120 > r.x + r.width { return }
	y = r.y + 44
	kids := strings.builder_make(context.temp_allocator)
	for k in n.kids { fmt.sbprintf(&kids, "#%d ", k) }
	for l in ([][2]string{{"id", fmt.tprint(u32(n.id))}, {"kind", fmt.tprintf("%d %v", u8(n.kind), n.kind)}, {"parent", fmt.tprintf("#%d", n.parent)}, {"ref", fmt.tprintf("#%d %s", n.ref, label_of(db, ed.sel)) if n.ref != NONE else "none"}, {"name", n.name}, {"text", n.text}, {"kids", strings.to_string(kids)}}) {
		if y > r.y + r.height { break }
		draw_text(l[0], {dx, y}, FAINT, SMALL)
		draw_text(fit(l[1], r.x + r.width - dx - 70, SMALL), {dx + 58, y}, TEXT, SMALL)
		y += 17
	}
}

// Everything the keyboard does is also here to be clicked, with its key.
hint_bar :: proc(r: Rect) {
	Cell :: struct { key, label: string, cmd: rune }
	@(static, rodata) PLAY := []Cell{{"Esc", "back to the code", 27}}
	@(static, rodata) TYPE := []Cell{{"⏎", "commit", 0}, {"⇥", "complete", 0}, {"↑↓", "choose", 0}, {"Esc", "cancel", 0}}
	@(static, rodata) MOVE := []Cell{
		{"⏎", "edit", 13}, {"Space", "actions", ' '}, {"o", "add after", 'o'}, {"r", "rename", 'r'}, {"l", "layout", 'l'}, {"/", "comment", '/'}, {"n", "note", 'n'}, {"x", "delete", 'x'},
		{"⇥", "next hole", 9}, {"⇧↑", "widen", 'w'}, {"⇧↓", "narrow", 'e'}, {"g", "definition", 'g'}, {"u", "next use", 'u'}, {CMD + "F", "find", 'f' + 1000}, {ALT + "↑↓", "move", 0},
	}
	box({r.x, r.y, r.width, 1}, LINE)
	if rl.GetTime() < ed.error_until && ed.mode == .None { draw_text(fit(ed.error, r.width - 28, SMALL), {r.x + 14, r.y + 9}, YELLOW, SMALL); return }
	x := r.x + 8
	for c, i in PLAY if ed.play_focus else TYPE if ed.mode != .None else MOVE {
		w := text_width(c.key, SMALL) + text_width(c.label, SMALL) + 24
		if x + w > r.x + r.width - 8 { break }
		b := Rect{x, r.y + 5, w, 22}
		clicked := false
		if c.cmd != 0 && ed.mode == .None { _, clicked = press(uid("hint", i), b) }
		cell(b)
		kx := draw_text(c.key, {x + 8, r.y + 10}, YELLOW, SMALL)
		draw_text(c.label, {x + 16 + kx, r.y + 10}, TEXT, SMALL)
		if clicked { command(c.cmd) }
		x += w
	}
}

// ---------------------------------------------------------------------------
// Keyboard

keys :: proc() {
	db := ed.db
	if ui.focus == uid("search") {
		field_input(&ed.search)
		if rl.IsKeyPressed(.ESCAPE) { field_set(&ed.search, ""); ui.focus = 0 }
		if ed.found { ed.found = false; ui.focus = 0 }
		return
	}
	if ed.play_focus {
		if rl.IsKeyPressed(.ESCAPE) { ed.play_focus = false }
		for rl.GetCharPressed() != 0 {}
		return
	}
	key :: proc(k: rl.KeyboardKey) -> bool { return rl.IsKeyPressed(k) || rl.IsKeyPressedRepeat(k) }
	shift := rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
	alt := rl.IsKeyDown(.LEFT_ALT) || rl.IsKeyDown(.RIGHT_ALT)
	n := get(db, ed.sel)

	if command_down() {
		switch {
		case key(.Z): travel(shift)
		case key(.F): ed.side = .Outline; ui.focus = uid("search")
		case key(.R): restart()
		case key(.C), key(.X):
			rl.SetClipboardText(strings.clone_to_cstring(source_of(db, ed.sel), context.temp_allocator))
			if rl.IsKeyPressed(.X) { do_op(Op{kind = .Delete, target = ed.sel}, "cut") } else { say("copied %v #%d", n.kind, ed.sel) }
		case key(.V):
			src := string(rl.GetClipboardText())
			slot, fixed, _ := slot_of(db, ed.sel)
			if n.kind == .Hole || n.kind == .Empty || fixed { do_op(Op{kind = .Replace, target = ed.sel, source = src}, "paste") } else if slot.cat != .Text { do_op(Op{kind = .Insert_After, target = ed.sel, source = src}, "paste") }
		}
		for rl.GetCharPressed() != 0 {}
		return
	}
	if alt && (key(.UP) || key(.DOWN)) {
		i, _, ok := position(db, ed.sel)
		_, fixed, _ := slot_of(db, ed.sel)
		if ok && !fixed {
			lo := len(SHAPES[get(db, n.parent).kind].fixed)
			to := i - lo + (-1 if rl.IsKeyDown(.UP) else 1)
			if to >= 0 && to < len(get(db, n.parent).kids) - lo { do_op(Op{kind = .Move, target = ed.sel, dest = n.parent, index = to}, "move") }
		}
		return
	}
	if shift && key(.UP) || rl.IsKeyPressed(.ESCAPE) { command('w'); return }
	if shift && key(.DOWN) { command('e'); return }
	if key(.UP) { step_row(-1); return }
	if key(.DOWN) { step_row(1); return }
	if key(.LEFT) { step_leaf(-1); return }
	if key(.RIGHT) { step_leaf(1); return }
	if key(.TAB) { step_hole(-1 if shift else 1); return }
	if key(.BACKSPACE) || key(.DELETE) { do_op(Op{kind = .Delete, target = ed.sel}, "delete"); return }
	if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) { open(.Replace); return }

	c := rl.GetCharPressed()
	if c == 0 { return }
	if n.kind == .Hole && c != ' ' { // on a hole, typing just fills it
		open(.Replace)
		field_set(&ed.input, fmt.tprint(c))
		complete()
		return
	}
	command(c)
}

command :: proc(c: rune) {
	db := ed.db
	n := get(db, ed.sel)
	switch c {
	case 27: ed.play_focus = false
	case 13: open(.Replace)
	case 9: step_hole(1)
	case 'w': if n.parent != NONE && n.parent != db.root { select(n.parent) }
	case 'e': for k in n.kids { if get(db, k).kind != .Empty { select(k); break } }
	case 'f' + 1000: ed.side = .Outline; ui.focus = uid("search")
	case 'l': toggle_layout()
	case '1' ..= '4': set_style(Style(c - '1'))
	case ' ': open(.Palette)
	case 'o': open(.After)
	case 'O': open(.Before)
	case 'i': open(.Inside)
	case 'r': open(.Rename)
	case 'n', '@': open(.Note)
	case '/': open(.Comment)
	case 'g': if n.ref != NONE { select(n.ref) }
	case 'u':
		target := n.ref if n.ref != NONE else ed.sel
		users := users_of(db, target)
		if len(users) > 0 { k := ed.uses_at % len(users); if users[k] == ed.sel { k = (k + 1) % len(users) }; ed.sel = users[k]; ed.uses_at = k + 1; ed.reveal = true }
	case 'x': do_op(Op{kind = .Delete, target = ed.sel}, "delete")
	}
}

// Stack what is on one line, or put on one line what is stacked. Stored in the tree.
toggle_layout :: proc() {
	at := layout_target(ed.db, ed.sel)
	if at == NONE { say("nothing here can be laid out differently"); return }
	_, one, ok := extent_rect(at)
	keep := ed.sel
	if !ok { return }
	do_op(Op{kind = .Set_Flag, target = ed.sel, source = "stack" if one else "flatten"}, "layout")
	if alive(ed.db, keep) { ed.sel = keep }
}

step_row :: proc(d: int) {
	v := &ed.view
	line := -1
	if e, ok := v.extents[ed.sel]; ok && e[0] < len(v.pieces) { line = v.pieces[e[0]].line }
	for i := line + d; i >= 0 && i < len(v.rows); i += d {
		if v.rows[i].node != NONE && v.rows[i].count > 0 && v.rows[i].node != ed.sel { select(v.rows[i].node); return }
	}
}
step_leaf :: proc(d: int) {
	v := &ed.view
	e, ok := v.extents[ed.sel]
	i := e[0] if ok else 0
	for i += d; i >= 0 && i < len(v.pieces); i += d {
		p := v.pieces[i]
		if p.class != .Punct && p.class != .Keyword && p.node != ed.sel && p.node != NONE { select(p.node); return }
	}
}
step_hole :: proc(d: int) {
	v := &ed.view
	e := v.extents[ed.sel]
	count := len(v.pieces)
	i := e[0]
	for _ in 0 ..< count {
		i = (i + d + count) % count
		if v.pieces[i].class == .Hole && v.pieces[i].node != ed.sel { select(v.pieces[i].node); return }
	}
	say("no holes left" if get(ed.db, ed.sel).kind != .Hole else "this is the last hole")
}

// ---------------------------------------------------------------------------
// The input popup: free text with completion, or the list of legal actions

open :: proc(mode: Mode) {
	db := ed.db
	mode := mode
	slot, fixed, ok := slot_of(db, ed.sel)
	if (mode == .After || mode == .Before) && (!ok || fixed) {
		at := ed.sel // climb to the nearest list item
		for at != NONE { _, f, has := slot_of(db, at); if !has { at = NONE; break }; s, _, _ := slot_of(db, at); if !f && s.cat != .Expr { break }; at = get(db, at).parent }
		if at == NONE { mode = .Inside; ed.sel = db.root } else { ed.sel = at }
	}
	if mode == .Inside && !SHAPES[get(db, ed.sel).kind].has_rest { say("this node has no list to add to"); return }
	if mode == .Replace && !ok { mode = .Inside }
	if (mode == .Rename) { t := get(db, ed.sel); if t.ref != NONE { t = get(db, t.ref) }; if !SHAPES[t.kind].named { say("this node has no name"); return } }
	ed.mode = mode
	ed.error_until = 0
	field_set(&ed.input, "")
	#partial switch mode {
	case .Replace: if k := get(db, ed.sel).kind; k != .Hole && k != .Empty { field_set(&ed.input, flat_of(db, ed.sel)); ed.input.picked = ed.input.at }
	case .Rename: field_set(&ed.input, label_of(db, ed.sel)); ed.input.picked = ed.input.at
	}
	ed.reveal = true
	for rl.GetCharPressed() != 0 {}
	complete()
}
close_popup :: proc() { ed.mode = .None; ed.choice = 0 }

popup_title :: proc() -> string {
	switch ed.mode {
	case .None: return ""
	case .Replace: return "replace"
	case .After: return "add after"
	case .Before: return "add before"
	case .Inside: return "add inside"
	case .Rename: return "rename everywhere"
	case .Note: return "note, e.g. tweak(0, 10)"
	case .Palette: return "actions"
	case .Comment: return "comment above"
	}
	return ""
}

popup_rect :: proc(w, h: f32) -> Rect {
	v := &ed.view
	pw := f32(560)
	rows := min(len(ed.choices), 11)
	ph := 66 + f32(rows) * ROW + (8 if rows > 0 else 0)
	x, y := ed.left + GUTTER, h * 0.3
	if e, ok := v.extents[ed.sel]; ok && e[1] > e[0] && e[1] <= len(v.pieces) {
		a, b := v.pieces[e[0]], v.pieces[e[1] - 1]
		off := ui.scroll[uid("code")]
		x = ed.left + 1 + GUTTER + f32(a.col) * char_width(CODE) - 8
		y = 40 + HEAD + f32((b.line if ed.mode != .Before && ed.mode != .Comment else a.line) + 1) * ed.line_h - off + 5
		if y + ph > h - 30 { y = max(44, 40 + HEAD + f32(a.line) * ed.line_h - off - ph - 5) }
	}
	return {clamp(x, 8, w - pw - 8), clamp(y, 44, max(44, h - ph - 30)), pw, ph}
}

popup :: proc() {
	r := popup_rect(f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight()))
	ui.in_modal = true
	defer ui.in_modal = false
	box(r, BLACK)
	cell(r, EDGE)
	cell({r.x, r.y, r.width - 24, 24}, EDGE)
	draw_text(popup_title(), {r.x + 10, r.y + 6}, TEXT, SMALL)
	shut := Rect{r.x + r.width - 24, r.y, 24, 24}
	box(shut, RED)
	cell(shut, EDGE)
	draw_text("×", {shut.x + 8, shut.y + 4}, TEXT, CODE)
	if _, clicked := press(uid("shut"), shut); clicked { close_popup(); return }
	if rl.GetTime() < ed.error_until {
		msg := fit(ed.error, r.width - 64 - text_width(popup_title(), SMALL), SMALL)
		draw_text(msg, {r.x + r.width - 34 - text_width(msg, SMALL), r.y + 6}, RED, SMALL)
	}
	field := Rect{r.x + 8, r.y + 32, r.width - 16, 26}
	cell(field, YELLOW)
	field_draw(&ed.input, field, "type to filter" if ed.mode == .Palette else "", true)

	key :: proc(k: rl.KeyboardKey) -> bool { return rl.IsKeyPressed(k) || rl.IsKeyPressedRepeat(k) }
	if rl.IsKeyPressed(.ESCAPE) || (rl.IsMouseButtonPressed(.LEFT) && !inside(r, ui.mouse)) { close_popup(); return }
	if key(.DOWN) && len(ed.choices) > 0 { ed.choice = (ed.choice + 1) % len(ed.choices); ed.chosen = true }
	if key(.UP) && len(ed.choices) > 0 { ed.choice = (ed.choice + len(ed.choices) - 1) % len(ed.choices); ed.chosen = true }
	if field_input(&ed.input) { ed.error_until = 0; complete() }

	first := max(0, ed.choice - 10)
	take := -1
	for i in first ..< min(len(ed.choices), first + 11) {
		c := ed.choices[i]
		row := Rect{r.x + 8, r.y + 66 + f32(i - first) * ROW, r.width - 16, ROW}
		_, clicked := press(uid("choice", i), row)
		if i == ed.choice { box(row, BLUE) }
		cell(row)
		dw := text_width(c.detail, SMALL)
		draw_text(fit(c.label, row.width - dw - 34), {row.x + 10, row.y + 3}, TEXT if i == ed.choice else fade(TEXT, 0.8))
		draw_text(c.detail, {row.x + row.width - 10 - dw, row.y + 5}, DIM, SMALL)
		if clicked { take = i }
	}
	if take >= 0 { ed.choice = take; if ed.mode == .Palette { commit_popup() } else { accept(); ed.chosen = false }; return }
	if key(.TAB) && ed.mode != .Palette {
		_, word, before := fragment(&ed.input)
		if len(ed.choices) > 0 && (word != "" || ed.chosen || strings.has_suffix(before, ".")) { accept() } else if field_next_blank(&ed.input) { complete() }
		return
	}
	if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) {
		if ed.chosen && ed.mode != .Palette && len(ed.choices) > 0 { accept(); ed.chosen = false } else { commit_popup() }
	}
}

// The identifier being typed at the caret, and what precedes it.
@(private = "file")
fragment :: proc(f: ^Field) -> (from: int, word, before: string) {
	s := field_str(f)
	i := f.at - f.picked
	end := i
	for i > 0 { c := s[i - 1]; if c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') { i -= 1 } else { break } }
	return i, s[i:end], s[:i]
}

accept :: proc() {
	from, _, _ := fragment(&ed.input)
	ins := ed.choices[ed.choice].insert
	remove_range(&ed.input.text, from, ed.input.at)
	inject_at(&ed.input.text, from, ..transmute([]u8)ins)
	ed.input.at = from + len(ins)
	ed.input.picked = 0
	if strings.contains(ins, "???") { ed.input.at = from; field_next_blank(&ed.input) }
	complete()
}

shorten :: proc(s: string, n: int) -> string {
	s := s
	if nl := strings.index_byte(s, '\n'); nl >= 0 { s = s[:nl] }
	return s if strings.rune_count(s) <= n else fmt.tprintf("%s…", s[:utf8.rune_offset(s, n - 1)])
}

commit_popup :: proc() {
	src := strings.clone(field_str(&ed.input), context.temp_allocator)
	target := ed.sel
	ok := false
	short := shorten(src, 48)
	switch ed.mode {
	case .None:
	case .Palette:
		if ed.choice >= len(ed.choices) { return }
		acts := legal_actions(ed.db, ed.sel, true)
		a := acts[ed.choices[ed.choice].action]
		if a.input { open(.Rename if a.op.kind == .Rename else .Note); return }
		ok = do_op(a.op, a.label)
	case .Replace:
		was := get(ed.db, target)
		old := "" if was.kind == .Hole || was.kind == .Empty else flat_of(ed.db, target)
		label := fmt.tprintf("fill in %s", short) if old == "" else fmt.tprintf("%s → %s", shorten(old, 32), short)
		ok = do_op(Op{kind = .Replace, target = target, source = src}, label)
	case .After:   ok = do_op(Op{kind = .Insert_After, target = target, source = src}, fmt.tprintf("add %s", short))
	case .Before:  ok = do_op(Op{kind = .Insert_Before, target = target, source = src}, fmt.tprintf("add %s", short))
	case .Inside:  ok = do_op(Op{kind = .Insert, target = target, index = -1, source = src}, fmt.tprintf("add %s", short))
	case .Rename:  ok = do_op(Op{kind = .Rename, target = target, source = src}, fmt.tprintf("rename %s to %s", label_of(ed.db, target), src))
	case .Note:
		d := target
		for d != NONE { k := get(ed.db, d).kind; if k == .Const || k == .Var || k == .Field { break }; d = get(ed.db, d).parent }
		ok = do_op(Op{kind = .Set_Note, target = d, source = src}, fmt.tprintf("@%s", short))
	case .Comment: ok = do_op(Op{kind = .Insert_Before, target = target, source = fmt.tprintf("// %s", src)}, "comment")
	}
	if !ok { return }
	close_popup()
	// Land on the first new hole, so filling in a template is type, Enter, type, Enter.
	list := make([dynamic]Id, context.temp_allocator)
	collect(ed.db, ed.sel, &list)
	for id in list { if get(ed.db, id).kind == .Hole { ed.sel = id; break } }
}

@(private = "file")
gfx_names :: proc() -> [][2]string {
	@(static) cache: [dynamic][2]string
	if len(cache) > 0 { return cache[:] }
	src := GFX_SOURCE
	for line in strings.split_lines_iterator(&src) {
		i := strings.index(line, ":: proc(")
		if i <= 0 || line[0] == '\t' || line[0] == ' ' { continue }
		if strings.has_prefix(line, "push") || strings.has_prefix(line, "set_tweak") { continue }
		sig := line[i + 7:]
		if b := strings.index(sig, " {"); b > 0 { sig = sig[:b] }
		append(&cache, [2]string{strings.trim_space(line[:i]), sig})
	}
	append(&cache, [2]string{"WHITE", "Color"}, [2]string{"BLACK", "Color"}, [2]string{"Color", "type"}, [2]string{"Vec2", "type"})
	return cache[:]
}

// "circle", "(center: Vec2, radius: f32, color: Color)" → circle(???, ???, ???)
@(private = "file")
blank_call :: proc(name, sig: string) -> string {
	if !strings.has_prefix(sig, "(") { return name }
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, name)
	depth, from := 0, 1
	strings.write_byte(&b, '(')
	first := true
	for c, i in sig {
		if c == '(' || c == '[' || c == '{' { depth += 1 }
		if c == ')' || c == ']' || c == '}' { depth -= 1 }
		if !(depth == 1 && c == ',') && depth != 0 { continue }
		part := strings.trim_space(sig[from:i])
		from = i + 1
		if part != "" && !strings.contains(part, "=") && !strings.contains(part, "..") {
			if !first { strings.write_string(&b, ", ") }
			strings.write_string(&b, "???")
			first = false
		}
		if depth == 0 { break }
	}
	strings.write_byte(&b, ')')
	return strings.to_string(b)
}

// Do the letters of `word` appear in `name`, in order?
matches :: proc(name, word: string) -> bool {
	i := 0
	want := strings.to_lower(word, context.temp_allocator)
	for c in strings.to_lower(name, context.temp_allocator) { if i < len(want) && c == rune(want[i]) { i += 1 } }
	return i == len(want)
}

complete :: proc() {
	db := ed.db
	clear(&ed.choices)
	ed.choice, ed.chosen = 0, false
	alloc := virtual.arena_allocator(&ed.arena)
	add_choice :: proc(label, detail, insert: string, action := -1) {
		if len(ed.choices) < 200 { append(&ed.choices, Choice{label, detail, insert, action}) }
	}
	if ed.mode == .Palette {
		text := field_str(&ed.input)
		word, _ := strings.replace_all(text, " ", "", context.temp_allocator)
		for exact in ([2]bool{true, false}) {
			for a, i in legal_actions(db, ed.sel, true) {
				full, _ := strings.replace_all(fmt.tprintf("%s%s", a.group, a.label), " ", "", context.temp_allocator)
				hit := strings.contains(strings.to_lower(full, context.temp_allocator), strings.to_lower(word, context.temp_allocator))
				if hit != exact || (!hit && !matches(full, word)) { continue }
				add_choice(strings.clone(a.label, alloc), a.group, "", i)
			}
			if word == "" { break }
		}
		return
	}
	if ed.mode == .Rename || ed.mode == .Comment { return }
	if ed.mode == .Note {
		for n in ([][2]string{{"tweak(0, 10)", "live slider"}, {"state", "survives hot reload"}, {"init", "runs once"}, {"frame", "runs every frame"}, {"test", "run by the test tool"}, {"private", "Odin attribute"}}) { if matches(n[0], field_str(&ed.input)) { add_choice(n[0], n[1], n[0]) } }
		return
	}
	_, word, before := fragment(&ed.input)
	if strings.has_suffix(before, ".") { complete_member(strings.trim_suffix(before, "."), word, add_choice, alloc); return }
	if word == "" && field_str(&ed.input) != "" && ed.input.picked == 0 { return }

	slot, _, _ := slot_of(db, ed.sel)
	if ed.mode == .Inside { slot = SHAPES[get(db, ed.sel).kind].rest }
	want := expected_type(db, ed.sel) if ed.mode == .Replace else Ty{}
	names := make([dynamic]Id, context.temp_allocator)
	visible(db, ed.sel, &names)
	if ed.mode == .Inside { b := get(db, ed.sel); if b.kind == .Block { #reverse for k in b.kids { if get(db, k).kind == .Var { inject_at(&names, 0, k) } } } }
	if ed.mode == .After && get(db, ed.sel).kind == .Var { inject_at(&names, 0, ed.sel) }
	if e := get(db, type_target(db, want)); e.kind == .Enum { for m in e.kids[1:] { if mn := get(db, m); mn.kind == .Member && matches(mn.name, word) { add_choice(strings.clone(fmt.tprintf(".%s", mn.name), alloc), "member", strings.clone(fmt.tprintf(".%s", mn.name), alloc)) } } }
	for pass in 0 ..< 2 { // the wanted type first
		seen := make(map[string]bool, 64, context.temp_allocator)
		for d in names {
			n := get(db, d)
			if seen[n.name] || !matches(n.name, word) || n.name == word { continue }
			seen[n.name] = true
			value := get(db, kid(db, d, 1)).kind
			detail, insert := type_label(db, declared_type(db, d)), n.name
			t := declared_type(db, d)
			if n.kind == .Import { detail, insert = "package", strings.clone(fmt.tprintf("%s.", n.name), alloc) }
			if n.kind == .Const && value == .Proc {
				detail = "proc"
				insert = strings.clone(call_template(db, d), alloc)
				if r := get(db, get(db, n.kids[1]).kids[1]); len(r.kids) == 1 { t = declared_type(db, r.kids[0]); detail = fmt.tprintf("proc → %s", type_label(db, t)) }
			} else if n.kind == .Const && value >= .Struct { detail = "type" }
			good := (want.node != NONE || want.name != "") && same_type(db, t, want)
			if good != (pass == 0) { continue }
			add_choice(n.name, strings.clone(detail, alloc), insert)
		}
	}
	if slot.cat == .Stmt { for s in ([][2]string{{"if", "if ??? {}"}, {"for", "for ??? {}"}, {"return", "return ???"}, {"switch", "switch ??? {}"}, {"defer", "defer ???"}}) { if word != "" && strings.has_prefix(s[0], word) { add_choice(s[0], "statement", s[1]) } } }
	if slot.cat == .Decl { for s in ([][2]string{{"proc", "name :: proc() {}"}, {"struct", "Name :: struct {}"}, {"enum", "Name :: enum {}"}, {"import", `import "core:fmt"`}}) { if matches(s[0], word) { add_choice(s[0], "declaration", s[1]) } } }
	if word != "" {
		for b in BUILTIN_TYPES { if strings.has_prefix(b, word) && b != word { add_choice(b, "type", b) } }
		for b in BUILTIN_VALUES { if len(b) > 2 && strings.has_prefix(b, word) && b != word { add_choice(b, "builtin", b) } }
	}
}

// What can follow the dot? Parse the text before it in place, ask for its type,
// and throw the experiment away.
@(private = "file")
complete_member :: proc(before, word: string, add_choice: proc(a, b, c: string, d := -1), alloc: mem.Allocator) {
	db := ed.db
	at := len(before)
	depth := 0
	for at > 0 {
		c := before[at - 1]
		if c == ')' || c == ']' { depth += 1 } else if c == '(' || c == '[' { if depth == 0 { break }; depth -= 1 } else if depth == 0 && !(c == '_' || c == '.' || c == '^' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) { break }
		at -= 1
	}
	base := before[at:]
	if base == "" {
		e := get(db, type_target(db, expected_type(db, ed.sel)))
		if e.kind == .Enum { for m in e.kids[1:] { if n := get(db, m); n.kind == .Member && matches(n.name, word) { add_choice(n.name, "member", n.name) } } }
		return
	}
	if imp := lookup(db, ed.sel, base); imp != NONE && get(db, imp).kind == .Import {
		if get(db, imp).text == "gfx" { for g in gfx_names() { if matches(g[0], word) { add_choice(g[0], g[1], strings.clone(blank_call(g[0], g[1]), alloc)) } } }
		return
	}
	begin(db, ME, "peek")
	defer rollback(db)
	nodes, err := parse_source(db, fmt.tprintf("peek__ := %s", base), .Stmt)
	if err != "" { return }
	// Hang the probe where names resolve as they do at the cursor.
	stmt := ed.sel
	for stmt != NONE { s, f, ok := slot_of(db, stmt); if !ok { return }; if !f && (s.cat == .Stmt || s.cat == .Decl) { break }; stmt = get(db, stmt).parent }
	i, _, _ := position(db, stmt)
	after := 1 if ed.mode == .After && stmt == ed.sel else 0
	splice(db, get(db, stmt).parent, i + after, 0, nodes)
	settle(db)
	expr := kid(db, nodes[0], 1)
	target := type_target(db, type_of(db, expr))
	if n := get(db, expr); n.kind == .Ref && get(db, n.ref).kind == .Const { target = type_target(db, expr) }
	list := make([dynamic]Id, context.temp_allocator)
	using_fields(db, target, &list, 0)
	if get(db, target).kind == .Enum { for m in get(db, target).kids[1:] { append(&list, m) } }
	for f in list { n := get(db, f); if n.name != "" && n.name != word && matches(n.name, word) { add_choice(strings.clone(n.name, alloc), strings.clone(type_label(db, declared_type(db, f)) if n.kind == .Field else "member", alloc), strings.clone(n.name, alloc)) } }
}
