package ui

import "base:runtime"
import "core:math"
import "core:unicode"
import "core:unicode/utf8"
import "z:core"

Edit :: struct {
	at:       int,
	removed:  int,
	inserted: int,
	bytes:    int,
	caret:    int,
	anchor:   int,
	typed:    bool,
}

Text :: struct {
	data:    [dynamic]u8,
	caret:   int,
	anchor:  int,
	goal:    f32,
	scroll:  Vec2,
	history: [dynamic]Edit,
	bytes:   [dynamic]u8,
	applied: int,
	version: u32,
	revealed: u32,
	last_caret: int,
}

Edit_Result :: struct {
	changed:   bool,
	submitted: bool,
	cancelled: bool,
	focused:   bool,
}

text_init :: proc(t: ^Text, allocator: runtime.Allocator) {
	t.data.allocator = allocator
	t.history.allocator = allocator
	t.bytes.allocator = allocator
}

text_free :: proc(t: ^Text) {
	delete(t.data)
	delete(t.history)
	delete(t.bytes)
	t^ = {}
}

text_string :: proc(t: ^Text) -> string {
	return string(t.data[:])
}

text_set :: proc(t: ^Text, s: string) {
	resize(&t.data, len(s))
	copy(t.data[:], s)
	clear(&t.history)
	clear(&t.bytes)
	t.applied = 0
	t.caret = len(s)
	t.anchor = len(s)
	t.goal = -1
	t.scroll = {}
	t.version += 1
}

text_clear :: proc(t: ^Text) {
	text_set(t, "")
}

text_select_all :: proc(t: ^Text) {
	t.anchor = 0
	t.caret = len(t.data)
}

text_selection :: proc(t: ^Text) -> (lo, hi: int) {
	return min(t.caret, t.anchor), max(t.caret, t.anchor)
}

@(private)
splice :: proc(t: ^Text, at, removed: int, s: []u8) {
	old := len(t.data)
	grow_by := len(s) - removed
	if grow_by > 0 {
		resize(&t.data, old + grow_by)
	}
	copy(t.data[at + len(s):], t.data[at + removed:old])
	copy(t.data[at:], s)
	if grow_by < 0 {
		resize(&t.data, old + grow_by)
	}
}

text_replace :: proc(t: ^Text, from, to: int, s: string, typed := false) {
	lo := clamp(from, 0, len(t.data))
	hi := clamp(to, lo, len(t.data))
	if lo == hi && len(s) == 0 {
		return
	}
	if t.applied < len(t.history) {
		resize(&t.bytes, t.history[t.applied].bytes)
		resize(&t.history, t.applied)
	}
	joined := false
	if typed && lo == hi && len(t.history) > 0 {
		e := &t.history[len(t.history) - 1]
		ends_word := len(t.data) > 0 && lo > 0 && is_space_byte(t.data[lo - 1]) && !is_space_byte(s[0])
		if e.typed && e.at + e.inserted == lo && !ends_word {
			append(&t.bytes, s)
			e.inserted += len(s)
			joined = true
		}
	}
	if !joined {
		append(&t.history, Edit{lo, hi - lo, len(s), len(t.bytes), t.caret, t.anchor, typed})
		append(&t.bytes, ..t.data[lo:hi])
		append(&t.bytes, s)
	}
	t.applied = len(t.history)
	splice(t, lo, hi - lo, transmute([]u8)s)
	t.caret = lo + len(s)
	t.anchor = t.caret
	t.goal = -1
	t.version += 1
}

text_insert :: proc(t: ^Text, s: string, typed := false) {
	lo, hi := text_selection(t)
	text_replace(t, lo, hi, s, typed)
}

text_undo :: proc(t: ^Text) -> bool {
	if t.applied == 0 {
		return false
	}
	t.applied -= 1
	e := t.history[t.applied]
	splice(t, e.at, e.inserted, t.bytes[e.bytes:][:e.removed])
	t.caret = e.caret
	t.anchor = e.anchor
	t.goal = -1
	t.version += 1
	return true
}

text_redo :: proc(t: ^Text) -> bool {
	if t.applied >= len(t.history) {
		return false
	}
	e := t.history[t.applied]
	t.applied += 1
	splice(t, e.at, e.removed, t.bytes[e.bytes + e.removed:][:e.inserted])
	t.caret = e.at + e.inserted
	t.anchor = t.caret
	t.goal = -1
	t.version += 1
	return true
}

