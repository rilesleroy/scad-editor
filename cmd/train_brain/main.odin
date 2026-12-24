package main

import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import "z:brain"

BUCKETS :: 8192
SAMPLES :: 520
EPOCHS :: 14
TEMPERATURE :: 2.2
OUTPUT :: "assets/brain.bin"

Example :: struct {
	class:    int,
	features: []brain.Feature,
}

slot_text :: proc(name: string) -> string {
	for s in SLOTS {
		if s.class == name {
			return s.lines
		}
	}
	fmt.eprintln("unknown slot", name)
	os.exit(1)
}

matching :: proc(s: string, at: int, open, close: u8) -> int {
	depth := 0
	for i in at ..< len(s) {
		if s[i] == open {
			depth += 1
		} else if s[i] == close {
			depth -= 1
			if depth == 0 {
				return i
			}
		}
	}
	fmt.eprintln("unbalanced phrase:", s)
	os.exit(1)
}

pick :: proc(s: string) -> string {
	parts := make([dynamic]string, 0, 16, context.temp_allocator)
	depth, start := 0, 0
	for i in 0 ..< len(s) {
		switch s[i] {
		case '(', '[':
			depth += 1
		case ')', ']':
			depth -= 1
		case '|':
			if depth == 0 {
				append(&parts, s[start:i])
				start = i + 1
			}
		}
	}
	append(&parts, s[start:])
	return parts[rand.int_max(len(parts))]
}

expand :: proc(b: ^strings.Builder, s: string) {
	i := 0
	for i < len(s) {
		switch s[i] {
		case '(':
			end := matching(s, i, '(', ')')
			expand(b, pick(s[i + 1:end]))
			i = end + 1
		case '[':
			end := matching(s, i, '[', ']')
			if rand.float32() < 0.5 {
				expand(b, pick(s[i + 1:end]))
			}
			i = end + 1
		case '{':
			end := matching(s, i, '{', '}')
			expand(b, pick(slot_text(s[i + 1:end])))
			i = end + 1
		case:
			strings.write_byte(b, s[i])
			i += 1
		}
	}
}

squeeze :: proc(s: string) -> string {
	return strings.join(strings.fields(s, context.temp_allocator), " ", context.temp_allocator)
}

damage :: proc(s: string) -> string {
	words := strings.fields(s, context.temp_allocator)
	for &w in words {
		if len(w) < 5 || rand.float32() > 0.25 || brain.is_digit(w[0]) {
			continue
		}
		at := 1 + rand.int_max(len(w) - 2)
		switch rand.int_max(3) {
		case 0:
			w = strings.concatenate({w[:at], w[at + 1:]}, context.temp_allocator)
		case 1:
			w = strings.concatenate({w[:at], w[at:at + 1], w[at:]}, context.temp_allocator)
		case 2:
			w = strings.concatenate({w[:at], w[at + 1:at + 2], w[at:at + 1], w[at + 2:]}, context.temp_allocator)
		}
	}
	return strings.join(words, " ", context.temp_allocator)
}

prepare :: proc(m: ^brain.Model, text: string, names: brain.Names, allocator := context.temp_allocator) -> []brain.Feature {
	clean := brain.clean_dictation(text)
	raw := brain.tokenize(clean)
	tokens := brain.normalize_numbers(raw[:])
	brain.correct_tokens(m, tokens[:], names)
	return brain.features(m, tokens[:], names, BUCKETS, allocator)
}

build_words :: proc() -> []string {
	seen := make(map[string]int)
	add_word :: proc(seen: ^map[string]int, w: string) {
		low := strings.to_lower(w)
		if len(low) < 2 {
			return
		}
		for c in low {
			if (c < 'a' || c > 'z') && c != '-' {
				return
			}
		}
		seen[low] = 1
	}
	scan :: proc(seen: ^map[string]int, s: string) {
		start := -1
		for i in 0 ..= len(s) {
			letter := i < len(s) && (brain.is_alpha(s[i]) || s[i] == '_' || s[i] == '-' || brain.is_digit(s[i]))
			if letter && start < 0 {
				start = i
			} else if !letter && start >= 0 {
				slot := start > 0 && s[start - 1] == '{'
				if !slot {
					add_word(seen, s[start:i])
				}
				start = -1
			}
		}
	}
	for s in SLOTS {
		scan(&seen, s.lines)
	}
	for s in PHRASES {
		scan(&seen, s.lines)
	}
	for s in brain.SHAPES {
		add_word(&seen, s.word)
	}
	for s in brain.COMPONENTS {
		add_word(&seen, s.word)
	}
	for s in brain.COLOURS {
		add_word(&seen, s.word)
	}
	for s in brain.MATERIAL_WORDS {
		scan(&seen, s.phrase)
	}
	for s in brain.UNIT_WORDS {
		add_word(&seen, s.word)
	}
	for s in brain.SPOKEN {
		add_word(&seen, s.word)
	}
	for s in brain.ACTION_VERBS {
		add_word(&seen, s)
	}
	for s in strings.fields(EXTRA_WORDS) {
		add_word(&seen, s)
	}
	out := make([dynamic]string)
	for w in seen {
		append(&out, w)
	}
	slice.sort(out[:])
	return out[:]
}

BUILT_NAMES := [?]string{"motor_driver", "led_board", "gripper", "motor_bracket", "chassis", "wheel", "wheel_left1", "gear", "sensor_mount", "arm_base", "case", "lid", "palm"}

