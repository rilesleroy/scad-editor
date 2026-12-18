// Stateless OpenAI Responses API adapter for the GPT-6 family. Chat-completions does not support
// tool-calling reasoning turns for this family; the Responses API does, and can replay opaque
// encrypted reasoning items across turns with store:false. Imports from ./llm are type-only so the
// value dependency stays one-way (llm -> here) and there is no runtime import cycle.
import OpenAI from 'openai'
import type { AssistantMsg, Call, Msg } from './llm'

// --- clearing old tool results (shared with the chat adapter) -------------------------
// Past CLEAR_AT tokens, tool results older than the last KEEP_RESULTS are swapped for a stub. A
// pure function of the history that only grows with it, so earlier requests' prefixes stay stable.
export const CLEAR_AT = 60_000
export const KEEP_RESULTS = 10
const CLEAR_STEP = 10
export const CLEARED = '[cleared to save context: an old tool result; run the tool again if you need it]'

export function clearBefore(history: Msg[]): number {
  let chars = 0
  let results = 0
  for (const m of history) {
    if (m.role === 'user') chars += m.text.length
    else if (m.role === 'assistant') chars += m.text.length + m.calls.reduce((s, c) => s + JSON.stringify(c.input).length, 0)
    else for (const r of m.results) { results++; chars += r.text.length + (r.image ? 6000 : 0) } // ≈1.5k tokens per render
  }
  if (chars / 4 < CLEAR_AT) return 0 // ponytail: 4 chars per token, no tokenizer; it only picks when to start clearing
  return Math.max(0, Math.floor((results - KEEP_RESULTS) / CLEAR_STEP) * CLEAR_STEP)
}

/** GPT-6 family models require the Responses API (chat-completions is unsupported for them). */
export const isResponsesModel = (model: string) => /^gpt-6(?:[.-]|$)/.test(model)

// --- input builder ---------------------------------------------------------------------
/** The SDK decorates finalResponse() with parsed fields that are not wire API fields.
 *  Strip those decorations both before saving and when replaying older saved turns,
 *  without changing opaque reasoning or mutating the conversation. */
function withoutParsed<T extends object>(value: T): T {
  const { parsed: _parsed, parsed_arguments: _arguments, ...wire } = value as T & { parsed?: unknown; parsed_arguments?: unknown }
  return wire as T
}
function replayOutput(output: OpenAI.Responses.ResponseOutputItem[]): OpenAI.Responses.ResponseOutputItem[] {
  return output.map(item => item.type === 'message'
    ? { ...withoutParsed(item), content: item.content.map(withoutParsed) }
    : withoutParsed(item))
}
// Mirrors toOpenAI: system first; assistant turns from THIS provider replay their stored
// response items verbatim (reasoning.encrypted_content included); all other assistant turns are
// rebuilt from text + function calls (plain-string content — assistant messages reject input_text
// parts); tool results are function_call_output items with cleared results stubbed, and render
// images follow as an input_image user message just like the chat adapter.
export function toResponsesInput(history: Msg[], system: string, providerId = 'openai', images = true): OpenAI.Responses.ResponseInput {
  const out: OpenAI.Responses.ResponseInput = [{ role: 'system', content: system }]
  const cut = clearBefore(history)
  let n = 0 // tool results so far
  for (const m of history) {
    if (m.role === 'user') out.push({ role: 'user', content: m.text })
    else if (m.role === 'assistant') {
      // Replay the full output verbatim (incl. encrypted reasoning) only for turns built by the
      // same provider; opaque items from other providers must never be sent to this one.
      if (m.responseOutput?.length && m.provider === providerId) { out.push(...(replayOutput(m.responseOutput) as OpenAI.Responses.ResponseInputItem[])); continue }
      const parts: OpenAI.Responses.ResponseInputItem[] = []
      if (m.text) parts.push({ role: 'assistant', content: m.text })
      else if (!m.calls.length) parts.push({ role: 'assistant', content: '(no reply)' })
      for (const c of m.calls) {
        parts.push({ type: 'function_call', call_id: c.id, name: c.name, arguments: JSON.stringify(c.input) })
      }
      out.push(...parts)
    } else {
      const kept = m.results.filter(() => n++ >= cut)
      for (const r of m.results) {
        if (!kept.includes(r)) { out.push({ type: 'function_call_output', call_id: r.id, output: CLEARED }); continue }
        const note = r.image && !images ? '\n(render image omitted: this model does not accept images)' : ''
        out.push({ type: 'function_call_output', call_id: r.id, output: (r.isError ? `ERROR: ${r.text}` : r.text) + note })
      }
      // function_call_output is text-only by convention here; images follow as a user turn
      const imgs = images ? kept.filter(r => r.image) : []
      if (imgs.length) {
        out.push({
          role: 'user',
          content: [
            { type: 'input_text', text: 'Image(s) returned by the render tool calls above:' },
            ...imgs.map(r => ({ type: 'input_image' as const, image_url: `data:image/png;base64,${r.image}`, detail: 'auto' as const })),
          ],
        })
      }
    }
  }
  return out
}