@(private)
is_space_byte :: #force_inline proc(b: u8) -> bool {
	return b == ' ' || b == '\n' || b == '\t'
}

next_stop :: proc(s: string, at: int) -> int {
	if at >= len(s) {
		return len(s)
	}
	r, n := next_rune(s, at)
	i := at + n
	flag := r >= 0x1F1E6 && r <= 0x1F1FF
	for i < len(s) {
		q, m := next_rune(s, i)
		if q == 0x200D {
			i += m
			if i < len(s) {
				_, k := next_rune(s, i)
				i += k
			}
			continue
		}
		if flag && q >= 0x1F1E6 && q <= 0x1F1FF {
			i += m
			flag = false
			continue
		}
		if !is_joiner(q) {
			break
		}
		i += m
	}
	return i
}

previous_stop :: proc(s: string, at: int) -> int {
	if at <= 0 {
		return 0
	}
	i := min(at, len(s))
	start := i
	for i > 0 {
		_, n := utf8.decode_last_rune_in_string(s[:i])
		i -= max(n, 1)
		r, _ := next_rune(s, i)
		if is_joiner(r) {
			continue
		}
		if i > 0 {
			q, _ := utf8.decode_last_rune_in_string(s[:i])
			if q == 0x200D {
				continue
			}
			if r >= 0x1F1E6 && r <= 0x1F1FF && q >= 0x1F1E6 && q <= 0x1F1FF {
				run := 0
				for k := i; k > 0; {
					p, m := utf8.decode_last_rune_in_string(s[:k])
					if p < 0x1F1E6 || p > 0x1F1FF {
						break
					}
					run += 1
					k -= m
				}
				if run % 2 == 1 {
					continue
				}
			}
		}
		break
	}
	return min(i, start)
}

@(private)
rune_class :: proc(r: rune) -> int {
	if unicode.is_space(r) {
		return 0
	}
	if r == '_' || unicode.is_letter(r) || unicode.is_digit(r) || is_joiner(r) {
		return 1
	}
	return 2
}

next_word :: proc(s: string, at: int) -> int {
	i := at
	if i >= len(s) {
		return len(s)
	}
	r, _ := next_rune(s, i)
	class := rune_class(r)
	for i < len(s) {
		q, n := next_rune(s, i)
		if rune_class(q) != class {
			break
		}
		i += n
	}
	for i < len(s) {
		q, n := next_rune(s, i)
		if rune_class(q) != 0 {
			break
		}
		i += n
	}
	return i
}

previous_word :: proc(s: string, at: int) -> int {
	i := min(at, len(s))
	for i > 0 {
		q, n := utf8.decode_last_rune_in_string(s[:i])
		if rune_class(q) != 0 {
			break
		}
		i -= n
	}
	if i == 0 {
		return 0
	}
	r, _ := utf8.decode_last_rune_in_string(s[:i])
	class := rune_class(r)
	for i > 0 {
		q, n := utf8.decode_last_rune_in_string(s[:i])
		if rune_class(q) != class {
			break
		}
		i -= n
	}
	return i
}

word_around :: proc(s: string, index: int) -> (lo, hi: int) {
	if len(s) == 0 {
		return 0, 0
	}
	at := min(index, len(s))
	if at == len(s) {
		at = previous_stop(s, at)
	}
	r, _ := next_rune(s, at)
	class := rune_class(r)
	lo = at
	hi = at
	for hi < len(s) {
		q, n := next_rune(s, hi)
		if rune_class(q) != class {
			break
		}
		hi += n
	}
	for lo > 0 {
		q, n := utf8.decode_last_rune_in_string(s[:lo])
		if rune_class(q) != class {
			break
		}
		lo -= n
	}
	return
}

@(private)
Edit_View :: struct {
	style: Text_Style,
	lines: []Line,
	multi: bool,
	page:  int,
}

@(private)
line_of :: proc(lines: []Line, at: int) -> int {
	#reverse for l, i in lines {
		if at >= int(l.begin) {
			return i
		}
	}
	return 0
}

