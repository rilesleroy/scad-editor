package ui

import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "z:core"

Text_Style :: struct {
	font:     core.Font_Id,
	size:     f32,
	tracking: f32,
	leading:  f32,
	color:    Color,
	upper:    bool,
	tabular:  bool,
}

Text_Kind :: enum u8 {
	Body,
	Strong,
	Muted,
	Small,
	Label,
	Mono,
	Title,
	Display,
}

Line :: struct {
	begin: i32,
	end:   i32,
	next:  i32,
	width: f32,
}

LABEL_TRACKING :: f32(0.48)
BODY_TRACKING :: f32(-0.176)

text_style :: proc(c: ^Ctx, kind: Text_Kind) -> Text_Style {
	t := &c.theme
	switch kind {
	case .Body:
		return {.Regular, 14, BODY_TRACKING, 1.4, t.text, false, false}
	case .Strong:
		return {.Medium, 14, BODY_TRACKING, 1.4, t.text, false, false}
	case .Muted:
		return {.Regular, 14, BODY_TRACKING, 1.4, t.muted, false, false}
	case .Small:
		return {.Regular, 12, -0.1, 1.35, t.muted, false, false}
	case .Label:
		return {.Medium, 12, LABEL_TRACKING, 1.35, t.muted, true, false}
	case .Mono:
		return {.Mono, 13, 0, 1.4, t.text, false, false}
	case .Title:
		return {.Medium, 20, -0.32, 1.2, t.text, false, false}
	case .Display:
		return {.Medium, 34, -0.68, 1.1, t.text, false, false}
	}
	return {}
}

line_height :: #force_inline proc(t: Text_Style) -> f32 {
	return math.round(t.size * t.leading)
}

glyph_of :: #force_inline proc(f: ^core.Font, r: rune) -> ^core.Glyph {
	i := int(r) - f.first
	if uint(i) < uint(len(f.glyphs)) {
		g := &raw_data(f.glyphs)[i]
		if g.advance > 0 {
			return g
		}
	}
	return glyph_fallback(f, r)
}

is_joiner :: proc(r: rune) -> bool {
	switch r {
	case 0x0300 ..= 0x036F, 0x1AB0 ..= 0x1AFF, 0x20D0 ..= 0x20FF, 0xFE00 ..= 0xFE0F, 0x200B ..= 0x200D, 0x1F3FB ..= 0x1F3FF, 0xE0020 ..= 0xE007F:
		return true
	}
	return false
}

@(private)
glyph_fallback :: proc(f: ^core.Font, r: rune) -> ^core.Glyph {
	if is_joiner(r) || r == '\n' || r == '\r' {
		return nil
	}
	near := r
	switch r {
	case '\t', 0xA0, 0x2002 ..= 0x200A:
		near = ' '
	case '\u2018', '\u2019', '\u2032':
		near = '\''
	case '\u201C', '\u201D', '\u2033':
		near = '"'
	case '\u2010' ..= '\u2015', '\u2212':
		near = '-'
	case '\u00D7':
		near = 'x'
	case '\u00B5', '\u03BC':
		near = 'u'
	case '\u2022', '\u00B7':
		near = '.'
	case '\u03A9', '\u2126':
		near = 'R'
	case:
		near = '?'
	}
	for pick in ([2]rune{near, '?'}) {
		i := int(pick) - f.first
		if i >= 0 && i < len(f.glyphs) && f.glyphs[i].advance > 0 {
			return &f.glyphs[i]
		}
	}
	return nil
}

font_has :: proc(f: ^core.Font, r: rune) -> bool {
	i := int(r) - f.first
	return i >= 0 && i < len(f.glyphs) && f.glyphs[i].advance > 0
}

ellipsis_of :: proc(f: ^core.Font) -> string {
	return "\u2026" if font_has(f, '\u2026') else "..."
}

digit_advance :: #force_inline proc(f: ^core.Font) -> f32 {
	i := int('0') - f.first
	if i >= 0 && i < len(f.glyphs) {
		return f.glyphs[i].advance
	}
	return 0
}

