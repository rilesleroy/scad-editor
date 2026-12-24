package brain

import "core:fmt"
import "core:strings"
import "z:core"
import "z:tools"

LANGUAGE_NOTES :: `You are the designer inside ZCAD, a CAD program for robots and circuit boards. You change the model only by calling tools.

Units are millimetres and degrees. z is up, x is right, y is back. Primitives are centred on their position.

Work this way:
- For something new, write source and call insert_source once per coherent group of parts. For a small edit, use the specific tool.
- Keep numbers consistent: parts that mate share a position or a parameter. Leave 0.2 to 0.4 mm between moving or fitted parts.
- Give every separate body its own part with a material, and connect moving parts with joints.
- After building, call run_checks or measure when a fit matters. If a tool returns an error, read it, fix the cause and try again.
- When the request leaves a choice open, choose a sensible size and say what you chose.
- Finish with one or two plain sentences about what you built. No headings, no lists.

Language: kind [name] [(args)] [{ children }]. Args are positional in the listed order or key=value. Whitespace separates statements. There are no comments.

param wall(2.4, min=1, max=6, step=0.1)
let inner(80 - 2*wall)
def boss { param r(3) subtract { cylinder(r=r, h=10) cylinder(r=1.25, h=12) } }
part case(mat=pla_black, at=[0, 0, 10]) {
  subtract(k=0.4) {
    box([80, 40, 20], r=3)
    box([inner, 40 - 2*wall, 20], at=[0, 0, wall])
  }
  grid(n=[2, 2, 1], step=[68, 28, 0]) { use boss(r=3.5) }
}
part arm(mat=alu_6061, at=[0, 0, 30]) { capsule(a=[0, 0, 0], b=[60, 0, 0], r=6) }
joint shoulder(revolute, a=case, b=arm, axis=[0, 0, 1], at=[0, 0, 30], min=-90, max=90, value=30)
board main([60, 30], r=2, at=[0, 0, 4]) {
  comp U1(qfn32, value="RP2040", type=ic, at=[10, 0])
  comp R1("0402", value=10k, type=r, at=[-8, 4], rot=90)
  net V33([U1.1, R1.1], w=0.3)
  zone(GND, layer=bottom)
  hole(3.2, at=[-26, -11])
}
check fits(gap(case, arm) > 0.3)

- subtract is the first child minus the rest. k on a boolean is a blend radius. union, group and part join their children.
- scale, then rot, then at. rot is a number about z or [x, y, z]. at, rot, scale, mat and note work on every shape.
- 2D shapes must be inside extrude, revolve or board.
- Joint positions and part positions are in world coordinates at rest.
- Numbers accept 4.7u, 10k, 100n. Expressions: + - * / % ^, comparisons, && || !, c ? a : b, v[i], v.x, sin cos tan sqrt abs min max floor ceil round (degrees).
- Queries, only inside check: gap overlap volume mass size_x size_y size_z area drc_errors voltage.
- A for loop: for i(0, 3) { box([4, 4, 4], at=[i*10, 0, 0]) }

Kinds and their arguments, * is required:
`

write_schema :: proc(b: ^strings.Builder) {
	for info in core.KINDS {
		if info.kind == .None || info.kind == .Root {
			continue
		}
		strings.write_string(b, info.word)
		if info.named {
			strings.write_string(b, " name")
		}
		if len(info.fields) > 0 {
			strings.write_byte(b, '(')
			for f, i in info.fields {
				if i > 0 {
					strings.write_string(b, ", ")
				}
				strings.write_string(b, core.KEY_WORDS[f.key])
				if f.req {
					strings.write_byte(b, '*')
				}
				if f.type == .Enum {
					strings.write_byte(b, ':')
					text, _ := strings.replace_all(f.options, " ", "|", context.temp_allocator)
					strings.write_string(b, text)
				}
			}
			strings.write_byte(b, ')')
		}
		if info.children {
			strings.write_string(b, " {}")
		}
		strings.write_string(b, ": ")
		strings.write_string(b, info.doc)
		strings.write_byte(b, '\n')
	}
	strings.write_string(b, "\nMaterials:")
	for m in core.MATERIALS {
		strings.write_byte(b, ' ')
		strings.write_string(b, m.name)
	}
	strings.write_byte(b, '\n')
	if def, ok := tools.find("add_component"); ok {
		if p := param_named(def, "footprint"); p != nil && p.options != "" {
			strings.write_string(b, "Footprints: ")
			strings.write_string(b, p.options)
			strings.write_byte(b, '\n')
		}
	}
}

system_prompt :: proc(allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, LANGUAGE_NOTES)
	write_schema(&b)
	return strings.to_string(b)
}

write_tools :: proc(b: ^strings.Builder, provider := Provider.Anthropic) {
	schema := tools.schema_json(context.temp_allocator)
	list, _ := json_get(schema, "tools")
	items := json_items(list)
	strings.write_byte(b, '[')
	first := true
	for raw in json_next(&items) {
		name, has_name := json_get(raw, "name")
		doc, has_doc := json_get(raw, "description")
		input, has_input := json_get(raw, "inputSchema")
		if !has_name || !has_doc || !has_input {
			continue
		}
		if !first {
			strings.write_byte(b, ',')
		}
		first = false
		if provider == .OpenAI {
			fmt.sbprintf(b, `{{"type":"function","name":%s,"description":%s,"parameters":%s,"strict":false}}`, name, doc, input)
			continue
		}
		fmt.sbprintf(b, `{{"name":%s,"description":%s,"input_schema":%s}}`, name, doc, input)
	}
	strings.write_byte(b, ']')
}

@(private)
CONTEXT_LIMIT :: 24000

request_context :: proc(b: ^Brain, s: ^core.Session, allocator := context.allocator) -> string {
	out := strings.builder_make(allocator)
	if len(b.recent) > 0 {
		strings.write_string(&out, "Earlier in this session:\n")
		for line in b.recent {
			strings.write_string(&out, line)
			strings.write_byte(&out, '\n')
		}
		strings.write_byte(&out, '\n')
	}
	r := tools.call(s, "get_source", nil)
	source := r.ok ? json_string_at(r.json, "source") : ""
	tools.result_free(r)
	if strings.trim_space(source) == "" {
		strings.write_string(&out, "The model is empty.\n\n")
	} else if len(source) <= CONTEXT_LIMIT {
		fmt.sbprintf(&out, "Current model source:\n%s\n\n", source)
	} else {
		strings.write_string(&out, "The current model is large. Top level items:")
		d := &s.doc
		for n := d.nodes[core.ROOT].first_child; n != core.NONE_NODE; n = d.nodes[n].next {
			fmt.sbprintf(&out, " %s %s;", core.KINDS[d.nodes[n].kind].word, core.str(d, d.nodes[n].name))
		}
		strings.write_string(&out, "\nUse get_source with a target to read one.\n\n")
	}
	selected := tools.current_nodes(s, tools.EVERYTHING)
	if len(selected) > 0 {
		strings.write_string(&out, "Selected:")
		for id in selected[:min(len(selected), 12)] {
			fmt.sbprintf(&out, " %s", tools.display_name(&s.doc, id))
		}
		strings.write_string(&out, "\n\n")
	}
	strings.write_string(&out, "Request: ")
	strings.write_string(&out, b.prompt)
	return strings.to_string(out)
}
