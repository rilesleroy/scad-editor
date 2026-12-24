package gfx

import "core:math"
import "core:time"
import "vendor:wgpu"
import "z:core"

FONT_SPREAD :: f32(8)
MAX_SIDE :: 8192

@(private)
view_size :: proc(vp: ^core.Viewport, scale, quality: f32) -> (size: [2]u32, ok: bool) {
	w, h := math.round(vp.rect.z * scale), math.round(vp.rect.w * scale)
	if !(w >= 2 && h >= 2) {
		return
	}
	return {u32(clamp(math.round(w * quality), 1, MAX_SIDE)), u32(clamp(math.round(h * quality), 1, MAX_SIDE))}, true
}

@(private)
govern :: proc(r: ^Renderer) {
	now := time.tick_now()
	elapsed := f32(time.duration_milliseconds(time.tick_diff(r.last_frame, now)))
	r.last_frame = now
	g := &r.governor_state
	if !r.governor || g.scale == 0 {
		g.scale = 1
		return
	}
	if !g.moving {
		g.still += 1
		if g.still > 6 || elapsed > 200 {
			g.scale = 1
		}
		return
	}
	g.still = 0
	if elapsed > 200 {
		return
	}
	known := r.probe.on && r.probe.total > 0
	governor_step(g, r.budget_ms, r.probe.total if known else elapsed, known)
}

needs_frame :: proc(r: ^Renderer) -> bool {
	return r.state == .Ready && (r.force || r.missed || r.lagging || r.lods.waiting || (r.governor && r.governor_state.scale < 0.99))
}

frame :: proc(r: ^Renderer, list: ^core.Draw_List) {
	if r.state != .Ready || list == nil || r.size.x <= 0 || r.size.y <= 0 {
		return
	}
	context.allocator = r.ctx.allocator
	when ODIN_OS != .JS {
		wgpu.DevicePoll(r.device, false)
	}
	govern(r)
	start := time.tick_now()
	stats_begin(r)
	r.frame_index += 1
	size := [2]u32{u32(min(r.size.x, MAX_SIDE)), u32(min(r.size.y, MAX_SIDE))}
	scale := list.scale if list.scale > 0 else 1
	f := &r.flat
	flat_targets(r, f, size)
	lod_tick(r, list)
	r.encoder = wgpu.DeviceCreateCommandEncoder(r.device)
	defer {
		wgpu.CommandEncoderRelease(r.encoder)
		r.encoder = nil
	}
	probe_begin(r)
	shown: [MAX_VIEWS]^View_State
	count := min(len(list.viewports), MAX_VIEWS)
	views_dirty := false
	r.lagging = false
	h := hash_value(4, count)
	h = hash_value(h, list.clear)
	h = hash_value(h, scale)
	for i in 0 ..< count {
		vp := &list.viewports[i]
		view_px, ok := view_size(vp, scale, r.governor_state.scale)
		if !ok {
			continue
		}
		v := view_slot(r, vp.id)
		if v == nil {
			continue
		}
		shown[i] = v
		h = hash_value(h, vp.id)
		h = hash_value(h, vp.rect)
		h = hash_value(h, vp.exposure)
		if view_prepare(r, v, vp, view_px, scale * r.governor_state.scale) {
			view_encode(r, v, vp)
			views_dirty = true
		} else {
			r.stats.views_reused += 1
		}
	}
	r.governor_state.moving = views_dirty
	base_dirty, top_dirty := flat_prepare(r, f, list)
	canvas_dirty := views_dirty || base_dirty || h != f.canvas_hash || r.force
	r.stats.prims = len(f.prims)
	r.stats.glass_groups = len(f.groups)
	r.stats.prepare_ms = f32(time.duration_milliseconds(time.tick_since(start)))
	if !canvas_dirty && !top_dirty && !r.surface_stale && !r.missed {
		r.stats.skipped = true
		stats_end(r, start)
		return
	}
	f.canvas_hash = h
	flat_upload(r, f)
	if canvas_dirty {
		for i in 0 ..< count {
			if shown[i] != nil {
				view_show_values(r, shown[i], &list.viewports[i], list.clear, scale)
			}
		}
		c := list.clear
		p := open_pass(r, .Canvas, size, {color_target(f.canvas.view, {f64(c.r), f64(c.g), f64(c.b), 1})})
		for i in 0 ..< count {
			if shown[i] != nil {
				view_show(r, p, shown[i], &list.viewports[i], scale)
			}
		}
		wgpu.RenderPassEncoderSetScissorRect(p.handle, 0, 0, size.x, size.y)
		draw_prims(r, p, f.canvas_group, .Prim_Canvas, 0, u32(f.base_count))
		close_pass(r, p)
		f.blur_live = false
	}
	if len(f.groups) > 0 && (!f.blur_live || !blur_covers(f)) {
		flat_blur(r, f)
	}
	target, texture, ok := final_target(r, f)
	if ok {
		flat_final(r, f, target)
	}
	probe_resolve(r)
	commands := wgpu.CommandEncoderFinish(r.encoder)
	wgpu.QueueSubmit(r.queue, {commands})
	wgpu.CommandBufferRelease(commands)
	probe_read(r)
	if r.surface != nil {
		if ok {
			when ODIN_OS != .JS {
				wgpu.SurfacePresent(r.surface)
			}
			wgpu.TextureViewRelease(target)
		}
		if texture != nil {
			wgpu.TextureRelease(texture)
		}
	}
	r.force = false
	r.missed = !ok
	stats_end(r, start)
}

