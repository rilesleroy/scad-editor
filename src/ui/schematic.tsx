// Schematic area: a KiCad schematic drawn as SVG in sheet millimetres (Y down, SVG's own frame), with
// pan/zoom, part and net selection shared with the PCB and 3D views, and ERC / net / part lists.
// Panning and zooming only rewrite the viewBox and the --px variable (one screen pixel in sheet mm),
// so the drawing itself re-renders only when the schematic or the selection changes.
import { signal, type Signal } from '@preact/signals'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { ErcIssue, Net, SchGraphic, SchLabel, SchPin, SchSheet, SchSymbol, Schematic } from '../electronics/schematic'
import { board, focusPcb, schFocus, schematic, schematicChoice, schematicPath, selectedNet, selectedRef } from '../electronics/state'
import type { Vec2 } from '../lang/kicad'
import { files, flash } from './store'
import { track } from './usage'
import { naturalCompare, segDist } from './util'
import './schematic.css'

type Box = [Vec2, Vec2]
type Tab = 'erc' | 'nets' | 'parts'

// --- per-area state shared by the area and its header -----------------------------------------------

type Ui = { panel: Signal<boolean>; tab: Signal<Tab>; fit?: () => void; goto?: (i: ErcIssue) => void }
const uis = new Map<string, Ui>()
const prefs: { panel?: boolean; tab?: Tab } = (() => { try { return JSON.parse(localStorage.getItem('scad.schematic') ?? '{}') } catch { return {} } })()
function ui(id: string): Ui {
  let u = uis.get(id)
  if (!u) uis.set(id, u = { panel: signal(prefs.panel ?? true), tab: signal(prefs.tab ?? 'erc') })
  return u
}
function remember(u: Ui) {
  prefs.panel = u.panel.value; prefs.tab = u.tab.value
  try { localStorage.setItem('scad.schematic', JSON.stringify(prefs)) } catch { /* private mode */ }
}
// highest schFocus seq any area has acted on: an area opened just to show a point still gets it
let focusSeen = 0

// --- geometry -------------------------------------------------------------------------------

const key = (p: Vec2) => `${Math.round(p[0] * 100)},${Math.round(p[1] * 100)}`
const grow = (b: Box | null, p: Vec2): Box =>
  b ? [[Math.min(b[0][0], p[0]), Math.min(b[0][1], p[1])], [Math.max(b[1][0], p[0]), Math.max(b[1][1], p[1])]] : [[p[0], p[1]], [p[0], p[1]]]
const union = (a: Box | null, b: Box) => grow(grow(a, b[0]), b[1])
const mid = (b: Box): Vec2 => [(b[0][0] + b[1][0]) / 2, (b[0][1] + b[1][1]) / 2]
const inside = (p: Vec2, b: Box) => p[0] >= b[0][0] && p[0] <= b[1][0] && p[1] >= b[0][1] && p[1] <= b[1][1]

/** SVG path of KiCad's three-point arc (start, a point on it, end); a line when they're collinear. */
export function arcPath(a: Vec2, m: Vec2, b: Vec2): string {
  const d = 2 * (a[0] * (m[1] - b[1]) + m[0] * (b[1] - a[1]) + b[0] * (a[1] - m[1]))
  if (Math.abs(d) < 1e-9) return `M${a[0]} ${a[1]}L${b[0]} ${b[1]}`
  const sq = (p: Vec2) => p[0] ** 2 + p[1] ** 2
  const cx = (sq(a) * (m[1] - b[1]) + sq(m) * (b[1] - a[1]) + sq(b) * (a[1] - m[1])) / d
  const cy = (sq(a) * (b[0] - m[0]) + sq(m) * (a[0] - b[0]) + sq(b) * (m[0] - a[0])) / d
  const r = Math.hypot(a[0] - cx, a[1] - cy)
  // which side of the chord the mid point and the centre lie on: same side = the long way round
  const side = (p: Vec2) => (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
  return `M${a[0]} ${a[1]}A${r} ${r} 0 ${side(m) * side([cx, cy]) > 0 ? 1 : 0} ${side(m) < 0 ? 1 : 0} ${b[0]} ${b[1]}`
}

// KiCad's text size is the glyph height; an SVG font size is the em box
const FONT = 1.25
const LABEL = 1.27
const width = (t: string, size: number) => 0.62 * size * FONT * t.length
const clean = (t: string) => t.replace(/~\{([^}]*)\}/g, '$1') // ~{RESET} is an overbar
const shownName = (n: string) => n !== '' && n !== '~'

