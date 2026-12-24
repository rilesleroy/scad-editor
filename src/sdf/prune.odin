package sdf

import "core:math"

@(private)
Prune_Scratch :: struct {
	lo:    [dynamic]f32,
	hi:    [dynamic]f32,
	alive: [dynamic]bool,
	remap: [dynamic]u32,
	code:  [dynamic]Instruction,
}

@(private)
prune_scratch_free :: proc(s: ^Prune_Scratch) {
	delete(s.lo)
	delete(s.hi)
	delete(s.alive)
	delete(s.remap)
	delete(s.code)
}

@(private)
Lane_Box :: struct {
	c: [3]f32,
	e: [3]f32,
}

@(private)
lane_box :: #force_inline proc "contextless" (store: [^]f32, index: u32, lane: int) -> (b: Lane_Box) {
	base := store[int(index) * INTERVAL_STRIDE * W + lane:]
	#no_bounds_check for i in 0 ..< 3 {
		b.c[i] = base[i * W]
		b.e[i] = base[(i + 3) * W]
	}
	return
}

@(private)
lane_range :: #force_inline proc "contextless" (store: [^]f32, index: u32, lane: int) -> (lo, hi: f32) {
	base := store[int(index) * INTERVAL_STRIDE * W + lane:]
	return base[0], base[W]
}

@(private)
demand :: #force_inline proc "contextless" (s: ^Prune_Scratch, index: u32, lo, hi: f32) {
	#no_bounds_check if s.alive[index] {
		s.lo[index] = min(s.lo[index], lo)
		s.hi[index] = max(s.hi[index], hi)
	} else {
		s.alive[index] = true
		s.lo[index] = lo
		s.hi[index] = hi
	}
}

@(private)
pick_face :: #force_inline proc "contextless" (b: Lane_Box, axis: int, source: Face_Source, op: ^Op, sub: ^u8) {
	c, e := b.c[axis], b.e[axis]
	if c - e > 0 {
		op^, sub^ = .Face, face_code(source, u8(axis), false)
	} else if c + e < 0 {
		op^, sub^ = .Face, face_code(source, u8(axis), true)
	} else {
		op^, sub^ = .Slab, face_code(source, u8(axis), false) | FACE_BOTH
	}
}

KEEP :: max(u32)

