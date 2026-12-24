package ecad

import "core:math"
import "core:math/linalg"
import "z:core"

@(private)
Builder :: struct {
	instrs:  [dynamic]core.Instr,
	params:  [dynamic]f32,
	points:  u16,
	dists:   u16,
	result:  u16,
	started: bool,
	bounds:  core.Aabb,
}

@(private)
Tint :: enum u8 {
	Epoxy,
	Ceramic,
	Tin,
	Gold,
	Steel,
	Alu,
	Silk,
	Led,
	White,
	Black,
	Lens,
	Fr4,
	Mask,
	Green,
	Rubber,
}

@(private)
TINT_NAMES := [Tint]string {
	.Epoxy = "epoxy",
	.Ceramic = "ceramic",
	.Tin = "tin",
	.Gold = "gold",
	.Steel = "stainless",
	.Alu = "alu_6061",
	.Silk = "silk",
	.Led = "led",
	.White = "nylon",
	.Black = "abs",
	.Lens = "pc",
	.Fr4 = "fr4",
	.Mask = "mask_black",
	.Green = "mask_green",
	.Rubber = "rubber",
}

@(private)
builtin_material :: proc(name: string) -> core.Material_Id {
	for m, i in core.MATERIALS {
		if m.name == name {
			return core.Material_Id(i)
		}
	}
	return 0
}

@(private)
emit :: proc(b: ^Builder, op: core.Tape_Op, a, second: u16, point: bool, params: []f32, count: int = 0, tint := Tint.Epoxy, label := false) -> u16 {
	ins := core.Instr {
		op    = op,
		a     = a,
		b     = second,
		count = u16(count),
		param = u32(len(b.params)),
	}
	if label {
		ins.material = builtin_material(TINT_NAMES[tint])
	}
	if point {
		ins.out = b.points
		b.points += 1
	} else {
		ins.out = b.dists
		b.dists += 1
	}
	append(&b.params, ..params)
	append(&b.instrs, ins)
	return ins.out
}

@(private)
shift :: proc(b: ^Builder, p: u16, x, y, z: f32) -> u16 {
	return emit(b, .Point_Rigid, p, 0, true, {1, 0, 0, 0, 1, 0, 0, 0, 1, -x, -y, -z})
}

@(private)
turn :: proc(b: ^Builder, p: u16, rows: matrix[3, 3]f32, at: core.Vec3) -> u16 {
	t := rows * at
	return emit(
		b,
		.Point_Rigid,
		p,
		0,
		true,
		{rows[0, 0], rows[0, 1], rows[0, 2], rows[1, 0], rows[1, 1], rows[1, 2], rows[2, 0], rows[2, 1], rows[2, 2], -t.x, -t.y, -t.z},
	)
}

@(private)
mirror :: proc(b: ^Builder, p: u16, n: core.Vec3) -> u16 {
	return emit(b, .Point_Mirror, p, 0, true, {n.x, n.y, n.z})
}

@(private)
fold :: proc(b: ^Builder, point: u16, count: int, pitch: f32, axis: core.Vec3) -> u16 {
	p := point
	n := count
	for n > 1 {
		p = mirror(b, p, axis)
		center: f32
		if n % 2 == 0 {
			n /= 2
			center = pitch / 2 + f32(n - 1) * pitch / 2
		} else {
			n = (n + 1) / 2
			center = f32(n - 1) * pitch / 2
		}
		p = shift(b, p, axis.x * center, axis.y * center, axis.z * center)
	}
	return p
}

@(private)
box :: proc(b: ^Builder, p: u16, x, y, z, r: f32, tint: Tint) -> u16 {
	return emit(b, .Box, p, 0, false, {x, y, z, clamp(r, 0, min(x, y, z))}, tint = tint, label = true)
}

@(private)
box_at :: proc(b: ^Builder, p: u16, c, h: core.Vec3, r: f32, tint: Tint) -> u16 {
	return box(b, shift(b, p, c.x, c.y, c.z), h.x, h.y, h.z, r, tint)
}

