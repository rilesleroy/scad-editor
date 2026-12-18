import { readFileSync } from 'node:fs'
import { beforeEach, describe, expect, test, vi } from 'vitest'

// src/agent/tools.ts against a fake store whose open/dirty/evalNow behave like the real ones
const st = vi.hoisted(() => ({
  files: new Map<string, string>(),
  active: { value: null as string | null },
  dirty: { value: false },
  opened: [] as string[],
  boards: new Map<string, string>(),
  parts: [] as unknown[],
  exports: [] as (string | undefined)[],
  scope: ((_f: string) => true) as (f: string) => boolean,
  project: { value: null as null | { dir: string; name: string; description: string; models: string[]; lib: string[] } },
}))
vi.mock('../src/ui/store', () => ({
  isModel: (p: string | null | undefined) => !!p && /\.scad$/i.test(p),
  active: st.active, dirty: st.dirty, result: { value: null }, shown: { value: null },
  project: st.project,
  fileText: (p: string) => st.files.get(p), disk: st.files,
  CATALOG: 'parts/catalog.csv',
  readFile: async (p: string) => { const t = st.files.get(p); if (t === undefined) throw new Error(`no such file: ${p}`); return t },
  boards: st.boards, schematics: new Map(),
  files: { get value() { return [...st.files.keys(), ...st.boards.keys()].sort() } },
  // the active project's files: everything unless a test narrows it
  scopedFiles: { get value() { return [...st.files.keys(), ...st.boards.keys()].sort().filter(st.scope) } },
  applyFile: async (p: string, next: string) => { st.files.set(p, next) },
  // like the real open(): switches synchronously unless the user has unsaved edits
  open: (p: string) => { st.opened.push(p); if (!st.dirty.value) st.active.value = p },
  // like the real evalNow(): only a .scad is evaluated
  evalNow: async () => (/\.scad$/.test(st.active.value ?? '') ? { ok: true, diags: [], parts: st.parts, checks: [], echo: [], stats: { evalMs: 0, geomMs: 0, nodes: 0 } } : null),
  // like the real exportProjectZip(): a download; the tool only reports what was downloaded
  exportProjectZip: async () => { st.exports.push('zip'); return 'chair_case_project.zip' },
}))
vi.mock('../src/agent/prompt', () => ({ systemPrompt: () => 'SYS', ideContext: () => '' }))
vi.mock('../src/agent/harness', () => ({ delegate: vi.fn(async (_task: string, _n: number, _scope?: string[], _assignments?: unknown[]) => 'ok') }))

import { EDIT } from '../src/agent/llm'
import { beginVerificationRun, changedPathsSinceRun, report, resetReports, runTool, setReportOwner } from '../src/agent/tools'
import { delegate } from '../src/agent/harness'

beforeEach(() => {
  st.files.clear(); st.boards.clear(); st.opened.length = 0; st.parts = []; st.exports.length = 0; st.scope = () => true
  st.active.value = null; st.dirty.value = false; st.project.value = null
  setReportOwner(null); resetReports(); beginVerificationRun()
  vi.mocked(delegate).mockClear()
})

describe('board_info paging', () => {
  test('a single detail cut at 8000 characters can be paged with offset', async () => {
    const src = readFileSync(new URL('./fixtures/sensor.kicad_pcb', import.meta.url), 'utf8')
    const i = src.indexOf('(footprint "Capacitor_SMD:C_0805_2012Metric"'), j = src.indexOf('\n\t)\n', i) + 4
    const copies = Array.from({ length: 150 }, (_, k) => src.slice(i, j).replace('"Reference" "C1"', `"Reference" "C${k + 100}"`)).join('\t')
    st.boards.set('b.kicad_pcb', `${src.slice(0, j)}\t${copies}${src.slice(j)}`)
    const first = (await runTool('board_info', { path: 'b.kicad_pcb', detail: 'components' })).text
    const next = Number(first.match(/pass offset (\d+) for the rest$/)?.[1])
    expect(next).toBeGreaterThan(0)
    expect(first).not.toContain('ask for one detail')
    const rest = (await runTool('board_info', { path: 'b.kicad_pcb', detail: 'components', offset: next })).text
    expect(rest).toMatch(/^C249 /m)
    // no line lost or repeated at the seam
    const last = first.split('\n').at(-2)!
    expect(rest.split('\n')[0]).not.toBe(last)
    const refs = `${first.split('\n').slice(0, -1).join('\n')}\n${rest}`.match(/^C\d{3} /gm)!
    expect(new Set(refs).size).toBe(150)
    expect(refs.length).toBe(150)
    expect((await runTool('board_info', { path: 'b.kicad_pcb', detail: 'components', offset: 10_000 })).text).toMatch(/past the end/)
  })
})

