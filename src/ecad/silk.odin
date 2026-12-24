package ecad

import "core:math"
import "core:slice"
import "z:core"

SILK_WIDTH :: f32(0.12)
SILK_GAP :: f32(0.16)

@(private)
silk_clipped :: proc(out: ^[dynamic]Stroke, a, b: core.Vec2, pads: []core.Pad, side: core.Side, node: core.Node_Id) {
	d := b - a
	length := math.sqrt(d.x * d.x + d.y * d.y)
	if length < 0.05 {
		return
	}
	cut: [128][2]f32
	n := 0
	for &p in pads {
		if n == len(cut) {
			return
		}
		s := shape_pad(&p)
		s.h += s.r + SILK_GAP
		t0, t1 := f32(0), f32(1)
		hit := true
		rel := a - s.c
		v := core.Vec2{-s.u.y, s.u.x}
		for axis in 0 ..< 2 {
			u := s.u if axis == 0 else v
			h := s.h[axis]
			o := rel.x * u.x + rel.y * u.y
			w := d.x * u.x + d.y * u.y
			if abs(w) < 1e-7 {
				hit &&= abs(o) < h
				continue
			}
			x0, x1 := (-h - o) / w, (h - o) / w
			t0 = max(t0, min(x0, x1))
			t1 = min(t1, max(x0, x1))
		}
		if hit && t0 < t1 {
			cut[n] = {t0, t1}
			n += 1
		}
	}
	slice.sort_by(cut[:n], proc(x, y: [2]f32) -> bool {return x[0] < y[0]})
	at := f32(0)
	for i in 0 ..= n {
		stop := cut[i][0] if i < n else 1
		if (stop - at) * length > 0.15 {
			append(out, Stroke{a + d * at, a + d * stop, SILK_WIDTH, side, node})
		}
		if i < n {
			at = max(at, cut[i][1])
		}
	}
}

silk_strokes :: proc(b: ^core.Board_Out, allocator := context.temp_allocator) -> []Stroke {
	out := make([dynamic]Stroke, 0, len(b.comps) * 24, allocator)
	bounds := loops_bounds(outline_loops(b)) if b.custom_outline else Rect{-board_size(b) / 2, board_size(b) / 2}
	courts := make([]Rect, len(b.comps), context.temp_allocator)
	for c, i in b.comps {
		courts[i] = {c.court[0], c.court[1]}
	}
	grid := grid_build(courts)
	labels := make([dynamic]Rect, 0, len(b.comps), context.temp_allocator)
	sides := make([dynamic]core.Side, 0, len(b.comps), context.temp_allocator)
	for &c, ci in b.comps {
		if c.pad_count == 0 || c.first_pad + c.pad_count > len(b.pads) {
			continue
		}
		spec, err := make_spec(c.footprint, c.pins, comp_kind(&c), c.height)
		if err.code != "" {
			continue
		}
		pads := b.pads[c.first_pad:c.first_pad + c.pad_count]
		co, si := math.cos(finite(c.rot)), math.sin(finite(c.rot))
		half := spec.body / 2 + 0.1
		corner: [4]core.Vec2
		for k in 0 ..< 4 {
			s := core.Vec2{1 if k == 1 || k == 2 else -1, 1 if k >= 2 else -1}
			corner[k] = place(&c, spec.body_at + s * half, co, si)
		}
		if spec.family == .Led_Round {
			r := half.x
			center := place(&c, {}, co, si)
			last := center + {r, 0}
			for k in 1 ..= 24 {
				angle := f32(k) * math.TAU / 24
				next := center + core.Vec2{math.cos(angle), math.sin(angle)} * r
				append(&out, Stroke{last, next, SILK_WIDTH, c.side, c.node})
				last = next
			}
		} else {
			for k in 0 ..< 4 {
				silk_clipped(&out, corner[k], corner[(k + 1) % 4], pads, c.side, c.node)
			}
		}
		polar := spec.style == .Led || spec.style == .Diode
		if spec.pins > 2 || polar || spec.family == .Electrolytic || spec.drill > 0 {
			p := &pads[0]
			away := p.at - place(&c, spec.body_at, co, si)
			ux := core.Vec2{co, si}
			uy := core.Vec2{-si, co}
			ex, ey := away.x * ux.x + away.y * ux.y, away.x * uy.x + away.y * uy.y
			along_x := abs(ex) / max(spec.body.x, 1e-3) >= abs(ey) / max(spec.body.y, 1e-3)
			if polar && spec.drill == 0 {
				dir := ux * (1 if ex >= 0 else -1)
				mid := p.at + dir * (p.size.x / 2 + SILK_GAP + 0.04)
				append(&out, Stroke{mid - uy * p.size.y * 0.5, mid + uy * p.size.y * 0.5, SILK_WIDTH * 1.4, c.side, c.node})
			} else {
				dir := ux * (1 if ex >= 0 else -1) if along_x else uy * (1 if ey >= 0 else -1)
				reach := (p.size.x if along_x else p.size.y) / 2
				if spec.drill > 0 {
					reach = max(reach, (spec.body.x if along_x else spec.body.y) / 2 + 0.1 - (abs(ex) if along_x else abs(ey)))
				}
				dot := p.at + dir * (reach + 0.35)
				append(&out, Stroke{dot, dot, 0.3, c.side, c.node})
			}
		}
		if c.name == "" {
			continue
		}
		size := f32(0.8) if spec.body.x * spec.body.y < 30 else 1
		w, h := text_width(c.name, size), size
		court := courts[ci]
		middle := (court.min + court.max) / 2
		best := core.Vec2{middle.x, court.max.y + h / 2 + 0.2}
		for spot in ([4]core.Vec2{best, {middle.x, court.min.y - h / 2 - 0.2}, {court.max.x + w / 2 + 0.25, middle.y}, {court.min.x - w / 2 - 0.25, middle.y}}) {
			r := Rect{spot - {w / 2 + 0.05, h / 2 + 0.05}, spot + {w / 2 + 0.05, h / 2 + 0.05}}
			if r.min.x < bounds.min.x || r.min.y < bounds.min.y || r.max.x > bounds.max.x || r.max.y > bounds.max.y {
				continue
			}
			blocked := false
			x0, y0 := grid_cell(&grid, r.min)
			x1, y1 := grid_cell(&grid, r.max)
			for y in y0 ..= y1 {
				for x in x0 ..= x1 {
					k := y * grid.nx + x
					for at in grid.start[k] ..< grid.start[k + 1] {
						j := grid.items[at]
						blocked ||= int(j) != ci && b.comps[j].side == c.side && rect_overlap(r, courts[j])
					}
				}
			}
			if !blocked && len(labels) < 1000 {
				for l, j in labels {
					if sides[j] == c.side && rect_overlap(r, l) {
						blocked = true
						break
					}
				}
			}
			if !blocked {
				best = spot
				break
			}
		}
		append(&labels, Rect{best - {w / 2, h / 2}, best + {w / 2, h / 2}})
		append(&sides, c.side)
		text_strokes(&out, c.name, best, size, c.side, c.node)
	}
	return out[:]
}
