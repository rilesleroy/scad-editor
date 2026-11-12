// Triangle soups → a labelled voxel grid by scan conversion along +z.
import type { Vec3 } from './mesh'

/**
 * Cell (i, j, k) is the cube origin + [i, i+1)·cell (mm), stored at i + nx·(j + ny·k).
 * label = index of the part whose solid contains the cell centre, or -1 for empty.
 */
export type Grid = { nx: number; ny: number; nz: number; cell: number; origin: Vec3; label: Int16Array }

export type VoxelOptions = {
  cell?: number     // mm; chosen automatically when omitted
  maxCells?: number // default 2 000 000
  pad?: number      // empty cells around the model, default 1 (pad..pad+1 on the far side)
}

/**
 * Voxelize parts into one grid. A cell belongs to a part when its centre is inside that
 * part's surface; where parts overlap, the later part wins.
 */
export function voxelize(parts: { positions: Float32Array }[], opts: VoxelOptions = {}): Grid {
  if (parts.length > 32767) throw new Error('voxelize: labels are Int16, at most 32767 parts')
  const maxCells = opts.maxCells ?? 2_000_000
  const pad = opts.pad ?? 1
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity]
  for (const { positions: p } of parts) for (let i = 0; i < p.length; i += 3)
    for (let a = 0; a < 3; a++) { lo[a] = Math.min(lo[a], p[i + a]); hi[a] = Math.max(hi[a], p[i + a]) }
  if (!(lo[0] <= hi[0])) throw new Error('voxelize: no triangles')
  const ext = hi.map((h, a) => Math.max(h - lo[a], 1e-6))
  const count = (c: number) => ext.reduce((n, e) => n * (Math.ceil(e / c) + 2 * pad), 1)

  let cell = opts.cell
  if (cell === undefined) {
    // smallest cell that fits: count() only falls as the cell grows, so bisect
    let a = Math.max(...ext) / 1e4, b = Math.max(...ext)
    for (let it = 0; it < 60; it++) { const m = (a + b) / 2; if (count(m) > maxCells) a = m; else b = m }
    cell = b
  }
  if (!(cell > 0)) throw new Error(`voxelize: bad cell size ${cell}`)
  if (count(cell) > maxCells) throw new Error(`voxelize: ${count(cell)} cells at ${cell} mm exceeds maxCells ${maxCells}`)

  const [nx, ny, nz] = ext.map(e => Math.ceil(e / cell) + 2 * pad)
  // grid aligned to the bbox min: an axis-aligned box then gets round(L/cell) cells per axis
  // (±½ cell), where centring would bias it by up to a cell depending on parity
  const origin = lo.map(l => l - pad * cell) as Vec3
  const grid: Grid = { nx, ny, nz, cell, origin, label: new Int16Array(nx * ny * nz).fill(-1) }
  // one column buffer and used-list for the whole grid, reused by every part (scan clears them)
  const cols: number[][] = Array.from({ length: nx }, () => [])
  const used: number[] = []
  parts.forEach((p, i) => scan(grid, p.positions, i, cols, used))
  return grid
}

/** Index of the cell containing point (mm), or -1 outside the grid. */
export function cellAt(g: Grid, x: number, y: number, z: number): number {
  const i = Math.floor((x - g.origin[0]) / g.cell), j = Math.floor((y - g.origin[1]) / g.cell), k = Math.floor((z - g.origin[2]) / g.cell)
  if (i < 0 || j < 0 || k < 0 || i >= g.nx || j >= g.ny || k >= g.nz) return -1
  return i + g.nx * (j + g.ny * k)
}

/** 1 for the empty cells joined face-to-face to the grid boundary (outside air), 0 for solid and sealed cavities. */
export function exterior(g: Grid): Uint8Array {
  const { nx, ny, nz, label } = g
  const sxy = nx * ny, out = new Uint8Array(label.length), stack = new Int32Array(label.length)
  let sp = 0
  const push = (c: number) => { if (label[c] < 0 && !out[c]) { out[c] = 1; stack[sp++] = c } }
  for (let k = 0; k < nz; k++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++)
    if (!i || !j || !k || i === nx - 1 || j === ny - 1 || k === nz - 1) push(i + nx * (j + ny * k))
  while (sp) {
    const c = stack[--sp], i = c % nx, j = ((c / nx) | 0) % ny, k = (c / sxy) | 0
    if (i > 0) push(c - 1)
    if (i < nx - 1) push(c + 1)
    if (j > 0) push(c - nx)
    if (j < ny - 1) push(c + nx)
    if (k > 0) push(c - sxy)
    if (k < nz - 1) push(c + sxy)
  }
  return out
}

/** Centre (mm) of grid cell gi. */
export function centre(g: Grid, gi: number): Vec3 {
  const i = gi % g.nx, j = ((gi / g.nx) | 0) % g.ny, k = (gi / (g.nx * g.ny)) | 0
  return [g.origin[0] + (i + 0.5) * g.cell, g.origin[1] + (j + 0.5) * g.cell, g.origin[2] + (k + 0.5) * g.cell]
}

