// Voice controls for the Agent panel: start/stop an ElevenLabs call and shape the agent.
// When a call ends it condenses into a plan that lands in the chat composer (shared thread).
import { useEffect, useRef, useState } from 'preact/hooks'
import { VOICE } from '../agent/providers'
import {
  CONDENSE, listVoices, plan, setVoiceOptions, startVoice, transcript, voiceOptions, voiceStatus, type VoiceChoice,
} from '../agent/voice'
import { VOICE_AGENT, VOICE_LLMS } from '../agent/voice-agent'
import { keys } from '../agent/chat'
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

export function VoiceSettings({ open }: { open: boolean }) {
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
        <p class="dim small">Voice, model, language, greeting and instructions update your ElevenLabs agent when the next call starts. When the call ends, its plan appears in the composer — edit and Send it to run it in this conversation.</p>
      </div>
    </details>
  )
}
