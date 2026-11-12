// One evaluation: source files → instance tree → geometry → meshes, checks, report.
// Shared by the browser worker and the Node tests.
import type { Manifold } from 'manifold-3d'
import type { Diag, Span } from '../lang/ast'
import { EvalError, Evaluator, type Node } from '../lang/eval'
import * as M from '../lang/matrix'
import { cmp, eq, fmt, truthy, type Value } from '../lang/values'
import { FINISHES } from '../analysis/materials'
import { massProperties } from '../analysis/mesh'
import { analysisMaterial, idOf, massCentre, massOf, type Masses } from '../analysis/bom'
import type { BomPart } from '../electronics/checks'
import { type Kernel, type Reg, Aborted, hashKey, triangles, type CancelCheck } from './geometry'

export type TreeNode = {
  id: number; op: string; label: string; site: Span | null; mod: string
  /** render finish id, on material() and part(.., material) nodes */
  color?: unknown; material?: string; bbox: [number[], number[]] | null; children: TreeNode[]
  /** on part() and vitamin() nodes: the part's path */
  part?: string
}
/** printed (part()), vitamin (vitamin(): bought, never exported), board (pcb(): a vitamin with a KiCad file) */
export type PartKind = 'printed' | 'vitamin' | 'board' | (string & {})
export type PartOut = {
  /** the part's path: enclosing part() names joined with "/", e.g. "head/shell" */
  name: string
  /** the enclosing part's path, for a part inside a part() */
  parent?: string
  kind: PartKind
  /** vitamin(id, source = ...) */
  source?: string
  /** vitamin(id, mass = g): grams each, over the catalog's mass_g */
  grams?: number
  /** instances merged into this part (part() in a for()), each one's assembled world matrix */
  count: number; transforms: number[][]
  /** material: the part's own finish, else its nearest material() or part() ancestor's;
   *  analysis: part(material = "petg") naming an analysis material rather than a finish; infill: part(infill = 0.3) */
  color: unknown; material?: string; analysis?: string; infill?: number
  /** a board: its file (a key of the evaluated files), outline area mm², thickness mm and components */
  board?: { file: string; area: number; thickness: number; parts: BomPart[] }
  /** assembled pose; `print` holds the print pose only when an at= moves the part */
  positions: Float32Array; tri: Int32Array
  print?: { positions: Float32Array; tri: Int32Array }
  /** bbox: print pose; volume and bodies: all instances, assembled. bodies is unset (undefined at
   *  runtime) when evaluate ran with bodies:false; the worker counts it on demand. */
  bbox: [number[], number[]] | null; volume: number; bodies: number
  /** centroid of all instances, assembled pose; null without volume */
  cog: number[] | null
}
/** parts: paths of the parts the condition queried */
export type CheckOut = { label: string; pass: boolean; detail: string; site: Span; parts: string[] }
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

// a vitamin is drawn as steel, not in the colour or finish of the part it sits in; its own color()s still win.
// A board is PCB green and not metal (pcb() colours board and parts itself).
export const VITAMIN = { color: FINISHES.steel.color, material: 'steel' }
export const BOARD = { color: '#2f6b3a', material: 'plastic' }
const isPart = (n: Node) => n.op === 'part' || n.op === 'vitamin'
const look = (n: Node) => (n.args.board ? BOARD : VITAMIN)

function serialize(n: Node, under?: string): TreeNode {
  const vit = n.op === 'vitamin'
  const color = n.op === 'color' || n.op === 'part' ? n.args.color : vit ? look(n).color : undefined
  const material = n.op === 'material' || n.op === 'part' ? n.args.material : vit ? look(n).material : undefined
  const part = isPart(n) ? (under ? `${under}/${n.args.name}` : n.args.name) : undefined
  return { id: n.id, op: n.op, label: n.label, site: n.site, mod: n.mod, color, material, bbox: n.bbox ?? null, children: n.children.map(c => serialize(c, part ?? under)), part }
}

