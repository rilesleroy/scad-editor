import { describe, expect, test } from 'vitest'
import {
  declaredStlPath, definesModule, dirInScope, entryOf, inScope, isDoc, isElectronics, isManifest, libGroups, modelGroups,
  moduleSource, parseParts, parseProject, projectOf, readManifests, type Project,
} from '../src/ui/manifest'
import { parse } from '../src/lang/parser'
import { run } from './util'

const FILES = [
  'chair/project.json', 'chair/lib/shapes.scad', 'chair/seat/seat.scad', 'chair/seat/part.json', 'chair/back/back.scad', 'chair/docs/notes.scad',
  'chair_macropad/chair_macropad.scad', 'lib/pcb.scad', 'parts/fasteners.scad', 'scad_tutorial/01_primitives.scad', 'scad_tutorial/02_csg.scad',
]
const DIRS = ['chair', 'chair/back', 'chair/docs', 'chair/lib', 'chair/seat', 'chair_macropad', 'lib', 'parts', 'scad_tutorial']

describe('manifest names', () => {
  test('only project.json and part.json, exactly', () => {
    for (const p of ['chair/project.json', 'chair/seat/part.json', 'part.json']) expect(isManifest(p)).toBe(true)
    for (const p of ['package.json', 'chair/Project.json', 'chair/myproject.json', 'x/part.json.bak', 'part.scad']) expect(isManifest(p)).toBe(false)
  })

  test('a folder\'s model is <folder>/<folder>.scad, else its only .scad', () => {
    expect(entryOf('chair/seat', FILES)).toBe('chair/seat/seat.scad')
    expect(entryOf('chair/docs', FILES)).toBe('chair/docs/notes.scad')
    expect(entryOf('scad_tutorial', FILES)).toBeNull() // several, none named after the folder
    expect(entryOf('chair', FILES)).toBeNull()
  })
})

describe('file kinds', () => {
  test('electronics: KiCad board, schematic and project files, SPICE netlists; docs: markdown and text', () => {
    for (const p of ['b/x.kicad_pcb', 'b/X.KiCad_Sch', 'b/x.kicad_pro', 'b/x.cir', 'b/x.sp']) expect(isElectronics(p)).toBe(true)
    for (const p of ['b/x.scad', 'b/x.kicad_pcbs', 'b/x.spice', 'b/x.json']) expect(isElectronics(p)).toBe(false)
    for (const p of ['notes.md', 'a/NOTES.TXT']) expect(isDoc(p)).toBe(true)
    for (const p of ['notes.markdown', 'notes.txt.bak', 'x.mdx']) expect(isDoc(p)).toBe(false)
  })
})

