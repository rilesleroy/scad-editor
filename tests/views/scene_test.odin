package test_views

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import "z:core"
import "z:lang"
import "z:tools"
import "z:views"

@(test)
exploded_offsets_grow_from_zero :: proc(t: ^testing.T) {
	texts := [?]string{example("rover.z"), example("board.z"), example("enclosure.z"), example("arm.z")}
	for text in texts {
		r := rig_make(text)
		defer rig_free(r)
		r.v.tab = 2
		step(r, 4)
		b := &r.v.burst
		testing.expect(t, len(b.pieces) > 1)
		moving := 0
		for &p in b.pieces {
			testing.expect_value(t, views.burst_offset(&p, 0), core.Vec3{})
			last := f32(0)
			for i in 1 ..= 20 {
				far := linalg.length(views.burst_offset(&p, f32(i) / 20))
				testing.expect(t, far >= last && !math.is_nan(far))
				last = far
			}
			moving += 1 if last > 0 else 0
		}
		testing.expect(t, moving >= len(b.pieces) - 1)
		for a, i in b.pieces {
			for q in b.pieces[i + 1:] {
				if a.comp || q.comp {
					continue
				}
				lo := linalg.max(a.box.min + a.push, q.box.min + q.push)
				hi := linalg.min(a.box.max + a.push, q.box.max + q.push)
				testing.expectf(t, lo.x >= hi.x || lo.y >= hi.y || lo.z >= hi.z, "%v and %v still overlap", r.s.doc.nodes[a.node].name, r.s.doc.nodes[q.node].name)
			}
		}
	}
}

@(test)
drilling_down_and_back :: proc(t: ^testing.T) {
	r := rig_make(example("rover.z"))
	defer rig_free(r)
	r.v.tab = 2
	step(r, 4)
	chassis := core.find_named(&r.s.doc, "chassis")
	top := len(r.v.burst.pieces)
	testing.expect(t, views.burst_enter(&r.v, chassis))
	step(r, 4)
	testing.expect(t, len(r.v.burst.pieces) > 1 && len(r.v.burst.pieces) != top)
	testing.expect(t, views.burst_enter(&r.v, core.ROOT))
	step(r, 4)
	testing.expect_value(t, len(r.v.burst.pieces), top)
	testing.expect(t, !views.burst_enter(&r.v, core.Node_Id(999999)))
}

@(test)
board_hits :: proc(t: ^testing.T) {
	r := rig_make(example("board.z"), .Pcb)
	defer rig_free(r)
	step(r, 4)
	b := &r.s.scene.boards[0]
	all := u32(0xffff)
	for &q, i in b.pads {
		top := q.side == .Top
		hit := views.pcb_hit(b, q.at, all, true, top)
		testing.expect_value(t, hit.pad, i)
		testing.expect_value(t, hit.net, q.net)
		testing.expect_value(t, hit.comp, q.comp)
	}
	traces := 0
	for &q in b.traces {
		if len(q.path) < 2 {
			continue
		}
		mid := (q.path[0] + q.path[1]) * 0.5
		hit := views.pcb_hit(b, mid, 1 << u32(q.layer), false, q.layer == 0)
		testing.expect_value(t, hit.net, q.net)
		traces += 1 if hit.kind == .Trace else 0
		none := views.pcb_hit(b, mid, 0, false, q.layer == 0)
		testing.expect(t, none.kind != .Trace && none.kind != .Zone)
	}
	testing.expect(t, traces > 5)
	off := views.pcb_hit(b, {1000, 1000}, all, true, true)
	testing.expect_value(t, off.comp, -1)
	testing.expect_value(t, off.net, -1)
	testing.expect_value(t, off.node, core.NONE_NODE)
}

@(test)
empty_state_adds_a_board :: proc(t: ^testing.T) {
	r := rig_make("part a {\n\tbox([10, 10, 10])\n}\n", .Pcb)
	defer rig_free(r)
	settle(r)
	found := false
	scan: for y := f32(300); y < 620; y += 12 {
		for x := f32(480); x < 960; x += 40 {
			click(r, {x, y})
			if r.tool != "" {
				found = true
				break scan
			}
		}
	}
	testing.expect(t, found)
	testing.expect_value(t, r.tool, "add_board")
	testing.expect_value(t, len(r.s.scene.boards), 1)
	settle(r)
}

@(test)
steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	texts := [?]string{example("rover.z"), example("board.z"), example("enclosure.z")}
	for text in texts {
		for page in Page {
			r := rig_make(text, page)
			defer rig_free(r)
			r.in_.mouse = {500, 400}
			for tab in 0 ..< 3 {
				r.v.tab = tab
				r.v.pcb.flat = tab == 1
				settle(r)
				step(r, 30)
				before := r.track.total_allocation_count
				step(r, 60)
				testing.expectf(t, r.track.total_allocation_count == before, "%v tab %d made %d allocations", page, tab, r.track.total_allocation_count - before)
				if page == .Pcb && tab == 1 {
					break
				}
			}
		}
	}
}