@(private)
cyl_at :: proc(b: ^Builder, p: u16, c: core.Vec3, r, half, edge: f32, tint: Tint) -> u16 {
	return emit(b, .Cylinder, shift(b, p, c.x, c.y, c.z), 0, false, {r, half, clamp(edge, 0, min(r, half))}, tint = tint, label = true)
}

@(private)
capsule :: proc(b: ^Builder, p: u16, from, to: core.Vec3, r: f32, tint: Tint) -> u16 {
	return emit(b, .Capsule, p, 0, false, {from.x, from.y, from.z, to.x, to.y, to.z, r}, tint = tint, label = true)
}

@(private)
union_of :: proc(b: ^Builder, x, y: u16) -> u16 {
	return emit(b, .Union, x, y, false, {0})
}

@(private)
cut :: proc(b: ^Builder, x, y: u16) -> u16 {
	return emit(b, .Subtract, x, y, false, {0})
}

@(private)
both :: proc(b: ^Builder, x, y: u16) -> u16 {
	return emit(b, .Intersect, x, y, false, {0})
}

@(private)
add :: proc(b: ^Builder, d: u16) {
	b.result = union_of(b, b.result, d) if b.started else d
	b.started = true
}

@(private)
grow :: proc(b: ^Builder, c, h: core.Vec3) {
	core.aabb_add(&b.bounds, c - h)
	core.aabb_add(&b.bounds, c + h)
}

@(private)
gull :: proc(b: ^Builder, p: u16, body_half, tip, seat, w: f32, tint := Tint.Tin) {
	t := f32(0.075)
	foot := clamp((tip - body_half) * 0.62, 0.1, 1)
	knee := tip - foot
	add(b, box_at(b, p, {tip - foot / 2, 0, t}, {foot / 2, w / 2, t}, 0.02, tint))
	add(b, box_at(b, p, {knee, 0, (seat + t) / 2}, {t, w / 2, (seat + t) / 2}, 0.04, tint))
	inner := body_half - 0.1
	add(b, box_at(b, p, {(knee + inner) / 2, 0, seat}, {(knee - inner) / 2 + t, w / 2, t}, 0.03, tint))
}

@(private)
pin_mark :: proc(b: ^Builder, x, y, z, r: f32) {
	add(b, cyl_at(b, 0, {x, y, z}, r, 0.012, 0, .Silk))
}

@(private)
AXIS_X :: core.Vec3{1, 0, 0}
@(private)
AXIS_Y :: core.Vec3{0, 1, 0}
@(private)
DIAGONAL :: core.Vec3{0.70710678, -0.70710678, 0}

@(private)
SWAP_XY :: matrix[3, 3]f32{
	0, 1, 0,
	-1, 0, 0,
	0, 0, 1,
}

@(private)
LAY_Y :: matrix[3, 3]f32{
	1, 0, 0,
	0, 0, 1,
	0, -1, 0,
}

@(private)
LAY_X :: matrix[3, 3]f32{
	0, 1, 0,
	0, 0, 1,
	1, 0, 0,
}

make_tape :: proc(s: ^Spec, allocator := context.allocator) -> core.Tape {
	b := Builder {
		points = 1,
		bounds = core.EMPTY_AABB,
	}
	b.instrs = make([dynamic]core.Instr, 0, 96, context.temp_allocator)
	b.params = make([dynamic]f32, 0, 512, context.temp_allocator)
	build_model(&b, s)
	t: core.Tape
	if !b.started {
		return t
	}
	t.instrs = make([]core.Instr, len(b.instrs), allocator)
	t.params = make([]f32, len(b.params), allocator)
	copy(t.instrs, b.instrs[:])
	copy(t.params, b.params[:])
	t.point_regs = int(b.points)
	t.dist_regs = int(b.dists)
	t.bounds = b.bounds
	t.lipschitz = 1
	return t
}

