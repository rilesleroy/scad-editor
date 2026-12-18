import { beforeAll, describe, expect, test, vi } from 'vitest'

// the real store, against a fake Rust server: SSE events, the file API, no worker or DOM
const fsys = new Map<string, string>()
const puts: { path: string; body: string }[] = []
const sources: { fire: (type: string, data?: unknown) => void }[] = []
let store: typeof import('../src/ui/store')
const workers: { onmessage: ((e: { data: unknown }) => void) | null }[] = []
const posted: { seq: number }[] = []
const downloads: { name: string }[] = []
// tests can hold a PUT in flight (to close the journal before it lands) or make it fail
let putGate: Promise<void> | null = null
const failPuts = new Set<string>()
let filesGate: Promise<void> | null = null
// the server's /api/files readOnly flag: undefined = an old server that doesn't send it
let serverReadOnly: boolean | undefined

beforeAll(async () => {
  vi.stubGlobal('Worker', class { onmessage = null; constructor() { workers.push(this) } postMessage(m: { seq: number; type?: string }) { if (m.type === 'bodies') return; posted.push(m) } })
  vi.stubGlobal('addEventListener', () => {})
  vi.stubGlobal('document', {
    hidden: false,
    // the project zip downloads through an <a>: record what was clicked instead of touching the DOM
    createElement(tag: string) {
      if (tag !== 'a') throw new Error(`unexpected createElement(${tag})`)
      const a = { href: '', download: '', click() { downloads.push({ name: a.download }) } }
      return a
    },
  })
  vi.stubGlobal('location', { hash: '' })
  vi.stubGlobal('history', { replaceState() {} })
  vi.stubGlobal('EventSource', class {
    on = new Map<string, (e: unknown) => void>()
    constructor() { sources.push({ fire: (type, data) => this.on.get(type)?.({ data: JSON.stringify(data) }) }) }
    addEventListener(type: string, f: (e: unknown) => void) { this.on.set(type, f) }
    close() {}
  })
  vi.stubGlobal('fetch', async (u: string, init?: RequestInit) => {
    const url = new URL(u, 'http://x')
    if (url.pathname === '/api/files') {
      const dirs = new Set([...fsys.keys()].flatMap(f => f.split('/').slice(0, -1).map((_, i, a) => a.slice(0, i + 1).join('/'))))
      const snapshot: { files: string[]; dirs: string[]; readOnly?: boolean } = { files: [...fsys.keys()].sort(), dirs: [...dirs].sort() }
      if (serverReadOnly !== undefined) snapshot.readOnly = serverReadOnly
      if (filesGate) await filesGate // a slow answer, for the out-of-order test
      return Response.json(snapshot)
    }
    const p = url.searchParams.get('path')!
    if (init?.method === 'PUT') {
      if (putGate) await putGate // a write that lands only when the test lets it
      if (failPuts.has(p)) return new Response('write refused', { status: 403 })
      const body = String(init.body); puts.push({ path: p, body }); fsys.set(p, body); return new Response('')
    }
    return fsys.has(p) ? new Response(fsys.get(p)) : new Response('no such file', { status: 404 })
  })
  store = await import('../src/ui/store')
})

const settle = () => new Promise(r => setTimeout(r, 10))

test('resync re-reads boards and schematics that changed while the event stream was down', async () => {
  fsys.set('m.scad', 'cube(1);')
  fsys.set('a.kicad_pcb', '(kicad_pcb 1)')
  fsys.set('a.kicad_sch', '(kicad_sch 1)')
  await store.refreshTree()
  expect(store.boards.get('a.kicad_pcb')).toBe('(kicad_pcb 1)')
  // edited in KiCad with no event delivered, then the server says it dropped some
  fsys.set('a.kicad_pcb', '(kicad_pcb 2)')
  fsys.set('a.kicad_sch', '(kicad_sch 2)')
  const rev = store.docsRev.value
  sources.at(-1)!.fire('scad:resync')
  await settle()
  expect(store.boards.get('a.kicad_pcb')).toBe('(kicad_pcb 2)')
  expect(store.schematics.get('a.kicad_sch')).toBe('(kicad_sch 2)')
  expect(store.docsRev.value).toBeGreaterThan(rev)
  // nothing changed: no rev bump, so views and models don't redo their work
  const again = store.docsRev.value
  sources.at(-1)!.fire('scad:resync')
  await settle()
  expect(store.docsRev.value).toBe(again)
})

