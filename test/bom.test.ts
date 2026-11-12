// Phase 7: vitamin() (bought parts), the BOM built from the assembly tree, and the catalog.csv join.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, test } from 'vitest'
import { bomCsv, bomText, parseCatalog, parseCsv, partsBom, shoppingList } from '../src/analysis/bom'
import type { Kernel } from '../src/kernel/geometry'
import { evaluate, type EvalResult, type TreeNode } from '../src/kernel/run'
import { binaryStl } from '../src/ui/stl'
import { CAD, corpus, kernel, run } from './util'

const files = corpus()
let k: Kernel
beforeAll(async () => { k = await kernel() })

// fasteners + magnets from the parts library: cutters in the printed parts, bodies wrapped in vitamin().
// One position list places hole and screw; 4 legs × 2 screws = 8.
const MODEL = (vitamins: boolean) => `
include <../parts/fasteners.scad>
include <../parts/magnets.scad>
$fn = 24;
screws = [[5, 5], [35, 5]];
module leg() part("leg") {
  difference() { cube([40, 10, 10]); for (p = screws) translate([p.x, p.y, 10]) shcs_hole(3, 10); }
  ${vitamins ? 'for (p = screws) translate([p.x, p.y, 10]) vitamin(shcs_id(3, 10)) shcs(3, 10);' : ''}
}
part("base") {
  difference() { cube([40, 60, 4]); translate([20, 52, 2]) magnet_pocket(4, 2); }
  ${vitamins ? 'translate([20, 52, 2]) vitamin(magnet_id(4, 2)) magnet(4, 2, pole = "N");' : ''}
  for (i = [0:3]) translate([0, i * 12, 4]) leg();
}
${vitamins ? 'vitamin("CA glue", source = "bulk");' : ''}
check("screw heads sit on the legs", bbox("M3x10 SHCS")[1][2] > 16.9);
check("screws clear their holes", overlap("M3x10 SHCS", "leg") < 0.5);
`
const model = (vitamins = true) => {
  const r = evaluate(k, { ...files, 'demo/main.scad': MODEL(vitamins) }, 'demo/main.scad')
  expect(r.diags.filter(d => d.severity === 'error'), JSON.stringify(r.diags)).toEqual([])
  return r
}
const part = (r: EvalResult, name: string) => r.parts.find(p => p.name === name)!

describe('vitamin()', () => {
  test('bought parts are placed like parts, named by path, counted through repeats', () => {
    const r = model()
    expect(r.parts.map(p => [p.name, p.kind, p.count])).toEqual([
      ['base', 'printed', 1], ['base/magnet 4x2 N52', 'vitamin', 1], ['base/leg', 'printed', 4],
      ['base/leg/M3x10 SHCS', 'vitamin', 8], ['CA glue', 'vitamin', 1],
    ])
    expect(part(r, 'CA glue')).toMatchObject({ source: 'bulk', volume: 0, bbox: null })
    expect(part(r, 'CA glue').positions.length).toBe(0)
    // drawn in steel, not in the colour of the part around them
    expect(part(r, 'base/leg/M3x10 SHCS')).toMatchObject({ color: '#a3a7ad', material: 'steel' })
    expect(r.checks.map(c => [c.label, c.pass, c.detail])).toEqual([
      ['screw heads sit on the legs', true, expect.any(String)], ['screws clear their holes', true, expect.any(String)],
    ])
    const paths: string[] = []
    const visit = (n: TreeNode) => { if (n.part) paths.push(n.part); n.children.forEach(visit) }
    visit(r.tree!)
    expect(paths.filter(p => p.endsWith('SHCS'))).toHaveLength(8)
  })

  test('vitamins never change the printed parts (same STL bytes)', () => {
    const a = model(true), b = model(false)
    for (const name of ['base', 'base/leg']) expect(Buffer.from(binaryStl(part(a, name).positions)).equals(Buffer.from(binaryStl(part(b, name).positions)))).toBe(true)
  })

  test('a vitamin without an id warns and keeps its geometry', async () => {
    const r = await run('vitamin() cube(2);')
    expect(r.diags.some(d => /vitamin\(id\)/.test(d.message))).toBe(true)
    expect(r.parts.map(p => [p.name, p.kind])).toEqual([['main', 'printed']])
  })

  test('a file with vitamins and no part() still exports the rest as main', async () => {
    const r = await run('cube(5);\ntranslate([10, 0, 0]) vitamin("M3 nut") cylinder(d = 6, h = 2.4);')
    expect(r.parts.map(p => [p.name, p.kind])).toEqual([['M3 nut', 'vitamin'], ['main', 'printed']])
    expect(part(r, 'main').volume).toBeCloseTo(125)
  })

  test('the stock-OpenSCAD shim draws a vitamin body as a % ghost: previewed, never rendered or exported', async () => {
    const shim = readFileSync(new URL('../lib/scad-editor.scad', import.meta.url), 'utf8').replace('module vitamin(', 'module shim_vitamin(')
    const r = await run(`include <shim.scad>\ncube(1);\nshim_vitamin("M3 nut") translate([5, 0, 0]) cube(2);\nshim_vitamin("CA glue", source = "bulk");`, { 'shim.scad': shim })
    expect(r.parts.map(p => [p.name, p.volume])).toEqual([['main', 1]])
    expect(r.ghosts.map(g => g.mod)).toEqual(['%'])
  })
})

