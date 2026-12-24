package gfx

// The whole world as seen by a grove program: a Frame full of input to read and
// draw commands to append. Programs never touch a window or a GPU, so the same
// module runs inside the editor, headless under an agent, or in a test.

import "core:fmt"
import "core:math"

Vec2  :: [2]f32
Color :: [4]u8

WHITE :: Color{255, 255, 255, 255}
BLACK :: Color{0, 0, 0, 255}

Key :: enum u8 { Left, Right, Up, Down, Space, Enter, W, A, S, D, R, P }
Keys :: bit_set[Key; u32]

Cmd_Kind :: enum u8 { Clear, Rect, Rect_Lines, Circle, Ring, Line, Triangle, Text }
Cmd :: struct {
	kind:  Cmd_Kind,
	color: Color,
	p:     [6]f32,
	size:  f32,
	text:  [2]u32, // offset and length in Frame.text
}

MAX_CMDS :: 16384
MAX_TEXT :: 65536

Frame :: struct {
	// input
	size:    Vec2,
	mouse:   Vec2,
	time:    f64,
	dt:      f32,
	keys:    Keys, // held
	pressed: Keys, // went down this frame
	button:  bool,
	clicked: bool,
	// output
	count:   u32,
	letters: u32,
	cmds:    [MAX_CMDS]Cmd,
	text:    [MAX_TEXT]u8,
}

frame: ^Frame

size    :: proc() -> Vec2 { return frame.size }
dt      :: proc() -> f32 { return frame.dt }
time    :: proc() -> f32 { return f32(frame.time) }
mouse   :: proc() -> Vec2 { return frame.mouse }
button  :: proc() -> bool { return frame.button }
clicked :: proc() -> bool { return frame.clicked }
down    :: proc(k: Key) -> bool { return k in frame.keys }
pressed :: proc(k: Key) -> bool { return k in frame.pressed }

@(private)
push :: proc(c: Cmd) {
	if frame.count >= MAX_CMDS { return }
	frame.cmds[frame.count] = c
	frame.count += 1
}

clear  :: proc(color: Color) { push({kind = .Clear, color = color}) }
rect   :: proc(pos, size: Vec2, color: Color, round: f32 = 0) { push({kind = .Rect, color = color, p = {pos.x, pos.y, size.x, size.y, 0, 0}, size = round}) }
frame_rect :: proc(pos, size: Vec2, color: Color, thick: f32 = 1) { push({kind = .Rect_Lines, color = color, p = {pos.x, pos.y, size.x, size.y, 0, 0}, size = thick}) }
circle :: proc(center: Vec2, radius: f32, color: Color) { push({kind = .Circle, color = color, p = {center.x, center.y, 0, 0, 0, 0}, size = radius}) }
ring   :: proc(center: Vec2, radius: f32, color: Color, thick: f32 = 2) { push({kind = .Ring, color = color, p = {center.x, center.y, thick, 0, 0, 0}, size = radius}) }
line   :: proc(a, b: Vec2, color: Color, thick: f32 = 2) { push({kind = .Line, color = color, p = {a.x, a.y, b.x, b.y, 0, 0}, size = thick}) }
triangle :: proc(a, b, c: Vec2, color: Color) { push({kind = .Triangle, color = color, p = {a.x, a.y, b.x, b.y, c.x, c.y}}) }

text :: proc(pos: Vec2, height: f32, color: Color, format: string, args: ..any) {
	s := fmt.bprintf(frame.text[frame.letters:], format, ..args)
	push({kind = .Text, color = color, p = {pos.x, pos.y, 0, 0, 0, 0}, size = height, text = {frame.letters, u32(len(s))}})
	frame.letters += u32(len(s))
}

rgb  :: proc(r, g, b: u8, a: u8 = 255) -> Color { return {r, g, b, a} }
fade :: proc(c: Color, alpha: f32) -> Color { return {c.r, c.g, c.b, u8(clamp(alpha, 0, 1) * 255)} }
mix  :: proc(a, b: Color, t: f32) -> Color {
	out: Color
	for i in 0 ..< 4 { out[i] = u8(f32(a[i]) + (f32(b[i]) - f32(a[i])) * clamp(t, 0, 1)) }
	return out
}
hsv :: proc(h, s, v: f32) -> Color {
	k := [3]f32{5, 3, 1}
	out := Color{0, 0, 0, 255}
	for i in 0 ..< 3 {
		x := math.mod(k[i] + h * 6, 6)
		out[i] = u8((v - v * s * max(0, min(x, 4 - x, 1))) * 255)
	}
	return out
}

// ---------------------------------------------------------------------------
// The contract between a compiled module and its host.

VERSION :: 1

Layout :: struct {
	owner:  u32, // node id of the struct declaration
	field:  u32, // node id of the field
	offset: u32,
	size:   u32,
	count:  u32, // array length when the element is a struct
	elem:   u32, // struct declaration of the element, 0 for plain data
	sig:    u64, // fingerprint of the field's type
}
Tweak :: struct {
	id:    u32,
	value: any,
}
Module :: struct {
	version:     int,
	state_size:  int,
	state_align: int,
	state_id:    u32,
	state_plain: bool, // contains no pointers
	init:        proc(state: rawptr),
	step:        proc(state: rawptr),
	dump:        proc(state: rawptr, buf: []u8) -> int,
	bind:        proc(f: ^Frame),
	poke:        proc(id: u32, value: f64),
	layout:      []Layout,
	tweaks:      []Tweak,
}

// Changes a live @tweak without a rebuild.
set_tweak :: proc(tweaks: []Tweak, id: u32, value: f64) {
	for t in tweaks {
		if t.id != id { continue }
		switch &x in t.value {
		case f32:  x = f32(value)
		case f64:  x = value
		case int:  x = int(value)
		case i32:  x = i32(value)
		case u8:   x = u8(clamp(value, 0, 255))
		case u32:  x = u32(max(value, 0))
		case bool: x = value != 0
		}
	}
}
