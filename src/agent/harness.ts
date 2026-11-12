// Multi-agent harness: split a task among N parallel sub-agents.
//
// The LLM calls (callModel) are pure and network-bound, so they run concurrently. The tools,
// though, act on shared editor state (disk, journal, the open file), so every tool execution is
// serialized through a simple promise-chain mutex, and each sub-agent is given a disjoint set of
// files it may edit — edits outside that scope are rejected. Each sub-agent gets its own message
// history and a short, dedicated prompt (not the full system prompt: six copies of it would cost
// more than the work).
import { signal } from '@preact/signals'
import { callModel, EDIT, type AssistantMsg, type Msg, type Result } from './llm'
import { provider } from './providers'
import { scopedFiles } from '../ui/store'
import { runTool, setReportOwner, TOOLS } from './tools'

/** Steps per sub-agent. Deliberately small: a worker's job is one focused edit plus its report. */
const MAX_STEPS = 8
/** Shared by the whole delegation, so six agents cannot multiply the per-agent cap. */
const MAX_TOTAL_STEPS = 24

/** Which files a sub-agent may edit: .scad models and .cir/.sp netlists. */
const writable = (p: string) => /\.(scad|cir|sp)$/i.test(p)

export const subAgents = signal<{ label: string; phase: 'running' | 'done'; error?: string }[]>([])

// --- serialized tool execution -------------------------------------------------
let chain: Promise<void> = Promise.resolve()
function serialize<T>(fn: () => Promise<T>): Promise<T> {
  const next = chain.then(fn, fn)
  chain = next.then(() => {}, () => {})
  return next
}

// --- provider/model (same keys chat.ts uses; read directly to avoid an import cycle)
const stored = <T,>(key: string, fb: T): T => {
  try { return JSON.parse(localStorage.getItem(key) ?? '') as T } catch { return fb }
}
const providerId = () => stored('scad.provider', 'anthropic')
const model = () => {
  const p = provider(providerId())
  const map = stored<Record<string, string>>('scad.models', {})
  return map[p?.id ?? ''] || p?.defaultModel || ''
}

// --- scope guard ---------------------------------------------------------------
/** Canonical form of a model-supplied path, or null when it must not be trusted: empty, absolute,
 *  or carrying a '..' segment (which could climb out of an assigned folder). */
export function scopePath(p: unknown): string | null {
  const raw = String(p ?? '').trim().replace(/\\/g, '/')
  if (!raw || raw.startsWith('/') || /^[a-zA-Z]:/.test(raw)) return null
  const segs = raw.split('/')
  if (segs.some(s => s === '..')) return null
  const out = segs.filter(s => s && s !== '.')
  return out.length ? out.join('/') : null
}

/** Is `path` inside one of `own` (a file or folder prefix)? An empty `own` is read-only: it never
 *  means "any writable file". */
export function inScope(path: unknown, own: string[]): boolean {
  const p = scopePath(path)
  if (!p || !own.length) return false
  return own.some(o => {
    const oo = scopePath(o)
    return !!oo && (p === oo || p.startsWith(oo + '/'))
  })
}

/** Split `items` into `n` roughly-equal, disjoint groups (round-robin). */
function partition<T>(items: T[], n: number): T[][] {
  const groups: T[][] = Array.from({ length: n }, () => [])
  items.forEach((it, i) => groups[i % n].push(it))
  return groups
}

