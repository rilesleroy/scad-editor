package ecad

import "core:math"
import "core:strings"
import "z:core"

LIMIT :: f32(1e5)

finite :: proc "contextless" (v: f32) -> f32 {
	return v if v > -LIMIT && v < LIMIT else 0
}

is_finite :: proc "contextless" (v: core.Vec2) -> bool {
	return v.x > -LIMIT && v.x < LIMIT && v.y > -LIMIT && v.y < LIMIT
}

board_thickness :: proc(b: ^core.Board_Out) -> f32 {
	return clamp(b.thick, 0.05, 100) if b.thick > 0 else 1.6
}

board_layers :: proc(b: ^core.Board_Out) -> int {
	return clamp(b.layers, 1, 32) if b.layers > 0 else 2
}

board_clearance :: proc(b: ^core.Board_Out) -> f32 {
	return clamp(b.clearance, 0.001, 100) if b.clearance > 0 else 0.15
}

board_size :: proc(b: ^core.Board_Out) -> core.Vec2 {
	x := b.size.x if b.size.x > 0 && b.size.x < LIMIT else 1
	y := b.size.y if b.size.y > 0 && b.size.y < LIMIT else 1
	return {x, y}
}

@(private)
ascii_lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

@(private)
name_key :: proc(name: string) -> string {
	return strings.to_lower(name, context.temp_allocator)
}

is_ground_name :: proc(name: string) -> bool {
	for w in ([?]string{"0", "GND", "AGND", "DGND", "PGND", "VSS", "GROUND"}) {
		if strings.equal_fold(name, w) {
			return true
		}
	}
	return false
}

supply_from_name :: proc(name: string) -> (volts: f64, ok: bool) {
	s := name
	if len(s) > 0 && s[0] == '+' {
		s = s[1:]
	}
	if strings.equal_fold(s, "VBUS") || strings.equal_fold(s, "VUSB") {
		return 5, true
	}
	buf: [32]u8
	if len(s) == 0 || len(s) > len(buf) {
		return 0, false
	}
	for i in 0 ..< len(s) {
		buf[i] = ascii_lower(s[i])
	}
	t := string(buf[:len(s)])
	for prefix in ([?]string{"vcc_", "vdd_", "vcc", "vdd"}) {
		if strings.has_prefix(t, prefix) && len(t) > len(prefix) && is_digit(t[len(prefix)]) {
			t = t[len(prefix):]
			break
		}
	}
	lead := len(t) > 1 && t[0] == 'v' && is_digit(t[1])
	if lead {
		t = t[1:]
	}
	if len(t) == 0 || !is_digit(t[0]) {
		return 0, false
	}
	v, next := scan_number(t, 0)
	rest := t[next:]
	if lead && rest == "" {
		if next == 2 && v >= 10 && v != 12 && v != 15 && v != 24 && v != 48 && v != 36 {
			return f64(v) / 10, true
		}
		return f64(v), true
	}
	if len(rest) == 0 || rest[0] != 'v' {
		return 0, false
	}
	rest = rest[1:]
	if rest == "" {
		return f64(v), true
	}
	frac, end := scan_number(rest, 0)
	if end == 0 {
		return 0, false
	}
	if end < len(rest) && rest[end] != '_' {
		return 0, false
	}
	return f64(v) + f64(frac) * math.pow(0.1, f64(end)), true
}

is_supply_name :: proc(name: string) -> bool {
	if _, ok := supply_from_name(name); ok {
		return true
	}
	for w in ([?]string{"VCC", "VDD", "VIN", "VBAT", "VM", "VS", "VBUS", "VCCIO", "AVDD", "DVDD", "VDDA", "VMOT", "VOUT", "VSYS"}) {
		if strings.equal_fold(name, w) {
			return true
		}
	}
	return false
}

