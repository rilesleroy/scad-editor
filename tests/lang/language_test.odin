package lang_tests

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "z:core"
import "z:lang"

EXAMPLES := #load_directory("../../assets/examples")

load :: proc(t: ^testing.T, src: string, loc := #caller_location) -> (d: core.Document) {
	diags: [dynamic]core.Diag
	defer delete(diags)
	defer lang.diags_clear(&diags)
	ok := lang.parse(&d, src, &diags)
	for x in diags {
		testing.expectf(t, false, "%s at %d: %s", x.code, x.begin, x.message, loc = loc)
	}
	testing.expect(t, ok, loc = loc)
	return
}

same_expr :: proc(a, b: ^core.Document, x, y: core.Expr_Id) -> bool {
	if x == core.NONE_EXPR || y == core.NONE_EXPR {
		return x == y
	}
	p, q := a.exprs[x], b.exprs[y]
	if p.op != q.op || p.num != q.num || core.str(a, p.str) != core.str(b, q.str) {
		return false
	}
	return same_expr(a, b, p.a, q.a) && same_expr(a, b, p.b, q.b) && same_expr(a, b, p.c, q.c) && same_expr(a, b, p.next, q.next)
}

same_tree :: proc(a, b: ^core.Document, x, y: core.Node_Id) -> bool {
	p, q := a.nodes[x], b.nodes[y]
	if p.kind != q.kind || core.str(a, p.name) != core.str(b, q.name) {
		return false
	}
	i, j := p.first_prop, q.first_prop
	for i != core.NONE_PROP && j != core.NONE_PROP {
		if a.props[i].key != b.props[j].key || !same_expr(a, b, a.props[i].expr, b.props[j].expr) {
			return false
		}
		i, j = a.props[i].next, b.props[j].next
	}
	if i != core.NONE_PROP || j != core.NONE_PROP {
		return false
	}
	c, e := p.first_child, q.first_child
	for c != core.NONE_NODE && e != core.NONE_NODE {
		if !same_tree(a, b, c, e) {
			return false
		}
		c, e = a.nodes[c].next, b.nodes[e].next
	}
	return c == core.NONE_NODE && e == core.NONE_NODE
}

sound :: proc(d: ^core.Document) -> bool {
	seen := make([]bool, len(d.nodes), context.temp_allocator)
	walk :: proc(d: ^core.Document, id: core.Node_Id, seen: []bool) -> bool {
		if seen[id] {
			return false
		}
		seen[id] = true
		n := d.nodes[id]
		previous := core.NONE_NODE
		for c := n.first_child; c != core.NONE_NODE; c = d.nodes[c].next {
			if d.nodes[c].parent != id || d.nodes[c].prev != previous || !walk(d, c, seen) {
				return false
			}
			previous = c
		}
		return n.last_child == previous && n.src_begin <= n.src_end
	}
	return walk(d, core.ROOT, seen)
}

round_trip :: proc(t: ^testing.T, d: ^core.Document, loc := #caller_location) {
	text := lang.print(d)
	defer delete(text)
	again: core.Document
	defer core.doc_destroy(&again)
	diags: [dynamic]core.Diag
	defer delete(diags)
	defer lang.diags_clear(&diags)
	ok := lang.parse(&again, text, &diags)
	testing.expectf(t, ok, "printed text does not parse: %s\n%s", diags[0].message if len(diags) > 0 else "", text, loc = loc)
	testing.expectf(t, same_tree(d, &again, core.ROOT, core.ROOT), "tree changed after printing:\n%s", text, loc = loc)
	second := lang.print(&again)
	defer delete(second)
	testing.expect_value(t, second, text, loc = loc)
}

@(test)
examples_round_trip :: proc(t: ^testing.T) {
	testing.expect(t, len(EXAMPLES) >= 7)
	for f in EXAMPLES {
		d := load(t, string(f.data))
		defer core.doc_destroy(&d)
		testing.expect(t, sound(&d))
		round_trip(t, &d)
	}
}

@(test)
examples_evaluate_clean :: proc(t: ^testing.T) {
	for f in EXAMPLES {
		d := load(t, string(f.data))
		defer core.doc_destroy(&d)
		s := lang.evaluate(&d)
		defer lang.scene_free(s)
		for x in s.diags {
			testing.expectf(t, false, "%s: %s %s", f.name, x.code, x.message)
		}
		testing.expect(t, len(s.parts) > 0)
		for &p in s.parts {
			check_bounds(t, &p.tape, 9, 1e9)
		}
	}
}

