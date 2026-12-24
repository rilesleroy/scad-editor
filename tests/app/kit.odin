package test_app

import "core:hash"
import "core:strings"
import "core:sync"
import "z:app"
import "z:core"
import "z:lang"

STEP :: f32(1.0 / 60)

Window :: struct {
	app:     ^app.App,
	failing: map[string]bool,
	clashed: map[string]bool,
	seen:    map[string]u64,
}

Bench :: struct {
	host:     core.Host,
	input:    core.Input,
	clock:    f64,
	files:    map[string][]u8,
	store:    map[string][]u8,
	secrets:  map[string]string,
	speech:   core.Speech_State,
	partial:  string,
	final:    string,
	broken:   bool,
	only:     string,
	failing:  map[string]bool,
	clashed:  map[string]bool,
	seen:     map[string]u64,
	other:    Window,
	refused:  bit_set[core.Refusal],
	opened:   int,
}


lock: sync.Mutex
bench: ^Bench

bench_make :: proc(size := core.Vec2{1440, 900}) -> ^Bench {
	sync.lock(&lock)
	b := new(Bench)
	bench = b
	b.speech = .Idle
	b.clock = 10
	b.host = {
		clipboard_get = proc() -> string {return ""},
		clipboard_set = proc(s: string) {},
		secret_get = proc(name: string) -> string {return bench.secrets[name]},
		secret_set = proc(name, value: string) {
			delete(bench.secrets[name])
			if name not_in bench.secrets {
				bench.secrets[strings.clone(name)] = strings.clone(value)
				return
			}
			bench.secrets[name] = strings.clone(value)
		},
		file_save = proc(name: string, data: []u8) -> bool {
			return put(&bench.files, name, data)
		},
		file_open = proc() {bench.opened += 1},
		text_input = proc(on: bool, rect: core.Vec4) {},
		now = proc() -> f64 {return bench.clock},
		store_get = proc(name: string) -> []u8 {
			note(&bench.seen, name, stamp_of(name))
			note(&bench.clashed, name, false)
			data, found := bench.store[name]
			if !found {
				return nil
			}
			out := make([]u8, len(data))
			copy(out, data)
			return out
		},
		store_set = proc(name: string, data: []u8) -> bool {
			refused := bench.broken || name == bench.only
			clash := !refused && stamp_of(name) != bench.seen[name]
			note(&bench.failing, name, refused || clash)
			if clash {
				note(&bench.clashed, name, true)
			}
			if refused || clash {
				return false
			}
			put(&bench.store, name, data)
			note(&bench.seen, name, stamp_of(name))
			return true
		},
		store_failed = proc(name: string) -> bool {return bench.failing[name]},
		store_clash = proc(name: string) -> bool {return bench.clashed[name]},
		refusal = proc(of: core.Refusal) -> string {return "Refused here." if of in bench.refused else ""},
		speech_start = proc() {bench.speech = .Listening},
		speech_stop = proc() {bench.speech = .Idle},
		speech_poll = proc() -> (core.Speech_State, string, string, f32) {
			final := bench.final if bench.speech != .Listening else ""
			return bench.speech, bench.partial, final, 0.5
		},
	}
	b.input = {
		size  = size,
		scale = 1,
		mouse = {-1e6, -1e6},
	}
	start(b)
	return b
}

put :: proc(into: ^map[string][]u8, name: string, data: []u8) -> bool {
	if name in into {
		key, old := delete_key(into, name)
		delete(key)
		delete(old)
	}
	if len(data) > 0 {
		kept := make([]u8, len(data))
		copy(kept, data)
		into[strings.clone(name)] = kept
	}
	return true
}

note :: proc(into: ^map[string]$V, name: string, value: V) {
	if name in into {
		into[name] = value
	} else {
		into[strings.clone(name)] = value
	}
}

stamp_of :: proc(name: string) -> u64 {
	data, found := bench.store[name]
	return hash.fnv64a(data) if found else 0
}

