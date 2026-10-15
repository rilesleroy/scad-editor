// Provider-neutral conversation history and the two wire formats it is sent in.
// Requests go to the dev server's /llm/<provider> proxy, which adds the API key.
import Anthropic from '@anthropic-ai/sdk'
import OpenAI from 'openai'
import { provider } from './providers'

export const EDIT = 'edit_file'
export type ToolSpec = { name: string; description: string; schema: Record<string, unknown> }

/** `extra`: provider fields that must be echoed back, e.g. Gemini's per-call thought signature */
export type Call = { id: string; name: string; input: Record<string, unknown>; extra?: Record<string, unknown> }
export type Result = { id: string; name: string; text: string; image?: string; isError?: boolean }
/** Claude: `input` excludes cache reads and writes. OpenAI-style: `input` includes cached tokens. */
export type Usage = { input: number; output: number; cacheRead: number; cacheWrite?: number }
export type AssistantMsg = {
  role: 'assistant'
  text: string
  calls: Call[]
  stop: string | null
  model: string
  /** provider that produced this turn; per-call extras only go back to it */
  provider?: string
  usage?: Usage
  /** Claude's own content blocks (incl. thinking), echoed back verbatim on the next Claude request */
  raw?: unknown[]
}
export type Msg =
  | { role: 'user'; text: string; shown: string }
  | AssistantMsg
  | { role: 'tool'; results: Result[] }

const CLAUDE_EDIT = 'str_replace_based_edit_tool'

// Tool-call ids must survive a provider switch: Anthropic wants ^[a-zA-Z0-9_-]+$, Mistral exactly
// 9 alphanumerics. Valid ids pass through unchanged, so calls and results keep matching.
const claudeId = (id: string) => id.replace(/[^a-zA-Z0-9_-]/g, '_')
const mistralId = (id: string) => {
  if (/^[a-zA-Z0-9]{9}$/.test(id)) return id
  let h = 0
  for (const ch of id) h = (Math.imul(h, 31) + ch.charCodeAt(0)) >>> 0
  return h.toString(36).padStart(9, '0').slice(-9) // ponytail: 32-bit hash; collisions within one chat are negligible
}

// --- Claude ----------------------------------------------------------------------

type AParam = Anthropic.Beta.BetaMessageParam
type ABlock = Anthropic.Beta.BetaContentBlockParam

export function toAnthropic(history: Msg[]): AParam[] {
  const out: AParam[] = []
  // consecutive same-role turns (tool results, then a new user message) merge into one
  const push = (role: AParam['role'], content: ABlock[]) => {
    const last = out[out.length - 1]
    if (last?.role === role) last.content = [...(last.content as ABlock[]), ...content]
    else out.push({ role, content })
  }
  for (const m of history) {
    if (m.role === 'user') push('user', [{ type: 'text', text: m.text }])
    else if (m.role === 'assistant') {
      const content = (m.raw as ABlock[] | undefined) ?? [
        ...(m.text ? [{ type: 'text' as const, text: m.text }] : []),
        ...m.calls.map(c => ({ type: 'tool_use' as const, id: claudeId(c.id), name: c.name === EDIT ? CLAUDE_EDIT : c.name, input: c.input })),
      ]
      push('assistant', content.length ? content : [{ type: 'text', text: '(no reply)' }])
    } else {
      push('user', m.results.map(r => ({
        type: 'tool_result' as const,
        tool_use_id: claudeId(r.id),
        ...(r.isError ? { is_error: true } : {}),
        content: r.image
          ? [{ type: 'text' as const, text: r.text }, { type: 'image' as const, source: { type: 'base64' as const, media_type: 'image/png' as const, data: r.image } }]
          : r.text,
      })))
    }
  }
  return out
}

// effort and server-side refusal fallback are only accepted by some models
const EFFORT = /^claude-(opus-5|opus-4-[5-8]|sonnet-5|sonnet-4-6|fable-5|mythos-5)/
const FALLBACK = new Set(['claude-fable-5-1', 'claude-opus-5-5', 'claude-opus-5', 'claude-sonnet-5-5'])

