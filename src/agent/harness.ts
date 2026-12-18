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
import { project, scopedFiles } from '../ui/store'
import { inScope as projectInScope, type Project } from '../ui/manifest'
import { runTool, setReportOwner, TOOLS } from './tools'
import { workerContext } from './prompt'

/** Steps per sub-agent. Deliberately small: a worker's job is one focused edit plus its report. */
const MAX_STEPS = 8
/** Shared by the whole delegation, so six agents cannot multiply the per-agent cap. */
const MAX_TOTAL_STEPS = 24

/** Which files a sub-agent may edit: .scad models and .cir/.sp netlists. */
const writable = (p: string) => /\.(scad|cir|sp)$/i.test(p)

export const subAgents = signal<{ label: string; phase: 'running' | 'done'; error?: string }[]>([])

/** A task-aware delegation: one explicit worker task with the files it owns. */
export type Assignment = { task: string; scope: string[] }
/** A planned worker group: its task and the exact files it may touch. */
export type DelegationPlan = { task: string; files: string[] }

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

/** Exact ownership for runtime edit enforcement. `own` holds canonical planned file paths (the plan
 *  expands every folder to its files), so membership must be exact — a path nested under a file is
 *  never owned, even though the exported inScope above keeps its folder-prefix semantics. */
const ownsExact = (path: unknown, own: string[]) => {
  const p = scopePath(path)
  return !!p && own.includes(p)
}

/** Split `items` into `n` roughly-equal, disjoint groups (round-robin). */
function partition<T>(items: T[], n: number): T[][] {
  const groups: T[][] = Array.from({ length: n }, () => [])
  items.forEach((it, i) => groups[i % n].push(it))
  return groups
}

/** Expand one explicit assignment scope entry: a writable file path (existing, or a new file inside
 *  the active project) or a folder, which expands to the existing writable files under it. Anything
 *  else — non-string/unsafe paths, ambiguously cased references to existing files, case-insensitive
 *  duplicates, non-writable files, unknown/empty folders, or paths outside the active project — is
 *  rejected. Only the caller's explicit [] scope is read-only; never a silent empty expansion. */
function expandExplicitScope(scope: string[]): string[] {
  const p = project?.value ?? null
  const existing = scopedFiles.value
  const out: string[] = []
  const seenLower = new Map<string, string>()
  const add = (f: string) => {
    const key = f.toLowerCase()
    const prev = seenLower.get(key)
    if (prev === undefined) {
      seenLower.set(key, f)
      out.push(f)
    } else if (prev !== f) {
      throw new Error(`file "${f}" conflicts with "${prev}" (case-insensitive duplicate)`)
    }
  }
  for (const raw of scope) {
    if (typeof raw !== 'string') throw new Error(`invalid scope entry: ${JSON.stringify(raw)} (expected a path string)`)
    const o = scopePath(raw)
    if (!o) throw new Error(`invalid scope path: ${JSON.stringify(raw)}`)
    if (writable(o)) {
      const exact = existing.find(f => f === o)
      if (!exact) {
        const folded = existing.find(f => f.toLowerCase() === o.toLowerCase())
        if (folded) throw new Error(`"${o}" is ambiguously cased; the existing file is "${folded}"`)
        // a new file must sit inside the active project (no project = the whole tree is the project)
        if (p && !projectInScope(o, p)) throw new Error(`"${o}" is outside the active project`)
      }
      add(exact ?? o)
    } else if (existing.includes(o)) {
      throw new Error(`"${o}" is not a writable file (.scad, .cir or .sp)`)
    } else {
      const kids = existing.filter(f => writable(f) && (f === o || f.startsWith(o + '/')))
      if (!kids.length) throw new Error(`"${o}" is not a known folder with writable files in the project`)
      for (const k of kids) add(k)
    }
  }
  return out
}

/** Plan an explicit per-worker delegation. Throws on an invalid plan before any model or tool runs. */
function planAssignments(assignments: Assignment[]): DelegationPlan[] {
  if (assignments.length < 1) throw new Error('at least one assignment is required')
  if (assignments.length > 6) throw new Error('at most 6 assignments')
  const plans = assignments.map((a, i) => {
    if (!a || typeof a !== 'object') throw new Error(`assignment ${i + 1}: must be an object`)
    const t = typeof a.task === 'string' ? a.task.trim() : ''
    if (!t) throw new Error(`assignment ${i + 1}: task must not be empty`)
    if (!Array.isArray(a.scope)) throw new Error(`assignment ${i + 1}: scope must be a list of paths`)
    return { task: t, files: expandExplicitScope(a.scope) }
  })
  const seen = new Map<string, { orig: string; worker: number }>()
  plans.forEach((pl, i) => {
    for (const f of pl.files) {
      const key = f.toLowerCase()
      const prev = seen.get(key)
      if (prev !== undefined) {
        const msg = prev.orig === f
          ? `file "${f}" is assigned to more than one worker (${prev.worker + 1} and ${i + 1})`
          : `file "${f}" conflicts with "${prev.orig}" (case-insensitive duplicate across workers ${prev.worker + 1} and ${i + 1})`
        throw new Error(msg)
      }
      seen.set(key, { orig: f, worker: i })
    }
  })
  return plans
}

/** Plan the legacy shared-task split: one group per worker, round-robin over the expanded scope.
 *  An explicit [] scope is the only silent read-only case; any other scope entry goes through the
 *  same validated expansion as assignments — unsafe, ambiguous, out-of-project, non-writable or
 *  unknown entries throw rather than silently dropping to read-only. */