EXTRA_WORDS :: "here there where every between underneath beneath outside inside around across along against within without through toward towards before after during while because should would could might must will shall cannot these those their there other others such same different very really quite only just maybe perhaps still already again yet also both either neither each few many much more most less least enough several various whole entire half third quarter first second last next previous current other bigger biggest smallest printed printing machine machined screw screws bolt bolts nut nuts washer bearing bearings insert inserts thread threads threaded cable cables battery voltage current power signal ground sensor sensors robot robots something anything nothing everything someone thing things make makes making made look looks looking want wants wanted need needs needed like likes liked keep keeps kept leave leaves left right"

main :: proc() {
	started := time.now()
	rand.reset(20261224)
	model: brain.Model
	model.words = build_words()
	model.buckets = BUCKETS
	classes := make([]string, len(PHRASES))
	for p, i in PHRASES {
		classes[i] = p.class
	}
	model.classes = classes
	n := len(classes)

	pool := strings.split(slot_text("part"), "|")
	examples := make([dynamic]Example)
	for p, class in PHRASES {
		lines := strings.split_lines(p.lines)
		wanted := p.class[0] == '@' ? SAMPLES * 3 : SAMPLES
		for k in 0 ..< wanted {
			b := strings.builder_make(context.temp_allocator)
			if rand.float32() < 0.18 {
				expand(&b, pick(slot_text("polite")))
			}
			expand(&b, lines[k < len(lines) * 4 ? k % len(lines) : rand.int_max(len(lines))])
			text := squeeze(strings.to_string(b))
			if rand.float32() < 0.12 {
				text = damage(text)
			}
			names := brain.Names{}
			if rand.float32() < 0.6 {
				known := make([dynamic]string, 0, len(pool), context.temp_allocator)
				for name in pool {
					if rand.float32() < 0.7 && name != "part" && name != "thing" && name != "piece" && name != "object" && name != "model" {
						append(&known, name)
					}
				}
				names.list = known[:]
			}
			if strings.has_prefix(p.class, brain.TEMPLATE_PREFIX) && rand.float32() < 0.25 {
				names.list = BUILT_NAMES[:]
			}
			append(&examples, Example{class, prepare(&model, text, names, context.allocator)})
			free_all(context.temp_allocator)
		}
	}
	fmt.printfln("%d classes, %d words, %d examples, prepared in %.1fs", n, len(model.words), len(examples), time.duration_seconds(time.since(started)))

	weights := make([]f32, BUCKETS * n)
	energy := make([]f32, BUCKETS * n)
	slice.fill(energy, 0.05)
	logits := make([]f32, n)
	order := make([]int, len(examples))
	for &o, i in order {
		o = i
	}
	class_weight := make([]f32, n)
	for p, i in PHRASES {
		class_weight[i] = p.class[0] == '@' ? 0.5 : 1
	}
	for epoch in 0 ..< EPOCHS {
		rand.shuffle(order)
		loss: f64
		wrong := 0
		for index in order {
			e := examples[index]
			slice.zero(logits)
			for f in e.features {
				row := weights[int(f.bucket) * n:][:n]
				for w, k in row {
					logits[k] += w * f.weight
				}
			}
			top := slice.max(logits)
			total: f32
			best := 0
			for x, k in logits {
				if x > logits[best] {
					best = k
				}
			}
			if best != e.class {
				wrong += 1
			}
			for &x in logits {
				x = math.exp(x - top)
				total += x
			}
			for &x in logits {
				x /= total
			}
			loss -= f64(math.ln(max(logits[e.class], 1e-9)))
			for &x, k in logits {
				target: f32 = k == e.class ? 0.95 : 0.05 / f32(n - 1)
				x = (x - target) * class_weight[e.class]
			}
			for f in e.features {
				row := weights[int(f.bucket) * n:][:n]
				en := energy[int(f.bucket) * n:][:n]
				for g, k in logits {
					d := g * f.weight + 1e-5 * row[k]
					en[k] += d * d
					row[k] -= 0.35 * d / math.sqrt(en[k])
				}
			}
		}
		fmt.printfln("epoch %d loss %.4f train error %.4f", epoch, loss / f64(len(examples)), f64(wrong) / f64(len(examples)))
	}

	out := make([dynamic]u8)
	put :: proc(out: ^[dynamic]u8, v: u32) {
		append(out, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	}
	put(&out, brain.MODEL_MAGIC)
	put(&out, u32(n))
	put(&out, u32(len(model.words)))
	put(&out, BUCKETS)
	put(&out, transmute(u32)f32(TEMPERATURE))
	for c in classes {
		append(&out, u8(len(c)))
		append(&out, c)
	}
	scales := make([]f32, n)
	for k in 0 ..< n {
		top: f32 = 1e-6
		for b in 0 ..< BUCKETS {
			top = max(top, abs(weights[b * n + k]))
		}
		scales[k] = top / 127
		put(&out, transmute(u32)scales[k])
	}
	for w in model.words {
		append(&out, u8(len(w)))
		append(&out, w)
	}
	for b in 0 ..< BUCKETS {
		for k in 0 ..< n {
			append(&out, u8(i8(clamp(math.round(weights[b * n + k] / scales[k]), -127, 127))))
		}
	}
	if err := os.write_entire_file(OUTPUT, out[:]); err != nil {
		fmt.eprintln("cannot write", OUTPUT, err)
		os.exit(1)
	}
	fmt.printfln("wrote %s, %d bytes, %.1fs", OUTPUT, len(out), time.duration_seconds(time.since(started)))
}
