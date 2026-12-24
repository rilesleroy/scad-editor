package tools

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"

UNDO_BYTES :: 64 << 20
UNDO_BYTES_WASM :: 16 << 20
MAX_JSON :: 8 << 20

Snapshot :: struct {
	doc:       core.Document,
	selection: []core.Node_Id,
	last:      core.Node_Id,
	bytes:     int,
}

Export_File :: struct {
	name: string,
	data: []u8,
}

Export_Sink :: proc(user: rawptr, name: string, data: []u8) -> (path: string, ok: bool)

State :: struct {
	allocator:  mem.Allocator,
	undo:       [dynamic]Snapshot,
	redo:       [dynamic]Snapshot,
	cap:        int,
	last:       core.Node_Id,
	held:       ^core.Scene,
	built:      u64,
	top:        u64,
	gesture:    int,
	gesture_on: bool,
	checks_due: bool,
	masses:     map[u64]Mass_Entry,
	gaps:       map[[4]u64]f64,
	files:      [dynamic]Export_File,
	sink:       Export_Sink,
	sink_user:  rawptr,
	busy:       bool,
}

state_of :: proc(s: ^core.Session) -> ^State {
	return (^State)(s.history)
}

session_init :: proc(s: ^core.Session) {
	if len(s.doc.nodes) == 0 {
		core.doc_init(&s.doc)
	}
	if s.selection.allocator.procedure == nil {
		s.selection = make([dynamic]core.Node_Id, context.allocator)
	}
	st := state_of(s)
	if st == nil {
		st = new(State)
		st.allocator = context.allocator
		st.undo = make([dynamic]Snapshot)
		st.redo = make([dynamic]Snapshot)
		st.masses = make(map[u64]Mass_Entry)
		st.gaps = make(map[[4]u64]f64)
		st.files = make([dynamic]Export_File)
		st.cap = UNDO_BYTES_WASM when ODIN_ARCH == .wasm32 else UNDO_BYTES
		s.history = st
	} else {
		snapshots_clear(st, &st.undo)
		snapshots_clear(st, &st.redo)
		st.last = core.NONE_NODE
		st.gesture = 0
		st.gesture_on = false
	}
	st.top = max(st.top, s.doc.revision)
	refresh(s)
}

session_open :: proc(s: ^core.Session, doc: core.Document) {
	if len(s.doc.nodes) > 0 {
		core.doc_destroy(&s.doc)
	}
	s.doc = doc
	clear(&s.selection)
	session_init(s)
	bump(s)
}

session_free :: proc(s: ^core.Session) {
	if s.scene != nil {
		lang.scene_free(s.scene)
		s.scene = nil
	}
	if len(s.doc.nodes) > 0 {
		core.doc_destroy(&s.doc)
	}
	delete(s.selection)
	s.selection = {}
	st := state_of(s)
	if st == nil {
		return
	}
	snapshots_clear(st, &st.undo)
	snapshots_clear(st, &st.redo)
	files_clear(st)
	delete(st.undo)
	delete(st.redo)
	delete(st.masses)
	delete(st.gaps)
	delete(st.files)
	free(st, st.allocator)
	s.history = nil
}

ensure_state :: proc(s: ^core.Session) -> ^State {
	if state_of(s) == nil {
		session_init(s)
	}
	return state_of(s)
}

bump :: proc(s: ^core.Session) {
	st := state_of(s)
	st.top = max(st.top, s.doc.revision) + 1
	s.doc.revision = st.top
}

rebuild :: proc(s: ^core.Session) {
	st := state_of(s)
	next := lang.evaluate(&s.doc, st.allocator)
	if next != nil {
		for p in next.parts {
			if p.board >= 0 && p.board < len(next.boards) {
				next.boards[p.board].xform = p.xform
			}
		}
		ecad.resolve(next)
	}
	if s.scene != nil && s.scene != st.held {
		lang.scene_free(s.scene)
	}
	s.scene = next
	st.built = s.doc.revision
}

ensure_scene :: proc(s: ^core.Session) {
	if s.scene == nil || state_of(s).built != s.doc.revision {
		rebuild(s)
	}
}

refresh :: proc(s: ^core.Session) {
	ensure_state(s)
	rebuild(s)
	run_check_queries(s)
	state_of(s).checks_due = false
	prune_selection(s)
}

prune_selection :: proc(s: ^core.Session) {
	keep := 0
	for id in s.selection {
		if alive(&s.doc, id) {
			s.selection[keep] = id
			keep += 1
		}
	}
	resize(&s.selection, keep)
	st := state_of(s)
	if !alive(&s.doc, st.last) {
		st.last = core.NONE_NODE
	}
}

