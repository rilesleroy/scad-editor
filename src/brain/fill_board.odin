package brain

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"
import "z:tools"

@(private)
Joint_Word :: struct {
	word: string,
	type: string,
	rank: int,
}

JOINT_WORDS := [?]Joint_Word {
	{"fixed", "fixed", 3},
	{"revolute", "revolute", 3},
	{"prismatic", "prismatic", 3},
	{"continuous", "continuous", 3},
	{"slider", "prismatic", 2},
	{"slide", "prismatic", 2},
	{"slides", "prismatic", 2},
	{"sliding", "prismatic", 2},
	{"linear", "prismatic", 2},
	{"rail", "prismatic", 1},
	{"hinge", "revolute", 2},
	{"hinged", "revolute", 2},
	{"pivot", "revolute", 2},
	{"pivots", "revolute", 2},
	{"swing", "revolute", 2},
	{"swings", "revolute", 2},
	{"servo", "revolute", 1},
	{"rotate", "revolute", 1},
	{"rotates", "revolute", 1},
	{"turn", "revolute", 1},
	{"spin", "continuous", 2},
	{"spins", "continuous", 2},
	{"freely", "continuous", 2},
	{"axle", "continuous", 1},
	{"wheel", "continuous", 1},
	{"rigid", "fixed", 2},
	{"rigidly", "fixed", 2},
	{"fix", "fixed", 2},
	{"weld", "fixed", 2},
	{"glue", "fixed", 2},
	{"bolt", "fixed", 2},
	{"screw", "fixed", 2},
	{"fasten", "fixed", 2},
	{"attach", "fixed", 1},
	{"mount", "fixed", 1},
}

fill_joint :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_joint")
	type, best := "revolute", 0
	for t, i in r.tokens {
		for j in JOINT_WORDS {
			if j.word != t.low || j.rank <= best {
				continue
			}
			named := false
			for ref in r.refs {
				named |= i >= ref.token && i < ref.token + ref.count
			}
			if named && j.rank < 2 && j.word != "wheel" {
				continue
			}
			type, best = j.type, j.rank
		}
	}
	if v, ok := extra_of(r.g, "type"); ok {
		if text, is_text := v.(string); is_text {
			type = text
		}
	}
	put_arg(c, type, "type")
	parts := make([dynamic]int, 0, 4, context.temp_allocator)
	for ref, i in r.refs {
		if ref.node != core.NONE_NODE && tools.adapt_to(r.d, ref.node, {.Part, .Board}) != core.NONE_NODE {
			append(&parts, i)
		}
	}
	a, b := "", ""
	if len(parts) >= 2 {
		first, second := parts[0], parts[1]
		b, a = part_ref(r, first), part_ref(r, second)
		if is_word(r, r.refs[first].token - 1, "from", "between", "joint") || is_word(r, r.refs[first].token - 1, "the") && is_word(r, r.refs[first].token - 2, "joint") || is_word(r, r.refs[first].token - 2, "from", "between") {
			a, b = b, a
		} else {
			for i in r.refs[first].token ..< r.refs[second].token {
				if is_word(r, i, "carries", "holds", "drives", "with", "and") && !says(r, "hinge", "between") {
					break
				}
			}
		}
	} else if len(parts) == 1 {
		b = part_ref(r, parts[0])
		current := tools.current_nodes(r.s, {.Part, .Board})
		if spot := pointing_word(r); spot >= 0 && len(current) == 1 && node_ref(r.d, current[0]) != b {
			a = node_ref(r.d, current[0])
			if spot < r.refs[parts[0]].token {
				a, b = b, a
			}
		}
	}
	put_arg(c, a, "a")
	put_arg(c, b, "b")
	missing := a == "" ? "a" : b == "" ? "b" : ""
	if missing == "b" {
		if len(parts) == 0 {
			missing = "a"
		}
	}
	for name in ([]string{"a", "b"}) {
		have := name == "a" ? a : b
		if _, given := extra_of(r.g, name); given || have != "" || f.ask != "" {
			continue
		}
		taken := ""
		if v, given := extra_of(r.g, name == "a" ? "b" : "a"); given {
			taken, _ = v.(string)
		} else {
			taken = name == "a" ? b : a
		}
		candidates := tools.nodes_of(r.d, core.ROOT, {.Part, .Board})
		if len(candidates) < 2 {
			f.ask = "A joint needs two parts. Add another part first."
			f.missing = name
			break
		}
		if len(candidates) == 2 && taken != "" {
			for id in candidates {
				if node_ref(r.d, id) != taken {
					put_arg(c, node_ref(r.d, id), name)
				}
			}
			continue
		}
		f.ask = name == "a" ? "Which part stays still?" : "Which part moves?"
		f.missing = name
		for id in candidates[:min(6, len(candidates))] {
			if node_ref(r.d, id) != taken {
				append(&f.options, Choice{kind = .Argument, label = tools.display_name(r.d, id), arg = {name, node_ref(r.d, id)}})
			}
		}
	}
	if axis, ok := axis_word(r); ok {
		put_arg(c, axis, "axis")
	}
	limited := type == "revolute" || type == "prismatic"
	if v, ok := take(r, .Low); ok && limited {
		put_arg(c, v, "min")
	}
	if v, ok := take(r, .High); ok && limited {
		put_arg(c, v, "max")
	}
	if limited {
		if v, ok := take(r, .Angle); ok && says(r, "range", "travel", "sweep", "limit", "limits") {
			put_arg(c, -v / 2, "min")
			put_arg(c, v / 2, "max")
		} else if v, ok = take_unit(r, {.Length}); ok && type == "prismatic" {
			put_arg(c, 0.0, "min")
			put_arg(c, v, "max")
		}
	}
	if r.at_count > 0 {
		put_arg(c, vector(r.at, r.at_count), "at")
	}
	put_arg(c, name_after(r, "called", "named", "call"), "name")
}

