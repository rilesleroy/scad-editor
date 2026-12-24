package brain

import "core:strings"
import "z:core"

Shape_Word :: struct {
	word: string,
	kind: core.Kind,
	flat: bool,
}

SHAPES := [?]Shape_Word {
	{"box", .Box, false},
	{"cube", .Box, false},
	{"cuboid", .Box, false},
	{"block", .Box, false},
	{"brick", .Box, false},
	{"plate", .Box, true},
	{"slab", .Box, true},
	{"sheet", .Box, true},
	{"panel", .Box, true},
	{"bar", .Box, false},
	{"square", .Box, false},
	{"rectangle", .Box, false},
	{"sphere", .Sphere, false},
	{"ball", .Sphere, false},
	{"orb", .Sphere, false},
	{"globe", .Sphere, false},
	{"ellipsoid", .Ellipsoid, false},
	{"egg", .Ellipsoid, false},
	{"oval", .Ellipsoid, false},
	{"cylinder", .Cylinder, false},
	{"rod", .Cylinder, false},
	{"tube", .Cylinder, false},
	{"pipe", .Cylinder, false},
	{"disc", .Cylinder, true},
	{"disk", .Cylinder, true},
	{"shaft", .Cylinder, false},
	{"peg", .Cylinder, false},
	{"pillar", .Cylinder, false},
	{"post", .Cylinder, false},
	{"column", .Cylinder, false},
	{"dowel", .Cylinder, false},
	{"boss", .Cylinder, false},
	{"standoff", .Cylinder, false},
	{"cone", .Cone, false},
	{"funnel", .Cone, false},
	{"frustum", .Cone, false},
	{"capsule", .Capsule, false},
	{"pill", .Capsule, false},
	{"torus", .Torus, false},
	{"donut", .Torus, false},
	{"doughnut", .Torus, false},
	{"ring", .Torus, false},
	{"oring", .Torus, false},
	{"prism", .Prism, false},
	{"hexagon", .Prism, false},
	{"hex", .Prism, false},
	{"pentagon", .Prism, false},
	{"octagon", .Prism, false},
	{"triangle", .Prism, false},
	{"polygon", .Prism, false},
	{"wedge", .Wedge, false},
	{"ramp", .Wedge, false},
	{"gusset", .Wedge, false},
}

Component_Word :: struct {
	word:  string,
	type:  string,
	kind:  string,
	value: string,
	pins:  int,
}

COMPONENTS := [?]Component_Word {
	{"resistor", "r", "0402", "10k", 0},
	{"capacitor", "c", "0402", "100n", 0},
	{"cap", "c", "0402", "100n", 0},
	{"inductor", "l", "0805", "10u", 0},
	{"coil", "l", "0805", "10u", 0},
	{"ferrite", "l", "0402", "", 0},
	{"diode", "d", "sod123", "", 0},
	{"schottky", "d", "sod123", "", 0},
	{"zener", "d", "sod123", "", 0},
	{"led", "led", "0603", "", 0},
	{"neopixel", "led", "soic8", "WS2812B", 0},
	{"transistor", "q", "sot23", "", 0},
	{"mosfet", "q", "sot23", "", 0},
	{"fet", "q", "sot23", "", 0},
	{"npn", "q", "sot23", "", 0},
	{"pnp", "q", "sot23", "", 0},
	{"bjt", "q", "sot23", "", 0},
	{"crystal", "xtal", "xtal", "", 0},
	{"xtal", "xtal", "xtal", "", 0},
	{"oscillator", "xtal", "xtal", "", 0},
	{"button", "sw", "button", "", 0},
	{"switch", "sw", "button", "", 0},
	{"pushbutton", "sw", "button", "", 0},
	{"header", "conn", "header", "", 4},
	{"connector", "conn", "header", "", 4},
	{"jst", "conn", "jst_ph", "", 2},
	{"terminal", "conn", "header", "", 2},
	{"usb", "conn", "usbc", "", 0},
	{"usbc", "conn", "usbc", "", 0},
	{"usb-c", "conn", "usbc", "", 0},
	{"microcontroller", "ic", "qfn32", "", 0},
	{"mcu", "ic", "qfn32", "", 0},
	{"chip", "ic", "soic8", "", 0},
	{"ic", "ic", "soic8", "", 0},
	{"opamp", "ic", "soic8", "", 0},
	{"regulator", "ic", "sot223", "AMS1117-3.3", 0},
	{"ldo", "ic", "sot223", "AMS1117-3.3", 0},
	{"esp32", "ic", "esp32", "ESP32", 0},
	{"esp32-s3", "ic", "esp32", "ESP32-S3", 0},
	{"rp2040", "ic", "qfn56", "RP2040", 0},
	{"stm32", "ic", "lqfp48", "STM32", 0},
	{"atmega", "ic", "lqfp32", "ATMEGA328P", 0},
	{"atmega328", "ic", "lqfp32", "ATMEGA328P", 0},
	{"attiny", "ic", "soic8", "ATTINY85", 0},
	{"attiny85", "ic", "soic8", "ATTINY85", 0},
	{"nrf52", "ic", "qfn48", "NRF52832", 0},
	{"drv8833", "ic", "tssop16", "DRV8833", 0},
	{"tb6612", "ic", "tssop24", "TB6612", 0},
	{"drv8825", "ic", "tssop28", "DRV8825", 0},
	{"mpu6050", "ic", "qfn24", "MPU6050", 0},
	{"bme280", "ic", "module", "BME280", 0},
	{"imu", "ic", "qfn24", "MPU6050", 0},
	{"555", "ic", "soic8", "NE555", 0},
	{"ne555", "ic", "soic8", "NE555", 0},
	{"lm358", "ic", "soic8", "LM358", 0},
}

