// Steady-state heat conduction on a voxel grid: finite volumes, one unknown per solid
// voxel, SI inside (m, W, K). Everything at the API is mm and °C.
import { MATERIALS } from './materials'
import { triArea, triNormal, type Vec3 } from './mesh'
import { cellAt, centre, exterior, type Grid } from './voxel'

/** Power spread uniformly over a part's voxels, or over a box's solid voxels (mm, see boxCells).
 *  name: how error messages refer to it. */
export type HeatSource = ({ part: number } | { box: [Vec3, Vec3] }) & { watts: number; name?: string }

// still air in sealed cavities, W/m·K. Ignores radiation across the gap (~6 W/m²K × gap) and
// convection cells, so a large cavity reads a little hot: the safe side.
// ponytail: still air only. Across a cavity of size L radiation adds ~6·L W/m·K (0.06 at 10 mm), so
// cm-scale sealed cavities come out 2-5x too insulating (pessimistic: hotter). Upgrade: k = AIR_K + 4εσT³·L per cavity.
const AIR_K = 0.026

/** h = 0 with a body that has no face to ambient or to a fixed part: its temperature is undetermined
 *  (and its stencil row is all zeros). coarseSpace and the stencil both raise this. */
const NO_PATH = 'a body has no path to ambient or to a fixed part (h = 0?)'

export type ThermalSettings = {
  materials: string[]          // material id per part (grid label), see MATERIALS
  outside?: Uint8Array         // exterior(grid), when the caller already has it (one flood fill per job)
  sources?: HeatSource[]
  ambient?: number             // °C, default 25
  // W/m²K on faces that border outside air or the grid edge; sealed cavities conduct as still
  // air instead. Default 10 ≈ natural convection (~4-6 for small parts) + radiation linearised
  // near 40 °C at ε≈0.9 (4εσT³ ≈ 5-6). Lower it for bare (low-ε) metal.
  h?: number
  // W/m²K across faces between different parts, in series with both half cells.
  // undefined = perfectly bonded; ~1000-3000 dry printed contact, ~25 000 a paste joint.
  contactConductance?: number
  fixed?: { part: number; celsius: number }[] // Dirichlet parts
  // True exposed area per part, mm² (from exposedArea()). Scales that part's convection so
  // slanted faces convect with their real area, not their voxel staircase (up to √2 more).
  exposedArea?: number[]
  tol?: number                 // relative residual ‖b − Ax‖/‖b‖, default 1e-8
  maxIter?: number             // default 20 000
  progressEvery?: number       // iterations between progress()/shouldStop() calls, default 25
  progress?: (iter: number, residual: number) => void | Promise<void>
  shouldStop?: () => boolean   // true aborts with an AbortError
}

export type PartThermal = {
  min: number; max: number; mean: number // °C over the part's voxels (NaN if it has none)
  convected: number                       // W leaving its exposed faces
  dirichlet: number                       // W flowing into it from free voxels (fixed parts only)
  voxels: number
}

export type ThermalResult = {
  T: Float32Array              // °C per grid cell, NaN where empty
  parts: PartThermal[]
  max: { celsius: number; at: Vec3; part: number } // hottest voxel, centre in mm
  power: number                // W injected
  balanceError: number         // |P − heat out| / throughput
  resistance: number           // (Tmax − Tambient) / P, K/W
  iterations: number
  residual: number             // true relative residual of the returned field
  converged: boolean
}

// neighbour offsets: −x +x −y +y −z +z (forward = odd)
const DIRS = [[-1, 0, 0], [1, 0, 0], [0, -1, 0], [0, 1, 0], [0, 0, -1], [0, 0, 1]]

