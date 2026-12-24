package sdf

import "base:runtime"
import "core:math"
import "core:sync"
import "core:time"
import "z:core"

Settings :: struct {
	cell:          f32,
	max_cells:     int,
	threads:       int,
	max_triangles: int,
	no_refine:     bool,
}

Phase :: enum u8 {
	Idle,
	Descend,
	Build,
	Link,
	Stitch,
	Layout,
	Copy,
	Refine,
	Settle,
	Done,
}

@(private)
Node :: struct {
	key:   u64,
	hash:  u64,
	stamp: u32,
	child: [8]i32,
}

@(private)
Block :: struct {
	key:    u64,
	hash:   u64,
	place:  [3]i32,
	stamp:  u32,
	near:   [8]i32,
	after:  u8,
	stale:  u8,
	bricks: [8]Brick,
}

@(private)
Work :: struct {
	hash:  u64,
	block: i32,
	begin: u32,
	count: u32,
}

Mesh_Stats :: struct {
	blocks:         int,
	bricks:         int,
	bricks_built:   int,
	bricks_flat:    int,
	bricks_stitched: int,
	vertices:       int,
	triangles:      int,
	thin:           int,
	inward:         int,
	refined:        int,
	cell:           f32,
	capped:         bool,
	sheet:          bool,
}

Mesher :: struct {
	allocator:  runtime.Allocator,
	locked:     Locked_Allocator,
	settings:   Settings,
	grid:       Grid,
	program:    Program,
	builder:    Builder,
	phase:      Phase,
	workers:    [dynamic]^Worker,
	crew:       Crew,
	nodes:      [dynamic]Node,
	blocks:     [dynamic]Block,
	free_nodes: [dynamic]i32,
	free_blocks: [dynamic]i32,
	table:      Table,
	stamp:      u32,
	level:      int,
	roots:      [dynamic]i32,
	stack:      [dynamic]Instruction,
	work_code:  [dynamic]Instruction,
	work:       [dynamic]Work,
	order:      [dynamic]i32,
	stitch:     [dynamic]i32,
	gone:       [dynamic][3]i32,
	region:     [2][3]i32,
	no_prune:   bool,
	no_flat:    bool,
	bounds:     core.Aabb,
	depth:      int,
	finer:      ^Mesher,
	thin:       [REFINE_LEVELS + 1]int,
	folds:      int,
	made:       int,
	over:       bool,
	coarser:    bool,
	swells:     int,
	settled:    int,
	solid:      int,
	extent:     core.Aabb,
	instrs:     [dynamic]core.Instr,
	params:     [dynamic]f32,
	tape:       core.Tape,
	result:     core.Mesh,
	stats:      Mesh_Stats,
}

mesher_init :: proc(m: ^Mesher, allocator := context.allocator) {
	m^ = {}
	m.allocator = allocator
	m.locked.inner = allocator
	m.result.vertices = make([dynamic]core.Vertex, allocator)
	m.result.indices = make([dynamic]u32, allocator)
	m.result.bounds = core.EMPTY_AABB
}

mesher_free :: proc(m: ^Mesher) {
	if m.finer != nil {
		mesher_free(m.finer)
		free(m.finer, m.allocator)
	}
	context.allocator = locked_allocator(&m.locked)
	crew_stop(&m.crew)
	for w in m.workers {
		arena_free(&w.arena)
		worker_free(w)
		free(w)
	}
	delete(m.workers)
	builder_destroy(&m.builder)
	delete(m.nodes)
	delete(m.blocks)
	delete(m.free_nodes)
	delete(m.free_blocks)
	table_free(&m.table)
	delete(m.roots)
	delete(m.stack)
	delete(m.work_code)
	delete(m.work)
	delete(m.order)
	delete(m.stitch)
	delete(m.gone)
	delete(m.instrs)
	delete(m.params)
	delete(m.result.vertices)
	delete(m.result.indices)
	m^ = {}
}

mesh_result :: proc(m: ^Mesher) -> ^core.Mesh {
	return &m.result
}

auto_cell :: proc(b: core.Aabb, target := 96) -> f32 {
	if core.aabb_empty(b) {
		return 1
	}
	size := b.max - b.min
	longest := f64(max(size.x, size.y, size.z))
	if !(longest > 1e-6) || longest > 1e12 {
		return 1
	}
	raw := longest / f64(max(target, 4))
	steps := math.round(math.log2(raw) * 4)
	return f32(math.pow(2, steps / 4))
}

