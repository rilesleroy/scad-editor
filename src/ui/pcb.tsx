// PCB area: the board on a 2D canvas, layer by layer (copper, drills, silkscreen, fab, courtyards,
// texts, ratsnest, DRC markers), with cross-probing: a click on a pad, track or part selects its net
// or reference in every electronics area and in 3D. Board coordinates are Y-up mm; the screen is
// Y-down px, so the view is x' = ox + fx·s·x, y' = oy − s·y (fx = −1 when seen from the bottom).
import { effect, signal, type Signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { createPortal } from 'preact/compat'
import { useEffect, useRef, useState } from 'preact/hooks'
import { board, boardChoice, boardPath, checks, focusPcb, openEnclosure, pcbFocus, selectedNet, selectedRef } from '../electronics/state'
import type { Board, Component, Pad, Track, Vec2 as V, Via, Zone } from '../lang/kicad'
import { hovered } from './areas'
import { files, flash } from './store'
import { theme } from './themes'
import { track } from './usage'
import './pcb.css'

// --- settings ---------------------------------------------------------------------------------

const HIDDEN = 'scad.pcb.hidden'
/** What every PCB area leaves out: copper layer names, 'silk:F', 'silk:B', 'fab', 'courtyard', 'zones',
 *  'vias', 'pads', 'texts', 'ratsnest', 'drc'. Kept as what is hidden, so a board's new layers show. */
export const hidden = signal<Record<string, boolean>>((() => {
  try { const v = JSON.parse(localStorage.getItem(HIDDEN) ?? '{}'); return v && typeof v === 'object' ? v : {} } catch { return {} }
})())
const shows = (k: string) => !hidden.peek()[k]
function toggleLayer(k: string) {
  hidden.value = { ...hidden.value, [k]: !hidden.value[k] }
  try { localStorage.setItem(HIDDEN, JSON.stringify(hidden.value)) } catch { /* private mode */ }
  track('pcb:layer')
}
const OVERLAYS: [string, string][] = [
  ['pads', 'pads'], ['zones', 'zones'], ['vias', 'vias'], ['silk:F', 'silkscreen front'], ['silk:B', 'silkscreen back'], ['fab', 'fabrication'],
  ['courtyard', 'courtyards'], ['texts', 'texts'], ['ratsnest', 'ratsnest'], ['drc', 'DRC markers'],
]

/** Per-area commands from the header to its canvas: bottom view, and fit (a counter, so repeats count). */
const views = new Map<string, { flip: Signal<boolean>; fit: Signal<number> }>()
const viewOf = (id: string) => {
  let v = views.get(id)
  if (!v) views.set(id, (v = { flip: signal(false), fit: signal(0) }))
  return v
}
function flip(id: string) { const v = viewOf(id); v.flip.value = !v.flip.value; track('pcb:flip') }
const fit = (id: string) => { viewOf(id).fit.value++; track('pcb:fit') }

// a focus asked for just before an area opens (showBoard, then focusPcb) still counts in it
let focusAt = 0
effect(() => { if (pcbFocus.value) focusAt = Date.now() })

// --- geometry -----------------------------------------------------------------------------------

const add = (a: V, b: V): V => [a[0] + b[0], a[1] + b[1]]
const rot = ([x, y]: V, deg: number): V => {
  const a = (deg * Math.PI) / 180, c = Math.cos(a), s = Math.sin(a)
  return [x * c - y * s, x * s + y * c]
}
const copperOf = (b: Board | null | undefined) => (b?.copperLayers.length ? b.copperLayers : ['F.Cu', 'B.Cu'])

/** A w × h rectangle about 0 with corners rounded by r (half the short side: a stadium or a circle). */
function rounded(w: number, h: number, r: number): V[] {
  if (r <= 0) return [[-w / 2, -h / 2], [w / 2, -h / 2], [w / 2, h / 2], [-w / 2, h / 2]]
  const out: V[] = [], cx = w / 2 - r, cy = h / 2 - r
  for (const [x, y, a0] of [[cx, cy, 0], [-cx, cy, 90], [-cx, -cy, 180], [cx, -cy, 270]]) {
    for (let i = 0; i <= 6; i++) { const a = ((a0 + i * 15) * Math.PI) / 180; out.push([x + r * Math.cos(a), y + r * Math.sin(a)]) }
  }
  return out
}

// trapezoids and custom shapes are drawn as their bounding rectangle (custom: the anchor pad)
function padPoly(p: Pad): V[] {
  const [w, h] = p.size, short = Math.min(w, h), round = p.shape === 'circle' || p.shape === 'oval'
  const r = round ? short / 2 : p.shape === 'roundrect' ? Math.min(0.5, p.roundness ?? 0.25) * short : 0
  return rounded(p.shape === 'circle' ? short : w, p.shape === 'circle' ? short : h, r).map(q => add(p.at, rot(q, p.rot)))
}

/** Points along the arc from a through m to b. */
function arcPts(a: V, m: V, b: V): V[] {
  const d = 2 * (a[0] * (m[1] - b[1]) + m[0] * (b[1] - a[1]) + b[0] * (a[1] - m[1]))
  if (Math.abs(d) < 1e-9) return [a, b]
  const q = (p: V) => p[0] * p[0] + p[1] * p[1]
  const cx = (q(a) * (m[1] - b[1]) + q(m) * (b[1] - a[1]) + q(b) * (a[1] - m[1])) / d
  const cy = (q(a) * (b[0] - m[0]) + q(m) * (a[0] - b[0]) + q(b) * (m[0] - a[0])) / d
  const r = Math.hypot(a[0] - cx, a[1] - cy), ang = (p: V) => Math.atan2(p[1] - cy, p[0] - cx), tau = 2 * Math.PI
  const t0 = ang(a), wrap = (t: number) => ((t % tau) + tau) % tau
  const sm = wrap(ang(m) - t0), sb = wrap(ang(b) - t0)
  const sweep = sm < sb ? sb : sb - tau // counter-clockwise reaches m before b, else go clockwise
  const n = Math.max(2, Math.ceil((Math.abs(sweep) / tau) * 64))
  return Array.from({ length: n + 1 }, (_, i): V => (i === n ? b : [cx + r * Math.cos(t0 + (sweep * i) / n), cy + r * Math.sin(t0 + (sweep * i) / n)]))
}

function addPoly(path: Path2D, pts: V[], close = true) {
  if (!pts.length) return
  path.moveTo(pts[0][0], pts[0][1])
  for (let i = 1; i < pts.length; i++) path.lineTo(pts[i][0], pts[i][1])
  if (close) path.closePath()
}
const addCircle = (path: Path2D, [x, y]: V, r: number) => { path.moveTo(x + r, y); path.arc(x, y, r, 0, 2 * Math.PI) }
const at = <K, T>(m: Map<K, T>, k: K, make: () => T): T => { let v = m.get(k); if (v === undefined) m.set(k, (v = make())); return v }
const P = () => new Path2D()

type Copper = { zones: Map<string, Path2D>; unfilled: Path2D; tracks: Map<string, Map<number, Path2D>>; pads: Map<string, Path2D> }
type Gfx = { fill: Path2D; strokes: Map<number, Path2D> }
type Geo = {
  outline: Path2D
  copper: Map<string, Copper>
  /** drawings by layer, nets by name (tracks also by width, since a stroke has one width) */
  gfx: Map<string, Gfx>
  vias: Map<string, Path2D>
  drills: Path2D
  pads: { pad: Pad; poly: V[] }[]
  tracks: { t: Track; pts: V[]; len: number }[]
}

const geos = new WeakMap<Board, Geo>()
/** Paths for a board, built once per parsed board object. */
export function geoOf(b: Board): Geo {
  const old = geos.get(b)
  if (old) return old
  const copper = new Map<string, Copper>(), gfx = new Map<string, Gfx>(), vias = new Map<string, Path2D>(), drills = P(), outline = P()
  const layer = (L: string) => at(copper, L, () => ({ zones: new Map(), unfilled: P(), tracks: new Map(), pads: new Map() }))
  for (const path of b.outline.paths) addPoly(outline, path.map(i => b.outline.points[i]))
  for (const z of b.zones) for (const L of z.layers) {
    if (z.keepout || !z.filled.length) { addPoly(layer(L).unfilled, z.outline); for (const h of z.holes ?? []) addPoly(layer(L).unfilled, h) }
    else for (const f of z.filled) if (f.layer === L) addPoly(at(layer(L).zones, z.net, P), f.points)
  }
  const tracks = b.tracks.map(t => {
    const pts = t.mid ? arcPts(t.start, t.mid, t.end) : [t.start, t.end]
    addPoly(at(at(layer(t.layer).tracks, t.net, () => new Map<number, Path2D>()), t.width, P), pts, false)
    return { t, pts, len: pts.reduce((s, p, i) => (i ? s + Math.hypot(p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]) : 0), 0) }
  })
  const pads = b.pads.map(pad => {
    const poly = padPoly(pad)
    for (const L of pad.layers) if (L.endsWith('.Cu')) addPoly(at(layer(L).pads, pad.net, P), poly)
    // an (offset) drill sits off the copper centre (pad.at): drill.at is the hole
    const dr = pad.drill, hc = dr?.at ?? pad.at
    if (dr?.slot) addPoly(drills, rounded(dr.slot[0], dr.slot[1], Math.min(...dr.slot) / 2).map(q => add(hc, rot(q, pad.rot))))
    else if (dr) addCircle(drills, hc, dr.d / 2)
    return { pad, poly }
  })
  for (const h of b.holes) addCircle(drills, h.at, h.d / 2)
  for (const v of b.vias) { addCircle(at(vias, v.net, P), v.at, v.size / 2); addCircle(drills, v.at, v.drill / 2) }
  for (const g of b.graphics) {
    if (!g.points.length || g.layer === 'Edge.Cuts') continue // the outline is drawn from b.outline
    const x = at(gfx, g.layer, () => ({ fill: P(), strokes: new Map() }))
    if (g.fill && g.closed) addPoly(x.fill, g.points)
    addPoly(at(x.strokes, g.width, P), g.points, g.closed)
  }
  const geo: Geo = { outline, copper, gfx, vias, drills, pads, tracks }
  geos.set(b, geo)
  return geo
}

