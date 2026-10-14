// One evaluation: source files → instance tree → geometry → meshes, checks, report.
// Shared by the browser worker and the Node tests.
import type { Manifold } from 'manifold-3d'
import type { Diag, Span } from '../lang/ast'
import { EvalError, Evaluator, type Node } from '../lang/eval'
import * as M from '../lang/matrix'
import { fmt, truthy, type Value } from '../lang/values'
import { type Kernel, type Reg, triangles } from './geometry'

export type TreeNode = {
  id: number; op: string; label: string; site: Span | null; mod: string
  color?: unknown; bbox: [number[], number[]] | null; children: TreeNode[]
}
export type PartOut = {
  name: string; color: unknown; positions: Float32Array; tri: Int32Array
  bbox: [number[], number[]] | null; volume: number; bodies: number
}
export type CheckOut = { label: string; pass: boolean; detail: string; site: Span }
export type EvalResult = {
  ok: boolean
  diags: Diag[]
  echo: string[]
  tree: TreeNode | null
  parts: PartOut[]
  ghosts: { mod: string; positions: Float32Array }[]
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
  return { id: n.id, op: n.op, label: n.label, site: n.site, mod: n.mod, color, bbox: n.bbox ?? null, children: n.children.map(serialize) }
}

function walk(n: Node, f: (n: Node) => void) { f(n); n.children.forEach(c => walk(c, f)) }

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

  // outputs: a `!` root wins; otherwise top-level part()s, plus everything else as `main`
  let forced: Node | null = null
  walk(root, n => { if (!forced && n.mod.includes('!')) forced = n })
  const outs: { name: string; color: unknown; solid: Manifold | null }[] = []
  if (forced) outs.push({ name: 'main', color: undefined, solid: kernel.worldSolid(forced) })
  else {
    const parts = root.children.filter(c => c.op === 'part' && !c.mod.includes('%'))
    for (const p of parts) outs.push({ name: p.args.name, color: p.args.color, solid: kernel.worldSolid(p) })
    if (!parts.length) outs.push({ name: 'main', color: undefined, solid: kernel.worldSolid(root) })
    else {
      const rest = root.children.filter(c => c.op !== 'part' && !c.mod.includes('%'))
        .map(c => kernel.worldSolid(c)).filter((m): m is Manifold => !!m)
      if (rest.length) {
        outs.push({ name: 'main', color: undefined, solid: kernel.w.Manifold.union(rest) })
        rest.forEach(m => m.delete())
      }
    }
  }

  const solids = new Map<string, Manifold>()
  const partsOut: PartOut[] = []
  let tris = 0
  for (const o of outs) {
    if (!o.solid) continue
    if (solids.has(o.name)) ev.warn(`two parts named "${o.name}"`, null)
    solids.set(o.name, o.solid)
    const { positions, tri } = triangles(o.solid, reg)
    tris += tri.length
    const pieces = o.solid.decompose()
    partsOut.push({ name: o.name, color: o.color, positions, tri, bbox: box(o.solid), volume: o.solid.volume(), bodies: pieces.length })
    pieces.forEach(p => p.delete())
  }

  const ghosts: EvalResult['ghosts'] = []
  walk(root, n => {
    if (!/[#%]/.test(n.mod)) return
    const s = kernel.worldSolid(n)
    if (!s) return
    ghosts.push({ mod: n.mod.includes('%') ? '%' : '#', positions: triangles(s, []).positions })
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
    gap: ([a, b], s) => part(a, s).minGap(part(b, s), 1000),
    overlap: ([a, b], s) => { const i = part(a, s).intersect(part(b, s)); const v = i.volume(); i.delete(); return v },
  }
  return ev.checks.map(c => {
    try {
      const pass = truthy(ev.expr(c.cond, c.scope))
      let detail = ''
      if (c.cond.type === 'binary' && ['<', '<=', '>', '>=', '==', '!='].includes(c.cond.op)) {
        const l = ev.expr(c.cond.left, c.scope), r = ev.expr(c.cond.right, c.scope)
        detail = `${ev.source(c.cond.left.span)} = ${fmt(l)}${pass ? '' : `, want ${c.cond.op} ${fmt(r)}`}`
      }
      return { label: c.label, pass, detail, site: c.site }
    } catch (e) {
      return { label: c.label, pass: false, detail: (e as Error).message, site: c.site }
    }
  })
}
