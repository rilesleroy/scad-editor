package ecad

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "z:core"

@(private)
Aperture :: struct {
	kind: u8,
	a, b: i64,
	rot:  i64,
	corner: i64,
	role: string,
}

@(private)
Plot :: struct {
	body:      strings.Builder,
	defs:      strings.Builder,
	apertures: map[Aperture]int,
	macros:    int,
	current:   int,
	dark:      bool,
	net:       string,
	pin:       string,
}

@(private)
nano :: proc "contextless" (v: f32) -> i64 {
	return i64(math.round(f64(v) * 1e6))
}

@(private)
decimal :: proc(out: ^strings.Builder, n: i64) {
	v := n
	if v < 0 {
		strings.write_byte(out, '-')
		v = -v
	}
	fmt.sbprintf(out, "%d.%06d", v / 1000000, v % 1000000)
}

@(private)
aperture_use :: proc(p: ^Plot, key: Aperture) {
	code, found := p.apertures[key]
	if !found {
		code = 10 + len(p.apertures)
		p.apertures[key] = code
		d := &p.defs
		if key.role != "" {
			fmt.sbprintf(d, "%%TA.AperFunction,%s*%%\n", key.role)
		}
		switch key.kind {
		case 'C':
			fmt.sbprintf(d, "%%ADD%dC,", code)
			decimal(d, key.a)
			strings.write_string(d, "*%\n")
		case 'R', 'O':
			fmt.sbprintf(d, "%%ADD%d%c,", code, rune(key.kind))
			decimal(d, key.a)
			strings.write_byte(d, 'X')
			decimal(d, key.b)
			strings.write_string(d, "*%\n")
		case:
			p.macros += 1
			buf: [72]core.Vec2
			corner := f32(key.corner) * 1e-6
			half := core.Vec2{f32(key.a), f32(key.b)} * 0.5e-6
			turn := f32(key.rot) * 1e-6
			n := shape_outline({u = {math.cos(turn), math.sin(turn)}, h = {max(half.x - corner, 0), max(half.y - corner, 0)}, r = corner}, 0, 0.003, false, buf[:])
			fmt.sbprintf(d, "%%AMP%d*\n4,1,%d", p.macros, n)
			for i in 0 ..= n {
				strings.write_string(d, ",\n")
				decimal(d, nano(buf[i % n].x))
				strings.write_byte(d, ',')
				decimal(d, nano(buf[i % n].y))
			}
			fmt.sbprintf(d, ",\n0*%%\n%%ADD%dP%d*%%\n", code, p.macros)
		}
		if key.role != "" {
			strings.write_string(d, "%TD*%\n")
		}
	}
	if p.current != code {
		p.current = code
		fmt.sbprintf(&p.body, "D%d*\n", code)
	}
}

@(private)
polarity :: proc(p: ^Plot, dark: bool) {
	if p.dark != dark {
		p.dark = dark
		strings.write_string(&p.body, "%LPD*%\n" if dark else "%LPC*%\n")
	}
}

@(private)
coordinate :: proc(p: ^Plot, at: core.Vec2, op: int) {
	fmt.sbprintf(&p.body, "X%dY%dD%02d*\n", nano(at.x), nano(at.y), op)
}

@(private)
gerber_text :: proc(name: string) -> string {
	out := strings.builder_make(context.temp_allocator)
	for r in name {
		switch r {
		case '%', '*', ',', '\\':
			fmt.sbprintf(&out, "\\u%04X", int(r))
		case 0 ..< 32:
			strings.write_byte(&out, '_')
		case:
			strings.write_rune(&out, r)
		}
	}
	return strings.to_string(out)
}

@(private)
object :: proc(p: ^Plot, net, pin: string) {
	if p.net == net && p.pin == pin {
		return
	}
	if p.net != "" || p.pin != "" {
		strings.write_string(&p.body, "%TD*%\n")
	}
	p.net, p.pin = net, pin
	if pin != "" {
		fmt.sbprintf(&p.body, "%%TO.P,%s*%%\n", pin)
	}
	if net != "" {
		fmt.sbprintf(&p.body, "%%TO.N,%s*%%\n", net)
	}
}

