package core

Kind :: enum u16 {
	None,
	Root,
	Param,
	Let,
	Def,
	Use,
	Children,
	For,
	If,
	Part,
	Group,
	Material,
	Check,
	Box,
	Sphere,
	Ellipsoid,
	Cylinder,
	Cone,
	Capsule,
	Torus,
	Prism,
	Wedge,
	Plane,
	Extrude,
	Revolve,
	Rect,
	Circle,
	Polygon,
	Slot,
	Star,
	Union,
	Subtract,
	Intersect,
	Shell,
	Offset,
	Mirror,
	Grid,
	Polar,
	Joint,
	Board,
	Comp,
	Net,
	Trace,
	Via,
	Zone,
	Hole,
	Source,
	Probe,
}

Key :: enum u16 {
	None,
	Value,
	Min,
	Max,
	Step,
	Doc,
	Note,
	At,
	Rot,
	Scale,
	Mat,
	K,
	Size,
	R,
	R1,
	R2,
	H,
	N,
	A,
	B,
	Axis,
	Angle,
	Points,
	Twist,
	Taper,
	Thick,
	D,
	Hole,
	W,
	Path,
	Layer,
	Net,
	Pins,
	Kind,
	Type,
	Side,
	From,
	To,
	Cond,
	Color,
	Metal,
	Rough,
	Clear,
	Emit,
	Density,
	Youngs,
	Yield,
	Tmax,
	Conduct,
	Power,
	Height,
	Layers,
	Mask,
	Clearance,
	Count,
	Volts,
	Amps,
	Freq,
	Duty,
	Spice,
	Buy,
	Mount,
}

Value_Type :: enum u8 {
	Number,
	Length,
	Angle,
	Count,
	Bool,
	Text,
	Name,
	Enum,
	Vec2,
	Vec3,
	Color,
	Points2,
	Pin_List,
	Any,
}

Category :: enum u8 {
	Flow,
	Solid,
	Sketch,
	Boolean,
	Modifier,
	Pattern,
	Robot,
	Electronics,
	Meta,
}

Field :: struct {
	key:     Key,
	type:    Value_Type,
	default: f64,
	min:     f64,
	max:     f64,
	options: string,
	doc:     string,
	req:     bool,
}

Kind_Info :: struct {
	kind:     Kind,
	word:     string,
	category: Category,
	children: bool,
	named:    bool,
	fields:   []Field,
	doc:      string,
	synonyms: string,
}

UNIVERSAL := []Field {
	{key = .At, type = .Vec3, doc = "position in mm"},
	{key = .Rot, type = .Vec3, doc = "rotation in degrees about x, y, z"},
	{key = .Scale, type = .Number, default = 1, min = 0.001, max = 1000, doc = "uniform scale"},
	{key = .Mat, type = .Name, doc = "material name"},
	{key = .Note, type = .Text, doc = "free text kept in the tree"},
}

@(private)
K_FIELD :: Field{key = .K, type = .Length, default = 0, min = 0, max = 50, doc = "blend radius between children"}

