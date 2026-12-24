package ecad

import "core:math"
import "core:strconv"
import "core:strings"
import "z:core"

Style :: enum u8 {
	Auto,
	Resistor,
	Capacitor,
	Inductor,
	Diode,
	Led,
}

Spec :: struct {
	family:    Family,
	variant:   int,
	style:     Style,
	pins:      int,
	cols:      int,
	rows:      int,
	body:      core.Vec2,
	body_at:   core.Vec2,
	height:    f32,
	pitch:     f32,
	span:      core.Vec2,
	pad:       core.Vec2,
	pad_at:    core.Vec2,
	lead_w:    f32,
	drill:     f32,
	ep:        core.Vec2,
	ep_at:     core.Vec2,
	below:     f32,
	margin:    f32,
	default_height: f32,
}

Spec_Error :: struct {
	code:    string,
	message: string,
}

MAX_PINS :: 1024

@(private)
clamp_dim :: proc "contextless" (v, lo, hi: f32) -> f32 {
	if !(v == v) {
		return lo
	}
	return clamp(v, lo, hi)
}

@(private)
Chip_Size :: struct {
	at:     f32,
	pad:    core.Vec2,
	body:   core.Vec2,
	height: f32,
	margin: f32,
}

@(rodata, private)
CHIPS := [?]Chip_Size {
	{0.32, {0.46, 0.4}, {0.6, 0.3}, 0.23, 0.15},
	{0.51, {0.54, 0.64}, {1, 0.5}, 0.35, 0.15},
	{0.825, {0.8, 0.95}, {1.6, 0.8}, 0.45, 0.25},
	{0.9125, {1.025, 1.4}, {2, 1.25}, 0.5, 0.25},
	{1.4625, {1.125, 1.75}, {3.2, 1.6}, 0.55, 0.25},
	{1.4625, {1.125, 2.65}, {3.2, 2.5}, 0.55, 0.25},
	{2.9625, {1.225, 3.35}, {6.3, 3.2}, 0.55, 0.25},
}

@(private)
dual_body_length :: proc(variant, side: int) -> f32 {
	n := f32(side)
	switch variant {
	case 0:
		return 4.9 if side == 4 else 8.65 if side == 7 else 9.9 if side == 8 else n * 1.27 - 0.18
	case 1:
		return n * 1.27 + 0.12
	case 2:
		return 3 if side == 4 else 5 if side <= 8 && side >= 7 else 6.5 if side == 10 else 7.8 if side == 12 else 9.7 if side == 14 else n * 0.65 + 0.5
	case 3:
		return 3 if side <= 5 else n * 0.5 + 0.04
	case 4:
		return 6.2 if side == 8 || side == 7 else 7.2 if side == 10 else 8.2 if side == 12 else 10.2 if side == 14 else n * 0.65 + 0.7
	}
	return n
}

