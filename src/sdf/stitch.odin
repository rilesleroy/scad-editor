package sdf

import "base:intrinsics"
import "z:core"

SLOT_SHIFT :: 28
SLOT_MASK :: u32(1 << SLOT_SHIFT - 1)
MISSING :: max(u32)

@(private)
around_step := [3][4][3]int {
	{{0, -1, -1}, {0, 0, -1}, {0, 0, 0}, {0, -1, 0}},
	{{-1, 0, -1}, {-1, 0, 0}, {0, 0, 0}, {0, 0, -1}},
	{{-1, -1, 0}, {0, -1, 0}, {0, 0, 0}, {-1, 0, 0}},
}

@(private)
around_edge := [3][4]int{{3, 2, 0, 1}, {7, 5, 4, 6}, {11, 10, 8, 9}}

@(private)
Corner :: struct {
	brick: ^Brick,
	slot:  u32,
	cell:  int,
	ref:   u32,
}

@(private)
corner_at :: #force_inline proc "contextless" (near: ^[8]^Brick, x, y, z, edge: int) -> (c: Corner) {
	#no_bounds_check {
		k := int(x < 0) | int(y < 0) << 1 | int(z < 0) << 2
		b := near[k]
		c.ref = MISSING
		if b == nil {
			return
		}
		c.brick = b
		c.slot = u32(k) << SLOT_SHIFT
		if b.state == .Flat {
			c.ref = c.slot
			c.cell = -1
			return
		}
		if b.state != .Full {
			return
		}
		c.cell = ((z & 7) * CELLS + (y & 7)) * CELLS + (x & 7)
		r := b.refs[c.cell]
		if r & FAN_FLAG != 0 {
			c.ref = c.slot | u32(b.fans[r & ~FAN_FLAG].edge[edge])
		} else {
			c.ref = c.slot | u32(r)
			c.cell = -1
		}
	}
	return
}

@(private)
corner_mid :: #force_inline proc "contextless" (c: ^Corner, axis, edge: int) -> u32 {
	#no_bounds_check {
		if c.cell < 0 {
			return MISSING
		}
		fan := &c.brick.fans[c.brick.refs[c.cell] & ~FAN_FLAG]
		m := fan.mid[axis][edge]
		return MISSING if m == 0 else c.slot | u32(m)
	}
}

@(private)
position_of :: #force_inline proc "contextless" (near: ^[8]^Brick, v: u32) -> core.Vec3 {
	#no_bounds_check return near[v >> SLOT_SHIFT].vertices[v & SLOT_MASK].pos
}

@(private)
cross3 :: #force_inline proc "contextless" (a, b: core.Vec3) -> core.Vec3 {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private)
dot3 :: #force_inline proc "contextless" (a, b: core.Vec3) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private)
normal_of :: #force_inline proc "contextless" (near: ^[8]^Brick, v: u32) -> core.Vec3 {
	#no_bounds_check return near[v >> SLOT_SHIFT].vertices[v & SLOT_MASK].normal
}

@(private)
split_other_way :: #force_inline proc "contextless" (near: ^[8]^Brick, a, b, c, d: u32, flip: bool) -> bool {
	pa, pb, pc, pd := position_of(near, a), position_of(near, b), position_of(near, c), position_of(near, d)
	ab, ac, ad := pb - pa, pc - pa, pd - pa
	bc, bd := pc - pb, pd - pb
	n1, n2 := cross3(ab, ac), cross3(ac, ad)
	m1, m2 := cross3(ab, ad), cross3(bc, bd)
	s1, s2 := dot3(n1, n2), dot3(m1, m2)
	l1, l2 := dot3(n1, n1) * dot3(n2, n2), dot3(m1, m1) * dot3(m2, m2)
	q1 := s1 * abs(s1) * l2
	q2 := s2 * abs(s2) * l1
	slack := abs(l1 * l2) * 1e-3
	if s1 <= 0 || s2 <= 0 || min(q1, q2) < 0.9 * abs(l1 * l2) {
		out := normal_of(near, a) + normal_of(near, b) + normal_of(near, c) + normal_of(near, d)
		if flip {
			out = -out
		}
		w1, w2 := min(dot3(n1, out), dot3(n2, out)), min(dot3(m1, out), dot3(m2, out))
		if (w1 > 0) != (w2 > 0) {
			return w2 > 0
		}
		if w1 <= 0 {
			return w2 > w1
		}
	}
	if abs(q1 - q2) <= slack {
		return dot3(bd, bd) < dot3(ac, ac) * 0.999
	}
	return q2 > q1
}

@(private)
push_triangle :: #force_inline proc "contextless" (out: [^]u32, n: int, a, b, c: u32, flip: bool) -> int {
	#no_bounds_check {
		out[n] = a
		out[n + 1] = c if flip else b
		out[n + 2] = b if flip else c
	}
	return n + 3
}

@(private)
beside :: #force_inline proc "contextless" (a, b: u8) -> bool {
	return ((a << 1 | a >> 3 | a >> 1 | a << 3) & 15) & b != 0
}

