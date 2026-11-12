// Board checks on a parsed KiCad board: DRC-lite (widths, clearances, rings, edge, holes),
// connectivity (unrouted nets, as ratsnest lines), trace current capacity (IPC-2221) and a BOM.
// All geometry is board coordinates (mm, Y-up). Copper is modelled as cores (a point, a polyline
// or a filled polygon) grown by a radius, which covers discs, capsules and rounded rectangles exactly.
import type { Board, Pad, Vec2, Via } from '../lang/kicad'


export type Rules = {
  /** narrowest track, mm */
  minTrack: number
  /** copper to copper of different nets, mm */
  minClearance: number
  /** (pad or via size − drill) / 2, mm */
  minAnnular: number
  minDrill: number
  /** copper to the board outline (and cutouts), mm */
  edgeClearance: number
  /** drill edge to drill edge, mm */
  holeToHole: number
}
/** drc() also takes a hole (one with no copper of its own) to copper distance, mm; kept out of
 *  Rules (whose every key the rules editor lists) until that editor has a field for it */
type DrcRules = Rules & { holeClearance: number }
/** A typical low-cost fab's standard 2-layer process. */
export const DEFAULT_RULES: Rules = { minTrack: 0.127, minClearance: 0.127, minAnnular: 0.13, minDrill: 0.3, edgeClearance: 0.3, holeToHole: 0.5 }

export type Violation = {
  rule: 'track' | 'clearance' | 'short' | 'annular' | 'drill' | 'edge' | 'hole' | 'unrouted'
  severity: 'error' | 'warning'
  message: string
  /** where to look, board coordinates */
  at: Vec2
  layer?: string
  nets?: string[]
  refs?: string[]
}

// --- geometry -------------------------------------------------------------------------------------

/** A core grown by r: one point (disc), a polyline (capsule chain) or a closed polygon (filled). */
type Shape = { pts: Vec2[]; closed: boolean; r: number }
type Box = [number, number, number, number]

// numbers from the file are rounded to 1 nm-ish; this keeps exact-limit spacings from failing
const EPS = 1e-6
const dist = (a: Vec2, b: Vec2) => Math.hypot(a[0] - b[0], a[1] - b[1])
const mid = (a: Vec2, b: Vec2): Vec2 => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2]
const cross = (o: Vec2, a: Vec2, b: Vec2) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
const rotate = ([x, y]: Vec2, deg: number): Vec2 => {
  const a = (deg * Math.PI) / 180, c = Math.cos(a), s = Math.sin(a)
  return [x * c - y * s, x * s + y * c]
}

/** Closest point to p on segment ab. */
function foot(p: Vec2, a: Vec2, b: Vec2): Vec2 {
  const dx = b[0] - a[0], dy = b[1] - a[1], l = dx * dx + dy * dy
  const t = l ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l)) : 0
  return [a[0] + t * dx, a[1] + t * dy]
}
const ptSeg = (p: Vec2, a: Vec2, b: Vec2) => dist(p, foot(p, a, b))
const crosses = (a: Vec2, b: Vec2, c: Vec2, d: Vec2) => {
  const d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
  return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
}
function segSeg(a: Vec2, b: Vec2, c: Vec2, d: Vec2) {
  if (crosses(a, b, c, d)) return 0
  return Math.min(ptSeg(a, c, d), ptSeg(b, c, d), ptSeg(c, a, b), ptSeg(d, a, b))
}
/** Even-odd point in polygon (works for KiCad's fractured fills, whose holes are joined by slits). */
function inside(p: Vec2, poly: Vec2[]) {
  let inn = false
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const a = poly[i], b = poly[j]
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < ((b[0] - a[0]) * (p[1] - a[1])) / (b[1] - a[1]) + a[0]) inn = !inn
  }
  return inn
}
// an open core of one point is a single degenerate edge; a polygon closes back to its start
const edgeCount = (s: Shape) => (s.closed ? s.pts.length : Math.max(1, s.pts.length - 1))

const segBox = (p: Vec2, q: Vec2): Box => [Math.min(p[0], q[0]), Math.min(p[1], q[1]), Math.max(p[0], q[0]), Math.max(p[1], q[1])]
// a zone fill's edges, indexed once per (immutable, cached) fill: a pad in one of its clearance
// holes then meets only the few edges nearby instead of all of them
const edgeIndex = new WeakMap<Vec2[], Grid<{ box: Box; i: number }>>()
function edgesOf(P: Vec2[]) {
  let g = edgeIndex.get(P)
  if (!g) {
    const es = P.map((p, i) => ({ box: segBox(p, P[(i + 1) % P.length]), i }))
    edgeIndex.set(P, (g = grid(es)))
    es.forEach(g.add)
  }
  return g
}

/** Edge-to-edge distance between two shapes; ≤ 0 when they touch or overlap. Anything at or past
 *  `limit` may come back as Infinity: callers only ask whether a pair is closer than a rule. */