export async function callClaude(model: string, system: string, history: Msg[], tools: ToolSpec[], signal: AbortSignal, onText: (d: string) => void): Promise<AssistantMsg> {
  const client = new Anthropic({ apiKey: 'added-by-proxy', baseURL: `${location.origin}/llm/anthropic`, dangerouslyAllowBrowser: true })
  const params = {
    model,
    max_tokens: 32000,
    system: [{ type: 'text', text: system }],
    tools: [
      { type: 'text_editor_20250728', name: CLAUDE_EDIT },
      ...tools.filter(t => t.name !== EDIT).map(t => ({ name: t.name, description: t.description, input_schema: t.schema })),
    ],
    messages: toAnthropic(history),
    cache_control: { type: 'ephemeral' }, // caches the system prompt, tools and history prefix
    ...(EFFORT.test(model) ? { output_config: { effort: 'high' } } : {}),
    ...(FALLBACK.has(model) ? { betas: ['server-side-fallback-2026-07-01'], fallbacks: 'default' } : {}),
  } as unknown as Anthropic.Beta.MessageCreateParamsStreaming
  const stream = client.beta.messages.stream(params, { signal })
  stream.on('text', d => onText(d))
  const msg = await stream.finalMessage()
  // After a server-side fallback, the declined model's thinking and tool calls before the last
  // `fallback` block aren't part of the turn: don't run or echo them (text stays for the reader).
  // The fallback markers go too; echoing them is optional and 400s without the fallback beta.
  const blocks = msg.content as Array<(typeof msg.content)[number] | { type: 'fallback' }>
  const cut = blocks.findLastIndex(b => b.type === 'fallback')
  const content = msg.content.filter((b, i) => (b.type as string) !== 'fallback' && (i > cut || b.type === 'text'))
  return {
    role: 'assistant',
    text: content.flatMap(b => (b.type === 'text' ? [b.text] : [])).join(''),
    calls: content.flatMap(b => (b.type === 'tool_use' ? [{ id: b.id, name: b.name === CLAUDE_EDIT ? EDIT : b.name, input: b.input as Record<string, unknown> }] : [])),
    stop: msg.stop_reason,
    model: msg.model,
    provider: 'anthropic',
    usage: { input: msg.usage.input_tokens, output: msg.usage.output_tokens, cacheRead: msg.usage.cache_read_input_tokens ?? 0, cacheWrite: msg.usage.cache_creation_input_tokens ?? 0 },
    raw: content,
  }
}

// --- OpenAI-compatible -----------------------------------------------------------

type OMsg = OpenAI.Chat.ChatCompletionMessageParam

export function toOpenAI(history: Msg[], system: string, providerId = '', images = true): OMsg[] {
  const fixId = providerId === 'mistral' ? mistralId : (id: string) => id
  const out: OMsg[] = [{ role: 'system', content: system }]
  for (const m of history) {
    if (m.role === 'user') out.push({ role: 'user', content: m.text })
    else if (m.role === 'assistant') {
      out.push({
        role: 'assistant',
        // a turn with neither text nor calls (a refusal, a filtered reply) still needs content
        content: m.text || (m.calls.length ? null : '(no reply)'),
        ...(m.calls.length ? {
          tool_calls: m.calls.map(c => ({
            ...(m.provider === providerId ? c.extra : {}),
            id: fixId(c.id), type: 'function' as const, function: { name: c.name, arguments: JSON.stringify(c.input) },
          })),
        } : {}),
      } as OMsg)
    } else {
      for (const r of m.results) {
        const note = r.image && !images ? '\n(render image omitted: this model does not accept images)' : ''
        out.push({ role: 'tool', tool_call_id: fixId(r.id), content: (r.isError ? `ERROR: ${r.text}` : r.text) + note })
      }
      // chat-completions tool messages are text-only, so images follow as a user turn
      const imgs = images ? m.results.filter(r => r.image) : []
      if (imgs.length) {
        out.push({ role: 'user', content: [
          { type: 'text', text: 'Image(s) returned by the render tool calls above:' },
          ...imgs.map(r => ({ type: 'image_url' as const, image_url: { url: `data:image/png;base64,${r.image}` } })),
        ] })
      }
    }
  }
  return out
}

/** provider/model pairs that rejected an image; later requests leave images out */
const noVision = new Set<string>()

