package grove

// A very small immediate-mode UI. Widgets are procedure calls that draw and
// answer in the same frame; the only retained state is which widget is hot,
// active or focused, and one scroll offset per scrolling panel.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import rl "vendor:raylib"

Vec  :: rl.Vector2
Rect :: rl.Rectangle
Col  :: rl.Color

BG      :: Col{19, 22, 25, 255}
PANEL   :: Col{25, 29, 33, 255}
RAISED  :: Col{36, 42, 47, 255}
LINE    :: Col{45, 52, 58, 255}
TEXT    :: Col{218, 223, 226, 255}
DIM     :: Col{152, 163, 171, 255}
FAINT   :: Col{113, 124, 132, 255}
HONEY   :: Col{236, 178, 74, 255}
LEAF    :: Col{136, 196, 124, 255}
BERRY   :: Col{232, 112, 118, 255}
SKY     :: Col{122, 176, 240, 255}

CLASS_COLORS := [Class]Col{
	.Punct = {142, 153, 161, 255}, .Keyword = {222, 146, 170, 255}, .Name = TEXT, .Use = {200, 208, 213, 255},
	.Type = {112, 199, 184, 255}, .Proc = SKY, .Number = {229, 188, 122, 255}, .String = {168, 203, 130, 255},
	.Comment = {108, 121, 130, 255}, .Note = {184, 160, 242, 255}, .Hole = {24, 22, 16, 255}, .Unknown = BERRY,
	.Field = {214, 206, 190, 255}, .Package = {140, 170, 196, 255}, .Ghost = {104, 117, 126, 255},
}

CODE  :: f32(15)
SMALL :: f32(12.5)
ROW   :: f32(22)

UI :: struct {
	fonts:    [3]rl.Font, // small, code, large
	mouse:    Vec,
	hot, active, focus: u32,
	next_hot: u32,
	clip:     [dynamic]Rect,
	scroll:   map[u32]f32,
	goal:     map[u32]f32,
	modal:    Rect, // widgets under it do not react
	in_modal: bool,
	cursor:   rl.MouseCursor,
	time:     f64,
}
ui: UI

ui_init :: proc() {
	scale := max(rl.GetWindowScaleDPI().x, 1)
	points := make([dynamic]rune, context.temp_allocator)
	for r in rune(32) ..= 126 { append(&points, r) }
	for r in "…·→←↑↓▸▾×✓●○◆⌘⌥⇧⏎⌫⇥│—–’“”°±²ø" { append(&points, r) }
	data := FONT_DATA
	for size, i in ([3]f32{SMALL, CODE, 40}) {
		ui.fonts[i] = rl.LoadFontFromMemory(".ttf", raw_data(data), i32(len(data)), i32(math.round(size * scale)), raw_data(points), i32(len(points)))
		rl.SetTextureFilter(ui.fonts[i].texture, .BILINEAR)
	}
}

ui_begin :: proc() {
	ui.mouse = rl.GetMousePosition()
	ui.time = rl.GetTime()
	ui.hot = ui.next_hot
	ui.next_hot = 0
	ui.cursor = .DEFAULT
	clear(&ui.clip)
}
ui_end :: proc() {
	if rl.IsMouseButtonReleased(.LEFT) { ui.active = 0 }
	rl.SetMouseCursor(ui.cursor)
	for id, g in ui.goal { ui.scroll[id] += (g - ui.scroll[id]) * min(1, rl.GetFrameTime() * 22) }
}

uid :: proc(name: string, salt: int = 0) -> u32 { return hash.fnv32a(transmute([]u8)name) ~ (u32(salt) * 2654435761) | 1 }

inside :: proc(r: Rect, p: Vec) -> bool { return p.x >= r.x && p.x < r.x + r.width && p.y >= r.y && p.y < r.y + r.height }
hovering :: proc(r: Rect) -> bool {
	if len(ui.clip) > 0 && !inside(ui.clip[len(ui.clip) - 1], ui.mouse) { return false }
	if !ui.in_modal && ui.modal.width > 0 && inside(ui.modal, ui.mouse) { return false }
	return inside(r, ui.mouse)
}