forget :: proc(m: ^map[string]$V) {
	for k in m {
		delete(k)
	}
	delete(m^)
	m^ = nil
}

close_window :: proc(b: ^Bench) {
	app.callbacks().shutdown()
	forget(&b.failing)
	forget(&b.clashed)
	forget(&b.seen)
}

restart :: proc(b: ^Bench) {
	close_window(b)
	start(b)
}

switch_window :: proc(b: ^Bench) {
	here := Window{app.the_app, b.failing, b.clashed, b.seen}
	app.the_app, b.failing, b.clashed, b.seen = b.other.app, b.other.failing, b.other.clashed, b.other.seen
	b.other = here
	if app.the_app == nil {
		start(b)
	}
}

start :: proc(b: ^Bench) {
	app.callbacks().init(&b.host, nil)
}

bench_free :: proc(b: ^Bench) {
	close_window(b)
	if b.other.app != nil {
		switch_window(b)
		close_window(b)
	}
	for k, v in b.files {
		delete(k)
		delete(v)
	}
	for k, v in b.store {
		delete(k)
		delete(v)
	}
	for k, v in b.secrets {
		delete(k)
		delete(v)
	}
	delete(b.files)
	delete(b.store)
	delete(b.secrets)
	free(b)
	bench = nil
	sync.unlock(&lock)
}

tick :: proc(b: ^Bench, n := 1) -> (list: ^core.Draw_List) {
	for _ in 0 ..< n {
		b.input.dt = STEP
		b.input.time = b.clock
		list = app.callbacks().frame(&b.input)
		b.clock += f64(STEP)
		b.input.keys_pressed = {}
		b.input.pressed = {}
		b.input.released = {}
		b.input.text = ""
		b.input.wheel = {}
		b.input.pinch = 0
		b.input.dropped = nil
		b.input.dropped_name = ""
		if n > 1 {
			free_all(context.temp_allocator)
		}
	}
	return
}

settle :: proc(b: ^Bench, most := 900) -> int {
	for i in 0 ..< most {
		tick(b)
		free_all(context.temp_allocator)
		if app.callbacks().wants_frame() {
			continue
		}
		b.clock += 1
		if !app.callbacks().wants_frame() {
			return i
		}
	}
	return most
}

key :: proc(b: ^Bench, k: core.Key_Code, mods: bit_set[core.Mod] = {}) {
	b.input.keys_pressed = {k}
	b.input.mods = mods
	tick(b)
	b.input.mods = {}
	tick(b)
}

type :: proc(b: ^Bench, text: string) {
	b.input.text = text
	tick(b)
}

prompt :: proc(b: ^Bench, text: string) {
	type(b, text)
	key(b, .Enter)
	settle(b)
}

click :: proc(b: ^Bench, at: core.Vec2) {
	b.input.mouse = at
	tick(b, 2)
	b.input.pressed = {.Left}
	b.input.down = {.Left}
	tick(b)
	b.input.released = {.Left}
	b.input.down = {}
	tick(b, 2)
}

drag :: proc(b: ^Bench, from, to: core.Vec2, moves := 12) {
	b.input.mouse = from
	tick(b, 2)
	b.input.pressed = {.Left}
	b.input.down = {.Left}
	tick(b)
	for i in 1 ..= moves {
		b.input.mouse = from + (to - from) * f32(i) / f32(moves)
		tick(b)
	}
	b.input.released = {.Left}
	b.input.down = {}
	tick(b, 2)
}

source_now :: proc() -> string {
	return lang.print(&app.the_app.session.doc, context.temp_allocator)
}

source_of :: proc(doc: ^core.Document) -> string {
	return lang.print(doc, context.temp_allocator)
}

toast_button :: proc(b: ^Bench) -> (core.Vec2, bool) {
	#reverse for h in app.the_app.gui.hits {
		if h.z == 200 && .Focus in h.flags {
			return {h.vis.x + h.vis.z * 0.5, h.vis.y + h.vis.w * 0.5}, true
		}
	}
	return {}, false
}
