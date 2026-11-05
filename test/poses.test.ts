import { expect, test } from 'vitest'
import { bedLayout, explode } from '../src/ui/poses'

test('print layout packs parts in rows without overlap, z untouched', () => {
  const boxes: [number[], number[]][] = [[[-5, -5, 0], [5, 5, 3]], [[10, 10, 2], [30, 20, 4]], [[0, 0, 0], [10, 10, 1]], [[0, 0, 0], [4, 4, 4]]]
  const off = bedLayout(boxes, 5)
  const placed = boxes.map((b, i) => [b[0].map((x, k) => x + off[i][k]), b[1].map((x, k) => x + off[i][k])])
  expect(off.every(o => o[2] === 0)).toBe(true)
  expect(placed[0][0]).toEqual([0, 0, 0])
  for (let i = 0; i < placed.length; i++)
    for (let j = i + 1; j < placed.length; j++) {
      const [a, b] = [placed[i], placed[j]]
      const apart = a[1][0] + 5 <= b[0][0] || b[1][0] + 5 <= a[0][0] || a[1][1] + 5 <= b[0][1] || b[1][1] + 5 <= a[0][1]
      expect(apart, `${i} and ${j}`).toBe(true)
    }
  expect(new Set(placed.map(p => p[0][1])).size).toBeGreaterThan(1) // wrapped into more than one row
})

test('exploded view pushes parts away from the assembly centre', () => {
  const off = explode([[[0, 0, 0], [2, 2, 2]], [[8, 0, 0], [10, 2, 2]], null], 0.5)
  expect(off).toEqual([[-2, 0, 0], [2, 0, 0], [0, 0, 0]])
})
