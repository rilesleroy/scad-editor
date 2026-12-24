package grove

// The running program lives in a child process and talks to its host through a
// shared memory file: input and draw commands in frames, plus the program state
// itself. A crash in user code therefore cannot take the editor down, and the
// state outlives the crash.

import "base:intrinsics"
import "core:dynlib"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import gfx "../runtime/gfx"

STATE_MAX  :: 4 << 20
LAYOUT_MAX :: 2048
DUMP_MAX   :: 256 << 10
POKE_MAX   :: 64

Poke :: struct { id: u32, value: f64 }

Shared :: struct {
	request, done:   u64, // frames asked for / finished
	want, have:      u64, // module generation asked for / loaded
	quit:            u32,
	reset, reset_ok: u32,
	poke_in, poke_out: u32,
	pokes:           [POKE_MAX]Poke,
	dump_in, dump_out: u32,
	dump_len:        u32,
	lib_len, error_len: u32,
	lib:             [1024]u8,
	error:           [512]u8,

	state_valid:     b32,
	state_plain:     b32,
	state_id:        u32,
	state_size:      u32,
	layout_len:      u32,
	kept, dropped:   u32, // fields carried across the last reload / reset by it
	layout:          [LAYOUT_MAX]gfx.Layout,
	frames:          [2]gfx.Frame,
	dump:            [DUMP_MAX]u8,
	state:           [STATE_MAX]u8,
}

@(private = "file")
map_shared :: proc(path: string, create: bool) -> ^Shared {
	flags := os.File_Flags{.Read, .Write}
	if create { flags += {.Create, .Trunc} }
	f, e := os.open(path, flags, os.perm(0o600))
	if e != nil { return nil }
	defer os.close(f)
	if create && os.truncate(f, size_of(Shared)) != nil { return nil }
	p := posix.mmap(nil, size_of(Shared), {.READ, .WRITE}, {.SHARED}, posix.FD(os.fd(f)))
	if p == posix.MAP_FAILED { return nil }
	return cast(^Shared)p
}

load_u64 :: proc(p: ^u64) -> u64 { return intrinsics.atomic_load(p) }
store_u64 :: proc(p: ^u64, v: u64) { intrinsics.atomic_store(p, v) }

// ---------------------------------------------------------------------------
// Child side: `grove play <shared file>`

player_main :: proc(path: string) -> int {
	s := map_shared(path, false)
	if s == nil { fmt.eprintln("cannot open shared memory"); return 1 }
	parent := posix.getppid()
	module: ^gfx.Module
	tick := time.now()
	state := rawptr(&s.state[(16 - uintptr(&s.state[0]) % 16) % 16])

	for intrinsics.atomic_load(&s.quit) == 0 {
		if want := load_u64(&s.want); want != s.have {
			fail := ""
			lib, ok := dynlib.load_library(string(s.lib[:s.lib_len]))
			if ok {
				entry, found := dynlib.symbol_address(lib, "grove_module")
				if found {
					m := (cast(proc "c" () -> ^gfx.Module)entry)()
					if m.version != gfx.VERSION { fail = "the module was built for another version of grove" } else if m.state_size > STATE_MAX - 16 { fail = "the @state struct is larger than 4 MB" } else if len(m.layout) > LAYOUT_MAX { fail = "the @state struct has too many fields" } else {
						// Older modules stay loaded: state may point at their constants.
						adopt(s, m, state, first = module == nil)
						module = m
					}
				} else { fail = "the module has no entry point" }
			} else { fail = dynlib.last_error() }
			s.error_len = u32(copy(s.error[:], fail))
			store_u64(&s.have, want)
		}
		if module != nil && intrinsics.atomic_load(&s.reset) != s.reset_ok {
			start_state(s, module, state)
			intrinsics.atomic_store(&s.reset_ok, s.reset)
		}
		for module != nil && s.poke_out != intrinsics.atomic_load(&s.poke_in) {
			p := s.pokes[s.poke_out % POKE_MAX]
			module.poke(p.id, p.value)
			intrinsics.atomic_store(&s.poke_out, s.poke_out + 1)
		}
		if intrinsics.atomic_load(&s.dump_in) != s.dump_out {
			s.dump_len = u32(module.dump(state, s.dump[:])) if module != nil else 0
			intrinsics.atomic_store(&s.dump_out, s.dump_in)
		}
		if req := load_u64(&s.request); req != s.done {
			if module != nil {
				f := &s.frames[req & 1]
				f.count = 0
				f.letters = 0
				module.bind(f)
				module.step(state)
				free_all(context.temp_allocator)
			}
			store_u64(&s.done, req)
			tick = time.now()
			continue
		}
		if time.since(tick) > 500 * time.Millisecond {
			tick = time.now()
			if posix.getppid() != parent { return 0 } // the editor is gone
		}
		time.sleep(250 * time.Microsecond)
	}
	return 0
}

