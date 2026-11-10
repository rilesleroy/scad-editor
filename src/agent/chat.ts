// Chat state and the agent loop: send → model → tool calls → results → model … until it stops.
// History is append-only (Claude rejects edited history once thinking blocks are in it).
import { signal } from '@preact/signals'
import { EDIT, KEEP_RESULTS, callModel, listModels, type AssistantMsg, type Call, type Msg, type Result } from './llm'
import { ideContext, systemPrompt } from './prompt'
import { provider, type KeyStatus } from './providers'
import { TOOLS, resetReports, runTool, type ToolOutput } from './tools'
import { stopDelegation } from './harness'
import { beginJournal, endJournal, holdFileEvents, revert } from '../ui/store'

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
export const providerId = signal<string>(stored('scad.provider', 'anthropic'))
export const chosenModels = signal<Record<string, string>>(stored('scad.models', {}))
export const modelList = signal<string[]>([])
export const modelListError = signal<string | null>(null)
export type ChatMeta = { id: string; title: string; updated: number }
export const chats = signal<ChatMeta[]>([]) // saved conversations, newest first
export const chatId = signal<string | null>(null) // the open conversation, once saved
/** Files changed by the agent's most recent run that changed any, with their earlier text (null = it created the file). */
export const lastEdit = signal<Map<string, string | null> | null>(null)

let system: string | null = null
let abort: AbortController | null = null
let pendingNote = '' // told to the model with the next message (e.g. that the user undid its edits)
let sinceFull = 0 // tool results since eval reports last started over in full
/** Make the next eval report of each file a full one. */
const fullReports = () => { resetReports(); sinceFull = 0 }

// --- proposed-change gate ---------------------------------------------------
// Risky edit batches pause for user approval; quick fixes run without asking.
export type Proposal = { id: number; summary: string; calls: Call[] }
export const proposal = signal<Proposal | null>(null)

let proposalSeq = 0
let resolveGate: ((ok: boolean) => void) | null = null
let gatePending = false

/** Resolve a pending gate as declined (from stop() or a competing flow). */
const cancelGate = () => {
  if (resolveGate) {
    const r = resolveGate
    resolveGate = null
    r(false)
  }
  proposal.value = null
}

/** The UI answers the current proposal; only the matching id is accepted. */
export function answerProposal(id: number, ok: boolean) {
  if (proposal.value?.id !== id) return
  proposal.value = null
  if (resolveGate) {
    const r = resolveGate
    resolveGate = null
    r(ok)
  }
}

/**
 * A change is risky if it creates a file, touches >=2 distinct files, or
 * carries a single str_replace/insert larger than 500 chars. Only edit_file
 * calls are considered; summary is a short line for the approval prompt.
 */
export function isRisky(calls: Call[]): { risky: boolean; summary: string } {
  const edits = calls.filter(c => c.name === EDIT && c.input && typeof c.input === 'object')
  const paths = new Set<string>()
  let creates = 0
  let biggest = 0
  for (const c of edits) {
    const input = c.input as Record<string, unknown>
    const p = String(input.path ?? '')
    if (p) paths.add(p)
    if (input.command === 'create') creates++
    const len = input.command === 'str_replace' ? String(input.new_str ?? '').length
      : input.command === 'insert' ? String(input.insert_text ?? '').length
      : 0
    if (len > biggest) biggest = len
  }
  const risky = creates > 0 || paths.size >= 2 || biggest > 500
  if (!risky) return { risky, summary: 'quick fix' }
  const parts: string[] = []
  if (creates) parts.push(`${creates} file create${creates > 1 ? 's' : ''}`)
  if (paths.size >= 2) parts.push(`${paths.size} files`)
  if (biggest > 500) parts.push('a >500 char edit')
  return { risky, summary: `Proposed change: ${parts.join(', ')}` }
}

// no silent pick from the model list: its first entry may not do chat or tools
export const model = () => chosenModels.value[providerId.value] || provider(providerId.value)?.defaultModel || ''

export function setProvider(id: string) {
  providerId.value = id
  chatError.value = null // an old "key rejected" belongs to the previous provider
  store('scad.provider', id)
  void refreshModels()
}

export function setModel(m: string) {
  chosenModels.value = { ...chosenModels.value, [providerId.value]: m }
  store('scad.models', chosenModels.value)
}

export async function refreshKeys() {
  const r = await fetch('/api/keys')
  if (r.ok) keys.value = await r.json()
}

export async function saveKey(id: string, key: string) {
  const r = await fetch('/api/keys', { method: 'PUT', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ provider: id, key }) })
  if (!r.ok) throw new Error(await r.text())
  keys.value = await r.json()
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
  messages.value = []
  chatError.value = null
  system = null
  chatId.value = null
  lastEdit.value = null
  pendingNote = ''
  fullReports()
}

// --- history -------------------------------------------------------------------

export async function refreshChats() {
  const r = await fetch('/api/chats')
  if (r.ok) chats.value = await r.json()
}

