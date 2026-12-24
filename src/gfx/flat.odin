package gfx

import "base:builtin"
import "core:mem"
import "vendor:wgpu"
import "z:core"

#assert(size_of(core.Prim) == 112)

@(private)
Ui_Uniform :: struct {
	size:       core.Vec2,
	scale:      f32,
	spread:     f32,
	pointer:    core.Vec2,
	atlas:      core.Vec2,
	reduce:     f32,
	linear_out: f32,
	levels:     f32,
	pad:        f32,
}

@(private)
Blit_Uniform :: struct {
	texel:      core.Vec2,
	linear_out: f32,
	pad:        f32,
}

@(private)
Glass_Group :: struct {
	box:   core.Vec4,
	first: u32,
	count: u32,
	clip:  u32,
	pad:   u32,
}

@(private)
Glass_Pane :: struct {
	rect:    core.Vec4,
	tint:    core.Vec4,
	radius:  f32,
	press:   f32,
	opacity: f32,
	pad:     f32,
}

@(private)
Batch :: struct {
	glass: bool,
	first: u32,
	count: u32,
}

@(private)
Flat_State :: struct {
	prims:         [dynamic]core.Prim,
	old_prims:     [dynamic]core.Prim,
	clips:         [dynamic]core.Vec4,
	old_clips:     [dynamic]core.Vec4,
	groups:        [dynamic]Glass_Group,
	panes:         [dynamic]Glass_Pane,
	batches:       [dynamic]Batch,
	taken:         [dynamic]bool,
	base_count:    int,
	old_base:      int,
	top_values:    Ui_Uniform,
	top_hash:      u64,
	canvas_hash:   u64,
	blur_live:     bool,
	prim_buffer:   Gpu_Buffer,
	clip_buffer:   Gpu_Buffer,
	group_buffer:  Gpu_Buffer,
	pane_buffer:   Gpu_Buffer,
	canvas_values: Gpu_Buffer,
	final_values:  Gpu_Buffer,
	blit_values:   Gpu_Buffer,
	halve_values:  [BLUR_LEVELS]Gpu_Buffer,
	size:          [2]u32,
	canvas:        Target,
	blur:          wgpu.Texture,
	blur_view:     wgpu.TextureView,
	blur_mips:     [BLUR_LEVELS]wgpu.TextureView,
	output:        Target,
	canvas_group:  wgpu.BindGroup,
	final_group:   wgpu.BindGroup,
	glass_group:   wgpu.BindGroup,
	blit_group:    wgpu.BindGroup,
	halve_group:   [BLUR_LEVELS]wgpu.BindGroup,
}

@(private)
flat_drop_sized :: proc(f: ^Flat_State) {
	drop_target(&f.canvas)
	drop_target(&f.output)
	for &v in f.blur_mips {
		if v != nil {
			wgpu.TextureViewRelease(v)
			v = nil
		}
	}
	if f.blur_view != nil {
		wgpu.TextureViewRelease(f.blur_view)
		f.blur_view = nil
	}
	if f.blur != nil {
		wgpu.TextureDestroy(f.blur)
		wgpu.TextureRelease(f.blur)
		f.blur = nil
	}
	drop_group(&f.glass_group)
	drop_group(&f.blit_group)
	for &g in f.halve_group {
		drop_group(&g)
	}
}

@(private)
flat_drop :: proc(f: ^Flat_State) {
	flat_drop_sized(f)
	drop_group(&f.canvas_group)
	drop_group(&f.final_group)
	for b in ([?]^Gpu_Buffer{&f.prim_buffer, &f.clip_buffer, &f.group_buffer, &f.pane_buffer, &f.canvas_values, &f.final_values, &f.blit_values}) {
		drop_buffer(b)
	}
	for &b in f.halve_values {
		drop_buffer(&b)
	}
	delete(f.prims)
	delete(f.old_prims)
	delete(f.clips)
	delete(f.old_clips)
	delete(f.groups)
	delete(f.panes)
	delete(f.batches)
	delete(f.taken)
	f^ = {}
}

