// Phase 7 step 8 and exit: fasten() / cut_into(), magnets_attract(), the bearings, motion and power
// libraries in the BOM, and zyn_node split into a part file plus an assembly file.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, test } from 'vitest'
import { parseCatalog, partsBom, shoppingList } from '../src/analysis/bom'
import type { Kernel } from '../src/kernel/geometry'
import { evaluate, type EvalResult } from '../src/kernel/run'
import { binaryStl } from '../src/ui/stl'
import { CAD, corpus, kernel } from './util'

const files = corpus()
let k: Kernel
beforeAll(async () => { k = await kernel() })
const ev = (src: string, entry = 'demo/main.scad') => {
  const r = evaluate(k, { ...files, [entry]: src }, entry)
  expect(r.diags.filter(d => d.severity === 'error'), JSON.stringify(r.diags)).toEqual([])
  return r
}
const checks = (r: EvalResult) => Object.fromEntries(r.checks.map(c => [c.label, c.pass ? true : c.detail]))
const part = (r: EvalResult, name: string) => r.parts.find(p => p.name === name)!

describe('fasten() and cut_into()', () => {
  const LIB = 'use <../parts/fasteners.scad>\n$fn = 24;\nscrews = [[5, 5, 10], [35, 5, 10]];\n'
  test('places the screws and cuts their holes into the named part, wherever it is defined', () => {
    const r = ev(`${LIB}
fasten(screws, 3, 8, into = "case");
part("case") cube([40, 10, 10]);
check("screws clear their holes", interference() == []);`)
    const hand = ev(`${LIB}part("case") difference() { cube([40, 10, 10]); for (p = screws) translate(p) shcs_hole(3, 8); }`)
    expect(part(r, 'case').volume).toBeCloseTo(part(hand, 'case').volume, 6)
    expect(part(r, 'case').volume).toBeLessThan(4000 - 100)
    expect(part(r, 'M3x8 SHCS')).toMatchObject({ kind: 'vitamin', count: 2 })
    expect(checks(r)).toEqual({ 'screws clear their holes': true })
    expect(partsBom(r.parts).bought.map(b => [b.id, b.qty])).toEqual([['M3x8 SHCS', 2]])
  })

  test('a part moved by at= gets its holes in print pose too', () => {
    // the same case turned 90° and moved; the screws are placed in the assembly
    const r = ev(`${LIB}
part("case", at = [[100, 0, 0], [0, 0, 90]]) cube([40, 10, 10]);
fasten([for (p = screws) [100 - p.y, p.x, p.z]], 3, 8, into = "case");`)
    const flat = ev(`${LIB}part("case") cube([40, 10, 10]);\nfasten(screws, 3, 8, into = "case");`)
    const c = part(r, 'case')
    expect(c.print).toBeDefined()
    expect(c.volume).toBeCloseTo(part(flat, 'case').volume, 4) // print pose
    c.bbox!.forEach((v, i) => v.forEach((x, j) => expect(x).toBeCloseTo(part(flat, 'case').bbox![i][j], 6)))
  })

  test('a flipped part, and one moved by an ancestor at=, export the same holes as a hand-cut print-pose part', () => {
    const stl = (r: EvalResult, n: string) => Buffer.from(binaryStl((part(r, n).print ?? part(r, n)).positions))
    const lid = ev(`${LIB}part("lid", at = [[0, 20, 10], [180, 0, 0]]) cube([40, 20, 3]);\nfasten([[5, 15, 10]], 3, 8, into = "lid");`)
    const lidHand = ev(`${LIB}part("lid") difference() { cube([40, 20, 3]); translate([5, 5, 0]) rotate([180, 0, 0]) shcs_hole(3, 8); }`)
    expect(stl(lid, 'lid').equals(stl(lidHand, 'lid'))).toBe(true)
    const shell = ev(`${LIB}part("head", at = [[50, 0, 0], [0, 0, 90]]) part("shell") cube([40, 20, 3]);\nfasten([[45, 5, 3]], 3, 8, into = "shell");`)
    const shellHand = ev(`${LIB}part("shell") difference() { cube([40, 20, 3]); translate([5, 5, 3]) rotate([0, 0, -90]) shcs_hole(3, 8); }`)
    expect(stl(shell, 'head/shell').equals(stl(shellHand, 'shell'))).toBe(true)
  })

  test('an unknown part warns and cuts nothing; a flat file is untouched', () => {
    const r = ev(`${LIB}part("case") cube([40, 10, 10]);\nfasten(screws, 3, 8, into = "lid");`)
    expect(r.diags.some(d => /cut_into\("lid"\): no part/.test(d.message))).toBe(true)
    expect(part(r, 'case').volume).toBeCloseTo(4000, 6)
    const plain = ev('part("case") cube([40, 10, 10]);\ncut_into("case") translate([0, 0, 9]) cube(1);')
    expect(part(plain, 'case').volume).toBeCloseTo(3999, 6)
  })
})

