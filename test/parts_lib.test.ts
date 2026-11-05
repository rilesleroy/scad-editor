// hardware/parts/: every body and cutter evaluates headless, key sizes are right,
// and catalog.csv has a row for every stock id the library defines (rows for other parts are fine).
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { beforeAll, describe, expect, test } from 'vitest'
import type { Kernel } from '../src/kernel/geometry'
import { evaluate } from '../src/kernel/run'
import { CAD, corpus, kernel } from './util'

const files = corpus()
let k: Kernel
beforeAll(async () => { k = await kernel() })

// as a model folder would: <hardware>/demo/main.scad including ../parts/<lib>
const run = (lib: string, src: string) => {
  const r = evaluate(k, { ...files, 'demo/main.scad': `include <../parts/${lib}>\n$fn = 24;\n${src}` }, 'demo/main.scad')
  expect(r.diags.filter(d => d.severity === 'error'), JSON.stringify(r.diags)).toEqual([])
  expect(r.ok).toBe(true)
  return r
}
const solid = (r: ReturnType<typeof run>) => {
  expect(r.parts).toHaveLength(1)
  expect(r.parts[0].volume).toBeGreaterThan(0)
  return r.parts[0]
}
// a row of every call, 80 mm apart along X
const row = (calls: string[]) => calls.map((c, i) => `translate([${i * 80}, 0, 0]) ${c};`).join('\n')
const near = (got: number[][] | null, want: number[][]) =>
  want.forEach((v, i) => v.forEach((x, j) => expect(got![i][j]).toBeCloseTo(x, 1)))

const DEMOS: Record<string, string[]> = {
  'fasteners.scad': [
    'shcs(3, 10)', 'button_head(4, 8)', 'nut(5)', 'washer(2.5)', 'heatset(3)', 'standoff(2.5, 10)',
    'difference() { translate([-5, -5, -12]) cube([10, 10, 12]); shcs_hole(3, 10, head_depth = 3); }',
    'difference() { translate([-5, -5, 0]) cube([10, 10, 8]); nut_trap(3, 8); }',
    'difference() { translate([-5, -5, -10]) cube([10, 10, 10]); heatset_hole(4); }',
  ],
  'magnets.scad': [
    'magnet(4, 2)', 'magnet(10, 3, pole = "S")',
    'difference() { translate([-4, -4, -1]) cube([8, 8, 3]); magnet_pocket(4, 2); }',
    'difference() { translate([-4, -4, -1]) cube([8, 8, 3]); magnet_pocket(4, 2, fit = "glue"); }',
  ],
  'bearings.scad': [
    'bearing("608")', 'bearing("MR105")', 'bearing(5)',
    'difference() { translate([-14, -14, -2]) cube([28, 28, 9]); bearing_pocket("608", floor = 2); }',
  ],
  'motion.scad': [
    'servo("SG90")', 'servo("MG90S", horn = false)', 'n20()',
    'difference() { translate([-25, -10, -3]) cube([40, 20, 3]); servo_mount("SG90", 3); }',
    'difference() { translate([-10, -10, -26]) cube([20, 20, 28]); n20_mount(wall = 2); }',
  ],
  'power.scad': [
    'cell("21700")', 'cell("18650")', 'cell("D")', 'qi_coil()',
    'difference() { translate([-15, -15, 0]) cube([70, 30, 20]); cell_cradle("18650", n = 2, ends = 1); }',
    'difference() { translate([-20, -20, -1]) cube([40, 40, 3]); qi_coil_pocket(); }',
  ],
}

