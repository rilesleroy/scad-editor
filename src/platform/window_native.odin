#+build !js
package platform

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import sdl "vendor:sdl3"
import "vendor:wgpu"
import "vendor:wgpu/sdl3glue"
import "z:core"
import "z:gfx"

IDLE_WAIT_MS :: 250

Window_State :: struct {
	ctx:        runtime.Context,
	window:     ^sdl.Window,
	instance:   wgpu.Instance,
	surface:    wgpu.Surface,
	open:       bool,
	failed:     bool,
	background: bool,
	in_frame:   bool,
	dirty:      bool,
	main:       int,
	wake_event: u32,
	wake_sent:  bool,
	clip:       string,
	inbox_lock: sync.Mutex,
	inbox:      [dynamic]Dropped_File,
}

win: Window_State

run :: proc(app: App_Callbacks, options := Options{}) {
	state.app = app
	state.options = options
	if state.options.title == "" {
		state.options.title = "ZCAD"
	}
	input_init(&state.input)
	headless := prepare_host(options)
	win.ctx = context
	if headless {
		if !run_headless() {
			os.exit(1)
		}
		return
	}
	when IS_IOS {
		sdl.RunApp(0, nil, ios_main, nil)
	} else {
		sdl.SetMainReady()
		if !window_open() {
			window_report()
			os.exit(1)
		}
		window_loop()
		window_close()
		if win.failed {
			os.exit(1)
		}
	}
}

prepare_host :: proc(options: Options) -> (headless: bool) {
	state.host = native_host()
	headless = options.screenshot != "" || options.script != "" || options.frames > 0
	if headless {
		secrets_forget()
		secrets.memory_only = true
		store_forget()
		store.memory_only = true
	}
	return
}

native_host :: proc() -> core.Host {
	return {
		http_start = http_start,
		http_poll = http_poll,
		speech_start = speech_start,
		speech_stop = speech_stop,
		speech_poll = speech_poll,
		clipboard_get = clipboard_get,
		clipboard_set = clipboard_set,
		secret_get = secret_get,
		secret_set = secret_set,
		file_save = file_save,
		file_open = file_open,
		text_input = text_input,
		now = now,
		store_get = store_get,
		store_set = store_set,
		store_failed = store_failed,
		store_clash = store_clash,
	}
}

now :: proc() -> f64 {
	@(static) start: time.Tick
	if start == {} {
		start = time.tick_now()
	}
	return time.duration_seconds(time.tick_since(start))
}

wake :: proc() {
	if !win.open || sync.atomic_exchange(&win.wake_sent, true) {
		return
	}
	event: sdl.Event
	event.type = sdl.EventType(win.wake_event)
	_ = sdl.PushEvent(&event)
}

window_open :: proc() -> bool {
	title := strings.clone_to_cstring(state.options.title, context.temp_allocator)
	_ = sdl.SetAppMetadata(title, VERSION, "app.zcad.editor")
	sdl.SetHint(sdl.HINT_TOUCH_MOUSE_EVENTS, "0")
	sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	if !sdl.Init({.VIDEO}) {
		return false
	}
	win.main = sync.current_thread_id()
	win.wake_event = sdl.RegisterEvents(1)

	size := state.options.size if state.options.size.x > 0 else DEFAULT_SIZE
	flags := sdl.WindowFlags{.RESIZABLE, .HIGH_PIXEL_DENSITY}
	when ODIN_OS == .Darwin {
		flags += {.METAL}
	}
	when !IS_IOS {
		usable: sdl.Rect
		if sdl.GetDisplayUsableBounds(sdl.GetPrimaryDisplay(), &usable) {
			size.x = min(size.x, int(usable.w))
			size.y = min(size.y, int(usable.h))
		}
	}
	win.window = sdl.CreateWindow(title, c.int(size.x), c.int(size.y), flags)
	if win.window == nil {
		return false
	}
	sdl.SetWindowMinimumSize(win.window, 360, 480)
	win.instance = wgpu.CreateInstance(nil)
	win.surface = sdl3glue.GetSurface(win.instance, win.window)
	if win.surface == nil {
		_ = sdl.SetError("No graphics surface")
		return false
	}
	win.open = true
	pixels, _ := window_metrics()
	state.renderer_size = pixels
	gfx.init(&state.renderer, win.instance, win.surface, pixels, on_renderer_ready)
	when !IS_IOS {
		_ = sdl.AddEventWatch(window_live_resize, nil)
	}
	open_path_into_input(state.options.open_path)
	win.dirty = true
	return true
}

window_report :: proc() {
	message := sdl.GetError()
	fmt.eprintln("zcad:", message)
	sdl.ShowSimpleMessageBox({.ERROR}, "ZCAD cannot continue", message, nil)
}

