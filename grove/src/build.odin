package grove

// Driving the Odin compiler, evaluating #run, running tests, and carrying every
// message back to the node it is about.

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

LIB_NAME :: "module.dylib" when ODIN_OS == .Darwin else "module.so"

Build :: struct {
	ok:       bool, // nothing blocks running it
	playable: bool,
	lib:      string,
	hash:     u64,
	problems: []Problem,
	baked:    map[Id]string,
	marks:    []Mark,
	millis:   f64,
	revision: u64,
}

find_odin :: proc() -> string {
	if e := os.get_env("GROVE_ODIN", context.temp_allocator); e != "" { return e }
	dirs := make([dynamic]string, context.temp_allocator)
	path := os.get_env("PATH", context.temp_allocator)
	append(&dirs, ..strings.split(path, ":", context.temp_allocator))
	// An app opened from Finder does not get the shell's PATH.
	append(&dirs, "/opt/homebrew/bin", "/usr/local/bin")
	if home, e := os.user_home_dir(context.temp_allocator); e == nil { append(&dirs, fmt.tprintf("%s/odin", home), fmt.tprintf("%s/Odin", home)) }
	for d in dirs {
		p := fmt.tprintf("%s/odin", d)
		if d != "" && os.is_file(p) { return p }
	}
	return ""
}

Exec :: struct { ok, timed_out: bool, exit_code, signal: int, out, err: string }

// Run a command with a time limit, capturing output through files.
exec :: proc(cmd: []string, dir: string, limit: time.Duration) -> (r: Exec) {
	base := fmt.tprintf("%s/exec-%d-%d", dir, os.get_pid(), time.now()._nsec)
	out_path, err_path := fmt.tprintf("%s.out", base), fmt.tprintf("%s.err", base)
	defer { os.remove(out_path); os.remove(err_path) }
	{
		fo, e1 := os.open(out_path, {.Write, .Create, .Trunc}, os.perm(0o644))
		fe, e2 := os.open(err_path, {.Write, .Create, .Trunc}, os.perm(0o644))
		if e1 != nil || e2 != nil { r.err = "cannot write to the build directory"; return }
		p, e := os.process_start({command = cmd, stdout = fo, stderr = fe})
		os.close(fo); os.close(fe)
		if e != nil { r.err = fmt.tprintf("cannot run %s: %v", cmd[0], e); return }
		state, we := os.process_wait(p, limit)
		if we != nil {
			_ = os.process_kill(p)
			_, _ = os.process_wait(p)
			r.timed_out = true
		}
		r.exit_code = state.exit_code
		r.signal = state.signal
		r.ok = state.exited && state.exit_code == 0 && state.signal == 0 && !r.timed_out
	}
	read :: proc(path: string) -> string {
		f, e := os.open(path)
		if e != nil { return "" }
		defer os.close(f)
		buf := make([]u8, 1 << 20, context.temp_allocator)
		n, _ := os.read_full(f, buf)
		return string(buf[:n])
	}
	r.out = read(out_path)
	r.err = read(err_path)
	return
}

@(private = "file")
write_file :: proc(path, text: string) -> bool {
	tmp := fmt.tprintf("%s.%d-%d", path, os.get_pid(), time.now()._nsec)
	if os.write_entire_file(tmp, text) != nil { return false }
	return os.rename(tmp, path) == nil
}

@(private = "file")
stage :: proc(root: string, l: Lowered) -> string {
	dir := fmt.tprintf("%s/%016x", root, l.hash)
	os.make_directory_all(fmt.tprintf("%s/gfx", dir))
	write_file(fmt.tprintf("%s/main.odin", dir), l.main)
	write_file(fmt.tprintf("%s/support.odin", dir), SUPPORT_SOURCE)
	write_file(fmt.tprintf("%s/gfx/gfx.odin", dir), GFX_SOURCE)
	if l.module != "" { write_file(fmt.tprintf("%s/module.odin", dir), l.module) }
	return dir
}

