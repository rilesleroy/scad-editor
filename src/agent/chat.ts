// Chat state and the agent loop: send → model → tool calls → results → model … until it stops.
// History is append-only (Claude rejects edited history once thinking blocks are in it).
import { signal } from '@preact/signals'
import { callModel, listModels, type AssistantMsg, type Msg, type Result } from './llm'
import { ideContext, systemPrompt } from './prompt'
import { PROVIDERS, provider, type KeyStatus } from './providers'
import { TOOLS, runTool, type ToolOutput } from './tools'

const MAX_STEPS = 30

const stored = <T,>(key: string, fallback: T): T => {
  try { return JSON.parse(localStorage.getItem(key) ?? '') as T } catch { return fallback }
}
const store = (key: string, v: unknown) => { try { localStorage.setItem(key, JSON.stringify(v)) } catch { /* private mode */ } }

export const messages = signal<Msg[]>([])
export const streaming = signal('') // text of the reply being generated
export const running = signal(false)
export const chatError = signal<string | null>(null)
export const keys = signal<KeyStatus[]>([])
export const providerId = signal<string>(stored('scad.provider', 'anthropic'))
export const chosenModels = signal<Record<string, string>>(stored('scad.models', {}))
export const modelList = signal<string[]>([])
export const modelListError = signal<string | null>(null)

let system: string | null = null
let abort: AbortController | null = null

// no silent pick from the model list: its first entry may not do chat or tools
export const model = () => chosenModels.value[providerId.value] || provider(providerId.value)?.defaultModel || ''

export function setProvider(id: string) {
  providerId.value = id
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
}

export function stop() { abort?.abort() }

export async function send(text: string) {
  const prompt = text.trim()
  const id = providerId.value
  const m = model()
  if (!prompt || running.value) return
  if (!m) { chatError.value = 'Pick a model first.'; return }
  chatError.value = null
  system ??= systemPrompt() // frozen for the conversation
  messages.value = [...messages.value, { role: 'user', text: prompt + ideContext(), shown: prompt }]
  running.value = true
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
      messages.value = [...messages.value, turn]
      if (turn.stop === 'pause_turn') continue
      if (!turn.calls.length) {
        if (turn.stop === 'max_tokens' || turn.stop === 'length') chatError.value = 'The reply was cut off at the output limit. Send "continue" to let it finish.'
        else if (turn.stop === 'content_filter') chatError.value = "The provider's content filter stopped this reply."
        break
      }
      // every tool call gets a result, even when we can't run it, so the history stays valid
      const results: Result[] = []
      for (const c of turn.calls) {
        if (aborted.aborted) results.push({ id: c.id, name: c.name, text: 'not run: the user pressed stop', isError: true })
        else if (turn.stop === 'max_tokens' || turn.stop === 'length') results.push({ id: c.id, name: c.name, text: 'not run: the reply was cut off at the output limit, so the arguments may be incomplete', isError: true })
        else if ('__invalid_json' in c.input) results.push({ id: c.id, name: c.name, text: 'not run: the arguments were not valid JSON', isError: true })
        else results.push({ id: c.id, name: c.name, ...(await Promise.race([runTool(c.name, c.input as Record<string, any>), stopped])) })
      }
      messages.value = [...messages.value, { role: 'tool', results }]
      if (aborted.aborted) break
      if (step === MAX_STEPS - 1) chatError.value = `Stopped after ${MAX_STEPS} steps. Send a message to let it continue.`
    }
  } catch (e) {
    if (!aborted.aborted) chatError.value = errorText(e)
  } finally {
    streaming.value = ''
    running.value = false
    abort = null
  }
}

function errorText(e: unknown): string {
  const err = e as { status?: number; message?: string; error?: { error?: { message?: string }; message?: string } }
  const detail = err.error?.error?.message ?? err.error?.message ?? err.message ?? String(e)
  return err.status ? `${err.status}: ${detail}` : detail
}

export { PROVIDERS }
