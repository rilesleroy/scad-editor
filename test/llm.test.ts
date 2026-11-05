import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'
import { EDIT, KEEP_RESULTS, callClaude, callOpenAI, clearBefore, listModels, tally, toAnthropic, toOpenAI, type Msg, type ToolSpec } from '../src/agent/llm'

const history: Msg[] = [
  { role: 'user', text: 'make it wider\n\n[IDE · open file: a.scad]', shown: 'make it wider' },
  { role: 'assistant', text: 'Looking.', calls: [{ id: 't1', name: 'edit_file', input: { command: 'view', path: 'a.scad' } }, { id: 't2', name: 'render', input: {} }], stop: 'tool_use', model: 'm' },
  { role: 'tool', results: [{ id: 't1', name: 'edit_file', text: '1\tcube(1);' }, { id: 't2', name: 'render', text: 'views: iso', image: 'AAAA' }] },
  { role: 'user', text: 'and taller', shown: 'and taller' },
]

describe('Claude format', () => {
  test('maps the edit tool name, carries images, merges consecutive user turns', () => {
    const out = toAnthropic(history)
    expect(out.map(m => m.role)).toEqual(['user', 'assistant', 'user'])
    const assistant = out[1].content as any[]
    expect(assistant[1]).toMatchObject({ type: 'tool_use', id: 't1', name: 'str_replace_based_edit_tool' })
    const user = out[2].content as any[]
    expect(user.map(b => b.type)).toEqual(['tool_result', 'tool_result', 'text'])
    expect(user[1].content[1]).toMatchObject({ type: 'image', source: { data: 'AAAA' } })
  })
  test('replays Claude’s own blocks verbatim (thinking must not change)', () => {
    const raw = [{ type: 'thinking', thinking: '', signature: 'sig' }, { type: 'text', text: 'hi' }]
    const out = toAnthropic([{ role: 'user', text: 'x', shown: 'x' }, { role: 'assistant', text: 'hi', calls: [], stop: 'end_turn', model: 'm', raw }])
    expect(out[1].content).toBe(raw)
  })
})

describe('OpenAI format', () => {
  test('system first, tool calls as JSON, images follow the tool messages', () => {
    const out = toOpenAI(history, 'SYS') as any[]
    expect(out.map(m => m.role)).toEqual(['system', 'user', 'assistant', 'tool', 'tool', 'user', 'user'])
    expect(out[2].tool_calls[0]).toMatchObject({ id: 't1', function: { name: 'edit_file', arguments: '{"command":"view","path":"a.scad"}' } })
    expect(out[5].content[1]).toMatchObject({ type: 'image_url', image_url: { url: 'data:image/png;base64,AAAA' } })
  })
})

describe('clearing old tool results', () => {
  // n render calls, each with a big result and an image
  const long = (n: number, size = 30_000): Msg[] => Array.from({ length: n }, (_, i): Msg[] => [
    { role: 'assistant', text: '', calls: [{ id: `c${i}`, name: 'render', input: {} }], stop: 'tool_use', model: 'm' },
    { role: 'tool', results: [{ id: `c${i}`, name: 'render', text: `r${i} ${'x'.repeat(size)}`, image: 'AAAA' }] },
  ]).flat()

  test('nothing is cleared below the threshold', () => {
    expect(clearBefore(long(30, 100))).toBe(0)
    expect((toOpenAI(long(30, 100), 'S') as any[]).filter(m => m.role === 'tool').every(m => m.content.startsWith('r'))).toBe(true)
  })

  test('past it, all but the last results are stubbed, the cut moving in steps', () => {
    expect(clearBefore(long(25))).toBe(10)
    expect(clearBefore(long(29))).toBe(10) // same cut, so the same cached prefix
    expect(clearBefore(long(30))).toBe(20)
    const tools = (toOpenAI(long(25), 'S') as any[]).filter(m => m.role === 'tool')
    expect(tools.slice(0, 10).every(m => m.content.startsWith('[cleared'))).toBe(true)
    expect(tools[10].content).toMatch(/^r10 /)
    // images only for the results still shown
    expect((toOpenAI(long(25), 'S') as any[]).filter(m => Array.isArray(m.content))).toHaveLength(15)
  })
})

