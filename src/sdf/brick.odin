package sdf

import "base:intrinsics"
import "core:math"
import "core:simd"
import "z:core"

CELLS :: 8
SIDE :: CELLS + 1
SAMPLES :: SIDE * SIDE * SIDE
SAMPLE_BATCHES :: (SAMPLES + W - 1) / W
PAD :: CELLS + 2
MAX_CROSSINGS :: 3 * CELLS * SIDE * SIDE
CROSSING_BATCHES :: MAX_CROSSINGS / W + 1
MAX_SLOTS :: 2048 + W
CHUNK :: 64 / W
FAN_FLAG :: u16(0x8000)

@(private)
sample_stride := [3]int{1, SIDE, SIDE * SIDE}
@(private)
pad_around := [3][4]int{{0, -PAD, -PAD * PAD, -PAD * PAD - PAD}, {0, -1, -PAD * PAD, -PAD * PAD - 1}, {0, -1, -PAD, -PAD - 1}}

Fan :: struct {
	edge: [12]u16,
	mid:  [3][12]u16,
}

Brick_State :: enum u8 {
	Unknown,
	Empty,
	Flat,
	Full,
}

Brick :: struct {
	hash:      u64,
	vertices:  [^]core.Vertex,
	refs:      ^[CELLS * CELLS * CELLS]u16,
	fans:      [^]Fan,
	rows:      ^[SIDE * SIDE]u16,
	indices:   [^]u32,
	bounds:    core.Aabb,
	count:     u32,
	fan_count: u32,
	index_count: u32,
	first_vertex: u32,
	first_index:  u32,
	state:     Brick_State,
}

Grid :: struct {
	cell:   f32,
	offset: core.Vec3,
}

@(private)
Lanes8 :: #simd[8]f32

@(private)
Accumulator :: struct {
	head: Lanes8,
	tail: Lanes8,
}

@(private)
Wide :: struct($N: int) #raw_union {
	v: [N]V,
	f: [N * W]f32,
	u: [N * W]u32,
}

Worker :: struct {
	registers:  Registers,
	slots:      Slot_Scratch,
	prune:      Prune_Scratch,
	code:       [dynamic]Instruction,
	interval:   [dynamic]V,
	store:      [dynamic]V,
	arena:      Arena,
	built:      int,

	px:         [SAMPLE_BATCHES]V,
	py:         [SAMPLE_BATCHES]V,
	pz:         [SAMPLE_BATCHES]V,
	rows:       [SIDE * SIDE + 1]u16,

	lx:         Wide(CROSSING_BATCHES),
	ly:         Wide(CROSSING_BATCHES),
	lz:         Wide(CROSSING_BATCHES),
	wx:         Wide(CROSSING_BATCHES),
	wy:         Wide(CROSSING_BATCHES),
	wz:         Wide(CROSSING_BATCHES),
	d:          Wide(CROSSING_BATCHES),
	nx:         Wide(CROSSING_BATCHES),
	ny:         Wide(CROSSING_BATCHES),
	nz:         Wide(CROSSING_BATCHES),
	label:      Wide(CROSSING_BATCHES),
	sample:     [MAX_CROSSINGS]u16,
	axis:       [MAX_CROSSINGS]u8,
	low:        [MAX_CROSSINGS]f32,
	high:       [MAX_CROSSINGS]f32,
	edge_index: [3][SAMPLES]u16,

	cell_slot:  [PAD * PAD * PAD]u16,
	sums:       [MAX_SLOTS]Accumulator,
	slot_cell:  [MAX_SLOTS]u16,
	slot_case:  [MAX_SLOTS]u8,
	slot_part:  [MAX_SLOTS]u8,
	multi:      [512]u16,
	label_lo:   [MAX_SLOTS]u32,
	label_hi:   [MAX_SLOTS]u32,
	vx:         Wide(MAX_SLOTS / W),
	vy:         Wide(MAX_SLOTS / W),
	vz:         Wide(MAX_SLOTS / W),
	mx:         Wide(MAX_SLOTS / W),
	my:         Wide(MAX_SLOTS / W),
	mz:         Wide(MAX_SLOTS / W),
	ax:         Wide(MAX_SLOTS / W),
	ay:         Wide(MAX_SLOTS / W),
	az:         Wide(MAX_SLOTS / W),
	lift:       Wide(MAX_SLOTS / W),
	spread:     Wide(MAX_SLOTS / W),
	sharp:      [MAX_SLOTS]bool,

	tx:         Wide(CHUNK),
	ty:         Wide(CHUNK),
	tz:         Wide(CHUNK),
	pick:       [CHUNK * W]u16,

	vertices:   [dynamic]core.Vertex,
	fans:       [dynamic]Fan,
	refs:       [CELLS * CELLS * CELLS]u16,
	indices:    [dynamic]u32,
}