function walk(n: Node, f: (n: Node) => void) { f(n); n.children.forEach(c => walk(c, f)) }
// background (%) children are not part of the model, so their part()s don't count
const subParts = (n: Node): boolean => n.children.some(c => !c.mod.includes('%') && hasPart(c))
const hasPart = (n: Node): boolean => isPart(n) || subParts(n)
// nodes whose geometry is just the union of their children, so a part() below can be split out
const PASS = new Set(['group', 'module', 'union', 'color', 'material', 'transform'])

/** options for evaluate(): lazy bodies and cooperative cancellation */
export type EvalOptions = {
  /** false: don't decompose every part for PartOut.bodies; count them on demand with the returned bodyCount() */
  bodies?: boolean
  /** cooperative cancellation: checked every 256 nodes, per part and per check; throws Aborted when true */
  isCancelled?: CancelCheck
}

export type EvalReturn = EvalResult & {
  nodes: Map<number, Node>
  /** bodies: false only: the part's disconnected bodies, decomposing (then caching) on first call */
  bodyCount?: (name: string) => number | undefined
  /** bodies: false only: free the part solids kept for bodyCount() */
  dispose?: () => void
}

/** masses: catalog mass_g by vitamin or board id, for mass() and cog() in checks (else a board is weighed from its outline, a vitamin not at all) */
export function evaluate(kernel: Kernel, files: Record<string, string>, entry: string, masses: Masses = {}, opts: EvalOptions = {}): EvalReturn {
  const it = evaluateSteps(kernel, files, entry, masses, opts)
  for (;;) { const r = it.next(); if (r.done) return r.value }
}

/** evaluate(), yielding to the event loop between parts (and checks) so a superseded evaluation
 *  stops within a frame instead of finishing work whose reply will be dropped. */
export async function evaluateAsync(kernel: Kernel, files: Record<string, string>, entry: string, masses: Masses = {}, opts: EvalOptions = {}): Promise<EvalReturn> {
  const it = evaluateSteps(kernel, files, entry, masses, opts)
  const cancelled = opts.isCancelled
  let t = performance.now()
  for (;;) {
    if (cancelled?.()) throw new Aborted()
    const r = it.next()
    if (r.done) return r.value
    if (cancelled && performance.now() - t >= 16) {
      await new Promise(res => setTimeout(res)) // a macrotask lets queued worker messages update isCancelled
      t = performance.now()
    }
  }
}

