// One evaluation: source files → instance tree → geometry → meshes, checks, report.
// Shared by the browser worker and the Node tests.
import type { Manifold } from 'manifold-3d'
import type { Diag, Span } from '../lang/ast'
import { EvalError, Evaluator, type Node } from '../lang/eval'
import * as M from '../lang/matrix'
import { cmp, eq, fmt, truthy, type Value } from '../lang/values'
import { type Kernel, type Reg, triangles } from './geometry'

export type TreeNode = {
  id: number; op: string; label: string; site: Span | null; mod: string
  /** render finish id, on material() and part(.., material) nodes */
  color?: unknown; material?: string; bbox: [number[], number[]] | null; children: TreeNode[]
}
export type PartOut = {
  /** material: the part's own finish, else its nearest material() ancestor's */
  name: string; color: unknown; material?: string; positions: Float32Array; tri: Int32Array
  bbox: [number[], number[]] | null; volume: number; bodies: number
}
export type CheckOut = { label: string; pass: boolean; detail: string; site: Span }
export type EvalResult = {
  ok: boolean
  diags: Diag[]
  echo: string[]
  tree: TreeNode | null
  parts: PartOut[]
  /** label: the call drawn (under any transform wrappers), e.g. "star_led()" */
  ghosts: { mod: string; positions: Float32Array; label: string }[]
  checks: CheckOut[]
  stats: { evalMs: number; geomMs: number; nodes: number; hits: number; misses: number; tris: number }
}

const box = (m: Manifold): [number[], number[]] | null => {
  if (m.isEmpty()) return null
  const b = m.boundingBox()
  return [[...b.min], [...b.max]]
}

function serialize(n: Node): TreeNode {
  const color = n.op === 'color' || n.op === 'part' ? n.args.color : undefined
  const material = n.op === 'material' || n.op === 'part' ? n.args.material : undefined
  return { id: n.id, op: n.op, label: n.label, site: n.site, mod: n.mod, color, material, bbox: n.bbox ?? null, children: n.children.map(serialize) }
}

function walk(n: Node, f: (n: Node) => void) { f(n); n.children.forEach(c => walk(c, f)) }
// background (%) children are not part of the model, so their part()s don't count
const hasPart = (n: Node): boolean => n.op === 'part' || n.children.some(c => !c.mod.includes('%') && hasPart(c))
// nodes whose geometry is just the union of their children, so a part() below can be split out
const PASS = new Set(['group', 'module', 'union', 'color', 'material', 'transform'])

