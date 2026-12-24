package ui

import "base:runtime"
import "core:log"
import "core:math"
import "z:core"

CHUNK :: 256
MAX_GHOSTS :: 64
KEEP_FRAMES :: 900
OFF_SCREEN :: f32(-1e5)

Flag :: enum u32 {
	Clip,
	Scroll_X,
	Scroll_Y,
	Block,
	Hit,
	Focus,
	Drag_X,
	Drag_Y,
	Snap,
	Snap_Children,
	No_Enter,
	No_Exit,
	Popup,
	Modal,
	Disabled,
	Pinned,
	Glass,
	Solid,
	Text_Input,
}
Flags :: bit_set[Flag;u32]

State :: struct {
	id:        Id,
	frame:     u32,
	born:      u32,
	dup_frame: u32,
	dup:       u32,
	x:         Vec4,
	v:         Vec4,
	to:        Vec4,
	abs:       Vec4,
	vis:       Vec4,
	tint:      Color,
	aux:       Vec4,
	aux_v:     Vec4,
	aux_to:    Vec4,
	enter:     f32,
	hover:     f32,
	hold:      f32,
	hold_v:    f32,
	lit:       f32,
	fling:     Vec2,
	content:   Vec2,
	content_was: Vec2,
	scroll:    [2]f64,
	scroll_to: [2]f64,
	number:    f64,
	parent_popup: Id,
	z:         u8,
	seen:      bool,
	tinted:    bool,
	primed:    bool,
	open:      bool,
}

Hit :: struct {
	id:     Id,
	target: Vec4,
	vis:    Vec4,
	flags:  Flags,
	scroll: Id,
	popup:  Id,
	z:      u8,
}

Focusable :: struct {
	id:     Id,
	scroll: Id,
	rect:   Vec4,
	z:      u8,
}

Ordered :: struct {
	state:      ^State,
	id:         Id,
	end:        i32,
	z:          u8,
	keep_quiet: bool,
	start:      [core.Layer]u32,
	stop:       [core.Layer]u32,
	mark:       [core.Layer]u32,
}

Ghost :: struct {
	id:     Id,
	alive:  bool,
	alpha:  f32,
	prims:  [core.Layer][dynamic]core.Prim,
	clips:  [dynamic]Vec4,
	remap:  [dynamic]u32,
}

Cursor :: enum u8 {
	Arrow,
	Hand,
	Text,
	Resize_X,
	Grab,
	Forbidden,
}

Callbacks :: struct {
	clipboard_get: proc() -> string,
	clipboard_set: proc(s: string),
	text_input:    proc(on: bool, rect: Vec4),
	keyboard_rect: proc() -> Vec4,
}

Signal :: struct {
	id:             Id,
	hovered:        bool,
	pressed:        bool,
	held:           bool,
	released:       bool,
	clicked:        bool,
	double_clicked: bool,
	context_menu:   bool,
	focused:        bool,
	by_key:         bool,
	drag:           Vec2,
	mouse:          Vec2,
}

Metrics :: struct {
	control: f32,
	glass:   f32,
	row:     f32,
	slider:  f32,
	pad:     f32,
	text:    f32,
	icon:    f32,
}

Pen :: struct {
	recording: bool,
	layer:     core.Layer,
	clip:      u32,
	alpha:     f32,
}