describe('project.json', () => {
  test('folders resolve from the project folder; missing ones and escapes are reported and dropped', () => {
    const warns: string[] = []
    const p = parseProject('chair/project.json', JSON.stringify({ name: 'Chair', description: 'a chair', models: ['seat', 'seat/', '../chair_macropad', 'nope', '../../x'], lib: ['lib/', '../lib'] }), FILES, DIRS, w => warns.push(w))
    expect(p).toEqual({ dir: 'chair', name: 'Chair', description: 'a chair', models: ['chair/seat', 'chair_macropad'], lib: ['chair/lib', 'lib'], archived: false })
    expect(warns).toEqual(['models: "nope" is not a folder', 'models: "../../x" is outside the project root'])
  })

  test('defaults: name is the folder, models are its subfolders holding a model, except libraries', () => {
    expect(parseProject('chair/project.json', '{"lib": ["lib"]}', FILES, DIRS)).toEqual({
      dir: 'chair', name: 'chair', description: '', models: ['chair/back', 'chair/docs', 'chair/seat'], lib: ['chair/lib'], archived: false,
    })
  })

  test('default models: the project folder itself when it holds an entry', () => {
    const files = ['chair_macropad/project.json', 'chair_macropad/chair_macropad.scad', 'chair_macropad/keycaps.scad', 'chair_macropad/case/case.scad']
    const dirs = ['chair_macropad', 'chair_macropad/case']
    expect(parseProject('chair_macropad/project.json', '{}', files, dirs)).toEqual({
      dir: 'chair_macropad', name: 'chair_macropad', description: '', models: ['chair_macropad'], lib: [], archived: false,
    })
    // an explicit list still wins; with several .scad files and none named after the folder there is no entry
    expect(parseProject('chair_macropad/project.json', '{"models": ["case"]}', files, dirs).models).toEqual(['chair_macropad/case'])
    const noEntry = ['chair_macropad/project.json', 'chair_macropad/keycaps.scad', 'chair_macropad/knob.scad', 'chair_macropad/case/case.scad']
    expect(parseProject('chair_macropad/project.json', '{}', noEntry, dirs).models).toEqual(['chair_macropad/case'])
    // a model list that resolves to nothing still leaves the project folder's own entry visible, with the warning
    const warns: string[] = []
    const p = parseProject('chair_macropad/project.json', '{"models": ["gone"]}', files, dirs, w => warns.push(w))
    expect(p.models).toEqual(['chair_macropad'])
    expect(warns).toEqual(['models: "gone" is not a folder'])
    // even an explicit empty list falls back: a project never renders with a model list while its files exist
    expect(parseProject('chair_macropad/project.json', '{"models": []}', files, dirs).models).toEqual(['chair_macropad'])
  })

  test('electronics: project-root-relative files; a bad path warns, is dropped, and the project stays', () => {
    const files = [...FILES, 'chair/board/chair.kicad_pcb', 'chair/board/chair.kicad_sch']
    const dirs = [...DIRS, 'chair/board']
    const warns: string[] = []
    const p = parseProject('chair/project.json', JSON.stringify({
      models: ['seat'],
      electronics: ['board/chair.kicad_pcb', 'board/chair.kicad_sch', 'board', 'board/missing.kicad_pcb', '../../x.kicad_pcb', 'board/chair.kicad_pcb'],
    }), files, dirs, w => warns.push(w))
    expect(p).toMatchObject({ dir: 'chair', models: ['chair/seat'], electronics: ['chair/board/chair.kicad_pcb', 'chair/board/chair.kicad_sch'] })
    expect(warns).toEqual([
      'electronics: "board" is not a file',
      'electronics: "board/missing.kicad_pcb" is not a file',
      'electronics: "../../x.kicad_pcb" is outside the project root',
    ])
    expect(parseProject('chair/project.json', '{}', FILES, DIRS).electronics).toBeUndefined()
  })

  test('wrong types are errors', () => {
    expect(() => parseProject('chair/project.json', '{', FILES, DIRS)).toThrow(/not valid JSON/)
    expect(() => parseProject('chair/project.json', '[]', FILES, DIRS)).toThrow(/JSON object/)
    expect(() => parseProject('chair/project.json', '{"name": 3}', FILES, DIRS)).toThrow(/"name" must be a string/)
    expect(() => parseProject('chair/project.json', '{"models": "seat"}', FILES, DIRS)).toThrow(/"models" must be a list/)
    expect(() => parseProject('chair/project.json', '{"electronics": "board.kicad_pcb"}', FILES, DIRS)).toThrow(/"electronics" must be a list/)
    expect(() => parseProject('chair/project.json', '{"archived": "yes"}', FILES, DIRS)).toThrow(/"archived" must be a boolean/)
    expect(() => parseProject('chair/project.json', '{"archived": 0}', FILES, DIRS)).toThrow(/"archived" must be a boolean/)
  })

  test('archived: default false; explicit true/false parsed; unknown fields preserved', () => {
    expect(parseProject('chair/project.json', '{}', FILES, DIRS).archived).toBe(false)
    expect(parseProject('chair/project.json', '{"archived": true}', FILES, DIRS).archived).toBe(true)
    expect(parseProject('chair/project.json', '{"archived": false}', FILES, DIRS).archived).toBe(false)
    const p = parseProject('chair/project.json', '{"name": "Chair", "archived": true, "custom": 42}', FILES, DIRS)
    expect(p.archived).toBe(true)
    // an archived project still parses as a project: it is hidden by the UI, not dropped
    expect(readManifests(new Map([['chair/project.json', '{"archived": true}']]), FILES, DIRS).projects).toEqual([{
      dir: 'chair', name: 'chair', description: '', models: ['chair/back', 'chair/docs', 'chair/lib', 'chair/seat'], lib: [], archived: true,
    }])
  })
})