const partCorners = (c: Component): V[] =>
  rounded(c.size[0], c.size[1], 0).map(q => add(c.at, rot(add(c.centre, q), c.rot)))
function inPart(p: V, c: Component) {
  const [x, y] = rot([p[0] - c.at[0], p[1] - c.at[1]], -c.rot)
  return Math.abs(x - c.centre[0]) <= c.size[0] / 2 && Math.abs(y - c.centre[1]) <= c.size[1] / 2
}
function inPoly([x, y]: V, pts: V[]) {
  let inside = false
  for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
    const [xi, yi] = pts[i], [xj, yj] = pts[j]
    if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside
  }
  return inside
}
function segDist(p: V, a: V, b: V) {
  const dx = b[0] - a[0], dy = b[1] - a[1], l = dx * dx + dy * dy
  const t = l ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l)) : 0
  return Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)
}

// --- hit testing ---------------------------------------------------------------------------------

type Hit =
  | { kind: 'pad'; pad: Pad }
  | { kind: 'via'; via: Via }
  | { kind: 'track'; t: Track; len: number }
  | { kind: 'zone'; zone: Zone; layer: string }
  | { kind: 'part'; part: Component }

/** What is under board point p: vias, then per copper layer (nearest first) pads, tracks, zones; then parts. */
// ponytail: linear scans per pointer move; a grid index if boards with 10k+ items lag
function hitTest(b: Board, g: Geo, p: V, near: string[], tol: number, side: Component['side']): Hit | null {
  if (shows('vias')) for (const via of b.vias) if (Math.hypot(p[0] - via.at[0], p[1] - via.at[1]) <= via.size / 2) return { kind: 'via', via }
  for (const L of near) {
    if (!shows(L)) continue
    if (shows('pads')) for (const q of g.pads) if (q.pad.layers.includes(L) && inPoly(p, q.poly)) return { kind: 'pad', pad: q.pad }
    for (const q of g.tracks) {
      if (q.t.layer === L && q.pts.some((a, i) => i > 0 && segDist(p, q.pts[i - 1], a) <= Math.max(q.t.width / 2, tol))) return { kind: 'track', t: q.t, len: q.len }
    }
    if (shows('zones')) for (const zone of b.zones) {
      if (zone.keepout || !zone.layers.includes(L)) continue
      const fill = zone.filled.filter(f => f.layer === L)
      // an unfilled zone: inside its outline but not in one of its cutouts
      if (fill.length ? fill.some(f => inPoly(p, f.points)) : inPoly(p, zone.outline) && !(zone.holes ?? []).some(h => inPoly(p, h))) return { kind: 'zone', zone, layer: L }
    }
  }
  // the smallest part under the pointer, on the side being looked at first
  const parts = b.components.filter(c => inPart(p, c))
    .sort((x, y) => +(x.side !== side) - +(y.side !== side) || x.size[0] * x.size[1] - y.size[0] * y.size[1])
  return parts[0] ? { kind: 'part', part: parts[0] } : null
}

