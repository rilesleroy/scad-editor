package main

import "core:fmt"
import "core:slice"
import "core:time"
import "z:core"
import "z:gfx"
import "z:ui"

BENCH_FRAMES :: #config(BENCH_FRAMES, 2000)

Bench :: struct {
	on:     [100]bool,
	value:  [100]f32,
	count:  [100]f32,
	shift:  bool,
}

bench_build :: proc(c: ^ui.Ctx, b: ^Bench) {
	if ui.row(c, {w = ui.FILL, h = ui.FILL, gap = 6, line_gap = 4, wrap = true, pad = ui.all(8)}) {
		if b.shift {
			ui.button(c, "Inserted", .Primary)
		}
		for i in 0 ..< 100 {
			ui.push_id(c, i)
			ui.button(c, "Export", w = ui.px(82))
			ui.toggle(c, "Grid", &b.on[i], w = ui.px(82))
			ui.slider(c, "Wall", &b.value[i], 1, 6, 0.1, w = ui.px(82))
			ui.number(c, "X", &b.count[i], 0.1, w = ui.px(82))
			ui.label(c, "Clearance", .Muted)
			ui.pop_id(c)
		}
	}
}

bench :: proc() {
	c := new(ui.Ctx)
	defer free(c)
	ui.init(c, {.Regular = gfx.font(.Regular), .Medium = gfx.font(.Medium), .Mono = gfx.font(.Mono)})
	defer ui.destroy(c)
	b := new(Bench)
	defer free(b)
	in_ := core.Input {
		size  = {1920, 1200},
		scale = 1,
		dt    = 1.0 / 60,
		mouse = {700, 400},
	}
	for mode in 0 ..< 2 {
		times := make([]f64, BENCH_FRAMES)
		defer delete(times)
		prims := 0
		for i in 0 ..< BENCH_FRAMES {
			in_.time += 1.0 / 60
			if mode == 1 && i % 10 == 0 {
				b.shift = !b.shift
			}
			start := time.tick_now()
			ui.begin(c, &in_)
			bench_build(c, b)
			list := ui.end(c)
			times[i] = time.duration_milliseconds(time.tick_since(start))
			prims = len(list.prims[.Base]) + len(list.prims[.Overlay])
		}
		slice.sort(times)
		fmt.printfln(
			"%s: 500 widgets, %d boxes, %d prims, best %.3f ms, median %.3f ms, p95 %.3f ms",
			"everything moving" if mode == 1 else "still",
			len(c.boxes),
			prims,
			times[0],
			times[BENCH_FRAMES / 2],
			times[BENCH_FRAMES * 95 / 100],
		)
	}
}
