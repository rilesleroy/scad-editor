// Instance tree → Manifold geometry. Every node's result is cached by a content hash of
// (op, args, child hashes), so an edit only recomputes the nodes it actually changed.
import type { CrossSection, Manifold, ManifoldToplevel, Vec2, Vec3 } from 'manifold-3d'
import type { Diag } from '../lang/ast'
import type { Node } from '../lang/eval'
import { fragmentsFor } from '../lang/eval'
import * as M from '../lang/matrix'
import { cosd, sind } from '../lang/values'

export type Geom = { dim: 3; m: Manifold } | { dim: 2; cs: CrossSection }
type Entry = { g: Geom | null; gen: number; owned: boolean; matrix?: M.M4 }
/** print: the instance's print-pose world (see Node.print) */
export type Reg = { oid: number; world: M.M4; print: M.M4; id: number }

export type CancelCheck = () => boolean

/** Thrown out of Kernel.build/evaluate when a caller's isCancelled() check fires. */
export class Aborted extends Error {
  constructor(message = 'evaluation cancelled') { super(message); this.name = 'Aborted' }
}

/** A dedicated abort thrown by evaluate()/build(), also when it crossed a module boundary (name check). */
export const isAborted = (e: unknown): boolean =>
  e instanceof Aborted || (typeof e === 'object' && e !== null && (e as Error).name === 'Aborted')

// ops whose results are fresh meshes (they carry their own Manifold original ID)
const PRODUCERS = new Set(['cube', 'sphere', 'cylinder', 'polyhedron', 'hull', 'minkowski', 'linear_extrude', 'rotate_extrude'])

// A structural 64-bit hash: walks numbers/strings/arrays/objects directly instead of
// JSON.stringify-ing them into a throwaway string. Numbers are hashed by their IEEE bits,
// so NaN, Infinity, -0 and undefined all stay distinct (JSON.stringify folds them together).
const BITS = new Float64Array(1)
const WORDS = new Uint32Array(BITS.buffer)
const enum H {
  Undef = 1, Null, False, True, Num, Str, Arr, Obj, View, Other,
}

class Hasher {
  private h1 = 0xdeadbeef
  private h2 = 0x41c6ce57

  private mix(x: number) {
    const h1 = this.h1, h2 = this.h2
    this.h1 = Math.imul(h1 ^ x, 2654435761)
    this.h2 = Math.imul(h2 ^ x, 1597334677)
  }

  count(n: number) { this.mix(n | 0) }

  num(x: number) {
    this.mix(H.Num)
    BITS[0] = x
    this.mix(WORDS[0]); this.mix(WORDS[1])
  }

  str(s: string) {
    this.mix(H.Str)
    this.mix(s.length)
    for (let i = 0; i < s.length; i++) this.mix(s.charCodeAt(i))
  }

  value(v: unknown): void {
    switch (typeof v) {
      case 'undefined': this.mix(H.Undef); return
      case 'boolean': this.mix(v ? H.True : H.False); return
      case 'number': this.num(v); return
      case 'string': this.str(v); return
      case 'object': {
        if (v === null) { this.mix(H.Null); return }
        if (Array.isArray(v)) {
          this.mix(H.Arr); this.count(v.length)
          for (let i = 0; i < v.length; i++) this.value(v[i])
          return
        }
        if (ArrayBuffer.isView(v)) {
          const a = v as unknown as ArrayLike<number>
          this.mix(H.View); this.count(a.length)
          for (let i = 0; i < a.length; i++) this.num(a[i])
          return
        }
        const o = v as Record<string, unknown>, keys = Object.keys(o)
        this.mix(H.Obj); this.count(keys.length)
        for (const k of keys) { this.str(k); this.value(o[k]) }
        return
      }
      default: this.mix(H.Other); this.str(String(v))
    }
  }

  hex(): string {
    let h1 = this.h1, h2 = this.h2
    h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909)
    h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909)
    return (h2 >>> 0).toString(16).padStart(8, '0') + (h1 >>> 0).toString(16).padStart(8, '0')
  }
}

