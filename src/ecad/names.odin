package ecad

import "core:strings"

Family :: enum u8 {
	None,
	Chip,
	Sot23,
	Sot223,
	Diode,
	Dual,
	Qfn,
	Lqfp,
	Bga,
	Usbc,
	Jst_Ph,
	Jst_Sh,
	Header,
	Screw,
	Crystal,
	Switch,
	Electrolytic,
	Inductor,
	Led_Chip,
	Led_Round,
	Module,
	Barrel,
	Dpak,
}

Name_Entry :: struct {
	word:    string,
	family:  Family,
	variant: int,
	listed:  string,
}

@(rodata)
NAMES := [?]Name_Entry {
	{"0201", .Chip, 0, "0201"},
	{"0402", .Chip, 1, "0402"},
	{"0603", .Chip, 2, "0603"},
	{"0805", .Chip, 3, "0805"},
	{"1206", .Chip, 4, "1206"},
	{"1210", .Chip, 5, "1210"},
	{"2512", .Chip, 6, "2512"},
	{"led0603", .Led_Chip, 0, "led_0603"},
	{"led0805", .Led_Chip, 1, "led_0805"},
	{"led5mm", .Led_Round, 0, "led_5mm"},
	{"sot23", .Sot23, 0, "sot23"},
	{"sot235", .Sot23, 5, "sot23-5"},
	{"sot236", .Sot23, 6, "sot23-6"},
	{"sot223", .Sot223, 0, "sot223"},
	{"sod123", .Diode, 0, "sod123"},
	{"sod323", .Diode, 1, "sod323"},
	{"sma", .Diode, 2, "sma"},
	{"dpak", .Dpak, 0, "dpak"},
	{"to252", .Dpak, 0, ""},
	{"soic", .Dual, 0, "soic8"},
	{"soicw", .Dual, 1, "soicw16"},
	{"so", .Dual, 0, ""},
	{"sop", .Dual, 0, ""},
	{"tssop", .Dual, 2, "tssop16"},
	{"htssop", .Dual, 2, ""},
	{"msop", .Dual, 3, "msop8"},
	{"vssop", .Dual, 3, ""},
	{"ssop", .Dual, 4, "ssop20"},
	{"qfn", .Qfn, 0, "qfn32"},
	{"vqfn", .Qfn, 0, ""},
	{"wqfn", .Qfn, 0, ""},
	{"uqfn", .Qfn, 0, ""},
	{"hvqfn", .Qfn, 0, ""},
	{"mlf", .Qfn, 0, ""},
	{"motordriver", .Qfn, 1, "motor_driver"},
	{"driver", .Qfn, 1, ""},
	{"lqfp", .Lqfp, 0, "lqfp48"},
	{"tqfp", .Lqfp, 0, ""},
	{"qfp", .Lqfp, 0, ""},
	{"bga", .Bga, 0, "bga64"},
	{"fbga", .Bga, 0, ""},
	{"usbc", .Usbc, 0, "usbc"},
	{"typec", .Usbc, 0, ""},
	{"usbtypec", .Usbc, 0, ""},
	{"jstph", .Jst_Ph, 0, "jst_ph2"},
	{"jstsh", .Jst_Sh, 0, "jst_sh4"},
	{"qwiic", .Jst_Sh, 4, ""},
	{"header", .Header, 1, "header4"},
	{"pinheader", .Header, 1, ""},
	{"hdr", .Header, 1, "header_2x5"},
	{"screwterminal", .Screw, 0, "screw_terminal2"},
	{"terminal", .Screw, 0, ""},
	{"terminalblock", .Screw, 0, ""},
	{"crystal3225", .Crystal, 0, "crystal_3225"},
	{"crystal", .Crystal, 0, ""},
	{"xtal", .Crystal, 0, ""},
	{"xtal3225", .Crystal, 0, ""},
	{"3225", .Crystal, 0, ""},
	{"tactile", .Switch, 0, "tactile"},
	{"tactileswitch", .Switch, 0, ""},
	{"button", .Switch, 0, ""},
	{"switch", .Switch, 0, ""},
	{"electrolytic", .Electrolytic, 0, "electrolytic_6.3"},
	{"cpelec", .Electrolytic, 0, ""},
	{"inductor", .Inductor, 0, "inductor_4"},
	{"module", .Module, 0, "module"},
	{"esp32", .Module, 0, ""},
	{"esp32wroom", .Module, 0, "esp32_wroom"},
	{"wroom", .Module, 0, ""},
	{"dcbarrel", .Barrel, 0, "dc_barrel"},
	{"barrel", .Barrel, 0, ""},
	{"barreljack", .Barrel, 0, ""},
	{"dcjack", .Barrel, 0, ""},
}

@(rodata)
LISTED := [?]string {
	"0201", "0402", "0603", "0805", "1206", "1210", "2512",
	"led_0603", "led_0805", "led_5mm",
	"sot23", "sot23-5", "sot23-6", "sot223", "sod123", "sod323", "sma", "dpak",
	"soic8", "soicw16", "tssop16", "msop8", "ssop20", "qfn32", "motor_driver", "lqfp48", "bga64",
	"usbc", "jst_ph2", "jst_sh4", "header4", "header_2x5", "screw_terminal2",
	"crystal_3225", "tactile", "electrolytic_6.3", "inductor_4", "module", "esp32_wroom", "dc_barrel",
}

footprint_names :: proc() -> []string {
	return LISTED[:]
}

