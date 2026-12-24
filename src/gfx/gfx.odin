package gfx

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import "vendor:wgpu"
import "z:core"

MAX_VIEWS :: 8
BLUR_LEVELS :: 5
BLOOM_LEVELS :: 4
CUBE_SIZE :: 128
CUBE_MIPS :: 6
CONTACT_SIZE :: 256
HDR :: wgpu.TextureFormat.RGBA16Float

State :: enum u8 {
	Off,
	Starting,
	Ready,
	Failed,
	Lost,
}

@(private)
Pipe :: enum u8 {
	Prefilter,
	Irradiance,
	Shadow,
	Shadow_Cut,
	Contact,
	Prepass,
	Prepass_Cut,
	Prepass_Front,
	Prepass_Cap,
	Occlusion,
	Occlusion_Blur,
	Surface,
	Surface_Open,
	Surface_Cut,
	Surface_Front,
	Surface_Cap,
	Edge,
	Edge_Front,
	Edge_Cap,
	Fade_Depth,
	Fade_Depth_Cut,
	Fade_Depth_Edge,
	Fade,
	Fade_Cut,
	Fade_Edge,
	Floor,
	Line_Near,
	Mask_All,
	Mask_All_Open,
	Mask_All_Cut,
	Mask_Node,
	Mask_Node_Cut,
	Bright,
	Down,
	Up,
	Soften,
	Composite,
	Prim_Canvas,
	Prim_Final,
	Glass,
	Blit,
	Halve,
}

@(private)
Layout :: enum u8 {
	Face,
	Scene,
	Occlusion,
	Occlusion_Blur,
	Surface,
	Lines,
	Bloom,
	Composite,
	Ui,
	Font,
	Glass,
	Blit,
}

Renderer :: struct {
	state:       State,
	error:       string,
	size:        [2]int,
	governor:    bool,
	budget_ms:   f32,
	force:       bool,
	lod_off:     bool,
	stats:       Stats,
	device:      wgpu.Device,
	queue:       wgpu.Queue,
	format:      wgpu.TextureFormat,
	using inner: Inner,
}

@(private)
Inner :: struct {
	ctx:              runtime.Context,
	ready:            proc(r: ^Renderer),
	instance:         wgpu.Instance,
	own_instance:     bool,
	surface:          wgpu.Surface,
	adapter:          wgpu.Adapter,
	linear_out:       bool,
	surface_stale:    bool,
	missed:           bool,
	lagging:          bool,
	layouts:          [Layout]wgpu.BindGroupLayout,
	pipes:            [Pipe]wgpu.RenderPipeline,
	linear:           wgpu.Sampler,
	compare:          wgpu.Sampler,
	cube:             wgpu.Texture,
	cube_view:        wgpu.TextureView,
	glow_cube:        wgpu.Texture,
	glow_cube_view:   wgpu.TextureView,
	font_texture:     Target,
	font_group:       wgpu.BindGroup,
	blank:            Target,
	meshes:           map[u64]Mesh_Slot,
	mesh_version:     u64,
	lods:             Lod_Crew,
	lod_ms:           f32,
	lod_ready:        int,
	materials:        Gpu_Buffer,
	material_count:   int,
	material_version: u64,
	views:            [MAX_VIEWS]View_State,
	frame_index:      u64,
	collect_index:    u64,
	flat:             Flat_State,
	probe:            Probe,
	encoder:          wgpu.CommandEncoder,
	uploaded:         int,
	governor_state:   Governor,
	last_frame:       time.Tick,
	scratch_items:    [dynamic]Order,
}

init :: proc(r: ^Renderer, instance: wgpu.Instance, surface: wgpu.Surface, size: [2]int, ready: proc(r: ^Renderer)) {
	r^ = {}
	r.ctx = context
	r.size = size
	r.ready = ready
	r.governor = surface != nil
	r.budget_ms = 16.6
	r.governor_state.scale = 1
	r.instance = instance
	r.surface = surface
	r.state = .Starting
	r.surface_stale = true
	if instance == nil {
		r.instance = wgpu.CreateInstance(nil)
		r.own_instance = true
	}
	if r.instance == nil {
		fail(r, "WebGPU is not available")
		return
	}
	wgpu.InstanceRequestAdapter(
		r.instance,
		&{powerPreference = .HighPerformance, compatibleSurface = surface},
		{callback = on_adapter, userdata1 = r},
	)
}

init_headless :: proc(r: ^Renderer, size: [2]int, instance: wgpu.Instance = nil) -> bool {
	init(r, instance, nil, size, nil)
	when ODIN_OS != .JS {
		for _ in 0 ..< 200 {
			if r.state != .Starting {
				break
			}
			wgpu.InstanceProcessEvents(r.instance)
			time.sleep(time.Millisecond)
		}
		if r.state == .Starting {
			fail(r, "The graphics device did not answer")
		}
	}
	return r.state == .Ready
}

@(private)
fail :: proc(r: ^Renderer, message: string) {
	if len(r.error) == 0 {
		r.error = strings.clone(message)
	}
	r.state = .Failed
	if r.ready != nil {
		r.ready(r)
	}
}

