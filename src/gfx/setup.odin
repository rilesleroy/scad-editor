package gfx

import "core:math"
import "vendor:wgpu"
import "z:core"

@(private)
VIEW_CODE :: #load("shaders/view.wgsl", string)
@(private)
MESH_CODE :: VIEW_CODE + #load("shaders/mesh.wgsl", string)
@(private)
SURFACE_CODE :: MESH_CODE + #load("shaders/surface.wgsl", string)
@(private)
LINES_CODE :: VIEW_CODE + #load("shaders/lines.wgsl", string)
@(private)
SCREEN_CODE :: #load("shaders/screen.wgsl", string)
@(private)
OCCLUSION_CODE :: VIEW_CODE + SCREEN_CODE + #load("shaders/occlusion.wgsl", string)
@(private)
OCCLUSION_BLUR_CODE :: VIEW_CODE + SCREEN_CODE + #load("shaders/occlusion_blur.wgsl", string)
@(private)
BAKE_CODE :: SCREEN_CODE + #load("shaders/studio.wgsl", string) + #load("shaders/bake.wgsl", string)
@(private)
BLOOM_CODE :: SCREEN_CODE + #load("shaders/bloom.wgsl", string)
@(private)
COMPOSITE_CODE :: SCREEN_CODE + #load("shaders/composite.wgsl", string)
@(private)
UI_CODE :: #load("shaders/ui.wgsl", string)
@(private)
PRIM_CODE :: UI_CODE + #load("shaders/prim.wgsl", string)
@(private)
GLASS_CODE :: UI_CODE + #load("shaders/glass.wgsl", string)
@(private)
BLIT_CODE :: SCREEN_CODE + #load("shaders/blit.wgsl", string)

@(private)
pow :: proc(a, b: f32) -> f32 {
	return math.pow(a, b)
}

@(private)
build :: proc(r: ^Renderer) {
	build_layouts(r)
	build_pipes(r)
	if r.stats.errors > 0 {
		return
	}
	build_studio(r)
	build_font(r)
	r.blank = make_target(r, {1, 1}, .RGBA8Unorm, 1, {.CopyDst})
	probe_make(r)
	list := core.MATERIALS
	materials_put(r, list[:])
}

@(private)
build_layouts :: proc(r: ^Renderer) {
	both := wgpu.ShaderStageFlags{.Vertex, .Fragment}
	pixel := wgpu.ShaderStageFlags{.Fragment}
	r.layouts[.Face] = make_layout(r, pixel, {.Uniform})
	r.layouts[.Scene] = make_layout(r, both, {.Uniform, .Storage})
	r.layouts[.Occlusion] = make_layout(r, pixel, {.Texture_Raw, .Texture_Raw, .Texture_Depth, .Sampler_Compare})
	r.layouts[.Occlusion_Blur] = make_layout(r, pixel, {.Texture_Raw, .Texture_Raw, .Texture_Raw})
	r.layouts[.Surface] = make_layout(
		r,
		pixel,
		{.Storage, .Texture_Cube, .Texture_Cube, .Sampler, .Texture_Raw, .Texture_Raw, .Texture_Depth, .Sampler_Compare, .Texture},
	)
	r.layouts[.Lines] = make_layout(r, {.Vertex}, {.Storage})
	r.layouts[.Bloom] = make_layout(r, pixel, {.Uniform, .Texture, .Texture, .Sampler})
	r.layouts[.Composite] = make_layout(r, pixel, {.Uniform, .Texture, .Texture, .Texture, .Sampler})
	r.layouts[.Ui] = make_layout(r, both, {.Uniform, .Storage, .Storage})
	r.layouts[.Font] = make_layout(r, pixel, {.Texture, .Sampler})
	r.layouts[.Glass] = make_layout(r, both, {.Texture, .Texture, .Sampler, .Storage, .Storage})
	r.layouts[.Blit] = make_layout(r, pixel, {.Uniform, .Texture, .Sampler})
	r.linear = wgpu.DeviceCreateSampler(
		r.device,
		&{
			addressModeU = .ClampToEdge,
			addressModeV = .ClampToEdge,
			addressModeW = .ClampToEdge,
			magFilter = .Linear,
			minFilter = .Linear,
			mipmapFilter = .Linear,
			lodMaxClamp = 32,
			maxAnisotropy = 1,
		},
	)
	r.compare = wgpu.DeviceCreateSampler(
		r.device,
		&{
			addressModeU = .ClampToEdge,
			addressModeV = .ClampToEdge,
			addressModeW = .ClampToEdge,
			magFilter = .Linear,
			minFilter = .Linear,
			mipmapFilter = .Nearest,
			lodMaxClamp = 32,
			compare = .LessEqual,
			maxAnisotropy = 1,
		},
	)
}