worker_free :: proc(w: ^Worker) {
	registers_free(&w.registers)
	slot_scratch_free(&w.slots)
	prune_scratch_free(&w.prune)
	delete(w.code)
	delete(w.interval)
	delete(w.store)
	delete(w.vertices)
	delete(w.fans)
	delete(w.indices)
}

@(private)
ensure :: proc(a: ^[dynamic]V, n: int) -> [^]V {
	if len(a) < n {
		resize(a, n + n / 2)
	}
	return raw_data(a^)
}

@(private)
code_is_linear :: proc "contextless" (code: []Instruction) -> bool {
	for ins in code {
		if ins.op not_in op_linear {
			return false
		}
	}
	return true
}

@(private)
brick_sample :: #force_inline proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid) -> (d: [^]f32, mixed: bool) {
	cell := V(grid.cell)
	bx, by, bz := V(f32(origin.x)), V(f32(origin.y)), V(f32(origin.z))
	ox, oy, oz := V(grid.offset.x), V(grid.offset.y), V(grid.offset.z)
	#no_bounds_check for i in 0 ..< SAMPLE_BATCHES {
		w.px[i] = (bx + sample_pattern.x[i]) * cell + ox
		w.py[i] = (by + sample_pattern.y[i]) * cell + oy
		w.pz[i] = (bz + sample_pattern.z[i]) * cell + oz
	}
	field := distance_run(code, constants, {&w.px[0], &w.py[0], &w.pz[0]}, raw_data(w.registers.points), raw_data(w.registers.dists), SAMPLE_BATCHES)
	d = ([^]f32)(field)
	bits: [SAMPLE_BATCHES * W / 8 + 8]u8
	#no_bounds_check {
		when W == 8 {
			for i in 0 ..< SAMPLE_BATCHES {
				bits[i] = transmute(u8)simd.extract_msbs(simd.lanes_lt(field[i], V(0)))
			}
		} else {
			for i in 0 ..< SAMPLE_BATCHES {
				bits[i >> 1] |= transmute(u8)simd.extract_msbs(simd.lanes_lt(field[i], V(0))) << uint(4 * (i & 1))
			}
		}
		all, some := u32(0x1ff), u32(0)
		for r in 0 ..< SIDE * SIDE {
			at := r * SIDE
			word := intrinsics.unaligned_load((^u32)(&bits[at >> 3]))
			row := (word >> uint(at & 7)) & 0x1ff
			w.rows[r] = u16(row)
			all &= row
			some |= row
		}
		mixed = some != 0 && all != 0x1ff
	}
	return
}

@(private)
push_crossings :: #force_inline proc "contextless" (w: ^Worker, d: [^]f32, from: int, bits: u32, row, axis: int, y, z: f32) -> int {
	n := from
	mask := bits
	stride := sample_stride[axis]
	#no_bounds_check for mask != 0 {
		x := int(intrinsics.count_trailing_zeros(mask))
		mask &= mask - 1
		s := row * SIDE + x
		d0, d1 := d[s], d[s + stride]
		t := d0 / (d0 - d1)
		w.sample[n] = u16(s)
		w.axis[n] = u8(axis)
		w.low[n] = d0
		w.high[n] = d1
		w.lx.f[n] = f32(x) + (t if axis == 0 else 0)
		w.ly.f[n] = y + (t if axis == 1 else 0)
		w.lz.f[n] = z + (t if axis == 2 else 0)
		w.edge_index[axis][s] = u16(n)
		n += 1
	}
	return n
}

@(private)
find_crossings :: #force_inline proc "contextless" (w: ^Worker, d: [^]f32) -> (n: int) {
	#no_bounds_check for z in 0 ..< SIDE {
		for y in 0 ..< SIDE {
			row := z * SIDE + y
			r := u32(w.rows[row])
			fy, fz := f32(y), f32(z)
			n = push_crossings(w, d, n, (r ~ (r >> 1)) & 0xff, row, 0, fy, fz)
			if y < CELLS {
				n = push_crossings(w, d, n, r ~ u32(w.rows[row + 1]), row, 1, fy, fz)
			}
			if z < CELLS {
				n = push_crossings(w, d, n, r ~ u32(w.rows[row + SIDE]), row, 2, fy, fz)
			}
		}
	}
	return
}

