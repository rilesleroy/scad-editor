package tools

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import "z:core"
import "z:lang"

Dimension :: enum u8 {
	None,
	Length,
	Angle,
	Other,
}

Unit :: struct {
	word:  string,
	dim:   Dimension,
	scale: f64,
}

UNITS := []Unit {
	{"mm", .Length, 1},
	{"millimeter", .Length, 1},
	{"millimeters", .Length, 1},
	{"millimetre", .Length, 1},
	{"millimetres", .Length, 1},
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
	{"µm", .Length, 0.001},
	{"μm", .Length, 0.001},
	{"micron", .Length, 0.001},
	{"microns", .Length, 0.001},
	{"in", .Length, 25.4},
	{"inch", .Length, 25.4},
	{"inches", .Length, 25.4},
	{"\"", .Length, 25.4},
	{"″", .Length, 25.4},
	{"ft", .Length, 304.8},
	{"foot", .Length, 304.8},
	{"feet", .Length, 304.8},
	{"'", .Length, 304.8},
	{"mil", .Length, 0.0254},
	{"mils", .Length, 0.0254},
	{"thou", .Length, 0.0254},
	{"deg", .Angle, 1},
	{"degs", .Angle, 1},
	{"degree", .Angle, 1},
	{"degrees", .Angle, 1},
	{"°", .Angle, 1},
	{"rad", .Angle, 180 / math.PI},
	{"rads", .Angle, 180 / math.PI},
	{"radian", .Angle, 180 / math.PI},
	{"radians", .Angle, 180 / math.PI},
	{"turn", .Angle, 360},
	{"turns", .Angle, 360},
	{"rev", .Angle, 360},
	{"revs", .Angle, 360},
}

PLAIN_UNITS := []string{"v", "volt", "volts", "a", "amp", "amps", "hz", "hertz", "w", "watt", "watts", "ohm", "ohms", "ω", "Ω", "r", "f", "h", "s", "sec", "gpa", "mpa", "g/cm3", "c", "x", "times", "w/mk"}

Quantity :: struct {
	value: f64,
	dim:   Dimension,
}

SCREW_SIZES := []struct {
	name:      string,
	clearance: f64,
} {
	{"m1.6", 1.8},
	{"m2", 2.2},
	{"m2.5", 2.7},
	{"m3", 3.2},
	{"m4", 4.3},
	{"m5", 5.3},
	{"m6", 6.4},
	{"m8", 8.4},
	{"m10", 10.5},
}

scan_number :: proc(s: string) -> (value: f64, used: int) {
	i := 0
	if i < len(s) && (s[i] == '+' || s[i] == '-') {
		i += 1
	}
	digits := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i += 1
		digits += 1
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			i += 1
			digits += 1
		}
	}
	if digits == 0 {
		return 0, 0
	}
	if i + 1 < len(s) && (s[i] == 'e' || s[i] == 'E') {
		k := i + 1
		if k < len(s) && (s[k] == '+' || s[k] == '-') {
			k += 1
		}
		if k < len(s) && s[k] >= '0' && s[k] <= '9' {
			for k < len(s) && s[k] >= '0' && s[k] <= '9' {
				k += 1
			}
			i = k
		}
	}
	v, ok := strconv.parse_f64(strings.trim_prefix(s[:i], "+"))
	if !ok || !finite(v) {
		return 0, 0
	}
	return v, i
}

unit_of :: proc(word: string, want: Dimension) -> (Unit, bool) {
	w := strings.trim_space(word)
	if w == "" {
		return {"", .None, 1}, true
	}
	l := lower(w)
	for u in UNITS {
		if u.word == l && !(want == .None && l == "m") && !(want == .None && l == "'") {
			return u, true
		}
	}
	if want == .Length || want == .Angle {
		return {}, false
	}
	for p in PLAIN_UNITS {
		if p == l {
			return {w, .Other, 1}, true
		}
	}
	prefix: f64
	n := 1
	switch w[0] {
	case 'p':
		prefix = 1e-12
	case 'n':
		prefix = 1e-9
	case 'u':
		prefix = 1e-6
	case 'm':
		prefix = 1e-3
	case 'k', 'K':
		prefix = 1e3
	case 'M':
		prefix = 1e6
	case 'G':
		prefix = 1e9
	case:
		if strings.has_prefix(w, "µ") || strings.has_prefix(w, "μ") {
			prefix = 1e-6
			n = 2
		} else {
			return {}, false
		}
	}
	rest := lower(w[n:])
	if rest == "" {
		return {w, .Other, prefix}, true
	}
	for p in PLAIN_UNITS {
		if p == rest {
			return {w, .Other, prefix}, true
		}
	}
	return {}, false
}