push_clip :: proc(r: Rect) {
	c := r
	if len(ui.clip) > 0 { c = rl.GetCollisionRec(r, ui.clip[len(ui.clip) - 1]) }
	append(&ui.clip, c)
	rl.BeginScissorMode(i32(c.x), i32(c.y), i32(max(c.width, 0)), i32(max(c.height, 0)))
}
pop_clip :: proc() {
	pop(&ui.clip)
	rl.EndScissorMode()
	if n := len(ui.clip); n > 0 { c := ui.clip[n - 1]; rl.BeginScissorMode(i32(c.x), i32(c.y), i32(c.width), i32(c.height)) }
}

@(private = "file")
font_for :: proc(size: f32) -> rl.Font { return ui.fonts[0] if size <= SMALL else ui.fonts[1] if size <= CODE + 2 else ui.fonts[2] }

char_width :: proc(size: f32) -> f32 {
	f := font_for(size)
	return f32(f.glyphs[0].advanceX) * size / f32(f.baseSize)
}
draw_text :: proc(s: string, at: Vec, color: Col, size := CODE) -> f32 {
	if s == "" { return 0 }
	font := font_for(size)
	rl.DrawTextEx(font, strings.clone_to_cstring(s, context.temp_allocator), {math.round(at.x), math.round(at.y)}, size, 0, color)
	return f32(utf8.rune_count_in_string(s)) * char_width(size)
}
text_width :: proc(s: string, size := CODE) -> f32 { return f32(utf8.rune_count_in_string(s)) * char_width(size) }
fit :: proc(s: string, width: f32, size := CODE) -> string {
	n := int(width / char_width(size))
	if utf8.rune_count_in_string(s) <= n { return s }
	if n < 2 { return "" }
	i := 0
	for _, at in s { if i == n - 1 { return strings.concatenate({s[:at], "…"}, context.temp_allocator) }; i += 1 }
	return s
}

box :: proc(r: Rect, color: Col, round: f32 = 0) {
	if round <= 0 { rl.DrawRectangleRec(r, color) } else { rl.DrawRectangleRounded(r, min(1, 2 * round / max(min(r.width, r.height), 1)), 6, color) }
}
outline :: proc(r: Rect, color: Col, round: f32 = 0, thick: f32 = 1) {
	if round <= 0 { rl.DrawRectangleLinesEx(r, thick, color) } else { rl.DrawRectangleRoundedLinesEx({r.x + thick, r.y + thick, r.width - 2 * thick, r.height - 2 * thick}, min(1, 2 * round / max(min(r.width, r.height), 1)), 6, thick, color) }
}
fade :: proc(c: Col, a: f32) -> Col { return {c.r, c.g, c.b, u8(f32(c.a) * clamp(a, 0, 1))} }

// The heart of it: is the pointer on this rectangle, and was it clicked?
press :: proc(id: u32, r: Rect) -> (hover, clicked: bool) {
	hover = hovering(r) && (ui.active == 0 || ui.active == id)
	if hover { ui.next_hot = id }
	if hover && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	return hover, hover && ui.active == id && rl.IsMouseButtonReleased(.LEFT)
}

button :: proc(label: string, r: Rect, on := false, enabled := true, salt := 0) -> bool {
	hover, clicked := press(uid(label, salt + int(r.x)), r)
	if !enabled { hover, clicked = false, false }
	if on { box(r, RAISED, 5) } else if hover { box(r, fade(RAISED, 0.7), 5) }
	c := FAINT if !enabled else TEXT if on || hover else DIM
	draw_text(label, {r.x + (r.width - text_width(label, SMALL)) / 2, r.y + (r.height - SMALL) / 2}, c, SMALL)
	return clicked
}