@(private)
measure_crossings :: #force_inline proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid, n: int) {
	cell := V(grid.cell)
	bx, by, bz := V(f32(origin.x)), V(f32(origin.y)), V(f32(origin.z))
	ox, oy, oz := V(grid.offset.x), V(grid.offset.y), V(grid.offset.z)
	store := raw_data(w.store)
	tolerance := grid.cell * 0.01
	total := batches(n)
	#no_bounds_check {
		for i in n ..< total * W {
			w.lx.f[i], w.ly.f[i], w.lz.f[i] = w.lx.f[n - 1], w.ly.f[n - 1], w.lz.f[n - 1]
		}
		loose := false
		for at := 0; at < total; at += CHUNK {
			m := min(CHUNK, total - at)
			for i in at ..< at + m {
				w.wx.v[i] = (bx + w.lx.v[i]) * cell + ox
				w.wy.v[i] = (by + w.ly.v[i]) * cell + oy
				w.wz.v[i] = (bz + w.lz.v[i]) * cell + oz
			}
			g := gradient_run(code, constants, {&w.wx.v[at], &w.wy.v[at], &w.wz.v[at]}, store, m)
			worst := V(0)
			for i in 0 ..< m {
				x, y, z := g.x[i], g.y[i], g.z[i]
				inv := safe_inverse(length3(x, y, z))
				w.nx.v[at + i], w.ny.v[at + i], w.nz.v[at + i] = x * inv, y * inv, z * inv
				e := g.d[i] * inv
				w.d.v[at + i] = e
				worst = simd.max(worst, simd.abs(e))
				w.label.v[at + i] = transmute(V)g.label[i]
			}
			loose ||= simd.reduce_max(worst) > tolerance
		}
		if loose {
			refine_crossings(w, code, constants, origin, grid, n)
		}
	}
}

@(private)
along :: #force_inline proc "contextless" (w: ^Worker, c: int) -> ^f32 {
	#no_bounds_check {
		axis := w.axis[c]
		return &w.lx.f[c] if axis == 0 else (&w.ly.f[c] if axis == 1 else &w.lz.f[c])
	}
}

@(private)
refine_crossings :: proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid, n: int) {
	limit := grid.cell * 0.01
	store := raw_data(w.store)
	#no_bounds_check for from := 0; from < n; {
		count := 0
		for from < n && count < CHUNK * W {
			if abs(w.d.f[from]) > limit {
				w.pick[count] = u16(from)
				count += 1
			}
			from += 1
		}
		if count == 0 {
			break
		}
		t0, t1, d0, d1, t, v: [CHUNK * W]f32
		for i in 0 ..< count {
			c := int(w.pick[i])
			p := along(w, c)
			t0[i], t1[i] = math.floor(p^), math.floor(p^) + 1
			d0[i], d1[i] = w.low[c], w.high[c]
			t[i] = p^
			v[i] = w.d.f[c]
		}
		for pass in 0 ..< 8 {
			live := 0
			for i in 0 ..< count {
				if abs(v[i]) <= limit {
					continue
				}
				j := live
				live += 1
				lo, hi, a, b := t0[i], t1[i], d0[i], d1[i]
				if (v[i] < 0) == (a < 0) {
					lo, a = t[i], v[i]
					b *= 0.5 if pass > 1 else 1
				} else {
					hi, b = t[i], v[i]
					a *= 0.5 if pass > 1 else 1
				}
				next := lo + (hi - lo) * clamp(a / (a - b), 0.02, 0.98)
				w.pick[j] = w.pick[i]
				t0[j], t1[j], d0[j], d1[j], t[j] = lo, hi, a, b, next
				c := int(w.pick[j])
				along(w, c)^ = next
				w.tx.f[j] = (f32(origin.x) + w.lx.f[c]) * grid.cell + grid.offset.x
				w.ty.f[j] = (f32(origin.y) + w.ly.f[c]) * grid.cell + grid.offset.y
				w.tz.f[j] = (f32(origin.z) + w.lz.f[c]) * grid.cell + grid.offset.z
			}
			count = live
			if count == 0 {
				break
			}
			for i in count ..< batches(count) * W {
				w.tx.f[i], w.ty.f[i], w.tz.f[i] = w.tx.f[count - 1], w.ty.f[count - 1], w.tz.f[count - 1]
			}
			g := gradient_base(code, constants, {&w.tx.v[0], &w.ty.v[0], &w.tz.v[0]}, store, batches(count))
			gd, gx, gy, gz, gl := ([^]f32)(g.d), ([^]f32)(g.x), ([^]f32)(g.y), ([^]f32)(g.z), ([^]u32)(g.label)
			for i in 0 ..< count {
				c := int(w.pick[i])
				l := math.sqrt(gx[i] * gx[i] + gy[i] * gy[i] + gz[i] * gz[i])
				inv := 1 / l if l > 1e-20 else 0
				w.nx.f[c], w.ny.f[c], w.nz.f[c] = gx[i] * inv, gy[i] * inv, gz[i] * inv
				w.label.u[c] = gl[i]
				v[i] = gd[i] * inv
				w.d.f[c] = v[i]
			}
		}
	}
}