KINDS := [Kind]Kind_Info {
	.None = {},
	.Root = {kind = .Root, word = "root", category = .Meta, children = true, doc = "document root"},
	.Param = {
		kind = .Param, word = "param", category = .Meta, named = true, doc = "adjustable value shown as a slider",
		synonyms = "parameter variable dimension slider",
		fields = {
			{key = .Value, type = .Any, req = true, doc = "current value"},
			{key = .Min, type = .Number, doc = "slider minimum"},
			{key = .Max, type = .Number, doc = "slider maximum"},
			{key = .Step, type = .Number, doc = "slider step"},
			{key = .Doc, type = .Text, doc = "label"},
		},
	},
	.Let = {kind = .Let, word = "let", category = .Meta, named = true, doc = "derived value", fields = {{key = .Value, type = .Any, req = true, doc = "expression"}}},
	.Def = {kind = .Def, word = "def", category = .Flow, children = true, named = true, doc = "reusable shape; param children are its arguments", synonyms = "module function template"},
	.Use = {kind = .Use, word = "use", category = .Flow, children = true, named = true, doc = "place a def; named arguments override its params", synonyms = "instance call"},
	.Children = {kind = .Children, word = "children", category = .Flow, doc = "children passed to the enclosing use"},
	.For = {
		kind = .For, word = "for", category = .Flow, children = true, named = true, doc = "repeat children with the name bound to each value",
		synonyms = "loop repeat",
		fields = {
			{key = .From, type = .Number, default = 0, doc = "first value"},
			{key = .To, type = .Number, req = true, doc = "last value, inclusive"},
			{key = .Step, type = .Number, default = 1, doc = "increment"},
		},
	},
	.If = {kind = .If, word = "if", category = .Flow, children = true, doc = "keep children when cond is true", fields = {{key = .Cond, type = .Bool, req = true, doc = "condition"}}},
	.Part = {kind = .Part, word = "part", category = .Meta, children = true, named = true, doc = "exportable body", synonyms = "body component piece", fields = {K_FIELD, {key = .Color, type = .Color, doc = "override colour"}, {key = .Buy, type = .Text, doc = "bought item, listed in the BOM and not exported"}}},
	.Group = {kind = .Group, word = "group", category = .Meta, children = true, named = true, doc = "union with a shared transform", fields = {K_FIELD}},
	.Material = {
		kind = .Material, word = "material", category = .Meta, named = true, doc = "define or override a material", synonyms = "finish surface",
		fields = {
			{key = .Kind, type = .Name, doc = "material to start from"},
			{key = .Color, type = .Color, doc = "linear base colour 0..1"},
			{key = .Metal, type = .Number, min = 0, max = 1, doc = "metalness"},
			{key = .Rough, type = .Number, default = 0.5, min = 0.02, max = 1, doc = "roughness"},
			{key = .Clear, type = .Number, min = 0, max = 1, doc = "transparency"},
			{key = .Emit, type = .Number, min = 0, max = 100, doc = "emission strength"},
			{key = .Density, type = .Number, default = 1, min = 0.001, max = 30, doc = "g/cm3"},
			{key = .Youngs, type = .Number, doc = "GPa"},
			{key = .Yield, type = .Number, doc = "MPa"},
			{key = .Tmax, type = .Number, doc = "service temperature, C"},
			{key = .Conduct, type = .Number, doc = "W/mK"},
		},
	},
	.Check = {kind = .Check, word = "check", category = .Meta, named = true, doc = "requirement evaluated on the built model", synonyms = "assert verify requirement", fields = {{key = .Cond, type = .Bool, req = true, doc = "condition using gap, volume, mass, size, overlap"}}},
	.Box = {kind = .Box, word = "box", category = .Solid, doc = "box centred on the origin", synonyms = "cube block cuboid plate slab rectangle", fields = {{key = .Size, type = .Vec3, default = 10, min = 0.01, max = 10000, req = true, doc = "x, y, z size"}, {key = .R, type = .Length, min = 0, max = 1000, doc = "edge radius"}}},
	.Sphere = {kind = .Sphere, word = "sphere", category = .Solid, doc = "sphere", synonyms = "ball orb", fields = {{key = .R, type = .Length, default = 5, min = 0.01, max = 10000, req = true, doc = "radius"}}},
	.Ellipsoid = {kind = .Ellipsoid, word = "ellipsoid", category = .Solid, doc = "ellipsoid", synonyms = "egg oval", fields = {{key = .Size, type = .Vec3, default = 10, min = 0.01, max = 10000, req = true, doc = "full x, y, z size"}}},
	.Cylinder = {kind = .Cylinder, word = "cylinder", category = .Solid, doc = "cylinder along z, centred", synonyms = "rod tube disc disk shaft peg pillar", fields = {{key = .R, type = .Length, default = 5, min = 0.01, max = 10000, req = true, doc = "radius"}, {key = .H, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "height"}, {key = .K, type = .Length, min = 0, max = 1000, doc = "edge radius"}}},
	.Cone = {kind = .Cone, word = "cone", category = .Solid, doc = "capped cone along z, centred", synonyms = "taper funnel frustum", fields = {{key = .R1, type = .Length, default = 5, min = 0, max = 10000, req = true, doc = "bottom radius"}, {key = .R2, type = .Length, default = 0, min = 0, max = 10000, req = true, doc = "top radius"}, {key = .H, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "height"}}},
	.Capsule = {kind = .Capsule, word = "capsule", category = .Solid, doc = "round-ended rod between two points", synonyms = "pill link limb", fields = {{key = .A, type = .Vec3, req = true, doc = "start point"}, {key = .B, type = .Vec3, req = true, doc = "end point"}, {key = .R, type = .Length, default = 2, min = 0.01, max = 10000, req = true, doc = "radius"}}},
	.Torus = {kind = .Torus, word = "torus", category = .Solid, doc = "ring around z", synonyms = "ring donut doughnut oring", fields = {{key = .R1, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "ring radius"}, {key = .R2, type = .Length, default = 2, min = 0.01, max = 10000, req = true, doc = "tube radius"}}},
	.Prism = {kind = .Prism, word = "prism", category = .Solid, doc = "regular n-sided prism along z", synonyms = "hexagon hex nut polygon", fields = {{key = .N, type = .Count, default = 6, min = 3, max = 64, req = true, doc = "sides"}, {key = .R, type = .Length, default = 5, min = 0.01, max = 10000, req = true, doc = "inscribed radius"}, {key = .H, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "height"}}},
	.Wedge = {kind = .Wedge, word = "wedge", category = .Solid, doc = "right triangular ramp", synonyms = "ramp gusset", fields = {{key = .Size, type = .Vec3, default = 10, min = 0.01, max = 10000, req = true, doc = "x, y, z size"}}},
	.Plane = {kind = .Plane, word = "plane", category = .Solid, doc = "half space below the plane", synonyms = "halfspace cut", fields = {{key = .Axis, type = .Vec3, default = 0, req = true, doc = "outward normal"}, {key = .D, type = .Length, doc = "distance along the normal"}}},
	.Extrude = {kind = .Extrude, word = "extrude", category = .Sketch, children = true, doc = "sweep 2D children along z, centred", synonyms = "pull raise", fields = {{key = .H, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "height"}, {key = .Twist, type = .Angle, doc = "total twist in degrees"}, {key = .Taper, type = .Number, default = 1, min = 0, max = 10, doc = "top scale"}}},
	.Revolve = {kind = .Revolve, word = "revolve", category = .Sketch, children = true, doc = "spin 2D children around z", synonyms = "lathe spin", fields = {{key = .Angle, type = .Angle, default = 360, min = 1, max = 360, doc = "sweep in degrees"}, {key = .D, type = .Length, doc = "offset from the axis"}}},
	.Rect = {kind = .Rect, word = "rect", category = .Sketch, doc = "2D rectangle", fields = {{key = .Size, type = .Vec2, default = 10, min = 0.01, max = 10000, req = true, doc = "x, y size"}, {key = .R, type = .Length, min = 0, max = 1000, doc = "corner radius"}}},
	.Circle = {kind = .Circle, word = "circle", category = .Sketch, doc = "2D circle", fields = {{key = .R, type = .Length, default = 5, min = 0.01, max = 10000, req = true, doc = "radius"}}},
	.Polygon = {kind = .Polygon, word = "polygon", category = .Sketch, doc = "2D polygon", fields = {{key = .Points, type = .Points2, req = true, doc = "outline points"}, {key = .R, type = .Length, min = 0, max = 1000, doc = "corner radius"}}},
	.Slot = {kind = .Slot, word = "slot", category = .Sketch, doc = "2D stadium", fields = {{key = .Size, type = .Vec2, default = 10, min = 0.01, max = 10000, req = true, doc = "overall length and width"}}},
	.Star = {kind = .Star, word = "star", category = .Sketch, doc = "2D star", fields = {{key = .N, type = .Count, default = 5, min = 3, max = 64, req = true, doc = "points"}, {key = .R1, type = .Length, default = 10, min = 0.01, max = 10000, req = true, doc = "outer radius"}, {key = .R2, type = .Length, default = 5, min = 0.01, max = 10000, req = true, doc = "inner radius"}}},
	.Union = {kind = .Union, word = "union", category = .Boolean, children = true, named = true, doc = "join children", synonyms = "join merge combine add", fields = {K_FIELD}},
	.Subtract = {kind = .Subtract, word = "subtract", category = .Boolean, children = true, named = true, doc = "first child minus the rest", synonyms = "cut difference remove carve hole drill", fields = {K_FIELD}},
	.Intersect = {kind = .Intersect, word = "intersect", category = .Boolean, children = true, named = true, doc = "overlap of children", synonyms = "common overlap", fields = {K_FIELD}},
	.Shell = {kind = .Shell, word = "shell", category = .Modifier, children = true, named = true, doc = "hollow children to a wall", synonyms = "hollow wall", fields = {{key = .Thick, type = .Length, default = 2, min = 0.01, max = 1000, req = true, doc = "wall thickness, inward"}}},
	.Offset = {kind = .Offset, word = "offset", category = .Modifier, children = true, named = true, doc = "grow or shrink the surface", synonyms = "grow shrink inflate round", fields = {{key = .R, type = .Length, min = -1000, max = 1000, req = true, doc = "distance"}}},
	.Mirror = {kind = .Mirror, word = "mirror", category = .Pattern, children = true, named = true, doc = "children plus their reflection", synonyms = "reflect symmetric", fields = {{key = .Axis, type = .Vec3, req = true, doc = "mirror plane normal"}}},
	.Grid = {kind = .Grid, word = "grid", category = .Pattern, children = true, named = true, doc = "centred rectangular pattern", synonyms = "array pattern rows columns", fields = {{key = .N, type = .Vec3, default = 1, min = 1, max = 1000, req = true, doc = "copies along x, y, z"}, {key = .Step, type = .Vec3, default = 10, min = -10000, max = 10000, req = true, doc = "spacing"}}},
	.Polar = {kind = .Polar, word = "polar", category = .Pattern, children = true, named = true, doc = "pattern around z", synonyms = "radial circular bolt", fields = {{key = .N, type = .Count, default = 6, min = 1, max = 1000, req = true, doc = "copies"}, {key = .R, type = .Length, min = 0, max = 10000, doc = "radius"}, {key = .Angle, type = .Angle, default = 360, min = -360, max = 360, doc = "sweep"}}},
	.Joint = {
		kind = .Joint, word = "joint", category = .Robot, named = true, doc = "kinematic joint between two parts", synonyms = "hinge servo motor axis pivot slider actuator",
		fields = {
			{key = .Type, type = .Enum, options = "fixed revolute prismatic continuous", req = true, doc = "joint type"},
			{key = .A, type = .Name, req = true, doc = "parent part"},
			{key = .B, type = .Name, req = true, doc = "child part"},
			{key = .Axis, type = .Vec3, req = true, doc = "axis of motion"},
			{key = .Min, type = .Number, default = -90, doc = "lower limit, degrees or mm"},
			{key = .Max, type = .Number, default = 90, doc = "upper limit, degrees or mm"},
			{key = .Value, type = .Number, doc = "current position"},
		},
	},
	.Board = {
		kind = .Board, word = "board", category = .Electronics, children = true, named = true, doc = "printed circuit board; 2D children shape the outline, others populate it", synonyms = "pcb circuit",
		fields = {
			{key = .Size, type = .Vec2, default = 50, min = 1, max = 1000, req = true, doc = "x, y size"},
			{key = .R, type = .Length, min = 0, max = 100, doc = "corner radius"},
			{key = .Thick, type = .Length, default = 1.6, min = 0.2, max = 10, doc = "thickness"},
			{key = .Layers, type = .Count, default = 2, min = 1, max = 16, doc = "copper layers"},
			{key = .Clearance, type = .Length, default = 0.15, min = 0.01, max = 5, doc = "minimum copper spacing"},
			{key = .Mask, type = .Name, doc = "solder mask material"},
		},
	},
	.Comp = {
		kind = .Comp, word = "comp", category = .Electronics, named = true, doc = "placed component", synonyms = "chip resistor capacitor led connector ic mcu footprint",
		fields = {
			{key = .Kind, type = .Text, req = true, doc = "footprint such as 0402, sot23, soic8, qfn32, lqfp48, usbc, header"},
			{key = .Value, type = .Any, doc = "value or part number"},
			{key = .Side, type = .Enum, options = "top bottom", doc = "board side"},
			{key = .N, type = .Count, min = 1, max = 1000, doc = "pin count for parametric footprints"},
			{key = .Height, type = .Length, min = 0, max = 200, doc = "override body height"},
			{key = .Power, type = .Number, min = 0, max = 1000, doc = "dissipation in W"},
			{key = .Type, type = .Enum, options = "r c l d led q ic conn xtal sw", doc = "circuit behaviour"},
			{key = .Spice, type = .Text, doc = "device model name"},
		},
	},
	.Net = {kind = .Net, word = "net", category = .Electronics, named = true, doc = "electrical connection", synonyms = "wire connect signal", fields = {{key = .Pins, type = .Pin_List, req = true, doc = "pins such as [U1.1, R1.2]"}, {key = .W, type = .Length, min = 0.01, max = 50, doc = "preferred trace width"}}},
	.Trace = {kind = .Trace, word = "trace", category = .Electronics, doc = "copper track", synonyms = "track route", fields = {{key = .Net, type = .Name, req = true, doc = "net name"}, {key = .Path, type = .Points2, req = true, doc = "points"}, {key = .W, type = .Length, default = 0.25, min = 0.01, max = 50, doc = "width"}, {key = .Layer, type = .Name, doc = "top, bottom or in1.."}}},
	.Via = {kind = .Via, word = "via", category = .Electronics, doc = "plated through hole", fields = {{key = .Net, type = .Name, req = true, doc = "net name"}, {key = .D, type = .Length, default = 0.6, min = 0.05, max = 20, doc = "pad diameter"}, {key = .Hole, type = .Length, default = 0.3, min = 0.05, max = 20, doc = "drill diameter"}}},
	.Zone = {kind = .Zone, word = "zone", category = .Electronics, doc = "copper pour", synonyms = "pour plane fill", fields = {{key = .Net, type = .Name, req = true, doc = "net name"}, {key = .Layer, type = .Name, doc = "copper layer"}, {key = .Points, type = .Points2, doc = "outline; the whole board when omitted"}, {key = .Clearance, type = .Length, default = 0.25, min = 0.01, max = 10, doc = "gap to other nets"}}},
	.Hole = {kind = .Hole, word = "hole", category = .Electronics, named = true, doc = "board drill", synonyms = "mounting screw", fields = {{key = .D, type = .Length, default = 3.2, min = 0.1, max = 100, req = true, doc = "diameter"}}},
	.Source = {kind = .Source, word = "source", category = .Electronics, named = true, doc = "simulation supply between two nets", synonyms = "supply battery voltage", fields = {{key = .A, type = .Name, req = true, doc = "positive net"}, {key = .B, type = .Name, req = true, doc = "negative net"}, {key = .Volts, type = .Number, doc = "volts"}, {key = .Amps, type = .Number, doc = "amps"}, {key = .Freq, type = .Number, doc = "Hz; dc when omitted"}, {key = .Duty, type = .Number, min = 0, max = 1, doc = "square wave duty; sine when omitted"}}},
	.Probe = {kind = .Probe, word = "probe", category = .Electronics, named = true, doc = "simulation readout", synonyms = "measure scope", fields = {{key = .Net, type = .Name, req = true, doc = "net name"}}},
}