@(private)
on_adapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, user, _: rawptr) {
	r := (^Renderer)(user)
	context = r.ctx
	if status != .Success || adapter == nil {
		fail(r, fmt.tprintf("No graphics adapter. %s", message))
		return
	}
	r.adapter = adapter
	features: [1]wgpu.FeatureName
	count: uint
	if wgpu.AdapterHasFeature(adapter, .TimestampQuery) {
		features[0] = .TimestampQuery
		count = 1
	}
	wgpu.AdapterRequestDevice(
		adapter,
		&{
			requiredFeatureCount = count,
			requiredFeatures = &features[0],
			deviceLostCallbackInfo = {mode = .AllowSpontaneos, callback = on_lost, userdata1 = r},
			uncapturedErrorCallbackInfo = {callback = on_error, userdata1 = r},
		},
		{callback = on_device, userdata1 = r},
	)
}

@(private)
on_device :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: string, user, _: rawptr) {
	r := (^Renderer)(user)
	context = r.ctx
	if status != .Success || device == nil {
		fail(r, fmt.tprintf("No graphics device. %s", message))
		return
	}
	r.device = device
	r.queue = wgpu.DeviceGetQueue(device)
	choose_format(r)
	build(r)
	if r.stats.errors > 0 {
		fail(r, "The graphics pipelines did not build")
		return
	}
	r.state = .Ready
	if r.ready != nil {
		r.ready(r)
	}
}

@(private)
on_lost :: proc "c" (_: ^wgpu.Device, reason: wgpu.DeviceLostReason, message: string, user, _: rawptr) {
	r := (^Renderer)(user)
	if r == nil || reason == .Destroyed || r.state != .Ready {
		return
	}
	context = r.ctx
	r.error = strings.clone(message)
	r.state = .Lost
}

@(private)
on_error :: proc "c" (_: ^wgpu.Device, kind: wgpu.ErrorType, message: string, user, _: rawptr) {
	r := (^Renderer)(user)
	context = r.ctx
	r.stats.errors += 1
	if len(r.error) == 0 {
		r.error = strings.clone(message)
		fmt.eprintln("gfx", kind, message)
	}
}

@(private)
choose_format :: proc(r: ^Renderer) {
	r.format = .RGBA8Unorm
	if r.surface == nil {
		return
	}
	caps, status := wgpu.SurfaceGetCapabilities(r.surface, r.adapter)
	if status != .Success || caps.formatCount == 0 {
		r.format = .BGRA8Unorm
		return
	}
	defer wgpu.SurfaceCapabilitiesFreeMembers(caps)
	r.format = caps.formats[0]
	for f in caps.formats[:caps.formatCount] {
		if f == .BGRA8Unorm || f == .RGBA8Unorm {
			r.format = f
			break
		}
	}
	r.linear_out = r.format == .BGRA8UnormSrgb || r.format == .RGBA8UnormSrgb
}

resize :: proc(r: ^Renderer, size: [2]int) {
	if r.size == size {
		return
	}
	r.size = size
	r.surface_stale = true
	r.force = true
}

destroy :: proc(r: ^Renderer) {
	if r.device != nil {
		lod_stop(r)
		for id, &m in r.meshes {
			lod_forget(r, id, &m)
			drop_buffer(&m.vertices)
			drop_buffer(&m.indices)
		}
		for &v in r.views {
			view_drop(&v)
		}
		flat_drop(&r.flat)
		probe_drop(&r.probe)
		drop_buffer(&r.materials)
		drop_target(&r.font_texture)
		drop_target(&r.blank)
		drop_group(&r.font_group)
		for p in r.pipes {
			if p != nil {
				wgpu.RenderPipelineRelease(p)
			}
		}
		for l in r.layouts {
			if l != nil {
				wgpu.BindGroupLayoutRelease(l)
			}
		}
		for s in ([2]wgpu.Sampler{r.linear, r.compare}) {
			if s != nil {
				wgpu.SamplerRelease(s)
			}
		}
		for v in ([2]wgpu.TextureView{r.cube_view, r.glow_cube_view}) {
			if v != nil {
				wgpu.TextureViewRelease(v)
			}
		}
		for t in ([2]wgpu.Texture{r.cube, r.glow_cube}) {
			if t != nil {
				wgpu.TextureRelease(t)
			}
		}
		wgpu.QueueRelease(r.queue)
		wgpu.DeviceRelease(r.device)
	}
	if r.adapter != nil {
		wgpu.AdapterRelease(r.adapter)
	}
	if r.own_instance && r.instance != nil {
		wgpu.InstanceRelease(r.instance)
	}
	delete(r.meshes)
	delete(r.scratch_items)
	delete(r.error)
	r^ = {}
}

ACCENT :: core.Color{0.8745, 0.9451, 0.2510, 1}

to_linear :: proc(c: f32) -> f32 {
	if c <= 0.04045 {
		return c / 12.92
	}
	return pow((c + 0.055) / 1.055, 2.4)
}
