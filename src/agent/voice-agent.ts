// The ElevenLabs voice agent used for brainstorming, as the create/update agent API takes it.
// The dev server (Node or Rust) creates it once with the user's key and updates it whenever the
// config changes; the page only ever gets a signed URL. Defaults live in voice-agent.json; the
// Voice area's settings are merged over them per session (applyVoiceSettings).
import config from './voice-agent.json'

export const VOICE_AGENT = config

/** What the Voice area lets the user change. Empty or missing fields keep the defaults. */
export type VoiceSettings = {
  prompt?: string
  firstMessage?: string
  llm?: string
  language?: string
  voiceId?: string
}

/** LLMs ElevenLabs agents can run on (a selection; any supported id may be typed). */
export const VOICE_LLMS = ['claude-sonnet-5-5', 'claude-opus-5-5', 'claude-haiku-4-5', 'gpt-5.4-mini', 'gpt-5.5', 'gemini-3.5-flash']

const ID = /^[\w.@:-]{1,64}$/
const text = (v: unknown, max: number, what: string) => {
  if (v === undefined || v === '') return undefined
  if (typeof v !== 'string' || v.length > max) throw new Error(`voice ${what} must be text under ${max} characters`)
  return v
}
const id = (v: unknown, what: string) => {
  if (v === undefined || v === '') return undefined
  if (typeof v !== 'string' || !ID.test(v)) throw new Error(`invalid voice ${what}: ${String(v).slice(0, 40)}`)
  return v
}

/** The agent config for these settings; throws on malformed input (it comes from the page). */
export function applyVoiceSettings(s: unknown): typeof VOICE_AGENT & { conversation_config: { tts?: { voice_id: string } } } {
  const v = (s && typeof s === 'object' ? s : {}) as Record<string, unknown>
  const out = structuredClone(VOICE_AGENT) as typeof VOICE_AGENT & { conversation_config: { tts?: { voice_id: string } } }
  const a = out.conversation_config.agent
  const prompt = text(v.prompt, 20000, 'prompt'), first = text(v.firstMessage, 500, 'first message')
  const llm = id(v.llm, 'model'), lang = id(v.language, 'language'), voice = id(v.voiceId, 'voice')
  if (first !== undefined) a.first_message = first
  if (lang !== undefined) a.language = lang
  if (prompt !== undefined) a.prompt.prompt = prompt
  if (llm !== undefined) a.prompt.llm = llm
  if (voice !== undefined) out.conversation_config.tts = { voice_id: voice }
  return out
}
