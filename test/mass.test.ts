// Phase 7 steps 6-7: mass and centre of gravity (infill, catalog masses, boards), pcb() as a board
// vitamin in the BOM, and interference().
import { readFileSync } from 'node:fs'
import { beforeAll, describe, expect, test } from 'vitest'
import { bomCsv, bomText, COMPONENT_G, massOf, parseCatalog, partsBom, shoppingList } from '../src/analysis/bom'
import { bom } from '../src/electronics/checks'
import type { Kernel } from '../src/kernel/geometry'
import { evaluate, type EvalResult } from '../src/kernel/run'
import { outlineArea } from '../src/lang/kicad'
import { corpus, kernel } from './util'

const files = corpus()
let k: Kernel
beforeAll(async () => { k = await kernel() })
const ev = (src: string, masses = {}, entry = 'demo/main.scad') => {
  const r = evaluate(k, { ...files, [entry]: src }, entry, masses)
  expect(r.diags.filter(d => d.severity === 'error'), JSON.stringify(r.diags)).toEqual([])
  return r
}
const checks = (r: EvalResult) => Object.fromEntries(r.checks.map(c => [c.label, c.pass ? true : c.detail]))
const part = (r: EvalResult, name: string) => r.parts.find(p => p.name === name)!

describe('mass() and cog()', () => {
  // a: 1000 mm³ PETG at 50 % = 0.635 g; b: 1000 mm³ PLA = 1.24 g
  const SRC = `
part("a", material = "petg", infill = 0.5) cube(10);
part("b", material = "pla") translate([20, 0, 0]) cube(10);
check("a", abs(mass("a") - 0.635) < 1e-9);
check("total", abs(mass() - 1.875) < 1e-9);
check("cog", norm(cog() - [(0.635 * 5 + 1.24 * 25) / 1.875, 5, 5]) < 1e-6);
check("cog of b", norm(cog("b") - [25, 5, 5]) < 1e-6);
`
  test('printed parts: volume × density × infill, centre weighted by mass', () => {
    const r = ev(SRC)
    expect(checks(r)).toEqual({ a: true, total: true, cog: true, 'cog of b': true })
    expect(part(r, 'a')).toMatchObject({ analysis: 'petg', infill: 0.5, material: undefined })
    // the BOM uses the same numbers
    const b = partsBom(r.parts)
    expect(b.printed.map(p => [p.path, p.material, +p.mass.toFixed(6)])).toEqual([['a', 'petg', 0.635], ['b', 'pla', 1.24]])
    expect(b.totals.mass).toBeCloseTo(1.875, 9)
  })

  test('a bad infill warns and counts as solid; a finish still works as material', () => {
    const r = ev('part("a", material = "brass", infill = 30) cube(10);\ncheck("m", mass("a") > 8);')
    expect(r.diags.some(d => /infill/.test(d.message))).toBe(true)
    expect(part(r, 'a')).toMatchObject({ material: 'brass', infill: undefined })
    expect(checks(r)).toEqual({ m: true })
  })

  test('a sub-assembly weighs everything under it; no part by that name is an error', () => {
    const r = ev(`
part("head") { part("x", material = "pla") cube(10); part("y", material = "pla") translate([0, 0, 10]) cube(10); }
check("head", abs(mass("head") - 2.48) < 1e-9);
check("cog", norm(cog("head") - [5, 5, 10]) < 1e-6);
check("nope", mass("nope") > 0);
`)
    expect(checks(r)).toMatchObject({ head: true, cog: true, nope: expect.stringMatching(/no part named "nope"/) })
  })

  test('vitamins: vitamin(mass =), else the catalog mass_g passed in, else unweighed and left out', () => {
    const SRC = 'part("p", material = "pla") translate([0, 0, -10]) cube(10);\nfor (i = [0:3]) translate([i * 10, 0, 0]) vitamin("M3 nut") cylinder(d = 6, h = 2, $fn = 6);\nvitamin("CA glue");\ncheck("m", mass() > 0);\ncheck("c", cog()[2] < 0);'
    const body = ev(SRC), listed = ev(SRC, { 'M3 nut': 0.5, 'CA glue': 3 })
    const nut = part(body, 'M3 nut')
    expect(massOf(nut, 'steel_304')).toBeNull() // a body says little about a bought part's mass
    expect(massOf(nut, 'steel_304', 0.5)).toBe(2)
    // unweighed: only the printed cube counts, so the centre stays in it
    expect(body.checks.map(c => c.detail)).toEqual(['mass() = 1.24', expect.stringMatching(/^cog\(\)\[2\] = -5/)])
    expect(listed.checks[0].detail).toBe('mass() = 6.24')
    // the BOM reads the same catalog, and counts what it couldn't weigh
    const cat = 'id,mass_g\nM3 nut,0.5\nCA glue,3\n'
    expect(partsBom(listed.parts, parseCatalog(cat)).bought.map(v => [v.id, v.mass])).toEqual([['M3 nut', 2], ['CA glue', 3]])
    const b = partsBom(body.parts)
    expect(b.bought.map(v => [v.id, v.mass])).toEqual([['M3 nut', null], ['CA glue', null]])
    expect(b.totals).toMatchObject({ mass: 1.24, unweighed: 2 })
    expect(bomText(b)).toMatch(/M3 nut ×4 .* · unweighed\n[^]*mass 1\.24 g \(\+2 unweighed\)/)
    expect(bomCsv(b)).toMatch(/\r\nbought,M3 nut,,,4,,,/) // blank mass cell
  })

  test('vitamin(mass =) overrides the catalog, per instance; a bad one warns and is ignored', () => {
    const r = ev('for (i = [0:1]) vitamin("LiPo", mass = 9.5) cube(5);\nvitamin("M3 nut", mass = "heavy");\ncheck("m", mass() == 19);', { LiPo: 40 })
    expect(r.checks[0].pass).toBe(true)
    expect(r.diags.map(d => d.message)).toEqual(['vitamin(mass =) needs grams, a number >= 0'])
    expect(partsBom(r.parts, parseCatalog('id,mass_g\nLiPo,40\n')).bought.map(v => [v.id, v.mass, v.unitMass])).toEqual([['LiPo', 19, 40], ['M3 nut', null, null]])
  })
})

