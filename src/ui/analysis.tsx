// Engineering analysis area: per-part materials, mass properties and print estimates, overhang
// and wall-thickness maps, and a steady-state thermal simulation. Heavy work runs in the
// analysis worker; colour maps are painted onto every 3D view through `heatmap`.
import { effect, signal } from '@preact/signals'
import { useLayoutEffect, useMemo, useState } from 'preact/hooks'
import { MATERIALS, guessMaterial, printable } from '../analysis/materials'
import { analysisMaterial } from '../analysis/bom'
import { massProperties, sectionArea, surfaceArea, triArea, triNormal, type Vec3 } from '../analysis/mesh'
import { printEstimate } from '../analysis/print'
import { boxTemps } from '../analysis/thermal'
import type { AnalysisReply, AnalysisRequest, ThermalJobResult, ThicknessJobResult } from '../analysis/worker'
import { modelParts, selectedRef } from '../electronics/state'
import type { EvalResult, TreeNode } from '../kernel/run'
import { active, flash, highlight, shown } from './store'
import { track } from './usage'
import { download, loadLS, saveLS } from './util'

// --- shared state ----------------------------------------------------------------------

/** A colour map painted over the model: per-part vertex colours plus what the legend shows. */
export type Heatmap = {
  /** what it was computed from, so invalidating a result can clear the map it painted */
  kind: 'thermal' | 'thickness' | 'overhang'
  colors: Map<string, Float32Array>
  legend: { title: string; min: number; max: number; unit: string; stops: string[] }
}
export const heatmap = signal<Heatmap | null>(null)

/** Material per part name, remembered per file. Unpicked: the code's (part(material = "petg"), a finish's), else a guess from the name. */
export const materials = signal<Record<string, string>>({})
let materialsFile: string | null = null
export function materialOf(name: string) {
  if (materialsFile !== active.value) {
    materialsFile = active.value
    materials.value = loadLS(`scad.materials:${materialsFile}`, {} as Record<string, string>)
  }
  const p = shown.value?.result.parts.find(p => p.name === name)
  return materials.value[name] ?? (p ? analysisMaterial(p) : guessMaterial(name))
}
function setMaterial(name: string, id: string) {
  materials.value = { ...materials.value, [name]: id }
  saveLS(`scad.materials:${active.value}`, materials.value)
}

// display colours for the 3D view's "material" shading
const MATERIAL_COLORS: Record<string, string> = {
  pla: '#e9d8a6', petg: '#8ecae6', abs: '#f4a261', asa: '#e76f51', tpu: '#3a3a3a', pa12: '#f1ece2', pc: '#cdeffc',
  aluminium_6061: '#c9ced6', aluminium_cast: '#a9afb8', copper: '#c87533', brass: '#d4b44a', steel_304: '#8e959c',
  fr4: '#3c7d3c', pcb_fr4: '#2f6b3a', mcpcb: '#ececec', silicone_gel: '#e8f6ff', thermal_paste: '#9aa0a6',
}
export const materialColors = (names: string[]) => new Map(names.map(n => [n, MATERIAL_COLORS[materialOf(n)] ?? '#9aa3ad']))

// rough continuous-service limits for printed plastics, °C (below the glass transition)
const SERVICE: Record<string, number> = { pla: 50, petg: 70, abs: 90, asa: 90, tpu: 70, pa12: 90, pc: 115, silicone_gel: 150 }

// --- worker --------------------------------------------------------------------------------

let worker: Worker | null = null
let seq = 0
type Kind = Exclude<AnalysisRequest['type'], 'cancel'>
const progress = signal<Partial<Record<Kind, { stage: string; fraction: number }>>>({})
const pending = new Map<number, { type: Kind; resolve: (r: unknown) => void; reject: (e: Error) => void }>()
const abort = (why: string) => Object.assign(new Error(why), { name: 'AbortError' })

type Job = { [K in Kind]: Omit<Extract<AnalysisRequest, { type: K }>, 'seq'> }[Kind]

function run<T>(req: Job, transfer: Transferable[] = []): Promise<T> {
  if (!worker) {
    worker = new Worker(new URL('../analysis/worker.ts', import.meta.url), { type: 'module' })
    worker.onmessage = (e: MessageEvent<AnalysisReply>) => {
      const m = e.data, p = pending.get(m.seq)
      if (!p) return // superseded or cancelled
      if (m.type === 'progress') { progress.value = { ...progress.value, [p.type]: { stage: m.stage, fraction: m.fraction } }; return }
      pending.delete(m.seq)
      progress.value = { ...progress.value, [p.type]: undefined }
      if (m.type === 'error') p.reject(new Error(m.message))
      else p.resolve(m.result)
    }
  }
  const s = ++seq
  // a newer job of the same kind supersedes the older one in the worker, which then never replies.
  // The other kind keeps running: the worker tracks the latest seq per kind.
  for (const [k, p] of pending) if (p.type === req.type) { p.reject(abort('superseded')); pending.delete(k) }
  return new Promise<T>((resolve, reject) => {
    pending.set(s, { type: req.type, resolve: resolve as (r: unknown) => void, reject })
    worker!.postMessage({ ...req, seq: s }, transfer)
  })
}

function cancel(type: Kind) {
  // supersedes the running job in the worker, which drops it at its next progress report
  worker?.postMessage({ type: 'cancel', of: type, seq: ++seq } satisfies AnalysisRequest)
  for (const [k, p] of pending) if (p.type === type) { p.reject(abort('cancelled')); pending.delete(k) }
  progress.value = { ...progress.value, [type]: undefined }
}

// --- colour maps -----------------------------------------------------------------------------

const THERMAL = ['#1d3b8f', '#2f80ed', '#29c6c4', '#f2d03b', '#f2994a', '#d7263d']
const THICK = ['#d7263d', '#f2994a', '#f2d03b', '#8bdc6a', '#2fae6a']
const hex = (c: string) => [1, 3, 5].map(i => parseInt(c.slice(i, i + 2), 16) / 255)
const toLinear = (x: number) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4) // vertex colours are linear

