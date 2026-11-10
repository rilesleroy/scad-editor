import { beforeEach, expect, test, vi } from 'vitest'
import type { Project } from '../src/ui/manifest'
import type { PartDecl } from '../src/ui/manifest'

// systemPrompt against a fake store: what the agent is told with and without a project
const st = vi.hoisted(() => ({
  files: new Map<string, string>(),
  project: { value: null as Project | null },
  parts: { value: new Map<string, PartDecl[]>() },
  scope: ((_f: string) => true) as (f: string) => boolean,
}))
vi.mock('../src/ui/store', () => ({
  active: { value: 'chair/seat/seat.scad' }, dirty: { value: false }, highlight: { value: [] }, shown: { value: null },
  disk: st.files, fileText: (p: string) => st.files.get(p),
  project: st.project, partsByModel: st.parts,
  scopedFiles: { get value() { return [...st.files.keys()].sort().filter(st.scope) } },
}))

import { systemPrompt } from '../src/agent/prompt'

beforeEach(() => {
  st.files.clear()
  for (const [k, v] of new Map([
    ['chair/seat/seat.scad', 'include <../lib/shapes.scad>\nuse <../../parts/screws.scad>\nseat();'],
    ['chair/lib/shapes.scad', '// a seat\nmodule seat(w = 40) cube(w);'],
    ['parts/screws.scad', 'use <nuts.scad>\nmodule screw(d) cylinder(d);'],
    ['parts/nuts.scad', 'module nut(d) cylinder(d);'],
    ['desk/desk.scad', 'cube(1);'],
  ])) st.files.set(k, v)
  st.project.value = null
  st.parts.value = new Map()
  st.scope = () => true
})

const section = (s: string, head: string) => s.slice(s.indexOf(head)).split('\n\n# ')[0]

test('no project and no part.json: every file listed, the whole include tree inlined (as before)', () => {
  const s = systemPrompt()
  expect(section(s, '# Project')).toBe('# Project\nFiles:\n- chair/lib/shapes.scad\n- chair/seat/seat.scad\n- desk/desk.scad\n- parts/nuts.scad\n- parts/screws.scad')
  expect(section(s, '# Library')).toBe('# Library available to the open file\n' + [
    '## chair/lib/shapes.scad (included by chair/seat/seat.scad)\nmodule seat(w = 40)  // a seat',
    '## parts/screws.scad (used by chair/seat/seat.scad)\nmodule screw(d)',
    '## parts/nuts.scad (used by parts/screws.scad)\nmodule nut(d)',
  ].join('\n\n'))
  expect(s).not.toContain('Declared parts')
})

test('a project narrows the file list and the library to its folders; files outside are named, not inlined', () => {
  st.project.value = { dir: 'chair', name: 'Chair', description: 'a chair', models: ['chair/seat'], lib: ['chair/lib'] }
  st.scope = f => f.startsWith('chair/')
  st.parts.value = new Map([['chair/seat/seat.scad', [{ name: 'seat', module: 'seat', export: 'stl' }, { name: 'jig', module: 'make_jig', export: 'none' }]], ['desk/desk.scad', [{ name: 'top', export: 'stl' }]]])
  const s = systemPrompt()
  expect(section(s, '# Project')).toBe('# Project\nActive project: Chair (chair/) — a chair\n' +
    'A project is a folder with a project.json. Its model .scad files, KiCad boards and schematics, docs and images live together inside that folder (models may be subfolders); ' +
    'a board or schematic belongs to the model whose folder holds it, unless project.json overrides that. Exports are downloads: nothing is written into the project.\n' +
    'Models: chair/seat\nLibraries: chair/lib\n' +
    "Only the project's files are listed; everything under the project folder (plus its models and libraries) is visible; files outside still resolve in include/use and can be viewed or grepped by path.\n" +
    'Files:\n- chair/lib/shapes.scad\n- chair/seat/seat.scad')
  expect(section(s, '# Declared parts')).toContain('downloading each as <model>-<part>.stl')
  expect(section(s, '# Declared parts')).toMatch(/\n- chair\/seat\/seat\.scad: seat, jig \(module make_jig\) \(not exported\)$/)
  expect(s).not.toContain('beside the model')
  expect(s).not.toMatch(/export_stl: write STL files/)
  expect(s).not.toContain('desk/desk.scad')
  expect(section(s, '# Library')).toBe('# Library available to the open file\n' + [
    '## chair/lib/shapes.scad (included by chair/seat/seat.scad)\nmodule seat(w = 40)  // a seat',
    '## parts/screws.scad (used by chair/seat/seat.scad; outside project Chair: grep it by path for signatures)',
  ].join('\n\n'))
})