@(private)
flash_pad :: proc(p: ^Plot, pad: ^core.Pad, grow: f32, role: string) {
	size := pad.size + grow * 2
	r := pad_corner(pad)
	if r > 0 {
		r += grow
	}
	turn := pad.rot - math.round(pad.rot / math.PI) * math.PI
	key := Aperture {
		a    = nano(size.x),
		b    = nano(size.y),
		role = role,
	}
	if pad.shape == .Circle || (pad.shape == .Oval && key.a == key.b) {
		key.kind = 'C'
		key.a = min(key.a, key.b)
		key.b = 0
	} else {
		square := abs(turn) < 1e-5
		side := abs(abs(turn) - math.PI / 2) < 1e-5
		if side {
			key.a, key.b = key.b, key.a
		}
		if (square || side) && pad.shape == .Rect {
			key.kind = 'R'
		} else if (square || side) && pad.shape == .Oval {
			key.kind = 'O'
		} else {
			key.kind = 'P'
			key.corner = nano(r)
			key.rot = 0 if square || side else nano(turn)
		}
	}
	aperture_use(p, key)
	coordinate(p, pad.at, 3)
}

@(private)
net_text :: proc(b: ^core.Board_Out, net: int) -> string {
	return gerber_text(b.nets[net].name) if net >= 0 && net < len(b.nets) else "N/C"
}

Layer_Kind :: enum u8 {
	None,
	Copper,
	Mask,
	Paste,
	Silk,
	Edge,
}

parse_layer :: proc(b: ^core.Board_Out, name: string) -> (kind: Layer_Kind, layer: int) {
	last := board_layers(b) - 1
	n := name_key(name)
	side := 0
	switch n {
	case "top":
		return .Copper, 0
	case "bottom":
		return .Copper, last
	case "edge.cuts", "edge", "outline", "profile":
		return .Edge, 0
	}
	if len(n) < 3 {
		return .None, 0
	}
	if strings.has_prefix(n, "in") {
		v, end := scan_number(n, 2)
		if end > 2 && (n[end:] == "" || n[end:] == ".cu") && int(v) >= 1 && int(v) < last {
			return .Copper, int(v)
		}
		return .None, 0
	}
	if n[1] != '.' || n[0] != 'f' && n[0] != 'b' {
		return .None, 0
	}
	side = 0 if n[0] == 'f' else 1
	switch n[2:] {
	case "cu":
		return .Copper, 0 if side == 0 else last
	case "mask":
		return .Mask, side
	case "paste":
		return .Paste, side
	case "silk", "silks", "silkscreen":
		return .Silk, side
	}
	return .None, 0
}

