// Board checks & BOM area: design-rule checks with a fab's limits, unrouted connections, a bill of
// materials (from the schematic, else the board) checked against the board, IPC-2221 trace current
// per net, and the board's vital statistics. Clicking a finding points the PCB area at it.
import { Fragment } from 'preact'
import { useMemo, useState } from 'preact/hooks'
import { eng, parseLength } from '../electronics/calc'
import { boardRules, bom, bomCsv, DEFAULT_RULES, traceCapacity, type BomLine, type BomPart, type Rules, type Violation } from '../electronics/checks'
import { parseSchematic, type Schematic } from '../electronics/schematic'
import { board, boardPath, checks, focusPcb, rules, schematic, selectedNet, selectedRef, setRules, showBoard, showSchematic } from '../electronics/state'
import type { Board, Track, Vec2 } from '../lang/kicad'
import { findAreas } from './areas'
import { docsRev, flash, schematics } from './store'
import { track } from './usage'
import { activateOnKey, copyToClipboard, download, loadLS, naturalCompare, pointInPoly, saveLS } from './util'
import './boardchecks.css'

/** 0.127 → "0.127", 0.1 → "0.1" */
const mm = (v: number, d = 3) => (Number.isFinite(v) ? String(+v.toFixed(d)) : '–')
const mil = (v: number) => String(+(v / 0.0254).toFixed(1))
const dist = (a: Vec2, b: Vec2) => Math.hypot(a[0] - b[0], a[1] - b[1])
const pickRef = (ref: string | undefined) => { selectedRef.value = ref ?? null; track('boardchecks:select') }

/** Point the PCB area at a finding (opening one if none is open) and select what it concerns. */
function goto(path: string, at: Vec2, nets?: string[], refs?: string[]) {
  if (!findAreas('pcb').length) showBoard(path)
  focusPcb(at, 6)
  selectedNet.value = nets?.[0] ?? null
  selectedRef.value = refs?.[0] ?? null
  track('boardchecks:goto')
}

// --- the area ----------------------------------------------------------------------------------

const TABS = [['checks', 'Checks'], ['bom', 'BOM'], ['current', 'Current'], ['summary', 'Summary']] as const
type Tab = (typeof TABS)[number][0]
const TAB_KEY = 'scad.boardchecks.tab'

export function BoardChecksArea() {
  const [tab, setTab] = useState<Tab>(() => { const t = loadLS(TAB_KEY, { t: 'checks' }).t; return TABS.some(([k]) => k === t) ? (t as Tab) : 'checks' })
  const choose = (t: Tab) => { setTab(t); saveLS(TAB_KEY, { t }); track(`boardchecks:${t}`) }
  const bd = board.value, sc = schematic.value, b = bd?.board

  let body
  if (!bd && !sc) {
    body = boardPath.value ? <div class="empty">Reading {boardPath.value}…</div>
      : <div class="empty">No board yet. Add a KiCad <code>.kicad_pcb</code> to the project (drag it into the project folder) to check it against a fab's rules, list its parts and see what its tracks carry. A <code>.kicad_sch</code> alone gives the BOM.</div>
  } else if (tab === 'bom') body = <Bom />
  else if (!b) {
    body = <div class="empty">{bd?.error ? <><span class="bad">{bd.path} didn't load:</span> {bd.error}</>
      : boardPath.value ? `Reading ${boardPath.value}…`
      : <>Only a schematic so far: add its <code>.kicad_pcb</code> to the project for checks, current and the board summary. The BOM tab works from the schematic alone.</>}</div>
  } else body = tab === 'checks' ? <Checks path={bd!.path} b={b} /> : tab === 'current' ? <Current b={b} /> : <Summary b={b} />

  return (
    <div class="analysis boardchecks">
      <nav class="tabs" role="tablist" aria-label="board checks">
        {TABS.map(([k, label]) => <button key={k} role="tab" aria-selected={tab === k} class={tab === k ? 'on' : ''} onClick={() => choose(k)}>{label}</button>)}
      </nav>
      {(bd || sc) && (
        <div class="bc-files small">
          {bd && <button class="link mono" title="show this board in the PCB area" onClick={() => showBoard(bd.path)}>{bd.path}</button>}
          {sc && <button class="link mono" title="show this schematic in the Schematic area" onClick={() => showSchematic(sc.path)}>{sc.path}</button>}
        </div>
      )}
      <div class="tab-body analysis-body" role="tabpanel">{body}</div>
    </div>
  )
}