@(private)
crossing_terms :: #force_inline proc "contextless" (w: ^Worker, c: int, inverse_cell: f32) -> (head, tail: Lanes8) {
	#no_bounds_check {
		x, y, z := w.nx.f[c], w.ny.f[c], w.nz.f[c]
		px, py, pz := w.lx.f[c] - 4, w.ly.f[c] - 4, w.lz.f[c] - 4
		k := x * px + y * py + z * pz - w.d.f[c] * inverse_cell
		head = Lanes8{x, x, x, y, y, z, x, y} * Lanes8{x, y, z, y, z, z, k, k}
		tail = Lanes8{z * k, px, py, pz, x, y, z, 1}
	}
	return
}

@(private)
find_cells :: #force_inline proc "contextless" (w: ^Worker) -> (slots, multi: int) {
	slots = 1
	w.sums[0] = {}
	#no_bounds_check for z in 0 ..< CELLS {
		for y in 0 ..< CELLS {
			row := z * SIDE + y
			a, b, c, d := u32(w.rows[row]), u32(w.rows[row + 1]), u32(w.rows[row + SIDE]), u32(w.rows[row + SIDE + 1])
			some := a | b | c | d
			all := a & b & c & d
			mask := (some | some >> 1) & ~(all & (all >> 1)) & 0xff
			for mask != 0 {
				x := uint(intrinsics.count_trailing_zeros(mask))
				mask &= mask - 1
				config := (a >> x) & 3 | ((b >> x) & 3) << 2 | ((c >> x) & 3) << 4 | ((d >> x) & 3) << 6
				parts := int(cube_cases[config].parts)
				cell := (z * CELLS + y) * CELLS + int(x)
				pad := ((z + 1) * PAD + y + 1) * PAD + int(x) + 1
				w.cell_slot[pad] = u16(slots)
				if parts > 1 {
					w.cell_slot[pad] = 0
					w.multi[multi] = u16(slots)
					multi += 1
				}
				for part in 0 ..< parts {
					w.sums[slots] = {}
					w.slot_cell[slots] = u16(cell)
					w.slot_case[slots] = u8(config)
					w.slot_part[slots] = u8(part)
					w.label_lo[slots] = max(u32)
					w.label_hi[slots] = 0
					slots += 1
				}
			}
		}
	}
	return
}

@(private)
cell_sample :: #force_inline proc "contextless" (cell: int) -> int {
	return ((cell >> 6) * SIDE + (cell >> 3) & 7) * SIDE + cell & 7
}

@(private)
edge_crossing :: #force_inline proc "contextless" (w: ^Worker, base, e: int) -> int {
	c0, _ := edge_ends(e)
	#no_bounds_check return int(w.edge_index[e >> 2][base + (c0 & 1) + ((c0 >> 1) & 1) * SIDE + (c0 >> 2) * SIDE * SIDE])
}

