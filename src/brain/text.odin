package brain

import "core:strconv"
import "core:strings"

Unit :: enum u8 {
	None,
	Length,
	Mil,
	Degree,
	Percent,
	Ohm,
	Farad,
	Henry,
	Volt,
	Amp,
	Hertz,
	Second,
	Gram,
	Watt,
	Turn,
	Factor,
	Newton_Metre,
}

Token_Kind :: enum u8 {
	Word,
	Number,
	Punct,
}

Token :: struct {
	kind:   Token_Kind,
	unit:   Unit,
	si:     bool,
	spoken: bool,
	signed: bool,
	glued:  bool,
	raw:    string,
	low:    string,
	num:    f64,
	scale:  f64,
	begin:  int,
	end:    int,
}

Unit_Word :: struct {
	word:  string,
	unit:  Unit,
	scale: f64,
}

UNIT_WORDS := [?]Unit_Word {
	{"mm", .Length, 1},
	{"millimeter", .Length, 1},
	{"millimeters", .Length, 1},
	{"millimetre", .Length, 1},
	{"millimetres", .Length, 1},
	{"mills", .Length, 1},
	{"mill", .Length, 1},
	{"mil", .Mil, 1},
	{"mils", .Mil, 1},
	{"thou", .Mil, 0.0254},
	{"cm", .Length, 10},
	{"centimeter", .Length, 10},
	{"centimeters", .Length, 10},
	{"centimetre", .Length, 10},
	{"centimetres", .Length, 10},
	{"m", .Length, 1000},
	{"meter", .Length, 1000},
	{"meters", .Length, 1000},
	{"metre", .Length, 1000},
	{"metres", .Length, 1000},
	{"um", .Length, 0.001},
	{"micron", .Length, 0.001},
	{"microns", .Length, 0.001},
	{"in", .Length, 25.4},
	{"inch", .Length, 25.4},
	{"inches", .Length, 25.4},
	{"ft", .Length, 304.8},
	{"foot", .Length, 304.8},
	{"feet", .Length, 304.8},
	{"deg", .Degree, 1},
	{"degs", .Degree, 1},
	{"degree", .Degree, 1},
	{"degrees", .Degree, 1},
	{"rad", .Degree, 57.29577951308232},
	{"radians", .Degree, 57.29577951308232},
	{"percent", .Percent, 1},
	{"pct", .Percent, 1},
	{"ohm", .Ohm, 1},
	{"ohms", .Ohm, 1},
	{"r", .Ohm, 1},
	{"k", .Ohm, 1000},
	{"kohm", .Ohm, 1000},
	{"kohms", .Ohm, 1000},
	{"kilohm", .Ohm, 1000},
	{"kilohms", .Ohm, 1000},
	{"meg", .Ohm, 1e6},
	{"megohm", .Ohm, 1e6},
	{"f", .Farad, 1},
	{"uf", .Farad, 1e-6},
	{"nf", .Farad, 1e-9},
	{"pf", .Farad, 1e-12},
	{"u", .Farad, 1e-6},
	{"n", .Farad, 1e-9},
	{"p", .Farad, 1e-12},
	{"microfarad", .Farad, 1e-6},
	{"microfarads", .Farad, 1e-6},
	{"nanofarad", .Farad, 1e-9},
	{"nanofarads", .Farad, 1e-9},
	{"picofarad", .Farad, 1e-12},
	{"picofarads", .Farad, 1e-12},
	{"uh", .Henry, 1e-6},
	{"nh", .Henry, 1e-9},
	{"mh", .Henry, 1e-3},
	{"microhenry", .Henry, 1e-6},
	{"millihenry", .Henry, 1e-3},
	{"v", .Volt, 1},
	{"volt", .Volt, 1},
	{"volts", .Volt, 1},
	{"mv", .Volt, 1e-3},
	{"millivolts", .Volt, 1e-3},
	{"a", .Amp, 1},
	{"amp", .Amp, 1},
	{"amps", .Amp, 1},
	{"ma", .Amp, 1e-3},
	{"milliamp", .Amp, 1e-3},
	{"milliamps", .Amp, 1e-3},
	{"hz", .Hertz, 1},
	{"hertz", .Hertz, 1},
	{"khz", .Hertz, 1e3},
	{"kilohertz", .Hertz, 1e3},
	{"mhz", .Hertz, 1e6},
	{"megahertz", .Hertz, 1e6},
	{"s", .Second, 1},
	{"sec", .Second, 1},
	{"second", .Second, 1},
	{"seconds", .Second, 1},
	{"ms", .Second, 1e-3},
	{"millisecond", .Second, 1e-3},
	{"milliseconds", .Second, 1e-3},
	{"us", .Second, 1e-6},
	{"microsecond", .Second, 1e-6},
	{"microseconds", .Second, 1e-6},
	{"g", .Gram, 1},
	{"gram", .Gram, 1},
	{"grams", .Gram, 1},
	{"kg", .Gram, 1000},
	{"kilo", .Gram, 1000},
	{"kilos", .Gram, 1000},
	{"w", .Watt, 1},
	{"watt", .Watt, 1},
	{"watts", .Watt, 1},
	{"turn", .Turn, 360},
	{"turns", .Turn, 360},
	{"times", .Factor, 1},
	{"nm", .Newton_Metre, 1},
}