/** Cache key of a node: its op, its arguments and its children's keys, hashed in one pass. */
function contentKey(op: string, args: unknown, kids: string[]): string {
  const h = new Hasher()
  h.str(op)
  h.value(args)
  h.count(kids.length)
  for (const k of kids) h.str(k)
  return h.hex()
}

/** Structural hash of arbitrary values (see Hasher); used for part geometry fingerprints too. */
export function hashKey(...values: unknown[]): string {
  const h = new Hasher()
  for (const v of values) h.value(v)
  return h.hex()
}

const circle = (r: number, n: number): Vec2[] =>
  Array.from({ length: n }, (_, i) => [r * cosd((360 * i) / n), r * sind((360 * i) / n)] as Vec2)

export class Kernel {
  private cache = new Map<string, Entry>()
  /** bodies per part name, with the geometry fingerprint they were counted from: a repeat
   *  evaluation whose part has the same fingerprint reuses the count instead of decomposing. */
  bodyCache = new Map<string, { key: string; n: number; gen: number }>()
  private gen = 0
  hits = 0
  misses = 0
  diags: Diag[] = []

  constructor(readonly w: ManifoldToplevel) {}

  /** Start a new evaluation generation. */
  begin() { this.gen++; this.hits = this.misses = 0; this.diags = [] }

  /** Free cache entries unused for two generations. */
  sweep() {
    for (const [k, e] of this.cache) {
      if (e.gen >= this.gen - 1) continue
      if (e.owned && e.g) this.free(e.g)
      this.cache.delete(k)
    }
    for (const [k, e] of this.bodyCache) if (e.gen < this.gen - 1) this.bodyCache.delete(k)
  }

  free(g: Geom) { if (g.dim === 3) g.m.delete(); else g.cs.delete() }

  /** Disconnected pieces of a part, cached by part name and the fingerprint of its geometry. */
  countBodies(name: string, key: string, solid: Manifold | null): number {
    const hit = this.bodyCache.get(name)
    if (hit && hit.key === key) { hit.gen = this.gen; return hit.n }
    if (!solid) return 0
    const pieces = solid.decompose()
    const n = pieces.length
    pieces.forEach(p => p.delete())
    this.bodyCache.set(name, { key, n, gen: this.gen })
    return n
  }

  /** Cancelled? checked every 256 nodes: cheap enough for big trees, fine-grained enough to stop soon. */
  build(n: Node, cancelled?: CancelCheck): Geom | null {
    return this.buildNode(n, cancelled ? { cancelled, seen: 0 } : null)
  }

  private buildNode(n: Node, cancel: { cancelled: CancelCheck; seen: number } | null): Geom | null {
    if (cancel && (++cancel.seen & 0xff) === 0 && cancel.cancelled()) throw new Aborted()
    const kids: Geom[] = []
    const keys: string[] = []
    for (const c of n.children) {
      const g = this.buildNode(c, cancel)
      if (c.mod.includes('%')) continue // background: drawn, but not part of the model
      keys.push(c.key!)
      if (g) kids.push(g)
    }
    const key = contentKey(n.op, n.args, keys)
    n.key = key
    const hit = this.cache.get(key)
    if (hit) {
      hit.gen = this.gen
      this.hits++
      n.geom = hit.g
      if (hit.matrix) n.matrix = hit.matrix
      return hit.g
    }
    this.misses++
    let g: Geom | null = null
    let owned = true
    try {
      [g, owned] = this.compute(n, kids)
    } catch (e) {
      if (isAborted(e)) throw e
      this.diags.push({ severity: 'error', message: `${n.label}: ${(e as Error).message ?? e}`, span: n.site })
    }
    this.cache.set(key, { g, gen: this.gen, owned, matrix: n.matrix })
    n.geom = g
    return g
  }

