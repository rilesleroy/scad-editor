package ecad

import "core:slice"
import "core:strings"
import "z:core"

@(private)
Bom_Row :: struct {
	names:     [dynamic]string,
	value:     string,
	footprint: string,
	kind:      string,
	key:       string,
}

natural_less :: proc(a, b: string) -> bool {
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		if is_digit(a[i]) && is_digit(b[j]) {
			for i < len(a) - 1 && a[i] == '0' && is_digit(a[i + 1]) {
				i += 1
			}
			for j < len(b) - 1 && b[j] == '0' && is_digit(b[j + 1]) {
				j += 1
			}
			si, sj := i, j
			for i < len(a) && is_digit(a[i]) {
				i += 1
			}
			for j < len(b) && is_digit(b[j]) {
				j += 1
			}
			if i - si != j - sj {
				return i - si < j - sj
			}
			if a[si:i] != b[sj:j] {
				return a[si:i] < b[sj:j]
			}
			continue
		}
		if a[i] != b[j] {
			return a[i] < b[j]
		}
		i += 1
		j += 1
	}
	return len(a) - i < len(b) - j
}

@(private)
csv_field :: proc(out: ^strings.Builder, text: string) {
	quote := false
	for i in 0 ..< len(text) {
		c := text[i]
		quote ||= c == ',' || c == '"' || c == '\n' || c == '\r' || (c == ' ' && (i == 0 || i == len(text) - 1))
	}
	if !quote {
		strings.write_string(out, text)
		return
	}
	strings.write_byte(out, '"')
	for i in 0 ..< len(text) {
		if text[i] == '"' {
			strings.write_byte(out, '"')
		}
		strings.write_byte(out, text[i])
	}
	strings.write_byte(out, '"')
}

bom_csv :: proc(s: ^core.Scene, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	context.allocator = context.temp_allocator
	rows := make([dynamic]Bom_Row, 0, 64)
	index := make(map[string]int, 64)
	put :: proc(rows: ^[dynamic]Bom_Row, index: ^map[string]int, name, value, footprint, kind: string) {
		key := strings.concatenate({kind, "\x1f", footprint, "\x1f", value})
		at, found := index[key]
		if !found {
			at = len(rows)
			index[key] = at
			append(rows, Bom_Row{value = value, footprint = footprint, kind = kind, key = key})
		}
		append(&rows[at].names, name)
	}
	for &b in s.boards {
		for &c in b.comps {
			value := c.value if c.value != "" else c.spice
			put(&rows, &index, c.name, value, c.footprint, comp_kind(&c))
		}
	}
	for p in s.parts {
		if p.bought != "" {
			put(&rows, &index, p.name, p.bought, "", "bought")
		}
	}
	for &r in rows {
		slice.sort_by(r.names[:], natural_less)
	}
	slice.sort_by(rows[:], proc(a, b: Bom_Row) -> bool {
		if (a.kind == "bought") != (b.kind == "bought") {
			return b.kind == "bought"
		}
		if a.names[0] != b.names[0] {
			return natural_less(a.names[0], b.names[0])
		}
		return a.key < b.key
	})
	strings.write_string(&out, "Qty,References,Value,Footprint,Type\n")
	for r in rows {
		strings.write_int(&out, len(r.names))
		strings.write_byte(&out, ',')
		csv_field(&out, strings.join(r.names[:], " "))
		strings.write_byte(&out, ',')
		csv_field(&out, r.value)
		strings.write_byte(&out, ',')
		csv_field(&out, r.footprint)
		strings.write_byte(&out, ',')
		csv_field(&out, r.kind)
		strings.write_byte(&out, '\n')
	}
	return strings.to_string(out)
}
