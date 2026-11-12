import { expect, test } from 'vitest'
import { MATERIALS } from '../src/analysis/materials'
import type { Vec3 } from '../src/analysis/mesh'
import { boxTemps, solveThermal } from '../src/analysis/thermal'
import { voxelize, type Grid } from '../src/analysis/voxel'

function box(lo: Vec3, hi: Vec3): Float32Array {
  const c = (i: number, j: number, k: number) => [i ? hi[0] : lo[0], j ? hi[1] : lo[1], k ? hi[2] : lo[2]]
  const quads = [[[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]], [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]],
    [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]], [[0, 1, 0], [0, 1, 1], [1, 1, 1], [1, 1, 0]],
    [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]]
  const out: number[] = []
  for (const q of quads) for (const t of [[0, 1, 2], [0, 2, 3]]) out.push(...t.flatMap(i => c(q[i][0], q[i][1], q[i][2])))
  return new Float32Array(out)
}

// 7 × 7 × 0.8 QFN at 1 W on a 60 × 60 × 1.6 FR-4 board. At 1 mm cells no centre falls in its
// z-range: it used to dump the watt into one board cell and read 82.9 °C against ~55-63 °C either side.
test('flat part thinner than a voxel heats and reads its whole footprint', async () => {
  const qfn: [Vec3, Vec3] = [[20, 20, 1.6], [27, 27, 2.4]]
  const read = async (cell: number) => {
    const g = voxelize([{ positions: box([0, 0, 0], [60, 60, 1.6]) }, { positions: box(...qfn) }], { cell })
    const r = await solveThermal(g, { materials: ['pcb_fr4', 'pcb_fr4'], h: 10, sources: [{ box: qfn, watts: 1 }] })
    expect(r.balanceError).toBeLessThan(0.005)
    return { ...boxTemps(g, r.T, qfn), hottest: r.max.celsius }
  }
  const flat = await read(1.0), lo = await read(0.9), hi = await read(1.1)
  expect(flat.cells).toBe(49) // the board layer under the 7 × 7 footprint
  expect(flat.max).toBeCloseTo(flat.hottest, 3) // readout = heated cells
  expect(flat.max).toBeGreaterThan(Math.min(lo.max, hi.max) - 5)
  expect(flat.max).toBeLessThan(Math.max(lo.max, hi.max) + 5)
})

test('a part thinner than a voxel on every axis still lands on one solid cell', async () => {
  const g = voxelize([{ positions: box([0, 0, 0], [20, 20, 1.6]) }], { cell: 0.8 })
  const d1: [Vec3, Vec3] = [[10.5, 10.1, 1.6], [11.1, 10.7, 1.9]] // 0603: no centre on any axis, air above the board
  const r = await solveThermal(g, { materials: ['pcb_fr4'], h: 10, sources: [{ box: d1, watts: 0.05 }] })
  const t = boxTemps(g, r.T, d1)
  expect(t.cells).toBe(1)
  expect(t.max).toBeCloseTo(r.max.celsius, 3)
})

// h = 0 means nothing leaves through a surface, so a body that only touches air has no boundary
// condition at all: its stencil row is all zeros, 1/D is ∞ and the field came out NaN. Only bodies
// of 8+ voxels reached the coarse preconditioner's Cholesky guard, so smaller ones slipped through.
test('h = 0: a body that only touches air is an error, not a field of NaNs', async () => {
  const nx = 7, ny = 5, nz = 5, at = (i: number, j: number, k: number) => i + nx * (j + ny * k)
  const label = new Int16Array(nx * ny * nz).fill(-1)
  label[at(3, 2, 2)] = 0 // one lone voxel of part 0: six faces of outside air
  label[at(0, 0, 0)] = 1 // a fixed part, so h = 0 is allowed at all
  const g: Grid = { nx, ny, nz, cell: 1, origin: [0, 0, 0], label }
  const settings = { materials: ['pcb_fr4', 'aluminium_6061'], fixed: [{ part: 1, celsius: 25 }], sources: [{ part: 0, watts: 1 }] }
  await expect(solveThermal(g, { ...settings, h: 0 })).rejects.toThrow('a body has no path to ambient or to a fixed part (h = 0?)')
  // with convection the same body is fine: P over six faces, each in series with half a cell of FR-4
  const r = await solveThermal(g, { ...settings, h: 10 })
  expect(r.converged).toBe(true)
  expect(Number.isFinite(r.max.celsius)).toBe(true)
  const A = 1e-6, half = 1e-3 / 2 / MATERIALS.pcb_fr4.k
  expect(r.max.celsius).toBeCloseTo(25 + (1 / 6) * (half + 1 / 10) / A, 6)
})

test('a part-wide heat source spreads over that part\'s voxels only', async () => {
  const g = voxelize([{ positions: box([0, 0, 0], [20, 20, 2]) }, { positions: box([0, 0, 2], [20, 20, 4]) }], { cell: 0.5 })
  const r = await solveThermal(g, { materials: ['pcb_fr4', 'pcb_fr4'], h: 10, sources: [{ part: 1, watts: 1 }] })
  expect(r.converged).toBe(true)
  expect(r.parts[1].voxels).toBeGreaterThan(0)
  // the heat went into part 1, so it runs hotter than part 0 (which only gets what crosses the joint)
  expect(r.parts[1].max).toBeGreaterThan(r.parts[0].max)
  expect(r.power).toBeCloseTo(1, 12)
})
