package platform

import "core:strings"
import "z:core"

key_from_char :: proc(char: u8) -> core.Key_Code {
	switch char {
	case 'a', 'A':
		return .A
	case 'c', 'C':
		return .C
	case 'f', 'F':
		return .F
	case 'g', 'G':
		return .G
	case 'k', 'K':
		return .K
	case 'n', 'N':
		return .N
	case 'o', 'O':
		return .O
	case 'p', 'P':
		return .P
	case 's', 'S':
		return .S
	case 'v', 'V':
		return .V
	case 'x', 'X':
		return .X
	case 'y', 'Y':
		return .Y
	case 'z', 'Z':
		return .Z
	case '1' ..= '5':
		return core.Key_Code(u8(core.Key_Code.Num1) + char - '1')
	case ' ':
		return .Space
	}
	return .None
}

key_from_name :: proc(name: string) -> core.Key_Code {
	if len(name) == 1 {
		return key_from_char(name[0])
	}
	names := [?]struct {
		name: string,
		key:  core.Key_Code,
	} {
		{"Enter", .Enter},
		{"Escape", .Escape},
		{"Backspace", .Backspace},
		{"Delete", .Delete},
		{"Tab", .Tab},
		{"ArrowLeft", .Left},
		{"ArrowRight", .Right},
		{"ArrowUp", .Up},
		{"ArrowDown", .Down},
		{"Left", .Left},
		{"Right", .Right},
		{"Up", .Up},
		{"Down", .Down},
		{"Home", .Home},
		{"End", .End},
		{"PageUp", .Page_Up},
		{"PageDown", .Page_Down},
		{"Space", .Space},
	}
	for n in names {
		if strings.equal_fold(n.name, name) {
			return n.key
		}
	}
	return .None
}
