// Exact measures of a closed triangle soup: 9 floats per triangle, world mm, outward CCW
// winding (what the kernel emits). Everything accumulates in float64.

export type Vec3 = [number, number, number]

export type MassProperties = {
  volume: number            // mm³
  mass: number              // g
  centre: Vec3              // centre of mass, mm
  inertia: number[][]       // 3×3 tensor about the centre of mass, g·mm²
  principal: Vec3           // principal moments, ascending, g·mm²
}

/** Enclosed volume, mm³ (signed: negative if the winding is inside out). */
export function meshVolume(positions: Float32Array): number {
  return integrals(positions).v
}

/** Total triangle area, mm². */
export function surfaceArea(positions: Float32Array): number {
  let a = 0
  for (let t = 0; t < positions.length; t += 9) a += triArea(positions, t)
  return a
}

export function triArea(p: Float32Array, t: number): number {
  const ux = p[t + 3] - p[t], uy = p[t + 4] - p[t + 1], uz = p[t + 5] - p[t + 2]
  const wx = p[t + 6] - p[t], wy = p[t + 7] - p[t + 1], wz = p[t + 8] - p[t + 2]
  return 0.5 * Math.hypot(uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx)
}

/** Unit normal of triangle t (offset into positions), written into out. */
export function triNormal(p: Float32Array, t: number, out: number[] = [0, 0, 0]): number[] {
  const ux = p[t + 3] - p[t], uy = p[t + 4] - p[t + 1], uz = p[t + 5] - p[t + 2]
  const wx = p[t + 6] - p[t], wy = p[t + 7] - p[t + 1], wz = p[t + 8] - p[t + 2]
  const nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx
  const l = Math.hypot(nx, ny, nz) || 1
  out[0] = nx / l; out[1] = ny / l; out[2] = nz / l
  return out
}

// Volume integrals of 1, x_i and x_i·x_j over signed tetrahedra (ref, a, b, c), divergence
// theorem. Coordinates are taken relative to the first vertex so a part far from the
// origin doesn't lose digits to cancellation.
function integrals(p: Float32Array) {
  const r = [p[0] ?? 0, p[1] ?? 0, p[2] ?? 0]
  let v = 0
  const s1 = [0, 0, 0]
  const s2 = [0, 0, 0, 0, 0, 0] // xx yy zz xy yz zx
  for (let t = 0; t < p.length; t += 9) {
    const ax = p[t] - r[0], ay = p[t + 1] - r[1], az = p[t + 2] - r[2]
    const bx = p[t + 3] - r[0], by = p[t + 4] - r[1], bz = p[t + 5] - r[2]
    const cx = p[t + 6] - r[0], cy = p[t + 7] - r[1], cz = p[t + 8] - r[2]
    const det = ax * (by * cz - bz * cy) - ay * (bx * cz - bz * cx) + az * (bx * cy - by * cx)
    v += det / 6
    const sx = ax + bx + cx, sy = ay + by + cy, sz = az + bz + cz
    s1[0] += det * sx / 24; s1[1] += det * sy / 24; s1[2] += det * sz / 24
    // ∫x_i x_j over a tet with one vertex at the origin = det/120 · (Σ_k a_i a_j + S_i S_j)
    const f = det / 120
    s2[0] += f * (ax * ax + bx * bx + cx * cx + sx * sx)
    s2[1] += f * (ay * ay + by * by + cy * cy + sy * sy)
    s2[2] += f * (az * az + bz * bz + cz * cz + sz * sz)
    s2[3] += f * (ax * ay + bx * by + cx * cy + sx * sy)
    s2[4] += f * (ay * az + by * bz + cy * cz + sy * sz)
    s2[5] += f * (az * ax + bz * bx + cz * cx + sz * sx)
  }
  return { v, s1, s2, r }
}

/** Volume, mass, centre of mass and inertia for a uniform density (g/cm³). */
export function massProperties(positions: Float32Array, densityGPerCm3: number): MassProperties {
  const { v, s1, s2, r } = integrals(positions)
  const rho = densityGPerCm3 * 1e-3 // g/mm³
  const c = v ? s1.map(x => x / v) : [0, 0, 0]
  // second moments about the centroid (parallel axis), then I = tr(C)·1 − C
  const cxx = s2[0] - v * c[0] * c[0], cyy = s2[1] - v * c[1] * c[1], czz = s2[2] - v * c[2] * c[2]
  const cxy = s2[3] - v * c[0] * c[1], cyz = s2[4] - v * c[1] * c[2], czx = s2[5] - v * c[2] * c[0]
  const inertia = [
    [cyy + czz, -cxy, -czx],
    [-cxy, cxx + czz, -cyz],
    [-czx, -cyz, cxx + cyy],
  ].map(row => row.map(x => x * rho))
  const e = eigenSym3(inertia).sort((a, b) => a - b)
  return {
    volume: v,
    mass: v * rho,
    centre: [c[0] + r[0], c[1] + r[1], c[2] + r[2]],
    inertia,
    principal: [e[0], e[1], e[2]],
  }
}