// --- checks ------------------------------------------------------------------------------------

const RULE_LABELS: Record<string, string> = {
  short: 'Shorts', clearance: 'Clearance', track: 'Track width', annular: 'Annular ring', drill: 'Drill size', hole: 'Hole spacing', edge: 'Board edge', unrouted: 'Unrouted',
}
const ORDER = Object.keys(RULE_LABELS)
const SEV = { error: ['✕', 'bad'], warning: ['⚠', 'warn'] } as const

const FIELDS: [keyof Rules, string, string][] = [
  ['minTrack', 'track width', 'narrowest track'],
  ['minClearance', 'clearance', 'copper to copper of different nets'],
  ['minAnnular', 'annular ring', '(pad or via size − drill) / 2'],
  ['minDrill', 'drill', 'smallest drilled hole'],
  ['edgeClearance', 'copper to edge', 'copper to the board outline and its cutouts'],
  ['holeToHole', 'hole to hole', 'drill edge to drill edge'],
]

// Published 2-layer limits, mm. OSH Park (docs.oshpark.com/services/two-layer): 6/6 mil, 10 mil drill,
// 5 mil ring, 15 mil to the edge; no hole-to-hole minimum, 5 mil recommended. PCBWay standard
// (pcbway.com/capabilities): 4/4 mil, 0.2 mm the smallest drill without a surcharge, 0.15 mm via ring,
// 0.25 mm milled line to edge, 16 mil between component holes. JLCPCB-class is checks.ts's default.
const PRESETS: { id: string; label: string; rules: Rules }[] = [
  { id: 'default', label: 'Default (JLCPCB-class)', rules: DEFAULT_RULES },
  { id: 'oshpark', label: 'OSH Park 2-layer', rules: { minTrack: 0.1524, minClearance: 0.1524, minAnnular: 0.127, minDrill: 0.254, edgeClearance: 0.381, holeToHole: 0.127 } },
  { id: 'pcbway', label: 'PCBWay standard', rules: { minTrack: 0.1, minClearance: 0.1, minAnnular: 0.15, minDrill: 0.2, edgeClearance: 0.25, holeToHole: 0.4064 } },
  { id: 'safe', label: 'Conservative (8/8 mil)', rules: { minTrack: 0.2032, minClearance: 0.2032, minAnnular: 0.2, minDrill: 0.4, edgeClearance: 0.5, holeToHole: 0.5 } },
]
const sameRules = (a: Rules, b: Rules) => FIELDS.every(([k]) => Math.abs(a[k] - b[k]) < 1e-9)
const describe = (r: Rules) => FIELDS.map(([k, l]) => `${l} ${mm(r[k], 4)} mm`).join(', ')

function RulesEditor({ b }: { b: Board }) {
  const r = rules.value
  const preset = PRESETS.find(p => sameRules(p.rules, r))
  const own = boardRules(b), hasOwn = Object.keys(own).length > 0
  const commit = (k: keyof Rules, label: string, el: HTMLInputElement) => {
    const v = parseLength(el.value)
    // over 10 mm is a typo (mils typed as mm, say), not a rule
    if (v === null || v < 0 || v > 10) { flash(`${label}: give a length from 0 to 10 mm (or in mil, e.g. "6 mil")`); el.value = mm(r[k], 4); return }
    el.value = mm(v, 4)
    if (Math.abs(v - r[k]) > 1e-9) { setRules({ [k]: v }); track('boardchecks:rule') }
  }
  return (
    <>
      <div class="analysis-row">
        <label>fab <select aria-label="fab preset" value={preset?.id ?? ''} title={preset ? describe(preset.rules) : 'your own rules'}
          onChange={e => { const p = PRESETS.find(x => x.id === (e.target as HTMLSelectElement).value); if (p) { setRules(p.rules); track('boardchecks:preset') } }}>
          {!preset && <option value="">Custom</option>}
          {PRESETS.map(p => <option key={p.id} value={p.id} title={describe(p.rules)}>{p.label}</option>)}
        </select></label>
        <button title={hasOwn ? `the board file's rules, defaults for the rest: ${describe({ ...DEFAULT_RULES, ...own })}` : describe(DEFAULT_RULES)}
          onClick={() => { setRules({ ...DEFAULT_RULES, ...own }); track('boardchecks:reset') }}>{hasOwn ? 'Reset to board' : 'Reset to defaults'}</button>
      </div>
      <div class="bc-rules">
        {FIELDS.map(([k, label, hint]) => (
          <label key={k} title={hint}>
            <span>{label}</span>
            <input type="text" inputMode="decimal" spellcheck={false} autocomplete="off" aria-label={`${label}, mm`} value={mm(r[k], 4)}
              onChange={e => commit(k, label, e.target as HTMLInputElement)} />
            <span class="dim small bc-mil">mm · {mil(r[k])} mil</span>
          </label>
        ))}
      </div>
    </>
  )
}