mesh_now :: proc(t: ^core.Tape, s: Settings, allocator := context.allocator) -> core.Mesh {
	m := new(Mesher, allocator)
	defer free(m, allocator)
	mesher_init(m, allocator)
	mesh_begin(m, t, s)
	for !mesh_step(m, 1e9) {}
	mesh := m.result
	m.result = {}
	mesher_free(m)
	return mesh
}

@(private)
forget_all :: proc(m: ^Mesher) {
	clear(&m.nodes)
	clear(&m.blocks)
	clear(&m.free_nodes)
	clear(&m.free_blocks)
	clear(&m.gone)
	table_clear(&m.table)
	for w in m.workers {
		arena_reset(&w.arena)
	}
}

@(private)
floor_div :: #force_inline proc "contextless" (a, b: i32) -> i32 {
	q := a / b
	return q - 1 if a % b != 0 && (a < 0) != (b < 0) else q
}

@(private)
usable :: proc "contextless" (b: core.Aabb) -> bool {
	for i in 0 ..< 3 {
		if !(b.min[i] <= b.max[i]) || abs(b.min[i]) > 1e9 || abs(b.max[i]) > 1e9 {
			return false
		}
	}
	return true
}

@(private)
prepare :: proc(m: ^Mesher, s: Settings) {
	for f := m; f != nil; f = f.finer {
		crew_cancel(&f.crew)
	}
	if m.phase == .Build {
		for &n in m.nodes {
			n.hash = 0
		}
	}
	m.settings = s
	m.stats = {}
	m.made = 0
	m.over = false
	m.coarser = false
	m.swells = 0
	threads := s.threads if s.threads > 0 else crew_cores()
	if m.crew.count + 1 != threads && s.threads > 0 {
		crew_start(&m.crew, threads)
	}
	for len(m.workers) < max(1, threads) {
		append(&m.workers, new(Worker))
	}
	if m.builder.code.allocator.procedure == nil {
		m.builder = builder_make()
	}
	clear(&m.roots)
	clear(&m.work)
	clear(&m.work_code)
	clear(&m.stack)
	m.stamp += 1
	m.phase = .Link
	m.program = {}
}

@(private)
keep_tape :: proc(m: ^Mesher, t: ^core.Tape) {
	clear(&m.instrs)
	clear(&m.params)
	m.tape = {}
	if t != nil {
		append(&m.instrs, ..t.instrs)
		append(&m.params, ..t.params)
		m.tape = t^
		m.tape.instrs, m.tape.params = m.instrs[:], m.params[:]
	}
}

mesh_begin :: proc(m: ^Mesher, t: ^core.Tape, s: Settings) {
	context.allocator = locked_allocator(&m.locked)
	prepare(m, s)
	keep_tape(m, t)
	if t != nil && usable(t.bounds) && compile(&m.builder, t) {
		begin(m, t.bounds, s)
	}
}

@(private)
begin :: proc(m: ^Mesher, region: core.Aabb, s: Settings) {
	s := s
	m.bounds = region
	cell := s.cell
	if !(cell > 0) || cell > 1e9 {
		cell = auto_cell(region)
	}
	for !cell_fits(&m.bounds, cell, &s) {
		cell *= 1.0905077
	}
	begin_grid(m, cell)
	enclose(m, &m.bounds)
	m.program = builder_program(&m.builder)
}

@(private)
cell_fits :: proc "contextless" (bounds: ^core.Aabb, cell: f32, s: ^Settings) -> bool {
	size := bounds.max - bounds.min
	reach := f32(0)
	for i in 0 ..< 3 {
		reach = max(reach, abs(bounds.min[i]), abs(bounds.max[i]))
	}
	nx, ny, nz := f64(size.x / cell) + 2, f64(size.y / cell) + 2, f64(size.z / cell) + 2
	return max(nx, ny, nz) <= 4096 && reach / cell < 2e6 && (s.max_cells <= 0 || nx * ny * nz <= f64(s.max_cells) || cell > max(size.x, size.y, size.z) * 0.25)
}