function ramp(stops: string[]) {
  const rgb = stops.map(s => hex(s).map(toLinear))
  return (t: number, out: Float32Array, at: number) => {
    if (!Number.isFinite(t)) { out[at] = out[at + 1] = out[at + 2] = 0.18; return } // no data: grey
    const x = Math.min(1, Math.max(0, t)) * (rgb.length - 1)
    const i = Math.min(rgb.length - 2, Math.floor(x)), f = x - i
    for (let k = 0; k < 3; k++) out[at + k] = rgb[i][k] + (rgb[i + 1][k] - rgb[i][k]) * f
  }
}

/** Per-vertex scalar → vertex colours over [min, max]. */
function paint(values: Float32Array, min: number, max: number, stops: string[]) {
  const col = new Float32Array(values.length * 3)
  const c = ramp(stops)
  for (let v = 0; v < values.length; v++) c((values[v] - min) / (max - min || 1), col, 3 * v)
  return col
}

// --- the area ----------------------------------------------------------------------------------

export function AnalysisPanel() {
  const [tab, setTab] = useState<'properties' | 'printability' | 'thermal'>(() => loadLS('scad.analysis.tab', { t: 'properties' as 'properties' | 'printability' | 'thermal' }).t)
  const choose = (t: typeof tab) => { setTab(t); saveLS('scad.analysis.tab', { t }) }
  const r = shown.value?.result
  return (
    <div class="analysis">
      <nav class="tabs" role="tablist">
        {(['properties', 'printability', 'thermal'] as const).map(t => (
          <button key={t} role="tab" aria-selected={tab === t} class={tab === t ? 'on' : ''} onClick={() => choose(t)}>{t[0].toUpperCase() + t.slice(1)}</button>
        ))}
        {heatmap.value && <button class="right" onClick={() => { heatmap.value = null }} title="show the model's own colours">Clear map</button>}
      </nav>
      <div class="tab-body analysis-body">
        {!r?.parts.length ? <div class="empty">No geometry yet. Open a model that evaluates.</div>
          : tab === 'properties' ? <Properties /> : tab === 'printability' ? <Printability /> : <Thermal />}
      </div>
    </div>
  )
}

function MaterialSelect({ name }: { name: string }) {
  return (
    <select aria-label={`material of ${name}`} value={materialOf(name)} onChange={e => setMaterial(name, (e.target as HTMLSelectElement).value)}>
      {Object.values(MATERIALS).map(m => <option key={m.id} value={m.id} title={m.note}>{m.label}</option>)}
    </select>
  )
}

const f1 = (x: number) => (Number.isFinite(x) ? x.toFixed(1) : '–')
const f2 = (x: number) => (Number.isFinite(x) ? x.toFixed(2) : '–')
const vec = (v: Vec3) => v.map(x => x.toFixed(1)).join(', ')

// --- properties ---------------------------------------------------------------------------------

type PrintSettings = { infill: number; walls: number; layer: number }

// bought parts (vitamins, boards) aren't printed or made of the picked material: the BOM weighs them
const usePrinted = () => { const all = shown.value!.result.parts; return useMemo(() => all.filter(p => p.kind === 'printed'), [all]) }