/** Compact worker prompt: the task, this agent's files, and only the rules a worker needs. */
function workerPrompt(i: number, total: number, task: string, own: string[]): string {
  return [
    `You are worker agent ${i} of ${total} in a scad-editor multi-agent session.`,
    `# Task\n${task}`,
    own.length
      ? `# Your files (the only files you may edit)\n${own.map(f => `- ${f}`).join('\n')}`
      : '# Your files\nNone. This is a read-only delegation: do not call edit_file or write any file; reason about the task and propose exact edits in your report.',
    '# Rules\n' +
      '- Millimetres, Z up; printable parts in print pose on z = 0; cutters overshoot the faces they cut by at least 0.01.\n' +
      '- Use edit_file (create / str_replace / insert) on your files only. grep, board_info and schematic_info are read-only helpers.\n' +
      '- Read the eval report after every edit and fix errors before moving on; never leave a half-written file.\n' +
      '- Make the fewest edits that satisfy the task.\n' +
      '- End with a 3–5 sentence summary of what you changed and why; it is merged with your teammates\' reports.',
  ].join('\n\n')
}

type AgentOut = { report: string; changed: string[]; error?: string }

// --- one sub-agent ---------------------------------------------------------------
async function subAgent(cfg: {
  label: string
  system: string
  task: string
  own: string[]
  signal: AbortSignal
  takeStep: () => boolean
}): Promise<AgentOut> {
  const msgs: Msg[] = [{ role: 'user', text: cfg.task, shown: cfg.task }]
  const changed: string[] = []
  let refused = false
  let budgetOut = false
  for (let step = 0; step < MAX_STEPS; step++) {
    if (cfg.signal.aborted) return { report: '(stopped)', changed: [...new Set(changed)], error: 'aborted' }
    if (!cfg.takeStep()) { budgetOut = true; break }
    const turn: AssistantMsg = await callModel(providerId(), model(), cfg.system, msgs, TOOLS_SUBSET, cfg.signal, () => {})
    if (cfg.signal.aborted) return { report: turn.text || '(stopped)', changed: [...new Set(changed)], error: 'aborted' }
    // a refused turn is discarded, not replayed: it may hold an unpaired tool call or unsigned thinking
    if (turn.stop === 'refusal') { refused = true; break }
    msgs.push(turn)
    if (turn.stop === 'pause_turn') continue
    if (!turn.calls.length) break
    const cut = turn.stop === 'max_tokens' || turn.stop === 'length'
    const results: Result[] = []
    for (const c of turn.calls) {
      if (cfg.signal.aborted) {
        results.push({ id: c.id, name: c.name, text: 'not run: the delegation was stopped', isError: true })
      } else if (cut) {
        // a truncated create would overwrite the file with half a model
        results.push({ id: c.id, name: c.name, text: 'not run: the reply was cut off at the output limit, so the arguments may be incomplete', isError: true })
      } else if (c.input && typeof c.input === 'object' && '__invalid_json' in c.input) {
        results.push({ id: c.id, name: c.name, text: 'not run: the arguments were not valid JSON', isError: true })
      } else if (c.name === EDIT && !inScope((c.input as Record<string, unknown> | undefined)?.path, cfg.own)) {
        const p = String((c.input as Record<string, unknown> | undefined)?.path ?? '')
        results.push({ id: c.id, name: c.name, text: `blocked: ${p || '(no path)'} is outside this agent's scope`, isError: true })
      } else {
        const out = await serialize(async () => {
          setReportOwner(cfg.label)
          try {
            return await runTool(c.name, c.input as Record<string, any>)
          } finally {
            setReportOwner(null)
          }
        })
        if (c.name === EDIT && !out.isError) {
          const p = scopePath((c.input as Record<string, unknown> | undefined)?.path)
          if (p) changed.push(p)
        }
        results.push({ id: c.id, name: c.name, ...out })
      }
    }
    msgs.push({ role: 'tool', results })
  }
  const last = [...msgs].reverse().find((m): m is AssistantMsg => m.role === 'assistant' && !!m.text)
  return {
    report: refused ? 'the model declined this task' : last?.text || '(no reply)',
    changed: [...new Set(changed)],
    error: budgetOut ? 'stopped: the delegation step budget ran out' : undefined,
  }
}

