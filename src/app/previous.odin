package app

import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "z:lang"
import "z:ui"
import "z:zcad"

KEPT_INDEX :: "kept"
KEPT_MOST :: 5
KEPT_SLOTS :: 16
KEPT_BYTES :: 16 << 20 when WEB else 128 << 20
KEPT_SHARE :: 2 << 20 when WEB else 16 << 20
KEPT_SETTLE :: 2.0 when WEB else 0.0
KEPT_LETTERS :: 28
LEGACY_SLOT :: -1
LEGACY_NAME :: "previous.zcad"
SECONDS_BELOW :: 100_000_000_000
UNREADABLE :: "Unreadable project"

Keep :: enum u8 {
	If_Touched,
	Always,
	Never,
}

Kept :: struct {
	id:       u64,
	slot:     int,
	name:     string,
	print:    u64,
	chat:     u64,
	at:       i64,
	bytes:    int,
	held:     []u8,
	next:     f64,
	replaces: u64,
	failed:   bool,
	written:  bool,
	plain:    bool,
	raw:      bool,
	listed:   bool,
}

Drop :: struct {
	slot, bytes: int,
}

Previous :: struct {
	list:       [dynamic]Kept,
	drops:      [dynamic]Drop,
	taken:      [dynamic]int,
	last_id:    u64,
	origin:     u64,
	guard:      u64,
	toast:      u64,
	toast_for:  u64,
	toast_save: bool,
	index_next: f64,
}

wall_now :: proc() -> i64 {
	return time.time_to_unix_nano(time.now()) / 1_000_000
}

fingerprint :: proc(a: ^App) -> u64 {
	text := lang.print(&a.session.doc, context.temp_allocator)
	return max(hash.fnv64a(transmute([]u8)a.name, hash.fnv64a(transmute([]u8)text)), 1)
}

chat_print :: proc(a: ^App) -> u64 {
	seed := u64(0xcbf29ce484222325)
	for l in a.thread.lines {
		seed = hash.fnv64a(transmute([]u8)line_pack(l), seed)
		seed = hash.fnv64a({0}, seed)
	}
	return seed
}

touched :: proc(a: ^App) -> bool {
	if fingerprint(a) != a.opened {
		return true
	}
	if len(a.thread.lines) <= a.opened_lines {
		return false
	}
	real := 0
	for e in a.previous.list {
		real += int(!e.plain && e.id != a.previous.origin)
	}
	return real < KEPT_MOST
}

mark_opened :: proc(a: ^App) {
	a.opened = fingerprint(a)
	a.opened_lines = len(a.thread.lines)
	settings_store(a)
}

short_name :: proc(name: string) -> string {
	if utf8.rune_count(name) <= KEPT_LETTERS {
		return name
	}
	return strings.concatenate({strings.cut(name, 0, KEPT_LETTERS - 1), "\u2026"}, context.temp_allocator)
}

age_text :: proc(at, now: i64) -> string {
	if at <= 0 {
		return "Earlier"
	}
	gone := max(now - at, 0) / 1000
	switch {
	case gone < 60:
		return "Just now"
	case gone < 3600:
		return fmt.tprintf("%d min ago", gone / 60)
	case gone < 86400:
		return fmt.tprintf("%d h ago", gone / 3600)
	case gone < 2 * 86400:
		return "Yesterday"
	}
	return fmt.tprintf("%d days ago", gone / 86400)
}

kept_name :: proc(slot: int) -> string {
	return LEGACY_NAME if slot == LEGACY_SLOT else fmt.tprintf("kept-%d.zcad", slot)
}

kept_find :: proc(p: ^Previous, id: u64) -> int {
	for e, i in p.list {
		if e.id == id {
			return i
		}
	}
	return -1
}

kept_newest :: proc(p: ^Previous) -> u64 {
	for e in p.list {
		if e.id != p.origin && !e.raw {
			return e.id
		}
	}
	return 0
}

kept_free_slot :: proc(p: ^Previous) -> int {
	search: for slot := 0;; slot += 1 {
		for e in p.list {
			if e.slot == slot {
				continue search
			}
		}
		for gone in p.drops {
			if gone.slot == slot {
				continue search
			}
		}
		if slice.contains(p.taken[:], slot) {
			continue
		}
		return slot
	}
}

kept_add :: proc(p: ^Previous, e: Kept, at := 0) -> u64 {
	e := e
	p.last_id += 1
	e.id = p.last_id
	e.name = strings.clone(e.name)
	inject_at(&p.list, at, e)
	return e.id
}