@(private)
accumulate :: #force_inline proc "contextless" (w: ^Worker, n, multi: int, inverse_cell: f32, one_label: bool) {
	#no_bounds_check {
		for c in 0 ..< n {
			head, tail := crossing_terms(w, c, inverse_cell)
			s := int(w.sample[c])
			x := s % SIDE
			y := s / SIDE % SIDE
			z := s / (SIDE * SIDE)
			pad := ((z + 1) * PAD + y + 1) * PAD + x + 1
			around := &pad_around[w.axis[c]]
			for k in 0 ..< 4 {
				slot := w.cell_slot[pad + around[k]]
				w.sums[slot].head += head
				w.sums[slot].tail += tail
			}
			if !one_label {
				label := w.label.u[c] >> 8
				for k in 0 ..< 4 {
					slot := w.cell_slot[pad + around[k]]
					w.label_lo[slot] = min(w.label_lo[slot], label)
					w.label_hi[slot] = max(w.label_hi[slot], label)
				}
			}
		}
		for i in 0 ..< multi {
			first := int(w.multi[i])
			base := cell_sample(int(w.slot_cell[first]))
			cc := &cube_cases[w.slot_case[first]]
			for e in 0 ..< 12 {
				if cc.part[e] == NO_EDGE {
					continue
				}
				c := edge_crossing(w, base, e)
				slot := first + int(cc.part[e])
				head, tail := crossing_terms(w, c, inverse_cell)
				w.sums[slot].head += head
				w.sums[slot].tail += tail
				label := w.label.u[c] >> 8
				w.label_lo[slot] = min(w.label_lo[slot], label)
				w.label_hi[slot] = max(w.label_hi[slot], label)
			}
		}
	}
}

@(private)
solve_cells :: #force_inline proc "contextless" (w: ^Worker, slots: int) {
	#no_bounds_check for at := 0; at < slots; at += W {
		t: [16][W]f32
		for lane in 0 ..< W {
			source := ([^]f32)(&w.sums[at + lane])
			for j in 0 ..< 16 {
				t[j][lane] = source[j]
			}
		}
		s := transmute([16]V)t
		count := simd.max(s[15], V(1))
		inv := V(1) / count
		mx, my, mz := s[9] * inv, s[10] * inv, s[11] * inv
		weak := count * V(2e-3)
		a, b, c, d, e, f := s[0] + weak, s[1], s[2], s[3] + weak, s[4], s[5] + weak
		c00, c01, c02 := d * f - e * e, c * e - b * f, b * e - c * d
		c11, c12, c22 := a * f - c * c, b * c - a * e, a * d - b * b
		det := a * c00 + b * c01 + c * c02
		idet := V(1) / simd.max(det, V(1e-20))
		dx, dy, dz := V(0), V(0), V(0)
		for _ in 0 ..< 2 {
			x, y, z := mx + dx, my + dy, mz + dz
			rx := s[6] - (s[0] * x + s[1] * y + s[2] * z)
			ry := s[7] - (s[1] * x + s[3] * y + s[4] * z)
			rz := s[8] - (s[2] * x + s[4] * y + s[5] * z)
			dx += (c00 * rx + c01 * ry + c02 * rz) * idet
			dy += (c01 * rx + c11 * ry + c12 * rz) * idet
			dz += (c02 * rx + c12 * ry + c22 * rz) * idet
		}
		l := length3(s[12], s[13], s[14])
		il := safe_inverse(l)
		nx, ny, nz := s[12] * il, s[13] * il, s[14] * il
		i := at / W
		w.mx.v[i], w.my.v[i], w.mz.v[i] = mx, my, mz
		w.vx.v[i], w.vy.v[i], w.vz.v[i] = mx + dx, my + dy, mz + dz
		w.ax.v[i], w.ay.v[i], w.az.v[i] = nx, ny, nz
		w.lift.v[i] = nx * dx + ny * dy + nz * dz
		w.spread.v[i] = V(1) - l * inv
	}
}

FLAT_SPREAD :: f32(1e-6)