slider :: proc(id: u32, r: Rect, value: ^f64, lo, hi: f64) -> (dragging, released: bool) {
	hover := hovering(r) && (ui.active == 0 || ui.active == id)
	if hover && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	if hover || ui.active == id { ui.cursor = .RESIZE_EW }
	dragging = ui.active == id
	if dragging { value^ = lo + (hi - lo) * f64(clamp((ui.mouse.x - r.x) / r.width, 0, 1)) }
	released = dragging && rl.IsMouseButtonReleased(.LEFT)
	t := f32(clamp((value^ - lo) / (hi - lo if hi != lo else 1), 0, 1))
	track := Rect{r.x, r.y + r.height / 2 - 2, r.width, 4}
	box(track, RAISED, 2)
	box({track.x, track.y, track.width * t, 4}, HONEY, 2)
	rl.DrawCircleV({r.x + r.width * t, r.y + r.height / 2}, 6 if dragging || hover else 5, HONEY)
	return
}

splitter :: proc(name: string, r: Rect, value: ^f32, vertical: bool, sign: f32, lo, hi: f32) {
	id := uid(name)
	grab := Rect{r.x - 3, r.y, r.width + 6, r.height} if vertical else Rect{r.x, r.y - 3, r.width, r.height + 6}
	if hovering(grab) && ui.active == 0 && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	if (hovering(grab) && ui.active == 0) || ui.active == id { ui.cursor = .RESIZE_EW if vertical else .RESIZE_NS }
	if ui.active == id { d := rl.GetMouseDelta(); value^ += (d.x if vertical else d.y) * sign }
	value^ = clamp(value^, lo, hi)
	box(r, HONEY if ui.active == id else LINE)
}

// Scrolling region. Returns the y offset to subtract; call with content height.
scroll_region :: proc(id: u32, r: Rect, content: f32) -> f32 {
	limit := max(0, content - r.height)
	g := ui.goal[id]
	if hovering(r) { g -= rl.GetMouseWheelMove() * 56 }
	g = clamp(g, 0, limit)
	ui.goal[id] = g
	s := clamp(ui.scroll[id], 0, limit)
	ui.scroll[id] = s
	if limit > 0 {
		h := max(24, r.height * r.height / content)
		bar := Rect{r.x + r.width - 6, r.y + (r.height - h) * s / limit, 4, h}
		bid := id ~ 0x5bd1
		wide := Rect{bar.x - 4, r.y, 10, r.height}
		if hovering(wide) && rl.IsMouseButtonPressed(.LEFT) { ui.active = bid }
		if ui.active == bid { ui.goal[id] = clamp((ui.mouse.y - r.y - h / 2) / (r.height - h) * limit, 0, limit); ui.scroll[id] = ui.goal[id] }
		box(bar, fade(DIM, 0.5 if ui.active == bid || hovering(wide) else 0.25), 2)
	}
	return s
}
scroll_to :: proc(id: u32, y, view: f32) {
	g := ui.goal[id]
	if y < g + 40 { ui.goal[id] = max(0, y - view * 0.3) } else if y > g + view - 60 { ui.goal[id] = max(0, y - view * 0.6) }
}

// One line of editable text.
Field :: struct { text: [dynamic]u8, at: int, picked: int } // the `picked` bytes before the caret are selected
field_set :: proc(f: ^Field, s: string) { clear(&f.text); append(&f.text, s); f.at = len(f.text); f.picked = 0 }
field_str :: proc(f: ^Field) -> string { return string(f.text[:]) }

