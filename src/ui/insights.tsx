// Analytics areas: how the editor gets used (time per workspace / area / view, actions), how fast
// models evaluate, what the LLM chats cost, and the Rust server's request metrics.
import { useEffect, useMemo, useState } from 'preact/hooks'
import { inputTokens, tally, type Msg } from '../agent/llm'
import { evalLog } from './store'
import { ago, clearUsage, exportUsage, totals, usage } from './usage'
import { shortK } from './util'

const fmtTime = (s: number) => (s < 60 ? `${Math.round(s)} s` : s < 3600 ? `${Math.round(s / 60)} min` : `${(s / 3600).toFixed(1)} h`)
const LABELS: Record<string, string> = {
  editor: 'Code', viewport: '3D View', files: 'Files', params: 'Parameters', inspector: 'Inspector', instances: 'Instances', ast: 'AST',
  parts: 'Parts & Checks', console: 'Console', chat: 'Chat', analysis: 'Analysis', outliner: 'Outliner', usage: 'Usage', performance: 'Performance',
  spend: 'LLM Spend', server: 'Server', voice: 'Voice', pcb: 'PCB', schematic: 'Schematic', boardchecks: 'Board Checks', circuit: 'Circuit',
  calculators: 'Calculators',
}
const nice = (k: string) => LABELS[k] ?? k.replace(/[-_]/g, ' ')

/** Horizontal bars, largest first. Keyed by position: labels can repeat (chat titles, a/ and b/main.scad). */
function Bars({ data, fmt = fmtTime, max = 12 }: { data: [string, number][]; fmt?: (v: number) => string; max?: number }) {
  const rows = data.filter(([, v]) => v > 0).sort((a, b) => b[1] - a[1]).slice(0, max)
  const top = rows[0]?.[1] ?? 1
  if (!rows.length) return <div class="dim small">nothing yet</div>
  return (
    <div class="bars">
      {rows.map(([k, v], i) => (
        <div key={i} class="bar-row" title={`${k}: ${fmt(v)}`}>
          <span class="bar-label">{k}</span>
          <span class="bar-track"><i style={{ width: `${(v / top) * 100}%` }} /></span>
          <span class="bar-value">{fmt(v)}</span>
        </div>
      ))}
    </div>
  )
}

/** Group "prefix:key" counters into [nice(key), value] pairs. */
const pick = (rec: Record<string, number>, prefix: string): [string, number][] =>
  Object.entries(rec).filter(([k]) => k.startsWith(prefix)).map(([k, v]) => [nice(k.slice(prefix.length)), v])

// --- usage ----------------------------------------------------------------------------------

/** One bar per day; "all" stops at this many and states the span it covers. */
const MAX_BARS = 90
const dayNo = (key: string) => { const [y, m, d] = key.split('-').map(Number); return Date.UTC(y, m - 1, d) / 864e5 }