make_spec :: proc(name: string, pin_arg: int, type: string, height: f32) -> (s: Spec, err: Spec_Error) {
	parsed, ok := parse_name(name)
	if !ok {
		return s, {"unknown_footprint", strings.concatenate({"unknown footprint \"", name, "\"; closest is ", suggest_name(name)}, context.temp_allocator)}
	}
	s.family = parsed.entry.family
	s.variant = parsed.entry.variant
	s.margin = 0.25
	pins := 0
	if parsed.has_num && parsed.number >= 1 {
		pins = int(min(parsed.number, 1e6))
	} else if pin_arg > 0 {
		pins = pin_arg
	}
	switch type {
	case "r":
		s.style = .Resistor
	case "c":
		s.style = .Capacitor
	case "l":
		s.style = .Inductor
	case "d":
		s.style = .Diode
	case "led":
		s.style = .Led
	case:
		switch parsed.style {
		case 'r':
			s.style = .Resistor
		case 'c':
			s.style = .Capacitor
		case 'l':
			s.style = .Inductor
		}
	}
	if pins > MAX_PINS {
		return s, {"pin_count", "footprints are limited to 1024 pins"}
	}
	switch s.family {
	case .None:
	case .Chip:
		c := CHIPS[clamp(s.variant, 0, len(CHIPS) - 1)]
		s.pins = 2
		s.pad_at = {c.at, 0}
		s.pad = c.pad
		s.body = c.body
		s.height = c.height
		s.margin = c.margin
		if s.style == .Capacitor {
			s.height = min(c.body.y, 1.6)
		}
	case .Led_Chip:
		s.pins = 2
		s.pad_at = {0.7875, 0} if s.variant == 0 else {0.9375, 0}
		s.pad = {0.875, 0.95} if s.variant == 0 else {0.975, 1.4}
		s.body = {1.6, 0.8} if s.variant == 0 else {2, 1.25}
		s.height = 0.55 if s.variant == 0 else 0.8
		s.style = .Led
	case .Led_Round:
		s.pins = 2
		s.pitch = 2.54
		s.body = {5.8, 5.8}
		s.pad = {1.8, 1.8}
		s.drill = 0.9
		s.height = 8.6
		s.below = 3
		s.lead_w = 0.5
	case .Sot23:
		s.pins = s.variant if s.variant > 0 else 3
		if s.variant == 0 && parsed.has_num && (pins == 5 || pins == 6) {
			s.pins = pins
		}
		s.pitch = 0.95
		s.lead_w = 0.4
		if s.pins == 3 {
			s.pad_at = {0.9375, 0.95}
			s.pad = {1.475, 0.6}
			s.body = {1.3, 2.9}
			s.span = {2.4, 0}
			s.height = 1.1
		} else {
			s.pad_at = {1.1375, 0.95}
			s.pad = {1.325, 0.6}
			s.body = {1.6, 2.9}
			s.span = {2.8, 0}
			s.height = 1.45
		}
	case .Sot223:
		s.pins = 4
		s.pitch = 2.3
		s.pad_at = {3.15, 2.3}
		s.pad = {2, 1.5}
		s.ep = {2, 3.8}
		s.body = {3.5, 6.5}
		s.span = {7, 0}
		s.lead_w = 0.7
		s.height = 1.7
	case .Dpak:
		s.pins = 3
		s.pitch = 4.56
		s.pad_at = {-4.2, 2.28}
		s.pad = {2.2, 1.2}
		s.ep = {6.4, 5.8}
		s.ep_at = {2.1, 0}
		s.body = {6.1, 6.6}
		s.body_at = {0.9, 0}
		s.span = {10, 0}
		s.lead_w = 0.76
		s.height = 2.3
	case .Diode:
		s.pins = 2
		s.pad_at = {1.65, 0} if s.variant == 0 else {1.05, 0} if s.variant == 1 else {2, 0}
		s.pad = {0.9, 1.2} if s.variant == 0 else {0.6, 0.45} if s.variant == 1 else {2.5, 1.8}
		s.body = {2.7, 1.6} if s.variant == 0 else {1.7, 1.25} if s.variant == 1 else {4.3, 2.6}
		s.span = {3.65, 0} if s.variant == 0 else {2.5, 0} if s.variant == 1 else {5.1, 0}
		s.lead_w = 0.55 if s.variant == 0 else 0.3 if s.variant == 1 else 1.4
		s.height = 1.15 if s.variant == 0 else 0.95 if s.variant == 1 else 2.2
		s.style = .Diode
	case .Dual:
		if pins == 0 {
			pins = 16 if s.variant == 1 || s.variant == 2 else 20 if s.variant == 4 else 8
		}
		if pins < 4 || pins % 2 != 0 {
			return s, {"pin_count", "dual row packages need an even pin count of at least 4"}
		}
		if s.variant == 0 && pins >= 18 {
			s.variant = 1
		}
		s.pins = pins
		s.cols = pins / 2
		switch s.variant {
		case 0:
			s.pitch, s.pad_at, s.pad, s.body.x, s.span.x, s.lead_w, s.height = 1.27, {2.475, 0}, {1.95, 0.6}, 3.9, 6, 0.42, 1.75
		case 1:
			s.pitch, s.pad_at, s.pad, s.body.x, s.span.x, s.lead_w, s.height = 1.27, {4.65, 0}, {2.05, 0.6}, 7.5, 10.3, 0.42, 2.65
		case 2:
			s.pitch, s.pad_at, s.pad, s.body.x, s.span.x, s.lead_w, s.height = 0.65, {2.8625, 0}, {1.475, 0.4}, 4.4, 6.4, 0.25, 1.2
		case 3:
			s.pitch, s.pad_at, s.pad, s.body.x, s.span.x, s.lead_w, s.height = 0.65 if pins <= 8 else 0.5, {2.1125, 0}, {1.625, 0.4 if pins <= 8 else 0.3}, 3, 4.9, 0.3 if pins <= 8 else 0.22, 1.1
		case 4:
			s.pitch, s.pad_at, s.pad, s.body.x, s.span.x, s.lead_w, s.height = 0.65, {3.6, 0}, {1.75, 0.45}, 5.3, 7.8, 0.3, 2
		}
		s.body.y = dual_body_length(s.variant, s.cols)
		if parsed.has_ep {
			s.ep = {min(parsed.ep.x, parsed.ep.y), max(parsed.ep.x, parsed.ep.y)}
			s.ep.x = clamp_dim(s.ep.x, 0.2, 2 * (s.pad_at.x - s.pad.x / 2) - 0.4)
			s.ep.y = clamp_dim(s.ep.y, 0.2, s.body.y)
		}
	case .Qfn:
		if s.variant == 1 && (pins == 0 || pins == 40) {
			pins = 40
			s.pins = 40
			s.cols, s.rows = 8, 12
			s.body = {5, 7}
			s.pitch = 0.5
			s.ep = {3.3, 5.3}
		} else {
			if pins == 0 {
				pins = 32
			}
			if pins < 8 || pins % 4 != 0 {
				return s, {"pin_count", "qfn needs a multiple of 4 pins, at least 8"}
			}
			s.pins = pins
			side := pins / 4
			s.cols, s.rows = side, side
			s.pitch = 0.5 if pins <= 48 || pins == 64 else 0.4
			if parsed.pitch > 0 {
				s.pitch = clamp_dim(parsed.pitch, 0.3, 1.27)
			}
			need := f32(side) * s.pitch + 1
			size := f32(9) if pins == 64 && parsed.pitch == 0 else max(math.ceil(need - 0.01), 2)
			if parsed.has_dims {
				size = max(parsed.dims.x, need)
			}
			s.body = {size, size}
			s.ep = 1.7 if size <= 3 else 2.6 if size <= 4 else 3.1 if size <= 5 else 4.6 if size <= 6 else 5.15 if size <= 7 else size - 2
			if pins == 56 {
				s.ep = 3.2
			}
			if parsed.has_ep {
				limit := size - 1.3
				s.ep = {clamp_dim(parsed.ep.x, 0.2, limit), clamp_dim(parsed.ep.y, 0.2, limit)}
			}
			s.ep.x = min(s.ep.x, size - 1.3)
			s.ep.y = min(s.ep.y, size - 1.3)
		}
		s.pad = {0.875, s.pitch * 0.5}
		s.pad_at = s.body / 2 - 0.0625
		s.lead_w = s.pitch * 0.5
		s.height = 0.85
	case .Lqfp:
		if pins == 0 {
			pins = 48
		}
		if pins < 16 || pins % 4 != 0 {
			return s, {"pin_count", "lqfp needs a multiple of 4 pins, at least 16"}
		}
		s.pins = pins
		side := pins / 4
		s.cols, s.rows = side, side
		s.pitch = 0.8 if pins <= 44 else 0.5
		if parsed.pitch > 0 {
			s.pitch = clamp_dim(parsed.pitch, 0.3, 1.27)
		}
		size: f32
		switch pins {
		case 32, 48:
			size = 7
		case 44, 64, 52:
			size = 10
		case 80:
			size = 12
		case 100:
			size = 14
		case 144:
			size = 20
		case 176:
			size = 24
		case 208:
			size = 28
		}
		size = max(size, math.ceil(f32(side) * s.pitch + 0.5))
		if parsed.has_dims {
			size = max(parsed.dims.x, f32(side) * s.pitch + 0.5)
		}
		s.body = {size, size}
		s.span = s.body + 2
		s.pad = {1.475, 0.55 if s.pitch >= 0.8 else s.pitch * 0.6}
		s.pad_at = s.body / 2 + 0.6625
		s.lead_w = 0.37 if s.pitch >= 0.8 else s.pitch * 0.44
		s.height = 1.6
	case .Bga:
		if pins == 0 {
			pins = 64
		}
		s.pins = pins
		s.cols = int(math.ceil(math.sqrt(f32(pins))))
		s.rows = (pins + s.cols - 1) / s.cols
		if s.cols * s.rows != pins {
			for c := s.cols; c <= 2 * s.cols && c <= pins; c += 1 {
				if pins % c == 0 && c <= 2 * (pins / c) {
					s.cols = c
					s.rows = pins / c
					break
				}
			}
		}
		s.pitch = 0.8
		if parsed.pitch > 0 {
			s.pitch = clamp_dim(parsed.pitch, 0.3, 1.5)
		}
		s.pad = s.pitch * 0.5
		s.body = {math.ceil((f32(s.cols) * s.pitch + 1) * 2) / 2, math.ceil((f32(s.rows) * s.pitch + 1) * 2) / 2}
		s.height = 1.2
	case .Usbc:
		s.pins = 16
		s.body = {8.94, 7.3}
		s.height = 3.26
		s.below = 1
	case .Jst_Ph:
		s.pins = pins if pins > 0 else 2
		s.pitch = 2
		s.pad = {1.2, 1.75}
		s.drill = 0.75
		s.body = {f32(s.pins - 1) * 2 + 3.9, 4.5}
		s.body_at = {0, -0.55}
		s.height = 6
		s.lead_w = 0.5
		s.below = 3.4
		s.margin = 0.5
	case .Jst_Sh:
		s.pins = pins if pins > 0 else 4
		s.pitch = 1
		s.pad = {0.6, 1.55}
		s.pad_at = {0, 2}
		s.body = {f32(s.pins - 1) + 3, 4.25}
		s.body_at = {0, -0.45}
		s.height = 2.95
		s.lead_w = 0.2
		s.margin = 0.5
	case .Header:
		s.pitch = 2.54
		if parsed.pitch > 0 {
			s.pitch = clamp_dim(parsed.pitch, 1, 5.08)
		}
		s.rows = 1
		s.cols = pins if pins > 0 else 4
		if parsed.has_dims {
			a, b := int(min(parsed.dims.x, 1024)), int(min(parsed.dims.y, 1024))
			s.rows = clamp(min(a, b), 1, 2)
			s.cols = max(max(a, b), 1)
		}
		s.pins = s.rows * s.cols
		if s.pins > MAX_PINS {
			return s, {"pin_count", "footprints are limited to 1024 pins"}
		}
		scale := s.pitch / 2.54
		s.pad = 1.7 * scale
		s.drill = 1 * scale
		s.lead_w = 0.64 * scale
		s.body = {f32(s.cols) * s.pitch, f32(s.rows) * s.pitch}
		s.height = 11
		s.below = 3
		s.margin = 0.5
	case .Screw:
		s.pins = pins if pins > 0 else 2
		s.pitch = 5.08
		if parsed.pitch > 0 {
			s.pitch = clamp_dim(parsed.pitch, 3.5, 10.16)
		}
		s.pad = 2.6
		s.drill = 1.3
		s.body = {f32(s.pins) * s.pitch, 9.8}
		s.body_at = {0, 0.3}
		s.height = 14
		s.lead_w = 0.9
		s.below = 3.5
		s.margin = 0.5
	case .Crystal:
		s.pins = 4
		s.pad_at = {1.1, 0.85}
		s.pad = {1.4, 1.2}
		s.body = {3.2, 2.5}
		s.height = 0.75
	case .Switch:
		s.pins = 4
		s.pad_at = {3.975, 2.25}
		s.pad = {1.55, 1.3}
		s.body = {6, 6}
		s.span = {9, 0}
		s.lead_w = 0.7
		s.height = 4.3
	case .Electrolytic:
		d := f32(6.3)
		if parsed.has_dims {
			d = parsed.dims.x
		} else if parsed.has_num {
			d = parsed.number
		}
		d = clamp_dim(d, 4, 18)
		s.pins = 2
		length := f32(2.6) if d <= 4 else 3 if d <= 5 else 3.5 if d <= 6.3 else 4 if d <= 8 else 4.4 + (d - 10) * 0.3
		s.pad = {length, 1.6 if d <= 6.3 else 2.5}
		inner := 0.5 + (d - 4) * 0.2
		s.pad_at = {inner + length / 2, 0}
		s.body = d + 0.3
		s.height = 5.4 if d <= 6.3 else 10.2 if d <= 10 else 16
		if parsed.has_dims {
			s.height = clamp_dim(parsed.dims.y, 3, 40)
		}
	case .Inductor:
		size := f32(4)
		if parsed.has_dims {
			size = parsed.dims.x
		} else if parsed.has_num {
			size = parsed.number
		}
		size = clamp_dim(size, 2, 20)
		s.pins = 2
		s.pad = {size * 0.35, size * 0.95}
		s.pad_at = {size * 0.375, 0}
		s.body = size
		s.height = clamp_dim(size * 0.5, 1, 8)
		s.style = .Inductor
	case .Module:
		s.pins = 39
		s.pitch = 1.27
		s.body = {18, 25.5}
		s.body_at = {0, 2.995}
		s.height = 3.1
	case .Barrel:
		s.pins = 3
		s.body = {14.2, 9}
		s.body_at = {-6.6, 0}
		s.height = 11
		s.below = 3.4
		s.margin = 0.5
	}
	s.default_height = s.height
	if height > 0 && height == height {
		s.height = clamp(height, 0.05, 1000)
	}
	return s, {}
}