export async function callOpenAI(providerId: string, model: string, system: string, history: Msg[], tools: ToolSpec[], signal: AbortSignal, onText: (d: string) => void): Promise<AssistantMsg> {
  const client = new OpenAI({ apiKey: 'added-by-proxy', baseURL: `${location.origin}/llm/${providerId}`, dangerouslyAllowBrowser: true })
  const run = (images: boolean) => {
    const stream = client.chat.completions.stream({
      model,
      messages: toOpenAI(history, system, providerId, images),
      tools: tools.map(t => ({ type: 'function' as const, function: { name: t.name, description: t.description, parameters: t.schema } })),
    }, { signal })
    stream.on('content', d => onText(d))
    return stream.finalChatCompletion()
  }
  const key = `${providerId}/${model}`
  const hasImages = history.some(m => m.role === 'tool' && m.results.some(r => r.image))
  let done: Awaited<ReturnType<typeof run>>
  try {
    done = await run(hasImages && !noVision.has(key))
  } catch (e) {
    // text-only models reject image parts; retry once without them and remember
    if (!(hasImages && !noVision.has(key) && e instanceof OpenAI.APIError && (e.status === 400 || e.status === 422))) throw e
    noVision.add(key)
    done = await run(false)
  }
  const choice = done.choices[0]
  const calls = (choice?.message.tool_calls ?? []).flatMap((tc, i) => {
    if (tc.type !== 'function') return []
    const { id, type: _type, function: fn, index: _index, ...extra } = tc as typeof tc & { index?: number }
    let input: Record<string, unknown>
    try {
      const v = fn.arguments ? JSON.parse(fn.arguments) : {}
      input = v && typeof v === 'object' && !Array.isArray(v) ? v : { __invalid_json: fn.arguments }
    } catch { input = { __invalid_json: fn.arguments } }
    return [{ id: id || `call_${Date.now()}_${i}`, name: fn.name, input, ...(Object.keys(extra).length ? { extra } : {}) }]
  })
  return {
    role: 'assistant',
    text: choice?.message.content ?? '',
    calls,
    stop: choice?.finish_reason ?? null,
    model: done.model ?? model,
    provider: providerId,
    usage: done.usage ? { input: done.usage.prompt_tokens, output: done.usage.completion_tokens, cacheRead: done.usage.prompt_tokens_details?.cached_tokens ?? 0 } : undefined,
  }
}

export function callModel(providerId: string, model: string, system: string, history: Msg[], tools: ToolSpec[], signal: AbortSignal, onText: (d: string) => void) {
  return provider(providerId)?.kind === 'anthropic'
    ? callClaude(model, system, history, tools, signal, onText)
    : callOpenAI(providerId, model, system, history, tools, signal, onText)
}

/** Model ids the provider offers, newest first where the API says. */
export async function listModels(providerId: string): Promise<string[]> {
  const p = provider(providerId)
  if (!p) return []
  const r = await fetch(p.kind === 'anthropic' ? '/llm/anthropic/v1/models?limit=100' : `/llm/${providerId}/models`, {
    headers: p.kind === 'anthropic' ? { 'anthropic-version': '2023-06-01' } : {},
  })
  if (!r.ok) throw new Error((await r.json().catch(() => null))?.error?.message ?? `${r.status} ${r.statusText}`)
  const data: { id: string; created?: number }[] = (await r.json()).data ?? []
  const chat = data.filter(m => !/embed|tts|whisper|dall-e|moderation|transcribe|audio|realtime|image|search|davinci|babbage|sora|rerank/i.test(m.id))
  return (p.kind === 'anthropic' ? chat : chat.sort((a, b) => (b.created ?? 0) - (a.created ?? 0) || a.id.localeCompare(b.id))).map(m => m.id)
}

// --- usage ---------------------------------------------------------------------------

// $ per million tokens: [model id prefix, input, output, cache read]; cache writes bill 1.25× input (5-minute TTL).
// ponytail: Claude only, rates from Anthropic's model docs as of 2026-10; other models show tokens without a cost.
const PRICES: [string, number, number, number][] = [
  ['claude-fable-5-1', 10, 50, 0.25],
  ['claude-fable-5', 10, 50, 1],
  ['claude-opus-5-5', 4, 20, 0.2],
  ['claude-sonnet-5-5', 2, 10, 0.2],
]

/** Total input tokens of one turn, whatever the provider's convention. */
export const inputTokens = (m: AssistantMsg) =>
  !m.usage ? 0 : m.provider === 'anthropic' ? m.usage.input + m.usage.cacheRead + (m.usage.cacheWrite ?? 0) : m.usage.input

/** Tokens over a conversation, and its cost when every turn's model has a known price. */
export function tally(history: Msg[]) {
  const t = { input: 0, cached: 0, output: 0, dollars: 0, priced: true }
  for (const m of history) {
    if (m.role !== 'assistant') continue
    if (!m.usage) { t.priced = false; continue } // e.g. a provider that streams without usage
    const u = m.usage
    t.input += inputTokens(m)
    t.cached += u.cacheRead
    t.output += u.output
    const p = m.provider === 'anthropic' ? PRICES.find(([id]) => m.model.startsWith(id)) : undefined
    if (p) t.dollars += (u.input * p[1] + (u.cacheWrite ?? 0) * p[1] * 1.25 + u.cacheRead * p[3] + u.output * p[2]) / 1e6
    else t.priced = false
  }
  return t
}