Ctx :: struct {
	allocator:            runtime.Allocator,
	fonts:                [core.Font_Id]^core.Font,
	theme:                core.Theme,
	metrics:              Metrics,
	callbacks:            Callbacks,
	reduced_motion:       bool,
	reduced_transparency: bool,
	report_collisions:    bool,

	input:                core.Input,
	size:                 Vec2,
	safe:                 Vec4,
	keyboard:             Vec4,
	dt:                   f32,
	time:                 f64,
	frame:                u32,
	decay:                f32,
	fade:                 f32,
	keys:                 bit_set[core.Key_Code],
	typed:                string,
	repeat_time:          f32,

	mouse:                Vec2,
	delta:                Vec2,
	press_pos:            Vec2,
	press_time:           f64,
	moved:                bool,
	down:                 bool,
	hot:                  Id,
	active:               Id,
	focus:                Id,
	focus_visible:        bool,
	pressed_id:           Id,
	released_id:          Id,
	clicked_id:           Id,
	doubled_id:           Id,
	context_id:           Id,
	last_click_id:        Id,
	last_click_time:      f64,
	click_count:          int,
	long_pressed:         bool,
	press_flags:          Flags,
	press_scroll:         Id,
	press_popup:          Id,
	pressed_any:          bool,
	wheel_id:             Id,
	hot_flags:            Flags,
	cursor:               Cursor,
	text_focus:           Id,
	text_rect:            Vec4,
	text_on:              Id,
	editing:              Id,
	number_text:          Text,
	blur_id:              Id,
	grab_id:              Id,
	grab_from:            Vec2,
	grab_click:           Id,
	pinch_at:             Vec2,
	pinching:             bool,
	drag_value:           f64,
	edit_start:           f64,

	last_id:              Id,
	last_state:           ^State,
	last_signal:          Signal,
	committed:            bool,
	tip_id:               Id,
	tip_start:            f64,
	tip_warm:             f64,
	tip_text:             string,
	tip_beside:           bool,
	tip_shown:            bool,

	chunks:               [dynamic]^[CHUNK]State,
	free_states:          [dynamic]^State,
	keys_table:           []Id,
	vals_table:           []^State,
	live:                 int,
	sweep:                int,

	boxes:                [dynamic]Box,
	surfaces:             [dynamic]Surface,
	texts:                [dynamic]Text_Leaf,
	paints:               [dynamic]Paint,
	lines:                [dynamic]Line,
	runs:                 [dynamic]Run,
	canvas:               [dynamic]core.Prim,
	pending_views:        [dynamic]Pending_View,
	stack:                [dynamic]i32,
	seeds:                [dynamic]Id,
	deferred:             [dynamic]i32,
	glasses:              [dynamic]i32,
	content_rects:        [dynamic]Vec4,
	order:                [2][dynamic]Ordered,
	hits:                 [dynamic]Hit,
	focusables:           [dynamic]Focusable,
	lists:                [2]core.Draw_List,
	cur:                  int,
	scratch:              Scratch,
	ghosts:               [MAX_GHOSTS]Ghost,
	toasts:               [MAX_TOASTS]Toast,
	toast_serial:         u64,
	pen:                  Pen,
	ring:                 Spring(Vec4),
	ring_alpha:           f32,
	top_popup:            Id,
	next_top_popup:       Id,
	scope_z:              u8,
	next_scope_z:         u8,
	snap_next:            bool,
	moving:               bool,
	settle:               int,
	wake:                 f32,
	collisions:           int,
	total_collisions:     int,
}

init :: proc(c: ^Ctx, fonts: [core.Font_Id]^core.Font, allocator := context.allocator) {
	c^ = {}
	c.allocator = allocator
	c.fonts = fonts
	c.theme = core.DARK
	c.report_collisions = ODIN_DEBUG
	c.chunks.allocator = allocator
	c.free_states.allocator = allocator
	c.keys_table = make([]Id, 1024, allocator)
	c.vals_table = make([]^State, 1024, allocator)
	c.boxes = make([dynamic]Box, 0, 512, allocator)
	c.surfaces.allocator = allocator
	c.texts.allocator = allocator
	c.paints.allocator = allocator
	c.lines.allocator = allocator
	c.runs.allocator = allocator
	c.canvas.allocator = allocator
	c.pending_views.allocator = allocator
	c.stack.allocator = allocator
	c.seeds.allocator = allocator
	c.deferred.allocator = allocator
	c.glasses.allocator = allocator
	c.content_rects.allocator = allocator
	c.hits.allocator = allocator
	c.focusables.allocator = allocator
	for i in 0 ..< 2 {
		c.order[i].allocator = allocator
		c.lists[i].clips.allocator = allocator
		c.lists[i].viewports.allocator = allocator
		for layer in core.Layer {
			c.lists[i].prims[layer].allocator = allocator
		}
	}
	for &g in c.ghosts {
		g.clips.allocator = allocator
		g.remap.allocator = allocator
		for layer in core.Layer {
			g.prims[layer].allocator = allocator
		}
	}
	text_init(&c.number_text, allocator)
	scratch_init(&c.scratch, allocator)
}