next_rune :: #force_inline proc(s: string, i: int) -> (r: rune, n: int) {
	b := s[i]
	if b < 0x80 {
		return rune(b), 1
	}
	return utf8.decode_rune_in_string(s[i:])
}

advance_of :: #force_inline proc(f: ^core.Font, t: ^Text_Style, r: rune, digit: f32) -> f32 {
	if t.tabular && r >= '0' && r <= '9' {
		return digit * t.size + t.tracking
	}
	g := glyph_of(f, r)
	if g == nil {
		return 0
	}
	return g.advance * t.size + t.tracking
}

measure :: proc(c: ^Ctx, s: string, t: Text_Style) -> f32 {
	t := t
	f := c.fonts[t.font]
	if f == nil || len(s) == 0 {
		return 0
	}
	if t.tabular {
		digit := digit_advance(f)
		w: f32
		for i := 0; i < len(s); {
			r, n := next_rune(s, i)
			w += advance_of(f, &t, r, digit)
			i += n
		}
		return max(0, w - t.tracking)
	}
	w: f32
	count := 0
	first := f.first
	glyphs := raw_data(f.glyphs)
	limit := uint(len(f.glyphs))
	for i := 0; i < len(s); {
		b := s[i]
		k := uint(int(b) - first)
		if b < 0x80 && k < limit && glyphs[k].advance > 0 {
			w += glyphs[k].advance
			count += 1
			i += 1
			continue
		}
		r, n := next_rune(s, i)
		g := glyph_of(f, r)
		if g != nil {
			w += g.advance
			count += 1
		}
		i += n
	}
	return max(0, w * t.size + f32(count - 1) * t.tracking)
}

caret_x :: proc(c: ^Ctx, s: string, t: Text_Style, at: int) -> f32 {
	t := t
	f := c.fonts[t.font]
	if f == nil {
		return 0
	}
	digit := digit_advance(f)
	x: f32
	for i := 0; i < len(s) && i < at; {
		r, n := next_rune(s, i)
		x += advance_of(f, &t, r, digit)
		i += n
	}
	return x
}

index_at :: proc(c: ^Ctx, s: string, t: Text_Style, x: f32) -> int {
	t := t
	f := c.fonts[t.font]
	if f == nil {
		return 0
	}
	digit := digit_advance(f)
	pen: f32
	for i := 0; i < len(s); {
		j := i
		w: f32
		for {
			r, n := next_rune(s, j)
			w += advance_of(f, &t, r, digit)
			j += n
			if j >= len(s) {
				break
			}
			peek, _ := next_rune(s, j)
			if !is_joiner(peek) {
				break
			}
		}
		if x < pen + w * 0.5 {
			return i
		}
		pen += w
		i = j
	}
	return len(s)
}

wrap_lines :: proc(c: ^Ctx, s: string, t: Text_Style, width: f32, out: ^[dynamic]Line) -> int {
	t := t
	f := c.fonts[t.font]
	start := len(out)
	if f == nil {
		append(out, Line{0, i32(len(s)), i32(len(s)), 0})
		return 1
	}
	digit := digit_advance(f)
	limit := max(width, 1) + 0.01
	begin := 0
	x: f32
	break_at, break_next := -1, -1
	break_x: f32
	i := 0
	for i < len(s) {
		r, n := next_rune(s, i)
		if r == '\n' {
			append(out, Line{i32(begin), i32(i), i32(i + 1), max(0, x - t.tracking)})
			i += 1
			begin = i
			x = 0
			break_at = -1
			continue
		}
		w := advance_of(f, &t, r, digit)
		if r == ' ' || r == '\t' {
			break_at = i
			break_next = i + n
			break_x = x
			x += w
			i += n
			continue
		}
		if x + w - t.tracking > limit && i > begin {
			if break_at > begin {
				append(out, Line{i32(begin), i32(break_at), i32(break_next), max(0, break_x - t.tracking)})
				begin = break_next
				i = begin
			} else {
				append(out, Line{i32(begin), i32(i), i32(i), max(0, x - t.tracking)})
				begin = i
			}
			x = 0
			break_at = -1
			continue
		}
		x += w
		i += n
		if r == '-' || r == '/' || r == ',' || r >= 0x2E80 {
			break_at = i
			break_next = i
			break_x = x
		}
	}
	append(out, Line{i32(begin), i32(len(s)), i32(len(s)), max(0, x - t.tracking)})
	return len(out) - start
}