/** Where a label's text goes and what it covers: KiCad's rotation is the direction the label extends. */
function labelGeom(l: SchLabel) {
  const r = (((Math.round(l.rot / 90) * 90) % 360) + 360) % 360
  const d: Vec2 = r === 0 ? [1, 0] : r === 90 ? [0, -1] : r === 180 ? [-1, 0] : [0, 1]
  const h = l.size * 1.5, w = width(clean(l.text), l.size)
  const at = (u: number, v = 0): Vec2 => [l.at[0] + d[0] * u - d[1] * v, l.at[1] + d[1] * u + d[0] * v]
  const shape = l.kind === 'global' ? [[0, 0], [h / 2, -h / 2], [h + w, -h / 2], [h + w, h / 2], [h / 2, h / 2]]
    : l.kind === 'hierarchical' ? [[0, 0], [h / 2, -h / 2], [h, -h / 2], [h, h / 2], [h / 2, h / 2]] : []
  const start = l.kind === 'global' ? h / 2 + 0.3 : l.kind === 'hierarchical' ? h + 0.4 : 0.3
  return {
    text: at(start), vertical: r === 90 || r === 270, anchor: r === 0 || r === 90 ? 'start' : 'end',
    shape: shape.map(([u, v]) => at(u, v)), end: at(start + w), h,
  }
}

type PinAt = { s: SchSymbol; pin: SchPin; a: Vec2; b: Vec2 }
type Model = {
  bodies: { s: SchSymbol; box: Box }[]
  pins: PinAt[]
  refBox: Map<string, Box>
  pinNet: Map<string, Net>
  wireNet: Map<number, Net>
  pointNet: Map<string, Net>
  byName: Map<string, Net>
  bounds: Box | null
}

function bodyBox(s: SchSymbol): Box {
  let b: Box | null = null
  for (const g of s.graphics) {
    if (g.kind === 'circle') { const [c, [r]] = g.points; b = union(b, [[c[0] - r, c[1] - r], [c[0] + r, c[1] + r]]) }
    else if (g.kind !== 'text' && g.kind !== 'pin') for (const p of g.points) b = grow(b, p)
  }
  if (!b) for (const p of s.pins) b = grow(b, p.at)
  b ??= [s.at, s.at]
  // a body drawn as a single line (a power bar) still needs something to click
  return [[b[0][0] - 0.4, b[0][1] - 0.4], [b[1][0] + 0.4, b[1][1] + 0.4]]
}

/** Lookups the view needs: body boxes, visible pins, nets by pin, wire and point, and the drawing's extent. */
export function model(sch: Schematic, nets: Net[]): Model {
  const m: Model = { bodies: [], pins: [], refBox: new Map(), pinNet: new Map(), wireNet: new Map(), pointNet: new Map(), byName: new Map(), bounds: null }
  for (const n of nets) {
    m.byName.set(n.name, n)
    for (const p of n.pins) m.pinNet.set(`${p.ref}:${p.pin}`, n)
    for (const w of n.wires) m.wireNet.set(w, n)
    for (const p of n.points) m.pointNet.set(key(p), n)
  }
  let all: Box | null = null
  for (const s of sch.symbols) {
    const box = bodyBox(s)
    m.bodies.push({ s, box })
    m.refBox.set(s.ref, union(m.refBox.get(s.ref) ?? null, box))
    all = union(all, box)
    const ends = new Map(s.graphics.filter(g => g.kind === 'pin').map(g => [key(g.points[0]), g.points[1] ?? g.points[0]]))
    for (const pin of s.pins) if (!pin.hidden) { m.pins.push({ s, pin, a: pin.at, b: ends.get(key(pin.at)) ?? pin.at }); all = grow(all, pin.at) }
  }
  for (const w of sch.wires) for (const p of w.points) all = grow(all, p)
  for (const l of sch.labels) { const g = labelGeom(l); all = grow(grow(all, l.at), g.end) }
  for (const s of sch.sheets) all = union(all, [s.at, [s.at[0] + s.size[0], s.at[1] + s.size[1]]])
  for (const t of sch.texts) all = grow(all, t.at)
  m.bounds = all
  return m
}

const pinNetOf = (m: Model, s: SchSymbol, pin: SchPin) => m.pinNet.get(`${s.ref}:${pin.number}`) ?? m.pointNet.get(key(pin.at))
const labelNetOf = (m: Model, l: SchLabel) => m.pointNet.get(key(l.at)) ?? m.byName.get(l.text) ?? m.byName.get('/' + l.text)

type Hit =
  | { kind: 'pin'; s: SchSymbol; pin: SchPin; net?: Net }
  | { kind: 'label'; l: SchLabel; net?: Net }
  | { kind: 'wire'; net?: Net }
  | { kind: 'symbol'; s: SchSymbol }
  | { kind: 'sheet'; sheet: SchSheet }

