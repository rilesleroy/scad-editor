#+build !js
package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "../../src/gfx"

save :: proc(folder, name: string) {
	gfx.frame(&stage.r, &stage.list)
	s := stage.r.stats
	pixels := gfx.capture(&stage.r)
	defer delete(pixels)
	size := gfx.capture_size(&stage.r)
	img: image.Image
	img.width, img.height, img.channels, img.depth = size.x, size.y, 4, 8
	append(&img.pixels, ..pixels)
	defer delete(img.pixels)
	path := strings.concatenate({folder, "/", name, ".png"}, context.temp_allocator)
	if err := png.save_to_file(path, &img); err != nil {
		fmt.eprintln("cannot save", path, err)
		os.exit(1)
	}
	fmt.printfln("%s %vx%v cpu %.2f ms passes %d draws %d tris %d pixels %.1fM", name, size.x, size.y, s.cpu_ms, s.passes, s.draws, s.triangles, f64(s.pixels) / 1e6)
}

bench :: proc() {
	shot_app(1.3333)
	l := &stage.list
	gfx.frame(&stage.r, l)
	orbit, total: f32
	for i in 0 ..< 8 {
		l.viewports[0].camera.yaw += 0.02
		gfx.frame(&stage.r, l)
		delete(gfx.capture(&stage.r))
		if i > 0 {
			orbit += stage.r.stats.cpu_ms / 7
		}
	}
	s := stage.r.stats
	total = f32(s.pixels) / 1e6
	fmt.printfln("orbit 1920x1200 cpu %.3f ms prepare %.3f passes %d draws %d pixels %.2fM llvmpipe gpu %.0f ms", orbit, s.prepare_ms, s.passes, s.draws, total, s.gpu_ms)
	for kind in gfx.Pass {
		p := s.pass[kind]
		fmt.printfln("  %-10v passes %d draws %3d pixels %.2fM cpu %.3f ms llvmpipe %.1f ms", kind, p.passes, p.draws, f64(p.pixels) / 1e6, p.cpu_ms, p.gpu_ms)
	}
	l.pointer = {700, 830}
	gfx.frame(&stage.r, l)
	s = stage.r.stats
	fmt.printfln("pointer only cpu %.3f ms passes %d pixels %.2fM", s.cpu_ms, s.passes, f64(s.pixels) / 1e6)
	gfx.frame(&stage.r, l)
	s = stage.r.stats
	fmt.printfln("unchanged cpu %.3f ms passes %d skipped %v", s.cpu_ms, s.passes, s.skipped)
	for i in 0 ..< 10000 {
		rect(.Overlay, {f32(i % 100) * 14, f32(i / 100) * 9, 10, 6}, {1, 1, 1, 0.2}, 2)
	}
	for i in 0 ..< 4 {
		l.prims[.Overlay][5].rect.x += 1
		gfx.frame(&stage.r, l)
		s = stage.r.stats
		fmt.printfln("10k prims cpu %.3f ms prepare %.3f passes %d draws %d upload %d KB", s.cpu_ms, s.prepare_ms, s.passes, s.draws, s.upload_bytes / 1024)
		if i > 0 {
			delete(gfx.capture(&stage.r))
		}
	}
}

main :: proc() {
	folder := os.args[1] if len(os.args) > 1 else "."
	only := os.args[2] if len(os.args) > 2 else ""
	if !gfx.init_headless(&stage.r, {64, 64}) {
		fmt.eprintln("no device:", stage.r.error)
		os.exit(1)
	}
	meshes()
	if only == "bench" {
		bench()
		return
	}
	for s in SHOTS {
		if only == "" || strings.has_prefix(s.name, only) {
			s.run()
			save(folder, s.name)
		}
	}
	if stage.r.stats.errors > 0 {
		fmt.eprintln("errors", stage.r.stats.errors, stage.r.error)
		os.exit(1)
	}
}