previous_free :: proc(p: ^Previous) {
	for e in p.list {
		delete(e.name)
		delete(e.held)
	}
	delete(p.list)
	delete(p.drops)
	delete(p.taken)
	p^ = {}
}

kept_encode :: proc(a: ^App) -> []u8 {
	data := project_bytes(a, KEPT_SHARE)
	if len(data) > KEPT_SHARE {
		delete(data)
		data = project_bytes(a, 0)
	}
	return data
}

store_clashed :: proc(a: ^App, name: string) -> bool {
	return a.host != nil && a.host.store_clash != nil && a.host.store_clash(name)
}

guest_begin :: proc(a: ^App) {
	a.guest = true
	ui.toast(&a.gui, "Another ZCAD window has saved its own project, so both are kept: this one will be under Previous projects.", .Warning)
	guest_store(a)
}

guest_store :: proc(a: ^App) {
	p := &a.previous
	i := kept_find(p, p.origin)
	if i < 0 && !touched(a) {
		return
	}
	if i < 0 {
		p.origin = kept_add(p, {slot = kept_free_slot(p)})
		i = 0
	}
	e := &p.list[i]
	delete(e.held)
	delete(e.name)
	e.name = strings.clone(a.name)
	e.held = kept_encode(a)
	e.bytes = len(e.held)
	e.print, e.chat, e.at = fingerprint(a), chat_print(a), wall_now()
	e.plain = false
	kept_store(a, e.id)
}

previous_keep :: proc(a: ^App, keep: Keep) {
	p := &a.previous
	origin := p.origin
	p.origin = 0
	plain := !touched(a)
	if keep == .Never || (keep == .If_Touched && plain) {
		return
	}
	print, chat := fingerprint(a), chat_print(a)
	id: u64
	for e, i in p.list {
		if e.print == print && e.chat == chat && !e.raw {
			same := e
			ordered_remove(&p.list, i)
			same.at = wall_now()
			same.plain = plain
			inject_at(&p.list, 0, same)
			id = same.id
			break
		}
	}
	if id != 0 {
		if p.list[0].held == nil {
			kept_trim(a)
			kept_index_store(a)
		}
	} else {
		data := kept_encode(a)
		id = kept_add(p, {slot = kept_free_slot(p), name = a.name, print = print, chat = chat, at = wall_now(), bytes = len(data), held = data, replaces = origin, plain = plain})
		first := !previous_failed(a)
		kept_store(a, id)
		if first && !a.guest && previous_failed(a) && a.host != nil && a.host.store_set != nil {
			a.host.store_set(AUTOSAVE_NAME, p.list[kept_find(p, id)].held)
		}
	}
	if keep == .If_Touched {
		previous_tell(a, id)
	}
}

previous_set_aside :: proc(a: ^App, data: []u8, err: zcad.Error) {
	p := &a.previous
	print := hash.fnv64a(data)
	id: u64
	for e in p.list {
		if e.raw && e.print == print {
			id = e.id
		}
	}
	if id == 0 {
		held := make([]u8, len(data))
		copy(held, data)
		id = kept_add(p, {slot = kept_free_slot(p), name = UNREADABLE, print = print, at = wall_now(), bytes = len(data), held = held, raw = true})
		kept_store(a, id)
	}
	p.toast_for = id
	p.toast_save = true
	p.toast = ui.toast(&a.gui, fmt.tprintf("Your last project could not be opened, so it was set aside unchanged: %s.", zcad.ERROR_TEXT[err]), .Error, "Save a copy")
}

previous_tell :: proc(a: ^App, id: u64, back := false) {
	p := &a.previous
	i := kept_find(p, id)
	if i < 0 {
		return
	}
	e := p.list[i]
	if e.failed && id == p.origin {
		return
	}
	ui.toast_dismiss(&a.gui, p.toast)
	p.toast_for = id
	p.toast_save = e.raw
	name := short_name(e.name)
	switch {
	case e.failed:
		p.toast = ui.toast(&a.gui, fmt.tprintf("%s could not be stored. %s, or it may be lost when ZCAD closes.", name, "Save a copy" if e.raw else "Bring it back and save it"), .Error, "Save a copy" if e.raw else "Bring back")
	case back:
		p.toast = ui.toast(&a.gui, fmt.tprintf("%s is back", short_name(a.name)), .Info, "Undo")
	case:
		p.toast = ui.toast(&a.gui, fmt.tprintf("Kept %s", name), .Info, "Bring back")
	}
}

