// Regression tests for interpreter fixes; evaluator only, no kernel.
import { describe, expect, test } from 'vitest'
import type { Stmt } from '../src/lang/ast'
import { Evaluator, fragmentsFor, type Node } from '../src/lang/eval'
import { parse, parseCached } from '../src/lang/parser'
import { findDef } from '../src/lang/defs'
import { Range } from '../src/lang/values'

const ev = (src: string) => {
  const e = new Evaluator({ 'm.scad': src })
  const root = e.run('m.scad')
  return { root, echo: e.echo, diags: e.diags, warnings: e.diags.filter(d => d.severity === 'warning').map(d => d.message) }
}
const echo = (src: string) => ev(src).echo

describe('evaluation cost', () => {
  test('labels of big list arguments stay short and cheap', () => {
    const t0 = performance.now()
    const r = ev('pts = [for (i = [0:3999]) [i, i, i]]; function at(p, i) = p[i]; q = [for (i = [0:len(pts) - 1]) at(pts, i)]; echo(len(q)); module m(p) {} m(pts);')
    expect(performance.now() - t0).toBeLessThan(1000) // was ~6 s: every call formatted the whole list
    expect(r.echo).toEqual(['ECHO: 4000'])
    const m = r.root!.children[0]
    expect(m.label.startsWith('m([[0, 0, 0], [1, 1, 1], [2, 2, 2]')).toBe(true)
    expect(m.label.length).toBeLessThan(60)
    expect(ev('cube([1, 2, 3]);').root!.children[0].label).toBe('cube([1, 2, 3])')
  })
})

describe('for()', () => {
  test('label does not evaluate iterables outside their loop', () => {
    expect(ev('grid = [[1, 2], [3]]; for (i = [0:len(grid) - 1], j = [0:len(grid[i]) - 1]) cube(1);').warnings).toEqual([])
    expect(echo('function f(n) = echo("called", n) [0:1]; for (i = f(1)) cube(1);')).toHaveLength(1)
    const r = ev('rows = [[1, 2]]; function cols(r) = assert(is_list(r), "row must be a list") [0:len(r) - 1]; for (r = rows, c = cols(r)) cube(1);')
    expect(r.diags).toEqual([])
    expect(r.root!.children[0].label).toBe('for(r = rows, c = cols(r))')
  })
  test('label from multi-line source is one line, comments dropped', () => {
    const r = ev('for (i = [ // first\n    1,\n    /* two */ 2\n  ], s = "a//b") cube(1);')
    expect(r.root!.children[0].label).toBe('for(i = [ 1, 2 ], s = "a//b")')
  })
  test('C-style list comprehension', () => {
    expect(echo('echo([for (a = 0, b = 1; a < 5; a = a + 1, b = b + 2) [a, b * b]]);'))
      .toEqual(['ECHO: [[0, 1], [1, 9], [2, 25], [3, 49], [4, 81]]'])
  })
  test('a range over a million elements is an error diag, not an internal error', () => {
    const r = ev('for (i = [0:2000000]) cube(1);')
    expect(r.root).toBeNull()
    expect(r.diags[0].message).toMatch(/more than a million/)
  })
})