function Properties() {
  const parts = usePrinted()
  const [ps, setPs] = useState<PrintSettings>(() => loadLS('scad.print', { infill: 0.2, walls: 3, layer: 0.2 }))
  const set = (patch: Partial<PrintSettings>) => { const n = { ...ps, ...patch }; setPs(n); saveLS('scad.print', n) }
  void materials.value // re-render on material changes
  // exact integrals and surface area: only the mesh and its materials, not the print settings
  const solids = useMemo(() => parts.filter(p => p.positions.length).map(p => {
    const mat = materialOf(p.name)
    return { name: p.name, mat, mp: massProperties(p.positions, MATERIALS[mat]?.density ?? 1), area: surfaceArea(p.positions) }
  }), [parts, materials.value])
  // slicer-free estimates on top: cheap, so an infill step re-runs only this
  const rows = useMemo(() => solids.map(s => ({
    ...s,
    est: printable(s.mat) ? printEstimate(s.mp.volume, s.area, { densityGPerCm3: MATERIALS[s.mat].density, infill: ps.infill, walls: ps.walls, layer: ps.layer }) : null,
  })), [solids, ps])
  const mass = rows.reduce((s, r) => s + r.mp.mass, 0)
  const com = rows.reduce((c, r) => c.map((x, i) => x + r.mp.centre[i] * r.mp.mass) as Vec3, [0, 0, 0] as Vec3).map(x => x / (mass || 1)) as Vec3
  const printed = rows.filter(r => r.est)
  const filament = printed.reduce((s, r) => s + r.est!.grams, 0), minutes = printed.reduce((s, r) => s + r.est!.minutes, 0)

  const bom = (kind: 'csv' | 'md') => {
    track(`analysis:bom ${kind}`)
    const head = ['part', 'material', 'volume cm³', 'mass g', 'area cm²', 'print g', 'print min']
    const lines = rows.map(r => [r.name, MATERIALS[r.mat]?.label ?? r.mat, f2(r.mp.volume / 1000), f1(r.mp.mass), f2(r.area / 100), r.est ? f1(r.est.grams) : '', r.est ? f1(r.est.minutes) : ''])
    const text = kind === 'csv'
      ? [head, ...lines].map(l => l.map(c => (/[",]/.test(c) ? `"${c.replace(/"/g, '""')}"` : c)).join(',')).join('\n')
      : [`| ${head.join(' | ')} |`, `|${head.map(() => '---').join('|')}|`, ...lines.map(l => `| ${l.join(' | ')} |`)].join('\n')
    if (kind === 'md') { void navigator.clipboard.writeText(text).then(() => flash('BOM copied as Markdown')); return }
    download(`${(active.value ?? 'model').split('/').pop()!.replace(/\.scad$/, '')}_bom.csv`, new Blob([text], { type: 'text/csv' }))
  }

  return (
    <div class="analysis-section">
      <table class="grid-table">
        <thead><tr><th>part</th><th>material</th><th>volume</th><th>mass</th><th>area</th><th>centre of mass (mm)</th><th>print</th></tr></thead>
        <tbody>
          {rows.map(r => (
            <tr key={r.name}>
              <td class="mono">{r.name}</td>
              <td><MaterialSelect name={r.name} /></td>
              <td>{f2(r.mp.volume / 1000)} cm³</td>
              <td title={`principal moments of inertia ${r.mp.principal.map(x => x.toFixed(0)).join(', ')} g·mm²`}>{f1(r.mp.mass)} g</td>
              <td>{f2(r.area / 100)} cm²</td>
              <td class="mono dim">{vec(r.mp.centre)}</td>
              <td>{r.est ? `${f1(r.est.grams)} g · ${Math.round(r.est.minutes)} min` : <span class="dim">not printed</span>}</td>
            </tr>
          ))}
        </tbody>
        <tfoot>
          <tr><td>total</td><td /><td /><td><b>{f1(mass)} g</b></td><td /><td class="mono dim">{vec(com)}</td><td>{printed.length ? `${f1(filament)} g · ${Math.round(minutes)} min` : ''}</td></tr>
        </tfoot>
      </table>
      <div class="analysis-row">
        <label>infill <input type="number" min={0} max={100} step={5} value={Math.round(ps.infill * 100)} aria-label="infill percent"
          onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v)) set({ infill: Math.min(1, Math.max(0, v / 100)) }) }} />%</label>
        <label>walls <input type="number" min={1} max={10} value={ps.walls} aria-label="wall count"
          onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v)) set({ walls: Math.max(1, Math.round(v)) }) }} /></label>
        <label>layer <input type="number" min={0.05} max={0.6} step={0.04} value={ps.layer} aria-label="layer height"
          onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v) && v > 0) set({ layer: v }) }} /> mm</label>
        <span class="grow" />
        <button onClick={() => bom('csv')}>Export BOM (CSV)</button>
        <button onClick={() => bom('md')}>Copy BOM (Markdown)</button>
      </div>
      <p class="dim small">Print estimates are slicer-free approximations (±20 %): perimeters under the surface, infill inside. Masses use the material densities; hover a mass for its principal moments of inertia.</p>
    </div>
  )
}

// --- printability --------------------------------------------------------------------------------

/**
 * A part's triangles that can overhang, sorted by n·up and prefix-summed by area. The slider then
 * only binary-searches for the angle's area and walks the marked triangles for the mask, instead
 * of rescanning every triangle (and every normal) per notch.
 */
export type OverhangIndex = {
  /** print-pose positions the mask indexes */
  positions: Float32Array
  /** triangle ids, ascending by n·up; faces resting on the build plate are left out (they never overhang) */
  order: Uint32Array
  /** n·up for each entry of `order` */
  nup: Float32Array
  /** cum[k]: area of order[0..k), mm² */
  cum: Float64Array
}

/** Per-part share of the overhang work: normals, plate test and sort, once per mesh. */
export function overhangIndex(positions: Float32Array, up: Vec3 = [0, 0, 1]): OverhangIndex {
  const ul = Math.hypot(...up) || 1
  const u = up.map(x => x / ul) as Vec3
  const n = Math.floor(positions.length / 9)
  let lo = Infinity, hi = -Infinity
  for (let i = 0; i < positions.length; i += 3) {
    const h = positions[i] * u[0] + positions[i + 1] * u[1] + positions[i + 2] * u[2]
    if (h < lo) lo = h
    if (h > hi) hi = h
  }
  const eps = 1e-3 * Math.max(hi - lo, 1e-9)
  const nup = new Float32Array(n), area = new Float64Array(n), keep: number[] = []
  const nrm = [0, 0, 0]
  for (let t = 0; t < n; t++) {
    const o = 9 * t
    let onPlate = true
    for (let k = 0; k < 9 && onPlate; k += 3) {
      onPlate = Math.abs(positions[o + k] * u[0] + positions[o + k + 1] * u[1] + positions[o + k + 2] * u[2] - lo) <= eps
    }
    if (onPlate) continue
    triNormal(positions, o, nrm)
    nup[t] = nrm[0] * u[0] + nrm[1] * u[1] + nrm[2] * u[2]
    area[t] = triArea(positions, o)
    keep.push(t)
  }
  keep.sort((a, b) => nup[a] - nup[b])
  const order = Uint32Array.from(keep), sorted = new Float32Array(keep.length), cum = new Float64Array(keep.length + 1)
  for (let k = 0; k < keep.length; k++) { sorted[k] = nup[order[k]]; cum[k + 1] = cum[k] + area[order[k]] }
  return { positions, order, nup: sorted, cum }
}

/** A face at overhang angle α (0 = wall, 90 = ceiling) has n·up = −sin α: the overhang threshold. */
const overhangLimit = (angle: number) => -Math.sin((angle * Math.PI) / 180)

/** Entries of a sorted n·up array below the threshold: one binary search, O(log n). */
function overhangCut(ix: OverhangIndex, angle: number) {
  const x = overhangLimit(angle)
  let lo = 0, hi = ix.nup.length
  while (lo < hi) { const m = (lo + hi) >> 1; if (ix.nup[m] < x) lo = m + 1; else hi = m }
  return lo
}

/** Overhanging area at an angle, mm²: a prefix-sum lookup after the search. */
export const overhangArea = (ix: OverhangIndex, angle: number) => ix.cum[overhangCut(ix, angle)]

/** Per-triangle mask at an angle (1 = needs support), for painting the map. */
export function overhangMask(ix: OverhangIndex, angle: number) {
  const mask = new Uint8Array(ix.positions.length / 9)
  const cut = overhangCut(ix, angle)
  for (let k = 0; k < cut; k++) mask[ix.order[k]] = 1
  return mask
}

function Printability() {
  const parts = usePrinted()
  const [angle, setAngle] = useState(45)
  const [thin, setThin] = useState(1.2)
  const [busyT, setBusyT] = useState(false)
  const [measured, setThick] = useState<(ThicknessJobResult & { of: typeof parts }) | null>(null)
  // rows are by part index: stale after a re-evaluation that changed the parts
  const thick = measured && sameBodies(measured.of, parts) ? measured : null
  // a wall thinner than a voxel has no measurable thickness, only an upper bound
  const mm = (x: number) => (thick && x < thick.cell ? `< ${f2(thick.cell)}` : f2(x))
  // overhangs are a printability check: measured in print pose. One scan per mesh, then per angle
  // only a binary search in the sorted n·up list: dragging the slider is O(log n), not O(tris).
  const indexes = useMemo(() => parts.map(p => overhangIndex((p.print ?? p).positions)), [parts])
  const over = useMemo(() => indexes.map((ix, i) => ({ name: parts[i].name, area: overhangArea(ix, angle) })), [indexes, parts, angle])

  const showOverhangs = () => {
    track('analysis:overhangs')
    const colors = new Map<string, Float32Array>()
    const bad = ramp(['#d7263d', '#d7263d']), ok = ramp(['#9aa3ad', '#9aa3ad'])
    for (const [i, p] of parts.entries()) {
      const mask = overhangMask(indexes[i], angle)
      const col = new Float32Array(p.positions.length)
      for (let t = 0; t < p.positions.length / 9; t++) for (let k = 0; k < 3; k++) (mask[t] ? bad : ok)(0, col, 9 * t + 3 * k)
      colors.set(p.name, col)
    }
    heatmap.value = { kind: 'overhang', colors, legend: { title: `overhang > ${angle}°`, min: 0, max: 1, unit: '', stops: ['#9aa3ad', '#d7263d'] } }
  }

  const runThickness = async () => {
    setBusyT(true)
    track('analysis:wall thickness')
    try {
      const res = await run<ThicknessJobResult>({ type: 'thickness', parts: parts.map(p => ({ name: p.name, positions: p.positions })) })
      const now = shown.value?.result
      if (!now || !sameBodies(now.parts.filter(p => p.kind === 'printed'), parts)) return flash('the model changed while measuring: measure again')
      setThick({ ...res, of: parts })
      const colors = new Map<string, Float32Array>()
      res.parts.forEach((t, i) => colors.set(parts[i].name, paint(t.thickness, 0, thin * 3, THICK)))
      heatmap.value = { kind: 'thickness', colors, legend: { title: 'wall thickness', min: 0, max: thin * 3, unit: 'mm', stops: THICK } }
    } catch (e) { if ((e as Error).name !== 'AbortError') flash(`thickness failed: ${(e as Error).message}`) }
    finally { setBusyT(false) }
  }

  return (
    <div class="analysis-section">
      <h4>Overhangs</h4>
      <div class="analysis-row">
        <label>steeper than <input type="range" min={20} max={80} value={angle} aria-label="overhang angle" onInput={e => setAngle((e.target as HTMLInputElement).valueAsNumber)} /> {angle}° from vertical</label>
        <button onClick={showOverhangs}>Show on model</button>
      </div>
      <table class="grid-table">
        <thead><tr><th>part</th><th>overhanging area</th><th /></tr></thead>
        <tbody>{over.map(o => <tr key={o.name}><td class="mono">{o.name}</td><td>{f1(o.area)} mm²</td><td class={o.area > 1 ? 'warn' : 'ok'}>{o.area > 1 ? 'needs support, a chamfer or another orientation' : 'prints without support'}</td></tr>)}</tbody>
      </table>
      <p class="dim small">Faces resting on the build plate don't count. Bridges show as overhangs; short ones print fine.</p>

      <h4>Wall thickness</h4>
      <div class="analysis-row">
        <label>flag walls thinner than <input type="number" min={0.2} max={10} step={0.1} value={thin} aria-label="minimum wall"
          onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (v > 0) setThin(v) }} /> mm</label>
        <button onClick={runThickness} disabled={busyT}>{busyT ? 'measuring…' : 'Measure'}</button>
        {busyT && <Progress kind="thickness" />}
      </div>
      {thick && (
        <table class="grid-table">
          <thead><tr><th>part</th><th>thinnest</th><th>5 %</th><th>median</th><th /></tr></thead>
          <tbody>{thick.parts.map((t, i) => (
            <tr key={i}><td class="mono">{parts[i]?.name}</td><td>{mm(t.min)} mm</td><td>{mm(t.p5)} mm</td><td>{mm(t.p50)} mm</td>
              <td class={t.p5 < thin ? 'bad' : 'ok'}>{t.p5 < thin ? 'thin walls: check the red areas' : 'ok'}</td></tr>
          ))}</tbody>
        </table>
      )}
      {thick && <p class="dim small">Measured through a {f2(thick.cell)} mm voxel grid along each surface's inward normal; sharp edges read thin, walls under one voxel read "&lt; {f2(thick.cell)}", and faces buried in another part stay grey.</p>}
    </div>
  )
}

// --- thermal ----------------------------------------------------------------------------------------

// a box source follows its instance (by instances() key) through re-evaluations
type Source = { kind: 'part'; part: string; watts: number } | { kind: 'box'; label: string; key: string; watts: number }
type ThermalSetup = { ambient: number; h: number; contact: number; cells: number; ghosts: boolean }
const H_PRESETS: [string, number][] = [['sealed enclosure', 5], ['still air', 10], ['light airflow', 25], ['fan', 50]]
const CONTACT: [string, number][] = [['bonded (ideal)', 0], ['thermal paste', 25000], ['pressed, dry', 2000], ['printed on metal', 500]]

/** Heat sources, remembered per file like materials. */
const sources = signal<Source[]>([])
effect(() => { sources.value = loadLS(`scad.thermal.sources:${active.value}`, { list: [] as Source[] }).list })
// Board parts (lib/pcb.scad's pcb_part(ref, watts)): include/watts overrides by ref, remembered per file.
// Unset fields follow the board, so "use board values" clears them.
type BoardPick = { on?: boolean; watts?: number }
const boardPicks = signal<Record<string, BoardPick>>({})
effect(() => { boardPicks.value = loadLS(`scad.thermal.board:${active.value}`, {} as Record<string, BoardPick>) })
const setPicks = (v: Record<string, BoardPick>) => { boardPicks.value = v; saveLS(`scad.thermal.board:${active.value}`, v) }
// the label shows evaluated arguments: pcb_part("U1", 0.6), or named, pcb_part(ref="U1", watts=0.6)
const WATTS = /^pcb_part\((?:ref\s*=\s*)?"(?:[^"\\]|\\.)*"\s*,\s*(?:watts\s*=\s*)?([-+]?[\d.]+(?:e[-+]?\d+)?)/i
/** The watts a pcb_part instance was drawn with (0 when absent or not a positive number). */
const labelWatts = (label: string) => { const w = Number(WATTS.exec(label)?.[1]); return w > 0 ? w : 0 }
// junction limits are higher, but these are box averages: a part reading near them runs hotter inside
const HOT = 85, MAX = 125

// mats: what was simulated, so changing a material doesn't relabel the result; parts: bodies[0..parts) are parts, the rest ghosts
// board: every board part's instance boxes and the watts it got, sampled after the run
type BoardRun = { ref: string; boxes: [Vec3, Vec3][]; watts: number }

/** Ids of every node at or under a % (reference) node. */
export function ghostIds(t: TreeNode | null | undefined) {
  const s = new Set<number>()
  const visit = (n: TreeNode, g: boolean) => { g = g || n.mod.includes('%'); if (g) s.add(n.id); n.children.forEach(c => visit(c, g)) }
  if (t) visit(t, false)
  return s
}

/**
 * One row per board ref with each instance's own box: a ref drawn more than once (a loop, both
 * sides) heats each copy where it is, not the union, which spans whatever lies between them.
 * `skip`: instances left out of the run (% ghosts when they are excluded), so they heat nothing.
 */
export function boardRows(parts: Map<string, TreeNode[]>, picks: Record<string, BoardPick>, skip: Set<number>) {
  return [...parts].map(([ref, ns]) => {
    const boxes = ns.filter(n => !skip.has(n.id)).flatMap(n => (n.bbox ? [n.bbox as [Vec3, Vec3]] : []))
    const own = labelWatts(ns[0].label), pick = picks[ref] ?? {}
    return { ref, boxes, own, on: pick.on ?? true, watts: pick.watts ?? own }
  }).sort((a, b) => a.ref.localeCompare(b.ref, undefined, { numeric: true }))
}

/** A row's watts split over its instances: the total stays what the row says. */
export const boardSources = (rows: { ref: string; boxes: [Vec3, Vec3][]; watts: number }[]) =>
  rows.flatMap(p => p.boxes.map(box => ({ box, watts: p.watts / p.boxes.length, name: p.ref })))

/** boxTemps over several boxes as one: max of the maxes, cell-weighted mean. */
export function combineTemps(ts: { max: number; mean: number; cells: number }[]) {
  const hit = ts.filter(t => t.cells), cells = hit.reduce((s, t) => s + t.cells, 0)
  return cells ? { max: Math.max(...hit.map(t => t.max)), mean: hit.reduce((s, t) => s + t.mean * t.cells, 0) / cells, cells } : { max: NaN, mean: NaN, cells: 0 }
}

/** The board ref whose pcb_part instance is, or contains, this node. */
export function boardPartOf(n: TreeNode, parts: Map<string, TreeNode[]>) {
  const inPart = (m: TreeNode): boolean => m.id === n.id || m.children.some(inPart)
  return [...parts].find(([, ns]) => ns.some(inPart))?.[0]
}
/**
 * A finished run with everything it was solved from: the conditions (so the footnote can state
 * them) and a signature of its materials and heat sources (so a result is never shown under
 * inputs it wasn't computed from).
 */
type ThermalRun = {
  result: ThermalJobResult
  names: string[]
  mats: string[]
  parts: number
  setup: ThermalSetup
  board: BoardRun[]
  /** runInputs(...).key of the click that solved it */
  inputs: string
}
const thermal = signal<ThermalRun | null>(null)
// a new model (an edit, another file) invalidates maps and results computed on the old one,
// even with no Analysis area open: the map is painted on every 3D view
// identical geometry (the project zip and agent tools re-evaluate unchanged text) keeps them
let lastGeometry: EvalResult | null = null
effect(() => {
  const r = shown.value?.result ?? null
  if (r && lastGeometry && sameGeometry(r, lastGeometry)) return
  lastGeometry = r
  heatmap.value = null
  thermal.value = null
})

type Body = { name?: string; label?: string; positions: Float32Array }
const sameArray = (x: Float32Array, y: Float32Array) => x === y || (x.length === y.length && x.every((v, i) => v === y[i]))
const sameBodies = (a: Body[], b: Body[]) => a === b || (a.length === b.length && a.every((p, i) => p.name === b[i].name && p.label === b[i].label && sameArray(p.positions, b[i].positions)))
/** Same parts, ghosts and triangles: a re-evaluation that changed nothing analysis depends on. */
export const sameGeometry = (a: EvalResult, b: EvalResult) => sameBodies(a.parts, b.parts) && sameBodies(a.ghosts, b.ghosts)

type BoardRow = ReturnType<typeof boardRows>[number]

/**
 * The heat sources a run sends, and a signature of all its inputs: conditions, per-body materials
 * and sources. The geometry itself is covered by the `sameGeometry` effect above.
 */
export function runInputs(setup: ThermalSetup, mats: string[], bodies: Body[], srcs: Source[], heated: BoardRow[], nodes: Map<string, TreeNode>) {
  const boxOf = (s: Source) => (s.kind === 'box' ? (nodes.get(s.key)?.bbox ?? null) as [Vec3, Vec3] | null : null)
  const list = [
    ...srcs.map(s => (s.kind === 'part'
      ? { part: bodies.findIndex(b => b.name === s.part), watts: s.watts, name: `on ${s.part}` }
      : { box: boxOf(s) as [Vec3, Vec3], watts: s.watts, name: `at ${nodes.get(s.key)?.label ?? s.label}` })),
    ...boardSources(heated),
  ]
  const key = JSON.stringify([
    setup.ambient, setup.h, setup.contact, setup.cells, setup.ghosts,
    bodies.map((b, i) => [b.name, mats[i]]),
    list.map(s => ('part' in s ? ['part', s.part, s.watts] : ['box', s.box, s.watts])),
    heated.map(p => [p.ref, p.boxes, p.watts]),
  ])
  return { list, key }
}

// how the conditions the result was solved with read in its footnote
const hName = (h: number) => H_PRESETS.find(([, v]) => v === h)?.[0] ?? `${h} W/m²K`
const jointName = (c: number) => CONTACT.find(([, v]) => v === c)?.[0] ?? `${c} W/m²K`
const RESOLUTION: [number, string][] = [[200_000, 'draft'], [600_000, 'normal'], [2_000_000, 'fine']]
const resName = (cells: number) => RESOLUTION.find(([v]) => v === cells)?.[1] ?? `${Math.round(cells / 1000)}k cells`

// Instances by file, call name and occurrence. Not the text offset (store.ts's selection key):
// sources persist, and any edit above the call shifts it; not the label, whose arguments are parameters.
function instances(t: TreeNode | null | undefined) {
  const byKey = new Map<string, TreeNode>(), seen = new Map<string, number>()
  const visit = (n: TreeNode) => {
    const site = `${n.site?.file}:${n.label.split('(')[0]}`
    const k = seen.get(site) ?? 0
    seen.set(site, k + 1)
    byKey.set(`${site}#${k}`, n)
    n.children.forEach(visit)
  }
  if (t) visit(t)
  return byKey
}

function Thermal() {
  const r = shown.value!.result
  const [setup, setSetup] = useState<ThermalSetup>(() => loadLS('scad.thermal', { ambient: 25, h: 10, contact: 0, cells: 600_000, ghosts: true }))
  const set = (patch: Partial<ThermalSetup>) => { const n = { ...setup, ...patch }; setSetup(n); saveLS('scad.thermal', n) }
  const setSources = (list: Source[]) => { sources.value = list; saveLS(`scad.thermal.sources:${active.value}`, { list }) }
  const [running, setRunning] = useState(false)
  const [error, setError] = useState<string | null>(null)
  void materials.value

  // % ghosts (e.g. a board drawn as a reference) can take part: they often are the heat source
  // (run.ts may name them: a label makes the material guess work, e.g. "star_led (ghost 1)")
  const ghosts = setup.ghosts ? r.ghosts.filter(g => g.mod === '%').map((g, i) => ({
    name: `${g.label.split('(')[0]} (ghost ${i + 1})`, positions: g.positions,
  })) : []
  const solid = r.parts.filter(p => p.positions.length)
  const bodies = [...solid.map(p => ({ name: p.name, positions: p.positions })), ...ghosts]
  const names = bodies.map(b => b.name)
  const nodes = useMemo(() => instances(r.tree), [r.tree])
  const selKey = highlight.value.length ? [...nodes].find(([, n]) => n.id === highlight.value[0])?.[0] : undefined
  const boxOf = (s: Source) => (s.kind === 'box' ? nodes.get(s.key)?.bbox ?? null : null)
  // sources whose part or instance is still in the model: what runs and what the header totals
  const live = () => sources.value.filter(s => (s.kind === 'part' ? names.includes(s.part) : boxOf(s)))

  const ghostNodes = useMemo(() => ghostIds(r.tree), [r.tree])
  const rows = boardRows(modelParts.value, boardPicks.value, setup.ghosts ? new Set() : ghostNodes)
  const heated = rows.filter(p => p.on && p.watts > 0 && p.boxes.length)
  const pick = (ref: string, patch: BoardPick) => setPicks({ ...boardPicks.value, [ref]: { ...boardPicks.value[ref], ...patch } })

  const addPart = () => setSources([...sources.value, { kind: 'part', part: names[names.length - 1] ?? '', watts: 1 }])
  const addSelection = () => {
    const n = selKey ? nodes.get(selKey) : undefined
    if (!n?.bbox) return flash('select something in the 3D view first')
    // a board part already heats its box from its Board parts row: a box source would stack on it
    const ref = boardPartOf(n, modelParts.value)
    if (ref) return flash(`${ref} is a board part: set its watts under Board parts`)
    setSources([...sources.value, { kind: 'box', label: n.label, key: selKey!, watts: 1 }])
  }

  const go = async () => {
    const list = live()
    if (!list.length && !heated.length) return setError('Add a heat source: a part that heats up, the selected instance, or a board part with watts.')
    setRunning(true); setError(null)
    track('analysis:thermal')
    const mats = bodies.map(b => materialOf(b.name))
    const job = runInputs(setup, mats, bodies, list, heated, nodes)
    try {
      const result = await run<ThermalJobResult>({
        type: 'thermal',
        parts: bodies.map((b, i) => ({ name: b.name, positions: b.positions, material: mats[i] })),
        settings: {
          ambient: setup.ambient, h: setup.h, maxCells: setup.cells,
          contactConductance: setup.contact || undefined,
          sources: job.list,
        },
      })
      // solved on the geometry of the click
      const now = shown.value?.result
      if (now !== r && !(now && sameGeometry(now, r))) return setError('The model changed during the run: run it again.')
      const board = rows.flatMap(p => (p.boxes.length ? [{ ref: p.ref, boxes: p.boxes, watts: heated.includes(p) ? p.watts : 0 }] : []))
      thermal.value = { result, names, mats, parts: solid.length, setup, board, inputs: job.key }
      showMap()
    } catch (e) {
      if ((e as Error).name !== 'AbortError') setError((e as Error).message)
    } finally { setRunning(false) }
  }

  const showMap = () => {
    const t = thermal.value
    if (!t) return
    const colors = new Map<string, Float32Array>()
    t.names.slice(0, t.parts).forEach((n, i) => colors.set(n, paint(t.result.surface[i], t.setup.ambient, t.result.max.celsius, THERMAL)))
    heatmap.value = { kind: 'thermal', colors, legend: { title: 'temperature', min: t.setup.ambient, max: t.result.max.celsius, unit: '°C', stops: THERMAL } }
  }

  // the result on screen must be the result of the inputs above it: conditions, materials and
  // sources all go into the signature, so changing any of them drops the result (and its map)
  const now = runInputs(setup, bodies.map(b => materialOf(b.name)), bodies, live(), heated, nodes)
  const res = thermal.value && thermal.value.inputs === now.key ? thermal.value : null
  useLayoutEffect(() => {
    if (!thermal.value || res) return
    thermal.value = null
    if (heatmap.value?.kind === 'thermal') heatmap.value = null
  }, [res, thermal.value])
  const watts = live().reduce((s, x) => s + (x.watts || 0), 0) + heated.reduce((s, p) => s + p.watts, 0)
  const boardTemps = useMemo(() => res?.board.map(p => ({ ...p, ...combineTemps(p.boxes.map(b => boxTemps(res.result.grid, res.result.T, b))) })) ?? [], [res])
  const sel = selectedRef.value
  return (
    <div class="analysis-section">
      <h4>Materials</h4>
      <div class="chips">
        {r.parts.map(p => <label key={p.name} class="chip"><span class="mono">{p.name}</span><MaterialSelect name={p.name} /></label>)}
        {ghosts.map(g => <label key={g.name} class="chip" title="% reference geometry, in source order"><span class="mono">{g.name}</span><MaterialSelect name={g.name} /></label>)}
      </div>
      <label class="toggle"><input type="checkbox" checked={setup.ghosts} onChange={e => set({ ghosts: (e.target as HTMLInputElement).checked })} /> include <code>%</code> reference geometry (e.g. a board drawn as a ghost) as solid parts</label>
      <p class="dim small">The model is simulated as laid out: use its assembled arrangement (parts touching), not a print layout.</p>

      <h4>Heat sources <span class="dim">({f2(watts)} W)</span></h4>
      {sources.value.map((s, i) => {
        const b = boxOf(s)
        return (
          <div key={i} class="analysis-row">
            {s.kind === 'part'
              ? <select aria-label="source part" value={s.part} onChange={e => setSources(sources.value.map((x, j) => (j === i ? { ...s, part: (e.target as HTMLSelectElement).value } : x)))}>
                  {names.map(n => <option key={n} value={n}>{n}</option>)}
                  {!names.includes(s.part) && <option value={s.part}>{s.part} (missing)</option>}
                </select>
              : <span class="mono" title={b ? `box ${vec(b[0] as Vec3)} … ${vec(b[1] as Vec3)}` : 'this instance is no longer in the model'}>at {nodes.get(s.key)?.label ?? s.label}{!b && ' (missing)'}{b && nodes.get(s.key)?.label !== s.label && <span class="warn" title={`added as ${s.label}`}> (moved?)</span>}</span>}
            <input type="number" min={0} step={0.1} value={s.watts} aria-label="watts"
              onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v) && v >= 0) setSources(sources.value.map((x, j) => (j === i ? { ...x, watts: v } : x))) }} /> W
            <button aria-label="remove source" onClick={() => setSources(sources.value.filter((_, j) => j !== i))}>✕</button>
          </div>
        )
      })}
      <div class="analysis-row">
        <button onClick={addPart}>+ part source</button>
        <button onClick={addSelection} disabled={!selKey} title="heat the box around the instance selected in the 3D view (e.g. the LED)">+ at selection</button>
      </div>
      {rows.length > 0 && (
        <>
          <div class="analysis-row">
            <b>Board parts</b><span class="dim small">watts from each footprint's Power field; each heats the solid in its box</span>
            <span class="grow" />
            <button onClick={() => setPicks({})} disabled={!Object.keys(boardPicks.value).length}>use board values</button>
          </div>
          <table class="grid-table">
            <thead><tr><th>part</th><th>include</th><th>power</th></tr></thead>
            <tbody>{rows.map(p => (
              <tr key={p.ref} class={p.ref === sel ? 'sel' : undefined}>
                <td class="mono" onClick={() => { selectedRef.value = p.ref }} title={p.boxes.length ? 'select in 3D' : 'no geometry, or % reference geometry left out: not simulated'}>{p.ref}{!p.boxes.length && <span class="dim"> (empty)</span>}</td>
                <td><input type="checkbox" checked={p.on} aria-label={`heat ${p.ref}`} onChange={e => pick(p.ref, { on: (e.target as HTMLInputElement).checked })} /></td>
                <td><input type="number" min={0} step={0.05} value={p.watts} aria-label={`watts of ${p.ref}`} disabled={!p.on}
                  onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v) && v >= 0) pick(p.ref, { watts: v }) }} /> W
                  {p.watts !== p.own && <span class="dim small" title="the board's value"> (board {f2(p.own)})</span>}</td>
              </tr>
            ))}</tbody>
          </table>
          {!setup.ghosts && r.ghosts.some(g => g.mod === '%') && <p class="warn small">The board looks like % reference geometry: include it below, or its parts heat nothing.</p>}
        </>
      )}

      <h4>Conditions</h4>
      <div class="analysis-row">
        <label>ambient <input type="number" step={1} value={setup.ambient} aria-label="ambient temperature" onChange={e => { const v = (e.target as HTMLInputElement).valueAsNumber; if (Number.isFinite(v)) set({ ambient: v }) }} /> °C</label>
        <label>cooling <select aria-label="convection" value={String(setup.h)} onChange={e => set({ h: Number((e.target as HTMLSelectElement).value) })}>
          {H_PRESETS.map(([l, h]) => <option key={h} value={h}>{l} ({h} W/m²K)</option>)}
          {!H_PRESETS.some(([, h]) => h === setup.h) && <option value={setup.h}>{setup.h} W/m²K</option>}
        </select></label>
        <label>joints <select aria-label="contact between parts" value={String(setup.contact)} onChange={e => set({ contact: Number((e.target as HTMLSelectElement).value) })}>
          {CONTACT.map(([l, c]) => <option key={c} value={c}>{l}</option>)}
        </select></label>
        <label>resolution <select aria-label="resolution" value={String(setup.cells)} onChange={e => set({ cells: Number((e.target as HTMLSelectElement).value) })}>
          <option value={200000}>draft (0.2 M cells)</option><option value={600000}>normal (0.6 M)</option><option value={2000000}>fine (2 M)</option>
        </select></label>
      </div>
      <div class="analysis-row">
        <button class="primary" onClick={go} disabled={running}>{running ? 'Simulating…' : 'Run simulation'}</button>
        {running && <><Progress kind="thermal" /><button onClick={() => { cancel('thermal'); setRunning(false) }}>Cancel</button></>}
        {res && !running && <button onClick={showMap}>Show temperatures</button>}
      </div>
      {error && <div class="bad">{error}</div>}

      {res && (
        <>
          <div class="stat-row">
            <div class="stat"><b>{f1(res.result.max.celsius)} °C</b><span>hottest, in {res.names[res.result.max.part] ?? '?'}</span></div>
            <div class="stat"><b>{f1(res.result.resistance)} K/W</b><span>to ambient</span></div>
            <div class="stat"><b>{f2(res.result.power)} W</b><span>dissipated</span></div>
            <div class="stat"><b>{(res.result.balanceError * 100).toFixed(2)} %</b><span>energy balance error</span></div>
          </div>
          <table class="grid-table">
            <thead><tr><th>part</th><th>material</th><th>min</th><th>mean</th><th>max</th><th>sheds</th><th /></tr></thead>
            <tbody>{res.result.parts.map((p, i) => {
              const name = res.names[i], mat = res.mats[i]
              const limit = SERVICE[mat]
              return (
                <tr key={i}>
                  <td class="mono">{name}</td><td>{MATERIALS[mat]?.label ?? mat}</td>
                  <td>{f1(p.min)} °C</td><td>{f1(p.mean)} °C</td><td>{f1(p.max)} °C</td><td>{f2(p.convected)} W</td>
                  <td class={limit && p.max > limit ? 'bad' : 'ok'}>{limit ? (p.max > limit ? `over ~${limit} °C service limit` : `under ${limit} °C`) : ''}</td>
                </tr>
              )
            })}</tbody>
          </table>
          {boardTemps.length > 0 && (
            <>
              <table class="grid-table">
                <thead><tr><th>board part</th><th>power</th><th>mean</th><th>max</th><th /></tr></thead>
                <tbody>{boardTemps.map(p => (
                  <tr key={p.ref} tabIndex={0} aria-selected={p.ref === sel} class={p.ref === sel ? 'sel' : undefined} style={{ cursor: 'pointer' }}
                    onClick={() => { selectedRef.value = p.ref }} onKeyDown={e => { if (e.key === 'Enter') selectedRef.value = p.ref }}>
                    <td class="mono">{p.ref}</td><td>{p.watts ? `${f2(p.watts)} W` : ''}</td>
                    <td>{f1(p.mean)} °C</td><td>{f1(p.max)} °C</td>
                    <td class={!p.cells ? 'dim' : p.max > MAX ? 'bad' : p.max > HOT ? 'warn' : 'ok'}>
                      {!p.cells ? 'not solid in the model' : p.max > MAX ? `over ${MAX} °C` : p.max > HOT ? `over ${HOT} °C` : 'ok'}</td>
                  </tr>
                ))}</tbody>
              </table>
              <p class="dim small">Board parts: case/board temperature estimate, not junction. Each is its box in the voxel grid, so add the part's θjc × watts for the junction.</p>
            </>
          )}
          <p class="dim small">
            Solved with ambient {f1(res.setup.ambient)} °C, {hName(res.setup.h)} cooling, {jointName(res.setup.contact)} joints, {resName(res.setup.cells)} resolution, <code>%</code> ghosts {res.setup.ghosts ? 'included' : 'left out'}.
            Steady state, {res.result.iterations} iterations{res.result.converged ? '' : ' (did not fully converge)'}, {f2(res.result.grid.cell)} mm voxels.
            One convection coefficient covers every exposed face (radiation folded in, ε≈0.9: lower it for bare metal); sources spread evenly over their part or box. Changing a condition, material or source clears the result: run it again.
          </p>
        </>
      )}
    </div>
  )
}