parse_value :: proc(text: string) -> (v: f64, ok: bool) {
	s := strings.trim_space(text)
	i := 0
	negative := false
	if i < len(s) && (s[i] == '-' || s[i] == '+') {
		negative = s[i] == '-'
		i += 1
	}
	begin := i
	for i < len(s) && is_digit(s[i]) {
		v = v * 10 + f64(s[i] - '0')
		i += 1
	}
	digits := i - begin
	if i < len(s) && s[i] == '.' {
		i += 1
		f := 0.1
		for i < len(s) && is_digit(s[i]) {
			v += f * f64(s[i] - '0')
			f *= 0.1
			digits += 1
			i += 1
		}
	}
	if digits == 0 {
		return 0, false
	}
	if i + 1 < len(s) && (s[i] == 'e' || s[i] == 'E') {
		j := i + 1
		sign := 1
		if s[j] == '-' || s[j] == '+' {
			sign = -1 if s[j] == '-' else 1
			j += 1
		}
		if j < len(s) && is_digit(s[j]) {
			e := 0
			for j < len(s) && is_digit(s[j]) {
				e = min(e * 10 + int(s[j] - '0'), 400)
				j += 1
			}
			v *= math.pow(10, f64(sign * e))
			i = j
		}
	}
	for i < len(s) && s[i] == ' ' {
		i += 1
	}
	rest := s[i:]
	scale := 1.0
	used := 0
	if len(rest) > 0 {
		used = 1
		switch rest[0] {
		case 'p':
			scale = 1e-12
		case 'n':
			scale = 1e-9
		case 'u':
			scale = 1e-6
		case 'm':
			scale = 1e-3
		case 'k', 'K':
			scale = 1e3
		case 'M':
			scale = 1e6
		case 'G':
			scale = 1e9
		case 'R', 'r':
			scale = 1
		case:
			used = 0
			if strings.has_prefix(rest, "µ") {
				scale = 1e-6
				used = len("µ")
			}
		}
	}
	rest = rest[used:]
	if used > 0 && len(rest) > 0 && is_digit(rest[0]) {
		f := 0.1
		k := 0
		for k < len(rest) && is_digit(rest[k]) {
			v += f * f64(rest[k] - '0')
			f *= 0.1
			k += 1
		}
	}
	v *= scale
	if negative {
		v = -v
	}
	return v, true
}

comp_value :: proc(c: ^core.Comp_Out) -> (f64, bool) {
	if c.value_num != 0 {
		return c.value_num, true
	}
	return parse_value(c.value)
}

comp_kind :: proc(c: ^core.Comp_Out) -> string {
	if c.type != "" {
		return c.type
	}
	parsed, ok := parse_name(c.footprint)
	if ok {
		#partial switch parsed.entry.family {
		case .Led_Chip, .Led_Round:
			return "led"
		case .Diode:
			return "d"
		case .Inductor:
			return "l"
		case .Electrolytic:
			return "c"
		case .Crystal:
			return "xtal"
		case .Switch:
			return "sw"
		case .Usbc, .Jst_Ph, .Jst_Sh, .Header, .Screw, .Barrel:
			return "conn"
		case .Qfn, .Lqfp, .Bga, .Dual, .Module:
			return "ic"
		}
		switch parsed.style {
		case 'r':
			return "r"
		case 'c':
			return "c"
		case 'l':
			return "l"
		}
	}
	n := 0
	for n < len(c.name) && is_letter(ascii_lower(c.name[n])) {
		n += 1
	}
	head := c.name[:n]
	for pair in ([?][2]string{{"LED", "led"}, {"SW", "sw"}, {"R", "r"}, {"C", "c"}, {"L", "l"}, {"D", "d"}, {"Q", "q"}, {"U", "ic"}, {"IC", "ic"}, {"J", "conn"}, {"P", "conn"}, {"Y", "xtal"}, {"X", "xtal"}}) {
		if strings.equal_fold(head, pair[0]) {
			return pair[1]
		}
	}
	return ""
}

@(private)
model_type :: proc(c: ^core.Comp_Out) -> string {
	return comp_kind(c)
}
