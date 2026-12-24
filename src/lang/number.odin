package lang

import "core:strconv"

@(private)
append_number :: proc(out: ^[dynamic]u8, value: f64, engineering := false) {
	v := value
	if v != v || v > 1e300 || v < -1e300 {
		append(out, '0')
		return
	}
	buf: [64]u8
	if v == 0 {
		append(out, "-0" if transmute(u64)v >> 63 != 0 else "0")
		return
	}
	size := abs(v)
	whole := size < 1e15 && f64(i64(v)) == v
	if whole && (!engineering || size < 1000) {
		append(out, strconv.write_int(buf[:], i64(v), 10))
		return
	}
	sci := strconv.write_float(buf[:], size, 'e', -1, 64, {})
	digits: [32]u8
	n := 0
	i := 0
	for i < len(sci) && sci[i] != 'e' {
		if sci[i] != '.' && n < len(digits) {
			digits[n] = sci[i]
			n += 1
		}
		i += 1
	}
	power, _ := strconv.parse_int(sci[min(i + 1, len(sci)):], 10)
	for n > 1 && digits[n - 1] == '0' {
		n -= 1
	}
	if v < 0 {
		append(out, '-')
	}
	mark := len(out)
	if size < 1e-3 || engineering && size >= 1000 {
		group := (power + 300) / 3 - 100
		suffix: u8
		switch group {
		case -4:
			suffix = 'p'
		case -3:
			suffix = 'n'
		case -2:
			suffix = 'u'
		case -1:
			suffix = 'm'
		case 1:
			suffix = 'k'
		case 2:
			suffix = 'M'
		case 3:
			suffix = 'G'
		}
		if suffix != 0 {
			append_digits(out, digits[:n], power - group * 3)
			append(out, suffix)
			if !whole {
				return
			}
			plain := strconv.write_int(buf[:], i64(size), 10)
			if len(out) - mark <= len(plain) {
				return
			}
			resize(out, mark)
			append(out, plain)
			return
		}
	}
	if power >= -5 && power < 21 {
		append_digits(out, digits[:n], power)
		return
	}
	append_digits(out, digits[:n], 0)
	append(out, 'e')
	append(out, strconv.write_int(buf[:], i64(power), 10))
}

@(private)
append_digits :: proc(out: ^[dynamic]u8, digits: []u8, power: int) {
	if power < 0 {
		append(out, "0.")
		for _ in 0 ..< -power - 1 {
			append(out, '0')
		}
		append(out, string(digits))
		return
	}
	for i in 0 ..= power {
		append(out, digits[i] if i < len(digits) else '0')
	}
	if len(digits) > power + 1 {
		append(out, '.')
		append(out, string(digits[power + 1:]))
	}
}