export function UsageArea() {
  const [range, setRange] = useState(7)
  void usage.value // redraw as tracking updates
  const t = totals(range)
  const active = t.time['active'] ?? 0
  const areas = pick(t.time, 'area:')
  const workspaces = pick(t.time, 'workspace:')
  const views = pick(t.time, 'view:')
  const themes = pick(t.time, 'theme:')
  const used = new Set(Object.keys(t.time).filter(k => k.startsWith('area:')).map(k => k.slice(5)))
  const never = Object.keys(LABELS).filter(k => !used.has(k) && !['usage', 'performance', 'spend', 'server'].includes(k))
  const daily = useMemo(() => {
    const u = usage.value
    const today = ago(0)
    const keys = Object.keys(u).filter(k => k <= today).sort()
    // "all" starts at the first day with usage, like the stat cards; a ranged view is exact
    const all = keys.length ? dayNo(today) - dayNo(keys[0]) + 1 : 0
    const n = range || Math.min(MAX_BARS, all)
    const bars: [string, number][] = []
    for (let i = n - 1; i >= 0; i--) {
      const key = ago(i)
      bars.push([key, u[key]?.time['active'] ?? 0]) // full date: MM-DD alone repeats across years
    }
    return { bars, all, from: bars[0]?.[0] ?? '', to: bars[bars.length - 1]?.[0] ?? '' }
  }, [range, usage.value])
  const peak = Math.max(1, ...daily.bars.map(([, v]) => v))
  // the chart's caption: how many days it shows, and which
  const span = !daily.bars.length ? 'Nothing recorded yet'
    : `${range
      ? `Last ${range} ${range === 1 ? 'day' : 'days'}`
      : daily.all > daily.bars.length ? `Last ${daily.bars.length} of ${daily.all} recorded days` : `All ${daily.bars.length} recorded ${daily.bars.length === 1 ? 'day' : 'days'}`}: ${daily.from} – ${daily.to}`
  const topArea = [...areas].sort((a, b) => b[1] - a[1])[0]
  return (
    <div class="insights">
      <div class="analysis-row">
        <span class="seg" role="group" aria-label="range">
          {[[1, 'today'], [7, '7 days'], [30, '30 days'], [0, 'all']].map(([d, l]) => (
            <button key={d} class={range === d ? 'on' : ''} onClick={() => setRange(d as number)}>{l}</button>
          ))}
        </span>
        <span class="grow" />
        <button onClick={exportUsage} title="download everything recorded, as JSON">Export</button>
        <button onClick={() => { if (confirm('Forget all recorded usage?')) clearUsage() }}>Reset</button>
      </div>
      <div class="stat-row">
        <div class="stat"><b>{fmtTime(active)}</b><span>active time</span></div>
        <div class="stat"><b>{t.days.length}</b><span>days used</span></div>
        {topArea && <div class="stat"><b>{topArea[0]}</b><span>{Math.round((topArea[1] / (active || 1)) * 100)} % of your time</span></div>}
        <div class="stat"><b>{Object.values(t.actions).reduce((a, b) => a + b, 0)}</b><span>actions</span></div>
      </div>
      <div class="daily" aria-label={`active time per day, ${daily.from} to ${daily.to}`}>
        {daily.bars.map(([d, v]) => <i key={d} title={`${d}: ${fmtTime(v)}`} style={{ height: `${Math.max(2, (v / peak) * 100)}%` }} />)}
      </div>
      <p class="dim small">{span}</p>
      <div class="insight-grid">
        <section><h4>Areas</h4><Bars data={areas} /></section>
        <section><h4>Workspaces</h4><Bars data={workspaces} /></section>
        <section><h4>3D view</h4><Bars data={views} /></section>
        <section><h4>Actions</h4><Bars data={Object.entries(t.actions).map(([k, v]) => [nice(k), v])} fmt={v => String(v)} max={15} /></section>
        {themes.length > 0 && <section><h4>Themes</h4><Bars data={themes} /></section>}
      </div>
      {never.length > 0 && active > 300 && (
        <p class="dim small">Not opened {range ? `in this period` : 'yet'}: {never.map(nice).join(', ')}. Switch any area's type from its header to try one.</p>
      )}
      <p class="dim small">Recorded only in this browser, and only while the editor is visible and you've touched it in the last minute. Time counts for the area under the pointer.</p>
    </div>
  )
}

// --- performance ----------------------------------------------------------------------------