@(test)
design_sample :: proc(t: ^testing.T) {
	src := `
param wall(2.4, min=1, max=6, step=0.1)
let inner(80 - 2*wall)
material shell_mat(pla_black, rough=0.6)
def boss(){ param r(3) subtract { cylinder(r=r, h=10) cylinder(r=1.25, h=12) } }
part case(mat=shell_mat) {
  subtract(k=0.4) {
    box([80, 40, 20], r=3)
    box([inner, 40 - 2*wall, 20], at=[0, 0, wall])
  }
  grid(n=[2, 2, 1], step=[68, 28, 0]) { use boss(r=3.5) }
}
part arm(mat=alu_6061, at=[0, 0, 20]) { capsule(a=[0,0,0], b=[60,0,0], r=6) }
joint shoulder(revolute, a=case, b=arm, axis=[0,0,1], at=[0,0,20], min=-90, max=90, value=30)
board main([60, 30], r=2, at=[0, 0, 4]) {
  comp U1("qfn32", value="RP2040", at=[10, 0])
  comp R1("0402", value=10k, type=r, at=[-8, 4], rot=90)
  net V33([U1.1, R1.1], w=0.3)
  trace(V33, [[-8, 4.5], [0, 4.5], [7.5, 1.75]], w=0.3, layer=top)
  via(GND, at=[2, 2])
  zone(GND, layer=bottom)
  hole(3.2, at=[-26, -11])
}
check fits(gap(case, main) > 0.3)
`
	d := load(t, src)
	defer core.doc_destroy(&d)
	round_trip(t, &d)
	s := lang.evaluate(&d)
	defer lang.scene_free(s)
	for x in s.diags {
		testing.expectf(t, x.severity != .Error, "%s", x.message)
	}
	testing.expect_value(t, len(s.parts), 3)
	testing.expect_value(t, len(s.boards[0].comps), 2)
	testing.expect_value(t, s.boards[0].comps[1].value, "10k")
	testing.expect_value(t, s.boards[0].comps[1].value_num, 10000)
}

random_expr :: proc(d: ^core.Document, depth: int) -> core.Expr_Id {
	names := [?]string{"a", "wall", "x1", "3V3", "Deep_Name", "my part", "true", "1k"}
	pick := rand.int_max(6 if depth <= 0 else 20)
	switch pick {
	case 0, 1:
		return core.num(d, f64(rand.int_max(2000) - 1000) * 0.125)
	case 2:
		wild := transmute(f64)rand.uint64()
		return core.num(d, wild if abs(wild) < 1e300 else rand.float64())
	case 3:
		return core.text(d, names[rand.int_max(len(names))])
	case 4:
		return core.ident(d, names[rand.int_max(5)])
	case 5:
		return core.add_expr(d, {op = .Bool, num = f64(rand.int_max(2))})
	case 6, 7:
		pin := core.text(d, "D+" if rand.int_max(3) == 0 else "12")
		return core.add_expr(d, {op = .Pin, str = core.intern(d, "U1"), a = pin})
	case 8, 9:
		first, last := core.NONE_EXPR, core.NONE_EXPR
		n := rand.int_max(5)
		for _ in 0 ..< n {
			e := random_expr(d, depth - 1)
			if first == core.NONE_EXPR {
				first = e
			} else {
				d.exprs[last].next = e
			}
			last = e
		}
		return core.add_expr(d, {op = .Vec, a = first, num = f64(n)})
	case 10:
		a := random_expr(d, depth - 1)
		b := random_expr(d, depth - 1)
		d.exprs[a].next = b
		return core.add_expr(d, {op = .Call, str = core.intern(d, "min"), a = a, num = 2})
	case 11:
		return core.add_expr(d, {op = .Neg, a = random_expr(d, depth - 1)})
	case 12:
		return core.add_expr(d, {op = .Not, a = random_expr(d, depth - 1)})
	case 13:
		return core.add_expr(d, {op = .Select, a = random_expr(d, depth - 1), b = random_expr(d, depth - 1), c = random_expr(d, depth - 1)})
	case 14:
		return core.add_expr(d, {op = .Index, a = random_expr(d, depth - 1), b = random_expr(d, depth - 1)})
	}
	op := core.Expr_Op(int(core.Expr_Op.Add) + rand.int_max(int(core.Expr_Op.Or) - int(core.Expr_Op.Add) + 1))
	return core.add_expr(d, {op = op, a = random_expr(d, depth - 1), b = random_expr(d, depth - 1)})
}