function* evaluateSteps(kernel: Kernel, files: Record<string, string>, entry: string, masses: Masses, opts: EvalOptions): Generator<void, EvalReturn> {
  const t0 = performance.now()
  const ev = new Evaluator(files)
  const root = ev.run(entry)
  const evalMs = performance.now() - t0
  const empty: Omit<EvalReturn, 'stats'> = { ok: false, diags: ev.diags, echo: ev.echo, tree: null, parts: [], ghosts: [], checks: [], nodes: new Map() }
  if (!root) return { ...empty, stats: { evalMs, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 } }
  const isCancelled = opts.isCancelled
  const cancelled = () => { if (isCancelled?.()) throw new Aborted() }
  cancelled()

  kernel.begin()
  kernel.build(root, isCancelled)
  const reg: Reg[] = []
  kernel.annotate(root, M.I4, reg)
  yield

  const nodes = new Map<number, Node>()
  walk(root, n => { cancelled(); nodes.set(n.id, n) })

  // outputs: a `!` root wins; otherwise part()s (found through union-like nodes), plus everything else as `main`.
  // A part's geometry is its own node (`whole`), or, around inner part()s, the union of its other children.
  type Out = Pick<PartOut, 'name' | 'parent' | 'kind' | 'source' | 'grams' | 'color' | 'material' | 'analysis' | 'infill' | 'board'> & { n?: Node; whole?: Node; own: Node[]; ghost?: boolean }
  let forced: Node | null = null
  walk(root, n => { cancelled(); if (!forced && n.mod.includes('!')) forced = n })
  const main: Out = { name: 'main', kind: 'printed', color: undefined, own: [] }
  const outs: Out[] = []
  if (forced) main.whole = forced
  else {
    const vitamin = (c: Node, parent?: string): Out => ({
      name: parent ? `${parent}/${c.args.name}` : c.args.name, parent, kind: c.args.board ? 'board' : 'vitamin',
      source: c.args.source, grams: c.args.mass, board: c.args.board, analysis: c.args.board ? 'pcb_fr4' : undefined, ...look(c), n: c, own: [],
    })
    // a board drawn as a % ghost (% pcb(file), the usual way to place one) is still bought: tracked,
    // queried and weighed, but drawn by its ghost only. Anywhere under a %, below a part or not.
    const ghostBoards = (n: Node, under: string | undefined, ghost: boolean) => {
      cancelled()
      if (ghost && n.op === 'vitamin' && n.args.board) return void outs.push({ ...vitamin(n, under), whole: n, ghost: true })
      const u = isPart(n) ? (under ? `${under}/${n.args.name}` : n.args.name) : under
      n.children.forEach(c => ghostBoards(c, u, ghost || c.mod.includes('%')))
    }
    const split = (n: Node, o: Out, material?: string) => {
      cancelled()
      for (const c of n.children) {
        if (c.mod.includes('%') || c.op === 'cut') continue
        if (isPart(c)) {
          const name = o === main ? c.args.name : `${o.name}/${c.args.name}`, parent = o === main ? undefined : o.name
          const p: Out = c.op === 'vitamin' ? vitamin(c, parent)
            : {
              name, parent, kind: 'printed', color: c.args.color, material: c.args.material ?? material, n: c, own: [],
              // part("head", material = "petg", infill = 0.3) { part("shell") … }: shell is PETG at 30 % unless it has a finish
              analysis: c.args.analysis ?? (c.args.material ?? material ? undefined : o.analysis), infill: c.args.infill ?? o.infill,
            }
          outs.push(p)
          if (subParts(c)) split(c, p, p.material)
          else p.whole = c
        } else if (!hasPart(c)) o.own.push(c)
        else if (PASS.has(c.op)) split(c, o, c.op === 'material' ? c.args.material : material)
        else { ev.warn(`part() inside ${c.op}() is merged into ${o.name}`, c.site); o.own.push(c) }
      }
    }
    split(root, main)
    if (!outs.length) main.whole = root // ghost boards don't count: main stays the whole model
    ghostBoards(root, undefined, false)
  }
  if (main.whole || main.own.length) outs.push(main)

  // cut_into(name) cutters, unioned by the part they cut (assembled pose); one under a % cuts nothing
  const names = [...new Set(outs.map(o => o.name))]
  const cutters = new Map<string, { ms: Manifold[]; keys: string[] }>()
  const findCuts = (n: Node) => {
    cancelled()
    if (n.mod.includes('%')) return
    if (n.op !== 'cut') return n.children.forEach(findCuts)
    const into = n.args.into as string, hits = names.includes(into) ? [into] : names.filter(k => k.endsWith(`/${into}`))
    if (hits.length !== 1) return ev.warn(`cut_into(${fmt(into)}): ${hits.length ? `ambiguous (${hits.join(', ')})` : 'no part by that name'}`, n.site)
    const prev = cutters.get(hits[0])
    cutters.set(hits[0], {
      ms: [...(prev?.ms ?? []), ...n.children.map(c => kernel.worldSolid(c)).filter((m): m is Manifold => !!m)],
      // a cut's own placement matters as much as its geometry: include both
      keys: [...(prev?.keys ?? []), ...n.children.map(c => hashKey(c.key, c.world))],
    })
  }
  if (!forced) findCuts(root)
  const cuts = new Map<string, Manifold>(), cutKeys = new Map<string, string>()
  for (const [k, c] of cutters) {
    cuts.set(k, kernel.w.Manifold.union(c.ms)); c.ms.forEach(m => m.delete())
    cutKeys.set(k, hashKey(c.keys))
  }

  // magnet(d, h, pole) calls (parts/magnets.scad) by part: where each sits and which way its N face points, assembled
  const magnets: Magnet[] = []
  const findMagnets = (n: Node, part: string) => {
    if (n.mod.includes('%')) return
    if (n.op === 'module' && n.label.startsWith('magnet(')) {
      const w = n.world ?? M.I4, k = (/"S"/.test(n.label) ? -1 : 1) / Math.hypot(w[8], w[9], w[10])
      magnets.push({ part, at: M.apply(w, [0, 0, 0]), n: [w[8] * k, w[9] * k, w[10] * k] })
    }
    n.children.forEach(c => findMagnets(c, part))
  }
  for (const o of outs) for (const n of o.whole ? [o.whole] : o.own) findMagnets(n, o.name)

  const solidOf = (o: Out, print: boolean): Manifold | null => {
    if (o.whole) return kernel.worldSolid(o.whole, print)
    const ms = o.own.map(c => kernel.worldSolid(c, print)).filter((m): m is Manifold => !!m)
    if (!ms.length) return null
    const u = kernel.w.Manifold.union(ms)
    ms.forEach(m => m.delete())
    return u
  }
  // same-named outputs (part() in a for(), or repeated) are one part: export writes a file per name
  // ponytail: a board both ghosted and placed under one path draws all its instances solid (the ghost one twice)
  // printed and bought stay apart under one name: a bought body is never exported, a printed one always is
  type Named = { o: Out; ghost: boolean; asm: Manifold[]; prn: Manifold[]; transforms: number[][]; keys: string[]; cuts: string[] }
  const named = new Map<string, Named>()
  for (const o of outs) {
    cancelled()
    let asm = solidOf(o, false)
    if (!asm && o.kind === 'printed') continue // a vitamin without a body is still bought
    const bought = o.kind !== 'printed', key = `${bought}:${o.name}`
    let g = named.get(key)
    if (!g) {
      if (named.has(`${!bought}:${o.name}`)) ev.warn(`part ${fmt(o.name)} is both printed and bought: queries see the first`, o.n?.site ?? null)
      named.set(key, (g = { o, ghost: true, asm: [], prn: [], transforms: [], keys: [], cuts: [] }))
    }
    g.ghost &&= !!o.ghost
    g.transforms.push([...(o.n?.world ?? M.I4)])
    // what the part's geometry is made of, for the bodies cache: node content keys + placed instances + cutters
    g.keys.push(o.whole ? (o.whole.key ?? '') : o.own.map(c => c.key ?? '').join('+'))
    const cut = !o.ghost && cuts.get(o.name)
    if (cut) g.cuts.push(cutKeys.get(o.name) ?? '')
    if (!asm) continue
    const moved = (o.whole ? [o.whole] : o.own).some(c => c.print !== c.world)
    let prn = (moved && solidOf(o, true)) || asm
    if (cut && prn !== asm) {
      // the cutters sit in the assembly: move them to a part placed by at=, cut it in print pose (what export
      // writes), and move that into the assembly, so both poses keep one triangle order (heatmaps index one by the other)
      const P = M.mul(o.n!.print!, M.invert(o.n!.world!)), cp = cut.transform(P as any), p = prn.subtract(cp)
      cp.delete(); prn.delete(); asm.delete()
      prn = p; asm = p.transform(M.invert(P) as any)
    } else if (cut) { const a = asm.subtract(cut); asm.delete(); asm = prn = a }
    g.asm.push(asm); g.prn.push(prn)
  }
  const solids = new Map<string, Manifold>(), prints = new Map<string, Manifold>()
  const partsOut: PartOut[] = []
  /** bodies left to count on demand, by part name (bodies:false only) */
  const deferred = new Map<string, Manifold>()
  /** part name → geometry fingerprint its body count belongs to */
  const bodyKeys = new Map<string, string>()
  let tris = 0
  const extra: Manifold[] = []
  for (const g of named.values()) {
    cancelled()
    const { o, ghost, asm: as, prn: ps, transforms } = g
    const { name, parent, kind, source, grams, color, material, analysis, infill, board } = o
    const meta = { name, parent, kind, source, grams, count: transforms.length, transforms, color, material, analysis, infill, board }
    if (!as.length) {
      if (!bodyKeys.has(name)) bodyKeys.set(name, hashKey(name, g.keys, g.transforms, g.cuts))
      partsOut.push({ ...meta, positions: new Float32Array(0), tri: new Int32Array(0), bbox: null, volume: 0, bodies: 0, cog: null })
      continue
    }
    // print pose first: its solids may be the assembled ones, which the assembled union frees
    const same = ps.every((m, i) => m === as[i])
    const prn = same ? null : ps.length === 1 ? ps[0] : kernel.w.Manifold.union(ps)
    if (prn && ps.length > 1) ps.forEach((m, i) => m !== as[i] && m.delete())
    const asm = as.length === 1 ? as[0] : kernel.w.Manifold.union(as)
    if (as.length > 1) as.forEach(m => m.delete())
    if (solids.has(name)) extra.push(asm, ...(prn ? [prn] : []))
    else { solids.set(name, asm); if (prn) prints.set(name, prn) }
    let { positions, tri } = triangles(asm, ghost ? [] : reg)
    // volume and bodies from the assembly: print pose drops at=, so repeats placed by it would coincide
    const volume = asm.volume(), cog = volume > 0 ? massProperties(positions, 1).centre : null
    if (ghost) { positions = new Float32Array(0); tri = new Int32Array(0) } // the ghost draws it
    tris += tri.length
    const bk = hashKey(name, g.keys, g.transforms, g.cuts)
    if (!bodyKeys.has(name)) bodyKeys.set(name, bk)
    const hit = kernel.bodyCache.get(name)
    let bodies = hit && hit.key === bk ? hit.n : undefined // a cached count is free even in lazy mode
    if (bodies === undefined && opts.bodies !== false) bodies = kernel.countBodies(name, bk, asm)
    if (bodies === undefined && !deferred.has(name)) deferred.set(name, asm)
    partsOut.push({
      ...meta, positions, tri, print: prn && !ghost ? triangles(prn, reg, true) : undefined, bbox: box(prn ?? asm), volume, bodies: bodies as number, cog,
    })
  }
  const ghosts: EvalResult['ghosts'] = []
  walk(root, n => {
    cancelled()
    if (!/[#%]/.test(n.mod)) return
    const s = kernel.worldSolid(n)
    if (!s) return
    // `%translate(..) star_led()` marks the translate: name the ghost after what it draws
    let shown = n
    while (shown.children.length === 1 && /^(translate|rotate|scale|mirror|multmatrix|color|material|group|union)\b/.test(shown.label)) shown = shown.children[0]
    ghosts.push({ mod: n.mod.includes('%') ? '%' : '#', positions: triangles(s, []).positions, label: shown.label })
    s.delete()
  })

  cuts.forEach(m => m.delete())
  yield
  /** a part's body count, by name, through the kernel's cache */
  const bodiesOf = (name: string): number => {
    const m = deferred.get(name) ?? solids.get(name) ?? null
    const n = kernel.countBodies(name, bodyKeys.get(name) ?? '', m)
    if (m && deferred.get(name) === m) {
      // a check consumed the deferred solid: free it and keep cleanup from deleting it twice
      deferred.delete(name)
      if (solids.get(name) === m) solids.delete(name)
      m.delete()
    }
    return n
  }
  const checks = runChecks(ev, solids, prints, partsOut, masses, magnets, bodiesOf, isCancelled)
  const geomMs = performance.now() - t0 - evalMs
  // parts left for bodies(): keep their assembly alive, free everything else
  if (opts.bodies === false) for (const [name, m] of deferred) if (solids.get(name) === m) solids.delete(name)
  solids.forEach(m => m.delete())
  prints.forEach(m => m.delete())
  extra.forEach(m => m.delete())
  kernel.sweep()

  const bodyCount = opts.bodies === false
    ? (name: string): number | undefined => {
        const k = bodyKeys.get(name)
        if (k === undefined) return undefined
        const m = deferred.get(name) ?? null
        const n = kernel.countBodies(name, k, m)
        if (m) { deferred.delete(name); m.delete() }
        return n
      }
    : undefined
  const dispose = opts.bodies === false ? () => { deferred.forEach(m => m.delete()); deferred.clear() } : undefined

  return {
    ok: true,
    diags: [...ev.diags, ...kernel.diags],
    echo: ev.echo,
    tree: serialize(root),
    parts: partsOut,
    ghosts,
    checks,
    nodes,
    bodyCount,
    dispose,
    stats: { evalMs, geomMs, nodes: nodes.size, hits: kernel.hits, misses: kernel.misses, tris },
  }
}

type Magnet = { part: string; at: number[]; n: number[] }

/** interference() ignores intersections below this, mm³: parts that only touch */
export const INTERFERENCE_TOL = 0.001

/** check() conditions run after geometry exists, with the part query functions enabled. Per-part
 *  bbox() and size() see the print pose; volume(), bodies() and ones comparing parts (and mass/cog) see
 *  the assembled pose, where repeats placed by at= don't coincide. A name is a
 *  part's path or, when unique, its last segments ("lid" for "box/lid").
 *  mass(name?) g and cog(name?) [x, y, z]: the whole model, or a part with everything under it; printed
 *  parts by volume × density × infill, vitamins and boards by vitamin(mass =) or `masses` (catalog mass_g);
 *  a vitamin with neither is left out (unweighed).
 *  interference(a?, b?): [[a, b, mm³], …], every pair of parts (or those with a, or a and b) whose
 *  solids intersect by more than INTERFERENCE_TOL; [] when nothing collides.
 *  magnets_attract(a, b): each magnet() in a (with everything under it) meets the nearest one in b;
 *  true when every such pair attracts, i.e. both point their N faces the same way (N meets S). */
function runChecks(ev: Evaluator, solids: Map<string, Manifold>, prints: Map<string, Manifold>, parts: PartOut[], masses: Masses, magnets: Magnet[], bodiesOf: (name: string) => number, isCancelled?: CancelCheck): CheckOut[] {
  let used = new Set<string>()
  const find = (names: string[], v: Value, span: Span) => {
    if (typeof v === 'string') {
      const hits = names.includes(v) ? [v] : names.filter(k => k.endsWith(`/${v}`))
      if (hits.length > 1) throw new EvalError(`part name ${fmt(v)} is ambiguous (${hits.join(', ')})`, span)
      if (hits.length) { used.add(hits[0]); return hits[0] }
    }
    throw new EvalError(`no part named ${fmt(v)} (parts: ${names.join(', ') || 'none'})`, span)
  }
  const path = (v: Value, span: Span) => find([...solids.keys()], v, span)
  const asm = (v: Value, s: Span) => solids.get(path(v, s))!
  const part = (v: Value, s: Span) => { const p = path(v, s); return prints.get(p) ?? solids.get(p)! }
  // a sub-assembly ("head") weighs everything under it, even without geometry of its own
  const assemblies = [...new Set(parts.flatMap(p => p.name.split('/').map((_, i, a) => a.slice(0, i + 1).join('/'))))]
  const grams = (p: PartOut) => massOf(p, analysisMaterial(p), masses[idOf(p)])
  const under = (args: Value[], s: Span) => {
    if (!args.length) return massCentre(parts, grams)
    const at = find(assemblies, args[0], s)
    return massCentre(parts.filter(p => p.name === at || p.name.startsWith(`${at}/`)), grams)
  }
  const magnetsIn = (v: Value, s: Span) => {
    const at = find(assemblies, v, s), ms = magnets.filter(m => m.part === at || m.part.startsWith(`${at}/`))
    if (!ms.length) throw new EvalError(`no magnet() in ${fmt(v)}`, s)
    return ms
  }
  ev.queries = {
    bbox: ([a], s) => box(part(a, s)) ?? undefined,
    size: ([a], s) => { const b = box(part(a, s)); return b ? [0, 1, 2].map(i => b[1][i] - b[0][i]) : undefined },
    // the same in either pose, but repeats placed by at= coincide in print pose
    volume: ([a], s) => asm(a, s).volume(),
    bodies: ([a], s) => bodiesOf(path(a, s)),
    gap: ([a, b], s) => gap(asm(a, s), asm(b, s)),
    overlap: ([a, b], s) => { const i = asm(a, s).intersect(asm(b, s)); const v = i.volume(); i.delete(); return v },
    magnets_attract: ([a, b], s) => {
      const A = magnetsIn(a, s), B = magnetsIn(b, s)
      const d = (p: number[], q: number[]) => Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2])
      return A.every(m => {
        const o = B.reduce((x, y) => (d(m.at, y.at) < d(m.at, x.at) ? y : x))
        return m.n[0] * o.n[0] + m.n[1] * o.n[1] + m.n[2] * o.n[2] > 0
      })
    },
    mass: (args, s) => under(args, s).mass,
    cog: (args, s) => under(args, s).cog ?? undefined,
    interference: (args, s) => {
      const [a, b] = args.slice(0, 2).map(v => path(v, s))
      // ponytail: every pair, bbox-culled; a model with hundreds of parts wants a sweep over sorted boxes
      const names = [...solids.keys()], out: Value[] = []
      for (let i = 0; i < names.length; i++) for (let j = i + 1; j < names.length; j++) {
        const x = names[i], y = names[j]
        if (a && x !== a && y !== a) continue
        if (b && x !== b && y !== b) continue
        const p = solids.get(x)!, q = solids.get(y)!, P = p.boundingBox(), Q = q.boundingBox()
        if ([0, 1, 2].some(k => P.min[k] >= Q.max[k] || Q.min[k] >= P.max[k])) continue
        const c = p.intersect(q), v = c.volume()
        c.delete()
        if (v > INTERFERENCE_TOL) out.push([x, y, v])
      }
      return out
    },
  }
  return ev.checks.map(c => {
    if (isCancelled?.()) throw new Aborted()
    used = new Set()
    const done = (o: Omit<CheckOut, 'parts'>) => ({ ...o, parts: [...used] })
    try {
      const e = c.cond
      let pass: boolean, detail = ''
      if (e.type === 'binary' && ['<', '<=', '>', '>=', '==', '!='].includes(e.op)) {
        // evaluate the operands once: they are often geometry queries
        const l = ev.expr(e.left, c.scope), r = ev.expr(e.right, c.scope)
        pass = truthy(e.op === '==' ? eq(l, r) : e.op === '!=' ? !eq(l, r) : cmp(e.op, l, r))
        detail = `${ev.source(e.left.span)} = ${fmt(l)}${pass ? '' : `, want ${e.op} ${fmt(r)}`}`
      } else pass = truthy(ev.expr(e, c.scope))
      return done({ label: c.label, pass, detail, site: c.site })
    } catch (e) {
      return done({ label: c.label, pass: false, detail: (e as Error).message, site: c.site })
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
