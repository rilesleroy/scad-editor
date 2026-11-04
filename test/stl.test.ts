import { expect, test } from 'vitest'
import { binaryStl, crc32, parseStl, zip } from '../src/ui/stl'

test('binary STL round-trips', () => {
  const tri = new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 1, 0, 1, 1])
  expect(parseStl(binaryStl(tri))).toEqual(tri)
})

test('ASCII STL parses', () => {
  const src = 'solid x\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 1.5 0\nendloop\nendfacet\nendsolid x\n'
  expect([...parseStl(new TextEncoder().encode(src).buffer as ArrayBuffer)]).toEqual([0, 0, 0, 1, 0, 0, 0, 1.5, 0])
})

test('crc32 gives the standard check value', () => {
  expect(crc32(new TextEncoder().encode('123456789'))).toBe(0xcbf43926)
})

test('zip: a central directory whose deflated entries unzip back to the files', async () => {
  const tri = new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0, 1, 0, 1, 1])
  const files = [
    { name: 'torch_d_body.stl', data: new Uint8Array(binaryStl(tri)) },
    { name: 'ünïcode.stl', data: new TextEncoder().encode('solid x\nendsolid x\n'.repeat(100)) },
  ]
  const z = new Uint8Array(await (await zip(files, new Date(2026, 10, 3, 18, 30, 10))).arrayBuffer())
  const v = new DataView(z.buffer)
  const end = z.length - 22
  expect(v.getUint32(end, true)).toBe(0x06054b50)
  expect(v.getUint16(end + 10, true)).toBe(files.length)
  let p = v.getUint32(end + 16, true)
  for (const f of files) {
    expect(v.getUint32(p, true)).toBe(0x02014b50)
    const n = v.getUint16(p + 28, true), size = v.getUint32(p + 20, true), local = v.getUint32(p + 42, true)
    expect(new TextDecoder().decode(z.subarray(p + 46, p + 46 + n))).toBe(f.name)
    expect(v.getUint32(p + 16, true)).toBe(crc32(f.data))
    expect(v.getUint32(local, true)).toBe(0x04034b50)
    const at = local + 30 + v.getUint16(local + 26, true)
    const out = new Response(new Blob([z.subarray(at, at + size)]).stream().pipeThrough(new DecompressionStream('deflate-raw')))
    expect(new Uint8Array(await out.arrayBuffer())).toEqual(f.data)
    p += 46 + n
  }
  expect(p).toBe(end)
})