/** What's under a sheet point, nearest-kind first: pins and labels sit on wires, wires cross bodies. */
export function hitTest(sch: Schematic, m: Model, p: Vec2, tol: number): Hit | null {
  for (const x of m.pins) if (segDist(p, x.a, x.b) < tol) return { kind: 'pin', s: x.s, pin: x.pin, net: pinNetOf(m, x.s, x.pin) }
  for (const l of sch.labels) {
    const g = labelGeom(l)
    if (segDist(p, l.at, g.end) < Math.max(tol, g.h / 2)) return { kind: 'label', l, net: labelNetOf(m, l) }
  }
  for (let i = 0; i < sch.wires.length; i++) {
    const w = sch.wires[i].points
    for (let k = 1; k < w.length; k++) if (segDist(p, w[k - 1], w[k]) < tol) return { kind: 'wire', net: m.wireNet.get(i) ?? m.pointNet.get(key(w[0])) }
  }
  let best: { s: SchSymbol; area: number } | null = null
  for (const { s, box } of m.bodies) {
    const area = (box[1][0] - box[0][0]) * (box[1][1] - box[0][1])
    if (inside(p, box) && (!best || area < best.area)) best = { s, area }
  }
  if (best) return { kind: 'symbol', s: best.s }
  const sheet = sch.sheets.find(s => inside(p, [s.at, [s.at[0] + s.size[0], s.at[1] + s.size[1]]]))
  return sheet ? { kind: 'sheet', sheet } : null
}

function tipOf(h: Hit): string[] {
  const net = (n?: Net) => (n ? `net ${n.name} · ${n.pins.length} pin${n.pins.length === 1 ? '' : 's'}` : 'not connected')
  switch (h.kind) {
    case 'symbol': return [`${h.s.ref}  ${h.s.value}${h.s.dnp ? '  (DNP)' : ''}`, h.s.footprint || 'no footprint', h.s.libId]
    case 'pin': return [`${h.s.ref} pin ${h.pin.number}${shownName(h.pin.name) ? ` ${clean(h.pin.name)}` : ''} · ${h.pin.type}`, net(h.net)]
    case 'label': return [`${h.l.kind} label ${h.l.text}`, net(h.net)]
    case 'wire': return [net(h.net)]
    case 'sheet': return [`sheet ${h.sheet.name}`, h.sheet.file]
  }
}

/** A sheet's file, resolved next to the schematic that uses it. */
const sheetPath = (from: string, file: string) => (from.includes('/') ? from.slice(0, from.lastIndexOf('/') + 1) : '') + file

// --- drawing ----------------------------------------------------------------------------------

const pts = (p: Vec2[]) => p.map(q => `${q[0]},${q[1]}`).join(' ')
const fillClass = (g: SchGraphic) => (g.fill === 'outline' ? 'f-out' : g.fill === 'background' ? 'f-bg' : '')
const strokeOf = (w: number) => (w > 0 ? { strokeWidth: `max(${w}px, var(--px))` } : undefined)

function Text({ at, text, size, anchor = 'middle', vertical, dy = 0, cls }: { at: Vec2; text: string; size: number; anchor?: string; vertical?: boolean; dy?: number; cls: string }) {
  const lines = clean(text).split('\n')
  return (
    <text class={cls} transform={`translate(${at[0]} ${at[1]})${vertical ? ' rotate(-90)' : ''}`} font-size={size * FONT} text-anchor={anchor} dominant-baseline="central">
      {lines.map((l, i) => <tspan key={i} x={0} y={dy + (i - (lines.length - 1) / 2) * size * FONT * 1.2}>{l}</tspan>)}
    </text>
  )
}

function Graphic({ g, s }: { g: SchGraphic; s: SchSymbol }) {
  const c = fillClass(g), st = strokeOf(g.width), p = g.points
  switch (g.kind) {
    case 'polyline': return <polyline class={c} style={st} points={pts(p)} />
    case 'rect': return <rect class={c} style={st} x={Math.min(p[0][0], p[1][0])} y={Math.min(p[0][1], p[1][1])} width={Math.abs(p[1][0] - p[0][0])} height={Math.abs(p[1][1] - p[0][1])} />
    case 'circle': return <circle class={c} style={st} cx={p[0][0]} cy={p[0][1]} r={p[1][0]} />
    case 'arc': return p.length >= 3 ? <path class={c} style={st} d={arcPath(p[0], p[1], p[2])} /> : null
    // visible fields arrive as texts too, with KiCad's justification; multi-unit references carry the unit letter (U1A)
    case 'text': {
      if (!g.text) return null
      const size = g.size ?? LABEL, half = ((g.text.split('\n').length - 1) * 1.2 * FONT + 1) * size / 2 // lines plus one glyph height
      return <Text cls={g.text.startsWith(s.ref) && !s.power ? 'sch-ref' : g.text === s.value ? 'sch-value' : 'sch-gtext'} at={p[0]} text={g.text} size={size}
        anchor={g.anchor} vertical={g.vertical} dy={g.vAnchor === 'top' ? half : g.vAnchor === 'bottom' ? -half : 0} />
    }
    default: return null
  }
}

