package brain

import "core:strings"
import "z:core"
import "z:tools"

LEXICAL_FLOOR :: 0.6
LEXICAL_GAIN :: 1.2

@(private)
phrase_hits :: proc(stems: []string, phrase: string) -> f32 {
	words := 0
	hits := 0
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
	if words == 0 || hits < words {
		return 0
	}
	return f32(words)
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
	score := phrase_hits(stems, name) * 1.2
	rest := t.synonyms
	for phrase in strings.split_iterator(&rest, ",") {
		score = max(score, phrase_hits(stems, phrase))
	}
	score += word_share(stems, t.doc) * 0.15
	extra: f32
	for p in t.params {
		if p.type == .Enum {
			extra += word_share(stems, p.options)
		}
		if p.name != "at" && p.name != "to" && p.name != "by" {
			extra += phrase_hits(stems, p.name)
		}
	}
	return score + min(extra, 3) * 0.1
}

adjust_route :: proc(b: ^Brain, s: ^core.Session, g: ^Segment) {
	if g.sure || len(g.scores) == 0 {
		return
	}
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