function gap(a: Shape, b: Shape, limit = Infinity): number {
  const r = a.r + b.r
  if ((a.closed && inside(b.pts[0], a.pts)) || (b.closed && inside(a.pts[0], b.pts))) return -r
  const A = a.pts, B = b.pts, na = edgeCount(a), nb = edgeCount(b)
  let d = Infinity
  const ia = a.closed && na > 64, ib = b.closed && nb > 64, big = ia && (!ib || na >= nb) ? a : ib ? b : undefined
  if (big && limit < Infinity) {
    const P = big.pts, s = big === a ? b : a, S = s.pts, g = edgesOf(P), m = limit + r
    for (let j = 0; j < edgeCount(s); j++) {
      const c = S[j], e = S[(j + 1) % S.length]
      g.near(segBox(c, e), m, ({ i }) => { d = Math.min(d, segSeg(P[i], P[(i + 1) % P.length], c, e)) })
      if (d - r <= EPS) return d - r
    }
    return d - r
  }
  for (let i = 0; i < na; i++) {
    const p = A[i], q = A[(i + 1) % A.length]
    for (let j = 0; j < nb; j++) {
      d = Math.min(d, segSeg(p, q, B[j], B[(j + 1) % B.length]))
      if (d - r <= EPS) return d - r
    }
  }
  return d - r
}

/** Where two shapes come closest (midway between their cores), for pointing at a violation. */
function where(a: Shape, b: Shape): Vec2 {
  if (a.closed && inside(b.pts[0], a.pts)) return b.pts[0]
  if (b.closed && inside(a.pts[0], b.pts)) return a.pts[0]
  let best = Infinity, at = a.pts[0]
  for (let i = 0; i < edgeCount(a); i++) {
    const p = a.pts[i], q = a.pts[(i + 1) % a.pts.length]
    for (let j = 0; j < edgeCount(b); j++) {
      const s = b.pts[j], t = b.pts[(j + 1) % b.pts.length]
      if (crosses(p, q, s, t)) {
        const u = cross(s, t, p) / (cross(s, t, p) - cross(s, t, q))
        return [p[0] + u * (q[0] - p[0]), p[1] + u * (q[1] - p[1])]
      }
      for (const [x, y, z] of [[p, s, t], [q, s, t], [s, p, q], [t, p, q]]) {
        const f = foot(x, y, z), d = dist(x, f)
        if (d < best) { best = d; at = mid(x, f) }
      }
    }
  }
  return at
}

function boxOf(s: Shape): Box {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
  for (const [x, y] of s.pts) { x0 = Math.min(x0, x); y0 = Math.min(y0, y); x1 = Math.max(x1, x); y1 = Math.max(y1, y) }
  return [x0 - s.r, y0 - s.r, x1 + s.r, y1 + s.r]
}
const near = (a: Box, b: Box, m: number) => a[0] - m <= b[2] && b[0] - m <= a[2] && a[1] - m <= b[3] && b[1] - m <= a[3]

/** Points along an arc through a, m, b (three-point form), chords within 2 µm of the true arc. */
function arcPts(a: Vec2, m: Vec2, b: Vec2): Vec2[] {
  const d = 2 * (a[0] * (m[1] - b[1]) + m[0] * (b[1] - a[1]) + b[0] * (a[1] - m[1]))
  if (Math.abs(d) < 1e-12) return [a, b] // collinear: a straight track
  const sq = (p: Vec2) => p[0] * p[0] + p[1] * p[1]
  const cx = (sq(a) * (m[1] - b[1]) + sq(m) * (b[1] - a[1]) + sq(b) * (a[1] - m[1])) / d
  const cy = (sq(a) * (b[0] - m[0]) + sq(m) * (a[0] - b[0]) + sq(b) * (m[0] - a[0])) / d
  const r = Math.hypot(a[0] - cx, a[1] - cy), ang = (p: Vec2) => Math.atan2(p[1] - cy, p[0] - cx)
  const norm = (t: number) => ((t % (2 * Math.PI)) + 2 * Math.PI) % (2 * Math.PI)
  const t0 = ang(a), t1 = ang(b), tm = ang(m)
  const sweep = norm(tm - t0) < norm(t1 - t0) ? norm(t1 - t0) : -norm(t0 - t1)
  const step = 2 * Math.acos(Math.max(-1, 1 - 0.002 / r))
  const n = Math.min(512, Math.max(2, Math.ceil(Math.abs(sweep) / step)))
  const out: Vec2[] = [a]
  for (let i = 1; i < n; i++) { const t = t0 + (sweep * i) / n; out.push([cx + r * Math.cos(t), cy + r * Math.sin(t)]) }
  out.push(b)
  return out
}

