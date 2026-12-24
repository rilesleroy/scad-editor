package gfx

import "core:time"
import "vendor:wgpu"

Pass :: enum u8 {
	Shadow,
	Contact,
	Prepass,
	Occlusion,
	Main,
	Mask,
	Bloom,
	Canvas,
	Blur,
	Final,
}

Pass_Stat :: struct {
	cpu_ms: f32,
	gpu_ms: f32,
	passes: int,
	draws:  int,
	pixels: int,
}

Stats :: struct {
	cpu_ms:          f32,
	prepare_ms:      f32,
	gpu_ms:          f32,
	has_gpu_time:    bool,
	pass:            [Pass]Pass_Stat,
	passes:          int,
	draws:           int,
	triangles:       int,
	pixels:          int,
	items:           int,
	culled:          int,
	prims:           int,
	glass_groups:    int,
	views_drawn:     int,
	views_reused:    int,
	upload_bytes:    int,
	render_scale:    f32,
	skipped:         bool,
	frames:          int,
	errors:          int,
	rejected_meshes: int,
	lods_ready:      int,
	lods_building:   int,
	lod_ms:          f32,
	lod_held_bytes:  int,
}

@(private)
PROBE_PASSES :: 48
@(private)
PROBE_RING :: 3

@(private)
Probe_Slot :: struct {
	buffer: wgpu.Buffer,
	busy:   bool,
	count:  int,
	kinds:  [PROBE_PASSES]Pass,
}

@(private)
Probe :: struct {
	on:      bool,
	queries: wgpu.QuerySet,
	resolve: wgpu.Buffer,
	ring:    [PROBE_RING]Probe_Slot,
	slot:    int,
	writes:  [PROBE_PASSES]wgpu.PassTimestampWrites,
	gpu:     [Pass]f32,
	total:   f32,
	period:  f32,
}

@(private)
probe_make :: proc(r: ^Renderer) {
	if !wgpu.DeviceHasFeature(r.device, .TimestampQuery) {
		return
	}
	p := &r.probe
	p.on = true
	p.period = 1
	when ODIN_OS != .JS {
		p.period = wgpu.QueueGetTimestampPeriod(r.queue)
	}
	p.queries = wgpu.DeviceCreateQuerySet(r.device, &{type = .Timestamp, count = PROBE_PASSES * 2})
	size := u64(PROBE_PASSES * 2 * 8)
	p.resolve = wgpu.DeviceCreateBuffer(r.device, &{usage = {.QueryResolve, .CopySrc}, size = size})
	for &s in p.ring {
		s.buffer = wgpu.DeviceCreateBuffer(r.device, &{usage = {.CopyDst, .MapRead}, size = size})
	}
	r.stats.has_gpu_time = true
}

@(private)
probe_drop :: proc(p: ^Probe) {
	if !p.on {
		return
	}
	wgpu.QuerySetRelease(p.queries)
	wgpu.BufferRelease(p.resolve)
	for s in p.ring {
		wgpu.BufferRelease(s.buffer)
	}
	p^ = {}
}

@(private)
probe_begin :: proc(r: ^Renderer) {
	p := &r.probe
	p.slot = -1
	if !p.on {
		return
	}
	for &s, i in p.ring {
		if !s.busy {
			p.slot = i
			s.count = 0
			return
		}
	}
}

@(private)
probe_pass :: proc(r: ^Renderer, kind: Pass) -> ^wgpu.PassTimestampWrites {
	p := &r.probe
	if !p.on || p.slot < 0 {
		return nil
	}
	s := &p.ring[p.slot]
	if s.count >= PROBE_PASSES {
		return nil
	}
	i := s.count
	s.kinds[i] = kind
	s.count += 1
	p.writes[i] = {
		querySet                  = p.queries,
		beginningOfPassWriteIndex = u32(i * 2),
		endOfPassWriteIndex       = u32(i * 2 + 1),
	}
	return &p.writes[i]
}

@(private)
probe_resolve :: proc(r: ^Renderer) {
	p := &r.probe
	if !p.on || p.slot < 0 || p.ring[p.slot].count == 0 {
		return
	}
	s := &p.ring[p.slot]
	wgpu.CommandEncoderResolveQuerySet(r.encoder, p.queries, 0, u32(s.count * 2), p.resolve, 0)
	wgpu.CommandEncoderCopyBufferToBuffer(r.encoder, p.resolve, 0, s.buffer, 0, u64(s.count * 16))
}

@(private)
probe_read :: proc(r: ^Renderer) {
	p := &r.probe
	if !p.on || p.slot < 0 || p.ring[p.slot].count == 0 {
		return
	}
	s := &p.ring[p.slot]
	s.busy = true
	wgpu.BufferMapAsync(s.buffer, {.Read}, 0, uint(s.count * 16), {mode = .AllowSpontaneos, callback = on_probe, userdata1 = r, userdata2 = s})
}

