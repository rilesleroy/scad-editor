package tools

import "core:fmt"
import "core:strconv"
import "core:strings"
import "z:core"

Kinds :: bit_set[core.Kind;u64]

PLACED :: Kinds{.Box, .Sphere, .Ellipsoid, .Cylinder, .Cone, .Capsule, .Torus, .Prism, .Wedge, .Plane, .Extrude, .Revolve, .Rect, .Circle, .Polygon, .Slot, .Star, .Union, .Subtract, .Intersect, .Shell, .Offset, .Mirror, .Grid, .Polar, .Group, .Use, .For, .If, .Children}
SKETCHES :: Kinds{.Rect, .Circle, .Polygon, .Slot, .Star}
OPERATORS :: Kinds{.Union, .Subtract, .Intersect}
CONTAINERS :: Kinds{.Root, .Part, .Group, .Union, .Subtract, .Intersect, .Shell, .Offset, .Mirror, .Grid, .Polar, .Extrude, .Revolve, .Def, .Use, .For, .If, .Board}
ELECTRONICS :: Kinds{.Comp, .Net, .Trace, .Via, .Zone, .Hole, .Source, .Probe}
BODIES :: PLACED + Kinds{.Part}
EVERYTHING :: ~Kinds{.None, .Root}

alive :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	return id != core.NONE_NODE && int(id) < len(d.nodes) && .Dead not_in d.nodes[id].flags && d.nodes[id].kind != .None && (id == core.ROOT || d.nodes[id].parent != core.NONE_NODE)
}

kind_of :: proc(d: ^core.Document, id: core.Node_Id) -> core.Kind {
	return d.nodes[id].kind
}

name_of :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	return core.str(d, d.nodes[id].name)
}

kind_noun :: proc(k: core.Kind) -> string {
	#partial switch k {
	case .Comp:
		return "component"
	case .Param:
		return "parameter"
	case .Subtract:
		return "cut"
	case .Root:
		return "model"
	case .Use:
		return "instance"
	}
	return core.KINDS[k].word
}

display_name :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	if id == core.ROOT {
		return "the model"
	}
	n := name_of(d, id)
	if n != "" {
		return n
	}
	holder := enclosing(d, d.nodes[id].parent, {.Part, .Board, .Def, .Group})
	if holder != core.NONE_NODE && name_of(d, holder) != "" {
		return fmt.tprintf("the %s in %s", kind_noun(kind_of(d, id)), name_of(d, holder))
	}
	return fmt.tprintf("the %s", kind_noun(kind_of(d, id)))
}

candidate_text :: proc(d: ^core.Document, id: core.Node_Id) -> string {
	n := name_of(d, id)
	holder := enclosing(d, d.nodes[id].parent, {.Part, .Board, .Def})
	place := ""
	if holder != core.NONE_NODE {
		place = fmt.tprintf(" in %s", name_of(d, holder))
	}
	if n != "" {
		return fmt.tprintf("%s %s%s (#%d)", kind_noun(kind_of(d, id)), n, place, u32(id))
	}
	return fmt.tprintf("%s%s (#%d)", kind_noun(kind_of(d, id)), place, u32(id))
}

enclosing :: proc(d: ^core.Document, id: core.Node_Id, kinds: Kinds) -> core.Node_Id {
	for n := id; n != core.NONE_NODE && n != core.ROOT; n = d.nodes[n].parent {
		if kind_of(d, n) in kinds {
			return n
		}
	}
	return core.NONE_NODE
}

is_inside :: proc(d: ^core.Document, id, ancestor: core.Node_Id) -> bool {
	for n := id; n != core.NONE_NODE; n = d.nodes[n].parent {
		if n == ancestor {
			return true
		}
	}
	return false
}

next_node :: proc(d: ^core.Document, id, top: core.Node_Id) -> core.Node_Id {
	if d.nodes[id].first_child != core.NONE_NODE {
		return d.nodes[id].first_child
	}
	for n := id; n != top && n != core.NONE_NODE; n = d.nodes[n].parent {
		if d.nodes[n].next != core.NONE_NODE {
			return d.nodes[n].next
		}
	}
	return core.NONE_NODE
}

child_count :: proc(d: ^core.Document, id: core.Node_Id) -> (n: int) {
	for c := d.nodes[id].first_child; c != core.NONE_NODE; c = d.nodes[c].next {
		n += 1
	}
	return
}

