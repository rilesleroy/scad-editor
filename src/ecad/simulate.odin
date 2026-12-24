package ecad

import "core:fmt"
import "core:math"
import "core:strings"
import "z:core"

Sim_Result :: struct {
	ok:     bool,
	error:  string,
	names:  []string,
	time:   []f64,
	values: [][]f64,
	notes:  []string,
}

THERMAL :: 0.025852
MAX_UNKNOWNS :: 400
MAX_STEPS :: 200_000
MAX_SAMPLES :: 20_000_000

@(private)
Element_Kind :: enum u8 {
	Resistor,
	Capacitor,
	Inductor,
	Voltage,
	Current,
	Diode,
	Bipolar,
	Mosfet,
}

@(private)
Element :: struct {
	kind:    Element_Kind,
	name:    string,
	a, b, c: int,
	value:   f64,
	branch:  int,
	is:      f64,
	n:       f64,
	gain:    f64,
	sign:    f64,
	freq:    f64,
	duty:    f64,
	square:  bool,
	v:       f64,
	i:       f64,
	vj:      f64,
	vk:      f64,
	quiet:   bool,
}

@(private)
Circuit :: struct {
	elements: [dynamic]Element,
	nets:     [dynamic]int,
	node_of:  []int,
	count:    int,
	nonlinear: bool,
	notes:    [dynamic]string,
	matrix_:  []f64,
	lu:       []f64,
	rhs:      []f64,
	x:        []f64,
	pivot:    []int,
	factored: bool,
}

@(private)
Mode :: enum u8 {
	Dc,
	Euler,
	Trapezoid,
}

@(private)
has_text :: proc(text: string, words: ..string) -> bool {
	t := strings.to_lower(text, context.temp_allocator)
	for w in words {
		if strings.contains(t, w) {
			return true
		}
	}
	return false
}

@(private)
circuit_node :: proc(c: ^Circuit, net: int) -> int {
	if c.node_of[net] < 0 {
		append(&c.nets, net)
		c.node_of[net] = len(c.nets)
	}
	return c.node_of[net]
}

@(private)
pad_net :: proc(pads: []core.Pad, names: ..string) -> int {
	for name in names {
		for p in pads {
			if strings.equal_fold(p.name, name) && p.net >= 0 {
				return p.net
			}
		}
	}
	return -1
}

@(private)
two_nets :: proc(pads: []core.Pad) -> (a, b: int) {
	a, b = -1, -1
	first := ""
	for p in pads {
		if p.name == "" {
			continue
		}
		if first == "" {
			first = p.name
			a = p.net
		} else if p.name != first {
			b = p.net
			break
		}
	}
	return
}

@(private)
note :: proc(c: ^Circuit, format: string, args: ..any) {
	append(&c.notes, fmt.tprintf(format, ..args))
}

@(private)
diode_model :: proc(e: ^Element, kind, text: string) {
	e.n = 1.8
	e.is = 3e-9
	if kind == "led" {
		drop := 2.0
		if has_text(text, "blue", "white") {
			drop = 3.0
		} else if has_text(text, "green") {
			drop = 2.2
		} else if has_text(text, "infrared", "ir") {
			drop = 1.25
		}
		e.n = 2
		e.is = 0.01 / math.exp(drop / (e.n * THERMAL))
	} else if has_text(text, "schottky", "ss1", "ss2", "ss3", "bat5", "1n581", "b5819", "mbr", "sk") {
		e.n = 1.05
		e.is = 5e-7
	}
}

@(private)
bipolar_or_mosfet :: proc(e: ^Element, text: string) {
	e.sign = 1
	if has_text(text, "pmos", "ao3401", "bss84", "irlml6402", "si2301", "dmp") {
		e.kind = .Mosfet
		e.sign = -1
	} else if has_text(text, "mos", "2n7002", "bss138", "ao3400", "irlml", "si2302", "irf", "dmn") {
		e.kind = .Mosfet
	} else {
		e.kind = .Bipolar
		if has_text(text, "pnp", "3906", "bc857", "bc327", "s8550", "2907") {
			e.sign = -1
		}
	}
	if e.kind == .Mosfet {
		small := has_text(text, "2n7002", "bss138", "bss84")
		e.value = 1.6 if has_text(text, "2n7002", "bss84") else 1.1
		e.gain = 0.2 if small else 20
	} else {
		e.is = 1e-14
		e.n = 1
		e.gain = 200 if has_text(text, "bc847", "bc857", "3904", "3906") else 100
	}
}