field_input :: proc(f: ^Field) -> (changed: bool) {
	key :: proc(k: rl.KeyboardKey) -> bool { return rl.IsKeyPressed(k) || rl.IsKeyPressedRepeat(k) }
	word :: proc(c: u8) -> bool { return c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 0x80 }
	back :: proc(f: ^Field, by_word: bool) -> int {
		i := f.at
		if i == 0 { return 0 }
		i -= 1
		for i > 0 && f.text[i] & 0xC0 == 0x80 { i -= 1 }
		if by_word { for i > 0 && word(f.text[i - 1]) { i -= 1 } }
		return i
	}
	wipe :: proc(f: ^Field) { if f.picked > 0 { remove_range(&f.text, f.at - f.picked, f.at); f.at -= f.picked; f.picked = 0 } }
	jump := rl.IsKeyDown(.LEFT_ALT) || rl.IsKeyDown(.RIGHT_ALT)
	if command_down() {
		if key(.V) { wipe(f); s := string(rl.GetClipboardText()); clean, _ := strings.replace_all(s, "\r", "", context.temp_allocator); inject_at(&f.text, f.at, ..transmute([]u8)clean); f.at += len(clean); changed = true }
		if key(.BACKSPACE) { f.picked = 0; remove_range(&f.text, 0, f.at); f.at = 0; changed = true }
		if key(.C) { rl.SetClipboardText(strings.clone_to_cstring(field_str(f), context.temp_allocator)) }
		if key(.A) { f.at = len(f.text); f.picked = f.at }
		if key(.LEFT) { f.at = 0; f.picked = 0 }
		if key(.RIGHT) { f.at = len(f.text); f.picked = 0 }
		for rl.GetCharPressed() != 0 {}
		return
	}
	for {
		r := rl.GetCharPressed()
		if r == 0 { break }
		wipe(f)
		buf, n := utf8.encode_rune(r)
		inject_at(&f.text, f.at, ..buf[:n])
		f.at += n
		changed = true
	}
	if key(.BACKSPACE) && f.picked > 0 { wipe(f); changed = true } else if key(.BACKSPACE) && f.at > 0 { i := back(f, jump); remove_range(&f.text, i, f.at); f.at = i; changed = true }
	if key(.LEFT) || key(.RIGHT) || key(.HOME) || key(.END) { f.picked = 0 }
	if key(.LEFT) { f.at = back(f, jump) }
	if key(.RIGHT) && f.at < len(f.text) { f.at += 1; for f.at < len(f.text) && f.text[f.at] & 0xC0 == 0x80 { f.at += 1 } }
	if key(.HOME) { f.at = 0 }
	if key(.END) { f.at = len(f.text) }
	return
}
// Select the next ??? after the caret, wrapping around.
field_next_blank :: proc(f: ^Field) -> bool {
	s := field_str(f)
	i := strings.index(s[f.at:], "???")
	if i >= 0 { i += f.at } else { i = strings.index(s, "???") }
	if i < 0 { return false }
	f.at, f.picked = i + 3, 3
	return true
}
field_draw :: proc(f: ^Field, r: Rect, placeholder: string, active: bool) {
	s := field_str(f)
	cw := char_width(CODE)
	caret := f32(utf8.rune_count_in_string(s[:f.at])) * cw
	shift := max(0, caret - r.width + 24)
	push_clip(r)
	y := r.y + (r.height - CODE) / 2
	if f.picked > 0 { pw := text_width(s[f.at - f.picked:f.at]); box({r.x + 6 - shift + caret - pw, y - 3, pw + 4, CODE + 6}, fade(HONEY, 0.28), 3) }
	if s == "" { draw_text(placeholder, {r.x + 8, y}, FAINT) } else { draw_text(s, {r.x + 8 - shift, y}, TEXT) }
	if active && math.mod(ui.time, 1.1) < 0.65 { box({r.x + 8 - shift + caret, y - 2, 2, CODE + 4}, HONEY) }
	pop_clip()
}

command_down :: proc() -> bool {
	return rl.IsKeyDown(.LEFT_SUPER) || rl.IsKeyDown(.RIGHT_SUPER) || (ODIN_OS != .Darwin && (rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)))
}
CMD :: "⌘" when ODIN_OS == .Darwin else "Ctrl+"
ALT :: "⌥" when ODIN_OS == .Darwin else "Alt+"

ago :: proc(t: i64) -> string {
	d := max(0, now_unix() - t)
	switch {
	case d < 5: return "now"
	case d < 60: return fmt.tprintf("%ds", d)
	case d < 3600: return fmt.tprintf("%dm", d / 60)
	case d < 86400: return fmt.tprintf("%dh", d / 3600)
	}
	return fmt.tprintf("%dd", d / 86400)
}