function padShape(p: Pad): Shape {
  const [w, h] = p.size, place = (x: number, y: number): Vec2 => { const v = rotate([x, y], p.rot); return [p.at[0] + v[0], p.at[1] + v[1]] }
  if (p.shape === 'circle') return { pts: [p.at], closed: false, r: w / 2 }
  if (p.shape === 'oval') {
    const l = Math.abs(w - h) / 2
    return { pts: w >= h ? [place(-l, 0), place(l, 0)] : [place(0, -l), place(0, l)], closed: false, r: Math.min(w, h) / 2 }
  }
  if (p.shape === 'trapezoid' && p.delta) {
    // KiCad's corners (PAD::BuildEffectiveShapes), its frame being Y-down: y negated here
    const hx = w / 2, hy = h / 2, dx = p.delta[0] / 2, dy = p.delta[1] / 2
    return { pts: [place(-hx - dy, -(hy + dx)), place(hx + dy, -(hy - dx)), place(hx - dy, -(-hy + dx)), place(-hx + dy, -(-hy - dx))], closed: true, r: 0 }
  }
  // rect, roundrect (a smaller rect grown by the corner radius); custom is its box (the parser's
  // anchor plus primitives), which over-reports clearance near an L-shaped pad but never misses copper
  const r = p.shape === 'roundrect' ? Math.max(0, Math.min(0.5, p.roundness ?? 0.25)) * Math.min(w, h) : 0
  const x = w / 2 - r, y = h / 2 - r
  return { pts: [place(-x, -y), place(x, -y), place(x, y), place(-x, y)], closed: true, r }
}
/** A drill as a disc or, for a slot, a capsule in the pad's frame. */
function drillShape(at: Vec2, rot: number, d: number, slot?: Vec2): Shape {
  if (!slot || slot[0] === slot[1]) return { pts: [at], closed: false, r: (slot?.[0] ?? d) / 2 }
  const l = Math.abs(slot[0] - slot[1]) / 2, v = rotate(slot[0] > slot[1] ? [l, 0] : [0, l], rot)
  return { pts: [[at[0] - v[0], at[1] - v[1]], [at[0] + v[0], at[1] + v[1]]], closed: false, r: Math.min(...slot) / 2 }
}

/** Calls f(item) for every item of a uniform grid whose box comes within m of `box`. */
type Grid<T> = { add: (it: T) => void; near: (box: Box, m: number, f: (it: T) => void) => void }
function grid<T extends { box: Box }>(items: T[]): Grid<T> {
  // cell ≈ the median item: dense areas stay cheap, a few board-sized zones just span many cells
  const ext = items.map(it => Math.max(it.box[2] - it.box[0], it.box[3] - it.box[1])).sort((a, b) => a - b)
  const cell = Math.max(0.5, ext[ext.length >> 1] ?? 1)
  const cells = new Map<number, T[]>()
  const span = (b: Box, m: number, f: (k: number) => void) => {
    const x1 = Math.floor((b[2] + m) / cell), y0 = Math.floor((b[1] - m) / cell), y1 = Math.floor((b[3] + m) / cell)
    for (let x = Math.floor((b[0] - m) / cell); x <= x1; x++) for (let y = y0; y <= y1; y++) f(x * 1048576 + y)
  }
  return {
    add: it => span(it.box, 0, k => { const c = cells.get(k); if (c) c.push(it); else cells.set(k, [it]) }),
    near: (box, m, f) => {
      const seen = new Set<T>()
      span(box, m, k => { for (const it of cells.get(k) ?? []) if (!seen.has(it)) { seen.add(it); if (near(it.box, box, m)) f(it) } })
    },
  }
}
/** Calls f once for every two items whose boxes come within m. */
function pairs<T extends { box: Box }>(items: T[], m: number, f: (a: T, b: T) => void) {
  const g = grid(items)
  for (const it of items) { g.near(it.box, m, o => f(o, it)); g.add(it) }
}
const group = <T>(xs: T[], key: (x: T) => string) => {
  const out = new Map<string, T[]>()
  for (const x of xs) { const k = key(x), l = out.get(k); if (l) l.push(x); else out.set(k, [x]) }
  return out
}

// --- the board's copper -----------------------------------------------------------------------------

/** One copper object (a pad, track, via, zone fill island or copper graphic), which may sit on several layers. */
type Src = {
  kind: 'pad' | 'track' | 'via' | 'zone' | 'shape'
  net: string
  /** what clashes: the net, or for unconnected copper something only it (or its pad) has */
  key: string
  /** "U1.2", "track", "via", "zone" */
  label: string
  ref?: string
  pin?: string
  /** where a ratsnest line may start: pad and via centres, track ends */
  anchors: Vec2[]
  /** a castellated pad sits on the board edge by design */
  castellated?: boolean
}
type Item = { shape: Shape; box: Box; layer: string; src: number }

