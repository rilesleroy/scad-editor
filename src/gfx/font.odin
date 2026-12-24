package gfx

import "base:runtime"
import "core:mem"
import "z:core"

FONT_BIN :: #load("../../assets/font.bin")
FONT_MAGIC :: u32(0x314e465a)

@(private)
Font_Head :: struct {
	ascent:  f32,
	descent: f32,
	line:    f32,
	first:   u32,
	last:    u32,
	count:   u32,
}

@(private)
Font_File :: struct {
	magic:  u32,
	width:  u32,
	height: u32,
	spread: f32,
	heads:  [core.Font_Id]Font_Head,
}

@(private)
Font_Record :: struct {
	code:  u32,
	glyph: core.Glyph,
}

@(private)
Font_Set :: struct {
	ready:  bool,
	file:   Font_File,
	fonts:  [core.Font_Id]core.Font,
	pixels: []u8,
}

@(private)
font_set: Font_Set

@(private)
fonts_load :: proc() {
	if font_set.ready {
		return
	}
	data := FONT_BIN
	assert(len(data) > size_of(Font_File))
	mem.copy(&font_set.file, raw_data(data), size_of(Font_File))
	assert(font_set.file.magic == FONT_MAGIC)
	at := size_of(Font_File)
	allocator := runtime.default_context().allocator
	for id in core.Font_Id {
		head := font_set.file.heads[id]
		glyphs := make([]core.Glyph, int(head.last - head.first) + 1, allocator)
		for _ in 0 ..< head.count {
			rec: Font_Record
			mem.copy(&rec, raw_data(data[at:]), size_of(Font_Record))
			at += size_of(Font_Record)
			glyphs[rec.code - head.first] = rec.glyph
		}
		font_set.fonts[id] = {
			ascent = head.ascent,
			descent = head.descent,
			line = head.line,
			first = int(head.first),
			glyphs = glyphs,
		}
	}
	font_set.pixels = data[at:]
	font_set.ready = true
}

font :: proc(id: core.Font_Id) -> ^core.Font {
	fonts_load()
	return &font_set.fonts[id]
}