@(private)
circuit_build :: proc(b: ^core.Board_Out, c: ^Circuit) -> string {
	c.node_of = make([]int, len(b.nets))
	for &n in c.node_of {
		n = -1
	}
	grounded := false
	for n, i in b.nets {
		if n.name == "0" || strings.equal_fold(n.name, "GND") {
			c.node_of[i] = 0
			grounded = true
		}
	}
	if !grounded {
		for n, i in b.nets {
			if is_ground_name(n.name) {
				c.node_of[i] = 0
				grounded = true
				break
			}
		}
	}
	if !grounded {
		return "the circuit needs a ground net named GND or 0"
	}
	for s in b.sources {
		a, g := find_net(b, s.a), find_net(b, s.b)
		if a < 0 || g < 0 {
			return fmt.tprintf("source %s uses net %s, which does not exist", s.name, s.a if a < 0 else s.b)
		}
		na, nb := circuit_node(c, a), circuit_node(c, g)
		current := s.volts == 0 && s.amps != 0
		if na == nb {
			if current {
				continue
			}
			return fmt.tprintf("source %s is shorted: both ends are on %s", s.name, b.nets[a].name)
		}
		e := Element {
			kind   = .Current if current else .Voltage,
			name   = s.name if s.name != "" else "source",
			a      = na,
			b      = nb,
			value  = s.amps if current else s.volts,
			freq   = max(s.freq, 0),
			duty   = clamp(s.duty, 0, 1),
			square = s.has_duty,
		}
		if !(abs(e.value) < 1e9) || !(e.freq < 1e15) {
			return fmt.tprintf("source %s has an unusable value", s.name)
		}
		append(&c.elements, e)
	}
	open := 0
	open_names := strings.builder_make()
	for &comp in b.comps {
		pads := comp_pads(b, &comp)
		kind := comp_kind(&comp)
		text := strings.concatenate({comp.spice, " ", comp.value})
		switch kind {
		case "r", "c", "l":
			a, g := two_nets(pads)
			if a < 0 || g < 0 {
				note(c, "%s is skipped because a pin is not in any net", comp.name)
				continue
			}
			v, ok := comp_value(&comp)
			if !ok || !(v >= 0) || v > 1e15 || v == 0 && kind != "r" {
				return fmt.tprintf("%s needs a value", comp.name)
			}
			if c.node_of[a] >= 0 && c.node_of[a] == c.node_of[g] || a == g {
				continue
			}
			e := Element {
				name  = comp.name,
				a     = circuit_node(c, a),
				b     = circuit_node(c, g),
				value = v,
			}
			e.kind = .Resistor if kind == "r" else .Capacitor if kind == "c" else .Inductor
			if kind == "r" {
				e.value = max(v, 1e-4)
			}
			append(&c.elements, e)
		case "d", "led":
			k, a := two_nets(pads)
			if a < 0 || k < 0 {
				note(c, "%s is skipped because a pin is not in any net", comp.name)
				continue
			}
			if a == k {
				continue
			}
			e := Element {
				kind = .Diode,
				name = comp.name,
				a    = circuit_node(c, a),
				b    = circuit_node(c, k),
			}
			diode_model(&e, kind, text)
			c.nonlinear = true
			append(&c.elements, e)
		case "q":
			e := Element {
				name = comp.name,
			}
			bipolar_or_mosfet(&e, text)
			base := pad_net(pads, "B", "G", "1")
			low := pad_net(pads, "E", "S", "2")
			high := pad_net(pads, "C", "D", "3", "4")
			if base < 0 || low < 0 || high < 0 {
				note(c, "%s is skipped because a pin is not in any net", comp.name)
				continue
			}
			e.a, e.b, e.c = circuit_node(c, base), circuit_node(c, high), circuit_node(c, low)
			c.nonlinear = true
			append(&c.elements, e)
		case "sw":
			a, g := two_nets(pads)
			closed := has_text(comp.value, "closed", "on", "pressed")
			note(c, "switch %s is %s", comp.name, "closed" if closed else "open")
			if closed && a >= 0 && g >= 0 && a != g {
				append(&c.elements, Element{kind = .Resistor, name = comp.name, a = circuit_node(c, a), b = circuit_node(c, g), value = 0.01, quiet = true})
			}
		case:
			loaded := false
			if comp.power > 0 && pads != nil {
				loaded = power_load(b, c, &comp, pads)
			}
			if !loaded && kind == "ic" {
				if open > 0 {
					strings.write_string(&open_names, ", ")
				}
				strings.write_string(&open_names, comp.name)
				open += 1
			}
		}
	}
	if open > 0 {
		note(c, "treated as open circuits: %s", strings.to_string(open_names))
	}
	if len(c.elements) == 0 {
		return "there is nothing to simulate: add a source and parts with values"
	}
	c.count = len(c.nets) + 1
	for &e in c.elements {
		if e.kind == .Voltage || e.kind == .Inductor {
			e.branch = c.count - 1
			c.count += 1
		}
	}
	if c.count - 1 > MAX_UNKNOWNS {
		return fmt.tprintf("the circuit has %d unknowns; the simulator handles up to %d", c.count - 1, MAX_UNKNOWNS)
	}
	tree := forest_make(len(c.nets) + 1)
	for e in c.elements {
		if e.kind == .Voltage && !forest_join(&tree, i32(e.a), i32(e.b)) {
			return fmt.tprintf("source %s forms a loop with other voltage sources", e.name)
		}
	}
	return ""
}