/** What sits at a ratsnest end: a pad ("U1.3"), a via or a track end. */
type Anchor = { label: string; ref?: string }
const anchorKey = (net: string, p: Vec2) => `${net}\u0000${Math.round(p[0] * 1000)}\u0000${Math.round(p[1] * 1000)}`
/** One pass over a board's pads and vias, keyed by net and the anchor rounded to 1 µm. */
function anchorsOf(b: Board) {
  const pads = new Map<string, Anchor>()
  for (const p of b.pads) { const k = anchorKey(p.net, p.at); if (!pads.has(k)) pads.set(k, { label: p.number ? `${p.ref}.${p.number}` : p.ref, ref: p.ref }) }
  const vias = new Set(b.vias.map(v => anchorKey(v.net, v.at)))
  return (net: string, p: Vec2): Anchor => {
    const k = anchorKey(net, p)
    return pads.get(k) ?? { label: vias.has(k) ? 'via' : 'track end' }
  }
}

type Found = NonNullable<typeof checks.value>
/** checks.value can throw on a board the DRC chokes on; the error is shown instead of the lists. */
function readChecks(): { c: Found | null; err: string | null } {
  try { return { c: checks.value, err: null } } catch (e) { return { c: null, err: (e as Error).message } }
}

function Checks({ path, b }: { path: string; b: Board }) {
  const { c, err } = readChecks()
  const anchor = useMemo(() => anchorsOf(b), [b])
  // unrouted ones are listed from the ratsnest below, with lengths
  const unrouted = useMemo(() => (c ? c.conn.unrouted.map(u => ({ ...u, len: dist(u.from, u.to), a: anchor(u.net, u.from), z: anchor(u.net, u.to) })) : []), [c, anchor])
  if (err) return <div class="bad">The checks failed: {err}</div>
  if (!c) return null
  const found = c.violations.filter(v => v.rule !== 'unrouted')
  const groups = new Map<string, Violation[]>()
  for (const v of found) (groups.get(v.rule) ?? groups.set(v.rule, []).get(v.rule)!).push(v)
  const rank = (r: string) => (ORDER.includes(r) ? ORDER.indexOf(r) : ORDER.length)
  const sorted = [...groups].sort((a, b) => rank(a[0]) - rank(b[0]) || naturalCompare(a[0], b[0]))
  const worst = (l: Violation[]) => (l.some(v => v.severity === 'error') ? 'error' : 'warning')
  const split = new Set(unrouted.map(u => u.net)).size
  const sel = selectedNet.value

  return (
    <div class="analysis-section">
      <h4>Rules</h4>
      <RulesEditor b={b} />

      <h4>Findings <span class="dim">checked in {c.ms < 1 ? '< 1' : c.ms.toFixed(0)} ms</span></h4>
      <div class="bc-counts" aria-label="findings by rule">
        {!found.length && <span class="bc-count ok">✓ no rule violations</span>}
        {sorted.map(([rule, l]) => { const [icon, cls] = SEV[worst(l)]; return <span key={rule} class="bc-count"><span class={cls} aria-hidden="true">{icon}</span> {l.length} {(RULE_LABELS[rule] ?? rule).toLowerCase()}</span> })}
        {unrouted.length > 0 ? <span class="bc-count"><span class="warn" aria-hidden="true">⚠</span> {unrouted.length} unrouted in {split} net{split > 1 ? 's' : ''}</span>
          : <span class="bc-count ok">✓ all nets routed</span>}
      </div>
      {sorted.map(([rule, l]) => {
        const [icon, cls] = SEV[worst(l)]
        return (
          <details key={rule} class="bc-group" open>
            <summary><span class={cls} aria-hidden="true">{icon}</span> {RULE_LABELS[rule] ?? rule} <span class="dim">({l.length})</span></summary>
            {l.map((v, i) => {
              const [vi, vc] = SEV[v.severity] ?? SEV.error
              return (
                <button key={i} class={`bc-item${v.nets?.[0] && v.nets[0] === sel ? ' sel' : ''}`} title="show on the board" onClick={() => goto(path, v.at, v.nets, v.refs)}>
                  <span class={`bc-sev ${vc}`} role="img" aria-label={v.severity}>{vi}</span><span>{v.message}</span>
                </button>
              )
            })}
          </details>
        )
      })}

      {unrouted.length > 0 && (
        <>
          <h4>Unrouted <span class="dim">({unrouted.length})</span></h4>
          <div class="bc-scroll">
            <table class="grid-table bc-table">
              <thead><tr><th>net</th><th>between</th><th>length</th></tr></thead>
              <tbody>{unrouted.map((u, i) => {
                const go = () => goto(path, [(u.from[0] + u.to[0]) / 2, (u.from[1] + u.to[1]) / 2], [u.net], [u.a.ref, u.z.ref].filter((r): r is string => !!r))
                return (
                  <tr key={i} tabIndex={0} class={u.net === sel ? 'sel' : ''} title="show on the board" onClick={go} onKeyDown={activateOnKey(go)}>
                    <td class="mono">{u.net}</td><td class="mono">{u.a.label} → {u.z.label}</td><td>{mm(u.len, 2)} mm</td>
                  </tr>
                )
              })}</tbody>
            </table>
          </div>
        </>
      )}
      <p class="dim small">A quick check, not KiCad's DRC: copper, drills and the outline against the rules above (zone fills as KiCad last poured them), and connectivity through copper that touches. Click a finding to see it on the board.</p>
    </div>
  )
}

