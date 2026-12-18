import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'
import { summarizeVerification } from '../src/agent/verification'
import { verificationLimits, verifyFiles } from '../src/agent/tools'

// --- summarizeVerification: pure verdict folding -------------------------------------------

describe('summarizeVerification', () => {
  const passed = (p: string) => ({ path: p, status: 'passed' as const, details: [] })
  const failed = (p: string) => ({ path: p, status: 'failed' as const, details: ['error'] })
  const unverified = (p: string) => ({ path: p, status: 'unverified' as const, details: [] })

  test('empty changes are unverified, with the repairs count untouched', () => {
    expect(summarizeVerification([], 0)).toEqual({ status: 'unverified', files: [], repairs: 0 })
    expect(summarizeVerification([], 2).repairs).toBe(2)
  })

  test('all passed is a pass', () => {
    const r = summarizeVerification([passed('a.scad'), passed('b.scad')], 1)
    expect(r.status).toBe('passed')
    expect(r.files).toHaveLength(2)
    expect(r.repairs).toBe(1)
  })

  test('failed takes priority over passed and unverified', () => {
    expect(summarizeVerification([passed('a'), failed('b')], 0).status).toBe('failed')
    expect(summarizeVerification([unverified('a'), failed('b')], 0).status).toBe('failed')
  })

  test('any unverified keeps the whole run unverified: we never claim a pass we did not establish', () => {
    expect(summarizeVerification([passed('a'), unverified('b')], 0).status).toBe('unverified')
    expect(summarizeVerification([unverified('a')], 0).status).toBe('unverified')
  })
})

// --- verifyFiles: against a fake store whose open/dirty/evalNow behave like the real ones ----

const st = vi.hoisted(() => ({
  files: new Map<string, string>(),
  active: { value: null as string | null },
  dirty: { value: false },
  opened: [] as string[],
  evals: new Map<string, unknown>(),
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
  boards: new Map(), schematics: new Map(),
  files: { get value() { return [...st.files.keys()].sort() } },
  scopedFiles: { get value() { return [...st.files.keys()].sort().filter(st.scope) } },
  applyFile: async (p: string, next: string) => { st.files.set(p, next) },
  open: (p: string) => { st.opened.push(p); if (!st.dirty.value) st.active.value = p },
  // the side seam: resolves per-file; never opens or switches, so st.opened stays untouched
  evaluateForVerification: async (p: string) => st.evals.get(p) ?? null,
}))

const ok = (over: Record<string, unknown> = {}) => ({ ok: true, diags: [], parts: [], checks: [], echo: [], stats: { evalMs: 0, geomMs: 0, nodes: 0 }, ...over })
const err = (message: string) => ({ ok: false, diags: [{ severity: 'error', span: { file: 'a.scad', start: 0, end: 1 }, message }], parts: [], checks: [], echo: [], stats: { evalMs: 0, geomMs: 0, nodes: 0 } })

beforeEach(() => {
  st.files.clear(); st.opened.length = 0; st.evals.clear(); st.scope = () => true
  st.active.value = null; st.dirty.value = false; st.project.value = null
})

afterEach(() => {
  verificationLimits.evalMs = 30_000
})

