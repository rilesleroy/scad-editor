// Phase 7: nested part paths, at= poses, and which pose queries and export see.
import { readFileSync } from 'node:fs'
import { describe, expect, test } from 'vitest'
import { binaryStl } from '../src/ui/stl'
import { run } from './util'

const part = (r: Awaited<ReturnType<typeof run>>, name: string) => r.parts.find(p => p.name === name)!
const box = (positions: Float32Array) => {
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity]
  for (let i = 0; i < positions.length; i++) { lo[i % 3] = Math.min(lo[i % 3], positions[i]); hi[i % 3] = Math.max(hi[i % 3], positions[i]) }
  return [lo, hi].map(v => v.map(x => +x.toFixed(6)))
}

describe('nested parts', () => {
  test('a part inside a part is named by path; the outer part keeps only its own geometry', async () => {
    const r = await run(`
      part("head") {
        cube(10);
        part("shell", "SteelBlue") translate([20, 0, 0]) cube(5);
        for (i = [0:3]) translate([40 + 10 * i, 0, 0]) part("screw") cylinder(d = 3, h = 8);
      }
      cube(1);`)
    expect(r.diags).toEqual([])
    expect(r.parts.map(p => [p.name, p.parent, p.count, p.kind])).toEqual([
      ['head', undefined, 1, 'printed'], ['head/shell', 'head', 1, 'printed'], ['head/screw', 'head', 4, 'printed'], ['main', undefined, 1, 'printed'],
    ])
    expect(part(r, 'head').volume).toBeCloseTo(1000)
    expect(part(r, 'head/shell').color).toBe('SteelBlue')
    // repeats merge into one part, but each instance's transform is kept
    expect(part(r, 'head/screw').transforms.map(m => m[12])).toEqual([40, 50, 60, 70])
    expect(part(r, 'head/screw').bodies).toBe(4)
  })

  test('parts from a used file are named under the calling part', async () => {
    const lib = `module box() { part("lid") cube(2); part("base") cube(3); }`
    const r = await run(`use <lib.scad>\npart("a") box();\npart("b") translate([10, 0, 0]) box();`, { 'lib.scad': lib })
    expect(r.parts.map(p => p.name)).toEqual(['a/lid', 'a/base', 'b/lid', 'b/base'])
  })

  test('queries take a path or a unique leaf name', async () => {
    const r = await run(`
      part("box") { part("lid") cube(2); part("base") cube(3); }
      part("other") part("base") cube(4);
      check("leaf", volume("lid") == 8);
      check("path", volume("other/base") == 64);
      check("ambiguous", volume("base") == 27);`)
    expect(r.checks.map(c => [c.label, c.pass, c.parts])).toEqual([
      ['leaf', true, ['box/lid']], ['path', true, ['other/base']], ['ambiguous', false, []],
    ])
    expect(r.checks[2].detail).toMatch(/ambiguous.*box\/base, other\/base/)
  })

  test('part() under difference() still warns and merges into its owner', async () => {
    const r = await run(`part("a") difference() { cube(10); part("b") cube(2); }`)
    expect(r.parts.map(p => p.name)).toEqual(['a'])
    expect(r.diags.some(d => /part\(\) inside difference\(\) is merged into a/.test(d.message))).toBe(true)
  })
})