@(private)
part_ref :: proc(r: ^Reader, i: int) -> string {
	id := tools.adapt_to(r.d, r.refs[i].node, {.Part, .Board})
	return node_ref(r.d, id)
}

fill_pose :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "pose_joint")
	joints := tools.nodes_of(r.d, core.ROOT, {.Joint})
	target := core.NONE_NODE
	text := ""
	for ref, i in r.refs {
		if ref.node == core.NONE_NODE {
			continue
		}
		kind := r.d.nodes[ref.node].kind
		if kind == .Joint {
			target, text = ref.node, ref_text(r, i)
			break
		}
		if kind == .Part && text == "" {
			text = ref_text(r, i)
			for j in joints {
				if strings.equal_fold(tools.prop_word(r.d, j, .B), text) {
					target = j
				}
			}
		}
	}
	if text == "" {
		if v, given := extra_of(r.g, "joint"); given {
			text, _ = v.(string)
		} else if len(joints) == 1 {
			target = joints[0]
			text = node_ref(r.d, target)
		} else if len(joints) > 1 {
			current := tools.current_nodes(r.s, {.Joint})
			if len(current) == 1 {
				target = current[0]
				text = node_ref(r.d, target)
			} else {
				f.ask = "Which joint?"
				f.missing = "joint"
				for j in joints[:min(6, len(joints))] {
					append(&f.options, Choice{kind = .Argument, label = tools.display_name(r.d, j), arg = {"joint", node_ref(r.d, j)}})
				}
			}
		}
	}
	put_arg(c, text, "joint")
	now := 0.0
	low, high := -90.0, 90.0
	if target != core.NONE_NODE {
		now, _ = tools.prop_num(r.d, target, .Value)
		if v, ok := tools.prop_num(r.d, target, .Min); ok {
			low = v
		}
		if v, ok := tools.prop_num(r.d, target, .Max); ok {
			high = v
		}
	}
	for &q in r.quantities {
		if q.used {
			continue
		}
		q.used = true
		v := q.value
		if is_word(r, q.token - 1, "by") || is_word(r, q.token + 1, "more", "further") || is_word(r, q.token + 2, "more", "further") {
			v += now
			r.settled[q.token] = true
		}
		put_arg(c, round_value(v), "value")
		return
	}
	switch {
	case says(r, "straight", "home", "zero", "neutral", "reset", "center", "centre", "straighten"):
		put_arg(c, clamp(0, low, high), "value")
	case says(r, "open", "fully", "max", "maximum", "extend", "up"):
		put_arg(c, high, "value")
	case says(r, "close", "closed", "shut", "min", "minimum", "retract", "down"):
		put_arg(c, low, "value")
	case says(r, "bend", "bit", "little"):
		put_arg(c, clamp(now + 15, low, high), "value")
	case:
		if f.ask == "" {
			f.ask = "What angle?"
			f.missing = "value"
			for v in ([]f64{low, 0, high}) {
				append(&f.options, Choice{kind = .Argument, label = number_text(v), arg = {"value", v}})
			}
			if _, given := extra_of(r.g, "value"); given {
				f.ask = ""
				clear(&f.options)
			}
		}
	}
}

fill_board :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_board")
	size := [3]f64{50, 40, 0}
	if v, ok := take(r, .Layers); ok {
		put_arg(c, v, "layers")
	}
	if v, ok := take(r, .Corner, .Radius); ok {
		put_arg(c, v, "r")
	}
	if v, ok := take(r, .Thick); ok {
		put_arg(c, v, "thick")
	}
	if v, ok := take(r, .Clearance); ok {
		put_arg(c, v, "clearance")
	}
	if r.dim_count >= 2 {
		size = r.dims
		if r.dim_count == 3 && r.dims.z <= 10 {
			put_arg(c, r.dims.z, "thick")
		}
	} else {
		w, has_w := take(r, .Width)
		l, has_l := take(r, .Length)
		h, has_h := take(r, .Height, .Deep)
		if has_l {
			size.x = l
		}
		if has_w {
			if has_l {
				size.y = w
			} else {
				size.x = w
			}
		}
		if has_h {
			size.y = h
		}
		if !has_w && !has_l && !has_h {
			if v, ok := take_unit(r, {.Length}); ok {
				size.x, size.y = v, v
			} else if v, ok = take_plain(r); ok {
				size.x, size.y = v, v
			}
			if v, ok := take_plain(r); ok {
				size.y = v
			}
		}
	}
	put_arg(c, vector(size, 2), "size")
	put_arg(c, name_after(r, "called", "named", "call"), "name")
	for t in r.tokens {
		switch t.low {
		case "black", "green":
			put_arg(c, strings.concatenate({"mask_", t.low}, context.temp_allocator), "mask")
		}
	}
	if r.at_count > 0 {
		put_arg(c, vector(r.at, r.at_count), "at")
	}
}