snapshot_take :: proc(s: ^core.Session) -> (snap: Snapshot) {
	st := state_of(s)
	context.allocator = st.allocator
	snap.doc = core.doc_clone(&s.doc)
	snap.selection = slice.clone(s.selection[:])
	snap.last = st.last
	d := &s.doc
	snap.bytes = size_of(Snapshot) + len(d.nodes) * size_of(core.Node) + len(d.props) * size_of(core.Prop) + len(d.exprs) * size_of(core.Expr) + len(d.text) + len(d.interned) * 32
	return
}

snapshot_free :: proc(st: ^State, snap: ^Snapshot) {
	core.doc_destroy(&snap.doc)
	delete(snap.selection, st.allocator)
	snap^ = {}
}

snapshot_restore :: proc(s: ^core.Session, snap: ^Snapshot) {
	st := state_of(s)
	st.top = max(st.top, s.doc.revision)
	core.doc_destroy(&s.doc)
	s.doc = snap.doc
	clear(&s.selection)
	append(&s.selection, ..snap.selection)
	st.last = snap.last
	delete(snap.selection, st.allocator)
	snap^ = {}
}

snapshots_clear :: proc(st: ^State, list: ^[dynamic]Snapshot) {
	for &snap in list {
		snapshot_free(st, &snap)
	}
	clear(list)
}

snapshots_trim :: proc(st: ^State) {
	total := 0
	for i := len(st.undo) - 1; i >= 0; i -= 1 {
		total += st.undo[i].bytes
		if total > st.cap && i < len(st.undo) - 1 {
			for k in 0 ..= i {
				snapshot_free(st, &st.undo[k])
			}
			remove_range(&st.undo, 0, i + 1)
			return
		}
	}
}

undo :: proc(s: ^core.Session) -> bool {
	st := ensure_state(s)
	return step_history(s, &st.undo, &st.redo)
}

redo :: proc(s: ^core.Session) -> bool {
	st := ensure_state(s)
	return step_history(s, &st.redo, &st.undo)
}

step_history :: proc(s: ^core.Session, from, to: ^[dynamic]Snapshot) -> bool {
	if len(from) == 0 {
		return false
	}
	st := state_of(s)
	context.allocator = st.allocator
	append(to, snapshot_take(s))
	snap := pop(from)
	snapshot_restore(s, &snap)
	bump(s)
	st.gesture_on = false
	refresh(s)
	return true
}

gesture_begin :: proc(s: ^core.Session) {
	st := ensure_state(s)
	if st.gesture == 0 {
		st.gesture_on = false
	}
	st.gesture += 1
}

gesture_end :: proc(s: ^core.Session) {
	st := ensure_state(s)
	st.gesture = max(0, st.gesture - 1)
	if st.gesture == 0 {
		st.gesture_on = false
		settle_checks(s)
	}
}

settle_checks :: proc(s: ^core.Session) {
	st := state_of(s)
	if st.checks_due {
		st.checks_due = false
		run_check_queries(s)
	}
}

export_sink_set :: proc(s: ^core.Session, sink: Export_Sink, user: rawptr = nil) {
	st := ensure_state(s)
	st.sink = sink
	st.sink_user = user
}

exports :: proc(s: ^core.Session) -> []Export_File {
	return ensure_state(s).files[:]
}

files_clear :: proc(st: ^State) {
	for f in st.files {
		delete(f.name, st.allocator)
		delete(f.data, st.allocator)
	}
	clear(&st.files)
}

fail :: proc(message: string) -> core.Tool_Result {
	return {ok = false, message = message}
}

failf :: proc(format: string, args: ..any) -> core.Tool_Result {
	return {ok = false, message = fmt.tprintf(format, ..args)}
}

done :: proc(message: string, node := core.NONE_NODE, data := "") -> core.Tool_Result {
	return {ok = true, message = message, json = data, node = node, changed = true}
}

answer :: proc(message: string, data := "", node := core.NONE_NODE) -> core.Tool_Result {
	return {ok = true, message = message, json = data, node = node}
}

own_result :: proc(r: core.Tool_Result) -> core.Tool_Result {
	out := r
	out.message = strings.clone(r.message)
	out.json = strings.clone(r.json)
	return out
}

result_free :: proc(r: core.Tool_Result) {
	delete(r.message)
	delete(r.json)
}

error_diags :: proc(scene: ^core.Scene) -> []core.Diag {
	out := make([dynamic]core.Diag, 0, 8, context.temp_allocator)
	if scene != nil {
		for g in scene.diags {
			if g.severity == .Error {
				append(&out, g)
			}
		}
	}
	return out[:]
}