destroy :: proc(c: ^Ctx) {
	for chunk in c.chunks {
		free(chunk, c.allocator)
	}
	delete(c.chunks)
	delete(c.free_states)
	delete(c.keys_table, c.allocator)
	delete(c.vals_table, c.allocator)
	delete(c.boxes)
	delete(c.surfaces)
	delete(c.texts)
	delete(c.paints)
	delete(c.lines)
	delete(c.runs)
	delete(c.canvas)
	delete(c.pending_views)
	delete(c.stack)
	delete(c.seeds)
	delete(c.deferred)
	delete(c.glasses)
	delete(c.content_rects)
	delete(c.hits)
	delete(c.focusables)
	for i in 0 ..< 2 {
		delete(c.order[i])
		delete(c.lists[i].clips)
		delete(c.lists[i].viewports)
		for layer in core.Layer {
			delete(c.lists[i].prims[layer])
		}
	}
	for g in c.ghosts {
		delete(g.clips)
		delete(g.remap)
		for layer in core.Layer {
			delete(g.prims[layer])
		}
	}
	text_free(&c.number_text)
	scratch_free(&c.scratch)
	c^ = {}
}

set_host :: proc(c: ^Ctx, h: ^core.Host) {
	c.callbacks.clipboard_get = h.clipboard_get
	c.callbacks.clipboard_set = h.clipboard_set
	c.callbacks.text_input = h.text_input
}

state_find :: proc(c: ^Ctx, id: Id) -> ^State {
	mask := u64(len(c.keys_table) - 1)
	i := (u64(id) >> 1) & mask
	for {
		k := c.keys_table[i]
		if k == id {
			return c.vals_table[i]
		}
		if k == NO_ID {
			return nil
		}
		i = (i + 1) & mask
	}
}

@(private)
table_put :: proc(keys: []Id, vals: []^State, id: Id, s: ^State) {
	mask := u64(len(keys) - 1)
	i := (u64(id) >> 1) & mask
	for keys[i] != NO_ID {
		i = (i + 1) & mask
	}
	keys[i] = id
	vals[i] = s
}

@(private)
table_remove :: proc(c: ^Ctx, id: Id) {
	mask := u64(len(c.keys_table) - 1)
	i := (u64(id) >> 1) & mask
	for c.keys_table[i] != id {
		if c.keys_table[i] == NO_ID {
			return
		}
		i = (i + 1) & mask
	}
	j := i
	for {
		j = (j + 1) & mask
		if c.keys_table[j] == NO_ID {
			break
		}
		home := (u64(c.keys_table[j]) >> 1) & mask
		if ((j - home) & mask) >= ((j - i) & mask) {
			c.keys_table[i] = c.keys_table[j]
			c.vals_table[i] = c.vals_table[j]
			i = j
		}
	}
	c.keys_table[i] = NO_ID
	c.vals_table[i] = nil
}

state_make :: proc(c: ^Ctx, id: Id) -> ^State {
	if (c.live + 1) * 2 > len(c.keys_table) {
		n := len(c.keys_table) * 2
		keys := make([]Id, n, c.allocator)
		vals := make([]^State, n, c.allocator)
		for k, i in c.keys_table {
			if k != NO_ID {
				table_put(keys, vals, k, c.vals_table[i])
			}
		}
		delete(c.keys_table, c.allocator)
		delete(c.vals_table, c.allocator)
		c.keys_table = keys
		c.vals_table = vals
	}
	if len(c.free_states) == 0 {
		chunk := new([CHUNK]State, c.allocator)
		append(&c.chunks, chunk)
		reserve(&c.free_states, len(c.chunks) * CHUNK)
		#reverse for &s in chunk {
			append(&c.free_states, &s)
		}
	}
	s := pop(&c.free_states)
	s^ = {
		id = id,
	}
	table_put(c.keys_table, c.vals_table, id, s)
	c.live += 1
	return s
}

state_drop :: proc(c: ^Ctx, s: ^State) {
	table_remove(c, s.id)
	s^ = {}
	append(&c.free_states, s)
	c.live -= 1
}

state_get :: #force_inline proc(c: ^Ctx, id: Id) -> ^State {
	s := state_find(c, id)
	return s if s != nil else state_make(c, id)
}