@(private)
power_load :: proc(b: ^core.Board_Out, c: ^Circuit, comp: ^core.Comp_Out, pads: []core.Pad) -> bool {
	supply := -1
	volts := 0.0
	ground := false
	for p in pads {
		if p.net < 0 {
			continue
		}
		if c.node_of[p.net] == 0 {
			ground = true
			continue
		}
		v := 0.0
		for s in b.sources {
			if s.freq == 0 && s.volts > 0 && find_net(b, s.a) == p.net {
				v = s.volts
			}
		}
		if v == 0 {
			v, _ = supply_from_name(b.nets[p.net].name)
		}
		if v > 0 && (supply < 0 || v < volts) {
			supply = p.net
			volts = v
		}
	}
	if supply < 0 || !ground {
		return false
	}
	watts := f64(comp.power)
	note(c, "%s is a %.4g W load on %s, modelled as %.4g ohm at %.3g V; its other pins are open", comp.name, watts, b.nets[supply].name, volts * volts / watts, volts)
	append(&c.elements, Element{kind = .Resistor, name = comp.name, a = circuit_node(c, supply), b = 0, value = max(volts * volts / watts, 1e-4)})
	return true
}

@(private)
floating_nets :: proc(b: ^core.Board_Out, c: ^Circuit, transient: bool) -> string {
	tree := forest_make(len(c.nets) + 1)
	for e in c.elements {
		switch e.kind {
		case .Resistor, .Inductor, .Voltage, .Diode:
			forest_join(&tree, i32(e.a), i32(e.b))
		case .Capacitor:
			if transient {
				forest_join(&tree, i32(e.a), i32(e.b))
			}
		case .Current:
		case .Bipolar:
			forest_join(&tree, i32(e.a), i32(e.b))
			forest_join(&tree, i32(e.a), i32(e.c))
		case .Mosfet:
			forest_join(&tree, i32(e.b), i32(e.c))
		}
	}
	out := strings.builder_make()
	count := 0
	for net, i in c.nets {
		if forest_find(&tree, i32(i + 1)) != forest_find(&tree, 0) {
			if count > 0 && count < 8 {
				strings.write_string(&out, ", ")
			}
			if count < 8 {
				strings.write_string(&out, b.nets[net].name)
			}
			count += 1
		}
	}
	if count == 0 {
		return ""
	}
	return fmt.tprintf("%s: no %spath to ground; connect a source, resistor or wire", strings.to_string(out), "" if transient else "DC ")
}

