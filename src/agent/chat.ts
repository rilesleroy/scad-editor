// Chat state and the agent loop: send → model → tool calls → results → model … until it stops.
// History is append-only (Claude rejects edited history once thinking blocks are in it).
import { signal } from '@preact/signals'
import { EDIT, KEEP_RESULTS, callModel, listModels, type AssistantMsg, type Call, type Msg, type Result } from './llm'
import { ideContext, systemPrompt } from './prompt'
import { provider, type KeyStatus } from './providers'
import { getAgentSetupStatus, normalizeProviderId } from './setup'
import { TOOLS, beginVerificationRun, changedPathsSinceRun, resetReports, runTool, setReportOwner, verifyFiles, type ToolOutput } from './tools'
import { stopDelegation } from './harness'
import { summarizeVerification, type FileVerification, type RunVerification } from './verification'
import { planApproval, recheckApproval, type ApprovalPlan } from './approval'
import { beginJournal, endJournal, fileText, files, holdFileEvents, revert } from '../ui/store'

const MAX_STEPS = 30

const stored = <T,>(key: string, fallback: T): T => {
  try { return JSON.parse(localStorage.getItem(key) ?? '') as T } catch { return fallback }
}
const store = (key: string, v: unknown) => { try { localStorage.setItem(key, JSON.stringify(v)) } catch { /* private mode */ } }

export const messages = signal<Msg[]>([])
export const streaming = signal('') // text of the reply being generated
export const working = signal('') // name of the tool currently running (shown while streaming is empty)
export const running = signal(false)
export const chatError = signal<string | null>(null)
export const keys = signal<KeyStatus[]>([])
// Stale localStorage (an old id, a voice id, garbage) is normalized to a real LLM provider at load.
export const providerId = signal<string>(normalizeProviderId(stored('scad.provider', 'anthropic')))
export const chosenModels = signal<Record<string, string>>(stored('scad.models', {}))
export const modelList = signal<string[]>([])
export const modelListError = signal<string | null>(null)
export type ChatMeta = { id: string; title: string; updated: number }
export const chats = signal<ChatMeta[]>([]) // saved conversations, newest first
export const chatId = signal<string | null>(null) // the open conversation, once saved
/** Files changed by the agent's most recent run that changed any, with their earlier text (null = it created the file). */
export const lastEdit = signal<Map<string, string | null> | null>(null)
/** Verified completion of the most recent run: null until the run finishes and re-checks its
 *  changes. Ephemeral per run — reset on a new/loaded chat. */
export const runVerification = signal<RunVerification | null>(null)

let system: string | null = null
let abort: AbortController | null = null
let pendingNote = '' // told to the model with the next message (e.g. that the user undid its edits)
let sinceFull = 0 // tool results since eval reports last started over in full
let chatGen = 0 // bumped on every new chat and at the start of a load; a stale load/chat is discarded
/** Make the next eval report of each file a full one. */
const fullReports = () => { resetReports(); sinceFull = 0 }

// --- proposed-change gate ---------------------------------------------------
// Risky edit batches pause for user approval; quick fixes run without asking.
export type Proposal = { id: number; summary: string; calls: Call[]; preview: ApprovalPlan }
export const proposal = signal<Proposal | null>(null)

/** approve/decline: the user answered; stop: the run was cancelled or the chat cleared. */
type GateAnswer = 'approve' | 'decline' | 'stop'
/** How long a proposal waits for the user; nobody answering means declined, never stuck forever. */
const GATE_MS = 5 * 60_000

let proposalSeq = 0
let resolveGate: ((answer: GateAnswer) => void) | null = null
let gatePending = false
let gateTimer: ReturnType<typeof setTimeout> | null = null

/** Resolve the pending gate (if any) with `answer` and hide its card. */
const settleGate = (answer: GateAnswer) => {
  if (gateTimer !== null) { clearTimeout(gateTimer); gateTimer = null }
  const r = resolveGate
  resolveGate = null
  proposal.value = null
  r?.(answer)
}

/** Resolve a pending gate as declined (a new chat replaced the conversation). */
const cancelGate = () => settleGate('decline')