Parsed_Name :: struct {
	entry:   Name_Entry,
	number:  f32,
	has_num: bool,
	dims:    [2]f32,
	has_dims: bool,
	pitch:   f32,
	ep:      [2]f32,
	has_ep:  bool,
	style:   u8,
}

@(private)
Token :: struct {
	text:  string,
	num:   f32,
	num2:  f32,
	kind:  enum u8 {
		Word,
		Number,
		Pair,
	},
}

@(private)
scan_number :: proc(s: string, at: int) -> (v: f32, next: int) {
	i := at
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		v = min(v * 10 + f32(s[i] - '0'), 1e7)
		i += 1
	}
	if i + 1 < len(s) && s[i] == '.' && s[i + 1] >= '0' && s[i + 1] <= '9' {
		i += 1
		f := f32(0.1)
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			v += f * f32(s[i] - '0')
			f *= 0.1
			i += 1
		}
	}
	return v, i
}

@(private)
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
is_letter :: proc "contextless" (c: u8) -> bool {
	return c >= 'a' && c <= 'z'
}

@(private)
tokenize_name :: proc(s: string, out: ^[32]Token) -> int {
	n := 0
	i := 0
	for i < len(s) && n < len(out) {
		c := s[i]
		if is_digit(c) {
			begin := i
			v, next := scan_number(s, i)
			i = next
			if i + 1 < len(s) && s[i] == 'x' && is_digit(s[i + 1]) {
				w, after := scan_number(s, i + 1)
				i = after
				out[n] = {text = s[begin:i], num = v, num2 = w, kind = .Pair}
			} else {
				out[n] = {text = s[begin:i], num = v, kind = .Number}
			}
			n += 1
		} else if is_letter(c) {
			begin := i
			for i < len(s) && is_letter(s[i]) {
				i += 1
			}
			out[n] = {text = s[begin:i], kind = .Word}
			n += 1
		} else {
			i += 1
		}
	}
	return n
}

@(private)
squash_name :: proc(s: string, buf: []u8) -> string {
	n := 0
	for i in 0 ..< len(s) {
		if n < len(buf) && (is_digit(s[i]) || is_letter(s[i])) {
			buf[n] = s[i]
			n += 1
		}
	}
	return string(buf[:n])
}

@(private)
text_adjacent :: proc(a, b: string) -> bool {
	return len(a) > 0 && uintptr(raw_data(a)) + uintptr(len(a)) == uintptr(raw_data(b))
}

@(private)
find_entry :: proc(word: string) -> (Name_Entry, bool) {
	for e in NAMES {
		if e.word == word {
			return e, true
		}
	}
	return {}, false
}

parse_name :: proc(name: string) -> (p: Parsed_Name, ok: bool) {
	lower_buf: [96]u8
	n := min(len(name), len(lower_buf))
	for i in 0 ..< n {
		c := name[i]
		lower_buf[i] = c + 32 if c >= 'A' && c <= 'Z' else c
	}
	lower := strings.trim_space(string(lower_buf[:n]))
	for prefix in ([?]string{"r_", "r-", "c_", "c-", "l_", "l-", "r", "c", "l"}) {
		if strings.has_prefix(lower, prefix) && len(lower) > len(prefix) && is_digit(lower[len(prefix)]) {
			p.style = prefix[0]
			lower = lower[len(prefix):]
			break
		}
	}
	toks: [32]Token
	count := tokenize_name(lower, &toks)
	squash_buf: [96]u8
	best := 0
	for take := count; take > 0; take -= 1 {
		last := toks[take - 1]
		end := int(uintptr(raw_data(last.text)) - uintptr(raw_data(lower))) + len(last.text)
		word := squash_name(lower[:end], squash_buf[:])
		if e, found := find_entry(word); found {
			p.entry = e
			best = take
			break
		}
	}
	if best == 0 {
		return p, false
	}
	last_word := toks[best - 1].text if toks[best - 1].kind == .Word else ""
	for t in toks[best:count] {
		pending := last_word if text_adjacent(last_word, t.text) else ""
		last_word = ""
		switch t.kind {
		case .Word:
			last_word = t.text
		case .Pair:
			if pending == "ep" {
				p.ep = {t.num, t.num2}
				p.has_ep = true
			} else if !p.has_dims {
				p.dims = {t.num, t.num2}
				p.has_dims = true
			}
		case .Number:
			if pending == "p" {
				p.pitch = t.num
			} else if !p.has_num {
				p.number = t.num
				p.has_num = true
			}
		}
	}
	return p, true
}

@(private)
edit_distance :: proc(a, b: string) -> int {
	row: [97]int
	m := min(len(b), 96)
	for j in 0 ..= m {
		row[j] = j
	}
	for i in 1 ..= min(len(a), 96) {
		diag := row[0]
		row[0] = i
		for j in 1 ..= m {
			up := row[j]
			row[j] = min(up + 1, row[j - 1] + 1, diag + (0 if a[i - 1] == b[j - 1] else 1))
			diag = up
		}
	}
	return row[m]
}

suggest_name :: proc(name: string) -> string {
	lower_buf, squash_buf, other_buf: [96]u8
	n := min(len(name), 96)
	for i in 0 ..< n {
		c := name[i]
		lower_buf[i] = c + 32 if c >= 'A' && c <= 'Z' else c
	}
	want := squash_name(string(lower_buf[:n]), squash_buf[:])
	best := LISTED[1]
	score := max(int)
	for candidate in LISTED {
		d := edit_distance(want, squash_name(candidate, other_buf[:]))
		if d < score {
			score = d
			best = candidate
		}
	}
	return best
}
