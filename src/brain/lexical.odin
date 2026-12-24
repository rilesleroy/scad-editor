package brain

import "core:strings"
import "z:core"
import "z:tools"

LEXICAL_FLOOR :: 0.6
LEXICAL_GAIN :: 1.2

@(private)
word_hits :: proc(stems: []string, phrase: string) -> (hits, words: f32) {
	rest := phrase
	for word in strings.fields_iterator(&rest) {
		words += 1
		root := stem(word)
		for s in stems {
			if s == root {
				hits += 1
				break
			}
		}
	}
	return
}

@(private)
word_share :: proc(stems: []string, text: string) -> f32 {
	count: f32
	rest := text
	seen: [64]bool
	for raw in strings.fields_iterator(&rest) {
		word := strings.trim(raw, ".,:;()")
		if len(word) < 4 {
			continue
		}
		root := stem(strings.to_lower(word, context.temp_allocator))
		for s, i in stems {
			if i < len(seen) && !seen[i] && len(s) >= 3 && s == root {
				seen[i] = true
				count += 1
			}
		}
	}
	return count
}

lexical_score :: proc(stems: []string, t: ^core.Tool) -> f32 {
	name, _ := strings.replace_all(t.name, "_", " ", context.temp_allocator)
	in_name, name_words := word_hits(stems, name)
	score := in_name == name_words ? in_name * 1.2 : in_name * 0.6
	score += word_share(stems, t.synonyms) * 0.6
	score += word_share(stems, t.doc) * 0.15
	extra: f32
	for p in t.params {
		if p.type == .Enum {
			extra += word_share(stems, p.options)
		}
		if p.name != "at" && p.name != "to" && p.name != "by" {
			hit, _ := word_hits(stems, p.name)
			extra += hit
		}
	}
	return score + min(extra, 3) * 0.1
}

EDIT_PAIR := [?]string{"set_field", "set_param"}

@(private)
settle_pair :: proc(b: ^Brain, g: ^Segment) {
	if g.sure || len(g.scores) < 3 {
		return
	}
	first, second := g.scores[0], g.scores[1]
	if !one_of(b.model.classes[first.class], EDIT_PAIR[:]) || !one_of(b.model.classes[second.class], EDIT_PAIR[:]) {
		return
	}
	both := first.prob + second.prob
	if both >= ACCEPT_PROB && both - g.scores[2].prob >= ACCEPT_MARGIN {
		g.confidence = both
		g.sure = true
	}
}

adjust_route :: proc(b: ^Brain, s: ^core.Session, g: ^Segment) {
	if g.sure || len(g.scores) == 0 {
		return
	}
	defer settle_pair(b, g)
	stems := make([dynamic]string, 0, len(g.tokens), context.temp_allocator)
	for t in g.tokens {
		if t.kind == .Word {
			append(&stems, stem(t.low))
		}
	}
	if len(stems) == 0 {
		return
	}
	best, second: f32
	winner := ""
	for &t in tools.registry() {
		v := lexical_score(stems[:], &t) / f32(min(len(stems), 4))
		learned := false
		for c in b.model.classes {
			if c == t.name {
				learned = true
				break
			}
		}
		if !learned && v > best {
			second = best
			best = v
			winner = t.name
		} else if !learned {
			second = max(second, v)
		}
		for &sc in g.scores {
			if b.model.classes[sc.class] == t.name {
				sc.prob *= 1 + LEXICAL_GAIN * min(v, 1)
				break
			}
		}
	}
	total: f32
	for sc in g.scores {
		total += sc.prob
	}
	for &sc in g.scores {
		sc.prob /= max(total, 1)
	}
	for i in 1 ..< len(g.scores) {
		for k := i; k > 0 && g.scores[k].prob > g.scores[k - 1].prob; k -= 1 {
			g.scores[k], g.scores[k - 1] = g.scores[k - 1], g.scores[k]
		}
	}
	if best >= LEXICAL_FLOOR && best > second * 1.3 && g.scores[0].prob < ACCEPT_PROB {
		g.class = winner
		g.confidence = min(best, 1) * 0.7
		g.sure = true
		return
	}
	g.class = b.model.classes[g.scores[0].class]
	g.confidence = g.scores[0].prob
	next: f32 = len(g.scores) > 1 ? g.scores[1].prob : 0
	g.sure = g.confidence >= ACCEPT_PROB && g.confidence - next >= ACCEPT_MARGIN
}