describe('parts library', () => {
  for (const [lib, calls] of Object.entries(DEMOS)) {
    test(`${lib}: every body and cutter evaluates`, () => {
      const r = run(lib, row(calls))
      expect(solid(r).bodies).toBeGreaterThanOrEqual(calls.length)
      expect(r.echo.filter(e => e.includes('not a stock'))).toEqual([])
    })
    test(`${lib} renders alone (stock OpenSCAD use <>)`, () => {
      const r = evaluate(k, files, `parts/${lib}`)
      expect(r.diags.filter(d => d.severity === 'error')).toEqual([])
    })
  }

  test('M3x10 SHCS: 10 mm shank below the seat, 3 mm head above', () => {
    near(solid(run('fasteners.scad', 'shcs(3, 10);')).bbox, [[-2.75, -2.75, -10], [2.75, 2.75, 3]])
  })
  test('non-stock lengths warn with the nearest stock lengths but still draw', () => {
    const r = run('fasteners.scad', 'shcs(3, 9); translate([20, 0, 0]) button_head(3, 2); translate([40, 0, 0]) standoff(3, 7);')
    expect(r.echo).toEqual(['ECHO: "M3x9 not a stock length (8, 10)"', 'ECHO: "M3x2 not a stock length (4)"', 'ECHO: "M3x7 standoff not a stock length (6, 8)"'])
    expect(solid(r).bodies).toBe(3)
  })
  test('an unknown size is an error', () => {
    const r = evaluate(k, { ...files, 'demo/main.scad': 'include <../parts/fasteners.scad>\nshcs(3.5, 10);' }, 'demo/main.scad')
    expect(r.diags.some(d => d.severity === 'error' && d.message.includes('no M3.5 socket head'))).toBe(true)
  })
  test('cutters share the body origin', () => {
    // a magnet in its press pocket, a nut in its trap: each body fills its cutter apart from the clearance
    near(solid(run('magnets.scad', 'magnet_pocket(4, 2, fit = "glue");')).bbox, [[-2.125, -2.125, -0.2], [2.125, 2.125, 2]])
    near(solid(run('fasteners.scad', 'heatset_hole(3);')).bbox, [[-2, -2, -6.7], [2, 2, 0]])
    near(solid(run('bearings.scad', 'bearing("608");')).bbox, [[-11, -11, 0], [11, 11, 7]])
    near(solid(run('power.scad', 'cell("D");')).bbox, [[-17.1, -17.1, 0], [17.1, 17.1, 61.5]])
  })
  test('every library id is in catalog.csv', () => {
    const ids = (lib: string, expr: string) => {
      const r = run(lib, `echo(${expr});`)
      return JSON.parse(r.echo[0].slice('ECHO: '.length)) as string[]
    }
    const want = [
      ...ids('fasteners.scad', '[for (r = SCREW_L) for (l = r[1]) each [shcs_id(r[0], l), button_head_id(r[0], l)]]'),
      ...ids('fasteners.scad', '[for (r = NUT) each [nut_id(r[0]), washer_id(r[0]), heatset_id(r[0])]]'),
      ...ids('fasteners.scad', '[for (r = STANDOFF) for (l = STANDOFF_L) standoff_id(r[0], l)]'),
      ...ids('magnets.scad', '[for (m = MAGNETS) magnet_id(m[0], m[1])]'),
      ...ids('bearings.scad', '[for (b = BEARINGS) bearing_id(b[0])]'),
      ...ids('motion.scad', 'concat([for (s = SERVOS) servo_id(s[0])], [n20_id()])'),
      ...ids('power.scad', 'concat([for (c = CELLS) cell_id(c[0])], [qi_id()])'),
    ]
    expect(want).toContain('M3x10 SHCS')
    expect(want).toContain('magnet 4x2 N52')
    const csv = readFileSync(join(CAD, 'parts/catalog.csv'), 'utf8').trim().split('\n')
    expect(csv[0]).toBe('id,name,supplier,url,unit_price,mass_g,on_hand')
    const rows = csv.slice(1).map(l => l.split(','))
    const have = rows.map(r => r[0])
    expect(new Set(have).size).toBe(have.length) // the BOM joins on id
    expect(want.filter(id => !have.includes(id))).toEqual([])
    for (const r of rows.filter(r => want.includes(r[0]))) {
      expect(r).toHaveLength(7)
      expect(r[1]).not.toBe('')
      expect([r[2], r[3], r[4], r[6]]).toEqual(['', '', '', '']) // no invented suppliers, links, prices or stock
    }
  })
})