const isCu = (l: string) => l.endsWith('.Cu')
const cuOf = (b: Board) => (b.copperLayers.length ? b.copperLayers : ['F.Cu', 'B.Cu'])
/** A non-plated pad has copper only where it is bigger than its hole along some axis of its frame. */
function npthCopper(p: Pad) {
  const [sx, sy] = p.drill?.slot ?? [p.drill?.d ?? 0, p.drill?.d ?? 0], w = p.shape === 'circle' ? [p.size[0], p.size[0]] : p.size
  return w[0] > sx + EPS || w[1] > sy + EPS
}
function copper(b: Board) {
  const cu = cuOf(b)
  const srcs: Src[] = [], items: Item[] = []
  const put = (i: number, shape: Shape, layers: string[]) => {
    const box = boxOf(shape)
    for (const layer of new Set(layers)) items.push({ shape, box, layer, src: i })
  }
  const add = (s: Omit<Src, 'key'>, shape: Shape | null, layers: string[]) => {
    const i = srcs.length
    srcs.push({ ...s, key: s.net || (s.kind === 'pad' && s.pin ? `\0${s.ref}.${s.pin}` : `\0#${i}`) })
    if (shape) put(i, shape, layers)
    return i
  }
  // remove_unused_layers: flashed only where something of its net connects (and on the outer
  // layers with keep_end_layers); elsewhere just the hole, decided once all other copper is in
  const later: { i: number; net: string; shape: Shape; hole: Shape; layers: string[]; keep: string[] }[] = []
  for (const p of b.pads as Pad[]) {
    // a plain mechanical hole (pad no bigger than its drill) has no copper
    if (p.kind === 'np_thru_hole' && !npthCopper(p)) continue
    const layers = p.kind === 'thru_hole' ? cu : p.layers.filter(isCu)
    const s = { kind: 'pad', net: p.net, label: p.number ? `${p.ref}.${p.number}` : p.ref, ref: p.ref, pin: p.number, anchors: [p.at] as Vec2[], castellated: p.castellated } as const
    if (p.kind === 'thru_hole' && p.removeUnused && p.drill) {
      const hole = drillShape(p.drill.at ?? p.at, p.rot, p.drill.d, p.drill.slot)
      later.push({ i: add(s, null, []), net: p.net, shape: padShape(p), hole, layers, keep: p.keepEnds ? [layers[0], layers[layers.length - 1]] : [] })
    } else add(s, padShape(p), layers)
  }
  for (const t of b.tracks) {
    add({ kind: 'track', net: t.net, label: 'track', anchors: [t.start, t.end] }, { pts: t.mid ? arcPts(t.start, t.mid, t.end) : [t.start, t.end], closed: false, r: t.width / 2 }, [t.layer])
  }
  for (const v of b.vias as Via[]) {
    const s = { kind: 'via', net: v.net, label: 'via', anchors: [v.at] as Vec2[] } as const, shape: Shape = { pts: [v.at], closed: false, r: v.size / 2 }, layers = span(cu, v.layers)
    if (v.removeUnused) later.push({ i: add(s, null, []), net: v.net, shape, hole: drillShape(v.at, 0, v.drill), layers, keep: v.keepEnds ? [layers[0], layers[layers.length - 1]] : [] })
    else add(s, shape, layers)
  }
  for (const z of b.zones) {
    if (z.keepout) continue
    for (const f of z.filled) if (f.points.length >= 3) add({ kind: 'zone', net: z.net, label: 'zone', anchors: [] }, { pts: f.points, closed: true, r: 0 }, [f.layer])
  }
  // copper graphics (KiCad 7+ gr_poly / gr_rect … on a copper layer, with or without a net)
  for (const g of b.graphics) {
    if (!isCu(g.layer) || !g.points.length) continue
    // a closed Shape is a filled polygon, so an unfilled outline is an open ring of capsules
    const shape: Shape = g.closed && g.fill && g.points.length >= 3
      ? { pts: g.points, closed: true, r: g.width / 2 }
      : { pts: g.closed ? [...g.points, g.points[0]] : g.points, closed: false, r: g.width / 2 }
    add({ kind: 'shape', net: g.net ?? '', label: 'copper shape', ref: g.ref, anchors: [] }, shape, [g.layer])
  }
  if (later.length) {
    const cg = grid(items)
    items.forEach(cg.add)
    for (const x of later) {
      const on = new Set(x.keep)
      if (x.net) cg.near(boxOf(x.shape), 0, it => {
        if (srcs[it.src].net === x.net && x.layers.includes(it.layer) && !on.has(it.layer) && gap(x.shape, it.shape, EPS) <= EPS) on.add(it.layer)
      })
      put(x.i, x.shape, x.layers.filter(l => on.has(l)))
      put(x.i, x.hole, x.layers.filter(l => !on.has(l)))
    }
  }
  return { cu, srcs, items }
}
/** The copper layers a via joins, top to bottom; its two named layers if the stackup doesn't list them. */
function span(cu: string[], [a, b]: [string, string]) {
  const i = cu.indexOf(a), j = cu.indexOf(b)
  return i < 0 || j < 0 ? [a, b] : cu.slice(Math.min(i, j), Math.max(i, j) + 1)
}