/** Ask the user about a risky batch; a timeout counts as a decline. */
const askProposal = (summary: string, calls: Call[], preview: ApprovalPlan) =>
  new Promise<GateAnswer>(res => {
    resolveGate = res
    gatePending = true
    proposal.value = { id: ++proposalSeq, summary, calls, preview }
    gateTimer = setTimeout(() => { gateTimer = null; settleGate('decline') }, GATE_MS)
  })

/** The UI answers the current proposal; only the matching id is accepted. */
export function answerProposal(id: number, ok: boolean) {
  if (proposal.value?.id !== id) return
  settleGate(ok ? 'approve' : 'decline')
}

/**
 * A change is risky if it creates a file, edits >=2 distinct files, or
 * carries a single str_replace/insert larger than 500 chars. Only mutating
 * edit_file calls count — a read-only view batch is a quick fix — and a
 * delegate call is risky because it spawns agents that edit on their own.
 * summary is a short line for the approval prompt.
 */
export function isRisky(calls: Call[]): { risky: boolean; summary: string } {
  const paths = new Set<string>()
  let creates = 0
  let biggest = 0
  let delegates = 0
  let agents = 0
  for (const c of calls) {
    if (!c.input || typeof c.input !== 'object') continue
    const input = c.input as Record<string, unknown>
    if (c.name === 'delegate') {
      delegates++
      // the same default and clamp delegate() applies
      agents = Math.max(agents, Math.min(6, Math.max(1, Math.floor(Number(input.agents) || 2))))
      continue
    }
    if (c.name !== EDIT) continue
    const command = String(input.command ?? '')
    if (command !== 'create' && command !== 'str_replace' && command !== 'insert') continue // view is read-only
    const p = String(input.path ?? '')
    if (p) paths.add(p)
    if (command === 'create') creates++
    const len = command === 'str_replace' ? String(input.new_str ?? '').length : String(input.insert_text ?? '').length
    if (len > biggest) biggest = len
  }
  const risky = delegates > 0 || creates > 0 || paths.size >= 2 || biggest > 500
  if (!risky) return { risky, summary: 'quick fix' }
  const parts: string[] = []
  if (delegates) parts.push(`delegate to ${agents} agents`)
  if (creates) parts.push(`${creates} file create${creates > 1 ? 's' : ''}`)
  if (paths.size >= 2) parts.push(`${paths.size} files`)
  if (biggest > 500) parts.push('a >500 char edit')
  return { risky, summary: `Proposed change: ${parts.join(', ')}` }
}

// no silent pick from the model list: its first entry may not do chat or tools
export const model = () => chosenModels.value[providerId.value] || provider(providerId.value)?.defaultModel || ''

export function setProvider(id: string) {
  if (running.value) return // selectors are locked while a run is in flight
  if (normalizeProviderId(id) !== id) return // stale/voice ids are ignored, never applied
  providerId.value = id
  chatError.value = null // an old "key rejected" belongs to the previous provider
  store('scad.provider', id)
  void refreshModels()
}

export function setModel(m: string) {
  if (running.value) return // locked while a run is in flight
  chosenModels.value = { ...chosenModels.value, [providerId.value]: m }
  store('scad.models', chosenModels.value)
}

let keysLoaded = false // true once the server has told us who has a key
export async function refreshKeys() {
  const r = await fetch('/api/keys')
  if (!r.ok) throw new Error(`couldn't load keys: ${r.status} ${r.statusText}`)
  keys.value = await r.json()
  keysLoaded = true
}

export async function saveKey(id: string, key: string) {
  const r = await fetch('/api/keys', { method: 'PUT', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ provider: id, key }) })
  if (!r.ok) throw new Error(await r.text())
  keys.value = await r.json()
  keysLoaded = true
  if (id === providerId.value) await refreshModels()
}

export async function refreshModels() {
  const id = providerId.value
  modelList.value = []
  modelListError.value = null
  const k = keys.value.find(x => x.id === id)
  if (provider(id)?.needsKey && !k?.hasKey) return
  try {
    const list = await listModels(id)
    if (providerId.value === id) modelList.value = list
  } catch (e) {
    if (providerId.value === id) modelListError.value = (e as Error).message
  }
}

