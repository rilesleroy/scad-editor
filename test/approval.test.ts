import { beforeEach, describe, expect, test, vi } from 'vitest'

// approval.ts against a fake store; the edits/harness seams are the real worker A/B modules.
const st = vi.hoisted(() => ({
  text: new Map<string, string>(),
  list: ['a.scad', 'b.scad'],
  project: { value: null as { dir: string; name: string } | null },
  read: null as null | ((p: string) => Promise<string>),
}))
vi.mock('../src/ui/store', () => ({
  files: { get value() { return st.list } },
  scopedFiles: { get value() { return st.list } },
  fileText: (p: string) => st.text.get(p),
  project: st.project,
  readFile: (p: string) =>
    st.read ? st.read(p) : Promise.resolve(st.text.get(p) ?? (() => { throw new Error(`no such file: ${p}`) })()),
}))

import { planApproval, recheckApproval, renderDiff } from '../src/agent/approval'

let seq = 0
const editCall = (input: Record<string, unknown>) => ({ id: `c${++seq}`, name: 'edit_file', input })
const delegateCall = (input: Record<string, unknown>) => ({ id: `d${++seq}`, name: 'delegate', input })

beforeEach(() => {
  st.text.clear()
  st.list = ['a.scad', 'b.scad']
  st.project.value = null
  st.read = null
  seq = 0
})