// drc() and connect() both need the same copper objects, on the same (immutable, cached) board
const copperCache = new WeakMap<Board, ReturnType<typeof copper>>()
function copperOf(b: Board) {
  let c = copperCache.get(b)
  if (!c) copperCache.set(b, (c = copper(b)))
  return c
}

// --- DRC ------------------------------------------------------------------------------------------

/** 0.1 → "0.10", 0.127 → "0.127" */
const mm = (v: number) => v.toFixed(3).replace(/0$/, '')
const netName = (n: string) => n || 'no net'

/** The rules a board file states (KiCad 5 setup, net classes), as Rules fields; the rest left out. */
export function boardRules(b: Board): Partial<Rules> {
  const r = b.rules, out: Partial<Rules> = {}
  const set = (k: keyof Rules, v: number | undefined) => { if (v && v > 0) out[k] = v }
  set('minTrack', r.minTrack); set('minClearance', r.minClearance); set('minDrill', r.minDrill)
  set('minAnnular', r.minAnnular); set('edgeClearance', r.copperEdge); set('holeToHole', r.holeToHole)
  return out
}

export function drc(b: Board, rules: Partial<DrcRules> = {}): Violation[] {
  // 0.25: KiCad's default hole_clearance
  const r: DrcRules = { ...DEFAULT_RULES, holeClearance: 0.25, ...Object.fromEntries(Object.entries(rules).filter(([, v]) => typeof v === 'number' && Number.isFinite(v))) }
  const out: Violation[] = []
  const v = (x: Omit<Violation, 'severity'>) => out.push({ severity: 'error', ...x })
  const nets = (...n: string[]) => [...new Set(n.filter(Boolean))]

  for (const t of b.tracks) if (t.width < r.minTrack - EPS) {
    v({ rule: 'track', message: `${mm(t.width)} mm track on ${t.layer} (${netName(t.net)}) is narrower than ${mm(r.minTrack)} mm`, at: t.mid ?? mid(t.start, t.end), layer: t.layer, nets: nets(t.net) })
  }

  // clearance and shorts: the closest approach of each pair of copper objects on any shared layer
  const { cu, srcs, items } = copperOf(b)
  const worst = new Map<string, { g: number; a: Item; b: Item }>()
  for (const list of group(items, it => it.layer).values()) pairs(list, r.minClearance, (x, y) => {
    const sx = srcs[x.src], sy = srcs[y.src]
    if (x.src === y.src || sx.key === sy.key) return
    // a footprint's own net-less copper drawing is part of the part (a pad extension, a net tie)
    if (sx.ref && sx.ref === sy.ref && ((sx.kind === 'shape' && !sx.net) || (sy.kind === 'shape' && !sy.net))) return
    const g = gap(x.shape, y.shape, r.minClearance)
    if (g >= r.minClearance - EPS) return
    const k = x.src < y.src ? `${x.src} ${y.src}` : `${y.src} ${x.src}`, w = worst.get(k)
    if (!w || g < w.g) worst.set(k, { g, a: x, b: y })
  })
  for (const { g, a, b: c } of worst.values()) {
    const sa = srcs[a.src], sb = srcs[c.src], what = `${netName(sa.net)} (${sa.label}) and ${netName(sb.net)} (${sb.label})`
    v({
      rule: g <= EPS ? 'short' : 'clearance',
      message: g <= EPS ? `Short between ${what} on ${a.layer}` : `${mm(g)} mm between ${what} on ${a.layer} (min ${mm(r.minClearance)} mm)`,
      at: where(a.shape, c.shape), layer: a.layer, nets: nets(sa.net, sb.net), refs: nets(sa.ref ?? '', sb.ref ?? ''),
    })
  }

  // annular rings
  for (const x of b.vias) if ((x.size - x.drill) / 2 < r.minAnnular - EPS) {
    v({ rule: 'annular', message: `Annular ring ${mm((x.size - x.drill) / 2)} mm on a via (${netName(x.net)}) (min ${mm(r.minAnnular)} mm)`, at: x.at, nets: nets(x.net) })
  }
  for (const p of b.pads) if (p.kind === 'thru_hole' && p.drill) {
    const [sx, sy] = p.drill.slot ?? [p.drill.d, p.drill.d], w = p.shape === 'circle' ? [p.size[0], p.size[0]] : p.size
    // a drill offset eats into the ring on one side; measured in the pad's frame
    const off = p.drill.at ? rotate([p.drill.at[0] - p.at[0], p.drill.at[1] - p.at[1]], -p.rot) : [0, 0], ox = Math.abs(off[0]), oy = Math.abs(off[1])
    const ring = p.shape === 'circle' && !p.drill.slot ? (w[0] - sx) / 2 - Math.hypot(ox, oy) : Math.min(w[0] - sx - 2 * ox, w[1] - sy - 2 * oy) / 2
    if (ring < r.minAnnular - EPS) v({ rule: 'annular', message: `Annular ring ${mm(ring)} mm on pad ${p.ref}.${p.number} (min ${mm(r.minAnnular)} mm)`, at: p.drill.at ?? p.at, nets: nets(p.net), refs: [p.ref] })
  }

  // holes: pad drills, vias, then the board's own list (which repeats pad drills) where no pad drilled
  type H = { shape: Shape; box: Box; at: Vec2; d: number; label: string; net: string; ref?: string; bare: boolean; span?: string[] }
  const holes: H[] = [], drilled = new Set<string>(), keyOf = (at: Vec2) => `${Math.round(at[0] * 1000)},${Math.round(at[1] * 1000)}`
  // bare: no copper of its own around it, so nothing else keeps copper away from its wall
  const hole = (at: Vec2, shape: Shape, d: number, label: string, bare: boolean, net = '', ref?: string, span?: string[]) =>
    holes.push({ shape, box: boxOf(shape), at, d, label, net, ref, bare, span })
  for (const p of b.pads) if (p.drill && (p.kind === 'thru_hole' || p.kind === 'np_thru_hole')) {
    const at = p.drill.at ?? p.at // a drill (offset) moves the hole off the copper's centre
    drilled.add(keyOf(at))
    hole(at, drillShape(at, p.rot, p.drill.d, p.drill.slot), p.drill.slot ? Math.min(...p.drill.slot) : p.drill.d, `pad ${p.number ? `${p.ref}.${p.number}` : p.ref}`, p.kind === 'np_thru_hole' && !npthCopper(p), p.net, p.ref)
  }
  // a blind or buried via drills only its own layers
  for (const x of b.vias) hole(x.at, drillShape(x.at, 0, x.drill), x.drill, 'via', false, x.net, undefined, span(cu, x.layers))
  for (const x of b.holes) if (!drilled.has(keyOf(x.at))) hole(x.at, drillShape(x.at, 0, x.d), x.d, 'hole', true)
  for (const h of holes) if (h.d < r.minDrill - EPS) {
    v({ rule: 'drill', message: `${mm(h.d)} mm drill (${h.label}) is smaller than ${mm(r.minDrill)} mm`, at: h.at, nets: nets(h.net), refs: h.ref ? [h.ref] : [] })
  }
  pairs(holes, r.holeToHole, (x, y) => {
    if (x.span && y.span && !x.span.some(l => y.span!.includes(l))) return
    const g = gap(x.shape, y.shape, r.holeToHole)
    if (g >= r.holeToHole - EPS) return
    v({
      rule: 'hole', message: g <= EPS ? `Holes ${x.label} and ${y.label} overlap` : `${mm(g)} mm between holes ${x.label} and ${y.label} (min ${mm(r.holeToHole)} mm)`,
      at: where(x.shape, y.shape), nets: nets(x.net, y.net), refs: nets(x.ref ?? '', y.ref ?? ''),
    })
  })
  // copper (not zone fills: KiCad pulls those back itself) near a hole with no copper of its own
  const bare = holes.filter(h => h.bare), hc = r.holeClearance
  if (bare.length) {
    const cg = grid(items)
    items.forEach(cg.add)
    for (const h of bare) {
      const worstHole = new Map<number, { g: number; it: Item }>()
      cg.near(h.box, hc, it => {
        if (srcs[it.src].kind === 'zone') return
        const g = gap(h.shape, it.shape, hc), w = worstHole.get(it.src)
        if (g < hc - EPS && (!w || g < w.g)) worstHole.set(it.src, { g, it })
      })
      for (const { g, it } of worstHole.values()) {
        const s = srcs[it.src], what = `${netName(s.net)} (${s.label})`
        v({
          rule: 'hole', at: where(h.shape, it.shape), layer: it.layer, nets: nets(s.net), refs: nets(h.ref ?? '', s.ref ?? ''),
          message: g <= EPS ? `${what} runs into ${h.label} on ${it.layer}` : `${mm(g)} mm between ${h.label} and ${what} on ${it.layer} (min ${mm(hc)} mm)`,
        })
      }
    }
  }

  // copper (not zone fills: KiCad pulls those back itself) near the outline or its cutouts
  const loops = b.outline.paths.map(p => p.map(i => b.outline.points[i])).filter(l => l.length >= 3)
  if (loops.length) {
    const edges = loops.flatMap(l => l.map((p, i) => { const shape: Shape = { pts: [p, l[(i + 1) % l.length]], closed: false, r: 0 }; return { shape, box: boxOf(shape) } }))
    const eg = grid(edges)
    edges.forEach(eg.add)
    const onBoard = (p: Vec2) => loops.reduce((inn, l) => inn !== inside(p, l), false)
    const worstEdge = new Map<number, { g: number; it: Item; e?: Shape }>()
    for (const it of items) {
      if (srcs[it.src].kind === 'zone' || srcs[it.src].castellated) continue
      let g = Infinity, e: Shape | undefined
      eg.near(it.box, r.edgeClearance, x => { const d = gap(it.shape, x.shape, r.edgeClearance); if (d < g) { g = d; e = x.shape } })
      if (g > EPS && !onBoard(it.shape.pts[0])) { g = -Infinity; e = undefined } // wholly off the board
      const w = worstEdge.get(it.src)
      if (g < r.edgeClearance - EPS && (!w || g < w.g)) worstEdge.set(it.src, { g, it, e })
    }
    for (const { g, it, e } of worstEdge.values()) {
      const s = srcs[it.src], what = `${s.kind === 'pad' ? `Pad ${s.label}` : s.kind === 'via' ? 'Via' : s.kind === 'shape' ? 'Copper shape' : 'Track'} (${netName(s.net)})`
      v({
        rule: 'edge', at: e ? where(it.shape, e) : it.shape.pts[0], layer: it.layer, nets: nets(s.net), refs: s.ref ? [s.ref] : [],
        message: g === -Infinity ? `${what} is outside the board outline` : g <= EPS ? `${what} crosses the board edge` : `${what} is ${mm(g)} mm from the board edge (min ${mm(r.edgeClearance)} mm)`,
      })
    }
  }

  const conn = connect(b)
  conn.unrouted.forEach((u, i) => {
    const [x, y] = conn.ends[i]
    v({ rule: 'unrouted', message: `${u.net}: ${x.label} to ${y.label} is unrouted (${mm(dist(u.from, u.to))} mm)`, at: mid(u.from, u.to), nets: [u.net], refs: nets(x.ref ?? '', y.ref ?? '') })
  })
  return out
}

