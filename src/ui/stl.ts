/** Binary STL from non-indexed triangle positions. */
export function binaryStl(positions: Float32Array): ArrayBuffer {
  const n = positions.length / 9
  const buf = new ArrayBuffer(84 + 50 * n)
  const v = new DataView(buf)
  v.setUint32(80, n, true)
  for (let t = 0; t < n; t++) {
    const p = positions.subarray(9 * t, 9 * t + 9)
    const ux = p[3] - p[0], uy = p[4] - p[1], uz = p[5] - p[2]
    const wx = p[6] - p[0], wy = p[7] - p[1], wz = p[8] - p[2]
    let nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx
    const len = Math.hypot(nx, ny, nz) || 1
    nx /= len; ny /= len; nz /= len
    const o = 84 + 50 * t
    ;[nx, ny, nz, ...p].forEach((x, i) => v.setFloat32(o + 4 * i, x, true))
  }
  return buf
}

/** Triangle positions from a binary or ASCII STL. */
export function parseStl(buf: ArrayBuffer): Float32Array {
  const v = new DataView(buf)
  const n = buf.byteLength >= 84 ? v.getUint32(80, true) : -1
  if (84 + 50 * n === buf.byteLength) {
    const out = new Float32Array(9 * n)
    for (let t = 0; t < n; t++) for (let i = 0; i < 9; i++) out[9 * t + i] = v.getFloat32(84 + 50 * t + 12 + 4 * i, true)
    return out
  }
  const text = new TextDecoder().decode(buf)
  if (!/^\s*solid/.test(text)) throw new Error('not an STL file')
  const nums = [...text.matchAll(/vertex\s+(\S+)\s+(\S+)\s+(\S+)/g)].flatMap(m => [+m[1], +m[2], +m[3]])
  return new Float32Array(nums)
}