KEY_WORDS := [Key]string {
	.None = "", .Value = "value", .Min = "min", .Max = "max", .Step = "step", .Doc = "doc", .Note = "note",
	.At = "at", .Rot = "rot", .Scale = "scale", .Mat = "mat", .K = "k", .Size = "size", .R = "r", .R1 = "r1", .R2 = "r2",
	.H = "h", .N = "n", .A = "a", .B = "b", .Axis = "axis", .Angle = "angle", .Points = "points", .Twist = "twist",
	.Taper = "taper", .Thick = "thick", .D = "d", .Hole = "hole", .W = "w", .Path = "path", .Layer = "layer", .Net = "net",
	.Pins = "pins", .Kind = "kind", .Type = "type", .Side = "side", .From = "from", .To = "to", .Cond = "cond",
	.Color = "color", .Metal = "metal", .Rough = "rough", .Clear = "clear", .Emit = "emit", .Density = "density",
	.Youngs = "youngs", .Yield = "yield", .Tmax = "tmax", .Conduct = "conduct", .Power = "power", .Height = "height",
	.Layers = "layers", .Mask = "mask", .Clearance = "clearance", .Count = "count", .Volts = "volts", .Amps = "amps",
	.Freq = "freq", .Duty = "duty", .Spice = "spice", .Buy = "buy", .Mount = "mount",
}

kind_from_word :: proc(word: string) -> Kind {
	for info in KINDS {
		if info.word == word && word != "" {
			return info.kind
		}
	}
	return .None
}

key_from_word :: proc(word: string) -> Key {
	for w, k in KEY_WORDS {
		if w == word && word != "" {
			return k
		}
	}
	return .None
}

field_of :: proc(kind: Kind, key: Key) -> (f: Field, ok: bool) {
	for x in KINDS[kind].fields {
		if x.key == key {
			return x, true
		}
	}
	for x in UNIVERSAL {
		if x.key == key {
			return x, true
		}
	}
	return
}