// --- BOM ---------------------------------------------------------------------------------------

// MPN and manufacturer first, like bomCsv's columns
const FIRST = ['MPN', 'Manufacturer']
const columns = (lines: BomLine[]) => {
  const rank = (k: string) => (FIRST.includes(k) ? FIRST.indexOf(k) : FIRST.length)
  return [...new Set(lines.flatMap(l => Object.keys(l.fields)))].sort((a, b) => rank(a) - rank(b) || naturalCompare(a, b))
}
const rowOf = (l: BomLine, keys: string[]) => [String(l.qty), l.refs.join(', '), l.value, l.footprint, ...keys.map(k => l.fields[k] ?? '')]

/** The BOM as a Markdown table, the same columns as bomCsv. */
export function bomMarkdown(lines: BomLine[]) {
  const keys = columns(lines), cell = (s: string) => s.replace(/\\/g, '\\\\').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ')
  const head = ['Qty', 'References', 'Value', 'Footprint', ...keys]
  return [head, head.map(() => '---'), ...lines.map(l => rowOf(l, keys))].map(r => `| ${r.map(cell).join(' | ')} |`).join('\n') + '\n'
}

const fpName = (f: string) => f.slice(f.indexOf(':') + 1)
// KiCad 5 boards name footprints without their library
const sameFootprint = (a: string, b: string) => a === b || (!!a && !!b && (!a.includes(':') || !b.includes(':')) && fpName(a) === fpName(b))
const skipRef = (r: string) => !r || r.startsWith('#') || r === '?' || r.endsWith('**') // power symbols, logos (REF**)

/** Where the schematic and the board disagree: parts on one only, and differing values or footprints. */
export function compareParts(sch: Schematic, b: Board) {
  const syms = new Map<string, Schematic['symbols'][number]>()
  for (const s of sch.symbols) if (!s.power && !skipRef(s.ref) && !syms.has(s.ref)) syms.set(s.ref, s) // the first unit of each
  const parts = new Map(b.components.map(c => [c.ref, c]))
  // mounting holes and fiducials aren't components, but their pads and drawings carry the reference
  const placed = new Set([...parts.keys(), ...b.pads.map(p => p.ref), ...b.graphics.flatMap(g => (g.ref ? [g.ref] : []))])
  const values: { ref: string; sch: string; board: string }[] = [], footprints: typeof values = []
  for (const [ref, s] of syms) {
    const c = parts.get(ref)
    if (!c) continue
    if (s.value !== c.value) values.push({ ref, sch: s.value, board: c.value })
    if (!sameFootprint(s.footprint, c.footprint)) footprints.push({ ref, sch: s.footprint, board: c.footprint })
  }
  return {
    boardOnly: [...placed].filter(r => !skipRef(r) && !syms.has(r)).sort(naturalCompare),
    // "exclude from board" symbols are meant to be missing
    schOnly: [...syms.values()].filter(s => s.onBoard && !placed.has(s.ref)).map(s => s.ref).sort(naturalCompare),
    values: values.sort((a, b) => naturalCompare(a.ref, b.ref)),
    footprints: footprints.sort((a, b) => naturalCompare(a.ref, b.ref)),
  }
}

