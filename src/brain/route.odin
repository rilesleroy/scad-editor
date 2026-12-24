package brain

import "core:math"
import "core:slice"
import "core:strings"

MODEL_BYTES := #load("../../assets/brain.bin")
MODEL_MAGIC :: u32(0x3152425A)

Model :: struct {
	classes:     []string,
	words:       []string,
	scales:      []f32,
	weights:     []i8,
	buckets:     int,
	temperature: f32,
}

Feature :: struct {
	bucket: u32,
	weight: f32,
}

Score :: struct {
	class: int,
	prob:  f32,
}

Names :: struct {
	list: []string,
}

Read_Cursor :: struct {
	data: []u8,
	at:   int,
	bad:  bool,
}

read_u32 :: proc(c: ^Read_Cursor) -> u32 {
	if c.at + 4 > len(c.data) {
		c.bad = true
		return 0
	}
	d := c.data[c.at:]
	c.at += 4
	return u32(d[0]) | u32(d[1]) << 8 | u32(d[2]) << 16 | u32(d[3]) << 24
}

read_text :: proc(c: ^Read_Cursor) -> string {
	if c.at >= len(c.data) {
		c.bad = true
		return ""
	}
	n := int(c.data[c.at])
	c.at += 1
	if c.at + n > len(c.data) {
		c.bad = true
		return ""
	}
	s := string(c.data[c.at:c.at + n])
	c.at += n
	return s
}

model_read :: proc(m: ^Model, data: []u8, allocator := context.allocator) -> bool {
	c := Read_Cursor{data = data}
	if read_u32(&c) != MODEL_MAGIC {
		return false
	}
	class_count := int(read_u32(&c))
	word_count := int(read_u32(&c))
	buckets := int(read_u32(&c))
	temperature := transmute(f32)read_u32(&c)
	if c.bad || class_count > 512 || word_count > 65536 || buckets <= 0 || buckets > 1 << 20 {
		return false
	}
	classes := make([]string, class_count, allocator)
	for &x in classes {
		x = read_text(&c)
	}
	scales := make([]f32, class_count, allocator)
	for &x in scales {
		x = transmute(f32)read_u32(&c)
	}
	words := make([]string, word_count, allocator)
	for &x in words {
		x = read_text(&c)
	}
	n := class_count * buckets
	if c.bad || c.at + n > len(data) {
		delete(classes, allocator)
		delete(scales, allocator)
		delete(words, allocator)
		return false
	}
	m^ = Model{classes = classes, words = words, scales = scales, buckets = buckets, temperature = temperature, weights = slice.reinterpret([]i8, data[c.at:c.at + n])}
	return true
}

model_free :: proc(m: ^Model, allocator := context.allocator) {
	delete(m.classes, allocator)
	delete(m.words, allocator)
	delete(m.scales, allocator)
	m^ = {}
}

known_word :: proc(m: ^Model, w: string) -> bool {
	_, found := slice.binary_search(m.words, w)
	return found
}

@(private)
is_vocabulary :: proc(w: string) -> bool {
	if _, ok := shape_of(w); ok {
		return true
	}
	if _, ok := component_of(w); ok {
		return true
	}
	if _, ok := colour_of(w); ok || is_material_word(w) {
		return true
	}
	if _, ok := label_of(w); ok {
		return true
	}
	return one_of(w, COUNTED[:]) || one_of(w, PLURAL_NOUNS[:]) || one_of(w, MODIFIERS[:]) || one_of(w, GENERIC_NOUNS[:]) || one_of(w, MEASURE_WORDS[:])
}

correct_word :: proc(m: ^Model, w: string) -> string {
	if len(w) == 3 && !known_word(m, w) {
		for x in SHAPES {
			if len(x.word) == 3 && edit_distance(w, x.word, 1) <= 1 && w[0] == x.word[0] && (w[1] == x.word[2] && w[2] == x.word[1]) {
				return x.word
			}
		}
	}
	if len(w) < 4 || len(m.words) == 0 || known_word(m, w) || is_refdes(w) || strings.contains_rune(w, '.') || strings.contains_rune(w, '_') {
		return w
	}
	for c in w {
		if c >= '0' && c <= '9' {
			return w
		}
	}
	if known_word(m, stem(w)) || is_vocabulary(w) {
		return w
	}
	limit := len(w) >= 7 ? 2 : 1
	best := limit + 1
	found := w
	for x in m.words {
		if abs(len(x) - len(w)) > limit || len(x) < 4 {
			continue
		}
		d := edit_distance(w, x, min(limit, best))
		if d < best || (d == best && d <= limit && found[0] != w[0] && x[0] == w[0]) {
			best = d
			found = x
		}
	}
	return found
}