@(private)
source_value :: proc(e: ^Element, t: f64) -> f64 {
	if e.square && e.freq > 0 {
		phase := t * e.freq
		phase -= math.floor(phase + 1e-9)
		return e.value if phase < e.duty - 1e-9 else 0
	}
	if e.square {
		return e.value * e.duty
	}
	if e.freq > 0 {
		return e.value * math.sin(math.TAU * e.freq * t)
	}
	return e.value
}

@(private)
stamp :: #force_inline proc(c: ^Circuit, row, col: int, v: f64) {
	if row > 0 && col > 0 {
		c.matrix_[(row - 1) * (c.count - 1) + col - 1] += v
	}
}

@(private)
inject :: #force_inline proc(c: ^Circuit, row: int, v: f64) {
	if row > 0 {
		c.rhs[row - 1] += v
	}
}

@(private)
conduct :: proc(c: ^Circuit, a, b: int, g: f64) {
	stamp(c, a, a, g)
	stamp(c, b, b, g)
	stamp(c, a, b, -g)
	stamp(c, b, a, -g)
}

@(private)
voltage_at :: #force_inline proc(c: ^Circuit, node: int) -> f64 {
	return c.x[node - 1] if node > 0 else 0
}

@(private)
limit_junction :: proc(new, old, nvt, critical: f64) -> f64 {
	if new > critical && abs(new - old) > 2 * nvt {
		if old > 0 {
			a := 1 + (new - old) / nvt
			return old + nvt * math.ln(a) if a > 0 else critical
		}
		return nvt * math.ln(max(new / nvt, 1e-12))
	}
	return new
}

@(private)
junction :: proc(is, nvt, v: f64) -> (i, g: f64) {
	x := v / nvt
	if x > 80 {
		e := math.exp(f64(80))
		return is * (e * (1 + x - 80) - 1), is * e / nvt
	}
	e := math.exp(max(x, -60))
	return is * (e - 1), is * e / nvt + 1e-12
}

