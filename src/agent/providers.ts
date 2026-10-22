// LLM providers. Shared by the dev servers (which hold the keys) and the chat UI; the table itself
// is providers.json, which the Rust server reads too. Everything except Anthropic speaks the OpenAI
// chat-completions API.
import table from './providers.json'

export type Provider = {
  id: string
  label: string
  kind: 'anthropic' | 'openai' | 'voice'
  /** upstream API root; the proxy maps /llm/<id>/<path> to <base>/<path> */
  base: string
  /** env var the key can also come from */
  env: string
  needsKey: boolean
  defaultModel?: string
  keyUrl?: string
}

export const PROVIDERS = table.llm as Provider[]

/** Voice brainstorming. Not a chat provider: the dev server talks to it, never the /llm proxy. */
export const VOICE = table.voice as Provider

/** Everything a key can be stored for. */
export const KEYED = [...PROVIDERS, VOICE]

export const provider = (id: string) => KEYED.find(p => p.id === id)

export type KeyStatus = { id: string; hasKey: boolean; hint: string; source: 'pasted' | 'env' | null }