@(private)
push_ring :: proc "contextless" (near: ^[8]^Brick, ring: ^[8]u32, cells: ^[8]u8, count, usual: int, out: [^]u32, from: int, flip: bool) -> int {
	#no_bounds_check {
		at: [8]core.Vec3
		owner: [8]u8
		facing: core.Vec3
		for i in 0 ..< count {
			at[i] = position_of(near, ring[(usual + i) % count])
			owner[i] = cells[(usual + i) % count]
			facing += normal_of(near, ring[i])
		}
		if flip {
			facing = -facing
		}
		score: [8][8]f32
		apex: [8][8]u8
		for span in 2 ..< count {
			for i in 0 ..< count - span {
				j := i + span
				best := min(f32)
				for k := j - 1; k > i; k -= 1 {
					worst := dot3(cross3(at[k] - at[i], at[j] - at[i]), facing)
					if k - i > 1 {
						worst = min(worst, score[i][k])
					}
					if j - k > 1 {
						worst = min(worst, score[k][j])
					}
					if worst > best || k == j - 1 {
						best = worst
						apex[i][j] = u8(k)
					}
				}
				if span < count - 1 && beside(owner[i], owner[j]) {
					best = -1e30
				}
				score[i][j] = best
			}
		}
		n := from
		stack: [16][2]int
		stack[0] = {0, count - 1}
		for depth := 1; depth > 0; {
			depth -= 1
			i, j := stack[depth][0], stack[depth][1]
			if j - i < 2 {
				continue
			}
			k := int(apex[i][j])
			n = push_triangle(out, n, ring[(usual + i) % count], ring[(usual + k) % count], ring[(usual + j) % count], flip)
			stack[depth] = {i, k}
			stack[depth + 1] = {k, j}
			depth += 2
		}
		return n
	}
}

@(private)
stitch_edge :: #force_inline proc "contextless" (near: ^[8]^Brick, out: [^]u32, from: int, axis, x, y, z: int, flip: bool) -> int {
	n := from
	c: [4]Corner
	around, edges := &around_step[axis], &around_edge[axis]
	special := false
	for k in 0 ..< 4 {
		s := around[k]
		c[k] = corner_at(near, x + s.x, y + s.y, z + s.z, edges[k])
		if c[k].ref == MISSING {
			return n
		}
		special ||= c[k].cell >= 0
	}
	if special {
		u, v := (axis + 1) % 3, (axis + 2) % 3
		mids := [4]u32{corner_mid(&c[1], u, edges[1]), corner_mid(&c[2], v, edges[2]), corner_mid(&c[2], u, edges[2]), corner_mid(&c[3], v, edges[3])}
		if mids[0] & mids[1] & mids[2] & mids[3] != MISSING {
			ring: [8]u32
			cells: [8]u8
			count, start := 0, 0
			for k in 0 ..< 4 {
				if count > 0 && ring[count - 1] == c[k].ref {
					cells[count - 1] |= 1 << uint(k)
				} else {
					ring[count] = c[k].ref
					cells[count] = 1 << uint(k)
					count += 1
				}
				if mids[k] != MISSING {
					start = count
					ring[count] = mids[k]
					cells[count] = 0
					count += 1
				}
			}
			if ring[count - 1] == ring[0] {
				count -= 1
				cells[0] |= cells[count]
			}
			return push_ring(near, &ring, &cells, count, start, out, n, flip)
		}
	}
	a, b, d, e := c[0].ref, c[1].ref, c[2].ref, c[3].ref
	if a == b {
		return n if d == e || d == a || e == a else push_triangle(out, n, a, d, e, flip)
	}
	if b == d {
		return n if a == e || e == b else push_triangle(out, n, a, b, e, flip)
	}
	if d == e {
		return n if a == d else push_triangle(out, n, a, b, d, flip)
	}
	if e == a {
		return push_triangle(out, n, a, b, d, flip)
	}
	if split_other_way(near, a, b, d, e, flip) {
		n = push_triangle(out, n, a, b, e, flip)
		return push_triangle(out, n, b, d, e, flip)
	}
	n = push_triangle(out, n, a, b, d, flip)
	return push_triangle(out, n, a, d, e, flip)
}

@(private)
MAX_EDGE_INDICES :: 18

@(private)
brick_stitch :: #force_inline proc(w: ^Worker, near: ^[8]^Brick, cell: f32) {
	brick := near[0]
	flat := brick.state == .Flat || brick.merged
	rows := brick.rows
	clear(&w.indices)
	n := 0
	#no_bounds_check for z in 0 ..< CELLS {
		for y in 0 ..< CELLS {
			row := z * SIDE + y
			r := u32(rows[row])
			sets := [3]u32{(r ~ (r >> 1)) & 0xff, (r ~ u32(rows[row + 1])) & 0xff, (r ~ u32(rows[row + SIDE])) & 0xff}
			if flat {
				if y != 0 && z != 0 {
					sets[0] = 0
				}
				if z != 0 {
					sets[1] &= 1
				}
				if y != 0 {
					sets[2] &= 1
				}
			}
			for axis in 0 ..< 3 {
				mask := sets[axis]
				for mask != 0 {
					x := int(intrinsics.count_trailing_zeros(mask))
					mask &= mask - 1
					if len(w.indices) < n + MAX_EDGE_INDICES {
						non_zero_resize(&w.indices, max(4096, len(w.indices) * 2))
					}
					n = stitch_edge(near, raw_data(w.indices), n, axis, x, y, z, (r >> uint(x)) & 1 == 0)
				}
			}
		}
	}
	brick.index_count = u32(n)
	brick.indices = ([^]u32)(arena_take(&w.arena, n * 4))
	copy(brick.indices[:n], w.indices[:n])
	if brick.fan_count > 0 {
		brick.inward = count_inward(near, w.indices[:n], cell)
	}
}