@(private)
put_pad :: proc(l: ^[dynamic]core.Pad, name: string, x, y, w, h: f32, shape: core.Pad_Shape, drill: f32 = 0) {
	append(l, core.Pad{name = name, at = {x, y}, size = {w, h}, shape = shape, drill = drill, net = -1, through = drill > 0})
}

@(private)
pin_name :: proc(n: int) -> string {
	buf: [16]u8
	return strings.clone(strconv.write_int(buf[:], i64(n), 10))
}

@(private)
bga_row_name :: proc(row, col: int) -> string {
	letters := "ABCDEFGHJKLMNPRTUVWY"
	buf: [16]u8
	n := 0
	if row >= len(letters) {
		buf[0] = letters[(row / len(letters) - 1) % len(letters)]
		n = 1
	}
	buf[n] = letters[row % len(letters)]
	n += 1
	digits := strconv.write_int(buf[n:], i64(col + 1), 10)
	return strings.clone(string(buf[:n + len(digits)]))
}

@(private, rodata)
USB_PADS := [?]struct {
	name: string,
	x:    f32,
	w:    f32,
} {
	{"GND", -3.25, 0.6},
	{"VBUS", -2.45, 0.6},
	{"SBU2", -1.75, 0.3},
	{"CC1", -1.25, 0.3},
	{"D-", -0.75, 0.3},
	{"D+", -0.25, 0.3},
	{"D-", 0.25, 0.3},
	{"D+", 0.75, 0.3},
	{"SBU1", 1.25, 0.3},
	{"CC2", 1.75, 0.3},
	{"VBUS", 2.45, 0.6},
	{"GND", 3.25, 0.6},
}

