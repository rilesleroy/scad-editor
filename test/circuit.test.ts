import { signal } from '@preact/signals'
import { describe, expect, test, vi } from 'vitest'
import { layout } from '../src/ui/circuit'

// the real store starts the kernel worker on import; layout() needs none of it
vi.mock('../src/ui/store', () => ({ active: signal(null), text: signal(''), files: signal([]), editor: signal(null), createFile: () => {}, flash: () => {}, open: () => {} }))

const panel = (values: number[]) => [{ unit: 'V', series: [{ name: 'v', values: Float64Array.from(values), color: '' }] }]

describe('plot layout', () => {
  test('a zoom between two samples still draws, scales and hovers the crossing segment', () => {
    const x = Float64Array.from([0, 1, 2, 3, 4, 5])
    const g = layout(x, false, panel([0, 10, 20, 30, 40, 50]), [2.2, 2.6], 500, 300)!
    expect(g.shown).toEqual([2, 3])
    expect(g.rows[0].paths[0]).toMatch(/^M[^L]+L/)
    // y range from the bracketing samples, not the -1..1 fallback
    expect(Math.min(...g.rows[0].ticks)).toBeGreaterThanOrEqual(15)
  })

  test('a single point, or one isolated between NaNs, gets a visible zero-length segment', () => {
    const one = layout(Float64Array.from([1]), false, panel([3]), [0.5, 1.5], 500, 300)!
    expect(one.rows[0].paths[0]).toMatch(/^M[\d.]+,[\d.]+h0$/)
    const gap = layout(Float64Array.from([0, 1, 2]), false, panel([NaN, 3, NaN]), [0, 2], 500, 300)!
    expect(gap.rows[0].paths[0]).toMatch(/^M[\d.]+,[\d.]+h0$/)
  })
})