@(private)
engineering :: proc(v: f64, unit: Unit) -> string {
	suffixes := [?]struct {
		scale: f64,
		text:  string,
	}{{1e6, "M"}, {1e3, "k"}, {1, ""}, {1e-3, "m"}, {1e-6, "u"}, {1e-9, "n"}, {1e-12, "p"}}
	if v == 0 {
		return "0"
	}
	for s in suffixes {
		if abs(v) >= s.scale * 0.9999999 {
			return strings.concatenate({number_text(round_value(v / s.scale)), s.text}, context.temp_allocator)
		}
	}
	return number_text(v)
}

value_text :: proc(r: ^Reader) -> string {
	for &q in r.quantities {
		if q.used {
			continue
		}
		#partial switch q.unit {
		case .Ohm, .Farad, .Henry, .Hertz:
			q.used = true
			return engineering(q.value, q.unit)
		}
	}
	for t in r.tokens {
		if c, ok := component_of(t.low); ok && c.type == "ic" && c.value != "" {
			return t.low == "regulator" || t.low == "ldo" || t.low == "imu" ? c.value : strings.to_upper(t.raw, context.temp_allocator)
		}
	}
	for &q in r.quantities {
		if !q.used && q.unit == .None && q.label == .None && !one_of(r.tokens[q.token].raw, FOOTPRINTS[:]) {
			q.used = true
			return engineering(q.value, q.unit)
		}
	}
	for t in r.tokens {
		if t.kind != .Word || len(t.low) < 4 || is_refdes(t.low) || is_pin_ref(t.low) || one_of(t.low, FOOTPRINTS[:]) {
			continue
		}
		letters, digits := 0, 0
		for ch in t.low {
			if ch >= '0' && ch <= '9' {
				digits += 1
			} else if ch >= 'a' && ch <= 'z' {
				letters += 1
			}
		}
		if digits >= 2 && letters >= 1 {
			return strings.to_upper(t.raw, context.temp_allocator)
		}
	}
	return ""
}

footprint_token :: proc(r: ^Reader) -> string {
	for t, i in r.tokens {
		if one_of(t.low, FOOTPRINTS[:]) || one_of(t.raw, FOOTPRINTS[:]) {
			if (t.low == "header" || t.low == "jst" || t.low == "usbc") {
				continue
			}
			claim(r, i, i + 1)
			for &q in r.quantities {
				if q.token == i {
					q.used = true
				}
			}
			return t.low
		}
	}
	return ""
}

fill_component :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_component")
	if len(tools.nodes_of(r.d, core.ROOT, {.Board})) == 0 {
		clear(&f.calls)
		b := add_call(f, "add_board")
		put_arg(b, vector({50, 40, 0}, 2), "size")
		c = add_call(f, "add_component")
	}
	footprint := footprint_token(r)
	w := Component_Word{}
	found := false
	for t, i in r.tokens {
		if is_word(r, i - 1, "near", "beside", "to") {
			continue
		}
		if x, ok := component_of(t.low); ok {
			if !found || (w.type == "conn" && x.kind != "header") || (x.type == "ic" && x.value != "" && w.value == "") {
				w, found = x, true
			}
		}
	}
	if !found {
		for q in r.quantities {
			#partial switch q.unit {
			case .Ohm:
				w, found = component_of("resistor")
			case .Farad:
				w, found = component_of("capacitor")
			case .Henry:
				w, found = component_of("inductor")
			case .Hertz:
				w, found = component_of("crystal")
			}
		}
	}
	if picked, given := extra_of(r.g, "component"); given {
		if text, is_text := picked.(string); is_text {
			w, found = component_of(text)
		}
	}
	pins, has_pins := take(r, .Pins)
	value := value_text(r)
	if !found && value == "" && footprint == "" {
		f.ask = "Which component?"
		f.missing = "component"
		for x in ([]string{"resistor", "capacitor", "led", "header", "usbc", "esp32"}) {
			append(&f.options, Choice{kind = .Argument, label = x, arg = {"component", x}})
		}
	}
	if !found {
		w = {"ic", "ic", "soic8", "", 0}
	}
	if footprint == "" {
		footprint = w.kind
	}
	put_arg(c, footprint, "footprint", "kind")
	put_arg(c, w.type, "type")
	if value == "" {
		value = w.value
	}
	put_arg(c, value, "value")
	if has_pins {
		put_arg(c, pins, "n")
	} else if w.pins > 0 && (footprint == "header" || footprint == "jst") {
		put_arg(c, f64(w.pins), "n")
	}
	if says(r, "bottom", "underside", "back") {
		put_arg(c, "bottom", "side")
	}
	if v, ok := take(r, .Angle); ok {
		put_arg(c, v, "rot")
	}
	for t in r.tokens {
		if t.kind == .Word && is_refdes(t.low) && !one_of(t.low, FOOTPRINTS[:]) {
			near := false
			for ref in r.refs {
				near |= strings.equal_fold(ref.text, t.low)
			}
			if core.find_named(r.d, t.raw) == core.NONE_NODE && !near {
				put_arg(c, strings.to_upper(t.raw, context.temp_allocator), "name")
			}
			break
		}
	}
	count := clamp(r.count, 1, 32)
	for k in 1 ..< count {
		more := add_call(f, "add_component")
		c = &f.calls[len(f.calls) - 1 - k]
		for a in c.args {
			if a.name != "name" {
				append(&more.args, a)
			}
		}
	}
	if r.at_count > 0 {
		for k in 0 ..< count {
			one := &f.calls[len(f.calls) - count + k]
			put_arg(one, vector({r.at.x + 4 * f64(k), r.at.y, 0}, 2), "at")
		}
	}
}