@(test)
switching_documents :: proc(t: ^testing.T) {
	r := rig_make(example("board.z"))
	defer rig_free(r)
	for text in ([?]string{example("board.z"), "", example("rover.z"), example("enclosure.z")}) {
		doc: core.Document
		core.doc_init(&doc)
		diags: [dynamic]core.Diag
		defer delete(diags)
		lang.parse(&doc, without_queries(text), &diags)
		for d in diags {
			delete(d.message)
		}
		tools.session_open(&r.s, doc)
		for page in Page {
			r.page = page
			for tab in 0 ..< 3 {
				r.v.tab = tab
				step(r, 8)
			}
		}
	}
	testing.expect(t, len(r.v.tree.items) > 20)
}

@(test)
odd_scenes_stay_calm :: proc(t: ^testing.T) {
	texts := [?]string {
		"",
		"part",
		"part a {",
		"}}}}((((",
		"part a {\n\tbox([0, 0, 0])\n}\n",
		"part a {\n\tsphere(r=-4)\n\tbox([1e30, 1, 1])\n}\n",
		"part a {\n\tsphere(r=0/0)\n}\n",
		"board b([0, 0]) {\n}\n",
		"board b([20, 20]) {\n\tcomp X(\"nothing\", at=[1e9, 0])\n}\n",
		"for i = 0 to 3 {\n}\n",
		"joint j(revolute, a=x, b=y)\n",
	}
	sizes := [?]core.Vec2{{1440, 900}, {390, 844}, {40, 30}, {1, 1}}
	for text in texts {
		for size in sizes {
			for page in Page {
				r := rig_make(text, page, size, size.x == 390)
				defer rig_free(r)
				r.in_.mouse = size * 0.5
				for tab in 0 ..< 3 {
					r.v.tab = tab
					step(r, 6)
					r.in_.wheel = {0, 40}
					step(r, 2)
				}
			}
		}
	}
}

@(test)
broken_scene_references :: proc(t: ^testing.T) {
	r := rig_make(example("board.z"))
	defer rig_free(r)
	r.v.shots.budget = 1e9
	step(r)
	b := &r.s.scene.boards[0]
	pads, comps := b.pads, b.comps
	saved_net, saved_comp := pads[0].net, pads[0].comp
	saved_first, saved_count := comps[0].first_pad, comps[0].pad_count
	pads[0].net = 9999
	pads[0].comp = -7
	comps[0].first_pad = 100000
	comps[0].pad_count = -3
	append(&r.s.selection, core.Node_Id(1 << 30))
	for page in Page {
		r.page = page
		for tab in 0 ..< 3 {
			r.v.tab = tab
			r.v.tree.scene = nil
			r.v.pcb.built = false
			step(r, 5)
		}
	}
	pads[0].net, pads[0].comp = saved_net, saved_comp
	comps[0].first_pad, comps[0].pad_count = saved_first, saved_count
	scene := r.s.scene
	r.s.scene = nil
	for page in Page {
		r.page = page
		for tab in 0 ..< 3 {
			r.v.tab = tab
			step(r, 3)
		}
	}
	r.s.scene = scene
	step(r, 3)
}

@(test)
phone_layout_fits :: proc(t: ^testing.T) {
	for page in Page {
		r := rig_make(example("board.z"), page, {390, 844}, true)
		defer rig_free(r)
		for tab in 0 ..< 3 {
			r.v.tab = tab
			step(r, 30)
			for &b in r.c.boxes {
				if .Hit in b.flags && b.vis.z > 0 {
					testing.expect(t, b.vis.x >= -1 && b.vis.x + b.vis.z <= 391)
				}
			}
		}
	}
}

any_of :: proc(list: []$T) -> ^T {
	return &list[rand.int_max(len(list))]
}

@(test)
random_damage :: proc(t: ^testing.T) {
	bad := [?]int{-1, -3, -100000, 7, 9999, 1 << 40, min(int), max(int)}
	for round in 0 ..< 48 {
		rand.reset(u64(round) + 1)
		r := rig_make(example("enclosure.z") if round % 3 == 0 else example("board.z"))
		defer rig_free(r)
		r.v.shots.budget = 1e9
		s := r.s.scene
		b := &s.boards[0]
		for _ in 0 ..< 6 {
			x := rand.choice(bad[:])
			switch rand.int_max(8) {
			case 0:
				any_of(b.comps[:]).first_pad = clamp(x, 0, 1 << 40)
			case 1:
				q := any_of(b.comps[:])
				q.first_pad = 100000
				q.pad_count = clamp(x, -3, 1 << 40)
			case 2:
				any_of(b.pads[:]).net = x
			case 3:
				any_of(b.pads[:]).comp = x
			case 4:
				any_of(b.traces[:]).net = x
			case 5:
				any_of(s.parts[:]).board = x
			case 6:
				any_of(s.parts[:]).joint = x
			case 7:
				if len(s.joints) > 0 {
					any_of(s.joints[:]).parent = x
				}
			}
		}
		for page in Page {
			r.page = page
			for tab in 0 ..< 3 {
				r.v.tab = tab
				r.v.pcb.flat = tab == 1
				r.v.pcb.panel = tab + round % 2
				r.in_.mouse = {rand.float32() * 1440, rand.float32() * 900}
				step(r, 3)
				if len(b.comps) > 0 {
					clear(&r.s.selection)
					append(&r.s.selection, rand.choice(b.comps[:]).node)
				}
				step(r, 2)
			}
		}
	}
}