@(private)
load_circuit :: proc(c: ^Circuit, mode: Mode, t, h, scale, gmin: f64, matrix_too: bool) -> (limited: bool) {
	if matrix_too {
		for &v in c.matrix_ {
			v = 0
		}
	}
	for &v in c.rhs {
		v = 0
	}
	if matrix_too && gmin > 0 {
		for i in 1 ..= len(c.nets) {
			stamp(c, i, i, gmin)
		}
	}
	for &e in c.elements {
		switch e.kind {
		case .Resistor:
			if matrix_too {
				conduct(c, e.a, e.b, 1 / e.value)
			}
		case .Capacitor:
			if mode == .Dc {
				continue
			}
			g := e.value / h
			ieq := g * e.v
			if mode == .Trapezoid {
				g *= 2
				ieq = g * e.v + e.i
			}
			if matrix_too {
				conduct(c, e.a, e.b, g)
			}
			inject(c, e.a, ieq)
			inject(c, e.b, -ieq)
		case .Inductor:
			k := e.branch + 1
			if matrix_too {
				stamp(c, e.a, k, 1)
				stamp(c, e.b, k, -1)
				stamp(c, k, e.a, 1)
				stamp(c, k, e.b, -1)
			}
			if mode == .Dc {
				if matrix_too {
					stamp(c, k, k, -1e-6)
				}
				continue
			}
			r := e.value / h * (2 if mode == .Trapezoid else 1)
			if matrix_too {
				stamp(c, k, k, -r)
			}
			inject(c, k, -r * e.i - (e.v if mode == .Trapezoid else 0))
		case .Voltage:
			k := e.branch + 1
			if matrix_too {
				stamp(c, e.a, k, 1)
				stamp(c, e.b, k, -1)
				stamp(c, k, e.a, 1)
				stamp(c, k, e.b, -1)
			}
			inject(c, k, source_value(&e, t) * scale)
		case .Current:
			i := source_value(&e, t) * scale
			inject(c, e.a, i)
			inject(c, e.b, -i)
		case .Diode:
			nvt := e.n * THERMAL
			critical := nvt * math.ln(nvt / (math.SQRT_TWO * e.is))
			want := voltage_at(c, e.a) - voltage_at(c, e.b)
			v := limit_junction(want, e.vj, nvt, critical)
			limited ||= abs(v - want) > 1e-9
			e.vj = v
			i, g := junction(e.is, nvt, v)
			conduct(c, e.a, e.b, g)
			ieq := i - g * v
			inject(c, e.a, -ieq)
			inject(c, e.b, ieq)
		case .Bipolar:
			nvt := e.n * THERMAL
			critical := nvt * math.ln(nvt / (math.SQRT_TWO * e.is))
			want_be := e.sign * (voltage_at(c, e.a) - voltage_at(c, e.c))
			want_bc := e.sign * (voltage_at(c, e.a) - voltage_at(c, e.b))
			vbe := limit_junction(want_be, e.vj, nvt, critical)
			vbc := limit_junction(want_bc, e.vk, nvt, critical)
			limited ||= abs(vbe - want_be) > 1e-9 || abs(vbc - want_bc) > 1e-9
			e.vj, e.vk = vbe, vbc
			forward, gf := junction(e.is, nvt, vbe)
			reverse, gr := junction(e.is, nvt, vbc)
			ic := forward - reverse * 2
			ib := forward / e.gain + reverse
			dic_be, dic_bc := gf, -2 * gr
			dib_be, dib_bc := gf / e.gain, gr
			ic0 := ic - dic_be * vbe - dic_bc * vbc
			ib0 := ib - dib_be * vbe - dib_bc * vbc
			nb, nc, ne := e.a, e.b, e.c
			stamp(c, nc, nb, dic_be + dic_bc)
			stamp(c, nc, ne, -dic_be)
			stamp(c, nc, nc, -dic_bc)
			stamp(c, nb, nb, dib_be + dib_bc)
			stamp(c, nb, ne, -dib_be)
			stamp(c, nb, nc, -dib_bc)
			stamp(c, ne, nb, -(dic_be + dic_bc + dib_be + dib_bc))
			stamp(c, ne, ne, dic_be + dib_be)
			stamp(c, ne, nc, dic_bc + dib_bc)
			inject(c, nc, -e.sign * ic0)
			inject(c, nb, -e.sign * ib0)
			inject(c, ne, e.sign * (ic0 + ib0))
			e.i = e.sign * ic
		case .Mosfet:
			drain, source := e.b, e.c
			if e.sign * (voltage_at(c, drain) - voltage_at(c, source)) < 0 {
				drain, source = source, drain
			}
			vgs := e.sign * (voltage_at(c, e.a) - voltage_at(c, source))
			vds := e.sign * (voltage_at(c, drain) - voltage_at(c, source))
			limited_vgs := clamp(vgs, e.vj - 1, e.vj + 1)
			limited ||= abs(limited_vgs - vgs) > 1e-9
			vgs = limited_vgs
			e.vj = vgs
			over := vgs - e.value
			lambda :: 0.01
			i, gm, gds: f64
			if over <= 0 {
				gds = 1e-10
				i = gds * vds
			} else if vds < over {
				f := 1 + lambda * vds
				i = e.gain * (over * vds - vds * vds / 2) * f
				gm = e.gain * vds * f
				gds = e.gain * (over - vds) * f + e.gain * (over * vds - vds * vds / 2) * lambda + 1e-10
			} else {
				f := 1 + lambda * vds
				i = e.gain / 2 * over * over * f
				gm = e.gain * over * f
				gds = e.gain / 2 * over * over * lambda + 1e-10
			}
			conduct(c, drain, source, gds)
			stamp(c, drain, e.a, gm)
			stamp(c, drain, source, -gm)
			stamp(c, source, e.a, -gm)
			stamp(c, source, source, gm)
			i0 := e.sign * (i - gm * vgs - gds * vds)
			inject(c, drain, -i0)
			inject(c, source, i0)
			e.i = e.sign * i
		}
	}
	return
}