const mm = (x: number) => String(+x.toFixed(3))
function describe(h: Hit): [string, string[]] {
  switch (h.kind) {
    case 'pad': {
      const p = h.pad, d = p.drill
      return [`${p.ref}.${p.number || '·'}${p.pinName ? ` (${p.pinName})` : ''}`, [
        p.net || 'no net',
        `${p.shape} ${mm(p.size[0])} × ${mm(p.size[1])} mm${d ? `, drill ${d.slot ? d.slot.map(mm).join(' × ') : mm(d.d)}` : ''}`,
        p.layers.filter(l => l.endsWith('.Cu')).join(', '),
      ]]
    }
    case 'track': return [h.t.net || 'no net', [`track ${mm(h.t.width)} mm on ${h.t.layer}`, `${mm(h.len)} mm long`]]
    case 'via': return [h.via.net || 'no net', [`via ⌀${mm(h.via.size)} mm, drill ${mm(h.via.drill)}`, h.via.layers.join(' – ')]]
    case 'zone': return [h.zone.net || 'no net', [`zone on ${h.layer}`]]
    case 'part': return [`${h.part.ref} ${h.part.value}`, [h.part.footprint, `${h.part.side}${h.part.tht ? ', through-hole' : ''}`]]
  }
}

function pick(h: Hit | null) {
  if (!h) { selectedNet.value = null; selectedRef.value = null; return }
  track('pcb:select')
  if (h.kind === 'part') { selectedRef.value = h.part.ref; return }
  const net = h.kind === 'pad' ? h.pad.net : h.kind === 'track' ? h.t.net : h.kind === 'via' ? h.via.net : h.zone.net
  selectedNet.value = net || null
  if (h.kind === 'pad') selectedRef.value = h.pad.ref
}

