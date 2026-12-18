import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'
import OpenAI from 'openai'
import { EDIT, KEEP_RESULTS, callModel, callOpenAI, type Msg, type ToolSpec } from '../src/agent/llm'
import { callResponses, isResponsesModel, responseToAssistant, toResponsesInput } from '../src/agent/openai-responses'

const user: Msg = { role: 'user', text: 'make it wider', shown: 'make it wider' }
const editTool: ToolSpec = { name: EDIT, description: 'edit', schema: { type: 'object' } }
const never = new AbortController().signal

// ---- Responses API event builders (mock SSE, not chat chunks) ------------------------

const sse = (...chunks: object[]) => () =>
  new Response(
    [...chunks.map(c => `data: ${JSON.stringify(c)}\n\n`), 'data: [DONE]\n\n'].join(''),
    { headers: { 'content-type': 'text/event-stream' } },
  )

const resp = (over: Record<string, unknown> = {}) => ({
  id: 'resp_1',
  object: 'response',
  created_at: 0,
  status: 'completed',
  model: 'gpt-6.1-sol',
  output: [],
  output_text: '',
  incomplete_details: null,
  error: null,
  temperature: null,
  ...over,
})

const created = () => ({ type: 'response.created', sequence_number: 0, response: resp({ status: 'in_progress' }) })
const inProgress = (seq = 1) => ({ type: 'response.in_progress', sequence_number: seq, response: resp({ status: 'in_progress' }) })
const itemAdded = (outputIndex: number, item: object, seq: number) => ({ type: 'response.output_item.added', sequence_number: seq, output_index: outputIndex, item })
const itemDone = (outputIndex: number, item: object, seq: number) => ({ type: 'response.output_item.done', sequence_number: seq, output_index: outputIndex, item })
const textDelta = (outputIndex: number, itemId: string, delta: string, seq: number) => ({
  type: 'response.output_text.delta', sequence_number: seq, output_index: outputIndex, content_index: 0, item_id: itemId, delta, logprobs: [],
})
const completed = ({ status = 'completed', incompleteDetails = null, usage, seq = 99 }: {
  status?: string; incompleteDetails?: unknown; usage?: object; seq?: number
}) => ({
  type: 'response.completed',
  sequence_number: seq,
  // no `output` key: the SDK assembles the final output from the output_item.done events
  response: {
    id: 'resp_1', object: 'response', created_at: 0, status,
    model: 'gpt-6.1-sol', output_text: '', incomplete_details: incompleteDetails, error: null, temperature: null,
    ...(usage ? { usage } : {}),
  },
})

const reasoningItem = (id = 'rsn_1', enc = 'encrypted-blob') => ({
  id, type: 'reasoning', summary: [], content: [{ type: 'reasoning_text', text: 'thinking' }], encrypted_content: enc, status: 'completed',
})
const msgItem = (id = 'msg_1', text = '') => ({
  id, type: 'message', role: 'assistant', status: 'completed', content: [{ type: 'output_text', annotations: [], text }],
})
const fcItem = (callId = 'call_1', name = 'edit_file', args = '{"command":"view","path":"a.scad"}', id = 'fc_1') => ({
  id, type: 'function_call', status: 'completed', name, arguments: args, call_id: callId,
})

const usage = {
  input_tokens: 10, input_tokens_details: { cached_tokens: 4, cache_write_tokens: 0 },
  output_tokens: 5, output_tokens_details: { reasoning_tokens: 2 }, total_tokens: 15,
}

/** A full realistic turn: created/in_progress, item added+done pairs, completed. */
const fullTurn = (items: object[], over: { status?: string; incompleteDetails?: unknown } = {}) => {
  const evs: object[] = [created(), inProgress()]
  let seq = 2
  items.forEach((item, i) => {
    evs.push(itemAdded(i, { ...item, status: 'in_progress' }, seq++))
    evs.push(itemDone(i, item, seq++))
  })
  evs.push(completed({ usage, ...over, seq }))
  return evs
}

const fakeResp = (over: Record<string, unknown>) => ({
  id: 'resp_1', object: 'response', created_at: 0, status: 'completed', model: 'gpt-6.1-sol',
  output: [], output_text: '', incomplete_details: null, error: null, ...over,
} as unknown as OpenAI.Responses.Response)

