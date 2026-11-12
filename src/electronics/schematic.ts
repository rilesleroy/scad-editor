// KiCad schematics (.kicad_sch, KiCad 6+): symbols with their pins, wires, labels and junctions, a
// netlist from them, and electrical-rule checks. Coordinates stay as KiCad stores them on the sheet:
// millimetres, X right, Y DOWN (an SVG's frame), so a viewer can draw them directly.
// ponytail: one sheet only. Hierarchical sheets are listed (with their pins as connection points) but
// not descended into; follow Sheetfile and prefix nets with the sheet path if hierarchies matter.
import { kid, kids, num, read, xy, type S, type Vec2 } from '../lang/kicad'

export type SchPin = {
  number: string
  name: string
  /** connection point on the sheet */
  at: Vec2
  /** KiCad electrical type: input output bidirectional tri_state passive free unspecified power_in power_out open_collector open_emitter no_connect */
  type: string
  hidden: boolean
}
/** Symbol body drawing, already placed on the sheet (unit, rotation, mirror applied). */
export type SchGraphic = {
  kind: 'polyline' | 'rect' | 'circle' | 'arc' | 'text' | 'pin'
  /** polyline: the points; rect: two corners; circle: [centre, [r, 0]]; arc: [start, mid, end]; text: [at]; pin: [connection point, body end] */
  points: Vec2[]
  fill: 'none' | 'outline' | 'background'
  width: number
  text?: string
  size?: number
  /** fields: placement as KiCad draws them (own justify and angle composed with the symbol's rotation and mirror), in the
   *  drawn text's frame: along it (start = text runs from the point) and across it (top = text below the point) */
  anchor?: 'start' | 'middle' | 'end'
  vAnchor?: 'top' | 'middle' | 'bottom'
  /** reads bottom to top */
  vertical?: boolean
}
export type SchSymbol = {
  ref: string
  value: string
  libId: string
  footprint: string
  at: Vec2
  /** degrees, as KiCad stores it (0, 90, 180, 270), counter-clockwise on screen */
  rot: number
  mirror: '' | 'x' | 'y'
  unit: number
  /** units the library symbol has: multi-unit references carry the unit letter (U1A) */
  units: number
  uuid: string
  pins: SchPin[]
  /** the library symbol's (pin_numbers hide) / (pin_names hide) flags, inverted */
  pinNumbers: boolean
  pinNames: boolean
  /** a power symbol (#PWR / #FLG): names a net, isn't a part */
  power: boolean
  dnp: boolean
  inBom: boolean
  onBoard: boolean
  fields: Record<string, string>
  graphics: SchGraphic[]
}
export type SchWire = { points: Vec2[]; bus: boolean }
export type SchLabel = { text: string; at: Vec2; rot: number; kind: 'local' | 'global' | 'hierarchical'; /** glyph height, mm */ size: number }
export type SchSheet = { name: string; file: string; at: Vec2; size: Vec2; /** sheet pins: connection points on this sheet */ pins: { name: string; at: Vec2 }[] }
export type Schematic = {
  /** file format date: 20211123 KiCad 6, 20230121 KiCad 7, 20231120 KiCad 8; 0 when missing */
  version: number
  title: string
  /** paper size, mm */
  paper: Vec2
  symbols: SchSymbol[]
  wires: SchWire[]
  /** wire end, bus end */
  busEntries: [Vec2, Vec2][]
  junctions: Vec2[]
  noConnects: Vec2[]
  labels: SchLabel[]
  texts: { text: string; at: Vec2; size: number }[]
  sheets: SchSheet[]
  warnings: string[]
}
/** A net: named the way KiCad names it on the board (power/global labels as is, local labels "/NAME", else "Net-(D1-K)" / "Net-(R1-Pad2)"). */
export type Net = {
  name: string
  pins: { ref: string; pin: string; name: string; type: string }[]
  /** indexes into Schematic.wires that belong to it (for highlighting) */
  wires: number[]
  /** connection points (pin ends, wire ends, labels) on it */
  points: Vec2[]
}
export type ErcIssue = { severity: 'error' | 'warning'; message: string; at?: Vec2; refs?: string[]; net?: string }