@(private)
prune_program :: proc(code: []Instruction, constants: [^]f32, store: [^]f32, lane: int, margin: f32, s: ^Prune_Scratch, out: ^[dynamic]Instruction, depth := f32(0)) {
	n := len(code)
	if len(s.lo) < n {
		resize(&s.lo, n * 2)
		resize(&s.hi, n * 2)
		resize(&s.alive, n * 2)
		resize(&s.remap, n * 2)
		resize(&s.code, n * 2)
	}
	#no_bounds_check for i in 0 ..< n {
		s.alive[i] = false
	}
	demand(s, u32(n - 1), -depth, 0)
	kept := 0
	#no_bounds_check for i := n - 1; i > 0; i -= 1 {
		if !s.alive[i] {
			continue
		}
		ins := code[i]
		c := constants[ins.c:]
		lo, hi := s.lo[i], s.hi[i]
		alias := KEEP
		#partial switch ins.op {
		case .Mirror:
			b := lane_box(store, ins.a, lane)
			d := b.c[0] * c[0] + b.c[1] * c[1] + b.c[2] * c[2]
			e := b.e[0] * abs(c[0]) + b.e[1] * abs(c[1]) + b.e[2] * abs(c[2])
			if d - e > margin {
				alias = ins.a
			} else if d + e < -margin {
				ins.op = .Reflect
			}
			demand(s, ins.a, 0, 0)
		case .Box:
			b := lane_box(store, ins.a, lane)
			limit := min(0, lo + c[3]) - margin
			qx := abs(b.c[0]) + b.e[0] - c[0]
			qy := abs(b.c[1]) + b.e[1] - c[1]
			qz := abs(b.c[2]) + b.e[2] - c[2]
			if qy < limit && qz < limit {
				pick_face(b, 0, .Box, &ins.op, &ins.sub)
			} else if qx < limit && qz < limit {
				pick_face(b, 1, .Box, &ins.op, &ins.sub)
			} else if qx < limit && qy < limit {
				pick_face(b, 2, .Box, &ins.op, &ins.sub)
			}
			demand(s, ins.a, 0, 0)
		case .Rect2:
			b := lane_box(store, ins.a, lane)
			limit := min(0, lo + c[2]) - margin
			qx := abs(b.c[0]) + b.e[0] - c[0]
			qy := abs(b.c[1]) + b.e[1] - c[1]
			if qy < limit {
				pick_face(b, 0, .Rect, &ins.op, &ins.sub)
			} else if qx < limit {
				pick_face(b, 1, .Rect, &ins.op, &ins.sub)
			}
			demand(s, ins.a, 0, 0)
		case .Cylinder:
			b := lane_box(store, ins.a, lane)
			limit := min(0, lo + c[2]) - margin
			qz := abs(b.c[2]) + b.e[2] - c[1]
			fx, fy := abs(b.c[0]) + b.e[0], abs(b.c[1]) + b.e[1]
			ql := math.sqrt(fx * fx + fy * fy) - c[0]
			if qz < limit {
				ins.op = .Side
			} else if ql < limit {
				pick_face(b, 2, .Cylinder, &ins.op, &ins.sub)
			}
			demand(s, ins.a, 0, 0)
		case .Prism:
			b := lane_box(store, ins.a, lane)
			limit := min(0, lo) - margin
			if abs(b.c[2]) + b.e[2] - c[1] < limit {
				turn := math.round(math.atan2(b.c[0], b.c[1]) * c[4])
				sn, cs := math.sin(turn * c[3]), math.cos(turn * c[3])
				along := b.c[0] * sn + b.c[1] * cs
				across := abs(b.c[0] * cs - b.c[1] * sn)
				r := math.sqrt(b.e[0] * b.e[0] + b.e[1] * b.e[1]) + margin
				hs, hc := math.sin(c[3] * 0.5), math.cos(c[3] * 0.5)
				if along * hs - across * hc > r && across + r < c[2] && abs(turn) < PRISM_TURN {
					ins.op = .Prism_Face
					ins.sub = u8(int(turn) + PRISM_TURN)
				}
			}
			demand(s, ins.a, 0, 0)
		case .Extrude_Cap:
			b := lane_box(store, ins.b, lane)
			_, ahi := lane_range(store, ins.a, lane)
			limit := min(0, lo) - margin
			wz := abs(b.c[2]) + b.e[2] - c[0]
			if wz < limit {
				alias = ins.a
				demand(s, ins.a, lo, hi)
			} else if ahi < limit {
				pick_face(b, 2, .Cap, &ins.op, &ins.sub)
				ins.a = ins.b
				ins.b = 0
				demand(s, ins.a, 0, 0)
			} else {
				demand(s, ins.a, min(lo, 0), hi)
				demand(s, ins.b, 0, 0)
			}
		case .Union:
			k := c[0]
			alo, ahi := lane_range(store, ins.a, lane)
			blo, bhi := lane_range(store, ins.b, lane)
			gap := k + margin
			if blo > hi + gap || blo > ahi + gap || ahi < lo - margin {
				alias = ins.a
				demand(s, ins.a, lo, hi)
			} else if alo > hi + gap || alo > bhi + gap || bhi < lo - margin {
				alias = ins.b
				demand(s, ins.b, lo, hi)
			} else {
				demand(s, ins.a, lo, hi + k)
				demand(s, ins.b, lo, hi + k)
			}
		case .Intersect:
			k := c[0]
			alo, ahi := lane_range(store, ins.a, lane)
			blo, bhi := lane_range(store, ins.b, lane)
			gap := k + margin
			if bhi < lo - gap || bhi < alo - gap || alo > hi + margin {
				alias = ins.a
				demand(s, ins.a, lo, hi)
			} else if ahi < lo - gap || ahi < blo - gap || blo > hi + margin {
				alias = ins.b
				demand(s, ins.b, lo, hi)
			} else {
				demand(s, ins.a, lo - k, hi)
				demand(s, ins.b, lo - k, hi)
			}
		case .Subtract:
			k := c[0]
			alo, ahi := lane_range(store, ins.a, lane)
			nhi, nlo := lane_range(store, ins.b, lane)
			nlo, nhi = -nlo, -nhi
			gap := k + margin
			if nhi < lo - gap || nhi < alo - gap || alo > hi + margin {
				alias = ins.a
				demand(s, ins.a, lo, hi)
			} else if ahi < lo - gap || ahi < nlo - gap || nlo > hi + margin {
				ins.op = .Negate
				ins.sub = 0
				ins.a = ins.b
				ins.b = 0
				demand(s, ins.a, -hi, -lo)
			} else {
				demand(s, ins.a, lo - k, hi)
				demand(s, ins.b, -hi, k - lo)
			}
		case .Offset:
			demand(s, ins.a, lo + c[0], hi + c[0])
		case .Rescale:
			demand(s, ins.a, lo / c[0], hi / c[0])
		case .Negate:
			demand(s, ins.a, -hi, -lo)
		case .Inner:
			demand(s, ins.a, -hi - c[0], -lo - c[0])
		case .Shell:
			alo, ahi := lane_range(store, ins.a, lane)
			half := c[0] * 0.5
			if alo > margin - half {
				alias = ins.a
				demand(s, ins.a, lo, hi)
			} else if ahi < -half - margin {
				ins.op = .Inner
				demand(s, ins.a, -hi - c[0], -lo - c[0])
			} else {
				demand(s, ins.a, min(lo, -hi - c[0]), max(hi, -lo - c[0]))
			}
		case:
			demand(s, ins.a, 0, 0)
		}
		s.code[i] = ins
		s.remap[i] = alias
		kept += 1 if alias == KEEP else 0
	}
	base := len(out)
	resize(out, base + kept + 1)
	w := u32(1)
	#no_bounds_check {
		out[base] = {}
		s.remap[0] = 0
		for i in 1 ..< n {
			if !s.alive[i] {
				continue
			}
			alias := s.remap[i]
			if alias != KEEP {
				s.remap[i] = s.remap[alias]
				continue
			}
			ins := s.code[i]
			ins.a = s.remap[ins.a]
			ins.b = s.remap[ins.b] if op_class[ins.op] == .Binary else 0
			out[base + int(w)] = ins
			s.remap[i] = w
			w += 1
		}
	}
}