window_metrics :: proc() -> (pixels: [2]int, scale: f32) {
	w, h: c.int
	sdl.GetWindowSizeInPixels(win.window, &w, &h)
	scale = sdl.GetWindowDisplayScale(win.window)
	if scale <= 0 {
		scale = 1
	}
	return {max(int(w), 1), max(int(h), 1)}, scale
}

window_to_points :: proc() -> f32 {
	scale := sdl.GetWindowDisplayScale(win.window)
	density := sdl.GetWindowPixelDensity(win.window)
	return density / scale if scale > 0 && density > 0 else 1
}

window_safe :: proc() -> core.Vec4 {
	area: sdl.Rect
	w, h: c.int
	if !sdl.GetWindowSafeArea(win.window, &area) || !sdl.GetWindowSize(win.window, &w, &h) {
		return {}
	}
	return core.Vec4{f32(area.x), f32(area.y), f32(w - area.x - area.w), f32(h - area.y - area.h)} * window_to_points()
}

window_loop :: proc() {
	for !state.input.input.quit && !win.failed {
		event: sdl.Event
		if !window_wants_frame() && sdl.WaitEventTimeout(&event, IDLE_WAIT_MS) {
			window_event(&event)
		}
		for sdl.PollEvent(&event) {
			window_event(&event)
		}
		window_step()
	}
}

window_wants_frame :: proc() -> bool {
	if win.background {
		return false
	}
	if !state.renderer_ready {
		return true
	}
	return win.dirty || input_pending(&state.input) || gfx.needs_frame(&state.renderer) || state.app.wants_frame()
}

window_step :: proc() {
	if win.in_frame {
		return
	}
	inbox_deliver()
	if renderer_broken() && !win.failed {
		win.failed = true
		_ = sdl.SetError("%s", strings.clone_to_cstring(state.renderer.error, context.temp_allocator))
		window_report()
	}
	if win.failed {
		return
	}
	if !state.renderer_ready {
		wgpu.InstanceProcessEvents(win.instance)
		if !state.renderer_ready {
			sdl.Delay(5)
		}
		return
	}
	if !window_wants_frame() {
		return
	}
	win.in_frame = true
	defer win.in_frame = false
	win.dirty = false
	pixels, scale := window_metrics()
	started := sdl.GetTicksNS()
	draw_frame(pixels, scale, window_safe(), now())
	if state.frames_drawn == 1 {
		fmt.println("zcad: first frame", pixels.x, pixels.y)
	}
	hidden := sdl.GetWindowFlags(win.window) & {.OCCLUDED, .MINIMIZED, .HIDDEN} != {}
	spent := sdl.GetTicksNS() - started
	if hidden && spent < 50_000_000 {
		sdl.DelayNS(50_000_000 - spent)
	}
}

window_close :: proc() {
	win.open = false
	speech_stop()
	if state.renderer_ready {
		state.app.shutdown()
	}
	sdl.DestroyWindow(win.window)
	sdl.Quit()
}

window_live_resize :: proc "c" (userdata: rawptr, event: ^sdl.Event) -> bool {
	if event.type != .WINDOW_EXPOSED {
		return true
	}
	context = win.ctx
	if sync.current_thread_id() == win.main && !win.in_frame && state.renderer_ready && event.window.data1 != 0 {
		win.dirty = true
		window_step()
	}
	return true
}

window_event :: proc(event: ^sdl.Event) {
	s := &state.input
	#partial switch event.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		s.input.quit = true
	case .MOUSE_MOTION:
		if event.motion.which != sdl.TOUCH_MOUSEID {
			input_mouse_move(s, core.Vec2{event.motion.x, event.motion.y} * window_to_points())
		}
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		if event.button.which == sdl.TOUCH_MOUSEID {
			return
		}
		input_mouse_move(s, core.Vec2{event.button.x, event.button.y} * window_to_points())
		switch event.button.button {
		case sdl.BUTTON_LEFT:
			input_button(s, .Left, event.button.down)
		case sdl.BUTTON_RIGHT:
			input_button(s, .Right, event.button.down)
		case sdl.BUTTON_MIDDLE:
			input_button(s, .Middle, event.button.down)
		}
	case .MOUSE_WHEEL:
		input_wheel(s, {event.wheel.x, event.wheel.y}, .Notch)
	case .WINDOW_MOUSE_LEAVE:
		input_mouse_leave(s)
	case .FINGER_DOWN, .FINGER_UP, .FINGER_MOTION, .FINGER_CANCELED:
		window_finger(event)
	case .PINCH_UPDATE:
		if len(s.touches) == 0 {
			input_pinch(s, event.pinch.scale)
		}
	case .KEY_DOWN, .KEY_UP:
		s.input.mods = mods_from_sdl(event.key.mod)
		input_key(s, key_from_sdl(event.key.key), event.key.down)
	case .TEXT_INPUT:
		input_text(s, string(event.text.text))
	case .DROP_FILE:
		open_path_into_input(string(event.drop.data))
	case .WINDOW_FOCUS_LOST:
		input_release_all(s)
	case .WILL_ENTER_BACKGROUND, .DID_ENTER_BACKGROUND:
		win.background = true
		speech_stop()
		input_release_all(s)
	case .DID_ENTER_FOREGROUND:
		win.background = false
		win.dirty = true
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_EXPOSED, .WINDOW_SHOWN, .WINDOW_RESTORED:
		win.dirty = true
	case .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_SAFE_AREA_CHANGED, .WINDOW_FOCUS_GAINED:
		win.dirty = true
	case .SCREEN_KEYBOARD_SHOWN, .SCREEN_KEYBOARD_HIDDEN:
		win.dirty = true
	case:
		if u32(event.type) == win.wake_event {
			sync.atomic_store(&win.wake_sent, false)
			win.dirty = true
		}
	}
}

