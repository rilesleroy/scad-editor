package grove

// Model Context Protocol server over stdio: newline-delimited JSON-RPC 2.0.
// It works directly on the .grove file, so it runs with or without the editor;
// when the editor is open, it notices each change and hot-reloads.

import "core:bufio"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import gfx "../runtime/gfx"

INSTRUCTIONS :: `grove is a codebase stored as a tree in one binary file. There is no source text on disk: read and change the tree with these tools.
The language is Odin plus: ??? (a hole), @note(args) on declarations, #run expr (evaluated at compile time), struct field defaults (hp: int = 100), and "for items { it; it_index }".
Every node has a stable id, shown as #12. Uses are bound to declarations by id, so rename with edit/rename and never by rewriting text.
Work loop: overview -> read -> define or edit (both compile and report errors by node id) -> test -> run (returns a picture and the program state).
@state marks the struct that survives hot reload, @init and @frame take ^State, @tweak(lo, hi) puts a constant on a live slider, @test marks a test.
Draw and read input through "import "gfx"" (gfx.circle, gfx.rect, gfx.line, gfx.ring, gfx.triangle, gfx.text, gfx.down(.Left), gfx.mouse(), gfx.dt(), gfx.size(), gfx.rgb, gfx.hsv, gfx.fade).
For policies that pick from a list rather than write code, use observe and act.`

TOOLS :: #load("../runtime/mcp_tools.json", string)

@(private = "file")
Server :: struct {
	path:   string,
	author: string,
	player: Player,
	loaded: u64,
}

@(private = "file")
q :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	json.write_quoted_json_string(strings.to_writer(&b), s)
	return strings.to_string(b)
}

mcp_main :: proc(path: string) -> int {
	db, err := load(path)
	if err != "" { fmt.eprintln(err); return 1 }
	db_destroy(db)
	s := Server{path = path, author = "agent"}
	defer player_close(&s.player)
	r: bufio.Reader
	bufio.reader_init(&r, os.to_reader(os.stdin), 1 << 16)
	for {
		line, e := bufio.reader_read_string(&r, '\n')
		if e != nil && line == "" { return 0 }
		if reply := handle(&s, strings.trim_space(line)); reply != "" {
			os.write_string(os.stdout, reply)
			os.write_string(os.stdout, "\n")
		}
		delete(line)
		free_all(context.temp_allocator)
		if e != nil { return 0 }
	}
}

@(private = "file")
handle :: proc(s: ^Server, line: string) -> string {
	if line == "" { return "" }
	v, e := json.parse_string(line, .JSON, true, context.temp_allocator)
	if e != nil { return `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"parse error"}}` }
	req, is_obj := v.(json.Object)
	if !is_obj { return `{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"invalid request"}}` }
	id_value, has_id := req["id"]
	method := jstr(req, "method")
	if !has_id || method == "" { return "" } // notifications, and responses to requests we never send
	id := "null"
	if data, me := json.marshal(id_value, allocator = context.temp_allocator); me == nil { id = string(data) }
	params, _ := req["params"].(json.Object)

	ok :: proc(id, result: string) -> string { return strings.concatenate({`{"jsonrpc":"2.0","id":`, id, `,"result":`, result, `}`}, context.temp_allocator) }
	switch method {
	case "initialize":
		want := jstr(params, "protocolVersion")
		version := "2025-06-18"
		switch want { case "2024-11-05", "2025-03-26", "2025-06-18": version = want }
		if info, has := params["clientInfo"].(json.Object); has { if n := jstr(info, "name"); n != "" { s.author = strings.clone(n) } }
		return ok(id, strings.concatenate({`{"protocolVersion":`, q(version), `,"capabilities":{"tools":{}},"serverInfo":{"name":"grove","version":"0.1.0"},"instructions":`, q(INSTRUCTIONS), `}`}, context.temp_allocator))
	case "ping": return ok(id, "{}")
	case "tools/list":
		// The file is pretty-printed; the transport is one message per line.
		one_line, _ := strings.replace_all(TOOLS, "\n", " ", context.temp_allocator)
		return ok(id, strings.concatenate({`{"tools":`, one_line, `}`}, context.temp_allocator))
	case "tools/call":
		args, _ := params["arguments"].(json.Object)
		text, image, failed, known := call(s, jstr(params, "name"), args)
		if !known { return strings.concatenate({`{"jsonrpc":"2.0","id":`, id, `,"error":{"code":-32602,"message":"unknown tool"}}`}, context.temp_allocator) }
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprint(&b, `{"content":[{"type":"text","text":`, q(text), `}`, sep = "")
		if image != nil { fmt.sbprint(&b, `,{"type":"image","mimeType":"image/png","data":"`, base64.encode(image, allocator = context.temp_allocator) or_else "", `"}`, sep = "") }
		fmt.sbprint(&b, `]`, `,"isError":true}` if failed else `}`, sep = "")
		return ok(id, strings.to_string(b))
	}
	return strings.concatenate({`{"jsonrpc":"2.0","id":`, id, `,"error":{"code":-32601,"message":"method not found"}}`}, context.temp_allocator)
}