@(private)
settle_cells :: #force_inline proc "contextless" (w: ^Worker, code: []Instruction, constants: [^]f32, origin: [3]i32, grid: ^Grid, slots: int) {
	store := raw_data(w.store)
	inverse_cell := 1 / grid.cell
	#no_bounds_check for from := 1; from < slots; {
		count := 0
		for from < slots && count < CHUNK * W {
			w.sharp[from] = false
			if w.spread.f[from] > FLAT_SPREAD {
				w.pick[count] = u16(from)
				cell := int(w.slot_cell[from])
				cx, cy, cz := f32(cell & 7) - 3.5, f32((cell >> 3) & 7) - 3.5, f32(cell >> 6) - 3.5
				w.vx.f[from] = clamp(w.vx.f[from], cx - 1, cx + 1)
				w.vy.f[from] = clamp(w.vy.f[from], cy - 1, cy + 1)
				w.vz.f[from] = clamp(w.vz.f[from], cz - 1, cz + 1)
				w.tx.f[count] = (f32(origin.x) + 4 + w.vx.f[from]) * grid.cell + grid.offset.x
				w.ty.f[count] = (f32(origin.y) + 4 + w.vy.f[from]) * grid.cell + grid.offset.y
				w.tz.f[count] = (f32(origin.z) + 4 + w.vz.f[from]) * grid.cell + grid.offset.z
				count += 1
			}
			from += 1
		}
		if count == 0 {
			break
		}
		total := batches(count)
		for i in count ..< total * W {
			w.tx.f[i], w.ty.f[i], w.tz.f[i] = w.tx.f[count - 1], w.ty.f[count - 1], w.tz.f[count - 1]
		}
		g := gradient_run(code, constants, {&w.tx.v[0], &w.ty.v[0], &w.tz.v[0]}, store, total)
		scale := V(inverse_cell)
		for i in 0 ..< total {
			x, y, z := g.x[i], g.y[i], g.z[i]
			inv := safe_inverse(length3(x, y, z))
			g.d[i] = g.d[i] * inv * scale
			g.x[i], g.y[i], g.z[i] = x * inv, y * inv, z * inv
		}
		gd, gx, gy, gz := ([^]f32)(g.d), ([^]f32)(g.x), ([^]f32)(g.y), ([^]f32)(g.z)
		for i in 0 ..< count {
			s := int(w.pick[i])
			d := gd[i]
			cell := int(w.slot_cell[s])
			cx, cy, cz := f32(cell & 7) - 3.5, f32((cell >> 3) & 7) - 3.5, f32(cell >> 6) - 3.5
			outside := max(abs(w.vx.f[s] - cx), abs(w.vy.f[s] - cy), abs(w.vz.f[s] - cz)) - 0.5
			sharp := abs(d) < 0.2 * abs(w.lift.f[s]) && abs(w.lift.f[s]) > 1e-4
			w.sharp[s] = sharp
			if outside > 0.05 && (!sharp || abs(d) > 0.05) {
				x := clamp(w.vx.f[s], cx - 0.5, cx + 0.5)
				y := clamp(w.vy.f[s], cy - 0.5, cy + 0.5)
				z := clamp(w.vz.f[s], cz - 0.5, cz + 0.5)
				blend := f32(0.5) if sharp else 0
				w.vx.f[s] = x + (w.mx.f[s] - x) * blend
				w.vy.f[s] = y + (w.my.f[s] - y) * blend
				w.vz.f[s] = z + (w.mz.f[s] - z) * blend
				continue
			}
			shift := clamp(d / 3, -0.5, 0.5)
			w.vx.f[s] -= gx[i] * shift
			w.vy.f[s] -= gy[i] * shift
			w.vz.f[s] -= gz[i] * shift
			if !sharp && gx[i] * w.ax.f[s] + gy[i] * w.ay.f[s] + gz[i] * w.az.f[s] > 0.5 {
				w.ax.f[s], w.ay.f[s], w.az.f[s] = gx[i], gy[i], gz[i]
			}
		}
	}
}

@(private)
slot_position :: #force_inline proc "contextless" (w: ^Worker, origin: [3]i32, grid: ^Grid, s: int) -> core.Vec3 {
	#no_bounds_check return {
		(f32(origin.x) + 4 + w.vx.f[s]) * grid.cell + grid.offset.x,
		(f32(origin.y) + 4 + w.vy.f[s]) * grid.cell + grid.offset.y,
		(f32(origin.z) + 4 + w.vz.f[s]) * grid.cell + grid.offset.z,
	}
}

@(private)
Group :: struct {
	sum:    core.Vec3,
	first:  core.Vec3,
	face:   u32,
	normal: int,
	vertex: u16,
}

