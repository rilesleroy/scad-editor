package lang

import "core:strconv"

Token_Kind :: enum u8 {
	Eof,
	Ident,
	Number,
	String,
	L_Paren,
	R_Paren,
	L_Brace,
	R_Brace,
	L_Bracket,
	R_Bracket,
	Comma,
	Assign,
	Plus,
	Minus,
	Star,
	Slash,
	Percent,
	Caret,
	Lt,
	Le,
	Gt,
	Ge,
	Eq,
	Ne,
	And,
	Or,
	Not,
	Question,
	Colon,
	Dot,
	Comment,
	Bad_String,
	Bad_Number,
	Bad,
}

Token :: struct {
	kind:    Token_Kind,
	escaped: bool,
	begin:   u32,
	end:     u32,
	hash:    u64,
	num:     f64,
}

@(private, rodata)
POW10 := [?]f64 {
	1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
	1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
}

@(private)
SPACE_MASK :: u64(1) << ' ' | u64(1) << '\t' | u64(1) << '\n' | u64(1) << '\r' | u64(1) << ';'

@(private)
is_space :: #force_inline proc "contextless" (c: u8) -> bool {
	return c < 64 && SPACE_MASK >> c & 1 != 0
}

@(private)
skip_space :: #force_inline proc "contextless" (src: string, at: int) -> int {
	i := at
	for i < len(src) && is_space(src[i]) {
		i += 1
	}
	return i
}

@(private)
suffix_power :: proc "contextless" (c: u8) -> int {
	switch c {
	case 'p':
		return -12
	case 'n':
		return -9
	case 'u':
		return -6
	case 'm':
		return -3
	case 'k':
		return 3
	case 'M':
		return 6
	case 'G':
		return 9
	}
	return 0
}

@(private)
scan_number :: proc "contextless" (src: string, at: int) -> (value: f64, hash: u64, end: int, kind: Token_Kind) {
	i := at
	mantissa: u64
	digits, exponent: int
	pointed := false
	for i < len(src) {
		c := src[i]
		if is_digit(c) {
			if digits < 19 {
				mantissa = mantissa * 10 + u64(c - '0')
				if mantissa != 0 {
					digits += 1
				}
				exponent -= 1 if pointed else 0
			} else {
				exponent += 0 if pointed else 1
			}
			i += 1
			continue
		}
		if c == '.' && !pointed && !(i + 1 < len(src) && is_word_start(src[i + 1])) {
			pointed = true
			i += 1
			continue
		}
		break
	}
	if i < len(src) && src[i] | 0x20 == 'e' {
		j := i + 1
		negative := false
		if j < len(src) && (src[j] == '+' || src[j] == '-') {
			negative = src[j] == '-'
			j += 1
		}
		if j < len(src) && is_digit(src[j]) {
			e := 0
			for j < len(src) && is_digit(src[j]) {
				e = min(e * 10 + int(src[j] - '0'), 100000)
				j += 1
			}
			exponent += -e if negative else e
			i = j
		}
	}
	if i < len(src) && is_word_char(src[i]) {
		power := suffix_power(src[i])
		if power != 0 && !(i + 1 < len(src) && is_word_char(src[i + 1])) {
			exponent += power
			i += 1
		} else {
			for i < len(src) && is_word_char(src[i]) {
				i += 1
			}
			if pointed {
				return 0, 0, i, .Bad_Number
			}
			h := FNV_SEED
			for k in at ..< i {
				if !is_word_char(src[k]) {
					return 0, 0, i, .Bad_Number
				}
				h = (h ~ u64(src[k])) * FNV_PRIME
			}
			return 0, h, i, .Ident
		}
	}
	if mantissa == 0 {
		return 0, 0, i, .Number
	}
	if mantissa <= 1 << 53 && exponent >= -22 && exponent <= 22 {
		v := f64(mantissa)
		return v * POW10[exponent] if exponent >= 0 else v / POW10[-exponent], 0, i, .Number
	}
	return 0, u64(i64(exponent)), i, .Bad
}