// Fill one part into the shared column buffers. Each column centre (x, y) casts a ray along +z; every
// non-vertical triangle containing (x, y) in projection is a crossing, +1 entering (normal down), −1
// leaving. Cells are solid where the winding number is > 0: the same as parity for a clean manifold,
// and still right for overlapping shells. cols (one per grid column) and used (the columns touched in
// this row) come from voxelize, so a part doesn't allocate nx arrays of its own.
//
// Rays through edges and vertices: each edge function is evaluated with its endpoints in
// a canonical (lexicographic) order, so two triangles sharing an edge compute bit-identical
// values, and a zero belongs to the triangle on the left of the canonical direction. That is
// a symbolic shift of the ray by (−δ, +ε), so every ray crosses each sheet exactly once.
function scan(g: Grid, p: Float32Array, part: number, cols: number[][], used: number[]) {
  const { nx, ny, nz, cell: c, origin: [ox, oy, oz], label } = g
  const nt = p.length / 9
  const first = (v: number, o: number) => Math.ceil((v - o) / c - 0.5) // first centre ≥ v
  const last = (v: number, o: number) => Math.floor((v - o) / c - 0.5) // last centre ≤ v

  // bin triangles into rows of column centres by their y extent (CSR: count, then fill)
  const rowStart = new Int32Array(ny + 1)
  let rows = new Int32Array(0)
  for (let pass = 0; pass < 2; pass++) {
    const at = pass ? rowStart.slice() : rowStart
    for (let t = 0; t < nt; t++) {
      const o = 9 * t
      const y0 = Math.min(p[o + 1], p[o + 4], p[o + 7]), y1 = Math.max(p[o + 1], p[o + 4], p[o + 7])
      for (let j = Math.max(0, first(y0, oy)), j1 = Math.min(ny - 1, last(y1, oy)); j <= j1; j++) {
        if (pass) rows[at[j]++] = t
        else rowStart[j + 1]++
      }
    }
    if (!pass) {
      for (let j = 0; j < ny; j++) rowStart[j + 1] += rowStart[j]
      rows = new Int32Array(rowStart[ny])
    }
  }

  // per-edge canonical data: u (start), d = v − u, side = +1 if the interior is on the left of u→v
  const ux = [0, 0, 0], uy = [0, 0, 0], dx = [0, 0, 0], dy = [0, 0, 0], side = [0, 0, 0]
  for (let j = 0; j < ny; j++) {
    const py = oy + (j + 0.5) * c
    for (let r = rowStart[j]; r < rowStart[j + 1]; r++) {
      const o = 9 * rows[r]
      const ax = p[o], ay = p[o + 1], az = p[o + 2]
      const e1x = p[o + 3] - ax, e1y = p[o + 4] - ay, e1z = p[o + 5] - az
      const e2x = p[o + 6] - ax, e2y = p[o + 7] - ay, e2z = p[o + 8] - az
      const nX = e1y * e2z - e1z * e2y, nY = e1z * e2x - e1x * e2z, nZ = e1x * e2y - e1y * e2x
      if (nZ === 0) continue
      const sA = nZ > 0 ? 1 : -1
      for (let e = 0; e < 3; e++) {
        const P = o + 3 * e, Q = o + 3 * ((e + 1) % 3)
        const fwd = p[P] < p[Q] || (p[P] === p[Q] && p[P + 1] < p[Q + 1])
        const U = fwd ? P : Q, V = fwd ? Q : P
        ux[e] = p[U]; uy[e] = p[U + 1]; dx[e] = p[V] - p[U]; dy[e] = p[V + 1] - p[U + 1]
        side[e] = fwd ? sA : -sA
      }
      const x0 = Math.min(ax, p[o + 3], p[o + 6]), x1 = Math.max(ax, p[o + 3], p[o + 6])
      const i0 = Math.max(0, first(x0, ox)), i1 = Math.min(nx - 1, last(x1, ox))
      for (let i = i0; i <= i1; i++) {
        const px = ox + (i + 0.5) * c
        let inside = true
        for (let e = 0; e < 3 && inside; e++) {
          const E = dx[e] * (py - uy[e]) - dy[e] * (px - ux[e])
          inside = E !== 0 ? E * side[e] > 0 : side[e] > 0
        }
        if (!inside) continue
        const z = az - (nX * (px - ax) + nY * (py - ay)) / nZ
        const col = cols[i]
        if (!col.length) used.push(i)
        col.push(z, nZ > 0 ? -1 : 1)
      }
    }
    for (const i of used) {
      const col = cols[i]
      sortPairs(col)
      let w = 0
      for (let q = 0; q + 2 < col.length; q += 2) {
        w += col[q + 1]
        if (w <= 0) continue
        // cells whose centre lies in [z_q, z_q+1)
        const k0 = Math.max(0, Math.ceil((col[q] - oz) / c - 0.5))
        const k1 = Math.min(nz - 1, Math.ceil((col[q + 2] - oz) / c - 0.5) - 1)
        for (let k = k0; k <= k1; k++) label[i + nx * (j + ny * k)] = part
      }
      col.length = 0
    }
    used.length = 0
  }
}

// insertion sort of [z, s, z, s, …] by z: columns hold a handful of crossings
function sortPairs(a: number[]) {
  for (let i = 2; i < a.length; i += 2) {
    const z = a[i], s = a[i + 1]
    let j = i - 2
    while (j >= 0 && a[j] > z) { a[j + 2] = a[j]; a[j + 3] = a[j + 1]; j -= 2 }
    a[j + 2] = z; a[j + 3] = s
  }
}