function Refs({ refs }: { refs: string[] }) {
  const sel = selectedRef.value
  return <div class="bc-refs">{refs.map(r => <button key={r} class={`bc-ref mono${r === sel ? ' on' : ''}`} onClick={() => pickRef(r)}>{r}</button>)}</div>
}

function Mismatches({ title, rows }: { title: string; rows: { ref: string; sch: string; board: string }[] }) {
  const sel = selectedRef.value
  return (
    <>
      <h5>{title} <span class="dim">({rows.length})</span></h5>
      <div class="bc-scroll">
        <table class="grid-table bc-table">
          <thead><tr><th>ref</th><th>schematic</th><th>board</th></tr></thead>
          <tbody>{rows.map(m => (
            <tr key={m.ref} tabIndex={0} class={m.ref === sel ? 'sel' : ''} onClick={() => pickRef(m.ref)} onKeyDown={activateOnKey(() => pickRef(m.ref))}>
              <td class="mono">{m.ref}</td><td class="mono cut" title={m.sch}>{m.sch || <span class="dim">(none)</span>}</td><td class="mono cut" title={m.board}>{m.board || <span class="dim">(none)</span>}</td>
            </tr>
          ))}</tbody>
        </table>
      </div>
    </>
  )
}

/** the BOM's parts: the schematic's symbols, else the board's footprints (both carry KiCad's DNP / not-in-BOM flags) */
export const bomParts = (sch: Schematic | null, b: Board | null): BomPart[] => sch
  ? sch.symbols.filter(s => !s.power).map(s => ({ ref: s.ref, value: s.value, footprint: s.footprint, dnp: s.dnp, inBom: s.inBom, fields: s.fields }))
  : (b?.components ?? []).map(c => ({ ref: c.ref, value: c.value, footprint: c.footprint, dnp: c.dnp, inBom: c.inBom, fields: c.fields }))

/** The sheet a board's BOM comes from: its namesake .kicad_sch in the project, else the one on show. */
type SheetSrc = { path: string; sch: Schematic | null; error: string | null }
function bomSheet(bdPath: string | null, shown: SheetSrc | null): SheetSrc | null {
  if (!bdPath) return shown
  const path = bdPath.replace(/\.kicad_pcb$/i, '.kicad_sch')
  const src = schematics.get(path)
  if (src === undefined) return shown
  try { return { path, sch: parseSchematic(src), error: null } } catch (e) { return { path, sch: null, error: (e as Error).message } }
}

