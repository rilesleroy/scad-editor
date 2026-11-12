import { beforeEach, expect, test, vi } from 'vitest'

// The harness against a scripted model: scopes, empty groups, truncated/refused turns, failure
// isolation and the worker cost knobs.
type ScriptFn = (call: number, history: unknown[], signal: AbortSignal) => unknown

const h = vi.hoisted(() => {
  const owners: (string | null)[] = []
  return {
    scoped: { value: [] as string[] },
    calls: [] as { system: string; history: unknown[]; tools: string[] }[],
    owners,
    runTool: vi.fn(async (_name: string, _input: Record<string, unknown>) => ({ text: 'ok' })),
    setReportOwner: vi.fn((id: string | null) => { owners.push(id) }),
    script: null as null | ScriptFn,
  }
})

vi.mock('../src/ui/store', () => ({ scopedFiles: h.scoped }))
vi.mock('../src/agent/providers', () => ({ provider: () => ({ id: 'test', defaultModel: 'test-model' }) }))
vi.mock('../src/agent/llm', () => ({
  EDIT: 'edit_file',
  callModel: vi.fn(async (_p: string, _m: string, system: string, history: unknown[], tools: { name: string }[], signal: AbortSignal) => {
    const call = h.calls.length
    h.calls.push({ system, history: [...history], tools: tools.map(t => t.name) })
    if (!h.script) throw new Error('the test did not set h.script')
    return h.script(call, history, signal)
  }),
}))
vi.mock('../src/agent/tools', () => ({
  TOOLS: ['edit_file', 'grep', 'render', 'inspect', 'status', 'export_project', 'bom', 'board_info', 'schematic_info', 'simulate']
    .map(name => ({ name, description: '', schema: {} })),
  runTool: h.runTool,
  setReportOwner: h.setReportOwner,
}))

import { delegate, inScope, scopePath, subAgents } from '../src/agent/harness'

type ToolMsg = { role: 'tool'; results: { id: string; name: string; text: string; isError?: boolean }[] }
const toolMsg = (history: unknown[]): ToolMsg | undefined =>
  [...history].reverse().find((m): m is ToolMsg => !!m && typeof m === 'object' && (m as { role?: string }).role === 'tool')

const assistant = (text: string, calls: unknown[] = [], stop = 'end_turn') =>
  ({ role: 'assistant', text, calls, stop, model: 'test-model' })

beforeEach(() => {
  h.scoped.value = []
  h.calls.length = 0
  h.owners.length = 0
  h.runTool.mockClear()
  h.setReportOwner.mockClear()
  h.script = null
  subAgents.value = []
})

test('model paths are normalized; a .. segment or absolute path is rejected', () => {
  expect(scopePath('chair/../desk.scad')).toBeNull()
  expect(scopePath('/etc/passwd')).toBeNull()
  expect(scopePath('..')).toBeNull()
  expect(scopePath('./chair//seat.scad')).toBe('chair/seat.scad')
  expect(inScope('./chair/seat.scad', ['chair'])).toBe(true)
  expect(inScope('chair/seat.scad', ['chair/seat.scad'])).toBe(true)
  expect(inScope('chair/../desk.scad', ['chair/seat.scad'])).toBe(false)
  expect(inScope('chair/seat.scad', [])).toBe(false) // empty scope is read-only, never unrestricted
})

test('an edit that escapes the assigned folder with .. is blocked before runTool', async () => {
  h.scoped.value = ['chair/seat.scad']
  let n = 0
  h.script = () => {
    n++
    return n === 1
      ? assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'create', path: 'chair/../desk.scad', file_text: 'cube(1);' } }], 'tool_use')
      : assistant('done')
  }
  await delegate('edit the seat', 1)
  expect(h.runTool).not.toHaveBeenCalled()
  expect(toolMsg(h.calls[1].history)?.results[0].text).toContain('outside this agent')
})

test('empty groups are skipped: fewer files than agents means fewer sub-agents', async () => {
  h.scoped.value = ['a/a.scad', 'b/b.scad']
  h.script = () => assistant('ok')
  const out = await delegate('do both', 4)
  expect(out).toContain('Delegated to 2 agents')
  expect(subAgents.value.map(a => a.label)).toEqual(['#1', '#2'])
  expect(h.calls).toHaveLength(2)
  for (const c of h.calls) {
    const files = c.system.split('# Your files')[1].split('# Rules')[0].trim()
    expect(files).toMatch(/^- [ab]\/[ab]\.scad$/m)
    expect(files.match(/\.scad/g)).toHaveLength(1)
  }
})