AMBIGUOUS_UNITS := [?]string{"in", "a", "r", "k", "m", "f", "u", "n", "p", "v", "s", "g", "w", "us", "um", "uh", "times", "turn", "turns", "second", "foot", "mil", "mill"}

unit_of :: proc(word: string, glued: bool) -> (Unit_Word, bool) {
	for u in UNIT_WORDS {
		if u.word != word {
			continue
		}
		if !glued {
			for x in AMBIGUOUS_UNITS {
				if x == word && word != "k" && word != "v" && word != "mil" && word != "mill" && word != "turn" && word != "turns" && word != "times" && word != "foot" {
					return {}, false
				}
			}
		}
		return u, true
	}
	return {}, false
}

is_digit :: proc(c: u8) -> bool {return c >= '0' && c <= '9'}
is_alpha :: proc(c: u8) -> bool {return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 128}

tokenize :: proc(text: string, allocator := context.temp_allocator) -> [dynamic]Token {
	out := make([dynamic]Token, 0, 48, allocator)
	i := 0
	for i < len(text) {
		c := text[i]
		glued := i > 0 && text[i - 1] != ' '
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			i += 1
		case strings.has_prefix(text[i:], "°"):
			attach_unit(&out, "deg", i, i + len("°"))
			i += len("°")
		case strings.has_prefix(text[i:], "Ω") || strings.has_prefix(text[i:], "Ω"):
			w := strings.has_prefix(text[i:], "Ω") ? len("Ω") : len("Ω")
			attach_unit(&out, "ohm", i, i + w)
			i += w
		case strings.has_prefix(text[i:], "×"):
			append(&out, Token{kind = .Word, raw = "x", low = "x", begin = i, end = i + len("×")})
			i += len("×")
		case strings.has_prefix(text[i:], "’"):
			i += len("’")
		case c == '%':
			attach_unit(&out, "percent", i, i + 1)
			i += 1
		case c == '"':
			if len(out) > 0 && out[len(out) - 1].kind == .Number && glued && out[len(out) - 1].unit == .None {
				attach_unit(&out, "inch", i, i + 1)
			}
			i += 1
		case number_starts(text, i, out[:]):
			i = read_number(&out, text, i)
		case is_alpha(c) || is_digit(c) || c == '_':
			i = read_word(&out, text, i)
		case:
			append(&out, Token{kind = .Punct, raw = text[i:i + 1], low = text[i:i + 1], begin = i, end = i + 1, glued = glued})
			i += 1
		}
	}
	return out
}

@(private)
number_starts :: proc(text: string, i: int, out: []Token) -> bool {
	c := text[i]
	if is_digit(c) {
		return true
	}
	next_digit := i + 1 < len(text) && is_digit(text[i + 1])
	if c == '.' && next_digit {
		return i == 0 || !is_alpha(text[i - 1])
	}
	if (c == '-' || c == '+') && (next_digit || (i + 2 < len(text) && text[i + 1] == '.' && is_digit(text[i + 2]))) {
		return i == 0 || text[i - 1] == ' ' || text[i - 1] == ',' || text[i - 1] == '(' || text[i - 1] == '['
	}
	return false
}

