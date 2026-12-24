package gfx

import "base:builtin"
import "base:runtime"
import "core:math/linalg"
import "core:sync"
import "core:time"
import "z:core"

LOD_PIXELS :: f32(0.25)
LOD_WAIT :: 4
LOD_HELD_BYTES :: 96 << 20

@(private)
lod_allocator :: proc() -> runtime.Allocator {
	return runtime.default_allocator()
}

@(private)
Lod :: struct {
	indices: Gpu_Buffer,
	count:   u32,
	error:   f32,
}

@(private)
Lod_Source :: struct {
	vertices: []core.Vertex,
	indices:  [dynamic]u32,
	born:     u64,
	seen:     u64,
}

@(private)
Lod_Job :: struct {
	mesh:    u64,
	version: u64,
	work:    Simplifier,
	cancel:  bool,
	done:    bool,
}

@(private)
Lod_Crew :: struct {
	lock:    sync.Mutex,
	queue:   [dynamic]^Lod_Job,
	jobs:    [dynamic]^Lod_Job,
	held:    int,
	waiting: bool,
	hands:   Lod_Hands,
}

@(private)
source_bytes :: proc(s: ^Lod_Source) -> int {
	return len(s.vertices) * size_of(core.Vertex) + len(s.indices) * size_of(u32)
}

@(private)
source_free :: proc(c: ^Lod_Crew, s: ^Lod_Source) {
	c.held -= source_bytes(s)
	context.allocator = lod_allocator()
	delete(s.vertices)
	delete(s.indices)
	s^ = {}
}

@(private)
lod_forget :: proc(r: ^Renderer, id: u64, m: ^Mesh_Slot) {
	if m.source.vertices != nil {
		source_free(&r.lods, &m.source)
	}
	for &l in m.lods {
		drop_buffer(&l.indices)
		l = {}
	}
	for j in r.lods.jobs {
		if j.mesh == id {
			sync.atomic_store(&j.cancel, true)
		}
	}
}

@(private)
lod_offer :: proc(r: ^Renderer, m: ^Mesh_Slot, vertices: []core.Vertex, indices: []u32) {
	if r.lod_off || len(indices) < LOD_LEAST * 3 {
		return
	}
	c := &r.lods
	need := len(vertices) * size_of(core.Vertex) + len(indices) * size_of(u32)
	for c.held + need > LOD_HELD_BYTES {
		oldest: ^Mesh_Slot
		for _, &other in r.meshes {
			if other.source.vertices != nil && other.source.seen != r.frame_index && (oldest == nil || other.source.born < oldest.source.born) {
				oldest = &other
			}
		}
		if oldest == nil {
			return
		}
		source_free(c, &oldest.source)
	}
	context.allocator = lod_allocator()
	m.source = {
		vertices = make([]core.Vertex, len(vertices)),
		born     = r.frame_index,
	}
	copy(m.source.vertices, vertices)
	builtin.reserve(&m.source.indices, len(indices))
	append(&m.source.indices, ..indices)
	c.held += need
}

@(private)
lod_start :: proc(r: ^Renderer, id: u64, m: ^Mesh_Slot) {
	c := &r.lods
	c.held -= source_bytes(&m.source)
	context.allocator = lod_allocator()
	j := new(Lod_Job)
	j.mesh = id
	j.version = m.version
	j.work.vertices = m.source.vertices
	j.work.indices = m.source.indices
	j.work.reach = linalg.length(m.bounds.max - m.bounds.min)
	m.source = {}
	builtin.append(&c.jobs, j)
	sync.lock(&c.lock)
	builtin.append(&c.queue, j)
	sync.unlock(&c.lock)
	lod_call_hands(c)
}

@(private)
lod_work :: proc(j: ^Lod_Job, budget_ms: f64) -> (done: bool) {
	context.allocator = lod_allocator()
	start := time.tick_now()
	for {
		if sync.atomic_load(&j.cancel) || simplify_step(&j.work, 0) {
			sync.atomic_store(&j.done, true)
			return true
		}
		if budget_ms > 0 && time.duration_milliseconds(time.tick_since(start)) >= budget_ms {
			return false
		}
	}
}

@(private)
lod_collect :: proc(r: ^Renderer) {
	c := &r.lods
	#reverse for j, i in c.jobs {
		if !sync.atomic_load(&j.done) {
			continue
		}
		m, found := &r.meshes[j.mesh]
		if found && m.version == j.version && !j.cancel {
			before := int(m.count)
			for list, level in j.work.levels {
				if len(list) == 0 || len(list) * 4 > before * 3 {
					continue
				}
				l := &m.lods[level]
				reserve_buffer(r, &l.indices, {.Index}, len(list) * 4, true)
				write_buffer(r, &l.indices, list)
				l.count = u32(len(list))
				l.error = j.work.errors[level]
				before = len(list)
			}
			r.lod_ready += 1
		}
		r.lod_ms += f32(time.duration_milliseconds(j.work.busy))
		context.allocator = lod_allocator()
		simplify_free(&j.work)
		free(j)
		builtin.unordered_remove(&c.jobs, i)
	}
}

@(private)
lod_tick :: proc(r: ^Renderer, list: ^core.Draw_List) {
	c := &r.lods
	c.waiting = false
	lod_pump(c)
	if len(c.jobs) > 0 {
		lod_collect(r)
	}
	if c.held > 0 {
		for &vp in list.viewports {
			for &it in vp.items {
				m, found := &r.meshes[it.mesh]
				if !found || m.source.vertices == nil {
					continue
				}
				m.source.seen = r.frame_index
				if r.frame_index - m.source.born >= LOD_WAIT {
					lod_start(r, it.mesh, m)
				} else {
					c.waiting = true
				}
			}
		}
	}
}

@(private)
lod_stop :: proc(r: ^Renderer) {
	c := &r.lods
	for j in c.jobs {
		sync.atomic_store(&j.cancel, true)
	}
	lod_send_home(c)
	context.allocator = lod_allocator()
	for j in c.jobs {
		simplify_free(&j.work)
		free(j)
	}
	delete(c.jobs)
	delete(c.queue)
	c.jobs, c.queue = {}, {}
}

@(private)
lod_level :: proc(m: ^Mesh_Slot, unit_px: f32) -> (level: i8) {
	level = -1
	for &l, i in m.lods {
		if l.count > 0 && l.error * unit_px <= LOD_PIXELS {
			level = i8(i)
		}
	}
	return
}

@(private)
lod_pick :: proc(m: ^core.Mat4, bounds: core.Aabb, back, eye: core.Vec3, ortho: bool, unit_px: f32) -> f32 {
	grow := max(linalg.length(m[0].xyz), linalg.length(m[1].xyz), linalg.length(m[2].xyz))
	if ortho {
		return unit_px * grow
	}
	mid := (bounds.min + bounds.max) * 0.5
	near := linalg.dot(eye - mid, back) - linalg.length(bounds.max - bounds.min) * 0.5
	return unit_px * grow / near if near > 0 else max(f32)
}
