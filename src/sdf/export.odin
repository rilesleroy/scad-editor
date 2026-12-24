package sdf

import "core:fmt"
import "core:hash"
import "core:math"
import "core:strings"
import "z:core"

Export_Part :: struct {
	name:  string,
	mesh:  ^core.Mesh,
	xform: core.Mat4,
	color: core.Vec3,
}

@(private)
put_u16 :: proc "contextless" (out: []u8, at: int, v: u16) {
	out[at], out[at + 1] = u8(v), u8(v >> 8)
}

@(private)
put_u32 :: proc "contextless" (out: []u8, at: int, v: u32) {
	out[at], out[at + 1], out[at + 2], out[at + 3] = u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)
}

@(private)
put_vec3 :: proc "contextless" (out: []u8, at: int, v: core.Vec3) {
	put_u32(out, at, transmute(u32)v.x)
	put_u32(out, at + 4, transmute(u32)v.y)
	put_u32(out, at + 8, transmute(u32)v.z)
}

write_stl :: proc(m: ^core.Mesh, allocator := context.allocator) -> []u8 {
	count := len(m.indices) / 3
	out := make([]u8, 84 + count * 50, allocator)
	copy(out, "ZCAD binary STL, millimetres")
	put_u32(out, 80, u32(count))
	for i in 0 ..< count {
		a := m.vertices[m.indices[i * 3]].pos
		b := m.vertices[m.indices[i * 3 + 1]].pos
		c := m.vertices[m.indices[i * 3 + 2]].pos
		n := cross3(b - a, c - a)
		l := math.sqrt(dot3(n, n))
		n = n / l if l > 0 else {}
		at := 84 + i * 50
		put_vec3(out, at, n)
		put_vec3(out, at + 12, a)
		put_vec3(out, at + 24, b)
		put_vec3(out, at + 36, c)
	}
	return out
}

@(private)
Zip_Entry :: struct {
	name:   string,
	data:   []u8,
	crc:    u32,
	offset: u32,
}

@(private)
ZIP_DATE :: u16((2026 - 1980) << 9 | 1 << 5 | 1)

@(private)
zip_store :: proc(entries: []Zip_Entry, allocator := context.allocator) -> []u8 {
	total := 22
	for e in entries {
		total += 30 + 46 + 2 * len(e.name) + len(e.data)
	}
	out := make([]u8, total, allocator)
	at := 0
	for &e in entries {
		e.crc = hash.crc32(e.data)
		e.offset = u32(at)
		put_u32(out, at, 0x04034b50)
		zip_common(out, at + 4, &e)
		copy(out[at + 30:], e.name)
		at += 30 + len(e.name)
		copy(out[at:], e.data)
		at += len(e.data)
	}
	directory := at
	for &e in entries {
		put_u32(out, at, 0x02014b50)
		put_u16(out, at + 4, 20)
		zip_common(out, at + 6, &e)
		put_u32(out, at + 42, e.offset)
		copy(out[at + 46:], e.name)
		at += 46 + len(e.name)
	}
	put_u32(out, at, 0x06054b50)
	put_u16(out, at + 8, u16(len(entries)))
	put_u16(out, at + 10, u16(len(entries)))
	put_u32(out, at + 12, u32(at - directory))
	put_u32(out, at + 16, u32(directory))
	return out
}

@(private)
zip_common :: proc(out: []u8, at: int, e: ^Zip_Entry) {
	put_u16(out, at, 20)
	put_u16(out, at + 2, 0x0800)
	put_u16(out, at + 8, ZIP_DATE)
	put_u32(out, at + 10, e.crc)
	put_u32(out, at + 14, u32(len(e.data)))
	put_u32(out, at + 18, u32(len(e.data)))
	put_u16(out, at + 22, u16(len(e.name)))
}

@(private)
xml_text :: proc(b: ^strings.Builder, s: string) {
	for r in s {
		switch r {
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '&':
			strings.write_string(b, "&amp;")
		case '"':
			strings.write_string(b, "&quot;")
		case:
			if r >= 32 {
				strings.write_rune(b, r)
			}
		}
	}
}