new_errors :: proc(before, after: []core.Diag) -> []core.Diag {
	used := make([]bool, len(before), context.temp_allocator)
	out := make([dynamic]core.Diag, 0, 4, context.temp_allocator)
	outer: for a in after {
		for b, i in before {
			if !used[i] && b.code == a.code && b.message == a.message {
				used[i] = true
				continue outer
			}
		}
		append(&out, a)
	}
	return out[:]
}

diag_text :: proc(g: core.Diag) -> string {
	return strings.trim_suffix(strings.trim_space(g.message), ".")
}

rejection :: proc(s: ^core.Session, t: ^core.Tool, errors: []core.Diag) -> core.Tool_Result {
	j := json_make()
	json_open(&j, '{')
	json_open(&j, '[', "errors")
	for g in errors[:min(len(errors), 20)] {
		json_open(&j, '{')
		json_str(&j, "code", g.code)
		json_str(&j, "message", g.message)
		if alive(&s.doc, g.node) && g.node != core.ROOT {
			json_num(&j, "id", f64(g.node))
			json_str(&j, "item", display_name(&s.doc, g.node))
		}
		json_close(&j, '}')
	}
	json_close(&j, ']')
	json_bool(&j, "rolled_back", true)
	json_close(&j, '}')
	first := errors[0]
	place := ""
	if alive(&s.doc, first.node) && first.node != core.ROOT {
		place = fmt.tprintf(" (%s)", display_name(&s.doc, first.node))
	}
	more := fmt.tprintf(" There %s %s more.", "is" if len(errors) == 2 else "are", number_text(f64(len(errors) - 1))) if len(errors) > 1 else ""
	return {ok = false, message = fmt.tprintf("Nothing was changed: %s%s.%s", strings.clone(diag_text(first), context.temp_allocator), place, more), json = json_text(&j)}
}

t_ignores_locks :: proc(t: ^core.Tool) -> bool {
	switch t.name {
	case "set_locked", "replace_source", "clear_model":
		return true
	}
	return false
}

locked_change :: proc(before, after: ^core.Document) -> core.Node_Id {
	for &n, i in before.nodes {
		id := core.Node_Id(i)
		if .Locked not_in n.flags || !alive(before, id) {
			continue
		}
		if !alive(after, id) || node_source(before, id) != node_source(after, id) {
			return id
		}
	}
	return core.NONE_NODE
}

transact :: proc(s: ^core.Session, t: ^core.Tool, args: []core.Arg) -> core.Tool_Result {
	st := state_of(s)
	ensure_scene(s)
	context.allocator = st.allocator
	before := snapshot_take(s)
	st.held = s.scene
	r := t.run(s, args)
	touched := r.changed || s.doc.revision != before.doc.revision
	if r.ok && touched && !t_ignores_locks(t) {
		if held := locked_change(&before.doc, &s.doc); held != core.NONE_NODE {
			r = failf("%s is locked, so nothing was changed. Unlock it with set_locked first.", capital(display_name(&before.doc, held)))
		}
	}
	if r.ok && touched {
		if s.doc.revision == before.doc.revision {
			bump(s)
		}
		ensure_scene(s)
		if s.scene == st.held && r.changed {
			rebuild(s)
		}
		errors := new_errors(error_diags(st.held), error_diags(s.scene))
		if len(errors) > 0 {
			r = rejection(s, t, errors)
		}
	}
	if !r.ok {
		if s.scene != st.held {
			lang.scene_free(s.scene)
			s.scene = st.held
		}
		st.held = nil
		if touched || s.doc.revision != before.doc.revision {
			snapshot_restore(s, &before)
			st.built = s.doc.revision
		} else {
			snapshot_free(st, &before)
		}
		r.changed = false
		r.node = core.NONE_NODE
		return r
	}
	if !touched {
		st.held = nil
		snapshot_free(st, &before)
		return r
	}
	old := st.held
	st.held = nil
	if old != nil && old != s.scene {
		lang.scene_free(old)
	}
	st.top = max(st.top, s.doc.revision)
	if st.gesture > 0 && st.gesture_on {
		snapshot_free(st, &before)
	} else {
		append(&st.undo, before)
		snapshots_trim(st)
		st.gesture_on = st.gesture > 0
	}
	snapshots_clear(st, &st.redo)
	if r.node != core.NONE_NODE && alive(&s.doc, r.node) {
		st.last = r.node
	}
	r.changed = true
	prune_selection(s)
	if st.gesture > 0 {
		st.checks_due = true
	} else {
		run_check_queries(s)
	}
	return r
}

