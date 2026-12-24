package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "z:brain"
import "z:core"
import "z:tools"

DEV_PATH :: "tests/brain/cases/dev.txt"

SCENE :: `param wall(2.4, min=1, max=10)
param gap(0.3, min=0.1, max=2)
param clearance(0.4, min=0.1, max=2)
param width(80, min=10, max=200)
part base(mat=alu_6061) { box([width, 60, 8], r=2) }
part plate(at=[0, 0, 20]) { box([60, 40, wall]) }
part lid(mat=pla_black, at=[0, 0, 60]) { box([60, 40, 3], r=1) }
part case(mat=pla_black, at=[0, 0, 44]) { box([60, 40, 24], r=3) }
part arm(at=[70, 0, 10]) { box([80, 12, 8], r=2) }
part peg(at=[0, 60, 10]) { cylinder(r=3, h=20) }
part wheel(mat=rubber, at=[-70, 0, 20]) { cylinder(r=20, h=10, rot=[90, 0, 0]) }
part bracket(at=[0, -60, 15]) { box([30, 4, 30]) box([30, 20, 4], at=[0, 8, -13]) }
part shaft(mat=steel, at=[-70, 0, 20]) { cylinder(r=2.5, h=60, rot=[90, 0, 0]) }
part cover(at=[90, 60, 10]) { box([30, 30, 3]) }
part motor(mat=steel, at=[90, -60, 20]) { cylinder(r=14, h=38) }
part camera(at=[0, 90, 20]) { box([12, 12, 12]) }
part sensor(at=[30, 90, 20]) { box([10, 20, 6]) }
part drawer(at=[-90, 80, 20]) { box([40, 30, 15]) }
part rail(at=[-90, 80, 10]) { box([60, 6, 4]) }
part axle(at=[-90, -70, 20]) { cylinder(r=2, h=50) }
joint shoulder(revolute, a=base, b=arm, axis=[0, 0, 1], at=[40, 0, 10], min=-170, max=170, value=0)
joint elbow(revolute, a=arm, b=sensor, axis=[0, 0, 1], at=[100, 0, 10], min=-170, max=170, value=0)
box([20, 20, 20], at=[150, 0, 10])
sphere(r=10, at=[150, 40, 10])
cylinder(r=8, h=20, at=[150, 80, 10])
board main([60, 40], r=2, at=[0, 0, 100]) {
  comp U1(soic8, value="NE555", type=ic, at=[0, 0])
  comp U2(sot23, value="AP2112", type=ic, at=[14, 10])
  comp R1("0402", value=10k, type=r, at=[-10, 8])
  comp C1("0402", value=100n, type=c, at=[-10, -8])
  comp J1(header4, type=conn, at=[-25, 0], rot=90)
  comp D1(led_0603, type=led, at=[14, -10])
  net GND([J1.1, U1.1, C1.2])
  net VCC([J1.2, U1.8, R1.1])
}
`

Want :: struct {
	tools: []string,
	keys:  []string,
	vals:  []string,
}

Tally :: struct {
	prompts, steps, tool_right:           int,
	direct, direct_right, direct_sure:    int,
	sure_wrong:                           int,
	keys, key_right:                      int,
	all_right:                            int,
	none, none_kept:                      int,
	design, design_kept:                  int,
	split_wrong, escalated:               int,
	called, succeeded, refused, asked:    int,
	times:                                [dynamic]f64,
}

parse_want :: proc(text: string) -> []Want {
	out := make([dynamic]Want, context.temp_allocator)
	for part in strings.split(text, "; ", context.temp_allocator) {
		w: Want
		open := strings.index_byte(part, '(')
		if open < 0 {
			w.tools = strings.split(strings.trim_space(part), "/", context.temp_allocator)
			append(&out, w)
			continue
		}
		w.tools = strings.split(strings.trim_space(part[:open]), "/", context.temp_allocator)
		inner := strings.trim_suffix(strings.trim_space(part[open + 1:]), ")")
		keys := make([dynamic]string, context.temp_allocator)
		vals := make([dynamic]string, context.temp_allocator)
		if inner != "" {
			for pair in strings.split(inner, ", ", context.temp_allocator) {
				at := strings.index_byte(pair, '=')
				if at < 0 {
					continue
				}
				append(&keys, strings.trim_space(pair[:at]))
				append(&vals, strings.trim_space(pair[at + 1:]))
			}
		}
		w.keys = keys[:]
		w.vals = vals[:]
		append(&out, w)
	}
	return out[:]
}

