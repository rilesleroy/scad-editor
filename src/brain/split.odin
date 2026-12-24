package brain

import "core:strings"

ACTION_VERBS := [?]string {
	"add", "make", "create", "put", "place", "insert", "drop", "drill", "cut", "punch", "bore", "subtract", "merge", "fuse", "join", "union", "combine", "round", "fillet", "chamfer", "smooth",
	"hollow", "shell", "set", "change", "move", "shift", "slide", "nudge", "raise", "lower", "rotate", "turn", "spin", "tilt", "flip", "scale", "resize", "shrink", "enlarge", "paint", "color", "colour",
	"rename", "call", "name", "duplicate", "copy", "clone", "delete", "remove", "erase", "hide", "show", "select", "connect", "wire", "hook", "route", "simulate", "measure", "check", "run", "export", "save", "undo",
	"redo", "clear", "list", "give", "build", "design", "mirror", "repeat", "pattern", "array", "bend", "pose", "pour", "fill", "attach", "tell", "wrap", "stick", "bolt", "center", "centre", "print", "download", "extrude", "open", "close", "taper", "tie",
}

INHERIT_VERBS := [?]string{"add", "make", "create", "put", "place", "insert", "drop", "need", "want"}
NOUN_AFTER := [?]string{"hole", "holes", "corner", "corners", "edge", "edges", "bit", "board", "bracket", "mount", "wall", "walls", "point", "side", "sides"}
KEEP_WHOLE := [?]string{"between", "connect", "wire", "join", "merge", "fuse", "union", "combine", "require", "ensure", "warn", "sure", "distance", "gap"}

split_steps :: proc(text: string, allocator := context.temp_allocator) -> []string {
	raw := tokenize(text, context.temp_allocator)
	tokens := raw[:]
	out := make([dynamic]string, 0, 4, allocator)
	start := 0
	begin := 0
	inherited := ""
	verb := lead_verb(tokens[:])
	keep := false
	drilled := false
	shape_step := 0
	i := 0
	for i < len(tokens) {
		t := tokens[i]
		if t.kind == .Word && one_of(t.low, KEEP_WHOLE[:]) {
			keep = true
		}
		width := 0
		inherit := false
		if i > start {
			switch {
			case t.kind == .Punct && (t.low == ";" || t.low == "\n" || t.low == "?" || t.low == "!"):
				width = 1
			case t.kind == .Punct && t.low == ".":
				width = 1
			case t.low == "then":
				width = 1
			case drilled && (t.low == "called" || t.low == "named" || (t.low == "and" || t.low == "," || t.low == "with") && names_rounding(tokens, i + 1)):
				stop := i + 1
				for stop < len(tokens) && tokens[stop].kind != .Punct && tokens[stop].low != "and" && tokens[stop].low != "then" && tokens[stop].low != "with" {
					stop += 1
				}
				push_step(&out, text, tokens, start, i, begin, inherited, allocator)
				tail := text[t.low == "," || t.low == "and" ? tokens[i + 1].begin : t.begin:tokens[stop - 1].end]
				joiner := t.low == "," || t.low == "and" ? " with " : " "
				out[shape_step] = strings.concatenate({out[shape_step], joiner, tail}, allocator)
				i = stop
				for i < len(tokens) && (tokens[i].kind == .Punct || tokens[i].low == "then" || tokens[i].low == "and") {
					i += 1
				}
				start = i
				begin = i < len(tokens) ? tokens[i].begin : len(text)
				inherited = i < len(tokens) && !verb_at(tokens, i) ? "add" : ""
				continue
			case (t.low == "with" || t.low == "having") && adds_holes(tokens, start, i):
				width = 1
				inherit = true
			case t.low == "after" && i + 1 < len(tokens) && tokens[i + 1].low == "that":
				width = 2
			case t.low == "and" || t.low == "," || t.low == "also" || t.low == "plus" || t.low == "&":
				j := i
				for j < len(tokens) && (tokens[j].low == "and" || tokens[j].low == "," || tokens[j].low == "also" || tokens[j].low == "plus" || tokens[j].low == "then" || tokens[j].low == "please" || tokens[j].low == "&" || tokens[j].low == "now" || tokens[j].low == "finally") {
					j += 1
				}
				if j < len(tokens) {
					had_then := false
					for x in tokens[i:j] {
						had_then |= x.low == "then"
					}
					if had_then || verb_at(tokens, j) {
						width = j - i
					} else if !keep && (one_of(verb, INHERIT_VERBS[:]) || drilled) && starts_item(tokens, j) {
						width = j - i
						inherit = true
					}
				}
			}
		}
		if width == 0 {
			i += 1
			continue
		}
		push_step(&out, text, tokens, start, i, begin, inherited, allocator)
		i += width
		for i < len(tokens) && (tokens[i].kind == .Punct && tokens[i].low != "[" && tokens[i].low != "(" || tokens[i].low == "then" || tokens[i].low == "and") {
			i += 1
		}
		start = i
		begin = i < len(tokens) ? tokens[i].begin : len(text)
		inherited = ""
		if inherit {
			inherited = "add"
			if t.low == "with" || t.low == "having" {
				drilled = true
				shape_step = len(out) - 1
			}
		} else {
			verb = lead_verb(tokens[i:])
			keep = false
			drilled = false
		}
	}
	push_step(&out, text, tokens, start, len(tokens), begin, inherited, allocator)
	return out[:]
}