gerber :: proc(b: ^core.Board_Out, layer: string, allocator := context.allocator) -> string {
	kind, index := parse_layer(b, layer)
	if kind == .None {
		return ""
	}
	out := strings.builder_make(allocator)
	context.allocator = context.temp_allocator
	p := Plot {
		dark    = true,
		current = -1,
	}
	p.body = strings.builder_make()
	p.defs = strings.builder_make()
	p.apertures = make(map[Aperture]int, 64)
	layers := board_layers(b)
	function, polar := "", "Positive"
	switch kind {
	case .None:
	case .Copper:
		function = fmt.tprintf("Copper,L%d,%s", index + 1, "Top" if index == 0 else "Bot" if index == layers - 1 else "Inr")
		plot_copper(b, &p, index)
	case .Mask, .Paste:
		function = fmt.tprintf("%s,%s", "Soldermask" if kind == .Mask else "Paste", "Top" if index == 0 else "Bot")
		polar = "Negative" if kind == .Mask else "Positive"
		grow := MASK_OPENING if kind == .Mask else 0
		for &pad in b.pads {
			if !pad_usable(&pad) || (!pad.through && int(pad.side) != index) || kind == .Paste && pad.through {
				continue
			}
			flash_pad(&p, &pad, grow, "")
		}
		if kind == .Mask {
			for &v in b.vias {
				if via_usable(&v) {
					aperture_use(&p, {kind = 'C', a = nano(v.d + grow * 2)})
					coordinate(&p, v.at, 3)
				}
			}
			for &h in b.holes {
				if hole_usable(&h) {
					aperture_use(&p, {kind = 'C', a = nano(h.d + grow * 2)})
					coordinate(&p, h.at, 3)
				}
			}
		}
	case .Silk:
		function = "Legend,Top" if index == 0 else "Legend,Bot"
		for s in silk_strokes(b) {
			if int(s.side) != index {
				continue
			}
			aperture_use(&p, {kind = 'C', a = nano(s.width)})
			if s.a == s.b {
				coordinate(&p, s.a, 3)
			} else {
				coordinate(&p, s.a, 2)
				coordinate(&p, s.b, 1)
			}
		}
		polarity(&p, false)
		for &pad in b.pads {
			if pad_usable(&pad) && (pad.through || int(pad.side) == index) {
				flash_pad(&p, &pad, MASK_OPENING, "")
			}
		}
	case .Edge:
		function = "Profile,NP"
		aperture_use(&p, {kind = 'C', a = 100000, role = "Profile"})
		for loop in outline_loops(b) {
			for q, i in loop {
				coordinate(&p, q, 2 if i == 0 else 1)
			}
			coordinate(&p, loop[0], 1)
		}
	}
	object(&p, "", "")
	fmt.sbprintf(&out, "%%TF.GenerationSoftware,ZCAD,ecad,1*%%\n%%TF.SameCoordinates,Original*%%\n%%TF.FileFunction,%s*%%\n%%TF.FilePolarity,%s*%%\n", function, polar)
	strings.write_string(&out, "%FSLAX46Y46*%\n%MOMM*%\n%LPD*%\nG01*\n")
	strings.write_string(&out, strings.to_string(p.defs))
	strings.write_string(&out, strings.to_string(p.body))
	strings.write_string(&out, "M02*\n")
	return strings.to_string(out)
}

@(private)
Plot_Loop :: struct {
	points: []core.Vec2,
	depth:  int,
	dark:   bool,
	box:    Rect,
	net:    int,
}