  /** Union of child geometries. `temp` means the caller owns the result. */
  private union(kids: Geom[], site: Node): { g: Geom | null; temp: boolean } {
    const { d3, d2 } = this.splitDims(kids, site)
    if (d3.length) return d3.length === 1 ? { g: d3[0], temp: false } : { g: { dim: 3, m: this.w.Manifold.union(d3.map(k => k.m)) }, temp: true }
    if (d2.length) return d2.length === 1 ? { g: d2[0], temp: false } : { g: { dim: 2, cs: this.w.CrossSection.union(d2.map(k => k.cs)) }, temp: true }
    return { g: null, temp: false }
  }

  /** Children split by dimension, for an op that works in one of them. OpenSCAD doesn't support
   *  mixing (its warning: "Mixing 2D and 3D objects is not supported"), so every such op warns the
   *  same way instead of silently dropping the odd dimension out. */
  private splitDims(kids: Geom[], n: Node): { d3: Extract<Geom, { dim: 3 }>[]; d2: Extract<Geom, { dim: 2 }>[] } {
    const d3: Extract<Geom, { dim: 3 }>[] = []
    const d2: Extract<Geom, { dim: 2 }>[] = []
    for (const k of kids) {
      if (k.dim === 3) d3.push(k)
      else d2.push(k)
    }
    if (d3.length && d2.length) this.warn('mixing 2D and 3D objects; ignoring the 2D ones', n)
    return { d3, d2 }
  }

  private warn(message: string, n: Node) { this.diags.push({ severity: 'warning', message, span: n.site }) }

