package main

import "core:fmt"
import "core:os"
import "core:slice"
import tt "vendor:stb/truetype"
import "z:core"

EM :: 48
PAD :: 8
WIDTH :: 2048
MAGIC :: u32(0x314e465a)
SYMBOLS :: "–—‘’“”•…←↑→↓↔↕↗↘↖↙⌀⌘⇧⌥⏎⌫✓✕✗≤≥≈≠∞√∅△▲▼▶◀▸▾●○■□◆◇−∠∥⊥Δπ′″€™★↺↻↩⎋μΩθφλστ"

Raster :: struct {
	font:   int,
	code:   rune,
	pixels: [^]byte,
	w, h:   i32,
	ox, oy: i32,
	x, y:   i32,
	advance: f32,
}

Record :: struct {
	code:  u32,
	glyph: core.Glyph,
}

Head :: struct {
	ascent:  f32,
	descent: f32,
	line:    f32,
	first:   u32,
	last:    u32,
	count:   u32,
}

put :: proc(out: ^[dynamic]u8, v: $T) {
	v := v
	append(out, ..slice.bytes_from_ptr(&v, size_of(T)))
}

alias :: proc(r: rune) -> rune {
	switch r {
	case '⌀':
		return 'Ø'
	case '▸':
		return '▶'
	case '▾':
		return '▼'
	case '✕':
		return '✗'
	case 0x2126:
		return 'Ω'
	}
	return r
}

main :: proc() {
	if len(os.args) != 5 {
		fmt.eprintln("usage: bake_font regular.ttf medium.ttf mono.ttf out.bin")
		os.exit(1)
	}
	runes: [dynamic]rune
	for r in rune(32) ..= rune(126) {
		append(&runes, r)
	}
	for r in rune(160) ..= rune(255) {
		append(&runes, r)
	}
	for r in SYMBOLS {
		append(&runes, r)
	}
	append(&runes, rune(0x2126))
	rasters: [dynamic]Raster
	heads: [3]Head
	for f in 0 ..< 3 {
		data, err := os.read_entire_file(os.args[1 + f], context.allocator)
		if err != nil {
			fmt.eprintln("cannot read", os.args[1 + f])
			os.exit(1)
		}
		info: tt.fontinfo
		if !tt.InitFont(&info, raw_data(data), 0) {
			fmt.eprintln("bad font", os.args[1 + f])
			os.exit(1)
		}
		ascent, descent, gap: i32
		tt.GetFontVMetrics(&info, &ascent, &descent, &gap)
		scale := tt.ScaleForMappingEmToPixels(&info, EM)
		em := scale / EM
		heads[f] = {f32(ascent) * em, -f32(descent) * em, f32(ascent - descent + gap) * em, 32, 0, 0}
		for r in runes {
			index := tt.FindGlyphIndex(&info, r)
			if index == 0 {
				index = tt.FindGlyphIndex(&info, alias(r))
			}
			if index == 0 {
				fmt.println("missing", r, "in", os.args[1 + f])
				continue
			}
			item := Raster{font = f, code = r}
			advance, bearing: i32
			tt.GetGlyphHMetrics(&info, index, &advance, &bearing)
			item.advance = f32(advance) * em
			item.pixels = tt.GetGlyphSDF(&info, scale, index, PAD, 128, 127.0 / PAD, &item.w, &item.h, &item.ox, &item.oy)
			if item.pixels == nil {
				item.w, item.h = 0, 0
			}
			append(&rasters, item)
			heads[f].count += 1
			heads[f].last = max(heads[f].last, u32(r))
		}
	}
	order := make([]int, len(rasters))
	for &o, i in order {
		o = i
	}
	context.user_ptr = &rasters
	slice.sort_by(order, proc(a, b: int) -> bool {
		list := (^[dynamic]Raster)(context.user_ptr)
		return list[a].h > list[b].h
	})
	x, y, shelf: i32 = 1, 1, 0
	for o in order {
		g := &rasters[o]
		if g.w == 0 {
			continue
		}
		if x + g.w + 1 > WIDTH {
			x = 1
			y += shelf + 1
			shelf = 0
		}
		g.x, g.y = x, y
		x += g.w + 1
		shelf = max(shelf, g.h)
	}
	height := (y + shelf + 1 + 3) & ~i32(3)
	atlas := make([]u8, WIDTH * int(height))
	for g in rasters {
		for row in 0 ..< g.h {
			copy(atlas[int(g.y + row) * WIDTH + int(g.x):], g.pixels[row * g.w:][:g.w])
		}
	}
	out: [dynamic]u8
	put(&out, MAGIC)
	put(&out, u32(WIDTH))
	put(&out, u32(height))
	put(&out, f32(PAD) / EM)
	for h in heads {
		put(&out, h)
	}
	for g in rasters {
		rec := Record {
			code = u32(g.code),
			glyph = {advance = g.advance},
		}
		if g.w > 0 {
			rec.glyph.uv = {f32(g.x) / WIDTH, f32(g.y) / f32(height), f32(g.w) / WIDTH, f32(g.h) / f32(height)}
			rec.glyph.offset = {f32(g.ox), f32(g.oy)} / EM
			rec.glyph.size = {f32(g.w), f32(g.h)} / EM
		}
		put(&out, rec)
	}
	append(&out, ..atlas)
	if os.write_entire_file(os.args[4], out[:]) != nil {
		fmt.eprintln("cannot write", os.args[4])
		os.exit(1)
	}
	fmt.println("glyphs", len(rasters), "atlas", WIDTH, "x", height, "bytes", len(out))
}