// --- connectivity ---------------------------------------------------------------------------------

/** Unrouted connections: for each net split into several copper islands, the shortest line joining them. */
export type Ratsnest = { net: string; from: Vec2; to: Vec2 }
export type Connectivity = { islands: Record<string, number>; unrouted: Ratsnest[] }
export function connectivity(b: Board): Connectivity {
  const { islands, unrouted } = connect(b)
  return { islands, unrouted }
}

// drc() and the checks UI both ask for it on the same (immutable, cached) board
const connCache = new WeakMap<Board, Connectivity & { ends: [Src, Src][] }>()
function connect(b: Board) {
  const hit = connCache.get(b)
  if (hit) return hit
  const { srcs, items } = copperOf(b)
  const parent = srcs.map((_, i) => i)
  const find = (i: number) => { while (parent[i] !== i) i = parent[i] = parent[parent[i]]; return i }
  const join = (i: number, j: number) => { parent[find(i)] = find(j) }
  // copper with no net belongs to nobody; what touches on a layer within a net is joined
  const byLayerNet = group(items.filter(it => srcs[it.src].net), it => `${it.layer}\0${srcs[it.src].net}`)
  for (const list of byLayerNet.values()) pairs(list, EPS, (x, y) => { if (find(x.src) !== find(y.src) && gap(x.shape, y.shape, EPS) <= EPS) join(x.src, y.src) })
  // pads sharing a number are one pin, joined inside the part (an SOT-223's tab and pin 2)
  const pins = new Map<string, number>()
  srcs.forEach((s, i) => {
    if (s.kind !== 'pad' || !s.net || !s.pin) return
    const k = `${s.ref}\0${s.pin}`, j = pins.get(k)
    if (j === undefined) pins.set(k, i)
    else join(i, j)
  })

  const islands: Record<string, number> = {}, unrouted: Ratsnest[] = [], ends: [Src, Src][] = []
  for (const [net, list] of group(srcs.map((_, i) => i).filter(i => srcs[i].net), i => srcs[i].net)) {
    const roots = new Set(list.filter(i => srcs[i].kind === 'pad').map(find))
    if (!roots.size) continue
    islands[net] = roots.size
    if (roots.size < 2) continue
    // Prim's MST over the islands that hold pads, measured between their closest anchors
    // ponytail: O(anchors²) per split net; a k-d tree if huge half-routed planes get slow
    const anchors = list.filter(i => roots.has(find(i))).flatMap(i => srcs[i].anchors.map(p => ({ p, isl: find(i), s: i })))
    const best = anchors.map(() => Infinity), from = anchors.map(() => -1), done = new Set<number>()
    for (let isl = anchors[0].isl; ;) {
      done.add(isl)
      anchors.forEach((a, k) => {
        if (a.isl !== isl) return
        anchors.forEach((o, j) => { if (!done.has(o.isl)) { const d = dist(a.p, o.p); if (d < best[j]) { best[j] = d; from[j] = k } } })
      })
      let j = -1
      anchors.forEach((o, i) => { if (!done.has(o.isl) && (j < 0 || best[i] < best[j])) j = i })
      if (j < 0) break
      const f = anchors[from[j]], t = anchors[j]
      unrouted.push({ net, from: f.p, to: t.p })
      ends.push([srcs[f.s], srcs[t.s]])
      isl = t.isl
    }
  }
  const out = { islands, unrouted, ends }
  connCache.set(b, out)
  return out
}

