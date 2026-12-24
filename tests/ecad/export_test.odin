package test_ecad

import "core:strconv"
import "core:strings"
import "core:testing"
import "z:core"
import "z:ecad"

Gerber_Stats :: struct {
	ok:        bool,
	problem:   string,
	flashes:   int,
	draws:     int,
	regions:   int,
	clears:    int,
	min:       [2]f64,
	max:       [2]f64,
	functions: int,
	nets:      int,
	pins:      int,
	area:      f64,
}

read_number :: proc(s: string, at: ^int) -> (int, bool) {
	begin := at^
	for at^ < len(s) && (s[at^] == '-' || s[at^] >= '0' && s[at^] <= '9') {
		at^ += 1
	}
	return strconv.parse_int(s[begin:at^], 10)
}

parse_gerber :: proc(text: string) -> (g: Gerber_Stats) {
	apertures := make(map[int]bool, 16, context.temp_allocator)
	macros := make(map[string]bool, 16, context.temp_allocator)
	g.min, g.max = max(f64), min(f64)
	bad :: proc(g: ^Gerber_Stats, why: string) -> Gerber_Stats {
		g.problem = why
		return g^
	}
	format, unit, ended, region := false, false, false, false
	dark := true
	current := -1
	pos, first: [2]f64
	contour := 0
	twice := 0.0
	i := 0
	for i < len(text) {
		if text[i] == '\n' {
			i += 1
			continue
		}
		if ended {
			return bad(&g, "data after M02")
		}
		if text[i] == '%' {
			end := strings.index_byte(text[i + 1:], '%')
			if end < 0 {
				return bad(&g, "open extended command")
			}
			cmd := text[i + 1:i + 1 + end]
			i += end + 2
			if len(cmd) < 3 || cmd[len(cmd) - 1] != '*' {
				return bad(&g, "extended command without *")
			}
			switch cmd[:2] {
			case "FS":
				format = cmd == "FSLAX46Y46*"
			case "MO":
				unit = cmd == "MOMM*"
			case "AD":
				at := 3
				code, ok := read_number(cmd, &at)
				if !ok || code < 10 || code in apertures {
					return bad(&g, "aperture code")
				}
				comma := strings.index_byte(cmd, ',')
				shape := cmd[at:comma if comma > 0 else len(cmd) - 1]
				if comma > 0 {
					for field in strings.split(cmd[comma + 1:len(cmd) - 1], "X", context.temp_allocator) {
						v, number := strconv.parse_f64(field)
						if !number || v <= 0 {
							return bad(&g, "aperture size")
						}
					}
				}
				if shape != "C" && shape != "R" && shape != "O" && !macros[shape] {
					return bad(&g, "unknown aperture template")
				}
				apertures[code] = true
			case "AM":
				star := strings.index_byte(cmd, '*')
				body, _ := strings.remove_all(cmd[star + 1:len(cmd) - 1], "\n", context.temp_allocator)
				fields := strings.split(body, ",", context.temp_allocator)
				n, _ := strconv.parse_int(fields[2])
				if fields[0] != "4" || len(fields) != 3 + 2 * (n + 1) + 1 || fields[3] != fields[len(fields) - 3] || fields[4] != fields[len(fields) - 2] {
					return bad(&g, "macro outline")
				}
				macros[cmd[2:star]] = true
			case "LP":
				dark = cmd == "LPD*"
				if !dark && cmd != "LPC*" {
					return bad(&g, "polarity")
				}
				g.clears += 0 if dark else 1
			case "TF":
				g.functions += 1 if strings.has_prefix(cmd, "TF.FileFunction,") else 0
			case "TO":
				g.nets += 1 if strings.has_prefix(cmd, "TO.N,") else 0
				g.pins += 1 if strings.has_prefix(cmd, "TO.P,") else 0
			case "TA", "TD":
			case:
				return bad(&g, "unknown extended command")
			}
			continue
		}
		end := strings.index_byte(text[i:], '*')
		if end < 0 {
			return bad(&g, "word without *")
		}
		word := text[i:i + end]
		i += end + 1
		switch {
		case word == "G01":
		case word == "G36":
			region = true
			contour = 0
			twice = 0
		case word == "G37":
			if !region || contour < 3 || pos != first {
				return bad(&g, "region is not closed")
			}
			g.area += (twice / 2 if twice > 0 else -twice / 2) * (1 if dark else -1)
			region = false
			g.regions += 1
		case word == "M02":
			ended = true
		case len(word) > 1 && word[0] == 'D':
			at := 1
			code, ok := read_number(word, &at)
			if !ok || !(code in apertures) {
				return bad(&g, "selects an undefined aperture")
			}
			current = code
		case len(word) > 1 && word[0] == 'X':
			if !format || !unit {
				return bad(&g, "coordinates before format")
			}
			at := 1
			x, okx := read_number(word, &at)
			if !okx || word[at] != 'Y' {
				return bad(&g, "x coordinate")
			}
			at += 1
			y, oky := read_number(word, &at)
			if !oky || len(word) - at != 3 || word[at] != 'D' {
				return bad(&g, "y coordinate")
			}
			next := [2]f64{f64(x) * 1e-6, f64(y) * 1e-6}
			g.min = {min(g.min.x, next.x), min(g.min.y, next.y)}
			g.max = {max(g.max.x, next.x), max(g.max.y, next.y)}
			switch word[at:] {
			case "D01":
				if region {
					contour += 1
					twice += pos.x * next.y - pos.y * next.x
				} else {
					if current < 0 {
						return bad(&g, "draw without aperture")
					}
					g.draws += 1
				}
			case "D02":
				first = next
			case "D03":
				if region || current < 0 {
					return bad(&g, "flash state")
				}
				g.flashes += 1
			case:
				return bad(&g, "operation")
			}
			pos = next
		case:
			return bad(&g, "unknown word")
		}
	}
	g.ok = ended && g.functions == 1
	if !g.ok {
		g.problem = "missing end or function"
	}
	return
}