describe('GPT-6 model routing', () => {
  test('the GPT-6 family goes through the Responses API', () => {
    expect(isResponsesModel('gpt-6.1-sol')).toBe(true)
    expect(isResponsesModel('gpt-6-astra')).toBe(true)
    expect(isResponsesModel('gpt-6')).toBe(true)
    expect(isResponsesModel('gpt-6x')).toBe(false)
    expect(isResponsesModel('gpt-5.2')).toBe(false)
    expect(isResponsesModel('claude-sonnet-5')).toBe(false)
  })
})

describe('toResponsesInput', () => {
  const full: Msg[] = [
    user,
    { role: 'assistant', text: 'Looking.', calls: [{ id: 't1', name: 'edit_file', input: { command: 'view', path: 'a.scad' } }, { id: 't2', name: 'render', input: {} }], stop: 'tool_use', model: 'm' },
    { role: 'tool', results: [{ id: 't1', name: 'edit_file', text: '1\tcube(1);' }, { id: 't2', name: 'render', text: 'views: iso', image: 'AAAA' }] },
    { role: 'user', text: 'and taller', shown: 'and taller' },
  ]

  test('system first, assistant calls as function_call, results as function_call_output', () => {
    const out = toResponsesInput(full, 'SYS') as any[]
    expect(out[0]).toEqual({ role: 'system', content: 'SYS' })
    expect(out[1]).toEqual({ role: 'user', content: 'make it wider' })
    expect(out[2]).toEqual({ role: 'assistant', content: 'Looking.' })
    expect(out[3]).toEqual({ type: 'function_call', call_id: 't1', name: 'edit_file', arguments: '{"command":"view","path":"a.scad"}' })
    expect(out[4]).toEqual({ type: 'function_call', call_id: 't2', name: 'render', arguments: '{}' })
    expect(out[5]).toEqual({ type: 'function_call_output', call_id: 't1', output: '1\tcube(1);' })
    expect(out[6]).toEqual({ type: 'function_call_output', call_id: 't2', output: 'views: iso' })
    expect(out[7].content[1]).toMatchObject({ type: 'input_image', image_url: 'data:image/png;base64,AAAA', detail: 'auto' })
    expect(out[8]).toEqual({ role: 'user', content: 'and taller' })
  })

  test('render images follow in a user message, and are noted (not sent) when images=false', () => {
    const noImg = toResponsesInput(full, 'S', '', false) as any[]
    expect(noImg.some(m => m.content?.some?.((p: any) => p.type === 'input_image'))).toBe(false)
    expect(noImg[6].output).toContain('image omitted')
  })

  test('empty assistant turns stay valid with a (no reply) placeholder', () => {
    const out = toResponsesInput([user, { role: 'assistant', text: '', calls: [], stop: 'content_filter', model: 'm' }], 'S') as any[]
    expect(out[2]).toEqual({ role: 'assistant', content: '(no reply)' })
  })

  test('OpenAI Responses-built turns replay their output verbatim (incl. encrypted reasoning)', () => {
    const prior: Msg = { role: 'assistant', text: '', calls: [], stop: 'tool_calls', model: 'gpt-6.1-sol', provider: 'openai', responseOutput: [reasoningItem(), msgItem('msg_1', 'ok'), fcItem()] as unknown as OpenAI.Responses.ResponseOutputItem[] }
    const out = toResponsesInput([user, prior, { role: 'tool', results: [{ id: 'call_1', name: 'edit_file', text: 'ok' }] }], 'S') as any[]
    expect(out[2]).toMatchObject({ id: 'rsn_1', type: 'reasoning', encrypted_content: 'encrypted-blob' })
    expect(out[3]).toMatchObject({ id: 'msg_1', type: 'message' })
    expect(out[4]).toMatchObject({ id: 'fc_1', type: 'function_call', call_id: 'call_1' })
    expect(out[5]).toEqual({ type: 'function_call_output', call_id: 'call_1', output: 'ok' })
  })

  test('opaque responseOutput from another provider is never replayed; rebuilt as plain text', () => {
    const foreign: Msg = { role: 'assistant', text: 'hello there', calls: [], stop: 'stop', model: 'gpt-6.1-sol', provider: 'gemini', responseOutput: [reasoningItem()] as unknown as OpenAI.Responses.ResponseOutputItem[] }
    const out = toResponsesInput([user, foreign], 'S') as any[]
    expect(out[2]).toEqual({ role: 'assistant', content: 'hello there' })
    expect(out.some(m => m.type === 'reasoning')).toBe(false)
  })

  test('responseOutput replays only when the message provider matches the current provider', () => {
    const prior: Msg = { role: 'assistant', text: '', calls: [], stop: 'tool_calls', model: 'gpt-6.1-sol', provider: 'openai', responseOutput: [reasoningItem(), msgItem('msg_2', 'ok')] as unknown as OpenAI.Responses.ResponseOutputItem[] }
    // matching provider (explicit) replays the opaque items verbatim
    expect(toResponsesInput([user, prior], 'S', 'openai') as any[]).toHaveLength(4)
    // different provider must rebuild instead of replaying opaque items
    const out = toResponsesInput([user, prior], 'S', 'xai') as any[]
    expect(out).toHaveLength(3)
    expect(out[2]).toEqual({ role: 'assistant', content: '(no reply)' })
  })

  test('SDK parsed metadata never enters saved or replayed wire items', () => {
    const decorated = [
      reasoningItem(),
      { ...fcItem(), parsed_arguments: { command: 'view', path: 'a.scad' } },
      { ...msgItem('m1', 'ok'), content: [{ type: 'output_text', text: 'ok', annotations: [], parsed: null }] },
    ]
    const turn = responseToAssistant(fakeResp({ output: decorated }), 'openai', 'gpt-6.1-sol')
    const saved = turn.responseOutput as any[]
    expect(saved.find(i => i.type === 'function_call')).not.toHaveProperty('parsed_arguments')
    expect(saved.find(i => i.type === 'message').content[0]).not.toHaveProperty('parsed')
    // Existing sessions may already contain decorated items: clean on replay too.
    const prior: Msg = { ...turn, responseOutput: decorated as unknown as OpenAI.Responses.ResponseOutputItem[] }
    const before = JSON.stringify(prior)
    const out = toResponsesInput([user, prior], 'SYS') as any[]
    expect(out.find(i => i.type === 'function_call')).not.toHaveProperty('parsed_arguments')
    expect(out.find(i => i.type === 'message').content[0]).not.toHaveProperty('parsed')
    expect(out.find(i => i.type === 'reasoning').encrypted_content).toBe('encrypted-blob')
    expect(JSON.stringify(prior)).toBe(before)
  })

  test('old tool results are stubbed past the clear cut (shared policy with chat)', () => {
    const long = (n: number): Msg[] => Array.from({ length: n }, (_, i): Msg[] => [
      { role: 'assistant', text: '', calls: [{ id: `c${i}`, name: 'render', input: {} }], stop: 'tool_use', model: 'm' },
      { role: 'tool', results: [{ id: `c${i}`, name: 'render', text: `r${i} ${'x'.repeat(30_000)}` }] },
    ]).flat()
    const inp = toResponsesInput(long(25), 'S') as any[]
    const results = inp.filter(m => m.type === 'function_call_output')
    expect(results.slice(0, 10).every(r => r.output.startsWith('[cleared'))).toBe(true)
    expect(results[10].output).toMatch(/^r10 /)
    expect(KEEP_RESULTS).toBe(10)
  })
})