  private compute(n: Node, kids: Geom[]): [Geom | null, boolean] {
    const { Manifold, CrossSection } = this.w
    const a = n.args
    switch (n.op) {
      case 'cube': {
        const [x, y, z] = a.size
        if (x <= 0 || y <= 0 || z <= 0) return [null, true]
        return [{ dim: 3, m: Manifold.cube([x, y, z], a.center) }, true]
      }
      case 'sphere': {
        if (a.r <= 0) return [null, true]
        // OpenSCAD's layout: (n+1)/2 rings at polar angles 180*(i+0.5)/rings
        const rings = Math.floor((a.n + 1) / 2)
        const pts: Vec3[] = []
        for (let i = 0; i < rings; i++) {
          const phi = (180 * (i + 0.5)) / rings
          for (const [x, y] of circle(a.r * sind(phi), a.n)) pts.push([x, y, a.r * cosd(phi)])
        }
        return [{ dim: 3, m: Manifold.hull(pts) }, true]
      }
      case 'cylinder': {
        if (a.h <= 0 || (a.r1 <= 0 && a.r2 <= 0)) return [null, true]
        const z1 = a.center ? -a.h / 2 : 0
        const pts: Vec3[] = []
        for (const [r, z] of [[a.r1, z1], [a.r2, z1 + a.h]]) {
          if (r > 0) for (const [x, y] of circle(r, a.n)) pts.push([x, y, z])
          else pts.push([0, 0, z])
        }
        return [{ dim: 3, m: Manifold.hull(pts) }, true]
      }
      case 'polyhedron': return [{ dim: 3, m: this.polyhedron(a.points, a.faces) }, true]
      case 'square': {
        const [x, y] = a.size
        if (x <= 0 || y <= 0) return [null, true]
        return [{ dim: 2, cs: CrossSection.square([x, y], a.center) }, true]
      }
      case 'circle':
        if (a.r <= 0) return [null, true]
        return [{ dim: 2, cs: new CrossSection([circle(a.r, a.n)], 'Positive') }, true]
      case 'polygon': {
        const polys = (a.paths as number[][]).map(p => p.map(i => a.points[i]).filter(Boolean).map(q => [q[0], q[1]] as Vec2))
        return [{ dim: 2, cs: new CrossSection(polys, 'EvenOdd') }, true]
      }
      case 'cut': return [null, true] // cut_into(): its children are subtracted from another part (run.ts)
      case 'transform': return this.transformed(n, kids, a.m)
      case 'resize': {
        const u = this.union(kids, n)
        if (!u.g) return [null, true]
        const lo = u.g.dim === 3 ? u.g.m.boundingBox().min : [...u.g.cs.bounds().min, 0]
        const hi = u.g.dim === 3 ? u.g.m.boundingBox().max : [...u.g.cs.bounds().max, 1]
        const size = [0, 1, 2].map(i => hi[i] - lo[i])
        const k = [0, 1, 2].map(i => (a.size[i] > 0 && size[i] > 0 ? a.size[i] / size[i] : 1))
        // as OpenSCAD: auto axes take the scale of the axis with the largest new size (x, y only in 2D)
        const maxdim = [0, 1, 2].slice(0, u.g.dim).reduce((m, i) => (a.size[i] > a.size[m] ? i : m), 0)
        const s = k.map((x, i) => (a.auto[i] && !(a.size[i] > 0) ? k[maxdim] : x))
        n.matrix = M.scale(s)
        const g = this.apply(u.g, n.matrix)
        if (u.temp) this.free(u.g)
        return [g, true]
      }
      case 'difference': {
        if (!kids.length) return [null, true]
        const { d3, d2 } = this.splitDims(kids, n)
        const first = kids[0]
        const tools = (first.dim === 3 ? d3 : d2).filter(k => k !== first)
        if (!tools.length) return [first, false]
        const t = this.union(tools, n)
        const g: Geom = first.dim === 3
          ? { dim: 3, m: first.m.subtract((t.g as Extract<Geom, { dim: 3 }>).m) }
          : { dim: 2, cs: first.cs.subtract((t.g as Extract<Geom, { dim: 2 }>).cs) }
        if (t.temp) this.free(t.g!)
        return [g, true]
      }
      case 'intersection': {
        const { d3, d2 } = this.splitDims(kids, n)
        if (d3.length === 1 && !d2.length) return [d3[0], false]
        if (d3.length) return [{ dim: 3, m: Manifold.intersection(d3.map(k => k.m)) }, true]
        if (d2.length === 1) return [d2[0], false]
        if (d2.length) return [{ dim: 2, cs: CrossSection.intersection(d2.map(k => k.cs)) }, true]
        return [null, true]
      }
      case 'hull': {
        const { d3, d2 } = this.splitDims(kids, n)
        if (d3.length) return [{ dim: 3, m: Manifold.hull(d3.map(k => k.m)) }, true]
        if (d2.length) return [{ dim: 2, cs: CrossSection.hull(d2.map(k => k.cs)) }, true]
        return [null, true]
      }
      case 'minkowski': {
        const { d3 } = this.splitDims(kids, n)
        if (!d3.length) {
          if (kids.length) this.warn('2D minkowski() is not supported yet', n)
          return [null, true]
        }
        let acc = d3[0].m
        for (const k of d3.slice(1)) {
          const next = acc.minkowskiSum(k.m)
          if (acc !== d3[0].m) acc.delete()
          acc = next
        }
        const m = acc.asOriginal()
        if (acc !== d3[0].m) acc.delete()
        return [{ dim: 3, m }, true]
      }
      case 'linear_extrude': {
        if (kids.some(k => k.dim === 3)) this.warn('mixing 2D and 3D objects; ignoring the 3D ones', n)
        const u = this.union(kids.filter(k => k.dim === 2), n)
        if (!u.g || u.g.dim !== 2 || a.height <= 0) return [null, true]
        const cs = u.g.cs
        let slices = a.slices
        if (slices === null) {
          if (!a.twist) slices = 1
          else {
            const b = cs.bounds()
            const r = Math.max(...[b.min, b.max].flatMap(p => [Math.hypot(p[0], p[1])]))
            slices = Math.max(1, Math.ceil((fragmentsFor(r, a.fn, a.fs, a.fa) * Math.abs(a.twist)) / 360))
          }
        }
        const m = cs.extrude(a.height, Math.max(0, slices - 1), -a.twist, a.scale as Vec2, a.center)
        if (u.temp) this.free(u.g)
        return [{ dim: 3, m }, true]
      }
      case 'rotate_extrude': {
        if (!a.angle) return [null, true] // OpenSCAD builds nothing for a zero sweep
        if (kids.some(k => k.dim === 3)) this.warn('mixing 2D and 3D objects; ignoring the 3D ones', n)
        const u = this.union(kids.filter(k => k.dim === 2), n)
        if (!u.g || u.g.dim !== 2) return [null, true]
        const b = u.g.cs.bounds()
        // Manifold drops x < 0; OpenSCAD accepts a profile wholly on either side of the axis
        if (b.min[0] < 0 && b.max[0] > 0) this.warn('rotate_extrude profile crosses the Y axis; the x < 0 side is dropped', n)
        const left = b.min[0] < 0 && b.max[0] <= 0
        const prof = left ? u.g.cs.mirror([1, 0]) : u.g.cs
        // OpenSCAD spreads the fragments over the sweep; Manifold puts all of them into it
        const deg = Math.min(Math.abs(a.angle), 360)
        const f = fragmentsFor(Math.max(-b.min[0], b.max[0]), a.fn, a.fs, a.fa)
        let m = prof.revolve(deg >= 360 ? f : Math.max(3, Math.ceil((f * deg) / 360)), deg)
        if (left) prof.delete()
        if (u.temp) this.free(u.g)
        // negative sweeps run clockwise; a left profile sweeps from -X
        const re = (t: Manifold) => { m.delete(); m = t }
        if (a.angle < 0) re(m.mirror([0, 1, 0]))
        if (left) re(m.rotate([0, 0, 180]))
        if (m.originalID() < 0) re(m.asOriginal()) // transforms drop the ID provenance needs
        return [{ dim: 3, m }, true]
      }
      case 'offset': {
        const { d2 } = this.splitDims(kids, n)
        const u = this.union(d2, n)
        if (!u.g || u.g.dim !== 2) return [null, true]
        const cs = a.r !== null
          ? u.g.cs.offset(a.r, 'Round', 2, a.n)
          : u.g.cs.offset(a.delta, a.chamfer ? 'Square' : 'Miter', 1000)
        if (u.temp) this.free(u.g)
        return [{ dim: 2, cs }, true]
      }
      default: { // root, group, module, part, color, union
        const u = this.union(kids, n)
        return [u.g, u.temp]
      }
    }
  }

