// Voice area: brainstorm out loud with the ElevenLabs agent, then turn the call into a plan for
// the CAD agent. Its settings (voice, model, prompt, what context to share) shape the agent.
import { useEffect, useRef, useState } from 'preact/hooks'
import { running } from '../agent/chat'
import { VOICE } from '../agent/providers'
import {
  CONDENSE, condensing, listVoices, makePlan, plan, refreshVoiceContext, runPlan, setVoiceOptions, startVoice, stopVoice,
  transcript, voiceError, voiceOptions, voiceStatus, type VoiceChoice,
} from '../agent/voice'
import { VOICE_AGENT, VOICE_LLMS } from '../agent/voice-agent'
import { findAreas, toggleArea } from './areas'
import { KeyPanel } from './chat'
import { keys } from '../agent/chat'
import { result } from './store'
import { track } from './usage'

const DEFAULTS = VOICE_AGENT.conversation_config.agent
const LANGUAGES: [string, string][] = [['en', 'English'], ['es', 'Spanish'], ['fr', 'French'], ['de', 'German'], ['it', 'Italian'], ['pt', 'Portuguese'], ['nl', 'Dutch'], ['pl', 'Polish'], ['ja', 'Japanese'], ['zh', 'Chinese'], ['ko', 'Korean'], ['hi', 'Hindi']]

/** Start a call; a new one replaces the last one's transcript and unsaved plan. */
export function startCall() {
  if ((plan.value !== null || transcript.value.some(l => l.role === 'user')) &&
    !confirm('Start a new call? The last conversation and its plan will be discarded.')) return
  track('voice:call')
  void startVoice()
}

/** Header controls: the call button and its state. */
export function VoiceHeader() {
  const status = voiceStatus.value
  return status === 'off'
    ? <button class="primary" onClick={startCall} title="talk it through with the voice agent">● Start call</button>
    : (
      <>
        <span class={`voice-dot ${status}`} aria-hidden="true" />
        <span class="small">{status === 'connecting' ? 'connecting…' : status === 'speaking' ? 'partner speaking' : 'listening'}</span>
        <button onClick={() => stopVoice(true)} disabled={status === 'connecting'}>End & make plan</button>
        <button onClick={() => stopVoice(false)}>Cancel</button>
      </>
    )
}

export function VoiceArea() {
  const status = voiceStatus.value
  const lines = transcript.value
  const draft = plan.value
  const box = useRef<HTMLDivElement>(null)
  useEffect(() => { box.current?.scrollTo(0, box.current.scrollHeight) }, [lines.length])
  // keep the agent's picture of the model current while talking (edits re-evaluate often)
  const r = result.value
  useEffect(() => {
    if (status === 'off') return
    const t = setTimeout(refreshVoiceContext, 2000)
    return () => clearTimeout(t)
  }, [r, status])
  const hasKey = keys.value.find(k => k.id === VOICE.id)?.hasKey
  const keyProblem = /api key|401|403|unauthori/i.test(voiceError.value ?? '')
  const idle = status === 'off' && !lines.length && draft === null && !condensing.value
  return (
    <div class="voice-area">
      {(!hasKey || keyProblem) && <KeyPanel p={VOICE} rejected={keyProblem && !!hasKey} />}
      {voiceError.value && <div class="chat-note bad">{voiceError.value}</div>}
      {lines.length > 0 && draft === null && (
        <div class="voice-lines" ref={box} aria-live="polite">
          {lines.map((l, i) => <div key={i} class={`voice-line ${l.role}`}><b>{l.role === 'user' ? 'you' : 'partner'}</b> {l.text}</div>)}
        </div>
      )}
      {condensing.value && <div class="chat-note dim">condensing the conversation into a plan…</div>}
      {status === 'off' && !condensing.value && draft === null && lines.some(l => l.role === 'user') && (
        <div class="voice-head"><span class="grow dim">conversation ended</span>
          <button onClick={() => void makePlan()}>Make plan</button>
          <button onClick={() => { transcript.value = []; voiceError.value = null }}>Discard</button>
        </div>
      )}
      {draft !== null && <PlanEditor initial={draft} />}
      {idle && <p class="dim small">Talk through a change out loud. When you end the call, your chat model turns the conversation into a plan you can edit and hand to the CAD agent.</p>}
      <VoiceSettings open={idle} />
    </div>
  )
}

function PlanEditor({ initial }: { initial: string }) {
  const [text, setText] = useState(initial)
  const run = () => {
    if (!findAreas('chat').length) toggleArea('chat') // show the agent working on it
    runPlan(text)
    transcript.value = []
  }
  return (
    <div class="plan">
      <div class="voice-head"><b>Action plan</b><span class="grow dim">edit it, then run it</span></div>
      <textarea value={text} aria-label="action plan" onInput={e => setText((e.target as HTMLTextAreaElement).value)} />
      <div class="voice-head">
        <button class="primary" disabled={running.value || !text.trim()} onClick={run}>Run plan</button>
        <button onClick={() => { plan.value = null }} title="back to the transcript">Back</button>
        <span class="grow" />
        <button onClick={() => { plan.value = null; transcript.value = [] }}>Discard</button>
      </div>
    </div>
  )
}

