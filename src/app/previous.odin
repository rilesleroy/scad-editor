package app

import "core:fmt"
import "core:hash"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "z:lang"
import "z:ui"
import "z:zcad"

PREVIOUS_NAME :: "previous.zcad"
PREVIOUS_SETTLE :: 2.0 when WEB else 0.0
PREVIOUS_LETTERS :: 40

Keep :: enum u8 {
	If_Touched,
	Always,
	Never,
}

Previous :: struct {
	name:         string,
	opened:       u64,
	stored_name:  string,
	stored_print: u64,
	held:         []u8,
	next:         f64,
	failed:       bool,
	written:      bool,
	toast:        u64,
}

fingerprint :: proc(a: ^App) -> u64 {
	text := lang.print(&a.session.doc, context.temp_allocator)
	return max(hash.fnv64a(transmute([]u8)a.name, hash.fnv64a(transmute([]u8)text)), 1)
}

touched :: proc(a: ^App) -> bool {
	if fingerprint(a) != a.opened {
		return true
	}
	return len(a.thread.lines) > a.opened_lines && a.previous.name == ""
}

mark_opened :: proc(a: ^App) {
	a.opened = fingerprint(a)
	a.opened_lines = len(a.thread.lines)
	settings_store(a)
}

keep_text :: proc(into: ^string, text: string) {
	kept := strings.clone(text)
	delete(into^)
	into^ = kept
}

short_name :: proc(name: string) -> string {
	if utf8.rune_count(name) <= PREVIOUS_LETTERS {
		return name
	}
	return strings.concatenate({strings.cut(name, 0, PREVIOUS_LETTERS - 1), "\u2026"}, context.temp_allocator)
}

previous_free :: proc(p: ^Previous) {
	delete(p.name)
	delete(p.stored_name)
	delete(p.held)
	p^ = {}
}

previous_keep :: proc(a: ^App, keep: Keep) {
	if keep == .Never || (keep == .If_Touched && !touched(a)) {
		return
	}
	p := &a.previous
	delete(p.held)
	p.held = project_bytes(a, AUTOSAVE_MESHES)
	keep_text(&p.name, a.name)
	p.opened = a.opened
	previous_store(a)
	if p.failed && a.host != nil && a.host.store_set != nil {
		a.host.store_set(AUTOSAVE_NAME, p.held)
	}
	if keep == .If_Touched {
		previous_tell(a)
	}
}

previous_tell :: proc(a: ^App) {
	p := &a.previous
	ui.toast_dismiss(&a.gui, p.toast)
	if p.failed {
		p.toast = ui.toast(&a.gui, fmt.tprintf("%s could not be stored. Bring it back and save it, or it may be lost when ZCAD closes.", short_name(p.name)), .Error, "Bring back")
	} else {
		p.toast = ui.toast(&a.gui, fmt.tprintf("Kept %s", short_name(p.name)), .Info, "Bring back")
	}
}

previous_store :: proc(a: ^App) {
	p := &a.previous
	ok := a.host != nil && a.host.store_set != nil && a.host.store_set(PREVIOUS_NAME, p.held)
	p.failed = previous_refused(a, ok)
	p.written = true
	p.next = now_of(a) + (AUTOSAVE_RETRY if p.failed else PREVIOUS_SETTLE)
	if !p.failed && PREVIOUS_SETTLE == 0 {
		previous_settled(a)
	}
}

previous_refused :: proc(a: ^App, ok: bool) -> bool {
	if a.host == nil || a.host.store_set == nil {
		return true
	}
	return a.host.store_failed(PREVIOUS_NAME) if a.host.store_failed != nil else !ok
}

previous_settled :: proc(a: ^App) {
	p := &a.previous
	delete(p.held)
	p.held = nil
	p.failed = false
	keep_text(&p.stored_name, p.name)
	p.stored_print = p.opened
	settings_store(a)
}

previous_due :: proc(a: ^App) -> bool {
	return a.previous.held != nil && now_of(a) >= a.previous.next
}

previous_tick :: proc(a: ^App) {
	p := &a.previous
	if p.toast != 0 && ui.toast_acted(&a.gui, p.toast) {
		bring_back(a)
		return
	}
	if p.held == nil {
		return
	}
	refused := previous_refused(a, false) if a.host != nil && a.host.store_failed != nil else p.failed
	if refused && !p.failed {
		p.failed = true
		p.written = false
		p.next = now_of(a) + AUTOSAVE_RETRY
		previous_tell(a)
	}
	if p.failed && p.written && !refused {
		previous_settled(a)
		return
	}
	if !previous_due(a) {
		return
	}
	if p.failed {
		previous_store(a)
	} else {
		previous_settled(a)
	}
}

bring_back :: proc(a: ^App) {
	p := &a.previous
	ui.toast_dismiss(&a.gui, p.toast)
	p.toast = 0
	data := p.held
	held := data != nil
	if !held && a.host != nil && a.host.store_get != nil {
		data = a.host.store_get(PREVIOUS_NAME)
	}
	project, err := zcad.decode(data)
	if err != .None {
		if !held {
			delete(data)
		}
		ui.toast(&a.gui, "The previous project could not be read, so nothing was changed.", .Error)
		return
	}
	p.held = nil
	defer delete(data)
	defer zcad.project_free(&project)
	opened := p.opened
	open_decoded(a, &project, .Always)
	a.opened = opened
	a.opened_lines = len(a.thread.lines)
	settings_store(a)
	autosave_now(a)
	a.sheet = .None
	a.thread.open = false
	if p.failed {
		previous_tell(a)
	} else {
		p.toast = ui.toast(&a.gui, fmt.tprintf("%s is back", short_name(a.name)), .Info, "Undo")
	}
}

one_line :: proc(text: string) -> string {
	out, _ := strings.replace_all(text, "\n", " ", context.temp_allocator)
	return out
}

previous_read :: proc(a: ^App, line: string) {
	if strings.has_prefix(line, "opened ") {
		a.opened, _ = strconv.parse_u64_of_base(line[len("opened "):], 16)
	} else if strings.has_prefix(line, "previous ") {
		rest := line[len("previous "):]
		at := strings.index_byte(rest, ' ')
		if at < 0 {
			return
		}
		a.previous.opened, _ = strconv.parse_u64_of_base(rest[:at], 16)
		a.previous.stored_print = a.previous.opened
		keep_text(&a.previous.name, rest[at + 1:])
		keep_text(&a.previous.stored_name, rest[at + 1:])
	}
}