@(private)
begin_grid :: proc(m: ^Mesher, cell: f32) {
	bounds := &m.bounds
	if m.grid.cell != cell {
		forget_all(m)
		m.grid.cell = cell
		m.grid.offset = {cell * 0.38196601, cell * 0.43701603, cell * 0.29128784}
	}
	m.stats.cell = cell
	m.phase = .Descend
	for i in 0 ..< 3 {
		m.region[0][i] = i32(math.floor((bounds.min[i] - m.grid.offset[i]) / cell)) - 1
		m.region[1][i] = i32(math.ceil((bounds.max[i] - m.grid.offset[i]) / cell)) + 1
	}
	longest := i32(1)
	for i in 0 ..< 3 {
		longest = max(longest, m.region[1][i] - m.region[0][i])
	}
	m.level = 1
	for i32(CELLS << uint(m.level)) < longest {
		m.level += 1
	}
}

@(private)
enclose :: proc(m: ^Mesher, bounds: ^core.Aabb) {
	w := m.workers[0]
	b := &m.builder
	pad := m.grid.cell
	lo, hi := bounds.min - pad, bounds.max + pad
	centre, half := (lo + hi) * 0.5, (hi - lo) * 0.5
	c, e: [6][W]f32
	open := false
	for from := 0; from < 6; from += W {
		for lane in 0 ..< W {
			side := min(from + lane, 5)
			axis := side >> 1
			for i in 0 ..< 3 {
				c[i][lane], e[i][lane] = centre[i], half[i]
			}
			c[axis][lane] = lo[axis] if side & 1 == 0 else hi[axis]
			e[axis][lane] = 0
		}
		region := Box_Batch{transmute(V)c[0], transmute(V)c[1], transmute(V)c[2], transmute(V)e[0], transmute(V)e[1], transmute(V)e[2]}
		store := ensure(&w.interval, len(b.code) * INTERVAL_STRIDE)
		interval_kernel(b.code[:], raw_data(b.constants), &region, store)
		low := transmute([W]f32)store[(len(b.code) - 1) * INTERVAL_STRIDE]
		for v in low {
			open ||= v <= 0
		}
	}
	if !open {
		return
	}
	last := u32(len(b.code) - 1)
	label := label_of(b, last)
	inner := half - pad * 0.5
	at := emit_rigid(b, 0, {1, 0, 0, 0, 1, 0, 0, 0, 1, -f64(centre.x), -f64(centre.y), -f64(centre.z)})
	box := emit(b, .Box, at, 0, add_block(b, label, .Box, inner.x, inner.y, inner.z, 0))
	emit(b, .Intersect, last, box, add_block(b, {}, .Intersect, 0, 0))
}

@(private)
child_region :: #force_inline proc "contextless" (m: ^Mesher, places: ^[W][3]i32, size: i32) -> Box_Batch {
	c: [3][W]f32
	half := f32(size) * 0.5
	for lane in 0 ..< W {
		for i in 0 ..< 3 {
			c[i][lane] = (f32(places[lane][i]) + half) * m.grid.cell + m.grid.offset[i]
		}
	}
	e := V((half + BRICK_REACH) * m.grid.cell)
	return {transmute(V)c[0], transmute(V)c[1], transmute(V)c[2], e, e, e}
}

@(private)
prune_margin :: #force_inline proc "contextless" (m: ^Mesher) -> f32 {
	return m.grid.cell * 1e-3
}

@(private)
visit :: proc(m: ^Mesher, level: int, place: [3]i32, begin: int) -> i32 {
	count := len(m.stack) - begin
	hash := program_hash(m.stack[begin:], m.program.constants)
	key := place_key(level, place)
	at := table_find(&m.table, key)
	if level == 1 {
		if at >= 0 && m.blocks[at].hash == hash {
			return at
		}
		if at < 0 {
			if len(m.free_blocks) > 0 {
				at = pop(&m.free_blocks)
				m.blocks[at] = {}
			} else {
				at = i32(len(m.blocks))
				append(&m.blocks, Block{})
			}
			table_put(&m.table, key, at)
		}
		b := &m.blocks[at]
		b.key, b.hash, b.place = key, 0, place
		append(&m.work, Work{hash, at, u32(len(m.work_code)), u32(count)})
		append(&m.work_code, ..m.stack[begin:])
		return at
	}
	if at >= 0 && m.nodes[at].hash == hash {
		return at
	}
	if at < 0 {
		if len(m.free_nodes) > 0 {
			at = pop(&m.free_nodes)
		} else {
			at = i32(len(m.nodes))
			append(&m.nodes, Node{})
		}
		table_put(&m.table, key, at)
	}
	m.nodes[at] = {key = key, hash = hash, child = -1}
	split(m, level, place, begin, count, at)
	return at
}

