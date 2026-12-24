package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"
import "z:core"
import "z:gfx"
import "z:lang"
import "z:tools"
import "z:ui"
import "z:views"

Page :: enum {
	Ast,
	Pcb,
}

Stage :: struct {
	r:       gfx.Renderer,
	c:       ui.Ctx,
	in_:     core.Input,
	v:       views.State,
	s:       core.Session,
	list:    ^core.Draw_List,
	page:    Page,
	worst:   f64,
	total:   f64,
	frames:  int,
	act:     views.Action,
}

stage: Stage

Shot :: struct {
	name:  string,
	file:  string,
	page:  Page,
	tab:   int,
	run:   proc(s: ^Stage),
	wide:  bool,
	phone: bool,
}

put_mesh :: proc(id: u64, m: ^core.Mesh) {
	gfx.mesh_put(&stage.r, id, m)
}

mesh_of :: proc(hash: u64) -> u64 {
	return 0
}

apply :: proc(s: ^Stage, act: views.Action) {
	if act.tool != "" {
		r := tools.call(&s.s, act.tool, act.args)
		if !r.ok {
			fmt.println("tool", act.tool, r.message)
		}
	} else if act.select != core.NONE_NODE {
		if !act.toggle {
			clear(&s.s.selection)
		}
		append(&s.s.selection, act.select)
	}
}

tick :: proc(s: ^Stage, n := 1) {
	for _ in 0 ..< n {
		free_all(context.temp_allocator)
		s.in_.time += 1.0 / 60
		start := time.tick_now()
		ui.begin(&s.c, &s.in_)
		env := views.Env{mesh_of, put_mesh, f32(s.in_.time), s.in_.is_touch}
		rect := core.Vec4{0, 0, s.c.size.x, s.c.size.y}
		act: views.Action
		if s.page == .Ast {
			act = views.ast(&s.c, &s.v, &s.s, env, rect)
		} else {
			act = views.pcb(&s.c, &s.v, &s.s, env, rect)
		}
		s.list = ui.end(&s.c)
		took := time.duration_milliseconds(time.tick_since(start))
		s.worst = max(s.worst, took)
		s.total += took
		s.frames += 1
		s.act = act
		apply(s, act)
		s.in_.pressed = {}
		s.in_.released = {}
		s.in_.keys_pressed = {}
		s.in_.wheel = {}
		s.in_.text = ""
	}
}

settle :: proc(s: ^Stage) {
	for i in 0 ..< 900 {
		tick(s)
		if i > 60 && !ui.animating(&s.c) {
			break
		}
	}
}

click :: proc(s: ^Stage, at: core.Vec2) {
	s.in_.mouse = at
	tick(s, 2)
	s.in_.down = {.Left}
	s.in_.pressed = {.Left}
	tick(s, 2)
	s.in_.down = {}
	s.in_.released = {.Left}
	tick(s, 2)
}

choose :: proc(s: ^Stage, name: string) {
	id := core.find_named(&s.s.doc, name)
	clear(&s.s.selection)
	if id != core.NONE_NODE {
		append(&s.s.selection, id)
	} else {
		fmt.println("no item named", name)
	}
}

plain :: proc(s: ^Stage) {
	settle(s)
}

