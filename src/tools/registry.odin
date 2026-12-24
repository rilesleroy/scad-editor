package tools

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "z:core"
import "z:ecad"

@(private)
registry_once: sync.Once

@(private)
registry_list: []core.Tool

Tool_Run :: proc(s: ^core.Session, args: []core.Arg) -> core.Tool_Result

registry :: proc() -> []core.Tool {
	sync.once_do(&registry_once, registry_build)
	return registry_list
}

find :: proc(name: string) -> (^core.Tool, bool) {
	list := registry()
	for &t in list {
		if t.name == name {
			return &t, true
		}
	}
	key := fold(name)
	for &t in list {
		if fold(t.name) == key {
			return &t, true
		}
	}
	return nil, false
}

plain :: proc(name: string, type: core.Value_Type, doc: string, req := false, options := "", low: f64 = 0, high: f64 = 0) -> core.Tool_Param {
	return {name = name, type = type, doc = doc, options = options, req = req, min = low, max = high}
}

field :: proc(name: string, kind: core.Kind, key: core.Key, req := false, doc := "") -> core.Tool_Param {
	f, ok := core.field_of(kind, key)
	assert(ok)
	text := doc if doc != "" else f.doc
	if f.default != 0 && !req {
		text = fmt.aprintf("%s (default %s)", text, number_text(f.default))
	}
	return {name = name, type = f.type, doc = text, options = f.options, req = req, min = f.min, max = f.max}
}

target :: proc(what: string, name := "target") -> core.Tool_Param {
	return plain(name, .Name, fmt.aprintf("%s, by name, by kind such as \"the box\", or \"it\" for the selection; the selection when omitted", what))
}

board_param :: proc() -> core.Tool_Param {
	return plain("board", .Name, "board name; the selected or only board when omitted")
}

at_param :: proc(doc := "") -> core.Tool_Param {
	return field("at", .Box, .At, doc = doc)
}

rot_param :: proc() -> core.Tool_Param {
	return field("rot", .Box, .Rot)
}

material_param :: proc(req := false) -> core.Tool_Param {
	names := make([]string, len(core.MATERIALS), context.temp_allocator)
	for m, i in core.MATERIALS {
		names[i] = m.name
	}
	p := field("material", .Box, .Mat, req)
	p.options = strings.join(names, " ")
	return p
}

shape_params :: proc() -> []core.Tool_Param {
	out := make([dynamic]core.Tool_Param)
	kinds := make([dynamic]string, context.temp_allocator)
	for info in core.KINDS {
		if (info.category == .Solid || info.category == .Sketch) && !info.children {
			append(&kinds, info.word)
		}
	}
	append(&out, plain("kind", .Enum, "shape to add; rect, circle, polygon, slot and star are 2D and get height h unless the parent is an extrude, revolve or board", true, strings.join(kinds[:], " ")))
	for key in SHAPE_KEYS {
		p := core.Tool_Param {
			name = core.KEY_WORDS[key],
		}
		notes := make([dynamic]string, context.temp_allocator)
		lines := make([dynamic]string, context.temp_allocator)
		for info in core.KINDS {
			if (info.category != .Solid && info.category != .Sketch) || info.children {
				continue
			}
			f, ok := core.field_of(info.kind, key)
			if !ok {
				continue
			}
			if len(lines) == 0 {
				p.type, p.min, p.max = f.type, f.min, f.max
			} else {
				p.min, p.max = min(p.min, f.min), max(p.max, f.max)
				if f.type == .Vec3 {
					p.type = .Vec3
				}
			}
			known := false
			for &n, i in notes {
				if n == f.doc {
					lines[i] = fmt.tprintf("%s, %s", lines[i], info.word)
					known = true
				}
			}
			if !known {
				append(&notes, f.doc)
				append(&lines, info.word)
			}
		}
		b := strings.builder_make()
		for n, i in notes {
			if i > 0 {
				strings.write_string(&b, "; ")
			}
			if len(notes) == 1 && key != .H {
				fmt.sbprintf(&b, "%s (%s)", n, lines[i])
			} else {
				fmt.sbprintf(&b, "%s: %s", lines[i], n)
			}
		}
		if key == .H {
			strings.write_string(&b, "; thickness of 2D shapes")
		}
		p.doc = strings.to_string(b)
		append(&out, p)
	}
	f, _ := core.field_of(.Sphere, .R)
	append(&out, plain("diameter", .Length, "alternative to r for round shapes", low = f.min * 2, high = f.max * 2))
	append(&out, plain("parent", .Name, "part, group or boolean to add it to; the selected part when omitted, or \"model\" for none; inside a subtract it cuts"))
	append(&out, at_param("centre position in mm; when omitted, a shape that would be hidden is placed on top of or beside what is there"), rot_param(), material_param())
	return out[:]
}

