package grove

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

USAGE :: `grove: a structured editor for a codebase that is a binary file

  grove [edit] <file.grove>       open the editor
  grove new <file.grove>          create an empty codebase
  grove mcp <file.grove>          serve it to agents (MCP over stdio)

  grove print <file> [name]       show it as text (also a git textconv)
  grove tree <file> [name]        show the nodes
  grove define <file>             add or update declarations from stdin
  grove check | test <file>       compile, or run @test procedures
  grove eval <file> <expr>        evaluate an expression natively
  grove shot <file> <out.png> [frames]   run headless and save a picture
  grove log | undo | redo <file>  shared history
  grove info <file>               sections and sizes
`

main :: proc() { os.exit(run_cli(os.args[1:])) }

run_cli :: proc(args: []string) -> int {
	if len(args) == 0 {
		if path := app_document(); path != "" { return editor_main(path) }
		fmt.print(USAGE)
		return 0
	}
	cmd := args[0]
	if strings.has_suffix(cmd, ".grove") { return editor_main(cmd) }
	if cmd == "help" || cmd == "--help" || cmd == "-h" { fmt.print(USAGE); return 0 }
	if len(args) < 2 { fmt.eprint(USAGE); return 2 }
	path := args[1]
	arg := args[2] if len(args) > 2 else ""
	switch cmd {
	case "play": return player_main(path)
	case "mcp":  return mcp_main(path)
	case "edit":
		// `grove edit file --shot out.png 120` draws 120 frames, saves the window and exits.
		if arg == "--shot" && len(args) > 3 { n, _ := strconv.parse_int(args[4] if len(args) > 4 else "120"); return editor_main(path, args[3], n) }
		return editor_main(path)
	case "new":
		if e := create_project(path); e != "" { fmt.eprintln(e); return 1 }
		return 0
	case "define":
		data, e := os.read_entire_file(os.stdin, context.allocator)
		if e != nil { fmt.eprintln("cannot read stdin:", e); return 1 }
		src := string(data)
		author := os.get_env("USER", context.temp_allocator)
		if author == "" { author = "cli" }
		db, _, err := transact(path, author, "define", 0, &src, proc(db: ^DB, data: rawptr) -> string { _, e := define(db, (cast(^string)data)^); return e })
		defer db_destroy(db)
		if err != "" { fmt.eprintln(err); return 1 }
		return 0
	case "undo", "redo":
		db, revs, err := time_travel(path, 1, cmd == "redo")
		defer db_destroy(db)
		if err != "" { fmt.eprintln(err); return 1 }
		for r in revs { fmt.printfln("%s: r%d by %s: %s", cmd, r.seq, r.author, r.label) }
		return 0
	}

	db, err := load(path)
	if err != "" { fmt.eprintln(err); return 1 }
	defer db_destroy(db)
	show :: proc(db: ^DB, probs: []Problem) {
		for p in probs { fmt.printfln("%v #%d in %s: %s\n    %s", p.severity, p.node, get(db, decl_of(db, p.node)).name, p.message, headline(db, p.node) if p.node != NONE else "") }
	}
	switch cmd {
	case "print", "tree":
		id := db.root
		if arg != "" { id = find_decl(db, arg); if id == NONE { fmt.eprintfln("nothing is named %s", arg); return 1 } }
		fmt.println(source_of(db, id) if cmd == "print" else tree_text(db, id, 1000))
	case "check":
		b := build(db)
		show(db, b.problems)
		fmt.printfln("%s in %.0f ms", "ok" if b.ok else "failed", b.millis)
		return 0 if b.ok else 1
	case "test":
		res, probs := run_tests(db)
		show(db, probs)
		bad := len(probs)
		for r in res { fmt.printfln("%s %s %s", "pass" if r.ok else "FAIL", r.name, r.message); if !r.ok { bad += 1 } }
		return 0 if bad == 0 else 1
	case "eval":
		v, probs := eval_source(db, arg)
		show(db, probs)
		if len(probs) > 0 { return 1 }
		fmt.println(v)
	case "shot": return shot(db, arg, args[3] if len(args) > 3 else "120")
	case "log":
		for r, i in db.history { fmt.printfln("%s r%d  %s  %d nodes  %s", " " if i < db.cursor else "x", r.seq, r.author, len(r.changes), r.label) }
	case "info":
		live := 0
		for n in db.nodes { if n.kind != .Invalid { live += 1 } }
		fmt.printfln("revision %d, %d live nodes, %d revisions kept", db.revision, live, len(db.history))
		for s in db.sections { fmt.printfln("  %s  at %d, %d bytes", s.tag, s.offset, s.length) }
	case: fmt.eprint(USAGE); return 2
	}
	return 0
}

shot :: proc(db: ^DB, out, frames: string) -> int {
	b := build(db)
	if !b.ok || !b.playable { fmt.eprintln("does not compile, or nothing is marked @frame"); return 1 }
	p, ok := player_open(db.path, "shot")
	if !ok { return 1 }
	defer player_close(&p)
	if !player_load(&p, b.lib) || !player_wait_loaded(&p, 5 * time.Second) { fmt.eprintln(player_log(&p)); return 1 }
	n, _ := strconv.parse_int(frames)
	for _ in 0 ..< max(n, 1) {
		if !player_step(&p, Input{size = {960, 600}, dt = 1.0 / 60}) || !player_wait_frame(&p, 5 * time.Second) { fmt.eprintln(player_log(&p)); return 1 }
	}
	return 0 if os.write_entire_file(out, render_png(player_frame(&p))) == nil else 1
}

// Double-clicked as Grove.app: open the demo, from a copy that can be edited.
app_document :: proc() -> string {
	exe, e := os.get_executable_path(context.temp_allocator)
	at := strings.index(exe, ".app/Contents/MacOS/")
	if e != nil || at < 0 { return "" }
	home, he := os.user_home_dir(context.temp_allocator)
	if he != nil { return "" }
	dir := fmt.tprintf("%s/Grove", home)
	path := fmt.aprintf("%s/orchard.grove", dir)
	if !os.exists(path) {
		_ = os.make_directory(dir)
		data, re := os.read_entire_file(fmt.tprintf("%s.app/Contents/Resources/orchard.grove", exe[:at]), context.temp_allocator)
		if re != nil || os.write_entire_file(path, data) != nil { return "" }
	}
	return path
}