family :: proc(tool: string) -> string {
	switch tool {
	case "set_color":
		return "set_material"
	}
	return tool
}

value_words :: proc(v: core.Value) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch x in v {
	case f64:
		strings.write_f64(&b, x, 'g')
	case bool:
		strings.write_string(&b, x ? "true" : "false")
	case string:
		strings.write_string(&b, x)
	case []f64:
		for n, i in x {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			strings.write_f64(&b, n, 'g')
		}
	case []string:
		strings.write_string(&b, strings.join(x, " ", context.temp_allocator))
	}
	return strings.trim_prefix(strings.to_string(b), "+")
}

number_with_prefix :: proc(s: string) -> (f64, bool) {
	if v, ok := strconv.parse_f64(s); ok {
		return v, true
	}
	if len(s) < 2 {
		return 0, false
	}
	v, ok := strconv.parse_f64(s[:len(s) - 1])
	if !ok {
		return 0, false
	}
	switch s[len(s) - 1] {
	case 'p':
		return v * 1e-12, true
	case 'n':
		return v * 1e-9, true
	case 'u':
		return v * 1e-6, true
	case 'm':
		return v * 1e-3, true
	case 'k':
		return v * 1e3, true
	case 'M':
		return v * 1e6, true
	}
	return 0, false
}

same_value :: proc(want, got: string) -> bool {
	a := strings.fields(want, context.temp_allocator)
	c := strings.fields(got, context.temp_allocator)
	if len(a) != len(c) {
		if len(a) == 2 && len(c) == 3 || len(a) == 3 && len(c) == 2 {
			n := min(len(a), len(c))
			a, c = a[:n], c[:n]
		} else {
			return false
		}
	}
	for x, i in a {
		p, p_ok := number_with_prefix(x)
		q, q_ok := number_with_prefix(c[i])
		if p_ok && q_ok {
			if abs(p - q) > 1e-6 + 0.002 * max(abs(p), abs(q)) {
				return false
			}
			continue
		}
		if !strings.equal_fold(x, c[i]) {
			return false
		}
	}
	return true
}

arg_text :: proc(st: ^brain.Step, names: ..string) -> (string, bool) {
	for n in names {
		if v, ok := core.arg_get(st.args, n); ok {
			return value_words(v), true
		}
	}
	return "", false
}

scaled :: proc(st: ^brain.Step, name: string, k: f64) -> (string, bool) {
	if v, ok := core.arg_get(st.args, name); ok {
		if n, is_num := v.(f64); is_num {
			return value_words(n * k), true
		}
	}
	return "", false
}

same_node :: proc(s: ^core.Session, want, got: string) -> bool {
	a, bad_want := tools.resolve_ref(s, want, tools.EVERYTHING, core.ROOT)
	c, bad_got := tools.resolve_ref(s, got, tools.EVERYTHING, core.ROOT)
	if bad_got != "" {
		return false
	}
	if bad_want != "" {
		return s.doc.nodes[c].kind == core.kind_from_word(want)
	}
	for n := c; n != core.NONE_NODE && n != core.ROOT; n = s.doc.nodes[n].parent {
		if n == a {
			return true
		}
	}
	return false
}