@(private)
sweep_states :: proc(c: ^Ctx) {
	total := len(c.chunks) * CHUNK
	if total == 0 {
		return
	}
	for _ in 0 ..< min(total, 128) {
		c.sweep = (c.sweep + 1) % total
		s := &c.chunks[c.sweep / CHUNK][c.sweep % CHUNK]
		if s.id != NO_ID && c.frame - s.frame > KEEP_FRAMES {
			state_drop(c, s)
		}
	}
}

@(private)
claim :: proc(c: ^Ctx, id: Id, auto: bool) -> (s: ^State, fresh: bool) {
	s = state_get(c, id)
	if s.frame == c.frame {
		if !auto {
			c.collisions += 1
			c.total_collisions += 1
			if c.report_collisions {
				log.warnf("ui id collision %x", u64(id))
			}
		}
		base := s
		if base.dup_frame != c.frame {
			base.dup_frame = c.frame
			base.dup = 0
		}
		for s.frame == c.frame {
			base.dup += 1
			s = state_get(c, hash_word(base.id, u64(base.dup)))
		}
	}
	fresh = s.frame + 1 != c.frame || s.frame == 0
	s.frame = c.frame
	if fresh {
		s.born = c.frame
		s.hover = 0
		s.hold = 0
		s.hold_v = 0
		s.lit = 0
		s.tinted = false
		s.primed = false
		s.seen = false
		s.open = false
	}
	return
}

seed :: #force_inline proc(c: ^Ctx) -> Id {
	return c.seeds[len(c.seeds) - 1]
}

make_id_string :: proc(c: ^Ctx, key: string) -> Id {
	return hash_string(seed(c), key)
}

make_id_int :: proc(c: ^Ctx, key: int) -> Id {
	return hash_word(seed(c), u64(key) * 2 + 1)
}

make_id :: proc {
	make_id_string,
	make_id_int,
}

push_id :: proc(c: ^Ctx, key: $T) {
	append(&c.seeds, make_id(c, key))
}

pop_id :: proc(c: ^Ctx) {
	pop(&c.seeds)
}

@(deferred_in = scope_string_end)
scope_string :: proc(c: ^Ctx, key: string) -> bool {
	push_id(c, key)
	return true
}

@(private)
scope_string_end :: proc(c: ^Ctx, key: string) {
	pop_id(c)
}

@(deferred_in = scope_int_end)
scope_int :: proc(c: ^Ctx, key: int) -> bool {
	push_id(c, key)
	return true
}

@(private)
scope_int_end :: proc(c: ^Ctx, key: int) {
	pop_id(c)
}

scope :: proc {
	scope_string,
	scope_int,
}

@(private)
is_off :: #force_inline proc(p: Vec2) -> bool {
	return p.x < OFF_SCREEN || p.y < OFF_SCREEN
}

REPEAT_KEYS :: bit_set[core.Key_Code]{.Backspace, .Delete, .Left, .Right, .Up, .Down, .Page_Up, .Page_Down}

begin :: proc(c: ^Ctx, input: ^core.Input) {
	resized := input.size != c.size
	c.input = input^
	c.size = input.size
	c.time = input.time
	idle := !c.moving && c.settle == 0
	c.dt = clamp(input.dt, 0, 1.0 / 60 if idle else 0.1)
	c.frame += 1
	c.decay = math.exp(-OMEGA * c.dt)
	c.fade = 1 - math.exp(-EASE_RATE * c.dt)
	if c.reduced_motion {
		c.decay = 0
		c.fade = 1
	}
	c.moving = false
	c.wake = math.F32_MAX
	c.collisions = 0
	c.settle = max(0, c.settle - 1)
	c.snap_next = resized || c.frame == 1
	c.metrics = {28, 36, 26, 40, 10, 14, 16}
	if input.is_touch {
		c.metrics = {44, 48, 44, 56, 14, 16, 20}
	}
	c.keyboard = c.callbacks.keyboard_rect() if c.callbacks.keyboard_rect != nil else {}
	c.safe = input.safe
	if c.keyboard.w > 0 {
		c.safe.w = max(c.safe.w, c.size.y - c.keyboard.y)
	}

	scratch_reset(&c.scratch)
	clear(&c.boxes)
	clear(&c.surfaces)
	clear(&c.texts)
	clear(&c.paints)
	clear(&c.lines)
	clear(&c.runs)
	clear(&c.canvas)
	clear(&c.pending_views)
	clear(&c.stack)
	clear(&c.seeds)

	c.cursor = .Arrow
	c.last_id = NO_ID
	c.last_state = nil
	c.last_signal = {}
	c.committed = false
	c.tip_shown = false
	c.text_focus = NO_ID
	c.top_popup = c.next_top_popup
	c.next_top_popup = NO_ID
	c.scope_z = c.next_scope_z
	c.next_scope_z = 0
	c.pen = {
		recording = true,
		alpha     = 1,
	}

	c.blur_id = NO_ID
	read_keys(c)
	read_pointer(c)
	if input.pressed != {} || input.released != {} || input.keys_pressed != {} || len(input.text) > 0 || input.wheel != {} || resized {
		c.settle = 2
	}

	append(&c.seeds, Id(0x5a434144))
	root, _ := claim(c, Id(0x5a434145), false)
	b := push_raw(&c.boxes)
	b^ = {
		state   = root,
		parent  = -1,
		first   = -1,
		last    = -1,
		next    = -1,
		surface = -1,
		text    = -1,
		paint   = -1,
		run     = -1,
		dir     = .Column,
		alpha   = 1,
	}
	append(&c.stack, 0)
}