make_pads :: proc(s: ^Spec, l: ^[dynamic]core.Pad) {
	switch s.family {
	case .None:
	case .Chip, .Led_Chip, .Diode, .Electrolytic, .Inductor:
		shape := core.Pad_Shape.Round_Rect
		polar := s.family == .Led_Chip || s.family == .Diode || s.style == .Led || s.style == .Diode
		put_pad(l, "1", -s.pad_at.x, 0, s.pad.x, s.pad.y, .Rect if polar else shape)
		put_pad(l, "2", s.pad_at.x, 0, s.pad.x, s.pad.y, shape)
	case .Led_Round:
		put_pad(l, "1", -1.27, 0, s.pad.x, s.pad.y, .Rect, s.drill)
		put_pad(l, "2", 1.27, 0, s.pad.x, s.pad.y, .Circle, s.drill)
	case .Sot23:
		x, y := s.pad_at.x, s.pad_at.y
		if s.pins == 3 {
			put_pad(l, "1", -x, y, s.pad.x, s.pad.y, .Round_Rect)
			put_pad(l, "2", -x, -y, s.pad.x, s.pad.y, .Round_Rect)
			put_pad(l, "3", x, 0, s.pad.x, s.pad.y, .Round_Rect)
			return
		}
		put_pad(l, "1", -x, y, s.pad.x, s.pad.y, .Round_Rect)
		put_pad(l, "2", -x, 0, s.pad.x, s.pad.y, .Round_Rect)
		put_pad(l, "3", -x, -y, s.pad.x, s.pad.y, .Round_Rect)
		put_pad(l, "4", x, -y, s.pad.x, s.pad.y, .Round_Rect)
		if s.pins == 5 {
			put_pad(l, "5", x, y, s.pad.x, s.pad.y, .Round_Rect)
		} else {
			put_pad(l, "5", x, 0, s.pad.x, s.pad.y, .Round_Rect)
			put_pad(l, "6", x, y, s.pad.x, s.pad.y, .Round_Rect)
		}
	case .Sot223:
		for i in 0 ..< 3 {
			put_pad(l, pin_name(i + 1), -s.pad_at.x, (1 - f32(i)) * s.pitch, s.pad.x, s.pad.y, .Round_Rect)
		}
		put_pad(l, "4", s.pad_at.x, 0, s.ep.x, s.ep.y, .Round_Rect)
	case .Dpak:
		put_pad(l, "1", s.pad_at.x, s.pad_at.y, s.pad.x, s.pad.y, .Round_Rect)
		put_pad(l, "2", s.ep_at.x, 0, s.ep.x, s.ep.y, .Round_Rect)
		put_pad(l, "3", s.pad_at.x, -s.pad_at.y, s.pad.x, s.pad.y, .Round_Rect)
	case .Dual:
		top := f32(s.cols - 1) * s.pitch / 2
		for i in 0 ..< s.cols {
			put_pad(l, pin_name(i + 1), -s.pad_at.x, top - f32(i) * s.pitch, s.pad.x, s.pad.y, .Round_Rect)
		}
		for i in 0 ..< s.cols {
			put_pad(l, pin_name(s.cols + i + 1), s.pad_at.x, -top + f32(i) * s.pitch, s.pad.x, s.pad.y, .Round_Rect)
		}
		if s.ep.x > 0 {
			put_pad(l, pin_name(s.pins + 1), 0, 0, s.ep.x, s.ep.y, .Rect)
		}
	case .Qfn, .Lqfp:
		tx := f32(s.cols - 1) * s.pitch / 2
		ty := f32(s.rows - 1) * s.pitch / 2
		n := 1
		for i in 0 ..< s.rows {
			put_pad(l, pin_name(n), -s.pad_at.x, ty - f32(i) * s.pitch, s.pad.x, s.pad.y, .Round_Rect)
			n += 1
		}
		for i in 0 ..< s.cols {
			put_pad(l, pin_name(n), -tx + f32(i) * s.pitch, -s.pad_at.y, s.pad.y, s.pad.x, .Round_Rect)
			n += 1
		}
		for i in 0 ..< s.rows {
			put_pad(l, pin_name(n), s.pad_at.x, -ty + f32(i) * s.pitch, s.pad.x, s.pad.y, .Round_Rect)
			n += 1
		}
		for i in 0 ..< s.cols {
			put_pad(l, pin_name(n), tx - f32(i) * s.pitch, s.pad_at.y, s.pad.y, s.pad.x, .Round_Rect)
			n += 1
		}
		if s.family == .Qfn {
			put_pad(l, pin_name(n), 0, 0, s.ep.x, s.ep.y, .Rect)
		}
	case .Bga:
		for i in 0 ..< s.pins {
			row, col := i / s.cols, i % s.cols
			x := (f32(col) - f32(s.cols - 1) / 2) * s.pitch
			y := (f32(s.rows - 1) / 2 - f32(row)) * s.pitch
			put_pad(l, bga_row_name(row, col), x, y, s.pad.x, s.pad.y, .Circle)
		}
	case .Usbc:
		for p in USB_PADS {
			put_pad(l, p.name, p.x, 4.045, p.w, 1.45, .Rect)
		}
		for side in ([2]f32{-1, 1}) {
			put_pad(l, "SHIELD", side * 4.32, 3.13, 1, 2.1, .Oval, 0.6)
			put_pad(l, "SHIELD", side * 4.32, -1.05, 1, 1.6, .Oval, 0.6)
			put_pad(l, "", side * 2.89, 2.6, 0.65, 0.65, .Circle, 0.65)
		}
	case .Jst_Ph:
		x0 := -f32(s.pins - 1) * s.pitch / 2
		for i in 0 ..< s.pins {
			put_pad(l, pin_name(i + 1), x0 + f32(i) * s.pitch, 0, s.pad.x, s.pad.y, .Rect if i == 0 else .Oval, s.drill)
		}
	case .Jst_Sh:
		x0 := -f32(s.pins - 1) * s.pitch / 2
		for i in 0 ..< s.pins {
			put_pad(l, pin_name(i + 1), x0 + f32(i) * s.pitch, s.pad_at.y, s.pad.x, s.pad.y, .Round_Rect)
		}
		put_pad(l, "MP", x0 - 1.3, -1.875, 1.2, 1.8, .Round_Rect)
		put_pad(l, "MP", -x0 + 1.3, -1.875, 1.2, 1.8, .Round_Rect)
	case .Header:
		x0 := -f32(s.cols - 1) * s.pitch / 2
		y0 := f32(s.rows - 1) * s.pitch / 2
		for i in 0 ..< s.pins {
			put_pad(l, pin_name(i + 1), x0 + f32(i / s.rows) * s.pitch, y0 - f32(i % s.rows) * s.pitch, s.pad.x, s.pad.y, .Rect if i == 0 else .Circle, s.drill)
		}
	case .Screw:
		x0 := -f32(s.pins - 1) * s.pitch / 2
		for i in 0 ..< s.pins {
			put_pad(l, pin_name(i + 1), x0 + f32(i) * s.pitch, 0, s.pad.x, s.pad.y, .Rect if i == 0 else .Circle, s.drill)
		}
	case .Crystal:
		put_pad(l, "1", -s.pad_at.x, -s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "2", s.pad_at.x, -s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "3", s.pad_at.x, s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "4", -s.pad_at.x, s.pad_at.y, s.pad.x, s.pad.y, .Rect)
	case .Switch:
		put_pad(l, "1", -s.pad_at.x, s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "1", s.pad_at.x, s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "2", -s.pad_at.x, -s.pad_at.y, s.pad.x, s.pad.y, .Rect)
		put_pad(l, "2", s.pad_at.x, -s.pad_at.y, s.pad.x, s.pad.y, .Rect)
	case .Module:
		for i in 0 ..< 14 {
			put_pad(l, pin_name(i + 1), -8.5, 8.255 - f32(i) * 1.27, 2, 0.9, .Rect)
		}
		for i in 0 ..< 10 {
			put_pad(l, pin_name(i + 15), -5.715 + f32(i) * 1.27, -9.255, 0.9, 2, .Rect)
		}
		for i in 0 ..< 14 {
			put_pad(l, pin_name(i + 25), 8.5, -8.255 + f32(i) * 1.27, 2, 0.9, .Rect)
		}
		put_pad(l, "39", -1, 0.755, 5, 5, .Rect)
	case .Barrel:
		put_pad(l, "1", 0, 0, 3.5, 3.5, .Rect, 1)
		put_pad(l, "2", -6, 0, 3, 3.5, .Round_Rect, 1)
		put_pad(l, "3", -3, -4.7, 3.5, 3.5, .Round_Rect, 1)
	}
}