// --- trace current --------------------------------------------------------------------------------

/** Per net: its narrowest track and what that carries (IPC-2221, external layers unless inner). */
export type TraceCapacity = { net: string; layer: string; width: number; amps: number }
/** IPC-2221: I = k·ΔT^0.44·A^0.725, A in mil² (1 oz = 1.378 mil), k = 0.048 outer, 0.024 inner layers. */
export function traceCapacity(b: Board, { rise = 10, copperOz = 1 }: { rise?: number; copperOz?: number } = {}): TraceCapacity[] {
  const worst = new Map<string, TraceCapacity>()
  for (const t of b.tracks) {
    if (!t.net) continue
    const k = /^In\d+\.Cu$/.test(t.layer) ? 0.024 : 0.048
    const amps = k * rise ** 0.44 * (Math.max(0, t.width / 0.0254) * 1.378 * copperOz) ** 0.725
    const w = worst.get(t.net)
    // the limiting track: the narrowest, or a slightly wider one on an inner layer that carries less
    if (!w || amps < w.amps) worst.set(t.net, { net: t.net, layer: t.layer, width: t.width, amps })
  }
  return [...worst.values()].sort((a, b) => a.amps - b.amps)
}

// --- BOM ------------------------------------------------------------------------------------------

export type BomLine = { refs: string[]; value: string; footprint: string; qty: number; fields: Record<string, string> }
export type BomPart = { ref: string; value: string; footprint: string; dnp?: boolean; inBom?: boolean; fields?: Record<string, string> }

