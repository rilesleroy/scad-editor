package zcad

import "base:runtime"
import "z:core"

MAGIC :: u32('Z') | u32('C') << 8 | u32('A') << 16 | u32('D') << 24
VERSION :: u32(1)
ALIGN :: 16
MAX_NODE_DEPTH :: 256
MAX_EXPR_DEPTH :: 512

Error :: enum u8 {
	None,
	Too_Small,
	Bad_Magic,
	Bad_Version,
	Bad_Size,
	Bad_Checksum,
	Bad_Section,
	Bad_Text,
	Bad_Node,
	Bad_Property,
	Bad_Expression,
	Bad_Mesh,
	Bad_Chat,
	Bad_Camera,
	Unsupported_Machine,
}

ERROR_TEXT := [Error]string {
	.None                = "",
	.Too_Small           = "the file is too small to be a project",
	.Bad_Magic           = "this is not a ZCAD project",
	.Bad_Version         = "this project was made by a different version",
	.Bad_Size            = "the file is cut short",
	.Bad_Checksum        = "the file is damaged",
	.Bad_Section         = "the file layout is damaged",
	.Bad_Text            = "the file holds damaged text",
	.Bad_Node            = "the file holds a damaged model tree",
	.Bad_Property        = "the file holds a damaged property",
	.Bad_Expression      = "the file holds a damaged expression",
	.Bad_Mesh            = "the file holds a damaged mesh",
	.Bad_Chat            = "the file holds damaged chat lines",
	.Bad_Camera          = "the file holds a damaged camera",
	.Unsupported_Machine = "this machine cannot read project files",
}

Project :: struct {
	doc:     core.Document,
	meshes:  [dynamic]Cached_Mesh,
	chat:    [dynamic]Chat_Line,
	camera:  core.Camera,
	name:    string,
	backing: []u8,
}

Cached_Mesh :: struct {
	hash: u64,
	mesh: core.Mesh,
	thin: bool,
}

Chat_Line :: struct {
	from_user: bool,
	text:      string,
}

Section_Id :: enum u32 {
	Nodes,
	Props,
	Exprs,
	Text,
	Meshes,
	Vertices,
	Indices,
	Chat,
	Strings,
	Camera,
}

Section :: struct {
	id:     Section_Id,
	stride: u32,
	offset: u64,
	count:  u64,
}

Header :: struct {
	magic:       u32,
	version:     u32,
	size:        u64,
	checksum:    u64,
	revision:    u64,
	name_offset: u64,
	name_length: u64,
	sections:    [Section_Id]Section,
}

Mesh_Record :: struct {
	hash:         u64,
	first_vertex: u64,
	vertex_count: u64,
	first_index:  u64,
	index_count:  u64,
	bounds:       core.Aabb,
}

THIN_MESH :: u64(1) << 63

Chat_Record :: struct {
	offset:    u64,
	length:    u64,
	from_user: u64,
}

Camera_Record :: struct {
	target:   core.Vec3,
	yaw:      f32,
	pitch:    f32,
	distance: f32,
	fov:      f32,
	ortho:    u32,
}

@(private)
STRIDES := [Section_Id]u32 {
	.Nodes    = size_of(core.Node),
	.Props    = size_of(core.Prop),
	.Exprs    = size_of(core.Expr),
	.Text     = 1,
	.Meshes   = size_of(Mesh_Record),
	.Vertices = size_of(core.Vertex),
	.Indices  = size_of(u32),
	.Chat     = size_of(Chat_Record),
	.Strings  = 1,
	.Camera   = size_of(Camera_Record),
}

project_free :: proc(p: ^Project) {
	core.doc_destroy(&p.doc)
	for &m in p.meshes {
		core.mesh_destroy(&m.mesh)
	}
	delete(p.meshes)
	delete(p.chat)
	p^ = {}
}

seal :: proc(data: []u8) {
	if len(data) >= size_of(Header) {
		h := (^Header)(raw_data(data))
		h.checksum = checksum(data)
	}
}

@(private)
CHECKSUM_START :: int(offset_of(Header, revision))

@(private)
checksum :: proc "contextless" (data: []u8) -> u64 {
	P1 :: u64(0x9e3779b185ebca87)
	P2 :: u64(0xc2b2ae3d27d4eb4f)
	a, b, c, d := P1, P2, ~P1, ~P2
	p := raw_data(data)
	#no_bounds_check {
		head := (^[4]u64)(p)
		a = (a ~ head[0]) * P1
		b = (b ~ head[1]) * P1
	}
	i := CHECKSUM_START
	n := len(data)
	#no_bounds_check for ; i + 32 <= n; i += 32 {
		w := load_lanes(p[i:])
		a = rotate(a ~ w[0], 29) * P1
		b = rotate(b ~ w[1], 29) * P1
		c = rotate(c ~ w[2], 29) * P1
		d = rotate(d ~ w[3], 29) * P1
	}
	#no_bounds_check for ; i < n; i += 1 {
		a = rotate(a ~ u64(p[i]), 29) * P2
	}
	h := rotate(a, 1) + rotate(b, 7) + rotate(c, 12) + rotate(d, 18) + u64(n)
	h = (h ~ h >> 33) * P2
	h = (h ~ h >> 29) * P1
	return h ~ h >> 32
}

@(private)
load_lanes :: #force_inline proc "contextless" (p: [^]u8) -> (w: [4]u64) {
	runtime.mem_copy_non_overlapping(&w, p, size_of(w))
	return
}

@(private)
rotate :: #force_inline proc "contextless" (v: u64, by: uint) -> u64 {
	return v << by | v >> (64 - by)
}

@(private)
align_up :: #force_inline proc "contextless" (n: int) -> int {
	return (n + ALIGN - 1) &~ (ALIGN - 1)
}

@(private)
bytes_of :: #force_inline proc "contextless" (s: []$T) -> []u8 {
	return ([^]u8)(raw_data(s))[:len(s) * size_of(T)]
}