@(private)
move_caret :: proc(t: ^Text, to: int, extend: bool) {
	t.caret = clamp(to, 0, len(t.data))
	if !extend {
		t.anchor = t.caret
	}
}

@(private)
edit_keys :: proc(c: ^Ctx, t: ^Text, v: ^Edit_View) -> (changed: bool) {
	mods := c.input.mods
	command := (.Ctrl in mods && .Alt not_in mods) || .Super in mods
	word := .Alt in mods || .Ctrl in mods
	extend := .Shift in mods
	s := text_string(t)
	take :: proc(c: ^Ctx, k: core.Key_Code) -> bool {
		if k in c.keys {
			c.keys -= {k}
			return true
		}
		return false
	}
	if command {
		if take(c, .A) {
			text_select_all(t)
		}
		if .C in c.keys || .X in c.keys {
			lo, hi := text_selection(t)
			if hi > lo {
				if c.callbacks.clipboard_set != nil {
					c.callbacks.clipboard_set(s[lo:hi])
				}
				if .X in c.keys {
					text_replace(t, lo, hi, "")
					changed = true
				}
			}
			c.keys -= {.C, .X}
		}
		if take(c, .V) && c.callbacks.clipboard_get != nil {
			if insert_clean(c, t, c.callbacks.clipboard_get(), v.multi, false) {
				changed = true
			}
		}
		if take(c, .Z) {
			if extend {
				changed = text_redo(t) || changed
			} else {
				changed = text_undo(t) || changed
			}
		}
		if take(c, .Y) {
			changed = text_redo(t) || changed
		}
		s = text_string(t)
	}
	if take(c, .Left) {
		lo, _ := text_selection(t)
		switch {
		case .Super in mods:
			move_caret(t, line_begin(t, v), extend)
		case word:
			move_caret(t, previous_word(s, t.caret), extend)
		case t.caret != t.anchor && !extend:
			move_caret(t, lo, false)
		case:
			move_caret(t, previous_stop(s, t.caret), extend)
		}
		t.goal = -1
	}
	if take(c, .Right) {
		_, hi := text_selection(t)
		switch {
		case .Super in mods:
			move_caret(t, line_end(t, v), extend)
		case word:
			move_caret(t, next_word(s, t.caret), extend)
		case t.caret != t.anchor && !extend:
			move_caret(t, hi, false)
		case:
			move_caret(t, next_stop(s, t.caret), extend)
		}
		t.goal = -1
	}
	if take(c, .Home) {
		move_caret(t, 0 if command else line_begin(t, v), extend)
		t.goal = -1
	}
	if take(c, .End) {
		move_caret(t, len(s) if command else line_end(t, v), extend)
		t.goal = -1
	}
	if v.multi {
		step := 0
		if take(c, .Up) {
			step = -1
		}
		if take(c, .Down) {
			step = 1
		}
		if take(c, .Page_Up) {
			step = -v.page
		}
		if take(c, .Page_Down) {
			step = v.page
		}
		if step != 0 && len(v.lines) > 0 && !changed {
			at := line_of(v.lines, t.caret)
			line := v.lines[at]
			if t.goal < 0 {
				t.goal = caret_x(c, s[line.begin:], v.style, t.caret - int(line.begin))
			}
			to := at + step
			if .Super in mods {
				to = -1 if step < 0 else len(v.lines)
			}
			goal := t.goal
			if to < 0 {
				move_caret(t, 0, extend)
			} else if to >= len(v.lines) {
				move_caret(t, len(s), extend)
			} else {
				l := v.lines[to]
				move_caret(t, int(l.begin) + index_at(c, s[l.begin:l.end], v.style, goal), extend)
			}
			t.goal = goal
		}
	}
	if .Backspace in c.keys {
		lo, hi := text_selection(t)
		if lo == hi {
			lo = previous_word(s, hi) if word else previous_stop(s, hi)
			if .Super in mods {
				lo = line_begin(t, v)
			}
		}
		if hi > lo {
			text_replace(t, lo, hi, "")
			changed = true
		}
		c.keys -= {.Backspace}
	}
	if .Delete in c.keys {
		lo, hi := text_selection(t)
		if lo == hi {
			hi = next_word(s, lo) if word else next_stop(s, lo)
		}
		if hi > lo {
			text_replace(t, lo, hi, "")
			changed = true
		}
		c.keys -= {.Delete}
	}
	if len(c.typed) > 0 && !command {
		if insert_clean(c, t, c.typed, v.multi, true) {
			changed = true
		}
		c.typed = ""
	}
	c.keys -= {.Space}
	return
}