@(private = "file")
start_state :: proc(s: ^Shared, m: ^gfx.Module, state: rawptr) {
	mem.zero(state, m.state_size)
	s.state_valid = false // a crash inside init must not leave a half-made state behind
	record(s, m)
	m.bind(&s.frames[load_u64(&s.done) & 1])
	m.init(state)
	s.state_valid = true
}
@(private = "file")
record :: proc(s: ^Shared, m: ^gfx.Module) {
	s.state_id = m.state_id
	s.state_plain = b32(m.state_plain)
	s.state_size = u32(m.state_size)
	s.layout_len = u32(copy(s.layout[:], m.layout))
}

// Carry the state into a new module. Fields are matched by node id, so renaming,
// reordering, adding and removing fields all keep every other value.
@(private = "file")
adopt :: proc(s: ^Shared, m: ^gfx.Module, state: rawptr, first: bool) {
	s.kept, s.dropped = 0, 0
	keep := bool(s.state_valid) && s.state_id == m.state_id && m.state_id != 0
	if first && !s.state_plain { keep = false } // pointers from a dead process
	if !keep { start_state(s, m, state); return }
	old_layout := make([]gfx.Layout, s.layout_len)
	defer delete(old_layout)
	copy(old_layout, s.layout[:s.layout_len])
	same := len(old_layout) == len(m.layout) && int(s.state_size) == m.state_size
	if same { for l, i in m.layout { if l != old_layout[i] { same = false; break } } }
	if same { s.kept = s.layout_len; return }

	old := make([]u8, s.state_size)
	defer delete(old)
	mem.copy(raw_data(old), state, len(old))
	start_state(s, m, state) // new fields get their defaults and @init values
	migrate(s, old_layout, m.layout, m.state_id, raw_data(old), cast([^]u8)state)
}
@(private = "file")
migrate :: proc(s: ^Shared, old_l, new_l: []gfx.Layout, owner: u32, old, new: [^]u8) {
	for n in new_l {
		if n.owner != owner { continue }
		found := false
		for o in old_l {
			if o.owner != owner || o.field != n.field { continue }
			if n.elem == 0 || o.elem == 0 {
				if n.sig == o.sig && n.size == o.size && n.elem == o.elem { mem.copy(&new[n.offset], &old[o.offset], int(n.size)); found = true }
			} else if n.elem == o.elem {
				found = true
				ns, os_ := n.size / max(n.count, 1), o.size / max(o.count, 1)
				for i in 0 ..< min(n.count, o.count) { migrate(s, old_l, new_l, n.elem, &old[o.offset + i * os_], &new[n.offset + i * ns]) }
			}
		}
		if found { s.kept += 1 } else { s.dropped += 1 }
	}
}

// ---------------------------------------------------------------------------
// Host side

Player :: struct {
	shared:     ^Shared,
	path, log:  string,
	process:    os.Process,
	running:    bool,
	crashed:    bool,
	generation: u64,
	exe:        string,
}

player_open :: proc(project, tag: string) -> (p: Player, ok: bool) {
	p.path = strings.clone(fmt.tprintf("%s/shared-%s-%d", project_dir(project), tag, os.get_pid()))
	p.log = strings.clone(fmt.tprintf("%s.log", p.path))
	p.shared = map_shared(p.path, true)
	exe, e := os.get_executable_path(context.allocator)
	p.exe = exe
	return p, p.shared != nil && e == nil
}

@(private = "file")
spawn :: proc(p: ^Player) -> bool {
	f, e := os.open(p.log, {.Write, .Create, .Trunc}, os.perm(0o644))
	if e != nil { return false }
	defer os.close(f)
	s := p.shared
	s.quit = 0
	s.have = 0
	s.done = s.request
	s.reset_ok = s.reset
	s.poke_out = s.poke_in
	s.dump_out = s.dump_in
	proc_, err := os.process_start({command = {p.exe, "play", p.path}, stdout = f, stderr = f})
	if err != nil { return false }
	p.process = proc_
	p.running = true
	p.crashed = false
	return true
}

