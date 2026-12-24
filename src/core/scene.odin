package core

import "core:mem/virtual"

Severity :: enum u8 {
	Info,
	Warning,
	Error,
}

Diag :: struct {
	severity: Severity,
	node:     Node_Id,
	begin:    u32,
	end:      u32,
	code:     string,
	message:  string,
}

Part_Kind :: enum u8 {
	Printed,
	Bought,
	Board,
	Component,
}

Part_Out :: struct {
	name:      string,
	kind:      Part_Kind,
	node:      Node_Id,
	tape:      Tape,
	hash:      u64,
	xform:     Mat4,
	material:  Material_Id,
	joint:     int,
	board:     int,
	bought:    string,
	hidden:    bool,
}

Joint_Type :: enum u8 {
	Fixed,
	Revolute,
	Prismatic,
	Continuous,
}

Joint_Out :: struct {
	name:   string,
	node:   Node_Id,
	type:   Joint_Type,
	parent: int,
	child:  int,
	origin: Vec3,
	axis:   Vec3,
	min:    f32,
	max:    f32,
	value:  f32,
}

Param_Out :: struct {
	name:  string,
	label: string,
	node:  Node_Id,
	value: f64,
	min:   f64,
	max:   f64,
	step:  f64,
	is_number: bool,
}

Query_Fn :: enum u8 {
	None,
	Gap,
	Overlap,
	Volume,
	Mass,
	Size_X,
	Size_Y,
	Size_Z,
	Area,
	Drc_Errors,
	Voltage,
}

Check_Term :: struct {
	fn:       Query_Fn,
	a:        string,
	b:        string,
	constant: f64,
}

Check_Out :: struct {
	name: string,
	node: Node_Id,
	lhs:  Check_Term,
	rhs:  Check_Term,
	op:   Expr_Op,
	done: bool,
	pass: bool,
	got:  f64,
	want: f64,
}

Pad_Shape :: enum u8 {
	Rect,
	Round_Rect,
	Circle,
	Oval,
}

Pad :: struct {
	name:  string,
	at:    Vec2,
	size:  Vec2,
	rot:   f32,
	shape: Pad_Shape,
	drill: f32,
	net:   int,
	comp:  int,
	side:  Side,
	through: bool,
}

Side :: enum u8 {
	Top,
	Bottom,
}

Comp_Out :: struct {
	name:      string,
	node:      Node_Id,
	footprint: string,
	value:     string,
	value_num: f64,
	type:      string,
	spice:     string,
	at:        Vec2,
	rot:       f32,
	side:      Side,
	pins:      int,
	height:    f32,
	power:     f32,
	first_pad: int,
	pad_count: int,
	bounds:    Aabb,
	court:     [2]Vec2,
}

Pin_Ref :: struct {
	comp: string,
	pin:  string,
}

Net_Out :: struct {
	name:  string,
	node:  Node_Id,
	pins:  []Pin_Ref,
	width: f32,
}

Trace_Out :: struct {
	node:  Node_Id,
	net:   int,
	layer: int,
	width: f32,
	path:  []Vec2,
}

Via_Out :: struct {
	node:  Node_Id,
	net:   int,
	at:    Vec2,
	d:     f32,
	drill: f32,
}

Zone_Out :: struct {
	node:      Node_Id,
	net:       int,
	layer:     int,
	clearance: f32,
	points:    []Vec2,
}

Hole_Out :: struct {
	name: string,
	node: Node_Id,
	at:   Vec2,
	d:    f32,
}

Source_Out :: struct {
	name:  string,
	node:  Node_Id,
	a:     string,
	b:     string,
	volts: f64,
	amps:  f64,
	freq:  f64,
	duty:  f64,
	has_duty: bool,
}

Probe_Out :: struct {
	name: string,
	node: Node_Id,
	net:  string,
}

Board_Out :: struct {
	name:      string,
	node:      Node_Id,
	size:      Vec2,
	radius:    f32,
	thick:     f32,
	layers:    int,
	clearance: f32,
	mask:      Material_Id,
	xform:     Mat4,
	outline:   Tape,
	custom_outline: bool,
	comps:     [dynamic]Comp_Out,
	pads:      [dynamic]Pad,
	nets:      [dynamic]Net_Out,
	traces:    [dynamic]Trace_Out,
	vias:      [dynamic]Via_Out,
	zones:     [dynamic]Zone_Out,
	holes:     [dynamic]Hole_Out,
	sources:   [dynamic]Source_Out,
	probes:    [dynamic]Probe_Out,
	mask_copper: Material_Id,
}

Scene :: struct {
	arena:     virtual.Arena,
	revision:  u64,
	parts:     [dynamic]Part_Out,
	joints:    [dynamic]Joint_Out,
	params:    [dynamic]Param_Out,
	checks:    [dynamic]Check_Out,
	boards:    [dynamic]Board_Out,
	materials: [dynamic]Material,
	diags:     [dynamic]Diag,
}