ellipsize :: proc(c: ^Ctx, s: string, t: Text_Style, width: f32) -> (cut: string, clipped: bool) {
	return ellipsize_to(c, s, t, width, measure(c, s, t))
}

@(private)
ellipsize_to :: proc(c: ^Ctx, s: string, style: Text_Style, width, full: f32) -> (cut: string, clipped: bool) {
	t := style
	if full <= width + 0.51 {
		return s, false
	}
	f := c.fonts[t.font]
	if f == nil {
		return s, false
	}
	room := width - measure(c, ellipsis_of(f), t)
	digit := digit_advance(f)
	x: f32
	i := 0
	for i < len(s) {
		r, n := next_rune(s, i)
		w := advance_of(f, &t, r, digit)
		if x + w > room {
			break
		}
		x += w
		i += n
	}
	for i > 0 && s[i - 1] == ' ' {
		i -= 1
	}
	return s[:i], true
}

keep_text :: proc(c: ^Ctx, s: string, upper := false) -> string {
	if !upper {
		return scratch_string(&c.scratch, s)
	}
	b := scratch_bytes(&c.scratch, len(s) * 3)
	n := 0
	for i := 0; i < len(s); {
		if s[i] < 0x80 {
			ch := s[i]
			b[n] = ch - 32 if ch >= 'a' && ch <= 'z' else ch
			n += 1
			i += 1
			continue
		}
		r, k := next_rune(s, i)
		enc, m := utf8.encode_rune(unicode.to_upper(r))
		copy(b[n:], enc[:m])
		n += m
		i += k
	}
	return string(b[:n])
}

decimals_for :: proc(step: f64) -> int {
	if step <= 0 {
		return 2
	}
	s := step
	for d in 0 ..< 6 {
		if abs(s - math.round(s)) < 1e-6 * max(1, abs(s)) {
			return d
		}
		s *= 10
	}
	return 6
}

format_number :: proc(c: ^Ctx, v: f64, decimals: int, unit := "") -> string {
	v := v
	if abs(v) < 0.5 * math.pow(10, -f64(decimals)) {
		v = 0
	}
	b := scratch_bytes(&c.scratch, 48 + len(unit))
	if math.is_nan(v) || math.is_inf(v) {
		return keep_text(c, "--")
	}
	if abs(v) >= 1e15 {
		return keep_text(c, strconv.write_float(b, v, 'e', 4, 64))
	}
	s := strconv.write_float(b[:40], v, 'f', decimals, 64)
	s = strings.trim_prefix(s, "+")
	if len(unit) == 0 {
		return s
	}
	out := scratch_bytes(&c.scratch, len(s) + 1 + len(unit))
	copy(out, s)
	out[len(s)] = ' '
	copy(out[len(s) + 1:], unit)
	return string(out)
}

parse_number :: proc(s: string) -> (v: f64, ok: bool) {
	t := strings.trim_space(s)
	if len(t) == 0 || len(t) > 60 {
		return 0, false
	}
	buf: [64]u8
	n := copy(buf[:], t)
	for &b in buf[:n] {
		if b == ',' {
			b = '.'
		}
	}
	used: int
	v, used, _ = strconv.parse_f64_prefix(string(buf[:n]))
	if used == 0 || math.is_nan(v) || math.is_inf(v) {
		return 0, false
	}
	rest := strings.trim_space(string(buf[used:n]))
	for r in rest {
		if (r >= '0' && r <= '9') || r == '.' || r == '+' || r == '-' || r == '*' {
			return 0, false
		}
	}
	return v, true
}
