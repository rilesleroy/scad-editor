package test_ecad

import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:strings"
import "z:core"
import "z:ecad"

pin :: proc(text: string) -> core.Pin_Ref {
	dot := strings.index_byte(text, '.')
	return {text[:dot], text[dot + 1:]}
}

board_new :: proc(w, h: f32) -> core.Board_Out {
	return {name = "main", node = 1, size = {w, h}, thick = 1.6, layers = 2, clearance = 0.15, mask = 21, xform = 1}
}

part :: proc(b: ^core.Board_Out, name, footprint: string, at: core.Vec2 = {}, rot: f32 = 0, side := core.Side.Top, value := "", num: f64 = 0, type := "", power: f32 = 0) -> int {
	append(&b.comps, core.Comp_Out{name = name, node = core.Node_Id(100 + len(b.comps)), footprint = footprint, at = at, rot = rot * math.RAD_PER_DEG, side = side, value = value, value_num = num, type = type, power = power})
	return len(b.comps) - 1
}

net :: proc(b: ^core.Board_Out, name: string, pins: ..string) -> int {
	refs := make([]core.Pin_Ref, len(pins), runtime.heap_allocator())
	for p, i in pins {
		refs[i] = pin(p)
	}
	append(&b.nets, core.Net_Out{name = name, node = core.Node_Id(1000 + len(b.nets)), pins = refs})
	return len(b.nets) - 1
}

trace :: proc(b: ^core.Board_Out, net: int, width: f32, layer: int, path: ..core.Vec2) {
	points := make([]core.Vec2, len(path), runtime.heap_allocator())
	copy(points, path)
	append(&b.traces, core.Trace_Out{node = core.Node_Id(2000 + len(b.traces)), net = net, layer = layer, width = width, path = points})
}

via :: proc(b: ^core.Board_Out, net: int, at: core.Vec2, d: f32 = 0.6, drill: f32 = 0.3) {
	append(&b.vias, core.Via_Out{node = core.Node_Id(3000 + len(b.vias)), net = net, at = at, d = d, drill = drill})
}

zone :: proc(b: ^core.Board_Out, net: int, layer: int, clearance: f32, points: ..core.Vec2) {
	list := make([]core.Vec2, len(points), runtime.heap_allocator())
	copy(list, points)
	append(&b.zones, core.Zone_Out{node = core.Node_Id(4000 + len(b.zones)), net = net, layer = layer, clearance = clearance, points = list})
}

source :: proc(b: ^core.Board_Out, name, a, g: string, volts: f64, freq: f64 = 0, duty: f64 = -1, amps: f64 = 0) {
	append(&b.sources, core.Source_Out{name = name, node = 5000, a = a, b = g, volts = volts, amps = amps, freq = freq, duty = max(duty, 0), has_duty = duty >= 0})
}

Rig :: struct {
	scene: core.Scene,
}

rig :: proc(r: ^Rig, b: core.Board_Out) -> ^core.Board_Out {
	context.allocator = virtual.arena_allocator(&r.scene.arena)
	r.scene.boards = make([dynamic]core.Board_Out)
	r.scene.parts = make([dynamic]core.Part_Out)
	r.scene.diags = make([dynamic]core.Diag)
	r.scene.materials = make([dynamic]core.Material)
	append(&r.scene.materials, ..core.MATERIALS[:])
	append(&r.scene.boards, b)
	ecad.resolve(&r.scene)
	return &r.scene.boards[0]
}

rig_end :: proc(r: ^Rig) {
	virtual.arena_destroy(&r.scene.arena)
	free_all(context.temp_allocator)
}

count_rule :: proc(list: []ecad.Violation, rule: string) -> int {
	n := 0
	for v in list {
		n += 1 if v.rule == rule else 0
	}
	return n
}

value_of :: proc(r: ^ecad.Sim_Result, name: string, at := 0) -> f64 {
	for n, i in r.names {
		if n == name {
			return r.values[i][at]
		}
	}
	return math.nan_f64()
}

series :: proc(r: ^ecad.Sim_Result, name: string) -> []f64 {
	for n, i in r.names {
		if n == name {
			return r.values[i]
		}
	}
	return nil
}