random_nodes :: proc(d: ^core.Document, parent: core.Node_Id, depth: int) {
	names := [4]string{"alpha", "GND", "3V3", "two words"}
	for _ in 0 ..< rand.int_max(5) {
		kind := core.Kind(2 + rand.int_max(len(core.Kind) - 2))
		info := core.KINDS[kind]
		name := ""
		if info.named {
			name = names[rand.int_max(4)]
		}
		id := core.add_node(d, parent, kind, name)
		keys: bit_set[core.Key;u128]
		for _ in 0 ..< rand.int_max(6) {
			total := len(info.fields) + len(core.UNIVERSAL)
			i := rand.int_max(total)
			key := info.fields[i].key if i < len(info.fields) else core.UNIVERSAL[i - len(info.fields)].key
			if key not_in keys {
				keys += {key}
				core.set_prop(d, id, key, random_expr(d, 3))
			}
		}
		if info.children && depth > 0 {
			random_nodes(d, id, depth - 1)
		}
	}
}

@(test)
random_trees_round_trip :: proc(t: ^testing.T) {
	for i in 0 ..< 1500 {
		rand.reset(u64(i) + 1)
		d: core.Document
		core.doc_init(&d)
		defer core.doc_destroy(&d)
		random_nodes(&d, core.ROOT, 3)
		round_trip(t, &d)
		if testing.failed(t) {
			fmt.println("seed", i + 1)
			return
		}
	}
}

@(test)
numbers_round_trip :: proc(t: ^testing.T) {
	d: core.Document
	core.doc_init(&d)
	defer core.doc_destroy(&d)
	for i in 0 ..< 60000 {
		bits := rand.uint64()
		v := transmute(f64)bits
		switch i % 4 {
		case 1:
			v = f64(i32(bits)) * 0.001
		case 2:
			v = rand.float64() * 1e-6
		case 3:
			v = f64(rand.int_max(100000)) * 0.01
		}
		if v != v || abs(v) > 1e300 {
			continue
		}
		text := lang.print_expr(&d, core.num(&d, v), context.temp_allocator)
		e, ok := lang.parse_expr(&d, text)
		if !testing.expectf(t, ok && d.exprs[e].op == .Num && d.exprs[e].num == v, "%v printed as %s", v, text) {
			return
		}
		if i % 1000 == 0 {
			free_all(context.temp_allocator)
		}
	}
}

expect_number :: proc(t: ^testing.T, src: string, want: f64, loc := #caller_location) {
	d: core.Document
	core.doc_init(&d)
	defer core.doc_destroy(&d)
	e, ok := lang.parse_expr(&d, src)
	testing.expectf(t, ok, "%s does not parse", src, loc = loc)
	v, good := lang.eval_number(&d, e)
	testing.expectf(t, good && abs(v - want) <= 1e-9 * max(1, abs(want)), "%s = %v, want %v", src, v, want, loc = loc)
}