describe('provider switches', () => {
  const h: Msg[] = [
    { role: 'user', text: 'x', shown: 'x' },
    { role: 'assistant', text: '', calls: [{ id: 'functions.edit_file:0', name: 'render', input: {}, extra: { extra_content: { google: { thought_signature: 'sig' } } } }], stop: 'tool_calls', model: 'g', provider: 'gemini' },
    { role: 'tool', results: [{ id: 'functions.edit_file:0', name: 'render', text: 'ok', image: 'AAAA' }] },
    { role: 'assistant', text: '', calls: [], stop: 'content_filter', model: 'g', provider: 'gemini' },
  ]
  test('ids are rewritten per provider, consistently for call and result', () => {
    const a = toAnthropic(h) as any[]
    expect(a[1].content[0].id).toBe('functions_edit_file_0')
    expect(a[2].content[0].tool_use_id).toBe('functions_edit_file_0')
    const m = toOpenAI(h, 'S', 'mistral') as any[]
    expect(m[2].tool_calls[0].id).toMatch(/^[a-zA-Z0-9]{9}$/)
    expect(m[3].tool_call_id).toBe(m[2].tool_calls[0].id)
  })
  test('per-call extras go back only to the provider that sent them', () => {
    expect((toOpenAI(h, 'S', 'gemini') as any[])[2].tool_calls[0].extra_content).toEqual({ google: { thought_signature: 'sig' } })
    expect((toOpenAI(h, 'S', 'openai') as any[])[2].tool_calls[0].extra_content).toBeUndefined()
  })
  test('text-only models get a note instead of image parts; empty turns get content', () => {
    const o = toOpenAI(h, 'S', 'deepseek', false) as any[]
    expect(o.some(m => Array.isArray(m.content))).toBe(false)
    expect(o[3].content).toContain('image omitted')
    expect(o[o.length - 1]).toMatchObject({ role: 'assistant', content: '(no reply)' })
  })
})