@(private)
factor :: proc(c: ^Circuit) -> int #no_bounds_check {
	n := c.count - 1
	a := c.lu
	copy(a, c.matrix_)
	for k in 0 ..< n {
		p := k
		best := abs(a[k * n + k])
		for i in k + 1 ..< n {
			v := abs(a[i * n + k])
			if v > best {
				best = v
				p = i
			}
		}
		if !(best > 1e-18) {
			return k
		}
		c.pivot[k] = p
		if p != k {
			for j in 0 ..< n {
				a[k * n + j], a[p * n + j] = a[p * n + j], a[k * n + j]
			}
		}
		inv := 1 / a[k * n + k]
		top := a[k * n:(k + 1) * n]
		for i in k + 1 ..< n {
			f := a[i * n + k]
			if f == 0 {
				continue
			}
			f *= inv
			a[i * n + k] = f
			row := a[i * n:(i + 1) * n]
			for j in k + 1 ..< n {
				row[j] -= f * top[j]
			}
		}
	}
	return -1
}

@(private)
back_solve :: proc(c: ^Circuit, b: []f64) #no_bounds_check {
	n := c.count - 1
	a := c.lu
	for k in 0 ..< n {
		p := c.pivot[k]
		b[k], b[p] = b[p], b[k]
	}
	for i in 1 ..< n {
		s := b[i]
		for j in 0 ..< i {
			s -= a[i * n + j] * b[j]
		}
		b[i] = s
	}
	for i := n - 1; i >= 0; i -= 1 {
		s := b[i]
		for j in i + 1 ..< n {
			s -= a[i * n + j] * b[j]
		}
		b[i] = s / a[i * n + i]
	}
}

@(private)
Solve_Status :: enum u8 {
	Ok,
	Singular,
	Diverged,
}

@(private)
newton :: proc(c: ^Circuit, mode: Mode, t, h, scale, gmin: f64) -> Solve_Status {
	n := c.count - 1
	rounds := 150 if c.nonlinear else 1
	for _ in 0 ..< rounds {
		fresh := c.nonlinear || !c.factored
		limited := load_circuit(c, mode, t, h, scale, gmin, fresh)
		if fresh {
			if factor(c) >= 0 {
				return .Singular
			}
			c.factored = true
		}
		back_solve(c, c.rhs)
		change := 0.0
		for i in 0 ..< n {
			d := abs(c.rhs[i] - c.x[i])
			if !(d < 1e30) {
				return .Diverged
			}
			change = max(change, d / (1e-7 + 1e-6 * max(abs(c.rhs[i]), abs(c.x[i]))))
			c.x[i] = c.rhs[i]
		}
		if !c.nonlinear || !limited && change < 1 {
			return .Ok
		}
	}
	return .Diverged
}

@(private)
operating_point :: proc(c: ^Circuit, t: f64) -> Solve_Status {
	c.factored = false
	status := newton(c, .Dc, t, 1, 1, 0)
	if status != .Diverged {
		return status
	}
	reset :: proc(c: ^Circuit) {
		for &v in c.x {
			v = 0
		}
		for &e in c.elements {
			e.vj, e.vk = 0, 0
		}
	}
	reset(c)
	status = .Ok
	for g := 1e-2; g > 1e-13; g *= 0.1 {
		status = newton(c, .Dc, t, 1, 1, g)
		if status != .Ok {
			break
		}
	}
	if status == .Ok {
		status = newton(c, .Dc, t, 1, 1, 0)
	}
	if status == .Ok {
		return status
	}
	reset(c)
	for k in 1 ..= 50 {
		status = newton(c, .Dc, t, 1, f64(k) / 50, 1e-12)
		if status != .Ok {
			return status
		}
	}
	return status
}

