package core

Value :: union {
	f64,
	bool,
	string,
	[]f64,
	[]string,
}

Arg :: struct {
	name:  string,
	value: Value,
}

Tool_Param :: struct {
	name:    string,
	type:    Value_Type,
	doc:     string,
	options: string,
	req:     bool,
	min:     f64,
	max:     f64,
}

Tool_Result :: struct {
	ok:       bool,
	message:  string,
	json:     string,
	node:     Node_Id,
	changed:  bool,
}

Session :: struct {
	doc:       Document,
	scene:     ^Scene,
	selection: [dynamic]Node_Id,
	user:      rawptr,
	history:   rawptr,
}

Tool :: struct {
	name:     string,
	doc:      string,
	synonyms: string,
	params:   []Tool_Param,
	mutates:  bool,
	run:      proc(s: ^Session, args: []Arg) -> Tool_Result,
}

arg_get :: proc(args: []Arg, name: string) -> (Value, bool) {
	for a in args {
		if a.name == name {
			return a.value, true
		}
	}
	return nil, false
}
