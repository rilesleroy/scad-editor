import { describe, expect, test } from 'vitest'
import { guessMaterial, MATERIALS } from '../src/analysis/materials'
import { massProperties, overhangs, sectionArea, surfaceArea, type Vec3 } from '../src/analysis/mesh'
import { printEstimate } from '../src/analysis/print'
import { boxTemps, solveThermal, surfaceTemps, wallThickness } from '../src/analysis/thermal'
import { voxelize, type Grid } from '../src/analysis/voxel'
import { thermalJob } from '../src/analysis/worker'

// --- mesh builders: outward CCW, like the kernel's output ---------------------

/** Axis-aligned box; flip reverses the winding (an inner box then subtracts). */
function box(lo: Vec3, hi: Vec3, flip = false): Float32Array {
  const c = (i: number, j: number, k: number) => [i ? hi[0] : lo[0], j ? hi[1] : lo[1], k ? hi[2] : lo[2]]
  const quads = [
    [[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]], [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]],
    [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]], [[0, 1, 0], [0, 1, 1], [1, 1, 1], [1, 1, 0]],
    [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]],
  ]
  const out: number[] = []
  for (const q of quads) for (const t of [[0, 1, 2], [0, 2, 3]]) {
    const v = t.map(i => c(q[i][0], q[i][1], q[i][2]))
    out.push(...(flip ? [v[0], v[2], v[1]] : v).flat())
  }
  return new Float32Array(out)
}

/** n-gon prism along z, centred on (cx, cy). */
function cylinder(r: number, z0: number, z1: number, n: number, cx = 0, cy = 0): Float32Array {
  const p = (i: number, z: number) => [cx + r * Math.cos((2 * Math.PI * i) / n), cy + r * Math.sin((2 * Math.PI * i) / n), z]
  const out: number[] = []
  for (let i = 0; i < n; i++) {
    out.push(...p(i, z0), ...p(i + 1, z0), ...p(i + 1, z1), ...p(i, z0), ...p(i + 1, z1), ...p(i, z1))
    out.push(cx, cy, z0, ...p(i + 1, z0), ...p(i, z0))
    out.push(cx, cy, z1, ...p(i, z1), ...p(i + 1, z1))
  }
  return new Float32Array(out)
}

const cat = (...a: Float32Array[]) => { const o = new Float32Array(a.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of a) { o.set(x, i); i += x.length } return o }
const rotZ = (p: Float32Array, deg: number) => {
  const c = Math.cos((deg * Math.PI) / 180), s = Math.sin((deg * Math.PI) / 180), o = p.slice()
  for (let i = 0; i < p.length; i += 3) { o[i] = c * p[i] - s * p[i + 1]; o[i + 1] = s * p[i] + c * p[i + 1] }
  return o
}
const solidCells = (g: Grid, part?: number) => g.label.reduce((n, l) => n + (part === undefined ? +(l >= 0) : +(l === part)), 0)
const rel = (a: number, b: number) => Math.abs(a - b) / Math.abs(b)

// --- materials ---------------------------------------------------------------

test('material table and name heuristics', () => {
  expect(MATERIALS.aluminium_6061.k).toBe(167)
  expect(MATERIALS.petg.k).toBe(0.2)
  for (const [name, id] of [['heatsink', 'aluminium_6061'], ['hs_fins', 'aluminium_6061'], ['lens', 'pc'], ['gasket', 'tpu'],
    ['star', 'mcpcb'], ['star_led_mount_holder', 'petg'], ['star_led_mount_lens', 'pc'], ['cap', 'petg'], ['finger', 'petg'],
    ['lens_holder', 'petg'], ['lens_cap', 'petg'], ['gasket_holder', 'petg'], ['heat sink', 'aluminium_6061'], ['o-ring', 'tpu'],
    ['star_led (ghost 1)', 'mcpcb']])
    expect([name, guessMaterial(name)]).toEqual([name, id])
})

// --- mesh measures -------------------------------------------------------------

