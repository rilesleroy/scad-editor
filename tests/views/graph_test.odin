package test_views

import "core:fmt"
import "core:log"
import "core:math"
import "core:slice"
import "core:testing"
import "z:core"
import "z:views"

@(test)
layout_is_deterministic_and_apart :: proc(t: ^testing.T) {
	texts := [?]string{example("rover.z"), example("board.z"), example("enclosure.z"), example("arm.z"), example("gripper.z"), example("bracket.z")}
	for text in texts {
		a, b := rig_make(text), rig_make(text)
		defer rig_free(a)
		defer rig_free(b)
		step(a, 3)
		step(b, 3)
		testing.expect(t, len(a.v.graph.cards) > 3)
		expect_apart(t, a)
		testing.expect_value(t, len(a.v.graph.cards), len(b.v.graph.cards))
		for card, i in a.v.graph.cards {
			testing.expect_value(t, card.rect, b.v.graph.cards[i].rect)
		}
		views.fold_all(&a.v.tree, true)
		step(a, 3)
		expect_apart(t, a)
		first := slice.clone(a.v.graph.cards[:])
		defer delete(first)
		views.fold_all(&a.v.tree, false)
		step(a, 3)
		expect_apart(t, a)
		views.fold_all(&a.v.tree, true)
		step(a, 3)
		testing.expect_value(t, len(first), len(a.v.graph.cards))
		for card, i in a.v.graph.cards {
			testing.expect_value(t, card.rect, first[i].rect)
		}
	}
}

@(test)
five_thousand_nodes :: proc(t: ^testing.T) {
	text := big_model(560)
	defer delete(text)
	r := rig_make(text)
	defer rig_free(r)
	testing.expectf(t, len(r.v.tree.items) == 0, "tree starts empty")
	start := cpu_ms()
	step(r)
	first := (cpu_ms() - start)
	testing.expectf(t, len(r.v.tree.items) >= 5000, "%d items", len(r.v.tree.items))
	views.fold_all(&r.v.tree, true)
	start = cpu_ms()
	step(r)
	open := (cpu_ms() - start)
	expect_apart(t, r)
	testing.expect(t, len(r.v.graph.cards) >= 5000)
	step(r, 60)
	r.v.shots.budget = 0
	step(r, 2)
	worst, total: f64
	for i in 0 ..< 60 {
		r.v.graph.at.to.x += f32(i % 5) * 10
		start = cpu_ms()
		step(r)
		took := (cpu_ms() - start)
		worst = max(worst, took)
		total += took
	}
	log.infof("%d items, %d cards, first %.2f ms, unfold and layout %.2f ms, frame mean %.2f worst %.2f ms, drawn %d, thread time", len(r.v.tree.items), len(r.v.graph.cards), first, open, total / 60, worst, r.v.graph.drawn)
	views.graph_frame(&r.v.graph, r.v.graph.bounds)
	step(r, 90)
	start = cpu_ms()
	step(r, 30)
	log.infof("zoomed out mean %.2f ms, drawn %d", (cpu_ms() - start) / 30, r.v.graph.drawn)
	for tab in 1 ..= 2 {
		r.v.tab = tab
		step(r, 30)
		start = cpu_ms()
		step(r, 60)
		log.infof("tab %d mean %.2f ms", tab, (cpu_ms() - start) / 60)
	}
	when !ODIN_DEBUG {
		testing.expectf(t, total / 60 < 16, "mean frame %.2f ms of thread time", total / 60)
	}
}

@(test)
hit_testing_follows_zoom :: proc(t: ^testing.T) {
	r := rig_make(example("rover.z"))
	defer rig_free(r)
	step(r, 40)
	g := &r.v.graph
	for zoom in ([?]f32{-1.6, -0.7, 0, 0.8}) {
		g.zoom.x, g.zoom.to, g.zoom.v = zoom, zoom, 0
		for i in 0 ..< len(g.cards) {
			q := views.card_rect(g, i32(i))
			mid := views.to_screen(g, {q.x + q.z * 0.5, q.y + q.w * 0.5})
			card, fold := views.graph_hit(&r.v, mid)
			testing.expect_value(t, card, i32(i))
			testing.expect(t, !fold)
			back := views.to_world(g, mid)
			testing.expect(t, abs(back.x - q.x - q.z * 0.5) < 0.1 && abs(back.y - q.y - q.w * 0.5) < 0.1)
		}
		far := views.to_screen(g, {g.bounds.x - 400, g.bounds.y - 400})
		card, _ := views.graph_hit(&r.v, far)
		testing.expect_value(t, card, i32(-1))
	}
}

@(test)
click_selects_the_card :: proc(t: ^testing.T) {
	r := rig_make(example("rover.z"))
	defer rig_free(r)
	settle(r)
	g := &r.v.graph
	want := core.find_named(&r.s.doc, "deck")
	for &card, i in g.cards {
		if r.v.tree.items[card.item].node == want {
			q := views.card_rect(g, i32(i))
			click(r, views.to_screen(g, {q.x + q.z * 0.5, q.y + q.w * 0.5}) + {0, graph_top(r)})
		}
	}
	testing.expect_value(t, r.picked, want)
}

graph_top :: proc(r: ^Rig) -> f32 {
	return r.in_.size.y - r.v.graph.size.y
}

