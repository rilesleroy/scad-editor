package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "z:brain"
import "z:core"
import "z:lang"
import "z:tools"
import "z:ui"
import "z:zcad"

AUTOSAVE_NAME :: "current.zcad"
AUTOSAVE_SECONDS :: 0.8
AUTOSAVE_RETRY :: 15.0
AUTOSAVE_MESHES :: 4 << 20 when WEB else 24 << 20
PROJECT_MESHES :: 256 << 20
SETTINGS_NAME :: "settings"

Example :: struct {
	name:   string,
	about:  string,
	source: string,
}

EXAMPLES := [?]Example {
	{"Flange hub", "A bored hub driven by three sliders", #load("../../assets/examples/default.z", string)},
	{"Motor bracket", "NEMA 17 bracket with a belt pulley", #load("../../assets/examples/bracket.z", string)},
	{"Gripper", "Two fingers on a servo", #load("../../assets/examples/gripper.z", string)},
	{"Robot arm", "Five joints to pose", #load("../../assets/examples/arm.z", string)},
	{"Rover", "Four driven wheels and a camera mast", #load("../../assets/examples/rover.z", string)},
	{"Blinky board", "USB-C board, routed and poured", #load("../../assets/examples/board.z", string)},
	{"Enclosure", "A case fitted around its board", #load("../../assets/examples/enclosure.z", string)},
}

text_of_file :: proc(data: []u8) -> (string, bool) {
	text := string(data)
	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
		text = text[3:]
	}
	return text, utf8.valid_string(text) && strings.index_byte(text, 0) < 0
}

file_stem :: proc(name: string) -> string {
	cut := strings.last_index_any(name, "/\\")
	base := name[cut + 1:]
	if dot := strings.last_index_byte(base, '.'); dot > 0 {
		base = base[:dot]
	}
	return base
}

line_number :: proc(text: string, at: int) -> int {
	return strings.count(text[:clamp(at, 0, len(text))], "\n") + 1
}

parse_source :: proc(text: string) -> (doc: core.Document, problem: string) {
	core.doc_init(&doc)
	diags := make([dynamic]core.Diag, context.temp_allocator)
	if lang.parse(&doc, text, &diags) {
		return doc, ""
	}
	problem = "This is not a ZCAD model."
	for d in diags {
		if d.severity == .Error {
			problem = fmt.tprintf("Line %d: %s.", line_number(text, int(d.begin)), strings.trim_suffix(d.message, "."))
			break
		}
	}
	core.doc_destroy(&doc)
	return {}, problem
}

is_project :: proc(data: []u8) -> bool {
	return len(data) >= 4 && string(data[:4]) == "ZCAD"
}

set_name :: proc(a: ^App, name: string) {
	clean := strings.trim_space(name)
	if clean == "" {
		clean = "Untitled"
	}
	if clean == a.name {
		return
	}
	delete(a.name)
	a.name = strings.clone(clean)
	a.dirty_chat = true
}

open_source :: proc(a: ^App, name, text: string, keep := Keep.If_Touched) -> bool {
	doc, problem := parse_source(text)
	if problem != "" {
		ui.toast(&a.gui, problem, .Error)
		return false
	}
	replace_document(a, doc, name, keep)
	mark_opened(a)
	a.cam_reset = true
	return true
}

replace_document :: proc(a: ^App, doc: core.Document, name: string, keep: Keep) {
	gesture_close(a)
	brain.cancel(&a.mind)
	previous_keep(a, keep)
	clear(&a.queue)
	tools.session_open(&a.session, doc)
	thread_clear(&a.thread)
	set_name(a, name)
	forget_views(a)
	if a.session.scene != nil {
		for d in a.session.scene.diags {
			if d.severity == .Error {
				ui.toast(&a.gui, d.message, .Error)
				break
			}
		}
	}
	a.saved_revision = a.session.doc.revision
	a.autosaved_revision = 0
}

open_project :: proc(a: ^App, data: []u8) -> bool {
	p, err := zcad.decode(data)
	if err != .None {
		ui.toast(&a.gui, fmt.tprintf("Could not open the project: %s.", zcad.ERROR_TEXT[err]), .Error)
		return false
	}
	defer zcad.project_free(&p)
	open_decoded(a, &p, .If_Touched)
	mark_opened(a)
	return true
}

open_decoded :: proc(a: ^App, p: ^zcad.Project, keep: Keep) {
	doc := p.doc
	p.doc = {}
	replace_document(a, doc, p.name, keep)
	for &m in p.meshes {
		meshes_store(&a.meshes, m.hash, &m.mesh, .Fine).thin = m.thin
	}
	for c in p.chat {
		thread_add(&a.thread, line_unpack(c.from_user, c.text))
	}
	if p.camera.distance > 0 {
		rig_set(&a.rig, p.camera)
		a.cam_reset = false
	} else {
		a.cam_reset = true
	}
}

open_bytes :: proc(a: ^App, name: string, data: []u8) -> bool {
	if len(data) == 0 {
		return false
	}
	ok: bool
	if is_project(data) {
		ok = open_project(a, data)
	} else {
		text, plain := text_of_file(data)
		if !plain {
			ui.toast(&a.gui, fmt.tprintf("%s is not a ZCAD project or model.", name), .Error)
			return false
		}
		ok = open_source(a, file_stem(name), text)
	}
	if ok {
		a.sheet = .None
		a.thread.open = false
	}
	return ok
}

new_project :: proc(a: ^App) {
	doc: core.Document
	core.doc_init(&doc)
	replace_document(a, doc, "Untitled", .If_Touched)
	mark_opened(a)
	a.cam_reset = true
	a.focus_prompt = true
}

project_meshes :: proc(a: ^App, mesh_room: int) -> [dynamic]zcad.Cached_Mesh {
	out := make([dynamic]zcad.Cached_Mesh, 0, len(a.meshes.wants), context.temp_allocator)
	room := mesh_room
	outer: for w in a.meshes.wants {
		e, found := a.meshes.entries[w.hash]
		if !found || e.quality != .Fine || e.bytes > room {
			continue
		}
		for m in out {
			if m.hash == w.hash {
				continue outer
			}
		}
		room -= e.bytes
		append(&out, zcad.Cached_Mesh{w.hash, e.mesh, e.thin})
	}
	return out
}

meshes_print :: proc(meshes: []zcad.Cached_Mesh) -> (sum: u64) {
	for m in meshes {
		sum ~= m.hash
	}
	return
}

project_bytes :: proc(a: ^App, mesh_room: int, allocator := context.allocator) -> []u8 {
	p := zcad.Project {
		doc    = a.session.doc,
		camera = rig_target(&a.rig),
		name   = a.name,
	}
	p.chat = make([dynamic]zcad.Chat_Line, 0, len(a.thread.lines), context.temp_allocator)
	for l in a.thread.lines {
		append(&p.chat, zcad.Chat_Line{l.kind == .User, line_pack(l)})
	}
	p.meshes = project_meshes(a, mesh_room)
	return zcad.encode(&p, allocator)
}

file_name_for :: proc(name, suffix: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in name {
		switch r {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '.':
			strings.write_rune(&b, r)
		case ' ':
			strings.write_byte(&b, '-')
		case:
			if r > 127 {
				strings.write_rune(&b, r)
			}
		}
	}
	text := strings.trim_left(strings.to_string(b), ".-")
	if text == "" {
		text = "model"
	}
	return strings.concatenate({text, suffix}, context.temp_allocator)
}

refusal :: proc(a: ^App, of: core.Refusal) -> string {
	return a.host.refusal(of) if a.host != nil && a.host.refusal != nil else ""
}

refusal_tick :: proc(a: ^App) {
	if note := refusal(a, .Copy); note != "" {
		ui.toast(&a.gui, note, .Warning)
	}
	if a.store_toast != 0 && ui.toast_acted(&a.gui, a.store_toast) {
		a.store_toast = 0
		save_project(a)
	}
	if !a.online_told && refusal(a, .Online) != "" {
		a.online_told = true
		if a.host.secret_get != nil {
			for slot in KEY_SLOTS {
				if a.host.secret_get(slot.secret) != "" {
					ui.toast(&a.gui, refusal(a, .Online), .Warning)
					break
				}
			}
		}
	}
	if !a.store_told && unsaved(a) && touched(a) && !store_clashed(a, AUTOSAVE_NAME) {
		if note := refusal(a, .Store); note != "" {
			a.store_told = true
			a.store_toast = ui.toast(&a.gui, note, .Warning, "Save to a file")
		}
	}
}

file_store :: proc(a: ^App, name: string, data: []u8, failed: string) -> bool {
	sent := a.host != nil && a.host.file_save != nil && a.host.file_save(name, data)
	note := refusal(a, .File)
	switch {
	case !sent && note != "":
		ui.toast(&a.gui, fmt.tprintf("%s This page blocks downloads: open ZCAD in its own tab.", failed), .Error)
	case !sent:
		ui.toast(&a.gui, failed, .Error)
	case note != "":
		ui.toast(&a.gui, fmt.tprintf("%s was sent to your downloads. %s", name, note), .Warning)
	}
	return sent
}

file_saved :: proc(a: ^App, name: string) {
	if refusal(a, .File) == "" {
		ui.toast(&a.gui, fmt.tprintf("Saved %s", name))
	}
}

save_project :: proc(a: ^App) {
	gesture_close(a)
	data := project_bytes(a, PROJECT_MESHES)
	defer delete(data)
	name := file_name_for(a.name, ".zcad")
	if !file_store(a, name, data, "The project could not be saved.") {
		return
	}
	a.saved_revision = a.session.doc.revision
	file_saved(a, name)
}

export_to_host :: proc(user: rawptr, name: string, data: []u8) -> (path: string, ok: bool) {
	a := (^App)(user)
	return "", file_store(a, name, data, "The export could not be saved.")
}

autosave_due :: proc(a: ^App) -> bool {
	return a.autosave_at > 0 && now_of(a) >= a.autosave_at
}

unsaved :: proc(a: ^App) -> bool {
	if previous_failed(a) {
		return true
	}
	return !a.guest && a.host != nil && a.host.store_failed != nil && a.host.store_failed(AUTOSAVE_NAME)
}

autosave_tick :: proc(a: ^App) {
	revision := a.session.doc.revision
	meshed := false
	if a.meshes.built != a.autosaved_meshes && !a.meshes.pending {
		a.autosaved_meshes = a.meshes.built
		meshed = meshes_print(project_meshes(a, AUTOSAVE_MESHES)[:]) != a.stored_meshes
	}
	if revision != a.autosaved_revision || a.dirty_chat || meshed {
		a.autosaved_revision = revision
		a.dirty_chat = false
		a.autosave_at = now_of(a) + AUTOSAVE_SECONDS
	}
	if !autosave_due(a) || a.gesture || a.thread.running || a.rig.held {
		return
	}
	if next, pending := previous_pending(a); pending {
		a.autosave_at = max(next, now_of(a)) + AUTOSAVE_SECONDS
		return
	}
	autosave_write(a)
}

autosave_now :: proc(a: ^App) {
	a.autosaved_revision = a.session.doc.revision
	a.dirty_chat = false
	if next, pending := previous_pending(a); pending {
		a.autosave_at = max(next, now_of(a)) + AUTOSAVE_SECONDS
		return
	}
	autosave_write(a)
}

autosave_write :: proc(a: ^App) {
	a.autosave_at = 0
	if a.host == nil || a.host.store_set == nil {
		return
	}
	if a.guest {
		guest_store(a)
		return
	}
	a.stored_meshes = meshes_print(project_meshes(a, AUTOSAVE_MESHES)[:])
	data := project_bytes(a, AUTOSAVE_MESHES)
	defer delete(data)
	again := unsaved(a)
	a.host.store_set(AUTOSAVE_NAME, data)
	if store_clashed(a, AUTOSAVE_NAME) {
		guest_begin(a)
		return
	}
	if unsaved(a) {
		a.autosave_at = now_of(a) + (AUTOSAVE_RETRY if again else AUTOSAVE_SECONDS)
	}
}

start_project :: proc(a: ^App) {
	previous_load(a)
	if a.host != nil && a.host.store_get != nil {
		if data := a.host.store_get(AUTOSAVE_NAME); data != nil {
			defer delete(data)
			if len(data) > 0 {
				p, err := zcad.decode(data)
				if err == .None {
					defer zcad.project_free(&p)
					open_decoded(a, &p, .Never)
					previous_match(a)
					a.stored_meshes = meshes_print(p.meshes[:])
					a.autosaved_revision = a.session.doc.revision
					a.dirty_chat = false
					return
				}
				previous_set_aside(a, data, err)
			}
		}
	}
	open_source(a, EXAMPLES[0].name, EXAMPLES[0].source, .Never)
}

settings_load :: proc(a: ^App) {
	if a.host == nil || a.host.store_get == nil {
		return
	}
	data := a.host.store_get(SETTINGS_NAME)
	defer delete(data)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		switch line {
		case "reduced_motion":
			a.gui.reduced_motion = true
		case "reduced_transparency":
			a.gui.reduced_transparency = true
		case "boxes":
			a.boxes = true
		case "ortho":
			a.ortho_default = true
		case:
			if strings.has_prefix(line, "opened ") {
				a.opened, _ = strconv.parse_u64_of_base(line[len("opened "):], 16)
			}
		}
	}
}

settings_store :: proc(a: ^App) {
	if a.host == nil || a.host.store_set == nil {
		return
	}
	text := strings.concatenate(
		{
			"zcad\n",
			"reduced_motion\n" if a.gui.reduced_motion else "",
			"reduced_transparency\n" if a.gui.reduced_transparency else "",
			"boxes\n" if a.boxes else "",
			"ortho\n" if a.ortho_default else "",
			fmt.tprintf("opened %x\n", a.opened),
		},
		context.temp_allocator,
	)
	for _ in 0 ..< 3 {
		if store_clashed(a, SETTINGS_NAME) {
			delete(a.host.store_get(SETTINGS_NAME))
		}
		a.host.store_set(SETTINGS_NAME, transmute([]u8)text)
		if !store_clashed(a, SETTINGS_NAME) {
			return
		}
	}
}