@(private)
push_step :: proc(out: ^[dynamic]string, text: string, tokens: []Token, start, stop, begin: int, inherited: string, allocator := context.temp_allocator) {
	if stop <= start {
		return
	}
	segment := strings.trim_space(text[begin:tokens[stop - 1].end])
	if segment == "" {
		return
	}
	if inherited != "" {
		segment = strings.concatenate({inherited, " ", segment}, allocator)
	}
	append(out, segment)
}

@(private)
lead_verb :: proc(tokens: []Token) -> string {
	for t, i in tokens {
		if i > 7 {
			break
		}
		if t.kind == .Word && (one_of(t.low, ACTION_VERBS[:]) || one_of(t.low, INHERIT_VERBS[:])) {
			return t.low
		}
	}
	return ""
}

@(private)
verb_at :: proc(tokens: []Token, j: int) -> bool {
	t := tokens[j]
	if t.kind != .Word || !one_of(t.low, ACTION_VERBS[:]) {
		return false
	}
	if j + 1 < len(tokens) {
		n := tokens[j + 1].low
		face := j + 2 < len(tokens) && n == "the" ? tokens[j + 2].low : n
		if t.low == "open" && one_of(face, []string{"top", "bottom", "front", "back", "left", "right", "face"}) {
			return false
		}
		if (t.low == "round" || t.low == "drill" || t.low == "cut" || t.low == "shell" || t.low == "mirror" || t.low == "check") && one_of(n, NOUN_AFTER[:]) && t.low != "cut" && t.low != "drill" {
			return false
		}
		if t.low == "color" || t.low == "name" || t.low == "wire" || t.low == "copy" || t.low == "lower" || t.low == "center" {
			return n != "," && n != "and"
		}
	}
	return true
}

@(private)
adds_holes :: proc(tokens: []Token, start, with: int) -> bool {
	shaped := false
	for i in start ..< with {
		t := tokens[i]
		if t.kind != .Word {
			continue
		}
		if one_of(t.low, []string{"hole", "holes", "the", "this", "that", "my", "it", "selected", "fill", "replace"}) {
			return false
		}
		if _, ok := shape_of(t.low); ok {
			shaped = true
		}
	}
	if !shaped {
		return false
	}
	for i in with + 1 ..< min(len(tokens), with + 8) {
		t := tokens[i]
		if t.low == "hole" || t.low == "holes" {
			return true
		}
		if t.low == "and" || t.low == "," || t.low == "with" || t.low == "no" || t.low == "without" || t.low == ";" || t.low == "." {
			return false
		}
	}
	return false
}

@(private)
names_rounding :: proc(tokens: []Token, j: int) -> bool {
	j := j
	if j < len(tokens) && tokens[j].kind == .Number {
		j += 1
	}
	return j + 1 < len(tokens) && (tokens[j].low == "rounded" || tokens[j].low == "round") && (tokens[j + 1].low == "corners" || tokens[j + 1].low == "edges")
}

@(private)
starts_item :: proc(tokens: []Token, j: int) -> bool {
	i := j
	determiner := false
	if tokens[i].low == "a" || tokens[i].low == "an" || tokens[i].low == "another" || tokens[i].low == "some" || tokens[i].kind == .Number {
		determiner = true
		i += 1
	}
	if spoken, ok := spoken_of(tokens[j].low); ok && spoken.rank <= 3 {
		determiner = true
	}
	if !determiner {
		return false
	}
	for k in i ..< min(len(tokens), i + 7) {
		t := tokens[k]
		if t.low == "and" || t.low == "," || t.low == "with" || t.low == "on" || t.low == "in" || t.low == "at" {
			break
		}
		if t.kind != .Word {
			continue
		}
		if _, ok := shape_of(t.low); ok {
			return true
		}
		if _, ok := component_of(t.low); ok {
			return true
		}
		if t.low == "hole" || t.low == "holes" || t.low == "via" || t.low == "pcb" || t.low == "board" || t.low == "hinge" || t.low == "joint" || t.low == "part" || t.low == "wheel" || t.low == "copy" {
			return true
		}
	}
	return false
}
