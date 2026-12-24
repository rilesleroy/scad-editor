package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:os"
import "core:strings"
import "z:core"
import "z:gfx"
import "z:ui"

Gallery :: struct {
	wall:     f32,
	infill:   int,
	joint:    f32,
	grid:     bool,
	shadows:  bool,
	check:    bool,
	tab:      int,
	view:     int,
	material: int,
	at:       [3]f32,
	name:     ui.Text,
	prompt:   ui.Text,
	open:     [8]bool,
	hidden:   bool,
	locked:   bool,
	modal:    bool,
	pop:      bool,
	trace:    [240]f32,
	ripple:   [240]f32,
}

Shot :: struct {
	name:  string,
	size:  [2]int,
	scale: f32,
	touch: bool,
	run:   proc(s: ^Stage),
}

Stage :: struct {
	r:    gfx.Renderer,
	c:    ui.Ctx,
	in_:  core.Input,
	g:    Gallery,
	list: ^core.Draw_List,
	page: proc(c: ^ui.Ctx, g: ^Gallery),
}

stage: Stage

tick :: proc(s: ^Stage, n := 1) {
	for _ in 0 ..< n {
		s.in_.time += 1.0 / 60
		ui.begin(&s.c, &s.in_)
		s.page(&s.c, &s.g)
		s.list = ui.end(&s.c)
		s.in_.pressed = {}
		s.in_.released = {}
		s.in_.keys_pressed = {}
		s.in_.text = ""
	}
}

controls :: proc(c: ^ui.Ctx, g: ^Gallery) {
	if ui.row(c, {w = ui.FILL, h = ui.FILL, pad = ui.all(24), gap = 24}) {
		if ui.column(c, {w = ui.px(320), gap = 10}) {
			ui.heading(c, 1, "Parameters")
			ui.slider(c, "Wall thickness", &g.wall, 1, 6, 0.1, "mm")
			ui.slider(c, "Infill", &g.infill, 0, 100, 5, "%")
			ui.slider(c, "Shoulder", &g.joint, -90, 90, 1, "deg")
			ui.slider(c, "Locked value", &g.wall, 1, 6, 0.1, "mm", disabled = true)
			ui.heading(c, 2, "Properties")
			if ui.property(c, "Position") {
				ui.vec3(c, "at", &g.at, 0.5)
			}
			if ui.property(c, "Material") {
				ui.dropdown(c, "mat", &g.material, {"PLA black", "PETG clear", "Aluminium 6061"})
			}
			if ui.property(c, "Name") {
				ui.text_field(c, "name", &g.name, "Unnamed")
			}
			ui.toggle(c, "Ground grid", &g.grid)
			ui.toggle(c, "Shadows", &g.shadows)
			ui.checkbox(c, "Snap to hole centres", &g.check)
			if ui.row(c, {gap = 6}) {
				colors := [5]core.Color{{0.04, 0.04, 0.05, 1}, {0.85, 0.86, 0.88, 1}, {0.8, 0.45, 0.2, 1}, {0.1, 0.45, 0.2, 1}, {0.7, 0.1, 0.1, 1}}
				names := [5]string{"Black", "Alu", "Copper", "FR4", "Red"}
				for col, i in colors {
					if ui.swatch(c, names[i], col, g.material == i, 0.8 if i < 3 else 0, 0.3) {
						g.material = i
					}
				}
			}
		}
		if ui.column(c, {w = ui.px(380), gap = 12}) {
			ui.heading(c, 3, "Actions")
			if ui.row(c, {gap = 8, wrap = true, w = ui.FILL, align = .Center}) {
				ui.button(c, "Export STL", .Primary, .Export)
				ui.button(c, "Slice")
				ui.button(c, "Delete", .Danger, .Trash)
				ui.button(c, "Quiet", .Ghost)
				ui.button(c, "Disabled", disabled = true)
				ui.key_hint(c, "Ctrl K")
			}
			ui.tabs(c, "view", &g.tab, {"Graph", "Outline", "Exploded"}, ui.FILL, {.Graph, .Tree, .Explode})
			ui.heading(c, 4, "Tree")
			if ui.column(c, {w = ui.FILL}) {
				ui.tree_row(c, 1, {name = "case", detail = "part", icon = .Cube, branch = true, hidden = &g.hidden, locked = &g.locked}, &g.open[0])
				ui.tree_row(c, 2, {name = "subtract", icon = .Section, depth = 1, branch = true}, &g.open[1])
				ui.tree_row(c, 3, {name = "box", detail = "80 40 20", icon = .Cube, depth = 2, selected = true}, nil)
				ui.tree_row(c, 4, {name = "shoulder", detail = "revolute", icon = .Joint, hidden = &g.open[5]}, nil)
				ui.tree_row(c, 5, {name = "main", detail = "board", icon = .Board, branch = true}, &g.open[2])
			}
			ui.heading(c, 5, "Simulation")
			ui.meter(c, "Current", 0.82, 0, 1, 0.7, "A")
			ui.meter(c, "Mass", 0.42, 0, 1, 0, "kg")
			ui.progress(c, 0.62)
			ui.plot(c, "scope", {{name = "V(out)", values = g.trace[:]}, {name = "V(in)", values = g.ripple[:]}}, 0, 5, "V", "ms")
		}
		if ui.column(c, {w = ui.FILL, h = ui.FILL, gap = 12}) {
			ui.heading(c, 6, "Parts")
			cols := [4]ui.Column{{title = "Ref", w = 48, fixed = true, mono = true}, {title = "Part", w = 2}, {title = "Qty", w = 40, fixed = true, align = 1}, {title = "Price", w = 64, fixed = true, align = 1}}
			t := ui.table_begin(c, "bom", cols[:], 5000, {w = ui.FILL, h = ui.px(260)})
			for i in ui.table_next(c, &t) {
				ui.table_row(c, &t, {fmt.tprintf("R%d", i + 1), "Resistor 10k 0402 thick film", "4", fmt.tprintf("%.2f", f32(i) * 0.013)}, i == 2)
			}
			ui.table_end(c, &t)
			ui.heading(c, 7, "Thread")
			ui.chat_row(c, 1, true, "Make a case 80 by 40 with 2.4 mm walls and four screw bosses")
			ui.chat_row(c, 2, false, "Added case with a 2.4 mm shell and four M2.5 bosses at the corners. Clearance to the board is 0.3 mm.", true)
			ui.log_row(c, 3, "Check", "gap(case, main) is 0.12 mm, wanted more than 0.3 mm", .Error)
			ui.log_row(c, 4, "Mesh", "42 128 triangles in 18 ms")
			ui.sparkline(c, g.trace[:])
			if ui.row(c, {gap = 14, wrap = true, w = ui.FILL}) {
				for icon in ui.Icon {
					if icon != .None {
						ui.push_id(c, int(icon))
						ui.icon_label(c, icon, c.theme.text, 20)
						ui.pop_id(c)
					}
				}
			}
		}
	}
	if ui.modal(c, "dialog", &g.modal, "Export project") {
		ui.paragraph(c, "Three parts and one board will be written. The board has one open rule violation.", .Muted, w = ui.FILL)
		if ui.row(c, {gap = 8, w = ui.FILL, justify = .End}) {
			ui.button(c, "Cancel")
			ui.button(c, "Export all", .Primary)
		}
	}
}

