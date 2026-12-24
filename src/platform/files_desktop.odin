#+build linux, windows, darwin:default
package platform

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

Save_Job :: struct {
	data: []u8,
}

file_save :: proc(name: string, data: []u8) -> bool {
	if win.window == nil {
		return os.write_entire_file(headless_output(name), data) == nil
	}
	job := new(Save_Job)
	job.data = make([]u8, len(data))
	copy(job.data, data)
	sdl.ShowSaveFileDialog(file_save_chosen, job, win.window, nil, 0, strings.clone_to_cstring(name, context.temp_allocator))
	return true
}

file_save_chosen :: proc "c" (user: rawptr, paths: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	job := (^Save_Job)(user)
	if paths == nil {
		fmt.eprintln("zcad: save dialog failed:", sdl.GetError())
	} else if paths[0] != nil {
		if os.write_entire_file(string(paths[0]), job.data) != nil {
			_ = sdl.RunOnMainThread(file_save_failed, nil, false)
		}
	}
	delete(job.data)
	free(job)
}

file_save_failed :: proc "c" (user: rawptr) {
	sdl.ShowSimpleMessageBox({.ERROR}, "ZCAD", "The file could not be saved.", nil)
}

file_open :: proc() {
	if win.window == nil {
		return
	}
	sdl.ShowOpenFileDialog(file_open_chosen, nil, win.window, nil, 0, nil, false)
}

file_open_chosen :: proc "c" (user: rawptr, paths: [^]cstring, filter: c.int) {
	context = runtime.default_context()
	if paths == nil {
		fmt.eprintln("zcad: open dialog failed:", sdl.GetError())
		return
	}
	if paths[0] != nil {
		inbox_put(string(paths[0]))
	}
}