describe('requests', () => {
  // the request bodies the SDKs send; each reply is a 400 unless the test queues a stream
  let bodies: any[]
  let replies: (() => Response)[]
  const bad = () => new Response(JSON.stringify({ error: { message: 'bad request' } }), { status: 400, headers: { 'content-type': 'application/json' } })
  const sse = (...chunks: object[]) => () => new Response([...chunks.map(c => `data: ${JSON.stringify(c)}\n\n`), 'data: [DONE]\n\n'].join(''), { headers: { 'content-type': 'text/event-stream' } })
  const chunk = (delta: object, finish: string | null = null) => ({ id: 'c', object: 'chat.completion.chunk', created: 0, model: 'm', choices: [{ index: 0, delta, finish_reason: finish }] })
  const ok = sse(chunk({ role: 'assistant', content: 'hi' }), chunk({}, 'stop'), { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'm', choices: [], usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 } })
  const editTool: ToolSpec = { name: EDIT, description: 'edit', schema: { type: 'object' } }
  const user: Msg = { role: 'user', text: 'x', shown: 'x' }
  const never = new AbortController().signal
  beforeEach(() => {
    bodies = []
    replies = []
    vi.stubGlobal('location', { origin: 'http://localhost:5173' })
    vi.stubGlobal('fetch', async (_url: unknown, init: RequestInit) => {
      bodies.push(JSON.parse(String(init.body)))
      return (replies.shift() ?? bad)()
    })
  })
  afterEach(() => { vi.unstubAllGlobals() })

  test('a call without tools sends no tools (OpenAI 400s on []; Claude must not get the file viewer)', async () => {
    await expect(callOpenAI('openai', 'm-notools', 'S', [user], [], never, () => {})).rejects.toThrow()
    expect(bodies[0]).not.toHaveProperty('tools')
    await expect(callClaude('claude-x', 'S', [user], [], never, () => {})).rejects.toThrow()
    expect(bodies[1]).not.toHaveProperty('tools')
    await expect(callClaude('claude-x', 'S', [user], [editTool], never, () => {})).rejects.toThrow()
    expect(bodies[2].tools).toEqual([{ type: 'text_editor_20250728', name: 'str_replace_based_edit_tool' }])
  })

  test('Claude clears old tool results server-side, keeping the client history whole', async () => {
    await expect(callClaude('claude-opus-5-5', 'S', [user], [editTool], never, () => {})).rejects.toThrow()
    expect(bodies[0].context_management.edits[0]).toMatchObject({ type: 'clear_tool_uses_20250919', keep: { type: 'tool_uses', value: KEEP_RESULTS } })
    expect(bodies[0].fallbacks).toBe('default')
  })

  test("xAI's reasoning tokens (only in total_tokens) count as output", async () => {
    replies.push(sse(chunk({ role: 'assistant', content: 'hi' }), chunk({}, 'stop'), { id: 'c', object: 'chat.completion.chunk', created: 0, model: 'grok-4.7', choices: [], usage: { prompt_tokens: 1307, completion_tokens: 5, total_tokens: 1343, prompt_tokens_details: { cached_tokens: 1152 } } }))
    expect((await callOpenAI('xai', 'grok-4.7', 'S', [user], [], never, () => {})).usage).toEqual({ input: 1307, output: 36, cacheRead: 1152 })
  })

  test('asks for usage on the stream where the provider needs asking', async () => {
    replies.push(ok)
    const turn = await callOpenAI('openai', 'm-usage', 'S', [user], [editTool], never, () => {})
    expect(bodies[0].stream_options).toEqual({ include_usage: true })
    expect(turn.usage).toMatchObject({ input: 5, output: 2 })
    await expect(callOpenAI('mistral', 'm-usage', 'S', [user], [], never, () => {})).rejects.toThrow()
    expect(bodies[1]).not.toHaveProperty('stream_options')
  })

  const withImage = history.slice(0, 3)
  const sentImage = (b: any) => JSON.stringify(b.messages).includes('image_url')

  test('a 400 that dropping images does not fix keeps images and reports the first error', async () => {
    await expect(callOpenAI('openai', 'm-ctx', 'S', withImage, [], never, () => {})).rejects.toThrow('bad request')
    expect(bodies.map(sentImage)).toEqual([true, false])
    await expect(callOpenAI('openai', 'm-ctx', 'S', withImage, [], never, () => {})).rejects.toThrow()
    expect(sentImage(bodies[2])).toBe(true)
  })

  test('a model that only works without images gets none from then on', async () => {
    replies.push(bad, ok, ok)
    await callOpenAI('openai', 'm-text', 'S', withImage, [], never, () => {})
    await callOpenAI('openai', 'm-text', 'S', withImage, [], never, () => {})
    expect(bodies.map(sentImage)).toEqual([true, false, false])
  })
})

test("Grok's model list keeps chat models and drops its image and video generators", async () => {
  const ids = ['grok-4.7', 'grok-4.20-0309-reasoning', 'grok-imagine-image', 'grok-imagine-video-1.5', 'grok-imagine-image-quality']
  vi.stubGlobal('fetch', vi.fn(async () => new Response(JSON.stringify({ data: ids.map(id => ({ id })) }))))
  try {
    expect((await listModels('xai')).sort()).toEqual(['grok-4.20-0309-reasoning', 'grok-4.7'])
  } finally { vi.unstubAllGlobals() }
})

test('Grok turns are priced: cached prompt tokens at the cache rate, and double rates from 200k prompt tokens', () => {
  const turn = (model: string, input: number, cacheRead: number, output: number): Msg =>
    ({ role: 'assistant', text: '', calls: [], stop: 'stop', model, provider: 'xai', usage: { input, output, cacheRead } })
  // 6000 fresh × $2 + 4000 cached × $0.50 + 1000 out × $6, per million
  expect(tally([turn('grok-4.7', 10_000, 4000, 1000)])).toMatchObject({ dollars: 0.02, priced: true, input: 10_000, cached: 4000, output: 1000 })
  expect(tally([turn('grok-4.20-0309-reasoning', 250_000, 0, 1000)]).dollars).toBeCloseTo((250_000 * 2.5 + 1000 * 5) / 1e6, 12)
  expect(tally([turn('grok-code-fast-1', 100_000, 0, 0)]).dollars).toBeCloseTo(0.1, 12) // an alias of grok-build-0.1
  expect(tally([turn('grok-9', 1000, 0, 10)]).priced).toBe(false)
})