// --- parsing ------------------------------------------------------------------------------------

const str = (x: S | undefined) => (typeof x === 'string' ? x : '')
const pt = (l: S[] | undefined): Vec2 => xy(l) ?? [0, 0]
const r4 = (v: number) => Math.round(v * 1e4) / 1e4 || 0 // grid-exact values, no -0
const yes = (l: S[], name: string, d: boolean) => { const v = kid(l, name)?.[1]; return v === 'yes' ? true : v === 'no' ? false : d }
// KiCad 6/7 write a bare `hide` atom, KiCad 8+ `(hide yes)`
const hides = (l: S[], from: number) => l.slice(from).includes('hide') || kid(l, 'hide')?.[1] === 'yes'
const fieldHidden = (p: S[]) => hides(p, 3) || hides(kid(p, 'effects') ?? [], 1)
const fontSize = (l: S[]) => num(kid(kid(kid(l, 'effects') ?? [], 'font') ?? [], 'size')?.[1], 1.27)

const PAPER: Record<string, Vec2> = {
  A5: [210, 148], A4: [297, 210], A3: [420, 297], A2: [594, 420], A1: [841, 594], A0: [1189, 841],
  A: [279.4, 215.9], B: [431.8, 279.4], C: [558.8, 431.8], D: [863.6, 558.8], E: [1117.6, 863.6],
  USLetter: [279.4, 215.9], USLegal: [355.6, 215.9], USLedger: [431.8, 279.4],
}
function paper(l: S[] | undefined): Vec2 {
  if (!l) return PAPER.A4
  if (l[1] === 'User') return [num(l[2], 297), num(l[3], 210)]
  const p = PAPER[str(l[1])] ?? PAPER.A4
  return l.includes('portrait') ? [p[1], p[0]] : p
}

type LibSym = { power: boolean; units: number; pinNumbers: boolean; pinNames: boolean; parts: { unit: number; style: number; items: S[][] }[] }

/** The embedded symbol library (KiCad keeps a copy of every used symbol in the schematic). */
function library(sch: S[]): Map<string, LibSym> {
  const raw = new Map(kids(kid(sch, 'lib_symbols') ?? [], 'symbol').map(s => [str(s[1]), s] as const))
  const out = new Map<string, LibSym>()
  const get = (name: string, depth = 0): LibSym | undefined => {
    const s = raw.get(name)
    if (!s || depth > 8) return out.get(name)
    // sub-symbols "Name_U_S": unit U (0 = drawn in every unit), body style S (0 = every style, 2 = De Morgan)
    const parts = kids(s, 'symbol').map(u => {
      const m = /_(\d+)_(\d+)$/.exec(str(u[1]))
      return { unit: m ? +m[1] : 0, style: m ? +m[2] : 0, items: u.filter((x): x is S[] => Array.isArray(x)) }
    })
    const ext = str(kid(s, 'extends')?.[1]), lib = name.includes(':') ? name.slice(0, name.indexOf(':') + 1) : ''
    const parent = ext ? get(lib + ext, depth + 1) ?? get(ext, depth + 1) : undefined
    const all = parts.length ? parts : parent?.parts ?? []
    const shown = (k: string, d = true) => { const f = kid(s, k); return f ? !hides(f, 1) : d }
    const l: LibSym = {
      power: !!kid(s, 'power') || !!parent?.power, units: Math.max(1, ...all.map(p => p.unit)), parts: all,
      pinNumbers: shown('pin_numbers', parent?.pinNumbers), pinNames: shown('pin_names', parent?.pinNames),
    }
    out.set(name, l)
    return l
  }
  for (const name of raw.keys()) get(name)
  return out
}

/** Library point (Y-up) → sheet: flip Y, rotate counter-clockwise on screen, then mirror on the sheet (KiCad's order). */
function placer(at: Vec2, rot: number, mirror: string) {
  const k = ((Math.round(rot / 90) % 4) + 4) % 4
  return (p: Vec2): Vec2 => {
    let x = p[0], y = -p[1]
    for (let i = 0; i < k; i++) [x, y] = [y, -x]
    if (mirror === 'x') y = -y
    if (mirror === 'y') x = -x
    return [r4(at[0] + x), r4(at[1] + y)]
  }
}