describe('parseCsv', () => {
  test('quoted fields, escaped quotes, line breaks inside quotes, CRLF, BOM and blank lines', () => {
    expect(parseCsv('﻿a,b,c\r\n"x, y","say ""hi""","two\nlines"\r\n\r\n1,,3\n')).toEqual([
      ['a', 'b', 'c'], ['x, y', 'say "hi"', 'two\nlines'], ['1', '', '3'],
    ])
    expect(parseCsv('a,b')).toEqual([['a', 'b']])
  })
  test('a quote inside an unquoted field is just a character (an inch mark)', () => {
    expect(parseCsv('1/4" washer,0.05\nM3 nut,0.02\n')).toEqual([['1/4" washer', '0.05'], ['M3 nut', '0.02']])
  })
})

// a fixture catalog: priced, partly stocked, one supplier quoted with a comma
const CATALOG = [
  'id,name,supplier,url,unit_price,mass_g,on_hand',
  'M3x10 SHCS,ISO 4762 M3x10 A2,"Bolts, Inc",https://example.com/m3x10,0.06,1.06,5',
  'magnet 4x2 N52,4x2 disc,Magnets Co,,0.25,0.19,10',
  'CA glue,,,,4.50,,',
].join('\n')

describe('BOM', () => {
  test('printed and bought sections, catalog join, totals and shortages', () => {
    const b = partsBom(model().parts, parseCatalog(CATALOG))
    expect(b.printed.map(p => [p.path, p.material, p.qty])).toEqual([['base', 'petg', 1], ['base/leg', 'petg', 4]])
    const leg = b.printed[1]
    expect(leg.mass).toBeCloseTo((leg.volume / 1000) * 1.27)
    expect(leg.filament).toBe(leg.mass)
    expect(b.bought.map(v => [v.id, v.qty, v.where, v.unitPrice, v.total, v.onHand, v.short])).toEqual([
      ['magnet 4x2 N52', 1, ['base'], 0.25, 0.25, 10, 0],
      ['M3x10 SHCS', 8, ['base/leg'], 0.06, expect.closeTo(0.48), 5, 3],
      ['CA glue', 1, [''], 4.5, 4.5, null, null],
    ])
    expect(b.bought[1]).toMatchObject({ supplier: 'Bolts, Inc', unitMass: 1.06 })
    // toBuy is a unit count like toPrint (3 screws + 1 glue), not the 3 BOM lines that need buying
    expect(b.totals).toMatchObject({ unpriced: 0, unweighed: 1, toPrint: 5, toBuy: 4 }) // CA glue has no mass_g
    const units = [...shoppingList(b).matchAll(/^(\d+) × /gm)].reduce((n, m) => n + Number(m[1]), 0)
    expect(b.totals.toBuy).toBe(units) // the same number the shopping list asks for
    expect(b.totals.cost).toBeCloseTo(0.25 + 0.48 + 4.5)
    expect(b.totals.mass).toBeCloseTo(b.printed[0].mass + leg.mass + 0.19 + 8 * 1.06)
  })

  test('ids missing from the catalog give blank cells, not errors', () => {
    const b = partsBom(model().parts, parseCatalog('id,name,supplier,url,unit_price,mass_g,on_hand\n'))
    expect(b.bought.every(v => v.unitPrice === null && v.total === null && v.onHand === null && v.short === null && v.name === '')).toBe(true)
    expect(b.totals).toMatchObject({ cost: 0, unpriced: 3 })
    expect(partsBom(model().parts).totals.unpriced).toBe(3) // no catalog at all
  })

  test('quantities multiply through nested repeats', () => {
    const parts = [
      { name: 'leg', kind: 'printed', count: 4 },
      { name: 'leg/M3x8 SHCS', parent: 'leg', kind: 'vitamin', count: 8 },
      { name: 'top/M3x8 SHCS', parent: 'top', kind: 'vitamin', count: 2 },
    ].map(p => ({ volume: 0, ...p })) as never
    expect(partsBom(parts).bought).toMatchObject([{ id: 'M3x8 SHCS', qty: 10, where: ['leg', 'top'] }])
  })

  test('CSV, shopping list and agent text', () => {
    const b = partsBom(model().parts, parseCatalog(CATALOG))
    const rows = parseCsv(bomCsv(b))
    expect(rows[0].slice(0, 5)).toEqual(['section', 'item', 'name', 'material', 'qty'])
    expect(rows.map(r => [r[0], r[1]])).toEqual([
      ['section', 'item'], ['printed', 'base'], ['printed', 'base/leg'],
      ['bought', 'magnet 4x2 N52'], ['bought', 'M3x10 SHCS'], ['bought', 'CA glue'], ['total', ''],
    ])
    expect(rows[4][9]).toBe('Bolts, Inc') // quoted on the way out, parsed back whole
    expect(rows[4][14]).toBe('3')
    // the screws are 3 short; the glue's stock is unknown, so all of it; the magnets are covered
    expect(shoppingList(b)).toBe([
      '# Bolts, Inc', '3 × M3x10 SHCS · ISO 4762 M3x10 A2 · 0.18 (0.06 ea) · https://example.com/m3x10', '',
      '# bulk', '1 × CA glue · 4.5 (4.5 ea) · on hand unknown', '',
    ].join('\n'))
    const t = bomText(b)
    expect(t).toMatch(/^ {2}base\/leg · petg · ×4 · /m)
    expect(t).toContain('  M3x10 SHCS ×8 · in base/leg · 0.06 ea = 0.48 · on hand 5, short 3')
    expect(t).toContain('  CA glue ×1 · in (top) · bulk · 4.5 ea = 4.5 · on hand ? · unweighed')
    expect(t).toMatch(/^totals: cost 5\.23 · mass [\d.]+ g \(\+1 unweighed\) · 5 to print · 4 to buy$/m)
  })

  test('the real catalog joins the library ids', () => {
    const cat = parseCatalog(readFileSync(join(CAD, 'parts/catalog.csv'), 'utf8'))
    const b = partsBom(model().parts, cat)
    expect(b.bought.map(v => [v.id, v.unitMass, v.name !== ''])).toEqual([
      ['magnet 4x2 N52', 0.19, true], ['M3x10 SHCS', 1.06, true], ['CA glue', null, false],
    ])
  })
})