parse_quantity :: proc(text: string, want: Dimension) -> (q: Quantity, ok: bool) {
	s := strings.trim_space(text)
	v, used := scan_number(s)
	if used == 0 {
		return
	}
	rest := strings.trim_left_space(s[used:])
	if whole, part := v, rest; len(part) > 0 && part[0] >= '0' && part[0] <= '9' {
		top, a := scan_number(part)
		if a > 0 && a < len(part) && part[a] == '/' {
			bottom, b := scan_number(part[a + 1:])
			if b > 0 && bottom != 0 {
				v = whole + (top / bottom if whole >= 0 else -top / bottom)
				rest = strings.trim_left_space(part[a + 1 + b:])
			}
		}
	} else if len(part) > 1 && part[0] == '/' {
		bottom, b := scan_number(strings.trim_left_space(part[1:]))
		if b > 0 && bottom != 0 {
			v = whole / bottom
			rest = strings.trim_left_space(strings.trim_left_space(part[1:])[b:])
		}
	}
	u := unit_of(rest, want) or_return
	return {v * u.scale, u.dim}, true
}

dimension_of :: proc(t: core.Value_Type) -> Dimension {
	#partial switch t {
	case .Length, .Vec2, .Vec3, .Points2:
		return .Length
	case .Angle:
		return .Angle
	}
	return .None
}

is_separator :: proc(c: u8) -> bool {
	switch c {
	case ' ', '\t', '\n', '\r', ',', ';', '[', ']', '(', ')', '{', '}', '*':
		return true
	}
	return false
}

parse_numbers :: proc(text: string, want: Dimension) -> (values: []f64, ok: bool) {
	out := make([dynamic]f64, 0, 8, context.temp_allocator)
	bare := make([dynamic]bool, 0, 8, context.temp_allocator)
	s := text
	last := Unit{"", .None, 1}
	for {
		for len(s) > 0 {
			if is_separator(s[0]) {
				s = s[1:]
			} else if strings.has_prefix(s, "×") {
				s = s[len("×"):]
			} else if (s[0] == 'x' || s[0] == 'X') && len(out) > 0 && (len(s) == 1 || is_separator(s[1]) || s[1] == '-' || s[1] == '.' || (s[1] >= '0' && s[1] <= '9')) {
				s = s[1:]
			} else if strings.has_prefix(s, "by ") && len(out) > 0 {
				s = s[3:]
			} else {
				break
			}
		}
		if len(s) == 0 {
			break
		}
		v, used := scan_number(s)
		if used == 0 {
			return nil, false
		}
		s = s[used:]
		word_start := s
		gap := 0
		for gap < len(s) && s[gap] == ' ' {
			gap += 1
		}
		end := gap
		for end < len(s) && !is_separator(s[end]) && !strings.has_prefix(s[end:], "×") && !(s[end] >= '0' && s[end] <= '9') && s[end] != '-' && s[end] != '+' && s[end] != '.' {
			if (s[end] == 'x' || s[end] == 'X') && end + 1 < len(s) && (s[end + 1] == ' ' || s[end + 1] == '-' || s[end + 1] == '.' || (s[end + 1] >= '0' && s[end + 1] <= '9')) {
				break
			}
			end += 1
		}
		word := strings.trim_space(word_start[gap:end])
		if word == "" || word == "by" || word == "x" {
			append(&out, v)
			append(&bare, true)
			continue
		}
		u, known := unit_of(word, want)
		if !known {
			return nil, false
		}
		append(&out, v * u.scale)
		append(&bare, false)
		last = u
		s = s[end:]
	}
	if len(out) == 0 {
		return nil, false
	}
	if last.word != "" {
		for b, i in bare {
			if b {
				out[i] *= last.scale
			}
		}
	}
	return out[:], true
}