  private transformed(n: Node, kids: Geom[], m: M.M4): [Geom | null, boolean] {
    const u = this.union(kids, n)
    if (!u.g) return [null, true]
    const g = this.apply(u.g, m)
    if (u.temp) this.free(u.g)
    return [g, true]
  }

  private apply(g: Geom, m: M.M4): Geom {
    if (g.dim === 3) return { dim: 3, m: g.m.transform(m as any) }
    return { dim: 2, cs: g.cs.transform([m[0], m[1], 0, m[4], m[5], 0, m[12], m[13], 1] as any) }
  }

  private polyhedron(points: number[][], faces: number[][]): Manifold {
    const vert = new Float32Array(points.length * 3)
    points.forEach((p, i) => vert.set([p[0], p[1], p[2] ?? 0], i * 3))
    const tris: number[] = []
    for (const f of faces) tris.push(...this.face(points, f))
    const build = (flip: boolean) => {
      const tv = Uint32Array.from(tris)
      if (flip) for (let i = 0; i < tv.length; i += 3) [tv[i + 1], tv[i + 2]] = [tv[i + 2], tv[i + 1]]
      const mesh = new this.w.Mesh({ numProp: 3, vertProperties: vert, triVerts: tv })
      mesh.merge()
      return new this.w.Manifold(mesh)
    }
    // OpenSCAD faces are clockwise seen from outside; Manifold wants counter-clockwise
    let m = build(true)
    if (m.status() !== 'NoError' || m.volume() < 0) { m.delete(); m = build(false) }
    if (m.status() !== 'NoError') { const s = m.status(); m.delete(); throw new Error(`polyhedron is not a closed solid (${s})`) }
    return m
  }