describe('recursion', () => {
  test('self tail calls are not depth-limited', () => {
    expect(echo('function s(v, i = 0, acc = 0) = i >= len(v) ? acc : s(v, i + 1, acc + v[i]); echo(s([for (i = [1:5000]) 1]));'))
      .toEqual(['ECHO: 5000'])
    expect(echo('function g(n, acc = []) = let(m = n - 1) n == 0 ? len(acc) : g(m, concat(acc, [n])); echo(g(3000));'))
      .toEqual(['ECHO: 3000'])
    expect(echo('f = function(n, acc = 0) n <= 0 ? acc : f(n - 1, acc + 1); echo(f(2000));')).toEqual(['ECHO: 2000'])
  })
  test('$-variables still reach tail-called frames', () => {
    expect(echo('function f(n) = n == 0 ? $x : f(n - 1); echo(f(3, $x = 5));')).toEqual(['ECHO: 5'])
    expect(echo('function f(n) = n == 0 ? $x : let($x = n * 10) f(n - 1); echo(f(3, $x = 5));')).toEqual(['ECHO: 10'])
  })
  test('non-tail recursion is still limited', () => {
    expect(ev('function c(n) = n <= 0 ? 0 : 1 + c(n - 1); echo(c(5000));').diags[0].message).toMatch(/recursion too deep/)
  })
  test('runaway tail recursion stops at OpenSCAD\'s 1e6 cap', () => {
    const t0 = performance.now()
    const r = ev('function f(n) = n == 0 ? 0 : f(n + 1); echo(f(1));')
    expect(r.diags.map(d => d.message)).toEqual(["Recursion detected calling function 'f'"])
    expect(performance.now() - t0).toBeLessThan(1500)
  })
  test('Firefox stack overflow (InternalError) maps to the recursion diag', () => {
    const e = new Evaluator({ 'm.scad': 'cube(1);' })
    e.block = () => { const err = new Error('too much recursion'); err.name = 'InternalError'; throw err }
    expect(e.run('m.scad')).toBeNull()
    expect(e.diags[0].message).toBe('recursion too deep (stack overflow)')
  })
})

describe('lexer', () => {
  test('bad \\u / \\x escapes are parse errors, not exceptions', () => {
    for (const s of ['"\\u"', '"\\uZZ"', '"\\u0"', '"\\x4"']) {
      const r = parse(`x = ${s}; cube(1);`, 'p.scad')
      expect(r.errors[0].message).toBe('invalid escape')
    }
    expect(echo('echo("\\u0041\\x42");')).toEqual(['ECHO: "AB"'])
  })
})

describe('values', () => {
  test('mismatched matrix products are undef', () => {
    const I3 = '[[1, 0, 0], [0, 1, 0], [0, 0, 1]]'
    expect(echo(`echo([1, 2, 3, 1] * ${I3}, [[1, 2, 3]] * [[1], [2]], [1, 2] * ${I3}, [1, 2, 3] * ${I3}, [[1, 2], [3, 4]] * [[0, 1], [1, 0]]);`))
      .toEqual(['ECHO: undef, undef, undef, [1, 2, 3], [[2, 1], [4, 3]]'])
  })
  test('chr() truncates and skips invalid code points', () => {
    expect(echo('echo(chr(65.5), chr(-1), chr(65));')).toEqual(['ECHO: "A", "", "A"'])
  })
  test('other RangeErrors keep their message', () => {
    expect(ev('echo(rands(0, 1, 1e10));').diags[0].message).not.toMatch(/recursion/)
  })
  test('lookup() needs no sorted table', () => {
    expect(echo('t = [[0, 0], [10, 100]]; echo(lookup(5, [[10, 100], [0, 0]]), lookup(5, t), lookup(-1, t), lookup(11, t), lookup(7.5, [[10, 100], [0, 0], [5, 20]]));'))
      .toEqual(['ECHO: 50, 50, 0, 100, 60'])
  })
  test('is_undef(name) does not warn', () => {
    const r = ev('echo(is_undef(zz), is_undef(undef), is_undef(1));')
    expect(r.echo).toEqual(['ECHO: true, true, false'])
    expect(r.warnings).toEqual([])
  })
  test('$fa/$fs are clamped to 0.01', () => {
    expect(fragmentsFor(5, 0, 0, 0)).toBe(3142)
    expect(fragmentsFor(5, 0, 0.001, 0.001)).toBe(3142)
  })
})