@(private)
split :: proc(m: ^Mesher, level: int, place: [3]i32, begin, count: int, at: i32) {
	w := m.workers[0]
	size := i32(CELLS << uint(level - 1))
	margin := prune_margin(m)
	base := len(m.stack)
	ends: [9]int
	keep: [8]bool
	places: [8][3]i32
	for from := 0; from < 8; from += W {
		batch: [W][3]i32
		for lane in 0 ..< W {
			o := from + lane
			places[o] = place * 2 + {i32(o & 1), i32((o >> 1) & 1), i32(o >> 2)}
			batch[lane] = places[o] * size
		}
		region := child_region(m, &batch, size)
		store := ensure(&w.interval, count * INTERVAL_STRIDE)
		interval_kernel(m.stack[begin:begin + count], raw_data(m.program.constants), &region, store)
		scalars := ([^]f32)(store)
		for lane in 0 ..< W {
			o := from + lane
			lo, hi := lane_range(scalars, u32(count - 1), lane)
			keep[o] = !(lo > margin || hi < -margin)
			ends[o] = len(m.stack)
			if !keep[o] {
				continue
			}
			clear(&w.code)
			prune_or_copy(m, w, m.stack[begin:begin + count], scalars, lane)
			append(&m.stack, ..w.code[:])
		}
	}
	ends[8] = len(m.stack)
	for o := 7; o >= 0; o -= 1 {
		if keep[o] {
			resize(&m.stack, ends[o + 1])
			child := visit(m, level - 1, places[o], ends[o])
			m.nodes[at].child[o] = child
		}
	}
	resize(&m.stack, base)
}

@(private)
prune_or_copy :: proc(m: ^Mesher, w: ^Worker, code: []Instruction, scalars: [^]f32, lane: int) {
	if m.no_prune {
		append(&w.code, ..code)
		return
	}
	prune_program(code, raw_data(m.program.constants), scalars, lane, prune_margin(m), &w.prune, &w.code)
}

@(private)
descend :: proc(m: ^Mesher) {
	size := i32(CELLS << uint(m.level))
	first, last: [3]i32
	for i in 0 ..< 3 {
		first[i] = floor_div(m.region[0][i], size)
		last[i] = floor_div(m.region[1][i], size)
	}
	for z in first.z ..= last.z {
		for y in first.y ..= last.y {
			for x in first.x ..= last.x {
				clear(&m.stack)
				append(&m.stack, ..m.program.code)
				append(&m.roots, visit(m, m.level, {x, y, z}, 0))
			}
		}
	}
}

@(private)
build_item :: proc(data: rawptr, worker, item: int) {
	m := (^Mesher)(data)
	if sync.atomic_load(&m.made) > overflow_limit(m) {
		return
	}
	context.allocator = locked_allocator(&m.locked)
	build_kernel(m, m.workers[worker], &m.work[item])
	made := 0
	for &brick in m.blocks[m.work[item].block].bricks {
		made += int(brick.count) if brick.state == .Flat || brick.state == .Full else 0
	}
	sync.atomic_add(&m.made, made)
}

@(private)
build_block :: #force_inline proc(m: ^Mesher, w: ^Worker, job: ^Work) {
	b := &m.blocks[job.block]
	code := m.work_code[job.begin:][:job.count]
	margin := prune_margin(m)
	for from := 0; from < 8; from += W {
		batch: [W][3]i32
		for lane in 0 ..< W {
			o := from + lane
			batch[lane] = (b.place * 2 + {i32(o & 1), i32((o >> 1) & 1), i32(o >> 2)}) * CELLS
		}
		region := child_region(m, &batch, CELLS)
		store := ensure(&w.interval, len(code) * INTERVAL_STRIDE)
		interval_run(code, raw_data(m.program.constants), &region, store)
		scalars := ([^]f32)(store)
		for lane in 0 ..< W {
			o := from + lane
			brick := &b.bricks[o]
			lo, hi := lane_range(scalars, u32(len(code) - 1), lane)
			if lo > margin || hi < -margin {
				if brick.state == .Flat || brick.state == .Full {
					b.after |= 1 << uint(o)
				}
				brick^ = {state = .Empty}
				continue
			}
			clear(&w.code)
			prune_or_copy(m, w, code, scalars, lane)
			hash := program_hash(w.code[:], m.program.constants)
			if brick.state != .Unknown && brick.hash == hash {
				continue
			}
			had := brick.state == .Flat || brick.state == .Full
			brick^ = {hash = hash}
			brick_build(w, w.code[:], &m.program, batch[lane], &m.grid, brick, m.no_flat)
			if had || brick.state != .Empty {
				b.after |= 1 << uint(o)
			}
		}
	}
	b.hash = job.hash
}