@(private = "file")
jstr :: proc(o: json.Object, key: string) -> string { v, _ := o[key].(json.String); return v }
@(private = "file")
jint :: proc(o: json.Object, key: string, fallback := 0) -> int {
	#partial switch v in o[key] { case json.Integer: return int(v); case json.Float: return int(v) }
	return fallback
}
@(private = "file")
jbool :: proc(o: json.Object, key: string, fallback: bool) -> bool { v, ok := o[key].(json.Boolean); return v if ok else fallback }

// A node by id (12, "12", "#12") or by declaration name.
@(private = "file")
jnode :: proc(db: ^DB, o: json.Object, key: string) -> Id {
	#partial switch v in o[key] {
	case json.Integer: return Id(max(v, 0))
	case json.Float: return Id(max(v, 0))
	case json.String:
		t := strings.trim_prefix(v, "#")
		n, digits := 0, len(t) > 0 && len(t) < 10
		for c in t { if c < '0' || c > '9' { digits = false }; n = n * 10 + int(c - '0') }
		return Id(n) if digits else find_decl(db, t)
	}
	return NONE
}

@(private = "file")
print_problems :: proc(b: ^strings.Builder, db: ^DB, list: []Problem) {
	for p in list {
		where_ := "" if p.node == NONE else fmt.tprintf("#%d", p.node)
		d := decl_of(db, p.node)
		in_ := fmt.tprintf(" in %s", get(db, d).name) if d != NONE && get(db, d).name != "" else ""
		code := flat_of(db, p.node) if p.node != NONE else ""
		if len(code) > 80 { code = fmt.tprintf("%s…", code[:78]) }
		fmt.sbprintf(b, "- %v %s%s: %s", p.severity, where_, in_, p.message)
		if code != "" && code != "???" { fmt.sbprintf(b, "   `%s`", code) }
		fmt.sbprintln(b)
	}
}