function Progress({ kind }: { kind: Kind }) {
  const p = progress.value[kind]
  if (!p) return <span class="dim small">starting…</span>
  return (
    <span class="progress" role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(p.fraction * 100)}>
      <span class="bar"><i style={{ width: `${Math.round(p.fraction * 100)}%` }} /></span>
      <span class="dim small">{p.stage}</span>
    </span>
  )
}

/** Cross-section area of each part at a plane (for the section readout in the 3D view). */
export function sectionAreas(axis: 0 | 1 | 2, at: number) {
  const r = shown.value?.result
  return (r?.parts ?? []).map(p => ({ name: p.name, area: sectionArea(p.positions, axis, at) })).filter(x => x.area > 1e-6)
}

/** Colour legend for the active heatmap, shown over the 3D views. */
export function HeatLegend() {
  const h = heatmap.value
  if (!h) return null
  const { title, min, max, unit, stops } = h.legend
  return (
    <div class="heat-legend" role="img" aria-label={`${title} from ${f1(min)} to ${f1(max)} ${unit}`}>
      <span class="small">{title}</span>
      <span class="heat-bar" style={{ background: `linear-gradient(90deg, ${stops.join(', ')})` }} />
      {unit && <span class="small mono">{f1(min)} – {f1(max)} {unit}</span>}
    </div>
  )
}
