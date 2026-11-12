// Circuit simulator area: the open SPICE netlist (.cir, .sp) is parsed here for diagnostics and
// simulated in a worker as you type; results show as an operating-point table and SVG plots.
import { computed, effect, signal, useSignal, type Signal } from '@preact/signals'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { Diag } from '../lang/ast'
import { eng } from '../electronics/calc'
import type { ComplexTrace, SimOutput, SimResult } from '../electronics/sim'
import type { SimReply, SimRequest } from '../electronics/sim.worker'
import { parseNetlist, type Netlist, type Problem } from '../electronics/spice'
import { active, createFile, editor, files, flash, open, text } from './store'
import { track } from './usage'
import { download } from './util'
import './circuit.css'

/** The starter netlist "New circuit" writes. */
export const CIRCUIT_TEMPLATE = `* RC low-pass filter
* The first line is the title. Lines starting with * are comments; values take SPICE
* suffixes (1k = 1000, 100n = 100e-9, 1meg = 1e6). Nodes are names; 0 is ground.
* Corner frequency: 1 / (2 pi R C) = 1.59 kHz.

* a 1 kHz square wave for the transient run, 1 V small-signal for the AC sweep
V1 in 0 DC 0 AC 1 PULSE(0 5 0 1u 1u 0.5m 1m)
R1 in out 1k
C1 out 0 100n

* operating point: node voltages and source currents at DC
.op
* frequency response from 10 Hz to 1 MHz, 20 points per decade
.ac dec 20 10 1meg
* two periods of the square wave, 5 us steps
.tran 5u 2m
.end
`

const isNetlist = (p: string | null | undefined): p is string => !!p && /\.(cir|sp)$/i.test(p)
const MAX_POINTS = 5000
const TIMEOUT_MS = 20_000

// --- running ---------------------------------------------------------------------------------

/** The active netlist's latest run; `text` is the netlist it simulated. */
export type CircuitRun = { path: string; output: SimOutput | null; running: boolean; error: string | null; at: number; text: string }
export const circuitRun = signal<CircuitRun | null>(null)
const runs = new Map<string, CircuitRun>() // last run per path, shown again when it's reopened
const parsed = signal<{ path: string; text: string; diags: Diag[] } | null>(null)

const autoRun = signal((() => { try { return localStorage.getItem('scad.circuit.auto') !== 'off' } catch { return true } })())
function setAuto(on: boolean) {
  autoRun.value = on
  try { localStorage.setItem('scad.circuit.auto', on ? 'on' : 'off') } catch { /* private mode */ }
  track(`circuit:auto ${on ? 'on' : 'off'}`)
}

const toDiags = (file: string, severity: Diag['severity'], ps: Problem[]): Diag[] =>
  ps.map(p => ({ severity, message: p.message, span: p.span ? { file, start: p.span.start, end: p.span.end } : null }))

/** Errors and warnings of the active netlist: the parser's, plus the simulator's when it ran this text. */
export const circuitDiags = computed((): Diag[] => {
  const p = active.value, d = parsed.value, run = circuitRun.value
  if (!isNetlist(p) || d?.path !== p) return []
  const out = [...d.diags]
  if (run?.path === p && run.output && run.text === d.text) {
    // the worker parses again: drop its copies of the parser's problems
    const seen = new Set(out.map(x => `${x.message}@${x.span?.start}`))
    for (const x of [...toDiags(p, 'error', run.output.errors), ...toDiags(p, 'warning', run.output.warnings)]) {
      if (!seen.has(`${x.message}@${x.span?.start}`)) out.push(x)
    }
  }
  return out
})

let worker: Worker | null = null
let current: { seq: number; path: string; text: string } | null = null // the run in the worker
let seq = 0
let killer: ReturnType<typeof setTimeout> | undefined

function keepRun(r: CircuitRun) {
  runs.set(r.path, r)
  if (active.peek() === r.path) circuitRun.value = r
}

function stopWorker() {
  const c = current
  worker?.terminate()
  worker = null
  current = null
  clearTimeout(killer)
  const r = c && runs.get(c.path)
  if (r?.running) keepRun({ ...r, running: false }) // else reopening it would spin forever
}

function spawn() {
  const w = new Worker(new URL('../electronics/sim.worker.ts', import.meta.url), { type: 'module' })
  w.onmessage = (e: MessageEvent<SimReply>) => {
    const c = current
    if (!c || e.data.seq !== c.seq) return // superseded
    current = null
    clearTimeout(killer)
    keepRun({ path: c.path, output: e.data.output, running: false, error: null, at: Date.now(), text: c.text })
  }
  w.onerror = e => {
    e.preventDefault()
    const c = current
    stopWorker()
    if (c) keepRun({ ...(runs.get(c.path) ?? blank(c.path)), running: false, error: `the simulator crashed: ${e.message || 'worker error'}`, at: Date.now(), text: c.text })
  }
  return w
}

