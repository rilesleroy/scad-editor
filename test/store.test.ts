import { beforeAll, expect, test, vi } from 'vitest'

// the real store, against a fake Rust server: SSE events, the file API, no worker or DOM
const fsys = new Map<string, string>()
const puts: { path: string; body: string }[] = []
const sources: { fire: (type: string, data?: unknown) => void }[] = []
let store: typeof import('../src/ui/store')
const workers: { onmessage: ((e: { data: unknown }) => void) | null }[] = []
const posted: { seq: number }[] = []

beforeAll(async () => {
  vi.stubGlobal('Worker', class { onmessage = null; constructor() { workers.push(this) } postMessage(m: { seq: number }) { posted.push(m) } })
  vi.stubGlobal('addEventListener', () => {})
  vi.stubGlobal('document', { hidden: false })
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
    if (url.pathname === '/api/files') return Response.json({ files: [...fsys.keys()].sort(), dirs: [] })
    const p = url.searchParams.get('path')!
    if (init?.method === 'PUT') { const body = String(init.body); puts.push({ path: p, body }); fsys.set(p, body); return new Response('') }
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

test('Export STL writes printed parts only: a vitamin is bought, never exported', async () => {
  fsys.set('v.scad', 'cube(1); vitamin("M3 nut") cube(1);')
  await store.refreshTree()
  await store.open('v.scad')
  const part = (name: string, kind: string) => ({ name, kind, count: 1, transforms: [], color: undefined, positions: new Float32Array(9), tri: new Int32Array(1), bbox: null, volume: 0, bodies: 1 })
  const result = { ok: true, diags: [], echo: [], tree: null, parts: [part('M3 nut', 'vitamin'), part('main', 'printed')], ghosts: [], checks: [], stats: { evalMs: 0, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 } }
  // exportStl evaluates first: answer as the worker would
  const exported = (only?: string) => {
    const p = store.exportStl(only)
    workers[0].onmessage!({ data: { type: 'eval', seq: posted.at(-1)!.seq, result } })
    return p
  }
  expect(await exported()).toEqual(['v.stl']) // the one printed part is still the file's own STL
  expect(fsys.has('v.stl')).toBe(true)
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
