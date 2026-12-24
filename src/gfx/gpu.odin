package gfx

import "vendor:wgpu"

@(private)
Slot :: enum u8 {
	Uniform,
	Storage,
	Texture,
	Texture_Raw,
	Texture_Depth,
	Texture_Cube,
	Sampler,
	Sampler_Compare,
}

@(private)
Resource :: union {
	wgpu.Buffer,
	wgpu.TextureView,
	wgpu.Sampler,
}

@(private)
Target :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
	size:    [2]u32,
}

@(private)
Gpu_Buffer :: struct {
	handle: wgpu.Buffer,
	size:   int,
	usage:  wgpu.BufferUsageFlags,
}

@(private)
MAX_SLOTS :: 12

@(private)
make_layout :: proc(r: ^Renderer, stages: wgpu.ShaderStageFlags, slots: []Slot) -> wgpu.BindGroupLayout {
	entries: [MAX_SLOTS]wgpu.BindGroupLayoutEntry
	for s, i in slots {
		e := &entries[i]
		e.binding = u32(i)
		e.visibility = stages
		switch s {
		case .Uniform:
			e.buffer.type = .Uniform
		case .Storage:
			e.buffer.type = .ReadOnlyStorage
		case .Texture:
			e.texture = {
				sampleType = .Float,
				viewDimension = ._2D,
			}
		case .Texture_Raw:
			e.texture = {
				sampleType = .UnfilterableFloat,
				viewDimension = ._2D,
			}
		case .Texture_Depth:
			e.texture = {
				sampleType = .Depth,
				viewDimension = ._2D,
			}
		case .Texture_Cube:
			e.texture = {
				sampleType = .Float,
				viewDimension = .Cube,
			}
		case .Sampler:
			e.sampler.type = .Filtering
		case .Sampler_Compare:
			e.sampler.type = .Comparison
		}
	}
	return wgpu.DeviceCreateBindGroupLayout(r.device, &{entryCount = len(slots), entries = raw_data(entries[:])})
}

@(private)
make_group :: proc(r: ^Renderer, layout: wgpu.BindGroupLayout, resources: []Resource) -> wgpu.BindGroup {
	entries: [MAX_SLOTS]wgpu.BindGroupEntry
	for res, i in resources {
		e := &entries[i]
		e.binding = u32(i)
		switch v in res {
		case wgpu.Buffer:
			e.buffer = v
			e.size = wgpu.BufferGetSize(v)
		case wgpu.TextureView:
			e.textureView = v
		case wgpu.Sampler:
			e.sampler = v
		}
	}
	return wgpu.DeviceCreateBindGroup(r.device, &{layout = layout, entryCount = len(resources), entries = raw_data(entries[:])})
}

@(private)
drop_group :: proc(g: ^wgpu.BindGroup) {
	if g^ != nil {
		wgpu.BindGroupRelease(g^)
		g^ = nil
	}
}

@(private)
make_target :: proc(r: ^Renderer, size: [2]u32, format: wgpu.TextureFormat, samples: u32 = 1, extra: wgpu.TextureUsageFlags = {}) -> (t: Target) {
	usage := wgpu.TextureUsageFlags{.RenderAttachment} + extra
	if samples == 1 {
		usage += {.TextureBinding}
	}
	t.size = {max(size.x, 1), max(size.y, 1)}
	t.texture = wgpu.DeviceCreateTexture(
		r.device,
		&{usage = usage, dimension = ._2D, size = {t.size.x, t.size.y, 1}, format = format, mipLevelCount = 1, sampleCount = samples},
	)
	t.view = wgpu.TextureCreateView(t.texture)
	return
}

@(private)
drop_target :: proc(t: ^Target) {
	if t.view != nil {
		wgpu.TextureViewRelease(t.view)
	}
	if t.texture != nil {
		wgpu.TextureDestroy(t.texture)
		wgpu.TextureRelease(t.texture)
	}
	t^ = {}
}

@(private)
drop_buffer :: proc(b: ^Gpu_Buffer) {
	if b.handle != nil {
		wgpu.BufferDestroy(b.handle)
		wgpu.BufferRelease(b.handle)
	}
	b^ = {}
}

@(private)
reserve_buffer :: proc(r: ^Renderer, b: ^Gpu_Buffer, usage: wgpu.BufferUsageFlags, need: int, exact := false) -> (replaced: bool) {
	if b.handle != nil && need <= b.size {
		return false
	}
	size := max(need, 256)
	if !exact {
		size = max(size, b.size * 2)
	}
	size = (size + 15) &~ 15
	drop_buffer(b)
	b.usage = usage + {.CopyDst}
	b.size = size
	b.handle = wgpu.DeviceCreateBuffer(r.device, &{usage = b.usage, size = u64(size)})
	return true
}

@(private)
write_buffer :: proc(r: ^Renderer, b: ^Gpu_Buffer, data: []$T, offset := 0) {
	if len(data) == 0 {
		return
	}
	size := len(data) * size_of(T)
	wgpu.QueueWriteBuffer(r.queue, b.handle, u64(offset), raw_data(data), uint(size))
	r.uploaded += size
}