call :: proc(s: ^core.Session, name: string, args: []core.Arg) -> core.Tool_Result {
	t, ok := find(name)
	if !ok {
		names := make([dynamic]string, 0, 64, context.temp_allocator)
		for x in registry() {
			append(&names, x.name)
		}
		near := closest(name, names[:])
		if near != "" {
			return own_result(failf("There is no tool called %s. Did you mean %s?", name, near))
		}
		return own_result(failf("There is no tool called %s.", name))
	}
	st := ensure_state(s)
	if st.busy {
		return own_result(fail("Another edit is still running."))
	}
	st.busy = true
	defer st.busy = false
	list, err := coerce_args(s, t, args)
	if err != "" {
		return own_result(fail(err))
	}
	if t.mutates && t.name != "undo" && t.name != "redo" {
		return own_result(transact(s, t, list))
	}
	ensure_scene(s)
	settle_checks(s)
	return own_result(t.run(s, list))
}

call_json :: proc(s: ^core.Session, name: string, json_args: string) -> core.Tool_Result {
	text := strings.trim_space(json_args)
	if text == "" {
		return call(s, name, {})
	}
	if len(text) > MAX_JSON {
		return own_result(fail("The arguments are too large."))
	}
	value, err := json.parse_string(text, .JSON, false, context.temp_allocator)
	if err != nil {
		return own_result(failf("The arguments are not valid JSON (%v).", err))
	}
	args, problem := json_args_of(value)
	if problem != "" {
		return own_result(fail(problem))
	}
	return call(s, name, args)
}

json_args_of :: proc(value: json.Value) -> (args: []core.Arg, problem: string) {
	#partial switch v in value {
	case json.Null:
		return nil, ""
	case json.Object:
		keys := make([]string, len(v), context.temp_allocator)
		i := 0
		for k in v {
			keys[i] = k
			i += 1
		}
		slice.sort(keys)
		out := make([dynamic]core.Arg, 0, len(keys), context.temp_allocator)
		for k in keys {
			x, ok := json_to_value(v[k])
			if !ok {
				return nil, fmt.tprintf("%s has a shape that no argument uses. Use a number, text, true or false, or a list.", k)
			}
			append(&out, core.Arg{k, x})
		}
		return out[:], ""
	case nil:
		return nil, ""
	}
	return nil, "The arguments must be a JSON object."
}

json_scalar_text :: proc(value: json.Value) -> (string, bool) {
	#partial switch v in value {
	case json.String:
		return string(v), true
	case json.Float:
		return number_text(f64(v)), true
	case json.Integer:
		return number_text(f64(v)), true
	case json.Boolean:
		return "true" if bool(v) else "false", true
	}
	return "", false
}

json_flatten :: proc(value: json.Value, numbers: ^[dynamic]f64, texts: ^[dynamic]string, plain: ^bool, depth: int) -> bool {
	if depth > 4 {
		return false
	}
	#partial switch v in value {
	case json.Float:
		append(numbers, f64(v))
		append(texts, number_text(f64(v)))
		return true
	case json.Integer:
		append(numbers, f64(v))
		append(texts, number_text(f64(v)))
		return true
	case json.String:
		plain^ = false
		append(texts, string(v))
		return true
	case json.Array:
		for x in v {
			json_flatten(x, numbers, texts, plain, depth + 1) or_return
		}
		return true
	case json.Object:
		if comp, pin := v["component"], v["pin"]; comp != nil && pin != nil {
			a := json_scalar_text(comp) or_return
			b := json_scalar_text(pin) or_return
			plain^ = false
			append(texts, fmt.tprintf("%s.%s", a, b))
			return true
		}
		found := 0
		for key in ([]string{"x", "y", "z"}) {
			if x, ok := v[key]; ok {
				json_flatten(x, numbers, texts, plain, depth + 1) or_return
				found += 1
			}
		}
		return found == len(v) && found >= 2
	}
	return false
}

json_to_value :: proc(value: json.Value) -> (core.Value, bool) {
	switch v in value {
	case nil:
		return nil, true
	case json.Null:
		return nil, true
	case json.Float:
		return f64(v), true
	case json.Integer:
		return f64(v), true
	case json.Boolean:
		return bool(v), true
	case json.String:
		return string(v), true
	case json.Array, json.Object:
		numbers := make([dynamic]f64, 0, 16, context.temp_allocator)
		texts := make([dynamic]string, 0, 16, context.temp_allocator)
		plain := true
		if !json_flatten(value, &numbers, &texts, &plain, 0) {
			return nil, false
		}
		if plain && len(numbers) > 0 {
			return numbers[:], true
		}
		return texts[:], true
	}
	return nil, false
}

permanent_allocator :: proc() -> mem.Allocator {
	return runtime.default_context().allocator
}