// Code with the id of the statement that starts each line.
annotated :: proc(db: ^DB, id: Id) -> string {
	v := view_make(db, false, context.temp_allocator)
	print_node(&v, id)
	b := strings.builder_make(context.temp_allocator)
	for r in v.rows {
		node := r.node
		if node == NONE && r.count > 0 && r.first == 0 { node = id }
		label := fmt.tprintf("#%d", node) if node != NONE else ""
		fmt.sbprintf(&b, "%6s | ", label)
		for _ in 0 ..< r.indent { strings.write_string(&b, "    ") }
		for p in v.pieces[r.first:r.first + r.count] { strings.write_string(&b, p.text) }
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}
tree_text :: proc(db: ^DB, id: Id, depth: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	walk :: proc(b: ^strings.Builder, db: ^DB, id: Id, level, depth: int) {
		n := get(db, id)
		slot, _, ok := slot_of(db, id)
		if n.kind == .Empty { return }
		for _ in 0 ..< level { strings.write_string(b, "  ") }
		fmt.sbprintf(b, "#%d ", id)
		if ok { fmt.sbprintf(b, "%s: ", slot.name) }
		fmt.sbprintf(b, "%v", n.kind)
		if l := label_of(db, id); l != "" { fmt.sbprintf(b, " %s", l) }
		if n.ref != NONE { fmt.sbprintf(b, " -> #%d", n.ref) }
		if n.flags != {} { fmt.sbprintf(b, " %v", n.flags) }
		strings.write_byte(b, '\n')
		if depth == 0 { return }
		for k in n.notes { walk(b, db, k, level + 1, depth - 1) }
		for k in n.kids { walk(b, db, k, level + 1, depth - 1) }
	}
	walk(&b, db, id, 0, depth)
	return strings.to_string(b)
}

// First line of a declaration: its signature.
headline :: proc(db: ^DB, id: Id) -> string {
	v := view_make(db, false, context.temp_allocator)
	v.flat = true
	print_node(&v, id)
	s := strings.trim_space(view_text(&v, context.temp_allocator))
	n := get(db, id)
	if n.kind == .Const && get(db, n.kids[1]).kind == .Proc { if e, ok := v.extents[get(db, n.kids[1]).kids[2]]; ok && e[0] > 0 { b := strings.builder_make(context.temp_allocator); for p in v.pieces[:e[0]] { strings.write_string(&b, p.text) }; s = strings.trim_space(strings.to_string(b)) } }
	if len(s) > 160 { cut := 158; for cut > 0 && s[cut] & 0xC0 == 0x80 { cut -= 1 }; s = strings.concatenate({s[:cut], "…"}, context.temp_allocator) }
	return s
}

@(private = "file")
Edit_Args :: struct { args: json.Object, touched: [dynamic]Id }

@(private = "file")
parse_op :: proc(db: ^DB, o: json.Object) -> (op: Op, err: string) {
	op.target = jnode(db, o, "id")
	op.source = jstr(o, "source")
	op.index = jint(o, "index", -1)
	op.dest = jnode(db, o, "parent")
	switch jstr(o, "op") {
	case "replace": op.kind = .Replace
	case "insert": op.kind = .Insert; if op.target == NONE { op.target = op.dest }
	case "insert_after": op.kind = .Insert_After
	case "insert_before": op.kind = .Insert_Before
	case "wrap": op.kind = .Wrap
	case "delete": op.kind = .Delete
	case "unwrap": op.kind = .Unwrap
	case "rename": op.kind = .Rename; if n := jstr(o, "name"); n != "" { op.source = n }
	case "set_text": op.kind = .Set_Text
	case "move": op.kind = .Move
	case "note": op.kind = .Set_Note
	case "remove_note": op.kind = .Clear_Note
	case "toggle": op.kind = .Set_Flag
	case: return op, fmt.tprintf("unknown op '%s'", jstr(o, "op"))
	}
	if op.target == NONE { return op, "op needs the id of an existing node" }
	return op, ""
}

// What an agent wants to know after every edit, in one message.
@(private = "file")
report :: proc(s: ^Server, db: ^DB, changed: bool, touched: []Id, compile: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "revision %d%s\n", db.revision, "" if changed else " (no change)")
	shown := make(map[Id]bool, 8, context.temp_allocator)
	for t in touched {
		d := decl_of(db, t)
		if d == NONE || shown[d] || !alive(db, d) { continue }
		shown[d] = true
		if len(shown) <= 4 { fmt.sbprintf(&b, "\n%s", annotated(db, d)) }
	}
	probs := problems(db)
	clean := true
	if compile { bd := build(db); probs = bd.problems; clean = bd.ok }
	if clean && len(probs) == 0 { fmt.sbprintln(&b, "\ncompiles cleanly" if compile else "\nno problems in the tree") } else {
		fmt.sbprintf(&b, "\n%d problem(s)\n", len(probs))
		print_problems(&b, db, probs[:min(len(probs), 40)])
	}
	return strings.to_string(b)
}