@(private)
walk :: proc(m: ^Mesher, level: int, at: i32) {
	if at < 0 {
		return
	}
	if level == 1 {
		m.blocks[at].stamp = m.stamp
		append(&m.order, at)
		return
	}
	m.nodes[at].stamp = m.stamp
	for c in m.nodes[at].child {
		walk(m, level - 1, c)
	}
}

@(private)
soil :: proc(m: ^Mesher, place: [3]i32, bricks: u8) {
	for k in 0 ..< 8 {
		step := [3]i32{i32(k & 1), i32((k >> 1) & 1), i32(k >> 2)}
		hit := u8(0)
		for o in 0 ..< 8 {
			if bricks & (1 << uint(o)) == 0 {
				continue
			}
			for j in 0 ..< 8 {
				if (o & j) == k {
					hit |= 1 << uint(o ~ j)
				}
			}
		}
		if hit == 0 {
			continue
		}
		at := table_find(&m.table, place_key(1, place + step))
		if at >= 0 {
			m.blocks[at].stale |= hit
		}
	}
}

@(private)
link :: proc(m: ^Mesher) {
	clear(&m.order)
	clear(&m.stitch)
	for r in m.roots {
		walk(m, m.level, r)
	}
	for &n, i in m.nodes {
		if n.key != 0 && n.stamp != m.stamp {
			table_drop(&m.table, n.key)
			n = {}
			append(&m.free_nodes, i32(i))
		}
	}
	for &b, i in m.blocks {
		if b.key == 0 {
			continue
		}
		if b.stamp != m.stamp {
			table_drop(&m.table, b.key)
			append(&m.gone, b.place)
			b = {}
			append(&m.free_blocks, i32(i))
		}
	}
	for place in m.gone {
		soil(m, place, 0xff)
	}
	clear(&m.gone)
	for at in m.order {
		if m.blocks[at].after != 0 {
			soil(m, m.blocks[at].place, m.blocks[at].after)
			m.blocks[at].after = 0
		}
	}
	for at in m.order {
		b := &m.blocks[at]
		if b.stale == 0 {
			continue
		}
		b.near[0] = at
		for k in 1 ..< 8 {
			step := [3]i32{i32(k & 1), i32((k >> 1) & 1), i32(k >> 2)}
			b.near[k] = table_find(&m.table, place_key(1, b.place - step))
		}
		append(&m.stitch, at)
	}
}

@(private)
near_brick :: #force_inline proc "contextless" (m: ^Mesher, b: ^Block, o, k: int) -> ^Brick {
	at := b.near[k & ~o]
	return &m.blocks[at].bricks[o ~ k] if at >= 0 else nil
}

@(private)
stitch_item :: proc(data: rawptr, worker, item: int) {
	m := (^Mesher)(data)
	context.allocator = locked_allocator(&m.locked)
	stitch_kernel(m, m.workers[worker], &m.blocks[m.stitch[item]])
}

@(private)
stitch_block :: #force_inline proc(m: ^Mesher, w: ^Worker, b: ^Block) {
	for o in 0 ..< 8 {
		if b.stale & (1 << uint(o)) == 0 {
			continue
		}
		brick := &b.bricks[o]
		brick.index_count = 0
		brick.inward = 0
		if brick.state != .Flat && brick.state != .Full {
			continue
		}
		near: [8]^Brick
		for k in 0 ..< 8 {
			near[k] = near_brick(m, b, o, k)
		}
		brick_stitch(w, &near, m.grid.cell)
	}
	b.stale = 0
}