// --- wire ------------------------------------------------------------------------------

type ResponsesCallParams = OpenAI.Responses.ResponseCreateParamsStreaming

export async function callResponses(providerId: string, model: string, system: string, history: Msg[], tools: { name: string; description: string; schema: Record<string, unknown> }[], signal: AbortSignal, onText: (d: string) => void): Promise<AssistantMsg> {
  const client = new OpenAI({ apiKey: 'added-by-proxy', baseURL: `${location.origin}/llm/${providerId}`, dangerouslyAllowBrowser: true })
  const params: ResponsesCallParams = {
    model,
    input: toResponsesInput(history, system, providerId),
    // OpenAI rejects an empty tools array; flat function schema with strict:false preserves args as-is
    ...(tools.length ? { tools: tools.map(t => ({ type: 'function' as const, name: t.name, description: t.description, parameters: t.schema, strict: false })) } : {}),
    store: false,
    include: ['reasoning.encrypted_content'],
    max_output_tokens: 32000,
    reasoning: { effort: 'high' }, // never 'none'; the whole point is preserving reasoning
    stream: true,
  }
  const stream = client.responses.stream(params, { signal })
  stream.on('response.output_text.delta', (e: OpenAI.Responses.ResponseTextDeltaEvent) => onText(e.delta))
  const response = await stream.finalResponse()
  return responseToAssistant(response, providerId, model)
}

/** Map a Responses API response onto the provider-neutral AssistantMsg contract. */
export function responseToAssistant(response: OpenAI.Responses.Response, providerId: string, model: string): AssistantMsg {
  if (response.status === 'failed') {
    throw new Error(response.error?.message ?? `OpenAI Responses request failed (status: failed)`)
  }
  const calls: Call[] = response.output
    .filter((o): o is OpenAI.Responses.ResponseFunctionToolCallItem => o.type === 'function_call')
    .map((tc, i) => {
      let input: Record<string, unknown>
      try {
        const v = tc.arguments ? JSON.parse(tc.arguments) : {}
        input = v && typeof v === 'object' && !Array.isArray(v) ? v : { __invalid_json: tc.arguments }
      } catch { input = { __invalid_json: tc.arguments } }
      return { id: tc.call_id || tc.id || `call_${Date.now()}_${i}`, name: tc.name, input }
    })
  const text = response.output.flatMap(o =>
    o.type === 'message'
      ? o.content.flatMap(p => (p.type === 'output_text' ? [p.text] : p.type === 'refusal' ? [p.refusal] : []))
      : [],
  ).join('')
  const refusal = response.output.some(o => o.type === 'message' && o.content.some(p => p.type === 'refusal'))
  let stop: string | null
  if (refusal) stop = 'refusal'
  else if (response.status === 'incomplete') stop = response.incomplete_details?.reason === 'content_filter' ? 'content_filter' : 'length'
  else if (response.status === 'cancelled') stop = 'length'
  else stop = calls.length ? 'tool_calls' : 'stop'
  return {
    role: 'assistant',
    text,
    calls,
    stop,
    model: response.model ?? model,
    provider: providerId,
    usage: response.usage ? {
      input: response.usage.input_tokens,
      output: response.usage.output_tokens,
      cacheRead: response.usage.input_tokens_details?.cached_tokens ?? 0,
      cacheWrite: response.usage.input_tokens_details?.cache_write_tokens ?? 0,
    } : undefined,
    // Preserve wire output and opaque reasoning, excluding SDK-only parsed decorations.
    responseOutput: replayOutput(response.output),
  }
}