window_finger :: proc(event: ^sdl.Event) {
	pixels, scale := window_metrics()
	size := core.Vec2{f32(pixels.x), f32(pixels.y)} / scale
	phase: Touch_Phase
	#partial switch event.type {
	case .FINGER_DOWN:
		phase = .Down
	case .FINGER_MOTION:
		phase = .Move
	case .FINGER_UP:
		phase = .Up
	case:
		phase = .Cancel
	}
	input_touch(&state.input, u64(event.tfinger.fingerID), core.Vec2{event.tfinger.x, event.tfinger.y} * size, phase)
}

mods_from_sdl :: proc(mod: sdl.Keymod) -> (out: bit_set[core.Mod]) {
	if mod & sdl.KMOD_SHIFT != {} {
		out += {.Shift}
	}
	if mod & sdl.KMOD_CTRL != {} {
		out += {.Ctrl}
	}
	if mod & sdl.KMOD_ALT != {} {
		out += {.Alt}
	}
	if mod & sdl.KMOD_GUI != {} {
		out += {.Super}
	}
	return
}

key_from_sdl :: proc(key: sdl.Keycode) -> core.Key_Code {
	switch key {
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		return .Enter
	case sdl.K_ESCAPE:
		return .Escape
	case sdl.K_BACKSPACE:
		return .Backspace
	case sdl.K_DELETE:
		return .Delete
	case sdl.K_TAB:
		return .Tab
	case sdl.K_LEFT:
		return .Left
	case sdl.K_RIGHT:
		return .Right
	case sdl.K_UP:
		return .Up
	case sdl.K_DOWN:
		return .Down
	case sdl.K_HOME:
		return .Home
	case sdl.K_END:
		return .End
	case sdl.K_PAGEUP:
		return .Page_Up
	case sdl.K_PAGEDOWN:
		return .Page_Down
	case sdl.K_SPACE:
		return .Space
	}
	if key < 128 {
		return key_from_char(u8(key))
	}
	return .None
}

text_input :: proc(on: bool, rect: core.Vec4) {
	if win.window == nil {
		return
	}
	if !on {
		if sdl.TextInputActive(win.window) {
			_ = sdl.StopTextInput(win.window)
		}
		return
	}
	r := rect / window_to_points()
	area := sdl.Rect{c.int(r.x), c.int(r.y), c.int(r.z), c.int(r.w)}
	_ = sdl.SetTextInputArea(win.window, &area, 0)
	if !sdl.TextInputActive(win.window) {
		_ = sdl.StartTextInput(win.window)
	}
}

clipboard_get :: proc() -> string {
	if win.window == nil {
		return win.clip
	}
	text := sdl.GetClipboardText()
	if text == nil {
		return ""
	}
	defer sdl.free(text)
	return strings.clone(string(cstring(text)), context.temp_allocator)
}

clipboard_set :: proc(s: string) {
	if win.window == nil {
		delete(win.clip)
		win.clip = strings.clone(s)
		return
	}
	sdl.SetClipboardText(strings.clone_to_cstring(s, context.temp_allocator))
}

open_path_into_input :: proc(path: string) -> bool {
	if path == "" {
		return true
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("zcad: could not read %s", path)
		return false
	}
	input_drop(&state.input, base_name(path), data)
	return true
}

inbox_put :: proc(path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return
	}
	if sync.guard(&win.inbox_lock) {
		append(&win.inbox, Dropped_File{strings.clone(base_name(path)), data})
	}
	wake()
}

inbox_deliver :: proc() {
	sync.guard(&win.inbox_lock)
	for file in win.inbox {
		append(&state.input.drops, file)
	}
	clear(&win.inbox)
}