nodes_of :: proc(d: ^core.Document, top: core.Node_Id, kinds: Kinds) -> []core.Node_Id {
	out := make([dynamic]core.Node_Id, 0, 16, context.temp_allocator)
	for n := next_node(d, top, top); n != core.NONE_NODE; n = next_node(d, n, top) {
		if kind_of(d, n) in kinds {
			append(&out, n)
		}
	}
	return out[:]
}

ORDINALS := []struct {
	word:  string,
	index: int,
} {
	{"first", 1},
	{"1st", 1},
	{"second", 2},
	{"2nd", 2},
	{"third", 3},
	{"3rd", 3},
	{"fourth", 4},
	{"4th", 4},
	{"fifth", 5},
	{"5th", 5},
	{"last", -1},
	{"latest", -1},
	{"newest", -1},
}

KIND_NICKNAMES := []struct {
	word: string,
	kind: core.Kind,
} {
	{"component", .Comp},
	{"resistor", .Comp},
	{"capacitor", .Comp},
	{"parameter", .Param},
	{"cut", .Subtract},
	{"pocket", .Subtract},
	{"pcb", .Board},
	{"track", .Trace},
	{"pour", .Zone},
	{"instance", .Use},
	{"requirement", .Check},
	{"hinge", .Joint},
	{"mounting hole", .Hole},
	{"supply", .Source},
	{"pattern", .Grid},
	{"cube", .Box},
	{"block", .Box},
	{"plate", .Box},
	{"slab", .Box},
	{"ball", .Sphere},
	{"rod", .Cylinder},
	{"tube", .Cylinder},
	{"peg", .Cylinder},
	{"disc", .Cylinder},
	{"disk", .Cylinder},
	{"ring", .Torus},
	{"donut", .Torus},
	{"ramp", .Wedge},
	{"hexagon", .Prism},
	{"body", .Part},
	{"piece", .Part},
}

kind_named :: proc(word: string) -> (core.Kind, bool) {
	w := lower(strings.trim_space(word))
	forms := [2]string{w, strings.trim_suffix(w, "s")}
	for form in forms {
		if k := core.kind_from_word(form); k != .None {
			return k, true
		}
		for n in KIND_NICKNAMES {
			if n.word == form {
				return n.kind, true
			}
		}
	}
	return .None, false
}

strip_articles :: proc(text: string) -> string {
	s := strings.trim(strings.trim_space(text), "\"'`.")
	for {
		cut := false
		for w in ([]string{"the ", "a ", "an ", "my ", "our ", "that ", "this ", "part named ", "named ", "called "}) {
			if len(s) > len(w) && strings.equal_fold(s[:len(w)], w) {
				s = strings.trim_space(s[len(w):])
				cut = true
			}
		}
		if !cut {
			return s
		}
	}
}

is_pronoun :: proc(text: string) -> bool {
	switch lower(strings.trim(strings.trim_space(text), "\"'`.")) {
	case "it", "this", "that", "selected", "selection", "the selection", "current", "them", "these", "those", "this one", "that one", "this part", "that part", "the selected part", "selected part", "the selected", "here":
		return true
	}
	return false
}

adapt_to :: proc(d: ^core.Document, id: core.Node_Id, accept: Kinds) -> core.Node_Id {
	if !alive(d, id) {
		return core.NONE_NODE
	}
	if kind_of(d, id) in accept {
		return id
	}
	return enclosing(d, d.nodes[id].parent, accept)
}

current_nodes :: proc(s: ^core.Session, accept: Kinds) -> []core.Node_Id {
	out := make([dynamic]core.Node_Id, 0, 4, context.temp_allocator)
	for id in s.selection {
		n := adapt_to(&s.doc, id, accept)
		if n == core.NONE_NODE {
			continue
		}
		seen := false
		for o in out {
			seen |= o == n
		}
		if !seen {
			append(&out, n)
		}
	}
	if len(out) == 0 && len(s.selection) == 0 {
		if st := state_of(s); st != nil {
			n := adapt_to(&s.doc, st.last, accept)
			if n != core.NONE_NODE {
				append(&out, n)
			}
		}
	}
	return out[:]
}

ambiguous :: proc(d: ^core.Document, ref: string, matches: []core.Node_Id) -> string {
	names := make([]string, len(matches), context.temp_allocator)
	for m, i in matches {
		names[i] = candidate_text(d, m)
	}
	return fmt.tprintf("\"%s\" could be %s. Say which one, by name or by its # number.", ref, list_text(names, 8, "or"))
}