@(private)
circuit_ready :: proc(c: ^Circuit) {
	n := c.count - 1
	c.matrix_ = make([]f64, n * n)
	c.lu = make([]f64, n * n)
	c.rhs = make([]f64, n)
	c.x = make([]f64, n)
	c.pivot = make([]int, n)
}

@(private)
reported :: proc(e: ^Element) -> bool {
	return !e.quiet && (e.kind == .Voltage || e.kind == .Inductor || e.kind == .Diode || e.kind == .Bipolar || e.kind == .Mosfet || e.kind == .Resistor)
}

@(private)
element_current :: proc(c: ^Circuit, e: ^Element) -> f64 {
	#partial switch e.kind {
	case .Voltage:
		return -c.x[e.branch]
	case .Inductor:
		return c.x[e.branch]
	case .Diode:
		i, _ := junction(e.is, e.n * THERMAL, voltage_at(c, e.a) - voltage_at(c, e.b))
		return i
	case .Resistor:
		return (voltage_at(c, e.a) - voltage_at(c, e.b)) / e.value
	}
	return e.i
}

@(private)
failure :: proc(text: string, notes: []string, allocator := context.allocator) -> (r: Sim_Result) {
	r.error = strings.clone(text, allocator)
	r.notes = clone_strings(notes, allocator)
	return
}

@(private)
clone_strings :: proc(list: []string, allocator := context.allocator) -> []string {
	out := make([]string, len(list), allocator)
	for s, i in list {
		out[i] = strings.clone(s, allocator)
	}
	return out
}

@(private)
status_text :: proc(b: ^core.Board_Out, c: ^Circuit, s: Solve_Status) -> string {
	if s == .Singular {
		return "the circuit has no unique solution: look for shorted sources or nets without a path to ground"
	}
	return "the simulation did not converge; check the values and polarities"
}

@(private)
result_names :: proc(b: ^core.Board_Out, c: ^Circuit, allocator := context.allocator) -> []string {
	out := make([dynamic]string, 0, len(c.nets) + len(c.elements) + 1, allocator)
	for net in c.nets {
		append(&out, strings.clone(b.nets[net].name, allocator))
	}
	for &e in c.elements {
		if reported(&e) {
			append(&out, fmt.aprintf("I(%s)", e.name, allocator = allocator))
		}
	}
	return out[:]
}

@(private)
record :: proc(c: ^Circuit, values: [][]f64, at: int) {
	k := 0
	for _ in c.nets {
		values[k][at] = c.x[k]
		k += 1
	}
	for &e in c.elements {
		if reported(&e) {
			values[k][at] = element_current(c, &e)
			k += 1
		}
	}
}

@(private)
circuit_make :: proc() -> (c: Circuit) {
	c.elements = make([dynamic]Element, 0, 64)
	c.nets = make([dynamic]int, 0, 64)
	c.notes = make([dynamic]string, 0, 8)
	return
}

simulate_dc :: proc(b: ^core.Board_Out, allocator := context.allocator) -> Sim_Result {
	context.allocator = context.temp_allocator
	c := circuit_make()
	if problem := circuit_build(b, &c); problem != "" {
		return failure(problem, c.notes[:], allocator)
	}
	if problem := floating_nets(b, &c, false); problem != "" {
		return failure(problem, c.notes[:], allocator)
	}
	circuit_ready(&c)
	if status := operating_point(&c, 0); status != .Ok {
		return failure(status_text(b, &c, status), c.notes[:], allocator)
	}
	r: Sim_Result
	r.ok = true
	r.names = result_names(b, &c, allocator)
	r.time = make([]f64, 1, allocator)
	r.values = make([][]f64, len(r.names), allocator)
	for &v in r.values {
		v = make([]f64, 1, allocator)
	}
	record(&c, r.values, 0)
	r.notes = clone_strings(c.notes[:], allocator)
	return r
}

@(private)
accept_step :: proc(c: ^Circuit, mode: Mode, h: f64) {
	for &e in c.elements {
		#partial switch e.kind {
		case .Capacitor:
			v := voltage_at(c, e.a) - voltage_at(c, e.b)
			if mode == .Trapezoid {
				e.i = 2 * e.value / h * (v - e.v) - e.i
			} else {
				e.i = e.value / h * (v - e.v)
			}
			e.v = v
		case .Inductor:
			e.v = voltage_at(c, e.a) - voltage_at(c, e.b)
			e.i = c.x[e.branch]
		}
	}
}