@(private = "file")
call :: proc(s: ^Server, name: string, args: json.Object) -> (text: string, image: []u8, failed: bool, known: bool) {
	known = true
	b := strings.builder_make(context.temp_allocator)
	db: ^DB
	err: string
	defer db_destroy(db)

	switch name {
	case "define", "edit", "undo", "redo", "act": // these load the file themselves, under the lock
	case:
		db, err = load(s.path)
		if err != "" { return err, nil, true, true }
	}

	switch name {
	case "overview":
		fmt.sbprintf(&b, "%s  revision %d  %d declarations\n\n", s.path, db.revision, len(get(db, db.root).kids))
		for k in get(db, db.root).kids { if get(db, k).kind != .Comment { fmt.sbprintf(&b, "#%d %s\n", k, headline(db, k)) } }
		probs := problems(db)
		fmt.sbprintf(&b, "\n%d problem(s) in the tree\n", len(probs))
		print_problems(&b, db, probs)

	case "read":
		list := make([dynamic]Id, context.temp_allocator)
		if arr, ok := args["ids"].(json.Array); ok { for v in arr { o := make(json.Object, context.temp_allocator); o["id"] = v; append(&list, jnode(db, o, "id")) } } else if "id" in args { append(&list, jnode(db, args, "id")) } else { append(&list, db.root) }
		for id in list {
			if !alive(db, id) { return "no such node; ids are numbers like 12 and names are top-level declarations", nil, true, true }
			fmt.sbprint(&b, tree_text(db, id, jint(args, "depth", 40)) if jstr(args, "format") == "tree" else annotated(db, id))
			fmt.sbprintln(&b)
		}

	case "search":
		needle := strings.to_lower(jstr(args, "query"), context.temp_allocator)
		if needle == "" { return "query is empty", nil, true, true }
		hits := 0
		for n in db.nodes {
			if n.kind == .Invalid || hits >= 60 { continue }
			label := n.text if n.kind == .Comment || n.kind == .Literal || n.kind == .Ident || n.kind == .Selector else n.name
			if label == "" || !strings.contains(strings.to_lower(label, context.temp_allocator), needle) { continue }
			hits += 1
			code := flat_of(db, n.id)
			if len(code) > 100 { code = fmt.tprintf("%s…", code[:98]) }
			fmt.sbprintf(&b, "#%d %v in %s (%d uses): %s\n", n.id, n.kind, get(db, decl_of(db, n.id)).name, len(users_of(db, n.id)), code)
		}
		if hits == 0 { fmt.sbprintln(&b, "no matches") }

	case "references":
		id := jnode(db, args, "id")
		if r := get(db, id).ref; r != NONE { id = r }
		if !alive(db, id) { return "no such node", nil, true, true }
		users := users_of(db, id)
		fmt.sbprintf(&b, "#%d %s has %d use(s)\n", id, label_of(db, id), len(users))
		for u in users {
			stmt := u
			for { slot, _, ok := slot_of(db, stmt); if !ok || slot.cat == .Stmt || slot.cat == .Decl || slot.cat == .Field { break }; stmt = get(db, stmt).parent }
			fmt.sbprintf(&b, "#%d in %s: %s\n", u, get(db, decl_of(db, u)).name, headline(db, stmt))
		}

	case "define", "edit":
		ea := Edit_Args{args = args}
		ea.touched.allocator = context.temp_allocator
		label := jstr(args, "label")
		if label == "" { label = name }
		changed: bool
		db, changed, err = transact(s.path, s.author, label, u64(jint(args, "base_revision")), &ea, (proc(db: ^DB, data: rawptr) -> string {
			ea := cast(^Edit_Args)data
			src := jstr(ea.args, "source")
			ids, e := define(db, src)
			append(&ea.touched, ..ids)
			return e
		}) if name == "define" else (proc(db: ^DB, data: rawptr) -> string {
			ea := cast(^Edit_Args)data
			ops, ok := ea.args["ops"].(json.Array)
			if !ok || len(ops) == 0 { return "ops must be a non-empty list" }
			for v, i in ops {
				o, is_obj := v.(json.Object)
				if !is_obj { return fmt.tprintf("op %d is not an object", i) }
				op, pe := parse_op(db, o)
				if pe != "" { return fmt.tprintf("op %d: %s (nothing was changed)", i, pe) }
				focus, e := apply(db, op)
				if e != "" { return fmt.tprintf("op %d: %s (nothing was changed)", i, e) }
				append(&ea.touched, focus)
			}
			return ""
		}))
		if err != "" { return strings.clone(err, context.temp_allocator), nil, true, true }
		return report(s, db, changed, ea.touched[:], jbool(args, "compile", true)), nil, false, true

	case "undo", "redo":
		revs: []Revision
		db, revs, err = time_travel(s.path, clamp(jint(args, "count", 1), 1, 100), name == "redo")
		if err != "" { return err, nil, true, true }
		for r in revs { fmt.sbprintf(&b, "%s r%d by %s: %s\n", "undid" if name == "undo" else "redid", r.seq, r.author, r.label) }
		fmt.sbprintf(&b, "now at revision %d\n", db.revision)

	case "history":
		n := clamp(jint(args, "limit", 20), 1, 200)
		for i := len(db.history) - 1; i >= max(0, len(db.history) - n); i -= 1 {
			r := db.history[i]
			fmt.sbprintf(&b, "%s r%d by %s, %d node(s): %s\n", " " if i < db.cursor else "(undone)", r.seq, r.author, len(r.changes), r.label)
			if jbool(args, "changes", false) { for c in r.changes { fmt.sbprintf(&b, "    #%d %v %q -> %v %q\n", c.id, c.before.kind, c.before.name if c.before.name != "" else c.before.text, c.after.kind, c.after.name if c.after.name != "" else c.after.text) } }
		}

	case "check":
		bd := build(db)
		if bd.ok { fmt.sbprintf(&b, "compiles cleanly (%.0f ms)\n", bd.millis) } else { failed = true; fmt.sbprintln(&b, "does not compile") }
		print_problems(&b, db, bd.problems)
		for id, v in bd.baked { fmt.sbprintf(&b, "#%d #run %s = %s\n", id, flat_of(db, kid(db, id, 0)), v if len(v) < 200 else fmt.tprintf("%s…", v[:200])) }

	case "test":
		res, probs := run_tests(db)
		if len(probs) > 0 { print_problems(&b, db, probs); return strings.to_string(b), nil, true, true }
		passed := 0
		for r in res { if r.ok { passed += 1 }; fmt.sbprintf(&b, "%s #%d %s %s\n", "pass" if r.ok else "FAIL", r.node, r.name, "" if r.ok else fmt.tprintf("at #%d: %s", r.where_, r.message)) }
		fmt.sbprintf(&b, "%d of %d passed\n", passed, len(res))
		failed = passed != len(res)

	case "eval":
		value, probs := eval_source(db, jstr(args, "expr"))
		if len(probs) > 0 { print_problems(&b, db, probs); return strings.to_string(b), nil, true, true }
		fmt.sbprintln(&b, value)

	case "run":
		text, image, err = run_headless(s, db, args)
		if err != "" { return err, nil, true, true }
		return text, image, false, true

	case "observe":
		id := jnode(db, args, "id")
		if id == NONE { // go to the first hole, or the first declaration
			for p in problems(db) { if p.severity != .Error { id = p.node; break } }
			if id == NONE { id = kid(db, db.root, 0) if len(get(db, db.root).kids) > 0 else db.root }
		}
		if !alive(db, id) { return "no such node", nil, true, true }
		return observation(db, id, nil), nil, false, true

	case "act":
		Act :: struct { id: Id, action: int, label: string, focus: Id, args: json.Object }
		a := Act{args = args, action = jint(args, "action", -1)}
		if "revision" not_in args { return "act needs the revision its action number came from", nil, true, true }
		db, _, err = transact(s.path, s.author, "act", u64(max(jint(args, "revision"), 1)), &a, proc(db: ^DB, data: rawptr) -> string {
			a := cast(^Act)data
			a.id = jnode(db, a.args, "id")
			acts := legal_actions(db, a.id)
			if a.action < 0 || a.action >= len(acts) { return fmt.tprintf("action must be between 0 and %d", len(acts) - 1) }
			act := acts[a.action]
			db.label = str(db, act.label)
			e: string
			a.focus, e = apply(db, act.op)
			return e
		})
		if err != "" { return strings.clone(err, context.temp_allocator), nil, true, true }
		focus := a.focus
		if !alive(db, focus) { focus = db.root }
		if jbool(args, "compile", false) { bd := build(db); return observation(db, focus, &bd), nil, false, true }
		return observation(db, focus, nil), nil, false, true

	case: return "", nil, true, false
	}
	return strings.to_string(b), image, failed, true
}