// --- drawing --------------------------------------------------------------------------------------

const COLOURS = ['bg', 'board', 'fcu', 'bcu', 'in1', 'in2', 'in3', 'in4', 'via', 'fsilk', 'bsilk', 'ffab', 'bfab', 'crtyd', 'bcrtyd', 'edge', 'rats', 'hi', 'sel'] as const
type Colours = Record<(typeof COLOURS)[number] | 'bad' | 'warn', string>
function readColours(el: Element): Colours {
  const cs = getComputedStyle(el), out = {} as Colours
  for (const k of COLOURS) out[k] = cs.getPropertyValue(`--pcb-${k}`).trim() || '#888'
  out.bad = cs.getPropertyValue('--bad').trim() || '#f55'
  out.warn = cs.getPropertyValue('--warn').trim() || '#fb3'
  return out
}

const GFX: Record<string, [key: string, colour: keyof Colours]> = {
  'F.SilkS': ['silk:F', 'fsilk'], 'B.SilkS': ['silk:B', 'bsilk'], 'F.Fab': ['fab', 'ffab'], 'B.Fab': ['fab', 'bfab'],
  'F.CrtYd': ['courtyard', 'crtyd'], 'B.CrtYd': ['courtyard', 'bcrtyd'],
}
/** A layer's visibility key and colour; null for layers this view leaves out (mask, paste, user). */
function look(L: string, copper: string[], c: Colours): [string, string] | null {
  if (L === 'F.Cu') return [L, c.fcu]
  if (L === 'B.Cu') return [L, c.bcu]
  if (copper.includes(L)) return [L, c[`in${((copper.indexOf(L) - 1) % 4) + 1}` as 'in1']]
  const g = GFX[L]
  return g ? [g[0], c[g[1]]] : null
}

type View = { s: number; ox: number; oy: number; fx: number }

// ponytail: kicad.ts doesn't record `unlocked` yet, so footprint text (it has a ref) is taken as keep-upright
type Text = Board['texts'][number] & { upright?: boolean }
/** The angle text is drawn at: KiCad keeps footprint text readable, turning (90, 270] by 180°.
 *  Glyphs point down the screen whenever cos > 0, in either view and mirrored or not. */
export function textDeg(t: Text) {
  const deg = ((t.rot % 360) + 360) % 360
  return (t.upright ?? t.ref !== undefined) && deg > 90 && deg <= 270 ? deg - 180 : deg
}

