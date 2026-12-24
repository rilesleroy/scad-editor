package ecad

import "z:core"

Stroke :: struct {
	a:     core.Vec2,
	b:     core.Vec2,
	width: f32,
	side:  core.Side,
	node:  core.Node_Id,
}

@(private)
glyph_text :: proc(c: u8) -> string {
	switch c {
	case '0':
		return "100105163645413010|0145"
	case '1':
		return "152620|1030"
	case '2':
		return "0516364544430040"
	case '3':
		return "05163645443313|334241301001"
	case '4':
		return "30360242"
	case '5':
		return "460603334241301001"
	case '6':
		return "4536160501103041423303"
	case '7':
		return "064610"
	case '8':
		return "13040516364544331302011030414233"
	case '9':
		return "0110304145361605041343"
	case 'A':
		return "0004264440|0242"
	case 'B':
		return "00063645443342413000|0333"
	case 'C':
		return "4536160501103041"
	case 'D':
		return "00062644422000"
	case 'E':
		return "46060040|0333"
	case 'F':
		return "460600|0333"
	case 'G':
		return "45361605011030414323"
	case 'H':
		return "0006|4046|0343"
	case 'I':
		return "1030|1636|2026"
	case 'J':
		return "4641301001"
	case 'K':
		return "0006|4602|1340"
	case 'L':
		return "060040"
	case 'M':
		return "0006234640"
	case 'N':
		return "00064046"
	case 'O':
		return "100105163645413010"
	case 'P':
		return "00063645443303"
	case 'Q':
		return "100105163645413010|2240"
	case 'R':
		return "00063645443303|2340"
	case 'S':
		return "453616050413334241301001"
	case 'T':
		return "0646|2620"
	case 'U':
		return "060110304146"
	case 'V':
		return "062046"
	case 'W':
		return "0610233046"
	case 'X':
		return "0046|0640"
	case 'Y':
		return "062346|2320"
	case 'Z':
		return "06460040"
	case '-':
		return "1333"
	case '+':
		return "0343|2125"
	case '_':
		return "0040"
	case '.':
		return "2021"
	case '/':
		return "0046"
	}
	return ""
}

TEXT_ADVANCE :: f32(5.6)

text_width :: proc(text: string, height: f32) -> f32 {
	return (f32(len(text)) * TEXT_ADVANCE - (TEXT_ADVANCE - 4)) * height / 6 if len(text) > 0 else 0
}

text_strokes :: proc(out: ^[dynamic]Stroke, text: string, center: core.Vec2, height: f32, side: core.Side, node: core.Node_Id) {
	scale := height / 6
	flip: f32 = -1 if side == .Bottom else 1
	left := center - {flip * text_width(text, height) / 2, height / 2}
	width := height * 0.15
	for i in 0 ..< len(text) {
		c := text[i]
		if c >= 'a' && c <= 'z' {
			c -= 32
		}
		pen := glyph_text(c)
		have := false
		last: core.Vec2
		k := 0
		for k < len(pen) {
			if pen[k] == '|' {
				have = false
				k += 1
				continue
			}
			x := pen[k]
			k += 1
			if k >= len(pen) || pen[k] == '|' {
				break
			}
			p := left + core.Vec2{flip * (f32(i) * TEXT_ADVANCE + f32(x - '0')), f32(pen[k] - '0')} * scale
			k += 1
			if have {
				append(out, Stroke{last, p, width, side, node})
			}
			last = p
			have = true
		}
	}
}