function VoiceSettings({ open }: { open: boolean }) {
  const o = voiceOptions.value
  const [voices, setVoices] = useState<VoiceChoice[] | null>(null)
  const [voicesError, setVoicesError] = useState<string | null>(null)
  const audio = useRef<HTMLAudioElement | null>(null)
  const loadVoices = () => { setVoicesError(null); listVoices().then(setVoices, e => setVoicesError((e as Error).message)) }
  const hasKey = keys.value.find(k => k.id === VOICE.id)?.hasKey
  useEffect(() => { if (hasKey && !voices) loadVoices() }, [hasKey])
  const chosen = voices?.find(v => v.id === o.voiceId)
  const preview = () => {
    if (!chosen?.preview) return
    audio.current?.pause()
    audio.current = new Audio(chosen.preview)
    void audio.current.play()
  }
  const busy = voiceStatus.value !== 'off'
  const field = (k: 'prompt' | 'firstMessage', v: string) => setVoiceOptions({ [k]: v })
  return (
    <details class="voice-settings" open={open}>
      <summary>Voice agent settings</summary>
      {busy && <p class="dim small">Changes apply to the next call.</p>}
      <div class="props">
        <label>voice
          <select aria-label="voice" value={o.voiceId ?? ''} onChange={e => setVoiceOptions({ voiceId: (e.target as HTMLSelectElement).value || undefined })}>
            <option value="">ElevenLabs default</option>
            {voices?.map(v => <option key={v.id} value={v.id}>{v.name}{v.labels?.accent ? ` · ${v.labels.accent}` : ''}{v.labels?.gender ? ` · ${v.labels.gender}` : ''}{v.category && v.category !== 'premade' ? ` (${v.category})` : ''}</option>)}
          </select>
          {chosen?.preview && <button onClick={preview} title="hear a sample" aria-label="preview voice">▶</button>}
          <button class="link" onClick={loadVoices}>refresh</button>
        </label>
        {voicesError && <div class="bad small">couldn't list voices: {voicesError}</div>}
        <label>model
          <input list="voice-llms" aria-label="voice agent model" placeholder={DEFAULTS.prompt.llm} value={o.llm ?? ''}
            onChange={e => setVoiceOptions({ llm: (e.target as HTMLInputElement).value.trim() || undefined })} />
          <datalist id="voice-llms">{VOICE_LLMS.map(m => <option key={m} value={m} />)}</datalist>
        </label>
        <label>language
          <select aria-label="language" value={o.language ?? DEFAULTS.language} onChange={e => { const v = (e.target as HTMLSelectElement).value; setVoiceOptions({ language: v === DEFAULTS.language ? undefined : v }) }}>
            {LANGUAGES.map(([c, l]) => <option key={c} value={c}>{l}</option>)}
          </select>
        </label>
        <label class="stack">greeting <span class="dim small">({'{{open_file}}'} becomes the open file's name)</span>
          <input aria-label="greeting" placeholder={DEFAULTS.first_message} value={o.firstMessage ?? ''} onChange={e => field('firstMessage', (e.target as HTMLInputElement).value)} />
        </label>
        <label class="stack">
          <span>personality and instructions {o.prompt && <button class="link" onClick={() => setVoiceOptions({ prompt: undefined })}>reset to default</button>}</span>
          <textarea aria-label="voice agent prompt" rows={8} value={o.prompt ?? DEFAULTS.prompt.prompt}
            onChange={e => { const v = (e.target as HTMLTextAreaElement).value; setVoiceOptions({ prompt: v === DEFAULTS.prompt.prompt ? undefined : v }) }} />
        </label>
        <div class="dim">share with the agent</div>
        <label class="check-label"><input type="checkbox" checked={o.shareSource} onChange={e => setVoiceOptions({ shareSource: (e.target as HTMLInputElement).checked })} /> the open file's source</label>
        <label class="check-label"><input type="checkbox" checked={o.shareEval} onChange={e => setVoiceOptions({ shareEval: (e.target as HTMLInputElement).checked })} /> its evaluation (errors, part sizes, checks)</label>
        <label class="stack">
          <span>how calls become plans {o.condensePrompt && <button class="link" onClick={() => setVoiceOptions({ condensePrompt: undefined })}>reset to default</button>}</span>
          <textarea aria-label="plan prompt" rows={6} value={o.condensePrompt ?? CONDENSE}
            onChange={e => { const v = (e.target as HTMLTextAreaElement).value; setVoiceOptions({ condensePrompt: v === CONDENSE ? undefined : v }) }} />
        </label>
        <p class="dim small">Voice, model, language, greeting and instructions update your ElevenLabs agent when the next call starts. The plan is written by your chat model (Chat area).</p>
      </div>
    </details>
  )
}
