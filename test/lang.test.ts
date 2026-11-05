import { describe, expect, test } from 'vitest'
import { run } from './util'

const echo = async (src: string) => (await run(src)).echo

describe('OpenSCAD semantics', () => {
  test('assignments run before instantiations', async () => {
    expect(await echo('echo(x); x = 5;')).toEqual(['ECHO: 5'])
  })
  test('reassignment: first position, last value', async () => {
    expect(await echo('a = 1; b = a; a = 2; echo(b);')).toEqual(['ECHO: 2'])
  })
  test('$ variables are dynamically scoped', async () => {
    expect(await echo('$fn = 8; module m() echo($fn); m(); m($fn = 3);')).toEqual(['ECHO: 8', 'ECHO: 3'])
  })
  test('list comprehensions', async () => {
    expect(await echo('echo([for (i = [0:3]) if (i % 2) i * 2]);')).toEqual(['ECHO: [2, 6]'])
    expect(await echo('echo([each [1, 2], let(a = 3) a, for (i = [1:2], j = [0:1]) [i, j]]);'))
      .toEqual(['ECHO: [1, 2, 3, [1, 0], [1, 1], [2, 0], [2, 1]]'])
  })
  test('recursion, operators, formatting', async () => {
    expect(await echo('function f(n) = n <= 1 ? 1 : n * f(n - 1); echo(f(5), -2^2, 1/3, str("a", 1.5, [1, 2]));'))
      .toEqual(['ECHO: 120, -4, 0.333333, "a1.5[1, 2]"'])
  })
  test('function literals and vector math', async () => {
    expect(await echo('sq = function(x) x * x; echo(sq(3), [1, 2] + [3, 4], [1, 2, 3] * [1, 1, 1], [[1, 0], [0, 2]] * [3, 4]);'))
      .toEqual(['ECHO: 9, [4, 6], 6, [3, 8]'])
  })
  test('children() and modules', async () => {
    const r = await run('module twice() { children(); translate([10, 0, 0]) children(); } twice() cube(1);')
    expect(r.parts[0].volume).toBeCloseTo(2)
  })
  test('syntax errors report a span and keep going', async () => {
    const r = await run('cube(1)\nsphere(2);\ncube(;')
    expect(r.ok).toBe(false)
    expect(r.diags.filter(d => d.severity === 'error').length).toBeGreaterThan(0)
    expect(r.diags[0].span).not.toBeNull()
  })
})

describe('extensions', () => {
  test('parts and checks', async () => {
    const r = await run(`
      part("a") cube(10);
      part("b") translate([0, 0, -5]) cube(2);
      check("a on bed", bbox("a")[0][2] >= 0);
      check("b on bed", bbox("b")[0][2] >= 0);
      check("apart", gap("a", "b") >= 3.5);`)
    expect(r.parts.map(p => p.name)).toEqual(['a', 'b'])
    expect(r.checks.map(c => c.pass)).toEqual([true, false, false])
    expect(r.checks[1].detail).toBe('bbox("b")[0][2] = -5, want >= 0')
  })
})

describe('kernel', () => {
  test('every triangle traces back to the instance that made it', async () => {
    const r = await run('difference() { cube(10); translate([5, 5, -1]) cylinder(r = 2, h = 12); translate([2, 2, 8]) cube(3); }')
    const ids = new Set(r.parts[0].tri)
    expect(ids.has(-1)).toBe(false)
    const ops = [...ids].map(id => r.nodes.get(id)!.op).sort()
    expect(ops).toEqual(['cube', 'cube', 'cylinder'])
  })
  test('second evaluation is fully cached', async () => {
    const { kernel: k } = await import('./util')
    const { evaluate } = await import('../src/kernel/run')
    const kern = await k()
    const files = { 'm.scad': 'for (i = [0:4]) translate([i * 3, 0, 0]) sphere(1, $fn = 24);' }
    evaluate(kern, files, 'm.scad')
    const second = evaluate(kern, files, 'm.scad')
    expect(second.stats.misses).toBe(0)
  })
})