@(private)
read_keys :: proc(c: ^Ctx) {
	c.keys = c.input.keys_pressed
	c.typed = c.input.text
	held := c.input.keys_down & REPEAT_KEYS
	if c.keys & REPEAT_KEYS != {} || held == {} {
		c.repeat_time = 0
	} else {
		c.repeat_time += c.dt
		c.moving = true
		if c.repeat_time > 0.55 {
			c.repeat_time -= 0.035
			c.keys += held
		}
	}
	if .Tab in c.keys && len(c.focusables) > 0 {
		c.keys -= {.Tab}
		focus_move(c, -1 if .Shift in c.input.mods else 1)
	}
}

focus_move :: proc(c: ^Ctx, step: int, same_level := false) {
	n := len(c.focusables)
	if n == 0 {
		return
	}
	at := -1
	for f, i in c.focusables {
		if f.id == c.focus {
			at = i
		}
	}
	if at < 0 && step < 0 {
		at = 0
	}
	for _ in 0 ..< n {
		next := at + step
		if same_level && (at < 0 || next < 0 || next >= n || c.focusables[next].z != c.focusables[at].z) {
			return
		}
		at = (next + n) % n
		f := c.focusables[at]
		if f.z < c.scope_z {
			continue
		}
		leave_edit(c)
		c.focus = f.id
		c.focus_visible = true
		reveal(c, f)
		return
	}
}

@(private)
reveal :: proc(c: ^Ctx, f: Focusable) {
	if f.scroll == NO_ID {
		return
	}
	s := state_find(c, f.scroll)
	if s == nil {
		return
	}
	shift := s.scroll - s.scroll_to
	top := f.rect.y + f32(shift.y) - 8
	bottom := f.rect.y + f.rect.w + f32(shift.y) + 8
	if top < s.abs.y {
		s.scroll_to.y -= f64(s.abs.y - top)
	} else if bottom > s.abs.y + s.abs.w {
		s.scroll_to.y += f64(bottom - s.abs.y - s.abs.w)
	}
}

@(private)
hit_test :: proc(c: ^Ctx, p: Vec2) -> ^Hit {
	if is_off(p) {
		return nil
	}
	found: ^Hit
	#reverse for &h in c.hits {
		if rect_has(h.target, p) {
			found = &h
			break
		}
	}
	if found != nil && (.Hit in found.flags || .Modal in found.flags) {
		return found
	}
	#reverse for &h in c.hits {
		if found != nil && h.z < found.z {
			break
		}
		if .Hit in h.flags && rect_has(h.vis, p) {
			return &h
		}
	}
	if c.input.is_touch {
		best: ^Hit
		best_distance := f32(1e9)
		#reverse for &h in c.hits {
			if found != nil && h.z < found.z {
				break
			}
			if .Hit not_in h.flags || h.target.z <= 0 || h.target.w <= 0 {
				continue
			}
			grow := Vec2{max(0, (44 - h.target.z) * 0.5), max(0, (44 - h.target.w) * 0.5)}
			r := Vec4{h.target.x - grow.x, h.target.y - grow.y, h.target.z + 2 * grow.x, h.target.w + 2 * grow.y}
			if !rect_has(r, p) {
				continue
			}
			centre := Vec2{h.target.x + h.target.z * 0.5, h.target.y + h.target.w * 0.5}
			d := math.hypot(p.x - centre.x, p.y - centre.y)
			if d < best_distance {
				best = &h
				best_distance = d
			}
		}
		if best != nil {
			return best
		}
	}
	return found
}