export_board :: proc() -> core.Board_Out {
	b := board_new(40, 30)
	b.layers = 4
	b.radius = 2
	part(&b, "R1", "0402", {-5, 0}, 30)
	part(&b, "D1", "led_0603", {5, 0}, 90, .Bottom)
	part(&b, "J1", "header4", {0, 8})
	part(&b, "J2", "usbc", {-10, -8})
	v := net(&b, "V33,x", "R1.1", "J1.1")
	g := net(&b, "GND", "R1.2", "D1.1", "J1.2", "J2.GND")
	trace(&b, v, 0.3, 0, {-5, 0}, {-5.51, 8}, {-3.81, 8})
	trace(&b, v, 0.3, 1, {12, -10}, {12, 10})
	via(&b, g, {2, 2})
	via(&b, v, {12, 10})
	zone(&b, g, 1, 0.25)
	append(&b.holes, core.Hole_Out{node = 9, at = {16, 11}, d = 3.2})
	return b
}

@(test)
gerbers_parse :: proc(t: ^testing.T) {
	b := export_board()
	defer drop_board(&b)
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	read :: proc(t: ^testing.T, out: ^core.Board_Out, layer: string) -> Gerber_Stats {
		text := ecad.gerber(out, layer)
		defer delete(text)
		g := parse_gerber(text)
		testing.expectf(t, g.ok, "%s: %s", layer, g.problem)
		return g
	}
	top := read(t, out, "F.Cu")
	testing.expectf(t, top.draws == 2 && top.flashes == 2 + 4 + 12 + 4 + 2 && top.pins >= 10 && top.nets > 2, "%v", top)
	bottom := read(t, out, "B.Cu")
	testing.expectf(t, bottom.flashes == 2 + 4 + 4 + 2 && bottom.draws == 0, "%v", bottom)
	inner := read(t, out, "In1.Cu")
	want := 39.4 * 29.4
	testing.expectf(t, inner.regions > 5 && inner.clears > 0 && inner.area < want && inner.area > want * 0.9, "%v", inner)
	read(t, out, "In2.Cu")
	mask := read(t, out, "F.Mask")
	testing.expectf(t, mask.flashes == top.flashes + 2 + 1, "%v", mask)
	read(t, out, "B.Mask")
	paste := read(t, out, "F.Paste")
	testing.expect(t, paste.flashes == 14)
	silk := read(t, out, "F.Silk")
	testing.expect(t, silk.draws > 20)
	read(t, out, "B.Silkscreen")
	edge := read(t, out, "Edge.Cuts")
	testing.expectf(t, abs(edge.min.x + 20) < 1e-6 && abs(edge.max.y - 15) < 1e-6 && edge.draws > 8, "%v", edge)
	missing := ecad.gerber(out, "In3.Cu")
	testing.expect(t, missing == "")
}