describe('netlist open', () => {
  test('status names the open netlist instead of saying no file is open', async () => {
    st.files.set('psu.cir', 'psu\n.end\n')
    st.active.value = 'psu.cir'
    expect((await runTool('status', {})).text).toMatch(/^psu\.cir is not a \.scad model/)
  })

  test('editing a .scad while a dirty netlist is open says it was not evaluated', async () => {
    st.files.set('psu.cir', 'psu\n.end\n').set('case.scad', 'cube(2);')
    st.active.value = 'psu.cir'; st.dirty.value = true
    const out = await runTool(EDIT, { command: 'str_replace', path: 'case.scad', old_str: 'cube(2);', new_str: 'cube(2' })
    expect(st.files.get('case.scad')).toBe('cube(2')
    expect(out.text).toMatch(/^edited case\.scad\n\nsaved, not evaluated: psu\.cir is open with unsaved edits/)
  })

  test('editing a .scad while another dirty .scad is open does not report that file', async () => {
    st.files.set('a.scad', 'cube(1);').set('b.scad', 'cube(2);')
    st.active.value = 'a.scad'; st.dirty.value = true
    const out = await runTool(EDIT, { command: 'create', path: 'b.scad', file_text: 'sphere(1);' })
    expect(out.text).toContain('saved, not evaluated: a.scad')
    expect(out.text).not.toContain('a.scad: ok')
  })

  test('editing a .scad with nothing dirty switches to it and evaluates it', async () => {
    st.files.set('psu.cir', 'psu\n.end\n').set('case.scad', 'cube(2);')
    st.active.value = 'psu.cir'
    const out = await runTool(EDIT, { command: 'create', path: 'case.scad', file_text: 'cube(3);' })
    expect(st.opened).toEqual(['case.scad'])
    expect(out.text).toContain('case.scad: ok')
  })
})

describe('bom', () => {
  const vit = (name: string, parent: string | undefined, count: number) => ({ name, parent, kind: 'vitamin', count, volume: 0 })
  test('joins the catalog when there is one, and says so when there is not', async () => {
    st.files.set('m.scad', '')
    st.active.value = 'm.scad'
    st.parts = [{ name: 'case', kind: 'printed', count: 1, volume: 1000, material: 'pla_black' }, vit('case/M3x10 SHCS', 'case', 4)]
    const bare = (await runTool('bom', {})).text
    expect(bare).toContain('  case · pla · ×1 · 1 cm³ · 1.24 g')
    expect(bare).toContain('  M3x10 SHCS ×4 · in case · no price · on hand ?')
    expect(bare).toMatch(/\(no parts\/catalog\.csv: prices and stock unknown\)$/)
    st.files.set('parts/catalog.csv', 'id,name,supplier,url,unit_price,mass_g,on_hand\nM3x10 SHCS,,,,0.10,1,1\n')
    const t = (await runTool('bom', {})).text
    expect(t).toContain('  M3x10 SHCS ×4 · in case · 0.1 ea = 0.4 · on hand 1, short 3')
    expect(t).toMatch(/^totals: cost 0\.4 · mass 5\.24 g · 1 to print · 3 to buy$/m) // 3 of the 4 screws: units, like toPrint
  })
})