@(test)
expressions :: proc(t: ^testing.T) {
	expect_number(t, "4.7u", 4.7e-6)
	expect_number(t, "10k", 10000)
	expect_number(t, "2.2M", 2.2e6)
	expect_number(t, "100n", 1e-7)
	expect_number(t, "15p", 15e-12)
	expect_number(t, "3m", 0.003)
	expect_number(t, "1.5G", 1.5e9)
	expect_number(t, "1e3", 1000)
	expect_number(t, "2.5E-2", 0.025)
	expect_number(t, ".5", 0.5)
	expect_number(t, "1 + 2*3", 7)
	expect_number(t, "10 - 4 - 3", 3)
	expect_number(t, "-2^2", -4)
	expect_number(t, "2^3^2", 512)
	expect_number(t, "2^-1", 0.5)
	expect_number(t, "7 % 4", 3)
	expect_number(t, "1 < 2 && 3 >= 3 ? 5 : 6", 5)
	expect_number(t, "!(1 == 1) || 0 ? 5 : 6", 6)
	expect_number(t, "[1, 2, 3][1]", 2)
	expect_number(t, "([1, 2, 3]*2 + [1, 1, 1]).z", 7)
	expect_number(t, "sin(30) + cos(90) + tan(45)", 1.5)
	expect_number(t, "asin(1) + acos(1) + atan(1)", 135)
	expect_number(t, "atan2(1, 1)", 45)
	expect_number(t, "sqrt(16) + abs(-3)", 7)
	expect_number(t, "min(4, 2, 9) + max([1, 8, 3])", 10)
	expect_number(t, "floor(1.7) + ceil(1.2) + round(1.5)", 5)
	expect_number(t, "clamp(9, 0, 5) + lerp(10, 20, 0.25)", 17.5)
	expect_number(t, "len([1, 2, 3])", 3)
	expect_number(t, "pi", 3.141592653589793)
	expect_number(t, "0.1 + 0.2", 0.30000000000000004)
	for src in ([?]string{"", "1 +", "(1", "[1, 2", "1 2", "a b", "f(", "1 ? 2", "@", "\"open"}) {
		d: core.Document
		core.doc_init(&d)
		defer core.doc_destroy(&d)
		before := len(d.exprs)
		_, ok := lang.parse_expr(&d, src)
		testing.expectf(t, !ok, "%s should not parse", src)
		testing.expect_value(t, len(d.exprs), before)
	}
}

@(test)
parse_errors :: proc(t: ^testing.T) {
	Case :: struct {
		src:  string,
		code: string,
		at:   string,
		kept: int,
	}
	cases := [?]Case {
		{"cube([1,2,3]) sphere(2)", "kind", "cube", 1},
		{"box([1,2,3], radius=2) sphere(2)", "field", "radius", 2},
		{"box([1,2,3) sphere(2)", "bracket", ")", 2},
		{"box([1,2,3]", "paren", "(", 1},
		{"part a { box(1)", "brace", "{", 2},
		{"box(1) } sphere(2)", "brace", "}", 2},
		{"box(1) // note\nsphere(2)", "comment", "// note", 2},
		{"part a { box(1, r=1, r=2) }", "duplicate", "r", 2},
		{"sphere(1.2.3) box(2)", "argument", ".3", 2},
		{"sphere(1.5xyz) box(2)", "number", "1.5xyz", 2},
		{"part a(note=\"oops) { }\nbox(2)", "string", "\"oops) { }", 2},
		{"wall = 3\nbox(2)", "assign", "wall", 1},
		{"box(1) { sphere(2) } sphere(3)", "children", "{", 2},
		{"sphere(,) box(1)", "argument", ",", 2},
		{"sphere(1, 2, 3) box(1)", "argument", "2", 2},
		{"\x01\x02 box(1)", "character", "\x01", 1},
		{"let a(1 +) box(1)", "expression", ")", 2},
		{"box size(4)", "name", "size", 1},
	}
	for c in cases {
		d: core.Document
		defer core.doc_destroy(&d)
		diags: [dynamic]core.Diag
		defer delete(diags)
		defer lang.diags_clear(&diags)
		ok := lang.parse(&d, c.src, &diags)
		testing.expectf(t, !ok && len(diags) > 0, "%s should fail", c.src)
		if len(diags) == 0 {
			continue
		}
		x := diags[0]
		for y in diags {
			testing.expectf(t, !strings.contains(y.message, "%!"), "%s: bad format: %s", c.src, y.message)
		}
		testing.expectf(t, x.code == c.code, "%s: code %s, want %s", c.src, x.code, c.code)
		testing.expectf(t, c.src[x.begin:x.end] == c.at, "%s: span '%s', want '%s'", c.src, c.src[x.begin:x.end], c.at)
		testing.expectf(t, len(d.nodes) - 2 == c.kept, "%s: kept %d nodes, want %d", c.src, len(d.nodes) - 2, c.kept)
		testing.expect(t, sound(&d))
	}
}

@(test)
brace_messages :: proc(t: ^testing.T) {
	for c in ([2][2]string{{"part a { box(1)", "this { is never closed"}, {"box(1) }", "there is no open { for this }"}}) {
		d: core.Document
		defer core.doc_destroy(&d)
		diags: [dynamic]core.Diag
		defer delete(diags)
		defer lang.diags_clear(&diags)
		testing.expect(t, !lang.parse(&d, c[0], &diags))
		testing.expect_value(t, len(diags), 1)
		testing.expect_value(t, diags[0].message, c[1])
	}
}