ALIASES := []struct {
	word: string,
	to:   []string,
} {
	{"radius", {"r", "r1"}},
	{"rad", {"r"}},
	{"height", {"h", "height"}},
	{"depth", {"h", "depth"}},
	{"length", {"h", "size"}},
	{"dia", {"diameter", "d"}},
	{"d", {"diameter", "d"}},
	{"diameter", {"d"}},
	{"hole", {"drill", "diameter"}},
	{"hole_diameter", {"diameter", "drill"}},
	{"dimensions", {"size"}},
	{"dims", {"size"}},
	{"dim", {"size"}},
	{"position", {"at", "to", "value"}},
	{"pos", {"at", "to", "value"}},
	{"location", {"at", "to"}},
	{"center", {"at"}},
	{"centre", {"at"}},
	{"origin", {"at"}},
	{"rotation", {"rot"}},
	{"rotate", {"rot"}},
	{"orientation", {"rot"}},
	{"angle", {"rot", "value"}},
	{"degrees", {"angle", "value"}},
	{"mat", {"material"}},
	{"finish", {"material"}},
	{"colour", {"color"}},
	{"thickness", {"thick"}},
	{"wall", {"thick"}},
	{"wall_thickness", {"thick", "wall"}},
	{"part", {"target", "parent", "name"}},
	{"node", {"target"}},
	{"shape", {"kind", "target"}},
	{"object", {"target"}},
	{"component", {"target", "name"}},
	{"id", {"target"}},
	{"element", {"target"}},
	{"targets", {"target"}},
	{"item", {"target"}},
	{"into", {"parent"}},
	{"in", {"parent"}},
	{"type", {"kind", "pattern"}},
	{"kind", {"type", "footprint", "pattern"}},
	{"package", {"footprint"}},
	{"label", {"name", "doc"}},
	{"new_name", {"name"}},
	{"ref", {"name", "target"}},
	{"refdes", {"name"}},
	{"reference", {"name"}},
	{"delta", {"by"}},
	{"offset", {"by"}},
	{"distance", {"by"}},
	{"factor", {"factor", "by"}},
	{"scale", {"factor"}},
	{"by", {"factor"}},
	{"spacing", {"step"}},
	{"pitch", {"step"}},
	{"copies", {"n", "count"}},
	{"count", {"n", "count"}},
	{"number", {"count", "n", "value"}},
	{"blend", {"k"}},
	{"fillet", {"r", "k"}},
	{"signal", {"net"}},
	{"width", {"w"}},
	{"source", {"source"}},
	{"code", {"source"}},
	{"text", {"source", "value"}},
	{"src", {"source"}},
	{"param", {"name"}},
	{"parameter", {"name"}},
	{"condition", {"cond"}},
	{"expression", {"cond"}},
	{"requirement", {"cond"}},
	{"parent_part", {"a"}},
	{"child_part", {"b"}},
	{"parent", {"a"}},
	{"child", {"b"}},
	{"lower", {"min"}},
	{"upper", {"max"}},
	{"minimum", {"min"}},
	{"maximum", {"max"}},
	{"board_side", {"side"}},
	{"op", {"op", "operation"}},
	{"operation", {"op"}},
	{"key", {"field"}},
	{"property", {"field"}},
	{"visible", {"visible"}},
	{"from", {"a"}},
	{"to", {"b", "at"}},
}

param_of :: proc(t: ^core.Tool, name: string) -> (^core.Tool_Param, bool) {
	for &p in t.params {
		if p.name == name {
			return &p, true
		}
	}
	key := fold(name)
	for &p in t.params {
		if fold(p.name) == key {
			return &p, true
		}
	}
	for a in ALIASES {
		if fold(a.word) != key {
			continue
		}
		for candidate in a.to {
			for &p in t.params {
				if p.name == candidate {
					return &p, true
				}
			}
		}
	}
	return nil, false
}