finish :: proc(r: ^Renderer) {
	if r.state != .Ready {
		return
	}
	when ODIN_OS != .JS {
		wgpu.DevicePoll(r.device, true)
	}
	if r.stats.skipped {
		return
	}
	r.stats.gpu_ms = r.probe.total
	for kind in Pass {
		r.stats.pass[kind].gpu_ms = r.probe.gpu[kind] if r.stats.pass[kind].passes > 0 else 0
	}
}

@(private)
configure :: proc(r: ^Renderer) {
	wgpu.SurfaceConfigure(
		r.surface,
		&{
			device = r.device,
			format = r.format,
			usage = {.RenderAttachment},
			width = r.flat.size.x,
			height = r.flat.size.y,
			alphaMode = .Opaque when ODIN_OS == .JS else .Auto,
			presentMode = .Fifo,
		},
	)
	r.surface_stale = false
}

@(private)
final_target :: proc(r: ^Renderer, f: ^Flat_State) -> (view: wgpu.TextureView, texture: wgpu.Texture, ok: bool) {
	if r.surface == nil {
		r.surface_stale = false
		output_make(r, f)
		return f.output.view, nil, true
	}
	if r.surface_stale {
		configure(r)
	}
	got := wgpu.SurfaceGetCurrentTexture(r.surface)
	when ODIN_OS == .JS {
		got.status = .SuccessOptimal if got.texture != nil else .Error
	}
	#partial switch got.status {
	case .SuccessOptimal:
	case .SuccessSuboptimal:
		r.surface_stale = true
	case .Outdated, .Lost:
		r.surface_stale = true
		if got.texture != nil {
			wgpu.TextureRelease(got.texture)
		}
		return nil, nil, false
	case:
		if got.texture != nil {
			wgpu.TextureRelease(got.texture)
		}
		return nil, nil, false
	}
	return wgpu.TextureCreateView(got.texture), got.texture, true
}

@(private)
output_make :: proc(r: ^Renderer, f: ^Flat_State) {
	if f.output.view == nil {
		f.output = make_target(r, f.size, r.format, 1, {.CopySrc})
	}
}

@(private)
Capture :: struct {
	done: bool,
	ok:   bool,
}

@(private)
on_capture :: proc "c" (status: wgpu.MapAsyncStatus, _: string, user, _: rawptr) {
	c := (^Capture)(user)
	c.done = true
	c.ok = status == .Success
}

capture_size :: proc(r: ^Renderer) -> [2]int {
	return {int(r.flat.size.x), int(r.flat.size.y)}
}

capture :: proc(r: ^Renderer, allocator := context.allocator) -> []u8 {
	f := &r.flat
	if r.state != .Ready || f.canvas.view == nil {
		return nil
	}
	when ODIN_OS == .JS {
		return nil
	} else {
		w, h := int(f.size.x), int(f.size.y)
		stride := (w * 4 + 255) &~ 255
		buffer := wgpu.DeviceCreateBuffer(r.device, &{usage = {.CopyDst, .MapRead}, size = u64(stride * h)})
		defer wgpu.BufferRelease(buffer)
		output_make(r, f)
		r.encoder = wgpu.DeviceCreateCommandEncoder(r.device)
		if r.surface != nil {
			keep := r.stats
			r.probe.slot = -1
			flat_final(r, f, f.output.view)
			r.stats = keep
		}
		wgpu.CommandEncoderCopyTextureToBuffer(
			r.encoder,
			&{texture = f.output.texture, aspect = .All},
			&{buffer = buffer, layout = {bytesPerRow = u32(stride), rowsPerImage = u32(h)}},
			&{u32(w), u32(h), 1},
		)
		commands := wgpu.CommandEncoderFinish(r.encoder)
		wgpu.QueueSubmit(r.queue, {commands})
		wgpu.CommandBufferRelease(commands)
		wgpu.CommandEncoderRelease(r.encoder)
		r.encoder = nil
		wait: Capture
		wgpu.BufferMapAsync(buffer, {.Read}, 0, uint(stride * h), {callback = on_capture, userdata1 = &wait})
		for _ in 0 ..< 10000 {
			if wait.done {
				break
			}
			wgpu.DevicePoll(r.device, true)
		}
		if !wait.ok {
			return nil
		}
		source := wgpu.BufferGetConstMappedRange(buffer, 0, uint(stride * h))
		out := make([]u8, w * h * 4, allocator)
		for y in 0 ..< h {
			copy(out[y * w * 4:][:w * 4], source[y * stride:])
		}
		if r.format == .BGRA8Unorm || r.format == .BGRA8UnormSrgb {
			for i := 0; i < len(out); i += 4 {
				out[i], out[i + 2] = out[i + 2], out[i]
			}
		}
		wgpu.BufferUnmap(buffer)
		return out
	}
}
