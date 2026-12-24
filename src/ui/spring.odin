package ui

import "base:intrinsics"
import "core:math"

SETTLE_SECONDS :: 0.2
OMEGA :: f32(34)
OMEGA_LEAD :: f32(58)
OMEGA_DIRECT :: f32(90)
EASE_RATE :: f32(15.4)
REST_DISTANCE :: f32(0.004)
REST_SPEED :: f32(0.08)

Spring :: struct($T: typeid) {
	x:  T,
	v:  T,
	to: T,
}

spring_step_scalar :: #force_inline proc(x, v: ^f32, to, omega, dt: f32) -> (moving: bool) {
	return spring_step_decay(x, v, to, omega, dt, math.exp(-omega * dt))
}

spring_step_decay :: #force_inline proc(x, v: ^f32, to, omega, dt, decay: f32) -> (moving: bool) {
	d := x^ - to
	if d == 0 && v^ == 0 {
		return false
	}
	k := (v^ + omega * d) * dt
	n := (d + k) * decay
	w := (v^ - omega * k) * decay
	crossed := (d > 0 && n < 0) || (d < 0 && n > 0)
	rest := max(REST_DISTANCE, abs(to) * 1e-6)
	if crossed || (abs(n) < rest && abs(w) < REST_SPEED) {
		x^ = to
		v^ = 0
		return false
	}
	x^ = to + n
	v^ = w
	return true
}

spring_step_array :: #force_inline proc(x, v: ^[$N]f32, to: [N]f32, omega, dt, decay: f32) -> (moving: bool) {
	for i in 0 ..< N {
		if spring_step_decay(&x[i], &v[i], to[i], omega, dt, decay) {
			moving = true
		}
	}
	return
}

spring_step :: proc(s: ^Spring($T), dt: f32, omega: f32 = OMEGA) -> (moving: bool) {
	when T == f32 {
		return spring_step_unit(&s.x, &s.v, s.to, omega, dt)
	} else {
		for i in 0 ..< len(T) {
			if spring_step_unit(&s.x[i], &s.v[i], s.to[i], omega, dt) {
				moving = true
			}
		}
		return
	}
}

spring_step_unit :: proc(x, v: ^f32, to, omega, dt: f32) -> bool {
	d := x^ - to
	if d == 0 && v^ == 0 {
		return false
	}
	decay := math.exp(-omega * dt)
	k := (v^ + omega * d) * dt
	n := (d + k) * decay
	w := (v^ - omega * k) * decay
	crossed := (d > 0 && n < 0) || (d < 0 && n > 0)
	rest := max(f32(1e-5), abs(to) * 1e-6)
	if crossed || (abs(n) < rest && abs(w) < rest * omega) {
		x^ = to
		v^ = 0
		return false
	}
	x^ = to + n
	v^ = w
	return true
}

approach :: #force_inline proc(x: ^f32, to: f32, blend: f32) -> (moving: bool) {
	d := to - x^
	if d == 0 {
		return false
	}
	if abs(d) < 0.003 {
		x^ = to
		return false
	}
	x^ += d * blend
	return true
}

ease :: proc(t: f32) -> f32 {
	return bezier_ease(clamp(t, 0, 1), 0.215, 0.62, 0.34, 1)
}

bezier_ease :: proc(t, x1, y1, x2, y2: f32) -> f32 {
	if t <= 0 || t >= 1 {
		return clamp(t, 0, 1)
	}
	lo, hi: f32 = 0, 1
	u := t
	for _ in 0 ..< 20 {
		x := cubic_at(u, x1, x2)
		if x < t {
			lo = u
		} else {
			hi = u
		}
		u = (lo + hi) * 0.5
	}
	return cubic_at(u, y1, y2)
}

@(private)
cubic_at :: #force_inline proc(u, a, b: f32) -> f32 {
	m := 1 - u
	return 3 * m * m * u * a + 3 * m * u * u * b + u * u * u
}

mix :: #force_inline proc(a, b: $T, t: f32) -> T where intrinsics.type_is_float(T) || intrinsics.type_is_array(T) {
	return a + (b - a) * T(t)
}
