package platform

import "z:core"
import "z:gfx"

App_Callbacks :: struct {
	init:        proc(host: ^core.Host, renderer: ^gfx.Renderer),
	frame:       proc(input: ^core.Input) -> ^core.Draw_List,
	wants_frame: proc() -> bool,
	shutdown:    proc(),
}

Options :: struct {
	title:      string,
	open_path:  string,
	screenshot: string,
	script:     string,
	size:       [2]int,
	scale:      f32,
	frames:     int,
}

VERSION :: #config(ZCAD_VERSION, "0.1.0-dev")

SPEECH_SECRET :: "elevenlabs"
SPEECH_KEYED :: ODIN_OS == .Linux || ODIN_OS == .Windows

DEFAULT_SIZE :: [2]int{1440, 900}

IS_IOS :: ODIN_PLATFORM_SUBTARGET == .iPhone || ODIN_PLATFORM_SUBTARGET == .iPhoneSimulator

State :: struct {
	app:            App_Callbacks,
	options:        Options,
	host:           core.Host,
	renderer:       gfx.Renderer,
	renderer_ready: bool,
	renderer_size:  [2]int,
	input:          Input_State,
	last_time:      f64,
	frames_drawn:   int,
}

state: State

on_renderer_ready :: proc(r: ^gfx.Renderer) {
	if state.renderer_ready || r.state != .Ready {
		return
	}
	state.renderer_ready = true
	state.app.init(&state.host, r)
}

renderer_broken :: proc() -> bool {
	return state.renderer.state == .Failed || state.renderer.state == .Lost
}

draw_frame :: proc(pixels: [2]int, scale: f32, safe: core.Vec4, time: f64) {
	in_ := &state.input.input
	in_.scale = scale
	in_.size = {f32(pixels.x), f32(pixels.y)} / scale
	in_.safe = safe
	in_.dt = clamp(f32(time - state.last_time), 0, 0.1) if state.frames_drawn > 0 else 1.0 / 60
	in_.time = time
	state.last_time = time
	input_begin_frame(&state.input)
	list := state.app.frame(in_)
	if pixels != state.renderer_size {
		gfx.resize(&state.renderer, pixels)
		state.renderer_size = pixels
	}
	if list != nil {
		gfx.frame(&state.renderer, list)
	}
	state.frames_drawn += 1
	input_end_frame(&state.input)
	http_release_delivered()
	free_all(context.temp_allocator)
}
