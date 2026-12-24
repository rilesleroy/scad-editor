package core

Color :: [4]f32

Layer :: enum u8 {
	Base,
	Glass,
	Overlay,
}

Prim_Kind :: enum u32 {
	Rect,
	Glyph,
	Segment,
	Glass,
	Ring,
	Bezier,
}

Prim :: struct {
	kind:     Prim_Kind,
	clip:     u32,
	radius:   f32,
	border:   f32,
	rect:     Vec4,
	uv:       Vec4,
	color:    Color,
	color2:   Color,
	glow:     Color,
	glow_radius: f32,
	softness: f32,
	press:    f32,
	merge:    u32,
}

View_Id :: distinct u32

Viewport :: struct {
	id:     View_Id,
	rect:   Vec4,
	camera: Camera,
	items:  []Draw_Item,
	grid:   bool,
	section: Vec4,
	section_on: bool,
	exposure: f32,
	shadows: bool,
}

Draw_Item :: struct {
	mesh:     u64,
	xform:    Mat4,
	tint:     Color,
	outline:  f32,
	glow:     f32,
	opacity:  f32,
	highlight: u32,
	wire_box: bool,
	bounds:   Aabb,
}

Camera :: struct {
	target:   Vec3,
	yaw:      f32,
	pitch:    f32,
	distance: f32,
	fov:      f32,
	ortho:    bool,
}

Draw_List :: struct {
	prims:     [Layer][dynamic]Prim,
	clips:     [dynamic]Vec4,
	viewports: [dynamic]Viewport,
	size:      Vec2,
	scale:     f32,
	clear:     Color,
	time:      f32,
	pointer:   Vec2,
	reduce_transparency: bool,
}

Font_Id :: enum u8 {
	Regular,
	Medium,
	Mono,
}

Glyph :: struct {
	uv:      Vec4,
	offset:  Vec2,
	size:    Vec2,
	advance: f32,
}

Font :: struct {
	ascent:  f32,
	descent: f32,
	line:    f32,
	first:   int,
	glyphs:  []Glyph,
}

Theme :: struct {
	bg:       Color,
	panel:    Color,
	line:     Color,
	text:     Color,
	muted:    Color,
	accent:   Color,
	on_accent: Color,
	alert:    Color,
}

DARK :: Theme {
	bg = {0.0039, 0.0039, 0.0039, 1},
	panel = {0.1843, 0.1961, 0.2039, 1},
	line = {0.3373, 0.3373, 0.3294, 1},
	text = {1, 1, 1, 1},
	muted = {0.6902, 0.6902, 0.6627, 1},
	accent = {0.8745, 0.9451, 0.2510, 1},
	on_accent = {0.0039, 0.0039, 0.0039, 1},
	alert = {1, 0.2078, 0.2078, 1},
}
