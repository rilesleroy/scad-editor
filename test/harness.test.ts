import { beforeEach, expect, test, vi } from 'vitest'
import type { Project } from '../src/ui/manifest'

// The harness against a scripted model: scopes, empty groups, truncated/refused turns, failure
// isolation and the worker cost knobs.
type ScriptFn = (call: number, history: unknown[], signal: AbortSignal) => unknown

const h = vi.hoisted(() => {
  const owners: (string | null)[] = []
  return {
    scoped: { value: [] as string[] },
    project: { value: null as Project | null },
    calls: [] as { system: string; history: unknown[]; tools: string[] }[],
    owners,
    runTool: vi.fn(async (_name: string, _input: Record<string, unknown>) => ({ text: 'ok' })),
    setReportOwner: vi.fn((id: string | null) => { owners.push(id) }),
    script: null as null | ScriptFn,
  }
})

vi.mock('../src/ui/store', () => ({ scopedFiles: h.scoped, project: h.project }))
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

import { delegate, inScope, planDelegation, scopePath, subAgents } from '../src/agent/harness'

type ToolMsg = { role: 'tool'; results: { id: string; name: string; text: string; isError?: boolean }[] }
const toolMsg = (history: unknown[]): ToolMsg | undefined =>
  [...history].reverse().find((m): m is ToolMsg => !!m && typeof m === 'object' && (m as { role?: string }).role === 'tool')

const assistant = (text: string, calls: unknown[] = [], stop = 'end_turn') =>
  ({ role: 'assistant', text, calls, stop, model: 'test-model' })

beforeEach(() => {
  h.scoped.value = []
  h.project.value = null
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

const chair = { dir: 'chair', name: 'Chair', description: 'a chair', models: ['chair/seat', 'chair/back'], lib: ['chair/lib'] } as Project

test('planDelegation with assignments: per-worker task, canonical disjoint files, new files allowed', () => {
  h.scoped.value = ['chair/seat/seat.scad', 'chair/back/back.scad', 'chair/lib/shapes.scad']
  const plan = planDelegation('build the chair', 2, undefined, [
    { task: 'make the seat', scope: ['chair/seat/seat.scad'] },
    { task: 'make the back', scope: ['chair/back/', 'chair/new.scad'] },
  ])
  expect(plan).toEqual([
    { task: 'make the seat', files: ['chair/seat/seat.scad'] },
    { task: 'make the back', files: ['chair/back/back.scad', 'chair/new.scad'] },
  ])
})

test('planDelegation without assignments preserves the legacy split', () => {
  h.scoped.value = ['a.scad', 'b.scad']
  const plan = planDelegation('do both', 2)
  expect(plan.map(p => p.task)).toEqual(['do both', 'do both'])
  expect(plan.map(p => [...p.files].sort())).toEqual([['a.scad'], ['b.scad']])
})

test('planDelegation rejects overlapping files across assignments', () => {
  h.scoped.value = ['chair/seat/seat.scad']
  expect(() => planDelegation('t', 1, undefined, [
    { task: 'a', scope: ['chair/seat/seat.scad'] },
    { task: 'b', scope: ['chair/seat/seat.scad'] },
  ])).toThrow(/more than one/)
})

test('planDelegation rejects more than six assignments', () => {
  const many = Array.from({ length: 7 }, (_, i) => ({ task: `t${i}`, scope: ['a/a.scad'] }))
  expect(() => planDelegation('t', 7, undefined, many)).toThrow(/6/)
})

test('planDelegation rejects empty assignment tasks', () => {
  expect(() => planDelegation('t', 1, undefined, [{ task: '   ', scope: [] }])).toThrow(/empty/)
})

test('planDelegation rejects unsafe scope paths', () => {
  expect(() => planDelegation('t', 1, undefined, [{ task: 'a', scope: ['../etc/x.scad'] }])).toThrow(/invalid scope path/)
  expect(() => planDelegation('t', 1, undefined, [{ task: 'a', scope: ['/etc/x.scad'] }])).toThrow(/invalid scope path/)
})

test('planDelegation rejects a writable file outside the active project', () => {
  h.scoped.value = ['chair/seat/seat.scad']
  h.project.value = chair
  expect(() => planDelegation('t', 1, undefined, [
    { task: 'nope', scope: ['desk/desk.scad'] },
  ])).toThrow(/outside the active project/)
})

test('planDelegation allows a new writable file inside the active project', () => {
  h.scoped.value = ['chair/seat/seat.scad']
  h.project.value = chair
  const plan = planDelegation('t', 1, undefined, [
    { task: 'add a part', scope: ['chair/library.scad'] },
  ])
  expect(plan).toEqual([{ task: 'add a part', files: ['chair/library.scad'] }])
})

test('planDelegation rejects a non-writable existing file as a scope entry', () => {
  h.scoped.value = ['chair/readme.md', 'chair/seat/seat.scad']
  expect(() => planDelegation('t', 1, undefined, [
    { task: 'a', scope: ['chair/readme.md'] },
  ])).toThrow(/not a writable file/)
})

test('delegate runs task-aware workers with their own worker context', async () => {
  h.scoped.value = ['chair/seat/seat.scad', 'chair/back/back.scad']
  h.project.value = chair
  h.script = call => {
    if (call === 0) return assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'str_replace', path: 'chair/seat/seat.scad', old_str: 'x', new_str: 'y' } }], 'tool_use')
    if (call === 1) return assistant('', [{ id: 'c2', name: 'edit_file', input: { command: 'str_replace', path: 'chair/back/back.scad', old_str: 'x', new_str: 'y' } }], 'tool_use')
    return assistant('done')
  }
  const out = await delegate('build the chair', 2, undefined, [
    { task: 'make the seat', scope: ['chair/seat/seat.scad'] },
    { task: 'make the back', scope: ['chair/back/back.scad'] },
  ])
  expect(h.calls).toHaveLength(4)
  expect(h.calls[0].system).toContain('# Task\nmake the seat')
  expect(h.calls[1].system).toContain('# Task\nmake the back')
  expect(h.calls[0].system).toContain('- chair/seat/seat.scad')
  expect(h.calls[0].system).not.toContain('- chair/back/back.scad')
  expect(h.calls[0].system).toContain('Active project: Chair (chair/) — a chair')
  expect(h.calls[1].system).toContain('- chair/back/back.scad')
  expect(h.calls[1].system).not.toContain('- chair/seat/seat.scad')
  expect(h.calls[0].system).not.toContain('# Language') // never the full systemPrompt()
  expect(out).toContain('files changed: chair/seat/seat.scad')
  expect(out).toContain('files changed: chair/back/back.scad')
})

