package app

import "core:fmt"
import "core:strconv"
import "core:strings"
import "z:brain"
import "z:core"
import "z:platform"
import "z:tools"
import "z:ui"

STEP_MARK :: "\x1e"
ERROR_MARK :: "\x1d"
FIELD_MARK :: "\x1f"
MAX_LINES :: 400

Line_Kind :: enum u8 {
	User,
	Step,
	Reply,
	Error,
}

Line :: struct {
	kind:   Line_Kind,
	ok:     bool,
	source: string,
	depth:  int,
	serial: int,
	tool:   string,
	args:   string,
	text:   string,
}

Thread :: struct {
	lines:   [dynamic]Line,
	serial:  int,
	mirror:  int,
	open:    bool,
	running: bool,
}

line_free :: proc(l: Line) {
	delete(l.source)
	delete(l.tool)
	delete(l.args)
	delete(l.text)
}

thread_clear :: proc(t: ^Thread) {
	for l in t.lines {
		line_free(l)
	}
	clear(&t.lines)
	t.mirror = 0
	t.running = false
}

thread_add :: proc(t: ^Thread, l: Line) {
	t.serial += 1
	append(
		&t.lines,
		Line {
			kind = l.kind,
			ok = l.ok,
			source = strings.clone(l.source),
			depth = l.depth,
			serial = t.serial,
			tool = strings.clone(l.tool),
			args = strings.clone(l.args),
			text = strings.clone(l.text),
		},
	)
	if len(t.lines) > MAX_LINES {
		line_free(t.lines[0])
		ordered_remove(&t.lines, 0)
	}
}

line_pack :: proc(l: Line) -> string {
	switch l.kind {
	case .User, .Reply:
		return l.text
	case .Error:
		return strings.concatenate({ERROR_MARK, l.text}, context.temp_allocator)
	case .Step:
		return strings.concatenate(
			{STEP_MARK, "1" if l.ok else "0", FIELD_MARK, l.source, FIELD_MARK, l.tool, FIELD_MARK, l.args, FIELD_MARK, l.text},
			context.temp_allocator,
		)
	}
	return l.text
}

line_unpack :: proc(from_user: bool, text: string) -> (l: Line) {
	if from_user {
		return {kind = .User, ok = true, text = text}
	}
	if strings.has_prefix(text, ERROR_MARK) {
		return {kind = .Error, text = text[len(ERROR_MARK):]}
	}
	if strings.has_prefix(text, STEP_MARK) {
		parts := strings.split_n(text[len(STEP_MARK):], FIELD_MARK, 5, context.temp_allocator)
		if len(parts) == 5 {
			return {kind = .Step, ok = parts[0] == "1", source = parts[1], tool = parts[2], args = parts[3], text = parts[4]}
		}
	}
	return {kind = .Reply, ok = true, text = text}
}

SOURCE_WORDS := [brain.Source]string {
	.Router = "On device",
	.Jev    = "Jev",
	.Llm    = "Claude",
	.User   = "You",
}

value_text :: proc(v: core.Value) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch x in v {
	case f64:
		return number_short(x)
	case bool:
		return "true" if x else "false"
	case string:
		text := ref_text(strings.trim_space(x))
		if at := strings.index_byte(text, '\n'); at >= 0 {
			text = text[:at]
		}
		if len(text) > 48 {
			cut := 47
			for cut > 0 && text[cut] & 0xC0 == 0x80 {
				cut -= 1
			}
			return strings.concatenate({text[:cut], "\u2026"}, context.temp_allocator)
		}
		return text
	case []f64:
		for n, i in x {
			if i == 6 {
				strings.write_string(&b, " \u2026")
				break
			}
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, number_short(n))
		}
	case []string:
		for n, i in x {
			if i == 6 {
				strings.write_string(&b, " \u2026")
				break
			}
			if i > 0 {
				strings.write_string(&b, ", ")
			}
			strings.write_string(&b, ref_text(n))
		}
	}
	return strings.to_string(b)
}

ref_text :: proc(text: string) -> string {
	if len(text) < 2 || text[0] != '#' || the_app == nil {
		return text
	}
	id, ok := strconv.parse_uint(text[1:], 10)
	if !ok || id > uint(max(u32)) || !node_alive(the_app, core.Node_Id(id)) {
		return text
	}
	return node_caption(the_app, core.Node_Id(id))
}

number_short :: proc(v: f64) -> string {
	text := fmt.tprintf("%.3f", v)
	if strings.contains(text, ".") {
		text = strings.trim_right(text, "0")
		text = strings.trim_suffix(text, ".")
	}
	return "0" if text == "-0" else text
}

args_text :: proc(args: []core.Arg) -> string {
	b := strings.builder_make(context.temp_allocator)
	for a in args {
		if len(strings.to_string(b)) > 0 {
			strings.write_string(&b, "   ")
		}
		strings.write_string(&b, a.name)
		strings.write_byte(&b, ' ')
		strings.write_string(&b, value_text(a.value))
	}
	return strings.to_string(b)
}