@(private)
attach_unit :: proc(out: ^[dynamic]Token, word: string, begin, end: int) {
	if len(out) == 0 {
		return
	}
	t := &out[len(out) - 1]
	if t.kind != .Number || t.unit != .None {
		return
	}
	u, ok := unit_of(word, true)
	if ok {
		t.unit = u.unit
		t.num *= u.scale
		t.scale = u.scale
		t.end = end
		t.si = true
	}
}

@(private)
read_word :: proc(out: ^[dynamic]Token, text: string, start: int) -> int {
	i := start
	for i < len(text) {
		c := text[i]
		if is_alpha(c) || is_digit(c) || c == '_' || (c == '/' && i + 1 < len(text) && is_alpha(text[i + 1]) && i > start && is_alpha(text[i - 1])) {
			i += 1
			continue
		}
		if c == '\'' {
			i += 1
			continue
		}
		if c == '.' && i > start && i + 1 < len(text) && (is_digit(text[i + 1]) || is_alpha(text[i + 1])) {
			i += 1
			continue
		}
		break
	}
	raw := text[start:i]
	low := strings.to_lower(raw, context.temp_allocator)
	if strings.contains_rune(low, '\'') {
		low, _ = strings.remove_all(low, "'", context.temp_allocator)
	}
	append(out, Token{kind = .Word, raw = raw, low = low, begin = start, end = i})
	return i
}

@(private)
read_number :: proc(out: ^[dynamic]Token, text: string, start: int) -> int {
	i := start
	negative := false
	signed := false
	if text[i] == '-' || text[i] == '+' {
		negative = text[i] == '-'
		signed = true
		i += 1
	}
	digits := i
	for i < len(text) && (is_digit(text[i]) || (text[i] == '.' && i + 1 < len(text) && is_digit(text[i + 1]))) {
		i += 1
	}
	body := text[digits:i]
	value, _ := strconv.parse_f64(body)
	if i + 1 < len(text) && text[i] == '/' && is_digit(text[i + 1]) {
		j := i + 1
		for j < len(text) && is_digit(text[j]) {
			j += 1
		}
		den, _ := strconv.parse_f64(text[i + 1:j])
		if den > 0 {
			value /= den
			i = j
		}
	}
	tok := Token{kind = .Number, begin = start, num = negative ? -value : value, signed = signed}
	letters := i
	for letters < len(text) && is_alpha(text[letters]) && text[letters] < 128 {
		letters += 1
	}
	if letters < len(text) && strings.has_prefix(text[letters:], "Ω") {
		letters = i
	}
	suffix := strings.to_lower(text[i:letters], context.temp_allocator)
	followed_by_digit := letters < len(text) && is_digit(text[letters])
	switch {
	case suffix == "":
	case suffix == "x" && (followed_by_digit || letters == len(text) || text[letters] == ' '):
		tok.end = i
		tok.raw = text[start:i]
		tok.low = tok.raw
		if !followed_by_digit && !next_is_number(text, letters) {
			tok.unit = .Factor
			append(out, tok)
			return letters
		}
		append(out, tok, Token{kind = .Word, raw = "x", low = "x", begin = i, end = i + 1})
		return i + 1
	case followed_by_digit:
		j := letters
		for j < len(text) && (is_digit(text[j]) || is_alpha(text[j])) {
			j += 1
		}
		if suffix == "k" || suffix == "r" {
			frac_end := letters
			for frac_end < len(text) && is_digit(text[frac_end]) {
				frac_end += 1
			}
			joined := strings.concatenate({body, ".", text[letters:frac_end]}, context.temp_allocator)
			v, _ := strconv.parse_f64(joined)
			tok.num = suffix == "k" ? v * 1000 : v
			tok.unit = .Ohm
			tok.si = true
			tok.end = frac_end
			tok.raw = text[start:frac_end]
			tok.low = strings.to_lower(tok.raw, context.temp_allocator)
			append(out, tok)
			return frac_end
		}
		if u, unit_ok := unit_of(suffix[:max(0, len(suffix) - 1)], true); unit_ok && suffix[len(suffix) - 1] == 'x' {
			tok.unit = u.unit
			tok.num *= u.scale
			tok.scale = u.scale
			tok.si = true
			tok.end = letters - 1
			tok.raw = text[start:letters - 1]
			tok.low = tok.raw
			append(out, tok, Token{kind = .Word, raw = "x", low = "x", begin = letters - 1, end = letters})
			return letters
		}
		raw := text[start:j]
		append(out, Token{kind = .Word, raw = raw, low = strings.to_lower(raw, context.temp_allocator), begin = start, end = j})
		return j
	case:
		if suffix == "th" || suffix == "st" || suffix == "nd" || suffix == "rd" {
			i = letters
		} else if u, ok := unit_of(suffix, true); ok {
			if text[i] == 'M' && suffix == "m" {
				tok.num *= 1e6
				tok.unit = .Ohm
			} else {
				tok.num *= u.scale
				tok.scale = u.scale
				tok.unit = u.unit
			}
			tok.si = true
			i = letters
		} else {
			raw := text[start:letters]
			append(out, Token{kind = .Word, raw = raw, low = strings.to_lower(raw, context.temp_allocator), begin = start, end = letters})
			return letters
		}
	}
	tok.end = i
	tok.raw = text[start:i]
	tok.low = strings.to_lower(tok.raw, context.temp_allocator)
	append(out, tok)
	return i
}

