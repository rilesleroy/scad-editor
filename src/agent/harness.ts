// Multi-agent harness: split a task among N parallel sub-agents.
//
// The LLM calls (callModel) are pure and network-bound, so they run concurrently.
// The tools, though, act on shared editor state (disk, journal, the open file), so
// every tool execution is serialized through a simple promise-chain mutex, and each
// sub-agent is given a disjoint set of files it may edit — edits outside that scope
// are rejected. Each sub-agent gets its own message history and system prompt.
import { signal } from '@preact/signals'
import { callModel, EDIT, type AssistantMsg, type Msg, type Result } from './llm'
import { systemPrompt } from './prompt'
import { provider } from './providers'
import { scopedFiles } from '../ui/store'
import { runTool, TOOLS } from './tools'

const MAX_STEPS = 30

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
/** Is `path` inside one of `own` (a file or folder prefix)? Empty `own` allows any writable file. */
function inScope(path: string, own: string[]): boolean {
  if (!own.length) return writable(path)
  return own.some(o => path === o || path.startsWith(o + '/'))
}

/** Split `items` into `n` roughly-equal, disjoint groups (round-robin). */
function partition<T>(items: T[], n: number): T[][] {
  const groups: T[][] = Array.from({ length: n }, () => [])
  items.forEach((it, i) => groups[i % n].push(it))
  return groups
}

// --- one sub-agent ---------------------------------------------------------------
async function subAgent(cfg: {
  label: string
  system: string
  task: string
  own: string[]
  signal: AbortSignal
}): Promise<{ report: string; changed: string[]; error?: string }> {
  const msgs: Msg[] = [{ role: 'user', text: cfg.task, shown: cfg.task }]
  const changed: string[] = []
  for (let step = 0; step < MAX_STEPS && !cfg.signal.aborted; step++) {
    const turn: AssistantMsg = await callModel(providerId(), model(), cfg.system, msgs, TOOLS_SUBSET, cfg.signal, () => {})
    msgs.push(turn)
    if (!turn.calls.length) break
    const results: Result[] = []
    for (const c of turn.calls) {
      if (c.name === EDIT) {
        const p = String((c.input as Record<string, unknown> | undefined)?.path ?? '')
        if (!inScope(p, cfg.own)) {
          results.push({ id: c.id, name: c.name, text: `blocked: ${p || '(no path)'} is outside this agent's scope`, isError: true })
          continue
        }
      }
      const out = await serialize(() => runTool(c.name, c.input as Record<string, any>))
      if (c.name === EDIT && !out.isError && c.input?.path) changed.push(String(c.input.path))
      results.push({ id: c.id, name: c.name, ...out })
    }
    msgs.push({ role: 'tool', results })
  }
  const last = [...msgs].reverse().find(m => m.role === 'assistant')
  return {
    report: last?.text || '(no reply)',
    changed: [...new Set(changed)],
    error: cfg.signal.aborted ? 'aborted' : undefined,
  }
}

// Sub-agents get a reduced tool set: edit, grep and the read-only inspectors. The
// view-heavy tools (render/inspect) and export_project are left to the orchestrating agent.
const TOOLS_SUBSET = TOOLS.filter(t => ['edit_file', 'grep', 'bom', 'board_info', 'schematic_info', 'simulate', 'status'].includes(t.name))

let delegationAbort: AbortController | null = null
export const stopDelegation = () => delegationAbort?.abort()

/** Delegate `task` to `n` parallel sub-agents; returns a merged report. */
export async function delegate(task: string, n: number, scope?: string[]): Promise<string> {
  const count = Math.max(1, Math.min(6, Math.floor(n) || 1))
  const candidates = (scope && scope.length ? scope : scopedFiles.value).filter(writable)
  const groups = partition(candidates, count)
  const baseSys = systemPrompt()
  subAgents.value = groups.map((_, i) => ({ label: `#${i + 1}`, phase: 'running' as const }))
  delegationAbort = new AbortController()
  try {
    const runs = groups.map((own, i) => {
      const sys = baseSys +
        `\n\nYou are worker agent #${i + 1} of ${groups.length} in a multi-agent session.\n` +
        `Your task:\n${task}\n` +
        (own.length
          ? `You own these files (you may edit them):\n${own.join('\n')}\n`
          : `No files are assigned to you for this piece; reason about the task and propose exact edits, or stay within the project's writable files if you must change one.\n`) +
        `Do NOT edit any file outside your list. First think, then make the fewest necessary edits. ` +
        `End with a 3–5 sentence summary of what you changed and why; it will be merged with your teammates' reports.`
      return subAgent({ label: `#${i + 1}`, system: sys, task, own, signal: delegationAbort!.signal })
    })
    const out = await Promise.all(runs)
    subAgents.value = out.map((o, i) => ({ label: `#${i + 1}`, phase: 'done' as const, error: o.error }))
    const body = out.map((o, i) =>
      `### Agent #${i + 1}\n${o.report}${o.changed.length ? `\nfiles changed: ${o.changed.join(', ')}` : ''}${o.error ? `\n(${o.error})` : ''}`)
    return `Delegated to ${groups.length} agents.\n\n${body.join('\n\n')}`
  } finally {
    delegationAbort = null
  }
}