@(private)
pin_is_free :: proc(r: ^Reader, board: core.Node_Id, comp, pin: string, avoid: []string) -> bool {
	for x in avoid {
		if strings.equal_fold(x, strings.concatenate({comp, ".", pin}, context.temp_allocator)) {
			return false
		}
	}
	for n in tools.nodes_of(r.d, board, {.Net}) {
		if tools.net_has(r.d, n, comp, pin) {
			return false
		}
	}
	return true
}

@(private)
open_pin :: proc(r: ^Reader, comp: core.Node_Id, avoid: []string) -> string {
	board := tools.enclosing(r.d, comp, {.Board})
	b := tools.board_out(r.s, board)
	if b == nil {
		return "1"
	}
	name := tools.name_of(r.d, comp)
	names := tools.pin_names(b, name)
	if tools.prop_word(r.d, comp, .Type) == "led" || tools.prop_word(r.d, comp, .Type) == "d" {
		want := says(r, "gnd", "ground") ? "cathode" : "anode"
		pin := known_pin(r, comp, want)
		if pin != want && pin_is_free(r, board, name, pin, avoid) {
			return pin
		}
	}
	outer: for p in names {
		for x in avoid {
			if strings.equal_fold(x, strings.concatenate({name, ".", p}, context.temp_allocator)) {
				continue outer
			}
		}
		for n in tools.nodes_of(r.d, board, {.Net}) {
			if tools.net_has(r.d, n, name, p) {
				continue outer
			}
		}
		return p
	}
	return len(names) > 0 ? names[0] : "1"
}

PIN_WORDS := [?][3]string {
	{"anode", "A", "2"},
	{"positive", "A", "2"},
	{"a", "A", "2"},
	{"cathode", "K", "1"},
	{"negative", "K", "1"},
	{"k", "K", "1"},
	{"c", "K", "1"},
	{"gate", "G", ""},
	{"drain", "D", ""},
	{"source", "S", ""},
	{"base", "B", ""},
	{"collector", "C", ""},
	{"emitter", "E", ""},
}

@(private)
known_pin :: proc(r: ^Reader, node: core.Node_Id, pin: string) -> string {
	if node == core.NONE_NODE {
		return pin
	}
	names := tools.pin_names(tools.board_out(r.s, tools.enclosing(r.d, node, {.Board})), tools.name_of(r.d, node))
	for n in names {
		if strings.equal_fold(n, pin) {
			return n
		}
	}
	for w in PIN_WORDS {
		if !strings.equal_fold(pin, w[0]) {
			continue
		}
		for n in names {
			if strings.equal_fold(n, w[1]) || (len(names) == 2 && n == w[2]) {
				return n
			}
		}
	}
	return pin
}

read_pins :: proc(r: ^Reader) -> []string {
	out := make([dynamic]string, 0, 4, context.temp_allocator)
	for i := 0; i < len(r.tokens); i += 1 {
		t := r.tokens[i]
		if t.kind != .Word {
			continue
		}
		if is_pin_ref(t.low) {
			dot := strings.index_byte(t.raw, '.')
			owner := strings.to_upper(t.raw[:dot], context.temp_allocator)
			pin := known_pin(r, core.find_named(r.d, owner, .Comp), t.raw[dot + 1:])
			append(&out, strings.concatenate({owner, ".", pin}, context.temp_allocator))
			continue
		}
		comp := t.low
		if !is_refdes(comp) {
			meant := core.NONE_NODE
			for ref in r.refs {
				if ref.token == i && ref.node != core.NONE_NODE && r.d.nodes[ref.node].kind == .Comp {
					meant = ref.node
				}
			}
			if t.low == "it" && meant == core.NONE_NODE {
				current := tools.current_nodes(r.s, {.Comp})
				if len(current) == 1 {
					meant = current[0]
				}
			}
			if meant == core.NONE_NODE {
				continue
			}
			comp = tools.name_of(r.d, meant)
		}
		upper := strings.to_upper(comp, context.temp_allocator)
		k := i + 1
		for is_word(r, k, "s", "pin", "pad", "leg", "terminal") {
			k += 1
		}
		pin := ""
		if k < len(r.tokens) && k > i + 1 {
			x := r.tokens[k]
			if x.kind == .Number {
				pin = number_text(x.num)
			} else if x.kind == .Word && !one_of(x.low, []string{"to", "and", "with", "on"}) {
				pin = x.raw
			}
		} else if is_word(r, k, "anode", "cathode", "positive", "negative", "vbus", "gate", "drain", "source", "base", "collector", "emitter") {
			pin = r.tokens[k].low
		}
		if pin == "" && i >= 3 && (is_word(r, i - 1, "of", "on")) {
			x := r.tokens[i - 2]
			if is_word(r, i - 3, "pin", "pad", "leg") {
				pin = x.kind == .Number ? number_text(x.num) : x.raw
			}
		}
		node := core.find_named(r.d, comp, .Comp)
		if pin == "" {
			if node == core.NONE_NODE {
				pin = "1"
			} else {
				pin = open_pin(r, node, out[:])
			}
		} else {
			pin = known_pin(r, node, pin)
		}
		append(&out, strings.concatenate({upper, ".", pin}, context.temp_allocator))
	}
	return out[:]
}