correct_tokens :: proc(m: ^Model, tokens: []Token, names: Names) {
	for &t, i in tokens {
		if t.kind != .Word {
			continue
		}
		if _, count := match_name(names, tokens, i); count > 0 {
			continue
		}
		fixed := correct_word(m, t.low)
		if fixed != t.low && i > 0 && tokens[i - 1].kind == .Word && names_follow(tokens[i - 1].low) {
			continue
		}
		t.low = fixed
	}
}

names_follow :: proc(w: string) -> bool {
	switch w {
	case "called", "named", "call", "name", "rename", "titled":
		return true
	}
	return false
}

match_name :: proc(names: Names, tokens: []Token, at: int) -> (index: int, count: int) {
	index = -1
	if tokens[at].kind != .Word {
		return
	}
	for name, k in names.list {
		rest := name
		n := 0
		for at + n < len(tokens) && rest != "" {
			w := tokens[at + n].low
			if tokens[at + n].kind == .Number && !tokens[at + n].si {
				w = tokens[at + n].raw
			}
			if n > 0 && len(rest) > 0 && (rest[0] == '_' || rest[0] == ' ' || rest[0] == '-') {
				rest = rest[1:]
			}
			if !strings.has_prefix(rest, w) {
				break
			}
			rest = rest[len(w):]
			n += 1
			if rest != "" && rest[0] != '_' && rest[0] != ' ' && rest[0] != '-' && !is_digit(rest[0]) {
				n = 0
				break
			}
		}
		if rest == "" && n > count {
			index = k
			count = n
		}
	}
	if index < 0 {
		w := tokens[at].low
		if len(w) > 3 && w[len(w) - 1] == 's' {
			for name, k in names.list {
				if name == w[:len(w) - 1] {
					return k, 1
				}
			}
		}
	}
	return
}

@(private)
Symbol :: struct {
	text:  string,
	extra: string,
	third: string,
}

@(private)
symbol_of :: proc(tokens: []Token, i: int, names: Names) -> (sym: Symbol, used: int) {
	t := tokens[i]
	used = 1
	if t.kind == .Punct {
		return {text = t.low == "?" ? "?" : ""}, 1
	}
	if t.kind == .Number {
		if one_of(t.raw, FOOTPRINTS[:]) {
			return {text = "<foot>"}, 1
		}
		if t.raw == "555" && t.unit == .None {
			return {text = "<chip>", extra = "<comp>"}, 1
		}
		n := 1
		j := i + 1
		length := t.unit == .Length || t.unit == .Mil
		for j + 1 < len(tokens) && (tokens[j].low == "x" || tokens[j].low == "by" || tokens[j].low == ",") && tokens[j + 1].kind == .Number {
			length |= tokens[j + 1].unit == .Length || tokens[j + 1].unit == .Mil
			n += 1
			j += 2
		}
		if n > 1 {
			return {text = n == 2 ? "<dim2>" : "<dim3>"}, j - i
		}
		switch t.unit {
		case .Length, .Mil:
			return {text = "<len>"}, 1
		case .Degree:
			return {text = "<deg>"}, 1
		case .Percent:
			return {text = "<pct>"}, 1
		case .Ohm:
			return {text = "<ohm>", extra = "<elec>"}, 1
		case .Farad:
			return {text = "<farad>", extra = "<elec>"}, 1
		case .Henry:
			return {text = "<henry>", extra = "<elec>"}, 1
		case .Volt, .Amp, .Watt:
			return {text = "<power>", extra = "<elec>"}, 1
		case .Hertz:
			return {text = "<hertz>", extra = "<elec>"}, 1
		case .Second:
			return {text = "<time>"}, 1
		case .Gram:
			return {text = "<gram>"}, 1
		case .Turn:
			return {text = "<turn>"}, 1
		case .Factor:
			return {text = "<factor>"}, 1
		case .Newton_Metre, .None:
		}
		return {text = "<n>"}, 1
	}
	if is_pin_ref(t.low) {
		return {text = "<pin>", extra = "<refdes>"}, 1
	}
	if is_refdes(t.low) {
		return {text = "<refdes>"}, 1
	}
	if _, ok := screw_of(t.low); ok {
		return {text = "<screw>"}, 1
	}
	if is_net_word(t.low) {
		return {text = stem(t.low), extra = "<net>"}, 1
	}
	if index, count := match_name(names, tokens, i); count > 0 {
		_ = index
		if count == 1 {
			return {text = stem(t.low), extra = "<ref>"}, 1
		}
		return {text = "<ref>"}, count
	}
	if one_of(t.low, FOOTPRINTS[:]) {
		return {text = "<foot>", extra = stem(t.low)}, 1
	}
	if s, ok := shape_of(t.low); ok {
		_ = s
		return {text = stem(t.low), extra = "<shape>"}, 1
	}
	if c, ok := component_of(t.low); ok {
		if c.type == "ic" {
			return {text = "<chip>", extra = "<comp>"}, 1
		}
		return {text = stem(t.low), extra = "<comp>"}, 1
	}
	if _, ok := colour_of(t.low); ok {
		return {text = "<colour>"}, 1
	}
	if is_material_word(t.low) {
		return {text = "<mat>", extra = stem(t.low)}, 1
	}
	return {text = stem(t.low)}, 1
}