/** How KiCad draws a symbol field (SCH_FIELD::GetBoundingBox, then centred text): the text box sits off its point by the
 *  field's own justify and angle, the symbol's rotation and mirror then turn that box, and the text reads along its long
 *  side. So a left-justified field runs leftwards on a mirrored symbol and turns vertical on a rot-90 one. */
function fieldPlacement(p: S[], rot: number, mirror: string): Pick<SchGraphic, 'anchor' | 'vAnchor' | 'vertical'> {
  const j = kid(kid(p, 'effects') ?? [], 'justify')?.slice(1) ?? []
  const k = ((Math.round(num(kid(p, 'at')?.[3]) / 90 + rot / 90) % 4) + 4) % 4
  // the box's side of the point, sheet frame (+y down), turned the way placer() turns lib points
  let x = j.includes('left') ? 1 : j.includes('right') ? -1 : 0, y = j.includes('top') ? 1 : j.includes('bottom') ? -1 : 0
  for (let i = 0; i < k; i++) [x, y] = [y, -x]
  if (mirror === 'x') y = -y
  if (mirror === 'y') x = -x
  // vertical text reads upwards (-y) and its own "down" is the sheet's +x
  const vertical = k % 2 === 1, [along, across] = vertical ? [-y, x] : [x, y]
  return { anchor: along > 0 ? 'start' : along < 0 ? 'end' : 'middle', vAnchor: across > 0 ? 'top' : across < 0 ? 'bottom' : 'middle', vertical }
}

function graphic(g: S[], place: (p: Vec2) => Vec2): SchGraphic | null {
  const ft = str(kid(kid(g, 'fill') ?? [], 'type')?.[1])
  const fill: SchGraphic['fill'] = ft === 'outline' ? 'outline' : ft === 'background' || ft === 'color' ? 'background' : 'none'
  const width = num(kid(kid(g, 'stroke') ?? [], 'width')?.[1])
  const base = { fill, width }
  switch (g[0]) {
    case 'polyline':
    case 'bezier': // ponytail: drawn through its control points
      return { kind: 'polyline', points: kids(kid(g, 'pts') ?? [], 'xy').map(p => place(pt(p))), ...base }
    case 'rectangle': return { kind: 'rect', points: [place(pt(kid(g, 'start'))), place(pt(kid(g, 'end')))], ...base }
    case 'circle': return { kind: 'circle', points: [place(pt(kid(g, 'center'))), [num(kid(g, 'radius')?.[1]), 0]], ...base }
    case 'arc': {
      const m = kid(g, 'mid'), s = place(pt(kid(g, 'start'))), e = place(pt(kid(g, 'end')))
      return m ? { kind: 'arc', points: [s, place(pt(m)), e], ...base } : { kind: 'polyline', points: [s, e], ...base }
    }
    case 'text': return { kind: 'text', points: [place(pt(kid(g, 'at')))], ...base, text: str(g[1]), size: fontSize(g) }
  }
  return null
}