@(private)
next_is_number :: proc(text: string, at: int) -> bool {
	i := at
	for i < len(text) && text[i] == ' ' {
		i += 1
	}
	return i < len(text) && (is_digit(text[i]) || text[i] == '.')
}

Spoken :: struct {
	word:  string,
	value: f64,
	rank:  u8,
}

SPOKEN := [?]Spoken {
	{"zero", 0, 1},
	{"one", 1, 1},
	{"two", 2, 1},
	{"three", 3, 1},
	{"four", 4, 1},
	{"five", 5, 1},
	{"six", 6, 1},
	{"seven", 7, 1},
	{"eight", 8, 1},
	{"nine", 9, 1},
	{"ten", 10, 2},
	{"eleven", 11, 2},
	{"twelve", 12, 2},
	{"thirteen", 13, 2},
	{"fourteen", 14, 2},
	{"fifteen", 15, 2},
	{"sixteen", 16, 2},
	{"seventeen", 17, 2},
	{"eighteen", 18, 2},
	{"nineteen", 19, 2},
	{"twenty", 20, 3},
	{"thirty", 30, 3},
	{"forty", 40, 3},
	{"fourty", 40, 3},
	{"fifty", 50, 3},
	{"sixty", 60, 3},
	{"seventy", 70, 3},
	{"eighty", 80, 3},
	{"ninety", 90, 3},
	{"hundred", 100, 4},
	{"thousand", 1000, 5},
	{"half", 0.5, 6},
	{"quarter", 0.25, 6},
	{"dozen", 12, 7},
	{"couple", 2, 7},
	{"pair", 2, 7},
	{"single", 1, 7},
}

spoken_of :: proc(w: string) -> (Spoken, bool) {
	for s in SPOKEN {
		if s.word == w {
			return s, true
		}
	}
	return {}, false
}