test('delegate reports an invalid assignment plan without running any model', async () => {
  h.scoped.value = ['chair/seat/seat.scad']
  h.script = () => { throw new Error('should never be called') }
  const out = await delegate('t', 2, undefined, [
    { task: 'a', scope: ['chair/seat/seat.scad'] },
    { task: 'b', scope: ['chair/seat/seat.scad'] },
  ])
  expect(h.calls).toHaveLength(0)
  expect(out).toContain('Invalid delegation')
  expect(out).toContain('more than one')
})

test('runtime edit ownership is exact: a child path under an owned file is blocked', async () => {
  h.scoped.value = ['chair/seat/seat.scad']
  let n = 0
  h.script = () => {
    n++
    return n === 1
      ? assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'str_replace', path: 'chair/seat/seat.scad/child.scad', old_str: 'x', new_str: 'y' } }], 'tool_use')
      : assistant('done')
  }
  await delegate('edit seat', 1)
  expect(h.runTool).not.toHaveBeenCalled()
  expect(toolMsg(h.calls[1].history)?.results[0].text).toContain('outside this agent')
})

test('an ambiguously cased scope path is rejected against the existing file', () => {
  h.scoped.value = ['chair/Seat.scad']
  expect(() => planDelegation('t', 1, undefined, [{ task: 'a', scope: ['chair/seat.scad'] }])).toThrow(/ambiguously cased/)
})

test('case-insensitive duplicate ownership across assignments is rejected', () => {
  h.scoped.value = ['chair/Seat.scad', 'chair/seat.scad']
  expect(() => planDelegation('t', 2, undefined, [
    { task: 'a', scope: ['chair/Seat.scad'] },
    { task: 'b', scope: ['chair/seat.scad'] },
  ])).toThrow(/case-insensitive duplicate/)
})

test('explicit assignment scope entries must be path strings', () => {
  expect(() => planDelegation('t', 1, undefined, [{ task: 'a', scope: [42 as unknown as string] }])).toThrow(/expected a path string/)
})

test('an unknown folder in an explicit scope errors instead of going read-only', () => {
  h.scoped.value = ['chair/seat/seat.scad']
  expect(() => planDelegation('t', 1, undefined, [{ task: 'a', scope: ['chair/zzz'] }])).toThrow(/known folder/)
})

test('legacy scope rejects a file outside the active project', () => {
  h.scoped.value = ['chair/seat/seat.scad']
  h.project.value = chair
  expect(() => planDelegation('t', 1, ['desk/desk.scad'])).toThrow(/outside the active project/)
})

test('legacy scope expands a valid folder and round-robins its files', () => {
  h.scoped.value = ['chair/a.scad', 'chair/b.scad', 'desk/c.scad']
  const plan = planDelegation('do chairs', 2, ['chair'])
  expect(plan.map(p => [...p.files].sort())).toEqual([['chair/a.scad'], ['chair/b.scad']])
})

test('a failing worker still reports the edits it already applied', async () => {
  h.scoped.value = ['a.scad']
  h.script = call => {
    if (call === 0) return assistant('', [{ id: 'c1', name: 'edit_file', input: { command: 'str_replace', path: 'a.scad', old_str: 'x', new_str: 'y' } }], 'tool_use')
    return Promise.reject(new Error('boom'))
  }
  const out = await delegate('work', 1)
  expect(out).toContain('files changed: a.scad')
  expect(out).toContain('boom')
  expect(out).toContain('stopped after the first failure')
})
