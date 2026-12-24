package platform

import "base:runtime"
import "core:strings"
import "vendor:wgpu"
import "z:core"
import "z:gfx"

foreign import page "zcad"

@(default_calling_convention = "contextless")
foreign page {
	page_now :: proc() -> f64 ---
	page_wake :: proc() ---
	page_fail :: proc(text: string) ---
	page_http :: proc(id: u32, method, url, headers: string, body: []u8) ---
	page_secret_load :: proc(name: string, out: ^[]u8) ---
	page_secret_store :: proc(name, value: string) -> bool ---
	page_store_get :: proc(name: string, out: ^[]u8) ---
	page_store_set :: proc(name: string, data: []u8) -> bool ---
	page_store_failed :: proc(name: string) -> bool ---
	page_store_clash :: proc(name: string) -> bool ---
	page_save :: proc(name: string, data: []u8) -> bool ---
	page_refused :: proc(of: core.Refusal) -> bool ---
	page_framed :: proc() -> bool ---
	page_open :: proc() ---
	page_copy :: proc(text: string) ---
	page_text_input :: proc(on: bool, x, y, w, h: f32) ---
	page_speech_supported :: proc() -> bool ---
	page_speech_start :: proc() ---
	page_speech_stop :: proc() ---
}

Window_State :: struct {
	ctx:      runtime.Context,
	instance: wgpu.Instance,
	surface:  wgpu.Surface,
	pixels:   [2]int,
	scale:    f32,
	safe:     core.Vec4,
	clip:     string,
	dirty:    bool,
}

win: Window_State

run :: proc(app: App_Callbacks, options := Options{}) {
	state.app = app
	state.options = options
	input_init(&state.input)
	state.host = {
		http_start    = http_start,
		http_poll     = http_poll,
		speech_start  = speech_start,
		speech_stop   = speech_stop,
		speech_poll   = speech_poll,
		clipboard_get = clipboard_get,
		clipboard_set = clipboard_set,
		secret_get    = secret_get,
		secret_set    = secret_set,
		file_save     = file_save,
		file_open     = file_open,
		text_input    = text_input,
		now           = now,
		store_get     = store_get,
		store_set     = store_set,
		store_failed  = store_failed,
		store_clash   = store_clash,
		refusal       = refusal,
	}
	win.ctx = context
	win.instance = wgpu.CreateInstance(nil)
	canvas := wgpu.SurfaceSourceCanvasHTMLSelector {
		sType    = .SurfaceSourceCanvasHTMLSelector,
		selector = "#canvas",
	}
	win.surface = wgpu.InstanceCreateSurface(win.instance, &{nextInChain = &canvas})
	if win.pixels == {} {
		win.pixels = {1, 1}
		win.scale = 1
	}
	state.renderer_size = win.pixels
	gfx.init(&state.renderer, win.instance, win.surface, win.pixels, page_renderer_ready)
}

page_renderer_ready :: proc(r: ^gfx.Renderer) {
	if renderer_broken() {
		page_fail(state.renderer.error)
		return
	}
	on_renderer_ready(r)
	wake()
}

now :: proc() -> f64 {
	return page_now()
}

wake :: proc() {
	win.dirty = true
	page_wake()
}

clipboard_get :: proc() -> string {
	return win.clip
}

clipboard_set :: proc(s: string) {
	delete(win.clip)
	win.clip = strings.clone(s)
	page_copy(s)
}

file_save :: proc(name: string, data: []u8) -> bool {
	return page_save(name, data)
}

file_open :: proc() {
	page_open()
}

text_input :: proc(on: bool, rect: core.Vec4) {
	page_text_input(on, rect.x, rect.y, rect.z, rect.w)
}

refusal :: proc(of: core.Refusal) -> string {
	if !page_refused(of) {
		return ""
	}
	framed := page_framed()
	switch of {
	case .Store:
		return "This page does not let ZCAD keep your work. Save it to a file, or open ZCAD in its own tab." if framed else "This browser is not keeping your work. Save it to a file before you close the page."
	case .File:
		return "If it did not arrive, this page blocks downloads: open ZCAD in its own tab."
	case .Keys:
		return "This page does not let ZCAD keep keys. Open ZCAD in its own tab." if framed else "This browser does not let ZCAD keep keys. Allow site data for this page."
	case .Speech:
		return "This browser has no dictation. Chrome, Edge and Safari have it."
	case .Online:
		return "This page does not allow online services. Open ZCAD in its own tab to use them." if framed else "This page does not allow online services."
	case .Copy:
		return "This page does not let ZCAD copy text. Open ZCAD in its own tab." if framed else "The browser did not let ZCAD copy the text."
	}
	return ""
}

secret_load :: proc(name: string) -> string {
	out: []u8
	page_secret_load(name, &out)
	return string(out)
}