describe('export_project', () => {
  test('downloads the project zip and says what was downloaded; nothing is written into the project', async () => {
    st.files.set('chair/case.scad', 'cube(2);')
    st.active.value = 'chair/case.scad'
    const onDisk = [...st.files.entries()]
    expect(await runTool('export_project', {})).toEqual({ text: 'downloaded chair_case_project.zip' })
    expect(st.exports).toEqual(['zip'])
    expect([...st.files.entries()]).toEqual(onDisk)
  })
})

describe('project scope', () => {
  test('grep and the file listing default to the active project; a path reaches outside it', async () => {
    st.files.set('chair/seat.scad', 'module foo() cube(1);').set('parts/screw.scad', 'module foo() cylinder(1);')
    st.scope = f => f.startsWith('chair/')
    expect((await runTool('grep', { pattern: 'module foo' })).text).toBe('chair/seat.scad:1: module foo() cube(1);')
    expect((await runTool('grep', { pattern: 'module foo', path: 'parts' })).text).toBe('parts/screw.scad:1: module foo() cylinder(1);')
    expect((await runTool(EDIT, { command: 'view', path: '' })).text).toBe('chair/seat.scad')
    expect((await runTool(EDIT, { command: 'view', path: 'parts' })).text).toBe('parts/screw.scad')
    // still readable by path: scope narrows what is listed, not what can be opened
    expect((await runTool(EDIT, { command: 'view', path: 'parts/screw.scad' })).text).toContain('module foo() cylinder(1);')
  })

  test('writes are confined to the active project (its folder, model folders and libraries)', async () => {
    st.files.set('chair/seat.scad', 'cube(1);').set('parts/screw.scad', 'cylinder(1);')
    st.project.value = { dir: 'chair', name: 'Chair', description: '', models: [], lib: ['lib'] }
    const outside = await runTool(EDIT, { command: 'create', path: 'parts/new.scad', file_text: 'cube(2);' })
    expect(outside).toEqual({ text: 'refused: parts/new.scad is outside the active project', isError: true })
    expect(st.files.has('parts/new.scad')).toBe(false)
    const editOutside = await runTool(EDIT, { command: 'str_replace', path: 'parts/screw.scad', old_str: 'cylinder(1);', new_str: 'cylinder(2);' })
    expect(editOutside.text).toBe('refused: parts/screw.scad is outside the active project')
    expect(st.files.get('parts/screw.scad')).toBe('cylinder(1);')
    // the project folder and its libs are writable
    expect((await runTool(EDIT, { command: 'create', path: 'chair/new.scad', file_text: 'cube(2);' })).isError).toBeFalsy()
    expect((await runTool(EDIT, { command: 'create', path: 'lib/shared.scad', file_text: 'cube(3);' })).isError).toBeFalsy()
    // reading outside is still fine
    expect((await runTool(EDIT, { command: 'view', path: 'parts/screw.scad' })).text).toContain('cylinder(1);')
  })

  test('with no active project, writes reach the whole tree', async () => {
    st.project.value = null
    const out = await runTool(EDIT, { command: 'create', path: 'parts/new.scad', file_text: 'cube(2);' })
    expect(out.isError).toBeFalsy()
    expect(st.files.get('parts/new.scad')).toBe('cube(2);')
  })
})

describe('report dedupe per owner', () => {
  const res = () => ({
    ok: true, diags: [], parts: [{ name: 'case', kind: 'printed', count: 1, bbox: null, bodies: 1, volume: 1000 }],
    checks: [{ label: 'one body', pass: true }], echo: [], stats: { evalMs: 0, geomMs: 0, nodes: 0 },
  }) as never

  test('each owner (the main agent or a sub-agent) sees its own report in full once', () => {
    st.active.value = 'chair/seat.scad'
    setReportOwner('agent-1')
    expect(report(res(), true)).toContain('check ✓ one body') // agent 1's first report
    expect(report(res(), true)).not.toContain('one body') // and then it is deduped for agent 1
    setReportOwner(null)
    expect(report(res(), true)).toContain('check ✓ one body') // the main agent has not seen it yet
    expect(report(res(), true)).not.toContain('one body')
    setReportOwner('agent-2')
    expect(report(res(), true)).toContain('check ✓ one body') // nor has agent 2
    setReportOwner('agent-1')
    expect(report(res(), true)).not.toContain('one body') // agent 1's state survived the others
  })
})