@(private)
layout :: proc(m: ^Mesher) {
	m.thin = {}
	vertices, indices := u32(0), u32(0)
	bounds := core.EMPTY_AABB
	for at in m.order {
		b := &m.blocks[at]
		for &brick in b.bricks {
			for n, k in brick.thin {
				m.thin[k] += int(n)
			}
			if brick.state != .Flat && brick.state != .Full {
				continue
			}
			m.stats.inward += int(brick.inward)
			brick.first_vertex = vertices
			brick.first_index = indices
			vertices += brick.count
			indices += brick.index_count
			bounds = core.aabb_union(bounds, brick.bounds)
			m.stats.bricks += 1
			m.stats.bricks_flat += 1 if brick.state == .Flat || brick.merged else 0
		}
	}
	for n in m.thin {
		m.stats.thin += n
	}
	m.stats.blocks = len(m.order)
	m.stats.bricks_built = 0
	for w in m.workers {
		m.stats.bricks_built += w.built
		w.built = 0
	}
	m.stats.bricks_stitched = len(m.stitch)
	m.stats.vertices = int(vertices)
	m.stats.triangles = int(indices / 3)
	m.extent = bounds
}

@(private)
copy_begin :: proc(m: ^Mesher) {
	non_zero_resize(&m.result.vertices, m.stats.vertices)
	non_zero_resize(&m.result.indices, m.stats.triangles * 3)
	m.result.bounds = m.extent
	start_job(m, .Copy, copy_item, (len(m.order) + COPY_GROUP - 1) / COPY_GROUP, 16)
}

@(private)
finish :: proc(m: ^Mesher) -> bool {
	if missing_walls(m) {
		swell_begin(m)
		m.phase = .Refine
		return false
	}
	m.phase = .Done
	return true
}

@(private)
coarsen :: proc(m: ^Mesher) {
	crew_cancel(&m.crew)
	clear(&m.roots)
	clear(&m.work)
	clear(&m.work_code)
	clear(&m.stack)
	clear(&m.order)
	clear(&m.stitch)
	for w in m.workers {
		w.built = 0
	}
	m.stamp += 1
	m.stats = {}
	m.made = 0
	m.coarser = true
	begin_grid(m, m.grid.cell * COARSER)
}

@(private)
give_up :: proc(m: ^Mesher) {
	crew_cancel(&m.crew)
	forget_all(m)
	clear(&m.order)
	m.over = true
	m.phase = .Idle
}

COPY_GROUP :: 32

@(private)
copy_item :: proc(data: rawptr, worker, item: int) {
	m := (^Mesher)(data)
	from := item * COPY_GROUP
	for at in m.order[from:min(from + COPY_GROUP, len(m.order))] {
		b := &m.blocks[at]
		#no_bounds_check for &brick, o in b.bricks {
			if brick.state != .Flat && brick.state != .Full {
				continue
			}
			runtime.mem_copy_non_overlapping(&m.result.vertices[brick.first_vertex], brick.vertices, int(brick.count) * size_of(core.Vertex))
			if brick.index_count == 0 {
				continue
			}
			base: [8]u32
			for k in 0 ..< 8 {
				if near := near_brick(m, b, o, k); near != nil {
					base[k] = near.first_vertex
				}
			}
			out := ([^]u32)(&m.result.indices[brick.first_index])
			for i in 0 ..< brick.index_count {
				v := brick.indices[i]
				out[i] = base[v >> SLOT_SHIFT] + v & SLOT_MASK
			}
		}
	}
}

@(private)
start_job :: proc(m: ^Mesher, phase: Phase, job: proc(data: rawptr, worker, item: int), count, wake_from: int) {
	m.phase = phase
	wake := count >= wake_from && len(m.workers) > 1
	if wake && m.crew.count == 0 && m.settings.threads != 1 && count >= 4 * wake_from {
		crew_start(&m.crew, len(m.workers))
	}
	crew_begin(&m.crew, job, m, count, wake)
}

@(private)
run_job :: proc(m: ^Mesher, deadline: time.Tick, forever: bool) -> bool {
	for crew_take(&m.crew) {
		if !forever && time.tick_diff(time.tick_now(), deadline) < 0 {
			return false
		}
	}
	for !crew_settled(&m.crew) {
		if !forever && time.tick_diff(time.tick_now(), deadline) < 0 {
			return false
		}
		relax()
	}
	return true
}