// Compact JSON for policies: where we are, what can be done, how good things are.
@(private = "file")
observation :: proc(db: ^DB, id: Id, bd: ^Build) -> string {
	b := strings.builder_make(context.temp_allocator)
	n := get(db, id)
	holes, errors := 0, 0
	first := make([dynamic]Id, context.temp_allocator)
	for p in problems(db) { if p.severity == .Error { errors += 1 } else { holes += 1; append(&first, p.node) } }
	if bd != nil { for p in bd.problems { if p.origin != "tree" { errors += 1 } } }
	slot, _, _ := slot_of(db, id)
	fmt.sbprintf(&b, `{{"revision":%d,"id":%d,"kind":"%v","slot":%s,"expects":%s,"parent":%d,"children":[`, db.revision, id, n.kind, q(slot.name), q(type_label(db, expected_type(db, id))), n.parent)
	for k, i in n.kids { fmt.sbprintf(&b, "%s%d", "," if i > 0 else "", k) }
	context_node := id
	for { s, _, ok := slot_of(db, context_node); if !ok || s.cat == .Stmt || s.cat == .Decl { break }; context_node = get(db, context_node).parent }
	fmt.sbprintf(&b, `],"code":%s,"statement":%s,"holes":%d,"errors":%d,"open":[`, q(flat_of(db, id)[:min(len(flat_of(db, id)), 400)]), q(headline(db, context_node)), holes, errors)
	for h, i in first { if i < 64 { fmt.sbprintf(&b, "%s%d", "," if i > 0 else "", h) } }
	fmt.sbprint(&b, `],`)
	if bd != nil { fmt.sbprintf(&b, `"compiles":%v,`, bd.ok) }
	fmt.sbprint(&b, `"actions":[`)
	for a, i in legal_actions(db, id) { fmt.sbprintf(&b, "%s%s", "," if i > 0 else "", q(fmt.tprintf("%s: %s", a.group, a.label))) }
	fmt.sbprint(&b, `]}`)
	return strings.to_string(b)
}