describe('verifyFiles: .scad models', () => {
  test('a clean model passes with no details', async () => {
    st.files.set('a.scad', 'cube(1);')
    st.evals.set('a.scad', ok())
    expect(await verifyFiles(['a.scad'])).toEqual([{ path: 'a.scad', status: 'passed', details: [] }])
  })

  test('an evaluation with errors fails and reports them', async () => {
    st.files.set('a.scad', 'cube(1);')
    st.evals.set('a.scad', err('undefined variable x'))
    const [v] = await verifyFiles(['a.scad'])
    expect(v.status).toBe('failed')
    expect(v.details.join(' ')).toContain('error')
    expect(v.details.join(' ')).toContain('undefined variable x')
  })

  test('a failing check fails, warnings alone still pass with details', async () => {
    st.files.set('a.scad', 'cube(1);')
    st.evals.set('a.scad', ok({ checks: [{ label: 'one body', pass: false }], diags: [{ severity: 'warning', span: { file: 'a.scad', start: 0, end: 1 }, message: 'narrow' }] }))
    expect((await verifyFiles(['a.scad']))[0].status).toBe('failed')
    st.evals.set('a.scad', ok({ diags: [{ severity: 'warning', span: { file: 'a.scad', start: 0, end: 1 }, message: 'narrow' }] }))
    const [v] = await verifyFiles(['a.scad'])
    expect(v.status).toBe('passed')
    expect(v.details[0]).toContain('warning')
  })

  test('missing files are unverified, never last-good', async () => {
    const [v] = await verifyFiles(['nope.scad'])
    expect(v).toEqual({ path: 'nope.scad', status: 'unverified', details: expect.any(Array) })
    expect(v.details[0]).toMatch(/no such file|no file text/)
  })

  test('KiCad files are unverified (read-only)', async () => {
    const [v] = await verifyFiles(['b.kicad_pcb'])
    expect(v.status).toBe('unverified')
    expect(v.details[0]).toContain('KiCad')
  })

  test('with a project active, files outside it are unverified', async () => {
    st.files.set('chair/seat.scad', 'cube(1);').set('parts/screw.scad', 'cylinder(1);')
    st.project.value = { dir: 'chair', name: 'Chair', description: '', models: [], lib: [] }
    const [v] = await verifyFiles(['parts/screw.scad'])
    expect(v.status).toBe('unverified')
    expect(v.details[0]).toContain('outside the active project')
  })

  test('a dirty open file blocks switching to another file, but not verifying the active buffer', async () => {
    st.files.set('a.scad', 'cube(1);').set('b.scad', 'cube(2);')
    st.evals.set('a.scad', ok()).set('b.scad', ok())
    st.active.value = 'a.scad'; st.dirty.value = true
    expect((await verifyFiles(['b.scad']))[0].status).toBe('unverified') // cannot safely switch
    expect((await verifyFiles(['a.scad']))[0].status).toBe('passed') // active buffer is fine
  })

  test('verification never opens or switches files; the editor state is untouched', async () => {
    st.files.set('a.scad', 'cube(1);').set('b.scad', 'cube(2);')
    st.evals.set('a.scad', ok()).set('b.scad', ok())
    st.active.value = 'a.scad'
    await verifyFiles(['b.scad'])
    expect(st.opened).toEqual([]) // no open() call at all
    expect(st.active.value).toBe('a.scad') // nothing switched
  })

  test('aborting marks the rest unverified and stops early', async () => {
    st.files.set('a.scad', 'cube(1);').set('b.scad', 'cube(2);')
    st.evals.set('a.scad', ok()).set('b.scad', ok())
    const ctrl = new AbortController()
    ctrl.abort()
    const out = await verifyFiles(['a.scad', 'b.scad'], ctrl.signal)
    expect(out).toHaveLength(2)
    expect(out.every(v => v.status === 'unverified')).toBe(true)
    expect(st.opened).toHaveLength(0) // nothing was evaluated
  })

  test('an evaluation that never settles times out to unverified', async () => {
    st.files.set('a.scad', 'cube(1);')
    st.evals.set('a.scad', new Promise(() => {}))
    verificationLimits.evalMs = 20
    const [v] = await verifyFiles(['a.scad'])
    expect(v.status).toBe('unverified')
    expect(v.details[0]).toContain('timed out')
  })
})

describe('verifyFiles: netlists', () => {
  test('a parseable, simulatable netlist passes', async () => {
    st.files.set('div.cir', 'divider\nV1 in 0 10\nR1 in out 1k\nR2 out 0 3k\n.op\n.end\n')
    const [v] = await verifyFiles(['div.cir'])
    expect(v.status).toBe('passed')
    expect(v.details).toEqual([])
  })

  test('a netlist with errors fails with them', async () => {
    st.files.set('bad.cir', 'bad\nV1 in 0 1\nR1 in 0 abc\n.op\n')
    const [v] = await verifyFiles(['bad.cir'])
    expect(v.status).toBe('failed')
    expect(v.details.join(' ')).toContain('error')
  })
})