export function parseSchematic(text: string): Schematic {
  const sch = read(text).find(x => Array.isArray(x) && x[0] === 'kicad_sch') as S[] | undefined
  if (!sch) throw new Error('not a KiCad schematic (.kicad_sch)')
  const warnings: string[] = []
  const lib = library(sch)
  // KiCad 6 keeps references in one table keyed by symbol path; KiCad 7+ inside each symbol
  const legacy = new Map<string, string>()
  for (const p of kids(kid(sch, 'symbol_instances') ?? [], 'path')) legacy.set(str(p[1]).split('/').pop()!, str(kid(p, 'reference')?.[1]))

  const symbols: SchSymbol[] = kids(sch, 'symbol').map(s => {
    const libId = str(kid(s, 'lib_id')?.[1])
    const l = lib.get(str(kid(s, 'lib_name')?.[1]) || libId)
    if (!l) warnings.push(`symbol ${libId} is missing from lib_symbols`)
    const a = kid(s, 'at'), at = pt(a), rot = num(a?.[3]), m = str(kid(s, 'mirror')?.[1])
    const mirror = m === 'x' || m === 'y' ? m : ''
    const unit = num(kid(s, 'unit')?.[1], 1)
    // De Morgan body: KiCad 6-8 write (convert 2), KiCad 9 (body_style 2)
    const style = num(kid(s, 'body_style')?.[1] ?? kid(s, 'convert')?.[1], 1)
    const place = placer(at, rot, mirror)
    const fields: Record<string, string> = {}, graphics: SchGraphic[] = [], pins: SchPin[] = []
    const props = kids(s, 'property')
    for (const p of props) fields[str(p[1])] = str(p[2])
    const inst = kid(kid(kids(s, 'instances').flatMap(i => kids(i, 'project'))[0] ?? [], 'path') ?? [], 'reference')?.[1]
    const ref = str(inst) || legacy.get(str(kid(s, 'uuid')?.[1])) || fields.Reference || '?'
    for (const part of l?.parts ?? []) {
      if ((part.unit && part.unit !== unit) || (part.style && part.style !== style)) continue
      for (const g of part.items) {
        if (g[0] !== 'pin') { const gr = graphic(g, place); if (gr) graphics.push(gr); continue }
        const pa = kid(g, 'at'), p0 = pt(pa), ang = (num(pa?.[3]) * Math.PI) / 180, len = num(kid(g, 'length')?.[1])
        const name = str(kid(g, 'name')?.[1]), pin: SchPin = {
          number: str(kid(g, 'number')?.[1]), name: name === '~' ? '' : name, at: place(p0), type: str(g[1]), hidden: hides(g, 3),
        }
        pins.push(pin)
        if (!pin.hidden) graphics.push({ kind: 'pin', points: [pin.at, place([p0[0] + len * Math.cos(ang), p0[1] + len * Math.sin(ang)])], fill: 'none', width: 0, text: pin.name })
      }
    }
    // fields carry their own absolute sheet position
    for (const p of props) {
      if (fieldHidden(p) || !str(p[2])) continue
      const multi = p[1] === 'Reference' && (l?.units ?? 1) > 1
      graphics.push({
        kind: 'text', points: [pt(kid(p, 'at'))], fill: 'none', width: 0, text: multi ? ref + String.fromCharCode(64 + unit) : p[1] === 'Reference' ? ref : str(p[2]),
        size: fontSize(p), ...fieldPlacement(p, rot, mirror),
      })
    }
    return {
      ref, value: fields.Value ?? '', libId, footprint: fields.Footprint ?? '', at, rot, mirror, unit, units: l?.units ?? 1, uuid: str(kid(s, 'uuid')?.[1]), pins,
      pinNumbers: l?.pinNumbers ?? true, pinNames: l?.pinNames ?? true,
      power: !!l?.power, dnp: yes(s, 'dnp', false), inBom: yes(s, 'in_bom', true), onBoard: yes(s, 'on_board', true), fields, graphics,
    }
  })

  const labels: SchLabel[] = (['label', 'global_label', 'hierarchical_label'] as const).flatMap(k =>
    kids(sch, k).map(l => ({ text: str(l[1]), at: pt(kid(l, 'at')), rot: num(kid(l, 'at')?.[3]), kind: k === 'label' ? 'local' as const : k === 'global_label' ? 'global' as const : 'hierarchical' as const, size: fontSize(l) })))
  const sheets: SchSheet[] = kids(sch, 'sheet').map(sh => {
    const prop = (...names: string[]) => str(kids(sh, 'property').find(p => names.includes(str(p[1])))?.[2])
    return {
      name: prop('Sheetname', 'Sheet name'), file: prop('Sheetfile', 'Sheet file'), at: pt(kid(sh, 'at')), size: pt(kid(sh, 'size')),
      pins: kids(sh, 'pin').map(p => ({ name: str(p[1]), at: pt(kid(p, 'at')) })),
    }
  })
  if (sheets.length) warnings.push(`${sheets.length} hierarchical sheet(s) not followed: only this sheet's nets are checked`)
  const wire = (bus: boolean) => (w: S[]): SchWire => ({ points: kids(kid(w, 'pts') ?? [], 'xy').map(pt), bus })
  return {
    version: num(kid(sch, 'version')?.[1]),
    title: str(kid(kid(sch, 'title_block') ?? [], 'title')?.[1]),
    paper: paper(kid(sch, 'paper')),
    symbols,
    wires: [...kids(sch, 'wire').map(wire(false)), ...kids(sch, 'bus').map(wire(true))],
    busEntries: kids(sch, 'bus_entry').map(e => { const a = pt(kid(e, 'at')), d = pt(kid(e, 'size')); return [a, [r4(a[0] + d[0]), r4(a[1] + d[1])]] }),
    junctions: kids(sch, 'junction').map(j => pt(kid(j, 'at'))),
    noConnects: kids(sch, 'no_connect').map(j => pt(kid(j, 'at'))),
    labels,
    texts: kids(sch, 'text').map(t => ({ text: str(t[1]), at: pt(kid(t, 'at')), size: fontSize(t) })),
    sheets,
    warnings,
  }
}