describe('verification tracking', () => {
  test('edit_file writes are tracked; views and failed writes are not', async () => {
    st.files.set('a.scad', 'cube(1);')
    await runTool(EDIT, { command: 'create', path: 'b.scad', file_text: 'cube(2);' })
    expect(changedPathsSinceRun()).toEqual(['b.scad'])
    await runTool(EDIT, { command: 'view', path: 'a.scad' })
    expect(changedPathsSinceRun()).toEqual(['b.scad'])
    await runTool(EDIT, { command: 'str_replace', path: 'a.scad', old_str: 'nope', new_str: 'x' })
    expect(changedPathsSinceRun()).toEqual(['b.scad'])
    beginVerificationRun()
    expect(changedPathsSinceRun()).toEqual([])
  })

  test('a successful write is tracked before any reporting, so a later report error cannot hide it', async () => {
    st.files.set('a.scad', 'cube(1);')
    await runTool(EDIT, { command: 'str_replace', path: 'a.scad', old_str: 'cube(1);', new_str: 'cube(2);' })
    expect(st.files.get('a.scad')).toBe('cube(2);')
    expect(changedPathsSinceRun()).toEqual(['a.scad'])
  })

  test('edit output attaches verification metadata when evaluated', async () => {
    st.files.set('a.scad', 'cube(1);')
    const out = await runTool(EDIT, { command: 'str_replace', path: 'a.scad', old_str: 'cube(1);', new_str: 'cube(2);' })
    expect(out.verification).toMatchObject({ path: 'a.scad', status: 'passed' })
  })

  test('no verification metadata when saved but not evaluated (dirty other file open)', async () => {
    st.files.set('psu.cir', 'psu\n.end\n').set('case.scad', 'cube(2);')
    st.active.value = 'psu.cir'; st.dirty.value = true
    const out = await runTool(EDIT, { command: 'str_replace', path: 'case.scad', old_str: 'cube(2);', new_str: 'cube(2' })
    expect(out.verification).toBeUndefined()
    expect(st.files.get('case.scad')).toBe('cube(2')
  })

  test('netlist edits attach a simulation verdict', async () => {
    const out = await runTool(EDIT, { command: 'create', path: 'div.cir', file_text: 'divider\nV1 in 0 10\nR1 in out 1k\nR2 out 0 3k\n.op\n.end\n' })
    expect(out.verification).toMatchObject({ path: 'div.cir', status: 'passed' })
  })
})

describe('delegate assignments', () => {
  test('legacy calls keep the 3-arg shape', async () => {
    await runTool('delegate', { task: 'split it', agents: 2, scope: ['chair'] })
    expect(delegate).toHaveBeenCalledWith('split it', 2, ['chair'], undefined)
  })

  test('assignments are forwarded as the 4th argument', async () => {
    const assignments = [{ task: 'w1', scope: ['chair/seat.scad'] }, { task: 'w2', scope: ['chair/lid.scad'] }]
    await runTool('delegate', { task: 'split it', agents: 2, assignments })
    expect(delegate).toHaveBeenCalledWith('split it', 2, undefined, assignments)
  })

  test('an explicit empty assignments array is forwarded as [] for the harness to reject', async () => {
    await runTool('delegate', { task: 't', agents: 1, assignments: [] })
    expect(delegate).toHaveBeenCalledWith('t', 1, undefined, [])
  })

  test('malformed assignments are forwarded verbatim, not silently defaulted', async () => {
    const assignments = [{ task: 'w1', scope: ['a'] }, 'junk', null]
    await runTool('delegate', { task: 't', agents: 1, assignments })
    expect(delegate).toHaveBeenCalledWith('t', 1, undefined, assignments)
  })
})