param_names :: proc(t: ^core.Tool) -> []string {
	names := make([]string, len(t.params), context.temp_allocator)
	for p, i in t.params {
		names[i] = p.name
	}
	return names
}

type_phrase :: proc(p: ^core.Tool_Param) -> string {
	switch p.type {
	case .Number:
		return "a number"
	case .Length:
		return "a length such as 3 or \"3mm\""
	case .Angle:
		return "an angle in degrees such as 45"
	case .Count:
		return "a whole number"
	case .Bool:
		return "true or false"
	case .Text:
		return "text"
	case .Name:
		return "a name"
	case .Enum:
		return fmt.tprintf("one of %s", list_text(strings.fields(p.options, context.temp_allocator), 40, "or"))
	case .Vec2:
		return "two numbers such as [10, 20]"
	case .Vec3:
		return "three numbers such as [10, 20, 5]"
	case .Color:
		return "a colour such as \"#DFF140\", \"red\" or [0.2, 0.4, 0.8]"
	case .Points2:
		return "points such as [[0, 0], [10, 0], [10, 5]]"
	case .Pin_List:
		return "pins such as [\"U1.1\", \"R1.2\"]"
	case .Any:
		return "a value"
	}
	return "a value"
}

value_phrase :: proc(v: core.Value) -> string {
	switch x in v {
	case f64:
		return number_text(x)
	case bool:
		return "true" if x else "false"
	case string:
		return fmt.tprintf("\"%s\"", x[:min(len(x), 60)])
	case []f64:
		return point_text(x[:min(len(x), 12)])
	case []string:
		return fmt.tprintf("[%s]", list_text(x))
	}
	return "nothing"
}

has_range :: proc(p: ^core.Tool_Param) -> bool {
	return p.min < p.max
}

range_error :: proc(p: ^core.Tool_Param, v: f64) -> string {
	if !has_range(p) || (v >= p.min && v <= p.max) {
		return ""
	}
	unit := ""
	#partial switch p.type {
	case .Length, .Vec2, .Points2:
		unit = " mm"
	case .Angle:
		unit = " degrees"
	}
	return fmt.tprintf("%s must be between %s and %s%s, but got %s.", p.name, number_text(p.min), number_text(p.max), unit, number_text(v))
}

known_identifier :: proc(d: ^core.Document, e: core.Expr_Id) -> bool {
	if e == core.NONE_EXPR || d == nil {
		return false
	}
	x := d.exprs[e]
	if x.op == .Ident && x.str != core.NONE_STR {
		for n in d.nodes {
			if n.name == x.str && .Dead not_in n.flags {
				#partial switch n.kind {
				case .Param, .Let, .For:
					return true
				}
			}
		}
	}
	for c := x.a; c != core.NONE_EXPR; c = d.exprs[c].next {
		if known_identifier(d, c) {
			return true
		}
	}
	return known_identifier(d, x.b) || known_identifier(d, x.c)
}

expression_value :: proc(d: ^core.Document, text: string) -> (value: f64, numeric, usable: bool) {
	if d == nil || len(d.nodes) == 0 || strings.trim_space(text) == "" {
		return
	}
	e, ok := lang.parse_expr(d, text)
	if !ok || e == core.NONE_EXPR {
		return
	}
	#partial switch d.exprs[e].op {
	case .Str, .Bool, .None:
		return
	}
	v, evaluated := lang.eval_number(d, e)
	if evaluated && finite(v) {
		return v, true, true
	}
	return 0, false, known_identifier(d, e)
}

axis_vector :: proc(text: string) -> ([]f64, bool) {
	out := make([]f64, 3, context.temp_allocator)
	switch lower(strings.trim_space(text)) {
	case "x", "+x", "x axis", "right":
		out[0] = 1
	case "-x", "left":
		out[0] = -1
	case "y", "+y", "y axis", "back":
		out[1] = 1
	case "-y", "front":
		out[1] = -1
	case "z", "+z", "z axis", "up", "vertical", "top":
		out[2] = 1
	case "-z", "down", "bottom":
		out[2] = -1
	case:
		return nil, false
	}
	return out, true
}