normalize_numbers :: proc(in_tokens: []Token, allocator := context.temp_allocator) -> [dynamic]Token {
	merged := make([dynamic]Token, 0, len(in_tokens) + 4, allocator)
	i := 0
	for i < len(in_tokens) {
		t := in_tokens[i]
		if t.kind == .Word {
			if v, used, ok := read_spoken(in_tokens[i:]); ok {
				last := in_tokens[i + used - 1]
				append(&merged, Token{kind = .Number, spoken = true, num = v, raw = t.raw, low = t.low, begin = t.begin, end = last.end})
				i += used
				continue
			}
			if (t.low == "minus" || t.low == "negative") && i + 1 < len(in_tokens) {
				if v, used, ok := read_spoken(in_tokens[i + 1:]); ok {
					append(&merged, Token{kind = .Number, spoken = true, signed = true, num = -v, raw = t.raw, low = t.low, begin = t.begin, end = in_tokens[i + used].end})
					i += used + 1
					continue
				}
				if in_tokens[i + 1].kind == .Number {
					n := in_tokens[i + 1]
					n.num = -abs(n.num)
					n.signed = true
					n.begin = t.begin
					append(&merged, n)
					i += 2
					continue
				}
			}
			half := len(merged) > 0 && merged[len(merged) - 1].kind == .Number && merged[len(merged) - 1].spoken && merged[len(merged) - 1].num < 1
			if !half && (t.low == "a" || t.low == "an" || t.low == "one") && i + 1 < len(in_tokens) && in_tokens[i + 1].kind == .Word {
				next := in_tokens[i + 1]
				if u, ok := unit_of(next.low, false); ok && len(next.low) > 2 && next.low != "times" {
					append(&merged, Token{kind = .Number, spoken = true, si = true, unit = u.unit, num = u.scale, scale = u.scale, raw = next.raw, low = next.low, begin = t.begin, end = next.end})
					i += 2
					continue
				}
			}
		}
		append(&merged, t)
		i += 1
	}
	out := make([dynamic]Token, 0, len(merged), allocator)
	i = 0
	for i < len(merged) {
		t := merged[i]
		if t.kind == .Word && t.low == "point" && i > 0 && i + 1 < len(merged) && merged[i + 1].kind == .Number && merged[i + 1].num >= 1 && merged[i + 1].num < 100 && merged[i + 1].num == f64(int(merged[i + 1].num)) && one_of(merged[i - 1].low, []string{"to", "by", "at", "is", "=", "of"}) && (i + 2 >= len(merged) || merged[i + 2].kind == .Word) {
			frac := merged[i + 1]
			scale := 1.0
			for scale <= frac.num {
				scale *= 10
			}
			frac.num /= scale
			frac.begin = t.begin
			merged[i + 1] = frac
			i += 1
			continue
		}
		if t.kind == .Number && t.unit == .None {
			j := i + 1
			if j + 1 < len(merged) && merged[j].kind == .Word && (merged[j].low == "a" || merged[j].low == "an" || merged[j].low == "of") && t.num < 1 {
				j += 1
				if j + 1 < len(merged) && merged[j].kind == .Word && merged[j].low == "an" {
					j += 1
				}
			}
			if j < len(merged) && merged[j].kind == .Punct && merged[j].low == "-" && j + 1 < len(merged) {
				if _, ok := unit_of(merged[j + 1].low, false); ok {
					j += 1
				}
			}
			if j < len(merged) && merged[j].kind == .Word {
				if u, ok := unit_of(merged[j].low, false); ok {
					t.unit = u.unit
					t.num *= u.scale
					t.scale = u.scale
					t.si = true
					t.end = merged[j].end
					i = j
				} else if (merged[j].low == "in" || merged[j].low == "m") && t.num != 0 && in_is_inch(merged[:], j) {
					t.unit = .Length
					t.scale = merged[j].low == "in" ? 25.4 : 1000
					t.num *= t.scale
					t.si = true
					t.end = merged[j].end
					i = j
				} else if merged[j].low == "point" && j + 1 < len(merged) && merged[j + 1].kind == .Number {
					frac := merged[j + 1]
					scale := 1.0
					for scale <= abs(frac.num) {
						scale *= 10
					}
					t.num += frac.num / scale
					t.end = frac.end
					i = j + 1
				}
			}
		}
		append(&out, t)
		i += 1
	}
	return out
}

@(private)
in_is_inch :: proc(tokens: []Token, j: int) -> bool {
	if j + 1 >= len(tokens) {
		return true
	}
	n := tokens[j + 1]
	if n.kind == .Punct || n.kind == .Number {
		return true
	}
	switch n.low {
	case "x", "by", "wide", "tall", "long", "high", "deep", "thick", "diameter", "radius", "and", "box", "cube", "hole", "to":
		return true
	}
	return false
}

