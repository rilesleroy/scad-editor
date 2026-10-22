import { expect, test } from 'vitest'
import type { Vec3 } from '../src/analysis/mesh'
import { boxTemps, solveThermal } from '../src/analysis/thermal'
import { voxelize } from '../src/analysis/voxel'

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
