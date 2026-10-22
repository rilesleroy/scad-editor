import { describe, expect, test } from 'vitest'
import { run } from './util'

const size = (b: [number[], number[]] | null) => b![1].map((x, i) => x - b![0][i])
const checks = async (src: string) => (await run(src)).checks.map(c => [c.label, c.pass, c.detail])

describe('geometry queries', () => {
  test('gap() is exact at any distance and terminates for empty parts', async () => {
    const r = await checks(`
      part("a") cube(1);
      part("far") translate([2000, 0, 0]) cube(1);
      part("near") translate([5, 0, 0]) cube(1);
      part("ring") difference() { cylinder(r = 50, h = 1, $fn = 64); translate([0, 0, -1]) cylinder(r = 40, h = 3, $fn = 64); }
      part("empty") difference() { cube(1); cube(3, center = true); }
      check("far", gap("a", "far") > 1500);
      check("near", gap("a", "near") == 4);
      check("ring", gap("ring", "a") > 38 && gap("ring", "a") < 40);
      check("empty", gap("a", "empty") > 0);
    `)
    expect(r.map(c => c[1])).toEqual([true, true, true, true])
  })
  test('gap() stays fast and exact for dense parts offset on two axes', async () => {
    // 45 degrees is a vertex direction of the 128-gon, so the gap is between the rings that straddle the equator
    const t = performance.now()
    const r = await checks(`
      part("a") sphere(10, $fn = 128);
      part("b") translate([50, 50, 0]) sphere(10, $fn = 128);
      check("g", abs(gap("a", "b") - (50 * sqrt(2) - 20 * sin(180 * 31.5 / 64))) < 1e-9);
    `)
    expect(r[0][1]).toBe(true)
    expect(performance.now() - t).toBeLessThan(2000) // was 11.7 s
  })
  test('comparison checks evaluate their operands once', async () => {
    const r = await run('part("a") cube(1); function v() = echo("q") volume("a"); check("c", v() == 1);')
    expect(r.checks[0].pass).toBe(true)
    expect(r.echo.filter(e => e.includes('"q"'))).toHaveLength(1)
  })
  test('failed comparison checks report both operands', async () => {
    expect(await checks('part("a") cube(2); check("v", volume("a") < 1);')).toEqual([['v', false, 'volume("a") = 8, want < 1']])
  })
})

describe('parts', () => {
  test('part()s inside modules are split out; other geometry is main', async () => {
    const r = await run('module layout() { part("a") cube(1); translate([5, 0, 0]) part("b") cube(2); sphere(1); } layout(); check("a", volume("a") == 1);')
    expect(r.parts.map(p => p.name)).toEqual(['a', 'b', 'main'])
    expect(r.parts[1].volume).toBeCloseTo(8)
    expect(r.parts[1].bbox![0][0]).toBeCloseTo(5)
    expect(r.checks[0].pass).toBe(true)
  })
  test('same-named part()s are one part, so export writes one file and queries see all of it', async () => {
    const r = await run('for (i = [0:2]) part("leg") translate([i * 10, 0, 0]) cube(1); check("v", abs(volume("leg") - 3) < 1e-9);')
    expect(r.parts.map(p => [p.name, p.bodies])).toEqual([['leg', 3]])
    expect(r.parts[0].volume).toBeCloseTo(3)
    expect(r.checks[0].pass).toBe(true)
  })
  test('a part() under % does not make its parent warn', async () => {
    const r = await run('difference() { cube(5); %part("x") cube(1); }')
    expect(r.diags.filter(d => d.severity === 'warning')).toEqual([])
    expect(r.parts.map(p => p.name)).toEqual(['main'])
  })
})

describe('OpenSCAD geometry semantics', () => {
  const ring = (pre: string) => run(`rotate_extrude(${pre}$fn = 32) translate([10, 0]) square(2);`)

  test('rotate_extrude with a negative angle sweeps clockwise and stays outside-out', async () => {
    const p = (await ring('angle = -90, ')).parts[0]
    expect(p.volume).toBeGreaterThan(0)
    expect(p.bbox![1][1]).toBeCloseTo(0)
    expect(p.bbox![0][1]).toBeCloseTo(-12)
  })
  test('rotate_extrude(angle = 0) builds nothing', async () => {
    expect((await ring('angle = 0, ')).parts).toEqual([])
  })
  test('rotate_extrude spreads $fn over a partial sweep', async () => {
    // 8 slices of a square: 4 sides x 8 x 2 + 2 square end caps
    expect((await ring('angle = 90, ')).parts[0].tri.length).toBe(68)
  })
  test('rotate_extrude accepts a profile left of the axis', async () => {
    const right = (await ring('')).parts[0]
    const left = (await run('rotate_extrude($fn = 32) translate([-12, 0]) square(2);')).parts[0]
    expect(left.volume).toBeCloseTo(right.volume)
    const quarter = (await run('rotate_extrude(angle = 90, $fn = 32) translate([-12, 0]) square(2);')).parts[0]
    expect(quarter.bbox![0].slice(0, 2).map(x => Math.round(x))).toEqual([-12, -12])
    expect(quarter.bbox![1].slice(0, 2).map(x => Math.round(x))).toEqual([0, 0])
  })
  test('resize(auto) uses the scale of the largest new size, shrinking too', async () => {
    expect(size((await run('resize([5, 0, 0], auto = true) cube(10);')).parts[0].bbox)).toEqual([5, 5, 5])
    expect(size((await run('resize([10, 0, 0], auto = true) cube([20, 10, 5]);')).parts[0].bbox)).toEqual([10, 5, 2.5])
    expect(size((await run('resize([40, 0, 0], auto = [true, false, true]) cube([20, 10, 5]);')).parts[0].bbox)).toEqual([40, 10, 10])
    // 2D: z is ignored when picking the largest new size
    expect(size((await run('resize([5, 0, 10], auto = true) square([20, 10]);')).parts[0].bbox).slice(0, 2)).toEqual([5, 2.5])
  })
  test('polyhedron triangulates concave faces instead of fanning them', async () => {
    const pts = [[0, 0], [2, 0], [2, 1], [1, 1], [1, 2], [0, 2]]
    const points = [...pts.map(p => [...p, 0]), ...pts.map(p => [...p, 1])]
    const faces = [[2, 1, 0, 5, 4, 3], [8, 9, 10, 11, 6, 7], ...[0, 1, 2, 3, 4, 5].map(i => [i, (i + 1) % 6, ((i + 1) % 6) + 6, i + 6])]
    const p = (await run(`polyhedron(${JSON.stringify(points)}, ${JSON.stringify(faces)});`)).parts[0]
    expect(p.volume).toBeCloseTo(3)
    // no triangle may cover the notch at x > 1, y > 1
    for (let t = 0; t < p.positions.length; t += 9) {
      const c = [0, 1].map(k => (p.positions[t + k] + p.positions[t + 3 + k] + p.positions[t + 6 + k]) / 3)
      expect(c[0] > 1 && c[1] > 1, `triangle centroid ${c}`).toBe(false)
    }
  })
})

test('gap() stays exact for dense parts at a designed clearance', async () => {
  const r = await run('part("a") cylinder(r=50,h=10,$fn=256); part("b") translate([3,2,15]) cylinder(r=20,h=10,$fn=256); check("ge", gap("a","b") >= 5); check("eq", gap("a","b") == 5);')
  expect(r.checks.map(c => [c.label, c.pass])).toEqual([['ge', true], ['eq', true]])
})