@(private)
read_spoken :: proc(t: []Token) -> (value: f64, used: int, ok: bool) {
	first := spoken_of(t[0].low) or_return
	if t[0].kind != .Word {
		return
	}
	if first.rank == 7 {
		if t[0].low == "pair" || t[0].low == "couple" || t[0].low == "single" {
			return first.value, len(t) > 1 && t[1].low == "of" ? 2 : 1, true
		}
		return first.value, 1, true
	}
	if first.rank == 6 {
		if t[0].low == "half" && len(t) > 1 && t[1].low == "dozen" {
			return 6, 2, true
		}
		return first.value, 1, true
	}
	total, group := 0.0, 0.0
	last_rank: u8 = 9
	i := 0
	loop: for i < len(t) {
		w := t[i]
		if w.kind == .Punct && w.low == "-" && i > 0 && i + 1 < len(t) {
			if _, is_num := spoken_of(t[i + 1].low); is_num {
				i += 1
				continue
			}
			break
		}
		if w.kind != .Word {
			break
		}
		if w.low == "and" && i > 0 && last_rank >= 4 && i + 1 < len(t) {
			s, is_num := spoken_of(t[i + 1].low)
			if is_num && s.rank <= 3 {
				i += 1
				continue
			}
			break
		}
		s, is_num := spoken_of(w.low)
		if !is_num {
			break
		}
		switch s.rank {
		case 1:
			if last_rank != 9 && last_rank != 3 && last_rank != 4 && last_rank != 5 {
				break loop
			}
			group += s.value
		case 2, 3:
			if last_rank != 9 && last_rank != 4 && last_rank != 5 {
				break loop
			}
			group += s.value
		case 4:
			if last_rank != 1 && last_rank != 9 {
				break loop
			}
			group = max(group, 1) * 100
		case 5:
			total += max(group, 1) * 1000
			group = 0
		case:
			break loop
		}
		last_rank = s.rank
		i += 1
	}
	value = total + group
	if i + 1 < len(t) && t[i].kind == .Word && t[i].low == "point" {
		scale := 0.1
		j := i + 1
		for j < len(t) && t[j].kind == .Word {
			s, is_num := spoken_of(t[j].low)
			if !is_num || s.rank > 3 {
				break
			}
			if s.value >= 10 {
				value += s.value * scale * 0.1
				scale *= 0.01
			} else {
				value += s.value * scale
				scale *= 0.1
			}
			j += 1
		}
		if j > i + 1 {
			i = j
		}
	} else if i + 2 < len(t) && t[i].low == "and" && (t[i + 1].low == "a" || t[i + 1].low == "one") {
		if t[i + 2].low == "half" {
			value += 0.5
			i += 3
		} else if t[i + 2].low == "quarter" {
			value += 0.25
			i += 3
		}
	}
	return value, i, i > 0
}

stem :: proc(w: string) -> string {
	s := w
	if len(s) > 4 && strings.has_suffix(s, "ies") {
		return s[:len(s) - 2]
	}
	if len(s) > 5 && strings.has_suffix(s, "ing") {
		s = s[:len(s) - 3]
		if len(s) > 3 && s[len(s) - 1] == s[len(s) - 2] && s[len(s) - 1] != 'l' && s[len(s) - 1] != 's' {
			s = s[:len(s) - 1]
		}
	} else if len(s) > 4 && strings.has_suffix(s, "ed") && !strings.has_suffix(s, "eed") {
		s = s[:len(s) - 2]
		if len(s) > 3 && s[len(s) - 1] == s[len(s) - 2] && s[len(s) - 1] != 'l' && s[len(s) - 1] != 's' {
			s = s[:len(s) - 1]
		}
	} else if len(s) > 3 && s[len(s) - 1] == 's' && s[len(s) - 2] != 's' && s[len(s) - 2] != 'u' && s[len(s) - 2] != 'i' {
		s = s[:len(s) - 1]
		if len(s) > 4 && (strings.has_suffix(s, "xe") || strings.has_suffix(s, "she") || strings.has_suffix(s, "che") || strings.has_suffix(s, "sse")) {
			s = s[:len(s) - 1]
		}
	}
	if len(s) > 3 && s[len(s) - 1] == 'e' {
		s = s[:len(s) - 1]
	}
	return s
}

edit_distance :: proc(a, b: string, limit: int) -> int {
	if abs(len(a) - len(b)) > limit || len(a) > 30 || len(b) > 30 {
		return limit + 1
	}
	prev2, prev, cur: [32]int
	for j in 0 ..= len(b) {
		prev[j] = j
	}
	for i in 1 ..= len(a) {
		cur[0] = i
		best := i
		for j in 1 ..= len(b) {
			cost := a[i - 1] == b[j - 1] ? 0 : 1
			v := min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
			if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
				v = min(v, prev2[j - 2] + 1)
			}
			cur[j] = v
			best = min(best, v)
		}
		if best > limit {
			return limit + 1
		}
		prev2 = prev
		prev = cur
	}
	return prev[len(b)]
}
