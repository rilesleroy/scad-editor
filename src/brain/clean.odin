package brain

import "core:strings"

@(private)
Clean_Word :: struct {
	raw:   string,
	low:   string,
	trail: string,
	drop:  bool,
}

FILLERS := [?]string{"um", "umm", "uh", "uhh", "uhm", "er", "erm", "hmm", "hm", "ah", "eh", "mm-hmm"}
OPENERS := [?]string{"okay", "ok", "so", "well", "alright", "right", "hey", "actually", "basically", "yeah", "yes", "now", "oh", "and", "then", "also", "please"}

UNIT_HINTS := [?]string {
	"mm", "mil", "mils", "mill", "mills", "millimeter", "millimeters", "millimetre", "millimetres", "cm", "centimeter", "centimeters", "centimetres",
	"inch", "inches", "degrees", "degree", "percent", "ohm", "ohms", "volts", "volt",
}

COUNTED_NOUNS := [?]string {
	"holes", "copies", "boxes", "cubes", "cylinders", "spheres", "wheels", "resistors", "capacitors", "leds", "vias", "legs", "pins", "parts", "pegs", "screws", "mounting", "corner", "times",
}

VERBS_BEFORE_FOUR := [?]string{"drill", "add", "make", "cut", "put", "punch", "bore", "create", "place", "with", "of", "want", "need", "poke"}
MOVE_VERBS := [?]string{"move", "slide", "shift", "nudge", "push", "bring", "shove", "it", "that", "this", "over", "to", "the", "moved"}

@(private)
one_of :: proc(w: string, list: []string) -> bool {
	for x in list {
		if x == w {
			return true
		}
	}
	return false
}

@(private)
is_numberish :: proc(w: string) -> bool {
	if len(w) == 0 {
		return false
	}
	if is_digit(w[0]) || (len(w) > 1 && (w[0] == '-' || w[0] == '.') && is_digit(w[1])) {
		return true
	}
	s, ok := spoken_of(w)
	return ok && s.rank != 7
}

clean_dictation :: proc(text: string, allocator := context.temp_allocator) -> string {
	words := make([dynamic]Clean_Word, 0, 48, context.temp_allocator)
	source, _ := strings.replace_all(text, "\n", " \n ", context.temp_allocator)
	i := 0
	for i < len(source) {
		if source[i] == ' ' || source[i] == '\t' || source[i] == '\r' {
			i += 1
			continue
		}
		j := i
		for j < len(source) && source[j] != ' ' && source[j] != '\t' && source[j] != '\r' {
			j += 1
		}
		raw := source[i:j]
		end := len(raw)
		for end > 1 && (raw[end - 1] == ',' || raw[end - 1] == '.' || raw[end - 1] == '!' || raw[end - 1] == '?' || raw[end - 1] == ';' || raw[end - 1] == ':') {
			end -= 1
		}
		append(&words, Clean_Word{raw = raw[:end], trail = raw[end:], low = strings.to_lower(raw[:end], context.temp_allocator)})
		i = j
	}

	for &w, k in words {
		if one_of(w.low, FILLERS[:]) {
			w.drop = true
			continue
		}
		next := k + 1 < len(words) ? words[k + 1].low : ""
		prev := previous_word(words[:], k)
		if w.low == "you" && !one_of(prev, []string{"do", "did", "if", "as", "that", "what", "which", "all", "everything", "would", "should"}) && (next == "know" && (k + 2 >= len(words) || (words[k + 2].low != "what" && words[k + 2].low != "how"))) {
			w.drop = true
			words[k + 1].drop = true
			continue
		}
		if w.low == "like" && filler_like(words[:], k, prev, next) {
			w.drop = true
			continue
		}
		if (w.low == "sort" || w.low == "kind") && next == "of" {
			w.drop = true
			words[k + 1].drop = true
		}
	}
	for &w in words {
		if w.drop {
			continue
		}
		if !one_of(w.low, OPENERS[:]) {
			break
		}
		w.drop = true
	}
	live := 0
	for w in words {
		if !w.drop {
			live += 1
		}
	}
	if live == 0 {
		for &w in words {
			w.drop = one_of(w.low, FILLERS[:])
		}
	}

	compact := make([dynamic]Clean_Word, 0, len(words), context.temp_allocator)
	for k := 0; k < len(words); k += 1 {
		w := words[k]
		if w.drop {
			if len(w.trail) > 0 && len(compact) > 0 && compact[len(compact) - 1].trail == "" {
				compact[len(compact) - 1].trail = w.trail
			}
			continue
		}
		next := k + 1 < len(words) ? words[k + 1].low : ""
		if len(compact) > 0 {
			last := &compact[len(compact) - 1]
			switch {
			case w.low == "comma":
				last.trail = ","
				continue
			case w.low == "semicolon":
				last.trail = ";"
				continue
			case w.low == "period" || (w.low == "full" && next == "stop"):
				last.trail = "."
				if w.low == "full" {
					k += 1
				}
				continue
			case w.low == "question" && next == "mark":
				last.trail = "?"
				k += 1
				continue
			case w.low == "exclamation" && (next == "point" || next == "mark"):
				last.trail = "!"
				k += 1
				continue
			case w.low == "new" && (next == "line" || next == "paragraph"):
				last.trail = "\n"
				k += 1
				continue
			case w.low == "newline":
				last.trail = "\n"
				continue
			}
		}
		append(&compact, w)
	}

	for &w, k in compact {
		prev := k > 0 ? compact[k - 1].low : ""
		next := k + 1 < len(compact) ? compact[k + 1].low : ""
		if k > 0 && compact[k - 1].trail != "" {
			prev = ""
		}
		if w.trail != "" {
			next = ""
		}
		fix_homophone(&w, prev, next, k)
	}

	b := strings.builder_make(0, len(text) + 8, allocator)
	for w, k in compact {
		if k > 0 && w.raw != "\n" {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, w.raw)
		strings.write_string(&b, w.trail)
	}
	return strings.to_string(b)
}

