package lang

import "z:core"

FNV_SEED :: u64(0xcbf29ce484222325)
FNV_PRIME :: u64(0x100000001b3)

Fn :: enum u8 {
	None,
	Sin,
	Cos,
	Tan,
	Asin,
	Acos,
	Atan,
	Atan2,
	Sqrt,
	Abs,
	Min,
	Max,
	Floor,
	Ceil,
	Round,
	Clamp,
	Lerp,
	Len,
}

FN_WORDS := [Fn]string {
	.None = "",
	.Sin = "sin",
	.Cos = "cos",
	.Tan = "tan",
	.Asin = "asin",
	.Acos = "acos",
	.Atan = "atan",
	.Atan2 = "atan2",
	.Sqrt = "sqrt",
	.Abs = "abs",
	.Min = "min",
	.Max = "max",
	.Floor = "floor",
	.Ceil = "ceil",
	.Round = "round",
	.Clamp = "clamp",
	.Lerp = "lerp",
	.Len = "len",
}

QUERY_WORDS := [core.Query_Fn]string {
	.None = "",
	.Gap = "gap",
	.Overlap = "overlap",
	.Volume = "volume",
	.Mass = "mass",
	.Size_X = "size_x",
	.Size_Y = "size_y",
	.Size_Z = "size_z",
	.Area = "area",
	.Drc_Errors = "drc_errors",
	.Voltage = "voltage",
}

Word :: struct {
	hash:  u64,
	text:  string,
	kind:  core.Kind,
	key:   core.Key,
	fn:    Fn,
	query: core.Query_Fn,
}

WORD_SLOTS :: 1024
UNIVERSAL_SLOT :: 64

@(private)
words: [WORD_SLOTS]Word

@(private)
field_slots: [core.Kind][core.Key]i8

@(init, private)
build_words :: proc "contextless" () {
	for info, kind in core.KINDS {
		if info.word != "" {
			word_slot(info.word).kind = kind
		}
		slots := &field_slots[kind]
		for &s in slots {
			s = -1
		}
		for f, i in core.UNIVERSAL {
			slots[f.key] = i8(UNIVERSAL_SLOT + i)
		}
		for f, i in info.fields {
			slots[f.key] = i8(i)
		}
	}
	for text, key in core.KEY_WORDS {
		if text != "" {
			word_slot(text).key = key
		}
	}
	for text, fn in FN_WORDS {
		if text != "" {
			word_slot(text).fn = fn
		}
	}
	for text, query in QUERY_WORDS {
		if text != "" {
			word_slot(text).query = query
		}
	}
}

@(private)
word_slot :: proc "contextless" (text: string) -> ^Word {
	h := hash_text(text)
	i := h % WORD_SLOTS
	for words[i].text != "" && words[i].text != text {
		i = (i + 1) % WORD_SLOTS
	}
	words[i].hash = h
	words[i].text = text
	return &words[i]
}

@(private)
hash_text :: #force_inline proc "contextless" (text: string) -> u64 {
	h := FNV_SEED
	for i in 0 ..< len(text) {
		h = (h ~ u64(text[i])) * FNV_PRIME
	}
	return h
}

@(private)
word_find :: proc "contextless" (h: u64, text: string) -> Word {
	i := h % WORD_SLOTS
	for words[i].text != "" {
		if words[i].hash == h && words[i].text == text {
			return words[i]
		}
		i = (i + 1) % WORD_SLOTS
	}
	return {}
}

@(private)
field_ptr :: proc "contextless" (kind: core.Kind, key: core.Key) -> ^core.Field {
	i := field_slots[kind][key]
	if i < 0 {
		return nil
	}
	if i >= UNIVERSAL_SLOT {
		return &core.UNIVERSAL[i - UNIVERSAL_SLOT]
	}
	return &core.KINDS[kind].fields[i]
}

@(private)
CLASS_SPACE :: u8(1)
@(private)
CLASS_LETTER :: u8(2)
@(private)
CLASS_DIGIT :: u8(4)

@(private)
classes: [256]u8

@(init, private)
build_classes :: proc "contextless" () {
	for c in ([5]u8{' ', '\t', '\n', '\r', ';'}) {
		classes[c] = CLASS_SPACE
	}
	for c in 'a' ..= 'z' {
		classes[c] = CLASS_LETTER
		classes[c - 'a' + 'A'] = CLASS_LETTER
	}
	classes['_'] = CLASS_LETTER
	for c in '0' ..= '9' {
		classes[c] = CLASS_DIGIT
	}
}

@(private)
is_space :: #force_inline proc "contextless" (c: u8) -> bool {
	return classes[c] & CLASS_SPACE != 0
}

@(private)
is_word_start :: #force_inline proc "contextless" (c: u8) -> bool {
	return classes[c] & CLASS_LETTER != 0
}

@(private)
is_digit :: #force_inline proc "contextless" (c: u8) -> bool {
	return classes[c] & CLASS_DIGIT != 0
}

@(private)
is_word_char :: #force_inline proc "contextless" (c: u8) -> bool {
	return classes[c] & (CLASS_LETTER | CLASS_DIGIT) != 0
}

@(private)
is_bare_word :: proc "contextless" (s: string) -> bool {
	if len(s) == 0 || s == "true" || s == "false" {
		return false
	}
	for i in 0 ..< len(s) {
		if !is_word_char(s[i]) {
			return false
		}
	}
	if is_word_start(s[0]) {
		return true
	}
	_, _, end, kind := scan_number(s, 0)
	return kind == .Ident && end == len(s)
}

@(private)
is_bare_pin :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if !is_word_char(s[i]) {
			return false
		}
	}
	return len(s) > 0
}

@(private)
Closest :: struct {
	want: string,
	best: string,
	dist: int,
}

@(private)
closest_make :: proc(want: string) -> Closest {
	return {want = want, dist = 1 + len(want) / 3}
}

@(private)
closest_try :: proc(c: ^Closest, candidate: string) {
	if candidate == "" || c.want == "" || abs(len(candidate) - len(c.want)) >= c.dist + 1 {
		return
	}
	d := edit_distance(c.want, candidate)
	if d < c.dist || d == c.dist && c.best == "" {
		c.best = candidate
		c.dist = d
	}
}

@(private)
lower :: #force_inline proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

@(private)
edit_distance :: proc(a, b: string) -> int {
	MAX :: 40
	if len(a) > MAX || len(b) > MAX {
		return 1000
	}
	row: [MAX + 1]int
	for j in 0 ..= len(b) {
		row[j] = j
	}
	for i in 1 ..= len(a) {
		diagonal := row[0]
		row[0] = i
		for j in 1 ..= len(b) {
			above := row[j]
			cost := 0 if lower(a[i - 1]) == lower(b[j - 1]) else 1
			row[j] = min(min(above, row[j - 1]) + 1, diagonal + cost)
			diagonal = above
		}
	}
	return row[len(b)]
}

@(private)
has_word :: proc(list, word: string) -> bool {
	rest := list
	for len(rest) > 0 {
		n := 0
		for n < len(rest) && rest[n] != ' ' {
			n += 1
		}
		if rest[:n] == word {
			return true
		}
		rest = rest[min(n + 1, len(rest)):]
	}
	return false
}

@(private)
suggest_kind :: proc(word: string) -> string {
	for info in core.KINDS {
		if has_word(info.synonyms, word) {
			return info.word
		}
	}
	c := closest_make(word)
	for info in core.KINDS {
		if info.kind != .Root {
			closest_try(&c, info.word)
		}
	}
	return c.best
}
