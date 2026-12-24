#+build !js
package platform

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:time"
import "z:gfx"

HEADLESS_STEP :: 1.0 / 60

headless_output :: proc(name: string) -> string {
	folder := os.dir(state.options.screenshot) if state.options.screenshot != "" else "."
	return strings.concatenate({folder, "/", base_name(name)}, context.temp_allocator)
}

run_headless :: proc() -> bool {
	options := &state.options
	size := options.size if options.size.x > 0 else DEFAULT_SIZE
	scale := options.scale if options.scale > 0 else 1
	script: Script
	if options.script != "" {
		source, err := os.read_entire_file(options.script, context.allocator)
		if err != nil {
			fmt.eprintfln("zcad: could not read %s", options.script)
			return false
		}
		if line, message := script_parse(&script, string(source)); message != "" {
			fmt.eprintfln("%s:%d: %s", options.script, line, message)
			return false
		}
	}
	if !open_path_into_input(options.open_path) {
		return false
	}
	if !gfx.init_headless(&state.renderer, size) {
		fmt.eprintln("zcad: no graphics adapter")
		return false
	}
	state.renderer_size = size
	on_renderer_ready(&state.renderer)
	defer state.app.shutdown()

	frames := options.frames if options.frames > 0 else (1 if options.script != "" else 60)
	clock := 0.0
	slowest: time.Duration
	started := time.tick_now()
	step_frame :: proc(size: [2]int, scale: f32, clock: ^f64, slowest: ^time.Duration) {
		begin := time.tick_now()
		draw_frame(size, scale, {}, clock^)
		slowest^ = max(slowest^, time.tick_since(begin))
		clock^ += HEADLESS_STEP
	}
	running := len(script.steps) > 0
	for running && !state.input.input.quit {
		result, step := script_advance(&script, &state.input, state.app.wants_frame())
		switch result {
		case .Frame:
			step_frame(size, scale, &clock, &slowest)
		case .Drop:
			if !open_path_into_input(step.text) {
				return false
			}
		case .Resize:
			size = {int(step.a.x), int(step.a.y)}
		case .Shot:
			if !save_screenshot(step.text) {
				return false
			}
		case .Quit:
			state.input.input.quit = true
		case .Done:
			running = false
		}
	}
	for _ in 0 ..< frames {
		if state.input.input.quit {
			break
		}
		step_frame(size, scale, &clock, &slowest)
	}
	total := time.duration_milliseconds(time.tick_since(started))
	count := max(state.frames_drawn, 1)
	fmt.printfln(
		"frames %d total_ms %.2f average_ms %.3f slowest_ms %.3f",
		state.frames_drawn,
		total,
		total / f64(count),
		time.duration_milliseconds(slowest),
	)
	return options.screenshot == "" || save_screenshot(options.screenshot)
}

save_screenshot :: proc(path: string) -> bool {
	pixels := gfx.capture(&state.renderer)
	defer delete(pixels)
	size := state.renderer_size
	if len(pixels) != size.x * size.y * 4 {
		fmt.eprintfln("zcad: capture returned %d bytes for %dx%d", len(pixels), size.x, size.y)
		return false
	}
	picture := image.Image {
		width    = size.x,
		height   = size.y,
		channels = 4,
		depth    = 8,
	}
	append(&picture.pixels, ..pixels)
	defer delete(picture.pixels)
	encoded: [dynamic]u8
	defer delete(encoded)
	if err := png.save_to_buffer(&encoded, &picture); err != nil {
		fmt.eprintln("zcad: could not encode the screenshot", err)
		return false
	}
	if os.write_entire_file(path, encoded[:]) != nil {
		fmt.eprintfln("zcad: could not write %s", path)
		return false
	}
	return true
}