describe('boards', () => {
  test('outline area is even-odd: cutouts subtract', () => {
    const sq = (x: number, y: number, s: number): [number, number][] => [[x, y], [x + s, y], [x + s, y + s], [x, y + s]]
    expect(outlineArea({ points: [...sq(0, 0, 10), ...sq(2, 2, 3)], paths: [[0, 1, 2, 3], [7, 6, 5, 4]] })).toBe(91)
  })

  // the board placed as a ghost, as zyn_node did before its split: % contents() holds pcb("zyn_epd_board.kicad_pcb")
  const zyn = () => ev(`use <../lib/pcb.scad>
part("sled", "Orange") cylinder(d = 60, h = 5);
module contents() translate([-13, 15, 10]) pcb("zyn_epd_board.kicad_pcb");
module can_ghost() difference() { cylinder(d = 64, h = 20); cylinder(d = 62, h = 21); }
%contents();
%can_ghost();
check("clear", interference() == []);`, {}, 'zyn_node/demo.scad')

  test('a % pcb() is still a ghost, and now a tracked board', () => {
    const r = zyn()
    expect(r.parts.map(p => [p.name, p.kind])).toEqual([['sled', 'printed'], ['zyn_epd_board', 'board']])
    expect(r.ghosts.map(g => g.label)).toEqual(['contents()', 'can_ghost()'])
    const b = part(r, 'zyn_epd_board')
    expect(b.positions.length).toBe(0) // drawn by the ghost, not twice
    expect(b.volume).toBeGreaterThan(0)
    expect(b.board).toMatchObject({ file: 'zyn_node/zyn_epd_board.kicad_pcb', area: 312, thickness: 0.8 })
    expect(checks(r)).toMatchObject({ clear: true })
    // board mass: FR-4 area × thickness, plus the allowance per component
    const n = b.board!.parts.filter(c => !c.dnp && c.inBom !== false).length
    expect(massOf(b, 'petg')).toBeCloseTo((312 * 0.8) / 1000 * 1.85 + n * COMPONENT_G, 9)
  })

  test('the BOM lists one fab line per board, expanding to its component bom()', () => {
    const r = zyn()
    const b = partsBom(r.parts, parseCatalog('id,name,unit_price,on_hand\nzyn_epd_board,EPD booster,4.5,1\n'))
    expect(b.bought).toEqual([])
    expect(b.boards).toHaveLength(1)
    const d = b.boards[0]
    expect(d).toMatchObject({ id: 'zyn_epd_board', qty: 1, where: [''], name: 'EPD booster', total: 4.5, short: 0 })
    expect(d.lines).toEqual(bom(part(r, 'zyn_epd_board').board!.parts))
    // the board is in stock, so toBuy (units) is 0 and the shopping list is empty
    expect(b.totals).toMatchObject({ cost: 4.5, unpriced: 0, toBuy: 0, toPrint: 1 })
    expect(shoppingList(b)).toBe('')
    expect(b.totals.mass).toBeCloseTo(b.printed[0].mass + d.mass!, 9)
    expect(bomCsv(b)).toMatch(/\r\nboard,zyn_epd_board,EPD booster,/)
    expect(bomCsv(b).split('\r\n').filter(l => l.startsWith('component,'))).toHaveLength(d.lines.length)
    expect(bomText(b)).toMatch(/boards \(1\):\n {2}zyn_epd_board ×1/)
  })

  test('a placed pcb() is drawn and tracked under its part, never merged into it', () => {
    const src = `use <../lib/pcb.scad>
part("case") { cube([40, 30, 2]); for (i = [0, 1]) translate([5 + i * 30, 5, 5]) pcb("zyn_epd_board.kicad_pcb"); }`
    const r = ev(src, {}, 'zyn_node/demo.scad')
    expect(r.parts.map(p => [p.name, p.kind, p.count])).toEqual([['case', 'printed', 1], ['case/zyn_epd_board', 'board', 2]])
    expect(part(r, 'case').volume).toBeCloseTo(2400, 6)
    expect(part(r, 'case/zyn_epd_board').positions.length).toBeGreaterThan(0)
    expect(partsBom(r.parts).boards[0]).toMatchObject({ qty: 2, where: ['case'] })
  })
})