@(private)
read_pointer :: proc(c: ^Ctx) {
	in_ := &c.input
	previous := c.mouse
	c.mouse = in_.mouse
	if is_off(c.mouse) && (.Left in in_.released || .Left in in_.down) && !is_off(previous) {
		c.mouse = previous
	}
	c.delta = c.mouse - previous
	if is_off(previous) || is_off(c.mouse) || .Left in in_.pressed {
		c.delta = {}
	}
	c.pressed_id = NO_ID
	c.released_id = NO_ID
	c.clicked_id = NO_ID
	c.doubled_id = NO_ID
	c.context_id = NO_ID
	c.wheel_id = NO_ID
	c.pressed_any = false
	c.press_popup = NO_ID

	h := hit_test(c, c.mouse)
	over := h.id if h != nil else NO_ID
	c.hot_flags = h.flags if h != nil else {}
	if h != nil && in_.wheel != {} {
		c.wheel_id = h.scroll
	}
	if .Left in in_.pressed {
		c.pressed_any = true
		c.active = over
		c.pressed_id = over
		c.press_pos = c.mouse
		c.press_time = c.time
		c.moved = false
		c.long_pressed = false
		c.press_flags = c.hot_flags
		c.press_scroll = h.scroll if h != nil else NO_ID
		c.press_popup = h.popup if h != nil else NO_ID
		c.focus_visible = false
		if .Focus not_in c.hot_flags {
			leave_edit(c)
			c.focus = NO_ID
		} else if c.focus != over {
			leave_edit(c)
			c.focus = over
		}
		if over != NO_ID && over == c.last_click_id && c.time - c.last_click_time < 0.35 {
			c.click_count += 1
		} else {
			c.click_count = 1
		}
		c.last_click_id = over
		c.last_click_time = c.time
	} else if .Right in in_.pressed || .Middle in in_.pressed {
		c.pressed_any = true
		c.press_popup = h.popup if h != nil else NO_ID
		c.grab_id = over
		c.grab_from = c.mouse
	}
	c.grab_click = NO_ID
	if in_.down & {.Right, .Middle} == {} {
		d := c.mouse - c.grab_from
		if .Right in in_.released && math.hypot(d.x, d.y) < 4 {
			c.grab_click = c.grab_id
		}
		c.grab_id = NO_ID
	}
	travel := c.mouse - c.press_pos
	slop: f32 = 8 if in_.is_touch else 3
	if c.active != NO_ID && !c.moved && math.hypot(travel.x, travel.y) > slop {
		c.moved = true
		c.click_count = 0
		if in_.is_touch && c.press_scroll != NO_ID && c.press_scroll != c.active {
			vertical := abs(travel.y) >= abs(travel.x)
			owned := (.Drag_Y in c.press_flags) if vertical else (.Drag_X in c.press_flags)
			if !owned {
				c.active = c.press_scroll
			}
		}
	}
	if in_.is_touch && c.active != NO_ID && !c.moved && !c.long_pressed && .Left in in_.down {
		c.moving = true
		if c.time - c.press_time > 0.5 {
			c.long_pressed = true
			c.context_id = c.active
		}
	}
	if .Right in in_.pressed {
		c.context_id = over
	}
	if .Left in in_.released && c.active != NO_ID {
		c.released_id = c.active
		if (over == c.active || !c.moved) && !c.long_pressed && len(in_.touches) < 2 {
			c.clicked_id = c.active
			if c.click_count == 2 {
				c.doubled_id = c.active
			}
		}
	}
	c.hot = over
	if in_.is_touch && .Left not_in in_.down && .Left not_in in_.released {
		c.hot = NO_ID
	}
}