const blank = (path: string): CircuitRun => ({ path, output: null, running: false, error: null, at: 0, text: '' })

function simulateText(path: string, src: string) {
  // simulate() runs to completion without yielding, so a busy worker can only be replaced
  if (current) stopWorker()
  worker ??= spawn()
  const s = ++seq
  current = { seq: s, path, text: src }
  killer = setTimeout(() => {
    if (current?.seq !== s) return
    stopWorker()
    keepRun({ ...(runs.get(path) ?? blank(path)), running: false, error: `gave up after ${TIMEOUT_MS / 1000} s: shorten the .tran or .dc, or use fewer points`, at: Date.now(), text: src })
  }, TIMEOUT_MS)
  keepRun({ ...(runs.get(path) ?? blank(path)), running: true, error: null })
  worker.postMessage({ seq: s, text: src, maxPoints: MAX_POINTS } satisfies SimRequest)
}

/** Parse the active netlist for diagnostics, and simulate it too when `sim`. */
function check(path: string, sim: boolean) {
  if (active.peek() !== path) return
  const src = text.peek()
  let n: Netlist
  try { n = parseNetlist(src) } catch (e) {
    n = { title: '', elements: [], models: {}, analyses: [], ic: {}, nodes: [], errors: [{ message: `the parser failed: ${(e as Error).message}` }], warnings: [] }
  }
  parsed.value = { path, text: src, diags: [...toDiags(path, 'error', n.errors), ...toDiags(path, 'warning', n.warnings)] }
  if (!sim) return
  if (!n.errors.length) return simulateText(path, src)
  if (current?.path === path) stopWorker() // it's simulating older text
  const prev = runs.get(path) ?? blank(path)
  keepRun({ ...prev, running: false, error: `not simulated: the netlist has errors${prev.output ? ' (showing the last run)' : ''}`, text: src })
}

let timer: ReturnType<typeof setTimeout> | undefined
let watched: string | null = null
effect(() => {
  const p = active.value, auto = autoRun.value
  void text.value
  clearTimeout(timer)
  if (!isNetlist(p)) {
    watched = null
    circuitRun.value = null
    if (current) stopWorker() // the run belongs to a netlist that is no longer open
    return
  }
  const fresh = p !== watched
  watched = p
  if (fresh) circuitRun.value = runs.get(p) ?? null
  // open() sets the path before the text: read the text a tick later
  timer = setTimeout(() => check(p, auto), fresh ? 0 : 350)
})

/** Simulate the active netlist now. */
export function runCircuit() {
  const p = active.peek()
  if (!isNetlist(p)) return
  track('circuit:run')
  clearTimeout(timer)
  check(p, true)
}

/** Stop the run in progress (the header's Cancel); the worker would otherwise hold the CPU to its timeout. */
export function cancelCircuit() {
  const c = current
  if (!c) return
  track('circuit:cancel')
  stopWorker()
  keepRun({ ...(runs.get(c.path) ?? blank(c.path)), running: false, error: 'cancelled', at: Date.now(), text: c.text })
}

async function newCircuit() {
  const name = prompt('New circuit name', 'circuit')?.trim()
  if (!name) return
  const a = active.peek()
  const dir = a?.includes('/') ? a.slice(0, a.lastIndexOf('/') + 1) : ''
  const path = dir + (/\.(cir|sp)$/i.test(name) ? name : `${name}.cir`)
  if (files.peek().includes(path)) return flash(`${path} already exists`)
  track('circuit:new')
  try { await createFile(path, CIRCUIT_TEMPLATE) } catch (e) { flash(`couldn't create ${path}: ${(e as Error).message}`) }
}

// --- header ------------------------------------------------------------------------------------

export function CircuitHeader() {
  const run = circuitRun.value, ok = isNetlist(active.value)
  const errors = circuitDiags.value.filter(d => d.severity === 'error').length
  return (
    <>
      <button onClick={runCircuit} disabled={!ok} title="simulate the netlist now">Run</button>
      <label class="check-label" title="simulate again as you type">
        <input type="checkbox" checked={autoRun.value} onChange={e => setAuto(e.currentTarget.checked)} />auto
      </label>
      {ok && (run?.running ? <><span class="circuit-spin" role="status" aria-label="simulating" />
        <button class="small" onClick={cancelCircuit} title="stop the simulation">Cancel</button></>
        : errors ? <span class="bad small">{errors} error{errors > 1 ? 's' : ''}</span>
        : run?.error ? <span class="bad small" title={run.error}>failed</span>
        : run?.output ? <span class="dim small">{run.output.ms < 10 ? run.output.ms.toFixed(1) : Math.round(run.output.ms)} ms</span> : null)}
      <span class="grow" />
      <button onClick={() => void newCircuit()} title="make a starter RC filter netlist">New circuit</button>
    </>
  )
}

// --- area ------------------------------------------------------------------------------------------