backdrop :: proc(c: ^ui.Ctx) {
	if ui.stack(c, {w = ui.FILL, h = ui.FILL, flags = {.Block}}) {
		size := ui.box_size(c)
		for i in 0 ..< 48 {
			x := f32(i) * 40
			ui.draw_line(c, {x, 0}, {x, size.y}, {1, 1, 1, 0.07})
			ui.draw_line(c, {0, x}, {size.x, x}, {1, 1, 1, 0.07})
		}
		ui.draw_gradient(c, {size.x * 0.25, size.y * 0.2, size.x * 0.5, size.y * 0.72}, {0.25, 0.28, 0.32, 1}, {0.07, 0.08, 0.09, 1}, 24)
		ui.draw_disc(c, {size.x * 0.42, size.y * 0.86}, 70, {0.6, 0.25, 0.12, 1})
		ui.draw_curve(c, {size.x * 0.2, size.y * 0.9}, {size.x * 0.4, size.y * 0.2}, {size.x * 0.6, size.y * 1.1}, {size.x * 0.8, size.y * 0.4}, c.theme.accent, {1, 1, 1, 1}, 3)
	}
}

floating :: proc(c: ^ui.Ctx, g: ^Gallery) {
	backdrop(c)
	if ui.capsule(c, {at = ui.at_top(16)}, "views") {
		ui.tabs(c, "views", &g.view, {"3D", "PCB", "AST"}, {}, {.Cube, .Board, .Tree})
	}
	if ui.glass(c, {pad = ui.all(6), gap = 4, radius = 24, at = ui.at_left(16)}, key = "tools") {
		ui.icon_button(c, "section", .Section, on = true, tip = "Section")
		ui.icon_button(c, "ruler", .Ruler, tip = "Measure")
		ui.icon_button(c, "explode", .Explode)
		ui.separator(c)
		ui.icon_button(c, "undo", .Undo)
		ui.icon_button(c, "redo", .Redo, disabled = true)
	}
	if c.size.x > 600 {
		if ui.row(c, {gap = 8, at = ui.at_window({1, 0}, {-16, 16})}) {
			if ui.button(c, "Export", .Glass, .Export) {
				g.pop = !g.pop
			}
			id := c.last_id
			ui.button(c, "Share", .Glass)
			if ui.popover(c, "menu", &g.pop, id) {
				ui.menu_item(c, "STL mesh", .Cube, "Ctrl E")
				ui.menu_item(c, "3MF project", .Folder)
				ui.menu_item(c, "Gerber set", .Board, selected = true)
				ui.menu_item(c, "Parts list", .Copy, disabled = true)
			}
		}
	}
	wide := min(c.size.x - 32, 640)
	if ui.glass(c, {w = ui.px(wide), pad = {18, 12, 10, 10}, gap = 8, radius = 26, at = ui.at_bottom(20)}, key = "chat") {
		if g.tab == 1 {
			ui.chat_row(c, 1, true, "Add a servo horn to the shoulder")
			ui.chat_row(c, 2, false, "Done. The horn is an M3 25T spline and moves with the arm.")
		}
		if ui.row(c, {w = ui.FILL, gap = 6, align = .Center}) {
			opt := ui.AREA
			opt.bare = true
			ui.text_area(c, "prompt", &g.prompt, "Describe a part, a joint or a circuit", opt)
			ui.voice_button(c, "mic", 0.8, g.tab == 1)
			ui.icon_button(c, "send", .Send, .Primary)
		}
	}
}