describe('mesh measures', () => {
  const b = box([3, -4, 7], [13, 16, 37]) // 10 × 20 × 30

  test('box volume, area, mass, centre, inertia', () => {
    expect(rel(massProperties(b, 1).volume, 6000)).toBeLessThan(1e-6)
    expect(rel(surfaceArea(b), 2200)).toBeLessThan(1e-6)
    const mp = massProperties(b, 1.24)
    const m = 6000 * 1.24e-3
    expect(rel(mp.mass, m)).toBeLessThan(1e-6)
    mp.centre.forEach((x, i) => expect(Math.abs(x - [8, 6, 22][i])).toBeLessThan(1e-6))
    const diag = [m / 12 * (400 + 900), m / 12 * (100 + 900), m / 12 * (100 + 400)]
    diag.forEach((d, i) => expect(rel(mp.inertia[i][i], d)).toBeLessThan(1e-6))
    expect(Math.abs(mp.inertia[0][1]) + Math.abs(mp.inertia[1][2]) + Math.abs(mp.inertia[0][2])).toBeLessThan(1e-6 * diag[0])
    ;[...diag].sort((a, c) => a - c).forEach((d, i) => expect(rel(mp.principal[i], d)).toBeLessThan(1e-6))
  })

  test('principal moments survive a rotation', () => {
    const a = massProperties(b, 1).principal, r = massProperties(rotZ(b, 30), 1)
    expect(Math.abs(r.inertia[0][1])).toBeGreaterThan(1) // genuinely off-diagonal
    a.forEach((x, i) => expect(rel(r.principal[i], x)).toBeLessThan(1e-5))
  })

  test('section area counts holes', () => {
    const holed = cat(box([0, 0, 0], [20, 20, 10]), box([5, 5, 2], [15, 12, 8], true))
    expect(rel(sectionArea(holed, 2, 5), 400 - 70)).toBeLessThan(1e-6)
    expect(rel(sectionArea(holed, 0, 10), 200 - 42)).toBeLessThan(1e-6)
    expect(rel(sectionArea(holed, 1, 6), 200 - 60)).toBeLessThan(1e-6)
    const n = 48, cyl = cylinder(4, -1, 3, n)
    expect(rel(sectionArea(cyl, 2, 0.5), (n / 2) * 16 * Math.sin((2 * Math.PI) / n))).toBeLessThan(1e-6)
  })

  test('overhangs skip the build plate', () => {
    const onBed = box([0, 0, 0], [10, 10, 2])
    const floating = box([20, 0, 5], [30, 10, 10])
    expect(overhangs(onBed).area).toBe(0)
    expect(rel(overhangs(floating, 45, [0, 0, 1], 0).area, 100)).toBeLessThan(1e-6)
    const both = overhangs(cat(onBed, floating))
    expect(rel(both.area, 100)).toBeLessThan(1e-6)
    expect([...both.mask].reduce((a, x) => a + x, 0)).toBe(2)
    expect([...both.mask.subarray(12)].reduce((a, x) => a + x, 0)).toBe(2) // both in the floating box
  })
})

// --- voxels --------------------------------------------------------------------

describe('voxelize', () => {
  test('box volume within 2 %', () => {
    const g = voxelize([{ positions: box([3, -4, 7], [13, 16, 37]) }], { cell: 0.37 })
    expect(rel(solidCells(g) * g.cell ** 3, 6000)).toBeLessThan(0.02)
  })

  test('rays exactly through face diagonals count once', () => {
    // cell 0.5 puts column centres exactly on the y = x diagonals of the top and bottom faces
    const g = voxelize([{ positions: box([0, 0, 0], [10, 10, 10]) }], { cell: 0.5 })
    expect(solidCells(g)).toBe(20 ** 3)
  })

  test('hollow box leaves the cavity empty', () => {
    const g = voxelize([{ positions: cat(box([0, 0, 0], [20, 20, 20]), box([5, 5, 5], [15, 15, 15], true)) }], { cell: 0.4 })
    const centre = Math.floor(g.nx / 2) + g.nx * (Math.floor(g.ny / 2) + g.ny * Math.floor(g.nz / 2))
    expect(g.label[centre]).toBe(-1)
    expect(rel(solidCells(g) * g.cell ** 3, 7000)).toBeLessThan(0.02)
  })

  test('later part wins, auto cell respects the budget, fast on a fine cylinder', () => {
    const g0 = voxelize([{ positions: box([0, 0, 0], [10, 10, 10]) }, { positions: box([5, 0, 0], [15, 10, 10]) }], { maxCells: 50_000 })
    expect(g0.nx * g0.ny * g0.nz).toBeLessThanOrEqual(50_000)
    expect(rel(solidCells(g0, 1) * g0.cell ** 3, 1000)).toBeLessThan(0.05)
    expect(rel(solidCells(g0, 0) * g0.cell ** 3, 500)).toBeLessThan(0.05)

    const cyl = cylinder(20, 0, 8, 2000) // 8000 triangles
    const t0 = performance.now()
    const g = voxelize([{ positions: cyl }], { cell: 0.2 })
    const ms = performance.now() - t0
    console.log(`voxelize ${g.nx}×${g.ny}×${g.nz}, ${cyl.length / 9} tris: ${ms.toFixed(0)} ms`)
    expect(g.nx * g.ny).toBeGreaterThanOrEqual(200 * 200)
    expect(ms).toBeLessThan(1000)
    expect(rel(solidCells(g) * g.cell ** 3, massProperties(cyl, 1).volume)).toBeLessThan(0.02)
  })

  // the column buffers and used-list belong to the grid, not to a part: scanning the same geometry
  // twice must leave exactly the later part behind, with no crossings left over from the first pass
  test('reused column buffers leave exactly the later part', () => {
    const cube = box([0, 0, 0], [12, 8, 6])
    const once = voxelize([{ positions: cube }], { cell: 0.5 })
    const twice = voxelize([{ positions: cube }, { positions: cube }], { cell: 0.5 })
    expect([twice.nx, twice.ny, twice.nz]).toEqual([once.nx, once.ny, once.nz])
    const count = (l: Int16Array, p: number) => l.reduce((n, x) => n + +(x === p), 0)
    expect(count(twice.label, 0)).toBe(0)
    expect(count(twice.label, 1)).toBe(count(once.label, 0))
  })
})