@(private)
fan_part :: proc(w: ^Worker, labels: []Label, fan: ^Fan, slot: int, pos: core.Vec3) {
	cc := &cube_cases[w.slot_case[slot]]
	part := w.slot_part[slot]
	base := cell_sample(int(w.slot_cell[slot]))
	groups: [12]Group
	normals: [12]core.Vec3
	normal_first: [12]core.Vec3
	normal_face: [12]u32
	normal_count, group_count := 0, 0
	which: [12]int
	average := core.Vec3{w.ax.f[slot], w.ay.f[slot], w.az.f[slot]}
	for e in 0 ..< 12 {
		if cc.part[e] != part {
			continue
		}
		c := edge_crossing(w, base, e)
		n := core.Vec3{w.nx.f[c], w.ny.f[c], w.nz.f[c]}
		face := w.label.u[c]
		at := 0
		if w.sharp[slot] {
			for ; at < normal_count; at += 1 {
				f := normal_first[at]
				d := f.x * n.x + f.y * n.y + f.z * n.z
				if d > 0.985 || (d > 0.2 && normal_face[at] == face) {
					break
				}
			}
		}
		if at == normal_count {
			normal_first[at] = n
			normal_face[at] = face
			normal_count += 1
		}
		normals[at] += n
		g := 0
		for ; g < group_count; g += 1 {
			if groups[g].normal == at && groups[g].face == face >> 8 {
				break
			}
		}
		if g == group_count {
			groups[g] = {normal = at, face = face >> 8}
			group_count += 1
		}
		which[e] = g
	}
	for &g in groups[:group_count] {
		n := average
		if w.sharp[slot] {
			n = normals[g.normal]
			l := math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
			n = n / l if l > 1e-6 else average
		}
		label := labels[g.face]
		g.vertex = u16(len(w.vertices))
		append(&w.vertices, core.Vertex{pos = pos, normal = n, material = u32(label.material), node = u32(label.node)})
	}
	for e in 0 ..< 12 {
		if cc.part[e] == part {
			fan.edge[e] = groups[which[e]].vertex
		}
	}
}

@(private)
fan_mids :: proc(w: ^Worker, labels: []Label, fan: ^Fan, slot: int, origin: [3]i32, grid: ^Grid) {
	cc := &cube_cases[w.slot_case[slot]]
	base := cell_sample(int(w.slot_cell[slot]))
	for axis in 0 ..< 3 {
		if cc.ambiguous & (1 << uint(axis)) == 0 {
			continue
		}
		for e in 0 ..< 12 {
			o := cc.partner[axis][e]
			if o == NO_EDGE {
				continue
			}
			a, b := edge_crossing(w, base, min(e, int(o))), edge_crossing(w, base, max(e, int(o)))
			own := edge_crossing(w, base, e)
			local := core.Vec3{w.lx.f[a] + w.lx.f[b], w.ly.f[a] + w.ly.f[b], w.lz.f[a] + w.lz.f[b]} * 0.5
			label := labels[w.label.u[own] >> 8]
			fan.mid[axis][e] = u16(len(w.vertices))
			append(
				&w.vertices,
				core.Vertex {
					pos = {
						(f32(origin.x) + local.x) * grid.cell + grid.offset.x,
						(f32(origin.y) + local.y) * grid.cell + grid.offset.y,
						(f32(origin.z) + local.z) * grid.cell + grid.offset.z,
					},
					normal = {w.nx.f[own], w.ny.f[own], w.nz.f[own]},
					material = u32(label.material),
					node = u32(label.node),
				},
			)
		}
	}
}

@(private)
write_vertices :: #force_inline proc(w: ^Worker, labels: []Label, origin: [3]i32, grid: ^Grid, slots: int, one_label: bool, label: u32) {
	clear(&w.vertices)
	clear(&w.fans)
	only := labels[label]
	#no_bounds_check for s := 1; s < slots; {
		cc := &cube_cases[w.slot_case[s]]
		cell := w.slot_cell[s]
		plain := cc.parts == 1 && cc.ambiguous == 0 && !w.sharp[s] && (one_label || w.label_lo[s] == w.label_hi[s])
		if plain {
			tag := only if one_label else labels[w.label_lo[s]]
			w.refs[cell] = u16(len(w.vertices))
			append(
				&w.vertices,
				core.Vertex {
					pos = slot_position(w, origin, grid, s),
					normal = {w.ax.f[s], w.ay.f[s], w.az.f[s]},
					material = u32(tag.material),
					node = u32(tag.node),
				},
			)
			s += 1
			continue
		}
		w.refs[cell] = FAN_FLAG | u16(len(w.fans))
		fan: Fan
		for part in 0 ..< int(cc.parts) {
			fan_part(w, labels, &fan, s + part, slot_position(w, origin, grid, s + part))
		}
		if cc.ambiguous != 0 {
			fan_mids(w, labels, &fan, s, origin, grid)
		}
		append(&w.fans, fan)
		s += int(cc.parts)
	}
}