describe('magnets_attract()', () => {
  // base magnet pole up; the lid is modeled in print pose and flipped onto the base by at=
  const model = (base: string, lid: string) => ev(`
use <../parts/magnets.scad>
$fn = 24;
part("base") { cube([20, 20, 5]); translate([10, 10, 3]) vitamin(magnet_id(4, 2)) magnet(4, 2, pole = "${base}"); }
part("lid", at = [[0, 20, 10], [180, 0, 0]]) { cube([20, 20, 3]); translate([10, 10, 3]) vitamin(magnet_id(4, 2)) magnet(4, 2, pole = "${lid}"); }
check("attract", magnets_attract("lid", "base"));
check("none", magnets_attract("lid", "nothing"));
part("nothing") cube(1);`)
  test('a flipped lid needs the opposite pole to its base', () => {
    expect(checks(model('N', 'S'))).toMatchObject({ attract: true, none: expect.stringMatching(/no magnet\(\) in "nothing"/) })
    expect(model('N', 'N').checks.find(c => c.label === 'attract')!.pass).toBe(false)
  })
  test('the pole is the evaluated argument, so a variable or a wrapper module works', () => {
    const r = ev(`use <../parts/magnets.scad>
p = "S";
module m(q) vitamin(magnet_id(4, 2)) magnet(4, 2, q);
part("a") { cube(5); translate([0, 0, 5]) m(p); }
part("b") translate([0, 0, 7]) m("S");
part("c") translate([0, 0, 7]) m("N");
check("ab", magnets_attract("a", "b"));
check("ac", magnets_attract("a", "c"));`)
    expect(r.checks.map(c => c.pass)).toEqual([true, false])
  })
})

test('bearings, motion and power vitamins join the catalog', () => {
  const r = ev(`
use <../parts/bearings.scad>
use <../parts/motion.scad>
use <../parts/power.scad>
part("frame") cube([100, 100, 2]);
vitamin(bearing_id("608")) bearing("608");
vitamin(servo_id("SG90")) servo("SG90");
vitamin(n20_id()) n20();
for (i = [0:1]) translate([i * cell_pitch("21700"), 50, 0]) vitamin(cell_id("21700")) cell("21700");
vitamin(qi_id()) qi_coil();`)
  const b = partsBom(r.parts, parseCatalog(readFileSync(join(CAD, 'parts/catalog.csv'), 'utf8')))
  expect(b.bought.map(x => [x.id, x.qty, !!x.name])).toEqual([
    ['608ZZ bearing', 1, true], ['SG90 servo', 1, true], ['N20 gearmotor', 1, true], ['21700 cell', 2, true], ['Qi receiver coil', 1, true],
  ])
})

describe('zyn_node: part file plus assembly', () => {
  test('the sled renders alone and from the assembly, byte-identical', () => {
    const alone = ev(files['zyn_node/sled.scad'], 'zyn_node/sled.scad'), asm = ev(files['zyn_node/zyn_node.scad'], 'zyn_node/zyn_node.scad')
    expect(alone.parts.map(p => p.name)).toEqual(['sled'])
    expect(asm.parts.filter(p => p.kind === 'printed').map(p => p.name)).toEqual(['sled'])
    expect(part(asm, 'sled').print).toBeUndefined()
    expect(Buffer.from(binaryStl(part(asm, 'sled').positions)).equals(Buffer.from(binaryStl(part(alone, 'sled').positions)))).toBe(true)
    expect(asm.checks.filter(c => !c.pass)).toEqual([])
  })

  test('its BOM lists the magnet ring, the coil and the board, with totals', () => {
    const b = partsBom(ev(files['zyn_node/zyn_node.scad'], 'zyn_node/zyn_node.scad').parts)
    expect(b.bought.map(x => x.id)).toEqual(expect.arrayContaining(['MagSafe magnet ring', 'Qi receiver coil', 'LiPo 403040', 'Heltec WiFi LoRa 32 V4']))
    expect(b.boards.map(x => [x.id, x.qty])).toEqual([['zyn_epd_board', 1]])
    // the Zyn can is reused, not bought: listed, but not to buy. toBuy counts units (9 vitamins + the board), not lines
    expect(b.bought.find(x => x.id === 'Zyn can')?.source).toBe('reused')
    expect(b.totals).toMatchObject({ toPrint: 1, toBuy: 10 })
    expect(shoppingList(b)).not.toContain('Zyn can')
    expect(b.totals.mass).toBeGreaterThan(0)
  })
})

test('stock OpenSCAD shims', () => {
  const shim = readFileSync(new URL('../lib/scad-editor.scad', import.meta.url), 'utf8')
  expect(shim).toMatch(/module cut_into\(into\) \{\}/)
  expect(shim).toMatch(/function magnets_attract\(a, b\) = undef;/)
})
