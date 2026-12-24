package brain

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

json_space :: proc(s: string, at: int) -> int {
	i := at
	for i < len(s) && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t') {
		i += 1
	}
	return i
}

json_string_end :: proc(s: string, at: int) -> (end: int, ok: bool) {
	if at >= len(s) || s[at] != '"' {
		return at, false
	}
	i := at + 1
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
		case '"':
			return i + 1, true
		case:
			i += 1
		}
	}
	return len(s), false
}

json_value_end :: proc(s: string, at: int) -> (end: int, ok: bool) {
	i := at
	if i >= len(s) {
		return i, false
	}
	if s[i] == '"' {
		return json_string_end(s, i)
	}
	if s[i] == '{' || s[i] == '[' {
		depth := 0
		for i < len(s) {
			switch s[i] {
			case '"':
				i = json_string_end(s, i) or_return
				continue
			case '{', '[':
				depth += 1
			case '}', ']':
				depth -= 1
				if depth == 0 {
					return i + 1, true
				}
			}
			i += 1
		}
		return i, false
	}
	for i < len(s) && s[i] != ',' && s[i] != '}' && s[i] != ']' && s[i] != ' ' && s[i] != '\n' && s[i] != '\r' && s[i] != '\t' {
		i += 1
	}
	return i, i > at
}

json_get :: proc(object: string, key: string) -> (raw: string, ok: bool) {
	i := json_space(object, 0)
	if i >= len(object) || object[i] != '{' {
		return
	}
	i = json_space(object, i + 1)
	for i < len(object) && object[i] == '"' {
		name_end := json_string_end(object, i) or_return
		name := object[i + 1:name_end - 1]
		i = json_space(object, name_end)
		if i >= len(object) || object[i] != ':' {
			return
		}
		i = json_space(object, i + 1)
		end := json_value_end(object, i) or_return
		if name == key {
			return object[i:end], true
		}
		i = json_space(object, end)
		if i >= len(object) || object[i] != ',' {
			return
		}
		i = json_space(object, i + 1)
	}
	return
}

json_path :: proc(object: string, keys: ..string) -> (raw: string, ok: bool) {
	raw = object
	for k in keys {
		raw = json_get(raw, k) or_return
	}
	return raw, true
}

Json_Items :: struct {
	text: string,
	at:   int,
}

json_items :: proc(array: string) -> Json_Items {
	i := json_space(array, 0)
	if i >= len(array) || array[i] != '[' {
		return {array, len(array)}
	}
	return {array, i + 1}
}

json_next :: proc(it: ^Json_Items) -> (raw: string, ok: bool) {
	i := json_space(it.text, it.at)
	if i < len(it.text) && it.text[i] == ',' {
		i = json_space(it.text, i + 1)
	}
	if i >= len(it.text) || it.text[i] == ']' {
		it.at = len(it.text)
		return
	}
	end, fine := json_value_end(it.text, i)
	if !fine {
		it.at = len(it.text)
		return
	}
	it.at = end
	return it.text[i:end], true
}

json_text :: proc(raw: string, allocator := context.temp_allocator) -> string {
	if len(raw) < 2 || raw[0] != '"' {
		return ""
	}
	body := raw[1:len(raw) - 1]
	if strings.index_byte(body, '\\') < 0 {
		return strings.clone(body, allocator)
	}
	b := strings.builder_make(0, len(body), allocator)
	i := 0
	for i < len(body) {
		c := body[i]
		if c != '\\' || i + 1 >= len(body) {
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		i += 2
		switch body[i - 1] {
		case 'n':
			strings.write_byte(&b, '\n')
		case 't':
			strings.write_byte(&b, '\t')
		case 'r':
			strings.write_byte(&b, '\r')
		case 'b':
			strings.write_byte(&b, 8)
		case 'f':
			strings.write_byte(&b, 12)
		case 'u':
			unit, fine := hex_unit(body, i)
			if !fine {
				strings.write_rune(&b, utf8.RUNE_ERROR)
				continue
			}
			i += 4
			r := rune(unit)
			if unit >= 0xd800 && unit < 0xdc00 && i + 1 < len(body) && body[i] == '\\' && body[i + 1] == 'u' {
				low, low_fine := hex_unit(body, i + 2)
				if low_fine && low >= 0xdc00 && low < 0xe000 {
					r = rune(0x10000 + (unit - 0xd800) << 10 + (low - 0xdc00))
					i += 6
				}
			}
			strings.write_rune(&b, r)
		case:
			strings.write_byte(&b, body[i - 1])
		}
	}
	return strings.to_string(b)
}

@(private)
hex_unit :: proc(s: string, at: int) -> (u32, bool) {
	if at + 4 > len(s) {
		return 0, false
	}
	v, ok := strconv.parse_u64_of_base(s[at:at + 4], 16)
	return u32(v), ok
}

json_string_at :: proc(object: string, keys: ..string) -> string {
	raw, ok := json_path(object, ..keys)
	return ok ? json_text(raw) : ""
}

json_number_at :: proc(object: string, keys: ..string) -> (f64, bool) {
	raw, ok := json_path(object, ..keys)
	if !ok {
		return 0, false
	}
	return strconv.parse_f64(raw)
}

json_true_at :: proc(object: string, keys: ..string) -> bool {
	raw, ok := json_path(object, ..keys)
	return ok && raw == "true"
}

write_json_text :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	start := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x20 && c != '"' && c != '\\' {
			continue
		}
		strings.write_string(b, s[start:i])
		start = i + 1
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\t':
			strings.write_string(b, `\t`)
		case '\r':
			strings.write_string(b, `\r`)
		case:
			digits := "0123456789abcdef"
			strings.write_string(b, `\u00`)
			strings.write_byte(b, digits[c >> 4])
			strings.write_byte(b, digits[c & 15])
		}
	}
	strings.write_string(b, s[start:])
	strings.write_byte(b, '"')
}

write_json_pair :: proc(b: ^strings.Builder, key, value: string, first := false) {
	if !first {
		strings.write_byte(b, ',')
	}
	write_json_text(b, key)
	strings.write_byte(b, ':')
	write_json_text(b, value)
}

number_text :: proc(v: f64, allocator := context.temp_allocator) -> string {
	buf := make([]u8, 40, allocator)
	s := strconv.write_float(buf, v, 'f', 6, 64)
	if strings.index_byte(s, '.') >= 0 {
		s = strings.trim_right(s, "0")
		s = strings.trim_right(s, ".")
	}
	s = strings.trim_prefix(s, "+")
	return s == "-0" ? "0" : s
}