describe('planApproval: direct edits', () => {
  test('sequential edits to the same file plan in order against a virtual map', () => {
    st.text.set('a.scad', 'module box() { cube(10); }\n')
    const plan = planApproval([
      editCall({ command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(20);' }),
      editCall({ command: 'str_replace', path: 'a.scad', old_str: 'cube(20);', new_str: 'cube(30);' }),
    ])
    expect(plan.edits!.kind).toBe('edits')
    expect(plan.edits!.files).toHaveLength(1)
    const f = plan.edits!.files[0]
    expect(f.sequential).toBe(true)
    expect(f.before).toBe('module box() { cube(10); }\n')
    expect(f.after).toBe('module box() { cube(30); }\n')
    expect(f.diff).toContain('- module box() { cube(10); }')
    expect(f.diff).toContain('+ module box() { cube(30); }')
  })

  test('a create followed by an edit to the same file composes', () => {
    const plan = planApproval([
      editCall({ command: 'create', path: 'n.scad', file_text: 'cube(1);\n' }),
      editCall({ command: 'str_replace', path: 'n.scad', old_str: 'cube(1);', new_str: 'cube(2);' }),
    ])
    const f = plan.edits!.files[0]
    expect(f.created).toBe(true)
    expect(f.before).toBeNull()
    expect(f.after).toBe('cube(2);\n')
    expect(f.sequential).toBe(true)
    expect(f.diff).toContain('+ cube(2);')
  })

  test('a file present in the listing but without text still counts as existing (overwrite risk)', () => {
    st.list = ['ghost.scad']
    const plan = planApproval([editCall({ command: 'create', path: 'ghost.scad', file_text: 'cube(1);' })])
    expect(plan.edits!.files[0].created).toBe(false)
  })

  test('read-only view calls are ignored; not part of the preview', () => {
    const plan = planApproval([
      editCall({ command: 'view', path: 'a.scad' }),
      editCall({ command: 'create', path: 'n.scad', file_text: 'cube(1);' }),
    ])
    expect(plan.edits!.files).toHaveLength(1)
    expect(plan.edits!.files[0].path).toBe('n.scad')
  })
})

describe('planApproval: delegation preview', () => {
  test('legacy delegation preview shows each worker task and its owned files', () => {
    st.list = ['a.scad', 'b.scad', 'c.scad']
    const plan = planApproval([delegateCall({ task: 'split it', agents: 2 })])
    expect(plan.delegation!.kind).toBe('delegate')
    expect(plan.delegation!.agents).toBe(2)
    const groups = plan.delegation!.groups
    expect(groups).toHaveLength(2)
    expect(groups.every(g => g.files.length > 0)).toBe(true)
    expect([...new Set(groups.flatMap(g => g.files))].sort()).toEqual([...st.list].sort())
    expect(groups[0].task).toContain('split it')
  })

  test('explicit assignments preview lists each task and its exact files', () => {
    st.list = ['a.scad', 'b.scad']
    const plan = planApproval([delegateCall({
      task: 'x', agents: 2,
      assignments: [{ task: 'make A', scope: ['a.scad'] }, { task: 'make B', scope: ['b.scad'] }],
    })])
    expect(plan.delegation!.groups.map(g => g.task)).toEqual(['make A', 'make B'])
    expect(plan.delegation!.groups[0].files).toEqual(['a.scad'])
    expect(plan.delegation!.groups[1].files).toEqual(['b.scad'])
  })

  test('an invalid delegation plan is rejected before anything runs', () => {
    st.list = ['a.scad']
    expect(() => planApproval([delegateCall({
      task: 'x', agents: 2,
      assignments: [{ task: 'A', scope: ['a.scad'] }, { task: 'B', scope: ['a.scad'] }],
    })])).toThrow(/assigned to more than one/)
    expect(() => planApproval([delegateCall({ task: '', agents: 1 })])).toThrow(/non-empty task|task/)
  })
})

describe('planApproval: cannot approve errors', () => {
  test('a nonunique old_str fails planning, so the batch is not approvable', () => {
    st.text.set('a.scad', 'x x')
    expect(() => planApproval([editCall({ command: 'str_replace', path: 'a.scad', old_str: 'x', new_str: 'y' })])).toThrow(/occurs 2 times/)
  })

  test('a missing old_str fails planning', () => {
    st.text.set('a.scad', 'abc')
    expect(() => planApproval([editCall({ command: 'str_replace', path: 'a.scad', old_str: 'zzz', new_str: 'y' })])).toThrow(/not found/)
  })

  test('a batch with no writes is not approvable', () => {
    expect(() => planApproval([editCall({ command: 'view', path: 'a.scad' })])).toThrow(/nothing (risky )?to preview/)
  })
})

describe('recheckApproval: staleness', () => {
  test('unchanged files pass; changed disk content is stale', async () => {
    st.text.set('a.scad', 'OLD')
    const plan = planApproval([editCall({ command: 'str_replace', path: 'a.scad', old_str: 'OLD', new_str: 'NEW' })])
    st.read = async () => 'CHANGED'
    expect(await recheckApproval(plan)).toEqual(['a.scad'])
    st.read = async () => 'OLD'
    expect(await recheckApproval(plan)).toEqual([])
  })

  test('a planned create is stale if the file appeared meanwhile', async () => {
    const plan = planApproval([editCall({ command: 'create', path: 'n.scad', file_text: 'cube(1);' })])
    st.read = async () => 'cube(9);'
    expect(await recheckApproval(plan)).toEqual(['n.scad'])
    st.read = async () => { throw new Error('no such file') }
    expect(await recheckApproval(plan)).toEqual([])
  })

  test('an existing file that disappeared on disk is stale', async () => {
    st.text.set('a.scad', 'OLD')
    const plan = planApproval([editCall({ command: 'str_replace', path: 'a.scad', old_str: 'OLD', new_str: 'NEW' })])
    st.read = async () => { throw new Error('gone') }
    expect(await recheckApproval(plan)).toEqual(['a.scad'])
  })

  test('a project switch during approval is stale', async () => {
    st.project.value = { dir: 'p1', name: 'P' }
    const plan = planApproval([editCall({ command: 'create', path: 'n.scad', file_text: 'cube(1);' })])
    st.project.value = { dir: 'p2', name: 'P' }
    expect(await recheckApproval(plan)).toEqual(['the active project changed'])
  })
})

describe('renderDiff', () => {
  test('shows changed and inserted lines with context', () => {
    const d = renderDiff('a\nb\nc', 'a\nB\nc')
    expect(d).toContain('- b')
    expect(d).toContain('+ B')
    expect(d).toContain('  c')
  })

  test('a new file shows only added lines', () => {
    expect(renderDiff(null, 'x\ny')).toBe('+ x\n+ y')
  })

  test('output stays bounded on large files', () => {
    const big = renderDiff('l1\nl2', Array.from({ length: 500 }, (_, i) => `line${i}`).join('\n'))
    expect(big.split('\n').length).toBeLessThanOrEqual(130)
    expect(big).toContain('diff cut')
    const huge = renderDiff(Array.from({ length: 900 }, (_, i) => `a${i}`).join('\n'), Array.from({ length: 900 }, (_, i) => `b${i}`).join('\n'))
    expect(huge.split('\n').length).toBeLessThanOrEqual(130)
  })
})

describe('planApproval: step callIndex maps to the full turn', () => {
  test('steps are indexed by turn-wide position, not the filtered edit list', () => {
    st.text.set('a.scad', 'AA')
    st.text.set('b.scad', 'BB')
    const plan = planApproval([
      editCall({ command: 'view', path: 'a.scad' }),
      editCall({ command: 'str_replace', path: 'a.scad', old_str: 'AA', new_str: 'A2' }),
      editCall({ command: 'view', path: 'b.scad' }),
      editCall({ command: 'str_replace', path: 'b.scad', old_str: 'BB', new_str: 'B2' }),
    ])
    expect(plan.steps.map(s => s.callIndex)).toEqual([1, 3])
    expect(plan.steps[0]).toEqual({ callIndex: 1, path: 'a.scad', expected: 'AA' })
    expect(plan.steps[1]).toEqual({ callIndex: 3, path: 'b.scad', expected: 'BB' })
  })

  test('a create after a view carries the view-offset callIndex', () => {
    const plan = planApproval([
      editCall({ command: 'view', path: 'a.scad' }),
      editCall({ command: 'create', path: 'n.scad', file_text: 'cube(1);' }),
    ])
    expect(plan.steps).toEqual([{ callIndex: 1, path: 'n.scad', expected: undefined }])
  })
})

describe('planApproval: mixed direct edits and delegation', () => {
  test('a batch with both previews plans both; overlapping ownership is rejected', () => {
    st.list = ['a.scad', 'b.scad']
    st.text.set('a.scad', 'AA')
    const plan = planApproval([
      editCall({ command: 'str_replace', path: 'a.scad', old_str: 'AA', new_str: 'A2' }),
      delegateCall({ task: 'x', agents: 2, assignments: [{ task: 'make B', scope: ['b.scad'] }, { task: 'read', scope: [] }] }),
    ])
    expect(plan.edits!.files.map(f => f.path)).toEqual(['a.scad'])
    expect(plan.delegation!.groups).toHaveLength(2)
    expect(plan.steps).toEqual([{ callIndex: 0, path: 'a.scad', expected: 'AA' }])
    expect(() => planApproval([
      editCall({ command: 'str_replace', path: 'a.scad', old_str: 'AA', new_str: 'A2' }),
      delegateCall({ task: 'x', agents: 1, assignments: [{ task: 'A', scope: ['a.scad'] }] }),
    ])).toThrow(/both edited directly/)
  })
})

describe('recheckApproval: frozen delegation plans', () => {
  test('a delegated file changed on disk while deciding is stale', async () => {
    st.list = ['a.scad', 'b.scad']
    st.text.set('a.scad', 'AA')
    st.text.set('b.scad', 'BB')
    const plan = planApproval([delegateCall({ task: 'split', agents: 2 })])
    expect(plan.snapshot.files.has('a.scad')).toBe(true)
    expect(plan.snapshot.files.get('a.scad')).toEqual({ existed: true, before: 'AA' })
    st.read = async p => (p === 'a.scad' ? 'CHANGED' : st.text.get(p)!)
    expect(await recheckApproval(plan)).toEqual(['a.scad'])
    st.read = null
    expect(await recheckApproval(plan)).toEqual([])
  })

  test('a delegated new file appearing meanwhile is stale', async () => {
    st.list = ['a.scad']
    const plan = planApproval([delegateCall({
      task: 'new', agents: 1,
      assignments: [{ task: 'make n', scope: ['n.scad'] }],
    })])
    expect(plan.snapshot.files.get('n.scad')).toEqual({ existed: false, before: null })
    st.read = async () => 'cube(9);'
    expect(await recheckApproval(plan)).toEqual(['n.scad'])
  })

  test('a file-list change that shifts the frozen split is rejected', async () => {
    st.list = ['a.scad', 'b.scad']
    st.text.set('a.scad', 'AA')
    st.text.set('b.scad', 'BB')
    const plan = planApproval([delegateCall({ task: 'split', agents: 2 })])
    st.list = ['a.scad', 'b.scad', 'c.scad']
    st.text.set('c.scad', 'CC')
    expect(await recheckApproval(plan)).toEqual(['the delegation plan changed'])
  })

  test('explicit assignments freeze exactly and replan identically', async () => {
    st.list = ['a.scad', 'b.scad']
    st.text.set('a.scad', 'AA')
    st.text.set('b.scad', 'BB')
    const plan = planApproval([delegateCall({
      task: 'x', agents: 2,
      assignments: [{ task: 'make A', scope: ['a.scad'] }, { task: 'make B', scope: ['b.scad'] }],
    })])
    expect(await recheckApproval(plan)).toEqual([])
  })

  test('a file that exists on disk but has no open buffer passes when still present', async () => {
    st.list = ['ghost.scad']
    st.text.delete('ghost.scad') // listed but never opened: no baseline text
    const plan = planApproval([delegateCall({ task: 'split', agents: 1 })])
    st.read = async () => 'OLD GHOST'
    expect(await recheckApproval(plan)).toEqual([])
  })

  test('an unsaved buffer drift makes an edited file stale even when disk matches', async () => {
    st.text.set('a.scad', 'OLD')
    const plan = planApproval([editCall({ command: 'str_replace', path: 'a.scad', old_str: 'OLD', new_str: 'NEW' })])
    st.text.set('a.scad', 'USER IS TYPING') // buffer drifted while deciding
    expect(await recheckApproval(plan)).toEqual(['a.scad'])
  })
})