function Pin({ x, numbers, names, on }: { x: PinAt; numbers: boolean; names: boolean; on: boolean }) {
  const { a, b, pin } = x
  const len = Math.hypot(b[0] - a[0], b[1] - a[1])
  const u: Vec2 = len ? [(b[0] - a[0]) / len, (b[1] - a[1]) / len] : [1, 0]
  const vertical = Math.abs(u[1]) > Math.abs(u[0])
  // text reads left-to-right, or bottom-to-top on vertical pins (rotate -90: local +x is screen up)
  const away = vertical ? u[1] < 0 : u[0] > 0
  return (
    <g class={on ? 'pin on' : 'pin'}>
      {len > 0 && <line x1={a[0]} y1={a[1]} x2={b[0]} y2={b[1]} />}
      {numbers && len > 0 && <Text cls="sch-pinnum" at={[(a[0] + b[0]) / 2, (a[1] + b[1]) / 2]} text={pin.number} size={1} vertical={vertical} dy={-0.55} />}
      {names && shownName(pin.name) && pin.name !== pin.number && len > 0 &&
        <Text cls="sch-pinname" at={[b[0] + u[0] * 0.6, b[1] + u[1] * 0.6]} text={pin.name} size={1.1} vertical={vertical} anchor={away ? 'start' : 'end'} />}
      {on && <circle class="pin-dot" cx={a[0]} cy={a[1]} r={0.45} />}
    </g>
  )
}

function Symbol({ s, pins, m, net }: { s: SchSymbol; pins: PinAt[]; m: Model; net: string | null }) {
  const live = net !== null && s.pins.some(p => pinNetOf(m, s, p)?.name === net) // power pins are hidden
  const numbers = s.pinNumbers, names = s.pinNames
  return (
    <g class={`sym${s.power ? ' power' : ''}${s.dnp ? ' dnp' : ''}${live ? ' on' : ''}`}>
      {s.graphics.map((g, i) => <Graphic key={i} g={g} s={s} />)}
      {pins.map((x, i) => <Pin key={i} x={x} numbers={numbers} names={names} on={net !== null && pinNetOf(m, s, x.pin)?.name === net} />)}
    </g>
  )
}

function Label({ l, on }: { l: SchLabel; on: boolean }) {
  const g = labelGeom(l)
  return (
    <g class={`label ${l.kind}${on ? ' on' : ''}`}>
      {g.shape.length > 0 && <polygon points={pts(g.shape)} />}
      <Text cls="sch-label" at={g.text} text={l.text} size={l.size} anchor={g.anchor} vertical={g.vertical} dy={l.kind === 'local' ? -0.55 * l.size : 0} />
    </g>
  )
}

/** Everything on the sheet, drawn once per schematic / net selection. */
function Sheet({ sch, m, net, path }: { sch: Schematic; m: Model; net: string | null; path: string }) {
  const sel = net !== null ? m.byName.get(net) : undefined
  const onPts = new Set(sel?.points.map(key))
  const pinsBy = new Map<SchSymbol, PinAt[]>()
  for (const x of m.pins) { const l = pinsBy.get(x.s) ?? []; l.push(x); pinsBy.set(x.s, l) }
  const [pw, ph] = sch.paper
  const fr = Math.min(10, pw / 20, ph / 20)
  return (
    <g class={net !== null ? 'sheet net-sel' : 'sheet'}>
      {pw > 0 && ph > 0 && <>
        <rect class="paper" x={0} y={0} width={pw} height={ph} />
        <rect class="frame" x={fr} y={fr} width={pw - 2 * fr} height={ph - 2 * fr} />
        {sch.title && <Text cls="sch-title" at={[pw - fr - 2, ph - fr - 3]} text={sch.title} size={2.5} anchor="end" />}
      </>}
      {sch.sheets.map((s, i) => (
        <g key={i} class={files.value.includes(sheetPath(path, s.file)) ? 'subsheet linked' : 'subsheet'}>
          <rect x={s.at[0]} y={s.at[1]} width={s.size[0]} height={s.size[1]} />
          <Text cls="sch-sheetname" at={[s.at[0], s.at[1] - 1]} text={s.name} size={LABEL} anchor="start" />
          <Text cls="sch-sheetfile" at={[s.at[0], s.at[1] + s.size[1] + 1.2]} text={`File: ${s.file}`} size={LABEL} anchor="start" />
        </g>
      ))}
      {m.bodies.map(({ s }, i) => <Symbol key={i} s={s} pins={pinsBy.get(s) ?? []} m={m} net={net} />)}
      {sch.wires.map((w, i) => <polyline key={i} class={`wire${w.bus ? ' bus' : ''}${sel && m.wireNet.get(i) === sel ? ' on' : ''}`} points={pts(w.points)} />)}
      {sch.busEntries.map(([a, b], i) => <line key={i} class="wire" x1={a[0]} y1={a[1]} x2={b[0]} y2={b[1]} />)}
      {sch.junctions.map((p, i) => <circle key={i} class={onPts.has(key(p)) ? 'junction on' : 'junction'} cx={p[0]} cy={p[1]} r={0.46} />)}
      {sch.noConnects.map((p, i) => <path key={i} class="nc" d={`M${p[0] - 0.64} ${p[1] - 0.64}L${p[0] + 0.64} ${p[1] + 0.64}M${p[0] - 0.64} ${p[1] + 0.64}L${p[0] + 0.64} ${p[1] - 0.64}`} />)}
      {sch.labels.map((l, i) => <Label key={i} l={l} on={!!sel && labelNetOf(m, l) === sel} />)}
      {sch.texts.map((t, i) => <Text key={i} cls="sch-note" at={t.at} text={t.text} size={t.size || LABEL} anchor="start" />)}
    </g>
  )
}