@(test)
suggestions :: proc(t: ^testing.T) {
	d: core.Document
	defer core.doc_destroy(&d)
	diags: [dynamic]core.Diag
	defer delete(diags)
	defer lang.diags_clear(&diags)
	lang.parse(&d, "cube(3)\ncylnder(r=3, h=2)\nbox([1, 1, 1], sise=4)", &diags)
	testing.expect_value(t, len(diags), 3)
	testing.expect(t, strings.contains(diags[0].message, "'box'"))
	testing.expect(t, strings.contains(diags[1].message, "'cylinder'"))
	testing.expect(t, strings.contains(diags[2].message, "'size'"))
}

@(test)
snippets_are_atomic :: proc(t: ^testing.T) {
	d := load(t, "part a { box(10) }")
	defer core.doc_destroy(&d)
	diags: [dynamic]core.Diag
	defer delete(diags)
	defer lang.diags_clear(&diags)
	part := d.nodes[core.ROOT].first_child
	before := lang.print(&d, context.temp_allocator)
	revision := d.revision
	first, ok := lang.parse_into(&d, part, "sphere(3) cube(2)", &diags)
	testing.expect(t, !ok && first == core.NONE_NODE && len(diags) == 1)
	testing.expect_value(t, lang.print(&d, context.temp_allocator), before)
	testing.expect_value(t, d.revision, revision)
	testing.expect(t, sound(&d))
	first, ok = lang.parse_into(&d, part, "sphere(3) cylinder(r=1, h=2)", &diags)
	testing.expect(t, ok)
	testing.expect_value(t, d.nodes[first].kind, core.Kind.Sphere)
	testing.expect_value(t, d.nodes[first].parent, part)
	testing.expect_value(t, d.nodes[d.nodes[part].last_child].kind, core.Kind.Cylinder)
	testing.expect(t, d.revision > revision)
	testing.expect(t, sound(&d))
	_, ok = lang.parse_into(&d, first, "box(1)", &diags)
	testing.expect(t, !ok)
	_, ok = lang.parse_into(&d, core.Node_Id(9999), "box(1)", &diags)
	testing.expect(t, !ok)
	_, ok = lang.parse_into(&d, core.ROOT, "  ", &diags)
	testing.expect(t, !ok)
}

@(test)
schema_is_covered :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for info, kind in core.KINDS {
		if kind == .None || kind == .Root {
			continue
		}
		strings.write_string(&b, info.word)
		if info.named {
			strings.write_string(&b, " item")
		}
		strings.write_string(&b, "(")
		for f in info.fields {
			fmt.sbprintf(&b, "%s=1, ", core.KEY_WORDS[f.key])
		}
		for f in core.UNIVERSAL {
			fmt.sbprintf(&b, "%s=2, ", core.KEY_WORDS[f.key])
		}
		strings.write_string(&b, ")")
		if info.children {
			strings.write_string(&b, " { box(1) }")
		}
		strings.write_string(&b, "\n")
		if len(info.fields) > 0 {
			strings.write_string(&b, info.word)
			strings.write_string(&b, "(")
			for i in 0 ..< len(info.fields) {
				fmt.sbprintf(&b, "%d, ", i)
			}
			strings.write_string(&b, ")\n")
		}
	}
	d := load(t, strings.to_string(b))
	defer core.doc_destroy(&d)
	for n in d.nodes[2:] {
		fields := core.KINDS[n.kind].fields
		p := n.first_prop
		for f in fields {
			if n.kind == .Box && n.parent != core.ROOT {
				break
			}
			testing.expectf(t, p != core.NONE_PROP && d.props[p].key == f.key, "%v.%v", n.kind, f.key)
			p = d.props[p].next
		}
	}
	round_trip(t, &d)
	lang.scene_free(lang.evaluate(&d))
}