test('.SCAD is a model whatever its case', async () => {
  expect(store.isModel('Bracket.SCAD')).toBe(true)
  expect(store.isModel('rc.cir')).toBe(false)
  await store.createFile('Part.SCAD')
  expect(puts.at(-1)).toEqual({ path: 'Part.SCAD', body: '// Part\n$fn = 48;\n\npart("Part") cube([20, 20, 10]);\n' })
})

test('exported STLs are downloads: printed parts only; a vitamin is bought, never exported', async () => {
  fsys.set('v.scad', 'cube(1); vitamin("M3 nut") cube(1);')
  await store.refreshTree()
  await store.open('v.scad')
  const part = (name: string, kind: string) => ({ name, kind, count: 1, transforms: [], color: undefined, positions: new Float32Array(9), tri: new Int32Array(1), bbox: null, volume: 0, bodies: 1 })
  const result = { ok: true, diags: [], echo: [], tree: null, parts: [part('M3 nut', 'vitamin'), part('main', 'printed')], ghosts: [], checks: [], stats: { evalMs: 0, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 } }
  // stlFiles evaluates first: answer as the worker would
  const exported = (only?: string) => {
    const p = store.stlFiles(only)
    workers[0].onmessage!({ data: { type: 'eval', seq: posted.at(-1)!.seq, result } })
    return p
  }
  const out = await exported()
  expect(out.base).toBe('v')
  expect(out.files.map(f => f.path)).toEqual(['v.stl']) // the one printed part is still the file's own STL
  expect(out.files[0].data.byteLength).toBeGreaterThan(84)
  expect(fsys.has('v.stl')).toBe(false) // an export is never written to the project
  // a caller that already evaluated the file passes that result in: no second worker round-trip
  const before = posted.length
  const reused = await store.stlFiles(undefined, result as never)
  expect(posted.length).toBe(before)
  expect(reused.files.map(f => f.path)).toEqual(['v.stl'])
  await expect(exported('M3 nut')).rejects.toThrow(/no printed part named "M3 nut"/)
})

test('a Parameters edit to an included file is written there, in order, latest value only', async () => {
  fsys.set('z/main.scad', 'include <dims.scad>\ncube(can_d);')
  fsys.set('z/dims.scad', 'can_d = 62; // [40:80]\ncan_h = 16;\n')
  await store.refreshTree()
  await store.open('z/main.scad')
  const before = puts.length
  // a dragged slider: one write goes out; 63.25 is overtaken by 7 while it waits; each finds its span afresh
  const first = store.setIncludedParam('z/dims.scad', 'can_d', 62.5)
  await Promise.resolve()
  const writes = [first, ...[63.25, 7].map(v => store.setIncludedParam('z/dims.scad', 'can_d', v))]
  await store.setIncludedParam('z/dims.scad', 'can_h', 18.5)
  await Promise.all(writes)
  expect(puts.slice(before).map(p => p.body)).toEqual([
    'can_d = 62.5; // [40:80]\ncan_h = 16;\n',
    'can_d = 7; // [40:80]\ncan_h = 16;\n',
    'can_d = 7; // [40:80]\ncan_h = 18.5;\n',
  ])
  expect(store.disk.get('z/dims.scad')).toBe(fsys.get('z/dims.scad'))
  expect(store.text.value).toBe('include <dims.scad>\ncube(can_d);') // the open file is untouched
})