// --- the area ------------------------------------------------------------------------------------

/** The Schematic area: the chosen .kicad_sch, or what to do when there is none. */
export function SchematicArea({ id = 'schematic' }: { id?: string }) {
  const st = schematic.value
  if (!st) {
    return schematicPath.value ? <div class="empty">Reading {schematicPath.value}…</div> : (
      <div class="empty">Add a KiCad schematic (<code>.kicad_sch</code>, KiCad 6 or newer) to the project to see it here. Click a part or a net to select it in the PCB and 3D views too.</div>
    )
  }
  if (!st.sch) return <div class="empty"><div class="bad">Couldn't read {st.path}</div><div class="mono small">{st.error}</div></div>
  if (!st.sch.symbols.length && !st.sch.wires.length && !st.sch.sheets.length) return <div class="empty">{st.path} is empty. Draw it in KiCad's schematic editor and save; it shows here.</div>
  return <SchView id={id} path={st.path} sch={st.sch} nets={st.nets} issues={st.erc} />
}

type View = { x: number; y: number; s: number; w: number; h: number }

function SchView({ id, path, sch, nets, issues }: { id: string; path: string; sch: Schematic; nets: Net[]; issues: ErcIssue[] }) {
  const u = ui(id)
  const m = useMemo(() => model(sch, nets), [sch, nets])
  const wrap = useRef<HTMLDivElement>(null)
  const svg = useRef<SVGSVGElement>(null)
  const v = useRef<View>({ x: 0, y: 0, s: 1, w: 0, h: 0 })
  const fitted = useRef<string | null>(null)
  const auto = useRef(false) // still showing a fit the user hasn't moved: resizes fit again
  const mine = useRef<string | null>(null) // a selection this area made, so it doesn't re-centre on it
  const drag = useRef<{ x: number; y: number; vx: number; vy: number; moved: boolean } | null>(null)
  const later = useRef<(() => void) | null>(null) // a centring asked for before the area had a size
  const live = useRef({ m, sch, path })
  live.current = { m, sch, path }
  const [tip, setTip] = useState<{ x: number; y: number; lines: string[] } | null>(null)
  const [side, setSide] = useState<'right' | 'bottom'>('right')

  const apply = () => {
    const { x, y, s, w, h } = v.current
    if (!svg.current || !w || !h) return
    svg.current.setAttribute('viewBox', `${x} ${y} ${w / s} ${h / s}`)
    svg.current.style.setProperty('--px', `${1 / s}px`)
  }
  const centre = (at: Vec2, s = v.current.s) => {
    const c = v.current
    if (!c.w || !c.h) { later.current = () => centre(at, s); return }
    Object.assign(c, { s, x: at[0] - c.w / (2 * s), y: at[1] - c.h / (2 * s) })
    auto.current = false
    apply()
  }
  const fit = () => {
    const c = v.current, b = live.current.m.bounds ?? [[0, 0], live.current.sch.paper] as Box
    if (!c.w || !c.h) return
    const bw = Math.max(b[1][0] - b[0][0], 10) + 10, bh = Math.max(b[1][1] - b[0][1], 10) + 10
    centre(mid(b), Math.min(c.w / bw, c.h / bh))
    fitted.current = live.current.path
    auto.current = true
  }
  const zoom = (f: number, sx = v.current.w / 2, sy = v.current.h / 2) => {
    const c = v.current, s = Math.min(400, Math.max(0.2, c.s * f))
    const px = c.x + sx / c.s, py = c.y + sy / c.s // keep the point under the cursor still
    Object.assign(c, { s, x: px - sx / s, y: py - sy / s })
    auto.current = false
    apply()
  }
  const showBox = (b: Box) => {
    const c = v.current
    if (!c.w || !c.h) { later.current = () => showBox(b); return }
    // zoom out if the box doesn't fit, in only as far as a readable scale
    const need = Math.min(c.w / (b[1][0] - b[0][0] + 6), c.h / (b[1][1] - b[0][1] + 6))
    centre(mid(b), Math.min(c.s < 4 ? Math.min(need, 6) : c.s, need))
  }
  const showRef = (ref: string) => { const b = live.current.m.refBox.get(ref); if (b) showBox(b) }
  const showNet = (name: string) => {
    const n = live.current.m.byName.get(name)
    let b: Box | null = null
    for (const p of n?.points ?? []) b = grow(b, p)
    if (b) showBox([[b[0][0] - 2, b[0][1] - 2], [b[1][0] + 2, b[1][1] + 2]])
  }
  const pick = (ref: string | null) => { if (ref !== selectedRef.peek()) { mine.current = ref; selectedRef.value = ref } }
  const goto = (i: ErcIssue) => {
    track('schematic:erc issue')
    if (i.refs?.length) pick(i.refs[0])
    if (i.net) selectedNet.value = i.net
    if (i.at) centre(i.at, Math.max(v.current.s, 6))
    else if (i.refs?.length) showRef(i.refs[0])
    else if (i.net) showNet(i.net)
  }
  u.fit = fit
  u.goto = goto

  // size: keep the centre still on resize, fit the first time there's room or a new schematic
  useEffect(() => {
    const ro = new ResizeObserver(() => {
      const el = svg.current, w0 = wrap.current
      if (!el || !w0) return
      // a hidden area measures 0: keep the last size, so the view comes back where it was
      if (el.clientWidth && el.clientHeight) {
        const c = v.current, cx = c.x + c.w / (2 * c.s), cy = c.y + c.h / (2 * c.s)
        c.w = el.clientWidth; c.h = el.clientHeight
        if (fitted.current !== live.current.path || auto.current) fit()
        else centre([cx, cy])
        later.current?.(); later.current = null
      }
      // decide by the area's box, which the panel's placement can't change (the wrap's own size can:
      // measuring it flipped right ↔ bottom every frame), with a margin so an edge case can't flap
      const box = w0.parentElement ?? w0, bw = box.clientWidth, bh = box.clientHeight
      setSide(s => (bw >= 480 && bw > bh * (s === 'right' ? 1.05 : 1.25) ? 'right' : 'bottom'))
    })
    ro.observe(wrap.current!.parentElement ?? wrap.current!)
    ro.observe(svg.current!)
    return () => ro.disconnect()
  }, [])
  useEffect(() => { if (fitted.current !== path) fit() }, [path])

  // wheel zoom at the cursor; trackpad pinches arrive as ctrl+wheel with small deltas
  useEffect(() => {
    const el = svg.current!
    const onWheel = (e: WheelEvent) => {
      e.preventDefault()
      const d = e.deltaY * (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 400 : 1)
      const r = el.getBoundingClientRect()
      zoom(Math.exp(-d * (e.ctrlKey ? 0.01 : 0.0015)), e.clientX - r.left, e.clientY - r.top)
    }
    el.addEventListener('wheel', onWheel, { passive: false })
    return () => el.removeEventListener('wheel', onWheel)
  }, [])

  // selection made elsewhere (PCB, 3D, BOM) → bring it into view here
  // (not on mount: a newly opened area shows the whole sheet)
  const ref = selectedRef.value
  const mounted = useRef(false)
  useEffect(() => {
    if (ref && ref !== mine.current && mounted.current) showRef(ref)
    mine.current = null
    mounted.current = true
  }, [ref])
  const focus = schFocus.value
  const seen = useRef(focusSeen)
  useEffect(() => {
    if (!focus || focus.seq <= seen.current) return
    seen.current = focus.seq
    focusSeen = Math.max(focusSeen, focus.seq)
    centre(focus.at, Math.max(v.current.s, 6))
  }, [focus?.seq])

  const at = (e: MouseEvent): Vec2 => {
    const r = svg.current!.getBoundingClientRect(), c = v.current
    return [c.x + (e.clientX - r.left) / c.s, c.y + (e.clientY - r.top) / c.s]
  }
  const hitAt = (e: MouseEvent) => hitTest(sch, m, at(e), Math.max(5 / v.current.s, 0.25))

  const click = (e: MouseEvent) => {
    const h = hitAt(e)
    if (!h) { pick(null); selectedNet.value = null; return }
    if (h.kind === 'sheet') {
      const p = sheetPath(path, h.sheet.file)
      if (!files.value.includes(p)) return flash(`${p} isn't in the project`)
      track('schematic:open sheet')
      schematicChoice.value = p
      return
    }
    // a power symbol is a net name, not a part; an unconnected pin selects its part.
    // one selection at a time: a net pick clears the part, a part pick clears the net
    const net = h.kind === 'symbol' ? (h.s.power && h.s.pins[0] ? pinNetOf(m, h.s, h.s.pins[0]) : undefined) : h.net
    if (net) { track('schematic:select net'); selectedNet.value = net.name; pick(null) }
    else if (h.kind === 'symbol' || h.kind === 'pin') { track('schematic:select part'); pick(h.s.ref); selectedNet.value = null }
  }
  const dblclick = (e: MouseEvent) => {
    const h = hitAt(e)
    if (!h) { track('schematic:fit'); return fit() }
    if (h.kind !== 'symbol' || h.s.power) return
    const b = board.value, c = b?.board?.components.find(x => x.ref === h.s.ref)
    if (!c) return flash(b?.board ? `${h.s.ref} isn't on ${b.path}` : `No board to show ${h.s.ref} on`)
    track('schematic:probe pcb')
    focusPcb(mid(c.bbox))
  }

  const onKey = (e: KeyboardEvent) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return // the browser's own: find, page zoom, history
    const c = v.current, step = 0.15 * Math.min(c.w, c.h) / c.s
    const pan = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key]
    if (pan) { c.x += pan[0]; c.y += pan[1]; auto.current = false; apply() }
    else if (e.key === 'f' || e.key === 'F') { track('schematic:fit'); fit() }
    else if (e.key === '+' || e.key === '=') zoom(1.25)
    else if (e.key === '-' || e.key === '_') zoom(0.8)
    else if (e.key === 'Escape') { pick(null); selectedNet.value = null; setTip(null) }
    else return
    e.preventDefault()
  }

  // only a net this sheet has dims it: a net from another sheet or the board would dim the drawing and
  // light nothing up
  const wantNet = selectedNet.value
  const sheetNet = wantNet !== null && m.byName.has(wantNet) ? wantNet : null
  const sheet = useMemo(() => <Sheet sch={sch} m={m} net={sheetNet} path={path} />, [sch, m, sheetNet, path, files.value])
  // the panel's callbacks only read refs, so a memoized panel stays correct while the tooltip moves
  const panel = useMemo(() => <Panel u={u} sch={sch} nets={nets} issues={issues} showRef={showRef} showNet={showNet} pick={pick} />, [u, sch, nets, issues])
  const selBox = ref ? m.refBox.get(ref) : undefined

  return (
    <div class={`sch-wrap ${side}`} ref={wrap}>
      <div class="sch-canvas">
        <svg ref={svg} class="sch" tabIndex={0} role="application" aria-roledescription="schematic" aria-label={`Schematic ${path}. Arrows pan, plus and minus zoom, F fits, Escape clears the selection.`}
          onKeyDown={onKey} onDblClick={dblclick}
          onPointerDown={e => {
            if (e.button !== 0 && e.button !== 1) return
            ;(e.currentTarget as Element).setPointerCapture(e.pointerId)
            drag.current = { x: e.clientX, y: e.clientY, vx: v.current.x, vy: v.current.y, moved: false }
          }}
          onPointerMove={e => {
            const d = drag.current
            if (d) {
              const dx = e.clientX - d.x, dy = e.clientY - d.y
              if (!d.moved && Math.hypot(dx, dy) < 4) return
              if (!d.moved) { d.moved = true; setTip(null) }
              v.current.x = d.vx - dx / v.current.s; v.current.y = d.vy - dy / v.current.s
              auto.current = false
              return apply()
            }
            const h = hitAt(e), r = svg.current!.getBoundingClientRect()
            setTip(h ? { x: e.clientX - r.left, y: e.clientY - r.top, lines: tipOf(h) } : null)
          }}
          onPointerUp={e => {
            const d = drag.current
            drag.current = null
            if (d && !d.moved && e.button === 0) click(e)
          }}
          onPointerCancel={() => { drag.current = null }}
          onPointerLeave={() => setTip(null)}>
          {sheet}
          {selBox && <rect class="sel-box" x={selBox[0][0] - 0.6} y={selBox[0][1] - 0.6} width={selBox[1][0] - selBox[0][0] + 1.2} height={selBox[1][1] - selBox[0][1] + 1.2} />}
        </svg>
        {tip && (
          <div class="sch-tip" style={tip.x > v.current.w - 240 ? { right: `${v.current.w - tip.x + 12}px`, top: `${tip.y + 14}px` } : { left: `${tip.x + 14}px`, top: `${tip.y + 14}px` }}>
            {tip.lines.map((l, i) => <div key={i} class={i ? 'dim' : ''}>{l}</div>)}
          </div>
        )}
      </div>
      {u.panel.value && panel}
    </div>
  )
}