@(private)
build_model :: proc(b: ^Builder, s: ^Spec) {
	hx, hy := s.body.x / 2, s.body.y / 2
	h := s.height
	cx, cy := s.body_at.x, s.body_at.y
	switch s.family {
	case .None:
	case .Chip, .Led_Chip:
		side := mirror(b, 0, AXIS_X)
		cap := hx * 0.4 if hx < 2 else hx * 0.2
		if s.style == .Led {
			base := h * 0.4
			add(b, box_at(b, 0, {0, 0, base / 2}, {hx - 0.02, hy - 0.01, base / 2}, 0.01, .White))
			add(b, box_at(b, 0, {0, 0, base + (h - base) / 2 - 0.01}, {hx - cap, hy - 0.03, (h - base) / 2 + 0.01}, 0.05, .Lens))
			add(b, box_at(b, 0, {0, 0, h - 0.02}, {hx * 0.32, hy * 0.5, 0.03}, 0.01, .Led))
			add(b, box_at(b, side, {hx - cap / 2, 0, base / 2 + 0.01}, {cap / 2, hy, base / 2 + 0.01}, 0.01, .Gold))
			add(b, box_at(b, 0, {-hx + cap * 0.55, 0, base + 0.03}, {0.05, hy * 0.6, 0.012}, 0, .Green))
			grow(b, {0, 0, h / 2 + 0.01}, {hx, hy, h / 2 + 0.01})
			return
		}
		core_tint: Tint = .Ceramic
		#partial switch s.style {
		case .Resistor, .Auto:
			core_tint = .White
		case .Inductor, .Diode:
			core_tint = .Epoxy
		}
		add(b, box_at(b, 0, {0, 0, h / 2}, {hx - 0.01, hy - 0.012, h / 2 - 0.012}, 0.01, core_tint))
		if s.style == .Resistor || s.style == .Auto {
			add(b, box_at(b, 0, {0, 0, h - 0.01}, {hx - cap * 0.95, hy - 0.02, 0.018}, 0.008, .Epoxy))
		}
		if s.style == .Diode {
			add(b, box_at(b, 0, {-hx + cap * 1.4, 0, h - 0.01}, {cap * 0.2, hy - 0.02, 0.018}, 0, .Silk))
		}
		add(b, box_at(b, side, {hx - cap / 2, 0, h / 2}, {cap / 2, hy, h / 2}, min(0.05, h * 0.12), .Tin))
		grow(b, {0, 0, h / 2 + 0.005}, {hx, hy, h / 2 + 0.005})
	case .Led_Round:
		lift := f32(1)
		r := f32(2.5)
		add(b, cyl_at(b, 0, {0, 0, lift + 0.5}, 2.9, 0.5, 0.1, .Lens))
		add(b, capsule(b, 0, {0, 0, lift + r}, {0, 0, max(lift + h - r, lift + r)}, r, .Lens))
		add(b, cyl_at(b, 0, {0, 0, lift + h * 0.45}, 0.9, h * 0.16, 0.3, .Led))
		pins := fold(b, 0, 2, 2.54, AXIS_X)
		add(b, box_at(b, pins, {0, 0, (lift + 1 - s.below) / 2}, {0.25, 0.25, (lift + 1 + s.below) / 2}, 0.03, .Tin))
		grow(b, {0, 0, lift + h / 2}, {2.9, 2.9, h / 2})
		grow(b, {0, 0, (lift + 1 - s.below) / 2}, {1.52, 0.25, (lift + 1 + s.below) / 2})
		core.aabb_add(&b.bounds, {0, 0, max(lift + h, lift + 2 * r)})
	case .Sot23, .Sot223, .Dpak, .Diode, .Dual:
		stand := f32(0.1) if s.family != .Dpak else 0.02
		half := (h - stand) / 2
		add(b, box_at(b, 0, {cx, cy, stand + half}, {hx, hy, half}, min(0.08, half * 0.3), .Epoxy))
		seat := stand + half * 0.9
		tip := s.span.x / 2
		#partial switch s.family {
		case .Dual:
			side := mirror(b, 0, AXIS_X)
			row := fold(b, side, s.cols, s.pitch, AXIS_Y)
			gull(b, row, hx, tip, seat, s.lead_w)
			r := clamp(s.body.x * 0.07, 0.12, 0.35)
			pin_mark(b, -hx + r * 2.2, hy - r * 2.2, h, r)
			if s.ep.x > 0 {
				add(b, box_at(b, 0, {0, 0, stand / 2 + 0.01}, {s.ep.x / 2, s.ep.y / 2, stand / 2 + 0.01}, 0, .Tin))
			}
		case .Diode:
			side := mirror(b, 0, AXIS_X)
			gull(b, side, hx, tip, seat, s.lead_w)
			add(b, box_at(b, 0, {-hx * 0.62, 0, h}, {hx * 0.12, hy * 0.96, 0.012}, 0, .Silk))
		case .Sot23:
			if s.pins == 6 {
				row := fold(b, mirror(b, 0, AXIS_X), 3, s.pitch, AXIS_Y)
				gull(b, row, hx, tip, seat, s.lead_w)
			} else {
				left := turn(b, 0, matrix[3, 3]f32{-1, 0, 0, 0, -1, 0, 0, 0, 1}, {})
				gull(b, fold(b, left, 2 if s.pins == 3 else 3, 1.9 if s.pins == 3 else 0.95, AXIS_Y), hx, tip, seat, s.lead_w)
				gull(b, fold(b, 0, 1 if s.pins == 3 else 2, 1.9, AXIS_Y), hx, tip, seat, s.lead_w)
			}
			if s.pins > 3 {
				pin_mark(b, -hx + 0.35, hy - 0.35, h, 0.14)
			}
		case .Sot223:
			left := turn(b, 0, matrix[3, 3]f32{-1, 0, 0, 0, -1, 0, 0, 0, 1}, {})
			gull(b, fold(b, left, 3, s.pitch, AXIS_Y), hx, tip, seat, s.lead_w)
			gull(b, 0, hx, tip, seat, 3)
		case .Dpak:
			left := turn(b, 0, matrix[3, 3]f32{-1, 0, 0, 0, -1, 0, 0, 0, 1}, {})
			gull(b, fold(b, left, 2, s.pitch, AXIS_Y), hx - cx, tip, seat * 0.7, s.lead_w)
			add(b, box_at(b, 0, {1.95, 0, 0.26}, {3.05, 2.7, 0.25}, 0.03, .Tin))
		}
		grow(b, {cx, cy, h / 2 + 0.006}, {hx, hy, h / 2 + 0.006})
		grow(b, {0, 0, h / 4}, {tip, min(hy, 2.7) if s.family == .Dpak else hy, h / 4})
	case .Qfn:
		add(b, box_at(b, 0, {0, 0, h / 2 + 0.01}, {hx, hy, h / 2 - 0.01}, 0.03, .Epoxy))
		w := s.lead_w / 2
		if s.cols == s.rows && hx == hy {
			p := mirror(b, mirror(b, mirror(b, 0, AXIS_X), AXIS_Y), DIAGONAL)
			p = fold(b, p, s.rows, s.pitch, AXIS_Y)
			add(b, box_at(b, p, {hx - 0.19, 0, 0.1}, {0.2, w, 0.1}, 0.02, .Tin))
		} else {
			p := fold(b, mirror(b, 0, AXIS_X), s.rows, s.pitch, AXIS_Y)
			add(b, box_at(b, p, {hx - 0.19, 0, 0.1}, {0.2, w, 0.1}, 0.02, .Tin))
			q := fold(b, mirror(b, 0, AXIS_Y), s.cols, s.pitch, AXIS_X)
			add(b, box_at(b, q, {0, hy - 0.19, 0.1}, {w, 0.2, 0.1}, 0.02, .Tin))
		}
		add(b, box_at(b, 0, {0, 0, 0.02}, {s.ep.x / 2, s.ep.y / 2, 0.02}, 0, .Tin))
		r := clamp(hx * 0.08, 0.1, 0.3)
		pin_mark(b, -hx + 0.3 + r, hy - 0.3 - r, h, r)
		grow(b, {0, 0, h / 2 + 0.006}, {hx + 0.01, hy + 0.01, h / 2 + 0.006})
	case .Lqfp:
		stand := f32(0.1)
		half := (h - stand) / 2
		add(b, box_at(b, 0, {0, 0, stand + half}, {hx, hy, half}, 0.08, .Epoxy))
		p := mirror(b, mirror(b, mirror(b, 0, AXIS_X), AXIS_Y), DIAGONAL)
		gull(b, fold(b, p, s.rows, s.pitch, AXIS_Y), hx, s.span.x / 2, stand + half * 0.95, s.lead_w)
		r := clamp(hx * 0.09, 0.25, 0.6)
		pin_mark(b, -hx + r * 2.3, hy - r * 2.3, h, r)
		grow(b, {0, 0, h / 2 + 0.006}, {s.span.x / 2, s.span.y / 2, h / 2 + 0.006})
	case .Bga:
		r := s.pad.x * 0.6
		ball := r * 0.8
		split := ball * 2 + (h - ball * 2) * 0.3
		add(b, box_at(b, 0, {0, 0, (ball * 1.8 + split) / 2}, {hx, hy, max(split - ball * 1.8, 0.02) / 2}, 0, .Green))
		add(b, box_at(b, 0, {0, 0, (split + h) / 2}, {hx - 0.25, hy - 0.25, max(h - split, 0.04) / 2 + 0.01}, 0.05, .Epoxy))
		full_rows := s.pins / s.cols
		grid := fold(b, 0, s.cols, s.pitch, AXIS_X)
		if full_rows > 0 {
			lift := f32(s.rows - full_rows) * s.pitch / 2
			g := fold(b, shift(b, grid, 0, lift, 0), full_rows, s.pitch, AXIS_Y)
			add(b, emit(b, .Sphere, shift(b, g, 0, 0, ball), 0, false, {r}, tint = .Tin, label = true))
		}
		rest := s.pins - full_rows * s.cols
		if rest > 0 {
			x0 := -f32(s.cols - 1) * s.pitch / 2
			row := shift(b, 0, x0 + f32(rest - 1) * s.pitch / 2, -f32(s.rows - 1) * s.pitch / 2, ball)
			add(b, emit(b, .Sphere, fold(b, row, rest, s.pitch, AXIS_X), 0, false, {r}, tint = .Tin, label = true))
		}
		pin_mark(b, -hx + 0.75, hy - 0.75, h + 0.01, 0.2)
		grow(b, {0, 0, h / 2}, {hx, hy, h / 2 + 0.05})
	case .Usbc:
		usbc_model(b, s)
	case .Jst_Ph:
		wall := f32(0.5)
		outer := box_at(b, 0, {cx, cy, h / 2}, {hx, hy, h / 2}, 0.15, .White)
		inner := box_at(b, 0, {cx, cy, h / 2 + 1.5}, {hx - wall, hy - wall, h / 2}, 0.05, .White)
		slot := box_at(b, mirror(b, 0, AXIS_X), {0, cy - hy, h}, {hx * 0.4, wall * 1.5, h * 0.35}, 0.05, .White)
		add(b, cut(b, cut(b, outer, inner), slot))
		pins := fold(b, 0, s.pins, s.pitch, AXIS_X)
		top := max(h - 1.2, 1)
		add(b, box_at(b, pins, {0, 0, (top - s.below) / 2}, {0.25, 0.25, (top + s.below) / 2}, 0.06, .Tin))
		grow(b, {cx, cy, h / 2}, {hx, hy, h / 2})
		core.aabb_add(&b.bounds, {0, 0, -s.below})
	case .Jst_Sh:
		outer := box_at(b, 0, {cx, cy, h / 2 + 0.05}, {hx - 0.25, hy, h / 2 - 0.05}, 0.1, .White)
		inner := box_at(b, 0, {cx, cy - 0.8, h / 2 + 0.15}, {hx - 0.7, hy, h / 2 - 0.45}, 0.05, .White)
		add(b, cut(b, outer, inner))
		pins := fold(b, 0, s.pins, s.pitch, AXIS_X)
		add(b, box_at(b, pins, {0, 2.05, 0.1}, {s.lead_w / 2, 0.6, 0.1}, 0.03, .Tin))
		add(b, box_at(b, pins, {0, 0.6, h * 0.5}, {s.lead_w / 2, 1.3, 0.1}, 0.03, .Tin))
		side := mirror(b, 0, AXIS_X)
		add(b, box_at(b, side, {hx - 0.15, -1.6, 0.45}, {0.15, 0.75, 0.45}, 0.03, .Tin))
		grow(b, {cx, cy, h / 2}, {hx, hy, h / 2})
		core.aabb_add(&b.bounds, {0, 2.65, 0})
	case .Header:
		p := fold(b, 0, s.cols, s.pitch, AXIS_X)
		p = fold(b, p, s.rows, s.pitch, AXIS_Y)
		half := s.pitch / 2
		base := min(s.pitch, h)
		bar := box_at(b, 0, {0, 0, base / 2}, {hx, hy, base / 2}, 0, .Black)
		nib := emit(b, .Prism, shift(b, p, 0, 0, base / 2), 0, false, {half * 1.045, base}, count = 8, tint = .Black, label = true)
		add(b, both(b, bar, nib))
		w := s.lead_w / 2
		add(b, box_at(b, p, {0, 0, (h - s.below) / 2}, {w, w, (h + s.below) / 2}, w * 0.35, .Gold))
		grow(b, {0, 0, (h - s.below) / 2}, {hx, hy, (h + s.below) / 2})
	case .Screw:
		p := fold(b, 0, s.pins, s.pitch, AXIS_X)
		body := box_at(b, 0, {cx, cy, h * 0.36}, {hx, hy, h * 0.36}, 0.2, .Green)
		tower := box_at(b, 0, {cx, cy + 0.6, h * 0.5}, {hx, hy * 0.62, h * 0.5}, 0.4, .Green)
		shell := union_of(b, body, tower)
		well := cyl_at(b, p, {0, cy + 0.6, h}, 1.95, h * 0.18, 0, .Green)
		mouth := box_at(b, p, {0, cy - hy, h * 0.28}, {1.8, 2.5, 2}, 0.2, .Black)
		add(b, cut(b, cut(b, shell, well), mouth))
		screw := cyl_at(b, p, {0, cy + 0.6, h * 0.84}, 1.75, h * 0.05, 0.1, .Steel)
		groove := box_at(b, p, {0, cy + 0.6, h * 0.89}, {2, 0.25, 0.4}, 0, .Steel)
		add(b, cut(b, screw, groove))
		add(b, box_at(b, p, {0, 0, (1 - s.below) / 2}, {s.lead_w / 2, s.lead_w / 2, (1 + s.below) / 2}, 0.05, .Tin))
		grow(b, {cx, cy, h / 2}, {hx, hy, h / 2})
		core.aabb_add(&b.bounds, {0, 0, -s.below})
	case .Crystal:
		add(b, box_at(b, 0, {0, 0, h * 0.35}, {hx, hy, h * 0.35}, 0.02, .Ceramic))
		add(b, box_at(b, 0, {0, 0, h * 0.84}, {hx - 0.15, hy - 0.15, h * 0.16}, 0.08, .Steel))
		corner := mirror(b, mirror(b, 0, AXIS_X), AXIS_Y)
		add(b, box_at(b, corner, {hx - 0.45, hy - 0.4, 0.08}, {0.455, 0.405, 0.08}, 0.01, .Gold))
		grow(b, {0, 0, h / 2}, {hx + 0.005, hy + 0.005, h / 2})
	case .Switch:
		add(b, box_at(b, 0, {0, 0, 1.75}, {hx, hy, 1.7}, 0.15, .Black))
		add(b, box_at(b, 0, {0, 0, 3.5}, {hx - 0.15, hy - 0.15, 0.1}, 0.04, .Steel))
		top := max(h, 3.8)
		add(b, cyl_at(b, 0, {0, 0, (3.5 + top) / 2}, 1.75, (top - 3.5) / 2, 0.15, .Rubber))
		corner := mirror(b, mirror(b, 0, AXIS_X), AXIS_Y)
		add(b, cyl_at(b, corner, {hx - 0.8, hy - 0.8, 3.6}, 0.4, 0.12, 0.08, .Black))
		gull(b, shift(b, corner, 0, 2.25, 0), hx, s.span.x / 2, 1.2, s.lead_w)
		grow(b, {0, 0, top / 2}, {hx, hy, top / 2})
		grow(b, {0, 0, 0.7}, {s.span.x / 2, 2.6, 0.7})
	case .Electrolytic:
		r := hx - 0.15
		base := min(f32(1.2), h * 0.25)
		diamond := box_at(b, 0, {0, 0, base / 2 + 0.05}, {hx, hy, base / 2 - 0.05}, 0.05, .Epoxy)
		quarter := matrix[3, 3]f32{0.70710678, 0.70710678, 0, -0.70710678, 0.70710678, 0, 0, 0, 1}
		chamfer := box(b, turn(b, 0, quarter, {-0.2 * hx, 0, 0}), hx * 1.27, hx * 1.27, h, 0, .Epoxy)
		add(b, both(b, diamond, chamfer))
		can := cyl_at(b, 0, {0, 0, (base + h) / 2 - 0.05}, r, (h - base) / 2 + 0.05, 0.25, .Alu)
		add(b, can)
		stripe := cyl_at(b, 0, {0, 0, h - 0.1}, r - 0.25, 0.11, 0, .Epoxy)
		half_plane := box_at(b, 0, {r * 1.45, 0, h}, {r, r, 1}, 0, .Epoxy)
		add(b, both(b, stripe, half_plane))
		side := mirror(b, 0, AXIS_X)
		add(b, box_at(b, side, {hx * 0.75, 0, 0.08}, {hx * 0.45, 0.4, 0.08}, 0.02, .Tin))
		grow(b, {0, 0, h / 2 + 0.01}, {hx, hy, h / 2 + 0.01})
		grow(b, {0, 0, 0.08}, {hx * 1.2, 0.4, 0.08})
	case .Inductor:
		add(b, box_at(b, 0, {0, 0, h * 0.5 + 0.03}, {hx, hy, h * 0.5 - 0.03}, min(0.4, h * 0.2), .Epoxy))
		add(b, cyl_at(b, 0, {0, 0, h - 0.01}, hx * 0.72, 0.03, 0, .Rubber))
		side := mirror(b, 0, AXIS_X)
		add(b, box_at(b, side, {hx * 0.82, 0, h * 0.13}, {hx * 0.185, hy * 0.92, h * 0.13}, 0.05, .Tin))
		grow(b, {0, 0, h / 2 + 0.01}, {hx * 1.005, hy, h / 2 + 0.01})
	case .Module:
		module_model(b, s)
	case .Barrel:
		body := box_at(b, 0, {cx, cy, h / 2}, {hx, hy, h / 2}, 0.3, .Black)
		round := emit(b, .Cylinder, turn(b, 0, LAY_X, {cx - hx + 5, 0, h * 0.55}), 0, false, {3.2, 5.2, 0}, tint = .Black, label = true)
		add(b, cut(b, body, round))
		add(b, emit(b, .Cylinder, turn(b, 0, LAY_X, {cx - hx + 5.6, 0, h * 0.55}), 0, false, {1, 4.8, 0.3}, tint = .Steel, label = true))
		add(b, box_at(b, 0, {0, 0, -s.below / 2 + 0.5}, {0.4, 1, s.below / 2 + 0.5}, 0.05, .Tin))
		add(b, box_at(b, 0, {-6, 0, -s.below / 2 + 0.5}, {0.4, 1, s.below / 2 + 0.5}, 0.05, .Tin))
		add(b, box_at(b, 0, {-3, -4.7, -s.below / 2 + 0.5}, {1, 0.25, s.below / 2 + 0.5}, 0.05, .Tin))
		grow(b, {cx, cy, h / 2}, {hx, hy, h / 2})
		core.aabb_add(&b.bounds, {-3, -4.95, -s.below})
	}
}