test('partInstances("main") finds the geometry outside every part(), as the BOM row and Outliner need', async () => {
  const { run } = await import('./util')
  const r = await run('part("a") cube(1);\ncube(2);\ngroup() { sphere(1); part("b") cube(3); }\n%cube(4);')
  const ids = store.partInstances(r.tree, 'main')
  expect(ids.map(id => r.nodes.get(id)!.op)).toEqual(['cube', 'sphere'])
  expect(store.partInstances(r.tree, 'a')).toHaveLength(1)
})

// --- project.json / part.json --------------------------------------------------------

const evalResult = (parts: unknown[]) => ({ ok: true, diags: [], echo: [], tree: null, parts, ghosts: [], checks: [], stats: { evalMs: 0, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 } })
const printed = (name: string, kind = 'printed') => ({ name, kind, count: 1, transforms: [], color: undefined, positions: new Float32Array(9).fill(name.length), tri: new Int32Array(1), bbox: null, volume: 0, bodies: 1 })
const answer = (type: string, seq: number, parts: unknown[]) => workers[0].onmessage!({ data: { type, seq, result: evalResult(parts) } })

test('no manifests: no projects or declared parts, and the scoped file list is the file list itself', async () => {
  await store.refreshTree()
  expect(store.projects.value).toEqual([])
  expect(store.partsByModel.value.size).toBe(0)
  expect(store.manifestErrors.value).toEqual([])
  expect(store.scopedFiles.value).toBe(store.files.value)
  expect(store.scopedDirs.value).toBe(store.dirs.value)
  expect(store.projectTree.value).toEqual([]) // no project: no tree and no libraries
  expect(store.projectLibs.value).toEqual([])
  expect(store.declaredParts('m.scad', null)).toBeNull()
})

test('projectActionsAvailable follows the server readOnly flag; a missing flag means unavailable', async () => {
  serverReadOnly = undefined // an old server that doesn't send the flag
  await store.refreshTree()
  expect(store.projectActionsAvailable.value).toBe(false)
  serverReadOnly = false // Node/Rust servers
  await store.refreshTree()
  expect(store.projectActionsAvailable.value).toBe(true)
  serverReadOnly = true // Go read-only demo
  await store.refreshTree()
  expect(store.projectActionsAvailable.value).toBe(false)
  serverReadOnly = undefined
  await store.refreshTree()
  expect(store.projectActionsAvailable.value).toBe(false)
})

test('refreshTree({reloadManifests}) re-reads cached manifests, so lifecycle changes never show stale names or archive flags', async () => {
  serverReadOnly = false
  fsys.set('ren/project.json', '{"name": "Before", "archived": false}')
  fsys.set('ren/ren.scad', 'cube(1);')
  await store.refreshTree({ reloadManifests: true })
  expect(store.projects.value.map(p => [p.dir, p.name, p.archived])).toEqual([['ren', 'Before', false]])
  // the server rewrites project.json; a plain refresh keeps the cached manifest
  fsys.set('ren/project.json', '{"name": "After", "archived": false}')
  await store.refreshTree()
  expect(store.projects.value[0].name).toBe('Before') // stale cache
  await store.refreshTree({ reloadManifests: true })
  expect(store.projects.value[0].name).toBe('After')
  expect(store.projects.value[0].archived).toBe(false)
  // archive flags reload too
  fsys.set('ren/project.json', '{"name": "After", "archived": true}')
  await store.refreshTree({ reloadManifests: true })
  expect(store.projects.value[0].archived).toBe(true)
  fsys.delete('ren/project.json'); fsys.delete('ren/ren.scad')
  serverReadOnly = undefined
  await store.refreshTree()
})