add_tool :: proc(list: ^[dynamic]core.Tool, name, doc, synonyms: string, run: Tool_Run, mutates: bool, params: ..core.Tool_Param) {
	append(list, core.Tool{name = name, doc = doc, synonyms = synonyms, params = slice.clone(params), mutates = mutates, run = run})
}

key_words_list :: proc() -> string {
	words := make([dynamic]string, context.temp_allocator)
	for info in core.KINDS {
		for f in info.fields {
			w := core.KEY_WORDS[f.key]
			if !slice.contains(words[:], w) {
				append(&words, w)
			}
		}
	}
	for f in core.UNIVERSAL {
		append(&words, core.KEY_WORDS[f.key])
	}
	return strings.join(words[:], " ")
}

registry_build :: proc() {
	context.allocator = permanent_allocator()
	l := make([dynamic]core.Tool, 0, 72)

	add_tool(&l, "add_shape", "Add a solid or 2D shape to the model or to a part. All sizes are in mm and shapes are centred on their position.", "create make insert new draw box cube cylinder sphere cone plate block rod tube wedge torus prism primitive", run_add_shape, true, ..shape_params())
	add_tool(&l, "cut_hole", "Cut a round hole into a part or shape, straight in from one face. The position is the hole centre in the coordinates of the part.", "drill bore hole screw countersink pocket pierce punch", run_cut_hole, true,
		target("part or shape to cut"),
		plain("diameter", .Length, "hole diameter, or a screw size such as M3 for its clearance hole", true, low = 0.01, high = 10000),
		plain("depth", .Length, "depth from the surface; goes through when omitted", low = 0.01, high = 10000),
		plain("through", .Bool, "cut all the way through (default true without depth)"),
		plain("at", .Vec3, "hole centre: [x, y] on top or bottom, [x, z] on front or back, [y, z] on left or right, or full [x, y, z]; the middle of the face when omitted"),
		plain("face", .Enum, "face the hole starts from (default top)", options = "top bottom front back left right"),
		plain("countersink", .Length, "head diameter of a 90 degree countersink", low = 0.01, high = 10000))
	add_tool(&l, "add_pattern", "Repeat a shape or the contents of a part: a grid, a ring around z, or a mirror image. A grid is centred on the position of the shape.", "array repeat copies rows columns circular radial grid polar mirror symmetric reflect", run_add_pattern, true,
		target("shape or part to repeat"),
		plain("pattern", .Enum, "kind of pattern", true, "grid polar mirror"),
		field("n", .Grid, .N, doc = "grid: copies along x, y, z such as [3, 2, 1]"),
		field("step", .Grid, .Step, doc = "grid: spacing along x, y, z in mm"),
		field("count", .Polar, .N, doc = "polar: copies"),
		field("r", .Polar, .R, doc = "polar: extra radius from the centre"),
		field("angle", .Polar, .Angle, doc = "polar: sweep in degrees"),
		field("axis", .Mirror, .Axis, doc = "mirror: plane normal, such as x or [1, 0, 0] (default x)"))
	add_tool(&l, "boolean", "Combine two or more parts, or shapes in the same part: join them, cut the others out of the first, or keep only the overlap.", "union subtract intersect join merge fuse cut difference combine overlap", run_boolean, true,
		plain("op", .Enum, "union joins, subtract cuts b out of a, intersect keeps the overlap", true, "union subtract intersect"),
		target("first part or shape, which is kept", "a"),
		plain("b", .Text, "other part or shape, or several separated by commas", true),
		field("k", .Union, .K))
	add_tool(&l, "round_edges", "Round the edges of a box, cylinder, rectangle or polygon, or of every such outer shape in a part. A radius of 0 makes them sharp.", "fillet round bevel smooth chamfer soften corner radius edges", run_round_edges, true,
		target("shape or part to round"),
		field("r", .Box, .R, true, "edge radius in mm"))
	add_tool(&l, "hollow", "Hollow out a part or shape to an even wall, with one face open if wanted. Existing holes stay.", "shell empty wall cavity scoop hollow box container", run_hollow, true,
		target("part or shape to hollow"),
		field("thick", .Shell, .Thick),
		plain("open", .Enum, "face to leave open (default none)", options = "none top bottom front back left right"))
	add_tool(&l, "set_field", "Set any field of any item, such as the size of a box, the value of a resistor or the limits of a joint. Accepts formulas using parameters.", "change edit update modify resize set size radius height width make bigger", run_set_field, true,
		target("item to change"),
		plain("field", .Name, "field to set", true, key_words_list()),
		plain("value", .Any, "new value: number, text, list, or a formula such as \"2*wall\"; \"default\" clears it", true))
	add_tool(&l, "set_param", "Set the value of a parameter that drives the model.", "change parameter slider variable adjust tune", run_set_param, true,
		plain("name", .Name, "parameter name", true),
		field("value", .Param, .Value, true))
	add_tool(&l, "add_param", "Add an adjustable parameter that fields can refer to by name.", "new parameter variable slider dimension", run_add_param, true,
		plain("name", .Name, "parameter name, such as wall", true),
		field("value", .Param, .Value, true, "starting value"),
		field("min", .Param, .Min),
		field("max", .Param, .Max),
		field("step", .Param, .Step),
		plain("label", .Text, "text shown beside the slider"))
	add_tool(&l, "move", "Move a part, shape, board, component, via, hole or joint: by a shift, to a position, or onto the top of something.", "shift translate slide place put position raise lower nudge lift drop stack", run_move, true,
		target("item to move"),
		plain("by", .Vec3, "shift in mm along x, y, z; x is right, y is back, z is up"),
		plain("to", .Vec3, "new position in mm"),
		plain("onto", .Name, "part or shape to rest it on top of"))
	add_tool(&l, "rotate", "Turn a part, shape, board or component: by an angle about an axis, or to an exact rotation.", "turn spin tilt flip orient angle", run_rotate, true,
		target("item to turn"),
		plain("angle", .Angle, "angle to turn by, in degrees; counterclockwise is positive", low = -3600, high = 3600),
		plain("axis", .Enum, "axis to turn about (default z)", options = "x y z"),
		plain("rot", .Vec3, "exact rotation in degrees about x, y, z, instead of angle"))
	add_tool(&l, "scale", "Resize a part or shape evenly by a factor.", "bigger smaller enlarge shrink grow double half resize", run_scale, true,
		target("part or shape to resize"),
		field("factor", .Box, .Scale, true, "multiplier: 2 doubles, 0.5 halves"))
	add_tool(&l, "set_material", "Make a part or shape from a material, or set the solder mask of a board.", "material finish plastic metal aluminium steel wood pla made of", run_set_material, true,
		target("part, shape or board"),
		material_param(true))
	add_tool(&l, "set_color", "Change the colour of a part or shape without changing its material.", "colour paint tint red blue black white", run_set_color, true,
		target("part, shape or material"),
		field("color", .Part, .Color, true, "colour name, #rrggbb, or linear [r, g, b] from 0 to 1"))
	add_tool(&l, "rename", "Rename an item and update everything that refers to it.", "name call label title", run_rename, true,
		target("item to rename"),
		plain("name", .Name, "new name", true))
	add_tool(&l, "duplicate", "Copy a part, shape, board, component or hole. The copy lands beside the original unless a position is given.", "copy clone another second same again", run_duplicate, true,
		target("item to copy"),
		plain("name", .Name, "name of the copy"),
		plain("by", .Vec3, "shift from the original in mm"),
		plain("at", .Vec3, "position of the copy in mm"))
	add_tool(&l, "delete", "Delete an item, along with joints, checks, traces and pins that only make sense with it.", "remove erase drop get rid of destroy take away", run_delete, true,
		target("item to delete"))
	add_tool(&l, "move_into", "Move a part or shape into another part, group or boolean.", "reparent nest group put inside", run_move_into, true,
		target("part or shape to move"),
		plain("parent", .Name, "where it goes, or \"model\" for the top level", true))
	add_tool(&l, "move_node", "Reorder or reparent an item in the tree, keeping its position fields as written.", "reorder reparent rearrange order before after sequence", run_move_node, true,
		plain("target", .Name, "item of any kind, by name or #id", true),
		plain("parent", .Name, "item that will hold it, by name or #id, or \"model\" for the top level", true),
		plain("before", .Name, "item in that parent it goes in front of; last when omitted"))
	add_tool(&l, "set_locked", "Lock or unlock an item against edits.", "lock unlock protect freeze pin guard", run_set_locked, true,
		target("item"),
		plain("locked", .Bool, "true locks, false unlocks", true))
	add_tool(&l, "set_visibility", "Hide or show a part, shape, board or component.", "hide show visible invisible reveal unhide isolate", run_set_visibility, true,
		target("item, or \"all\""),
		plain("visible", .Bool, "true shows, false hides", true))
	add_tool(&l, "select", "Select one or more items so later requests can say \"it\".", "pick choose highlight focus deselect", run_select, false,
		plain("target", .Text, "item, several separated by commas, \"all\", or \"none\"", true))
	add_tool(&l, "add_part", "Add a named part, empty or made from the loose shapes in the model.", "new part body piece component link", run_add_part, true,
		plain("name", .Name, "part name, such as arm", true),
		material_param(),
		field("color", .Part, .Color),
		at_param(), rot_param(),
		field("buy", .Part, .Buy),
		plain("wrap", .Bool, "gather loose shapes into the part (default false)"),
		plain("target", .Name, "with wrap: the one shape to gather; all loose shapes when omitted"))
	add_tool(&l, "add_joint", "Join two parts so one can turn or slide on the other.", "hinge pivot servo motor axle slider connect articulate rotate robot arm wheel", run_add_joint, true,
		plain("name", .Name, "joint name; made from the child when omitted"),
		field("type", .Joint, .Type, doc = "revolute turns within limits, continuous turns freely, prismatic slides, fixed is rigid (default revolute)"),
		field("a", .Joint, .A, true, "parent part, which stays still"),
		field("b", .Joint, .B, true, "child part, which moves"),
		field("axis", .Joint, .Axis, doc = "axis of motion such as z or [0, 0, 1] (default z)"),
		at_param("pivot point in mm"),
		field("min", .Joint, .Min), field("max", .Joint, .Max),
		field("value", .Joint, .Value))
	add_tool(&l, "pose_joint", "Move a joint to a position.", "bend turn swing actuate drive angle open close pose", run_pose_joint, true,
		plain("joint", .Name, "joint, or the part it moves; the only joint when omitted"),
		field("value", .Joint, .Value, true, "position in degrees, or mm for a prismatic joint"))
	add_tool(&l, "add_board", "Add a printed circuit board.", "pcb circuit board electronics new", run_add_board, true,
		plain("name", .Name, "board name (default main)"),
		field("size", .Board, .Size, doc = "x, y size in mm"),
		field("r", .Board, .R), field("thick", .Board, .Thick), field("layers", .Board, .Layers), field("clearance", .Board, .Clearance), field("mask", .Board, .Mask, doc = "solder mask colour or material, such as green or mask_black"),
		at_param(), rot_param())
	footprint := field("footprint", .Comp, .Kind, true)
	footprint.options = strings.join(ecad.footprint_names(), " ")
	add_tool(&l, "add_component", "Place an electronic component on a board. It takes free space when no position is given.", "part resistor capacitor led chip mcu connector ic usb header place footprint", run_add_component, true,
		footprint,
		plain("name", .Name, "designator such as U1; numbered automatically when omitted"),
		field("value", .Comp, .Value, doc = "value or part number, such as 10k, 100nF or RP2040"),
		field("type", .Comp, .Type),
		plain("at", .Vec2, "x, y position on the board in mm, from its centre"),
		plain("rot", .Angle, "rotation in degrees", low = -360, high = 360),
		field("side", .Comp, .Side), field("n", .Comp, .N), field("height", .Comp, .Height), field("power", .Comp, .Power), field("spice", .Comp, .Spice),
		board_param())
	add_tool(&l, "connect_pins", "Connect component pins into a net, or add pins to an existing net.", "wire net connect join link signal", run_connect_pins, true,
		field("pins", .Net, .Pins, true, "pins to join, such as [\"U1.1\", \"R1.2\"]"),
		plain("net", .Name, "net name such as GND or 3V3; reuses the net of the pins or makes one when omitted"),
		field("w", .Net, .W))
	add_tool(&l, "route_trace", "Route copper. With a path it draws that trace; without one it finds routes for every unrouted connection of the net, or of the whole board, adding vias as needed.", "autoroute route track copper wire connect", run_route_trace, true,
		plain("net", .Name, "net to route; all nets when omitted"),
		field("path", .Trace, .Path, doc = "exact points to draw, such as [[0, 0], [5, 0], [5, 8]]"),
		plain("w", .Length, "trace width; the net width or 0.25 when omitted", low = 0.05, high = 50),
		plain("layer", .Name, "with path: copper layer (default top)", options = "top bottom in1 in2"),
		board_param())
	add_tool(&l, "add_via", "Add a plated hole that joins the copper layers.", "via layer change plated hole stitch", run_add_via, true,
		field("net", .Via, .Net, true),
		plain("at", .Vec2, "x, y position on the board in mm", true),
		field("diameter", .Via, .D), field("drill", .Via, .Hole),
		board_param())
	add_tool(&l, "pour_zone", "Fill a layer with copper joined to a net, usually ground.", "ground plane copper pour fill zone gnd", run_pour_zone, true,
		plain("net", .Name, "net name (default GND)"),
		plain("layer", .Name, "copper layer (default bottom)", options = "top bottom in1 in2"),
		field("points", .Zone, .Points), field("clearance", .Zone, .Clearance),
		board_param())
	add_tool(&l, "add_mounting_hole", "Drill mounting holes in a board: one at a position, or one in each corner.", "screw hole mount corner standoff drill board", run_add_mounting_hole, true,
		board_param(),
		plain("diameter", .Length, "hole diameter, or a screw size such as M3 (default 3.2)", low = 0.1, high = 100),
		plain("at", .Vec2, "x, y position on the board in mm"),
		plain("corners", .Bool, "one hole in each corner (default true without at)"),
		plain("inset", .Length, "distance of corner holes from the edges in mm", low = 0.1, high = 1000))
	add_tool(&l, "fit_enclosure", "Build a case around a board, with standoffs under its mounting holes, openings for edge connectors, and a lid.", "case box housing shell enclosure cover lid wrap around board", run_fit_enclosure, true,
		board_param(),
		plain("name", .Name, "case name (default case)"),
		plain("wall", .Length, "wall thickness in mm (default 2)", low = 0.4, high = 50),
		plain("clearance", .Length, "gap around the board in mm (default 0.5)", low = 0, high = 50),
		plain("standoff", .Length, "height under the board in mm; fits the parts below when omitted", low = 0.5, high = 200),
		plain("lid", .Bool, "also make a lid (default true)"),
		material_param())
	add_tool(&l, "run_drc", "Check a board against its design rules: spacing, widths, holes and unrouted nets.", "design rule check clearance spacing short verify board", run_drc_tool, false, board_param())
	add_tool(&l, "run_erc", "Check the circuit of a board: unconnected pins, missing supplies and conflicts.", "electrical rule check circuit unconnected floating verify", run_erc_tool, false, board_param())
	add_tool(&l, "add_supply", "Add a simulation supply between two nets.", "battery voltage source power current signal generator", run_add_supply, true,
		field("a", .Source, .A, true), plain("b", .Name, "negative net (default GND)"),
		field("volts", .Source, .Volts), field("amps", .Source, .Amps), field("freq", .Source, .Freq), field("duty", .Source, .Duty),
		plain("name", .Name, "supply name"), board_param())
	add_tool(&l, "add_probe", "Add a simulation probe that reads the voltage of a net.", "measure scope voltage watch meter", run_add_probe, true,
		field("net", .Probe, .Net, true), plain("name", .Name, "probe name"), board_param())
	add_tool(&l, "simulate", "Simulate the circuit of a board: steady state, or over time when stop is given.", "spice voltage current run circuit transient dc", run_simulate, false,
		plain("mode", .Enum, "dc for steady state, tran over time", options = "dc tran"),
		plain("stop", .Number, "length of a tran run in milliseconds (default 10)", low = 0.000001, high = 1000000),
		plain("step", .Number, "time step in milliseconds; stop / 500 when omitted", low = 0.0000001, high = 100000),
		board_param())
	add_tool(&l, "measure", "Measure a part, shape, board or component, or the space between two of them.", "how big size distance gap clearance volume weight dimension length", run_measure, false,
		plain("what", .Enum, "what to measure (default gap with b, otherwise size)", options = "size gap overlap distance volume area mass"),
		target("first item", "a"),
		plain("b", .Name, "second item, for gap, overlap and distance"))
	add_tool(&l, "mass_report", "Report the mass and centre of gravity of every part and of the whole model.", "weight weigh heavy grams balance centre of gravity", run_mass_report, false)
	add_tool(&l, "run_checks", "Run the checks in the model and report which fail.", "verify test requirement assert pass fail", run_run_checks, false,
		plain("name", .Name, "one check; all when omitted"))
	add_tool(&l, "add_check", "Add a requirement that is tested after every change.", "require assert must ensure limit constraint", run_add_check, true,
		plain("cond", .Text, "comparison such as gap(case, main) > 0.3, mass(arm) < 50 or size_x(case) <= 120; also overlap, volume, area, drc_errors and voltage", true),
		plain("name", .Name, "check name"))
	add_tool(&l, "bom", "List the parts and components to buy or make.", "bill of materials parts list shopping order", run_bom, false)
	add_tool(&l, "export", "Export files for printing, manufacturing or simulation.", "save download print stl 3mf gerber drill urdf file output", run_export, false,
		plain("format", .Enum, "stl and 3mf for printing, gerber and drill for boards, urdf for robots, source for the text of the model, bom for a parts list", true, "stl 3mf gerber drill urdf source bom"),
		plain("target", .Name, "one part or board; every visible printed part when omitted"),
		plain("quality", .Enum, "mesh detail (default normal)", options = "draft normal fine"),
		plain("name", .Name, "file name without extension (default model)"))
	add_tool(&l, "insert_source", "Add items written in the ZCAD language, for anything the other tools cannot express.", "code script language paste write", run_insert_source, true,
		plain("source", .Text, "ZCAD source, such as: part lid { box([40, 30, 2], r=1) }", true),
		plain("parent", .Name, "part, group, boolean or board to add it to; the top level when omitted"))
	add_tool(&l, "replace_source", "Replace the whole model with ZCAD source.", "rewrite load code script overwrite", run_replace_source, true,
		plain("source", .Text, "the complete ZCAD source of the new model", true))
	add_tool(&l, "get_source", "Read the ZCAD source of the model or of one item.", "show code text print read", run_get_source, false,
		plain("target", .Name, "item; the whole model when omitted"))
	add_tool(&l, "get_tree", "Read the model as a tree of items with their ids, kinds, names and fields.", "structure outline hierarchy nodes ast", run_get_tree, false,
		plain("target", .Name, "item; the whole model when omitted"),
		plain("depth", .Count, "levels to include (default 32)", low = 1, high = 64))
	add_tool(&l, "describe_model", "Summarise the parts, joints, parameters, boards, checks and problems of the model.", "summary overview what is this explain status list", run_describe_model, false)
	add_tool(&l, "list_materials", "List the materials and their properties.", "materials available plastics metals density", run_list_materials, false,
		plain("search", .Text, "part of a name"))
	add_tool(&l, "list_footprints", "List the component footprints.", "packages available components library", run_list_footprints, false,
		plain("search", .Text, "part of a name"))
	add_tool(&l, "undo", "Undo the last change.", "revert back oops cancel previous", run_undo, true, plain("steps", .Count, "changes to undo (default 1)", low = 1, high = 1000))
	add_tool(&l, "redo", "Redo the last undone change.", "again forward restore", run_redo, true, plain("steps", .Count, "changes to redo (default 1)", low = 1, high = 1000))
	add_tool(&l, "clear_model", "Remove everything and start again.", "new empty reset start over delete all wipe", run_clear_model, true)
	registry_list = l[:]
}
