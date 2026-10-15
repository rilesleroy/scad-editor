import { expect, test } from 'vitest'
import { binaryStl, parseStl } from '../src/ui/stl'

test('binary STL round-trips', () => {
  const tri = new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 1, 0, 1, 1])
  expect(parseStl(binaryStl(tri))).toEqual(tri)
})

test('ASCII STL parses', () => {
  const src = 'solid x\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1.5 0\nendloop\nendfacet\nendsolid x\n'
  expect([...parseStl(new TextEncoder().encode(src).buffer as ArrayBuffer)]).toEqual([0, 0, 0, 1, 0, 0, 0, 1.5, 0])
})