accept_noun :: proc(accept: Kinds) -> string {
	if .Param in accept && .Comp in accept {
		return "item"
	}
	if card(accept) == 1 {
		for k in accept {
			return kind_noun(k)
		}
	}
	if .Part in accept && .Box in accept {
		return "part or shape"
	}
	if .Box in accept {
		return "shape"
	}
	return "item"
}

resolve_ref :: proc(s: ^core.Session, ref: string, accept: Kinds, within := core.ROOT) -> (core.Node_Id, string) {
	d := &s.doc
	noun := accept_noun(accept)
	if is_pronoun(ref) {
		found := current_nodes(s, accept)
		if len(found) == 1 {
			return found[0], ""
		}
		if len(found) > 1 {
			return core.NONE_NODE, ambiguous(d, ref, found)
		}
		return core.NONE_NODE, fmt.tprintf("Nothing suitable is selected. Select %s or name it.", article(noun))
	}
	text := strip_articles(ref)
	if text == "" {
		return core.NONE_NODE, fmt.tprintf("Say which %s you mean.", noun)
	}
	if text[0] == '#' {
		v, ok := strconv.parse_u64_of_base(text[1:], 10)
		if ok && v > 1 && v < u64(len(d.nodes)) && alive(d, core.Node_Id(v)) {
			id := core.Node_Id(v)
			if kind_of(d, id) in accept {
				return id, ""
			}
			return core.NONE_NODE, fmt.tprintf("%s is %s, but this needs %s.", text, article(kind_noun(kind_of(d, id))), article(noun))
		}
		return core.NONE_NODE, fmt.tprintf("There is no item %s.", text)
	}
	if (strings.equal_fold(text, "model") || strings.equal_fold(text, "root") || strings.equal_fold(text, "scene")) && .Root in accept {
		return core.ROOT, ""
	}
	all := nodes_of(d, within, EVERYTHING)
	matches := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	wrong := core.NONE_NODE
	key := fold(text)
	for pass in 0 ..< 3 {
		for id in all {
			n := name_of(d, id)
			if n == "" {
				continue
			}
			hit: bool
			switch pass {
			case 0:
				hit = n == text
			case 1:
				hit = strings.equal_fold(n, text)
			case 2:
				hit = fold(n) == key
			}
			if !hit {
				continue
			}
			if kind_of(d, id) in accept {
				append(&matches, id)
			} else {
				wrong = id
			}
		}
		if len(matches) == 1 {
			return matches[0], ""
		}
		if len(matches) > 1 {
			for id in matches {
				for picked in s.selection {
					if picked == id {
						return id, ""
					}
				}
			}
			return core.NONE_NODE, ambiguous(d, ref, matches[:])
		}
	}
	if cut := strings.last_index_byte(text, '/'); cut > 0 && cut < len(text) - 1 {
		parent, err := resolve_ref(s, text[:cut], EVERYTHING, within)
		if err != "" {
			return core.NONE_NODE, err
		}
		return resolve_ref(s, text[cut + 1:], accept, parent)
	}
	for joiner in ([]string{" in ", " of ", " on ", " from "}) {
		if cut := strings.last_index(lower(text), joiner); cut > 0 {
			parent, err := resolve_ref(s, text[cut + len(joiner):], EVERYTHING, within)
			if err != "" {
				return core.NONE_NODE, err
			}
			return resolve_ref(s, text[:cut], accept, parent)
		}
	}
	if id, err, handled := resolve_kind(s, ref, text, all, accept); handled {
		return id, err
	}
	if wrong != core.NONE_NODE {
		return core.NONE_NODE, fmt.tprintf("%s is %s, but this needs %s.", name_of(d, wrong), article(kind_noun(kind_of(d, wrong))), article(noun))
	}
	names := make([dynamic]string, 0, 16, context.temp_allocator)
	for id in all {
		if n := name_of(d, id); n != "" && kind_of(d, id) in accept {
			append(&names, n)
		}
	}
	if len(names) == 0 {
		return core.NONE_NODE, fmt.tprintf("There is no %s called %s.", noun, text)
	}
	near := closest(text, names[:])
	if near != "" {
		return core.NONE_NODE, fmt.tprintf("There is no %s called %s. Did you mean %s?", noun, text, near)
	}
	return core.NONE_NODE, fmt.tprintf("There is no %s called %s. There is %s.", noun, text, list_text(names[:]))
}

