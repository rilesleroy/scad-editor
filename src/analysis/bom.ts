// Bill of materials from an evaluation's parts: printed parts, bought vitamins and boards joined by id
// with hardware/parts/catalog.csv (id,name,supplier,url,unit_price,mass_g,on_hand), and their masses.
// Pure, so the BOM area, its exports, the agent's bom tool and mass()/cog() in checks read the same numbers.
import type { PartOut } from '../kernel/run'
import { bom as boardBom, type BomLine } from '../electronics/checks'
import { FINISHES, MATERIALS, guessMaterial, printable } from './materials'

export type Catalog = Map<string, Record<string, string>>
/** vitamin(id, source = "reused"): on hand by definition, never a thing to buy */
const toBuy = (b: { source?: string }) => b.source !== 'reused'
/** volume mm³, mass and filament g: all instances together (what the exported STL holds), at the part's infill */
export type Printed = { path: string; material: string; qty: number; volume: number; mass: number; filament: number | null }
/** where: enclosing part paths ('' = top level). Catalog cells are null when the id or the cell is missing. */
export type Bought = {
  id: string; qty: number; where: string[]; source?: string
  name: string; supplier: string; url: string
  unitPrice: number | null; total: number | null; unitMass: number | null; onHand: number | null; short: number | null
  /** g, all of them (massOf); null: unweighed */
  mass: number | null
}
/** one fab line per board: lines are that board's own component BOM (electronics bom()) */
export type BoardLine = Bought & { file: string; area: number; lines: BomLine[] }
export type Bom = {
  printed: Printed[]; bought: Bought[]; boards: BoardLine[]
  /** cost: priced lines only (unpriced counts the rest); mass g: weighed lines only (unweighed counts the rest);
   *  toPrint/toBuy: units (toBuy is the same count shoppingList() gives) */
  totals: { cost: number; unpriced: number; mass: number; unweighed: number; toPrint: number; toBuy: number }
}

/** RFC 4180 CSV: quoted fields with "" escapes and line breaks, CRLF or LF; blank lines dropped. */
export function parseCsv(text: string): string[][] {
  const rows: string[][] = []
  let row: string[] = [], cell = '', quoted = false
  const s = text.replace(/^﻿/, '') // Excel's byte-order mark
  for (let i = 0; i < s.length; i++) {
    const c = s[i]
    if (quoted) {
      if (c !== '"') cell += c
      else if (s[i + 1] === '"') { cell += '"'; i++ }
      else quoted = false
    } else if (c === '"' && !cell) quoted = true // only at a field's start: 1/4" washer is literal
    else if (c === ',') { row.push(cell); cell = '' }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && s[i + 1] === '\n') i++
      row.push(cell); rows.push(row); row = []; cell = ''
    } else cell += c
  }
  if (cell || row.length) { row.push(cell); rows.push(row) }
  return rows.filter(r => r.some(x => x.trim()))
}

/** catalog.csv rows by id, keyed by the (lower-cased) header names. */
export function parseCatalog(text: string): Catalog {
  const [head, ...rows] = parseCsv(text)
  const keys = (head ?? []).map(k => k.trim().toLowerCase())
  const out: Catalog = new Map()
  for (const r of rows) {
    const row = Object.fromEntries(keys.map((k, i) => [k, (r[i] ?? '').trim()]))
    if (row.id) out.set(row.id, row)
  }
  return out
}

const num = (s: string | undefined) => {
  const v = s?.trim().replace(/^[$€£]/, '')
  return v && Number.isFinite(Number(v)) ? Number(v) : null
}
/** catalog mass_g by id */
export type Masses = Record<string, number>
export const catalogMasses = (c: Catalog): Masses =>
  Object.fromEntries([...c].flatMap(([id, row]) => { const g = num(row.mass_g); return g === null ? [] : [[id, g]] }))
/** a vitamin's or board's id: its path's last segment (an id may hold '/') */
export const idOf = (p: PartOut) => (p.parent ? p.name.slice(p.parent.length + 1) : p.name)
/** the analysis material the code gives a part: part(material = "petg"), its finish's, else a guess from the name */
export const analysisMaterial = (p: PartOut) => p.analysis ?? ((p.material && FINISHES[p.material]?.analysis) || guessMaterial(p.name))

/** g per placed board component (in the BOM, not DNP). ponytail: one flat allowance (a resistor is ~0.01 g, a
 *  module or connector grams); give the assembled board a mass_g in the catalog when it matters. */
export const COMPONENT_G = 0.2

