package core

Button :: enum u8 {
	Left,
	Right,
	Middle,
}

Key_Code :: enum u8 {
	None,
	Enter,
	Escape,
	Backspace,
	Delete,
	Tab,
	Left,
	Right,
	Up,
	Down,
	Home,
	End,
	Page_Up,
	Page_Down,
	Space,
	A,
	C,
	F,
	G,
	K,
	N,
	O,
	P,
	S,
	V,
	X,
	Y,
	Z,
	Num1,
	Num2,
	Num3,
	Num4,
	Num5,
}

Mod :: enum u8 {
	Shift,
	Ctrl,
	Alt,
	Super,
}

Touch :: struct {
	id:  u64,
	pos: Vec2,
}

Input :: struct {
	size:         Vec2,
	scale:        f32,
	safe:         Vec4,
	mouse:        Vec2,
	delta:        Vec2,
	wheel:        Vec2,
	pinch:        f32,
	down:         bit_set[Button],
	pressed:      bit_set[Button],
	released:     bit_set[Button],
	keys_down:    bit_set[Key_Code],
	keys_pressed: bit_set[Key_Code],
	mods:         bit_set[Mod],
	text:         string,
	touches:      []Touch,
	is_touch:     bool,
	dropped:      []u8,
	dropped_name: string,
	time:         f64,
	dt:           f32,
	quit:         bool,
}

Http_Header :: struct {
	name:  string,
	value: string,
}

Http_Request :: struct {
	method:  string,
	url:     string,
	headers: []Http_Header,
	body:    []u8,
}

Http_Response :: struct {
	id:     u32,
	status: int,
	body:   []u8,
	error:  string,
	done:   bool,
}

Speech_State :: enum u8 {
	Unavailable,
	Idle,
	Listening,
	Failed,
}

Refusal :: enum u8 {
	Store,
	File,
	Keys,
	Speech,
	Copy,
	Online,
}

Host :: struct {
	http_start:   proc(req: Http_Request) -> u32,
	http_poll:    proc(id: u32) -> (Http_Response, bool),
	speech_start: proc(),
	speech_stop:  proc(),
	speech_poll:  proc() -> (state: Speech_State, partial: string, final: string, level: f32),
	clipboard_get: proc() -> string,
	clipboard_set: proc(s: string),
	secret_get:   proc(name: string) -> string,
	secret_set:   proc(name, value: string),
	file_save:    proc(name: string, data: []u8) -> bool,
	file_open:    proc(),
	text_input:   proc(on: bool, rect: Vec4),
	now:          proc() -> f64,
	store_get:    proc(name: string) -> []u8,
	store_set:    proc(name: string, data: []u8) -> bool,
	store_failed: proc(name: string) -> bool,
	store_clash:  proc(name: string) -> bool,
	refusal:      proc(of: Refusal) -> string,
}