export function PerformanceArea() {
  const log = evalLog.value
  const last = log.slice(-120)
  const peak = Math.max(1, ...last.map(r => r.evalMs + r.geomMs))
  const byFile = new Map<string, { n: number; total: number; max: number }>()
  for (const r of log) {
    const f = byFile.get(r.file) ?? { n: 0, total: 0, max: 0 }
    const ms = r.evalMs + r.geomMs
    byFile.set(r.file, { n: f.n + 1, total: f.total + ms, max: Math.max(f.max, ms) })
  }
  const hits = log.reduce((s, r) => s + r.hits, 0), misses = log.reduce((s, r) => s + r.misses, 0)
  const avg = log.length ? log.reduce((s, r) => s + r.evalMs + r.geomMs, 0) / log.length : 0
  return (
    <div class="insights">
      <div class="stat-row">
        <div class="stat"><b>{log.length}</b><span>recent evaluations</span></div>
        <div class="stat"><b>{avg.toFixed(0)} ms</b><span>average</span></div>
        <div class="stat"><b>{hits + misses ? Math.round((hits / (hits + misses)) * 100) : 0} %</b><span>geometry cache hits</span></div>
        {log.length > 0 && <div class="stat"><b>{log[log.length - 1].tris.toLocaleString()}</b><span>triangles now</span></div>}
      </div>
      <h4>Last {last.length} evaluations</h4>
      <div class="timeline" aria-label="evaluation time per run">
        {last.map((r, i) => (
          <i key={i} class={r.ok ? '' : 'bad'} title={`${r.file}\n${(r.evalMs + r.geomMs).toFixed(0)} ms (language ${r.evalMs.toFixed(0)} + geometry ${r.geomMs.toFixed(0)}) · ${r.misses}/${r.nodes} rebuilt`}
            style={{ height: `${Math.max(2, ((r.evalMs + r.geomMs) / peak) * 100)}%` }}>
            <s style={{ height: `${((r.evalMs) / Math.max(1, r.evalMs + r.geomMs)) * 100}%` }} />
          </i>
        ))}
      </div>
      <p class="dim small">Bar height is total time; the darker cap is the language evaluator, the rest geometry. Red bars failed.</p>
      <h4>By file</h4>
      <Bars data={[...byFile].map(([f, s]) => [f.split('/').pop()!, s.total / s.n])} fmt={v => `${v.toFixed(0)} ms avg`} />
    </div>
  )
}

// --- LLM spend --------------------------------------------------------------------------------

type ChatCost = { id: string; title: string; updated: number; input: number; output: number; dollars: number; priced: boolean; models: Record<string, number> }
// chats embed base64 renders (~0.5 MB each): fetch each one again only when it changes
const costs = new Map<string, ChatCost>()