export async function solveThermal(g: Grid, s: ThermalSettings): Promise<ThermalResult> {
  const { nx, ny, nz } = g
  const N = nx * ny * nz, sxy = nx * ny
  const dx = g.cell * 1e-3, A = dx * dx
  const amb = s.ambient ?? 25, h = s.h ?? 10, hc = s.contactConductance
  const np = s.materials.length
  // empty cells not reachable from outside are sealed air: one more pseudo-part, label np, so
  // below "label < 0" means outside air only
  const AIR = np, ext = s.outside ?? exterior(g)
  const label = Int16Array.from(g.label, (L, c) => {
    if (L >= np) throw new Error(`grid label ${L} has no material`)
    return L < 0 && !ext[c] ? AIR : L
  })
  const half = [...s.materials.map(id => {
    const m = MATERIALS[id]
    if (!m) throw new Error(`unknown material "${id}"`)
    return dx / 2 / m.k
  }), dx / 2 / AIR_K]
  const checkPart = (i: number, what: string) => { if (!(i >= 0 && i < np)) throw new Error(`${what}: no part ${i}`) }
  const fixedRise = new Float64Array(np + 1).fill(NaN)
  for (const f of s.fixed ?? []) { checkPart(f.part, 'fixed'); fixedRise[f.part] = f.celsius - amb }
  if (!(h > 0) && !s.fixed?.length) throw new Error('h must be > 0 unless fixed parts carry the heat away')
  const contactR = hc === undefined ? 0 : 1 / hc
  const gFace = (a: number, b: number) => A / (half[a] + half[b] + (a !== b && a !== AIR && b !== AIR ? contactR : 0))
  const nbrOf = (gi: number, i: number, j: number, k: number, d: number) => {
    const [a, b, c] = DIRS[d]
    if (i + a < 0 || i + a >= nx || j + b < 0 || j + b >= ny || k + c < 0 || k + c >= nz) return -1
    return gi + a + b * nx + c * sxy
  }

  // compact numbering of the free voxels, and exposed faces per part for the area correction
  const idx = new Int32Array(N).fill(-1)
  const exposed = new Float64Array(np + 1)
  let n = 0
  forEachCell(g, (gi, i, j, k) => {
    const L = label[gi]
    if (L < 0) return
    if (Number.isNaN(fixedRise[L])) idx[gi] = n++
    for (let d = 0; d < 6; d++) { const q = nbrOf(gi, i, j, k, d); if (q < 0 || label[q] < 0) exposed[L]++ }
  })
  const gConv = half.map((r, L) => {
    if (!(h > 0)) return 0
    const want = s.exposedArea?.[L]
    // want = 0 with exposed voxel faces (probe landed in a neighbour across a sub-cell gap) would zero its cooling
    const scale = want !== undefined && want > 0 && exposed[L] > 0 ? want / (exposed[L] * g.cell * g.cell) : 1
    return scale * A / (r + 1 / h)
  })

  // stencil: diagonal, forward neighbours (+x +y +z) and their conductances; b = sources + fixed
  const part = new Int16Array(n)
  const D = new Float64Array(n), b = new Float64Array(n), leak = new Float64Array(n)
  const nbr = new Int32Array(3 * n).fill(-1), G = new Float64Array(3 * n)
  // free voxel indexes per part, bucketed in the one stencil pass: a { part } source spreads over them
  const cellsOf: number[][] = Array.from({ length: np }, () => [])
  forEachCell(g, (gi, i, j, k) => {
    const c = idx[gi]
    if (c < 0) return
    const L = label[gi]
    part[c] = L
    if (L < np) cellsOf[L].push(c)
    for (let d = 0; d < 6; d++) {
      const q = nbrOf(gi, i, j, k, d)
      const M = q < 0 ? -1 : label[q]
      if (M < 0) { D[c] += gConv[L]; leak[c] += gConv[L]; continue }
      const gf = gFace(L, M)
      D[c] += gf
      if (idx[q] < 0) { b[c] += gf * fixedRise[M]; leak[c] += gf } // fixed neighbour
      else if (d & 1) { nbr[3 * c + (d >> 1)] = idx[q]; G[3 * c + (d >> 1)] = gf }
    }
    // a voxel whose every face is outside air at h = 0 has a zero diagonal: 1/D is ∞ and the field
    // goes NaN. Bodies of 8+ voxels are caught by coarseSpace's Cholesky, smaller ones only here.
    if (!(D[c] > 0)) throw new Error(NO_PATH)
  })

  let power = 0
  for (const src of s.sources ?? []) {
    let hit: number[]
    if ('part' in src) {
      checkPart(src.part, 'source')
      if (!Number.isNaN(fixedRise[src.part])) throw new Error(`source on fixed part ${src.part}`)
      hit = cellsOf[src.part]
    } else hit = boxCells(g, src.box, q => idx[q] >= 0 && label[q] !== AIR).map(q => idx[q])
    if (!hit.length) throw new Error(`heat source ${src.name ?? JSON.stringify('part' in src ? { part: src.part } : { box: src.box })} covers no solid voxels: thinner than a voxel, or inside a later part?`)
    const each = src.watts / hit.length
    for (const c of hit) b[c] += each
    power += src.watts
  }

  const coarse = coarseSpace(n, part, nbr, G, leak)
  const x = new Float64Array(n)
  const cg = await pcg(n, D, nbr, G, b, x, coarse, s)

  // fields and per-part bookkeeping
  const T = new Float32Array(N).fill(NaN)
  const stats = Array.from({ length: np + 1 }, (): PartThermal =>
    ({ min: Infinity, max: -Infinity, mean: 0, convected: 0, dirichlet: 0, voxels: 0 }))
  const rise = (gi: number) => { const c = idx[gi]; return c >= 0 ? x[c] : fixedRise[label[gi]] }
  let best = -1, bestT = -Infinity
  forEachCell(g, (gi, i, j, k) => {
    const L = label[gi]
    if (L < 0) return
    const th = rise(gi), t = amb + th
    const st = stats[L]
    if (L !== AIR) { // air still counts below: heat it hands to a fixed part
      T[gi] = t
      st.min = Math.min(st.min, t); st.max = Math.max(st.max, t); st.mean += t; st.voxels++
      if (t > bestT) { bestT = t; best = gi }
    }
    for (let d = 0; d < 6; d++) {
      const q = nbrOf(gi, i, j, k, d)
      const M = q < 0 ? -1 : label[q]
      if (M < 0) st.convected += gConv[L] * th
      else if (idx[gi] >= 0 && idx[q] < 0) stats[M].dirichlet += gFace(L, M) * (th - fixedRise[M])
    }
  })
  let out = 0, through = 0
  stats.forEach((st, L) => {
    if (st.voxels) st.mean /= st.voxels
    else st.min = st.max = st.mean = NaN
    if (Number.isNaN(fixedRise[L])) { out += st.convected; through += Math.max(0, st.convected) }
    else { out += st.dirichlet; through += Math.max(0, st.dirichlet) }
  })
  return {
    T,
    parts: stats.slice(0, np),
    max: best < 0 ? { celsius: NaN, at: [NaN, NaN, NaN], part: -1 } : { celsius: bestT, at: centre(g, best), part: label[best] },
    power,
    balanceError: Math.abs(power - out) / Math.max(power, through, 1e-30),
    resistance: power > 0 ? (bestT - amb) / power : NaN,
    ...cg,
  }
}

