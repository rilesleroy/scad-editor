// 4x4 matrices, column-major (same layout as Manifold's Mat4 and three.js).
import { cosd, sind } from './values'

export type M4 = number[]

export const I4: M4 = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

/** Column-major matrix from row-major rows (OpenSCAD's multmatrix layout). */
export function fromRows(r: number[][]): M4 {
  const m = [...I4]
  for (let i = 0; i < Math.min(r.length, 4); i++)
    for (let j = 0; j < 4; j++) m[j * 4 + i] = r[i][j] ?? m[j * 4 + i]
  return m
}

export function mul(a: M4, b: M4): M4 {
  const out = new Array(16).fill(0)
  for (let c = 0; c < 4; c++)
    for (let r = 0; r < 4; r++)
      for (let k = 0; k < 4; k++) out[c * 4 + r] += a[k * 4 + r] * b[c * 4 + k]
  return out
}

export const translate = ([x, y, z]: number[]): M4 => [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]
export const scale = ([x, y, z]: number[]): M4 => [x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1]

/** OpenSCAD rotate([x,y,z]): rotate about X, then Y, then Z. */
export function rotateEuler([x, y, z]: number[]): M4 {
  const rx = fromRows([[1, 0, 0], [0, cosd(x), -sind(x)], [0, sind(x), cosd(x)]])
  const ry = fromRows([[cosd(y), 0, sind(y)], [0, 1, 0], [-sind(y), 0, cosd(y)]])
  const rz = fromRows([[cosd(z), -sind(z), 0], [sind(z), cosd(z), 0], [0, 0, 1]])
  return mul(rz, mul(ry, rx))
}

/** Rotation by angle (degrees) about an axis through the origin. */
export function rotateAxis(a: number, v: number[]): M4 {
  const len = Math.hypot(v[0], v[1], v[2])
  if (!len) return [...I4]
  const [x, y, z] = v.map(c => c / len)
  const c = cosd(a), s = sind(a), t = 1 - c
  return fromRows([
    [t * x * x + c, t * x * y - s * z, t * x * z + s * y],
    [t * x * y + s * z, t * y * y + c, t * y * z - s * x],
    [t * x * z - s * y, t * y * z + s * x, t * z * z + c],
  ])
}

/** Mirror across the plane through the origin with normal v. */
export function mirror(v: number[]): M4 {
  const len = Math.hypot(v[0], v[1], v[2])
  if (!len) return [...I4]
  const n = v.map(c => c / len)
  return fromRows([0, 1, 2].map(i => [0, 1, 2].map(j => (i === j ? 1 : 0) - 2 * n[i] * n[j])))
}

export function apply(m: M4, [x, y, z]: number[]): number[] {
  return [0, 1, 2].map(r => m[r] * x + m[4 + r] * y + m[8 + r] * z + m[12 + r])
}

export const isIdentity = (m: M4) => m.every((x, i) => Math.abs(x - I4[i]) < 1e-12)

/** Inverse of an affine matrix (bottom row 0 0 0 1). */
export function invert(m: M4): M4 {
  const [a, b, c, , d, e, f, , g, h, i, , x, y, z] = m
  const A = e * i - f * h, B = f * g - d * i, C = d * h - e * g
  const det = a * A + b * B + c * C
  const r = [A, c * h - b * i, b * f - c * e, B, a * i - c * g, c * d - a * f, C, b * g - a * h, a * e - b * d].map(v => v / det)
  return [r[0], r[1], r[2], 0, r[3], r[4], r[5], 0, r[6], r[7], r[8], 0,
    -(r[0] * x + r[3] * y + r[6] * z), -(r[1] * x + r[4] * y + r[7] * z), -(r[2] * x + r[5] * y + r[8] * z), 1]
}