// --- thermal -------------------------------------------------------------------

describe('thermal', () => {
  test('lumped aluminium cube: ΔT = P / hA, energy balance', async () => {
    const cube = box([0, 0, 0], [20, 20, 20])
    const g = voxelize([{ positions: cube }], { cell: 0.5 })
    const r = await solveThermal(g, { materials: ['aluminium_6061'], sources: [{ part: 0, watts: 1 }], ambient: 20, h: 10 })
    expect(r.converged).toBe(true)
    expect(rel(r.max.celsius - 20, 1 / (10 * 2400e-6))).toBeLessThan(0.03)
    expect(r.parts[0].max - r.parts[0].min).toBeLessThan(0.1) // Biot ≈ 1e-3
    expect(r.balanceError).toBeLessThan(0.005)
    expect(rel(r.parts[0].convected, 1)).toBeLessThan(0.005)
    const s = surfaceTemps(cube, g, r.T)
    expect(s.length).toBe(cube.length / 3)
    expect(s.every(Number.isFinite)).toBe(true)
  })

  test('worker job corrects staircase area on an awkward grid', async () => {
    const cube = rotZ(box([-10, -10, 0], [10, 10, 20]), 30) // slanted walls: voxel area ≈ 1.37× true
    const r = await thermalJob({
      type: 'thermal', seq: 1, parts: [{ name: 'heatsink', positions: cube, material: 'aluminium_6061' }],
      settings: { sources: [{ part: 0, watts: 1 }], h: 10, ambient: 25, maxCells: 80_000 },
    })
    expect(rel(r.max.celsius - 25, 1 / (10 * 2400e-6))).toBeLessThan(0.03)
    expect(r.surface[0].every(Number.isFinite)).toBe(true)
  })

  // 50 mm bar, 5 × 5 mm: aluminium | steel, between copper end blocks held at 100 °C and 0 °C
  const bar = () => [
    { positions: box([0, 0, 0], [25, 5, 5]) },
    { positions: box([25, 0, 0], [50, 5, 5]) },
    { positions: box([-2, 0, 0], [0, 5, 5]) },
    { positions: box([50, 0, 0], [52, 5, 5]) },
  ]
  const barSettings = { materials: ['aluminium_6061', 'steel_304', 'copper', 'copper'], h: 0, fixed: [{ part: 2, celsius: 100 }, { part: 3, celsius: 0 }] }
  // fixed temperatures sit at the end voxel centres: half a cell of copper each side
  const A = 25e-6, half = 0.25e-3 / 391
  const series = (2 * half + 0.025 / 167 + 0.025 / 16.2) / A

  test('series bar between fixed ends: Q = ΔT / ΣR', async () => {
    const g = voxelize(bar(), { cell: 0.5 })
    const r = await solveThermal(g, barSettings)
    const Q = 100 / series
    expect(rel(r.parts[3].dirichlet, Q)).toBeLessThan(0.03)
    expect(rel(-r.parts[2].dirichlet, Q)).toBeLessThan(0.03)
    // linear profile: the joint sits where the resistances say
    const joint = 100 - Q * (half + 0.025 / 167) / A
    expect(Math.abs(r.parts[0].min - joint)).toBeLessThan(1)
    expect(Math.abs(r.parts[1].max - joint)).toBeLessThan(2)
  })

  test('contact conductance adds 1/(hc·A) per joint', async () => {
    const g = voxelize(bar(), { cell: 0.5 })
    const bonded = await solveThermal(g, barSettings)
    const r = await solveThermal(g, { ...barSettings, contactConductance: 5000 })
    expect(r.parts[3].dirichlet).toBeLessThan(bonded.parts[3].dirichlet)
    expect(rel(r.parts[3].dirichlet, 100 / (series + 3 / (5000 * A)))).toBeLessThan(0.03)
  })

  test('sealed cavity is still air, not ambient', async () => {
    // a floating aluminium core in a closed PETG shell: all its heat has to cross the shell
    const shell = cat(box([0, 0, 0], [30, 30, 30]), box([5, 5, 5], [25, 25, 25], true))
    for (const [gap, maxCells] of [[2, 100_000], [0.6, 300_000]]) { // 0.6 mm ≈ one cell: used to be singular
      const core = box([5 + gap, 5 + gap, 5 + gap], [25 - gap, 25 - gap, 25 - gap])
      const r = await thermalJob({
        type: 'thermal', seq: 1,
        parts: [{ name: 'shell', positions: shell, material: 'petg' }, { name: 'core', positions: core, material: 'aluminium_6061' }],
        settings: { sources: [{ part: 1, watts: 1 }], maxCells },
      })
      expect(r.balanceError).toBeLessThan(0.005)
      expect(rel(r.parts[0].convected, 1)).toBeLessThan(0.01)
      expect(Math.abs(r.parts[1].convected)).toBeLessThan(0.01)
      expect(r.parts[1].min).toBeGreaterThan(r.parts[0].max)
      expect(r.T.reduce((n, t) => n + +Number.isFinite(t), 0)).toBe(solidCells(r.grid)) // the air isn't reported
    }
  })

  test('walls thinner than a voxel read thin; overlapped faces stay unknown', () => {
    // 0.3 mm fin on a plate, placed so no cell centre falls inside it
    const plate = cat(box([0, 0, 0], [20, 20, 2]), box([10.3, 0, 2], [10.6, 20, 10]))
    const g = voxelize([{ positions: plate }], { cell: 0.5 })
    const t = wallThickness(plate, g, 0)
    const top = [...t.thickness].filter((_, v) => v >= 36 && plate[3 * v + 2] === 10) // the fin's tip
    expect(top.length).toBeGreaterThan(0)
    expect(top.every(x => x < g.cell)).toBe(true)
    expect(t.p5).toBeLessThan(g.cell)
    // a disc's rim samples miss its staircase but aren't thin
    const disc = cylinder(10, 0, 3, 64)
    expect(wallThickness(disc, voxelize([{ positions: disc }], { cell: 0.37 }), 0).min).toBeGreaterThan(2)
    // a's faces buried in the later part b can't be measured: unknown, not thin
    const a = box([0, 0, 0], [10, 10, 10])
    const g2 = voxelize([{ positions: a }, { positions: box([5, 0, 0], [15, 10, 10]) }], { cell: 0.5 })
    expect(wallThickness(a, g2, 0).min).toBeGreaterThan(4)
  })

  test('wall thickness of a box', () => {
    const b = box([0, 0, 0], [10, 20, 30])
    const g = voxelize([{ positions: b }], { cell: 0.25 })
    const t = wallThickness(b, g, 0)
    expect(t.thickness.every(Number.isFinite)).toBe(true)
    expect(Math.abs(t.min - 10)).toBeLessThan(2 * g.cell)
    expect(Math.abs(t.p95 - 30)).toBeLessThan(2 * g.cell)
  })

  test('performance: ~1M-cell heatsink assembly', async () => {
    // finned aluminium plate under a PETG block with a 1 W "LED" pad on top
    const fins = Array.from({ length: 8 }, (_, i) => box([-20 + i * 5.5, -20, -18], [-18.5 + i * 5.5, 20, -3]))
    const parts = [
      { positions: cat(box([-20, -20, -3], [20, 20, 0]), ...fins) },
      { positions: cat(box([-10, -10, 0], [10, 10, 12])) },
      { positions: cylinder(5, 12, 13.6, 64) },
    ]
    const t0 = performance.now()
    const g = voxelize(parts, { maxCells: 1_000_000 })
    const t1 = performance.now()
    const r = await solveThermal(g, { materials: ['aluminium_6061', 'petg', 'mcpcb'], sources: [{ part: 2, watts: 1 }] })
    const t2 = performance.now()
    console.log(`thermal ${g.nx}×${g.ny}×${g.nz} = ${g.nx * g.ny * g.nz} cells (${solidCells(g)} solid, ${g.cell.toFixed(3)} mm): ` +
      `voxelize ${(t1 - t0).toFixed(0)} ms, solve ${(t2 - t1).toFixed(0)} ms, ${r.iterations} it, Tmax ${r.max.celsius.toFixed(1)} °C, ` +
      `R ${r.resistance.toFixed(1)} K/W, balance ${(r.balanceError * 100).toFixed(3)} %`)
    expect(g.nx * g.ny * g.nz).toBeGreaterThan(800_000)
    expect(r.converged).toBe(true)
    expect(r.balanceError).toBeLessThan(0.005)
    expect(t2 - t0).toBeLessThan(20_000)
  })
})