describe('at= poses', () => {
  const src = `
    part("base") cube([20, 20, 5]);
    part("lid", at = [[0, 0, 10], [180, 0, 0]]) cube([20, 20, 2]);
    check("lid flat on bed", bbox("lid")[0][2] >= 0);
    check("lid gap", gap("lid", "base") >= 2.9);
    check("no overlap", overlap("lid", "base") == 0);`

  test('assembled pose is drawn, print pose is measured and exported', async () => {
    const r = await run(src)
    const lid = part(r, 'lid')
    expect(box(lid.positions)).toEqual([[0, -20, 8], [20, 0, 10]]) // flipped about x, lifted 10
    expect(box(lid.print!.positions)).toEqual([[0, 0, 0], [20, 20, 2]])
    expect(lid.bbox!.map(v => v.map(x => +x.toFixed(6)))).toEqual([[0, 0, 0], [20, 20, 2]])
    expect(lid.transforms[0][14]).toBe(10)
    expect(part(r, 'base').print).toBeUndefined()
    expect(r.checks.map(c => c.pass)).toEqual([true, true, true])
    expect(r.checks[1].parts).toEqual(['lid', 'base'])
  })

  test('without at= the print pose is the assembled one, byte for byte', async () => {
    const a = await run(`part("lid") translate([0, 0, 10]) rotate([180, 0, 0]) cube([20, 20, 2]);`)
    const b = await run(`part("lid", at = [[0, 0, 10], [180, 0, 0]]) cube([20, 20, 2]);`)
    const pa = part(a, 'lid'), pb = part(b, 'lid')
    expect(pa.print).toBeUndefined()
    expect(Buffer.from(binaryStl(pb.positions)).equals(Buffer.from(binaryStl(pa.positions)))).toBe(true)
  })

  test('an outer at= moves inner parts too; their print pose drops every at=', async () => {
    const r = await run(`
      part("head", at = [[100, 0, 0]]) {
        cube(1);
        part("lens", at = [[0, 0, 5], [0, 0, 90]]) cube([4, 2, 1]);
      }`)
    const lens = part(r, 'head/lens')
    expect(box(lens.positions)).toEqual([[98, 0, 5], [100, 4, 6]])
    expect(box(lens.print!.positions)).toEqual([[0, 0, 0], [4, 2, 1]])
    expect(box(part(r, 'head').print!.positions)).toEqual([[0, 0, 0], [1, 1, 1]])
  })

  test('a bad at= warns and leaves the part in place', async () => {
    const r = await run(`part("a", at = 5) cube(1);`)
    expect(r.diags.some(d => /part\(at=\)/.test(d.message))).toBe(true)
    expect(part(r, 'a').print).toBeUndefined()
  })
})

test('the stock-OpenSCAD shim draws at= parts assembled', async () => {
  const shim = readFileSync(new URL('../lib/scad-editor.scad', import.meta.url), 'utf8').replace('module part(', 'module shim_part(')
  const r = await run(`include <shim.scad>\nshim_part("lid", at = [[0, 0, 10], [180, 0, 0]]) cube([20, 20, 2]);\nshim_part("base", "red") cube(1);`, { 'shim.scad': shim })
  expect(box(part(r, 'main').positions)).toEqual([[0, -20, 0], [20, 1, 10]])
})

test('print-pose triangles map to their own instances, not ones that sit at the print spot', async () => {
  const r = await run(`module c() difference() { cube(5); cube(1); }\npart("a", at = [[50, 0, 0]]) c();\npart("b") c();`)
  const a = part(r, 'a')
  expect([...new Set(a.print!.tri)].sort()).toEqual([...new Set(a.tri)].sort())
})

test('repeats placed by at= weigh every instance, like repeats placed by translate()', async () => {
  const r = await run(`
    for (i = [0:3]) part("leg", at = [[i * 30, 0, 0]]) cube(10);
    for (i = [0:3]) translate([i * 30, 50, 0]) part("peg") cube(10);
    check("at", volume("leg") == 4000);
    check("mass", mass("leg") == mass("peg"));`)
  expect([part(r, 'leg').volume, part(r, 'leg').bodies]).toEqual([part(r, 'peg').volume, part(r, 'peg').bodies])
  expect(part(r, 'leg').volume).toBeCloseTo(4000)
  expect(r.checks.map(c => [c.label, c.pass])).toEqual([['at', true], ['mass', true]])
})

test('a part and a vitamin with one name stay apart, with a warning', async () => {
  for (const src of ['vitamin("x") cube(2); part("x") translate([5, 0, 0]) cube(1);', 'part("x") translate([5, 0, 0]) cube(1); vitamin("x") cube(2);']) {
    const r = await run(src)
    expect(r.parts.map(p => [p.name, p.kind, p.count, Math.round(p.volume)]).sort()).toEqual([['x', 'printed', 1, 1], ['x', 'vitamin', 1, 8]])
    expect(r.diags.some(d => /"x" is both printed and bought/.test(d.message))).toBe(true)
  }
})

test('a cut into a part moved by at= keeps print triangles in assembled order', async () => {
  const r = await run(`part("lid", at = [[0, 0, 10], [180, 0, 0]]) cube([20, 20, 4]);\ncut_into("lid") translate([10, -10, 0]) cylinder(d = 3, h = 20, $fn = 16);`)
  const lid = part(r, 'lid'), a = lid.positions, p = lid.print!.positions
  expect(p.length).toBe(a.length)
  // print pose is the assembled pose flipped back about x and lowered 10: (x, -y, 10 - z)
  let off = 0
  for (let i = 0; i < a.length; i += 3) off = Math.max(off, Math.abs(p[i] - a[i]), Math.abs(p[i + 1] + a[i + 1]), Math.abs(p[i + 2] - (10 - a[i + 2])))
  expect(off).toBeLessThan(1e-4)
  expect(lid.volume).toBeLessThan(1600)
})