@(private)
slow_number :: proc(src: string, begin, end, exponent: int) -> (f64, bool) {
	mantissa: u64
	digits := 0
	for i in begin ..< end {
		c := src[i]
		if c == '.' {
			continue
		}
		if !is_digit(c) {
			break
		}
		if digits < 19 {
			mantissa = mantissa * 10 + u64(c - '0')
			if mantissa != 0 {
				digits += 1
			}
		}
	}
	buf: [64]u8
	head := strconv.write_uint(buf[:], mantissa, 10)
	n := len(head)
	buf[n] = 'e'
	tail := strconv.write_int(buf[n + 1:], i64(exponent), 10)
	v, ok := strconv.parse_f64(string(buf[:n + 1 + len(tail)]))
	return v, ok && v < 1e300 && v > -1e300
}

@(private)
scan :: proc(src: string, at: int) -> (t: Token, next: int) {
	i := skip_space(src, at)
	t.begin = u32(i)
	if i >= len(src) {
		t.end = u32(i)
		return t, i
	}
	c := src[i]
	if is_word_start(c) {
		h := (FNV_SEED ~ u64(c)) * FNV_PRIME
		i += 1
		for i < len(src) && is_word_char(src[i]) {
			h = (h ~ u64(src[i])) * FNV_PRIME
			i += 1
		}
		t.kind = .Ident
		t.hash = h
		t.end = u32(i)
		return t, i
	}
	if is_digit(c) || c == '.' && i + 1 < len(src) && is_digit(src[i + 1]) {
		begin := i
		t.num, t.hash, i, t.kind = scan_number(src, i)
		if t.kind == .Bad {
			ok: bool
			t.num, ok = slow_number(src, begin, i, int(i64(t.hash)))
			t.kind = .Number if ok else .Bad_Number
		}
		t.end = u32(i)
		return t, i
	}
	if c == '"' {
		i += 1
		for i < len(src) && src[i] != '"' && src[i] != '\n' {
			if src[i] == '\\' && i + 1 < len(src) && src[i + 1] != '\n' {
				t.escaped = true
				i += 1
			}
			i += 1
		}
		if i < len(src) && src[i] == '"' {
			t.kind = .String
			i += 1
		} else {
			t.kind = .Bad_String
		}
		t.end = u32(i)
		return t, i
	}
	follow := src[i + 1] if i + 1 < len(src) else 0
	i += 1
	switch c {
	case '(':
		t.kind = .L_Paren
	case ')':
		t.kind = .R_Paren
	case '{':
		t.kind = .L_Brace
	case '}':
		t.kind = .R_Brace
	case '[':
		t.kind = .L_Bracket
	case ']':
		t.kind = .R_Bracket
	case ',':
		t.kind = .Comma
	case '+':
		t.kind = .Plus
	case '-':
		t.kind = .Minus
	case '*':
		t.kind = .Star
	case '%':
		t.kind = .Percent
	case '^':
		t.kind = .Caret
	case '?':
		t.kind = .Question
	case ':':
		t.kind = .Colon
	case '.':
		t.kind = .Dot
	case '=':
		t.kind = .Assign
		if follow == '=' {
			t.kind = .Eq
			i += 1
		}
	case '<':
		t.kind = .Lt
		if follow == '=' {
			t.kind = .Le
			i += 1
		}
	case '>':
		t.kind = .Gt
		if follow == '=' {
			t.kind = .Ge
			i += 1
		}
	case '!':
		t.kind = .Not
		if follow == '=' {
			t.kind = .Ne
			i += 1
		}
	case '&':
		t.kind = .Bad
		if follow == '&' {
			t.kind = .And
			i += 1
		}
	case '|':
		t.kind = .Bad
		if follow == '|' {
			t.kind = .Or
			i += 1
		}
	case '/':
		t.kind = .Slash
		if follow == '/' || follow == '*' {
			t.kind = .Comment
		}
	case '#':
		t.kind = .Comment
	case:
		t.kind = .Bad
		for i < len(src) && src[i] >= 0x80 {
			i += 1
		}
	}
	if t.kind == .Comment {
		if c == '/' && follow == '*' {
			i += 1
			for i < len(src) && !(src[i] == '/' && src[i - 1] == '*') {
				i += 1
			}
			i = min(i + 1, len(src))
		} else {
			for i < len(src) && src[i] != '\n' {
				i += 1
			}
		}
	}
	t.end = u32(i)
	return t, i
}