@(private)
insert_clean :: proc(c: ^Ctx, t: ^Text, s: string, multi, typed: bool) -> bool {
	b := scratch_bytes(&c.scratch, len(s))
	n := 0
	for i := 0; i < len(s); {
		r, k := next_rune(s, i)
		switch {
		case r == '\n' && multi:
			b[n] = '\n'
			n += 1
		case r == '\n' || r == '\t':
			b[n] = ' '
			n += 1
		case r < 0x20 || r == 0x7F || (r == utf8.RUNE_ERROR && k <= 1) || (r >= 0xE000 && r <= 0xF8FF):
		case:
			copy(b[n:], s[i:i + k])
			n += k
		}
		i += k
	}
	if n == 0 {
		return false
	}
	text_insert(t, string(b[:n]), typed)
	return true
}

@(private)
line_begin :: proc(t: ^Text, v: ^Edit_View) -> int {
	if len(v.lines) == 0 {
		return 0
	}
	return int(v.lines[line_of(v.lines, t.caret)].begin)
}

@(private)
line_end :: proc(t: ^Text, v: ^Edit_View) -> int {
	if len(v.lines) == 0 {
		return len(t.data)
	}
	return int(v.lines[line_of(v.lines, t.caret)].end)
}

@(private)
edit_mouse :: proc(c: ^Ctx, t: ^Text, v: ^Edit_View, at: Vec2, g: Signal) {
	if !g.held && !g.pressed {
		return
	}
	s := text_string(t)
	index := 0
	if len(v.lines) > 0 {
		row := clamp(int(math.floor(at.y / line_height(v.style))), 0, len(v.lines) - 1)
		l := v.lines[row]
		index = int(l.begin) + index_at(c, s[l.begin:l.end], v.style, at.x)
	} else {
		index = index_at(c, s, v.style, at.x)
	}
	t.goal = -1
	if g.pressed {
		if c.click_count == 2 {
			t.anchor, t.caret = word_around(s, index)
		} else if c.click_count >= 3 {
			if len(v.lines) > 0 {
				l := v.lines[line_of(v.lines, index)]
				t.anchor, t.caret = int(l.begin), int(l.end)
			} else {
				text_select_all(t)
			}
		} else {
			move_caret(t, index, .Shift in c.input.mods)
		}
		return
	}
	if c.moved && !g.released {
		move_caret(t, index, true)
	}
}

SELECTION_ALPHA :: f32(0.28)

@(private)
paint_edit_line :: proc(c: ^Ctx, t: ^Text, s: ^State, data: string, r: Vec4, style: Text_Style, focused: bool, align: f32, line: Line, row: int, caret_row: int) {
	f := c.fonts[style.font]
	if f == nil {
		return
	}
	if int(line.end) > len(data) {
		return
	}
	text := data[line.begin:line.end]
	x := r.x
	if align != 0 {
		x += max(0, r.z - measure(c, text, style)) * align
	}
	lo, hi := text_selection(t)
	if focused && hi > lo && hi >= int(line.begin) && lo <= int(line.end) {
		a := caret_x(c, text, style, max(0, lo - int(line.begin)))
		b := caret_x(c, text, style, min(len(text), hi - int(line.begin)))
		if hi > int(line.end) {
			b += 4
		}
		if b > a {
			draw_rect(c, {x + a, r.y + 1, b - a, r.w - 2}, with_alpha(c.theme.accent, SELECTION_ALPHA), 1)
		}
	}
	base := settle_y(c, baseline_in(f, style, r.y, r.w))
	paint_line(c, text, {x, base}, style, style.color)
	if focused && row == caret_row {
		cx := x + caret_x(c, text, style, t.caret - int(line.begin))
		cx = aux_spring(c, s, 2, cx - s.vis.x, OMEGA_DIRECT) + s.vis.x
		h := min(r.w, style.size * 1.25)
		draw_rect(c, {cx - 0.5, r.y + (r.w - h) * 0.5, 1.5, h}, c.theme.accent)
	}
}