@(private = "file")
compiler_problems :: proc(r: Exec, l: Lowered, origin: string, out: ^[dynamic]Problem) {
	at := strings.index_byte(r.err, '{')
	text := r.err[at:] if at >= 0 else ""
	if text == "" { at = strings.index_byte(r.out, '{'); text = r.out[at:] if at >= 0 else "" }
	Pos :: struct { file: string, line, column: int }
	Error :: struct { type: string, pos: Pos, msgs: []string }
	Report :: struct { error_count: int, errors: []Error }
	rep: Report
	before := len(out)
	if text != "" && json.unmarshal_string(text, &rep, allocator = context.temp_allocator) == nil {
		for e in rep.errors {
			if e.type != "error" { continue }
			node := NONE
			if strings.has_suffix(e.pos.file, "main.odin") { node = node_at_mark(l.marks, e.pos.line, e.pos.column) }
			msg := strings.join(e.msgs, "\n", context.temp_allocator)
			if strings.has_suffix(e.pos.file, "module.odin") { msg = fmt.tprintf("in generated glue: %s", msg) }
			append(out, Problem{node, .Error, strings.clone(msg), origin})
		}
	}
	if len(out) == before {
		msg := "the compiler took too long" if r.timed_out else strings.trim_space(r.err)
		if msg == "" { msg = strings.trim_space(r.out) }
		if msg == "" { msg = "the compiler failed without a message" }
		append(out, Problem{NONE, .Error, strings.clone(msg[:min(len(msg), 2000)]), origin})
	}
}

// Find a crash report of the form "file(line:col) message" in a program's output.
crash_problem :: proc(log: string, marks: []Mark, origin: string) -> Problem {
	lines := strings.split_lines(log, context.temp_allocator)
	#reverse for l in lines {
		i := strings.index(l, "main.odin(")
		if i < 0 { continue }
		rest := l[i + len("main.odin("):]
		close := strings.index_byte(rest, ')')
		if close < 0 { continue }
		parts := strings.split(rest[:close], ":", context.temp_allocator)
		if len(parts) != 2 { continue }
		line, _ := strconv.parse_int(parts[0])
		col, _ := strconv.parse_int(parts[1])
		return Problem{node_at_mark(marks, line, col), .Error, strings.clone(strings.trim_space(rest[close + 1:])), origin}
	}
	msg := strings.trim_space(log)
	if len(msg) > 400 { msg = msg[len(msg) - 400:] }
	return Problem{NONE, .Error, strings.clone(msg if msg != "" else "the program crashed (no message)"), origin}
}

// ---------------------------------------------------------------------------
// #run

@(private = "file")
probe :: proc(root, odin: string, l: Lowered) -> (exe: string, dir: string, r: Exec) {
	dir = stage(root, l)
	exe = fmt.tprintf("%s/probe", dir)
	if os.is_file(exe) { r.ok = true; return }
	tmp := fmt.tprintf("%s-%d", exe, os.get_pid())
	r = exec({odin, "build", dir, fmt.tprintf("-out:%s", tmp), "-o:none", "-json-errors"}, dir, 60 * time.Second)
	if r.ok { r.ok = os.rename(tmp, exe) == nil }
	return
}

// Evaluate expression nodes natively and return each value as Odin source.
evaluate :: proc(db: ^DB, root, odin: string, exprs: []Id, baked: ^map[Id]string, origin: string, out: ^[dynamic]Problem) -> bool {
	l := lower_probe(db, exprs, nil, baked^)
	exe, dir, r := probe(root, odin, l)
	if !r.ok { compiler_problems(r, l, origin, out); return false }
	// The result is a function of the program text, so it is cached with it.
	cache := fmt.tprintf("%s/result", dir)
	text := ""
	if data, e := os.read_entire_file(cache, context.temp_allocator); e == nil { text = string(data) } else {
		run := exec({exe}, dir, 10 * time.Second)
		if !run.ok {
			if run.timed_out { append(out, Problem{exprs[0], .Error, "took longer than 10 seconds", origin}) } else {
				p := crash_problem(run.err, l.marks, origin)
				if p.node == NONE { p.node = exprs[0] }
				append(out, p)
			}
			return false
		}
		text = run.out
		write_file(cache, text)
	}
	for {
		a := strings.index_byte(text, 1)
		if a < 0 { break }
		text = text[a + 1:]
		b := strings.index_byte(text, 3)
		if b < 0 { break }
		parts := strings.split_n(text[:b], "\x02", 3, context.temp_allocator)
		text = text[b + 1:]
		if len(parts) != 3 { continue }
		id, _ := strconv.parse_int(parts[0])
		type, _ := strings.replace_all(parts[1], "main.", "", context.temp_allocator)
		value, _ := strings.replace_all(parts[2], "main.", "", context.temp_allocator)
		if strings.has_prefix(value, "{") { value = strings.concatenate({type, value}, context.temp_allocator) } else {
			switch type { // keep the type, or `f32(3)` would come back as the integer 3
			case "f16", "f32", "f64", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "uint": value = fmt.tprintf("%s(%s)", type, value)
			}
		}
		baked[Id(id)] = strings.clone(value)
	}
	for e in exprs { if e not_in baked { append(out, Problem{e, .Error, "produced no value", origin}); return false } }
	return true
}