test('a deliberate empty scope runs read-only and cannot edit', async () => {
  h.scoped.value = ['a/a.scad'] // the project has files, but the explicit empty scope wins
  let n = 0
  h.script = () => {
    n++
    return n === 1
      ? assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'create', path: 'a/a.scad', file_text: 'cube(1);' } }], 'tool_use')
      : assistant('here is the plan')
  }
  const out = await delegate('plan the changes', 2, [])
  expect(subAgents.value).toHaveLength(1)
  expect(h.calls[0].system).toContain('read-only delegation')
  expect(h.runTool).not.toHaveBeenCalled()
  expect(toolMsg(h.calls[1].history)?.results[0].text).toContain('outside this agent')
  expect(out).toContain('here is the plan')
})

test('a truncated reply does not run its tool calls (no half-file create)', async () => {
  h.scoped.value = ['chair/seat.scad']
  let n = 0
  h.script = () => {
    n++
    return n === 1
      ? assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'create', path: 'chair/seat.scad', file_text: 'module sea' } }], 'max_tokens')
      : assistant('finished it')
  }
  const out = await delegate('make it', 1)
  expect(h.runTool).not.toHaveBeenCalled()
  const result = toolMsg(h.calls[1].history)?.results[0]
  expect(result?.isError).toBe(true)
  expect(result?.text).toContain('cut off')
  expect(out).toContain('finished it')
})

test('calls whose arguments are not valid JSON are not run either', async () => {
  h.scoped.value = ['chair/seat.scad']
  let n = 0
  h.script = () => {
    n++
    return n === 1
      ? assistant('', [{ id: 'c1', name: 'edit_file', input: { __invalid_json: '{"command":"create"' } }], 'tool_use')
      : assistant('retried')
  }
  await delegate('make it', 1)
  expect(h.runTool).not.toHaveBeenCalled()
  expect(toolMsg(h.calls[1].history)?.results[0].text).toContain('valid JSON')
})

test('a refusal ends the worker without running its calls', async () => {
  h.scoped.value = ['chair/seat.scad']
  h.script = () => assistant('I cannot help with that', [{ id: 'c1', name: 'edit_file', input: { command: 'create', path: 'chair/seat.scad', file_text: 'x' } }], 'refusal')
  const out = await delegate('do something bad', 1)
  expect(h.runTool).not.toHaveBeenCalled()
  expect(out).toContain('declined')
})

test('the first failure aborts the rest and every chip still ends done', async () => {
  h.scoped.value = ['a.scad', 'b.scad', 'c.scad']
  h.script = (call, _history, signal) => {
    if (call === 0) return Promise.reject(new Error('429 Too Many Requests'))
    return new Promise((_, reject) => {
      if (signal.aborted) reject(new Error('aborted'))
      signal.addEventListener('abort', () => reject(new Error('aborted')), { once: true })
    })
  }
  const out = await delegate('work', 3)
  expect(out).toContain('429 Too Many Requests')
  expect(out).toContain('stopped after the first failure')
  expect(subAgents.value).toHaveLength(3)
  expect(subAgents.value.every(a => a.phase === 'done')).toBe(true)
})

test('the report owner is set around each tool call and cleared after it', async () => {
  h.scoped.value = ['a.scad']
  let n = 0
  h.script = () => {
    n++
    return n === 1 ? assistant('', [{ id: 'c1', name: 'grep', input: { pattern: 'x' } }], 'tool_use') : assistant('done')
  }
  await delegate('x', 1)
  expect(h.owners[0]).toBe('#1')
  expect(h.owners.slice(1).every(o => o === null)).toBe(true)
})

test('workers get a short dedicated prompt and the trimmed tool subset', async () => {
  h.scoped.value = ['chair/seat.scad']
  h.script = () => assistant('ok')
  await delegate('polish the lid', 1)
  expect([...h.calls[0].tools].sort()).toEqual(['board_info', 'edit_file', 'grep', 'schematic_info'])
  expect(h.calls[0].system).toContain('# Task\npolish the lid')
  expect(h.calls[0].system).toContain('# Your files')
  expect(h.calls[0].system).not.toContain('# Language') // not the full systemPrompt()
})

test('a worker stops after 8 steps', async () => {
  h.scoped.value = ['a.scad']
  h.script = () => assistant('', [{ id: 'c', name: 'grep', input: { pattern: 'x' } }], 'tool_use')
  await delegate('loop', 1)
  expect(h.calls).toHaveLength(8)
})

test('the step budget is shared across the whole delegation', async () => {
  h.scoped.value = ['a.scad', 'b.scad', 'c.scad', 'd.scad']
  h.script = () => assistant('', [{ id: 'c', name: 'grep', input: { pattern: 'x' } }], 'tool_use')
  await delegate('loop everywhere', 4)
  expect(h.calls.length).toBeLessThanOrEqual(24)
  expect(h.calls.length).toBe(24)
})