const KIND = { op: 'OP', dc: 'DC', ac: 'AC', tran: 'TRAN' } as const

export function CircuitArea() {
  const p = active.value
  if (!isNetlist(p)) {
    const nets = files.value.filter(isNetlist)
    return (
      <div class="tab-body circuit-empty">
        <p class="dim">Open a SPICE netlist (.cir or .sp) to simulate it: operating point, DC sweeps, AC response and transients.</p>
        {nets.length > 0 && <div class="circuit-files">{nets.map(f => <button key={f} class="mono" onClick={() => void open(f)}>{f}</button>)}</div>}
        <p><button onClick={() => void newCircuit()}>New circuit</button></p>
      </div>
    )
  }
  return <Results key={p} path={p} />
}

function Results({ path }: { path: string }) {
  const run = circuitRun.value?.path === path ? circuitRun.value : null
  const diags = circuitDiags.value
  const results = run?.output?.results ?? []
  const labels = results.map(r => {
    const same = results.filter(x => x.kind === r.kind)
    return same.length > 1 ? `${KIND[r.kind]} ${same.indexOf(r) + 1}` : KIND[r.kind]
  })
  // remembered by label, so adding an analysis above doesn't switch tabs
  const [tab, setTab] = useState<string | null>(null)
  const i = Math.max(0, tab ? labels.indexOf(tab) : 0)
  const r = results[i]
  const csv = () => {
    if (!r) return
    track('circuit:csv')
    download(`${path.split('/').pop()!.replace(/\.(cir|sp)$/i, '')}_${labels[i].toLowerCase().replace(' ', '')}.csv`, new Blob([toCsv(r)], { type: 'text/csv' }))
  }
  return (
    <div class="circuit">
      {results.length > 0 && (
        <nav class="tabs" role="tablist">
          {labels.map((l, k) => <button key={l} role="tab" aria-selected={k === i} class={k === i ? 'on' : ''} onClick={() => setTab(l)}>{l}</button>)}
          <button class="right" onClick={csv} title="download this result as CSV">CSV</button>
        </nav>
      )}
      <div class={`circuit-body${run?.running ? ' running' : ''}`}>
        {run?.error && <div class="bad small circuit-note">{run.error}</div>}
        {diags.length > 0 && <Problems diags={diags} />}
        {r ? (r.kind === 'op' ? <OpTable key={i} r={r} /> : <Sweep key={i} r={r} />)
          : <div class="empty">{run?.running ? 'Simulating…' : !run && !autoRun.value ? 'Press Run to simulate.'
            : diags.some(d => d.severity === 'error') || run?.error ? '' : 'Nothing to show: add an analysis (.op, .dc, .ac or .tran).'}</div>}
      </div>
    </div>
  )
}

function Problems({ diags }: { diags: Diag[] }) {
  const src = text.peek() // re-rendered when the diagnostics change, not on every keystroke
  const line = (pos: number) => { let n = 1; for (let k = 0; k < pos && k < src.length; k++) if (src.charCodeAt(k) === 10) n++; return n }
  return (
    <ul class="circuit-diags">
      {diags.slice(0, 50).map((d, k) => (
        <li key={k} class={d.severity === 'error' ? 'bad' : 'warn'}>
          {d.span ? <button class="circuit-line-no" onClick={() => { editor.select(d.span!); editor.focus() }} title="show in the editor">line {line(d.span.start)}</button>
            : <span class="circuit-line-no">{d.severity}</span>}
          <span>{d.message}</span>
        </li>
      ))}
      {diags.length > 50 && <li class="dim">… and {diags.length - 50} more</li>}
    </ul>
  )
}

// --- operating point -----------------------------------------------------------------------------

const UNIT_ORDER = { V: 0, A: 1, W: 2 } as const
const QUANTITY = { V: 'voltage', A: 'current', W: 'power' } as const

function OpTable({ r }: { r: Extract<SimResult, { kind: 'op' }> }) {
  const [q, setQ] = useState('')
  const rows = useMemo(() => [...r.values].sort((a, b) => UNIT_ORDER[a.unit] - UNIT_ORDER[b.unit]), [r])
  const f = q.trim().toLowerCase()
  const shown = f ? rows.filter(v => v.name.toLowerCase().includes(f)) : rows
  return (
    <div class="circuit-op">
      <div class="analysis-row">
        <input type="search" placeholder="filter" aria-label="filter values" value={q} onInput={e => setQ(e.currentTarget.value)} />
        <span class="dim small">{shown.length} of {rows.length}</span>
      </div>
      <table class="grid-table">
        <thead><tr><th>quantity</th><th>value</th><th /></tr></thead>
        <tbody>{shown.map(v => (
          <tr key={v.name}><td class="mono">{v.name}</td><td class="mono" title={String(v.value)}>{eng(v.value, v.unit, 4)}</td><td class="dim">{QUANTITY[v.unit]}</td></tr>
        ))}</tbody>
      </table>
      <p class="dim small">i(V) is the current into the source's + terminal (negative when the source delivers); p(V) is the power the source delivers (positive when delivering, negative when absorbing).</p>
    </div>
  )
}

