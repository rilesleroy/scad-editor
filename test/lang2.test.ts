// Regression tests for interpreter fixes; evaluator only, no kernel.
import { describe, expect, test } from 'vitest'
import { Evaluator, fragmentsFor, type Node } from '../src/lang/eval'
import { parse } from '../src/lang/parser'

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