describe('modules', () => {
  test('* children are not children; nested { } flatten', () => {
    expect(echo('module m() { echo($children); children(1); } m() { echo("a"); *echo("b"); echo("c"); }'))
      .toEqual(['ECHO: 2', 'ECHO: "c"'])
    expect(echo('module m() echo($children); m() { { cube(); sphere(); } cylinder(); }')).toEqual(['ECHO: 3'])
  })
  test('translate() rejects a number; mirror() warns but mirrors x; scale() broadcasts it', () => {
    const r = ev('translate(5) cube(1); mirror(1) cube(1); scale(2) cube(1);')
    expect(r.warnings).toEqual(['invalid arguments to translate()', 'invalid arguments to mirror()'])
    expect(r.root!.children.map((n: Node) => n.op)).toEqual(['cube', 'transform', 'transform'])
    expect(r.root!.children[1].args.m.slice(0, 3)).toEqual([-1, 0, 0])
  })
  test('a user module named check overrides the extension', () => {
    const r = ev('module check(x) cube(x); check(5);')
    expect(r.warnings).toEqual([])
    expect(r.root!.children[0].children[0].args.size).toEqual([5, 5, 5])
  })
  test('$parent_modules and parent_module()', () => {
    expect(echo('module m() echo($parent_modules, parent_module(0), parent_module()); module n() m(); m(); n();'))
      .toEqual(['ECHO: 1, "m", undef', 'ECHO: 2, "m", "n"'])
  })
})

test('min/max of one vector pick its extreme element', async () => {
  const { run } = await import('./util')
  expect((await run('echo(max([1, 5, 2]), min([4, -1, 3]), max(1, 7, 2), max([]));')).echo).toEqual(['ECHO: 5, -1, 7, undef'])
})

describe('parse cache', () => {
  test('a file text is parsed once, and again after an edit', () => {
    const a = parseCached('cube(1);', 'cache-a.scad')
    expect(parseCached('cube(1);', 'cache-a.scad').stmts).toBe(a.stmts) // reused, not re-lexed
    const edit = parseCached('cube(2);', 'cache-a.scad')
    expect(edit.stmts).not.toBe(a.stmts)
    expect((edit.stmts[0] as Extract<Stmt, { type: 'call' }>).args[0].value).toMatchObject({ type: 'num', value: 2 })
  })
  test('two evaluations of one project share the parse, and go-to-definition follows an edit', () => {
    const files = { 'cache-b.scad': 'x = 1;\nfunction f(y) = y;\n' }
    const before = parseCached(files['cache-b.scad'], 'cache-b.scad')
    new Evaluator(files).run('cache-b.scad')
    expect(parseCached(files['cache-b.scad'], 'cache-b.scad').stmts).toBe(before.stmts)
    expect(findDef('f', 'cache-b.scad', 0, files)).not.toBeNull()
    expect(findDef('f', 'cache-b.scad', 0, { 'cache-b.scad': '// f moved away\n' })).toBeNull()
    expect(findDef('f', 'cache-b.scad', 0, files)).not.toBeNull() // and back again
  })
})

describe('includes', () => {
  test('a cycle back to the entry file is caught, and the warning names the entry', () => {
    const e = new Evaluator({ 'entry.scad': 'include <a.scad>\ncube(1);', 'a.scad': 'include <entry.scad>\nsphere(2);' })
    const root = e.run('entry.scad')!
    expect(e.diags.map(d => d.message)).toEqual(['recursive include of entry.scad'])
    expect(root.children.map(n => n.op)).toEqual(['sphere', 'cube']) // spliced once, not into itself
  })
  test('a file including itself is caught', () => {
    const e = new Evaluator({ 'self.scad': 'include <self.scad>\ncube(1);' })
    expect(e.run('self.scad')!.children).toHaveLength(1)
    expect(e.diags.map(d => d.message)).toEqual(['recursive include of self.scad'])
  })
  test('a chain that is not a cycle still expands', () => {
    const e = new Evaluator({ 'm.scad': 'include <a.scad>\ncube(x);', 'a.scad': 'include <b.scad>\nsphere(x);', 'b.scad': 'x = 2;' })
    const root = e.run('m.scad')!
    expect(e.diags).toEqual([])
    expect(root.children.map(n => n.op)).toEqual(['sphere', 'cube'])
    expect(root.children[0].args.r).toBe(2) // x comes from the file two includes down
    expect(root.children[1].args.size).toEqual([2, 2, 2])
  })
})