export function evaluate(kernel: Kernel, files: Record<string, string>, entry: string): EvalResult & { nodes: Map<number, Node> } {
  const t0 = performance.now()
  const ev = new Evaluator(files)
  const root = ev.run(entry)
  const evalMs = performance.now() - t0
  const empty = { ok: false, diags: ev.diags, echo: ev.echo, tree: null, parts: [], ghosts: [], checks: [], nodes: new Map() }
  if (!root) return { ...empty, stats: { evalMs, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 } }

  kernel.begin()
  kernel.build(root)
  const reg: Reg[] = []
  kernel.annotate(root, M.I4, reg)

  const nodes = new Map<number, Node>()
  walk(root, n => nodes.set(n.id, n))

  // outputs: a `!` root wins; otherwise part()s (found through union-like nodes), plus everything else as `main`
  let forced: Node | null = null
  walk(root, n => { if (!forced && n.mod.includes('!')) forced = n })
  const outs: { name: string; color: unknown; material?: string; solid: Manifold | null }[] = []
  if (forced) outs.push({ name: 'main', color: undefined, solid: kernel.worldSolid(forced) })
  else {
    const parts: { n: Node; material?: string }[] = [], others: Node[] = []
    const split = (n: Node, material?: string) => {
      for (const c of n.children) {
        if (c.mod.includes('%')) continue
        if (c.op === 'part') parts.push({ n: c, material: c.args.material ?? material })
        else if (!hasPart(c)) others.push(c)
        else if (PASS.has(c.op)) split(c, c.op === 'material' ? c.args.material : material)
        else { ev.warn(`part() inside ${c.op}() is merged into main`, c.site); others.push(c) }
      }
    }
    split(root)
    for (const { n, material } of parts) outs.push({ name: n.args.name, color: n.args.color, material, solid: kernel.worldSolid(n) })
    if (!parts.length) outs.push({ name: 'main', color: undefined, solid: kernel.worldSolid(root) })
    else {
      const rest = others.map(c => kernel.worldSolid(c)).filter((m): m is Manifold => !!m)
      if (rest.length) {
        outs.push({ name: 'main', color: undefined, solid: kernel.w.Manifold.union(rest) })
        rest.forEach(m => m.delete())
      }
    }
  }

  // same-named outputs (part() in a for(), or repeated) are one part: export writes a file per name
  const named = new Map<string, { color: unknown; material?: string; solids: Manifold[] }>()
  for (const o of outs) if (o.solid) {
    const g = named.get(o.name)
    if (g) g.solids.push(o.solid)
    else named.set(o.name, { color: o.color, material: o.material, solids: [o.solid] })
  }
  const solids = new Map<string, Manifold>()
  const partsOut: PartOut[] = []
  let tris = 0
  for (const [name, g] of named) {
    const solid = g.solids.length === 1 ? g.solids[0] : kernel.w.Manifold.union(g.solids)
    if (g.solids.length > 1) g.solids.forEach(m => m.delete())
    solids.set(name, solid)
    const { positions, tri } = triangles(solid, reg)
    tris += tri.length
    const pieces = solid.decompose()
    partsOut.push({ name, color: g.color, material: g.material, positions, tri, bbox: box(solid), volume: solid.volume(), bodies: pieces.length })
    pieces.forEach(p => p.delete())
  }

  const ghosts: EvalResult['ghosts'] = []
  walk(root, n => {
    if (!/[#%]/.test(n.mod)) return
    const s = kernel.worldSolid(n)
    if (!s) return
    // `%translate(..) star_led()` marks the translate: name the ghost after what it draws
    let shown = n
    while (shown.children.length === 1 && /^(translate|rotate|scale|mirror|multmatrix|color|material|group|union)\b/.test(shown.label)) shown = shown.children[0]
    ghosts.push({ mod: n.mod.includes('%') ? '%' : '#', positions: triangles(s, []).positions, label: shown.label })
    s.delete()
  })

  const checks = runChecks(ev, solids)
  const geomMs = performance.now() - t0 - evalMs
  solids.forEach(m => m.delete())
  kernel.sweep()

  return {
    ok: true,
    diags: [...ev.diags, ...kernel.diags],
    echo: ev.echo,
    tree: serialize(root),
    parts: partsOut,
    ghosts,
    checks,
    nodes,
    stats: { evalMs, geomMs, nodes: nodes.size, hits: kernel.hits, misses: kernel.misses, tris },
  }
}

/** check() conditions run after geometry exists, with the part query functions enabled. */
function runChecks(ev: Evaluator, solids: Map<string, Manifold>): CheckOut[] {
  const part = (v: Value, span: Span) => {
    const m = typeof v === 'string' ? solids.get(v) : undefined
    if (!m) throw new EvalError(`no part named ${fmt(v)} (parts: ${[...solids.keys()].join(', ') || 'none'})`, span)
    return m
  }
  ev.queries = {
    bbox: ([a], s) => box(part(a, s)) ?? undefined,
    size: ([a], s) => { const b = box(part(a, s)); return b ? [0, 1, 2].map(i => b[1][i] - b[0][i]) : undefined },
    volume: ([a], s) => part(a, s).volume(),
    bodies: ([a], s) => { const d = part(a, s).decompose(); const n = d.length; d.forEach(x => x.delete()); return n },
    gap: ([a, b], s) => gap(part(a, s), part(b, s)),
    overlap: ([a, b], s) => { const i = part(a, s).intersect(part(b, s)); const v = i.volume(); i.delete(); return v },
  }
  return ev.checks.map(c => {
    try {
      const e = c.cond
      let pass: boolean, detail = ''
      if (e.type === 'binary' && ['<', '<=', '>', '>=', '==', '!='].includes(e.op)) {
        // evaluate the operands once: they are often geometry queries
        const l = ev.expr(e.left, c.scope), r = ev.expr(e.right, c.scope)
        pass = truthy(e.op === '==' ? eq(l, r) : e.op === '!=' ? !eq(l, r) : cmp(e.op, l, r))
        detail = `${ev.source(e.left.span)} = ${fmt(l)}${pass ? '' : `, want ${e.op} ${fmt(r)}`}`
      } else pass = truthy(ev.expr(e, c.scope))
      return { label: c.label, pass, detail, site: c.site }
    } catch (e) {
      return { label: c.label, pass: false, detail: (e as Error).message, site: c.site }
    }
  })
}

/** Exact distance between two solids. minGap(B, lim) returns min(gap, lim), but tests every triangle
 *  pair whose bboxes overlap once grown by lim on all three axes. So lim starts just above the gap
 *  (the nearest vertex pair bounds it), and both solids are turned so that pair lies along x, where
 *  growing y and z by lim doesn't pull in the whole mesh. */
export function gap(A: Manifold, B: Manifold): number {
  const verts = (m: Manifold) => {
    const { numProp: n, vertProperties: v } = m.getMesh()
    return Array.from({ length: v.length / n }, (_, i) => [v[i * n], v[i * n + 1], v[i * n + 2]])
  }
  // nearest vertex pair: B sorted along the bbox-centre offset; each vertex of A scans outward from
  // its slot until the spread along that axis alone exceeds the best distance
  const p = A.boundingBox(), q = B.boundingBox()
  const d = [0, 1, 2].map(i => q.min[i] + q.max[i] - p.min[i] - p.max[i])
  const len = Math.hypot(...d)
  const dir = len > 0 && isFinite(len) ? d.map(x => x / len) : [1, 0, 0]
  const dot = (v: number[]) => v[0] * dir[0] + v[1] * dir[1] + v[2] * dir[2]
  const sb = verts(B).map(v => ({ t: dot(v), v })).sort((x, y) => x.t - y.t)
  let best = Infinity, u = [0, 0, 0]
  for (const a of verts(A)) {
    const t = dot(a)
    let lo = 0, hi = sb.length
    while (lo < hi) { const m = (lo + hi) >> 1; if (sb[m].t < t) lo = m + 1; else hi = m }
    const near = (j: number) => {
      const v = sb[j].v, e = [v[0] - a[0], v[1] - a[1], v[2] - a[2]], l = Math.hypot(e[0], e[1], e[2])
      if (l < best) { best = l; u = e }
    }
    for (let j = lo; j < sb.length && sb[j].t - t < best; j++) near(j)
    for (let j = lo - 1; j >= 0 && t - sb[j].t < best; j--) near(j)
  }
  // ponytail: one solid enclosing another at a large gap still tests most pairs; fine for CAD parts so far
  // turn u onto x (a zero u, for touching vertices, gives a zero axis: no turn). Turning rounds the
  // result by ~1e-14, which would flip exact clearance checks (gap() >= 5), so only pairs too many
  // to test unturned (minGap does ~1M pairs in ~45 ms) are turned, and their result is rounded below.
  const turn = A.numTri() * B.numTri() > 1e7
  const R = turn ? M.rotateAxis((Math.acos(u[0] / (best || 1)) * 180) / Math.PI, [0, u[2], -u[1]]) : M.I4
  const ra = A.transform(R as any), rb = B.transform(R as any)
  // float32 vertices can put the bound a hair under the true gap: widen until minGap finds it
  let lim = best * (1 + 1e-6) + 1e-6, g = ra.minGap(rb, lim)
  while (g >= lim && lim < 1e7) g = ra.minGap(rb, (lim *= 2)) // the cap ends the loop for empty parts
  ra.delete(); rb.delete()
  // the turn's rounding is far below float32 vertex precision (~1e-6 mm): drop it
  return turn ? Math.round(g * 1e9) / 1e9 : g
}