// --- sweeps -----------------------------------------------------------------------------------------

type Sweepable = Exclude<SimResult, { kind: 'op' }>
type Series = { name: string; values: Float64Array; color: string }
type Panel = { unit: string; series: Series[] }

// trace colours: theme variables, so every theme (light or dark) recolours them
const PALETTE = ['--accent', '--syn-builtin', '--syn-string', '--syn-def', '--syn-keyword', '--syn-operator', '--syn-number', '--modifier', '--ok', '--syn-atom'].map(v => `var(${v})`)
const colour = (k: number) => PALETTE[k % PALETTE.length]

/** Magnitude in dB and phase in degrees, unwrapped so it doesn't jump ±360°. */
function polar(t: ComplexTrace) {
  const n = t.re.length, db = new Float64Array(n), ph = new Float64Array(n)
  let prev = NaN
  for (let i = 0; i < n; i++) {
    db[i] = 20 * Math.log10(Math.hypot(t.re[i], t.im[i]))
    let p = (Math.atan2(t.im[i], t.re[i]) * 180) / Math.PI
    if (Number.isFinite(prev)) p += 360 * Math.round((prev - p) / 360)
    ph[i] = prev = p
  }
  return { db, ph }
}

const xAxis = (r: Sweepable) =>
  r.kind === 'dc' ? { x: r.sweep.values, unit: r.sweep.unit as string, name: r.sweep.name }
  : r.kind === 'tran' ? { x: r.time, unit: 's', name: 'time' } : { x: r.freq, unit: 'Hz', name: 'frequency' }

function Sweep({ r }: { r: Sweepable }) {
  const [range, setRange] = useState<[number, number] | null>(null)
  const [on, setOn] = useState<Record<string, boolean>>({})
  const traces: { name: string; unit: 'V' | 'A' }[] = r.traces
  const defaults = useMemo(() => new Set(traces.filter(t => t.unit === 'V').slice(0, 8).map(t => t.name)), [r])
  const visible = (name: string) => on[name] ?? defaults.has(name)
  const ac = useMemo(() => (r.kind === 'ac' ? r.traces.map(polar) : null), [r])
  const { x, unit: xUnit, name: xName } = xAxis(r)
  const vis = traces.map((t, k) => ({ t, k })).filter(({ t }) => visible(t.name))
  const panels = useMemo((): Panel[] => {
    if (ac) {
      return [
        { unit: 'dB', series: vis.map(({ t, k }) => ({ name: t.name, values: ac[k].db, color: colour(k) })) },
        { unit: '°', series: vis.map(({ t, k }) => ({ name: t.name, values: ac[k].ph, color: colour(k) })) },
      ]
    }
    const rt = r as Extract<Sweepable, { kind: 'dc' | 'tran' }>
    // volts and amps on their own axes
    const out = (['V', 'A'] as const).map(u => ({ unit: u as string, series: vis.filter(v => v.t.unit === u).map(({ t, k }) => ({ name: t.name, values: rt.traces[k].values, color: colour(k) })) }))
      .filter(p => p.series.length)
    return out.length ? out : [{ unit: 'V', series: [] }]
  }, [r, ac, on, defaults])
  const setAll = (v: boolean) => setOn(Object.fromEntries(traces.map(t => [t.name, v])))
  const full = useMemo(() => extent(x, r.kind === 'ac'), [x, r.kind])
  const shownRange = clampRange(range, full)

  return (
    <div class="circuit-sweep">
      <Plot x={x} xUnit={xUnit} log={r.kind === 'ac'} panels={panels} range={shownRange} full={full} setRange={setRange}
        label={`${KIND[r.kind]} plot of ${vis.length} trace${vis.length === 1 ? '' : 's'} against ${xName}`} />
      <div class="circuit-legend" role="group" aria-label="traces">
        {traces.map((t, k) => (
          <label key={t.name} class="mono">
            <input type="checkbox" checked={visible(t.name)} onChange={e => setOn({ ...on, [t.name]: e.currentTarget.checked })} />
            <i style={{ background: colour(k) }} />{t.name}
          </label>
        ))}
        {traces.length > 3 && <span class="seg"><button class="small" onClick={() => setAll(true)}>all</button><button class="small" onClick={() => setAll(false)}>none</button></span>}
        {range && <button class="small" onClick={() => setRange(null)} title="show the whole sweep (double-click the plot)">reset zoom</button>}
      </div>
      {ac && vis.length > 0 && <AcReadout x={x} ac={vis.map(({ t, k }) => ({ name: t.name, color: colour(k), ...ac[k] }))} />}
      {r.kind === 'tran' && vis.length > 0 && <TranReadout x={x} range={shownRange} series={panels.flatMap(p => p.series.map(s => ({ ...s, unit: p.unit })))} />}
      <p class="dim small">Drag across the plot to zoom, double-click to reset; with it focused, arrows pan, + and − zoom, 0 resets.</p>
    </div>
  )
}