@(test)
odd_names :: proc(t: ^testing.T) {
	d := load(t, `board b(20) { comp U1(0402) net 3V3([U1.1, "U1.2"]) net "+5V"([U1.D+, U1."A B", U1.D-]) trace(3V3, [[0,0],[1,1]]) trace("+5V", [[0,0],[1,0]]) }`)
	defer core.doc_destroy(&d)
	round_trip(t, &d)
	s := lang.evaluate(&d)
	defer lang.scene_free(s)
	testing.expect_value(t, len(s.diags), 0)
	b := s.boards[0]
	testing.expect_value(t, b.comps[0].footprint, "0402")
	testing.expect_value(t, b.nets[0].name, "3V3")
	testing.expect_value(t, b.nets[0].pins[1].pin, "2")
	testing.expect_value(t, b.nets[1].pins[0].pin, "D+")
	testing.expect_value(t, b.nets[1].pins[1].pin, "A B")
	testing.expect_value(t, b.nets[1].pins[2].pin, "D-")
	testing.expect_value(t, b.traces[1].net, 1)
}

survive :: proc(t: ^testing.T, src: string) {
	d: core.Document
	defer core.doc_destroy(&d)
	diags: [dynamic]core.Diag
	defer delete(diags)
	defer lang.diags_clear(&diags)
	ok := lang.parse(&d, src, &diags)
	testing.expect(t, ok == (len(diags) == 0))
	for x in diags {
		testing.expect(t, x.begin <= x.end && int(x.end) <= len(src) && x.message != "" && x.code != "")
	}
	testing.expect(t, sound(&d))
	text := lang.print(&d)
	defer delete(text)
	if ok {
		again: core.Document
		defer core.doc_destroy(&again)
		testing.expectf(t, lang.parse(&again, text, nil) && same_tree(&d, &again, core.ROOT, core.ROOT), "round trip failed for: %s", src)
	}
	s := lang.evaluate(&d)
	lang.scene_free(s)
	free_all(context.temp_allocator)
}

@(test)
truncated_sources :: proc(t: ^testing.T) {
	for f in EXAMPLES {
		if len(f.data) > 2300 {
			continue
		}
		for n := 0; n < len(f.data); n += 3 {
			survive(t, string(f.data[:n]))
		}
	}
}

@(test)
random_bytes :: proc(t: ^testing.T) {
	ALPHABET := "(){}[]=,.;:+-*/%^<>!&|?\"\\ \n#09aekxz_\x00\xff"
	buf: [160]u8
	for i in 0 ..< 20000 {
		n := rand.int_max(len(buf))
		for &c in buf[:n] {
			c = u8(rand.uint32()) if i % 3 == 0 else ALPHABET[rand.int_max(len(ALPHABET))]
		}
		survive(t, string(buf[:n]))
	}
}

@(test)
mutated_sources :: proc(t: ^testing.T) {
	junk := [?]string{"(", ")", "{", "}", "[", "]", ",", "=", "\"", "-", "1e9", " 0 ", "box(", "part x {", "use ", "for i(0, 9) {", "k=", ".", "true", "-1", "children"}
	for i in 0 ..< 4000 {
		f := EXAMPLES[i % len(EXAMPLES)]
		edited := make([dynamic]u8, 0, len(f.data) + 64)
		defer delete(edited)
		append(&edited, string(f.data))
		for _ in 0 ..= rand.int_max(4) {
			at := rand.int_max(len(edited))
			switch rand.int_max(4) {
			case 0:
				n := min(rand.int_max(40), len(edited) - at)
				remove_range(&edited, at, at + n)
			case 1:
				inject_at_elem_string(&edited, at, junk[rand.int_max(len(junk))])
			case 2:
				edited[at] = u8(rand.uint32())
			case 3:
				from := rand.int_max(len(f.data) - 30)
				inject_at_elem_string(&edited, at, string(f.data[from:from + 30]))
			}
			if len(edited) == 0 {
				append(&edited, ' ')
			}
		}
		survive(t, string(edited[:]))
	}
}

@(test)
hostile_nesting :: proc(t: ^testing.T) {
	for piece in ([?]string{"part a{", "(", "[", "let a(", "let a(-", "let a(!", "let a(1^", "let a(1+", "let a(a[", "let a(f(", "let a(1?", "let a(1?1:", "box(at=[[", "{", "\"", "/*", "def a{use a{"}) {
		src := strings.repeat(piece, 20000)
		defer delete(src)
		survive(t, src)
	}
	long := strings.concatenate({"let a(1", strings.repeat(" + 1", 5000, context.temp_allocator), ")"}, context.temp_allocator)
	d: core.Document
	defer core.doc_destroy(&d)
	testing.expect(t, !lang.parse(&d, long, nil))
}