export function newChat() {
  if (running.value) return
  cancelGate() // a proposal left over from a finished run must not outlive its conversation
  setReportOwner(null)
  messages.value = []
  chatError.value = null
  system = null
  chatId.value = null
  lastEdit.value = null
  runVerification.value = null
  pendingNote = ''
  fullReports()
  chatGen++ // invalidate any load in flight: this conversation is now the current one
}

// --- history -------------------------------------------------------------------

export async function refreshChats() {
  const r = await fetch('/api/chats')
  if (!r.ok) throw new Error(`couldn't load chats: ${r.status} ${r.statusText}`)
  chats.value = await r.json()
}

let saving: Promise<unknown> = Promise.resolve()
/** Save the conversation as it is now. Saves run in order, so the last one written is the newest. */
function persist() {
  const id = (chatId.value ??= crypto.randomUUID())
  // Render screenshots stay in memory for this session (the UI and the next turn still show them),
  // but the copy on disk drops them: re-uploading every image on every append is the bulk of a save.
  const history = messages.value.map(m => m.role === 'tool'
    ? { ...m, results: m.results.map(r => (r.image ? { ...r, image: undefined } : r)) }
    : m)
  const sys = system
  const first = history.find(m => m.role === 'user')
  const title = first?.role === 'user' ? first.shown.slice(0, 80) : 'chat'
  // Snapshot the provider/model here, with history/system/title: this save runs later, and by
  // then the user may have switched provider or started another chat — that state belongs to
  // the new conversation, not to the one being written.
  const pv = providerId.value
  const md = model()
  saving = saving.then(async () => {
    // title first: the server reads it from the head of the file. provider/model are
    // optional metadata so old saved chats stay loadable, and a restored chat can resume
    // on the same provider/model.
    const body = JSON.stringify({ title, system: sys, provider: pv, model: md, messages: history })
    const r = await fetch(`/api/chat?id=${id}`, { method: 'PUT', headers: { 'content-type': 'application/json' }, body })
    if (!r.ok) throw new Error(await r.text())
    // the chat just saved is the only list entry that changed: patch it in instead of re-listing every chat
    chats.value = [{ id, title, updated: Date.now() }, ...chats.value.filter(c => c.id !== id)]
  }).catch(e => { chatError.value = `couldn't save this chat: ${(e as Error).message}` })
}

const append = (...m: Msg[]) => {
  messages.value = [...messages.value, ...m]
  persist()
}

export async function loadChat(id: string) {
  if (running.value) return
  chatGen++ // this load is now the newest selection; earlier loads in flight become stale
  const gen = chatGen
  const r = await fetch(`/api/chat?id=${encodeURIComponent(id)}`)
  if (!r.ok) throw new Error(await r.text())
  const c: { system: string | null; messages: Msg[]; provider?: string; model?: string } = await r.json()
  // a new chat or a send started while this loaded: it owns the conversation now
  if (gen !== chatGen || running.value) return
  newChat()
  // Restore the saved provider/model when they are still real LLM values; legacy chats
  // (and stale/voice ids) fall through to the current ones untouched.
  const savedProvider = normalizeProviderId(String(c.provider ?? ''))
  if (c.provider && savedProvider === c.provider) {
    // restore through setProvider, not a direct write: it clears the previous provider's
    // key-rejected error and asks for a fresh model list for the restored provider
    setProvider(savedProvider)
    if (typeof c.model === 'string' && c.model.trim()) {
      chosenModels.value = { ...chosenModels.value, [savedProvider]: c.model.trim() }
      store('scad.models', chosenModels.value)
    }
  }
  // the saved system prompt, not today's: Claude checks earlier thinking against the exact prefix
  system = c.system
  // saved mid-run (the page closed while a tool ran): every tool call still needs a result
  const last = c.messages[c.messages.length - 1]
  messages.value = last?.role === 'assistant' && last.calls.length
    ? [...c.messages, { role: 'tool', results: last.calls.map(x => ({ id: x.id, name: x.name, text: 'not run: the editor was closed while this tool ran', isError: true })) }]
    : c.messages
  chatId.value = id
}

export async function deleteChat(id: string) {
  await saving // a save still queued would write the file back
  const r = await fetch(`/api/chat?id=${encodeURIComponent(id)}`, { method: 'DELETE' })
  if (!r.ok) throw new Error(await r.text())
  if (chatId.value === id) newChat()
  await refreshChats()
}

