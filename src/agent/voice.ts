// Voice brainstorming: a spoken conversation with an ElevenLabs agent about the open model,
// condensed afterwards by the chat model into an action plan the user reviews and runs.
import { signal } from '@preact/signals'
import { Conversation } from '@elevenlabs/client'
import { callModel } from './llm'
import { report } from './tools'
import { model, providerId, send } from './chat'
import { active, fileText, result } from '../ui/store'
import type { VoiceSettings } from './voice-agent'

export type Line = { role: 'user' | 'agent'; text: string }

export const voiceStatus = signal<'off' | 'connecting' | 'listening' | 'speaking'>('off')
export const transcript = signal<Line[]>([])
export const voiceError = signal<string | null>(null)
/** The condensed plan awaiting review; null when there is none. */
export const plan = signal<string | null>(null)
export const condensing = signal(false)

/** The Voice area's choices: agent settings (sent to the server, which re-syncs the agent) and
 *  what context the agent gets. Kept in this browser. */
export type VoiceOptions = VoiceSettings & { shareSource: boolean; shareEval: boolean; condensePrompt?: string }
const OPTIONS_KEY = 'scad.voice.v1'
export const voiceOptions = signal<VoiceOptions>((() => {
  try { return { shareSource: true, shareEval: true, ...JSON.parse(localStorage.getItem(OPTIONS_KEY) ?? '{}') } } catch { return { shareSource: true, shareEval: true } }
})())
export function setVoiceOptions(patch: Partial<VoiceOptions>) {
  voiceOptions.value = { ...voiceOptions.value, ...patch }
  try { localStorage.setItem(OPTIONS_KEY, JSON.stringify(voiceOptions.value)) } catch { /* private mode */ }
}

export type VoiceChoice = { id: string; name: string; category?: string; preview?: string | null; labels?: Record<string, string> }
export async function listVoices(): Promise<VoiceChoice[]> {
  const r = await fetch('/api/voice/voices')
  const body = await r.json()
  if (!r.ok) throw new Error(body?.error?.message ?? `${r.status}`)
  return body
}

let session: Awaited<ReturnType<typeof Conversation.startSession>> | null = null
let lastContext = ''

/** What the voice agent should know about the model: file, source, latest evaluation. */
function context() {
  const f = active.value
  if (!f) return 'No file is open.'
  const o = voiceOptions.value
  const src = o.shareSource ? fileText(f) ?? '' : ''
  // ponytail: whole file up to 20k chars; trim smarter if big models make the agent slow
  // without the eval time, so a re-eval that changed nothing isn't resent
  const evalPart = o.shareEval ? `\n\nLatest evaluation:\n${report(result.value).replace(/ · \d+ ms/, '')}` : ''
  const srcPart = o.shareSource ? `\n\nSource:\n${src.length > 20000 ? src.slice(0, 20000) + '\n… (truncated)' : src}` : ''
  return `Open file: ${f}${evalPart}${srcPart}`
}

/** Tell the agent about the model again if it changed (e.g. the user edited it mid-call). */
export function refreshVoiceContext() {
  const c = context()
  if (!session || c === lastContext) return
  lastContext = c
  session.sendContextualUpdate(`The model changed. Current state:\n\n${c}`)
}

// bumped by every start and stop, so a connect that finishes after Cancel (or after a newer
// start) knows to hang up instead of taking over
let gen = 0

export async function startVoice() {
  if (session || voiceStatus.value !== 'off') return
  const my = ++gen
  voiceError.value = null
  voiceStatus.value = 'connecting'
  try {
    const { shareSource: _s, shareEval: _e, condensePrompt: _c, ...settings } = voiceOptions.value
    const r = await fetch('/api/voice/session', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(settings) })
    const body = await r.json()
    if (!r.ok) throw new Error(body?.error?.message ?? `${r.status}`)
    if (my !== gen) return
    // callbacks of a superseded or cancelled session must not touch the current state
    const conv = await Conversation.startSession({
      signedUrl: body.signed_url,
      dynamicVariables: { open_file: active.value?.split('/').pop()?.replace(/\.scad$/, '') ?? 'nothing yet' },
      // the last call's transcript and plan go once the new one is really up; the greeting can
      // arrive before startSession returns, so this can't wait until after it
      onConnect: () => { if (my === gen) { plan.value = null; transcript.value = []; voiceStatus.value = 'listening' } },
      onModeChange: ({ mode }) => { if (my === gen) voiceStatus.value = mode },
      onMessage: m => { if (my === gen) transcript.value = [...transcript.value, { role: m.role, text: m.message }] },
      onError: message => { if (my === gen) voiceError.value = String(message) },
      onDisconnect: () => { if (my === gen) { session = null; voiceStatus.value = 'off' } },
    })
    if (my !== gen) { await conv.endSession().catch(() => {}); return }
    session = conv
    if (voiceStatus.value === 'connecting') voiceStatus.value = 'listening' // unless the greeting already started
    // not from onConnect: it fires before startSession returns, when there's no session to send on
    lastContext = context()
    conv.sendContextualUpdate(lastContext)
  } catch (e) {
    if (my !== gen) return
    session = null
    voiceStatus.value = 'off'
    const msg = (e as Error).message ?? String(e)
    voiceError.value = /permission|NotAllowed/i.test(msg) ? 'Microphone access was blocked. Allow it for this page and try again.' : msg
  }
}

/** Hang up (or stop connecting). With `condense`, turn the conversation into an action plan. */
export async function stopVoice(condense: boolean) {
  gen++
  const s = session
  session = null
  voiceStatus.value = 'off'
  await s?.endSession().catch(() => {})
  // no live call means the transcript is the previous call's, which keeps its own Make plan button
  if (condense && s && transcript.value.some(l => l.role === 'user')) await makePlan()
}

export const CONDENSE = `You turn a spoken CAD brainstorming session into an action plan for a CAD agent that
edits OpenSCAD files. Output Markdown only, in this shape:

## Goal
One or two sentences.

## Decisions
- Each decision the designer agreed to, with its numbers (mm, counts, fasteners, materials).

## Steps
- [ ] Concrete, ordered edits to the model, each small enough to check (name the modules,
      parameters and parts from the source; give values).
- [ ] End with checks to add or run (fit, clearance, printability).

## Open questions
- Anything the conversation left undecided. Omit the section if there are none.

Use only what was actually agreed. When the designer rejected or replaced an idea, keep only
the final choice. Don't invent requirements.`

export async function makePlan() {
  condensing.value = true
  voiceError.value = null
  try {
    const talk = transcript.value.map(l => `${l.role === 'user' ? 'Designer' : 'Partner'}: ${l.text}`).join('\n')
    const text = `${context()}\n\nConversation:\n${talk}\n\nWrite the action plan.`
    const out = await callModel(providerId.value, model(), voiceOptions.value.condensePrompt?.trim() || CONDENSE, [{ role: 'user', text, shown: text }], [], new AbortController().signal, () => {})
    plan.value = out.text.trim() || '(the model returned an empty plan)'
  } catch (e) {
    voiceError.value = `couldn't make the plan: ${(e as Error).message}`
  } finally {
    condensing.value = false
  }
}

/** Hand the reviewed plan to the CAD agent. */
export function runPlan(text: string) {
  plan.value = null
  void send(`Carry out this plan from our brainstorming session. Work through the steps in order, checking the model after each.\n\n${text}`)
}