function planLegacy(task: string, n: number, scope?: string[]): DelegationPlan[] {
  if (typeof task !== 'string' || !task.trim()) throw new Error('delegation requires a non-empty task')
  const count = Math.max(1, Math.min(6, Math.floor(n) || 1))
  if (scope === undefined) {
    // default: split every writable project file
    const candidates = [...new Set(scopedFiles.value.filter(writable))]
    if (!candidates.length) return []
    return partition(candidates, count).filter(g => g.length).map(g => ({ task, files: g }))
  }
  if (scope.length === 0) return [{ task, files: [] }]
  const candidates = [...new Set(expandExplicitScope(scope))]
  if (!candidates.length) return []
  return partition(candidates, count).filter(g => g.length).map(g => ({ task, files: g }))
}

/** Synchronous, validated plan for a delegation — used by both the preview and delegate() itself. */
export function planDelegation(task: string, n: number, scope?: string[], assignments?: Assignment[]): DelegationPlan[] {
  return assignments !== undefined ? planAssignments(assignments) : planLegacy(task, n, scope)
}

/** Compact worker prompt: the task, this agent's files, and only the rules a worker needs. The
 *  project/prefs/file context comes from workerContext (never the full frozen systemPrompt). */
function workerPrompt(i: number, total: number, task: string, own: string[]): string {
  return [
    `You are worker agent ${i} of ${total} in a scad-editor multi-agent session.`,
    `# Task\n${task}`,
    workerContext(own),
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
  changed: Set<string>
  signal: AbortSignal
  takeStep: () => boolean
}): Promise<AgentOut> {
  const msgs: Msg[] = [{ role: 'user', text: cfg.task, shown: cfg.task }]
  let refused = false
  let budgetOut = false
  for (let step = 0; step < MAX_STEPS; step++) {
    if (cfg.signal.aborted) return { report: '(stopped)', changed: [...cfg.changed], error: 'aborted' }
    if (!cfg.takeStep()) { budgetOut = true; break }
    const turn: AssistantMsg = await callModel(providerId(), model(), cfg.system, msgs, TOOLS_SUBSET, cfg.signal, () => {})
    if (cfg.signal.aborted) return { report: turn.text || '(stopped)', changed: [...cfg.changed], error: 'aborted' }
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
      } else if (c.name === EDIT && !ownsExact((c.input as Record<string, unknown> | undefined)?.path, cfg.own)) {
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
          if (p) cfg.changed.add(p)
        }
        results.push({ id: c.id, name: c.name, ...out })
      }
    }
    msgs.push({ role: 'tool', results })
  }
  const last = [...msgs].reverse().find((m): m is AssistantMsg => m.role === 'assistant' && !!m.text)
  return {
    report: refused ? 'the model declined this task' : last?.text || '(no reply)',
    changed: [...cfg.changed],
    error: budgetOut ? 'stopped: the delegation step budget ran out' : undefined,
  }
}

// Sub-agents get a reduced tool set: edit and the read-only read helpers. The view-heavy tools
// (render/inspect), export_project, and the long synchronous ones that switch the user's open
// file or evaluate for minutes (bom, simulate, status) stay with the orchestrating agent.
const TOOLS_SUBSET = TOOLS.filter(t => ['edit_file', 'grep', 'board_info', 'schematic_info'].includes(t.name))

let delegationAbort: AbortController | null = null
export const stopDelegation = () => delegationAbort?.abort()

/** Delegate `task` to `n` parallel sub-agents; returns a merged report. With `assignments`, each
 *  worker gets its own task and file set (validated by planDelegation); legacy 3-arg callers work. */
export async function delegate(task: string, n: number, scope?: string[], assignments?: Assignment[]): Promise<string> {
  let groups: DelegationPlan[]
  try {
    groups = planDelegation(task, n, scope, assignments)
  } catch (e) {
    // invalid plan: nothing ran, no model or tool was touched
    subAgents.value = []
    const msg = e instanceof Error ? e.message : String(e)
    return `Invalid delegation: ${msg}.`
  }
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
  const changedSets = groups.map(() => new Set<string>())
  subAgents.value = labels.map(label => ({ label, phase: 'running' as const }))

  try {
    const results = await Promise.all(groups.map(async (g, i) => {
      const label = labels[i]
      let res: AgentOut = { report: '(not started)', changed: [], error: 'not started' }
      try {
        res = await subAgent({
          label,
          system: workerPrompt(i + 1, groups.length, g.task, g.files),
          task: g.task,
          own: g.files,
          changed: changedSets[i],
          signal: ctrl.signal,
          takeStep,
        })
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e)
        // keep the edits this worker already applied before it failed: an honest partial failure
        if (ctrl.signal.aborted) {
          // the user stopped the delegation, or another agent failed first
          res = { report: '', changed: [...changedSets[i]], error: firstFailure ? 'stopped: another agent failed' : 'aborted' }
        } else if (firstFailure === null) {
          // abort the rest: one failed agent must not leave five more burning tokens
          firstFailure = msg
          ctrl.abort()
          res = { report: '', changed: [...changedSets[i]], error: `failed: ${msg}` }
        } else {
          res = { report: '', changed: [...changedSets[i]], error: 'stopped: another agent failed' }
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