/** Put back every file the agent changed in its last run. */
export async function undoLast() {
  const j = lastEdit.value
  if (!j || running.value) return
  await revert(j)
  lastEdit.value = null
  pendingNote = `[The user undid your last edits: ${[...j.keys()].join(', ')} ${j.size > 1 ? 'are' : 'is'} back to how ${j.size > 1 ? 'they were' : 'it was'} before those edits.]\n\n`
}

export function stop() { abort?.abort(); stopDelegation(); cancelGate() }

/** Repair rounds a run may ask for before its final verdict stands. */
const MAX_REPAIRS = 2
/** Cap on one final verification sweep: per-file eval may take 30s, so N files could hang the
 *  run for minutes. A timed-out sweep degrades to unverified (never a false pass). */
const VERIFY_TOTAL_MS = 90_000

/** An honest user/context repair request carrying the diagnostics the model must fix. */
function repairRequest(rv: RunVerification, round: number): string {
  const failed = rv.files.filter(f => f.status === 'failed')
  return '[Your edits did not pass verification. Fix the failures and carry on:\n' +
    failed.map(f => `- ${f.path}${f.details.length ? `: ${f.details.join('; ')}` : ''}`).join('\n') +
    `\nVerification checks that the files evaluate and pass their checks; it is not proof the design matches the user's intent. (repair ${round}/${MAX_REPAIRS})]\n\n`
}