FOOTPRINTS := [?]string {
	"0201", "0402", "0603", "0805", "1206", "1210", "sot23", "sot223", "soic8", "soic16", "sop8", "tssop16", "tssop20", "qfn16", "qfn24", "qfn32", "qfn48", "qfn56",
	"lqfp32", "lqfp48", "lqfp64", "qfp48", "dip8", "dip16", "usbc", "sod123", "bga", "bga64", "2512", "sma", "dpak", "msop8", "ssop20", "sod323", "jst_ph", "jst_sh", "led_0603", "led_0805", "led_5mm",
}

Material_Word :: struct {
	phrase: string,
	name:   string,
}

MATERIAL_WORDS := [?]Material_Word {
	{"black pla", "pla_black"},
	{"pla black", "pla_black"},
	{"white pla", "pla_white"},
	{"pla white", "pla_white"},
	{"black aluminium", "alu_black"},
	{"black aluminum", "alu_black"},
	{"anodized aluminium", "alu_black"},
	{"anodised aluminium", "alu_black"},
	{"anodized aluminum", "alu_black"},
	{"black anodized", "alu_black"},
	{"stainless steel", "stainless"},
	{"carbon fiber", "carbon"},
	{"carbon fibre", "carbon"},
	{"aluminium", "alu_6061"},
	{"aluminum", "alu_6061"},
	{"alu", "alu_6061"},
	{"6061", "alu_6061"},
	{"pla", "pla_black"},
	{"petg", "petg"},
	{"abs", "abs"},
	{"nylon", "nylon"},
	{"polycarbonate", "pc"},
	{"tpu", "tpu"},
	{"rubber", "rubber"},
	{"carbon", "carbon"},
	{"stainless", "stainless"},
	{"steel", "steel"},
	{"titanium", "titanium"},
	{"brass", "brass"},
	{"copper", "copper"},
	{"gold", "gold"},
	{"tin", "tin"},
	{"glass", "glass"},
	{"wood", "wood"},
	{"wooden", "wood"},
	{"ceramic", "ceramic"},
	{"fr4", "fr4"},
	{"metal", "alu_6061"},
	{"plastic", "pla_black"},
}

Colour_Word :: struct {
	word: string,
	rgb:  [3]f64,
}