function paint(ctx: CanvasRenderingContext2D, b: Board, g: Geo, v: View, c: Colours, dpr: number) {
  const { s, ox, oy, fx } = v, px = 1 / s
  const toBoard = () => ctx.setTransform(dpr * fx * s, 0, 0, -dpr * s, dpr * ox, dpr * oy)
  const sel = selectedNet.peek()
  const alpha = (net: string, base = 1) => (sel === null || net === sel ? base : base * 0.25)
  const drawGfx = (L: string, colour: string) => {
    const x = g.gfx.get(L)
    if (!x) return
    ctx.fillStyle = ctx.strokeStyle = colour
    ctx.fill(x.fill)
    for (const [w, p] of x.strokes) { ctx.lineWidth = Math.max(w, px); ctx.stroke(p) }
  }
  toBoard()
  ctx.fillStyle = c.board
  ctx.fill(g.outline, 'evenodd')
  ctx.lineCap = ctx.lineJoin = 'round'

  // copper, far side first; layers under the nearest one are a little faded
  const copper = copperOf(b), order = fx < 0 ? copper : [...copper].reverse()
  order.forEach((L, i) => {
    if (!shows(L)) return
    const colour = look(L, copper, c)![1], base = i === order.length - 1 ? 1 : 0.75
    ctx.globalAlpha = base
    drawGfx(L, colour)
    const k = g.copper.get(L)
    if (!k) return
    ctx.fillStyle = ctx.strokeStyle = colour
    if (shows('zones')) {
      for (const [net, p] of k.zones) { ctx.globalAlpha = alpha(net, base * 0.45); ctx.fill(p) }
      ctx.globalAlpha = base * 0.7
      ctx.lineWidth = px
      ctx.setLineDash([4 * px, 4 * px])
      ctx.stroke(k.unfilled)
      ctx.setLineDash([])
    }
    for (const [net, ws] of k.tracks) { ctx.globalAlpha = alpha(net, base); for (const [w, p] of ws) { ctx.lineWidth = w; ctx.stroke(p) } }
    if (shows('pads')) for (const [net, p] of k.pads) { ctx.globalAlpha = alpha(net, base); ctx.fill(p) }
    if (sel === null) return
    // the selected net, lit
    ctx.globalAlpha = 0.4
    ctx.fillStyle = ctx.strokeStyle = c.hi
    for (const [w, p] of k.tracks.get(sel) ?? []) { ctx.lineWidth = w; ctx.stroke(p) }
    const pad = k.pads.get(sel)
    if (pad && shows('pads')) ctx.fill(pad)
  })
  if (shows('vias')) {
    ctx.fillStyle = c.via
    for (const [net, p] of g.vias) { ctx.globalAlpha = alpha(net); ctx.fill(p) }
  }
  ctx.globalAlpha = 1
  ctx.fillStyle = c.bg
  ctx.fill(g.drills)

  const far = fx < 0 ? 'F' : 'B', near = fx < 0 ? 'B' : 'F'
  for (const side of [far, near]) for (const kind of ['CrtYd', 'Fab', 'SilkS']) {
    const L = `${side}.${kind}`
    if (!shows(GFX[L][0])) continue
    ctx.globalAlpha = side === near ? 1 : 0.6
    drawGfx(L, c[GFX[L][1]])
  }
  ctx.globalAlpha = 1
  ctx.strokeStyle = c.edge
  ctx.lineWidth = 1.5 * px
  ctx.stroke(g.outline)

  if (shows('texts')) {
    ctx.font = '10px sans-serif'
    ctx.textAlign = 'center'
    ctx.textBaseline = 'middle'
    for (const t of b.texts) {
      const lk = look(t.layer, copper, c)
      if (!lk || !shows(lk[0]) || t.size * s < 3) continue
      // the text's own frame: x along its baseline (backwards when mirrored), y down the glyphs;
      // 10px glyphs have caps about 7 units tall, KiCad's size is the cap height
      const r = (textDeg(t) * Math.PI) / 180, m = t.mirrored ? -1 : 1, k = (t.size / 7) * dpr * s
      const sx = ox + fx * s * t.at[0], sy = oy - s * t.at[1]
      ctx.setTransform(fx * m * Math.cos(r) * k, -m * Math.sin(r) * k, fx * Math.sin(r) * k, Math.cos(r) * k, dpr * sx, dpr * sy)
      ctx.fillStyle = lk[1]
      ctx.globalAlpha = t.layer.startsWith(far + '.') ? 0.6 : 1
      ctx.fillText(t.text.replace(/\$\{REFERENCE\}/g, t.ref ?? '?'), 0, 0)
    }
    ctx.globalAlpha = 1
    toBoard()
  }

  const part = b.components.find(x => x.ref === selectedRef.peek())
  if (part) {
    const p = P()
    addPoly(p, partCorners(part))
    ctx.strokeStyle = c.sel
    ctx.lineWidth = 2 * px
    ctx.stroke(p)
  }

  const ch = checks.peek()
  if (ch && shows('ratsnest') && ch.conn.unrouted.length) {
    ctx.strokeStyle = c.rats
    ctx.lineWidth = px
    ctx.setLineDash([4 * px, 3 * px])
    for (const r of ch.conn.unrouted) {
      ctx.globalAlpha = alpha(r.net, 0.9)
      ctx.beginPath()
      ctx.moveTo(r.from[0], r.from[1])
      ctx.lineTo(r.to[0], r.to[1])
      ctx.stroke()
    }
    ctx.setLineDash([])
    ctx.globalAlpha = 1
  }
  if (ch && shows('drc')) {
    // in screen pixels, so markers stay findable at any zoom; errors on top
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.lineWidth = 1.5
    for (const x of [...ch.violations].sort((a, b) => +(a.severity === 'error') - +(b.severity === 'error'))) {
      const sx = ox + fx * s * x.at[0], sy = oy - s * x.at[1]
      ctx.strokeStyle = x.severity === 'error' ? c.bad : c.warn
      ctx.beginPath()
      ctx.arc(sx, sy, 6, 0, 2 * Math.PI)
      ctx.moveTo(sx - 3.5, sy - 3.5); ctx.lineTo(sx + 3.5, sy + 3.5)
      ctx.moveTo(sx + 3.5, sy - 3.5); ctx.lineTo(sx - 3.5, sy + 3.5)
      ctx.stroke()
    }
  }
}