// Sub-agents get a reduced tool set: edit and the read-only read helpers. The view-heavy tools
// (render/inspect), export_project, and the long synchronous ones that switch the user's open
// file or evaluate for minutes (bom, simulate, status) stay with the orchestrating agent.
const TOOLS_SUBSET = TOOLS.filter(t => ['edit_file', 'grep', 'board_info', 'schematic_info'].includes(t.name))

let delegationAbort: AbortController | null = null
export const stopDelegation = () => delegationAbort?.abort()

/** Delegate `task` to `n` parallel sub-agents; returns a merged report. */
export async function delegate(task: string, n: number, scope?: string[]): Promise<string> {
  const count = Math.max(1, Math.min(6, Math.floor(n) || 1))
  // expand folder scopes against the project's files; only writable files are candidates
  const all = scopedFiles.value
  const requested = scope ?? all
  const candidates = [...new Set(requested.flatMap(raw => {
    const o = scopePath(raw)
    if (!o) return []
    if (writable(o)) return [o]
    return all.filter(f => writable(f) && (f === o || f.startsWith(o + '/')))
  }))]

  // A worker with no files is a bug, not a licence to edit anything: drop empty groups. Only an
  // explicitly empty scope (no writable candidates at all) may reason read-only, and then its
  // edits are blocked by inScope.
  const groups = candidates.length
    ? partition(candidates, count).filter(g => g.length)
    : scope !== undefined
      ? [[]]
      : []
  if (!groups.length) {
    subAgents.value = []
    return 'Nothing to delegate: there are no writable .scad, .cir or .sp files in scope.'
  }

  const ctrl = new AbortController()
  delegationAbort = ctrl
  let budget = MAX_TOTAL_STEPS
  const takeStep = () => (budget > 0 ? (budget--, true) : false)
  let firstFailure: string | null = null
  const labels = groups.map((_, i) => `#${i + 1}`)
  subAgents.value = labels.map(label => ({ label, phase: 'running' as const }))

  try {
    const results = await Promise.all(groups.map(async (own, i) => {
      const label = labels[i]
      let res: AgentOut = { report: '(not started)', changed: [], error: 'not started' }
      try {
        res = await subAgent({
          label,
          system: workerPrompt(i + 1, groups.length, task, own),
          task,
          own,
          signal: ctrl.signal,
          takeStep,
        })
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e)
        if (ctrl.signal.aborted) {
          // the user stopped the delegation, or another agent failed first
          res = { report: '', changed: [], error: firstFailure ? 'stopped: another agent failed' : 'aborted' }
        } else if (firstFailure === null) {
          // abort the rest: one failed agent must not leave five more burning tokens
          firstFailure = msg
          ctrl.abort()
          res = { report: '', changed: [], error: `failed: ${msg}` }
        } else {
          res = { report: '', changed: [], error: 'stopped: another agent failed' }
        }
      } finally {
        setReportOwner(null)
        subAgents.value = subAgents.value.map((a, j) => (j === i ? { ...a, phase: 'done' as const, error: res.error } : a))
      }
      return res
    }))
    subAgents.value = results.map((o, i) => ({ label: labels[i], phase: 'done' as const, error: o.error }))
    const body = results.map((o, i) =>
      `### Agent ${labels[i]}\n${o.report}${o.changed.length ? `\nfiles changed: ${o.changed.join(', ')}` : ''}${o.error ? `\n(${o.error})` : ''}`)
    const head = firstFailure
      ? `Delegated to ${groups.length} agent${groups.length === 1 ? '' : 's'}; stopped after the first failure: ${firstFailure}.`
      : `Delegated to ${groups.length} agent${groups.length === 1 ? '' : 's'}.`
    return `${head}\n\n${body.join('\n\n')}`
  } finally {
    delegationAbort = null
    // whatever happened, every chip ends in a done state
    subAgents.value = subAgents.value.map(a =>
      a.phase === 'done' ? a : { ...a, phase: 'done' as const, error: a.error ?? (firstFailure ? 'stopped: another agent failed' : undefined) })
  }
}
