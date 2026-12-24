package platform

import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:strings"
import "z:core"

Dropped_File :: struct {
	name: string,
	data: []u8,
}

NO_POINTER :: core.Vec2{-1e6, -1e6}
when ODIN_OS == .Darwin {
	WHEEL_NOTCH_POINTS :: 10
} else {
	WHEEL_NOTCH_POINTS :: 100
}
WHEEL_LINE_POINTS :: 100.0 / 3

Input_State :: struct {
	input:         core.Input,
	text:          [dynamic]u8,
	touches:       [dynamic]core.Touch,
	drops:         [dynamic]Dropped_File,
	current:       Dropped_File,
	spread:        f32,
	leading:       u64,
	has_leading:   bool,
	pointer_gone:  bool,
}

input_init :: proc(s: ^Input_State) {
	s.input.mouse = NO_POINTER
}

input_pending :: proc(s: ^Input_State) -> bool {
	i := &s.input
	return(
		len(s.text) > 0 ||
		len(s.drops) > 0 ||
		i.pressed != {} ||
		i.released != {} ||
		i.keys_pressed != {} ||
		i.wheel != {} ||
		i.pinch != 0 ||
		s.pointer_gone ||
		i.quit \
	)
}

input_mouse_move :: proc(s: ^Input_State, pos: core.Vec2) {
	s.input.is_touch = false
	pointer_to(s, pos)
}

input_mouse_leave :: proc(s: ^Input_State) {
	if s.input.down == {} && !s.input.is_touch {
		s.pointer_gone = true
	}
}

pointer_to :: proc(s: ^Input_State, pos: core.Vec2) {
	if s.input.mouse != NO_POINTER && !s.pointer_gone {
		s.input.delta += pos - s.input.mouse
	}
	s.input.mouse = pos
	s.pointer_gone = false
}

Wheel_Unit :: enum u8 {
	Point,
	Line,
	Page,
	Notch,
}

input_wheel :: proc(s: ^Input_State, delta: core.Vec2, unit: Wheel_Unit) {
	switch unit {
	case .Point:
		s.input.wheel += delta
	case .Line:
		s.input.wheel += delta * WHEEL_LINE_POINTS
	case .Page:
		s.input.wheel += delta * s.input.size
	case .Notch:
		s.input.wheel += {delta.x, -delta.y} * WHEEL_NOTCH_POINTS
	}
}

input_browser_wheel :: proc(s: ^Input_State, delta: core.Vec2, mode: int, zooming: bool) {
	unit := Wheel_Unit.Point
	switch mode {
	case 1:
		unit = .Line
	case 2:
		unit = .Page
	}
	if !zooming {
		input_wheel(s, delta, unit)
		return
	}
	before := s.input.wheel
	input_wheel(s, delta, unit)
	points := s.input.wheel.y - before.y
	s.input.wheel = before
	input_pinch(s, math.exp(-clamp(points, -50, 50) * 0.01))
}

input_pinch :: proc(s: ^Input_State, factor: f32) {
	if factor > 0 {
		s.input.pinch = (1 + s.input.pinch) * factor - 1
	}
}

input_button :: proc(s: ^Input_State, button: core.Button, down: bool) {
	if down {
		s.input.down += {button}
		s.input.pressed += {button}
	} else if button in s.input.down {
		s.input.down -= {button}
		s.input.released += {button}
	}
}

input_key :: proc(s: ^Input_State, key: core.Key_Code, down: bool) {
	if key == .None {
		return
	}
	if down {
		s.input.keys_down += {key}
		s.input.keys_pressed += {key}
	} else {
		s.input.keys_down -= {key}
	}
}

input_text :: proc(s: ^Input_State, text: string) {
	append(&s.text, text)
}

input_release_all :: proc(s: ^Input_State) {
	s.input.released += s.input.down
	s.input.down = {}
	s.input.keys_down = {}
	s.input.mods = {}
	clear(&s.touches)
	s.spread = 0
	s.has_leading = false
	s.pointer_gone = true
}

Touch_Phase :: enum u8 {
	Down,
	Move,
	Up,
	Cancel,
}

input_touch :: proc(s: ^Input_State, id: u64, pos: core.Vec2, phase: Touch_Phase) {
	index := -1
	for t, i in s.touches {
		if t.id == id {
			index = i
		}
	}
	leading := s.has_leading && s.leading == id
	s.input.is_touch = true
	switch phase {
	case .Down:
		if index >= 0 {
			return
		}
		append(&s.touches, core.Touch{id, pos})
		if len(s.touches) == 1 {
			s.leading = id
			s.has_leading = true
			s.pointer_gone = true
			pointer_to(s, pos)
			input_button(s, .Left, true)
		} else {
			input_button(s, .Left, false)
		}
	case .Move:
		if index < 0 {
			return
		}
		s.touches[index].pos = pos
		if leading {
			pointer_to(s, pos)
		}
		spread := touch_spread(s.touches[:])
		if s.spread > 0 && spread > 0 {
			input_pinch(s, spread / s.spread)
		}
	case .Up, .Cancel:
		if index < 0 {
			return
		}
		ordered_remove(&s.touches, index)
		if leading {
			if phase == .Up {
				pointer_to(s, pos)
			} else {
				s.input.mouse = NO_POINTER
			}
			input_button(s, .Left, false)
			s.has_leading = false
			s.pointer_gone = true
		}
	}
	s.spread = touch_spread(s.touches[:])
}

touch_spread :: proc(touches: []core.Touch) -> f32 {
	if len(touches) != 2 {
		return 0
	}
	d := touches[0].pos - touches[1].pos
	return max(linalg.length(d), 1)
}

input_drop :: proc(s: ^Input_State, name: string, data: []u8) {
	append(&s.drops, Dropped_File{strings.clone(name), data})
}

input_begin_frame :: proc(s: ^Input_State) {
	if len(s.drops) > 0 {
		s.current = pop_front(&s.drops)
	}
	s.input.text = string(s.text[:])
	s.input.touches = s.touches[:]
	s.input.dropped = s.current.data
	s.input.dropped_name = s.current.name
}

input_end_frame :: proc(s: ^Input_State) {
	delete(s.current.name)
	delete(s.current.data)
	s.current = {}
	clear(&s.text)
	i := &s.input
	i.text = ""
	i.dropped = nil
	i.dropped_name = ""
	i.pressed = {}
	i.released = {}
	i.keys_pressed = {}
	i.delta = {}
	i.wheel = {}
	i.pinch = 0
	if s.pointer_gone {
		i.mouse = NO_POINTER
		s.pointer_gone = false
	}
}

input_free :: proc(s: ^Input_State) {
	input_end_frame(s)
	for d in s.drops {
		delete(d.name)
		delete(d.data)
	}
	delete(s.drops)
	delete(s.text)
	delete(s.touches)
	mem.zero_item(s)
}

base_name :: proc(path: string) -> string {
	cut := strings.last_index_any(path, "/\\")
	return path[cut + 1:]
}