resolve_kind :: proc(s: ^core.Session, ref, text: string, all: []core.Node_Id, accept: Kinds) -> (id: core.Node_Id, err: string, handled: bool) {
	d := &s.doc
	words := strings.fields(text, context.temp_allocator)
	index := 0
	if len(words) >= 2 {
		for o in ORDINALS {
			if strings.equal_fold(words[0], o.word) {
				index = o.index
				words = words[1:]
				break
			}
		}
		if index == 0 {
			tail := strings.trim_prefix(words[len(words) - 1], "#")
			if v, ok := strconv.parse_u64_of_base(tail, 10); ok && v > 0 && v < 100000 {
				index = int(v)
				words = words[:len(words) - 1]
			}
		}
	}
	word := strings.join(words, " ", context.temp_allocator)
	kind, ok := kind_named(word)
	holes := !ok && (fold(word) == "hole" || fold(word) == "holes")
	if kind == .Hole {
		boards := false
		for n in all {
			boards |= kind_of(d, n) == .Hole
		}
		holes = !boards
	}
	if !ok && !holes {
		if index != 0 || len(words) != 2 {
			return
		}
		kind, ok = kind_named(words[1])
		if ok {
			if named, e := resolve_ref(s, words[0], accept); e == "" && kind_of(d, named) == kind {
				return named, "", true
			}
		}
		if k, first := kind_named(words[0]); first {
			if named, e := resolve_ref(s, words[1], accept); e == "" && kind_of(d, named) == k {
				return named, "", true
			}
		}
		return
	}
	matches := make([dynamic]core.Node_Id, 0, 8, context.temp_allocator)
	for n in all {
		k := kind_of(d, n)
		if k not_in accept {
			continue
		}
		if holes {
			if k == .Cylinder && is_cutter(d, n) {
				append(&matches, n)
			}
		} else if k == kind {
			append(&matches, n)
		}
	}
	if len(matches) == 0 {
		if kind not_in accept && !holes {
			return core.NONE_NODE, fmt.tprintf("This needs %s, not %s.", article(accept_noun(accept)), article(kind_noun(kind))), true
		}
		return core.NONE_NODE, fmt.tprintf("There is no %s yet.", word), true
	}
	if index != 0 {
		i := len(matches) - 1 if index < 0 else index - 1
		if i >= len(matches) {
			return core.NONE_NODE, fmt.tprintf("There %s only %s.", "is" if len(matches) == 1 else "are", plural(len(matches), word)), true
		}
		return matches[i], "", true
	}
	if len(matches) == 1 {
		return matches[0], "", true
	}
	for m in matches {
		for picked in s.selection {
			if picked == m {
				return m, "", true
			}
		}
	}
	return core.NONE_NODE, ambiguous(d, ref, matches[:]), true
}

is_cutter :: proc(d: ^core.Document, id: core.Node_Id) -> bool {
	for n := id; n != core.ROOT && n != core.NONE_NODE; n = d.nodes[n].parent {
		p := d.nodes[n].parent
		if p != core.NONE_NODE && kind_of(d, p) == .Subtract && d.nodes[p].first_child != n {
			return true
		}
	}
	return false
}

unique_name :: proc(d: ^core.Document, base: string) -> string {
	if core.find_named(d, base) == core.NONE_NODE {
		return base
	}
	end := len(base)
	for end > 0 && base[end - 1] >= '0' && base[end - 1] <= '9' {
		end -= 1
	}
	stem := base[:end]
	start := 2
	if end < len(base) {
		if v, ok := strconv.parse_u64_of_base(base[end:], 10); ok && v < 1000000 {
			start = int(v) + 1
		}
	}
	for i in start ..< start + 100000 {
		name := fmt.tprintf("%s%d", stem, i)
		if core.find_named(d, name) == core.NONE_NODE {
			return name
		}
	}
	return base
}

fresh_name :: proc(d: ^core.Document, wanted, what: string) -> (name: string, err: string) {
	name = to_identifier(wanted)
	if name == "" {
		return "", fmt.tprintf("\"%s\" cannot be used as a name. Use letters, digits and underscores, and not a word of the language such as box or gap.", wanted)
	}
	if taken := core.find_named(d, name); taken != core.NONE_NODE {
		return "", fmt.tprintf("There is already %s called %s. Try %s for the %s.", article(kind_noun(kind_of(d, taken))), name_of(d, taken), unique_name(d, name), what)
	}
	return name, ""
}