net_word :: proc(r: ^Reader) -> string {
	for n in r.d.nodes {
		if n.kind != .Net || .Dead in n.flags {
			continue
		}
		name := core.str(r.d, n.name)
		if says(r, strings.to_lower(name, context.temp_allocator)) {
			return name
		}
	}
	for t, i in r.tokens {
		if is_net_word(t.low) {
			if t.low == "ground" {
				return "GND"
			}
			return strings.to_upper(t.raw, context.temp_allocator)
		}
		if t.kind == .Number && t.unit == .Volt && !is_word(r, i + 1, "supply", "battery", "source") {
			if t.num == 3.3 {
				return "V33"
			}
			return strings.concatenate({"V", number_text(t.num)}, context.temp_allocator)
		}
	}
	for t, i in r.tokens {
		if t.low == "net" {
			k := is_word(r, i + 1, "called", "named") ? i + 2 : i + 1
			if k < len(r.tokens) && r.tokens[k].kind == .Word && !one_of(r.tokens[k].low, NAME_ENDERS[:]) {
				return r.tokens[k].raw
			}
			if i > 0 && r.tokens[i - 1].kind == .Word && !is_word(r, i - 1, "the", "a", "new", "same", "this", "that") {
				return r.tokens[i - 1].raw
			}
		}
	}
	return ""
}

net_or_default :: proc(r: ^Reader, f: ^Fill) -> string {
	if w := net_word(r); w != "" {
		return w
	}
	if v, given := extra_of(r.g, "net"); given {
		text, _ := v.(string)
		return text
	}
	nets := tools.nodes_of(r.d, core.ROOT, {.Net})
	for n in nets {
		if strings.equal_fold(tools.name_of(r.d, n), "GND") {
			return tools.name_of(r.d, n)
		}
	}
	if len(nets) == 1 {
		return tools.name_of(r.d, nets[0])
	}
	if len(nets) > 1 {
		f.ask = "Which net?"
		f.missing = "net"
		for n in nets[:min(6, len(nets))] {
			name := tools.name_of(r.d, n)
			append(&f.options, Choice{kind = .Argument, label = name, arg = {"net", name}})
		}
		return ""
	}
	return "GND"
}

@(private)
via_spots :: proc(r: ^Reader, count: int) -> [][3]f64 {
	out := make([dynamic][3]f64, 0, count, context.temp_allocator)
	boards := tools.nodes_of(r.d, core.ROOT, {.Board})
	if len(boards) == 0 {
		append(&out, [3]f64{})
		return out[:]
	}
	b := tools.board_out(r.s, boards[0])
	if b == nil {
		append(&out, [3]f64{})
		return out[:]
	}
	for len(out) < count {
		best, best_score := [3]f64{}, max(f64)
		reach := [2]int{int(b.size.x / 2 - 1), int(b.size.y / 2 - 1)}
		for y in -reach.y ..= reach.y {
			search: for x in -reach.x ..= reach.x {
				p := [2]f64{f64(x), f64(y)}
				score := p.x * p.x + p.y * p.y
				if score >= best_score {
					continue
				}
				for c in b.comps {
					if p.x > f64(c.court[0].x) - 0.8 && p.x < f64(c.court[1].x) + 0.8 && p.y > f64(c.court[0].y) - 0.8 && p.y < f64(c.court[1].y) + 0.8 {
						continue search
					}
				}
				for h in b.holes {
					if math.hypot(p.x - f64(h.at.x), p.y - f64(h.at.y)) < f64(h.d) / 2 + 1 {
						continue search
					}
				}
				for v in b.vias {
					if math.hypot(p.x - f64(v.at.x), p.y - f64(v.at.y)) < 1.5 {
						continue search
					}
				}
				for v in out {
					if math.hypot(p.x - v.x, p.y - v.y) < 1.5 {
						continue search
					}
				}
				for t in b.traces {
					for i in 1 ..< len(t.path) {
						if segment_distance(p, t.path[i - 1], t.path[i]) < f64(t.width) / 2 + 0.7 {
							continue search
						}
					}
				}
				best, best_score = {p.x, p.y, 0}, score
			}
		}
		if best_score == max(f64) {
			return nil
		}
		append(&out, best)
	}
	return out[:]
}

@(private)
segment_distance :: proc(p: [2]f64, from, to: core.Vec2) -> f64 {
	a, b := [2]f64{f64(from.x), f64(from.y)}, [2]f64{f64(to.x), f64(to.y)}
	d := b - a
	size := d.x * d.x + d.y * d.y
	t := size > 0 ? clamp(((p.x - a.x) * d.x + (p.y - a.y) * d.y) / size, 0, 1) : 0
	q := a + d * t
	return math.hypot(p.x - q.x, p.y - q.y)
}