  /** Triangles of one polyhedron face, wound like the face. A fan folds over concave faces,
   *  so n-gons are projected onto their dominant plane and triangulated. */
  private face(points: number[][], f: number[]): number[] {
    const fan = () => f.slice(1, -1).flatMap((_, i) => [f[0], f[i + 1], f[i + 2]])
    if (f.length < 4) return fan()
    const p = f.map(i => points[i] ?? [0, 0, 0]).map(q => [q[0], q[1], q[2] ?? 0])
    const nrm = [0, 0, 0] // Newell normal
    p.forEach((a, i) => {
      const b = p[(i + 1) % p.length]
      for (let k = 0; k < 3; k++) nrm[k] += (a[(k + 1) % 3] - b[(k + 1) % 3]) * (a[(k + 2) % 3] + b[(k + 2) % 3])
    })
    const d = [0, 1, 2].reduce((m, k) => (Math.abs(nrm[k]) > Math.abs(nrm[m]) ? k : m), 0)
    // drop axis d; swap the other two when the normal points down it, so the face projects CCW
    const [u, v] = nrm[d] >= 0 ? [(d + 1) % 3, (d + 2) % 3] : [(d + 2) % 3, (d + 1) % 3]
    // ponytail: one WASM call per n-gon (~5 us, so 10k quads ~ 55 ms); fan convex faces if that shows up
    const t = this.w.triangulate([p.map(q => [q[u], q[v]] as Vec2)])
    if (t.length !== f.length - 2) return fan() // degenerate face: keep the old behaviour
    return t.flatMap(tri => tri.map(i => f[i]))
  }

  /** Top-down pass: world transforms, world-space bboxes, and the provenance registry. */
  annotate(n: Node, world: M.M4, reg: Reg[], print = world) {
    n.world = world
    n.print = print
    const g = n.geom as Geom | null | undefined
    n.bbox = g ? worldBox(g, world) : null
    if (g?.dim === 3 && PRODUCERS.has(n.op)) reg.push({ oid: g.m.originalID(), world, print, id: n.id })
    const m = (n.op === 'transform' || n.op === 'resize') && (n.matrix || n.args.m)
    const cw = m ? M.mul(world, n.matrix ?? n.args.m) : world
    // print pose skips part(at=) transforms; it stays the same object as world until one is skipped
    const cp = !m || n.args.at ? print : print === world ? cw : M.mul(print, n.matrix ?? n.args.m)
    for (const c of n.children) this.annotate(c, cw, reg, cp)
  }

  /** World-space 3D manifold for a node (2D gets a thin slab), in print pose if asked. Caller must delete. */
  worldSolid(n: Node, print = false): Manifold | null {
    const g = n.geom as Geom | null | undefined
    if (!g) return null
    const w = (print ? n.print : n.world) ?? M.I4
    if (g.dim === 3) return g.m.transform(w as any)
    const slab = g.cs.extrude(0.02)
    const out = slab.transform(w as any)
    slab.delete()
    return out
  }
}

function worldBox(g: Geom, w: M.M4): [number[], number[]] | null {
  let lo: number[], hi: number[]
  if (g.dim === 3) {
    if (g.m.isEmpty()) return null
    const b = g.m.boundingBox()
    lo = b.min; hi = b.max
  } else {
    if (g.cs.isEmpty()) return null
    const b = g.cs.bounds()
    lo = [...b.min, 0]; hi = [...b.max, 0]
  }
  const min = [Infinity, Infinity, Infinity], max = [-Infinity, -Infinity, -Infinity]
  for (let i = 0; i < 8; i++) {
    const p = M.apply(w, [i & 1 ? hi[0] : lo[0], i & 2 ? hi[1] : lo[1], i & 4 ? hi[2] : lo[2]])
    for (let k = 0; k < 3; k++) { min[k] = Math.min(min[k], p[k]); max[k] = Math.max(max[k], p[k]) }
  }
  return [min, max]
}

/** Flatten a manifold to non-indexed triangles, tagging each triangle with the instance
 *  that produced it (Manifold keeps original IDs + transforms per run through booleans). */