@(private)
hash_part :: proc(h: u32, s: string) -> u32 {
	x := h
	for i in 0 ..< len(s) {
		x = (x ~ u32(s[i])) * 16777619
	}
	return (x ~ 0xff) * 16777619
}

@(private)
finish_hash :: proc(h: u32, buckets: int) -> u32 {
	x := h
	x ~= x >> 15
	x *= 0x2c1b3c6d
	x ~= x >> 12
	return x % u32(buckets)
}

features :: proc(m: ^Model, tokens: []Token, names: Names, buckets: int, allocator := context.temp_allocator) -> []Feature {
	out := make([dynamic]Feature, 0, 128, allocator)
	syms := make([dynamic]Symbol, 0, len(tokens), context.temp_allocator)
	for i := 0; i < len(tokens); {
		s, used := symbol_of(tokens, i, names)
		if s.text != "" {
			s.third = tokens[i].low
			append(&syms, s)
		}
		i += used
	}
	put :: proc(out: ^[dynamic]Feature, buckets: int, seed: u32, weight: f32, parts: ..string) {
		h := 2166136261 ~ seed
		for p in parts {
			h = hash_part(h, p)
		}
		append(out, Feature{finish_hash(h, buckets), weight})
	}
	put(&out, buckets, 1, 1, "bias")
	put(&out, buckets, 2, 1, len(syms) <= 2 ? "short" : len(syms) <= 6 ? "medium" : "long")
	lead := ""
	for s, i in syms {
		if lead == "" && i < 8 && one_of(s.third, ACTION_VERBS[:]) {
			lead = s.text
		}
	}
	for s, i in syms {
		put(&out, buckets, 3, 1, s.text)
		if s.extra != "" {
			put(&out, buckets, 3, 1, s.extra)
		}
		prev := i > 0 ? syms[i - 1] : Symbol{text = "<s>"}
		put(&out, buckets, 4, 0.8, prev.text, s.text)
		if s.extra != "" {
			put(&out, buckets, 4, 0.8, prev.text, s.extra)
		}
		if prev.extra != "" {
			put(&out, buckets, 4, 0.8, prev.extra, s.text)
		}
		if i > 1 {
			put(&out, buckets, 5, 0.5, syms[i - 2].text, s.extra != "" ? s.extra : s.text)
		}
		if lead != "" && s.text != lead {
			put(&out, buckets, 6, 0.8, lead, s.extra != "" ? s.extra : s.text)
		}
		if i == len(syms) - 1 {
			put(&out, buckets, 4, 0.8, s.text, "</s>")
		}
		w := s.third
		if s.text[0] != '<' && len(w) >= 4 && !known_word(m, w) && !known_word(m, stem(w)) {
			put(&out, buckets, 3, 1, "<unknown>")
			for k in 0 ..= len(w) - 3 {
				put(&out, buckets, 7, 0.25, w[k:k + 3])
			}
		}
	}
	total: f32
	for f in out {
		total += f.weight * f.weight
	}
	scale := 1 / math.sqrt(total)
	for &f in out {
		f.weight *= scale
	}
	return out[:]
}

classify :: proc(m: ^Model, tokens: []Token, names: Names, allocator := context.temp_allocator) -> []Score {
	n := len(m.classes)
	if n == 0 {
		return nil
	}
	logits := make([]f32, n, context.temp_allocator)
	for f in features(m, tokens, names, m.buckets) {
		row := m.weights[int(f.bucket) * n:][:n]
		for w, k in row {
			logits[k] += f32(w) * f.weight
		}
	}
	best := min(f32)
	for &x, k in logits {
		x *= m.scales[k] * m.temperature
		best = max(best, x)
	}
	total: f32
	for &x in logits {
		x = math.exp(x - best)
		total += x
	}
	out := make([]Score, n, allocator)
	for x, k in logits {
		out[k] = {k, x / total}
	}
	slice.sort_by(out, proc(a, b: Score) -> bool {return a.prob > b.prob})
	return out
}
