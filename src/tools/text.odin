package tools

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "z:core"

Json :: struct {
	b:     strings.Builder,
	comma: bool,
}

json_make :: proc() -> (j: Json) {
	j.b = strings.builder_make(context.temp_allocator)
	return
}

json_text :: proc(j: ^Json) -> string {
	return strings.to_string(j.b)
}

write_json_string :: proc(b: ^strings.Builder, s: string) {
	HEX := "0123456789abcdef"
	strings.write_byte(b, '"')
	i := 0
	for i < len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 || c == 0x7f {
				strings.write_string(b, "\\u00")
				strings.write_byte(b, HEX[c >> 4])
				strings.write_byte(b, HEX[c & 15])
			} else if c < 0x80 {
				strings.write_byte(b, c)
			} else {
				r, n := utf8.decode_rune_in_string(s[i:])
				if r == utf8.RUNE_ERROR && n <= 1 {
					strings.write_string(b, "\\ufffd")
					i += 1
					continue
				}
				strings.write_string(b, s[i:i + n])
				i += n
				continue
			}
		}
		i += 1
	}
	strings.write_byte(b, '"')
}

json_key :: proc(j: ^Json, key: string) {
	if j.comma {
		strings.write_byte(&j.b, ',')
	}
	if key != "" {
		write_json_string(&j.b, key)
		strings.write_byte(&j.b, ':')
	}
	j.comma = true
}

json_open :: proc(j: ^Json, bracket: u8, key := "") {
	json_key(j, key)
	strings.write_byte(&j.b, bracket)
	j.comma = false
}

json_close :: proc(j: ^Json, bracket: u8) {
	strings.write_byte(&j.b, bracket)
	j.comma = true
}

json_str :: proc(j: ^Json, key, value: string) {
	json_key(j, key)
	write_json_string(&j.b, value)
}

json_raw :: proc(j: ^Json, key, value: string) {
	json_key(j, key)
	strings.write_string(&j.b, value)
}

json_num :: proc(j: ^Json, key: string, value: f64) {
	json_key(j, key)
	strings.write_string(&j.b, number_text(value) if finite(value) else "null")
}

json_bool :: proc(j: ^Json, key: string, value: bool) {
	json_raw(j, key, "true" if value else "false")
}

json_vec :: proc(j: ^Json, key: string, values: ..f64) {
	json_open(j, '[', key)
	for v in values {
		json_num(j, "", v)
	}
	json_close(j, ']')
}

finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

number_text :: proc(v: f64) -> string {
	if !finite(v) {
		return "0"
	}
	m := abs(v)
	if m == 0 {
		return "0"
	}
	buf := make([]u8, 400, context.temp_allocator)
	digits := 4
	if m < 0.1 {
		digits = min(18, 5 + int(math.ceil(-math.log10(m))))
	}
	if m >= 1e15 {
		digits = 0
	}
	text := strconv.write_float(buf, v, 'f', digits, 64)
	text = strings.trim_prefix(text, "+")
	if strings.contains_rune(text, '.') {
		text = strings.trim_right(text, "0")
		text = strings.trim_right(text, ".")
	}
	if text == "-0" || text == "" {
		return "0"
	}
	return text
}

vector_text :: proc(v: []f64, sep := ", ") -> string {
	b := strings.builder_make(context.temp_allocator)
	for x, i in v {
		if i > 0 {
			strings.write_string(&b, sep)
		}
		strings.write_string(&b, number_text(x))
	}
	return strings.to_string(b)
}

neat :: proc(v: f64) -> f64 {
	r := math.round(v * 100) / 100
	return 0 if r == 0 else r
}

settled :: proc(v: f64) -> f64 {
	near := math.round(v * 10) / 10
	return neat(near) if abs(v - near) <= 0.02 else neat(v)
}

span_text :: proc(v: f64) -> string {
	return number_text(neat(v) if abs(v) >= 0.1 else v)
}

spans_text :: proc(v: []f64, sep := ", ") -> string {
	out := make([]string, len(v), context.temp_allocator)
	for x, i in v {
		out[i] = span_text(x)
	}
	return strings.join(out, sep, context.temp_allocator)
}

limit_text :: proc(v: f64) -> string {
	return number_text(math.floor(v * 100 + 0.01) / 100 if v >= 0.1 else v)
}

place_text :: proc(v: []f64) -> string {
	out := make([]f64, len(v), context.temp_allocator)
	for x, i in v {
		out[i] = neat(x)
	}
	return point_text(out)
}

point_text :: proc(v: []f64) -> string {
	return fmt.tprintf("[%s]", vector_text(v))
}