function Bom() {
  const bd = board.value, sc = schematic.value, b = bd?.board ?? null
  const rev = docsRev.value // a sheet loading or changing re-reads it
  // the board decides which sheet to read, not whichever one the Schematic area happens to have open
  const sheet = useMemo(() => bomSheet(bd?.path ?? null, sc && { path: sc.path, sch: sc.sch, error: sc.error }),
    [bd?.path, sc?.path, sc?.sch, sc?.error, rev])
  const raw = sheet?.sch ?? null
  const hier = !!raw?.sheets.length
  const hasParts = !!raw?.symbols.some(s => !s.power)
  // a hierarchical sheet's parts live in subsheets this parser doesn't merge: the board's footprints
  // make the better BOM, and the diff would otherwise call every board part missing
  const fallback = !!b && (!raw || hier || !hasParts)
  const sch = fallback ? null : raw
  const { lines, left } = useMemo(() => {
    const parts = bomParts(sch, b)
    return { lines: bom(parts), left: new Set(parts.filter(p => (p.dnp || p.inBom === false) && !p.ref.startsWith('#')).map(p => p.ref)).size }
  }, [sch, b])
  const diff = useMemo(() => (sch && b ? compareParts(sch, b) : null), [sch, b])
  const keys = columns(lines), sel = selectedRef.value
  const src = sch ? sheet?.path ?? 'schematic' : bd?.path ?? sheet?.path ?? 'board'
  const base = src.split('/').pop()!.replace(/\.kicad_(sch|pcb)$/i, '')

  const csv = () => { download(`${base}_bom.csv`, new Blob([bomCsv(lines)], { type: 'text/csv' })); track('boardchecks:bom csv') }
  const md = () => { download(`${base}_bom.md`, new Blob([bomMarkdown(lines)], { type: 'text/markdown' })); track('boardchecks:bom md') }
  const copy = () => {
    track('boardchecks:bom copy')
    copyToClipboard(bomMarkdown(lines), () => flash('BOM copied as a Markdown table'))
  }
  const clean = diff && !diff.boardOnly.length && !diff.schOnly.length && !diff.values.length && !diff.footprints.length

  return (
    <div class="analysis-section">
      <div class="analysis-row">
        <span class="dim small grow">
          {lines.reduce((s, l) => s + l.qty, 0)} parts in {lines.length} lines, from the {sch ? 'schematic' : "board's footprints"}
          {left > 0 && ` (${left} marked DNP or not in the BOM left out)`}
        </span>
        <button onClick={csv} disabled={!lines.length}>CSV</button>
        <button onClick={md} disabled={!lines.length}>Markdown</button>
        <button onClick={copy} disabled={!lines.length} title="copy the BOM as a Markdown table">Copy</button>
      </div>
      {sheet?.error && <div class="warn small">{sheet.path} didn't load ({sheet.error}){b && "; listing the board's footprints instead"}.</div>}
      {fallback && raw && (hier
        ? <div class="warn small">BOM from the board: hierarchical schematic not merged ({sheet!.path}). Its subsheets aren't read, so the parts come from the board's footprints and the schematic ↔ board diff is skipped.</div>
        : <div class="warn small">BOM from the board: {sheet!.path} lists no parts, so the parts come from the board's footprints and the diff is skipped.</div>)}
      {!sch && bd?.error && <div class="bad small">{bd.path} didn't load: {bd.error}</div>}
      {!lines.length ? <div class="empty">No parts to list.</div> : (
        <div class="bc-scroll">
          <table class="grid-table bc-table">
            <thead><tr><th>qty</th><th>refs</th><th>value</th><th>footprint</th>{keys.map(k => <th key={k}>{k}</th>)}</tr></thead>
            <tbody>{lines.map((l, i) => (
              <tr key={i} tabIndex={0} class={sel && l.refs.includes(sel) ? 'sel' : ''} onClick={() => pickRef(l.refs[0])} onKeyDown={activateOnKey(() => pickRef(l.refs[0]))}>
                <td>{l.qty}</td><td class="mono wrap">{l.refs.join(', ')}</td><td class="cut" title={l.value}>{l.value}</td>
                <td class="mono cut" title={l.footprint}>{l.footprint ? fpName(l.footprint) : <span class="dim">(none)</span>}</td>
                {keys.map(k => <td key={k} class="cut" title={l.fields[k]}>{l.fields[k] ?? ''}</td>)}
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}

      {diff && (
        <>
          <h4>Schematic ↔ board</h4>
          {clean && <div class="ok">✓ The same parts, values and footprints on both</div>}
          {diff.boardOnly.length > 0 && <><h5>Only on the board <span class="dim">({diff.boardOnly.length})</span></h5><Refs refs={diff.boardOnly} /></>}
          {diff.schOnly.length > 0 && <><h5>Only in the schematic <span class="dim">({diff.schOnly.length})</span></h5><Refs refs={diff.schOnly} /></>}
          {diff.values.length > 0 && <Mismatches title="Values differ" rows={diff.values} />}
          {diff.footprints.length > 0 && <Mismatches title="Footprints differ" rows={diff.footprints} />}
          {!clean && <p class="dim small">Update the board from the schematic in KiCad (F8) to bring them back in step.</p>}
        </>
      )}
    </div>
  )
}

// --- current -----------------------------------------------------------------------------------

/** Net names that usually carry supply current: GND, +5V, 3V3, VBUS, VCC_IO, /VIN … */
const POWER = /^(?:[+-]\d|\d+V\d*(?![a-z])|[ADP]?GND|V(?:CC|DD|SS|EE|BUS|BATT?|IN|OUT|SYS|MOT|SUP|PP|\d)|PWR|POWER|BATT?(?![a-z]))/i
export const isPower = (net: string) => POWER.test(net.split('/').pop()!)
const CUR_KEY = 'scad.boardchecks.current'
const OZ = [0.5, 1, 2]

function Current({ b }: { b: Board }) {
  const [opt, setOpt] = useState(() => {
    const o = loadLS(CUR_KEY, { rise: 10, oz: 1 })
    return { rise: Number.isFinite(o.rise) && o.rise >= 1 && o.rise <= 100 ? o.rise : 10, oz: OZ.includes(o.oz) ? o.oz : 1 }
  })
  const set = (p: Partial<typeof opt>) => { const n = { ...opt, ...p }; setOpt(n); saveLS(CUR_KEY, n); track('boardchecks:current') }
  const rows = useMemo(() => {
    const all = traceCapacity(b, { rise: opt.rise, copperOz: opt.oz })
    return [...all.filter(r => isPower(r.net)), ...all.filter(r => !isPower(r.net))]
  }, [b, opt.rise, opt.oz])
  const untracked = b.nets.filter(n => !rows.some(r => r.net === n)).length
  const sel = selectedNet.value
  const pick = (net: string) => { selectedNet.value = net; track('boardchecks:net') }

  return (
    <div class="analysis-section">
      <div class="analysis-row">
        <label>ΔT <input type="number" min={1} max={100} step={1} value={opt.rise} aria-label="allowed temperature rise, °C"
          onChange={e => {
            const el = e.target as HTMLInputElement, v = el.valueAsNumber
            if (Number.isFinite(v) && v >= 1 && v <= 100) set({ rise: v })
            else { flash('temperature rise: 1 to 100 °C'); el.value = String(opt.rise) }
          }} /> °C</label>
        <label>copper <select aria-label="copper weight" value={String(opt.oz)} onChange={e => set({ oz: Number((e.target as HTMLSelectElement).value) })}>
          {OZ.map(o => <option key={o} value={o}>{o} oz ({Math.round(o * 35)} µm)</option>)}
        </select></label>
      </div>
      {!rows.length ? <div class="empty">No routed tracks yet.</div> : (
        <div class="bc-scroll">
          <table class="grid-table bc-table">
            <thead><tr><th>net</th><th>narrowest</th><th>layer</th><th>max current</th></tr></thead>
            <tbody>{rows.map(r => (
              <tr key={r.net} tabIndex={0} class={`${isPower(r.net) ? 'power' : ''}${r.net === sel ? ' sel' : ''}`} onClick={() => pick(r.net)} onKeyDown={activateOnKey(() => pick(r.net))}>
                <td class="mono">{r.net}</td><td>{mm(r.width)} mm <span class="dim">({mil(r.width)} mil)</span></td><td class="mono">{r.layer}</td><td><b>{eng(r.amps, 'A')}</b></td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      <p class="dim small">
        IPC-2221 for the narrowest track of each net, {opt.oz} oz copper, a {opt.rise} °C rise (inner layers carry about half). Supply-looking nets come first.
        Vias, pads and zones aren't counted{untracked > 0 && `; ${untracked} net${untracked > 1 ? 's' : ''} without tracks aren't listed`}. Keep a margin: IPC-2152 is less generous for wide traces.
      </p>
    </div>
  )
}

// --- summary -----------------------------------------------------------------------------------

/** Track length, arcs by their sweep: |start–mid| = 2R·sin(sweep/4), mid being the arc's midpoint. */
export function trackLength(t: Track) {
  if (!t.mid) return dist(t.start, t.end)
  const a = dist(t.start, t.mid), b = dist(t.mid, t.end), c = dist(t.start, t.end)
  const area2 = Math.abs((t.mid[0] - t.start[0]) * (t.end[1] - t.start[1]) - (t.mid[1] - t.start[1]) * (t.end[0] - t.start[0]))
  if (area2 < 1e-12) return a + b
  const r = (a * b * c) / (2 * area2)
  return 4 * r * Math.asin(Math.min(1, a / (2 * r)))
}

const shoelace = (p: Vec2[]) => Math.abs(p.reduce((s, a, i) => { const b = p[(i + 1) % p.length]; return s + a[0] * b[1] - b[0] * a[1] }, 0)) / 2
function inside(p: Vec2, poly: Vec2[]) {
  let inn = false
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const a = poly[i], b = poly[j]
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < ((b[0] - a[0]) * (p[1] - a[1])) / (b[1] - a[1]) + a[0]) inn = !inn
  }
  return inn
}
/** Board area: outline loops by nesting depth, so cutouts subtract and islands inside them add back. */
export function boardArea(b: Board) {
  const loops = b.outline.paths.map(p => p.map(i => b.outline.points[i])).filter(l => l.length >= 3)
  return loops.reduce((s, l, i) => s + (loops.filter((o, j) => j !== i && pointInPoly(l[0], o)).length % 2 ? -1 : 1) * shoelace(l), 0)
}

const count = <T,>(xs: T[], f: (x: T) => boolean) => xs.reduce((n, x) => n + (f(x) ? 1 : 0), 0)
const least = (xs: number[]) => { const v = xs.filter(x => x > 0); return v.length ? Math.min(...v) : NaN }

function Summary({ b }: { b: Board }) {
  const s = useMemo(() => {
    const length = b.tracks.reduce((n, t) => n + trackLength(t), 0)
    const hot = b.components.filter(c => c.power !== undefined).sort((x, y) => y.power! - x.power!)
    return {
      area: boardArea(b), length, hot, watts: hot.reduce((n, c) => n + c.power!, 0),
      top: count(b.components, c => c.side === 'top'), tht: count(b.components, c => c.tht),
      smdPads: count(b.pads, p => p.kind === 'smd'), thtPads: count(b.pads, p => p.kind === 'thru_hole'), npth: count(b.pads, p => p.kind === 'np_thru_hole'),
      plated: count(b.holes, h => h.plated), track: least(b.tracks.map(t => t.width)),
      drill: least([...b.holes.map(h => h.d), ...b.vias.map(v => v.drill)]),
    }
  }, [b])
  const rows: [string, string, string?][] = [
    ['size', `${mm(b.size[0], 2)} × ${mm(b.size[1], 2)} mm`],
    ['area', `${mm(s.area / 100, 2)} cm²`, 'inside the outline, cutouts taken out'],
    ['thickness', `${mm(b.thickness, 2)} mm`],
    ['copper layers', `${b.copperLayers.length} (${b.copperLayers.join(', ')})`],
    ['parts', `${b.components.length}: ${s.top} top, ${b.components.length - s.top} bottom · ${b.components.length - s.tht} SMD, ${s.tht} THT`, 'mounting holes and fiducials not counted'],
    ['pads', `${b.pads.length}: ${s.smdPads} SMD, ${s.thtPads} plated through${s.npth ? `, ${s.npth} unplated` : ''}`],
    ['holes', `${b.holes.length} (${s.plated} plated, ${b.holes.length - s.plated} unplated) + ${b.vias.length} vias`],
    ['tracks', `${b.tracks.length}, ${s.length < 1000 ? `${mm(s.length, 1)} mm` : `${mm(s.length / 1000, 2)} m`} in all`],
    ['nets', String(b.nets.length)],
    ['zones', String(count(b.zones, z => !z.keepout)) + (b.zones.some(z => z.keepout) ? ` + ${count(b.zones, z => z.keepout)} keep-out` : '')],
    ['narrowest track', Number.isFinite(s.track) ? `${mm(s.track)} mm (${mil(s.track)} mil)` : '–'],
    ['smallest drill', Number.isFinite(s.drill) ? `${mm(s.drill)} mm (${mil(s.drill)} mil)` : '–'],
    ['heat', s.hot.length ? `${eng(s.watts, 'W')} from ${s.hot.length} part${s.hot.length > 1 ? 's' : ''}` : 'no part states a Power field', 'from the footprints\' "Power" (or "Dissipation") fields'],
  ]
  const sel = selectedRef.value
  return (
    <div class="analysis-section">
      <dl class="bc-kv">{rows.map(([k, v, t]) => <Fragment key={k}><dt title={t}>{k}</dt><dd title={t}>{v}</dd></Fragment>)}</dl>
      {s.hot.length > 0 && (
        <>
          <h4>Heat sources</h4>
          <div class="bc-refs">{s.hot.map(c => <button key={c.ref} class={`bc-ref mono${c.ref === sel ? ' on' : ''}`} onClick={() => pickRef(c.ref)}>{c.ref} {eng(c.power!, 'W')}</button>)}</div>
        </>
      )}
      {b.warnings.length > 0 && (
        <>
          <h4>Warnings</h4>
          {b.warnings.map((w, i) => <div key={i} class="warn small">⚠ {w}</div>)}
        </>
      )}
    </div>
  )
}