describe('project tree', () => {
  test('modelGroups: one entry per model folder holding files, direct children only, groups in order and empty ones dropped', () => {
    const p: Project = { dir: 'box', name: 'Box', description: '', models: ['box', 'box/lid', 'box/empty'], lib: ['box/lib'] }
    const files = [
      'box/project.json', 'box/box.scad', 'box/board.kicad_pcb', 'box/notes.md', 'box/photo.PNG', 'box/firmware.bin',
      'box/stl/part.stl', 'box/lib/helper.scad',
      'box/lid/lid.scad', 'box/lid/lid.kicad_sch',
    ]
    expect(modelGroups(p, files)).toEqual([
      {
        dir: 'box', label: 'box', entry: 'box/box.scad', groups: [
          { key: 'model', label: 'Model', files: ['box/box.scad'] },
          { key: 'electronics', label: 'Electronics', files: ['box/board.kicad_pcb'] },
          { key: 'docs', label: 'Docs', files: ['box/notes.md'] },
          { key: 'media', label: 'Media', files: ['box/photo.PNG'] },
          { key: 'other', label: 'Other', files: ['box/firmware.bin', 'box/project.json'] },
        ],
      },
      {
        dir: 'box/lid', label: 'lid', entry: 'box/lid/lid.scad', groups: [
          { key: 'model', label: 'Model', files: ['box/lid/lid.scad'] },
          { key: 'electronics', label: 'Electronics', files: ['box/lid/lid.kicad_sch'] },
        ],
      },
    ])
  })

  test('modelGroups: a project.json electronics override wins over the folder convention', () => {
    const p: Project = { dir: 'box', name: 'Box', description: '', models: ['box'], lib: [], electronics: ['box/firmware.bin', 'shared/board.kicad_pcb'] }
    const files = ['box/box.scad', 'box/firmware.bin', 'box/notes.md', 'shared/board.kicad_pcb']
    expect(modelGroups(p, files)[0].groups).toEqual([
      { key: 'model', label: 'Model', files: ['box/box.scad'] },
      { key: 'electronics', label: 'Electronics', files: ['box/firmware.bin', 'shared/board.kicad_pcb'] },
      { key: 'docs', label: 'Docs', files: ['box/notes.md'] },
    ])
  })

  test('libGroups: each library folder with its sorted direct files; empty folders dropped', () => {
    const p: Project = { dir: 'box', name: 'Box', description: '', models: ['box'], lib: ['box/lib', 'shared', 'box/none'] }
    const files = ['box/lib/b.scad', 'box/lib/a.scad', 'box/lib/deep/c.scad', 'shared/spice.sp', 'box/box.scad']
    expect(libGroups(p, files)).toEqual([
      { dir: 'box/lib', label: 'lib', files: ['box/lib/a.scad', 'box/lib/b.scad'] },
      { dir: 'shared', label: 'shared', files: ['shared/spice.sp'] },
    ])
  })
})

describe('part.json', () => {
  test('parts with module and export; module defaults to the name when it is an identifier', () => {
    expect(parseParts(JSON.stringify({ parts: [{ name: 'case', module: 'case_body' }, { name: 'lid', export: 'none' }, { name: 'foot pad' }] }))).toEqual([
      { name: 'case', module: 'case_body', export: 'stl' },
      { name: 'lid', module: 'lid', export: 'none' },
      { name: 'foot pad', module: undefined, export: 'stl' },
    ])
  })

  test('bad entries are errors', () => {
    expect(() => parseParts('{}')).toThrow(/"parts" must be a list/)
    expect(() => parseParts('{"parts": [{"name": ""}]}')).toThrow(/parts\[0\]: "name"/)
    expect(() => parseParts('{"parts": [{"name": "a"}, {"name": "a"}]}')).toThrow(/declared twice/)
    expect(() => parseParts('{"parts": [{"name": "a", "module": "a b"}]}')).toThrow(/"module" must be a module name/)
    expect(() => parseParts('{"parts": [{"name": "a", "export": "3mf"}]}')).toThrow(/"export" must be "stl" or "none"/)
  })
})