// --- connectivity ---------------------------------------------------------------------------------

type Node = { pts: Vec2[]; wire?: number; sym?: SchSymbol; pin?: SchPin; label?: SchLabel; sheetPin?: boolean }
type Group = { nodes: number[]; net: Net; names: string[] }
type Graph = { nodes: Node[]; local: number[]; group: Group[]; groups: Group[]; at: Map<string, number[]>; onWire: Set<string> }

const key = (p: Vec2) => `${Math.round(p[0] * 1000)},${Math.round(p[1] * 1000)}`
const nat = (a: string, b: string) => a.localeCompare(b, undefined, { numeric: true })
// KiCad picks net names by plain code-unit order (wxString <), not natural order: "R10" < "R9", "Vout" < "adc_in"
const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0)

/** Strictly inside segment a–b (ends match by position instead). */
function inside(p: Vec2, a: Vec2, b: Vec2) {
  const dx = b[0] - a[0], dy = b[1] - a[1], l2 = dx * dx + dy * dy
  if (l2 < 1e-12) return false
  const t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2
  return t > 0 && t < 1 && Math.abs((p[0] - a[0]) * dy - (p[1] - a[1]) * dx) / Math.sqrt(l2) < 1e-3
}

type Seg = { a: Vec2; b: Vec2; /** index into Schematic.wires */ w: number }

/** Wire segments bucketed by bounding box in a uniform grid (cell ≈ the median segment), so a point
 *  only tests the segment in its own cell and the eight around it — not every segment on the sheet. */
function segmentIndex(segs: Seg[]) {
  const ext = segs.map(s => Math.max(Math.abs(s.b[0] - s.a[0]), Math.abs(s.b[1] - s.a[1]))).sort((a, b) => a - b)
  const cell = Math.max(0.5, ext[ext.length >> 1] ?? 1)
  const key = (x: number, y: number) => x * 1048576 + y
  const cells = new Map<number, number[]>(), large: number[] = []
  segs.forEach((s, i) => {
    const x0 = Math.floor(Math.min(s.a[0], s.b[0]) / cell), x1 = Math.floor(Math.max(s.a[0], s.b[0]) / cell)
    const y0 = Math.floor(Math.min(s.a[1], s.b[1]) / cell), y1 = Math.floor(Math.max(s.a[1], s.b[1]) / cell)
    // a sheet-long segment would fill thousands of cells: test that one against every point instead
    if ((x1 - x0 + 1) * (y1 - y0 + 1) > 4096) { large.push(i); return }
    for (let x = x0; x <= x1; x++) for (let y = y0; y <= y1; y++) {
      const k = key(x, y), l = cells.get(k)
      if (l) l.push(i); else cells.set(k, [i])
    }
  })
  return (p: Vec2) => {
    const x = Math.floor(p[0] / cell), y = Math.floor(p[1] / cell), out = [...large]
    for (let i = x - 1; i <= x + 1; i++) for (let j = y - 1; j <= y + 1; j++) out.push(...(cells.get(key(i, j)) ?? []))
    return out
  }
}

/** The net a pin joins by name alone: power symbols by their value (KiCad 8+; 6/7 by their pin name), hidden power-input pins by their pin name. */
const globalName = (sym: SchSymbol, pin: SchPin, legacy: boolean) =>
  pin.type !== 'power_in' ? '' : sym.power ? (legacy ? pin.name : sym.value) : pin.hidden ? pin.name : ''