@(private)
write_uniform :: proc(r: ^Renderer, b: ^Gpu_Buffer, value: ^$T) {
	reserve_buffer(r, b, {.Uniform}, size_of(T), true)
	wgpu.QueueWriteBuffer(r.queue, b.handle, 0, value, size_of(T))
	r.uploaded += size_of(T)
}

@(private)
make_module :: proc(r: ^Renderer, code: string) -> wgpu.ShaderModule {
	return wgpu.DeviceCreateShaderModule(r.device, &{nextInChain = &wgpu.ShaderSourceWGSL{sType = .ShaderSourceWGSL, code = code}})
}

@(private)
Blend :: enum u8 {
	None,
	Over,
	Max,
	Add,
	Hidden,
}

@(private)
Depth_Mode :: enum u8 {
	None,
	Write_Near,
	Test_Near,
	Test_Equal,
	Any,
	Write_Shadow,
}

@(private)
Pipe_Desc :: struct {
	module:    wgpu.ShaderModule,
	vertex:    string,
	fragment:  string,
	groups:    []wgpu.BindGroupLayout,
	targets:   []wgpu.TextureFormat,
	blend:     Blend,
	depth:     Depth_Mode,
	samples:   u32,
	mesh:      bool,
	strip:     bool,
	cull:      bool,
	cap:       bool,
}

@(private)
make_pipeline :: proc(r: ^Renderer, d: Pipe_Desc) -> wgpu.RenderPipeline {
	attributes := [4]wgpu.VertexAttribute {
		{format = .Float32x3, offset = 0, shaderLocation = 0},
		{format = .Uint32, offset = 12, shaderLocation = 1},
		{format = .Float32x3, offset = 16, shaderLocation = 2},
		{format = .Uint32, offset = 28, shaderLocation = 3},
	}
	vertex_layout := wgpu.VertexBufferLayout {
		stepMode       = .Vertex,
		arrayStride    = 32,
		attributeCount = 4,
		attributes     = &attributes[0],
	}
	blend: wgpu.BlendState
	switch d.blend {
	case .None, .Hidden:
	case .Over:
		blend.color = {.Add, .One, .OneMinusSrcAlpha}
		blend.alpha = blend.color
	case .Max:
		blend.color = {.Max, .One, .One}
		blend.alpha = blend.color
	case .Add:
		blend.color = {.Add, .One, .One}
		blend.alpha = blend.color
	}
	targets: [4]wgpu.ColorTargetState
	for f, i in d.targets {
		targets[i] = {
			format    = f,
			writeMask = {} if d.blend == .Hidden else wgpu.ColorWriteMaskFlags_All,
		}
		if d.blend != .None && d.blend != .Hidden {
			targets[i].blend = &blend
		}
	}
	keep := wgpu.StencilFaceState{.Always, .Keep, .Keep, .Keep}
	depth := wgpu.DepthStencilState {
		format       = .Depth32Float,
		stencilFront = keep,
		stencilBack  = keep,
	}
	switch d.depth {
	case .None:
	case .Write_Near:
		depth.depthWriteEnabled = .True
		depth.depthCompare = .GreaterEqual
	case .Test_Near:
		depth.depthWriteEnabled = .False
		depth.depthCompare = .GreaterEqual
	case .Test_Equal:
		depth.depthWriteEnabled = .False
		depth.depthCompare = .Equal
	case .Any:
		depth.depthWriteEnabled = .False
		depth.depthCompare = .Always
	case .Write_Shadow:
		depth.depthWriteEnabled = .True
		depth.depthCompare = .Less
		depth.depthBias = 2
		depth.depthBiasSlopeScale = 2
	}
	if d.cap {
		depth.depthBias = 96
		depth.depthBiasSlopeScale = 1
	}
	groups := d.groups
	layout := wgpu.DeviceCreatePipelineLayout(r.device, &{bindGroupLayoutCount = len(groups), bindGroupLayouts = raw_data(groups)})
	defer wgpu.PipelineLayoutRelease(layout)
	fragment := wgpu.FragmentState {
		module      = d.module,
		entryPoint  = d.fragment,
		targetCount = len(d.targets),
		targets     = &targets[0] if len(d.targets) > 0 else nil,
	}
	desc := wgpu.RenderPipelineDescriptor {
		layout = layout,
		vertex = {
			module = d.module,
			entryPoint = d.vertex,
			bufferCount = 1 if d.mesh else 0,
			buffers = &vertex_layout if d.mesh else nil,
		},
		primitive = {
			topology = .TriangleStrip if d.strip else .TriangleList,
			frontFace = .CCW,
			cullMode = .Front if d.cap else .Back if d.cull else .None,
		},
		multisample = {
			count = max(d.samples, 1),
			mask = max(u32),
		},
		depthStencil = &depth if d.depth != .None else nil,
		fragment = &fragment if len(d.fragment) > 0 else nil,
	}
	return wgpu.DeviceCreateRenderPipeline(r.device, &desc)
}