lookup :: proc(run: []brain.Step, class, key: string) -> (string, bool) {
	if len(run) == 0 {
		return "", false
	}
	st := &run[0]
	switch key {
	case "template":
		return strings.trim_prefix(class, brain.TEMPLATE_PREFIX), true
	case "kind":
		return arg_text(st, "kind", "footprint")
	case "r":
		if v, ok := arg_text(st, "r", "radius"); ok {
			return v, true
		}
		return scaled(st, "diameter", 0.5)
	case "d":
		if v, ok := arg_text(st, "d", "diameter"); ok {
			return v, true
		}
		return scaled(st, "r", 2)
	case "mat":
		for &x in run {
			if v, ok := arg_text(&x, "material", "mat"); ok {
				return v, true
			}
		}
		return "", false
	case "thick":
		return arg_text(st, "thick", "thickness", "wall")
	case "to":
		return arg_text(st, "to", "name", "onto", "at")
	case "count", "n":
		if v, ok := core.arg_get(st.args, "corners"); ok {
			if on, is_bool := v.(bool); is_bool && on {
				return "4", true
			}
		}
		for name in ([]string{"count", "n"}) {
			if v, ok := core.arg_get(st.args, name); ok {
				if list, is_list := v.([]f64); is_list {
					total := 1.0
					for x in list {
						total *= max(x, 1)
					}
					return value_words(total), true
				}
				return value_words(v), true
			}
		}
		if key == "count" {
			total := 0
			for x in run {
				if x.tool == st.tool {
					total += 1
				}
			}
			return value_words(f64(total)), true
		}
		return "", false
	case "target":
		return arg_text(st, "target", "a")
	case "value":
		return arg_text(st, "value", "r")
	}
	return arg_text(st, key)
}

show_steps :: proc(b: ^brain.Brain) {
	for st in brain.steps(b) {
		fmt.printf("      %s(", st.tool)
		for a, i in st.args {
			text := value_words(a.value)
			fmt.printf("%s%s=%s", i > 0 ? ", " : "", a.name, a.name == "source" ? "..." : text)
		}
		fmt.printfln(") %s %s", st.result.ok ? "ok" : "FAILED", st.result.message)
		if !st.result.ok && st.result.json != "" {
			fmt.println("       ", st.result.json)
		}
	}
}