tool_title :: proc(name: string) -> string {
	text, _ := strings.replace_all(name, "_", " ", context.temp_allocator)
	if len(text) == 0 {
		return text
	}
	out := transmute([]u8)strings.clone(text, context.temp_allocator)
	if out[0] >= 'a' && out[0] <= 'z' {
		out[0] -= 32
	}
	switch name {
	case "run_drc":
		return "Run DRC"
	case "run_erc":
		return "Run ERC"
	case "bom":
		return "Parts list"
	}
	return string(out)
}

send_prompt :: proc(a: ^App, text: string) {
	prompt := strings.trim_space(text)
	if prompt == "" || brain.busy(&a.mind) {
		return
	}
	thread_add(&a.thread, {kind = .User, ok = true, text = prompt})
	a.thread.open = true
	a.thread.running = true
	a.thread.mirror = 0
	a.dirty_chat = true
	gesture_close(a)
	brain.submit(&a.mind, &a.session, prompt)
}

thread_tick :: proc(a: ^App) {
	if !a.thread.running {
		return
	}
	brain.tick(&a.mind, &a.session)
	steps := brain.steps(&a.mind)
	for a.thread.mirror < len(steps) {
		s := &steps[a.thread.mirror]
		a.thread.mirror += 1
		if s.tool == "undo" || s.tool == "redo" {
			a.cam_check = true
		}
		thread_add(
			&a.thread,
			{
				kind = .Step,
				ok = s.result.ok,
				source = SOURCE_WORDS[s.source],
				depth = undo_depth(a) if s.result.changed && s.tool != "undo" && s.tool != "redo" else 0,
				tool = s.tool,
				args = args_text(s.args),
				text = s.result.message,
			},
		)
		a.dirty_chat = true
		if s.result.ok && s.result.node != core.NONE_NODE && s.result.changed {
			a.cam_check = true
		}
	}
	phase, note := brain.status(&a.mind)
	#partial switch phase {
	case .Done:
		a.thread.running = false
		joined := strings.builder_make(context.temp_allocator)
		for s, i in steps {
			if i > 0 {
				strings.write_byte(&joined, ' ')
			}
			strings.write_string(&joined, s.result.message)
		}
		if note != "" && !strings.contains(strings.to_string(joined), note) {
			thread_add(&a.thread, {kind = .Reply, ok = true, text = note})
		}
	case .Failed:
		a.thread.running = false
		told := len(steps) > 0 && !steps[len(steps) - 1].result.ok && steps[len(steps) - 1].result.message == note
		if !told {
			thread_add(&a.thread, {kind = .Error, text = note})
		}
	case .Idle:
		a.thread.running = false
	}
	a.dirty_chat = true
}

undo_depth :: proc(a: ^App) -> int {
	st := tools.state_of(&a.session)
	return len(st.undo) if st != nil else 0
}

redo_depth :: proc(a: ^App) -> int {
	st := tools.state_of(&a.session)
	return len(st.redo) if st != nil else 0
}

thread_undo_line :: proc(a: ^App) -> int {
	depth := undo_depth(a)
	#reverse for l, i in a.thread.lines {
		if l.kind == .User {
			continue
		}
		if l.kind == .Step && l.depth > 0 {
			return i if l.depth == depth else -1
		}
	}
	return -1
}

SPEECH_FAIL_TEXT :: "Dictation is not available here. Add an ElevenLabs key in settings." when platform.SPEECH_KEYED else "Dictation is not available here."

voice_toggle :: proc(a: ^App) {
	if a.host == nil || a.host.speech_poll == nil {
		return
	}
	if a.speech == .Listening {
		a.host.speech_stop()
		return
	}
	state, _, _, _ := a.host.speech_poll()
	if state == .Unavailable {
		note := refusal(a, .Speech)
		ui.toast(&a.gui, note if note != "" else SPEECH_FAIL_TEXT, .Warning)
		if note == "" && platform.SPEECH_KEYED {
			open_sheet(a, .Settings)
		}
		return
	}
	a.host.speech_start()
	a.speech = .Listening
}

voice_tick :: proc(a: ^App) {
	if a.host == nil || a.host.speech_poll == nil || a.speech != .Listening {
		return
	}
	state, partial, final, level := a.host.speech_poll()
	a.speech_level = level
	delete(a.speech_partial)
	a.speech_partial = strings.clone(partial if state == .Listening else "")
	switch state {
	case .Listening:
	case .Failed:
		a.speech = .Idle
		ui.toast(&a.gui, partial if partial != "" else "Dictation stopped.", .Error)
	case .Idle, .Unavailable:
		a.speech = .Idle
		if final != "" {
			if len(a.prompt.data) > 0 {
				ui.text_insert(&a.prompt, " ")
			}
			ui.text_insert(&a.prompt, final)
			a.focus_prompt = true
		}
	}
}

parse_index :: proc(text: string) -> int {
	n, ok := strconv.parse_int(text)
	return n if ok else -1
}