@(private)
width_of :: proc(r: ^Reader) -> (f64, bool) {
	for &q in r.quantities {
		if q.used || !is_length(q.unit) || (q.unit == .None && q.label != .Width && q.label != .Thick) {
			continue
		}
		q.used = true
		if q.unit == .Mil && q.value > 2 {
			r.settled[q.token] = true
			return round_value(q.value * 0.0254), true
		}
		return q.value, true
	}
	return 0, false
}

fill_connect :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "connect_pins")
	pins := read_pins(r)
	net := net_word(r)
	if plural, wanted := plural_words(r); plural && len(pins) == 0 {
		group := group_nodes(r, {.Comp})
		if len(group) >= 2 && (wanted == 0 || wanted == len(group)) && (len(group) == 2 || net != "") {
			joined := make([dynamic]string, 0, len(group), context.temp_allocator)
			for id in group {
				append(&joined, strings.concatenate({tools.name_of(r.d, id), ".", open_pin(r, id, joined[:])}, context.temp_allocator))
			}
			pins = joined[:]
		} else if len(group) > 2 {
			f.ask = "Those parts can be connected in more than one way. Say which pins, such as R1 pin 2 to D1 pin 1."
			f.missing = "pins"
			return
		}
	}
	if len(pins) == 0 {
		f.ask = "Which pins? Say something like U1 pin 3 to R1 pin 1."
		f.missing = "pins"
		return
	}
	if len(pins) == 1 && net == "" {
		f.ask = fmt.tprintf("What should %s connect to?", pins[0])
		f.missing = "net"
		for n in tools.nodes_of(r.d, core.ROOT, {.Net}) {
			if len(f.options) < 6 {
				name := tools.name_of(r.d, n)
				append(&f.options, Choice{kind = .Argument, label = name, arg = {"net", name}})
			}
		}
		if _, given := extra_of(r.g, "net"); given {
			f.ask = ""
			clear(&f.options)
		}
	}
	put_arg(c, pins, "pins")
	put_arg(c, net, "net")
	if w, ok := width_of(r); ok {
		put_arg(c, w, "w")
	}
}

fill_trace :: proc(f: ^Fill, r: ^Reader) {
	pins := read_pins(r)
	net := net_word(r)
	if net == "" && len(pins) > 0 {
		dot := strings.last_index_byte(pins[0], '.')
		for n in tools.nodes_of(r.d, core.ROOT, {.Net}) {
			if tools.net_has(r.d, n, pins[0][:dot], pins[0][dot + 1:]) {
				net = tools.name_of(r.d, n)
			}
		}
		if net == "" && len(pins) > 1 {
			net = tools.unique_name(r.d, "N1")
			j := add_call(f, "connect_pins")
			put_arg(j, pins, "pins")
			put_arg(j, net, "net")
		}
	}
	c := add_call(f, "route_trace")
	put_arg(c, net, "net")
	if w, ok := width_of(r); ok {
		put_arg(c, w, "w")
	}
}

fill_supply :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_supply")
	volts, has_volts := take_unit(r, {.Volt})
	amps, has_amps := take_unit(r, {.Amp})
	if has_volts || !has_amps {
		put_arg(c, has_volts ? volts : 5.0, "volts")
	} else {
		put_arg(c, amps, "amps")
	}
	if v, ok := take_unit(r, {.Hertz}); ok {
		put_arg(c, v, "freq")
	}
	if v, ok := take_unit(r, {.Percent}); ok {
		put_arg(c, v / 100, "duty")
		settle(r)
	}
	positive := ""
	for t, i in r.tokens {
		if is_net_word(t.low) && t.low != "gnd" && t.low != "ground" {
			positive = strings.to_upper(t.raw, context.temp_allocator)
			break
		}
		if t.low == "net" && i + 1 < len(r.tokens) && positive == "" && !is_word(r, i + 1, "and", "to") {
			positive = r.tokens[i + 1].raw
		}
	}
	if positive == "" {
		if v, given := extra_of(r.g, "a"); given {
			positive, _ = v.(string)
		}
	}
	if positive == "" {
		others := make([dynamic]string, 0, 8, context.temp_allocator)
		for n in tools.nodes_of(r.d, core.ROOT, {.Net}) {
			if name := tools.name_of(r.d, n); !strings.equal_fold(name, "GND") {
				append(&others, name)
			}
		}
		if len(others) == 1 {
			positive = others[0]
		} else {
			f.ask = "Which net should it power?"
			f.missing = "a"
			for name in others[:min(6, len(others))] {
				append(&f.options, Choice{kind = .Argument, label = name, arg = {"a", name}})
			}
		}
	}
	put_arg(c, positive, "a")
}

