package test_app

import "core:fmt"
import "core:math/rand"
import "core:testing"
import "z:app"
import "z:core"
import "z:platform"

Event :: struct {
	kind: enum u8 {
		Move,
		Button,
		Key,
		Text,
	},
	at:   core.Vec2,
	key:  core.Key_Code,
	mods: bit_set[core.Mod],
	down: bool,
	text: string,
}

click_events :: proc(list: ^[dynamic]Event, at: core.Vec2) {
	append(list, Event{kind = .Move, at = at}, Event{kind = .Button, down = true}, Event{kind = .Button})
}

key_events :: proc(list: ^[dynamic]Event, k: core.Key_Code, mods: bit_set[core.Mod] = {}) {
	append(list, Event{kind = .Key, key = k, mods = mods, down = true}, Event{kind = .Key, key = k})
}

type_events :: proc(list: ^[dynamic]Event, text: string) {
	for r, i in text {
		k := core.Key_Code.None
		switch r {
		case 'a' ..= 'z':
			k = core.Key_Code(int(core.Key_Code.A) + int(r - 'a'))
		case ' ':
			k = .Space
		}
		append(list, Event{kind = .Key, key = k, down = true}, Event{kind = .Text, text = text[i:i + 1]}, Event{kind = .Key, key = k})
	}
}

feed :: proc(s: ^platform.Input_State, e: Event) {
	switch e.kind {
	case .Move:
		platform.input_mouse_move(s, e.at)
	case .Button:
		platform.input_button(s, .Left, e.down)
	case .Key:
		platform.input_key(s, e.key, e.down, e.mods)
	case .Text:
		platform.input_text(s, e.text)
	}
}

live_frame :: proc(b: ^Bench, s: ^platform.Input_State, dt: f32) {
	b.clock += f64(dt)
	s.input.dt = min(dt, 0.1)
	s.input.time = b.clock
	platform.input_begin_frame(s)
	app.callbacks().frame(&s.input)
	platform.input_end_frame(s)
	free_all(context.temp_allocator)
}

play :: proc(b: ^Bench, s: ^platform.Input_State, events: []Event, pace: int) {
	for e in events {
		feed(s, e)
		if rand.int_max(pace) == 0 {
			live_frame(b, s, rand.float32_range(0.004, 1.2))
		}
	}
	for _ in 0 ..< 400 {
		live_frame(b, s, 0.02)
		if !platform.input_pending(s) && !app.callbacks().wants_frame() {
			break
		}
	}
}

last_said :: proc() -> string {
	#reverse for l in app.the_app.thread.lines {
		if l.kind == .User {
			return l.text
		}
	}
	return ""
}

@(test)
typing_survives_any_frame_rate :: proc(t: ^testing.T) {
	b := bench_make()
	defer bench_free(b)
	settle(b)
	s: platform.Input_State
	platform.input_init(&s)
	defer platform.input_free(&s)
	s.input.size = b.input.size
	s.input.scale = 1
	bad: [4]int
	paces := [?]int{1, 3, 8, 30, 1000}
	for round in 0 ..< ROUNDS {
		rand.reset(u64(round + 1))
		pace := paces[round % 5]
		way := (round / 5) % 4
		said := fmt.aprintf("qz wv %d", round)
		defer delete(said)
		list := make([dynamic]Event)
		defer delete(list)
		prompt_at := core.Vec2{b.input.size.x / 2, b.input.size.y - 36}
		send_at := core.Vec2{b.input.size.x / 2 + 306, b.input.size.y - 36}
		switch way {
		case 0:
			click_events(&list, prompt_at)
			type_events(&list, said)
			key_events(&list, .Enter)
		case 1:
			click_events(&list, prompt_at)
			type_events(&list, said)
			click_events(&list, send_at)
		case 2:
			click_events(&list, {700, 300})
			type_events(&list, said)
			key_events(&list, .Enter)
		case 3:
			click_events(&list, prompt_at)
			type_events(&list, "wrong")
			key_events(&list, .A, {.Ctrl})
			key_events(&list, .Backspace)
			type_events(&list, said)
			type_events(&list, "x")
			key_events(&list, .Backspace)
			key_events(&list, .Enter)
		}
		play(b, &s, list[:], pace)
		left := string(app.the_app.prompt.data[:])
		if last_said() != said || left != "" {
			bad[way] += 1
			if bad[way] <= 5 {
				testing.expectf(t, false, "round %v way %v pace %v: typed %q, sent %q, left %q", round, way, pace, said, last_said(), left)
			}
		}
		clear(&app.the_app.prompt.data)
		app.the_app.prompt.caret, app.the_app.prompt.anchor = 0, 0
	}
	testing.expectf(t, bad == {}, "%v of %v rounds lost something", bad, ROUNDS)
}

ROUNDS :: #config(TYPING_ROUNDS, 100)