previous_pending :: proc(a: ^App) -> (next: f64, pending: bool) {
	for e in a.previous.list {
		if e.held != nil {
			next = max(next, e.next)
			pending = true
		}
	}
	return
}

previous_failed :: proc(a: ^App) -> bool {
	for e in a.previous.list {
		if e.held != nil && e.failed {
			return true
		}
	}
	return false
}

store_refused :: proc(a: ^App, name: string, ok: bool) -> bool {
	if a.host == nil || a.host.store_set == nil {
		return true
	}
	return a.host.store_failed(name) if a.host.store_failed != nil else !ok
}

kept_store :: proc(a: ^App, id: u64) {
	p := &a.previous
	e := &p.list[kept_find(p, id)]
	name := kept_name(e.slot)
	ok := a.host != nil && a.host.store_set != nil && a.host.store_set(name, e.held)
	for _ in 0 ..< KEPT_SLOTS {
		if !store_clashed(a, name) {
			break
		}
		append(&p.taken, e.slot)
		e.slot = kept_free_slot(p)
		name = kept_name(e.slot)
		ok = a.host.store_set(name, e.held)
	}
	e.failed = store_refused(a, name, ok)
	e.written = true
	e.next = now_of(a) + (AUTOSAVE_RETRY if e.failed else KEPT_SETTLE)
	if !e.failed && KEPT_SETTLE == 0 {
		kept_settled(a, id)
	}
}

kept_slim :: proc(e: ^Kept) {
	project, err := zcad.decode(e.held)
	if err != .None {
		return
	}
	defer zcad.project_free(&project)
	if len(project.meshes) == 0 {
		return
	}
	meshes := project.meshes
	project.meshes = {}
	small := zcad.encode(&project)
	project.meshes = meshes
	if small == nil {
		return
	}
	old := e.held
	defer delete(old)
	e.held = small
	e.bytes = len(small)
}

kept_settled :: proc(a: ^App, id: u64) {
	p := &a.previous
	e := &p.list[kept_find(p, id)]
	delete(e.held)
	e.held = nil
	e.failed = false
	if gone := kept_find(p, e.replaces); gone >= 0 && p.list[gone].held == nil && p.origin != e.replaces && p.guard != e.replaces {
		kept_drop(p, gone)
	}
	kept_trim(a)
	kept_index_store(a)
}

kept_drop :: proc(p: ^Previous, i: int) {
	append(&p.drops, Drop{p.list[i].slot, p.list[i].bytes})
	delete(p.list[i].name)
	ordered_remove(&p.list, i)
}

kept_trim :: proc(a: ^App) {
	p := &a.previous
	count, total := 0, 0
	full := false
	for i := 0; i < len(p.list); {
		e := p.list[i]
		if e.held != nil || e.id == p.origin || e.id == p.guard {
			i += 1
			continue
		}
		if e.plain && i > 0 {
			kept_drop(p, i)
			continue
		}
		if !e.plain {
			count += 1
			total += e.bytes
			full ||= count > 1 && (count > KEPT_MOST || total > KEPT_BYTES)
			if full {
				kept_drop(p, i)
				continue
			}
		}
		i += 1
	}
}

kept_index_store :: proc(a: ^App) {
	for _ in 0 ..< 4 {
		if store_clashed(a, KEPT_INDEX) {
			kept_merge(a)
		}
		kept_index_write(a)
		if !store_clashed(a, KEPT_INDEX) {
			return
		}
	}
}

kept_merge :: proc(a: ^App) {
	p := &a.previous
	data := a.host.store_get(KEPT_INDEX)
	defer delete(data)
	present: map[int]bool
	defer delete(present)
	rest := string(data)
	merging: for line in strings.split_lines_iterator(&rest) {
		e, ok := kept_read(line)
		if !ok {
			continue
		}
		present[e.slot] = true
		for gone in p.drops {
			if gone.slot == e.slot {
				continue merging
			}
		}
		for &mine in p.list {
			if mine.slot != e.slot {
				continue
			}
			if mine.held == nil && mine.id != p.origin {
				delete(mine.name)
				e.id = mine.id
				e.name = strings.clone(e.name)
				mine = e
			}
			continue merging
		}
		kept_add(p, e, len(p.list))
	}
	for i := len(p.list) - 1; i >= 0; i -= 1 {
		e := p.list[i]
		if e.listed && !present[e.slot] && e.held == nil && e.id != p.origin && e.id != p.guard {
			delete(e.name)
			ordered_remove(&p.list, i)
		}
	}
	slice.stable_sort_by(p.list[:], proc(x, y: Kept) -> bool {return x.at > y.at})
	kept_trim(a)
}

