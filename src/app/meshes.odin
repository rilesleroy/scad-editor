package app

import "core:hash"
import "core:time"
import "z:core"
import "z:ecad"
import "z:gfx"
import "z:sdf"
import "z:views"

WEB :: ODIN_OS == .JS
WORKERS :: 6
CACHE_BYTES :: 128 << 20 when WEB else 384 << 20
STEP_MS :: 5.0 when WEB else 7.0
COARSE_CELLS :: 44 when WEB else 60
NET_MIX :: u64(0x9e3779b97f4a7c15)

Quality :: enum u8 {
	None,
	Coarse,
	Fine,
}

Entry :: struct {
	hash:    u64,
	quality: Quality,
	mesh:    core.Mesh,
	bytes:   int,
	used:    u64,
	thin:    bool,
}

Worker :: struct {
	key:     u64,
	quality: Quality,
	mesher:  ^sdf.Mesher,
	used:    u64,
}

Job :: struct {
	active:  bool,
	hash:    u64,
	key:     u64,
	quality: Quality,
	worker:  int,
}

Want :: struct {
	hash:  u64,
	key:   u64,
	part:  int,
	shown: bool,
}

Meshes :: struct {
	renderer:       ^gfx.Renderer,
	entries:        map[u64]^Entry,
	latest:         map[u64]u64,
	workers:        [WORKERS]Worker,
	job:            Job,
	wants:          [dynamic]Want,
	frame:          u64,
	bytes:          int,
	cap:            int,
	net:            int,
	materials_hash: u64,
	built:          int,
	pending:        bool,
}

meshes_init :: proc(m: ^Meshes, renderer: ^gfx.Renderer) {
	m^ = {
		renderer = renderer,
		cap      = CACHE_BYTES,
		net      = -1,
	}
	m.entries = make(map[u64]^Entry)
	m.latest = make(map[u64]u64)
	m.wants = make([dynamic]Want)
}

meshes_free :: proc(m: ^Meshes) {
	for _, e in m.entries {
		core.mesh_destroy(&e.mesh)
		free(e)
	}
	delete(m.entries)
	delete(m.latest)
	delete(m.wants)
	for &w in m.workers {
		if w.mesher != nil {
			sdf.mesher_free(w.mesher)
			free(w.mesher)
		}
	}
	m^ = {}
}

mesh_bytes :: proc(mesh: ^core.Mesh) -> int {
	return len(mesh.vertices) * size_of(core.Vertex) + len(mesh.indices) * size_of(u32)
}

meshes_store :: proc(m: ^Meshes, id: u64, mesh: ^core.Mesh, quality: Quality) -> ^Entry {
	e, found := m.entries[id]
	if !found {
		e = new(Entry)
		e.hash = id
		m.entries[id] = e
	}
	m.bytes -= e.bytes
	clear(&e.mesh.vertices)
	clear(&e.mesh.indices)
	append(&e.mesh.vertices, ..mesh.vertices[:])
	append(&e.mesh.indices, ..mesh.indices[:])
	shrink(&e.mesh.vertices)
	shrink(&e.mesh.indices)
	e.mesh.bounds = mesh.bounds
	e.quality = quality
	e.bytes = mesh_bytes(&e.mesh)
	e.used = m.frame
	m.bytes += e.bytes
	if m.renderer != nil {
		gfx.mesh_put(m.renderer, id, &e.mesh)
	}
	return e
}

meshes_forget :: proc(m: ^Meshes, id: u64) {
	e, found := m.entries[id]
	if !found {
		return
	}
	m.bytes -= e.bytes
	if m.renderer != nil {
		gfx.mesh_drop(m.renderer, id)
	}
	core.mesh_destroy(&e.mesh)
	free(e)
	delete_key(&m.entries, id)
}

part_mesh_id :: proc(p: ^core.Part_Out, net: int) -> u64 {
	if p.kind == .Board && net >= 0 {
		return p.hash ~ (u64(net) + 1) * NET_MIX
	}
	return p.hash
}

meshes_want :: proc(m: ^Meshes, scene: ^core.Scene, shown: []bool) {
	clear(&m.wants)
	if scene == nil {
		return
	}
	seen := make(map[core.Node_Id]u32, len(scene.parts), context.temp_allocator)
	for &p, i in scene.parts {
		nth := seen[p.node]
		seen[p.node] = nth + 1
		append(&m.wants, Want{part_mesh_id(&p, m.net), u64(p.node) | u64(nth) << 32, i, i >= len(shown) || shown[i]})
	}
}

wanted :: proc(m: ^Meshes, id: u64) -> bool {
	for w in m.wants {
		if w.hash == id {
			return true
		}
	}
	return false
}

mesh_thin :: proc(m: ^Meshes, id: u64) -> bool {
	e, found := m.entries[id]
	return found && e.thin
}