shot_controls :: proc(s: ^Stage) {
	s.page = controls
	s.in_.mouse = {180, 100}
	tick(s, 30)
}

shot_focus :: proc(s: ^Stage) {
	s.page = controls
	tick(s, 30)
	for _ in 0 ..< 8 {
		s.in_.keys_pressed = {.Tab}
		tick(s)
	}
	tick(s, 30)
	s.in_.text = "Shoulder caf\u00e9"
	tick(s, 1)
	s.in_.keys_pressed = {.Left}
	s.in_.mods = {.Shift, .Ctrl}
	tick(s, 1)
	s.in_.mods = {}
	s.in_.mouse = {470, 82}
	tick(s, 60)
}

shot_modal :: proc(s: ^Stage) {
	s.page = controls
	s.g.modal = true
	ui.toast(&s.c, "Saved arm.zcad")
	ui.toast(&s.c, "Trace V33 is too close to GND", .Error)
	tick(s, 40)
	s.g.modal = false
}

shot_floating :: proc(s: ^Stage) {
	s.page = floating
	s.g.pop = true
	tick(s, 40)
}

shot_chat :: proc(s: ^Stage) {
	s.page = floating
	s.g.pop = false
	s.g.tab = 1
	ui.text_set(&s.g.prompt, "make the wall 3 mm and move the board up so the connector clears the lid, then export everything")
	s.in_.mouse = {34, 410}
	tick(s, 60)
}

shot_settling :: proc(s: ^Stage) {
	s.page = floating
	s.g.tab = 0
	ui.text_clear(&s.g.prompt)
	tick(s, 40)
	s.g.tab = 1
	tick(s, 6)
}

SHOTS := [?]Shot {
	{"controls", {1440, 900}, 1, false, shot_controls},
	{"focus", {1440, 900}, 1, false, shot_focus},
	{"modal", {1440, 900}, 1, false, shot_modal},
	{"floating", {1440, 900}, 1, false, shot_floating},
	{"chat", {1440, 900}, 1, false, shot_chat},
	{"settling", {1440, 900}, 1, false, shot_settling},
	{"phone", {780, 1688}, 2, true, shot_chat},
}

save :: proc(s: ^Stage, folder, name: string) {
	gfx.frame(&s.r, s.list)
	pixels := gfx.capture(&s.r)
	defer delete(pixels)
	size := gfx.capture_size(&s.r)
	img: image.Image
	img.width, img.height, img.channels, img.depth = size.x, size.y, 4, 8
	append(&img.pixels, ..pixels)
	defer delete(img.pixels)
	path := strings.concatenate({folder, "/ui_", name, ".png"}, context.temp_allocator)
	if err := png.save_to_file(path, &img); err != nil {
		fmt.eprintln("cannot save", path, err)
		os.exit(1)
	}
	fmt.println("saved", path)
}

main :: proc() {
	folder := os.args[1] if len(os.args) > 1 else "."
	if folder == "bench" {
		bench()
		return
	}
	only := os.args[2] if len(os.args) > 2 else ""
	s := &stage
	if !gfx.init_headless(&s.r, {64, 64}) {
		fmt.eprintln("no device:", s.r.error)
		os.exit(1)
	}
	for shot in SHOTS {
		if only != "" && shot.name != only {
			continue
		}
		gfx.resize(&s.r, shot.size)
		ui.init(&s.c, {.Regular = gfx.font(.Regular), .Medium = gfx.font(.Medium), .Mono = gfx.font(.Mono)})
		s.in_ = {
			size     = {f32(shot.size.x), f32(shot.size.y)} / shot.scale,
			scale    = shot.scale,
			dt       = 1.0 / 60,
			mouse    = {-1e6, -1e6},
			is_touch = shot.touch,
		}
		s.g = {
			wall     = 2.4,
			infill   = 35,
			joint    = 30,
			grid     = true,
			check    = true,
			tab      = 1,
			material = 2,
			at       = {12.5, -4, 20},
			open     = {0 = true, 1 = true, 5 = true},
		}
		for &v, i in s.g.trace {
			x := f32(i) / 240
			v = 3.3 * (1 - math.exp(-x * 6)) + 0.12 * math.sin(x * 60) * math.exp(-x * 4)
			s.g.ripple[i] = 5 + 0.3 * math.sin(x * 40)
		}
		shot.run(s)
		save(s, folder, shot.name)
		ui.text_free(&s.g.name)
		ui.text_free(&s.g.prompt)
		ui.destroy(&s.c)
	}
}