@(private)
srgb_byte :: proc(v: f32) -> int {
	c := clamp(v, 0, 1)
	s := c * 12.92 if c <= 0.0031308 else 1.055 * math.pow(c, 1.0 / 2.4) - 0.055
	return int(math.round(s * 255))
}

CONTENT_TYPES :: `<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>`
RELATIONSHIPS :: `<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>`

@(private)
Welded :: struct {
	points: [dynamic]core.Vec3,
	map_to: []u32,
}

@(private)
weld :: proc(m: ^core.Mesh) -> (w: Welded) {
	w.points = make([dynamic]core.Vec3, 0, len(m.vertices))
	w.map_to = make([]u32, len(m.vertices))
	seen := make(map[core.Vec3]u32, len(m.vertices))
	defer delete(seen)
	for v, i in m.vertices {
		p := v.pos + 0
		at, found := seen[p]
		if !found {
			at = u32(len(w.points))
			append(&w.points, p)
			seen[p] = at
		}
		w.map_to[i] = at
	}
	return
}

write_3mf :: proc(parts: []Export_Part, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(0, 1 << 16)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `<?xml version="1.0" encoding="UTF-8"?>`)
	strings.write_string(&b, "\n")
	strings.write_string(&b, `<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><metadata name="Application">ZCAD</metadata><resources><basematerials id="1">`)
	for p in parts {
		strings.write_string(&b, `<base name="`)
		xml_text(&b, p.name)
		fmt.sbprintf(&b, "\" displaycolor=\"#%02X%02X%02XFF\"/>", srgb_byte(p.color.x), srgb_byte(p.color.y), srgb_byte(p.color.z))
	}
	if len(parts) == 0 {
		strings.write_string(&b, `<base name="none" displaycolor="#808080FF"/>`)
	}
	strings.write_string(&b, "</basematerials>")
	for p, i in parts {
		if p.mesh == nil || len(p.mesh.indices) == 0 {
			continue
		}
		fmt.sbprintf(&b, "<object id=\"%d\" type=\"model\" pid=\"1\" pindex=\"%d\" name=\"", i + 2, i)
		xml_text(&b, p.name)
		strings.write_string(&b, "\"><mesh><vertices>")
		w := weld(p.mesh)
		defer delete(w.points)
		defer delete(w.map_to)
		for v in w.points {
			fmt.sbprintf(&b, "<vertex x=\"%.6f\" y=\"%.6f\" z=\"%.6f\"/>", v.x, v.y, v.z)
		}
		strings.write_string(&b, "</vertices><triangles>")
		for t := 0; t + 2 < len(p.mesh.indices); t += 3 {
			x, y, z := w.map_to[p.mesh.indices[t]], w.map_to[p.mesh.indices[t + 1]], w.map_to[p.mesh.indices[t + 2]]
			if x == y || y == z || x == z {
				continue
			}
			fmt.sbprintf(&b, "<triangle v1=\"%d\" v2=\"%d\" v3=\"%d\"/>", x, y, z)
		}
		strings.write_string(&b, "</triangles></mesh></object>")
	}
	strings.write_string(&b, "</resources><build>")
	for p, i in parts {
		if p.mesh == nil || len(p.mesh.indices) == 0 {
			continue
		}
		m := p.xform
		fmt.sbprintf(
			&b,
			"<item objectid=\"%d\" transform=\"%.6f %.6f %.6f %.6f %.6f %.6f %.6f %.6f %.6f %.6f %.6f %.6f\"/>",
			i + 2,
			m[0, 0],
			m[1, 0],
			m[2, 0],
			m[0, 1],
			m[1, 1],
			m[2, 1],
			m[0, 2],
			m[1, 2],
			m[2, 2],
			m[0, 3],
			m[1, 3],
			m[2, 3],
		)
	}
	strings.write_string(&b, "</build></model>")
	entries := [3]Zip_Entry {
		{name = "[Content_Types].xml", data = transmute([]u8)string(CONTENT_TYPES)},
		{name = "_rels/.rels", data = transmute([]u8)string(RELATIONSHIPS)},
		{name = "3D/3dmodel.model", data = b.buf[:]},
	}
	return zip_store(entries[:], allocator)
}