@(private)
tube2 :: proc(b: ^Builder, point: u16, x, y, r, half: f32, tint: Tint) -> u16 {
	q := emit(b, .Point_Extrude, point, 0, true, {0, half, 1})
	d := emit(b, .Rect2, q, 0, false, {x, y, r}, tint = tint, label = true)
	return emit(b, .Extrude_Cap, d, point, false, {half}, tint = tint, label = true)
}

@(private)
usbc_model :: proc(b: ^Builder, s: ^Spec) {
	h := s.height
	hx, hy := s.body.x / 2, s.body.y / 2
	mid := h / 2
	outer := tube2(b, turn(b, 0, LAY_Y, {0, 0, mid}), hx, h / 2, min(1.25, h / 2), hy, .Steel)
	inner := tube2(b, turn(b, 0, LAY_Y, {0, -0.9, mid}), hx - 0.3, h / 2 - 0.3, min(1, h / 2 - 0.3), hy, .Steel)
	add(b, cut(b, outer, inner))
	add(b, box_at(b, 0, {0, hy - 1.2, mid}, {hx - 0.4, 0.9, mid - 0.35}, 0.1, .Black))
	add(b, box_at(b, 0, {0, -0.3, mid}, {3.3, 2.9, 0.35}, 0.15, .Black))
	contacts := fold(b, 0, 12, 0.5, AXIS_X)
	add(b, box_at(b, contacts, {0, -1.2, mid}, {0.13, 1.8, 0.37}, 0, .Gold))
	add(b, box_at(b, contacts, {0, 3.95, 0.1}, {0.12, 0.55, 0.1}, 0.03, .Tin))
	side := mirror(b, 0, AXIS_X)
	for y in ([2]f32{3.13, -1.05}) {
		add(b, box_at(b, side, {hx - 0.15, y, 0.3}, {0.12, 0.45, 1.25}, 0.05, .Steel))
	}
	grow(b, {0, 0, mid}, {hx, hy, mid})
	core.aabb_add(&b.bounds, {0, 4.5, -0.95})
}