// --- the area -----------------------------------------------------------------------------------

const BAR = 20 // status line height, px: fitting leaves it clear
const clampS = (s: number) => Math.min(20000, Math.max(0.02, s))
const typing = (e: KeyboardEvent) => {
  const t = e.target as HTMLElement | null
  return !!t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))
}
type Hover = { sx: number; sy: number; p: V; hit: Hit | null }

/** The board view of the PCB area `id`. */
export function PcbArea({ id }: { id: string }) {
  const wrap = useRef<HTMLDivElement>(null), cv = useRef<HTMLCanvasElement>(null)
  const [hover, setHover] = useState<Hover | null>(null)
  const v = viewOf(id)

  useEffect(() => {
    const el = wrap.current!, canvas = cv.current!, ctx = canvas.getContext('2d')!
    const st = {
      s: 1, ox: 0, oy: 0, fx: 1, w: 0, h: 0, fitted: null as string | null, fitSeq: v.fit.peek(),
      focusSeq: Date.now() - focusAt < 1000 ? -1 : pcbFocus.peek()?.seq ?? -1,
    }
    let raf = 0, colours: Colours | null = null, themed = ''
    const request = () => { if (!raf) raf = requestAnimationFrame(frame) }
    const fitScale = (b: Board) => Math.min(st.w / (b.size[0] * 1.08 || 1), (st.h - BAR) / (b.size[1] * 1.08 || 1))
    const centre = (p: V) => { st.ox = st.w / 2 - st.fx * st.s * p[0]; st.oy = (st.h - BAR) / 2 + st.s * p[1] }
    const toBoard = (sx: number, sy: number): V => [(sx - st.ox) / (st.fx * st.s), (st.oy - sy) / st.s]
    const zoom = (f: number, sx = st.w / 2, sy = (st.h - BAR) / 2) => {
      const p = toBoard(sx, sy)
      st.s = clampS(st.s * f)
      st.ox = sx - st.fx * st.s * p[0]
      st.oy = sy + st.s * p[1]
      request()
    }

    function frame() {
      raf = 0
      const dpr = devicePixelRatio || 1, W = Math.round(st.w * dpr), H = Math.round(st.h * dpr)
      if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H }
      if (!W || !H) return
      if (!colours || themed !== theme.peek().id) { colours = readColours(el); themed = theme.peek().id }
      const fx = v.flip.peek() ? -1 : 1
      if (fx !== st.fx) { const x = (st.w / 2 - st.ox) / (st.fx * st.s); st.fx = fx; st.ox = st.w / 2 - fx * st.s * x } // flip about the centre
      ctx.setTransform(1, 0, 0, 1, 0, 0)
      ctx.globalAlpha = 1
      ctx.fillStyle = colours.bg
      ctx.fillRect(0, 0, W, H)
      const cur = board.peek(), b = cur?.board
      if (!cur || !b) return
      // fit a newly shown board, not every re-parse of the same one
      if (cur.path !== st.fitted || v.fit.peek() !== st.fitSeq) {
        st.fitted = cur.path
        st.fitSeq = v.fit.peek()
        st.s = clampS(fitScale(b))
        centre([b.size[0] / 2, b.size[1] / 2])
      }
      const f = pcbFocus.peek()
      if (f && f.seq > st.focusSeq) {
        st.focusSeq = f.seq
        if (f.zoom) st.s = clampS(fitScale(b) * f.zoom)
        centre(f.at)
      }
      paint(ctx, b, geoOf(b), st, colours, dpr)
    }

    const ro = new ResizeObserver(([e]) => {
      const { width, height } = e.contentRect
      if (!width || !height) return // a hidden area measures 0: keep the last size, so the view comes back where it was
      if (st.w) { st.ox += (width - st.w) / 2; st.oy += (height - st.h) / 2 } // keep what's in the middle there
      st.w = width
      st.h = height
      request()
    })
    ro.observe(el)
    const stop = effect(() => {
      void [board.value, checks.value, selectedRef.value, selectedNet.value, hidden.value, v.flip.value, v.fit.value, pcbFocus.value, theme.value]
      request()
    })

    const hitAt = (sx: number, sy: number) => {
      const b = board.peek()?.board
      if (!b) return null
      const p = toBoard(sx, sy), copper = copperOf(b)
      return { p, hit: hitTest(b, geoOf(b), p, st.fx < 0 ? [...copper].reverse() : copper, 3 / st.s, st.fx < 0 ? 'bottom' : 'top') }
    }
    const local = (e: MouseEvent) => { const r = canvas.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top] as const }
    let drag: { x: number; y: number; ox: number; oy: number; moved: boolean; button: number } | null = null
    const down = (e: PointerEvent) => {
      if (drag) return
      if (e.button === 1) e.preventDefault() // no autoscroll
      canvas.setPointerCapture(e.pointerId)
      drag = { x: e.clientX, y: e.clientY, ox: st.ox, oy: st.oy, moved: false, button: e.button }
    }
    const move = (e: PointerEvent) => {
      if (drag) {
        const dx = e.clientX - drag.x, dy = e.clientY - drag.y
        if (!drag.moved && Math.hypot(dx, dy) < 4) return
        if (!drag.moved) { drag.moved = true; setHover(null); canvas.style.cursor = 'grabbing' }
        st.ox = drag.ox + dx
        st.oy = drag.oy + dy
        request()
        return
      }
      const [sx, sy] = local(e), h = hitAt(sx, sy)
      canvas.style.cursor = h?.hit ? 'pointer' : ''
      setHover(h && { sx, sy, ...h })
    }
    const up = (e: PointerEvent) => {
      const d = drag
      drag = null
      canvas.style.cursor = ''
      if (!d || d.moved || d.button !== 0 || e.type === 'pointercancel') return
      const h = hitAt(...local(e))
      if (h) pick(h.hit)
    }
    const leave = () => { if (!drag) setHover(null) }
    const wheel = (e: WheelEvent) => {
      e.preventDefault()
      const d = e.deltaY * (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? st.h : 1)
      zoom(Math.exp(-d * (e.ctrlKey ? 0.01 : 0.0015)), ...local(e)) // ctrlKey: a trackpad pinch
    }
    const dbl = (e: MouseEvent) => { const h = hitAt(...local(e)); if (h && !h.hit) fit(id) }
    const menu = (e: Event) => e.preventDefault() // right-drag pans
    // Blender-style: keys act on the area under the pointer (or, with none, the focused board)
    const key = (e: KeyboardEvent) => {
      if (e.defaultPrevented || typing(e) || e.metaKey || e.ctrlKey || e.altKey) return
      if (hovered.value ? hovered.value !== id : document.activeElement !== canvas) return
      const step = e.shiftKey ? 200 : 40
      const pan = ({ ArrowLeft: [step, 0], ArrowRight: [-step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] } as Record<string, [number, number]>)[e.key]
      const k = e.key.toLowerCase()
      if (pan) { st.ox += pan[0]; st.oy += pan[1]; request() }
      else if (k === 'f' && !e.repeat) fit(id)
      else if (k === 'b' && !e.repeat) flip(id)
      else if (e.key === 'Escape') { selectedNet.value = null; selectedRef.value = null; return } // others may close things too
      else if (e.key === '+' || e.key === '=') zoom(1.25)
      else if (e.key === '-' || e.key === '_') zoom(0.8)
      else return
      e.preventDefault()
    }
    const on: [EventTarget, string, EventListener, AddEventListenerOptions?][] = [
      [canvas, 'pointerdown', down as EventListener], [canvas, 'pointermove', move as EventListener], [canvas, 'pointerup', up as EventListener],
      [canvas, 'pointercancel', up as EventListener], [canvas, 'pointerleave', leave], [canvas, 'wheel', wheel as EventListener, { passive: false }],
      [canvas, 'dblclick', dbl as EventListener], [canvas, 'contextmenu', menu], [window, 'keydown', key as EventListener],
    ]
    for (const [t, n, f, o] of on) t.addEventListener(n, f, o)
    return () => {
      for (const [t, n, f] of on) t.removeEventListener(n, f)
      stop()
      ro.disconnect()
      cancelAnimationFrame(raf)
    }
  }, [])

  const cur = board.value, b = cur?.board
  const empty = !boardPath.value ? <>No board yet. Add a KiCad <code>.kicad_pcb</code> to the project (drag it into the project folder).</>
    : !cur ? <>Reading {boardPath.value}…</>
    : cur.error ? <><b class="bad">Can't read {cur.path}</b><div class="mono small">{cur.error}</div></> : null
  const net = selectedNet.value, ref = selectedRef.value
  return (
    <div class="pcb" ref={wrap}>
      <canvas ref={cv} tabIndex={0} aria-label={`board ${cur?.path ?? ''}: drag to pan, wheel or plus and minus to zoom, arrows pan, F fits, B flips, Escape clears the selection`} />
      {empty && <div class="pcb-empty"><div>{empty}</div></div>}
      {hover?.hit && <Tip hover={hover} hit={hover.hit} width={wrap.current?.clientWidth ?? 0} />}
      {b && (
        <div class="pcb-status small">
          {hover ? <span class="mono">x {hover.p[0].toFixed(2)} y {hover.p[1].toFixed(2)} mm</span> : <span class="dim">drag pan · wheel zoom · F fit · B flip</span>}
          <span class="grow" />
          {net && <span>net <b>{net}</b></span>}
          {ref && <b>{ref}</b>}
          {v.flip.value && <span class="dim">bottom view</span>}
          {b.warnings.length > 0 && <span class="warn" title={b.warnings.join('\n')}>⚠ {b.warnings.length}</span>}
        </div>
      )}
    </div>
  )
}

