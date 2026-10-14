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