player_load :: proc(p: ^Player, lib: string) -> bool {
	if p.shared == nil || len(lib) > len(p.shared.lib) { return false }
	if p.running && load_u64(&p.shared.want) != load_u64(&p.shared.have) { player_wait_loaded(p, time.Second) }
	p.shared.lib_len = u32(copy(p.shared.lib[:], lib))
	p.generation += 1
	if !p.running && !spawn(p) { return false }
	store_u64(&p.shared.want, p.generation)
	return true
}
player_wait_loaded :: proc(p: ^Player, limit: time.Duration) -> bool {
	start := time.now()
	for load_u64(&p.shared.have) != load_u64(&p.shared.want) {
		if !player_alive(p) || time.since(start) > limit { return false }
		time.sleep(200 * time.Microsecond)
	}
	return p.shared.error_len == 0
}

player_alive :: proc(p: ^Player) -> bool {
	if !p.running { return false }
	_, e := os.process_wait(p.process, 0)
	if e == nil {
		p.running = false
		p.crashed = true
		return false
	}
	return true
}

player_close :: proc(p: ^Player) {
	if p.shared == nil { return }
	intrinsics.atomic_store(&p.shared.quit, 1)
	if p.running {
		if _, e := os.process_wait(p.process, 300 * time.Millisecond); e != nil {
			_ = os.process_kill(p.process)
			_, _ = os.process_wait(p.process)
		}
		p.running = false
	}
	posix.munmap(p.shared, size_of(Shared))
	p.shared = nil
	os.remove(p.path)
	os.remove(p.log)
}
player_kill :: proc(p: ^Player) {
	if !p.running { return }
	_ = os.process_kill(p.process)
	_, _ = os.process_wait(p.process)
	p.running = false
}

player_reset :: proc(p: ^Player) { if p.shared != nil { intrinsics.atomic_add(&p.shared.reset, 1) } }
player_poke :: proc(p: ^Player, id: Id, value: f64) {
	s := p.shared
	if s == nil || s.poke_in - intrinsics.atomic_load(&s.poke_out) >= POKE_MAX { return }
	s.pokes[s.poke_in % POKE_MAX] = Poke{u32(id), value}
	intrinsics.atomic_store(&s.poke_in, s.poke_in + 1)
}

Input :: struct { size, mouse: gfx.Vec2, keys, pressed: gfx.Keys, button, clicked: bool, dt: f32 }

// Ask for one more frame if the last one is done. Never blocks.
player_step :: proc(p: ^Player, input: Input) -> bool {
	s := p.shared
	if s == nil || !p.running || load_u64(&s.done) != s.request || load_u64(&s.have) != s.want { return false }
	f := &s.frames[(s.request + 1) & 1]
	last := &s.frames[s.request & 1]
	f.size, f.mouse, f.keys, f.pressed = input.size, input.mouse, input.keys, input.pressed
	f.button, f.clicked, f.dt = input.button, input.clicked, input.dt
	f.time = last.time + f64(input.dt)
	store_u64(&s.request, s.request + 1)
	return true
}
player_wait_frame :: proc(p: ^Player, limit: time.Duration) -> bool {
	start := time.now()
	for load_u64(&p.shared.done) != p.shared.request {
		if time.since(start) > 2 * time.Millisecond { if !player_alive(p) || time.since(start) > limit { return false }; time.sleep(200 * time.Microsecond) }
	}
	return true
}
player_frame :: proc(p: ^Player) -> ^gfx.Frame { return &p.shared.frames[load_u64(&p.shared.done) & 1] }

player_dump :: proc(p: ^Player) -> string {
	s := p.shared
	if s == nil || !player_alive(p) { return "" }
	intrinsics.atomic_add(&s.dump_in, 1)
	start := time.now()
	for intrinsics.atomic_load(&s.dump_out) != s.dump_in { if time.since(start) > time.Second || !player_alive(p) { return "" }; time.sleep(100 * time.Microsecond) }
	return strings.clone(string(s.dump[:s.dump_len]), context.temp_allocator)
}
player_log :: proc(p: ^Player) -> string {
	data, e := os.read_entire_file(p.log, context.temp_allocator)
	return string(data) if e == nil else ""
}