describe('verifyFiles: library files', () => {
  test('a library included by a model is verified through that model', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <../lib/tools.scad>\ncube(1);')
    st.files.set('lib/tools.scad', 'module box() cube(1);')
    st.evals.set('mod/main.scad', ok())
    const [v] = await verifyFiles(['lib/tools.scad'])
    expect(v.status).toBe('passed')
    expect(v.details[0]).toContain('mod/main.scad')
  })

  test('a library whose dependent model fails is failed, with the dependent named', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <../lib/tools.scad>\ncube(1);')
    st.files.set('lib/tools.scad', 'module box() cube(1);')
    st.evals.set('mod/main.scad', err('boom'))
    const [v] = await verifyFiles(['lib/tools.scad'])
    expect(v.status).toBe('failed')
    expect(v.details.join(' ')).toContain('mod/main.scad')
    expect(v.details.join(' ')).toContain('boom')
  })

  test('a library with a parse error is failed', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: [], lib: ['lib'] }
    st.files.set('lib/tools.scad', 'module box( cube(1);')
    const [v] = await verifyFiles(['lib/tools.scad'])
    expect(v.status).toBe('failed')
    expect(v.details.join(' ')).toContain('parse error')
  })

  test('a library nothing includes is unverified, never a false pass', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'cube(1);')
    st.files.set('lib/tools.scad', 'module box() cube(1);')
    const [v] = await verifyFiles(['lib/tools.scad'])
    expect(v.status).toBe('unverified')
    expect(v.details[0]).toContain('library')
  })

  test('a library reached transitively is verified through the model that includes it', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <../lib/a.scad>\ncube(1);')
    st.files.set('lib/a.scad', 'include <b.scad>\nmodule a() cube(1);')
    st.files.set('lib/b.scad', 'module b() cube(1);')
    st.evals.set('mod/main.scad', ok())
    const [v] = await verifyFiles(['lib/b.scad'])
    expect(v.status).toBe('passed')
    expect(v.details[0]).toContain('mod/main.scad')
  })

  test('an include resolved by the root-relative fallback still reaches the library', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <lib/c.scad>\ncube(1);') // root-relative, not under mod/
    st.files.set('lib/c.scad', 'module c() cube(1);')
    st.evals.set('mod/main.scad', ok())
    const [v] = await verifyFiles(['lib/c.scad'])
    expect(v.status).toBe('passed')
    expect(v.details[0]).toContain('mod/main.scad')
  })

  test('a broken transitive consumer fails the library it depends on, naming the model', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <../lib/a.scad>\ncube(1);')
    st.files.set('lib/a.scad', 'include <b.scad>\nmodule a() cube(1);')
    st.files.set('lib/b.scad', 'module b() cube(1);')
    st.evals.set('mod/main.scad', err('boom'))
    const [v] = await verifyFiles(['lib/b.scad'])
    expect(v.status).toBe('failed')
    expect(v.details.join(' ')).toContain('mod/main.scad')
    expect(v.details.join(' ')).toContain('boom')
  })

  test('an unresolved include in the graph means coverage cannot be established: unverified, not a pass', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['mod'], lib: ['lib'] }
    st.files.set('mod/main.scad', 'include <../lib/a.scad>\ninclude <missing.scad>\ncube(1);')
    st.files.set('lib/a.scad', 'module a() cube(1);')
    st.evals.set('mod/main.scad', ok())
    const [v] = await verifyFiles(['lib/a.scad'])
    expect(v.status).toBe('unverified')
    expect(v.details.join(' ')).toContain('coverage')
  })

  test('an unparseable project model makes coverage unverifiable: unverified, not a false pass', async () => {
    st.project.value = { dir: 'proj', name: 'Proj', description: '', models: ['good', 'broken'], lib: ['lib'] }
    st.files.set('good/main.scad', 'include <../lib/tools.scad>\ncube(1);')
    st.files.set('broken/main.scad', 'module box( cube(1);') // parse errors: cannot claim complete coverage
    st.files.set('lib/tools.scad', 'module box() cube(1);')
    st.evals.set('good/main.scad', ok())
    const [v] = await verifyFiles(['lib/tools.scad'])
    expect(v.status).toBe('unverified')
    expect(v.details.join(' ')).toContain('coverage')
  })
})