describe('interference()', () => {
  test('lists pairs that intersect, assembled pose; touching is not interference', () => {
    // b touches c; lid is placed by at= into a's top (4 × 4 × 1 = 16 mm³; in print pose it would be 48)
    const r = ev(`
part("a") cube(10);
part("b") translate([8, 0, 0]) cube(10);
part("c") translate([18, 0, 0]) cube(10);
part("lid", at = [[0, 0, 10], [0, 0, 0]]) translate([0, 0, -1]) cube(4);
check("all", [for (x = interference()) [x[0], x[1], round(x[2])]] == [["a", "b", 200], ["a", "lid", 16]]);
check("with b", [for (x = interference("b")) [x[0], x[1]]] == [["a", "b"]]);
check("touching", interference("b", "c") == []);
`)
    expect(checks(r)).toEqual({ all: true, 'with b': true, touching: true })
    expect(r.checks.find(c => c.label === 'with b')!.parts).toEqual(['b'])
  })
})

test('the stock-OpenSCAD shim has infill, board and the new queries', () => {
  const shim = readFileSync(new URL('../lib/scad-editor.scad', import.meta.url), 'utf8')
  expect(shim).toMatch(/module part\(name, color, material, at, infill\)/)
  expect(shim).toMatch(/module vitamin\(id, source, board, mass\)/)
  for (const f of ['mass(name)', 'cog(name)']) expect(shim).toContain(`function ${f} = undef;`)
  expect(shim).toContain('function interference(a, b) = [];')
})

describe('ghost boards', () => {
  const PCB = 'use <../lib/pcb.scad>\n'
  const hash = (r: EvalResult, name: string) => Buffer.from(part(r, name).positions.buffer).toString('base64')

  test('a ghost board alone does not change main', () => {
    const plain = 'cube(10); translate([20, 0, 0]) sphere(5);\n'
    const a = ev(PCB + plain, {}, 'zyn_node/demo.scad'), b = ev(PCB + plain + '%pcb("zyn_epd_board.kicad_pcb");', {}, 'zyn_node/demo.scad')
    expect(b.parts.map(p => p.name)).toEqual(['zyn_epd_board', 'main'])
    expect(hash(b, 'main')).toBe(hash(a, 'main'))
  })

  test('a % pcb() below other nodes or inside a part is tracked too', () => {
    const r = ev(PCB + 'translate([0, 0, 5]) %pcb("zyn_epd_board.kicad_pcb");\npart("case") { cube(5); translate([50, 0, 0]) %pcb("zyn_epd_board.kicad_pcb"); }', {}, 'zyn_node/demo.scad')
    expect(r.parts.map(p => [p.name, p.kind, p.positions.length])).toEqual([['case', 'printed', expect.any(Number)], ['zyn_epd_board', 'board', 0], ['case/zyn_epd_board', 'board', 0]])
    expect(r.ghosts).toHaveLength(2)
  })

  test('a board placed once as a ghost and once for real is still drawn', () => {
    const r = ev(PCB + '%pcb("zyn_epd_board.kicad_pcb");\ntranslate([50, 0, 0]) pcb("zyn_epd_board.kicad_pcb");', {}, 'zyn_node/demo.scad')
    const b = part(r, 'zyn_epd_board')
    expect(b.count).toBe(2)
    expect(b.positions.length).toBeGreaterThan(0)
  })
})

test('sub-parts inherit an analysis material and infill unless they have a finish', () => {
  const r = ev('part("head", material = "pla", infill = 0.5) { part("x") cube(10); part("y", "red", material = "brass") translate([20, 0, 0]) cube(10); }')
  expect(part(r, 'head/x')).toMatchObject({ analysis: 'pla', infill: 0.5 })
  expect(part(r, 'head/y')).toMatchObject({ analysis: undefined, material: 'brass', infill: 0.5 })
})