/** Grams, all instances. Printed: volume × density × infill; walls are not modeled apart, so ~10 % at partial
 *  infill. Vitamins and boards: vitamin(mass =), else the catalog's mass_g, else a board's outline area × thickness
 *  (the file's, KiCad's default 1.6 mm) of FR-4 plus COMPONENT_G a component. null: a vitamin with neither is
 *  unweighed (a LiPo or a module weighed as a solid steel body came out ~4× too heavy). */
export function massOf(p: PartOut, material: string, catalogG?: number | null): number | null {
  if (p.kind === 'printed') return (p.volume / 1000) * (MATERIALS[material] ?? MATERIALS.petg).density * (p.infill ?? 1)
  const g = p.grams ?? catalogG
  if (g != null) return g * p.count
  if (!p.board) return null
  const n = p.board.parts.filter(c => !c.dnp && c.inBom !== false).length
  return ((p.board.area * p.board.thickness) / 1000 * MATERIALS.fr4.density + n * COMPONENT_G) * p.count
}

/** Printed parts are weighed in the code's material (analysisMaterial), not the Analysis area's what-if picks. */
export function partsBom(parts: PartOut[], catalog: Catalog = new Map()): Bom {
  const known = (p: PartOut) => { const m = analysisMaterial(p); return MATERIALS[m] ? m : 'petg' }
  const masses = catalogMasses(catalog)
  const printed = parts.filter(p => p.kind === 'printed').map((p): Printed => {
    const material = known(p), mass = massOf(p, material)!
    return { path: p.name, material, qty: p.count, volume: p.volume, mass, filament: printable(material) ? mass : null }
  })
  // count multiplies through repeats already: a vitamin in a part() in a for() is one instance per pass
  const group = (kind: string) => {
    const byId = new Map<string, Bought & { p: PartOut }>()
    for (const p of parts.filter(p => p.kind === kind)) {
      const id = idOf(p)
      let b = byId.get(id)
      if (!b) {
        const row = catalog.get(id) ?? {}
        byId.set(id, (b = {
          id, qty: 0, where: [], name: row.name ?? '', supplier: row.supplier ?? '', url: row.url ?? '',
          unitPrice: num(row.unit_price), total: null, unitMass: num(row.mass_g), onHand: num(row.on_hand), short: null, mass: 0, p,
        }))
      }
      b.qty += p.count
      const g = massOf(p, known(p), masses[id])
      b.mass = b.mass === null || g === null ? null : b.mass + g
      if (!b.where.includes(p.parent ?? '')) b.where.push(p.parent ?? '')
      b.source ??= p.source
    }
    return [...byId.values()].map(b => ({
      ...b,
      total: b.unitPrice === null ? null : b.unitPrice * b.qty,
      short: b.onHand === null ? null : Math.max(0, b.qty - b.onHand),
    }))
  }
  const bought = group('vitamin').map(({ p: _, ...b }) => b)
  const boards = group('board').map(({ p, ...b }): BoardLine => ({ ...b, file: p.board!.file, area: p.board!.area, lines: boardBom(p.board!.parts) }))
  const sum = (xs: number[]) => xs.reduce((s, x) => s + x, 0)
  const buy = [...bought, ...boards]
  return {
    printed, bought, boards,
    totals: {
      cost: sum(buy.map(b => b.total ?? 0)),
      unpriced: buy.filter(b => b.total === null).length,
      mass: sum(printed.map(p => p.mass)) + sum(buy.map(b => b.mass ?? 0)),
      unweighed: buy.filter(b => b.mass === null).length,
      toPrint: sum(printed.map(p => p.qty)),
      // units, not lines: what shoppingList() asks for (the shortage, or the whole quantity when on hand is unknown)
      toBuy: sum(buy.filter(toBuy).map(b => b.short ?? b.qty)),
    },
  }
}

/** Total grams and the mass-weighted centroid (assembled pose; null when nothing has volume) of some parts;
 *  unweighed: parts left out because grams() is null. */
export function massCentre(parts: PartOut[], grams: (p: PartOut) => number | null): { mass: number; cog: number[] | null; unweighed: number } {
  let mass = 0, m = 0, unweighed = 0
  const c = [0, 0, 0]
  for (const p of parts) {
    const g = grams(p)
    if (g === null) { unweighed++; continue }
    mass += g
    if (!p.cog || !g) continue
    m += g
    for (let i = 0; i < 3; i++) c[i] += p.cog[i] * g
  }
  return { mass, cog: m > 0 ? c.map(x => x / m) : null, unweighed }
}

