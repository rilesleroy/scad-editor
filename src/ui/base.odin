package ui

import "base:intrinsics"
import "base:runtime"
import "z:core"

Vec2 :: core.Vec2
Vec4 :: core.Vec4
Color :: core.Color

Id :: distinct u64
NO_ID :: Id(0)

HASH_MUL :: u64(0x9E3779B97F4A7C15)

hash_word :: #force_inline proc(seed: Id, w: u64) -> Id {
	h := (u64(seed) ~ w) * HASH_MUL
	h ~= h >> 32
	h *= 0xD6E8FEB86659FD93
	h ~= h >> 29
	return Id(h | 1)
}

hash_string :: proc(seed: Id, s: string) -> Id {
	h := u64(seed) ~ (u64(len(s)) * 0xA0761D6478BD642F)
	p := raw_data(s)
	n := len(s)
	for n >= 8 {
		h = (h ~ intrinsics.unaligned_load((^u64)(p))) * HASH_MUL
		h ~= h >> 32
		p = p[8:]
		n -= 8
	}
	tail: u64
	for i in 0 ..< n {
		tail |= u64(p[i]) << uint(i * 8)
	}
	return hash_word(Id(h), tail)
}

hash_loc :: #force_inline proc(seed: Id, loc: runtime.Source_Code_Location) -> Id {
	return hash_word(seed, u64(uintptr(raw_data(loc.file_path))) ~ (u64(loc.line) << 40) ~ (u64(loc.column) << 24))
}

visible_label :: proc(s: string) -> string {
	for i in 0 ..< len(s) - 1 {
		if s[i] == '#' && s[i + 1] == '#' {
			return s[:i]
		}
	}
	return s
}

BLOCK_BYTES :: 64 * 1024

Scratch :: struct {
	blocks:    [dynamic][]u8,
	block:     int,
	used:      int,
	allocator: runtime.Allocator,
}

scratch_init :: proc(s: ^Scratch, allocator: runtime.Allocator) {
	s.allocator = allocator
	s.blocks = make([dynamic][]u8, allocator)
	append(&s.blocks, make([]u8, BLOCK_BYTES, allocator))
}

scratch_free :: proc(s: ^Scratch) {
	for b in s.blocks {
		delete(b, s.allocator)
	}
	delete(s.blocks)
	s^ = {}
}

scratch_reset :: proc(s: ^Scratch) {
	s.block = 0
	s.used = 0
}

scratch_bytes :: proc(s: ^Scratch, n: int) -> []u8 {
	need := (n + 15) & ~int(15)
	for {
		b := s.blocks[s.block]
		if s.used + need <= len(b) {
			out := b[s.used:][:n]
			s.used += need
			return out
		}
		s.block += 1
		s.used = 0
		if s.block == len(s.blocks) {
			append(&s.blocks, make([]u8, max(BLOCK_BYTES, need), s.allocator))
		} else if len(s.blocks[s.block]) < need {
			delete(s.blocks[s.block], s.allocator)
			s.blocks[s.block] = make([]u8, need, s.allocator)
		}
	}
}

scratch_slice :: proc(s: ^Scratch, $T: typeid, n: int) -> []T {
	b := scratch_bytes(s, n * size_of(T))
	return ([^]T)(raw_data(b))[:n]
}

scratch_string :: proc(s: ^Scratch, text: string) -> string {
	b := scratch_bytes(s, len(text))
	copy(b, text)
	return string(b)
}

push_raw :: #force_inline proc(a: ^[dynamic]$T) -> ^T {
	n := len(a)
	if n == cap(a) {
		reserve(a, max(64, n * 2))
	}
	(^runtime.Raw_Dynamic_Array)(a).len = n + 1
	return &raw_data(a^)[n]
}

rect_has :: #force_inline proc(r: Vec4, p: Vec2) -> bool {
	return p.x >= r.x && p.y >= r.y && p.x < r.x + r.z && p.y < r.y + r.w
}

rect_cut :: #force_inline proc(a, b: Vec4) -> Vec4 {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.z, b.x + b.z)
	y1 := min(a.y + a.w, b.y + b.w)
	return {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

rect_touches :: #force_inline proc(a, b: Vec4) -> bool {
	return a.x < b.x + b.z && b.x < a.x + a.z && a.y < b.y + b.w && b.y < a.y + a.w
}

rect_inset :: #force_inline proc(r: Vec4, d: f32) -> Vec4 {
	return {r.x + d, r.y + d, max(0, r.z - 2 * d), max(0, r.w - 2 * d)}
}

rect_gap :: proc(a, b: Vec4) -> f32 {
	dx := max(0, max(a.x - (b.x + b.z), b.x - (a.x + a.z)))
	dy := max(0, max(a.y - (b.y + b.w), b.y - (a.y + a.w)))
	return max(dx, dy)
}

with_alpha :: #force_inline proc(col: Color, a: f32) -> Color {
	return {col.r, col.g, col.b, col.a * a}
}