COLORS := []struct {
	name: string,
	rgb:  [3]f64,
} {
	{"red", {0.8, 0.03, 0.03}},
	{"green", {0.03, 0.4, 0.07}},
	{"blue", {0.02, 0.12, 0.7}},
	{"yellow", {0.9, 0.7, 0.02}},
	{"lime", {0.74, 0.88, 0.05}},
	{"orange", {0.9, 0.23, 0.01}},
	{"purple", {0.22, 0.03, 0.5}},
	{"pink", {0.9, 0.25, 0.45}},
	{"white", {0.85, 0.85, 0.85}},
	{"black", {0.012, 0.012, 0.012}},
	{"grey", {0.22, 0.22, 0.22}},
	{"gray", {0.22, 0.22, 0.22}},
	{"silver", {0.55, 0.55, 0.55}},
	{"brown", {0.15, 0.06, 0.02}},
	{"cyan", {0.02, 0.6, 0.7}},
	{"magenta", {0.7, 0.02, 0.5}},
	{"gold", {1, 0.71, 0.29}},
	{"beige", {0.75, 0.65, 0.45}},
}

srgb_to_linear :: proc(v: f64) -> f64 {
	if v <= 0.04045 {
		return v / 12.92
	}
	return math.pow((v + 0.055) / 1.055, 2.4)
}

color_value :: proc(text: string) -> ([]f64, bool) {
	t := lower(strings.trim_space(text))
	out := make([]f64, 3, context.temp_allocator)
	for c in COLORS {
		if c.name == t {
			out[0], out[1], out[2] = c.rgb[0], c.rgb[1], c.rgb[2]
			return out, true
		}
	}
	hex := strings.trim_prefix(t, "#")
	if len(hex) == 3 {
		hex = strings.concatenate({hex[0:1], hex[0:1], hex[1:2], hex[1:2], hex[2:3], hex[2:3]}, context.temp_allocator)
	}
	if len(hex) == 6 {
		for i in 0 ..< 3 {
			v, ok := strconv.parse_u64_of_base(hex[i * 2:i * 2 + 2], 16)
			if !ok {
				return nil, false
			}
			out[i] = math.round(srgb_to_linear(f64(v) / 255) * 10000) / 10000
		}
		return out, true
	}
	v, ok := parse_numbers(t, .None)
	if ok && len(v) == 3 {
		return v, true
	}
	return nil, false
}

ENUM_WORDS := []struct {
	word: string,
	to:   string,
} {
	{"hinge", "revolute"},
	{"rotary", "revolute"},
	{"rotational", "revolute"},
	{"servo", "revolute"},
	{"pivot", "revolute"},
	{"slider", "prismatic"},
	{"linear", "prismatic"},
	{"sliding", "prismatic"},
	{"wheel", "continuous"},
	{"motor", "continuous"},
	{"spinning", "continuous"},
	{"rigid", "fixed"},
	{"weld", "fixed"},
	{"difference", "subtract"},
	{"cut", "subtract"},
	{"minus", "subtract"},
	{"remove", "subtract"},
	{"intersection", "intersect"},
	{"join", "union"},
	{"merge", "union"},
	{"combine", "union"},
	{"add", "union"},
	{"rectangular", "grid"},
	{"array", "grid"},
	{"linear", "grid"},
	{"radial", "polar"},
	{"circular", "polar"},
	{"ring", "polar"},
	{"reflect", "mirror"},
	{"symmetric", "mirror"},
	{"dcop", "dc"},
	{"static", "dc"},
	{"transient", "tran"},
	{"time", "tran"},
	{"resistor", "r"},
	{"capacitor", "c"},
	{"inductor", "l"},
	{"diode", "d"},
	{"transistor", "q"},
	{"mosfet", "q"},
	{"chip", "ic"},
	{"mcu", "ic"},
	{"connector", "conn"},
	{"crystal", "xtal"},
	{"switch", "sw"},
	{"button", "sw"},
	{"front_side", "top"},
	{"component_side", "top"},
	{"back_side", "bottom"},
	{"solder_side", "bottom"},
	{"upper", "top"},
	{"lower", "bottom"},
	{"obj", "stl"},
	{"zcad", "source"},
	{"z", "source"},
	{"code", "source"},
	{"excellon", "drill"},
	{"csv", "bom"},
	{"rear", "back"},
}