MEASURE_WORDS := [?]string {
	"what", "whats", "how", "is", "are", "tell", "me", "give", "show", "get", "find", "check", "report", "the", "its", "a", "an", "of", "in", "on", "to", "and", "for", "my", "our", "does", "do", "did", "can", "could", "you", "i", "we", "need", "want", "know", "please", "current", "currently", "right", "now", "much", "many", "there", "will", "would", "be", "have", "has", "take", "took", "up", "out", "all", "together", "everything", "whole", "entire", "total", "overall", "exact", "exactly", "approximate", "roughly", "where", "gravity", "inertia", "balance", "apart", "enough", "too", "very", "than", "so", "use", "uses", "need", "needs", "across", "around", "inside", "ok", "just", "again", "breakdown", "budget", "properties", "list", "between", "from", "each", "other", "any", "if", "by",
	"measure", "measurement", "measurements", "calculate", "compute", "size", "sizes", "big", "bigger", "large", "small", "long", "longest", "wide", "widest", "tall", "tallest", "high", "deep", "thick", "thin", "far", "close", "distance", "gap", "clearance", "space", "room", "length", "width", "height", "depth", "thickness", "radius", "diameter", "dimension", "dimensions", "extent", "extents", "bounds", "bounding", "volume", "area", "surface", "footprint", "mass", "weight", "weigh", "weighs", "heavy", "heaviest", "light", "grams", "gram", "kilograms", "kg", "g", "mm", "millimeters", "cm", "inches", "inch", "overlap", "overlapping", "touch", "touching", "collide", "clash", "intersect", "intersecting", "fit", "fits", "material", "plastic", "filament", "metal",
	"it", "this", "that", "them", "these", "those", "they", "model", "part", "parts", "thing", "design", "object", "shape", "shapes", "body", "piece", "assembly", "robot", "print", "board", "pcb", "selection", "selected", "one", "two", "sides", "side", "edge", "edges", "hole", "holes", "wall", "walls", "top", "bottom", "center", "centre", "centers", "scene",
}

@(private)
measured_noun :: proc(r: ^Reader) -> string {
	noun := unknown_noun(r)
	return noun != "" && !one_of(strings.to_lower(noun, context.temp_allocator), MEASURE_WORDS[:]) ? noun : ""
}

measurable :: proc(tokens: []Token, names: Names) -> bool {
	strange, sized := 0, false
	for i := 0; i < len(tokens); i += 1 {
		t := tokens[i]
		if t.kind != .Word || len(t.low) < 2 {
			continue
		}
		if l, ok := label_of(t.low); ok && l.label <= .Thick || one_of(t.low, []string{"big", "far", "heavy", "weigh", "weight", "mass", "volume", "area", "size", "large"}) {
			sized = true
		}
		if _, count := match_name(names, tokens, i); count > 0 {
			i += count - 1
			continue
		}
		if _, shaped := shape_of(t.low); shaped || is_refdes(t.low) || is_pin_ref(t.low) || is_material_word(t.low) || one_of(t.low, MEASURE_WORDS[:]) || strings.contains_rune(t.low, '_') {
			continue
		}
		if _, part := component_of(t.low); part {
			continue
		}
		if i == 0 || !one_of(tokens[i - 1].low, []string{"the", "my", "our"}) {
			return false
		}
		strange += 1
	}
	return strange == 0 || strange == 1 && sized
}

fill_measure :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "measure")
	what := "size"
	switch {
	case says(r, "overlap", "overlapping", "intersect", "collide", "clash"):
		what = "overlap"
	case says(r, "volume"):
		what = "volume"
	case says(r, "area"):
		what = "area"
	case says(r, "mass", "weight", "weigh", "heavy"):
		what = "mass"
	case says(r, "distance", "far") && len(r.refs) > 1:
		what = "distance"
	case len(r.refs) > 1 || says(r, "gap", "clearance", "touch", "touching"):
		what = "gap"
	}
	if what == "gap" || what == "overlap" || what == "distance" {
		if len(r.refs) < 2 {
			parts := tools.nodes_of(r.d, core.ROOT, {.Part, .Board})
			if len(parts) == 2 {
				put_arg(c, what, "what")
				put_arg(c, node_ref(r.d, parts[0]), "a")
				put_arg(c, node_ref(r.d, parts[1]), "b")
				return
			}
			f.ask = "Name the two parts to compare."
			f.missing = "b"
			put_arg(c, what, "what")
			return
		}
		put_arg(c, what, "what")
		put_arg(c, ref_text(r, 0), "a")
		put_arg(c, ref_text(r, 1), "b")
		return
	}
	put_arg(c, what, "what")
	if len(r.refs) > 0 {
		put_arg(c, ref_text(r, 0), "a")
	} else if len(tools.current_nodes(r.s, tools.BODIES)) == 1 && measured_noun(r) == "" {
		put_arg(c, "it", "a")
	} else if len(tools.nodes_of(r.d, core.ROOT, {.Part})) == 0 && measured_noun(r) == "" {
		put_arg(c, "model", "a")
	} else {
		put_target(r, f, c, tools.BODIES + tools.Kinds{.Board}, "a")
		f.missing = "a"
		for &o in f.options {
			o.arg.name = "a"
		}
		if v, given := extra_of(r.g, "a"); given {
			f.ask = ""
			clear(&f.options)
			put_arg(c, v, "a")
		}
	}
}