describe('customizer params', async () => {
  const { extractParams } = await import('../src/lang/params')
  const { parse } = await import('../src/lang/parser')
  test('ranges, options, groups, descriptions', () => {
    const src = [
      '/* [Case] */',
      '// ---------- banner ----------',
      'wall = 2.6; // [1.2:0.1:5] side wall',
      '// bolt size',
      'bolt = 3; // [2:M2, 3:M3]',
      'fit = true;',
      'derived = wall * 2; // not a literal, so not a param',
      '/* [Hidden] */',
      'secret = 1;',
    ].join('\n')
    const ps = extractParams(parse(src, 'p.scad').stmts, src)
    expect(ps.map(p => p.name)).toEqual(['wall', 'bolt', 'fit'])
    expect(ps[0]).toMatchObject({ value: 2.6, min: 1.2, step: 0.1, max: 5, description: 'side wall', group: 'Case' })
    expect(ps[1].options).toEqual([{ value: 2, label: 'M2' }, { value: 3, label: 'M3' }])
    expect(ps[1].description).toBe('bolt size')
  })
})

test('includedParams: an include<>d file\'s parameters under its name; the file\'s own assignments win', async () => {
  const { includedParams } = await import('../src/lang/params')
  const { parse } = await import('../src/lang/parser')
  const files: Record<string, string> = {
    'z/main.scad': 'include <dims.scad>\ninclude <../lib/l.scad>\nuse <u.scad>\nwall = 3;\ncube(can_d);',
    'z/dims.scad': '/* [Can] */\ncan_d = 62; // [40:80] inside diameter\nwall = 1;\nderived = can_d * 2;',
    'lib/l.scad': 'tol = 0.2;',
    'z/u.scad': 'used = 1; // use<> does not import variables',
  }
  const inc = (f: string) => includedParams(parse(files[f], f).stmts, f, p => files[p])
  expect(inc('z/main.scad').map(i => [i.file, i.params.map(p => [p.name, p.group, p.span.file])])).toEqual([
    ['z/dims.scad', [['can_d', 'Can', 'z/dims.scad']]],
    ['lib/l.scad', [['tol', 'Parameters', 'lib/l.scad']]],
  ])
  expect(inc('z/dims.scad')).toEqual([]) // no includes: nothing more than before
})

test('zyn_node.scad shows the can sliders from dims.scad', async () => {
  const { includedParams } = await import('../src/lang/params')
  const { parse } = await import('../src/lang/parser')
  const { corpus } = await import('./util')
  const files = corpus(), f = 'zyn_node/zyn_node.scad'
  const [dims] = includedParams(parse(files[f], f).stmts, f, p => files[p])
  expect(dims.file).toBe('zyn_node/dims.scad')
  expect(dims.params.filter(p => p.group === 'Can - measure').map(p => p.name)).toEqual(['can_d', 'can_h', 'can_wall', 'lid_t'])
})

import { findDef } from '../src/lang/defs'

test('findDef: innermost scope, own file, include/use, then anywhere', () => {
  const files = {
    'a/main.scad': [
      'use <lib.scad>',
      'include <vars.scad>',
      'w = 3;',
      'module box(h) { x = 2; for (i = [0:3]) translate([i * x, 0, 0]) cube([w, h, i]); }',
      'module other() { x = 9; cube(x); }',
      'box(); peg(); cube(depth); cube(libvar);',
    ].join('\n'),
    'a/lib.scad': 'libvar = 1;\nmodule peg() cylinder(1);\nmodule box() sphere(1);',
    'a/vars.scad': 'depth = 4;',
    'b/other.scad': 'function far() = 1;',
  }
  const src = files['a/main.scad']
  const use = (name: string, nth = 0) => { let at = -1; for (let k = 0; k <= nth; k++) at = src.indexOf(name, at + 1); return at }
  const def = (name: string, at: number) => {
    const s = findDef(name, 'a/main.scad', at, files)
    return s && `${s.file}:${files[s.file as keyof typeof files].slice(s.start, Math.min(s.end, s.start + 12))}`
  }
  expect(def('box', use('box();'))).toBe('a/main.scad:module box(h')
  expect(def('peg', use('peg();'))).toBe('a/lib.scad:module peg()')
  expect(def('w', use('w, h'))).toBe('a/main.scad:w = 3;')
  expect(def('h', use('h, i'))).toBe('a/main.scad:h')
  expect(def('i', use('i * x'))).toBe('a/main.scad:i = [0:3]')
  expect(def('x', use('i * x') + 4)).toBe('a/main.scad:x = 2;') // box's local, not other()'s
  expect(def('x', use('cube(x)') + 5)).toBe('a/main.scad:x = 9;')
  expect(def('depth', use('depth)'))).toBe('a/vars.scad:depth = 4;') // include brings variables
  expect(def('libvar', use('libvar)'))).toBeNull() // use doesn't
  expect(def('far', 0)).toBe('b/other.scad:function far')
  expect(def('nope', 0)).toBeNull()
})