COLOURS := [?]Colour_Word {
	{"red", {0.8, 0.03, 0.03}},
	{"green", {0.03, 0.5, 0.08}},
	{"blue", {0.03, 0.12, 0.8}},
	{"yellow", {0.9, 0.75, 0.03}},
	{"orange", {0.9, 0.3, 0.02}},
	{"purple", {0.35, 0.05, 0.6}},
	{"violet", {0.35, 0.05, 0.6}},
	{"pink", {0.9, 0.3, 0.5}},
	{"cyan", {0.03, 0.7, 0.8}},
	{"teal", {0.02, 0.4, 0.4}},
	{"magenta", {0.8, 0.03, 0.6}},
	{"brown", {0.25, 0.12, 0.05}},
	{"grey", {0.35, 0.35, 0.35}},
	{"gray", {0.35, 0.35, 0.35}},
	{"silver", {0.7, 0.7, 0.72}},
	{"black", {0.015, 0.015, 0.015}},
	{"white", {0.85, 0.85, 0.85}},
	{"lime", {0.4, 0.9, 0.05}},
}

NET_WORDS := [?]string{"gnd", "ground", "vcc", "vdd", "vss", "vin", "vout", "vbus", "vbat", "3v3", "5v", "12v", "v33", "sda", "scl", "mosi", "miso", "sck", "tx", "rx", "reset", "enable"}

shape_of :: proc(low: string) -> (Shape_Word, bool) {
	for s in SHAPES {
		if s.word == low || (len(low) > len(s.word) && plural_of(low, s.word)) {
			return s, true
		}
	}
	return {}, false
}

component_of :: proc(low: string) -> (Component_Word, bool) {
	for c in COMPONENTS {
		if c.word == low || (len(low) > len(c.word) && plural_of(low, c.word)) {
			return c, true
		}
	}
	return {}, false
}

colour_of :: proc(low: string) -> (Colour_Word, bool) {
	for c in COLOURS {
		if c.word == low {
			return c, true
		}
	}
	return {}, false
}

plural_of :: proc(word, base: string) -> bool {
	if !strings.has_prefix(word, base) {
		return false
	}
	rest := word[len(base):]
	return rest == "s" || rest == "es"
}

find_material_phrase :: proc(tokens: []Token) -> (name: string, first, count: int, ok: bool) {
	for m in MATERIAL_WORDS {
		space := strings.index_byte(m.phrase, ' ')
		if space < 0 {
			for t, i in tokens {
				if t.low == m.phrase {
					return m.name, i, 1, true
				}
			}
			continue
		}
		for i in 0 ..< max(0, len(tokens) - 1) {
			if tokens[i].low == m.phrase[:space] && tokens[i + 1].low == m.phrase[space + 1:] {
				return m.name, i, 2, true
			}
		}
	}
	return
}

is_material_word :: proc(low: string) -> bool {
	for m in MATERIAL_WORDS {
		if m.phrase == low {
			return true
		}
	}
	return low == "anodized" || low == "anodised" || low == "fiber" || low == "fibre"
}

is_refdes :: proc(low: string) -> bool {
	if len(low) < 2 || len(low) > 5 {
		return false
	}
	letters := 0
	for letters < len(low) && low[letters] >= 'a' && low[letters] <= 'z' {
		letters += 1
	}
	if letters == 0 || letters > 3 || letters == len(low) {
		return false
	}
	for c in low[letters:] {
		if c < '0' || c > '9' {
			return false
		}
	}
	switch low[:letters] {
	case "u", "r", "c", "l", "d", "q", "j", "sw", "led", "y", "x", "tp", "f", "k", "ic", "fb", "cn", "bt":
		return !(low[0] == 'm')
	}
	return false
}

is_pin_ref :: proc(low: string) -> bool {
	dot := strings.index_byte(low, '.')
	return dot > 0 && dot + 1 < len(low) && is_refdes(low[:dot])
}

is_net_word :: proc(low: string) -> bool {
	return one_of(low, NET_WORDS[:])
}

Screw :: struct {
	word:      string,
	clearance: f64,
}

SCREWS := [?]Screw {
	{"m1.6", 1.8},
	{"m2", 2.4},
	{"m2.5", 2.9},
	{"m3", 3.4},
	{"m4", 4.5},
	{"m5", 5.5},
	{"m6", 6.6},
	{"m8", 9},
	{"m10", 11},
}

screw_of :: proc(low: string) -> (f64, bool) {
	for s in SCREWS {
		if s.word == low {
			return s.clearance, true
		}
	}
	return 0, false
}