enum_value :: proc(options, text: string) -> (string, bool) {
	words := strings.fields(options, context.temp_allocator)
	key := fold(text)
	for w in words {
		if w == text {
			return w, true
		}
	}
	for w in words {
		if fold(w) == key {
			return w, true
		}
	}
	for w in words {
		if key == strings.concatenate({fold(w), "s"}, context.temp_allocator) {
			return w, true
		}
	}
	for e in ENUM_WORDS {
		if fold(e.word) == key {
			for w in words {
				if w == e.to {
					return w, true
				}
			}
		}
	}
	for w in words {
		kind := core.kind_from_word(w)
		if kind == .None {
			continue
		}
		for synonym in strings.fields(core.KINDS[kind].synonyms, context.temp_allocator) {
			if fold(synonym) == key {
				return w, true
			}
		}
	}
	return "", false
}

join_values :: proc(items: []string) -> string {
	return strings.join(items, " ", context.temp_allocator)
}

spread_scalar :: proc(p: ^core.Tool_Param, v: f64) -> ([]f64, bool) {
	count := 2 if p.type == .Vec2 else 3
	out := make([]f64, count, context.temp_allocator)
	switch p.name {
	case "size", "step", "scale":
		for &x in out {
			x = v
		}
	case "n":
		for &x in out {
			x = 1
		}
		out[0] = v
	case "rot":
		out[count - 1] = v
	case:
		return nil, false
	}
	return out, true
}

coerce_vector :: proc(p: ^core.Tool_Param, v: []f64) -> (core.Value, string) {
	most := 2 if p.type == .Vec2 else 3
	if len(v) == 1 {
		if out, ok := spread_scalar(p, v[0]); ok {
			return coerce_vector(p, out)
		}
	}
	least := 3 if p.type == .Vec3 && (p.name == "axis" || p.name == "rot") else 2
	if p.type == .Vec2 && len(v) == 3 && v[2] == 0 {
		return coerce_vector(p, v[:2])
	}
	if len(v) < least || len(v) > most {
		return nil, fmt.tprintf("%s needs %s, but got %s.", p.name, type_phrase(p), point_text(v[:min(len(v), 12)]))
	}
	for x in v {
		if !finite(x) {
			return nil, fmt.tprintf("%s needs finite numbers.", p.name)
		}
		if e := range_error(p, x); e != "" {
			return nil, e
		}
	}
	return v, ""
}

coerce_number :: proc(p: ^core.Tool_Param, v: f64) -> (core.Value, string) {
	if !finite(v) {
		return nil, fmt.tprintf("%s needs a finite number.", p.name)
	}
	if e := range_error(p, v); e != "" {
		return nil, e
	}
	if p.type == .Count {
		r := math.round(v)
		if abs(r - v) > 1e-9 {
			return nil, fmt.tprintf("%s needs a whole number, but got %s.", p.name, number_text(v))
		}
		return r, ""
	}
	return v, ""
}

DIMENSION_NAMES := [Dimension]string {
	.None   = "a plain number",
	.Length = "a length",
	.Angle  = "an angle",
	.Other  = "an electrical value",
}