@(private)
flat_vertex :: #force_inline proc(w: ^Worker, code: []Instruction, constants: [^]f32, labels: []Label, origin: [3]i32, grid: ^Grid, d: [^]f32) {
	n := 0
	sx, sy, sz: f32
	count := f32(0)
	#no_bounds_check {
		n = find_crossings(w, d)
		for i in 0 ..< n {
			sx += w.lx.f[i]
			sy += w.ly.f[i]
			sz += w.lz.f[i]
			count += 1
		}
	}
	inv := 1 / count
	w.tx.v[0] = V((f32(origin.x) + sx * inv) * grid.cell + grid.offset.x)
	w.ty.v[0] = V((f32(origin.y) + sy * inv) * grid.cell + grid.offset.y)
	w.tz.v[0] = V((f32(origin.z) + sz * inv) * grid.cell + grid.offset.z)
	g := gradient_run(code, constants, {&w.tx.v[0], &w.ty.v[0], &w.tz.v[0]}, raw_data(w.store), 1)
	normal := core.Vec3{([^]f32)(g.x)[0], ([^]f32)(g.y)[0], ([^]f32)(g.z)[0]}
	l := math.sqrt(normal.x * normal.x + normal.y * normal.y + normal.z * normal.z)
	normal /= max(l, 1e-20)
	e := ([^]f32)(g.d)[0] / max(l, 1e-20)
	pos := core.Vec3{([^]f32)(&w.tx)[0], ([^]f32)(&w.ty)[0], ([^]f32)(&w.tz)[0]} - normal * e
	label := labels[([^]u32)(g.label)[0] >> 8]
	clear(&w.vertices)
	clear(&w.fans)
	append(&w.vertices, core.Vertex{pos = pos, normal = normal, material = u32(label.material), node = u32(label.node)})
}

@(private)
brick_build :: #force_inline proc(w: ^Worker, code: []Instruction, program: ^Program, origin: [3]i32, grid: ^Grid, out: ^Brick, no_flat: bool) {
	constants := raw_data(program.constants)
	points, dists := assign_slots(code, &w.slots)
	registers_reserve(&w.registers, points, dists, SAMPLE_BATCHES)
	ensure(&w.store, len(code) * GRADIENT_STRIDE * CHUNK)
	w.built += 1
	d, mixed := brick_sample(w, code, constants, origin, grid)
	if !mixed {
		out.state = .Empty
		return
	}
	if !no_flat && code_is_linear(code) {
		flat_vertex(w, code, constants, program.labels, origin, grid, d)
		out.state = .Flat
		brick_store(w, out)
		return
	}
	n := find_crossings(w, d)
	measure_crossings(w, code, constants, origin, grid, n)
	first := w.label.u[0] >> 8
	differ := u32(0)
	#no_bounds_check for i in 0 ..< n {
		differ |= (w.label.u[i] >> 8) ~ first
	}
	slots, multi := find_cells(w)
	accumulate(w, n, multi, 1 / grid.cell, differ == 0)
	solve_cells(w, slots)
	settle_cells(w, code, constants, origin, grid, slots)
	write_vertices(w, program.labels, origin, grid, slots, differ == 0, first)
	out.state = .Full
	brick_store(w, out)
}

@(private)
brick_store :: proc(w: ^Worker, out: ^Brick) {
	n := len(w.vertices)
	out.vertices = ([^]core.Vertex)(arena_take(&w.arena, n * size_of(core.Vertex)))
	copy(out.vertices[:n], w.vertices[:])
	out.count = u32(n)
	out.rows = (^[SIDE * SIDE]u16)(arena_take(&w.arena, size_of([SIDE * SIDE]u16)))
	copy(out.rows[:], w.rows[:SIDE * SIDE])
	out.refs = nil
	out.fans = nil
	out.fan_count = 0
	if out.state == .Full {
		out.refs = (^[512]u16)(arena_take(&w.arena, size_of([512]u16)))
		out.refs^ = w.refs
		out.fan_count = u32(len(w.fans))
		out.fans = ([^]Fan)(arena_take(&w.arena, len(w.fans) * size_of(Fan)))
		copy(out.fans[:len(w.fans)], w.fans[:])
	}
	b := core.EMPTY_AABB
	for v in w.vertices {
		core.aabb_add(&b, v.pos)
	}
	out.bounds = b
}