@(private)
Alias :: struct {
	name: string,
	pin:  string,
}

@(private, rodata)
MODULE_ALIASES := [?]Alias {
	{"GND", "1"}, {"GND", "15"}, {"GND", "38"}, {"GND", "39"}, {"3V3", "2"}, {"VCC", "2"}, {"VDD", "2"}, {"EN", "3"},
	{"IO36", "4"}, {"IO39", "5"}, {"IO34", "6"}, {"IO35", "7"}, {"IO32", "8"}, {"IO33", "9"}, {"IO25", "10"}, {"IO26", "11"},
	{"IO27", "12"}, {"IO14", "13"}, {"IO12", "14"}, {"IO13", "16"}, {"IO15", "23"}, {"IO2", "24"}, {"IO0", "25"}, {"IO4", "26"},
	{"IO16", "27"}, {"IO17", "28"}, {"IO5", "29"}, {"IO18", "30"}, {"IO19", "31"}, {"IO21", "33"}, {"RXD0", "34"}, {"TXD0", "35"},
	{"RX", "34"}, {"TX", "35"}, {"IO22", "36"}, {"IO23", "37"},
}

@(private, rodata)
USB_ALIASES := [?]struct {
	name:  string,
	index: int,
} {
	{"A1", 0}, {"B12", 0}, {"A4", 1}, {"B9", 1}, {"B8", 2}, {"A5", 3}, {"B7", 4}, {"A6", 5}, {"A7", 6}, {"B6", 7}, {"A8", 8}, {"B5", 9}, {"B4", 10}, {"A9", 10}, {"B1", 11}, {"A12", 11},
}