/** KiCad's name for a net a pin drives (SCH_PIN::GetDefaultNetName). KiCad 6: "Net-(R1-Pad2)". KiCad 7+ uses the pin name when
 *  it has one, with the unit letter, adding "-Pad<n>" when unconnected or another pin shares the name: "Net-(U1A-SDA)",
 *  "unconnected-(U2-NC-Pad6)". Unannotated parts ("R?") go by the symbol's uuid so they can't collide. */
function pinNetName(sym: SchSymbol, pin: SchPin, nc: boolean, named: boolean) {
  const pre = nc ? 'unconnected-(' : 'Net-('
  if (sym.ref.endsWith('?')) return `${pre}${sym.uuid}-Pad${pin.number})`
  if (!named || !pin.name || pin.name === pin.number) return `${pre}${sym.ref}-Pad${pin.number})`
  const dup = sym.pins.some(p => p.name === pin.name && p.number !== pin.number && p.type !== 'no_connect')
  const unit = sym.units > 1 ? String.fromCharCode(64 + sym.unit) : ''
  return `${pre}${sym.ref}${unit}-${pin.name.replace(/\//g, '{slash}')}${nc || dup ? `-Pad${pin.number}` : ''})`
}

const graphs = new WeakMap<Schematic, Graph>()
function graph(s: Schematic): Graph {
  const cached = graphs.get(s)
  if (cached) return cached
  const nodes: Node[] = []
  // files before KiCad 7 name nets by pin number only; before KiCad 8 power symbols by their pin name
  const named = !(s.version > 0 && s.version < 20230121), legacy = s.version > 0 && s.version < 20231120
  const globalOf = (n: Node) => (n.sym && n.pin ? globalName(n.sym, n.pin, legacy) : '')
  s.wires.forEach((w, i) => { if (!w.bus) nodes.push({ pts: w.points, wire: i }) }) // ponytail: buses carry no nets
  for (const sym of s.symbols) for (const pin of sym.pins) nodes.push({ pts: [pin.at], sym, pin })
  for (const label of s.labels) nodes.push({ pts: [label.at], label })
  for (const j of s.junctions) nodes.push({ pts: [j] })
  // each end of a bus entry on its own, like a junction: the wire end has company, but two entries meeting on one bus point
  // don't short their wires together
  for (const [a, b] of s.busEntries) nodes.push({ pts: [a] }, { pts: [b] })
  for (const sh of s.sheets) for (const p of sh.pins) nodes.push({ pts: [p.at], sheetPin: true })

  const up = nodes.map((_, i) => i)
  const find = (i: number): number => { while (up[i] !== i) i = up[i] = up[up[i]]; return i }
  const join = (a: number, b: number) => { up[find(a)] = find(b) }
  const at = new Map<string, number[]>(), where = new Map<string, Vec2>()
  nodes.forEach((n, i) => n.pts.forEach(p => {
    const k = key(p), l = at.get(k)
    if (!l) { at.set(k, [i]); where.set(k, p) } else if (!l.includes(i)) l.push(i)
  }))
  for (const l of at.values()) for (const i of l) join(l[0], i)
  // anything ending on a wire's middle joins it (T); wires crossing mid-span don't, unless a junction sits there
  const onWire = new Set<string>()
  const segs: Seg[] = []
  nodes.forEach((n, w) => { if (n.wire !== undefined) for (let i = 1; i < n.pts.length; i++) segs.push({ a: n.pts[i - 1], b: n.pts[i], w }) })
  if (segs.length) {
    const near = segmentIndex(segs)
    for (const [k, p] of where) for (const i of near(p)) {
      const s = segs[i]
      if (!inside(p, s.a, s.b)) continue
      onWire.add(k)
      join(at.get(k)![0], s.w)
    }
  }
  const local = nodes.map((_, i) => find(i))
  // same-text labels, global labels and power names join across the sheet; local and hierarchical labels share
  // the sheet's name space (KiCad's per-sheet label cache), so "EN" of either kind is one net
  const byName = new Map<string, number>()
  nodes.forEach((n, i) => {
    const g = globalOf(n)
    const k = n.label ? (n.label.kind === 'global' ? 'g:' : 's:') + n.label.text : g ? 'g:' + g : ''
    if (!k) return
    const j = byName.get(k)
    if (j === undefined) byName.set(k, i); else join(i, j)
  })

  const byRoot = new Map<number, number[]>()
  nodes.forEach((_, i) => { const r = find(i), l = byRoot.get(r); if (l) l.push(i); else byRoot.set(r, [i]) })
  const group: Group[] = [], groups: Group[] = []
  for (const ids of byRoot.values()) {
    const ns = ids.map(i => nodes[i])
    if (!ns.some(n => n.pin || n.label)) continue
    const pinNodes = ns.filter(n => n.pin && n.sym), nc = pinNodes.length === 1
    // KiCad's driver choice (CONNECTION_SUBGRAPH::ResolveDrivers): global label > power pin > local label > hierarchical
    // label > a pin; then a power symbol's pin, names without "-Pad", plain string order. Candidates: [priority, name, on a power symbol, a pin]
    const cand: [number, string, boolean, boolean][] = []
    for (const n of ns) {
      if (n.label) cand.push(n.label.kind === 'global' ? [4, n.label.text, false, false] : [n.label.kind === 'local' ? 2 : 1, '/' + n.label.text, false, false])
      if (!n.sym || !n.pin) continue
      const g = globalOf(n)
      if (g) cand.push([3, g, n.sym.power, false])
      // "#" symbols and parts left off the board drive nothing (PRIORITY::NONE)
      else if (!n.sym.ref.startsWith('#') && n.sym.onBoard) cand.push([0, pinNetName(n.sym, n.pin, nc, named), n.sym.power, true])
    }
    const pad = (x: string) => +x.includes('-Pad')
    cand.sort((a, b) => b[0] - a[0] || +b[2] - +a[2] || pad(a[1]) - pad(b[1]) || cmp(a[1], b[1]))
    const seen = new Set<string>(), pins: Net['pins'] = []
    const allPins = pinNodes.map(n => ({ ref: n.sym!.ref, pin: n.pin!.number, name: n.pin!.name, type: n.pin!.type, power: n.sym!.power }))
      .sort((a, b) => nat(a.ref, b.ref) || nat(a.pin, b.pin))
    for (const { power, ...p } of allPins) if (!power && !seen.has(p.ref + '\0' + p.pin)) { seen.add(p.ref + '\0' + p.pin); pins.push(p) }
    // no driver at all (only "#" or off-board pins): still give the net a stable name
    const name = cand[0]?.[1] ?? (pinNodes[0] ? pinNetName(pinNodes[0].sym!, pinNodes[0].pin!, nc, named) : '')
    const pts = new Map<string, Vec2>()
    for (const n of ns) if (n.pin || n.label || n.wire !== undefined) for (const p of n.pts) pts.set(key(p), p)
    const net: Net = { name, pins, wires: ns.flatMap(n => (n.wire === undefined ? [] : [n.wire])), points: [...pts.values()] }
    const g: Group = { nodes: ids, net, names: [...new Set(cand.filter(c => !c[3]).map(c => c[1]))] }
    groups.push(g)
    for (const i of ids) group[i] = g
  }
  groups.sort((a, b) => nat(a.net.name, b.net.name))
  const out = { nodes, local, group, groups, at, onWire }
  graphs.set(s, out)
  return out
}

