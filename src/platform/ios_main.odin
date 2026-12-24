#+build darwin:ios
package platform

import "core:c"
import sdl "vendor:sdl3"

ios_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	return sdl.EnterAppMainCallbacks(argc, argv, ios_init, ios_iterate, ios_event, ios_quit)
}

ios_init :: proc "c" (appstate: ^rawptr, argc: c.int, argv: [^]cstring) -> sdl.AppResult {
	context = win.ctx
	if !window_open() {
		window_report()
		return .FAILURE
	}
	return .CONTINUE
}

ios_iterate :: proc "c" (appstate: rawptr) -> sdl.AppResult {
	context = win.ctx
	window_step()
	return .CONTINUE
}

ios_event :: proc "c" (appstate: rawptr, event: ^sdl.Event) -> sdl.AppResult {
	context = win.ctx
	window_event(event)
	return .CONTINUE
}

ios_quit :: proc "c" (appstate: rawptr, result: sdl.AppResult) {
	context = win.ctx
	window_close()
}