quality_of :: proc(m: ^Meshes, id: u64) -> Quality {
	e, found := m.entries[id]
	return e.quality if found else .None
}

next_want :: proc(m: ^Meshes, live: bool) -> (index: int, quality: Quality) {
	for shown in ([2]bool{true, false}) {
		for w, i in m.wants {
			if w.shown == shown && quality_of(m, w.hash) == .None {
				return i, .Coarse
			}
		}
		if live {
			return -1, .None
		}
		for w, i in m.wants {
			if w.shown == shown && quality_of(m, w.hash) == .Coarse {
				return i, .Fine
			}
		}
	}
	return -1, .None
}

worker_for :: proc(m: ^Meshes, key: u64, quality: Quality) -> int {
	oldest := 0
	for &w, i in m.workers {
		if w.mesher != nil && w.key == key && w.quality == quality {
			return i
		}
		if w.used < m.workers[oldest].used {
			oldest = i
		}
	}
	w := &m.workers[oldest]
	if w.mesher == nil {
		w.mesher = new(sdf.Mesher)
		sdf.mesher_init(w.mesher)
	}
	w.key = key
	w.quality = quality
	return oldest
}

start_job :: proc(m: ^Meshes, scene: ^core.Scene, index: int, quality: Quality) {
	w := m.wants[index]
	p := &scene.parts[w.part]
	if p.kind == .Board && p.board >= 0 && p.board < len(scene.boards) {
		mesh := ecad.board_mesh(&scene.boards[p.board], m.net)
		meshes_store(m, w.hash, &mesh, .Fine)
		core.mesh_destroy(&mesh)
		m.latest[w.key] = w.hash
		m.built += 1
		return
	}
	at := worker_for(m, w.key, quality)
	cells := COARSE_CELLS if quality == .Coarse else views.fine_cells(scene, p)
	m.workers[at].used = m.frame
	sdf.mesh_begin(m.workers[at].mesher, &p.tape, {cell = sdf.auto_cell(p.tape.bounds, cells), max_cells = 1 << 30, no_refine = quality == .Coarse})
	m.job = {true, w.hash, w.key, quality, at}
}

meshes_update :: proc(m: ^Meshes, scene: ^core.Scene, shown: []bool, live: bool, budget_ms: f64) {
	m.frame += 1
	meshes_want(m, scene, shown)
	start := time.tick_now()
	for {
		left := budget_ms - time.duration_milliseconds(time.tick_since(start))
		if left <= 0 {
			break
		}
		if m.job.active && m.job.quality == .Fine && (live || !wanted(m, m.job.hash)) {
			m.job.active = false
		}
		if !m.job.active {
			index, quality := next_want(m, live)
			if index < 0 {
				break
			}
			start_job(m, scene, index, quality)
			continue
		}
		mesher := m.workers[m.job.worker].mesher
		if !sdf.mesh_step(mesher, left) {
			break
		}
		e := meshes_store(m, m.job.hash, sdf.mesh_result(mesher), m.job.quality)
		e.thin = m.job.quality == .Fine && mesher.stats.capped && mesher.stats.thin > 0
		m.latest[m.job.key] = m.job.hash
		m.job.active = false
		m.built += 1
	}
	index, _ := next_want(m, live)
	m.pending = m.job.active || index >= 0
	for w in m.wants {
		if e, found := m.entries[w.hash]; found {
			e.used = m.frame
			m.latest[w.key] = w.hash
		} else if old, known := m.latest[w.key]; known {
			if e2, kept := m.entries[old]; kept {
				e2.used = m.frame
			}
		}
	}
	meshes_trim(m)
}

meshes_trim :: proc(m: ^Meshes) {
	for m.bytes > m.cap {
		oldest: ^Entry
		for _, e in m.entries {
			if e.used + 1 < m.frame && (oldest == nil || e.used < oldest.used) {
				oldest = e
			}
		}
		if oldest == nil {
			return
		}
		meshes_forget(m, oldest.hash)
	}
	if len(m.latest) > 4096 {
		clear(&m.latest)
	}
}

mesh_shown :: proc(m: ^Meshes, w: Want) -> u64 {
	if w.hash in m.entries {
		return w.hash
	}
	old, known := m.latest[w.key]
	return old if known && old in m.entries else 0
}

meshes_materials :: proc(m: ^Meshes, scene: ^core.Scene) {
	if scene == nil || m.renderer == nil || len(scene.materials) == 0 {
		return
	}
	h := u64(len(scene.materials))
	for &x in scene.materials {
		values := [7]f32{x.color.r, x.color.g, x.color.b, x.metal, x.rough, x.clear, x.emit}
		h = hash.fnv64a(([^]u8)(&values)[:size_of(values)], h ~ 0xcbf29ce484222325)
	}
	if h != m.materials_hash {
		m.materials_hash = h
		gfx.materials_put(m.renderer, scene.materials[:])
	}
}