describe('readManifests', () => {
  test('projects only in top-level folders; part.json keyed by its model; every problem reported, nothing thrown', () => {
    const texts = new Map([
      ['chair/project.json', '{"name": "Chair", "models": ["seat", "../chair_macropad"], "lib": ["lib"]}'],
      ['chair/seat/part.json', '{"parts": [{"name": "seat"}]}'],
      ['chair/seat/project.json', '{}'],
      ['scad_tutorial/part.json', '{"parts": []}'],
      ['chair_macropad/part.json', '{"parts": [{"name": "case", "export": "stl"}, {"name": "lid"}]}'],
      ['lib/part.json', 'nope'],
    ])
    const m = readManifests(texts, [...FILES, ...texts.keys()], DIRS)
    expect(m.projects.map(p => p.name)).toEqual(['Chair'])
    expect([...m.parts.keys()].sort()).toEqual(['chair/seat/seat.scad', 'chair_macropad/chair_macropad.scad'])
    expect(m.parts.get('chair_macropad/chair_macropad.scad')!.map(d => d.name)).toEqual(['case', 'lid'])
    expect(m.errors.map(e => e.file)).toEqual(['chair/seat/project.json', 'lib/part.json', 'scad_tutorial/part.json'])
    expect(m.errors[0].message).toMatch(/top-level folder/)
  })

  test('no manifests: nothing at all', () => {
    expect(readManifests(new Map(), FILES, DIRS)).toEqual({ projects: [], parts: new Map(), errors: [] })
  })
})

describe('scope', () => {
  const p = parseProject('chair/project.json', '{"models": ["seat", "../chair_macropad"], "lib": ["../lib"]}', FILES, DIRS)
  test('the project folder, its model folders and its libraries; nothing else', () => {
    expect(FILES.filter(f => inScope(f, p))).toEqual([
      'chair/project.json', 'chair/lib/shapes.scad', 'chair/seat/seat.scad', 'chair/seat/part.json', 'chair/back/back.scad', 'chair/docs/notes.scad',
      'chair_macropad/chair_macropad.scad', 'lib/pcb.scad',
    ])
    expect(DIRS.filter(d => dirInScope(d, p))).toEqual(['chair', 'chair/back', 'chair/docs', 'chair/lib', 'chair/seat', 'chair_macropad', 'lib'])
    expect(inScope('chair_macropad2/x.scad', p)).toBe(false) // a prefix is not a folder
  })
  test('a file belongs to the project of its folder or model folder; shared libraries to none', () => {
    expect(projectOf('chair_macropad/chair_macropad.scad', [p])).toBe(p)
    expect(projectOf('lib/pcb.scad', [p])).toBeNull()
    expect(projectOf('parts/fasteners.scad', [p])).toBeNull()
  })
})

describe('declared parts', () => {
  test('export path is <model>-<part>.stl beside the model', () => {
    expect(declaredStlPath('chair/seat/seat.scad', 'seat')).toBe('chair/seat/seat-seat.stl')
    expect(declaredStlPath('a/b.SCAD', 'foot pad/left')).toBe('a/b-foot_pad_left.stl')
  })

  test('definesModule follows include and use, relative to each file', () => {
    const files = new Map([
      ['m/m.scad', 'include <inc.scad>\nuse <../lib/l.scad>\nmodule own() cube(1);'],
      ['m/inc.scad', 'module inc() cube(1);'],
      ['lib/l.scad', 'module lib_mod() cube(1);'],
      ['other/o.scad', 'module elsewhere() cube(1);'],
    ])
    for (const n of ['own', 'inc', 'lib_mod']) expect(definesModule(files, 'm/m.scad', n)).toBe(true)
    expect(definesModule(files, 'm/m.scad', 'elsewhere')).toBe(false)
  })

  test('moduleSource blanks top-level geometry (modifiers too) without moving any span, then adds the part', async () => {
    const src = '$fn = 8;\nw = 3;\nmodule lid() cube([w, w, 1]);\nmodule body() cube(10);\n! body();\n#  lid();\nif (true) sphere(5);\n{ cube(2); }\ncheck("c", true);\n'
    const out = moduleSource(src, 'm.scad', 'lid', 'lid')
    expect(out.startsWith(src.replace(/! body\(\);|#  lid\(\);|if \(true\) sphere\(5\);|\{ cube\(2\); \}|check\("c", true\);/g, m => ' '.repeat(m.length)))).toBe(true)
    expect(out.endsWith('\npart("lid") lid();\n')).toBe(true)
    // definitions keep their offsets
    const defs = (t: string) => parse(t, 'm.scad').stmts.filter(s => s.type === 'module_def').map(s => s.span)
    expect(defs(out)).toEqual(defs(src))
    const r = await run(out)
    expect(r.ok).toBe(true)
    expect(r.parts.map(p => [p.name, p.kind])).toEqual([['lid', 'printed']])
    expect(r.parts[0].bbox).toEqual([[0, 0, 0], [3, 3, 1]])
  })
})