/** Where the trace falls through `target` scanning from `from` outward (step −1 left, +1 right), or null. */
function crossing(db: Float64Array, x: Float64Array, from: number, step: 1 | -1, target: number): number | null {
  for (let i = from + step; i >= 0 && i < db.length; i += step) {
    const inner = i - step, outer = i // inner is the sample nearer the passband
    const a = db[inner], b = db[outer]
    if (!(b <= target)) continue
    // interpolate in log frequency, like the plot draws it
    const u = Number.isFinite(a) && a !== b ? (a - target) / (a - b) : 1
    const xa = Math.log10(x[inner]), xb = Math.log10(x[outer])
    return 10 ** (xa + u * (xb - xa))
  }
  return null
}

function AcReadout({ x, ac }: { x: Float64Array; ac: { name: string; color: string; db: Float64Array }[] }) {
  const rows = ac.map(t => {
    // the reference is the passband (the sweep's highest gain), not the first sample: a high-pass or a
    // band-pass starts already down 3 dB, which the first-sample reference reported as "not reached"
    let g0 = -Infinity, i0 = -1
    for (let i = 0; i < t.db.length; i++) if (Number.isFinite(t.db[i]) && t.db[i] > g0) { g0 = t.db[i]; i0 = i }
    if (i0 < 0) return { ...t, f0: NaN, g0: NaN, f3: [] as number[] }
    const target = g0 - 3
    // outward from the peak: a low-pass crosses on the right, a high-pass on the left, a band-pass both
    const f3 = [crossing(t.db, x, i0, -1, target), crossing(t.db, x, i0, 1, target)].filter((f): f is number => f !== null)
    return { ...t, f0: x[i0], g0, f3 }
  })
  return (
    <table class="grid-table circuit-readout">
      <thead><tr><th>trace</th><th>passband gain</th><th /><th>−3 dB</th></tr></thead>
      <tbody>{rows.map(t => (
        <tr key={t.name}>
          <td class="mono"><i class="swatch" style={{ background: t.color }} />{t.name}</td>
          <td class="mono" title={Number.isFinite(t.f0) ? `peak at ${eng(t.f0, 'Hz')}` : ''}>{Number.isFinite(t.g0) ? `${t.g0.toFixed(2)} dB` : '–'}</td>
          <td class="mono dim">{Number.isFinite(t.g0) ? `×${eng(10 ** (t.g0 / 20), '', 3)}` : ''}</td>
          <td class="mono">{t.f3.length ? t.f3.map(f => eng(f, 'Hz', 3)).join(' – ') : <span class="dim">not reached</span>}</td>
        </tr>
      ))}</tbody>
    </table>
  )
}

function TranReadout({ x, range, series }: { x: Float64Array; range: [number, number]; series: (Series & { unit: string })[] }) {
  const rows = series.map(s => {
    let min = Infinity, max = -Infinity, last = NaN, area = 0, span = 0, pt = NaN, pv = NaN
    for (let i = 0; i < x.length; i++) {
      const t = x[i], v = s.values[i]
      if (t < range[0] || t > range[1] || !Number.isFinite(v)) continue
      if (v < min) min = v
      if (v > max) max = v
      if (Number.isFinite(pt)) { area += ((v + pv) / 2) * (t - pt); span += t - pt } // trapezoids: steps are uneven
      pt = t; pv = v; last = v
    }
    return { ...s, min, max, last, avg: span > 0 ? area / span : last }
  })
  const f = (v: number, u: string) => (Number.isFinite(v) ? eng(v, u, 4) : '–')
  return (
    <table class="grid-table circuit-readout">
      <thead><tr><th>trace</th><th>min</th><th>max</th><th>final</th><th>average</th></tr></thead>
      <tbody>{rows.map(s => (
        <tr key={s.name}>
          <td class="mono"><i class="swatch" style={{ background: s.color }} />{s.name}</td>
          <td class="mono">{f(s.min, s.unit)}</td><td class="mono">{f(s.max, s.unit)}</td><td class="mono">{f(s.last, s.unit)}</td><td class="mono">{f(s.avg, s.unit)}</td>
        </tr>
      ))}</tbody>
      <tfoot><tr><td colSpan={5} class="dim small">over {eng(range[0], 's')} – {eng(range[1], 's')}</td></tr></tfoot>
    </table>
  )
}

