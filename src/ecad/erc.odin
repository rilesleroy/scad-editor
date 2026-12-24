package ecad

import "core:fmt"
import "core:strings"
import "z:core"

@(private)
Net_Use :: struct {
	pins:     int,
	parts:    int,
	resistor: bool,
	supply:   bool,
	ground:   bool,
	last:     int,
}

@(private)
find_net :: proc(b: ^core.Board_Out, name: string) -> int {
	for n, i in b.nets {
		if n.name == name {
			return i
		}
	}
	for n, i in b.nets {
		if strings.equal_fold(n.name, name) {
			return i
		}
	}
	return -1
}

@(private)
comp_pads :: proc(b: ^core.Board_Out, c: ^core.Comp_Out) -> []core.Pad {
	if c.first_pad < 0 || c.pad_count <= 0 || c.first_pad + c.pad_count > len(b.pads) {
		return nil
	}
	return b.pads[c.first_pad:c.first_pad + c.pad_count]
}

erc :: proc(b: ^core.Board_Out, allocator := context.allocator) -> []Violation {
	r: Report
	r.list = make([dynamic]Violation, 0, 16, allocator)
	uses := make([]Net_Use, len(b.nets), context.temp_allocator)
	for n, i in b.nets {
		uses[i].ground = is_ground_name(n.name)
		uses[i].supply = is_supply_name(n.name)
		uses[i].last = -1
	}
	for s in b.sources {
		a, g := find_net(b, s.a), find_net(b, s.b)
		if a >= 0 && !uses[a].ground {
			uses[a].supply = true
		}
		if a >= 0 && a == g || a < 0 && s.a != "" && strings.equal_fold(s.a, s.b) {
			report(&r, {rule = "shorted_source", message = fmt.tprintf("source %s has both ends on %s", s.name, s.a), node_a = s.node, node_b = s.node})
		}
	}
	for s, i in b.sources {
		if s.volts == 0 && s.amps != 0 {
			continue
		}
		a, g := find_net(b, s.a), find_net(b, s.b)
		for t in b.sources[:i] {
			if t.volts == 0 && t.amps != 0 {
				continue
			}
			ta, tg := find_net(b, t.a), find_net(b, t.b)
			if a >= 0 && g >= 0 && a != g && (a == ta && g == tg || a == tg && g == ta) {
				report(&r, {rule = "shorted_source", message = fmt.tprintf("sources %s and %s drive the same nets", t.name, s.name), node_a = t.node, node_b = s.node})
			}
		}
	}
	for &c, ci in b.comps {
		kind := comp_kind(&c)
		for &p in comp_pads(b, &c) {
			if p.net < 0 || p.net >= len(uses) {
				continue
			}
			u := &uses[p.net]
			u.pins += 1
			if u.last != ci {
				u.parts += 1
				u.last = ci
			}
			u.resistor ||= kind == "r"
		}
	}
	has_ground := false
	for &n, i in b.nets {
		has_ground ||= uses[i].ground
		if uses[i].pins == 0 {
			if len(n.pins) == 0 {
				report(&r, {rule = "empty_net", message = fmt.tprintf("net %s has no pins", n.name), node_a = n.node, node_b = n.node})
			}
			continue
		}
		if len(n.pins) == 1 && uses[i].parts == 1 {
			report(&r, {rule = "single_pin", message = fmt.tprintf("net %s only reaches %s.%s", n.name, n.pins[0].comp, n.pins[0].pin), node_a = n.node, node_b = n.node})
		}
	}
	active := false
	for &c in b.comps {
		pads := comp_pads(b, &c)
		if pads == nil {
			continue
		}
		kind := comp_kind(&c)
		active ||= kind == "ic" || kind == "led" || kind == "q"
		used, supplied, grounded, lonely, open := 0, false, false, false, ""
		for &p, i in pads {
			if p.net >= 0 && p.net < len(uses) {
				used += 1
				supplied ||= uses[p.net].supply
				grounded ||= uses[p.net].ground
				continue
			}
			if p.name == "" || p.name == "SHIELD" || p.name == "MP" {
				continue
			}
			twin := false
			for q, k in pads {
				twin ||= k != i && q.name == p.name && q.net >= 0
			}
			if !twin && !lonely {
				lonely = true
				open = p.name
			}
		}
		switch kind {
		case "r", "c", "l", "d", "led", "q", "sw":
			if lonely {
				report(&r, {rule = "floating_pin", message = fmt.tprintf("%s.%s is not in any net", c.name, open), at = c.at, node_a = c.node, node_b = c.node})
			}
		case "ic":
			if used == 0 {
				report(&r, {rule = "floating_pin", message = fmt.tprintf("%s has no connected pins", c.name), at = c.at, node_a = c.node, node_b = c.node})
			} else {
				if !supplied {
					report(&r, {rule = "missing_supply", message = fmt.tprintf("%s has no pin on a supply net", c.name), at = c.at, node_a = c.node, node_b = c.node})
				}
				if !grounded {
					report(&r, {rule = "missing_ground", message = fmt.tprintf("%s has no pin on a ground net", c.name), at = c.at, node_a = c.node, node_b = c.node})
				}
			}
			for &p in pads {
				if p.net < 0 && (is_supply_name(p.name) || is_ground_name(p.name)) {
					report(&r, {rule = "floating_pin", message = fmt.tprintf("%s.%s is not in any net", c.name, p.name), at = p.at, node_a = c.node, node_b = c.node})
				}
			}
		}
		if kind == "led" && used >= 2 {
			limited := false
			for &p in pads {
				if p.net >= 0 && p.net < len(uses) {
					u := &uses[p.net]
					limited ||= u.resistor && !u.supply && !u.ground
				}
			}
			for s in b.sources {
				if s.volts == 0 && s.amps != 0 {
					for &p in pads {
						limited ||= p.net >= 0 && (p.net == find_net(b, s.a) || p.net == find_net(b, s.b))
					}
				}
			}
			if !limited {
				report(&r, {rule = "led_resistor", message = fmt.tprintf("%s has no series resistor", c.name), at = c.at, node_a = c.node, node_b = c.node})
			}
		}
		if kind == "r" || kind == "c" || kind == "l" {
			v, ok := comp_value(&c)
			if !ok || !(v > 0 || kind == "r" && v == 0 && c.value != "") {
				report(&r, {rule = "missing_value", message = fmt.tprintf("%s has no usable value", c.name), at = c.at, node_a = c.node, node_b = c.node})
			}
		}
	}
	if (active || len(b.sources) > 0) && !has_ground {
		report(&r, {rule = "missing_ground", message = "the board has no net named GND", node_a = b.node, node_b = b.node})
	}
	return r.list[:]
}