coerce_value :: proc(s: ^core.Session, p: ^core.Tool_Param, value: core.Value) -> (core.Value, string) {
	mismatch := fmt.tprintf("%s needs %s, but got %s.", p.name, type_phrase(p), value_phrase(value))
	d := &s.doc
	switch p.type {
	case .Number, .Length, .Angle, .Count:
		switch x in value {
		case f64:
			return coerce_number(p, x)
		case []f64:
			if len(x) == 1 {
				return coerce_number(p, x[0])
			}
			return nil, mismatch
		case string:
			text := strings.trim_space(x)
			want := dimension_of(p.type)
			if p.type == .Length && (strings.contains(p.name, "diameter") || p.name == "d" || p.name == "drill") {
				for m in SCREW_SIZES {
					if m.name == lower(text) {
						return coerce_number(p, m.clearance)
					}
				}
			}
			q, ok := parse_quantity(text, want)
			if ok {
				if want != .None && q.dim != .None && q.dim != want {
					return nil, fmt.tprintf("%s needs %s, but %s is %s.", p.name, type_phrase(p), value_phrase(value), DIMENSION_NAMES[q.dim])
				}
				return coerce_number(p, q.value)
			}
			if v, numeric, usable := expression_value(d, text); usable {
				if numeric {
					if e := range_error(p, v); e != "" {
						return nil, e
					}
				}
				return text, ""
			}
			return nil, mismatch
		case bool, []string:
			return nil, mismatch
		}
	case .Vec2, .Vec3:
		switch x in value {
		case f64:
			if out, ok := spread_scalar(p, x); ok {
				return coerce_vector(p, out)
			}
			return nil, mismatch
		case []f64:
			return coerce_vector(p, x)
		case string:
			text := strings.trim_space(x)
			if p.type == .Vec3 {
				if v, ok := axis_vector(text); ok && p.name == "axis" {
					return v, ""
				}
			}
			want := Dimension.Length
			if p.name == "rot" {
				want = .Angle
			} else if p.name == "n" || p.name == "axis" {
				want = .None
			}
			if v, ok := parse_numbers(text, want); ok {
				return coerce_vector(p, v)
			}
			if _, _, usable := expression_value(d, text); usable {
				return text, ""
			}
			return nil, mismatch
		case []string:
			most := 2 if p.type == .Vec2 else 3
			if len(x) < 2 || len(x) > most {
				return nil, mismatch
			}
			numbers := make([]f64, len(x), context.temp_allocator)
			plain := true
			item := core.Tool_Param {
				name = p.name,
				type = .Angle if p.name == "rot" else (.Number if p.name == "n" || p.name == "axis" else .Length),
				min  = p.min,
				max  = p.max,
			}
			for text, i in x {
				v, err := coerce_value(s, &item, text)
				if err != "" {
					return nil, err
				}
				if n, is_number := v.(f64); is_number {
					numbers[i] = n
				} else {
					plain = false
				}
			}
			if plain {
				return coerce_vector(p, numbers)
			}
			return x, ""
		case bool:
			return nil, mismatch
		}
	case .Bool:
		switch x in value {
		case bool:
			return x, ""
		case f64:
			if x == 0 || x == 1 {
				return x == 1, ""
			}
		case string:
			switch lower(strings.trim_space(x)) {
			case "true", "yes", "on", "1", "y", "show", "visible", "through":
				return true, ""
			case "false", "no", "off", "0", "n", "hide", "hidden", "none":
				return false, ""
			}
		case []f64, []string:
		}
		return nil, mismatch
	case .Text:
		#partial switch x in value {
		case string:
			return x, ""
		case f64:
			return number_text(x), ""
		case bool:
			return "true" if x else "false", ""
		case []string:
			return join_values(x), ""
		}
		return nil, mismatch
	case .Name:
		#partial switch x in value {
		case string:
			text := strings.trim_space(x)
			if text == "" {
				return nil, fmt.tprintf("%s cannot be empty.", p.name)
			}
			return text, ""
		case f64:
			return number_text(x), ""
		case []string:
			if len(x) == 1 {
				return strings.trim_space(x[0]), ""
			}
		}
		return nil, mismatch
	case .Enum:
		#partial switch x in value {
		case string:
			if w, ok := enum_value(p.options, x); ok {
				return w, ""
			}
			near := closest(x, strings.fields(p.options, context.temp_allocator))
			if near != "" {
				return nil, fmt.tprintf("%s Did you mean %s?", mismatch, near)
			}
		case bool:
			if w, ok := enum_value(p.options, "true" if x else "none"); ok {
				return w, ""
			}
		}
		return nil, mismatch
	case .Color:
		#partial switch x in value {
		case string:
			if v, ok := color_value(x); ok {
				return v, ""
			}
		case []f64:
			if len(x) == 3 || len(x) == 4 {
				top := max(x[0], x[1], x[2])
				if min(x[0], x[1], x[2]) < 0 || top > 255 {
					return nil, mismatch
				}
				if top <= 1 {
					return x[:3], ""
				}
				out := make([]f64, 3, context.temp_allocator)
				for i in 0 ..< 3 {
					out[i] = math.round(srgb_to_linear(x[i] / 255) * 10000) / 10000
				}
				return out, ""
			}
		}
		return nil, mismatch
	case .Points2:
		numbers: []f64
		#partial switch x in value {
		case []f64:
			numbers = x
		case string:
			v, ok := parse_numbers(x, .Length)
			if !ok {
				return nil, mismatch
			}
			numbers = v
		case []string:
			v, ok := parse_numbers(join_values(x), .Length)
			if !ok {
				return nil, mismatch
			}
			numbers = v
		case:
			return nil, mismatch
		}
		if len(numbers) % 2 != 0 || len(numbers) < 4 {
			return nil, fmt.tprintf("%s needs at least two x, y pairs, but got %s.", p.name, plural(len(numbers), "number"))
		}
		for v in numbers {
			if !finite(v) || abs(v) > 100000 {
				return nil, fmt.tprintf("%s has a coordinate out of range.", p.name)
			}
		}
		return numbers, ""
	case .Pin_List:
		items: []string
		#partial switch x in value {
		case []string:
			items = x
		case string:
			text, _ := strings.replace_all(x, " and ", " ", context.temp_allocator)
			items = strings.fields_proc(text, proc(r: rune) -> bool {
					return r == ' ' || r == ',' || r == ';' || r == '[' || r == ']' || r == '\n' || r == '\t' || r == '"'
				}, context.temp_allocator)
		case:
			return nil, mismatch
		}
		if len(items) == 0 {
			return nil, mismatch
		}
		for item in items {
			dot := strings.last_index_byte(item, '.')
			if dot <= 0 || dot == len(item) - 1 {
				return nil, fmt.tprintf("%s is not a pin. Write pins as component.pin, such as U1.3 or J1.GND.", value_phrase(item))
			}
		}
		return items, ""
	case .Any:
		if value == nil {
			return nil, mismatch
		}
		if x, is_number := value.(f64); is_number {
			return coerce_number(p, x)
		}
		return value, ""
	}
	return nil, mismatch
}