test('print estimate', () => {
  const e = printEstimate(6000, 2200)
  const shell = (2200 * 2 / 3) * 3 * 0.45 + (2200 / 3) * 4 * 0.2
  expect(rel(e.shellMm3, shell)).toBeLessThan(1e-9)
  expect(rel(e.grams, (shell + 0.2 * (6000 - shell)) * 1.27e-3)).toBeLessThan(1e-9)
  expect(printEstimate(100, 2000).shellMm3).toBe(100) // thin part: all shell
})

test('a thin floor framed by thick walls reads thin, not unknown', () => {
  // closed box with a 0.4 mm floor and 3 mm walls: the floor's vertices all sit where it meets a wall
  const shell = cat(box([0, 0, 0], [150, 150, 60]), box([3, 3, 0.4], [147, 147, 57], true))
  const g = voxelize([{ positions: shell }], { maxCells: 2_000_000 })
  const t = wallThickness(shell, g, 0)
  expect(g.cell).toBeGreaterThan(0.4) // the floor is thinner than a voxel
  expect(t.min).toBe(0)
  expect(t.p5).toBeLessThan(1.2)
})

// --- board parts -----------------------------------------------------------------

test('boards guess FR-4, star boards stay aluminium-core', () => {
  for (const [name, id] of [['pcb', 'pcb_fr4'], ['board', 'pcb_fr4'], ['on_board (ghost 1)', 'pcb_fr4'], ['pcb (ghost 2)', 'pcb_fr4'],
    ['main_board', 'pcb_fr4'], ['star', 'mcpcb'], ['star_led (ghost 1)', 'mcpcb'], ['mcpcb', 'mcpcb'], ['star_pcb', 'mcpcb'],
    ['pcb_mount', 'petg'], ['board_holder', 'petg'], ['enclosure', 'petg'], ['lid', 'petg'],
    // star_led_mount.scad's parts and ghosts
    ['holder', 'petg'], ['cap', 'petg'], ['lens', 'pc'], ['heatsink', 'aluminium_6061'], ['gasket (ghost 2)', 'tpu'],
    ['battery', 'petg'], ['battery_cap', 'petg'], ['battery_plug', 'petg']])
    expect([name, guessMaterial(name)]).toEqual([name, id])
  expect(MATERIALS.pcb_fr4.k).toBeGreaterThan(MATERIALS.fr4.k)
})