/** Nets of the sheet, sorted by name. Power symbols name nets but aren't listed among the pins. */
export function netlist(s: Schematic): Net[] {
  return graph(s).groups.map(g => g.net)
}

/** Electrical rules: unconnected pins, misplaced no-connect flags, undriven power, output conflicts, lone labels, dangling wires, duplicate references. */
export function erc(s: Schematic, _nets: Net[] = netlist(s)): ErcIssue[] {
  const { nodes, local, group, groups, at, onWire } = graph(s), out: ErcIssue[] = []
  const pinLabel = (n: Node) => `${n.sym!.ref} pin ${n.pin!.number}${n.pin!.name && n.pin!.name !== n.pin!.number ? ` (${n.pin!.name})` : ''}`

  const seen = new Set<string>()
  for (const sym of s.symbols) {
    if (sym.ref.endsWith('?')) { out.push({ severity: 'warning', message: `${sym.ref} (${sym.value}) is not annotated`, at: sym.at, refs: [sym.ref] }); continue }
    const k = `${sym.ref}#${sym.unit}`
    if (seen.has(k)) out.push({ severity: 'error', message: `duplicate reference ${sym.ref}`, at: sym.at, refs: [sym.ref] })
    seen.add(k)
  }

  const nc = new Set(s.noConnects.map(key))
  nodes.forEach((n, i) => {
    if (!n.pin || !n.sym) return
    const { pin, sym } = n
    if (sym.power) {
      if (!local.some((r, j) => j !== i && r === local[i])) out.push({ severity: 'error', message: `power symbol ${sym.value} (${sym.ref}) is not connected`, at: pin.at, refs: [sym.ref] })
      return
    }
    // hidden power pins connect by name; no_connect-type pins may float
    if (pin.type === 'no_connect' || (pin.hidden && pin.type === 'power_in')) return
    const g = group[i]
    const linked = g.nodes.some(j => j !== i && (nodes[j].pin || nodes[j].sheetPin || (nodes[j].label && nodes[j].label!.kind !== 'local')))
    const flagged = nc.has(key(pin.at))
    if (!linked && !flagged) out.push({ severity: 'error', message: `${pinLabel(n)} is not connected`, at: pin.at, refs: [sym.ref], net: g.net.name })
    if (linked && flagged) out.push({ severity: 'warning', message: `no-connect flag on ${pinLabel(n)}, which is connected`, at: pin.at, refs: [sym.ref], net: g.net.name })
  })
  for (const p of s.noConnects) if (!(at.get(key(p)) ?? []).some(i => nodes[i].pin)) out.push({ severity: 'warning', message: 'no-connect flag is not on a pin', at: p })

  for (const g of groups) {
    const pins = g.nodes.map(i => nodes[i]).filter(n => n.pin)
    const name = g.net.name, refs = (l: Node[]) => [...new Set(l.filter(n => !n.sym!.power).map(n => n.sym!.ref))]
    const inputs = pins.filter(n => n.pin!.type === 'power_in')
    if (inputs.length && !pins.some(n => n.pin!.type === 'power_out')) {
      const shown = inputs.find(n => !n.sym!.power) ?? inputs[0]
      out.push({ severity: 'error', message: `power input not driven on ${name}: add a power output or a PWR_FLAG`, at: shown.pin!.at, refs: refs(inputs), net: name })
    }
    // PWR_FLAG only declares a net driven, it isn't a second source
    const drivers = pins.filter(n => !n.sym!.power && (n.pin!.type === 'output' || n.pin!.type === 'power_out'))
    if (drivers.length > 1) out.push({ severity: 'error', message: `${drivers.map(pinLabel).join(', ')} are outputs driving ${name} together`, at: drivers[1].pin!.at, refs: refs(drivers), net: name })
    if (g.names.length > 1) out.push({ severity: 'warning', message: `${g.names.join(' and ')} are connected together; the net is called ${name}`, at: g.net.points[0], net: name })
    // a bus label ("D[0..7]", "{BUS}") sits on a bus, which carries no pins here (KiCad skips buses too)
    if (pins.length <= 1) for (const i of g.nodes) {
      const l = nodes[i].label
      if (l && !/\[[^\]]*\.\.[^\]]*\]|\{.*\}/.test(l.text)) out.push({ severity: 'warning', message: `label ${l.text} connects to nothing else`, at: l.at, net: name })
    }
  }

  nodes.forEach((n, i) => {
    if (n.wire === undefined || !n.pts.length) return
    for (const p of new Map([n.pts[0], n.pts[n.pts.length - 1]].map(p => [key(p), p])).values()) {
      const k = key(p)
      if (!onWire.has(k) && !nc.has(k) && (at.get(k) ?? []).every(j => j === i)) out.push({ severity: 'warning', message: 'wire end is not connected', at: p })
    }
  })
  return out
}