@(test)
drill_file_parses :: proc(t: ^testing.T) {
	b := export_board()
	defer drop_board(&b)
	r: Rig
	out := rig(&r, b)
	defer rig_end(&r)
	text := ecad.drill(out)
	defer delete(text)
	tools := make(map[string]f64, 16, context.temp_allocator)
	plated := make(map[string]bool, 16, context.temp_allocator)
	hits := make(map[string]int, 16, context.temp_allocator)
	header, ended, next_plated := true, false, false
	current := ""
	for line, i in strings.split_lines(strings.trim_right(text, "\n"), context.temp_allocator) {
		testing.expect(t, !ended)
		switch {
		case i == 0:
			testing.expect(t, line == "M48")
		case strings.has_prefix(line, "; #@! TA.AperFunction,"):
			next_plated = strings.contains(line, ",Plated,")
		case line[0] == ';' || line == "FMAT,2" || line == "METRIC,TZ" || line == "G90" || line == "G05":
		case line == "%":
			header = false
		case line == "M30":
			ended = true
		case line[0] == 'T' && header:
			c := strings.index_byte(line, 'C')
			size, ok := strconv.parse_f64(line[c + 1:])
			testing.expect(t, ok && size > 0)
			tools[line[:c]] = size
			plated[line[:c]] = next_plated
		case line[0] == 'T':
			testing.expect(t, line in tools)
			current = line
		case line[0] == 'X':
			y := strings.index_byte(line, 'Y')
			a, oka := strconv.parse_f64(line[1:y])
			c, okc := strconv.parse_f64(line[y + 1:])
			testing.expect(t, !header && current != "" && oka && okc && abs(a) <= 20 && abs(c) <= 15)
			hits[current] += 1
		case:
			testing.expectf(t, false, "unexpected line %q", line)
		}
	}
	testing.expect(t, ended)
	by_size :: proc(tools: map[string]f64, plated: map[string]bool, hits: map[string]int, size: f64, want: bool) -> int {
		n := 0
		for name, s in tools {
			if abs(s - size) < 1e-9 && plated[name] == want {
				n += hits[name]
			}
		}
		return n
	}
	testing.expect(t, by_size(tools, plated, hits, 0.3, true) == 2)
	testing.expect(t, by_size(tools, plated, hits, 1.0, true) == 4)
	testing.expect(t, by_size(tools, plated, hits, 0.6, true) == 4)
	testing.expect(t, by_size(tools, plated, hits, 0.65, false) == 2)
	testing.expect(t, by_size(tools, plated, hits, 3.2, false) == 1)
}

parse_csv :: proc(text: string) -> [][]string {
	rows := make([dynamic][]string, context.temp_allocator)
	row := make([dynamic]string, context.temp_allocator)
	field := make([dynamic]u8, context.temp_allocator)
	quoted := false
	i := 0
	for i < len(text) {
		c := text[i]
		i += 1
		switch {
		case quoted && c == '"' && i < len(text) && text[i] == '"':
			append(&field, '"')
			i += 1
		case c == '"':
			quoted = !quoted
		case quoted:
			append(&field, c)
		case c == ',' || c == '\n':
			append(&row, strings.clone(string(field[:]), context.temp_allocator))
			clear(&field)
			if c == '\n' {
				append(&rows, row[:])
				row = make([dynamic]string, context.temp_allocator)
			}
		case:
			append(&field, c)
		}
	}
	return rows[:]
}

@(test)
bom_groups_and_quotes :: proc(t: ^testing.T) {
	b := board_new(80, 80)
	defer drop_board(&b)
	part(&b, "R10", "0402", {0, 0}, value = "10k", type = "r")
	part(&b, "R2", "0402", {3, 0}, value = "10k", type = "r")
	part(&b, "R1", "0402", {6, 0}, value = "10k", type = "r")
	part(&b, "R3", "0603", {9, 0}, value = "10k", type = "r")
	part(&b, "U1", "qfn32", {0, 9}, value = "MCU, \"rev 2\"\nlead free")
	r: Rig
	rig(&r, b)
	defer rig_end(&r)
	append(&r.scene.parts, core.Part_Out{name = "servo_b", kind = .Bought, bought = "MG996R, metal"}, core.Part_Out{name = "servo_a", kind = .Bought, bought = "MG996R, metal"}, core.Part_Out{name = "shell", kind = .Printed})
	text := ecad.bom_csv(&r.scene)
	defer delete(text)
	rows := parse_csv(text)
	testing.expectf(t, len(rows) == 5, "%d rows\n%s", len(rows), text)
	for row in rows {
		testing.expect(t, len(row) == 5)
	}
	testing.expect(t, rows[1][0] == "3" && rows[1][1] == "R1 R2 R10" && rows[1][2] == "10k" && rows[1][3] == "0402")
	testing.expect(t, rows[2][1] == "R3")
	testing.expect(t, rows[3][2] == "MCU, \"rev 2\"\nlead free")
	testing.expect(t, rows[4][0] == "2" && rows[4][1] == "servo_a servo_b" && rows[4][2] == "MG996R, metal")
}