@(private)
previous_word :: proc(words: []Clean_Word, k: int) -> string {
	#reverse for w in words[:k] {
		if !w.drop {
			return w.low
		}
	}
	return ""
}

@(private)
filler_like :: proc(words: []Clean_Word, k: int, prev, next: string) -> bool {
	switch prev {
	case "look", "looks", "looking", "something", "just", "more", "shaped", "would", "id", "i'd", "feel", "feels", "made", "stuff", "does", "it", "is", "whats", "what's", "do", "you", "i", "we":
		return prev == "is" || prev == "it"
	}
	return next != "" && k > 0
}

@(private)
fix_homophone :: proc(w: ^Clean_Word, prev, next: string, k: int) {
	set :: proc(w: ^Clean_Word, s: string) {
		w.raw = s
		w.low = s
	}
	between_dims :: proc(prev, next: string) -> bool {
		by_prev := prev == "by" || prev == "buy" || prev == "x"
		by_next := next == "by" || next == "buy"
		return by_prev || by_next
	}
	unit_next := one_of(next, UNIT_HINTS[:])
	switch w.low {
	case "buy", "bye":
		if is_numberish(prev) || prev == "too" || prev == "to" || prev == "ate" || prev == "for" || prev == "mm" || prev == "millimeters" || is_numberish(next) {
			set(w, "by")
		}
	case "to", "too":
		if between_dims(prev, next) && (w.low == "too" || !is_numberish(next)) {
			set(w, "2")
		} else if unit_next || (w.low == "too" && one_of(next, COUNTED_NOUNS[:])) || prev == "point" || (next == "point" && (prev == "to" || prev == "too")) {
			set(w, "2")
		}
	case "for", "fore":
		if between_dims(prev, next) || unit_next || prev == "point" {
			set(w, "4")
		} else if one_of(next, COUNTED_NOUNS[:]) && one_of(prev, VERBS_BEFORE_FOUR[:]) {
			set(w, "4")
		}
	case "ate":
		if between_dims(prev, next) || unit_next || prev == "point" || prev == "to" || prev == "radius" || prev == "diameter" || prev == "height" || prev == "width" || prev == "length" || prev == "depth" || prev == "thickness" {
			set(w, "8")
		}
	case "won":
		if between_dims(prev, next) || unit_next || next == "point" {
			set(w, "1")
		}
	case "tree":
		if between_dims(prev, next) || unit_next {
			set(w, "3")
		}
	case "sex", "sicks":
		if between_dims(prev, next) || unit_next {
			set(w, "6")
		}
	case "write", "rite", "wright":
		if k > 0 && (one_of(prev, MOVE_VERBS[:]) || is_numberish(next)) {
			set(w, "right")
		}
	case "whole", "hoe":
		if k > 0 && (is_numberish(prev) || one_of(prev, UNIT_HINTS[:]) || ((prev == "a" || prev == "another" || prev == "mounting" || prev == "screw") && (next == "" || next == "in" || next == "through" || next == "at" || next == "on" || is_numberish(next)))) {
			set(w, "hole")
		}
	case "wholes":
		set(w, "holes")
	case "bored":
		if prev == "circuit" || prev == "the" || prev == "a" || prev == "pc" {
			set(w, "board")
		}
	case "ex", "acts":
		if prev == "in" || prev == "along" || prev == "around" || prev == "across" {
			set(w, "x")
		}
	case "why", "wye":
		if prev == "in" || prev == "along" || prev == "around" || prev == "across" {
			set(w, "y")
		}
	case "zee", "zed":
		set(w, "z")
	case "wait":
		if prev == "the" || prev == "total" || prev == "its" {
			set(w, "weight")
		}
	}
}
