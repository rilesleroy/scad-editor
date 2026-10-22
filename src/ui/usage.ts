// Usage tracking: where time goes (workspaces, area types, 3D-view modes) and which actions get
// used. Local only (localStorage), one bucket per day, 90 days kept. Time counts only while the
// page is visible and someone touched it within the last minute.
import { signal } from '@preact/signals'

export type Bucket = { time: Record<string, number>; actions: Record<string, number> }
export type Usage = Record<string, Bucket> // by day, YYYY-MM-DD

const KEY = 'scad.usage.v1'
const KEEP_DAYS = 90
const IDLE_MS = 60_000

function load(): Usage {
  try {
    const v = JSON.parse(localStorage.getItem(KEY) ?? '{}')
    return v && typeof v === 'object' && !Array.isArray(v) ? v : {}
  } catch { return {} }
}

/** All recorded usage: every tab's as of the last flush, plus this tab's counts since. */
export const usage = signal<Usage>(load())
// This tab's counts since the last flush. Each flush adds them to a fresh read of storage, so two
// open tabs don't overwrite each other's time (or undo the other's Reset).
let pending: Usage = {}
const day = (d = new Date()) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
/** The date `n` calendar days ago; stepping in 864e5 ms skips or repeats a day across DST. */
export const ago = (n: number) => { const d = new Date(); d.setDate(d.getDate() - n); return day(d) }
const count = (kind: keyof Bucket, k: string, n = 1) => {
  for (const u of [usage.value, pending]) { const b = (u[day()] ??= { time: {}, actions: {} }); b[kind][k] = (b[kind][k] ?? 0) + n }
}
const merge = (into: Usage, from: Usage) => {
  for (const [d, b] of Object.entries(from)) {
    const m = (into[d] ??= { time: {}, actions: {} })
    for (const kind of ['time', 'actions'] as const) for (const [k, v] of Object.entries(b[kind])) m[kind][k] = (m[kind][k] ?? 0) + v
  }
  return into
}

/** Count an action (a command, a tool, a shortcut). */
export function track(action: string) { count('actions', action) }

/** What the UI is doing right now, as time keys ("workspace:modeling", "area:viewport", …). */
let sample: () => string[] = () => []
export function sampleWith(f: () => string[]) { sample = f }

let lastInput = Date.now()
const browser = typeof window !== 'undefined' // tests import this module in node
if (browser) for (const ev of ['pointermove', 'pointerdown', 'keydown', 'wheel'] as const) addEventListener(ev, () => { lastInput = Date.now() }, { passive: true, capture: true })

if (browser) setInterval(() => {
  if (document.hidden || Date.now() - lastInput > IDLE_MS) return
  count('time', 'active')
  for (const k of sample()) count('time', k)
}, 1000)

/** Add this tab's counts to what's stored, and show the result. */
export function flush() {
  if (!Object.keys(pending).length) return
  const merged = merge(load(), pending)
  const cutoff = ago(KEEP_DAYS)
  for (const d of Object.keys(merged)) if (d < cutoff) delete merged[d]
  usage.value = merged // let open Usage areas redraw
  // kept on failure: the next flush retries against a fresh read, so nothing is counted twice
  try { localStorage.setItem(KEY, JSON.stringify(merged)); pending = {} } catch { /* private mode or full */ }
}
if (browser) {
  setInterval(flush, 15_000)
  addEventListener('pagehide', flush)
  addEventListener('visibilitychange', () => { if (document.hidden) flush() })
  addEventListener('storage', (e: StorageEvent) => { if (e.key === KEY || e.key === null) usage.value = merge(load(), pending) }) // another tab flushed or reset
}

/** Sum the buckets of the last `days` days (0 = everything). */
export function totals(days: number): Bucket & { days: string[] } {
  const from = days ? ago(days - 1) : ''
  const out: Bucket & { days: string[] } = { time: {}, actions: {}, days: [] }
  for (const [d, b] of Object.entries(usage.value)) {
    if (d < from) continue
    out.days.push(d)
    for (const [k, v] of Object.entries(b.time)) out.time[k] = (out.time[k] ?? 0) + v
    for (const [k, v] of Object.entries(b.actions)) out.actions[k] = (out.actions[k] ?? 0) + v
  }
  out.days.sort()
  return out
}

export function clearUsage() {
  usage.value = {}
  pending = {}
  try { localStorage.removeItem(KEY) } catch { /* ignore */ }
}

export function exportUsage() {
  flush()
  const a = document.createElement('a')
  a.href = URL.createObjectURL(new Blob([JSON.stringify(usage.value, null, 2)], { type: 'application/json' }))
  a.download = `scad-editor-usage-${day()}.json`
  a.click()
  URL.revokeObjectURL(a.href)
}