@(private)
THIN_DEPTH :: wgpu.TextureFormat.R32Float
@(private)
THIN_NORMAL :: wgpu.TextureFormat.RG16Float
@(private)
OCCLUSION_FORMAT :: wgpu.TextureFormat.RGBA8Unorm
@(private)
MASK_FORMAT :: wgpu.TextureFormat.RGBA8Unorm
@(private)
CANVAS_FORMAT :: wgpu.TextureFormat.RGBA8Unorm

@(private)
build_pipes :: proc(r: ^Renderer) {
	bake := make_module(r, BAKE_CODE)
	mesh := make_module(r, MESH_CODE)
	surface := make_module(r, SURFACE_CODE)
	lines := make_module(r, LINES_CODE)
	occlusion := make_module(r, OCCLUSION_CODE)
	occlusion_blur := make_module(r, OCCLUSION_BLUR_CODE)
	bloom := make_module(r, BLOOM_CODE)
	composite := make_module(r, COMPOSITE_CODE)
	prim := make_module(r, PRIM_CODE)
	glass := make_module(r, GLASS_CODE)
	blit := make_module(r, BLIT_CODE)
	defer for m in ([?]wgpu.ShaderModule{bake, mesh, surface, lines, occlusion, occlusion_blur, bloom, composite, prim, glass, blit}) {
		wgpu.ShaderModuleRelease(m)
	}
	if r.stats.errors > 0 {
		return
	}
	l := &r.layouts
	scene := []wgpu.BindGroupLayout{l[.Scene]}
	lit := []wgpu.BindGroupLayout{l[.Scene], l[.Surface]}
	thin := []wgpu.TextureFormat{THIN_DEPTH, THIN_NORMAL}
	hdr := []wgpu.TextureFormat{HDR}
	mask := []wgpu.TextureFormat{MASK_FORMAT}
	face := []wgpu.BindGroupLayout{l[.Face]}
	p := &r.pipes
	p[.Prefilter] = make_pipeline(r, {module = bake, vertex = "vs_screen", fragment = "fs_prefilter", groups = face, targets = hdr})
	p[.Irradiance] = make_pipeline(r, {module = bake, vertex = "vs_screen", fragment = "fs_irradiance", groups = face, targets = hdr})
	p[.Shadow] = make_pipeline(r, {module = mesh, vertex = "vs_shadow", groups = scene, depth = .Write_Shadow, mesh = true})
	p[.Shadow_Cut] = make_pipeline(r, {module = mesh, vertex = "vs_shadow", fragment = "fs_shadow_cut", groups = scene, depth = .Write_Shadow, mesh = true})
	p[.Contact] = make_pipeline(r, {module = mesh, vertex = "vs_contact", fragment = "fs_contact", groups = scene, targets = hdr, blend = .Max, mesh = true})
	p[.Prepass] = make_pipeline(r, {module = mesh, vertex = "vs_mesh", fragment = "fs_prepass", groups = scene, targets = thin, depth = .Write_Near, mesh = true, cull = true})
	p[.Prepass_Cut] = make_pipeline(r, {module = mesh, vertex = "vs_mesh", fragment = "fs_prepass", groups = scene, targets = thin, depth = .Write_Near, mesh = true})
	thin_cut := Pipe_Desc {
		module   = mesh,
		vertex   = "vs_mesh",
		fragment = "fs_prepass",
		groups   = scene,
		targets  = thin,
		depth    = .Write_Near,
		mesh     = true,
		cull     = true,
	}
	p[.Prepass_Front] = make_pipeline(r, thin_cut)
	thin_cut.cap = true
	p[.Prepass_Cap] = make_pipeline(r, thin_cut)
	p[.Occlusion] = make_pipeline(r, {module = occlusion, vertex = "vs_screen", fragment = "fs_occlusion", groups = {l[.Scene], l[.Occlusion]}, targets = {OCCLUSION_FORMAT}})
	p[.Occlusion_Blur] = make_pipeline(r, {module = occlusion_blur, vertex = "vs_screen", fragment = "fs_occlusion_blur", groups = {l[.Scene], l[.Occlusion_Blur]}, targets = {OCCLUSION_FORMAT}})
	base := Pipe_Desc {
		module   = surface,
		vertex   = "vs_mesh",
		fragment = "fs_surface",
		groups   = lit,
		targets  = hdr,
		depth    = .Write_Near,
		samples  = 4,
		mesh     = true,
	}
	d := base
	d.cull = true
	p[.Surface] = make_pipeline(r, d)
	p[.Surface_Open] = make_pipeline(r, base)
	d.blend = .Hidden
	p[.Fade_Depth] = make_pipeline(r, d)
	d.blend = .Over
	d.depth = .Test_Near
	p[.Fade] = make_pipeline(r, d)
	for edge in ([2]bool{false, true}) {
		d = base
		d.fragment = "fs_surface_edge" if edge else "fs_surface_cut"
		p[.Edge if edge else .Surface_Cut] = make_pipeline(r, d)
		d.cull = true
		p[.Edge_Front if edge else .Surface_Front] = make_pipeline(r, d)
		d.cap = true
		p[.Edge_Cap if edge else .Surface_Cap] = make_pipeline(r, d)
		d.cull = false
		d.cap = false
		d.blend = .Hidden
		p[.Fade_Depth_Edge if edge else .Fade_Depth_Cut] = make_pipeline(r, d)
		d.blend = .Over
		d.depth = .Test_Near
		p[.Fade_Edge if edge else .Fade_Cut] = make_pipeline(r, d)
	}
	p[.Floor] = make_pipeline(r, {module = surface, vertex = "vs_floor", fragment = "fs_floor", groups = lit, targets = hdr, blend = .Over, depth = .Test_Near, samples = 4, strip = true})
	line := Pipe_Desc {
		module   = lines,
		vertex   = "vs_line",
		fragment = "fs_line",
		groups   = {l[.Scene], l[.Lines]},
		targets  = hdr,
		blend    = .Over,
		depth    = .Test_Near,
		samples  = 4,
	}
	p[.Line_Near] = make_pipeline(r, line)
	mark := Pipe_Desc {
		module   = mesh,
		vertex   = "vs_mark",
		fragment = "fs_mask_all",
		groups   = scene,
		targets  = mask,
		blend    = .Max,
		depth    = .Any,
		samples  = 4,
		mesh     = true,
	}
	p[.Mask_All_Open] = make_pipeline(r, mark)
	mark.cull = true
	p[.Mask_All] = make_pipeline(r, mark)
	p[.Mask_All_Cut] = make_pipeline(r, {module = mesh, vertex = "vs_mesh", fragment = "fs_mask_all_cut", groups = scene, targets = mask, blend = .Max, depth = .Any, samples = 4, mesh = true})
	p[.Mask_Node] = make_pipeline(r, {module = mesh, vertex = "vs_mesh", fragment = "fs_mask_node", groups = scene, targets = mask, blend = .Max, depth = .Test_Near, samples = 4, mesh = true, lift = true})
	p[.Mask_Node_Cut] = make_pipeline(r, {module = mesh, vertex = "vs_mesh", fragment = "fs_mask_node_cut", groups = scene, targets = mask, blend = .Max, depth = .Test_Near, samples = 4, mesh = true, lift = true})
	light := Pipe_Desc {
		module  = bloom,
		vertex  = "vs_screen",
		groups  = {l[.Bloom]},
		targets = hdr,
	}
	light.fragment = "fs_bright"
	p[.Bright] = make_pipeline(r, light)
	light.fragment = "fs_down"
	p[.Down] = make_pipeline(r, light)
	light.fragment = "fs_soften"
	p[.Soften] = make_pipeline(r, light)
	light.fragment = "fs_up"
	light.blend = .Add
	p[.Up] = make_pipeline(r, light)
	canvas := []wgpu.TextureFormat{CANVAS_FORMAT}
	final := []wgpu.TextureFormat{r.format}
	ui := []wgpu.BindGroupLayout{l[.Ui], l[.Font]}
	p[.Composite] = make_pipeline(r, {module = composite, vertex = "vs_screen", fragment = "fs_composite", groups = {l[.Composite]}, targets = canvas})
	p[.Prim_Canvas] = make_pipeline(r, {module = prim, vertex = "vs_prim", fragment = "fs_prim", groups = ui, targets = canvas, blend = .Over})
	p[.Prim_Final] = make_pipeline(r, {module = prim, vertex = "vs_prim", fragment = "fs_prim", groups = ui, targets = final, blend = .Over})
	p[.Glass] = make_pipeline(r, {module = glass, vertex = "vs_glass", fragment = "fs_glass", groups = {l[.Ui], l[.Glass]}, targets = final, blend = .Over})
	p[.Blit] = make_pipeline(r, {module = blit, vertex = "vs_screen", fragment = "fs_blit", groups = {l[.Blit]}, targets = final})
	p[.Halve] = make_pipeline(r, {module = blit, vertex = "vs_screen", fragment = "fs_halve", groups = {l[.Blit]}, targets = hdr})
}