describe('modifiers', () => {
  test('a modifier before a block or an empty statement is a parse error, as in OpenSCAD', () => {
    for (const src of ['*{ cube(10); }', '%{ cube(10); sphere(1); }', '!{ cube(1); }', '#{ cube(1); }', '%{ }', '*;']) {
      const r = parse(src, 'mod.scad')
      expect(r.stmts).toEqual([])
      expect(r.errors).toHaveLength(1)
      expect(r.errors[0].message).toMatch(/modifier must come before a module call or if\(\)/)
      expect(r.errors[0].span).not.toBeNull()
    }
    // it used to render: the evaluator now reports it instead
    const e = new Evaluator({ 'mod2.scad': '*{ cube(10); }' })
    expect(e.run('mod2.scad')).toBeNull()
    expect(e.diags.map(d => d.severity)).toEqual(['error'])
    expect(e.diags[0].span).not.toBeNull()
    const assign = ev('*x = 1;')
    expect(assign.root).toBeNull()
    expect(assign.diags[0].message).toMatch(/not an assignment/)
  })
  test('a modifier on a call or an if still applies', () => {
    expect(ev('%cube(1);').root!.children.map(n => [n.op, n.mod])).toEqual([['cube', '%']])
    expect(ev('#cube(1);').root!.children[0].mod).toBe('#')
    expect(ev('!cube(1);').root!.children[0].mod).toBe('!')
    expect(ev('*cube(1);').root!.children).toEqual([])
    expect(ev('*%if (true) cube(1);').root!.children).toEqual([])
    expect(ev('%if (true) cube(1);').root!.children[0].mod).toBe('%')
  })
})

describe('for() labels', () => {
  test('an unnamed argument has no "null = " in the label', () => {
    expect(ev('for (i = [0:1]) cube(1);').root!.children[0].label).toBe('for(i = [0:1])')
    const r = ev('for ([0:1]) cube(1);')
    expect(r.warnings).toEqual(['for() needs name = values'])
    expect(r.root!.children[0].label).toBe('for([0:1])')
  })
})

describe('ranges', () => {
  test('count() and valueAt() need no array', () => {
    const r = new Range(1, 2, 9)
    expect(r.count()).toBe(5)
    expect(Array.from({ length: r.count() }, (_, k) => r.valueAt(k))).toEqual([1, 3, 5, 7, 9])
    expect(new Range(0, 1, 2000000).count()).toBe(2000001)
    expect(new Range(0, -1, 10).count()).toBe(0) // empty, not negative
    expect(new Range(0, 0, 10).count()).toBe(0)
    expect(new Range(0, 1, 10).values()).toEqual([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
  })
  test('an over-limit range is an EvalError on the loop, pointing at the range', () => {
    const src = 'for (i = [0:2000000]) cube(1);'
    const r = ev(src)
    expect(r.root).toBeNull()
    expect(r.diags).toHaveLength(1)
    expect(r.diags[0].message).toMatch(/more than a million/)
    expect(src.slice(r.diags[0].span!.start, r.diags[0].span!.end)).toBe('[0:2000000]')
    const lc = 'v = [for (i = [0:2000000]) i];'
    const c = ev(lc)
    expect(c.root).toBeNull()
    expect(lc.slice(c.diags[0].span!.start, c.diags[0].span!.end)).toBe('[0:2000000]')
  })
  test('a range inside the limit still iterates lazily, and a big one is not materialised', () => {
    // 1e5 elements would be a 1e5-entry array first; valueAt() makes it a counter
    expect(echo('echo(len([for (i = [0:99999]) i]), str([for (i = [0:2]) i]));')).toEqual(['ECHO: 100000, "[0, 1, 2]"'])
  })
})