describe('responseToAssistant status mapping', () => {
  test('completed without calls stops cleanly; with calls it is a tool turn', () => {
    expect(responseToAssistant(fakeResp({ output: [msgItem('m1', 'hi')] }), 'openai', 'gpt-6.1-sol')).toMatchObject({ stop: 'stop', text: 'hi', calls: [] })
    const withCall = responseToAssistant(fakeResp({ output: [msgItem('m1', 'hi'), fcItem()] }), 'openai', 'gpt-6.1-sol')
    expect(withCall.stop).toBe('tool_calls')
    expect(withCall.calls).toEqual([{ id: 'call_1', name: 'edit_file', input: { command: 'view', path: 'a.scad' } }])
  })

  test('incomplete max_output_tokens maps to the length stop; content_filter maps to content_filter', () => {
    const cut = responseToAssistant(fakeResp({ status: 'incomplete', incomplete_details: { reason: 'max_output_tokens' }, output: [msgItem('m1', 'hi')] }), 'openai', 'gpt-6.1-sol')
    expect(cut.stop).toBe('length')
    const filtered = responseToAssistant(fakeResp({ status: 'incomplete', incomplete_details: { reason: 'content_filter' }, output: [msgItem('m1', 'hi')] }), 'openai', 'gpt-6.1-sol')
    expect(filtered.stop).toBe('content_filter')
  })

  test('a refusal item maps to the refusal stop and carries its text', () => {
    const refusalItem = { id: 'm1', type: 'message', role: 'assistant', status: 'completed', content: [{ type: 'refusal', refusal: 'I cannot do that.' }] }
    const turn = responseToAssistant(fakeResp({ output: [refusalItem] }), 'openai', 'gpt-6.1-sol')
    expect(turn.stop).toBe('refusal')
    expect(turn.text).toBe('I cannot do that.')
    expect(turn.calls).toEqual([])
  })

  test('cancelled maps to the length stop; failed throws the provider error', () => {
    expect(responseToAssistant(fakeResp({ status: 'cancelled', output: [] }), 'openai', 'gpt-6.1-sol').stop).toBe('length')
    expect(() => responseToAssistant(fakeResp({ status: 'failed', error: { code: null, message: 'upstream boom', param: null } }), 'openai', 'gpt-6.1-sol')).toThrow('upstream boom')
  })

  test('malformed or non-object arguments become the __invalid_json sentinel', () => {
    const bad = responseToAssistant(fakeResp({ output: [fcItem('c1', 'render', 'not json')] }), 'openai', 'gpt-6.1-sol')
    expect(bad.calls[0].input).toEqual({ __invalid_json: 'not json' })
    const arr = responseToAssistant(fakeResp({ output: [fcItem('c2', 'render', '[1,2]')] }), 'openai', 'gpt-6.1-sol')
    expect(arr.calls[0].input).toEqual({ __invalid_json: '[1,2]' })
  })

  test('usage maps to the shared contract and output is preserved verbatim', () => {
    const turn = responseToAssistant(fakeResp({ output: [reasoningItem(), msgItem('m1', 'hi')], usage }), 'openai', 'gpt-6.1-sol')
    expect(turn.usage).toEqual({ input: 10, output: 5, cacheRead: 4, cacheWrite: 0 })
    expect(turn.responseOutput).toHaveLength(2)
    expect((turn.responseOutput![0] as any).encrypted_content).toBe('encrypted-blob')
  })
})