function Tip({ hover, hit, width }: { hover: Hover; hit: Hit; width: number }) {
  const [title, lines] = describe(hit)
  const left = hover.sx + 14 + 230 > width ? { right: Math.max(0, width - hover.sx + 14) } : { left: hover.sx + 14 }
  return (
    <div class="pcb-tip" style={{ ...left, top: hover.sy + 16 }}>
      <b>{title}</b>
      {lines.filter(Boolean).map((l, i) => <div key={i} class="dim">{l}</div>)}
    </div>
  )
}

/** A header dropdown floating above everything (the header scrolls), closed by a click elsewhere or Escape. */
function Menu({ label, title, children }: { label: string; title: string; children: ComponentChildren }) {
  const [pos, setPos] = useState<{ left: number; top: number } | null>(null)
  const ref = useRef<HTMLDetailsElement>(null), menu = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!pos) return
    const away = (e: Event) => {
      const out = e instanceof KeyboardEvent ? e.key === 'Escape' : !ref.current?.contains(e.target as Node) && !menu.current?.contains(e.target as Node)
      if (out) { ref.current!.open = false; setPos(null) }
    }
    addEventListener('pointerdown', away, true)
    addEventListener('keydown', away, true)
    return () => { removeEventListener('pointerdown', away, true); removeEventListener('keydown', away, true) }
  }, [pos])
  return (
    <details class="popover" ref={ref} onToggle={e => {
      const d = e.currentTarget as HTMLDetailsElement
      if (!d.open) return setPos(null)
      const r = d.querySelector('summary')!.getBoundingClientRect()
      setPos({ left: Math.max(0, Math.min(r.left, innerWidth - 230)), top: r.bottom + 4 })
    }}>
      <summary title={title}>{label}</summary>
      {pos && createPortal(<div class="menu popover-menu" ref={menu} style={{ position: 'fixed', left: pos.left, top: pos.top }}>{children}</div>, document.body)}
    </details>
  )
}

