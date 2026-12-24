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

Frame_Times :: struct {
	drawn:            int,
	submit:           time.Duration,
	slowest_submit:   time.Duration,
	finished:         time.Duration,
	slowest_finished: time.Duration,
	pass_ms:          [gfx.Pass]f64,
	pass_frames:      [gfx.Pass]int,
	pixels:           int,
	triangles:        int,
}

print_times :: proc(t: ^Frame_Times) {
	drawn := f64(max(t.drawn, 1))
	fmt.printfln(
		"drawn %d finished_average_ms %.3f finished_slowest_ms %.3f submit_average_ms %.3f submit_slowest_ms %.3f pixels %d triangles %d",
		t.drawn,
		time.duration_milliseconds(t.finished) / drawn,
		time.duration_milliseconds(t.slowest_finished),
		time.duration_milliseconds(t.submit) / drawn,
		time.duration_milliseconds(t.slowest_submit),
		t.pixels / max(t.drawn, 1),
		t.triangles / max(t.drawn, 1),
	)
	for kind in gfx.Pass {
		if t.pass_frames[kind] > 0 && t.pass_ms[kind] > 0 {
			fmt.printfln("pass %v frames %d average_ms %.3f", kind, t.pass_frames[kind], t.pass_ms[kind] / f64(t.pass_frames[kind]))
		}
	}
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
	times: Frame_Times
	started := time.tick_now()
	step_frame :: proc(size: [2]int, scale: f32, clock: ^f64, t: ^Frame_Times) {
		begin := time.tick_now()
		draw_frame(size, scale, {}, clock^)
		submit := time.tick_since(begin)
		gfx.finish(&state.renderer)
		finished := time.tick_since(begin)
		clock^ += HEADLESS_STEP
		t.slowest_finished = max(t.slowest_finished, finished)
		t.slowest_submit = max(t.slowest_submit, submit)
		stats := &state.renderer.stats
		if stats.skipped {
			return
		}
		t.drawn += 1
		t.submit += submit
		t.finished += finished
		t.pixels += stats.pixels
		t.triangles += stats.triangles
		for pass, kind in stats.pass {
			if pass.passes > 0 {
				t.pass_frames[kind] += 1
				t.pass_ms[kind] += f64(pass.gpu_ms)
			}
		}
	}
	running := len(script.steps) > 0
	for running && !state.input.input.quit {
		result, step := script_advance(&script, &state.input, state.app.wants_frame() || input_pending(&state.input))
		switch result {
		case .Frame:
			step_frame(size, scale, &clock, &times)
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
		step_frame(size, scale, &clock, &times)
	}
	total := time.duration_milliseconds(time.tick_since(started))
	count := max(state.frames_drawn, 1)
	fmt.printfln(
		"frames %d total_ms %.2f average_ms %.3f slowest_ms %.3f",
		state.frames_drawn,
		total,
		total / f64(count),
		time.duration_milliseconds(times.slowest_finished),
	)
	print_times(&times)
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