describe('callResponses requests', () => {
  let bodies: any[]
  let urls: string[]
  let replies: (() => Response)[]
  const bad = () => new Response(JSON.stringify({ error: { message: 'bad request' } }), { status: 400, headers: { 'content-type': 'application/json' } })

  beforeEach(() => {
    bodies = []
    urls = []
    replies = []
    vi.stubGlobal('location', { origin: 'http://localhost:5173' })
    vi.stubGlobal('fetch', async (url: unknown, init: RequestInit) => {
      urls.push(String(url))
      bodies.push(JSON.parse(String(init.body)))
      return (replies.shift() ?? bad)()
    })
  })
  afterEach(() => { vi.unstubAllGlobals() })

  test('GPT-6 hits POST /llm/openai/responses with tools, store:false and encrypted reasoning include', async () => {
    replies.push(sse(...fullTurn([msgItem('m1', 'hi')])))
    const turn = await callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [editTool], never, () => {})
    expect(urls[0]).toBe('http://localhost:5173/llm/openai/responses')
    const b = bodies[0]
    expect(b.model).toBe('gpt-6.1-sol')
    expect(b.stream).toBe(true)
    expect(b.store).toBe(false)
    expect(b.include).toEqual(['reasoning.encrypted_content'])
    expect(b.reasoning).toEqual({ effort: 'high' })
    expect(b.max_output_tokens).toBe(32000)
    expect(b.tools).toEqual([{ type: 'function', name: 'edit_file', description: 'edit', parameters: { type: 'object' }, strict: false }])
    expect(b.input[0]).toEqual({ role: 'system', content: 'SYS' })
    expect(b.messages).toBeUndefined()
    expect(turn.stop).toBe('stop')
    expect(turn.text).toBe('hi')
  })

  test('two-turn reasoning/function replay: prior output items are resent verbatim with matching output ids', async () => {
    replies.push(sse(...fullTurn([reasoningItem(), msgItem('m1', 'checking'), fcItem('call_1', 'edit_file', '{"command":"view","path":"a.scad"}')])))
    const first = await callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [editTool], never, () => {})
    expect(first.stop).toBe('tool_calls')
    expect(first.calls).toEqual([{ id: 'call_1', name: 'edit_file', input: { command: 'view', path: 'a.scad' } }])
    expect(first.responseOutput).toHaveLength(3)

    const history: Msg[] = [
      user,
      first,
      { role: 'tool', results: [{ id: 'call_1', name: 'edit_file', text: 'ok' }] },
      { role: 'user', text: 'continue', shown: 'continue' },
    ]
    replies.push(sse(...fullTurn([msgItem('m2', 'done')])))
    await callResponses('openai', 'gpt-6.1-sol', 'SYS', history, [editTool], never, () => {})
    const input = bodies[1].input as any[]
    expect(input[0]).toEqual({ role: 'system', content: 'SYS' })
    expect(input[1]).toEqual({ role: 'user', content: 'make it wider' })
    expect(input[2]).toMatchObject({ id: 'rsn_1', type: 'reasoning', encrypted_content: 'encrypted-blob' })
    expect(input[3]).toMatchObject({ id: 'm1', type: 'message' })
    expect(input[4]).toMatchObject({ type: 'function_call', call_id: 'call_1', name: 'edit_file' })
    expect(input[5]).toEqual({ type: 'function_call_output', call_id: 'call_1', output: 'ok' })
    expect(input[6]).toEqual({ role: 'user', content: 'continue' })
  })

  test('legacy assistant turns are sent as plain-string content (never input_text)', async () => {
    const legacy: Msg[] = [user, { role: 'assistant', text: 'hello', calls: [], stop: 'stop', model: 'm' }]
    replies.push(sse(...fullTurn([msgItem('m1', 'hi')])))
    await callResponses('openai', 'gpt-6.1-sol', 'SYS', legacy, [], never, () => {})
    const input = bodies[0].input as any[]
    expect(input[1]).toEqual({ role: 'user', content: 'make it wider' })
    expect(input[2]).toEqual({ role: 'assistant', content: 'hello' })
    expect(input[2].content).not.toBeInstanceOf(Array)
    expect(JSON.stringify(bodies[0])).not.toContain('input_text')
  })

  test('empty assistant turns send a plain "(no reply)" placeholder', async () => {
    const empty: Msg[] = [user, { role: 'assistant', text: '', calls: [], stop: 'content_filter', model: 'm' }]
    replies.push(sse(...fullTurn([msgItem('m1', 'ok')])))
    await callResponses('openai', 'gpt-6.1-sol', 'SYS', empty, [], never, () => {})
    expect((bodies[0].input as any[])[2]).toEqual({ role: 'assistant', content: '(no reply)' })
  })

  test('a foreign provider responseOutput is not replayed in the request body', async () => {
    const foreign: Msg = { role: 'assistant', text: 'hi from gemini', calls: [], stop: 'stop', model: 'gpt-6.1-sol', provider: 'gemini', responseOutput: [reasoningItem()] as unknown as OpenAI.Responses.ResponseOutputItem[] }
    replies.push(sse(...fullTurn([msgItem('m1', 'done')])))
    await callResponses('openai', 'gpt-6.1-sol', 'SYS', [user, foreign], [], never, () => {})
    const input = bodies[0].input as any[]
    expect(input[2]).toEqual({ role: 'assistant', content: 'hi from gemini' })
    expect(input.some(m => m.type === 'reasoning')).toBe(false)
  })

  test('text deltas stream live; the assembled turn text matches the final output', async () => {
    const evs: object[] = [created(), inProgress()]
    let seq = 2
    evs.push(itemAdded(0, { ...msgItem('m1'), status: 'in_progress' }, seq++))
    evs.push(textDelta(0, 'm1', 'Hello', seq++))
    evs.push(textDelta(0, 'm1', ' ', seq++))
    evs.push(textDelta(0, 'm1', 'world', seq++))
    evs.push(itemDone(0, msgItem('m1', 'Hello world'), seq++))
    evs.push(completed({ seq }))
    replies.push(sse(...evs))
    const seen: string[] = []
    const turn = await callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [], never, d => { seen.push(d) })
    expect(seen).toEqual(['Hello', ' ', 'world'])
    expect(turn.text).toBe('Hello world')
  })

  test('a failed response rejects; a mid-stream error event rejects without a retry', async () => {
    replies.push(sse(created(), inProgress(), { type: 'response.failed', sequence_number: 5, response: resp({ status: 'failed', error: { code: null, message: 'model exploded', param: null } }) }))
    await expect(callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [], never, () => {})).rejects.toThrow('model exploded')
    expect(bodies).toHaveLength(1)

    replies.push(sse(created(), inProgress(), { type: 'error', sequence_number: 5, code: 'server_error', message: 'stream broke', param: null }))
    await expect(callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [], never, () => {})).rejects.toThrow()
    expect(bodies).toHaveLength(2)
  })

  test('aborting the signal rejects the call', async () => {
    const aborted = new AbortController()
    aborted.abort()
    await expect(callResponses('openai', 'gpt-6.1-sol', 'SYS', [user], [], aborted.signal, () => {})).rejects.toThrow()
  })

  test('GPT-6 input keeps images and results; non-GPT-6 models stay on chat completions', async () => {
    const withImage: Msg[] = [
      user,
      { role: 'assistant', text: '', calls: [{ id: 't1', name: 'render', input: {} }], stop: 'tool_use', model: 'm' },
      { role: 'tool', results: [{ id: 't1', name: 'render', text: 'views', image: 'AAAA' }] },
    ]
    replies.push(sse(...fullTurn([msgItem('m1', 'ok')])))
    await callResponses('openai', 'gpt-6.1-sol', 'SYS', withImage, [], never, () => {})
    const inp = bodies[0].input as any[]
    expect(inp.some(m => m.content?.some?.((p: any) => p.type === 'input_image'))).toBe(true)

    // chat path unchanged for non-GPT-6 OpenAI models
    replies.push(sse({ id: 'c', object: 'chat.completion.chunk', created: 0, model: 'gpt-5.2', choices: [{ index: 0, delta: { role: 'assistant', content: 'hi' }, finish_reason: null }] }, { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'gpt-5.2', choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] }, { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'gpt-5.2', choices: [], usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 } }))
    await callOpenAI('openai', 'gpt-5.2', 'SYS', [user], [], never, () => {})
    expect(urls[1]).toBe('http://localhost:5173/llm/openai/chat/completions')
    expect(bodies[1].messages).toBeDefined()
    expect(bodies[1].input).toBeUndefined()
    expect(bodies[1].store).toBeUndefined()
  })
})