test('project.json scopes the file list; a file of another project brings it along, a shared one does not', async () => {
  fsys.set('chair/project.json', '{"name": "Chair", "models": ["seat", "../chair_mp"], "lib": ["../shared"]}')
  fsys.set('chair/seat/seat.scad', 'cube(1);')
  fsys.set('chair_mp/chair_mp.scad', 'cube(2);')
  fsys.set('desk/project.json', '{}')
  fsys.set('desk/top/top.scad', 'cube(3);')
  fsys.set('shared/s.scad', 'module s() cube(1);')
  await store.refreshTree()
  expect(store.projects.value.map(p => [p.dir, p.name, p.models])).toEqual([['chair', 'Chair', ['chair/seat', 'chair_mp']], ['desk', 'desk', ['desk/top']]])
  await store.open('m.scad')
  await store.setActiveProject('chair')
  expect(store.active.value).toBe('chair/seat/seat.scad') // the open file was outside: the project's first model
  expect(store.scopedFiles.value).toEqual(['chair/project.json', 'chair/seat/seat.scad', 'chair_mp/chair_mp.scad', 'shared/s.scad'])
  expect(store.scopedDirs.value).toEqual(['chair', 'chair/seat', 'chair_mp', 'shared'])
  // the sidebar tree: one node per model folder with its non-empty groups; libraries are listed apart
  expect(store.projectTree.value.map((g: { dir: string; label: string; entry: string | null; groups: { key: string; files: string[] }[] }) => [g.dir, g.label, g.entry, g.groups.map(x => [x.key, x.files])])).toEqual([
    ['chair/seat', 'seat', 'chair/seat/seat.scad', [['model', ['chair/seat/seat.scad']]]],
    ['chair_mp', 'chair_mp', 'chair_mp/chair_mp.scad', [['model', ['chair_mp/chair_mp.scad']]]],
  ])
  expect(store.projectLibs.value).toEqual([{ dir: 'shared', label: 'shared', files: ['shared/s.scad'] }])
  // a switch whose first model cannot be opened keeps the previous project, not a half-applied one
  store.autosave.value = false
  store.text.value = 'edited'
  store.dirty.value = true
  vi.stubGlobal('confirm', () => false)
  await store.setActiveProject('desk')
  expect(store.activeProject.value).toBe('chair')
  expect(store.active.value).toBe('chair/seat/seat.scad')
  expect(store.toast.value).toMatch(/could not open desk\/top\/top\.scad/)
  store.dirty.value = false
  store.text.value = store.disk.get('chair/seat/seat.scad')!
  store.autosave.value = true
  await store.open('desk/top/top.scad')
  expect(store.activeProject.value).toBe('desk')
  await store.open('shared/s.scad')
  expect(store.activeProject.value).toBe('desk')
  await store.setActiveProject(null)
  expect(store.scopedFiles.value).toBe(store.files.value)
  expect(store.active.value).toBe('shared/s.scad')
  for (const f of [...fsys.keys()]) if (/^(chair|desk|shared|chair_mp)\//.test(f)) fsys.delete(f)
  await store.refreshTree()
  expect(store.projects.value).toEqual([])
})

test('loadProject opens the restored project’s first model, not the tree’s alphabetical first', async () => {
  fsys.set('lp/project.json', '{"models": ["zed", "alp"]}')
  fsys.set('lp/zed/zed.scad', 'cube(1);')
  fsys.set('lp/alp/alp.scad', 'cube(2);')
  store.activeProject.value = 'lp'
  await store.loadProject()
  expect(store.active.value).toBe('lp/zed/zed.scad')
  await new Promise(r => setTimeout(r, 40)) // let loadCatalog's delayed evaluation fire before the next test
  for (const f of [...fsys.keys()]) if (f.startsWith('lp/')) fsys.delete(f)
  store.activeProject.value = null
  await store.refreshTree()
})

test('an out-of-order tree response never replaces a newer tree', async () => {
  let release!: () => void
  filesGate = new Promise<void>(r => { release = r })
  const stale = store.refreshTree() // reads the tree as it is now, but answers late
  await Promise.resolve()
  filesGate = null
  fsys.set('only-new.scad', 'cube(1);')
  await store.refreshTree()
  release()
  await stale
  expect(store.files.value).toContain('only-new.scad')
  fsys.delete('only-new.scad')
  await store.refreshTree()
})

test('a project zip holds only the project’s files, is named after its folder, and evaluates the model once', async () => {
  fsys.set('zp/project.json', '{}')
  fsys.set('zp/zp.scad', 'cube(1);')
  fsys.set('outside.scad', 'cube(9);')
  await store.refreshTree()
  await store.open('zp/zp.scad')
  await store.setActiveProject('zp')
  const blobs: Blob[] = []
  const create = URL.createObjectURL, revoke = URL.revokeObjectURL
  URL.createObjectURL = (b: Blob | MediaSource) => { if (b instanceof Blob) blobs.push(b); return 'blob:zip' }
  URL.revokeObjectURL = () => {}
  try {
    const before = posted.length
    const zipping = store.exportProjectZip()
    await settle()
    answer('result', posted.at(-1)!.seq, [printed('main')])
    expect(await zipping).toBe('zp_project.zip')
    expect(posted.length).toBe(before + 1) // one evaluation feeds the BOM and the STL
    const { unzipSync } = await import('fflate')
    const keys = Object.keys(unzipSync(new Uint8Array(await blobs[0].arrayBuffer()))).sort()
    expect(keys).toEqual(['exports/bom/zp_bom.csv', 'exports/bom/zp_shopping.txt', 'exports/stl/zp.stl', 'zp/project.json', 'zp/zp.scad'])
  } finally {
    URL.createObjectURL = create
    URL.revokeObjectURL = revoke
  }
  fsys.delete('zp/project.json'); fsys.delete('zp/zp.scad'); fsys.delete('outside.scad')
  await store.setActiveProject(null)
  await store.refreshTree()
})

test('part.json: exported STLs are only declared parts, named <model>-<part>.stl; a module part is evaluated alone, off screen', async () => {
  fsys.set('box/box.scad', 'module lid() cube(1);\npart("case") cube(2);\npart("extra") cube(3);\n')
  fsys.set('box/part.json', JSON.stringify({ parts: [{ name: 'case' }, { name: 'lid' }, { name: 'ref', export: 'none' }, { name: 'ghost' }] }))
  await store.refreshTree()
  expect(store.partsByModel.value.get('box/box.scad')!.map(d => d.name)).toEqual(['case', 'lid', 'ref', 'ghost'])
  await store.open('box/box.scad')
  const shown = evalResult([printed('case'), printed('extra'), printed('M3', 'vitamin')])
  expect(store.declaredParts('box/box.scad', shown as never)!.map(d => [d.name, d.status])).toEqual([['case', 'part'], ['lid', 'module'], ['ref', 'missing'], ['ghost', 'missing']])

  const before = posted.length
  const p = store.stlFiles('lid')
  answer('result', posted.at(-1)!.seq, shown.parts)
  await settle()
  const side = posted.at(-1) as unknown as { side: boolean; seq: number; entry: string; files: Record<string, string> }
  expect(posted.length).toBe(before + 2)
  expect(side.side).toBe(true)
  expect(side.entry).toBe('box/box.scad')
  expect(side.files['box/box.scad']).toBe('module lid() cube(1);\n' + ' '.repeat(21) + '\n' + ' '.repeat(22) + '\n\npart("lid") lid();\n')
  const shownBefore = store.shown.value
  answer('side', side.seq, [printed('lid')])
  const one = await p
  expect(one.base).toBe('box/box')
  expect(one.files.map(f => f.path)).toEqual(['box/box-lid.stl'])
  expect(one.files[0].data.byteLength).toBeGreaterThan(84)
  expect(store.shown.value).toBe(shownBefore) // the side evaluation never replaced the model on screen
  expect(fsys.has('box/box-lid.stl')).toBe(false) // downloaded, never written to the project

  const ex = (only?: string) => { const q = store.stlFiles(only); answer('result', posted.at(-1)!.seq, shown.parts); return q }
  await expect(ex('ref')).rejects.toThrow(/"ref" is declared with export "none"/)
  await expect(ex('nope')).rejects.toThrow(/declares no part named "nope" \(declared: case, lid, ref, ghost\)/)
  await expect(ex('ghost')).rejects.toThrow(/has no part\("ghost"\) and no module ghost\(\)/)
  const n = posted.length
  await expect(ex()).rejects.toThrow(/ghost/) // all or nothing: one missing part fails the export before any mesh is made
  expect(posted.length).toBe(n + 1) // only the evaluation: no module was run, so no part was built
  expect(fsys.has('box/box-case.stl')).toBe(false)

  fsys.set('box/part.json', JSON.stringify({ parts: [{ name: 'case' }] }))
  sources.at(-1)!.fire('scad:file', { path: 'box/part.json', kind: 'change' })
  await settle()
  expect(store.partsByModel.value.get('box/box.scad')!.map(d => d.name)).toEqual(['case'])
  const caseOnly = await ex()
  expect(caseOnly.files.map(f => f.path)).toEqual(['box/box-case.stl'])
  expect(fsys.has('box/box_extra.stl') || fsys.has('box/box_case.stl')).toBe(false)

  fsys.delete('box/part.json')
  sources.at(-1)!.fire('scad:file', { path: 'box/part.json', kind: 'unlink' })
  await settle()
  expect(store.partsByModel.value.size).toBe(0)
  const all = await ex()
  expect(all.files.map(f => f.path)).toEqual(['box/box_case.stl', 'box/box_extra.stl']) // back to every part(), named as before
  expect(fsys.has('box/box_case.stl')).toBe(false)
})

test('a broken manifest is reported, never thrown', async () => {
  fsys.set('bad/bad.scad', 'cube(1);')
  fsys.set('bad/part.json', '{"parts": [{"name": 1}]}')
  await store.refreshTree()
  expect(store.manifestErrors.value).toEqual([{ file: 'bad/part.json', message: 'parts[0]: "name" must be a non-empty string' }])
  expect(store.partsByModel.value.size).toBe(0)
  fsys.delete('bad/part.json')
  await store.refreshTree()
  expect(store.manifestErrors.value).toEqual([])
})

test('applyFile journals the pre-image before the write lands, so a late write is still undoable', async () => {
  fsys.set('late/late.scad', 'old')
  await store.refreshTree()
  store.active.value = null // no file open: revert's final evaluation is a no-op
  let release!: () => void
  putGate = new Promise<void>(r => { release = r })
  store.beginJournal()
  const pending = store.applyFile('late/late.scad', 'new')
  const j = store.endJournal()
  // the journal closed while the PUT was still in flight, yet the pre-image is already recorded
  expect(j.get('late/late.scad')).toBe('old')
  release()
  await pending
  putGate = null
  expect(fsys.get('late/late.scad')).toBe('new')
  await store.revert(j)
  expect(fsys.get('late/late.scad')).toBe('old')
  expect(store.disk.get('late/late.scad')).toBe('old')

  // a write that throws leaves no journal entry behind: there is nothing to undo
  store.beginJournal()
  failPuts.add('late/late.scad')
  await expect(store.applyFile('late/late.scad', 'nope')).rejects.toThrow(/write refused/)
  failPuts.delete('late/late.scad')
  expect(store.endJournal().has('late/late.scad')).toBe(false)
  expect(fsys.get('late/late.scad')).toBe('old')
})

test('the editor refuses to write text over a non-text file', async () => {
  await expect(store.writeFile('model.stl', 'oops')).rejects.toThrow(/not a text file/)
  await expect(store.applyFile('model.stl', 'oops')).rejects.toThrow(/not a text file/)
  store.active.value = 'model.stl'
  store.text.value = 'oops'
  await expect(store.save()).rejects.toThrow(/not a text file/)
  store.active.value = null
  expect(fsys.has('model.stl')).toBe(false) // nothing reached the server
})

describe('evaluateForVerification (side seam)', () => {
  const sideReq = () => posted.at(-1) as unknown as { side: boolean; seq: number; entry: string; files: Record<string, string> }

  test('evaluates without touching the editor, hash, busy state or viewport', async () => {
    fsys.set('ver.scad', 'cube(1);')
    await store.refreshTree()
    await store.open('ver.scad')
    const mainSeq = (posted.at(-1) as { seq: number }).seq
    const shownBefore = store.shown.value, resultBefore = store.result.value, activeBefore = store.active.value, busyBefore = store.busy.value
    const logBefore = store.evalLog.value.length, hlBefore = store.highlight.value
    const hashBefore = (globalThis as unknown as { location: { hash: string } }).location.hash
    const before = posted.length
    const p = store.evaluateForVerification('ver.scad')
    expect(posted.length).toBe(before + 1)
    const side = sideReq()
    expect(side.side).toBe(true)
    expect(side.entry).toBe('ver.scad')
    expect(side.files['ver.scad']).toBe('cube(1);')
    answer('side', side.seq, [printed('main')])
    const r = await p
    expect(r?.ok).toBe(true)
    expect(store.active.value).toBe(activeBefore) // no switching
    expect(store.shown.value).toBe(shownBefore) // no new shown model
    expect(store.result.value).toBe(resultBefore)
    expect(store.busy.value).toBe(busyBefore)
    expect(store.evalLog.value.length).toBe(logBefore) // no main eval log appended
    expect(store.highlight.value).toEqual(hlBefore) // selection untouched
    expect((globalThis as unknown as { location: { hash: string } }).location.hash).toBe(hashBefore) // hash untouched
    answer('result', mainSeq, [printed('main')]) // clear the open() eval's waiter
    await settle()
  })

  test('uses the active buffer snapshot for the open file, disk for every other dependency', async () => {
    fsys.set('buf.scad', 'cube(1);').set('lib/dep.scad', 'module l() cube(1);')
    await store.refreshTree()
    await store.open('buf.scad')
    const mainSeq = (posted.at(-1) as { seq: number }).seq
    store.text.value = 'cube(99);'
    store.dirty.value = true
    const p = store.evaluateForVerification('buf.scad')
    const side = sideReq()
    expect(side.files['buf.scad']).toBe('cube(99);') // buffer, not disk
    expect(side.files['lib/dep.scad']).toBe('module l() cube(1);') // disk
    store.dirty.value = false
    answer('side', side.seq, [])
    await p
    answer('result', mainSeq, [])
    await settle()
  })

  test('a non-model or missing entry resolves null without asking the worker', async () => {
    const before = posted.length
    expect(await store.evaluateForVerification('nope.cir')).toBeNull()
    expect(await store.evaluateForVerification('missing.scad')).toBeNull()
    expect(posted.length).toBe(before)
  })

  test('aborting removes the side waiter: a late reply is ignored', async () => {
    fsys.set('abort.scad', 'cube(1);')
    await store.refreshTree()
    await store.open('abort.scad')
    const mainSeq = (posted.at(-1) as { seq: number }).seq
    const ctrl = new AbortController()
    const p = store.evaluateForVerification('abort.scad', ctrl.signal)
    const seq = (posted.at(-1) as { seq: number }).seq
    ctrl.abort()
    expect(await p).toBeNull()
    answer('side', seq, [printed('main')]) // lands after the abort: must not throw or hang
    await settle()
    answer('result', mainSeq, [])
    await settle()
  })
})