function toCsv(r: SimResult): string {
  const q = (s: string) => (/[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s)
  if (r.kind === 'op') return ['quantity,value,unit', ...r.values.map(v => `${q(v.name)},${v.value},${v.unit}`)].join('\n') + '\n'
  const { x, name, unit } = xAxis(r)
  const head = [`${name} (${unit})`], cols: Float64Array[] = [x]
  if (r.kind === 'ac') {
    for (const t of r.traces) { const p = polar(t); head.push(`|${t.name}| (dB)`, `phase ${t.name} (deg)`); cols.push(p.db, p.ph) }
  } else for (const t of r.traces) { head.push(`${t.name} (${t.unit})`); cols.push(t.values) }
  const lines = [head.map(q).join(',')]
  for (let i = 0; i < x.length; i++) lines.push(cols.map(c => c[i]).join(','))
  return lines.join('\n') + '\n'
}

// --- plot --------------------------------------------------------------------------------------------

const M = { l: 60, r: 12, t: 8, b: 22, gap: 18 }

/** The finite (and, on a log axis, positive) x extent; a single point gets some width. */
function extent(x: Float64Array, log: boolean): [number, number] {
  let lo = Infinity, hi = -Infinity
  for (const v of x) if (Number.isFinite(v) && (!log || v > 0)) { if (v < lo) lo = v; if (v > hi) hi = v }
  if (lo > hi) return log ? [1, 10] : [0, 1]
  if (lo === hi) return log ? [lo / 2, hi * 2] : [lo - (Math.abs(lo) || 1) / 2, hi + (Math.abs(hi) || 1) / 2]
  return [lo, hi]
}

/** The zoom kept inside the data, so a re-run with a shorter sweep can't leave the view empty. */
function clampRange(r: [number, number] | null, full: [number, number]): [number, number] {
  if (!r) return full
  const lo = Math.max(r[0], full[0]), hi = Math.min(r[1], full[1])
  return lo < hi ? [lo, hi] : full
}

/** Round 1-2-5 steps covering [lo, hi] with about `count` intervals. */
export function niceTicks(lo: number, hi: number, count: number): { values: number[]; step: number } {
  const raw = (hi - lo) / Math.max(1, count)
  if (!(raw > 0) || !Number.isFinite(raw)) return { values: [], step: 0 }
  const mag = 10 ** Math.floor(Math.log10(raw))
  const step = [1, 2, 5, 10].map(m => m * mag).find(s => s >= raw * (1 - 1e-9))!
  const values: number[] = []
  for (let k = Math.ceil(lo / step - 1e-9); k * step <= hi + step * 1e-9; k++) values.push(Math.abs(k) < 1e-9 ? 0 : k * step)
  return { values, step }
}

/** Decades (with 2 and 5 when there's room); a range under a decade gets linear steps. */
export function logTicks(lo: number, hi: number, count: number): number[] {
  const a = Math.floor(Math.log10(lo) + 1e-9), b = Math.ceil(Math.log10(hi) - 1e-9)
  const every = Math.max(1, Math.ceil((b - a) / Math.max(1, count)))
  const mults = (b - a) * 3 <= count ? [1, 2, 5] : [1]
  const out: number[] = []
  for (let d = Math.ceil(a / every) * every; d <= b; d += every) {
    for (const m of mults) { const v = m * 10 ** d; if (v >= lo * (1 - 1e-9) && v <= hi * (1 + 1e-9)) out.push(v) }
  }
  return out.length >= 2 ? out : niceTicks(lo, hi, count).values
}

/** Significant digits that keep neighbouring tick labels apart. */
const digitsFor = (values: number[], step: number) =>
  step > 0 ? Math.min(6, Math.max(3, Math.ceil(Math.log10(Math.max(...values.map(Math.abs)) / step - 1e-9)) + 1)) : 3

type Layout = ReturnType<typeof layout>

export function layout(x: Float64Array, log: boolean, panels: Panel[], [x0, x1]: [number, number], w: number, h: number) {
  const pw = w - M.l - M.r, ph = (h - M.t - M.b - M.gap * (panels.length - 1)) / panels.length
  if (pw < 30 || ph < 30) return null
  const fx = log ? (v: number) => (v > 0 ? Math.log10(v) : NaN) : (v: number) => v
  const a = fx(x0), b = fx(x1)
  const fxs = x.map(fx)
  const sx = (f: number) => M.l + ((f - a) / (b - a)) * pw
  const inside = (i: number) => fxs[i] >= a && fxs[i] <= b
  // segment i..i+1 overlaps the view: a zoom between two samples still draws the line crossing it
  const seg = (i: number) => i + 1 < x.length && Math.min(fxs[i], fxs[i + 1]) <= b && Math.max(fxs[i], fxs[i + 1]) >= a
  // points in view, plus the ends of every segment that crosses it so lines run to the edges
  const drawn: number[] = [], inView: number[] = []
  for (let i = 0; i < x.length; i++) {
    if (inside(i)) inView.push(i)
    if (inside(i) || seg(i) || (i > 0 && seg(i - 1))) drawn.push(i)
  }
  // no sample in view: scale and hover on the bracketing pair instead of an empty set
  const shown = inView.length ? inView : drawn
  const rows = panels.map((p, k) => {
    const top = M.t + k * (ph + M.gap)
    let lo = Infinity, hi = -Infinity
    for (const s of p.series) for (const i of shown) { const v = s.values[i]; if (Number.isFinite(v)) { if (v < lo) lo = v; if (v > hi) hi = v } }
    if (lo > hi) { lo = -1; hi = 1 }
    const pad = hi - lo > Math.max(Math.abs(lo), Math.abs(hi)) * 1e-9 ? (hi - lo) * 0.06 : Math.max(Math.abs(lo) * 0.1, 1e-12)
    lo -= pad; hi += pad
    const sy = (v: number) => top + ph - ((v - lo) / (hi - lo)) * ph
    const t = niceTicks(lo, hi, Math.max(2, Math.floor(ph / 36)))
    const paths = p.series.map(s => {
      let d = '', pen = false
      for (const i of drawn) {
        const v = s.values[i]
        if (!Number.isFinite(v) || !Number.isFinite(fxs[i])) { pen = false; continue }
        // clamp only absurd coordinates (they render badly): a tighter clamp would bend the edge segments
        const pt = `${sx(fxs[i]).toFixed(1)},${Math.max(top - 1e5, Math.min(top + 1e5, sy(v))).toFixed(1)}`
        // a bare moveto paints nothing; h0 gives a lone point (single-point sweep, NaN gaps) a round-cap dot
        d += pen ? `L${pt}` : `M${pt}h0`
        pen = true
      }
      return d
    })
    return { top, sy, ticks: t.values, digits: digitsFor(t.values, t.step), paths }
  })
  const xt = log ? { values: logTicks(x0, x1, Math.max(2, Math.floor(pw / 70))), step: 0 } : niceTicks(x0, x1, Math.max(2, Math.floor(pw / 80)))
  return { pw, ph, a, b, fx, fxs, sx, shown, rows, xticks: xt.values, xdigits: digitsFor(xt.values, xt.step), bottom: M.t + panels.length * ph + (panels.length - 1) * M.gap }
}

let plotIds = 0

type PlotProps = {
  x: Float64Array; xUnit: string; log: boolean; panels: Panel[]; label: string
  range: [number, number]; full: [number, number]; setRange: (r: [number, number] | null) => void
}

function Plot({ x, xUnit, log, panels, label, range, full, setRange }: PlotProps) {
  const box = useRef<HTMLDivElement>(null)
  const [size, setSize] = useState({ w: 0, h: 0 })
  const id = useMemo(() => `circuit-plot-${++plotIds}`, [])
  // hover and drag live in signals read only by the overlay: moving the mouse doesn't redraw the paths
  const hover = useSignal<number | null>(null)
  const drag = useSignal<[number, number] | null>(null)
  useEffect(() => {
    const ro = new ResizeObserver(([e]) => {
      const w = Math.floor(e.contentRect.width), h = Math.floor(e.contentRect.height)
      setSize(s => (s.w === w && s.h === h ? s : { w, h }))
    })
    ro.observe(box.current!)
    return () => ro.disconnect()
  }, [])
  const g = useMemo(() => layout(x, log, panels, range, size.w, size.h), [x, log, panels, range[0], range[1], size])
  useEffect(() => { hover.value = null }, [g])

  const unfx = (f: number) => (log ? 10 ** f : f)
  const zoomTo = (na: number, nb: number) => {
    if (!g) return
    const fa = g.fx(full[0]), fb = g.fx(full[1])
    if (nb - na >= fb - fa) return setRange(null)
    if (na < fa) { nb += fa - na; na = fa }
    if (nb > fb) { na -= nb - fb; nb = fb }
    setRange([unfx(na), unfx(nb)])
  }
  const at = (e: PointerEvent | MouseEvent) => {
    const r = (e.currentTarget as SVGElement).getBoundingClientRect()
    return Math.max(M.l, Math.min(M.l + (g?.pw ?? 0), e.clientX - r.left))
  }
  const nearest = (px: number) => {
    if (!g || !g.shown.length) return null
    const f = g.a + ((px - M.l) / g.pw) * (g.b - g.a)
    let best = g.shown[0]
    for (const i of g.shown) if (Math.abs(g.fxs[i] - f) < Math.abs(g.fxs[best] - f)) best = i
    return best
  }
  const onKey = (e: KeyboardEvent) => {
    // leave browser shortcuts (Cmd/Ctrl+0, +, −, Cmd+Arrow) alone
    if (!g || e.metaKey || e.ctrlKey || e.altKey) return
    const w = g.b - g.a
    const keys: Record<string, () => void> = {
      ArrowLeft: () => zoomTo(g.a - w * 0.2, g.b - w * 0.2),
      ArrowRight: () => zoomTo(g.a + w * 0.2, g.b + w * 0.2),
      '+': () => zoomTo(g.a + w / 4, g.b - w / 4), '=': () => zoomTo(g.a + w / 4, g.b - w / 4),
      '-': () => zoomTo(g.a - w / 2, g.b + w / 2), _: () => zoomTo(g.a - w / 2, g.b + w / 2),
      0: () => setRange(null), Escape: () => setRange(null),
    }
    const k = keys[e.key]
    if (k) { e.preventDefault(); k() }
  }

  return (
    <div class={`circuit-plot${panels.length > 1 ? ' tall' : ''}`} ref={box}>
      {g && (
        <svg width={size.w} height={size.h} tabIndex={0} role="img" aria-label={label} onKeyDown={onKey}
          onPointerDown={e => { if (e.button !== 0) return; e.currentTarget.setPointerCapture(e.pointerId); const p = at(e); drag.value = [p, p] }}
          onPointerMove={e => { const p = at(e); if (drag.value) drag.value = [drag.value[0], p]; else hover.value = nearest(p) }}
          onPointerUp={() => {
            const d = drag.value
            drag.value = null
            if (!d || Math.abs(d[1] - d[0]) < 5) return
            const f = (px: number) => g.a + ((px - M.l) / g.pw) * (g.b - g.a)
            track('circuit:zoom')
            zoomTo(f(Math.min(d[0], d[1])), f(Math.max(d[0], d[1])))
          }}
          onPointerCancel={() => { drag.value = null }}
          onPointerLeave={() => { if (!drag.value) hover.value = null }}
          onDblClick={() => setRange(null)}>
          <defs>{g.rows.map((r, k) => <clipPath key={k} id={`${id}-${k}`}><rect x={M.l} y={r.top} width={g.pw} height={g.ph} /></clipPath>)}</defs>
          {g.rows.map((r, k) => (
            <g key={k}>
              <rect class="circuit-frame" x={M.l} y={r.top} width={g.pw} height={g.ph} />
              {g.xticks.map(v => <line key={v} class="circuit-grid" x1={g.sx(g.fx(v))} x2={g.sx(g.fx(v))} y1={r.top} y2={r.top + g.ph} />)}
              {r.ticks.map(v => (
                <g key={v}>
                  <line class="circuit-grid" x1={M.l} x2={M.l + g.pw} y1={r.sy(v)} y2={r.sy(v)} />
                  <text class="circuit-tick y" x={M.l - 4} y={r.sy(v)}>{eng(v, panels[k].unit, r.digits)}</text>
                </g>
              ))}
              <g style={{ clipPath: `url(#${id}-${k})` }}>
                {r.paths.map((d, j) => <path key={panels[k].series[j].name} class="circuit-trace" d={d} style={{ stroke: panels[k].series[j].color }} />)}
              </g>
              {!panels[k].series.length && <text class="circuit-tick mid" x={M.l + g.pw / 2} y={r.top + g.ph / 2}>no traces shown: tick one below</text>}
            </g>
          ))}
          {g.xticks.map(v => <text key={v} class="circuit-tick x" x={g.sx(g.fx(v))} y={g.bottom + 14}>{eng(v, xUnit, g.xdigits)}</text>)}
        </svg>
      )}
      {g && <Overlay g={g} x={x} xUnit={xUnit} panels={panels} hover={hover} drag={drag} w={size.w} h={size.h} />}
    </div>
  )
}

function Overlay({ g, x, xUnit, panels, hover, drag, w, h }: { g: NonNullable<Layout>; x: Float64Array; xUnit: string; panels: Panel[]; hover: Signal<number | null>; drag: Signal<[number, number] | null>; w: number; h: number }) {
  const i = hover.value, d = drag.value
  if (d) {
    return <svg class="circuit-overlay" width={w} height={h} aria-hidden="true"><rect class="circuit-sel" x={Math.min(d[0], d[1])} y={M.t} width={Math.abs(d[1] - d[0])} height={g.bottom - M.t} /></svg>
  }
  if (i === null || !Number.isFinite(g.fxs[i])) return null
  const cx = g.sx(g.fxs[i]), left = cx < w / 2
  return (
    <>
      <svg class="circuit-overlay" width={w} height={h} aria-hidden="true">
        <line class="circuit-cross" x1={cx} x2={cx} y1={M.t} y2={g.bottom} />
        {g.rows.map((r, k) => panels[k].series.map(s => Number.isFinite(s.values[i])
          && <circle key={`${k}${s.name}`} cx={cx} cy={r.sy(s.values[i])} r={3} style={{ fill: s.color }} />))}
      </svg>
      <div class="circuit-tip" style={left ? { left: cx + 12 } : { right: w - cx + 12 }} role="status">
        <div class="mono">{eng(x[i], xUnit, 5)}</div>
        {panels.map(p => p.series.map(s => (
          <div key={`${p.unit}${s.name}`} class="mono"><i class="swatch" style={{ background: s.color }} />{s.name} <b>{eng(s.values[i], p.unit, 4)}</b></div>
        )))}
      </div>
    </>
  )
}