@(private)
on_probe :: proc "c" (status: wgpu.MapAsyncStatus, _: string, user, slot: rawptr) {
	r := (^Renderer)(user)
	s := (^Probe_Slot)(slot)
	context = r.ctx
	s.busy = false
	if status != .Success {
		return
	}
	ticks := wgpu.BufferGetConstMappedRangeSlice(s.buffer, 0, uint(s.count * 2), u64)
	r.probe.gpu = {}
	first, last := max(u64), u64(0)
	for i in 0 ..< s.count {
		a, b := ticks[i * 2], ticks[i * 2 + 1]
		if b > a {
			r.probe.gpu[s.kinds[i]] += f32(f64(b - a) * f64(r.probe.period) / 1e6)
			first = min(first, a)
			last = max(last, b)
		}
	}
	if last > first {
		r.probe.total = f32(f64(last - first) * f64(r.probe.period) / 1e6)
	}
	wgpu.BufferUnmap(s.buffer)
}

@(private)
Open_Pass :: struct {
	handle: wgpu.RenderPassEncoder,
	kind:   Pass,
	start:  time.Tick,
	size:   [2]u32,
}

@(private)
open_pass :: proc(r: ^Renderer, kind: Pass, size: [2]u32, colors: []wgpu.RenderPassColorAttachment, depth: ^wgpu.RenderPassDepthStencilAttachment = nil) -> (p: Open_Pass) {
	p.kind = kind
	p.size = size
	p.start = time.tick_now()
	p.handle = wgpu.CommandEncoderBeginRenderPass(
		r.encoder,
		&{
			colorAttachmentCount = len(colors),
			colorAttachments = raw_data(colors),
			depthStencilAttachment = depth,
			timestampWrites = probe_pass(r, kind),
		},
	)
	return
}

@(private)
close_pass :: proc(r: ^Renderer, p: Open_Pass, pixels := -1) {
	wgpu.RenderPassEncoderEnd(p.handle)
	wgpu.RenderPassEncoderRelease(p.handle)
	s := &r.stats.pass[p.kind]
	s.passes += 1
	s.pixels += pixels if pixels >= 0 else int(p.size.x) * int(p.size.y)
	s.cpu_ms += f32(time.duration_milliseconds(time.tick_since(p.start)))
}

@(private)
count_draw :: proc(r: ^Renderer, kind: Pass, triangles: int) {
	r.stats.pass[kind].draws += 1
	r.stats.triangles += triangles
}

@(private)
color_target :: proc(view: wgpu.TextureView, clear: wgpu.Color = {}, resolve: wgpu.TextureView = nil, load := false) -> wgpu.RenderPassColorAttachment {
	return {
		view = view,
		resolveTarget = resolve,
		depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
		loadOp = .Load if load else .Clear,
		storeOp = .Discard if resolve != nil else .Store,
		clearValue = clear,
	}
}

@(private)
stats_begin :: proc(r: ^Renderer) {
	s := &r.stats
	keep := s^
	s^ = {
		frames          = keep.frames,
		errors          = keep.errors,
		rejected_meshes = keep.rejected_meshes,
		has_gpu_time    = keep.has_gpu_time,
		render_scale    = r.governor_state.scale,
	}
}

@(private)
stats_end :: proc(r: ^Renderer, start: time.Tick) {
	s := &r.stats
	for kind in Pass {
		p := &s.pass[kind]
		p.gpu_ms = r.probe.gpu[kind]
		s.passes += p.passes
		s.draws += p.draws
		s.pixels += p.pixels
	}
	s.gpu_ms = r.probe.total
	s.upload_bytes = r.uploaded
	r.uploaded = 0
	s.cpu_ms = f32(time.duration_milliseconds(time.tick_since(start)))
	s.frames += 1
	s.lods_ready = r.lod_ready
	s.lods_building = len(r.lods.jobs)
	s.lod_ms = r.lod_ms
	s.lod_held_bytes = r.lods.held
}

Governor :: struct {
	scale:     f32,
	slow:      int,
	quick:     int,
	hold:      int,
	still:     int,
	moving:    bool,
	last_ms:   f32,
}

@(private)
GOVERNOR_STEPS := [?]f32{1, 0.84, 0.7, 0.58, 0.5}

@(private)
governor_shift :: proc(scale: f32, down: bool) -> f32 {
	for s, i in GOVERNOR_STEPS {
		if scale >= s - 0.01 {
			next := i + 1 if down else i - 1
			return GOVERNOR_STEPS[clamp(next, 0, len(GOVERNOR_STEPS) - 1)]
		}
	}
	return scale
}

governor_step :: proc(g: ^Governor, budget, frame_ms: f32, gpu_known: bool) {
	g.last_ms = frame_ms
	if g.hold > 0 {
		g.hold -= 1
		return
	}
	if frame_ms > budget * 1.12 {
		g.slow += 1
		g.quick = 0
	} else if frame_ms < budget * (0.6 if gpu_known else 1.05) {
		g.quick += 1
		g.slow = 0
	} else {
		g.slow = max(g.slow - 1, 0)
		g.quick = 0
	}
	if g.slow >= 5 {
		g.scale = governor_shift(g.scale, true)
		g.slow = 0
		g.hold = 8
	} else if g.quick >= (45 if gpu_known else 180) {
		g.scale = governor_shift(g.scale, false)
		g.quick = 0
		g.hold = 8
	}
}