export async function send(text: string) {
  const prompt = text.trim()
  const id = providerId.value
  const m = model()
  if (!prompt || running.value) return
  if (!m) { chatError.value = 'Pick a model first.'; return }
  // Once the server has told us who has a key, don't attempt a send we already know
  // can't work (missing key, rejected key). The user gets a clear status instead of a
  // silent round-trip to the proxy. Before keys load, stay conservative and just try.
  if (keysLoaded) {
    const setup = getAgentSetupStatus({
      providerId: id,
      model: m,
      needsKey: provider(id)?.needsKey ?? true,
      hasKey: keys.value.find(k => k.id === id)?.hasKey ?? false,
      modelListError: modelListError.value,
      chatError: chatError.value,
    })
    if (setup.kind !== 'ready') { chatError.value = setup.message; return }
  }
  chatError.value = null
  system ??= systemPrompt() // frozen for the conversation
  setReportOwner(null) // this run's reports dedupe against the main agent's own earlier ones
  append({ role: 'user', text: pendingNote + prompt + ideContext(), shown: prompt })
  pendingNote = ''
  beginJournal()
  beginVerificationRun() // track this run's writes for the final sweep
  runVerification.value = null
  running.value = true
  const release = holdFileEvents() // keep hearing about outside edits while the agent works
  abort = new AbortController()
  const { signal: aborted } = abort
  /** Tool work a stop left behind; its late write must still land in the journal before it closes. */
  const pending = new Set<Promise<unknown>>()
  const track = <T,>(p: Promise<T>) => {
    pending.add(p)
    void p.then(() => pending.delete(p), () => pending.delete(p))
    return p
  }
  // Stop must work even while a tool waits on a long evaluation; the result still pairs with its call
  const stopped = new Promise<ToolOutput>(res => aborted.addEventListener('abort',
    () => res({ text: 'stopped by the user while this tool was running (a file edit may already have been saved)', isError: true }), { once: true }))
  const abortedP = new Promise<void>(res => aborted.addEventListener('abort', () => res(), { once: true }))
  let repairs = 0
  let finalized = false
  // error / budget / stop terminations cannot claim a pass: the run did not finish cleanly
  let abruptEnd = false

  /** Re-check every file written this run against the live editor/project; evaluation errors
   *  degrade to unverified, never a false pass. Racing the abort signal means a stop cannot
   *  hang the run. */
  const finalVerify = async (): Promise<RunVerification> => {
    const paths = changedPathsSinceRun()
    if (!paths.length) return summarizeVerification([], repairs)
    // a stop/error/budget termination means the run cannot honestly claim a pass
    if (aborted.aborted || abruptEnd) {
      return summarizeVerification(paths.map(p => ({ path: p, status: 'unverified' as const, details: [aborted.aborted ? 'stopped while verifying' : 'the run did not finish cleanly'] })), repairs)
    }
    const unverified = (why: string) => paths.map(p => ({ path: p, status: 'unverified' as const, details: [why] }))
    let files: FileVerification[]
    // Child controller: the sweep must never outlive the run. A timeout or a stop aborts it, so
    // a side-eval waiting on the signal is cancelled instead of leaking into the next run.
    const verifyCtrl = new AbortController()
    const onAbort = () => verifyCtrl.abort()
    aborted.addEventListener('abort', onAbort, { once: true })
    try {
      files = await Promise.race([
        new Promise<FileVerification[]>(res => {
          const finish = (v: FileVerification[]) => { clearTimeout(timer); res(v) }
          const timer = setTimeout(() => { verifyCtrl.abort(); finish(unverified('verification timed out')) }, VERIFY_TOTAL_MS)
          verifyFiles(paths, verifyCtrl.signal).then(v => finish(v), () => finish(unverified('verification could not run')))
        }),
        abortedP.then(() => unverified('stopped while verifying')),
      ])
    } catch {
      files = unverified('verification could not run')
    } finally {
      aborted.removeEventListener('abort', onAbort)
      verifyCtrl.abort() // the sweep is over either way: cancel any leftover waiter
    }
    return summarizeVerification(files, repairs)
  }

  try {
    let step = 0
    let approvedPlan: ApprovalPlan | null = null
    while (true) {
      // budget: checked at the head so a `continue` (repair/pause/declined/stale) on the final
      // step can never fall through to a false pass
      if (step >= MAX_STEPS) {
        chatError.value = `Stopped after ${MAX_STEPS} steps. Send a message to let it continue.`
        abruptEnd = true
        break
      }
      step++
      streaming.value = ''
      const turn: AssistantMsg = await callModel(id, m, system, messages.value, TOOLS, aborted, d => { streaming.value += d })
      streaming.value = ''
      // a refused turn is discarded, not replayed: it may hold an unpaired tool call or unsigned thinking
      if (turn.stop === 'refusal') { chatError.value = 'The model declined this request.'; abruptEnd = true; break }
      append(turn)
      if (turn.stop === 'pause_turn') continue
      if (!turn.calls.length) {
        if (turn.stop === 'max_tokens' || turn.stop === 'length') { chatError.value = 'The reply was cut off at the output limit. Send "continue" to let it finish.'; abruptEnd = true }
        else if (turn.stop === 'content_filter') { chatError.value = "The provider's content filter stopped this reply."; abruptEnd = true }
        const rv = await finalVerify()
        runVerification.value = rv
        // a failed final check gets up to two honest repair rounds, then the verdict stands
        if (rv.status === 'failed' && repairs < MAX_REPAIRS && !aborted.aborted) {
          repairs++
          append({ role: 'user', text: repairRequest(rv, repairs), shown: 'verification repair request' })
          continue
        }
        finalized = true
        break
      }
      // every tool call gets a result, even when we can't run it, so the history stays valid
      const results: Result[] = []
      // only the last KEEP_RESULTS tool results survive clearing, so a trimmed report must not lean on
      // a full one older than that: start over in full before the full one would drop out of view
      if (sinceFull + turn.calls.length > KEEP_RESULTS) fullReports()
      sinceFull += turn.calls.length
      // ---- proposed-change gate: risky batches pause for approval with a real preview ----
      const risk = isRisky(turn.calls)
      approvedPlan = null
      if (risk.risky && !gatePending) {
        let plan: ApprovalPlan
        try {
          plan = planApproval(turn.calls)
        } catch (e) {
          // a batch that cannot be previewed cannot be approved; surface the planning error to the model
          append({ role: 'tool', results: turn.calls.map(c => ({ id: c.id, name: c.name, text: `not applied: this change could not be planned (${(e as Error).message})`, isError: true })) })
          continue
        }
        const answer = await askProposal(risk.summary, turn.calls, plan)
        gatePending = false
        if (answer !== 'approve') {
          // an abort is not a rejection: say so, or the model argues with a decision nobody made
          const text = answer === 'stop' || aborted.aborted
            ? 'not applied: the user pressed stop'
            : 'not applied: you declined this change'
          // every call gets a result so the history stays valid
          append({ role: 'tool', results: turn.calls.map(c => ({ id: c.id, name: c.name, text, isError: true })) })
          if (aborted.aborted) break
          continue
        }
        // TOCTOU: re-check against the server right before executing, so an outside edit made while
        // the user was deciding rejects the batch instead of being silently overwritten
        const stale = await recheckApproval(plan)
        if (stale.length) {
          append({ role: 'tool', results: turn.calls.map(c => ({ id: c.id, name: c.name, text: `not applied: ${stale.join(', ')} changed on disk while you were deciding; ask the agent to re-read them and retry`, isError: true })) })
          continue
        }
        approvedPlan = plan
      }
      // per-call TOCTOU for approved batches: each mutating call re-checks the exact text it
      // expects (the sequential preview data) immediately before running; drift from a manual
      // buffer edit while an earlier call's eval waited blocks the rest of the batch
      let batchBlockedAt = -1
      for (let idx = 0; idx < turn.calls.length; idx++) {
        const c = turn.calls[idx]
        if (aborted.aborted) results.push({ id: c.id, name: c.name, text: 'not run: the user pressed stop', isError: true })
        else if (turn.stop === 'max_tokens' || turn.stop === 'length') results.push({ id: c.id, name: c.name, text: 'not run: the reply was cut off at the output limit, so the arguments may be incomplete', isError: true })
        else if ('__invalid_json' in c.input) results.push({ id: c.id, name: c.name, text: 'not run: the arguments were not valid JSON', isError: true })
        else {
          if (approvedPlan) {
            const stp = approvedPlan.steps.find(s => s.callIndex === idx)
            if (stp) {
              const ok = stp.expected === undefined ? fileText(stp.path) === undefined : fileText(stp.path) === stp.expected
              if (!ok && batchBlockedAt < 0) batchBlockedAt = idx
            }
          }
          if (batchBlockedAt >= 0) {
            results.push({
              id: c.id, name: c.name, isError: true,
              text: idx === batchBlockedAt
                ? 'not applied: this file changed in the editor or on disk after you approved; the rest of this batch was not run'
                : 'not run: an earlier call in this approved batch hit a changed file',
            })
            continue
          }
          working.value = c.name
          try {
            const out = track(runTool(c.name, c.input as Record<string, any>))
            results.push({ id: c.id, name: c.name, ...(await Promise.race([out, stopped])) })
            // stopped mid-tool: the agent never gets the report the tool goes on to write, so the next one is full
            if (aborted.aborted) void out.then(fullReports, fullReports)
          } finally { working.value = '' }
        }
      }
      append({ role: 'tool', results })
      if (aborted.aborted) break
    }
  } catch (e) {
    if (!aborted.aborted) { chatError.value = errorText(e); abruptEnd = true }
  } finally {
    streaming.value = ''
    working.value = ''
    try {
      // keep running (and the journal/hold open) until leftover tool work settles and the final
      // verification is known: a new run must not start over unsettled writes or an unknown verdict
      await settlePending(pending, TOOL_SETTLE_MS)
      if (!finalized) {
        runVerification.value = await finalVerify()
        finalized = true
      }
    } finally {
      release()
      abort = null
      const j = endJournal()
      if (j.size) lastEdit.value = j
      running.value = false
    }
  }
}

/** How long a stopped run waits for its leftover tool work before closing the journal. */
const TOOL_SETTLE_MS = 10_000

/** Wait for tool promises to settle, but never longer than `ms`. */
async function settlePending(pending: Set<Promise<unknown>>, ms: number) {
  if (!pending.size) return
  let timer: ReturnType<typeof setTimeout> | undefined
  const timeout = new Promise<void>(res => { timer = setTimeout(res, ms) })
  await Promise.race([Promise.allSettled([...pending]), timeout])
  if (timer !== undefined) clearTimeout(timer)
}

function errorText(e: unknown): string {
  const err = e as { status?: number; message?: string; error?: { error?: { message?: string }; message?: string } }
  const detail = err.error?.error?.message ?? err.error?.message ?? err.message ?? String(e)
  return err.status ? `${err.status}: ${detail}` : detail
}