lower :: proc(s: string) -> string {
	return strings.to_lower(s, context.temp_allocator)
}

fold :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s {
		switch c {
		case ' ', '_', '-', '\t', '\'', '"', '`':
		case 'A' ..= 'Z':
			strings.write_rune(&b, c + 32)
		case:
			strings.write_rune(&b, c)
		}
	}
	return strings.to_string(b)
}

edit_distance :: proc(a, b: string) -> int {
	if len(a) > 64 || len(b) > 64 {
		return 64
	}
	row: [66]int
	for i in 0 ..= len(b) {
		row[i] = i
	}
	for i in 1 ..= len(a) {
		diagonal := row[0]
		row[0] = i
		for k in 1 ..= len(b) {
			above := row[k]
			cost := 0 if a[i - 1] == b[k - 1] else 1
			row[k] = min(above + 1, row[k - 1] + 1, diagonal + cost)
			diagonal = above
		}
	}
	return row[len(b)]
}

closest :: proc(word: string, options: []string) -> string {
	key := fold(word)
	best := ""
	best_score := max(int)
	for o in options {
		f := fold(o)
		score := edit_distance(key, f) * 2
		if len(key) >= 2 && len(f) >= 2 && (strings.contains(f, key) || strings.contains(key, f)) {
			score = min(score, 3)
		}
		if score < best_score {
			best = o
			best_score = score
		}
	}
	if best_score <= max(4, len(key)) {
		return best
	}
	return ""
}

list_text :: proc(items: []string, limit := 12, last := "and") -> string {
	b := strings.builder_make(context.temp_allocator)
	shown := min(len(items), limit)
	for i in 0 ..< shown {
		if i > 0 {
			if i == shown - 1 && shown == len(items) {
				fmt.sbprintf(&b, " %s ", last)
			} else {
				strings.write_string(&b, ", ")
			}
		}
		strings.write_string(&b, items[i])
	}
	if len(items) > shown {
		fmt.sbprintf(&b, " and %d more", len(items) - shown)
	}
	return strings.to_string(b)
}

plural :: proc(n: int, word: string) -> string {
	if n == 1 {
		return fmt.tprintf("1 %s", word)
	}
	if strings.has_suffix(word, "s") || strings.has_suffix(word, "x") || strings.has_suffix(word, "ch") {
		return fmt.tprintf("%d %ses", n, word)
	}
	return fmt.tprintf("%d %ss", n, word)
}

article :: proc(noun: string) -> string {
	if noun == "" {
		return noun
	}
	switch noun[0] {
	case 'a', 'e', 'i', 'o', 'A', 'E', 'I', 'O':
		return fmt.tprintf("an %s", noun)
	case '8':
		return fmt.tprintf("an %s", noun)
	}
	return fmt.tprintf("a %s", noun)
}

digit_name :: proc(s: string) -> bool {
	i := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i += 1
	}
	if i == 0 || i == len(s) {
		return false
	}
	if len(s) - i == 1 {
		return !strings.contains_rune("pnumkMGeE", rune(s[i]))
	}
	return s[i] != 'e' && s[i] != 'E'
}

is_identifier :: proc(s: string) -> bool {
	if s == "" || len(s) > 64 || s == "true" || s == "false" {
		return false
	}
	for c in s {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '_', '0' ..= '9':
		case:
			return false
		}
	}
	return s[0] < '0' || s[0] > '9' || digit_name(s)
}

RESERVED_WORDS := []string {
	"true", "false", "sin", "cos", "tan", "asin", "acos", "atan2", "sqrt", "abs", "min", "max", "floor", "ceil", "round", "clamp", "lerp", "len", "pi",
	"gap", "overlap", "volume", "mass", "size_x", "size_y", "size_z", "area", "drc_errors", "voltage", "it", "this", "that", "selected", "selection",
}

to_identifier :: proc(s: string) -> string {
	text := plain_name(s)
	if core.kind_from_word(text) != .None {
		return ""
	}
	for w in RESERVED_WORDS {
		if w == text {
			return ""
		}
	}
	return text
}

plain_name :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in strings.trim_space(s) {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '_', '0' ..= '9':
			strings.write_rune(&b, c)
		case '+':
			strings.write_string(&b, "P")
		case ' ', '-', '.', '/':
			strings.write_byte(&b, '_')
		}
	}
	text := strings.to_string(b)
	if text == "" {
		return ""
	}
	if text[0] >= '0' && text[0] <= '9' && !digit_name(text) {
		text = strings.concatenate({"_", text}, context.temp_allocator)
	}
	return text
}