// --- side panel ------------------------------------------------------------------------------------

function Panel({ u, sch, nets, issues, showRef, showNet, pick }: {
  u: Ui; sch: Schematic; nets: Net[]; issues: ErcIssue[]; showRef: (r: string) => void; showNet: (n: string) => void; pick: (r: string | null) => void
}) {
  const [filter, setFilter] = useState('')
  const tab = u.tab.value
  const choose = (t: Tab) => { u.tab.value = t; remember(u) }
  const parts = useMemo(() => {
    const seen = new Map<string, SchSymbol>()
    for (const s of sch.symbols) if (!s.power && !seen.has(s.ref)) seen.set(s.ref, s)
    return [...seen.values()].sort((a, b) => naturalCompare(a.ref, b.ref))
  }, [sch])
  const f = filter.trim().toLowerCase()
  const hit = (...fields: (string | undefined)[]) => fields.some(x => x?.toLowerCase().includes(f))
  const shownNets = useMemo(() => [...nets].sort((a, b) => naturalCompare(a.name, b.name))
    .filter(n => !f || hit(n.name) || n.pins.some(p => p.ref.toLowerCase() === f)), [nets, f])
  const shownParts = useMemo(() => (f ? parts.filter(s => hit(s.ref, s.value, s.footprint)) : parts), [parts, f])
  // errors first, then warnings, each in the order the rules ran
  const shownIssues = useMemo(() => (f ? issues.filter(i => hit(i.message, i.net) || (i.refs ?? []).some(r => hit(r))) : issues)
    .slice().sort((a, b) => +(a.severity !== 'error') - +(b.severity !== 'error')), [issues, f])
  const errors = issues.filter(i => i.severity === 'error').length
  const row = (on: () => void) => ({ tabIndex: 0, onClick: on, onKeyDown: (e: KeyboardEvent) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); on() } } })
  return (
    <aside class="sch-panel" aria-label="schematic lists">
      <nav class="tabs" role="tablist">
        {([['erc', `ERC${issues.length ? ` ${issues.length}` : ''}`], ['nets', `Nets ${nets.length}`], ['parts', `Parts ${parts.length}`]] as const).map(([t, l]) => (
          <button key={t} role="tab" aria-selected={tab === t} class={`${tab === t ? 'on' : ''}${t === 'erc' && errors ? ' bad' : ''}`} onClick={() => choose(t)}>{l}</button>
        ))}
      </nav>
      <div class="sch-filter"><input type="search" placeholder="filter parts, nets, ERC" aria-label="filter this sheet's lists" value={filter} onInput={e => setFilter((e.target as HTMLInputElement).value)} /></div>
      <div class="tab-body">
        {tab === 'erc' && <>
          {!issues.length && <div class="empty ok">No electrical-rule issues.</div>}
          {issues.length > 0 && !shownIssues.length && <div class="empty">No issues match “{filter.trim()}”.</div>}
          <ul class="sch-list">
            {shownIssues.map((i, k) => (
              <li key={k} {...row(() => u.goto?.(i))} title={[i.refs?.join(', '), i.net].filter(Boolean).join(' · ')}>
                <span class={i.severity === 'error' ? 'bad' : 'warn'} aria-label={i.severity}>{i.severity === 'error' ? '✖' : '▲'}</span>
                <span>{i.message}</span>
              </li>
            ))}
          </ul>
          {sch.warnings.length > 0 && <div class="sch-warnings dim small">{sch.warnings.map((w, k) => <div key={k}>{w}</div>)}</div>}
        </>}
        {tab === 'nets' && <>
          {!nets.length ? <div class="empty">No nets: nothing is wired yet.</div>
            : !shownNets.length && <div class="empty">No nets match “{filter.trim()}”.</div>}
          <ul class="sch-list">
            {shownNets.map(n => (
              <li key={n.name} class={selectedNet.value === n.name ? 'on' : ''} title={n.pins.map(p => `${p.ref}.${p.pin}`).join(' ')}
                {...row(() => { track('schematic:select net'); selectedNet.value = n.name; pick(null); showNet(n.name) })}>
                <span class="mono grow">{n.name}</span><span class="dim small">{n.pins.length}</span>
              </li>
            ))}
          </ul>
        </>}
        {tab === 'parts' && (parts.length ? (
          shownParts.length ? (
            <table class="grid-table sch-parts">
              <thead><tr><th>ref</th><th>value</th><th>footprint</th></tr></thead>
              <tbody>
                {shownParts.map(s => (
                  <tr key={s.ref} class={`${selectedRef.value === s.ref ? 'on' : ''}${s.dnp ? ' dim' : ''}`} {...row(() => { track('schematic:select part'); pick(s.ref); selectedNet.value = null; showRef(s.ref) })}>
                    <td class="mono">{s.ref}</td><td>{s.value}</td><td class="dim" title={s.footprint}>{s.footprint.split(':').pop() || '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : <div class="empty">No parts match “{filter.trim()}”.</div>
        ) : <div class="empty">No parts on this sheet.</div>)}
      </div>
    </aside>
  )
}

// --- header -------------------------------------------------------------------------------------------

/** Header tools: which schematic, Fit, the ERC badge and the side-panel toggle. */
export function SchematicHeader({ id = 'schematic' }: { id?: string }) {
  const u = ui(id)
  const all = files.value.filter(f => /\.kicad_sch$/i.test(f))
  const st = schematic.value
  const issues = st?.erc ?? []
  const errors = issues.filter(i => i.severity === 'error')
  return (
    <>
      {all.length > 1 && (
        <select aria-label="schematic" value={schematicPath.value ?? ''} onChange={e => { track('schematic:choose'); schematicChoice.value = (e.target as HTMLSelectElement).value }}>
          {all.map(f => <option key={f} value={f}>{f}</option>)}
        </select>
      )}
      {all.length === 1 && <span class="area-file dim small">{all[0]}</span>}
      <button disabled={!st?.sch} onClick={() => { track('schematic:fit'); u.fit?.() }} title="fit the sheet (F, or double-click empty space)">Fit</button>
      {st?.sch && (
        <button class={errors.length ? 'bad' : issues.length ? 'warn' : 'ok'} title={`${errors.length} errors, ${issues.length - errors.length} warnings`}
          onClick={() => {
            u.panel.value = true; u.tab.value = 'erc'; remember(u)
            const first = errors[0] ?? issues[0]
            if (first) u.goto?.(first)
          }}>
          {errors.length ? `✖ ${errors.length}` : issues.length ? `▲ ${issues.length}` : 'ERC ✓'}
        </button>
      )}
      <button class={u.panel.value ? 'on right' : 'right'} aria-pressed={u.panel.value} title="ERC, nets and parts" onClick={() => { track('schematic:panel'); u.panel.value = !u.panel.value; remember(u) }}>☰</button>
    </>
  )
}