@(private = "file")
bake_runs :: proc(db: ^DB, root, odin: string, only: map[Id]bool, baked: ^map[Id]string, out: ^[dynamic]Problem) -> bool {
	todo := make([dynamic]Id, context.temp_allocator)
	for n in db.nodes {
		if n.kind != .Run { continue }
		nested := false
		for at := n.parent; at != NONE; at = get(db, at).parent { if get(db, at).kind == .Run { nested = true } }
		if nested || (only != nil && decl_of(db, n.id) not_in only) { continue }
		append(&todo, n.id)
	}
	for len(todo) > 0 {
		ready, later := make([dynamic]Id, context.temp_allocator), make([dynamic]Id, context.temp_allocator)
		for r in todo {
			blocked := false
			reach := closure(db, {kid(db, r, 0)})
			for d in reach { for o in todo { if o != r && decl_of(db, o) == d { blocked = true }; if o == r && decl_of(db, r) == d { blocked = true } } }
			append(&later if blocked else &ready, r)
		}
		if len(ready) == 0 {
			for r in later { append(out, Problem{r, .Error, "this #run depends on its own result", "#run"}) }
			return false
		}
		if !evaluate(db, root, odin, ready[:], baked, "#run", out) { return false }
		todo = later
	}
	return true
}

// ---------------------------------------------------------------------------

build :: proc(db: ^DB) -> Build {
	start := time.now()
	b := Build{revision = db.revision}
	out := make([dynamic]Problem)
	build_into(db, &b, &out)
	b.problems = out[:]
	b.millis = time.duration_milliseconds(time.since(start))
	return b
}

@(private = "file")
build_into :: proc(db: ^DB, b: ^Build, out: ^[dynamic]Problem) {
	blocked := false
	for p in problems(db, context.allocator) {
		append(out, p)
		if p.severity != .Hint { blocked = true }
	}
	if blocked { return }
	odin := find_odin()
	if odin == "" { append(out, Problem{NONE, .Error, "the Odin compiler was not found; install it or set GROVE_ODIN", "compiler"}); return }
	root := project_dir(db.path)
	prune(root)
	if !bake_runs(db, root, odin, nil, &b.baked, out) { return }
	l := lower_program(db, b.baked)
	b.marks = l.marks
	b.hash = l.hash
	b.playable = l.playable
	dir := stage(root, l)
	lib := strings.clone(fmt.tprintf("%s/%s", dir, LIB_NAME))
	if !os.is_file(lib) {
		tmp := fmt.tprintf("%s/%d-%s", dir, os.get_pid(), LIB_NAME)
		r := exec({odin, "build", dir, "-build-mode:shared", fmt.tprintf("-out:%s", tmp), "-o:none", "-json-errors"}, dir, 120 * time.Second)
		if !r.ok { compiler_problems(r, l, "compiler", out); return }
		if os.rename(tmp, lib) != nil { append(out, Problem{NONE, .Error, "cannot move the compiled module into place", "compiler"}); return }
	}
	b.lib = lib
	b.ok = true
	return
}