@(private)
Face_Uniform :: struct {
	right: core.Vec4,
	up:    core.Vec4,
	look:  core.Vec4,
}

@(private)
build_studio :: proc(r: ^Renderer) {
	encoder := wgpu.DeviceCreateCommandEncoder(r.device)
	defer wgpu.CommandEncoderRelease(encoder)
	uniforms: [dynamic]Gpu_Buffer
	defer {
		for &b in uniforms {
			drop_buffer(&b)
		}
		delete(uniforms)
	}
	r.cube, r.cube_view = bake_cube(r, encoder, .Prefilter, CUBE_SIZE, CUBE_MIPS, &uniforms)
	r.glow_cube, r.glow_cube_view = bake_cube(r, encoder, .Irradiance, 16, 1, &uniforms)
	commands := wgpu.CommandEncoderFinish(encoder)
	wgpu.QueueSubmit(r.queue, {commands})
	wgpu.CommandBufferRelease(commands)
}

@(private)
bake_cube :: proc(
	r: ^Renderer,
	encoder: wgpu.CommandEncoder,
	pipe: Pipe,
	size, mips: u32,
	uniforms: ^[dynamic]Gpu_Buffer,
) -> (
	texture: wgpu.Texture,
	view: wgpu.TextureView,
) {
	texture = wgpu.DeviceCreateTexture(
		r.device,
		&{
			usage = {.RenderAttachment, .TextureBinding},
			dimension = ._2D,
			size = {size, size, 6},
			format = HDR,
			mipLevelCount = mips,
			sampleCount = 1,
		},
	)
	faces := [6]Face_Uniform {
		{{0, 0, -1, 0}, {0, 1, 0, 0}, {1, 0, 0, 0}},
		{{0, 0, 1, 0}, {0, 1, 0, 0}, {-1, 0, 0, 0}},
		{{1, 0, 0, 0}, {0, 0, -1, 0}, {0, 1, 0, 0}},
		{{1, 0, 0, 0}, {0, 0, 1, 0}, {0, -1, 0, 0}},
		{{1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}},
		{{-1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, -1, 0}},
	}
	for mip in 0 ..< mips {
		for face, i in faces {
			value := face
			value.right.w = f32(mip) / f32(max(mips - 1, 1))
			value.up.w = 256 if pipe == .Irradiance else 96
			append(uniforms, Gpu_Buffer{})
			buffer := &uniforms[len(uniforms) - 1]
			write_uniform(r, buffer, &value)
			group := make_group(r, r.layouts[.Face], {buffer.handle})
			defer wgpu.BindGroupRelease(group)
			target := wgpu.TextureCreateView(
				texture,
				&{format = HDR, dimension = ._2D, baseMipLevel = mip, mipLevelCount = 1, baseArrayLayer = u32(i), arrayLayerCount = 1, aspect = .All},
			)
			defer wgpu.TextureViewRelease(target)
			pass := wgpu.CommandEncoderBeginRenderPass(
				encoder,
				&{
					colorAttachmentCount = 1,
					colorAttachments = &wgpu.RenderPassColorAttachment {
						view = target,
						depthSlice = wgpu.DEPTH_SLICE_UNDEFINED,
						loadOp = .Clear,
						storeOp = .Store,
					},
				},
			)
			wgpu.RenderPassEncoderSetPipeline(pass, r.pipes[pipe])
			wgpu.RenderPassEncoderSetBindGroup(pass, 0, group)
			wgpu.RenderPassEncoderDraw(pass, 3, 1, 0, 0)
			wgpu.RenderPassEncoderEnd(pass)
			wgpu.RenderPassEncoderRelease(pass)
		}
	}
	view = wgpu.TextureCreateView(
		texture,
		&{format = HDR, dimension = .Cube, baseMipLevel = 0, mipLevelCount = mips, baseArrayLayer = 0, arrayLayerCount = 6, aspect = .All},
	)
	return
}

@(private)
build_font :: proc(r: ^Renderer) {
	fonts_load()
	w, h := font_set.file.width, font_set.file.height
	r.font_texture = make_target(r, {w, h}, .R8Unorm, 1, {.CopyDst})
	wgpu.QueueWriteTexture(
		r.queue,
		&{texture = r.font_texture.texture, aspect = .All},
		raw_data(font_set.pixels),
		uint(len(font_set.pixels)),
		&{bytesPerRow = w, rowsPerImage = h},
		&{w, h, 1},
	)
	r.font_group = make_group(r, r.layouts[.Font], {r.font_texture.view, r.linear})
}
