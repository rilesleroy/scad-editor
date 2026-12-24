package platform

import "core:strconv"
import "core:strings"
import "z:core"

Script_Op :: enum u8 {
	Frames,
	Settle,
	Move,
	Press,
	Release,
	Key,
	Text,
	Wheel,
	Pinch,
	Drop,
	Shot,
	Resize,
	Touch_Down,
	Touch_Move,
	Touch_Up,
	Quit,
}

Script_Step :: struct {
	op:     Script_Op,
	button: core.Button,
	key:    core.Key_Code,
	mods:   bit_set[core.Mod],
	a:      core.Vec2,
	count:  int,
	text:   string,
}

Script :: struct {
	steps: [dynamic]Script_Step,
	index: int,
	held:  int,
	keys:  bit_set[core.Key_Code],
}

SETTLE_LIMIT :: 600

script_parse :: proc(s: ^Script, source: string) -> (line: int, message: string) {
	rest := source
	for raw in strings.split_lines_iterator(&rest) {
		line += 1
		text := strings.trim_space(raw)
		if text == "" {
			continue
		}
		word, _, tail := strings.partition(text, " ")
		message = script_parse_line(s, word, strings.trim_space(tail))
		if message != "" {
			return
		}
	}
	return 0, ""
}

script_parse_line :: proc(s: ^Script, word, tail: string) -> string {
	n: [5]f64
	count := 0
	fields := tail
	numeric := true
	for field in strings.fields_iterator(&fields) {
		value, ok := strconv.parse_f64(field)
		if !ok || count == len(n) {
			numeric = false
			break
		}
		n[count] = value
		count += 1
	}
	need :: proc(ok: bool) -> string {
		return "" if ok else "wrong numbers"
	}
	at := core.Vec2{f32(n[0]), f32(n[1])}
	to := core.Vec2{f32(n[2]), f32(n[3])}
	id := int(n[0])
	finger := core.Vec2{f32(n[1]), f32(n[2])}
	frame := Script_Step {
		op    = .Frames,
		count = 1,
	}
	steps := &s.steps
	switch word {
	case "text":
		append(steps, Script_Step{op = .Text, text = tail}, frame)
	case "prompt":
		append(steps, Script_Step{op = .Text, text = tail}, frame, Script_Step{op = .Key, key = .Enter}, frame)
	case "key":
		step, ok := script_key(tail)
		if !ok {
			return "unknown key"
		}
		append(steps, step, frame)
	case "move":
		append(steps, Script_Step{op = .Move, a = at}, frame)
		return need(numeric && count == 2)
	case "click", "rightclick":
		button := core.Button.Left if word == "click" else .Right
		append(steps, Script_Step{op = .Move, a = at}, frame)
		append(steps, Script_Step{op = .Press, button = button}, frame)
		append(steps, Script_Step{op = .Release, button = button}, frame)
		return need(numeric && count == 2)
	case "drag":
		moves := int(n[4]) if count == 5 else 8
		if !numeric || count < 4 || moves < 1 || moves > SETTLE_LIMIT {
			return "wrong numbers"
		}
		append(steps, Script_Step{op = .Move, a = at}, frame, Script_Step{op = .Press}, frame)
		for i in 1 ..= moves {
			append(steps, Script_Step{op = .Move, a = at + (to - at) * f32(i) / f32(moves)}, frame)
		}
		append(steps, Script_Step{op = .Release}, frame)
	case "wheel":
		append(steps, Script_Step{op = .Wheel, a = at}, frame)
		return need(numeric && count == 2)
	case "pinch":
		append(steps, Script_Step{op = .Pinch, a = at}, frame)
		return need(numeric && count == 1)
	case "touch":
		append(steps, Script_Step{op = .Touch_Down, count = id, a = finger}, frame)
		return need(numeric && count == 3)
	case "slide":
		append(steps, Script_Step{op = .Touch_Move, count = id, a = finger}, frame)
		return need(numeric && count == 3)
	case "lift":
		append(steps, Script_Step{op = .Touch_Up, count = id, a = finger}, frame)
		return need(numeric && count == 3)
	case "drop", "open":
		append(steps, Script_Step{op = .Drop, text = tail}, frame)
	case "shot":
		append(steps, Script_Step{op = .Shot, text = tail})
	case "wait":
		append(steps, Script_Step{op = .Frames, count = int(n[0])})
		return need(numeric && count == 1 && n[0] >= 1)
	case "settle":
		append(steps, Script_Step{op = .Settle, count = int(n[0]) if count == 1 else SETTLE_LIMIT})
		return need(numeric && count <= 1)
	case "resize":
		append(steps, Script_Step{op = .Resize, a = at}, frame)
		return need(numeric && count == 2 && n[0] >= 1 && n[1] >= 1)
	case "quit":
		append(steps, Script_Step{op = .Quit})
	case:
		return "unknown command"
	}
	return ""
}

script_key :: proc(text: string) -> (step: Script_Step, ok: bool) {
	step.op = .Key
	rest := text
	for part in strings.split_iterator(&rest, "+") {
		switch strings.to_lower(part, context.temp_allocator) {
		case "ctrl":
			step.mods += {.Ctrl}
		case "shift":
			step.mods += {.Shift}
		case "alt":
			step.mods += {.Alt}
		case "super", "cmd":
			step.mods += {.Super}
		case:
			step.key = key_from_name(part)
		}
	}
	return step, step.key != .None
}

Script_Result :: enum u8 {
	Frame,
	Shot,
	Resize,
	Drop,
	Done,
	Quit,
}

script_advance :: proc(s: ^Script, input: ^Input_State, busy: bool) -> (result: Script_Result, step: Script_Step) {
	for key in s.keys {
		input_key(input, key, false)
	}
	if s.keys != {} {
		s.keys = {}
		input.input.mods = {}
	}
	for s.index < len(s.steps) {
		step = s.steps[s.index]
		if step.op == .Frames || step.op == .Settle {
			if s.held >= step.count || (step.op == .Settle && s.held > 0 && !busy) {
				s.held = 0
				s.index += 1
				continue
			}
			s.held += 1
			return .Frame, step
		}
		s.index += 1
		switch step.op {
		case .Move:
			input_mouse_move(input, step.a)
		case .Press:
			input_button(input, step.button, true)
		case .Release:
			input_button(input, step.button, false)
		case .Key:
			input.input.mods = step.mods
			input_key(input, step.key, true)
			s.keys += {step.key}
		case .Text:
			input_text(input, step.text)
		case .Wheel:
			input_wheel(input, step.a, .Point)
		case .Pinch:
			input_pinch(input, 1 + step.a.x)
		case .Touch_Down:
			input_touch(input, u64(step.count), step.a, .Down)
		case .Touch_Move:
			input_touch(input, u64(step.count), step.a, .Move)
		case .Touch_Up:
			input_touch(input, u64(step.count), step.a, .Up)
		case .Drop:
			return .Drop, step
		case .Shot:
			return .Shot, step
		case .Resize:
			return .Resize, step
		case .Quit:
			return .Quit, step
		case .Frames, .Settle:
		}
	}
	return .Done, {}
}