signal :: proc(c: ^Ctx, s: ^State, disabled := false) -> (g: Signal) {
	id := s.id
	g.id = id
	g.mouse = c.mouse
	if !disabled {
		g.hovered = c.hot == id && (c.active == NO_ID || c.active == id)
		g.pressed = c.pressed_id == id
		g.held = c.active == id
		g.released = c.released_id == id
		g.clicked = c.clicked_id == id
		g.double_clicked = c.doubled_id == id
		g.context_menu = c.context_id == id
		g.focused = c.focus == id
		if g.held {
			g.drag = c.delta
		}
		if g.focused && c.focus_visible && c.editing != id && c.input.mods - {.Shift} == {} && (.Enter in c.keys || .Space in c.keys) {
			g.clicked = true
			g.by_key = true
			c.keys -= {.Enter, .Space}
		}
	}
	hot: f32 = 1 if g.hovered || (g.focused && c.focus_visible) else 0
	if approach(&s.hover, hot, c.fade) {
		c.moving = true
	}
	down: f32 = 1 if g.held && (g.hovered || .Drag_X in c.press_flags) else 0
	if spring_step_unit(&s.hold, &s.hold_v, down, 1e4 if c.reduced_motion else OMEGA_LEAD, c.dt) {
		c.moving = true
	}
	c.last_id = id
	c.last_state = s
	c.last_signal = g
	return
}

lit :: proc(c: ^Ctx, s: ^State, on: bool) -> f32 {
	to: f32 = 1 if on else 0
	if !s.primed {
		s.lit = to
		s.primed = true
	}
	if approach(&s.lit, to, c.fade) {
		c.moving = true
	}
	return s.lit
}

aux_spring :: proc(c: ^Ctx, s: ^State, i: int, to: f32, omega: f32 = OMEGA) -> f32 {
	if s.born == c.frame || c.reduced_motion {
		s.aux[i] = to
		s.aux_v[i] = 0
	}
	s.aux_to[i] = to
	if spring_step_unit(&s.aux[i], &s.aux_v[i], to, omega, c.dt) {
		c.moving = true
	}
	return s.aux[i]
}

spring :: proc(c: ^Ctx, key: string, to: $T, omega: f32 = OMEGA) -> T {
	s, _ := claim(c, make_id(c, key), false)
	when T == f32 {
		return aux_spring(c, s, 0, to, omega)
	} else {
		out: T
		for i in 0 ..< len(T) {
			out[i] = aux_spring(c, s, i, to[i], omega)
		}
		return out
	}
}

animating :: proc(c: ^Ctx) -> bool {
	return c.moving || c.settle > 0 || c.wake < math.F32_MAX
}

wake_after :: proc(c: ^Ctx) -> f32 {
	if c.moving || c.settle > 0 {
		return 0
	}
	return c.wake
}

wants_mouse :: proc(c: ^Ctx) -> bool {
	return c.active != NO_ID || c.hot != NO_ID
}

wants_keyboard :: proc(c: ^Ctx) -> bool {
	return c.text_on != NO_ID
}

last :: proc(c: ^Ctx) -> Signal {
	return c.last_signal
}

last_rect :: proc(c: ^Ctx) -> Vec4 {
	return c.last_state.abs if c.last_state != nil else {}
}

committed :: proc(c: ^Ctx) -> bool {
	return c.committed
}

@(private)
leave_edit :: proc(c: ^Ctx) {
	if c.editing != NO_ID {
		c.blur_id = c.editing
		c.editing = NO_ID
	}
}

set_focus :: proc(c: ^Ctx, id: Id) {
	if c.focus != id {
		leave_edit(c)
	}
	c.focus = id
}

focus_last :: proc(c: ^Ctx) {
	set_focus(c, c.last_id)
}

key_pressed :: proc(c: ^Ctx, key: core.Key_Code, mods: bit_set[core.Mod] = {}) -> bool {
	if key not_in c.keys || c.input.mods != mods {
		return false
	}
	c.keys -= {key}
	return true
}

command_pressed :: proc(c: ^Ctx, key: core.Key_Code, shift := false) -> bool {
	m := c.input.mods
	if key not_in c.keys || (.Ctrl not_in m && .Super not_in m) || (.Shift in m) != shift || .Alt in m {
		return false
	}
	c.keys -= {key}
	return true
}