const r2 = (x: number | null) => (x === null ? '' : String(Math.round(x * 100) / 100))
const cell = (s: string) => (/[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s)
const csv = (rows: string[][]) => rows.map(r => r.map(cell).join(',')).join('\r\n') + '\r\n'
export const usedIn = (w: string) => w || '(top)'

/** Every section and the totals in one sheet; a board's components follow it (qty per board, where_used = the board). */
export function bomCsv(b: Bom): string {
  const buy = (section: string) => (v: Bought) => [section, v.id, v.name, '', String(v.qty), '', r2(v.mass), '', v.where.map(usedIn).join('; '),
    v.supplier || v.source || '', v.url, r2(v.unitPrice), r2(v.total), r2(v.onHand), r2(v.short)]
  return csv([
    ['section', 'item', 'name', 'material', 'qty', 'volume_cm3', 'mass_g', 'filament_g', 'where_used', 'supplier', 'url', 'unit_price', 'total', 'on_hand', 'short'],
    ...b.printed.map(p => ['printed', p.path, '', p.material, String(p.qty), r2(p.volume / 1000), r2(p.mass), r2(p.filament), '', '', '', '', '', '', '']),
    ...b.bought.map(buy('bought')),
    ...b.boards.flatMap(d => [buy('board')(d), ...d.lines.map(l => ['component', l.refs.join(' '), l.value, l.footprint, String(l.qty), '', '', '', d.id, '', '', '', '', '', ''])]),
    ['total', '', '', '', '', '', r2(b.totals.mass), '', '', '', '', '', r2(b.totals.cost), '', ''],
  ])
}

/** What to buy, by supplier: the shortage, or the whole quantity when on hand is unknown. '' if nothing. */
export function shoppingList(b: Bom): string {
  const need = [...b.bought, ...b.boards].filter(toBuy).map(v => ({ v, n: v.short ?? v.qty })).filter(x => x.n > 0)
  const groups = new Map<string, typeof need>()
  for (const x of need) {
    const s = x.v.supplier || x.v.source || '(no supplier)'
    groups.set(s, [...(groups.get(s) ?? []), x])
  }
  return [...groups].map(([s, xs]) => [
    `# ${s}`,
    ...xs.map(({ v, n }) => [`${n} × ${v.id}`, v.name, v.unitPrice === null ? '' : `${r2(v.unitPrice * n)} (${r2(v.unitPrice)} ea)`, v.url, v.onHand === null ? 'on hand unknown' : '']
      .filter(Boolean).join(' · ')),
  ].join('\n')).join('\n\n') + (need.length ? '\n' : '')
}

/** Compact text for the agent's bom tool. */
export function bomText(b: Bom): string {
  const out = [`printed (${b.totals.toPrint} to print):`]
  for (const p of b.printed) out.push(`  ${p.path} · ${p.material} · ×${p.qty} · ${r2(p.volume / 1000)} cm³ · ${r2(p.mass)} g`)
  const line = (v: Bought) => {
    const stock = v.onHand === null ? 'on hand ?' : v.short ? `on hand ${v.onHand}, short ${v.short}` : `on hand ${v.onHand}`
    return `  ${v.id} ×${v.qty} · in ${v.where.map(usedIn).join(', ')}${v.source ? ` · ${v.source}` : ''} · ${v.unitPrice === null ? 'no price' : `${r2(v.unitPrice)} ea = ${r2(v.total)}`} · ${stock} · ${v.mass === null ? 'unweighed' : `${r2(v.mass)} g`}`
  }
  if (!b.printed.length) out.push('  none')
  out.push(`bought (${b.bought.length} distinct):`, ...b.bought.map(line))
  if (!b.bought.length) out.push('  none')
  if (b.boards.length) out.push(`boards (${b.boards.length}):`, ...b.boards.flatMap(d => [
    `${line(d)} · ${d.file}, ${r2(d.area / 100)} cm²`,
    ...d.lines.map(l => `    ${l.qty} × ${l.value} ${l.footprint} (${l.refs.join(' ')})`),
  ]))
  out.push(`totals: cost ${r2(b.totals.cost)}${b.totals.unpriced ? ` (+${b.totals.unpriced} unpriced)` : ''} · mass ${r2(b.totals.mass)} g${b.totals.unweighed ? ` (+${b.totals.unweighed} unweighed)` : ''} · ${b.totals.toPrint} to print · ${b.totals.toBuy} to buy`)
  return out.join('\n')
}