fill_check :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "add_check")
	parts := make([dynamic]string, 0, 4, context.temp_allocator)
	for ref in r.refs {
		if ref.node == core.NONE_NODE {
			continue
		}
		id := tools.adapt_to(r.d, ref.node, {.Part, .Board})
		if id != core.NONE_NODE {
			append(&parts, tools.name_of(r.d, id))
		}
	}
	number, unit := 0.0, Unit.None
	has_number := false
	for q in r.quantities {
		number, unit, has_number = q.value, q.unit, true
		break
	}
	less := says(r, "under", "below", "less", "most", "max", "maximum", "within", "exceed", "over", "smaller", "lighter", "fit", "fits")
	if says(r, "over", "exceed") && !says(r, "not", "never", "dont", "doesnt", "cant") {
		less = false
	}
	if says(r, "above", "least", "minimum", "min", "more", "greater", "bigger") {
		less = says(r, "no", "not", "never") && says(r, "more", "greater", "bigger", "above")
	}
	op := less ? "<" : ">"
	cond := ""
	weight := unit == .Gram || says(r, "weigh", "weighs", "weight", "mass", "heavier", "lighter", "heavy")
	all := make([dynamic]string, 0, 8, context.temp_allocator)
	for id in tools.nodes_of(r.d, core.ROOT, {.Part}) {
		append(&all, tools.name_of(r.d, id))
	}
	switch {
	case unit == .Volt:
		net := net_word(r)
		for t in r.tokens {
			if is_net_word(t.low) {
				net = t.low == "ground" ? "GND" : strings.to_upper(t.raw, context.temp_allocator)
			}
		}
		if net != "" {
			cond = fmt.tprintf("voltage(%s) %s %s", net, op, number_text(number))
		}
	case weight && has_number:
		if len(parts) == 0 {
			append(&parts, ..all[:])
		}
		b := strings.builder_make(context.temp_allocator)
		for p, i in parts[:min(len(parts), 24)] {
			if i > 0 {
				strings.write_string(&b, " + ")
			}
			fmt.sbprintf(&b, "mass(%s)", p)
		}
		if len(parts) == 1 {
			cond = fmt.tprintf("%s %s %s", strings.to_string(b), less || !says(r, "above", "least", "more") ? "<" : ">", number_text(number))
		} else if len(parts) > 1 {
			f.ask = "Checks take one part at a time for weight. Which part?"
			f.missing = "cond"
			for p in parts[:min(len(parts), 6)] {
				append(&f.options, Choice{kind = .Argument, label = p, arg = {"cond", fmt.tprintf("mass(%s) < %s", p, number_text(number))}})
			}
		}
	case says(r, "drc") || (says(r, "board", "pcb") && says(r, "errors", "error", "violations", "clean")):
		boards := tools.nodes_of(r.d, core.ROOT, {.Board})
		if len(boards) > 0 {
			cond = fmt.tprintf("drc_errors(%s) == 0", tools.name_of(r.d, boards[0]))
		}
	case len(parts) >= 2:
		if says(r, "touch", "collide", "overlap", "hit", "intersect", "clash", "interfere") {
			cond = fmt.tprintf("gap(%s, %s) > 0", parts[0], parts[1])
		} else {
			cond = fmt.tprintf("gap(%s, %s) %s %s", parts[0], parts[1], op, number_text(has_number ? number : 0.3))
		}
	case has_number && (len(parts) == 1 || len(all) == 1):
		p := len(parts) == 1 ? parts[0] : all[0]
		axis := "x"
		if says(r, "tall", "taller", "high", "height", "higher") {
			axis = "z"
		} else if says(r, "deep", "depth") {
			axis = "y"
		}
		if says(r, "taller", "longer", "wider", "higher") {
			op = says(r, "no", "not", "never", "cant", "dont") ? "<" : ">"
		}
		fn := says(r, "volume") ? "volume" : says(r, "area") ? "area" : axis == "x" ? "size_x" : axis == "y" ? "size_y" : "size_z"
		cond = fmt.tprintf("%s(%s) %s %s", fn, p, op, number_text(number))
	}
	if cond != "" {
		put_arg(c, cond, "cond")
		return
	}
	if _, given := extra_of(r.g, "cond"); given {
		f.ask = ""
		clear(&f.options)
		return
	}
	if f.ask == "" {
		f.ask = "Name the parts and the limit, such as the gap between arm and case stays over 0.5 mm."
		f.missing = "cond"
	}
}

fill_export :: proc(f: ^Fill, r: ^Reader) {
	c := add_call(f, "export")
	format := ""
	switch {
	case says(r, "stl"):
		format = "stl"
	case says(r, "3mf"):
		format = "3mf"
	case says(r, "gerber", "gerbers", "fab", "fabrication", "manufacturing"):
		format = "gerber"
	case says(r, "drill", "excellon"):
		format = "drill"
	case says(r, "urdf", "ros", "robot"):
		format = "urdf"
	case says(r, "bom", "csv"):
		format = "bom"
	case says(r, "source", "zcad", "code", "text", "script"):
		format = "source"
	case says(r, "print", "printing", "printer", "slicer", "printable", "mesh"):
		format = "3mf"
	case says(r, "board", "pcb"):
		format = "gerber"
	}
	if v, given := extra_of(r.g, "format"); given {
		format, _ = v.(string)
	}
	if format == "" {
		f.ask = "Which file format?"
		f.missing = "format"
		for x in ([]string{"3mf", "stl", "gerber", "urdf", "source"}) {
			append(&f.options, Choice{kind = .Argument, label = x, arg = {"format", x}})
		}
		return
	}
	put_arg(c, format, "format")
	if len(r.refs) > 0 && r.refs[0].node != core.NONE_NODE {
		put_arg(c, ref_text(r, 0), "target")
	}
	if says(r, "fine", "high", "detailed", "smooth") {
		put_arg(c, "fine", "quality")
	} else if says(r, "draft", "rough", "quick", "coarse") {
		put_arg(c, "draft", "quality")
	}
}