@(private)
plot_copper :: proc(b: ^core.Board_Out, p: ^Plot, layer: int) {
	outline := outline_loops(b)
	loops := make([dynamic]Plot_Loop, 0, 64)
	for &z, zi in b.zones {
		if z.layer != layer {
			continue
		}
		r := zone_region(b, zi, outline, false, 0.005)
		used := make([]bool, len(r.points))
		for start in 0 ..< len(r.points) {
			if used[start] || r.next[start] < 0 {
				continue
			}
			points := make([dynamic]core.Vec2, 0, 64)
			at := i32(start)
			for at >= 0 && !used[at] {
				used[at] = true
				q := core.Vec2{f32(r.points[at].x), f32(r.points[at].y)}
				if len(points) == 0 || nano(points[len(points) - 1].x) != nano(q.x) || nano(points[len(points) - 1].y) != nano(q.y) {
					append(&points, q)
				}
				at = r.next[at]
			}
			if len(points) < 3 || abs(loop_area(points[:])) < 1e-6 {
				continue
			}
			single := [1][]core.Vec2{points[:]}
			append(&loops, Plot_Loop{points = points[:], dark = loop_area(points[:]) > 0, box = loops_bounds(single[:]), net = z.net})
		}
	}
	for &l, i in loops {
		for o, k in loops {
			if i != k && rect_overlap(l.box, o.box) && point_in_loop(l.points[0], o.points) {
				l.depth += 1
			}
		}
	}
	slice.stable_sort_by(loops[:], proc(x, y: Plot_Loop) -> bool {return x.depth < y.depth})
	for l in loops {
		polarity(p, l.dark)
		object(p, net_text(b, l.net) if l.dark else "", "")
		strings.write_string(&p.body, "G36*\n")
		for q, i in l.points {
			coordinate(p, q, 2 if i == 0 else 1)
		}
		coordinate(p, l.points[0], 1)
		strings.write_string(&p.body, "G37*\n")
	}
	polarity(p, true)
	for &t in b.traces {
		w := trace_width(&t)
		if t.layer != layer || w <= 0 {
			continue
		}
		object(p, net_text(b, t.net), "")
		aperture_use(p, {kind = 'C', a = nano(w), role = "Conductor"})
		first := true
		for q in t.path {
			if is_finite(q) {
				coordinate(p, q, 2 if first else 1)
				first = false
			}
		}
	}
	bit := layer_bit(layer)
	for &pad in b.pads {
		if !pad_usable(&pad) || !pad_plated(&pad) || pad_layers(b, &pad) & bit == 0 {
			continue
		}
		c := b.comps[pad.comp].name if pad.comp >= 0 && pad.comp < len(b.comps) else ""
		pin := fmt.tprintf("%s,%s", gerber_text(c), gerber_text(pad.name)) if c != "" else ""
		object(p, net_text(b, pad.net), pin)
		flash_pad(p, &pad, 0, "ComponentPad" if pad.through else "SMDPad,CuDef")
	}
	for &v in b.vias {
		if via_usable(&v) {
			object(p, net_text(b, v.net), "")
			aperture_use(p, {kind = 'C', a = nano(v.d), role = "ViaPad"})
			coordinate(p, v.at, 3)
		}
	}
}

drill :: proc(b: ^core.Board_Out, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	context.allocator = context.temp_allocator
	Tool :: struct {
		size:   int,
		plated: bool,
		via:    bool,
	}
	drills := board_drills(b)
	tools := make([dynamic]Tool, 0, 16)
	key_of :: proc(d: Drill) -> Tool {
		return {max(int(math.round(d.d * 1000)), 1), d.plated, d.via}
	}
	for d in drills {
		k := key_of(d)
		if !slice.contains(tools[:], k) {
			append(&tools, k)
		}
	}
	slice.sort_by(tools[:], proc(x, y: Tool) -> bool {
		if x.plated != y.plated {
			return x.plated
		}
		if x.size != y.size {
			return x.size < y.size
		}
		return x.via && !y.via
	})
	fmt.sbprintf(&out, "M48\n; #@! TF.GenerationSoftware,ZCAD,ecad,1\n; #@! TF.FileFunction,MixedPlating,1,%d\nFMAT,2\nMETRIC,TZ\n", board_layers(b))
	for t, i in tools {
		role := "Plated,PTH,ViaDrill" if t.via else "Plated,PTH,ComponentDrill" if t.plated else "NonPlated,NPTH,ComponentDrill"
		fmt.sbprintf(&out, "; #@! TA.AperFunction,%s\nT%dC%d.%03d\n", role, i + 1, t.size / 1000, t.size % 1000)
	}
	strings.write_string(&out, "%\nG90\nG05\n")
	for t, i in tools {
		fmt.sbprintf(&out, "T%d\n", i + 1)
		for d in drills {
			if key_of(d) == t {
				strings.write_byte(&out, 'X')
				thousandths(&out, d.at.x)
				strings.write_byte(&out, 'Y')
				thousandths(&out, d.at.y)
				strings.write_byte(&out, '\n')
			}
		}
	}
	strings.write_string(&out, "M30\n")
	return strings.to_string(out)
}

@(private)
thousandths :: proc(out: ^strings.Builder, v: f32) {
	n := int(math.round(f64(v) * 1000))
	if n < 0 {
		strings.write_byte(out, '-')
		n = -n
	}
	fmt.sbprintf(out, "%d.%03d", n / 1000, n % 1000)
}
