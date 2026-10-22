import { signal } from '@preact/signals'
import { describe, expect, test, vi } from 'vitest'
import type { Vec3 } from '../src/analysis/mesh'
import { boxTemps } from '../src/analysis/thermal'
import { thermalJob } from '../src/analysis/worker'
import type { TreeNode } from '../src/kernel/run'

// the board-part helpers are pure; stub the store (it starts workers and an EventSource on import)
vi.mock('../src/ui/store', () => ({ active: signal(null), flash: () => {}, highlight: signal([]), shown: signal(null) }))
vi.mock('../src/electronics/state', () => ({ modelParts: signal(new Map()), selectedRef: signal(null) }))
const { boardPartOf, boardRows, boardSources, combineTemps, ghostIds } = await import('../src/ui/analysis')

let id = 0
const node = (label: string, bbox: [Vec3, Vec3] | null, children: TreeNode[] = [], mod = ''): TreeNode =>
  ({ id: ++id, op: 'call', label, site: null, mod, bbox, children })

function box(lo: Vec3, hi: Vec3): Float32Array {
  const c = (i: number, j: number, k: number) => [i ? hi[0] : lo[0], j ? hi[1] : lo[1], k ? hi[2] : lo[2]]
  const quads = [
    [[0, 0, 0], [0, 0, 1], [0, 1, 1], [0, 1, 0]], [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]],
    [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]], [[0, 1, 0], [0, 1, 1], [1, 1, 1], [1, 1, 0]],
    [[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]],
  ]
  return new Float32Array(quads.flatMap(q => [[0, 1, 2], [0, 2, 3]].flatMap(t => t.flatMap(i => c(q[i][0], q[i][1], q[i][2])))))
}

describe('board parts in the thermal run', () => {
  test('one ref drawn twice heats each copy, not the solid between them', async () => {
    const u1a = node('pcb_part("U1", 0.5)', [[8, 8, 1.6], [12, 12, 2.6]]), u1b = node('pcb_part("U1", 0.5)', [[68, 8, 1.6], [72, 12, 2.6]])
    const rows = boardRows(new Map([['U1', [u1a, u1b]]]), {}, new Set())
    expect(rows[0].boxes).toHaveLength(2)
    const src = boardSources(rows)
    expect(src.map(s => s.watts)).toEqual([0.25, 0.25]) // the row's 0.5 W in total
    const parts = [
      { name: 'board_a', positions: box([0, 0, 0], [20, 20, 2.6]), material: 'fr4' },
      { name: 'board_b', positions: box([60, 0, 0], [80, 20, 2.6]), material: 'fr4' },
      { name: 'wall', positions: box([30, 0, 0], [50, 20, 10]), material: 'petg' },
    ]
    const r = await thermalJob({ type: 'thermal', seq: 1, parts, settings: { sources: src, h: 10, ambient: 25, maxCells: 80_000 } })
    expect(r.power).toBeCloseTo(0.5)
    expect(r.parts[2].max).toBeLessThan(26) // the wall sits apart: no heat lands in it
    const t = combineTemps(rows[0].boxes.map(b => boxTemps(r.grid, r.T, b)))
    expect(t.max).toBeGreaterThan(r.parts[2].max + 10)
  })

  test('combineTemps: max of maxes, cell-weighted mean, empty boxes ignored', () => {
    expect(combineTemps([{ max: 40, mean: 30, cells: 1 }, { max: 50, mean: 45, cells: 3 }, { max: NaN, mean: NaN, cells: 0 }]))
      .toEqual({ max: 50, mean: 41.25, cells: 4 })
    expect(combineTemps([{ max: NaN, mean: NaN, cells: 0 }]).cells).toBe(0)
  })

  test('excluded % ghosts leave their board parts out', () => {
    const u1 = node('pcb_part("U1", 0.6)', [[0, 0, 0], [1, 1, 1]])
    const tree = node('root', null, [node('on_board()', null, [node('pcb(board)', null, [u1])], '%')])
    const ghosts = ghostIds(tree)
    expect(ghosts.has(u1.id)).toBe(true)
    expect(ghosts.has(tree.id)).toBe(false)
    expect(boardRows(new Map([['U1', [u1]]]), {}, ghosts)[0].boxes).toEqual([])
    expect(boardRows(new Map([['U1', [u1]]]), {}, new Set())[0].boxes).toHaveLength(1)
  })

  test('a selection at or inside a board part resolves to its ref; a whole board does not', () => {
    const cube = node('cube([2, 2, 1])', [[0, 0, 0], [2, 2, 1]])
    const u1 = node('pcb_part("U1", 0.6)', [[0, 0, 0], [2, 2, 1]], [cube])
    const board = node('pcb(board)', [[0, 0, 0], [20, 20, 2]], [u1])
    const parts = new Map([['U1', [u1]]])
    expect(boardPartOf(u1, parts)).toBe('U1')
    expect(boardPartOf(cube, parts)).toBe('U1')
    expect(boardPartOf(board, parts)).toBeUndefined()
  })
})