/** Triangles of a manifold, each tagged with the instance it came from; `print` when m is in print pose. */
export function triangles(m: Manifold, reg: Reg[], print = false): { positions: Float32Array; tri: Int32Array } {
  const mesh = m.getMesh()
  const { numProp, vertProperties: vp, triVerts: tv } = mesh
  const nTri = tv.length / 3
  const positions = new Float32Array(nTri * 9)
  for (let t = 0; t < nTri; t++)
    for (let k = 0; k < 3; k++) {
      const v = tv[3 * t + k] * numProp, o = 9 * t + 3 * k
      positions[o] = vp[v]; positions[o + 1] = vp[v + 1]; positions[o + 2] = vp[v + 2]
    }
  const tri = new Int32Array(nTri).fill(-1)
  const { runIndex, runOriginalID, runTransform } = mesh
  if (runIndex && runOriginalID && reg.length) {
    const idx = provIndex(reg)
    const exact = print ? idx.exactP : idx.exactW
    for (let r = 0; r + 1 < runIndex.length; r++) {
      const oid = runOriginalID[r]
      const cands = idx.byOid.get(oid)
      if (!cands || !cands.length) continue
      let best = cands[0]
      if (cands.length > 1 && runTransform) {
        const T = runTransform.subarray(12 * r, 12 * r + 12)
        // exact-key fast path: the run's float32 transform quantized to 1 µm, no allocation per instance
        const hit = exact.get(transformKey(oid, T))
        if (hit) best = hit
        else {
          // nearest-match fallback, over matrices precomputed once, only on an exact-key miss
          let bd = Infinity
          for (const c of cands) {
            const W = print ? c.p : c.w
            let d = 0
            for (let k = 0; k < 12; k++) d += Math.abs(W[k] - T[k])
            if (d < bd) { bd = d; best = c }
          }
        }
      }
      const id = best.reg.id
      for (let t = runIndex[r] / 3; t < runIndex[r + 1] / 3; t++) tri[t] = id
    }
  }
  return { positions, tri }
}

// provenance lookup, built once per registry (one per evaluation) instead of filtering per run
type Prov = { reg: Reg; w: Float64Array; p: Float64Array }
type ProvIndex = { byOid: Map<number, Prov[]>; exactW: Map<string, Prov>; exactP: Map<string, Prov> }
const provCache = new WeakMap<Reg[], ProvIndex>()
/** the 12 rotation/translation floats Manifold stores per run, in its float32 transform order */
const M12 = [0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14] as const

/** Quantized instance transform: 1 µm is finer than any real instance offset and coarser than
 *  the float32 rounding of a CAD-scale matrix, so a genuine match lands on its key. */
function transformKey(oid: number, m: ArrayLike<number>): string {
  let s = `${oid}`
  for (let i = 0; i < 12; i++) {
    const q = Math.round(m[i] * 1e3)
    s += ',' + (q === 0 ? 0 : q) // normalize -0, keep NaN distinct from 0
  }
  return s
}

function provIndex(reg: Reg[]): ProvIndex {
  let idx = provCache.get(reg)
  if (idx) return idx
  idx = { byOid: new Map(), exactW: new Map(), exactP: new Map() }
  for (const r of reg) {
    const w = new Float64Array(12), p = new Float64Array(12)
    for (let k = 0; k < 12; k++) { w[k] = r.world[M12[k]]; p[k] = r.print[M12[k]] }
    const prov: Prov = { reg: r, w, p }
    const cands = idx.byOid.get(r.oid)
    if (cands) cands.push(prov)
    else idx.byOid.set(r.oid, [prov])
    const kw = transformKey(r.oid, w), kp = transformKey(r.oid, p)
    if (!idx.exactW.has(kw)) idx.exactW.set(kw, prov) // first wins, like the old reduce on ties
    if (!idx.exactP.has(kp)) idx.exactP.set(kp, prov)
  }
  provCache.set(reg, idx)
  return idx
}