coerce_args :: proc(s: ^core.Session, t: ^core.Tool, args: []core.Arg) -> (out: []core.Arg, err: string) {
	list := make([dynamic]core.Arg, 0, len(args), context.temp_allocator)
	for a in args {
		p, ok := param_of(t, a.name)
		if !ok {
			near := closest(a.name, param_names(t))
			hint := fmt.tprintf(" Did you mean %s?", near) if near != "" else ""
			if len(t.params) == 0 {
				return nil, fmt.tprintf("%s takes no arguments, but got %s.", t.name, a.name)
			}
			return nil, fmt.tprintf("%s has no argument called %s.%s It accepts %s.", t.name, a.name, hint, list_text(param_names(t), 40))
		}
		if a.value == nil {
			continue
		}
		if text, is_text := a.value.(string); is_text && strings.trim_space(text) == "" && !p.req {
			continue
		}
		if _, twice := core.arg_get(list[:], p.name); twice {
			return nil, fmt.tprintf("%s was given twice.", p.name)
		}
		v, e := coerce_value(s, p, a.value)
		if e != "" {
			return nil, e
		}
		append(&list, core.Arg{p.name, v})
	}
	for &p in t.params {
		if !p.req {
			continue
		}
		if _, ok := core.arg_get(list[:], p.name); !ok {
			return nil, fmt.tprintf("%s needs %s: %s.", t.name, p.name, strings.trim_suffix(p.doc, "."))
		}
	}
	return list[:], ""
}