SHOTS := [?]Shot {
	{"graph_rover", "rover", .Ast, 0, plain, true, true},
	{"graph_rover_pick", "rover", .Ast, 0, proc(s: ^Stage) {
			tick(s, 20)
			choose(s, "chassis")
			settle(s)
		}, true, false},
	{"graph_board", "board", .Ast, 0, proc(s: ^Stage) {
			tick(s, 20)
			choose(s, "SDA")
			settle(s)
		}, true, true},
	{"graph_arm", "arm", .Ast, 0, plain, true, true},
	{"graph_enclosure", "enclosure", .Ast, 0, plain, true, false},
	{"outline_rover", "rover", .Ast, 1, proc(s: ^Stage) {
			tick(s, 10)
			choose(s, "chassis")
			settle(s)
		}, true, true},
	{"outline_board", "board", .Ast, 1, proc(s: ^Stage) {
			tick(s, 10)
			choose(s, "U1")
			settle(s)
		}, true, true},
	{"exploded_rover", "rover", .Ast, 2, plain, true, true},
	{"exploded_enclosure", "enclosure", .Ast, 2, plain, true, true},
	{"exploded_arm", "arm", .Ast, 2, plain, true, false},
	{"exploded_board", "board", .Ast, 2, plain, true, false},
	{"exploded_chassis", "rover", .Ast, 2, proc(s: ^Stage) {
			tick(s, 5)
			views.burst_enter(&s.v, core.find_named(&s.s.doc, "chassis"))
			settle(s)
		}, true, false},
	{"exploded_cut", "rover", .Ast, 2, proc(s: ^Stage) {
			tick(s, 5)
			id := core.find_named(&s.s.doc, "chassis")
			views.burst_enter(&s.v, s.s.doc.nodes[id].first_child)
			settle(s)
		}, true, false},
	{"outline_drag", "rover", .Ast, 1, proc(s: ^Stage) {
			tick(s, 10)
			choose(s, "deck")
			settle(s)
			s.in_.mouse = {180, 471}
			tick(s, 3)
			s.in_.down = {.Left}
			s.in_.pressed = {.Left}
			tick(s, 2)
			for _ in 0 ..< 20 {
				s.in_.mouse.y -= 8
				tick(s)
			}
			tick(s, 20)
		}, true, false},
	{"pcb_board", "board", .Pcb, 0, plain, true, true},
	{"pcb_net", "board", .Pcb, 0, proc(s: ^Stage) {
			tick(s, 5)
			choose(s, "V33")
			settle(s)
		}, true, false},
	{"pcb_flat", "board", .Pcb, 0, proc(s: ^Stage) {
			tick(s, 5)
			click(s, {120, 24} if !s.in_.is_touch else {120, 30})
			settle(s)
		}, true, true},
	{"pcb_xray", "board", .Pcb, 0, proc(s: ^Stage) {
			tick(s, 5)
			s.v.pcb.split = 0.7
			s.v.pcb.framed = false
			settle(s)
		}, true, false},
	{"pcb_scope", "board", .Pcb, 0, proc(s: ^Stage) {
			s.v.pcb.panel = 3
			settle(s)
		}, true, false},
	{"pcb_parts", "board", .Pcb, 0, proc(s: ^Stage) {
			s.v.pcb.panel = 2
			s.v.pcb.show.boxes = true
			settle(s)
		}, true, false},
	{"pcb_enclosure", "enclosure", .Pcb, 0, plain, true, false},
	{"pcb_empty", "arm", .Pcb, 0, plain, true, true},
}

save :: proc(s: ^Stage, folder, name: string) {
	gfx.materials_put(&s.r, s.s.scene.materials[:])
	gfx.frame(&s.r, s.list)
	pixels := gfx.capture(&s.r)
	defer delete(pixels)
	size := gfx.capture_size(&s.r)
	img: image.Image
	img.width, img.height, img.channels, img.depth = size.x, size.y, 4, 8
	append(&img.pixels, ..pixels)
	defer delete(img.pixels)
	path := strings.concatenate({folder, "/", name, ".png"}, context.temp_allocator)
	if err := png.save_to_file(path, &img); err != nil {
		fmt.eprintln("cannot save", path, err)
		os.exit(1)
	}
	mean := s.total / f64(max(s.frames, 1))
	fmt.printfln("%s  frames %d  mean %.2f ms  worst %.2f ms  meshes %d", path, s.frames, mean, s.worst, s.v.shots.made)
}

open :: proc(s: ^Stage, file: string) {
	path := strings.concatenate({"assets/examples/", file, ".z"}, context.temp_allocator)
	text, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("cannot read", path)
		os.exit(1)
	}
	defer delete(text)
	doc: core.Document
	diags := make([dynamic]core.Diag, context.temp_allocator)
	lang.parse(&doc, string(text), &diags)
	tools.session_open(&s.s, doc)
}

shoot :: proc(s: ^Stage, shot: ^Shot, folder: string, size: core.Vec2, scale: f32, touch: bool) {
	gfx.resize(&s.r, {int(math.round(size.x * scale)), int(math.round(size.y * scale))})
	ui.init(&s.c, {.Regular = gfx.font(.Regular), .Medium = gfx.font(.Medium), .Mono = gfx.font(.Mono)})
	s.in_ = {
		size     = size,
		scale    = scale,
		dt       = 1.0 / 60,
		mouse    = {-1e6, -1e6},
		is_touch = touch,
	}
	s.s = {}
	open(s, shot.file)
	views.init(&s.v)
	s.v.tab = shot.tab
	s.page = shot.page
	s.worst, s.total, s.frames = 0, 0, 0
	shot.run(s)
	name := strings.concatenate({shot.name, "_phone" if touch else ""}, context.allocator)
	defer delete(name)
	save(s, folder, name)
	views.free(&s.v)
	tools.session_free(&s.s)
	ui.destroy(&s.c)
}

main :: proc() {
	folder := os.args[1] if len(os.args) > 1 else "."
	only := os.args[2] if len(os.args) > 2 else ""
	scale := f32(2) if len(os.args) > 3 && os.args[3] == "2" else 1
	s := &stage
	if !gfx.init_headless(&s.r, {64, 64}) {
		fmt.eprintln("no device:", s.r.error)
		os.exit(1)
	}
	for &shot in SHOTS {
		if only != "" && !strings.contains(shot.name, only) {
			continue
		}
		if shot.wide {
			shoot(s, &shot, folder, {1440, 900}, scale, false)
		}
		if shot.phone {
			shoot(s, &shot, folder, {390, 844}, 2, true)
		}
	}
}
