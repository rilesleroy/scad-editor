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

// The look follows Dion's tools: a black page, square one-pixel cells packed
// edge to edge, blue for values and choices, yellow for whatever has your
// attention, a green caret, and an ochre line under every node.
BLACK  :: Col{0, 0, 0, 255}
RAISED :: Col{34, 34, 34, 255}
LINE   :: Col{82, 82, 82, 255}
EDGE   :: Col{168, 168, 168, 255}
TEXT   :: Col{240, 240, 240, 255}
DIM    :: Col{172, 172, 172, 255}
FAINT  :: Col{128, 128, 128, 255}
BLUE   :: Col{38, 80, 124, 255}
YELLOW :: Col{255, 224, 64, 255}
GREEN  :: Col{64, 240, 72, 255}
OCHRE  :: Col{186, 140, 46, 255}
LIME   :: Col{170, 214, 92, 255}
RED    :: Col{240, 84, 70, 255}
AGENT  :: Col{236, 92, 146, 255}

CLASS_COLORS := [Class]Col{
	.Punct = {140, 140, 140, 255}, .Keyword = {214, 160, 223, 255}, .Name = TEXT, .Use = {205, 214, 222, 255},
	.Type = {92, 204, 176, 255}, .Proc = {236, 226, 160, 255}, .Number = {184, 212, 168, 255}, .String = {224, 158, 128, 255},
	.Comment = {118, 158, 98, 255}, .Note = AGENT, .Hole = YELLOW, .Unknown = RED,
	.Field = {156, 204, 240, 255}, .Package = {150, 170, 190, 255}, .Ghost = FAINT,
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
	glow:     Rect, // the yellow outline; it glides to whatever is hot
	glow_to:  Rect,
	glow_a:   f32,
	glow_on:  bool,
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
	ui.glow_on = false
	clear(&ui.clip)
}
ui_end :: proc() {
	if rl.IsMouseButtonReleased(.LEFT) { ui.active = 0 }
	rl.SetMouseCursor(ui.cursor)
	k := ease(26)
	if ui.glow_on {
		if ui.glow_a < 0.05 { ui.glow = ui.glow_to }
		ui.glow = rect_toward(ui.glow, ui.glow_to, k)
	}
	ui.glow_a += ((1 if ui.glow_on else 0) - ui.glow_a) * k
	if ui.glow_a > 0.02 { outline(ui.glow, fade(YELLOW, ui.glow_a)) }
	for id, g in ui.goal { ui.scroll[id] += (g - ui.scroll[id]) * min(1, rl.GetFrameTime() * 22) }
}

// Fraction of the way to go this frame. Everything that moves uses it.
ease :: proc(rate: f32) -> f32 { return 1 - math.exp(-rate * min(rl.GetFrameTime(), 0.05)) }
rect_toward :: proc(a, b: Rect, k: f32) -> Rect { return {a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k, a.width + (b.width - a.width) * k, a.height + (b.height - a.height) * k} }
// Draw attention to a rectangle, as far as it is visible.
glow :: proc(r: Rect) {
	r := Rect{r.x, r.y, r.width + 1, r.height + 1}
	if len(ui.clip) > 0 { r = rl.GetCollisionRec(r, ui.clip[len(ui.clip) - 1]) }
	if r.width > 0 && r.height > 0 { ui.glow_to, ui.glow_on = r, true }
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

box :: proc(r: Rect, color: Col) { rl.DrawRectangleRec(r, color) }
outline :: proc(r: Rect, color: Col) { // edges are rounded, not sizes, so neighbours meet
	x, y := math.round(r.x), math.round(r.y)
	rl.DrawRectangleLinesEx({x, y, math.round(r.x + r.width) - x, math.round(r.y + r.height) - y}, 1, color)
}
fade :: proc(c: Col, a: f32) -> Col { return {c.r, c.g, c.b, u8(f32(c.a) * clamp(a, 0, 1))} }

// The heart of it: is the pointer on this rectangle, and was it clicked?
press :: proc(id: u32, r: Rect) -> (hover, clicked: bool) {
	hover = hovering(r) && (ui.active == 0 || ui.active == id)
	if hover { ui.next_hot = id; glow(r) }
	if hover && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	return hover, hover && ui.active == id && rl.IsMouseButtonReleased(.LEFT)
}

// Cells overlap by one pixel, so packed ones share a border.
cell :: proc(r: Rect, edge := LINE) {
	x, y := math.round(r.x), math.round(r.y)
	outline({x, y, math.round(r.x + r.width) - x + 1, math.round(r.y + r.height) - y + 1}, edge)
}

button :: proc(label: string, r: Rect, on := false, enabled := true, salt := 0) -> bool {
	clicked := false
	if on { box(r, BLUE) }
	cell(r)
	if enabled { _, clicked = press(uid(label, salt + int(r.x)), r) }
	draw_text(label, {r.x + (r.width - text_width(label, SMALL)) / 2, r.y + (r.height - SMALL) / 2}, TEXT if enabled else FAINT, SMALL)
	return clicked
}

// A value is a cell filled up to where it lies between its limits.
slider :: proc(id: u32, r: Rect, value: ^f64, lo, hi: f64) -> (dragging, released: bool) {
	hover := hovering(r) && (ui.active == 0 || ui.active == id)
	if hover && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	dragging = ui.active == id
	if hover || dragging { ui.cursor = .RESIZE_EW; glow(r) }
	if dragging { value^ = lo + (hi - lo) * f64(clamp((ui.mouse.x - r.x) / r.width, 0, 1)) }
	released = dragging && rl.IsMouseButtonReleased(.LEFT)
	box({r.x, r.y, r.width * f32(clamp((value^ - lo) / (hi - lo if hi != lo else 1), 0, 1)), r.height}, BLUE)
	cell(r)
	return
}

splitter :: proc(name: string, r: Rect, value: ^f32, vertical: bool, sign: f32, lo, hi: f32) {
	id := uid(name)
	grab := Rect{r.x - 3, r.y, r.width + 6, r.height} if vertical else Rect{r.x, r.y - 3, r.width, r.height + 6}
	if hovering(grab) && ui.active == 0 && rl.IsMouseButtonPressed(.LEFT) { ui.active = id }
	if (hovering(grab) && ui.active == 0) || ui.active == id { ui.cursor = .RESIZE_EW if vertical else .RESIZE_NS }
	if ui.active == id { d := rl.GetMouseDelta(); value^ += (d.x if vertical else d.y) * sign }
	value^ = clamp(value^, lo, hi)
	box(r, YELLOW if ui.active == id else LINE)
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
		box(bar, EDGE if ui.active == bid || hovering(wide) else LINE)
	}
	return s
}
scroll_to :: proc(id: u32, y, view: f32) {
	g := ui.goal[id]
	if y < g + 40 { ui.goal[id] = max(0, y - view * 0.3) } else if y > g + view - 60 { ui.goal[id] = max(0, y - view * 0.6) }
}

// One line of editable text.
Field :: struct { text: [dynamic]u8, at: int, picked: int, caret: f32 } // the `picked` bytes before the caret are selected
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
	if f.picked > 0 { pw := text_width(s[f.at - f.picked:f.at]); box({r.x + 6 - shift + caret - pw, y - 3, pw + 4, CODE + 6}, BLUE) }
	if s == "" { draw_text(placeholder, {r.x + 8, y}, FAINT) } else { draw_text(s, {r.x + 8 - shift, y}, TEXT) }
	f.caret += (caret - f.caret) * ease(40)
	if active { box({r.x + 8 - shift + f.caret, y - 2, 2, CODE + 4}, GREEN) }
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