export function SpendArea() {
  const [rows, setRows] = useState<ChatCost[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = async () => {
    setErr(null)
    try {
      const list: { id: string; title: string; updated: number }[] = await (await fetch('/api/chats')).json()
      const out: ChatCost[] = []
      for (const c of list) {
        const key = `${c.id}@${c.updated}`
        if (!costs.has(key)) {
          const r = await fetch(`/api/chat?id=${encodeURIComponent(c.id)}`)
          const chat: { messages?: Msg[] } | null = r.ok ? await r.json().catch(() => null) : null
          if (!Array.isArray(chat?.messages)) continue // deleted mid-load, or a stray .json in the folder
          const t = tally(chat.messages)
          const models: Record<string, number> = {}
          for (const m of chat.messages) if (m.role === 'assistant' && m.usage) models[m.model] = (models[m.model] ?? 0) + m.usage.output + inputTokens(m) // cached input included, like the total
          costs.set(key, { ...c, input: t.input, output: t.output, dollars: t.dollars, priced: t.priced, models })
        }
        out.push(costs.get(key)!)
      }
      setRows(out)
    } catch (e) { setErr((e as Error).message) }
  }
  useEffect(() => { void load() }, [])
  const refresh = <div class="analysis-row"><span class="grow" /><button onClick={() => void load()}>Refresh</button></div>
  if (err) return <div class="insights">{refresh}<div class="empty bad">{err}</div></div>
  if (!rows) return <div class="empty">Reading saved chats…</div>
  const dollars = rows.reduce((s, r) => s + r.dollars, 0)
  const tokens = rows.reduce((s, r) => s + r.input + r.output, 0)
  const models: Record<string, number> = {}
  for (const r of rows) for (const [m, v] of Object.entries(r.models)) models[m] = (models[m] ?? 0) + v
  return (
    <div class="insights">
      {refresh}
      <div class="stat-row">
        <div class="stat"><b>${dollars.toFixed(2)}</b><span>estimated, priced models</span></div>
        <div class="stat"><b>{shortK(tokens)}</b><span>tokens</span></div>
        <div class="stat"><b>{rows.length}</b><span>saved chats</span></div>
      </div>
      <div class="insight-grid">
        <section><h4>Tokens by model</h4><Bars data={Object.entries(models)} fmt={shortK} /></section>
        <section><h4>Cost by chat</h4><Bars data={rows.map(r => [r.title.slice(0, 40), r.dollars])} fmt={v => `$${v.toFixed(2)}`} /></section>
      </div>
      <p class="dim small">From the saved chats of this project. Costs use list prices for Claude models only (cache writes at 1.25× input); others count tokens.</p>
    </div>
  )
}

// --- server -------------------------------------------------------------------------------------

type Metrics = { uptime_s: number; sse_clients?: number; series: Record<string, { count: number; errors: number; mean_ms: number; p50_ms: number; p95_ms: number; max_ms: number; bytes?: number }> }

export function ServerArea() {
  const [m, setM] = useState<Metrics | null | 'none'>(null)
  useEffect(() => {
    let live = true
    const poll = async () => {
      try {
        const r = await fetch('/api/metrics')
        if (live) setM(r.ok ? await r.json() : 'none')
      } catch { if (live) setM('none') }
    }
    void poll()
    const t = setInterval(poll, 3000)
    return () => { live = false; clearInterval(t) }
  }, [])
  if (m === null) return <div class="empty">Loading…</div>
  if (m === 'none') return <div class="empty">Request metrics come from the Rust server (<code>npm run serve</code>). The Vite dev server doesn't collect them.</div>
  const rows = Object.entries(m.series).sort((a, b) => b[1].count - a[1].count)
  return (
    <div class="insights">
      <div class="stat-row">
        <div class="stat"><b>{fmtTime(m.uptime_s)}</b><span>uptime</span></div>
        {/* each LLM call also has "llm … ttfb" and "llm … total" rows: count the route row only */}
        <div class="stat"><b>{rows.filter(([k]) => !k.startsWith('llm ')).reduce((s, [, v]) => s + v.count, 0)}</b><span>requests</span></div>
        {m.sse_clients !== undefined && <div class="stat"><b>{m.sse_clients}</b><span>live pages</span></div>}
      </div>
      <table class="grid-table">
        <thead><tr><th>route</th><th>count</th><th>errors</th><th>p50</th><th>p95</th><th>max</th></tr></thead>
        <tbody>{rows.map(([k, v]) => (
          <tr key={k}><td class="mono">{k}</td><td>{v.count}</td><td class={v.errors ? 'warn' : ''}>{v.errors}</td>
            <td>{v.p50_ms.toFixed(1)} ms</td><td>{v.p95_ms.toFixed(1)} ms</td><td>{v.max_ms.toFixed(0)} ms</td></tr>
        ))}</tbody>
      </table>
      <p class="dim small">Refreshes every 3 s. LLM rows show time to first byte (ttfb) and the whole streamed reply (total).</p>
    </div>
  )
}

// --- analytics (consolidated) ---------------------------------------------------------

/** One Analytics pane: Usage / Performance / LLM Spend as tabs (Server removed). */
export function AnalyticsArea() {
  const [tab, setTab] = useState<'usage' | 'performance' | 'spend'>('usage')
  return (
    <div class="inspector">
      <nav class="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'usage'} class={tab === 'usage' ? 'on' : ''} onClick={() => setTab('usage')}>Usage</button>
        <button role="tab" aria-selected={tab === 'performance'} class={tab === 'performance' ? 'on' : ''} onClick={() => setTab('performance')}>Performance</button>
        <button role="tab" aria-selected={tab === 'spend'} class={tab === 'spend' ? 'on' : ''} onClick={() => setTab('spend')}>LLM Spend</button>
      </nav>
      <div class="tab-body">
        {tab === 'usage' && <UsageArea />}
        {tab === 'performance' && <PerformanceArea />}
        {tab === 'spend' && <SpendArea />}
      </div>
    </div>
  )
}