// Old builds are cheap to recreate; keep the most recent ones.
@(private = "file")
prune :: proc(root: string) {
	KEEP :: 60
	infos, e := os.read_all_directory_by_path(root, context.temp_allocator)
	if e != nil || len(infos) <= KEEP + 20 { return }
	slice.sort_by(infos, proc(a, b: os.File_Info) -> bool { return time.diff(a.modification_time, b.modification_time) < 0 })
	for i in infos[KEEP:] { if i.type == .Directory && len(i.name) == 16 { os.remove_all(i.fullpath) } }
}

// Evaluate source text against the codebase without changing it.
eval_source :: proc(db: ^DB, src: string) -> (value: string, probs: []Problem) {
	out := make([dynamic]Problem, context.temp_allocator)
	odin := find_odin()
	if odin == "" { append(&out, Problem{NONE, .Error, "the Odin compiler was not found", "compiler"}); return "", out[:] }
	begin(db, "eval", "eval")
	defer rollback(db)
	nodes, e := parse_source(db, fmt.tprintf("eval__ :: %s", src), .Decl)
	if e != "" { append(&out, Problem{NONE, .Error, e, "tree"}); return "", out[:] }
	splice(db, db.root, len(get(db, db.root).kids), 0, nodes)
	settle(db)
	for p in problems(db) { if is_within(db, p.node, nodes[0]) && p.severity != .Hint { append(&out, p) } }
	if len(out) > 0 { return "", out[:] }
	expr := get(db, nodes[0]).kids[1]
	only := make(map[Id]bool, 16, context.temp_allocator)
	for d in closure(db, {expr}) { only[d] = true }
	root := project_dir(db.path)
	baked: map[Id]string
	if !bake_runs(db, root, odin, only, &baked, &out) { return "", out[:] }
	if !evaluate(db, root, odin, {expr}, &baked, "eval", &out) { return "", out[:] }
	return baked[expr], out[:]
}

Test_Result :: struct { node: Id, name: string, ok: bool, message: string, where_: Id }

run_tests :: proc(db: ^DB) -> (results: []Test_Result, probs: []Problem) {
	out := make([dynamic]Problem, context.temp_allocator)
	res := make([dynamic]Test_Result, context.temp_allocator)
	tests := make([dynamic]Id, context.temp_allocator)
	for k in get(db, db.root).kids { if find_note(db, k, "test") != NONE && get(db, kid(db, k, 1)).kind == .Proc { append(&tests, k) } }
	if len(tests) == 0 { return nil, nil }
	odin := find_odin()
	if odin == "" { append(&out, Problem{NONE, .Error, "the Odin compiler was not found", "compiler"}); return nil, out[:] }
	only := make(map[Id]bool, 16, context.temp_allocator)
	for d in closure(db, tests[:]) { only[d] = true }
	for t in tests { only[t] = true }
	for p in problems(db) { if p.severity != .Hint && decl_of(db, p.node) in only { append(&out, p) } }
	if len(out) > 0 { return nil, out[:] }
	root := project_dir(db.path)
	baked: map[Id]string
	if !bake_runs(db, root, odin, only, &baked, &out) { return nil, out[:] }
	l := lower_probe(db, nil, tests[:], baked)
	exe, dir, r := probe(root, odin, l)
	if !r.ok { compiler_problems(r, l, "compiler", &out); return nil, out[:] }
	for t, i in tests {
		run := exec({exe, fmt.tprintf("%d", i)}, dir, 10 * time.Second)
		tr := Test_Result{node = t, name = get(db, t).name, ok = run.ok}
		if run.timed_out { tr.message = "took longer than 10 seconds" } else if !run.ok {
			p := crash_problem(run.err, l.marks, "test")
			tr.message, tr.where_ = p.message, p.node
		}
		append(&res, tr)
	}
	return res[:], out[:]
}

content_hash :: proc(db: ^DB) -> u64 {
	v := view_make(db, false, context.temp_allocator)
	v.plain = true // moving things around on screen is not a change to the program
	print_module(&v)
	return hash.fnv64a(transmute([]u8)view_text(&v, context.temp_allocator))
}