test('a part on an FR-4 board: box source, sampled hotter than ambient', async () => {
  // 50 × 40 × 1.6 board with a 7 × 7 × 1.8 "SOT-223" at 0.6 W and an 0603 "LED" smaller than a voxel at 0.05 W
  const u1: [Vec3, Vec3] = [[10, 10, 1.6], [17, 17, 3.4]], d1: [Vec3, Vec3] = [[40.5, 30.1, 1.6], [41.1, 30.7, 1.9]]
  const parts = [{ positions: cat(box([0, 0, 0], [50, 40, 1.6]), box(...u1), box(...d1)) }]
  const g = voxelize(parts, { cell: 0.8 })
  const r = await solveThermal(g, { materials: ['pcb_fr4'], ambient: 25, h: 10,
    sources: [{ box: u1, watts: 0.6, name: 'U1' }, { box: d1, watts: 0.05, name: 'D1' }] })
  expect(r.converged).toBe(true)
  expect(r.balanceError).toBeLessThan(0.005)
  const t = boxTemps(g, r.T, u1), led = boxTemps(g, r.T, d1), far = boxTemps(g, r.T, [[45, 2, 0], [48, 5, 1.6]])
  expect(t.cells).toBeGreaterThan(50)
  expect(t.mean).toBeGreaterThan(25)
  expect(t.max).toBeGreaterThanOrEqual(t.mean)
  expect(t.max).toBeCloseTo(r.max.celsius, 3) // the hottest cell is under the source
  expect(far.max).toBeLessThan(t.mean)
  expect(led.cells).toBe(1) // no cell centre in the box: the board cell under it
  expect(led.max).toBeGreaterThan(far.max)
  expect(boxTemps(g, r.T, [[100, 100, 100], [101, 101, 101]]).cells).toBe(0) // off the grid
})