main :: proc() {
	path := DEV_PATH
	verbose := false
	for a in os.args[1:] {
		if a == "-v" {
			verbose = true
		} else {
			path = a
		}
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("cannot read", path)
		os.exit(1)
	}
	b: brain.Brain
	brain.init(&b, nil)
	s: core.Session
	tools.session_init(&s)
	t: Tally
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		at := strings.index(line, " => ")
		if at < 0 {
			continue
		}
		prompt := line[:at]
		wants := parse_want(line[at + 4:])
		r := tools.call(&s, "replace_source", {{"source", SCENE}})
		if !r.ok {
			fmt.eprintln("scene failed:", r.message, r.json)
			os.exit(1)
		}
		tools.result_free(r)
		picked := tools.call(&s, "select", {{"target", "plate"}})
		tools.result_free(picked)
		t.prompts += 1

		pure := time.tick_now()
		first: brain.Segment
		pieces := 0
		for text in brain.split_steps(brain.clean_dictation(prompt)) {
			g := brain.route_segment(&b, &s, text)
			if g.class[0] != '@' {
				_ = brain.fill_segment(&b, &s, &g)
			}
			if pieces == 0 {
				first = g
			}
			pieces += 1
		}
		append(&t.times, time.duration_microseconds(time.tick_since(pure)))

		brain.submit(&b, &s, prompt)
		for _ in 0 ..< 200 {
			if !brain.busy(&b) {
				break
			}
			brain.tick(&b, &s)
		}
		phase, note := brain.status(&b)
		unsure := false
		for g in b.segments {
			unsure |= !g.sure || g.class == brain.DESIGN_CLASS
		}
		if unsure {
			t.escalated += 1
		}
		if len(b.segments) != len(wants) {
			t.split_wrong += 1
		}
		bad := false
		for w, i in wants {
			t.steps += 1
			class := ""
			sure := false
			if i < len(b.segments) {
				class = b.segments[i].class
				sure = b.segments[i].sure
			}
			run := make([dynamic]brain.Step, context.temp_allocator)
			for st in brain.steps(&b) {
				if st.segment == i {
					append(&run, st)
				}
			}
			template := ""
			for k, j in w.keys {
				if k == "template" {
					template = w.vals[j]
				}
			}
			right := false
			if template != "" {
				right = class == strings.concatenate({brain.TEMPLATE_PREFIX, template}, context.temp_allocator)
			} else {
				for name in w.tools {
					right |= name == class || (len(run) > 0 && name == family(run[0].tool))
				}
			}
			if right {
				t.tool_right += 1
			}
			switch w.tools[0] {
			case brain.OTHER_CLASS:
				t.none += 1
				if right || !sure {
					t.none_kept += 1
				}
				bad |= !right && sure
				continue
			case brain.DESIGN_CLASS:
				t.design += 1
				if right || !sure {
					t.design_kept += 1
				}
				bad |= !right && sure
				continue
			}
			t.direct += 1
			t.direct_right += int(right)
			t.direct_sure += int(sure)
			t.sure_wrong += int(sure && !right)
			bad |= !right
			full := right
			for k, j in w.keys {
				t.keys += 1
				got, ok := lookup(run[:], class, k)
				good := right && ok && same_value(w.vals[j], got)
				if right && ok && !good && (k == "target" || k == "joint" || k == "name") {
					good = same_node(&s, w.vals[j], got)
				}
				if good {
					t.key_right += 1
				} else {
					full = false
					if verbose {
						fmt.printfln("    %s: want %s got %s", k, w.vals[j], got)
					}
				}
			}
			bad |= !full
			t.all_right += int(full)
			if len(run) > 0 {
				t.called += 1
				failed := false
				for st in run {
					failed |= !st.result.ok
				}
				t.refused += int(failed)
				t.succeeded += int(!failed)
				bad |= failed
			} else {
				t.asked += 1
				bad = true
			}
		}
		if verbose && bad {
			fmt.printfln("%s", line)
			for g in b.segments {
				fmt.printfln("   [%s] %s %.2f %s", g.text, g.class, g.confidence, g.sure ? "" : "unsure")
			}
			show_steps(&b)
			fmt.printfln("   %v: %s %v", phase, note, brain.choices(&b))
		}
		free_all(context.temp_allocator)
	}
	slice.sort(t.times[:])
	share :: proc(a, b: int) -> f64 {
		return b == 0 ? 0 : 100 * f64(a) / f64(b)
	}
	mean := math.sum(t.times[:]) / f64(max(len(t.times), 1))
	fmt.printfln("%s: %d prompts, %d steps", path, t.prompts, t.steps)
	if strings.has_suffix(path, "dev.txt") {
		fmt.println("This is development data. It includes the former held-out set, whose failures have been read and fixed, so these scores do not estimate accuracy on new prompts.")
	}
	fmt.printfln("tool accuracy, all steps          %5.1f%%  %d/%d", share(t.tool_right, t.steps), t.tool_right, t.steps)
	fmt.printfln("tool accuracy, direct commands    %5.1f%%  %d/%d", share(t.direct_right, t.direct), t.direct_right, t.direct)
	fmt.printfln("confident but wrong tool          %5.1f%%  %d/%d", share(t.sure_wrong, t.direct), t.sure_wrong, t.direct)
	fmt.printfln("parameter accuracy, per value     %5.1f%%  %d/%d", share(t.key_right, t.keys), t.key_right, t.keys)
	fmt.printfln("tool and every parameter right    %5.1f%%  %d/%d", share(t.all_right, t.direct), t.all_right, t.direct)
	fmt.printfln("direct steps that called a tool   %5.1f%%  %d/%d", share(t.called, t.direct), t.called, t.direct)
	fmt.printfln("direct steps that succeeded       %5.1f%%  %d/%d", share(t.succeeded, t.direct), t.succeeded, t.direct)
	fmt.printfln("direct steps the tool refused     %5.1f%%  %d/%d", share(t.refused, t.direct), t.refused, t.direct)
	fmt.printfln("direct steps that called nothing  %5.1f%%  %d/%d", share(t.asked, t.direct), t.asked, t.direct)
	fmt.printfln("out of scope declined or unsure   %5.1f%%  %d/%d", share(t.none_kept, t.none), t.none_kept, t.none)
	fmt.printfln("open design escalated or unsure   %5.1f%%  %d/%d", share(t.design_kept, t.design), t.design_kept, t.design)
	fmt.printfln("prompts escalated                 %5.1f%%  %d/%d", share(t.escalated, t.prompts), t.escalated, t.prompts)
	fmt.printfln("prompts split wrongly             %5.1f%%  %d/%d", share(t.split_wrong, t.prompts), t.split_wrong, t.prompts)
	fmt.printfln("time per prompt                   mean %.0f us, median %.0f us, p99 %.0f us, max %.0f us", mean, t.times[len(t.times) / 2], t.times[min(len(t.times) - 1, len(t.times) * 99 / 100)], t.times[len(t.times) - 1])
}