@(private)
flat_targets :: proc(r: ^Renderer, f: ^Flat_State, size: [2]u32) {
	if f.size == size && f.canvas.view != nil {
		return
	}
	flat_drop_sized(f)
	f.size = size
	f.canvas_hash = 0
	f.blur_live = false
	f.canvas = make_target(r, size, CANVAS_FORMAT)
	half := [2]u32{max(size.x / 2, 1), max(size.y / 2, 1)}
	f.blur = wgpu.DeviceCreateTexture(
		r.device,
		&{
			usage = {.RenderAttachment, .TextureBinding},
			dimension = ._2D,
			size = {max(half.x, 1 << (BLUR_LEVELS - 1)), max(half.y, 1 << (BLUR_LEVELS - 1)), 1},
			format = HDR,
			mipLevelCount = BLUR_LEVELS,
			sampleCount = 1,
		},
	)
	f.blur_view = wgpu.TextureCreateView(f.blur)
	for &v, i in f.blur_mips {
		v = wgpu.TextureCreateView(f.blur, &{format = HDR, dimension = ._2D, baseMipLevel = u32(i), mipLevelCount = 1, arrayLayerCount = 1, aspect = .All})
	}
	blit := Blit_Uniform{{1 / f32(size.x), 1 / f32(size.y)}, 1 if r.linear_out else 0, 0}
	write_uniform(r, &f.blit_values, &blit)
	f.blit_group = make_group(r, r.layouts[.Blit], {f.blit_values.handle, f.canvas.view, r.linear})
	for i in 0 ..< BLUR_LEVELS {
		source := blur_size(f, i - 1) if i > 0 else size
		value := Blit_Uniform{{1 / f32(source.x), 1 / f32(source.y)}, 0, 0}
		write_uniform(r, &f.halve_values[i], &value)
		f.halve_group[i] = make_group(r, r.layouts[.Blit], {f.halve_values[i].handle, f.canvas.view if i == 0 else f.blur_mips[i - 1], r.linear})
	}
}

@(private)
blur_size :: proc(f: ^Flat_State, level: int) -> [2]u32 {
	floor := u32(1) << (BLUR_LEVELS - 1)
	return {max(max(f.size.x / 2, floor) >> uint(level), 1), max(max(f.size.y / 2, floor) >> uint(level), 1)}
}

@(private)
glass_shown :: proc(p: ^core.Prim) -> bool {
	return p.uv.x > 0.002 && p.rect.z > 0 && p.rect.w > 0
}

