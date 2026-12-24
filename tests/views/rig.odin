package test_views

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import "core:testing"
import "z:core"
import "z:lang"
import "z:tools"
import "z:ui"
import "z:views"

Page :: enum {
	Ast,
	Pcb,
}

Rig :: struct {
	c:      ui.Ctx,
	in_:    core.Input,
	fonts:  [core.Font_Id]core.Font,
	glyphs: []core.Glyph,
	v:      views.State,
	s:      core.Session,
	page:   Page,
	act:    views.Action,
	tool:   string,
	picked: core.Node_Id,
	list:   ^core.Draw_List,
	track:  mem.Tracking_Allocator,
	keep:   mem.Allocator,
}

put_mesh :: proc(id: u64, m: ^core.Mesh) {}

mesh_of :: proc(hash: u64) -> u64 {
	return 0
}

example :: proc($name: string) -> string {
	return #load("../../assets/examples/" + name, string)
}

without_queries :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "check ") && (strings.contains(line, "overlap(") || strings.contains(line, "gap(")) {
			continue
		}
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

rig_make :: proc(text: string, page := Page.Ast, size := core.Vec2{1440, 900}, touch := false) -> ^Rig {
	r := new(Rig)
	r.keep = context.allocator
	r.glyphs = make([]core.Glyph, 0x500 - 32)
	for &x in r.glyphs {
		x.advance = 0.5
		x.size = {0.5, 0.7}
	}
	for &f in r.fonts {
		f = {
			ascent  = 0.8,
			descent = 0.2,
			line    = 1.2,
			first   = 32,
			glyphs  = r.glyphs,
		}
	}
	doc: core.Document
	core.doc_init(&doc)
	diags: [dynamic]core.Diag
	defer delete(diags)
	lang.parse(&doc, without_queries(text), &diags)
	for d in diags {
		delete(d.message)
	}
	tools.session_open(&r.s, doc)
	mem.tracking_allocator_init(&r.track, r.keep)
	context.allocator = mem.tracking_allocator(&r.track)
	ui.init(&r.c, {.Regular = &r.fonts[.Regular], .Medium = &r.fonts[.Medium], .Mono = &r.fonts[.Mono]})
	views.init(&r.v)
	r.in_.size = size
	r.in_.scale = 1
	r.in_.dt = 1.0 / 60
	r.in_.mouse = {-1e6, -1e6}
	r.in_.is_touch = touch
	r.page = page
	return r
}

rig_free :: proc(r: ^Rig) {
	{
		context.allocator = mem.tracking_allocator(&r.track)
		views.free(&r.v)
		ui.destroy(&r.c)
	}
	if len(r.track.allocation_map) > 0 || len(r.track.bad_free_array) > 0 {
		log.errorf("%d leaks, %d bad frees", len(r.track.allocation_map), len(r.track.bad_free_array))
		shown := 0
		for _, entry in r.track.allocation_map {
			if shown < 5 {
				log.error(entry.location, entry.size)
			}
			shown += 1
		}
	}
	mem.tracking_allocator_destroy(&r.track)
	tools.session_free(&r.s)
	delete(r.glyphs)
	free(r)
}

step :: proc(r: ^Rig, n := 1) {
	context.allocator = mem.tracking_allocator(&r.track)
	for _ in 0 ..< n {
		free_all(context.temp_allocator)
		r.in_.time += f64(r.in_.dt)
		ui.begin(&r.c, &r.in_)
		env := views.Env{mesh_of, put_mesh, f32(r.in_.time), r.in_.is_touch}
		rect := core.Vec4{0, 0, r.in_.size.x, r.in_.size.y}
		if r.page == .Ast {
			r.act = views.ast(&r.c, &r.v, &r.s, env, rect)
		} else {
			r.act = views.pcb(&r.c, &r.v, &r.s, env, rect)
		}
		r.list = ui.end(&r.c)
		if r.act.tool != "" {
			r.tool = r.act.tool
			context.allocator = r.keep
			tools.result_free(tools.call(&r.s, r.act.tool, r.act.args))
			context.allocator = mem.tracking_allocator(&r.track)
		} else if r.act.select != core.NONE_NODE {
			r.picked = r.act.select
			clear(&r.s.selection)
			append(&r.s.selection, r.act.select)
		}
		r.in_.pressed = {}
		r.in_.released = {}
		r.in_.keys_pressed = {}
		r.in_.wheel = {}
		r.in_.pinch = 0
		r.in_.text = ""
	}
}

settle :: proc(r: ^Rig, limit := 4000) {
	for i in 0 ..< limit {
		step(r)
		if i > 90 && !ui.animating(&r.c) {
			return
		}
	}
}

click :: proc(r: ^Rig, at: core.Vec2) {
	r.in_.mouse = at
	step(r, 2)
	r.in_.pressed = {.Left}
	r.in_.down = {.Left}
	step(r)
	r.in_.released = {.Left}
	r.in_.down = {}
	step(r)
}

call :: proc(t: ^testing.T, r: ^Rig, name: string, args: ..core.Arg, loc := #caller_location) {
	done := tools.call(&r.s, name, args)
	testing.expect(t, done.ok, done.message, loc = loc)
	tools.result_free(done)
}

big_model :: proc(parts: int, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< parts {
		fmt.sbprintf(&b, "part p%d(at=[%d, %d, 0]) {{\n\tsubtract {{\n\t\tbox([20, 20, 10], r=2)\n\t\tunion {{\n\t\t\tsphere(r=4)\n\t\t\tcylinder(r=2, h=20)\n\t\t\tcylinder(r=3, h=8)\n\t\t}}\n\t}}\n\tbox([4, 4, 4])\n\tsphere(r=3)\n}}\n", i, i % 25 * 30, i / 25 * 30)
	}
	return strings.to_string(b)
}

has_arg :: proc(args: []core.Arg, name, want: string) -> bool {
	got, ok := core.arg_get(args, name)
	if !ok {
		return false
	}
	text, is_text := got.(string)
	return is_text && text == want
}

expect_apart :: proc(t: ^testing.T, r: ^Rig, loc := #caller_location) {
	cards := r.v.graph.cards[:]
	hits := 0
	for a, i in cards {
		for b in cards[i + 1:] {
			if a.rect.x < b.rect.x + b.rect.z && b.rect.x < a.rect.x + a.rect.z && a.rect.y < b.rect.y + b.rect.w && b.rect.y < a.rect.y + a.rect.w {
				hits += 1
			}
		}
	}
	testing.expectf(t, hits == 0, "%d overlapping card pairs of %d", hits, len(cards), loc = loc)
}