describe('callModel routing', () => {
  let bodies: any[]
  let urls: string[]
  let replies: (() => Response)[]
  beforeEach(() => {
    bodies = []
    urls = []
    replies = []
    vi.stubGlobal('location', { origin: 'http://localhost:5173' })
    vi.stubGlobal('fetch', async (url: unknown, init: RequestInit) => {
      urls.push(String(url))
      bodies.push(JSON.parse(String(init.body)))
      return (replies.shift() ?? (() => new Response(JSON.stringify({ error: { message: 'bad request' } }), { status: 400, headers: { 'content-type': 'application/json' } })))()
    })
  })
  afterEach(() => { vi.unstubAllGlobals() })

  test('openai + GPT-6 routes to Responses; other providers/models stay on chat', async () => {
    replies.push(sse(...fullTurn([msgItem('m1', 'hi')])))
    await callModel('openai', 'gpt-6.1-sol', 'SYS', [user], [], never, () => {})
    expect(urls[0]).toBe('http://localhost:5173/llm/openai/responses')
    expect(bodies[0].input).toBeDefined()

    const chatOk = () => sse({ id: 'c', object: 'chat.completion.chunk', created: 0, model: 'm', choices: [{ index: 0, delta: { role: 'assistant', content: 'hi' }, finish_reason: null }] }, { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'm', choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] }, { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'm', choices: [], usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 } })
    replies.push(chatOk())
    await callModel('openai', 'gpt-5.2', 'SYS', [user], [], never, () => {})
    expect(urls[1]).toContain('/chat/completions')
    replies.push(chatOk())
    await callModel('xai', 'gpt-6.1-sol', 'SYS', [user], [], never, () => {}) // GPT-6 name but not the openai provider
    expect(urls[2]).toContain('/chat/completions')
    replies.push(chatOk())
    await callModel('deepseek', 'deepseek-chat', 'SYS', [user], [], never, () => {})
    expect(urls[3]).toContain('/chat/completions')
  })

  test('GPT-6 requests carry no per-call extras and never set reasoning effort to none', async () => {
    const h: Msg[] = [
      user,
      { role: 'assistant', text: '', calls: [{ id: 't1', name: 'edit_file', input: {}, extra: { index: 0 } }], stop: 'tool_calls', model: 'g', provider: 'gemini' },
      { role: 'tool', results: [{ id: 't1', name: 'edit_file', text: 'ok' }] },
    ]
    replies.push(sse(...fullTurn([msgItem('m1', 'hi')])))
    await callModel('openai', 'gpt-6.1-sol', 'SYS', h, [], never, () => {})
    const input = bodies[0].input as any[]
    expect(input[2]).toEqual({ type: 'function_call', call_id: 't1', name: 'edit_file', arguments: '{}' })
    expect(input[3]).toEqual({ type: 'function_call_output', call_id: 't1', output: 'ok' })
    expect(bodies[0].reasoning.effort).not.toBe('none')
  })
})