const natural = new Intl.Collator('en', { numeric: true }).compare
// fields a BOM line already has a column for, or KiCad's internals
const OWN = /^(Reference|Value|Footprint)$|^ki_|^Sim\./
const mpnOf = (f: Record<string, string> = {}) => Object.entries(f).find(([k]) => /^mpn$/i.test(k))?.[1] ?? ''

export function bom(parts: BomPart[]): BomLine[] {
  const keep = parts.filter(p => !p.dnp && p.inBom !== false && !p.ref.startsWith('#'))
  const lines = [...group(keep, p => `${p.value}\0${p.footprint}\0${mpnOf(p.fields)}`).values()].map((ps): BomLine => {
    const refs = [...new Set(ps.map(p => p.ref))].sort(natural)
    const seen = new Map<string, Set<string>>()
    // one spelling per column: grouping already matched MPN case-insensitively
    for (const p of ps) for (const [k0, val] of Object.entries(p.fields ?? {})) {
      const k = /^mpn$/i.test(k0) ? 'MPN' : /^manufacturer$/i.test(k0) ? 'Manufacturer' : k0
      if (OWN.test(k) || !val || val === '~' || val.includes('${')) continue // ${REFERENCE}-style text variables aren't part data
      ;(seen.get(k) ?? seen.set(k, new Set()).get(k)!).add(val)
    }
    const fields = Object.fromEntries([...seen].filter(([, s]) => s.size === 1).map(([k, s]) => [k, [...s][0]]))
    return { refs, value: ps[0].value, footprint: ps[0].footprint, qty: refs.length, fields }
  })
  const prefix = (l: BomLine) => l.refs[0].match(/^\D*/)![0], n = (l: BomLine) => parseInt(l.refs[0].match(/\d+/)?.[0] ?? '0', 10)
  return lines.sort((a, b) => (prefix(a) < prefix(b) ? -1 : prefix(a) > prefix(b) ? 1 : n(a) - n(b) || natural(a.refs[0], b.refs[0])))
}

const FIRST = ['MPN', 'Manufacturer']
export function bomCsv(lines: BomLine[]): string {
  const rank = (k: string) => (FIRST.includes(k) ? FIRST.indexOf(k) : FIRST.length)
  const keys = [...new Set(lines.flatMap(l => Object.keys(l.fields)))].sort((a, b) => rank(a) - rank(b) || natural(a, b))
  const cell = (s: string) => (/[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s)
  const rows = [['Qty', 'References', 'Value', 'Footprint', ...keys], ...lines.map(l => [String(l.qty), l.refs.join(', '), l.value, l.footprint, ...keys.map(k => l.fields[k] ?? '')])]
  return rows.map(r => r.map(cell).join(',')).join('\r\n') + '\r\n'
}