simulate_tran :: proc(b: ^core.Board_Out, stop, step: f64, allocator := context.allocator) -> Sim_Result {
	context.allocator = context.temp_allocator
	c := circuit_make()
	if !(stop > 0) || !(stop < 1e9) {
		return failure("the stop time must be positive", nil, allocator)
	}
	h := step if step > 0 && step <= stop else stop / 1000
	if stop / h > MAX_STEPS {
		return failure(fmt.tprintf("too many steps; use a step of at least %.3g s", stop / MAX_STEPS), nil, allocator)
	}
	if problem := circuit_build(b, &c); problem != "" {
		return failure(problem, c.notes[:], allocator)
	}
	if problem := floating_nets(b, &c, true); problem != "" {
		return failure(problem, c.notes[:], allocator)
	}
	note(&c, "starts with capacitors discharged and inductors at zero current")
	circuit_ready(&c)
	count := int(math.floor(stop / h + 1e-6)) + 1
	r: Sim_Result
	names := result_names(b, &c)
	if count * len(names) > MAX_SAMPLES {
		return failure("too many samples; use a larger step or a shorter time", c.notes[:], allocator)
	}
	time := make([]f64, count, allocator)
	values := make([][]f64, len(names), allocator)
	for &v in values {
		v = make([]f64, count, allocator)
	}
	drop :: proc(time: []f64, values: [][]f64, allocator := context.allocator) {
		for v in values {
			delete(v, allocator)
		}
		delete(values, allocator)
		delete(time, allocator)
	}
	status := newton(&c, .Euler, 0, h * 1e-6, 1, 0)
	if status == .Diverged {
		for &v in c.x {
			v = 0
		}
		for k in 1 ..= 50 {
			status = newton(&c, .Euler, 0, h * 1e-6, f64(k) / 50, 0)
			if status != .Ok {
				break
			}
		}
	}
	if status != .Ok {
		drop(time, values, allocator)
		return failure(status_text(b, &c, status), c.notes[:], allocator)
	}
	record(&c, values, 0)
	c.factored = false
	last := Mode.Dc
	save_x := make([]f64, len(c.x))
	saved := make([]Element, len(c.elements))
	jumped := true
	for k in 1 ..< count {
		t := f64(k) * h
		time[k] = t
		jump := false
		for &e in c.elements {
			if e.square && e.freq > 0 && (e.kind == .Voltage || e.kind == .Current) {
				jump ||= source_value(&e, t) != source_value(&e, t - h)
			}
		}
		mode := Mode.Euler if jump || jumped else Mode.Trapezoid
		jumped = jump
		if mode != last {
			c.factored = false
			last = mode
		}
		copy(save_x, c.x)
		copy(saved, c.elements[:])
		status = newton(&c, mode, t, h, 1, 0)
		if status == .Ok {
			accept_step(&c, mode, h)
			record(&c, values, k)
			continue
		}
		parts := 1
		for status != .Ok && parts < 1024 {
			parts *= 8
			copy(c.x, save_x)
			copy(c.elements[:], saved)
			small := h / f64(parts)
			for p in 1 ..= parts {
				c.factored = false
				status = newton(&c, .Euler, t - h + small * f64(p), small, 1, 0)
				if status != .Ok {
					break
				}
				accept_step(&c, .Euler, small)
			}
		}
		c.factored = false
		if status != .Ok {
			text := fmt.tprintf("%s (at %.4g s)", status_text(b, &c, status), t)
			drop(time, values, allocator)
			return failure(text, c.notes[:], allocator)
		}
		jumped = true
		record(&c, values, k)
	}
	r.ok = true
	r.names = clone_strings(names, allocator)
	r.time = time
	r.values = values
	r.notes = clone_strings(c.notes[:], allocator)
	return r
}
