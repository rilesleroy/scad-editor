// LLM providers. Shared by the dev-server proxy (which holds the keys) and the chat UI.
// Everything except Anthropic speaks the OpenAI chat-completions API.

export type Provider = {
  id: string
  label: string
  kind: 'anthropic' | 'openai'
  /** upstream API root; the proxy maps /llm/<id>/<path> to <base>/<path> */
  base: string
  /** env var the key can also come from */
  env: string
  needsKey: boolean
  defaultModel?: string
  keyUrl?: string
}

export const PROVIDERS: Provider[] = [
  { id: 'anthropic', label: 'Claude (Anthropic)', kind: 'anthropic', base: 'https://api.anthropic.com', env: 'ANTHROPIC_API_KEY', needsKey: true, defaultModel: 'claude-opus-5-5', keyUrl: 'https://console.anthropic.com/settings/keys' },
  { id: 'openai', label: 'OpenAI', kind: 'openai', base: 'https://api.openai.com/v1', env: 'OPENAI_API_KEY', needsKey: true, keyUrl: 'https://platform.openai.com/api-keys' },
  { id: 'xai', label: 'Grok (xAI)', kind: 'openai', base: 'https://api.x.ai/v1', env: 'XAI_API_KEY', needsKey: true, keyUrl: 'https://console.x.ai' },
  { id: 'gemini', label: 'Gemini (Google)', kind: 'openai', base: 'https://generativelanguage.googleapis.com/v1beta/openai', env: 'GEMINI_API_KEY', needsKey: true, keyUrl: 'https://aistudio.google.com/apikey' },
  { id: 'openrouter', label: 'OpenRouter', kind: 'openai', base: 'https://openrouter.ai/api/v1', env: 'OPENROUTER_API_KEY', needsKey: true, keyUrl: 'https://openrouter.ai/keys' },
  { id: 'deepseek', label: 'DeepSeek', kind: 'openai', base: 'https://api.deepseek.com/v1', env: 'DEEPSEEK_API_KEY', needsKey: true, defaultModel: 'deepseek-chat', keyUrl: 'https://platform.deepseek.com/api_keys' },
  { id: 'mistral', label: 'Mistral', kind: 'openai', base: 'https://api.mistral.ai/v1', env: 'MISTRAL_API_KEY', needsKey: true, defaultModel: 'mistral-large-latest', keyUrl: 'https://console.mistral.ai/api-keys' },
  { id: 'groq', label: 'Groq', kind: 'openai', base: 'https://api.groq.com/openai/v1', env: 'GROQ_API_KEY', needsKey: true, keyUrl: 'https://console.groq.com/keys' },
  { id: 'ollama', label: 'Ollama (local)', kind: 'openai', base: 'http://127.0.0.1:11434/v1', env: 'OLLAMA_API_KEY', needsKey: false },
]

export const provider = (id: string) => PROVIDERS.find(p => p.id === id)

export type KeyStatus = { id: string; hasKey: boolean; hint: string; source: 'pasted' | 'env' | null }