let saving: Promise<unknown> = Promise.resolve()
/** Save the conversation as it is now. Saves run in order, so the last one written is the newest. */
function persist() {
  const id = (chatId.value ??= crypto.randomUUID())
  const history = messages.value
  const sys = system
  const first = history.find(m => m.role === 'user')
  saving = saving.then(async () => {
    // title first: the server reads it from the head of the file
    const body = JSON.stringify({ title: first?.role === 'user' ? first.shown.slice(0, 80) : 'chat', system: sys, messages: history })
    const r = await fetch(`/api/chat?id=${id}`, { method: 'PUT', headers: { 'content-type': 'application/json' }, body })
    if (!r.ok) throw new Error(await r.text())
    await refreshChats()
  }).catch(e => { chatError.value = `couldn't save this chat: ${(e as Error).message}` })
}

const append = (...m: Msg[]) => {
  messages.value = [...messages.value, ...m]
  persist()
}

export async function loadChat(id: string) {
  if (running.value) return
  const r = await fetch(`/api/chat?id=${encodeURIComponent(id)}`)
  if (!r.ok) throw new Error(await r.text())
  const c: { system: string | null; messages: Msg[] } = await r.json()
  if (running.value) return // a send started while this loaded; it owns the conversation now
  newChat()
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

export async function send(text: string) {
  const prompt = text.trim()
  const id = providerId.value
  const m = model()
  if (!prompt || running.value) return
  if (!m) { chatError.value = 'Pick a model first.'; return }
  chatError.value = null
  system ??= systemPrompt() // frozen for the conversation
  append({ role: 'user', text: pendingNote + prompt + ideContext(), shown: prompt })
  pendingNote = ''
  beginJournal()
  running.value = true
  const release = holdFileEvents() // keep hearing about outside edits while the agent works
  abort = new AbortController()
  const { signal: aborted } = abort
  // Stop must work even while a tool waits on a long evaluation; the result still pairs with its call
  const stopped = new Promise<ToolOutput>(res => aborted.addEventListener('abort',
    () => res({ text: 'stopped by the user while this tool was running (a file edit may already have been saved)', isError: true }), { once: true }))
  try {
    for (let step = 0; step < MAX_STEPS; step++) {
      streaming.value = ''
      const turn: AssistantMsg = await callModel(id, m, system, messages.value, TOOLS, aborted, d => { streaming.value += d })
      streaming.value = ''
      // a refused turn is discarded, not replayed: it may hold an unpaired tool call or unsigned thinking
      if (turn.stop === 'refusal') { chatError.value = 'The model declined this request.'; break }
      append(turn)
      if (turn.stop === 'pause_turn') continue
      if (!turn.calls.length) {
        if (turn.stop === 'max_tokens' || turn.stop === 'length') chatError.value = 'The reply was cut off at the output limit. Send "continue" to let it finish.'
        else if (turn.stop === 'content_filter') chatError.value = "The provider's content filter stopped this reply."
        break
      }
      // every tool call gets a result, even when we can't run it, so the history stays valid
      const results: Result[] = []
      // only the last KEEP_RESULTS tool results survive clearing, so a trimmed report must not lean on
      // a full one older than that: start over in full before the full one would drop out of view
      if (sinceFull + turn.calls.length > KEEP_RESULTS) fullReports()
      sinceFull += turn.calls.length
      // ---- proposed-change gate: risky batches pause for approval ----
      const risk = isRisky(turn.calls)
      if (risk.risky && !gatePending) {
        const id = ++proposalSeq
        proposal.value = { id, summary: risk.summary, calls: turn.calls }
        gatePending = true
        const ok = await new Promise<boolean>(res => { resolveGate = res })
        resolveGate = null
        gatePending = false
        if (!ok) {
          // every call gets a declined result so the history stays valid
          append({ role: 'tool', results: turn.calls.map(c => ({ id: c.id, name: c.name, text: 'not applied: you declined this change', isError: true })) })
          if (aborted.aborted) break
          continue
        }
      }
      for (const c of turn.calls) {
        if (aborted.aborted) results.push({ id: c.id, name: c.name, text: 'not run: the user pressed stop', isError: true })
        else if (turn.stop === 'max_tokens' || turn.stop === 'length') results.push({ id: c.id, name: c.name, text: 'not run: the reply was cut off at the output limit, so the arguments may be incomplete', isError: true })
        else if ('__invalid_json' in c.input) results.push({ id: c.id, name: c.name, text: 'not run: the arguments were not valid JSON', isError: true })
        else {
          working.value = c.name
          try {
            const out = runTool(c.name, c.input as Record<string, any>)
            results.push({ id: c.id, name: c.name, ...(await Promise.race([out, stopped])) })
            // stopped mid-tool: the agent never gets the report the tool goes on to write, so the next one is full
            if (aborted.aborted) void out.then(fullReports, fullReports)
          } finally { working.value = '' }
        }
      }
      append({ role: 'tool', results })
      if (aborted.aborted) break
      if (step === MAX_STEPS - 1) chatError.value = `Stopped after ${MAX_STEPS} steps. Send a message to let it continue.`
    }
  } catch (e) {
    if (!aborted.aborted) chatError.value = errorText(e)
  } finally {
    streaming.value = ''
    working.value = ''
    running.value = false
    release()
    abort = null
    const j = endJournal()
    if (j.size) lastEdit.value = j
  }
}

function errorText(e: unknown): string {
  const err = e as { status?: number; message?: string; error?: { error?: { message?: string }; message?: string } }
  const detail = err.error?.error?.message ?? err.error?.message ?? err.message ?? String(e)
  return err.status ? `${err.status}: ${detail}` : detail
}