/** Eigenvalues of a symmetric 3×3 matrix by cyclic Jacobi rotations. */
export function eigenSym3(m: number[][]): number[] {
  const a = m.map(r => [...r])
  for (let sweep = 0; sweep < 50; sweep++) {
    const off = a[0][1] ** 2 + a[0][2] ** 2 + a[1][2] ** 2
    if (off <= 1e-30 * (a[0][0] ** 2 + a[1][1] ** 2 + a[2][2] ** 2) || off === 0) break
    for (const [p, q] of [[0, 1], [0, 2], [1, 2]]) {
      if (a[p][q] === 0) continue
      const th = (a[q][q] - a[p][p]) / (2 * a[p][q])
      const t = Math.sign(th || 1) / (Math.abs(th) + Math.hypot(th, 1))
      const c = 1 / Math.hypot(t, 1), s = t * c
      for (let k = 0; k < 3; k++) { // A ← A·J
        const akp = a[k][p], akq = a[k][q]
        a[k][p] = c * akp - s * akq; a[k][q] = s * akp + c * akq
      }
      for (let k = 0; k < 3; k++) { // A ← Jᵀ·A
        const apk = a[p][k], aqk = a[q][k]
        a[p][k] = c * apk - s * aqk; a[q][k] = s * apk + c * aqk
      }
    }
  }
  return [a[0][0], a[1][1], a[2][2]]
}

/**
 * Faces steeper than maxAngleDeg past vertical, facing down (needing support). Faces lying
 * on the build plate are excluded: plate = height along `up` (mm), default the lowest vertex.
 */
export function overhangs(positions: Float32Array, maxAngleDeg = 45, up: Vec3 = [0, 0, 1], plate?: number) {
  const ul = Math.hypot(...up)
  const u = up.map(x => x / ul)
  const n = positions.length / 9
  const mask = new Uint8Array(n)
  let lo = Infinity, hi = -Infinity
  for (let i = 0; i < positions.length; i += 3) {
    const h = positions[i] * u[0] + positions[i + 1] * u[1] + positions[i + 2] * u[2]
    lo = Math.min(lo, h); hi = Math.max(hi, h)
  }
  const base = plate ?? lo
  const eps = 1e-3 * Math.max(hi - lo, 1e-9)
  // a face at overhang angle α (0 = wall, 90 = ceiling) has n·up = −sin α
  const limit = -Math.sin((maxAngleDeg * Math.PI) / 180)
  const nrm = [0, 0, 0]
  let area = 0
  for (let t = 0; t < n; t++) {
    const o = 9 * t
    triNormal(positions, o, nrm)
    if (nrm[0] * u[0] + nrm[1] * u[1] + nrm[2] * u[2] >= limit) continue
    let onPlate = true
    for (let k = 0; k < 9 && onPlate; k += 3) {
      const h = positions[o + k] * u[0] + positions[o + k + 1] * u[1] + positions[o + k + 2] * u[2]
      onPlate = Math.abs(h - base) <= eps
    }
    if (onPlate) continue
    mask[t] = 1
    area += triArea(positions, o)
  }
  return { mask, area }
}

/**
 * Area of the cross-section on the plane x[axis] = at, mm². Each crossing triangle gives a
 * segment oriented so the solid lies to its left (direction e_axis × n); the shoelace sum
 * of all segments then counts holes negative by itself.
 */
export function sectionArea(positions: Float32Array, axis: 0 | 1 | 2, at: number): number {
  const ua = (axis + 1) % 3, va = (axis + 2) % 3 // (u, v, axis) right-handed
  const d = [0, 0, 0]
  const pts: number[] = []
  let sum = 0
  for (let t = 0; t < positions.length; t += 9) {
    // half-open: a vertex exactly on the plane counts as above, so shared edges agree
    let above = 0
    for (let k = 0; k < 3; k++) { d[k] = positions[t + 3 * k + axis] - at; if (d[k] >= 0) above++ }
    if (above === 0 || above === 3) continue
    pts.length = 0
    for (let k = 0; k < 3; k++) {
      let i = k, j = (k + 1) % 3
      if ((d[i] >= 0) === (d[j] >= 0)) continue
      if (d[i] >= 0) [i, j] = [j, i] // interpolate from the below end, the same for both owners of the edge
      const s = d[i] / (d[i] - d[j])
      const pi = t + 3 * i, pj = t + 3 * j
      pts.push(positions[pi + ua] + s * (positions[pj + ua] - positions[pi + ua]),
        positions[pi + va] + s * (positions[pj + va] - positions[pi + va]))
    }
    // orient the segment along e_axis × n = (−n_v, n_u): the solid is then on its left
    const pu = t + ua, pv = t + va
    const e1u = positions[pu + 3] - positions[pu], e1v = positions[pv + 3] - positions[pv]
    const e2u = positions[pu + 6] - positions[pu], e2v = positions[pv + 6] - positions[pv]
    const e1a = positions[t + axis + 3] - positions[t + axis], e2a = positions[t + axis + 6] - positions[t + axis]
    const nu = e1v * e2a - e1a * e2v, nv = e1a * e2u - e1u * e2a // components of (e1 × e2) along u, v
    let [x0, y0, x1, y1] = pts
    if ((x1 - x0) * -nv + (y1 - y0) * nu < 0) [x0, y0, x1, y1] = [x1, y1, x0, y0]
    sum += x0 * y1 - x1 * y0
  }
  return sum / 2
}