/**
 * Solid cells (ok) whose centres lie in a box (mm): what a box source heats and boxTemps reads.
 * Along an axis the box is thinner than a cell (no centre inside), it takes the layer either side,
 * then keeps the solid one nearest the box's middle: a 7 × 7 × 0.8 QFN between two layers of
 * centres heats the board layer under its whole footprint, not one cell (a 1 W point source,
 * ~25 K hot at 1 mm cells). Nothing solid there: the solid cell nearest the box centre.
 */
function boxCells(g: Grid, [lo, hi]: [Vec3, Vec3], ok: (c: number) => boolean): number[] {
  const n = [g.nx, g.ny, g.nz], thin = [false, false, false]
  // cell i has its centre at origin + (i + ½)·cell
  const r = [0, 1, 2].map(a => {
    const i0 = Math.ceil((lo[a] - g.origin[a]) / g.cell - 0.5), i1 = Math.floor((hi[a] - g.origin[a]) / g.cell - 0.5)
    thin[a] = i0 > i1
    return [Math.max(0, thin[a] ? i1 : i0), Math.min(n[a] - 1, thin[a] ? i0 : i1)]
  })
  let hit: number[] = []
  for (let k = r[2][0]; k <= r[2][1]; k++) for (let j = r[1][0]; j <= r[1][1]; j++) for (let i = r[0][0]; i <= r[0][1]; i++) {
    const q = i + g.nx * (j + g.ny * k)
    if (ok(q)) hit.push(q)
  }
  const at = (q: number, a: number) => a === 0 ? q % g.nx : a === 1 ? Math.floor(q / g.nx) % g.ny : Math.floor(q / (g.nx * g.ny))
  for (let a = 0; a < 3; a++) {
    if (!thin[a] || !hit.length) continue
    const mid = ((lo[a] + hi[a]) / 2 - g.origin[a]) / g.cell - 0.5 // in index units
    const best = hit.reduce((b, q) => Math.abs(at(q, a) - mid) < Math.abs(b - mid) ? at(q, a) : b, Infinity)
    hit = hit.filter(q => at(q, a) === best)
  }
  if (hit.length) return hit
  const gi = cellInside(g, ok, (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, [0, 0, 0])
  return gi < 0 ? [] : [gi]
}

/** Max and mean °C over a box's cells as a box source picks them (boxCells). NaN (cells 0) where no solid is within 2 cells. */
export function boxTemps(g: Grid, T: Float32Array, box: [Vec3, Vec3]): { max: number; mean: number; cells: number } {
  const cs = boxCells(g, box, q => !Number.isNaN(T[q]))
  let max = -Infinity, sum = 0
  for (const q of cs) { max = Math.max(max, T[q]); sum += T[q] }
  return cs.length ? { max, mean: sum / cs.length, cells: cs.length } : { max: NaN, mean: NaN, cells: 0 }
}

function forEachCell(g: Grid, f: (gi: number, i: number, j: number, k: number) => void) {
  let gi = 0
  for (let k = 0; k < g.nz; k++) for (let j = 0; j < g.ny; j++) for (let i = 0; i < g.nx; i++) f(gi++, i, j, k)
}

type Coarse = { m: number; agg: Int32Array; chol: Float64Array }

// One coarse unknown per connected body (same part, face-connected): an additive two-level
// preconditioner. Each body's near-constant mode (metal under weak convection, or bodies
// behind a contact resistance) has a tiny eigenvalue that Jacobi resolves slowly. Measured:
// −25 % iterations on a bonded aluminium cube, −46 % on a stack of plates at hc = 500.
// ponytail: iterations still grow ~linearly with 1/cell (≈500 at 80³); geometric multigrid
// is the upgrade if 2M-cell solves are too slow.
function coarseSpace(n: number, part: Int16Array, nbr: Int32Array, G: Float64Array, leak: Float64Array): Coarse {
  const parent = new Int32Array(n)
  for (let i = 0; i < n; i++) parent[i] = i
  const find = (i: number) => { while (parent[i] !== i) i = parent[i] = parent[parent[i]]; return i }
  for (let c = 0; c < n; c++) for (let d = 0; d < 3; d++) {
    const j = nbr[3 * c + d]
    if (j >= 0 && part[j] === part[c]) { const a = find(c), b = find(j); if (a !== b) parent[a] = b }
  }
  const size = new Int32Array(n)
  for (let c = 0; c < n; c++) size[find(c)]++
  // bodies of ≥ 8 voxels, at most 256 of the largest
  const roots: number[] = []
  for (let c = 0; c < n; c++) if (parent[c] === c && size[c] >= 8) roots.push(c)
  roots.sort((a, b) => size[b] - size[a]).length = Math.min(roots.length, 256)
  const id = new Map(roots.map((r, i) => [r, i]))
  const agg = new Int32Array(n)
  for (let c = 0; c < n; c++) agg[c] = id.get(find(c)) ?? -1
  const m = roots.length
  // E = Zᵀ A Z assembled from leaks and cross-body faces only: no cancellation
  const E = new Float64Array(m * m)
  for (let c = 0; c < n; c++) {
    const a = agg[c]
    if (a >= 0) E[a * m + a] += leak[c]
    for (let d = 0; d < 3; d++) {
      const j = nbr[3 * c + d]
      if (j < 0) continue
      const o = agg[j], gf = G[3 * c + d]
      if (a === o) continue
      if (a >= 0) E[a * m + a] += gf
      if (o >= 0) E[o * m + o] += gf
      if (a >= 0 && o >= 0) { E[a * m + o] -= gf; E[o * m + a] -= gf }
    }
  }
  // dense Cholesky, lower triangle in place
  for (let j = 0; j < m; j++) {
    let dj = E[j * m + j]
    for (let k = 0; k < j; k++) dj -= E[j * m + k] ** 2
    if (!(dj > 0)) throw new Error(NO_PATH)
    dj = Math.sqrt(dj)
    E[j * m + j] = dj
    for (let i = j + 1; i < m; i++) {
      let v = E[i * m + j]
      for (let k = 0; k < j; k++) v -= E[i * m + k] * E[j * m + k]
      E[i * m + j] = v / dj
    }
  }
  return { m, agg, chol: E }
}

function cholSolve({ m, chol: L }: Coarse, y: Float64Array) {
  for (let i = 0; i < m; i++) { let v = y[i]; for (let k = 0; k < i; k++) v -= L[i * m + k] * y[k]; y[i] = v / L[i * m + i] }
  for (let i = m - 1; i >= 0; i--) { let v = y[i]; for (let k = i + 1; k < m; k++) v -= L[k * m + i] * y[k]; y[i] = v / L[i * m + i] }
}

// q = A p. Each forward face is visited once and applied to both of its cells.
function matvec(n: number, D: Float64Array, nbr: Int32Array, G: Float64Array, p: Float64Array, q: Float64Array) {
  for (let i = 0; i < n; i++) q[i] = D[i] * p[i]
  for (let i = 0; i < n; i++) {
    const pi = p[i]
    let qi = q[i]
    for (let d = 3 * i; d < 3 * i + 3; d++) {
      const j = nbr[d]
      if (j < 0) continue
      const gf = G[d]
      qi -= gf * p[j]
      q[j] -= gf * pi
    }
    q[i] = qi
  }
}

/**
 * Preconditioned CG: Jacobi + per-body coarse correction, M⁻¹r = r/D + Z E⁻¹ Zᵀ r.
 * Solves A x = b in place. Three fused passes per iteration (memory bound):
 * q += offdiag·p with p·q, then x/r updates with ‖r‖², the Jacobi part of r·z and the body
 * sums Zᵀr, then p ← z + βp together with q ← D p for the next matvec.
 */
async function pcg(n: number, D: Float64Array, nbr: Int32Array, G: Float64Array, b: Float64Array, x: Float64Array,
  co: Coarse, s: ThermalSettings) {
  const tol = s.tol ?? 1e-8, maxIter = s.maxIter ?? 20_000, every = s.progressEvery ?? 25
  const { agg, m } = co
  const r = b.slice(), p = new Float64Array(n), q = new Float64Array(n)
  const invD = D.map(d => 1 / d)
  const rs = new Float64Array(m), y = new Float64Array(m)
  let bn = 0, rzJ = 0
  for (let i = 0; i < n; i++) { bn += b[i] * b[i]; rzJ += b[i] * b[i] * invD[i]; if (agg[i] >= 0) rs[agg[i]] += b[i] }
  bn = Math.sqrt(bn)
  if (bn === 0) return { iterations: 0, residual: 0, converged: true }
  // y = E⁻¹ Zᵀr, and r·z = Σ r²/D + y·Zᵀr
  const coarse = () => { y.set(rs); cholSolve(co, y); let v = 0; for (let a = 0; a < m; a++) v += y[a] * rs[a]; return v }
  let rz = rzJ + coarse()
  for (let i = 0; i < n; i++) { p[i] = r[i] * invD[i] + (agg[i] >= 0 ? y[agg[i]] : 0); q[i] = D[i] * p[i] }

  let it = 0, res = 1, converged = false
  while (it < maxIter) {
    it++
    let pq = 0
    for (let i = 0; i < n; i++) {
      // q[i] already holds D·p and the scatter from its backward neighbours, so it is final here
      const pi = p[i]
      let qi = q[i]
      for (let d = 3 * i; d < 3 * i + 3; d++) {
        const j = nbr[d]
        if (j < 0) continue
        qi -= G[d] * p[j]
        q[j] -= G[d] * pi
      }
      q[i] = qi
      pq += pi * qi
    }
    const alpha = rz / pq
    let rr = 0
    rzJ = 0
    rs.fill(0)
    for (let i = 0; i < n; i++) {
      x[i] += alpha * p[i]
      const ri = r[i] - alpha * q[i]
      r[i] = ri
      rr += ri * ri
      rzJ += ri * ri * invD[i]
      if (agg[i] >= 0) rs[agg[i]] += ri
    }
    res = Math.sqrt(rr) / bn
    if (res < tol) { converged = true; break }
    if (it % every === 0) {
      const pr = s.progress?.(it, res)
      if (pr) await pr
      if (s.shouldStop?.()) throw Object.assign(new Error('thermal solve cancelled'), { name: 'AbortError' })
    }
    const rzNew = rzJ + coarse()
    const beta = rzNew / rz
    rz = rzNew
    for (let i = 0; i < n; i++) {
      const pi = r[i] * invD[i] + (agg[i] >= 0 ? y[agg[i]] : 0) + beta * p[i]
      p[i] = pi
      q[i] = D[i] * pi
    }
  }
  // report the true residual, not the recurrence's
  matvec(n, D, nbr, G, x, q)
  let rr = 0
  for (let i = 0; i < n; i++) rr += (b[i] - q[i]) ** 2
  return { iterations: it, residual: Math.sqrt(rr) / bn, converged }
}

// A cell in the solid near a surface point: half a cell inward along −normal, else the
// nearest accepted cell centre within 2 cells. -1 if none.
function cellInside(g: Grid, ok: (c: number) => boolean, x: number, y: number, z: number, n: number[]): number {
  const h = 0.5 * g.cell
  const c = cellAt(g, x - n[0] * h, y - n[1] * h, z - n[2] * h)
  if (c >= 0 && ok(c)) return c
  const ci = Math.floor((x - g.origin[0]) / g.cell), cj = Math.floor((y - g.origin[1]) / g.cell), ck = Math.floor((z - g.origin[2]) / g.cell)
  let best = -1, bd = Infinity
  for (let k = Math.max(0, ck - 2); k <= Math.min(g.nz - 1, ck + 2); k++)
    for (let j = Math.max(0, cj - 2); j <= Math.min(g.ny - 1, cj + 2); j++)
      for (let i = Math.max(0, ci - 2); i <= Math.min(g.nx - 1, ci + 2); i++) {
        const q = i + g.nx * (j + g.ny * k)
        if (!ok(q)) continue
        const d = (g.origin[0] + (i + 0.5) * g.cell - x) ** 2 + (g.origin[1] + (j + 0.5) * g.cell - y) ** 2 + (g.origin[2] + (k + 0.5) * g.cell - z) ** 2
        if (d < bd) { bd = d; best = q }
      }
  return best
}

// Vertex v of the triangle at t, pulled up to half a cell toward the centroid: samples taken
// exactly on an edge or corner of a box sit on cell boundaries and miss the solid.
function corner(p: Float32Array, t: number, v: number, cell: number, out: number[]): number[] {
  let d = 0
  for (let a = 0; a < 3; a++) { out[a] = (p[t + a] + p[t + 3 + a] + p[t + 6 + a]) / 3 - p[v + a]; d += out[a] ** 2 }
  const f = Math.min(0.5, 0.5 * cell / (Math.sqrt(d) || 1))
  for (let a = 0; a < 3; a++) out[a] = p[v + a] + f * out[a]
  return out
}

/**
 * Temperature (°C) at each vertex of a triangle soup: positions.length / 3 values, NaN where
 * no solid voxel is near. `part` limits sampling to that label, so contact faces read their own side.
 */
export function surfaceTemps(positions: Float32Array, g: Grid, T: Float32Array, part?: number): Float32Array {
  const out = new Float32Array(positions.length / 3)
  const nrm = [0, 0, 0], q = [0, 0, 0]
  const ok = (c: number) => !Number.isNaN(T[c]) && (part === undefined || g.label[c] === part)
  for (let t = 0; t < positions.length; t += 9) {
    triNormal(positions, t, nrm)
    for (let v = t; v < t + 9; v += 3) {
      corner(positions, t, v, g.cell, q)
      const c = cellInside(g, ok, q[0], q[1], q[2], nrm)
      out[v / 3] = c < 0 ? NaN : T[c]
    }
  }
  return out
}

/**
 * True area (mm²) of the triangles that face outside air in the grid: their point one cell
 * outward lands in an exterior() cell or off the grid (a voxel reaches at most √3/2 cell past its
 * centre, so one cell clears the part's own staircase). Faces touching another part or a sealed
 * cavity don't count.
 */
export function exposedArea(positions: Float32Array, g: Grid, outside = exterior(g)): number {
  const nrm = [0, 0, 0]
  let a = 0
  for (let t = 0; t < positions.length; t += 9) {
    triNormal(positions, t, nrm)
    const cx = (positions[t] + positions[t + 3] + positions[t + 6]) / 3 + nrm[0] * g.cell
    const cy = (positions[t + 1] + positions[t + 4] + positions[t + 7]) / 3 + nrm[1] * g.cell
    const cz = (positions[t + 2] + positions[t + 5] + positions[t + 8]) / 3 + nrm[2] * g.cell
    const c = cellAt(g, cx, cy, cz)
    if (c < 0 || outside[c]) a += triArea(positions, t)
  }
  return a
}

export type Thickness = {
  thickness: Float32Array      // mm per vertex; 0 where the wall is thinner than the grid resolves, NaN where unmeasured (face outlines, covered by another part)
  min: number; p5: number; p50: number; p95: number // area-weighted over vertices, mm
}

/**
 * Wall thickness at each vertex: march inward along −normal (quarter-cell steps) until the
 * ray leaves the solid. Resolution is about ±1 cell. `part` restricts "solid" to one label,
 * so a contact with another part ends the wall.
 */
export function wallThickness(positions: Float32Array, g: Grid, part?: number): Thickness {
  const nv = positions.length / 3
  const out = new Float32Array(nv)
  const w = new Float64Array(nv)
  const solid = (c: number) => c >= 0 && (part === undefined ? g.label[c] >= 0 : g.label[c] === part)
  const stepLen = g.cell / 4
  const maxT = Math.hypot(g.nx, g.ny, g.nz) * g.cell
  const nrm = [0, 0, 0], q = [0, 0, 0]
  /** Thickness inward from (x,y,z) along -nrm: mm, 0 for a wall thinner than any cell centre, NaN unknown. */
  const march = (x: number, y: number, z: number) => {
    const at = (d: number) => cellAt(g, x - nrm[0] * d, y - nrm[1] * d, z - nrm[2] * d)
    let d = 0, inside = false, covered = false, L = -1
    // enter the solid within 2 cells (the staircase may sit just below the surface) ...
    for (; d <= 2 * g.cell; d += stepLen) {
      const c = at(d)
      if (solid(c)) { inside = true; L = g.label[c]; break }
      if (c >= 0 && g.label[c] >= 0) covered = true // a later part overwrote ours here
    }
    // ... then walk until the label changes
    if (inside) while (d < maxT) { const c = at(d); if (c < 0 || g.label[c] !== L) break; d += stepLen }
    // Missed, with none of our solid near: a wall too thin for any cell centre, under ~1 cell.
    // Solid near means the sample sits on a face's outline (a disc's rim): unknown, like covered.
    return inside ? d : covered || cellInside(g, solid, x, y, z, nrm) >= 0 ? NaN : 0
  }
  for (let t = 0; t < positions.length; t += 9) {
    triNormal(positions, t, nrm)
    const wa = triArea(positions, t) / 3
    let unknown = false
    for (let v = t; v < t + 9; v += 3) {
      const [x, y, z] = corner(positions, t, v, g.cell, q)
      out[v / 3] = march(x, y, z)
      w[v / 3] = wa
      unknown ||= Number.isNaN(out[v / 3])
    }
    // A kernel mesh puts a flat face's vertices only on its outline, where it meets thicker walls:
    // a thin floor or lid framed by walls reads "unknown" at every vertex. Its middle tells.
    if (unknown) {
      const cx = (positions[t] + positions[t + 3] + positions[t + 6]) / 3
      const cy = (positions[t + 1] + positions[t + 4] + positions[t + 7]) / 3
      const cz = (positions[t + 2] + positions[t + 5] + positions[t + 8]) / 3
      const mid = march(cx, cy, cz)
      if (!Number.isNaN(mid)) for (let v = t; v < t + 9; v += 3) if (Number.isNaN(out[v / 3])) out[v / 3] = mid
    }
  }
  const order = [...out.keys()].filter(i => !Number.isNaN(out[i])).sort((a, b) => out[a] - out[b])
  let total = 0
  for (const i of order) total += w[i]
  const pct = (f: number) => {
    let acc = 0
    for (const i of order) { acc += w[i]; if (acc >= f * total) return out[i] }
    return NaN
  }
  return { thickness: out, min: order.length ? out[order[0]] : NaN, p5: pct(0.05), p50: pct(0.5), p95: pct(0.95) }
}
