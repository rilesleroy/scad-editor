package gfx

import "core:math/linalg"
import "vendor:wgpu"
import "z:core"

MAX_MESH_BYTES :: 256 << 20

@(private)
Mesh_Slot :: struct {
	vertices: Gpu_Buffer,
	indices:  Gpu_Buffer,
	count:    u32,
	bounds:   core.Aabb,
	closed:   bool,
	version:  u64,
	source:   Lod_Source,
	lods:     [LOD_LEVELS]Lod,
	pick:     i8,
	stamp:    u64,
}

@(private)
Gpu_Material :: struct {
	color: core.Vec3,
	metal: f32,
	rough: f32,
	clear: f32,
	emit:  f32,
	pad:   f32,
}

@(private)
mesh_shape :: proc(m: ^core.Mesh) -> (closed, inside_out: bool) {
	origin := (m.bounds.min + m.bounds.max) * 0.5
	total: core.Vec3
	area, volume: f32
	verts := m.vertices[:]
	for i := 0; i + 2 < len(m.indices); i += 3 {
		a := verts[m.indices[i]].pos - origin
		b := verts[m.indices[i + 1]].pos - origin
		c := verts[m.indices[i + 2]].pos - origin
		n := linalg.cross(b - a, c - a)
		total += n
		area += linalg.length(n)
		volume += linalg.dot(a, n)
	}
	closed = area > 0 && linalg.length(total) < area * 2e-3
	inside_out = closed && volume < 0
	return
}

mesh_put :: proc(r: ^Renderer, id: u64, m: ^core.Mesh) {
	if r.state != .Ready || m == nil {
		return
	}
	context.allocator = r.ctx.allocator
	vertex_bytes := len(m.vertices) * size_of(core.Vertex)
	index_count := len(m.indices) / 3 * 3
	if vertex_bytes == 0 || index_count == 0 {
		mesh_drop(r, id)
		return
	}
	if vertex_bytes > MAX_MESH_BYTES || index_count * 4 > MAX_MESH_BYTES {
		r.stats.rejected_meshes += 1
		return
	}
	for i in m.indices[:index_count] {
		if int(i) >= len(m.vertices) {
			r.stats.rejected_meshes += 1
			return
		}
	}
	slot := r.meshes[id]
	lod_forget(r, id, &slot)
	r.mesh_version += 1
	slot.version = r.mesh_version
	slot.count = u32(index_count)
	slot.bounds = core.EMPTY_AABB
	for v in m.vertices {
		core.aabb_add(&slot.bounds, v.pos)
	}
	inside_out: bool
	slot.closed, inside_out = mesh_shape(m)
	for b in ([2]^Gpu_Buffer{&slot.vertices, &slot.indices}) {
		need := vertex_bytes if b == &slot.vertices else index_count * 4
		if b.size > need * 4 + 4096 {
			drop_buffer(b)
		}
		reserve_buffer(r, b, {.Vertex} if b == &slot.vertices else {.Index}, need, b.handle == nil)
	}
	write_buffer(r, &slot.vertices, m.vertices[:])
	if inside_out {
		turned := make([]u32, index_count, context.temp_allocator)
		copy(turned, m.indices[:index_count])
		for i := 0; i < index_count; i += 3 {
			turned[i], turned[i + 1] = turned[i + 1], turned[i]
		}
		write_buffer(r, &slot.indices, turned)
		lod_offer(r, &slot, m.vertices[:], turned)
	} else {
		write_buffer(r, &slot.indices, m.indices[:index_count])
		lod_offer(r, &slot, m.vertices[:], m.indices[:index_count])
	}
	r.meshes[id] = slot
}

mesh_drop :: proc(r: ^Renderer, id: u64) {
	slot, found := r.meshes[id]
	if !found {
		return
	}
	lod_forget(r, id, &slot)
	drop_buffer(&slot.vertices)
	drop_buffer(&slot.indices)
	delete_key(&r.meshes, id)
	r.mesh_version += 1
}

mesh_has :: proc(r: ^Renderer, id: u64) -> bool {
	return id in r.meshes
}

materials_put :: proc(r: ^Renderer, m: []core.Material) {
	if r.device == nil || len(m) == 0 {
		return
	}
	list := make([]Gpu_Material, len(m), context.temp_allocator)
	for v, i in m {
		list[i] = {v.color, v.metal, v.rough, v.clear, v.emit, 0}
	}
	bytes := len(list) * size_of(Gpu_Material)
	if bytes != r.materials.size {
		drop_buffer(&r.materials)
		reserve_buffer(r, &r.materials, {.Storage}, bytes, true)
		for &v in r.views {
			drop_group(&v.surface_group)
		}
	}
	write_buffer(r, &r.materials, list)
	r.material_count = len(m)
	r.material_version += 1
}

@(private)
bind_mesh :: proc(pass: wgpu.RenderPassEncoder, m: ^Mesh_Slot, level: i8) -> (count: u32) {
	indices := &m.indices
	count = m.count
	if level >= 0 {
		indices = &m.lods[level].indices
		count = m.lods[level].count
	}
	wgpu.RenderPassEncoderSetVertexBuffer(pass, 0, m.vertices.handle, 0, u64(m.vertices.size))
	wgpu.RenderPassEncoderSetIndexBuffer(pass, indices.handle, .Uint32, 0, u64(indices.size))
	return
}