@(private)
module_model :: proc(b: ^Builder, s: ^Spec) {
	hx, hy := s.body.x / 2, s.body.y / 2
	cy := s.body_at.y
	h := s.height
	board := f32(0.8)
	add(b, box_at(b, 0, {0, cy, board / 2 + 0.01}, {hx, hy, board / 2}, 0, .Mask))
	can_y := f32(-0.75)
	add(b, box_at(b, 0, {0, can_y, (board + h) / 2}, {7.9, 8.8, (h - board) / 2 + 0.05}, 0.25, .Steel))
	side := fold(b, mirror(b, 0, AXIS_X), 14, 1.27, AXIS_Y)
	add(b, box_at(b, side, {hx - 0.42, 0, board / 2 + 0.02}, {0.44, 0.45, board / 2 + 0.02}, 0.02, .Gold))
	bottom := fold(b, 0, 10, 1.27, AXIS_X)
	add(b, box_at(b, bottom, {0, cy - hy + 0.42, board / 2 + 0.02}, {0.45, 0.44, board / 2 + 0.02}, 0.02, .Gold))
	z := board + 0.025
	legs := fold(b, shift(b, 0, 1, 12, 0), 6, 2.1, AXIS_X)
	add(b, box_at(b, legs, {0, 0, z}, {0.25, 2.2, 0.02}, 0, .Gold))
	add(b, box_at(b, 0, {1, 14.2, z}, {5.5, 0.25, 0.02}, 0, .Gold))
	add(b, box_at(b, 0, {-6.6, 11.6, z}, {0.25, 2.8, 0.02}, 0, .Gold))
	add(b, box_at(b, 0, {-5.4, 14.2, z}, {1.45, 0.25, 0.02}, 0, .Gold))
	pin_mark(b, -7, 6.9, h + 0.05, 0.35)
	grow(b, {0, cy, h / 2 + 0.035}, {hx + 0.02, hy + 0.02, h / 2 + 0.035})
}

comp_tape :: proc(c: ^core.Comp_Out, allocator := context.allocator) -> core.Tape {
	s, err := make_spec(c.footprint, c.pins, model_type(c), c.height)
	if err.code != "" {
		return {}
	}
	return make_tape(&s, allocator)
}

PAD_TOP :: f32(0.05)

comp_xform :: proc(b: ^core.Board_Out, c: ^core.Comp_Out) -> core.Mat4 {
	z := board_thickness(b) / 2 + PAD_TOP
	at := core.Vec3{finite(c.at.x), finite(c.at.y), z if c.side == .Top else -z}
	m := linalg.matrix4_translate_f32(at) * linalg.matrix4_rotate_f32(finite(c.rot), {0, 0, 1})
	if c.side == .Bottom {
		m = m * linalg.matrix4_rotate_f32(math.PI, {0, 1, 0})
	}
	return b.xform * m
}