mesh_step :: proc(m: ^Mesher, budget_ms: f64) -> (done: bool) {
	context.allocator = locked_allocator(&m.locked)
	forever := budget_ms >= 1e8
	deadline := time.tick_add(time.tick_now(), time.Duration((0 if forever else budget_ms) * 1e6))
	for {
		switch m.phase {
		case .Idle, .Done:
			return true
		case .Descend:
			descend(m)
			start_job(m, .Build, build_item, len(m.work), 8)
		case .Build:
			if !run_job(m, deadline, forever) {
				return false
			}
			if m.made > overflow_limit(m) {
				if m.depth == 0 {
					coarsen(m)
					break
				}
				give_up(m)
				return true
			}
			m.phase = .Link
		case .Link:
			link(m)
			start_job(m, .Stitch, stitch_item, len(m.stitch), 16)
		case .Stitch:
			if !run_job(m, deadline, forever) {
				return false
			}
			m.phase = .Layout
		case .Layout:
			layout(m)
			if m.stats.triangles > triangle_limit(m) {
				if m.depth > 0 {
					give_up(m)
					return true
				}
				if may_coarsen(m) {
					coarsen(m)
					break
				}
				m.coarser = true
			}
			m.stats.capped = m.coarser
			levels := 0
			if !m.coarser && !m.settings.no_refine && too_thin(m) {
				levels = levels_needed(m)
				m.stats.capped = levels == 0
			}
			if levels > 0 {
				tidy(m)
				refine_begin(m, levels)
				m.phase = .Refine
			} else {
				copy_begin(m)
			}
		case .Copy:
			if !run_job(m, deadline, forever) {
				return false
			}
			tidy(m)
			if finish(m) {
				return true
			}
		case .Refine:
			left := budget_ms if forever else max(0, time.duration_milliseconds(time.tick_diff(time.tick_now(), deadline)))
			if !mesh_step(m.finer, left) {
				return false
			}
			lost := m.finer.over || m.finer.stats.triangles == 0
			if m.swells > 0 {
				if !lost {
					m.settled, m.solid = 0, 0
					start_job(m, .Settle, settle_item, (len(m.finer.result.vertices) + SETTLE_GROUP - 1) / SETTLE_GROUP, 4)
				} else if m.finer.over && m.swells < SWELL_TRIES {
					swell_begin(m)
				} else {
					m.stats.capped |= m.finer.over
					m.phase = .Done
					return true
				}
			} else if lost {
				m.stats.capped = true
				copy_begin(m)
			} else {
				refine_end(m)
				if finish(m) {
					return true
				}
			}
		case .Settle:
			if !run_job(m, deadline, forever) {
				return false
			}
			swell_end(m)
			m.phase = .Done
			return true
		}
		if !forever && time.tick_diff(time.tick_now(), deadline) < 0 {
			return m.phase == .Done
		}
	}
}

@(private)
tidy :: proc(m: ^Mesher) {
	live, taken := 0, 0
	for at in m.order {
		for &brick in m.blocks[at].bricks {
			live += brick_bytes(&brick)
		}
	}
	for w in m.workers {
		taken += w.arena.taken
	}
	if taken < live * 3 + 4 * ARENA_CHUNK {
		return
	}
	fresh: Arena
	for at in m.order {
		for &brick in m.blocks[at].bricks {
			brick_move(&brick, &fresh)
		}
	}
	for w in m.workers {
		arena_free(&w.arena)
	}
	m.workers[0].arena = fresh
}

@(private)
brick_bytes :: proc "contextless" (b: ^Brick) -> int {
	if b.state != .Flat && b.state != .Full {
		return 0
	}
	n := int(b.count) * size_of(core.Vertex) + size_of([SIDE * SIDE]u16) + int(b.fan_count) * size_of(Fan) + int(b.index_count) * 4 + 4 * ARENA_ALIGN
	return n + size_of([512]u16) if b.refs != nil else n
}

@(private)
brick_move :: proc(b: ^Brick, to: ^Arena) {
	if b.state != .Flat && b.state != .Full {
		return
	}
	move :: proc(p: ^$T, bytes: int, to: ^Arena) {
		if bytes == 0 || p^ == nil {
			return
		}
		fresh := arena_take(to, bytes)
		runtime.mem_copy_non_overlapping(fresh, rawptr(p^), bytes)
		p^ = T(fresh)
	}
	move(&b.vertices, int(b.count) * size_of(core.Vertex), to)
	move(&b.rows, size_of([SIDE * SIDE]u16), to)
	move(&b.refs, size_of([512]u16), to)
	move(&b.fans, int(b.fan_count) * size_of(Fan), to)
	move(&b.indices, int(b.index_count) * 4, to)
}