@(private)
flat_layer :: proc(f: ^Flat_State, prims: []core.Prim) {
	clear(&f.taken)
	builtin.resize(&f.taken, len(prims))
	for &p, i in prims {
		if p.kind != .Glass {
			at := u32(len(f.prims))
			append(&f.prims, p)
			n := len(f.batches)
			if n > 0 && !f.batches[n - 1].glass {
				f.batches[n - 1].count += 1
			} else {
				append(&f.batches, Batch{false, at, 1})
			}
			continue
		}
		if f.taken[i] || !glass_shown(&p) {
			continue
		}
		group := Glass_Group {
			first = u32(len(f.panes)),
			clip  = p.clip,
		}
		lo, hi := core.Vec2(max(f32)), core.Vec2(min(f32))
		last := len(prims) if p.merge != 0 else i + 1
		for j in i ..< last {
			q := &prims[j]
			if q.kind != .Glass || !glass_shown(q) || (j != i && q.merge != p.merge) {
				continue
			}
			f.taken[j] = true
			group.count += 1
			for axis in 0 ..< 2 {
				lo[axis] = min(lo[axis], q.rect[axis])
				hi[axis] = max(hi[axis], q.rect[axis] + q.rect[axis + 2])
			}
			append(&f.panes, Glass_Pane{q.rect, q.color, q.radius, clamp(q.press, 0, 1), clamp(q.uv.x, 0, 1), 0})
		}
		group.box = {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
		at := u32(len(f.groups))
		append(&f.groups, group)
		n := len(f.batches)
		if n > 0 && f.batches[n - 1].glass {
			f.batches[n - 1].count += 1
		} else {
			append(&f.batches, Batch{true, at, 1})
		}
	}
}

@(private)
same_bytes :: proc(a, b: []$T) -> bool {
	return len(a) == len(b) && (len(a) == 0 || mem.compare_ptrs(raw_data(a), raw_data(b), len(a) * size_of(T)) == 0)
}

@(private)
flat_prepare :: proc(r: ^Renderer, f: ^Flat_State, list: ^core.Draw_List) -> (base_dirty, top_dirty: bool) {
	f.prims, f.old_prims = f.old_prims, f.prims
	f.clips, f.old_clips = f.old_clips, f.clips
	f.old_base = f.base_count
	clear(&f.prims)
	clear(&f.clips)
	clear(&f.groups)
	clear(&f.panes)
	clear(&f.batches)
	append(&f.prims, ..list.prims[.Base][:])
	f.base_count = len(f.prims)
	flat_layer(f, list.prims[.Glass][:])
	flat_layer(f, list.prims[.Overlay][:])
	append(&f.clips, ..list.clips[:])
	if len(f.clips) == 0 {
		append(&f.clips, core.Vec4{0, 0, 1e6, 1e6})
	}
	if len(f.prims) == 0 {
		append(&f.prims, core.Prim{})
	}
	clips_same := same_bytes(f.clips[:], f.old_clips[:])
	base_dirty = !clips_same || !same_bytes(f.prims[:f.base_count], f.old_prims[:f.old_base])
	top_same := f.old_base <= len(f.old_prims) && same_bytes(f.prims[f.base_count:], f.old_prims[f.old_base:])
	h := hash_bytes(3, raw_data(f.groups), len(f.groups) * size_of(Glass_Group))
	h = hash_bytes(h, raw_data(f.panes), len(f.panes) * size_of(Glass_Pane))
	h = hash_bytes(h, raw_data(f.batches), len(f.batches) * size_of(Batch))
	pointer := list.pointer if len(f.groups) > 0 else core.Vec2{}
	atlas := core.Vec2{f32(font_set.file.width), f32(font_set.file.height)}
	scale := list.scale if list.scale > 0 else 1
	f.top_values = {
		size       = {f32(f.size.x), f32(f.size.y)},
		scale      = scale,
		spread     = FONT_SPREAD,
		pointer    = pointer * scale,
		atlas      = atlas,
		reduce     = 1 if list.reduce_transparency else 0,
		linear_out = 1 if r.linear_out else 0,
		levels     = BLUR_LEVELS,
	}
	h = hash_value(h, f.top_values)
	top_dirty = !clips_same || !top_same || h != f.top_hash
	f.top_hash = h
	return
}

@(private)
flat_upload :: proc(r: ^Renderer, f: ^Flat_State) {
	fresh := reserve_buffer(r, &f.prim_buffer, {.Storage}, max(len(f.prims), 64) * size_of(core.Prim))
	fresh |= reserve_buffer(r, &f.clip_buffer, {.Storage}, max(len(f.clips), 16) * size_of(core.Vec4))
	write_buffer(r, &f.prim_buffer, f.prims[:])
	write_buffer(r, &f.clip_buffer, f.clips[:])
	write_uniform(r, &f.final_values, &f.top_values)
	below := f.top_values
	below.linear_out = 0
	write_uniform(r, &f.canvas_values, &below)
	if fresh || f.canvas_group == nil {
		drop_group(&f.canvas_group)
		drop_group(&f.final_group)
		f.canvas_group = make_group(r, r.layouts[.Ui], {f.canvas_values.handle, f.prim_buffer.handle, f.clip_buffer.handle})
		f.final_group = make_group(r, r.layouts[.Ui], {f.final_values.handle, f.prim_buffer.handle, f.clip_buffer.handle})
	}
	if len(f.groups) > 0 {
		grown := reserve_buffer(r, &f.group_buffer, {.Storage}, max(len(f.groups), 16) * size_of(Glass_Group))
		grown |= reserve_buffer(r, &f.pane_buffer, {.Storage}, max(len(f.panes), 32) * size_of(Glass_Pane))
		write_buffer(r, &f.group_buffer, f.groups[:])
		write_buffer(r, &f.pane_buffer, f.panes[:])
		if grown {
			drop_group(&f.glass_group)
		}
		if f.glass_group == nil {
			f.glass_group = make_group(r, r.layouts[.Glass], {f.canvas.view, f.blur_view, r.linear, f.group_buffer.handle, f.pane_buffer.handle})
		}
	}
}

@(private)
flat_blur :: proc(r: ^Renderer, f: ^Flat_State) {
	for i in 0 ..< BLUR_LEVELS {
		p := open_pass(r, .Blur, blur_size(f, i), {color_target(f.blur_mips[i])})
		draw_screen(r, p, .Halve, f.halve_group[i])
		close_pass(r, p)
	}
	f.blur_live = true
}

@(private)
draw_prims :: proc(r: ^Renderer, p: Open_Pass, group: wgpu.BindGroup, pipe: Pipe, first, count: u32) {
	if count == 0 {
		return
	}
	wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[pipe])
	wgpu.RenderPassEncoderSetBindGroup(p.handle, 0, group)
	wgpu.RenderPassEncoderSetBindGroup(p.handle, 1, r.font_group)
	wgpu.RenderPassEncoderDraw(p.handle, 6, count, 0, first)
	count_draw(r, p.kind, int(count) * 2)
}

@(private)
flat_final :: proc(r: ^Renderer, f: ^Flat_State, target: wgpu.TextureView) {
	p := open_pass(r, .Final, f.size, {color_target(target)})
	draw_screen(r, p, .Blit, f.blit_group)
	for b in f.batches {
		if b.count == 0 {
			continue
		}
		if !b.glass {
			draw_prims(r, p, f.final_group, .Prim_Final, b.first, b.count)
			continue
		}
		wgpu.RenderPassEncoderSetPipeline(p.handle, r.pipes[.Glass])
		wgpu.RenderPassEncoderSetBindGroup(p.handle, 0, f.final_group)
		wgpu.RenderPassEncoderSetBindGroup(p.handle, 1, f.glass_group)
		wgpu.RenderPassEncoderDraw(p.handle, 6, b.count, 0, b.first)
		count_draw(r, .Final, int(b.count) * 2)
	}
	close_pass(r, p)
}