@(test)
folds_survive_edits :: proc(t: ^testing.T) {
	r := rig_make(example("rover.z"))
	defer rig_free(r)
	step(r, 4)
	tree := &r.v.tree
	chassis := views.item_of(tree, core.find_named(&r.s.doc, "chassis"))
	mast := views.item_of(tree, core.find_named(&r.s.doc, "mast"))
	views.set_open(tree, chassis, false)
	views.set_open(tree, mast, true)
	step(r, 2)
	count := len(tree.items)
	call(t, r, "add_shape", {"shape", "sphere"})
	call(t, r, "move_node", {"target", "mast"}, {"parent", "model"}, {"before", "chassis"})
	step(r, 2)
	testing.expect(t, len(tree.items) > count)
	testing.expect(t, !views.is_open(tree, views.item_of(tree, core.find_named(&r.s.doc, "chassis"))))
	testing.expect(t, views.is_open(tree, views.item_of(tree, core.find_named(&r.s.doc, "mast"))))
	call(t, r, "undo")
	step(r, 2)
	testing.expect(t, !views.is_open(tree, views.item_of(tree, core.find_named(&r.s.doc, "chassis"))))
}

@(test)
reparent_emits_move_node :: proc(t: ^testing.T) {
	r := rig_make(example("rover.z"))
	defer rig_free(r)
	step(r, 2)
	tree := &r.v.tree
	deck := core.find_named(&r.s.doc, "deck")
	mast := core.find_named(&r.s.doc, "mast")
	a, b := views.item_of(tree, mast), views.item_of(tree, deck)
	act: views.Action
	parent, before, ok := views.drop_place(tree, a, b, .Before)
	testing.expect(t, ok)
	testing.expect_value(t, parent, core.ROOT)
	testing.expect_value(t, before, deck)
	views.move_action(&r.v, &act, mast, parent, before)
	testing.expect_value(t, act.tool, "move_node")
	testing.expect(t, has_arg(act.args, "target", fmt.tprintf("#%d", mast)))
	testing.expect(t, has_arg(act.args, "parent", "model"))
	testing.expect(t, has_arg(act.args, "before", fmt.tprintf("#%d", deck)))
	parent, before, ok = views.drop_place(tree, a, b, .Into)
	testing.expect(t, ok)
	testing.expect_value(t, parent, deck)
	testing.expect_value(t, before, core.NONE_NODE)
	_, _, ok = views.drop_place(tree, b, tree.items[b].first, .Into)
	testing.expect(t, !ok, "a node cannot move inside itself")
	_, _, ok = views.drop_place(tree, a, a, .Before)
	testing.expect(t, !ok)
	_, _, ok = views.drop_place(tree, -1, b, .Into)
	testing.expect(t, !ok)
}

@(test)
dragging_a_row_calls_the_tool :: proc(t: ^testing.T) {
	r := rig_make("part a {\n\tbox([10, 10, 10])\n}\npart b {\n\tsphere(r=4)\n}\npart c {\n\tsphere(r=2)\n}\n")
	defer rig_free(r)
	r.v.tab = 1
	step(r, 4)
	views.fold_all(&r.v.tree, false)
	settle(r)
	r.in_.mouse = {120, 106 + 52}
	step(r, 2)
	r.in_.pressed = {.Left}
	r.in_.down = {.Left}
	step(r)
	for _ in 0 ..< 12 {
		r.in_.mouse.y -= 5
		step(r)
	}
	r.in_.mouse.y = 97
	step(r, 2)
	testing.expect(t, r.v.outline.dragging != core.NONE_NODE)
	r.in_.released = {.Left}
	r.in_.down = {}
	step(r)
	step(r, 3)
	testing.expect_value(t, r.tool, "move_node")
	testing.expect_value(t, r.v.tree.items[0].title, "c")
	testing.expect_value(t, r.v.outline.dragging, core.NONE_NODE)
}

@(test)
every_card_shows_its_name :: proc(t: ^testing.T) {
	texts := [?]string{example("rover.z"), example("board.z"), example("enclosure.z"), example("arm.z")}
	for text in texts {
		r := rig_make(text)
		defer rig_free(r)
		step(r, 40)
		g := &r.v.graph
		for zoom in ([?]f32{0.3, 0.36, 0.46, 0.7, 1}) {
			g.zoom.x, g.zoom.to, g.zoom.v = math.ln(zoom), math.ln(zoom), 0
			for i in 0 ..< len(g.cards) {
				q := views.card_rect(g, i32(i))
				g.at.x = {q.x + q.z * 0.5, q.y + q.w * 0.5}
				g.at.to = g.at.x
				step(r)
				a := views.to_screen(g, {q.x, q.y}) + {0, graph_top(r)}
				z := views.to_screen(g, {q.x + q.z, q.y + q.w}) + {0, graph_top(r)}
				seen := 0
				for &p in r.list.prims[.Base] {
					if p.kind == .Glyph && p.rect.x >= a.x && p.rect.x < z.x && p.rect.y >= a.y - 2 && p.rect.y < z.y {
						seen += 1
					}
				}
				title := r.v.tree.items[g.cards[i].item].title
				testing.expectf(t, seen >= min(2, len(title)), "%s has %d letters at zoom %.2f", title, seen, zoom)
			}
		}
	}
}