pad_matches :: proc(s: ^Spec, pad_name: string, index: int, pin: string) -> bool {
	if len(pad_name) == 0 || len(pin) == 0 {
		return false
	}
	if strings.equal_fold(pad_name, pin) {
		return true
	}
	#partial switch s.family {
	case .Usbc:
		for a in USB_ALIASES {
			if a.index == index && strings.equal_fold(a.name, pin) {
				return true
			}
		}
		return pad_name == "SHIELD" && (strings.equal_fold(pin, "SH") || strings.equal_fold(pin, "SHELL") || strings.equal_fold(pin, "S1"))
	case .Module:
		wanted := pin
		if len(pin) > 4 && strings.equal_fold(pin[:4], "GPIO") {
			wanted = pin[2:]
		}
		for a in MODULE_ALIASES {
			if a.pin == pad_name && strings.equal_fold(a.name, wanted) {
				return true
			}
		}
	case .Diode, .Led_Chip, .Led_Round:
		return polar_alias(pad_name, pin)
	case .Chip:
		return (s.style == .Led || s.style == .Diode) && polar_alias(pad_name, pin)
	case .Electrolytic:
		return pad_name == "1" && pin == "+" || pad_name == "2" && pin == "-"
	case .Barrel:
		return pad_name == "1" && (pin == "+" || strings.equal_fold(pin, "TIP")) || pad_name == "2" && (pin == "-" || strings.equal_fold(pin, "GND") || strings.equal_fold(pin, "SLEEVE"))
	case .Qfn, .Dual:
		return index == s.pins && (strings.equal_fold(pin, "EP") || strings.equal_fold(pin, "PAD"))
	case .Sot223:
		return pad_name == "4" && strings.equal_fold(pin, "TAB")
	case .Dpak:
		return pad_name == "2" && (pin == "4" || strings.equal_fold(pin, "TAB"))
	}
	return false
}

@(private)
polar_alias :: proc(pad_name, pin: string) -> bool {
	return pad_name == "1" && (strings.equal_fold(pin, "K") || pin == "-") || pad_name == "2" && (strings.equal_fold(pin, "A") || pin == "+")
}