@(private = "file")
run_headless :: proc(s: ^Server, db: ^DB, args: json.Object) -> (text: string, png: []u8, err: string) {
	b := strings.builder_make(context.temp_allocator)
	bd := build(db)
	if !bd.ok { print_problems(&b, db, bd.problems); return "", nil, fmt.tprintf("does not compile\n%s", strings.to_string(b)) }
	if !bd.playable { return "", nil, "nothing to run: mark one procedure with @frame" }
	if s.player.shared == nil {
		ok: bool
		if s.player, ok = player_open(s.path, "mcp"); !ok { return "", nil, "cannot start the player" }
	}
	p := &s.player
	fresh := !player_alive(p)
	if fresh || s.loaded != bd.hash { if !player_load(p, bd.lib) || !player_wait_loaded(p, 5 * time.Second) {
		if p.crashed { c := crash_problem(player_log(p), bd.marks, "runtime"); print_problems(&b, db, {c}); return "", nil, fmt.tprintf("crashed while starting\n%s", strings.to_string(b)) }
		return "", nil, fmt.tprintf("cannot load the program: %s", string(p.shared.error[:p.shared.error_len]))
	} }
	reloaded := !fresh && s.loaded != bd.hash
	s.loaded = bd.hash
	if jbool(args, "reset", false) { player_reset(p) }

	in_ := Input{size = {f32(clamp(jint(args, "width", 640), 16, 2048)), f32(clamp(jint(args, "height", 480), 16, 2048))}, dt = 1.0 / 60}
	if keys, ok := args["keys"].(json.Array); ok { for k in keys { if name, is_s := k.(json.String); is_s { for key in gfx.Key { if strings.equal_fold(fmt.tprint(key), name) { in_.keys += {key} } } } } }
	if m, ok := args["mouse"].(json.Array); ok && len(m) == 2 { for v, i in m { #partial switch x in v { case json.Integer: in_.mouse[i] = f32(x); case json.Float: in_.mouse[i] = f32(x) } } }
	in_.button = jbool(args, "button", false)
	frames := clamp(jint(args, "frames", 60), 1, 6000)
	for i in 0 ..< frames {
		in_.pressed = in_.keys if i == 0 else {}
		in_.clicked = in_.button && i == 0
		if !player_step(p, in_) || !player_wait_frame(p, 5 * time.Second) {
			why := "stopped responding (no frame for 5 seconds)"
			if !p.crashed { player_kill(p) }
			c := crash_problem(player_log(p), bd.marks, "runtime")
			if p.crashed { why = "crashed"; print_problems(&b, db, {c}) }
			return "", nil, fmt.tprintf("%s at frame %d of %d\n%s", why, i, frames, strings.to_string(b))
		}
	}
	f := player_frame(p)
	fmt.sbprintf(&b, "ran %d frame(s) at 1/60 s, time is now %.2f s", frames, f.time)
	if reloaded { fmt.sbprintf(&b, "; hot reloaded, kept %d state field(s), reset %d", p.shared.kept, p.shared.dropped) }
	fmt.sbprintf(&b, "\ndrew %d command(s)\n", f.count)
	if d := player_dump(p); d != "" { fmt.sbprintf(&b, "\nstate\n%s\n", d if len(d) < 6000 else fmt.tprintf("%s\n…", d[:6000])) }
	if l := strings.trim_space(player_log(p)); l != "" { fmt.sbprintf(&b, "\noutput\n%s\n", l[max(0, len(l) - 2000):]) }
	if jbool(args, "image", true) { png = render_png(f) }
	return strings.to_string(b), png, ""
}