kept_index_write :: proc(a: ^App) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "zcad kept 1\n")
	for e in a.previous.list {
		if e.held == nil {
			name, _ := strings.replace_all(e.name, "\n", " ", context.temp_allocator)
			fmt.sbprintf(&b, "%d %d %x %x %d %d %s\n", e.slot, 2 if e.raw else int(e.plain), e.print, e.chat, e.at, e.bytes, name)
		}
	}
	ok := a.host != nil && a.host.store_set != nil && a.host.store_set(KEPT_INDEX, b.buf[:])
	if store_refused(a, KEPT_INDEX, ok) {
		a.previous.index_next = now_of(a) + AUTOSAVE_RETRY
		return
	}
	a.previous.index_next = now_of(a) + KEPT_SETTLE
	if KEPT_SETTLE == 0 {
		kept_clean(a)
	}
}

kept_clean :: proc(a: ^App) {
	p := &a.previous
	p.index_next = 0
	for &e in p.list {
		e.listed ||= e.held == nil
	}
	for gone in p.drops {
		data := a.host.store_get(kept_name(gone.slot))
		if len(data) == gone.bytes {
			a.host.store_set(kept_name(gone.slot), nil)
		}
		delete(data)
	}
	clear(&p.drops)
}

previous_due :: proc(a: ^App) -> bool {
	p := &a.previous
	if p.index_next > 0 && now_of(a) >= p.index_next {
		return true
	}
	for e in p.list {
		if e.held != nil && now_of(a) >= e.next {
			return true
		}
	}
	return false
}

previous_tick :: proc(a: ^App) {
	p := &a.previous
	if p.toast != 0 && ui.toast_acted(&a.gui, p.toast) {
		if p.toast_save {
			kept_save_copy(a, p.toast_for)
		} else {
			bring_back(a, p.toast_for)
		}
		return
	}
	if !a.guest && store_clashed(a, AUTOSAVE_NAME) {
		guest_begin(a)
	}
	if store_clashed(a, SETTINGS_NAME) {
		settings_store(a)
	}
	if store_clashed(a, KEPT_INDEX) {
		kept_index_store(a)
	} else if p.index_next > 0 && now_of(a) >= p.index_next {
		if store_refused(a, KEPT_INDEX, true) {
			kept_index_store(a)
		} else {
			kept_clean(a)
		}
	}
	waiting := make([dynamic]u64, 0, len(p.list), context.temp_allocator)
	for e in p.list {
		if e.held != nil {
			append(&waiting, e.id)
		}
	}
	for id in waiting {
		kept_tick(a, id)
	}
}

kept_tick :: proc(a: ^App, id: u64) {
	e := &a.previous.list[kept_find(&a.previous, id)]
	if store_clashed(a, kept_name(e.slot)) {
		kept_store(a, id)
		return
	}
	refused := store_refused(a, kept_name(e.slot), !e.failed)
	if refused && !e.failed {
		e.failed = true
		e.written = false
		e.next = now_of(a) + AUTOSAVE_RETRY
		previous_tell(a, id)
		return
	}
	if e.failed && e.written && !refused {
		kept_settled(a, id)
		return
	}
	if now_of(a) < e.next {
		return
	}
	if !e.failed {
		kept_settled(a, id)
		return
	}
	if !e.raw {
		kept_slim(e)
	}
	kept_store(a, id)
}

kept_data :: proc(a: ^App, e: Kept) -> []u8 {
	if e.held != nil {
		out := make([]u8, len(e.held))
		copy(out, e.held)
		return out
	}
	if a.host == nil || a.host.store_get == nil {
		return nil
	}
	return a.host.store_get(kept_name(e.slot))
}

kept_save_copy :: proc(a: ^App, id: u64) {
	i := kept_find(&a.previous, id)
	if i < 0 {
		return
	}
	data := kept_data(a, a.previous.list[i])
	defer delete(data)
	if len(data) == 0 || a.host.file_save == nil || !a.host.file_save("unreadable-project.zcad", data) {
		ui.toast(&a.gui, "The copy could not be saved.", .Error)
		return
	}
	ui.toast(&a.gui, "Saved unreadable-project.zcad")
}