const Check = ({ k, label }: { k: string; label: string }) => (
  <label class="check-label"><input type="checkbox" checked={!hidden.value[k]} onChange={() => toggleLayer(k)} /> {label}</label>
)

/** The PCB area's header: board, layers, fit, flip, enclosure and the DRC count. */
export function PcbHeader({ id }: { id: string }) {
  const v = viewOf(id)
  const next = useRef(0)
  const all = files.value.filter(f => /\.kicad_pcb$/i.test(f))
  const path = boardPath.value, b = board.value?.board, ch = checks.value
  const errors = ch?.violations.filter(x => x.severity === 'error') ?? []
  const warnings = (ch?.violations.length ?? 0) - errors.length
  // each click goes to the next error (or warning, when there are no errors)
  const visit = () => {
    const list = errors.length ? errors : ch?.violations ?? []
    if (!list.length) return
    const x = list[next.current++ % list.length]
    track('pcb:drc')
    flash(x.message)
    focusPcb(x.at, 4)
  }
  return (
    <>
      {all.length > 1 && (
        <select aria-label="board" value={path ?? ''} onChange={e => { boardChoice.value = (e.target as HTMLSelectElement).value; track('pcb:board') }}>
          {all.map(f => <option key={f} value={f}>{f.split('/').pop()}</option>)}
        </select>
      )}
      <Menu label="Layers ▾" title="layers and overlays">
        {copperOf(b).map(L => <Check key={L} k={L} label={L} />)}
        {OVERLAYS.map(([k, l]) => <Check key={k} k={k} label={l} />)}
      </Menu>
      <button title="fit the board (F)" onClick={() => fit(id)}>Fit</button>
      <button class={v.flip.value ? 'on' : ''} aria-pressed={v.flip.value} title="view from the bottom (B)" onClick={() => flip(id)}>Flip</button>
      <button disabled={!path} title="open this board's enclosure model, or make one"
        onClick={() => { if (path) { track('pcb:enclosure'); void openEnclosure(path) } }}>Enclosure</button>
      {ch && (
        <button class={`pcb-drc ${errors.length ? 'bad' : warnings ? 'warn' : 'ok'}`} disabled={!ch.violations.length}
          title={ch.violations.length ? `${errors.length} errors, ${warnings} warnings: click to go to the next` : 'no DRC violations'} onClick={visit}>
          {errors.length ? `✕ ${errors.length}` : warnings ? `⚠ ${warnings}` : 'DRC ✓'}
        </button>
      )}
    </>
  )
}
