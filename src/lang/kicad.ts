// KiCad boards (.kicad_pcb, KiCad 6+ s-expressions; KiCad 5's `module` also read) as data for
// models: outline (Edge.Cuts) with cutouts, drilled holes and component boxes. KiCad's Y axis
// points down; everything here is Y-up and shifted so the board's outline starts at [0, 0].

export type S = string | S[]

/** S-expression reader: lists, quoted strings (escapes \\n \\r \\t \\" \\\\ decoded, others kept literal), atoms. */
export function read(text: string): S[] {
  const root: S[] = [], stack: S[][] = [root]
  let i = 0
  while (i < text.length) {
    const c = text[i]
    if (c === '(') { const l: S[] = []; stack[stack.length - 1].push(l); stack.push(l); i++ }
    else if (c === ')') { if (stack.length > 1) stack.pop(); i++ }
    else if (c === '"') {
      let s = ''
      // KiCad writes a multi-line text's newlines as \n
      for (i++; i < text.length && text[i] !== '"'; i++) {
        if (text[i] !== '\\' || i + 1 >= text.length) { s += text[i]; continue }
        const e = text[++i]
        s += e === 'n' ? '\n' : e === 'r' ? '\r' : e === 't' ? '\t' : e === '"' || e === '\\' ? e : '\\' + e
      }
      stack[stack.length - 1].push(s)
      i++
    } else if (/\s/.test(c)) i++
    else {
      const j = i
      while (i < text.length && !/[\s()"]/.test(text[i])) i++
      stack[stack.length - 1].push(text.slice(j, i))
    }
  }
  return root
}

export const head = (l: S) => (Array.isArray(l) ? l[0] : undefined)
export const kids = (l: S[], name: string) => l.filter((x): x is S[] => Array.isArray(x) && x[0] === name)
export const kid = (l: S[], name: string) => kids(l, name)[0]
export const num = (x: S | undefined, d = 0) => (typeof x === 'string' && x !== '' && Number.isFinite(+x) ? +x : d)
export const xy = (l: S[] | undefined): [number, number] | null => (l ? [num(l[1]), num(l[2])] : null)
export const layerOf = (l: S[]) => { const v = kid(l, 'layer')?.[1]; return typeof v === 'string' ? v : '' }

export type Vec2 = [number, number]
export type Component = {
  ref: string
  footprint: string
  value: string
  side: 'top' | 'bottom'
  /** footprint origin and rotation (degrees, counter-clockwise) */
  at: Vec2
  rot: number
  /** courtyard rectangle in the footprint's own frame: centre and size */
  centre: Vec2
  size: Vec2
  height: number
  /** axis-aligned box of the rotated courtyard, board coordinates */
  bbox: [Vec2, Vec2]
  tht: boolean
  /** heat it dissipates in W, from a "Power" (or "Dissipation") footprint field; undefined if none */
  power?: number
  /** (attr … dnp) / (attr … exclude_from_bom) */
  dnp?: boolean
  inBom?: boolean
  /** footprint fields (Reference, Value, Datasheet, MPN …) */
  fields: Record<string, string>
}
export type Hole = { at: Vec2; d: number; plated: boolean }

// Everything below is in board coordinates: Y-up, outline starting at [0, 0], mm.
// Net names are KiCad's ("GND", "/SDA", "Net-(R1-Pad2)"); '' means no net.

export type Pad = {
  /** owning footprint's reference */
  ref: string
  /** pad number ("1", "A4"); '' for unnumbered mechanical pads */
  number: string
  /** pin name from the schematic (pinfunction), '' if unknown */
  pinName: string
  at: Vec2
  /** absolute rotation, degrees counter-clockwise (footprint + pad) */
  rot: number
  /** [w, h] in the pad's own frame (before rot); a custom pad's is the box of its anchor and primitives */
  size: Vec2
  shape: 'circle' | 'rect' | 'oval' | 'roundrect' | 'trapezoid' | 'custom'
  /** roundrect corner ratio (0..0.5 of the smaller side) */
  roundness?: number
  /** copper/mask/paste layers with wildcards expanded ('*.Cu' → every copper layer) */
  layers: string[]
  net: string
  kind: 'smd' | 'thru_hole' | 'np_thru_hole' | 'connect'
  /** drill: round d, or an oval slot [w, h] in the pad frame; `at` is the hole's centre when the
   *  copper is offset from it ((drill … (offset x y)) moves the copper, the hole stays at the pad's (at)) */
  drill?: { d: number; slot?: Vec2; at?: Vec2 }
  /** a castellated pad sits on the board edge by design */
  castellated?: boolean
  /** trapezoid (rect_delta), as stored: KiCad's Y-down pad frame */
  delta?: Vec2
  /** remove_unused_layers: copper only on layers something connects to (keep_end_layers keeps the outer two) */
  removeUnused?: boolean
  keepEnds?: boolean
}
/** A track segment, or an arc through `mid`. */
export type Track = { start: Vec2; end: Vec2; mid?: Vec2; width: number; layer: string; net: string }
export type Via = {
  at: Vec2; size: number; drill: number; /** first and last copper layer it joins */ layers: [string, string]; net: string
  removeUnused?: boolean; keepEnds?: boolean
}
export type Zone = {
  net: string
  layers: string[]
  /** the drawn outline */
  outline: Vec2[]
  /** cutouts (KiCad reads every polygon after the first as a hole); always set by parseBoard */
  holes?: Vec2[][]
  /** poured copper as KiCad last filled it (empty if never filled), per layer */
  filled: { layer: string; points: Vec2[] }[]
  /** a keep-out / rule area rather than copper */
  keepout: boolean
}
/** Drawn lines and shapes on non-copper (and copper graphic) layers: silkscreen, fab, courtyard, edge, user. */
export type Graphic = {
  layer: string; points: Vec2[]; closed: boolean; width: number; fill: boolean
  /** owning footprint, if any */ ref?: string
  /** the net of a copper shape that has one (KiCad 7+) */ net?: string
}
export type BoardText = { layer: string; at: Vec2; rot: number; size: number; text: string; ref?: string; mirrored: boolean }

export type Board = {
  size: Vec2
  thickness: number
  /** KiCad page position of [0, 0] (Y-up), to map back if needed */
  origin: Vec2
  outline: { points: Vec2[]; paths: number[][] }
  holes: Hole[]
  components: Component[]
  /** copper layers top to bottom: F.Cu, In1.Cu …, B.Cu */
  copperLayers: string[]
  /** every net name on the board (no '') */
  nets: string[]
  pads: Pad[]
  tracks: Track[]
  vias: Via[]
  zones: Zone[]
  graphics: Graphic[]
  texts: BoardText[]
  /** design rules the board file states (setup / net classes), when present */
  rules: { minTrack?: number; minClearance?: number; minVia?: number; minDrill?: number; minAnnular?: number; copperEdge?: number; holeToHole?: number }
  warnings: string[]
}

const rotate = ([x, y]: Vec2, deg: number): Vec2 => {
  const a = (deg * Math.PI) / 180, c = Math.cos(a), s = Math.sin(a)
  return [x * c - y * s, x * s + y * c]
}

/** Axis-aligned bounds of a point list, in one pass: Math.min(...pts) throws a RangeError from ~125k
 *  points on, and a board outline or a finely drawn courtyard can be that big. An empty list gives
 *  [Infinity, Infinity]..[-Infinity, -Infinity], as the spreads did. */
function extent(pts: Vec2[]): { lo: Vec2; hi: Vec2 } {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity
  for (const [x, y] of pts) {
    if (x < x0) x0 = x
    if (x > x1) x1 = x
    if (y < y0) y0 = y
    if (y > y1) y1 = y
  }
  return { lo: [x0, y0], hi: [x1, y1] }
}

/** Segments for an arc of radius r: chords within 2 µm of it (as checks.ts flattens track arcs), so
 *  edge clearance against a round board isn't off by the sagitta. */
const arcSegs = (r: number, sweep: number) => Math.min(512, Math.max(2, Math.ceil(Math.abs(sweep) / (2 * Math.acos(Math.max(-1, 1 - 0.002 / r))))))

/** Points along an arc through a, m, b (three-point form), excluding a. */
function arc3(a: Vec2, m: Vec2, b: Vec2): Vec2[] {
  const d = 2 * (a[0] * (m[1] - b[1]) + m[0] * (b[1] - a[1]) + b[0] * (a[1] - m[1]))
  if (Math.abs(d) < 1e-12) return [b] // collinear: a straight line
  const sq = (p: Vec2) => p[0] * p[0] + p[1] * p[1]
  const cx = (sq(a) * (m[1] - b[1]) + sq(m) * (b[1] - a[1]) + sq(b) * (a[1] - m[1])) / d
  const cy = (sq(a) * (b[0] - m[0]) + sq(m) * (a[0] - b[0]) + sq(b) * (m[0] - a[0])) / d
  const r = Math.hypot(a[0] - cx, a[1] - cy)
  const ang = (p: Vec2) => Math.atan2(p[1] - cy, p[0] - cx)
  const t0 = ang(a), t1 = ang(b), tm = ang(m)
  const norm = (t: number) => ((t % (2 * Math.PI)) + 2 * Math.PI) % (2 * Math.PI)
  // go from a to b the way that passes m
  const ccw = norm(tm - t0) < norm(t1 - t0)
  let sweep = ccw ? norm(t1 - t0) : -norm(t0 - t1)
  if (sweep === 0) sweep = 2 * Math.PI
  const n = arcSegs(r, sweep)
  const out: Vec2[] = []
  for (let i = 1; i <= n; i++) { const t = t0 + (sweep * i) / n; out.push([cx + r * Math.cos(t), cy + r * Math.sin(t)]) }
  out[out.length - 1] = b
  return out
}

/** A (pts …) list as points: (xy x y) entries, and (arc (start)(mid)(end)) ones (KiCad 7+) flattened. */
function ptsOf(pts: S[] | undefined): Vec2[] {
  const out: Vec2[] = []
  for (const p of pts ?? []) {
    if (!Array.isArray(p)) continue
    if (p[0] === 'xy') out.push([num(p[1]), num(p[2])])
    else if (p[0] === 'arc') {
      const s = xy(kid(p, 'start')), m = xy(kid(p, 'mid')), e = xy(kid(p, 'end'))
      if (!s || !m || !e) continue
      const last = out[out.length - 1]
      if (!last || Math.hypot(last[0] - s[0], last[1] - s[1]) > 1e-9) out.push(s)
      out.push(...arc3(s, m, e))
    }
  }
  // an arc that closes the loop repeats its first point
  if (out.length > 2 && Math.hypot(out[0][0] - out[out.length - 1][0], out[0][1] - out[out.length - 1][1]) < 1e-9) out.pop()
  return out
}

const circlePts = (c: Vec2, r: number): Vec2[] => { const n = arcSegs(r, 2 * Math.PI); return Array.from({ length: n }, (_, i) => [c[0] + r * Math.cos((2 * Math.PI * i) / n), c[1] + r * Math.sin((2 * Math.PI * i) / n)] as Vec2) }

/** A drawing (gr_* / fp_*) as either an open polyline or a closed loop, in its own (KiCad, Y-down) frame. */
function shape(g: S[]): { open?: Vec2[]; loop?: Vec2[] } | null {
  const kind = String(g[0]).replace(/^(gr|fp)_/, '')
  const s = xy(kid(g, 'start')), e = xy(kid(g, 'end'))
  switch (kind) {
    case 'line': return s && e ? { open: [s, e] } : null
    case 'arc': {
      const m = xy(kid(g, 'mid'))
      if (s && m && e) return { open: [s, ...arc3(s, m, e)] }
      // KiCad 5: start is the centre, end the arc's start, angle its sweep (clockwise on screen)
      const ang = num(kid(g, 'angle')?.[1])
      if (s && e && ang) {
        const r = Math.hypot(e[0] - s[0], e[1] - s[1]), t0 = Math.atan2(e[1] - s[1], e[0] - s[0])
        const n = arcSegs(r, (ang * Math.PI) / 180)
        return { open: Array.from({ length: n + 1 }, (_, i) => { const t = t0 + ((ang * Math.PI) / 180) * (i / n); return [s[0] + r * Math.cos(t), s[1] + r * Math.sin(t)] as Vec2 }) }
      }
      return null
    }
    case 'circle': {
      const c = xy(kid(g, 'center'))
      return c && e ? { loop: circlePts(c, Math.hypot(e[0] - c[0], e[1] - c[1])) } : null
    }
    case 'rect': return s && e ? { loop: [s, [e[0], s[1]], e, [s[0], e[1]]] } : null
    case 'poly': {
      const pts = kid(g, 'pts')
      return pts ? { loop: ptsOf(pts) } : null
    }
    case 'curve': { // cubic bézier (SVG/DXF imports, KiCad 7+ drawing); its ends are exact so chain() joins them
      const p = (kid(g, 'pts') ?? []).filter((q): q is S[] => Array.isArray(q) && q[0] === 'xy').map(q => [num(q[1]), num(q[2])] as Vec2)
      if (p.length !== 4) return null
      const [a, b, c, d] = p
      return { open: Array.from({ length: 17 }, (_, i) => { const t = i / 16, u = 1 - t; return [u * u * u * a[0] + 3 * u * u * t * b[0] + 3 * u * t * t * c[0] + t * t * t * d[0], u * u * u * a[1] + 3 * u * u * t * b[1] + 3 * u * t * t * c[1] + t * t * t * d[1]] as Vec2 }) }
    }
  }
  return null
}

/** Join open pieces end to end into closed loops (KiCad draws outlines as separate segments). */
function chain(open: Vec2[][], warnings: string[]): Vec2[][] {
  const eq = (a: Vec2, b: Vec2) => Math.hypot(a[0] - b[0], a[1] - b[1]) < 0.01
  const left = [...open], loops: Vec2[][] = []
  while (left.length) {
    let path = left.shift()!
    for (let grew = true; grew && !eq(path[0], path[path.length - 1]);) {
      grew = false
      for (let i = 0; i < left.length; i++) {
        const p = left[i], end = path[path.length - 1]
        if (eq(p[0], end)) path = [...path, ...p.slice(1)]
        else if (eq(p[p.length - 1], end)) path = [...path, ...p.slice(0, -1).reverse()]
        else continue
        left.splice(i, 1); grew = true; break
      }
    }
    if (eq(path[0], path[path.length - 1]) && path.length > 3) loops.push(path.slice(0, -1))
    else warnings.push(`Edge.Cuts has an open outline near (${path[0].map(v => v.toFixed(2)).join(', ')}); it was left out`)
  }
  return loops
}

const area = (p: Vec2[]) => p.reduce((s, a, i) => { const b = p[(i + 1) % p.length]; return s + a[0] * b[1] - b[0] * a[1] }, 0) / 2

// typical body heights (mm) by footprint name, when the board doesn't say (a "Height" property wins)
const HEIGHTS: [RegExp, number | ((m: RegExpMatchArray) => number)][] = [
  [/MountingHole|Fiducial|TestPoint/i, 0],
  [/CP_Elec_[\d.]+x([\d.]+)/i, m => +m[1]],
  [/PinHeader|PinSocket/i, 8.5],
  [/USB_C/i, 3.3], [/USB_Micro/i, 3], [/USB_A/i, 7], [/BarrelJack|DC_Jack|Jack_DC/i, 11], [/RJ45/i, 13.5],
  [/TerminalBlock/i, 10], [/JST|Molex|Connector/i, 6],
  [/LED_D5/i, 8.6], [/LED_D3/i, 5.3], [/Crystal|Oscillator/i, 4], [/SW_|Button|Switch/i, 5],
  [/QFP/i, 1.6], [/QFN|DFN/i, 0.9], [/SOIC|SO-/i, 1.75], [/SOT|SC-70/i, 1.2], [/TSSOP|MSOP/i, 1.1],
  [/_0201|_0402/i, 0.5], [/_0603/i, 0.9], [/_0805|_1206|_1210/i, 1.2],
]
function guessHeight(footprint: string, props: Record<string, string>, tht: boolean) {
  const own = parseFloat(props['Height'] ?? props['height'] ?? '')
  if (Number.isFinite(own)) return own
  for (const [re, h] of HEIGHTS) { const m = footprint.match(re); if (m) return typeof h === 'number' ? h : h(m) }
  return tht ? 5 : 1.5
}

const PREFIX: Record<string, number> = { '': 1, m: 1e-3, u: 1e-6, 'µ': 1e-6, k: 1e3 }
/** Watts from a field: "0.6", "0.6W", "600mW", "600 mW", "1.2 W", "1/4W", "0,25 W"; undefined if it isn't one. */
export function parseWatts(s: string): number | undefined {
  // after the number: a W (with a prefix), or nothing unit-like ("600m" and "2 A" aren't powers)
  const m = /^\s*(\d+(?:[.,]\d*)?|[.,]\d+)(?:e(-?\d+))?(?:\s*\/\s*(\d+(?:\.\d*)?))?(?:\s*([mµuk]?)W(?![a-z])|(?!\s*[a-zµ\d.,/]))/i.exec(s)
  if (!m) return undefined
  const scale = PREFIX[m[4] === 'M' ? 'M' : (m[4] ?? '').toLowerCase()] // MW isn't a part's dissipation
  const w = (parseFloat(m[1].replace(',', '.')) * 10 ** num(m[2]) / (m[3] ? +m[3] : 1)) * (scale ?? NaN)
  return Number.isFinite(w) && w >= 0 ? w : undefined
}
/** (remove_unused_layers) / (keep_end_layers): bare (KiCad 6–7) or with yes/no (KiCad 8+). */
const flag = (l: S[], name: string) => { const k = kid(l, name); return !!k && k[1] !== 'no' }
const unused = (l: S[]) => (flag(l, 'remove_unused_layers') ? { removeUnused: true, ...(flag(l, 'keep_end_layers') ? { keepEnds: true } : {}) } : {})

const power = (props: Record<string, string>) => parseWatts(props['Power'] ?? props['power'] ?? props['Dissipation'] ?? '')

// Pads, tracks, zones and drawings are read in KiCad's file conventions, which are easy to get wrong:
// - a footprint's children (pads, fp_* drawings, texts) are in its own frame, rotated by its (at x y angle);
//   a bottom-side footprint's children are stored already mirrored, so they place the same way.
// - a pad's or footprint text's (at x y angle) angle is its board orientation, the footprint's rotation
//   included (KiCad writes PAD::GetOrientation(), not the footprint-relative angle; .kicad_mod files,
//   whose footprints sit at 0°, are where the two agree).
// - zones are in board coordinates even inside footprints.
export function parseBoard(text: string): Board {
  const doc = read(text)
  const pcb = doc.find(x => head(x) === 'kicad_pcb') as S[] | undefined
  if (!pcb) throw new Error('not a KiCad board (.kicad_pcb)')
  const warnings: string[] = []
  const thickness = num(kid(kid(pcb, 'general') ?? [], 'thickness')?.[1], 1.6)
  const str = (l?: S[]) => (typeof l?.[1] === 'string' ? l[1] : '')
  const yes = (l?: S[]) => !!l && l[1] !== 'no'

  // copper layers by name: KiCad 9 renumbered them (B.Cu is 2, In1.Cu 4 …), so the ids don't give the order
  const cuNames = (kid(pcb, 'layers') ?? []).flatMap(l => (Array.isArray(l) && typeof l[1] === 'string' && /^(F|B|In\d+)\.Cu$/.test(l[1]) ? [l[1]] : []))
  const depth = (n: string) => (n === 'F.Cu' ? -1 : n === 'B.Cu' ? 1e9 : parseInt(n.slice(2)))
  const copperLayers = cuNames.length ? [...new Set(cuNames)].sort((a, b) => depth(a) - depth(b)) : ['F.Cu', 'B.Cu']
  // "*.Cu" is every copper layer; "*.Mask", "F&B.Cu" … the front and back ones
  const expand = (ls: S[]) => [...new Set(ls.flatMap(l => (typeof l !== 'string' ? [] : l === '*.Cu' ? copperLayers
    : /^(\*|F&B)\./.test(l) ? ['F' + l.slice(l.indexOf('.')), 'B' + l.slice(l.indexOf('.'))] : [l])))]

  // KiCad 6–8 number nets against the board's table, (net 3 "+3V3") on pads and (net 3) on tracks;
  // KiCad 9+ may name them only, (net "+3V3"). The reader drops quotes, so a lone number is always an id.
  const netById = new Map<string, string>()
  for (const n of kids(pcb, 'net')) if (typeof n[1] === 'string' && typeof n[2] === 'string') netById.set(n[1], n[2])
  const netSet = new Set([...netById.values()].filter(Boolean))
  const netOf = (l: S[]) => {
    const n = kid(l, 'net'), id = n?.[1], name = n?.[2]
    const v = typeof name === 'string' ? name : typeof id !== 'string' ? '' : netById.get(id) ?? (/^\d+$/.test(id) ? '' : id)
    if (v) netSet.add(v)
    return v
  }

  const open: Vec2[][] = [], loops: Vec2[][] = []
  const addEdge = (g: S[], place: (p: Vec2) => Vec2) => {
    if (layerOf(g) !== 'Edge.Cuts') return
    const sh = shape(g)
    if (sh?.open) open.push(sh.open.map(place))
    if (sh?.loop) loops.push(sh.loop.map(place))
  }
  const page = (p: Vec2): Vec2 => [p[0], -p[1]] // Y-up

  // everything below is collected Y-up and shifted to the outline's origin at the end
  const pads: Pad[] = [], tracks: Track[] = [], vias: Via[] = [], zones: Zone[] = [], graphics: Graphic[] = [], texts: BoardText[] = []
  const DRAWING = /^(gr|fp)_(line|arc|circle|rect|poly|curve)$/
  const addGraphic = (g: S[], place: (p: Vec2) => Vec2, ref?: string) => {
    const sh = shape(g), f = str(kid(g, 'fill')), net = netOf(g)
    if (!sh) return
    graphics.push({
      layer: layerOf(g), points: (sh.loop ?? sh.open ?? []).map(place), closed: !!sh.loop,
      width: num((kid(kid(g, 'stroke') ?? [], 'width') ?? kid(g, 'width'))?.[1]),
      // polygons were always filled before KiCad 6 wrote (fill …)
      fill: f ? f === 'solid' || f === 'yes' : /poly$/.test(String(g[0])),
      ...(ref ? { ref } : {}), ...(net ? { net } : {}),
    })
  }
  const addText = (t: S[], body: S | undefined, place: (p: Vec2) => Vec2, fields?: Record<string, string>, ref?: string) => {
    const at = kid(t, 'at'), fx = kid(t, 'effects') ?? []
    if (!at || typeof body !== 'string' || !body) return
    if (t.includes('hide') || yes(kid(t, 'hide')) || fx.includes('hide') || yes(kid(fx, 'hide'))) return
    // ${REFERENCE}, ${VALUE} … are the footprint's fields
    const txt = fields ? body.replace(/\$\{(\w+)\}/g, (m, k: string) => Object.entries(fields).find(([n]) => n.toUpperCase() === k)?.[1] ?? m) : body
    texts.push({
      layer: layerOf(t), at: place([num(at[1]), num(at[2])]), rot: num(at[3]), size: num(kid(kid(fx, 'font') ?? [], 'size')?.[1], 1), text: txt,
      mirrored: kid(fx, 'justify')?.includes('mirror') ?? false, ...(ref ? { ref } : {}),
    })
  }
  const zoneOf = (z: S[]): Zone => {
    const ls = kid(z, 'layers'), layers = ls ? expand(ls.slice(1)) : [layerOf(z)].filter(Boolean)
    const net = str(kid(z, 'net_name')) || netOf(z)
    if (net) netSet.add(net)
    // one (polygon) per contour: the outline, then its cutouts
    const polys = kids(z, 'polygon').map(p => ptsOf(kid(p, 'pts')).map(page))
    return {
      net, layers, outline: polys[0] ?? [], holes: polys.slice(1),
      // KiCad 5 fills name no layer: the zone's
      filled: kids(z, 'filled_polygon').map(f => ({ layer: layerOf(f) || layers[0] || '', points: ptsOf(kid(f, 'pts')).map(page) })),
      keepout: !!kid(z, 'keepout'),
    }
  }

  for (const g of pcb) {
    if (!Array.isArray(g)) continue
    const k = String(g[0])
    if (/^gr_/.test(k)) addEdge(g, page)
    if (DRAWING.test(k)) addGraphic(g, page)
    else if (k === 'gr_text') addText(g, g[1], page)
    else if (k === 'zone') zones.push(zoneOf(g))
    else if (k === 'segment' || k === 'arc') {
      const s = xy(kid(g, 'start')), e = xy(kid(g, 'end')), m = xy(kid(g, 'mid'))
      if (s && e) tracks.push({ start: page(s), end: page(e), ...(k === 'arc' && m ? { mid: page(m) } : {}), width: num(kid(g, 'width')?.[1]), layer: layerOf(g), net: netOf(g) })
    } else if (k === 'via') {
      const at = xy(kid(g, 'at'))
      if (!at) continue
      const ls = expand(kid(g, 'layers')?.slice(1) ?? []).filter(l => copperLayers.includes(l)).sort((a, b) => copperLayers.indexOf(a) - copperLayers.indexOf(b))
      // KiCad 9 may keep the size in the via's padstack only
      const size = num(kid(g, 'size')?.[1]) || num(kid(kid(kid(g, 'padstack') ?? [], 'layer') ?? [], 'size')?.[1])
      vias.push({ at: page(at), size, drill: num(kid(g, 'drill')?.[1]), layers: [ls[0] ?? copperLayers[0], ls[ls.length - 1] ?? copperLayers[copperLayers.length - 1]], net: netOf(g), ...unused(g) })
    }
  }

  type Raw = Omit<Component, 'bbox'> & { corners: Vec2[] }
  const raws: Raw[] = [], holes: Hole[] = []
  for (const f of pcb.filter((x): x is S[] => Array.isArray(x) && (x[0] === 'footprint' || x[0] === 'module'))) {
    const name = typeof f[1] === 'string' ? f[1] : ''
    const at = kid(f, 'at'), X = num(at?.[1]), Y = num(at?.[2]), rot = num(at?.[3])
    const side = layerOf(f).startsWith('B.') ? 'bottom' : 'top'
    // the footprint's frame (Y-down, as stored) to board space (Y-up)
    const place = (p: Vec2): Vec2 => { const r = rotate([p[0], -p[1]], rot); return [X + r[0], -Y + r[1]] }
    const props: Record<string, string> = {}
    for (const p of kids(f, 'property')) if (typeof p[1] === 'string' && typeof p[2] === 'string') props[p[1]] = p[2]
    for (const t of kids(f, 'fp_text')) if (typeof t[1] === 'string' && typeof t[2] === 'string') props[t[1] === 'reference' ? 'Reference' : t[1] === 'value' ? 'Value' : t[1]] = t[2]
    const ref = props['Reference'] ?? '?'
    const fpPads = kids(f, 'pad')
    const attr = kid(f, 'attr') ?? []
    const tht = fpPads.some(p => p[2] === 'thru_hole') || attr.includes('through_hole')
    for (const g of f) {
      if (!Array.isArray(g)) continue
      // outline parts drawn inside footprints (e.g. a board-edge cutout footprint)
      if (/^fp_/.test(String(g[0]))) addEdge(g, place)
      if (DRAWING.test(String(g[0]))) addGraphic(g, place, ref)
      else if (g[0] === 'fp_text' || g[0] === 'property') addText(g, g[2], place, props, ref)
      else if (g[0] === 'zone') zones.push(zoneOf(g))
    }
    // courtyard, else fabrication outline, else pads: the part's footprint on the board
    const local: Vec2[] = []
    for (const layer of ['CrtYd', 'Fab']) {
      for (const g of f) if (Array.isArray(g) && /^fp_/.test(String(g[0])) && layerOf(g).endsWith(layer)) {
        const sh = shape(g)
        // not local.push(...pts): a finely drawn courtyard passes the call-argument limit
        for (const p of sh?.open ?? sh?.loop ?? []) local.push(p)
      }
      if (local.length) break
    }
    const padBox: Vec2[] = []
    for (const p of fpPads) {
      const pa = kid(p, 'at'), sz = kid(p, 'size'), drill = kid(p, 'drill')
      const c: Vec2 = [num(pa?.[1]), num(pa?.[2])], aw = num(sz?.[1]), ah = num(sz?.[2], aw)
      // a custom pad's copper is its anchor plus its primitives (pad frame, Y-down): taken as their box
      const lo: Vec2 = [-aw / 2, -ah / 2], hi: Vec2 = [aw / 2, ah / 2]
      if (p[3] === 'custom') for (const g of kid(p, 'primitives') ?? []) {
        if (!Array.isArray(g)) continue
        const sh = shape(g), r = num((kid(kid(g, 'stroke') ?? [], 'width') ?? kid(g, 'width'))?.[1]) / 2
        for (const q of sh?.loop ?? sh?.open ?? []) {
          lo[0] = Math.min(lo[0], q[0] - r); lo[1] = Math.min(lo[1], q[1] - r)
          hi[0] = Math.max(hi[0], q[0] + r); hi[1] = Math.max(hi[1], q[1] + r)
        }
      }
      const w = hi[0] - lo[0], h = hi[1] - lo[1], bc: Vec2 = [(lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2]
      padBox.push([c[0] + lo[0], c[1] + lo[1]], [c[0] + hi[0], c[1] + hi[1]])
      // "drill 3.2" or "drill oval 1.2 2.0"
      const vals = (drill?.slice(1) ?? []).filter(v => typeof v === 'string' && Number.isFinite(+v)).map(Number)
      if (vals.length && (p[2] === 'thru_hole' || p[2] === 'np_thru_hole')) {
        // a round hole of the smaller size is what a screw sees
        holes.push({ at: place(c), d: Math.min(...vals), plated: p[2] === 'thru_hole' })
      }
      const prot = num(pa?.[3]), hole = place(c), rr = kid(p, 'roundrect_rratio')
      // (offset) moves the copper off the hole, in the pad's frame; so does a custom pad's off-centre box
      const off = xy(kid(drill ?? [], 'offset')) ?? [0, 0], ox = off[0] + bc[0], oy = off[1] + bc[1]
      const o = ox || oy ? rotate([ox, -oy], prot) : null
      pads.push({
        ref, number: typeof p[1] === 'string' ? p[1] : '', pinName: str(kid(p, 'pinfunction')),
        at: o ? [hole[0] + o[0], hole[1] + o[1]] : hole, rot: prot, size: [w, h], shape: String(p[3]) as Pad['shape'],
        ...(rr ? { roundness: num(rr[1]) } : {}),
        layers: expand(kid(p, 'layers')?.slice(1) ?? []), net: netOf(p), kind: String(p[2]) as Pad['kind'],
        ...(vals.length && Math.max(...vals) > 0 ? {
          drill: { d: Math.min(...vals), ...(drill!.includes('oval') && vals.length > 1 ? { slot: [vals[0], vals[1]] as Vec2 } : {}), ...(o ? { at: hole } : {}) },
        } : {}),
        ...(kids(p, 'property').some(x => x[1] === 'pad_prop_castellated') ? { castellated: true } : {}),
        ...(kid(p, 'rect_delta') ? { delta: xy(kid(p, 'rect_delta'))! } : {}),
        ...unused(p),
      })
    }
    if (!local.length) local.push(...padBox)
    const { lo, hi } = extent(local)
    if (!local.length || /MountingHole|Fiducial/i.test(name)) continue
    const centreLocal: Vec2 = [(lo[0] + hi[0]) / 2, -(lo[1] + hi[1]) / 2] // Y-up
    const corners = [[lo[0], lo[1]], [hi[0], lo[1]], [hi[0], hi[1]], [lo[0], hi[1]]].map(p => place(p as Vec2))
    raws.push({
      ref, footprint: name, value: props['Value'] ?? '', side, at: [X, -Y], rot,
      centre: centreLocal, size: [hi[0] - lo[0], hi[1] - lo[1]], height: guessHeight(name, props, tht), tht, corners,
      fields: props, power: power(props), dnp: attr.includes('dnp'), inBom: !attr.includes('exclude_from_bom'),
    })
  }

  // KiCad 5 states its design rules in (setup) and (net_class …); KiCad 6+ keeps them in the .kicad_pro
  const setup = kid(pcb, 'setup') ?? []
  const opt = (l: S[], k: string) => { const v = kid(l, k)?.[1]; return typeof v === 'string' && v !== '' && Number.isFinite(+v) ? +v : undefined }
  const clearances = [opt(setup, 'trace_clearance'), ...kids(pcb, 'net_class').map(c => opt(c, 'clearance'))].filter(v => v !== undefined)
  const rules = Object.fromEntries(Object.entries({
    minTrack: opt(setup, 'trace_min'), minClearance: clearances.length ? Math.min(...clearances) : undefined,
    minVia: opt(setup, 'via_min_size'), minDrill: opt(setup, 'via_min_drill'), minAnnular: opt(setup, 'via_min_annulus'),
    copperEdge: opt(setup, 'copper_edge_clearance'), holeToHole: opt(setup, 'hole_to_hole_min'),
  }).filter(([, v]) => v !== undefined)) as Board['rules']

  const all = [...loops, ...chain(open, warnings)]
  if (!all.length) throw new Error('the board has no outline on Edge.Cuts')
  all.sort((a, b) => Math.abs(area(b)) - Math.abs(area(a)))
  const outer = all[0]
  const box = extent(outer)
  const x0 = box.lo[0], y0 = box.lo[1]
  const shift = (p: Vec2): Vec2 => [p[0] - x0, p[1] - y0]
  const points: Vec2[] = [], paths: number[][] = []
  for (const loop of all) {
    paths.push(loop.map((_, i) => points.length + i))
    for (const p of loop) points.push(shift(p)) // not push(...loop): same argument limit as the spreads
  }
  const size: Vec2 = [box.hi[0] - x0, box.hi[1] - y0]
  const components: Component[] = raws.map(({ corners, ...c }) => {
    const { lo, hi } = extent(corners.map(shift))
    return { ...c, at: shift(c.at), bbox: [lo, hi] }
  })
  return {
    size, thickness, origin: [x0, -y0], outline: { points, paths },
    holes: holes.map(h => ({ ...h, at: shift(h.at) })), components, warnings, copperLayers, nets: [...netSet],
    pads: pads.map(p => ({ ...p, at: shift(p.at), ...(p.drill?.at ? { drill: { ...p.drill, at: shift(p.drill.at) } } : {}) })),
    tracks: tracks.map(t => ({ ...t, start: shift(t.start), end: shift(t.end), ...(t.mid ? { mid: shift(t.mid) } : {}) })),
    vias: vias.map(v => ({ ...v, at: shift(v.at) })),
    zones: zones.map(z => ({ ...z, outline: z.outline.map(shift), holes: (z.holes ?? []).map(h => h.map(shift)), filled: z.filled.map(f => ({ ...f, points: f.points.map(shift) })) })),
    graphics: graphics.map(g => ({ ...g, points: g.points.map(shift) })),
    texts: texts.map(t => ({ ...t, at: shift(t.at) })),
    rules,
  }
}

const cache = new Map<string, Board>()
/** parseBoard with a small cache: models call the pcb_* functions many times per evaluation. */
export function board(text: string): Board {
  let b = cache.get(text)
  if (!b) {
    b = parseBoard(text)
    if (cache.size > 8) cache.delete(cache.keys().next().value!)
    cache.set(text, b)
  }
  return b
}

/** Area in mm² of a board outline, even-odd like polygon(): a loop inside an odd number of others is a cutout. */
export function outlineArea({ points, paths }: Board['outline']): number {
  const loops = paths.map(p => p.map(i => points[i]))
  const inside = ([x, y]: Vec2, l: Vec2[]) => {
    let c = false
    for (let i = 0, j = l.length - 1; i < l.length; j = i++) {
      const [xi, yi] = l[i], [xj, yj] = l[j]
      if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) c = !c
    }
    return c
  }
  return loops.reduce((s, l, k) => {
    const a = Math.abs(l.reduce((t, p, i) => { const q = l[(i + 1) % l.length]; return t + p[0] * q[1] - q[0] * p[1] }, 0)) / 2
    const depth = loops.filter((o, j) => j !== k && l.length && inside(l[0], o)).length
    return s + (depth % 2 ? -a : a)
  }, 0)
}