secret_store :: proc(name, value: string) -> bool {
	return page_secret_store(name, value)
}

store_get :: proc(name: string) -> []u8 {
	out: []u8
	page_store_get(name, &out)
	return out
}

store_set :: proc(name: string, data: []u8) -> bool {
	return page_store_set(name, data)
}

store_failed :: proc(name: string) -> bool {
	return page_store_failed(name)
}

store_clash :: proc(name: string) -> bool {
	return page_store_clash(name)
}

http_send :: proc(job: ^Http_Job, req: core.Http_Request) {
	headers := strings.builder_make(context.temp_allocator)
	for h in req.headers {
		strings.write_string(&headers, h.name)
		strings.write_byte(&headers, '\n')
		strings.write_string(&headers, h.value)
		strings.write_byte(&headers, '\n')
	}
	page_http(job.response.id, req.method if req.method != "" else "GET", req.url, strings.to_string(headers), req.body)
}

@(export)
zcad_alloc :: proc "c" (size: int) -> rawptr {
	context = win.ctx
	return raw_data(make([]u8, max(size, 1)))
}

@(export)
zcad_wants :: proc "c" () -> bool {
	context = win.ctx
	return state.renderer_ready && (win.dirty || input_pending(&state.input) || gfx.needs_frame(&state.renderer) || state.app.wants_frame())
}

@(export)
zcad_frame :: proc "c" () -> bool {
	context = win.ctx
	if renderer_broken() {
		page_fail(state.renderer.error)
		return false
	}
	if !state.renderer_ready {
		return false
	}
	win.dirty = false
	draw_frame(win.pixels, win.scale, win.safe, now())
	return zcad_wants()
}

@(export)
zcad_frames_drawn :: proc "c" () -> int {
	return state.frames_drawn
}

@(export)
zcad_resize :: proc "c" (width, height: int, scale, left, top, right, bottom: f32) {
	win.pixels = {max(width, 1), max(height, 1)}
	win.scale = scale if scale > 0 else 1
	win.safe = {left, top, right, bottom}
	win.dirty = true
}

@(export)
zcad_mouse :: proc "c" (x, y: f32, buttons: int) {
	context = win.ctx
	input_mouse_move(&state.input, {x, y})
	masks := [core.Button]int {
		.Left   = 1,
		.Right  = 2,
		.Middle = 4,
	}
	for mask, button in masks {
		down := buttons & mask != 0
		if down != input_button_held(&state.input, button) {
			input_button(&state.input, button, down)
		}
	}
}

@(export)
zcad_mouse_leave :: proc "c" () {
	context = win.ctx
	input_mouse_leave(&state.input)
}

@(export)
zcad_touch :: proc "c" (id: int, x, y: f32, phase: Touch_Phase) {
	context = win.ctx
	input_touch(&state.input, u64(id), {x, y}, phase)
}

@(export)
zcad_wheel :: proc "c" (x, y: f32, mode: int, zooming: bool) {
	context = win.ctx
	input_browser_wheel(&state.input, {x, y}, mode, zooming)
}

@(export)
zcad_pinch :: proc "c" (factor: f32) {
	context = win.ctx
	if len(state.input.touches) == 0 {
		input_pinch(&state.input, factor)
	}
}

@(export)
zcad_key :: proc "c" (name: [^]u8, length: int, down, shift, ctrl, alt, super: bool) {
	context = win.ctx
	text := string(name[:length])
	defer delete(text)
	mods: bit_set[core.Mod]
	if shift {
		mods += {.Shift}
	}
	if ctrl {
		mods += {.Ctrl}
	}
	if alt {
		mods += {.Alt}
	}
	if super {
		mods += {.Super}
	}
	input_key(&state.input, key_from_name(text), down, mods)
}

@(export)
zcad_text :: proc "c" (text: [^]u8, length: int) {
	context = win.ctx
	input_text(&state.input, string(text[:length]))
	delete(text[:length])
}

@(export)
zcad_clipboard :: proc "c" (text: [^]u8, length: int) {
	context = win.ctx
	delete(win.clip)
	win.clip = string(text[:length])
}

@(export)
zcad_blur :: proc "c" () {
	context = win.ctx
	input_release_all(&state.input)
}

@(export)
zcad_drop :: proc "c" (name: [^]u8, name_length: int, data: [^]u8, length: int) {
	context = win.ctx
	input_drop(&state.input, string(name[:name_length]), data[:length])
	delete(name[:name_length])
}

@(export)
zcad_http_done :: proc "c" (id: u32, status: int, body: [^]u8, length: int, error: [^]u8, error_length: int) {
	context = win.ctx
	defer delete(error[:error_length])
	for job in http_table.jobs {
		if job.response.id == id {
			http_finish(job, status, body[:length], string(error[:error_length]))
			return
		}
	}
	delete(body[:length])
}