bring_back :: proc(a: ^App, which: u64 = 0) {
	p := &a.previous
	id := which if which != 0 else kept_newest(p)
	i := kept_find(p, id)
	if i < 0 {
		return
	}
	ui.toast_dismiss(&a.gui, p.toast)
	p.toast = 0
	e := p.list[i]
	data := kept_data(a, e)
	defer delete(data)
	project, err := zcad.decode(data)
	if err != .None {
		p.toast_for = id
		p.toast_save = true
		text := fmt.tprintf("%s could not be opened, so nothing was changed: %s.", short_name(e.name), zcad.ERROR_TEXT[err])
		p.toast = ui.toast(&a.gui, text, .Error, "Save a copy" if len(data) > 0 else "")
		return
	}
	defer zcad.project_free(&project)
	p.guard = id
	open_decoded(a, &project, .Always)
	p.guard = 0
	a.opened = fingerprint(a) if e.plain else 0
	a.opened_lines = len(a.thread.lines)
	p.origin = id if !e.raw else 0
	settings_store(a)
	autosave_now(a)
	a.sheet = .None
	a.thread.open = false
	if len(p.list) > 0 && p.list[0].id != id {
		previous_tell(a, p.list[0].id, true)
	}
}

previous_match :: proc(a: ^App) {
	print, chat := fingerprint(a), chat_print(a)
	for e in a.previous.list {
		if e.print == print && e.chat == chat && !e.raw {
			a.previous.origin = e.id
			return
		}
	}
}

previous_load :: proc(a: ^App) {
	if a.host == nil || a.host.store_get == nil {
		return
	}
	p := &a.previous
	data := a.host.store_get(KEPT_INDEX)
	defer delete(data)
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if e, ok := kept_read(line); ok {
			kept_add(p, e, len(p.list))
		}
	}
	search: for slot in LEGACY_SLOT ..< KEPT_SLOTS {
		for e in p.list {
			if e.slot == slot {
				continue search
			}
		}
		if found := a.host.store_get(kept_name(slot)); len(found) > 0 {
			kept_adopt(p, slot, found)
			delete(found)
		}
	}
}

kept_adopt :: proc(p: ^Previous, slot: int, data: []u8) {
	project, err := zcad.decode(data)
	defer zcad.project_free(&project)
	raw := err != .None
	kept_add(p, {slot = slot, name = UNREADABLE if raw else project.name, print = hash.fnv64a(data), bytes = len(data), raw = raw}, len(p.list))
}

kept_read :: proc(line: string) -> (e: Kept, ok: bool) {
	rest := line
	parts: [6]string
	for &part in parts {
		at := strings.index_byte(rest, ' ')
		if at < 0 {
			return
		}
		part = rest[:at]
		rest = rest[at + 1:]
	}
	e.slot = strconv.parse_int(parts[0], 10) or_return
	kind := strconv.parse_int(parts[1], 10) or_return
	e.print = strconv.parse_u64_of_base(parts[2], 16) or_return
	e.chat = strconv.parse_u64_of_base(parts[3], 16) or_return
	e.at = strconv.parse_i64_of_base(parts[4], 10) or_return
	if e.at < SECONDS_BELOW {
		e.at *= 1000
	}
	e.bytes = strconv.parse_int(parts[5], 10) or_return
	e.plain = kind == 1
	e.raw = kind == 2
	e.listed = true
	e.name = rest
	return e, e.slot >= LEGACY_SLOT && rest != ""
}

previous_menu :: proc(a: ^App, c: ^ui.Ctx) {
	p := &a.previous
	shown := 0
	chosen: u64
	now := wall_now()
	if ui.scope(c, "previous") {
		for e in p.list {
			if e.id == p.origin {
				continue
			}
			if shown == 0 {
				if ui.column(c, {w = ui.FILL, pad = {10, 10, 10, 4}}, "previous_head") {
					ui.label(c, "Previous projects", .Label)
				}
			}
			shown += 1
			if ui.scope(c, int(e.id)) {
				if ui.menu_item(c, short_name(e.name), hint = age_text(e.at, now)) {
					chosen = e.id
				}
			}
		}
	}
	if chosen != 0 {
		bring_back(a, chosen)
	}
}
