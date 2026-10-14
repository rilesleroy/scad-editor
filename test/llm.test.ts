import { describe, expect, test } from 'vitest'
import { toAnthropic, toOpenAI, type Msg } from '../src/agent/llm'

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
