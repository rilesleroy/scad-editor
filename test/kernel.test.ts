import { describe, expect, test } from 'vitest'
import { kernel, run } from './util'
import { evaluate, evaluateAsync } from '../src/kernel/run'
import { Aborted, hashKey, isAborted, triangles } from '../src/kernel/geometry'
import { makeKernelWorker, type BodiesReply, type EvalRequest, type WorkerReply } from '../src/kernel/worker'
import * as M from '../src/lang/matrix'

const size = (b: [number[], number[]] | null) => b![1].map((x, i) => x - b![0][i])
const checks = async (src: string) => (await run(src)).checks.map(c => [c.label, c.pass, c.detail])
const waitFor = async (f: () => boolean, ms = 20_000) => {
  const t = Date.now()
  while (!f()) {
    if (Date.now() - t > ms) throw new Error('timed out waiting')
    await new Promise(r => setTimeout(r, 5))
  }
}

/** A large single part: N disjoint cubes, one cached producer called N times (the provenance worst case). */
const bodiesSrc = (n: number) => `part("p") for (i = [0:${n - 1}]) translate([i * 3, 0, 0]) cube(1);`

describe('geometry queries', () => {
  test('gap() is exact at any distance and terminates for empty parts', async () => {
    const r = await checks(`
      part("a") cube(1);
      part("far") translate([2000, 0, 0]) cube(1);
      part("near") translate([5, 0, 0]) cube(1);
      part("ring") difference() { cylinder(r = 50, h = 1, $fn = 64); translate([0, 0, -1]) cylinder(r = 40, h = 3, $fn = 64); }
      part("empty") difference() { cube(1); cube(3, center = true); }
      check("far", gap("a", "far") > 1500);
      check("near", gap("a", "near") == 4);
      check("ring", gap("ring", "a") > 38 && gap("ring", "a") < 40);
      check("empty", gap("a", "empty") > 0);
    `)
    expect(r.map(c => c[1])).toEqual([true, true, true, true])
  })
  test('gap() stays fast and exact for dense parts offset on two axes', async () => {
    // 45 degrees is a vertex direction of the 128-gon, so the gap is between the rings that straddle the equator
    const t = performance.now()
    const r = await checks(`
      part("a") sphere(10, $fn = 128);
      part("b") translate([50, 50, 0]) sphere(10, $fn = 128);
      check("g", abs(gap("a", "b") - (50 * sqrt(2) - 20 * sin(180 * 31.5 / 64))) < 1e-9);
    `)
    expect(r[0][1]).toBe(true)
    expect(performance.now() - t).toBeLessThan(2000) // was 11.7 s
  })
  test('comparison checks evaluate their operands once', async () => {
    const r = await run('part("a") cube(1); function v() = echo("q") volume("a"); check("c", v() == 1);')
    expect(r.checks[0].pass).toBe(true)
    expect(r.echo.filter(e => e.includes('"q"'))).toHaveLength(1)
  })
  test('failed comparison checks report both operands', async () => {
    expect(await checks('part("a") cube(2); check("v", volume("a") < 1);')).toEqual([['v', false, 'volume("a") = 8, want < 1']])
  })
})

describe('parts', () => {
  test('part()s inside modules are split out; other geometry is main', async () => {
    const r = await run('module layout() { part("a") cube(1); translate([5, 0, 0]) part("b") cube(2); sphere(1); } layout(); check("a", volume("a") == 1);')
    expect(r.parts.map(p => p.name)).toEqual(['a', 'b', 'main'])
    expect(r.parts[1].volume).toBeCloseTo(8)
    expect(r.parts[1].bbox![0][0]).toBeCloseTo(5)
    expect(r.checks[0].pass).toBe(true)
  })
  test('same-named part()s are one part, so export writes one file and queries see all of it', async () => {
    const r = await run('for (i = [0:2]) part("leg") translate([i * 10, 0, 0]) cube(1); check("v", abs(volume("leg") - 3) < 1e-9);')
    expect(r.parts.map(p => [p.name, p.bodies])).toEqual([['leg', 3]])
    expect(r.parts[0].volume).toBeCloseTo(3)
    expect(r.checks[0].pass).toBe(true)
  })
  test('a part() under % does not make its parent warn', async () => {
    const r = await run('difference() { cube(5); %part("x") cube(1); }')
    expect(r.diags.filter(d => d.severity === 'warning')).toEqual([])
    expect(r.parts.map(p => p.name)).toEqual(['main'])
  })
})

describe('OpenSCAD geometry semantics', () => {
  const ring = (pre: string) => run(`rotate_extrude(${pre}$fn = 32) translate([10, 0]) square(2);`)

  test('rotate_extrude with a negative angle sweeps clockwise and stays outside-out', async () => {
    const p = (await ring('angle = -90, ')).parts[0]
    expect(p.volume).toBeGreaterThan(0)
    expect(p.bbox![1][1]).toBeCloseTo(0)
    expect(p.bbox![0][1]).toBeCloseTo(-12)
  })
  test('rotate_extrude(angle = 0) builds nothing', async () => {
    expect((await ring('angle = 0, ')).parts).toEqual([])
  })
  test('rotate_extrude spreads $fn over a partial sweep', async () => {
    // 8 slices of a square: 4 sides x 8 x 2 + 2 square end caps
    expect((await ring('angle = 90, ')).parts[0].tri.length).toBe(68)
  })
  test('rotate_extrude accepts a profile left of the axis', async () => {
    const right = (await ring('')).parts[0]
    const left = (await run('rotate_extrude($fn = 32) translate([-12, 0]) square(2);')).parts[0]
    expect(left.volume).toBeCloseTo(right.volume)
    const quarter = (await run('rotate_extrude(angle = 90, $fn = 32) translate([-12, 0]) square(2);')).parts[0]
    expect(quarter.bbox![0].slice(0, 2).map(x => Math.round(x))).toEqual([-12, -12])
    expect(quarter.bbox![1].slice(0, 2).map(x => Math.round(x))).toEqual([0, 0])
  })
  test('resize(auto) uses the scale of the largest new size, shrinking too', async () => {
    expect(size((await run('resize([5, 0, 0], auto = true) cube(10);')).parts[0].bbox)).toEqual([5, 5, 5])
    expect(size((await run('resize([10, 0, 0], auto = true) cube([20, 10, 5]);')).parts[0].bbox)).toEqual([10, 5, 2.5])
    expect(size((await run('resize([40, 0, 0], auto = [true, false, true]) cube([20, 10, 5]);')).parts[0].bbox)).toEqual([40, 10, 10])
    // 2D: z is ignored when picking the largest new size
    expect(size((await run('resize([5, 0, 10], auto = true) square([20, 10]);')).parts[0].bbox).slice(0, 2)).toEqual([5, 2.5])
  })
  test('polyhedron triangulates concave faces instead of fanning them', async () => {
    const pts = [[0, 0], [2, 0], [2, 1], [1, 1], [1, 2], [0, 2]]
    const points = [...pts.map(p => [...p, 0]), ...pts.map(p => [...p, 1])]
    const faces = [[2, 1, 0, 5, 4, 3], [8, 9, 10, 11, 6, 7], ...[0, 1, 2, 3, 4, 5].map(i => [i, (i + 1) % 6, ((i + 1) % 6) + 6, i + 6])]
    const p = (await run(`polyhedron(${JSON.stringify(points)}, ${JSON.stringify(faces)});`)).parts[0]
    expect(p.volume).toBeCloseTo(3)
    // no triangle may cover the notch at x > 1, y > 1
    for (let t = 0; t < p.positions.length; t += 9) {
      const c = [0, 1].map(k => (p.positions[t + k] + p.positions[t + 3 + k] + p.positions[t + 6 + k]) / 3)
      expect(c[0] > 1 && c[1] > 1, `triangle centroid ${c}`).toBe(false)
    }
  })
})

test('gap() stays exact for dense parts at a designed clearance', async () => {
  const r = await run('part("a") cylinder(r=50,h=10,$fn=256); part("b") translate([3,2,15]) cylinder(r=20,h=10,$fn=256); check("ge", gap("a","b") >= 5); check("eq", gap("a","b") == 5);')
  expect(r.checks.map(c => [c.label, c.pass])).toEqual([['ge', true], ['eq', true]])
})

describe('lazy bodies', () => {
  test('bodies:false decomposes nothing up front; bodyCount() counts on demand and caches by part name', async () => {
    const k = await kernel()
    const files = { 'main.scad': bodiesSrc(1200) }
    const t = performance.now()
    const r = evaluate(k, files, 'main.scad', {}, { bodies: false })
    const lazyMs = performance.now() - t
    expect(r.parts[0].volume).toBeCloseTo(1200)
    expect(r.parts[0].bodies).toBeUndefined() // deferred: the parts panel asks for it

    const t1 = performance.now()
    expect(r.bodyCount!('p')).toBe(1200)
    const firstMs = performance.now() - t1
    expect(firstMs).toBeGreaterThan(50) // this is the decompose the evaluation skipped

    const t2 = performance.now()
    expect(r.bodyCount!('p')).toBe(1200)
    expect(performance.now() - t2).toBeLessThan(20) // cached: no second decompose (>50 ms)
    expect(lazyMs).toBeLessThan(firstMs) // evaluation without bodies is cheaper than counting them
    expect(r.bodyCount!('nope')).toBeUndefined()
    r.dispose?.()
  })

  test('eager bodies is unchanged, and a repeat evaluation reuses the cached count', async () => {
    const k = await kernel()
    const files = { 'main.scad': bodiesSrc(1600) }
    const a = evaluate(k, files, 'main.scad')
    expect(a.parts[0].bodies).toBe(1600)
    const t = performance.now()
    const b = evaluate(k, files, 'main.scad')
    const ms = performance.now() - t
    expect(b.parts[0].bodies).toBe(1600)
    expect(ms).toBeLessThan(300) // decompose alone took ~470 ms here before the cache
  })

  test('a geometry change invalidates the cached count', async () => {
    const k = await kernel()
    expect(evaluate(k, { 'main.scad': bodiesSrc(40) }, 'main.scad').parts[0].bodies).toBe(40)
    expect(evaluate(k, { 'main.scad': bodiesSrc(3) }, 'main.scad').parts[0].bodies).toBe(3)
  })

  test('bodies() in a check still counts, and its count is reused by bodyCount()', async () => {
    const k = await kernel()
    const files = { 'main.scad': `${bodiesSrc(4)} check("b", bodies("p") == 4);` }
    const r = evaluate(k, files, 'main.scad', {}, { bodies: false })
    expect(r.checks[0].pass).toBe(true)
    expect(r.parts[0].bodies).toBeUndefined() // still lazy for the panel
    expect(r.bodyCount!('p')).toBe(4) // the check's decompose was cached, not repeated
  })

  test('dispose() frees the solids kept for bodyCount()', async () => {
    const k = await kernel()
    const r = evaluate(k, { 'main.scad': bodiesSrc(5) }, 'main.scad', {}, { bodies: false })
    r.dispose?.()
    expect(r.bodyCount!('p')).toBe(0) // cache was never filled; the solid is gone
  })
})

describe('structural cache key', () => {
  test('distinguishes values JSON.stringify folds together', () => {
    expect(new Set([hashKey(NaN), hashKey(null), hashKey(undefined)]).size).toBe(3)
    expect(hashKey([1, 2])).not.toBe(hashKey([1, 2, 3]))
    expect(hashKey({ a: 1, b: 2 })).not.toBe(hashKey({ a: 1, b: 3 }))
    expect(hashKey({ a: 1 }, { b: 2 })).not.toBe(hashKey({ a: 1, b: 2 })) // element boundaries matter
    expect(hashKey('ab', 'c')).not.toBe(hashKey('a', 'bc'))
    expect(hashKey([1, [2, 3]])).toBe(hashKey([1, [2, 3]]))
    expect(hashKey(new Float32Array([1, 2]))).toBe(hashKey(new Float32Array([1, 2])))
  })

  test('identical sources produce identical node keys and a second evaluation is all cache hits', async () => {
    const k = await kernel()
    const files = { 'main.scad': 'module m(x) translate([x, 0, 0]) cube([1, 2, 3]); m(1); m(2); sphere(r = 3);' }
    const a = evaluate(k, files, 'main.scad')
    const b = evaluate(k, files, 'main.scad')
    expect([...b.nodes.values()].map(n => n.key)).toEqual([...a.nodes.values()].map(n => n.key))
    expect(b.stats.misses).toBe(0)
    expect(b.stats.hits).toBeGreaterThan(0)
  })
})

describe('provenance', () => {
  test('each triangle is tagged with the instance its world transform produced', async () => {
    const r = await run('part("p") for (i = [0:15]) translate([i * 10, 0, 0]) cube(1);')
    const p = r.parts[0]
    const at = new Map<number, number>()
    for (const n of r.nodes.values()) if (n.op === 'cube') at.set(n.id, n.world![12])
    expect(p.tri.length).toBe(12 * 16)
    for (let t = 0; t < p.tri.length; t++) {
      const x = at.get(p.tri[t])
      expect(x, `triangle ${t} tag ${p.tri[t]}`).toBeDefined()
      const cx = (p.positions[9 * t] + p.positions[9 * t + 3] + p.positions[9 * t + 6]) / 3
      expect(cx).toBeGreaterThanOrEqual(x! - 1e-6)
      expect(cx).toBeLessThanOrEqual(x! + 1 + 1e-6)
    }
  })

  test('falls back to the nearest transform when no exact key matches', async () => {
    const k = await kernel()
    const cube = k.w.Manifold.cube([1, 1, 1], false)
    const oid = cube.originalID()
    const moved = cube.transform(M.translate([10.4, 0, 0]) as any)
    cube.delete()
    const reg = (first: number, second: number) => [
      { oid, world: M.translate([first, 0, 0]), print: M.translate([first, 0, 0]), id: 1 },
      { oid, world: M.translate([second, 0, 0]), print: M.translate([second, 0, 0]), id: 2 },
    ]
    // exact key hit: the run's own transform is one of the registry's
    expect([...new Set(triangles(moved, reg(10.4, 11)).tri)]).toEqual([1])
    // no exact key: the nearest transform wins
    expect([...new Set(triangles(moved, reg(10.6, 10.3)).tri)]).toEqual([2])
    moved.delete()
  })

  test('stays linear for many instances sharing one cached producer', async () => {
    const k = await kernel()
    const files = { 'main.scad': bodiesSrc(1600) }
    evaluate(k, files, 'main.scad') // warm the kernel cache: the per-run lookup is what used to be quadratic
    const t = performance.now()
    const r = evaluate(k, files, 'main.scad')
    const ms = performance.now() - t
    expect(r.parts[0].tri.length).toBe(1600 * 12)
    expect(ms).toBeLessThan(300) // was ~590 ms with the filter-per-run registry
  })
})

describe('cancellation', () => {
  test('evaluate() throws the dedicated Abort as soon as isCancelled() fires', async () => {
    const k = await kernel()
    const files = { 'main.scad': bodiesSrc(500) }
    expect(() => evaluate(k, files, 'main.scad', {}, { isCancelled: () => true })).toThrow(Aborted)
    let checks = 0
    let err: unknown
    try { evaluate(k, files, 'main.scad', {}, { isCancelled: () => ++checks > 400 }) } catch (e) { err = e }
    expect(isAborted(err)).toBe(true)
    expect(checks).toBeGreaterThan(400)
  })

  test('evaluateAsync() yields, so a timer can supersede it mid-evaluation', async () => {
    const k = await kernel()
    const files = { 'main.scad': bodiesSrc(3000) }
    let cancelled = false
    setTimeout(() => { cancelled = true }, 1)
    let err: unknown
    try {
      await evaluateAsync(k, files, 'main.scad', {}, { isCancelled: () => cancelled })
    } catch (e) { err = e }
    expect(isAborted(err)).toBe(true)
  })
})

describe('2D/3D mixing', () => {
  const MIX = 'mixing 2D and 3D objects; ignoring the 2D ones'
  const warnings = async (src: string) => (await run(src)).diags.filter(d => d.severity === 'warning').map(d => d.message)
  test('every op that works in one dimension warns, as union does', async () => {
    for (const src of [
      'union() { cube(1); square(1); }',
      'difference() { cube(2); square(1); }',
      'intersection() { cube(2); square(1); }',
      'hull() { cube(1); circle(1); }',
      'minkowski() { cube(1); circle(1); }',
      'offset(r = 1) { square(2); cube(1); }',
    ]) expect(await warnings(src), src).toEqual([MIX])
  })
  test('the op still works in its dimension (the first child decides a difference)', async () => {
    const r = await run('difference() { cube(2); square(1); cube([1, 1, 3]); }')
    expect(r.parts[0].volume).toBeCloseTo(8 - 2) // the 2D square is dropped, the second cube only overlaps 2 mm in z
    expect(r.diags.filter(d => d.severity === 'warning').map(d => d.message)).toEqual([MIX])
  })
  test('single-dimension children do not warn', async () => {
    expect(await warnings('difference() { cube(2); cube(1); }')).toEqual([])
    expect(await warnings('offset(r = 1) square(2);')).toEqual([])
    expect(await warnings('intersection() { square(2); circle(1); }')).toEqual([])
  })
})

test('a ghost label is the for() label, not the call inside it', async () => {
  // an unnamed for() arg produces no geometry (the loop body never runs), so the label is checked
  // on the tree in lang2; here it must at least carry through to the ghost unchanged
  const r = await run('%for (i = [0:1]) translate([0, 0, 0]) cube(1);')
  expect(r.ghosts.map(g => g.label)).toEqual(['for(i = [0:1])'])
})

describe('kernel worker', () => {
  const kernels = async () => { const w = await kernel(); return { main: w, side: w } }

  test('coalesces edits and drops the superseded reply', async () => {
    const k = await kernels()
    const seen: (WorkerReply | BodiesReply)[] = []
    const worker = makeKernelWorker(async () => k, m => { seen.push(m) })
    const files = { 'main.scad': 'part("p") cube([1, 2, 3]);' }
    const req = (seq: number): EvalRequest => ({ type: 'eval', seq, files, entry: 'main.scad' })
    worker.onMessage(req(1))
    worker.onMessage(req(2))
    await waitFor(() => seen.length > 0)
    await new Promise(r => setTimeout(r, 50))
    expect(seen.map(m => `${m.type}:${m.seq}`)).toEqual(['result:2'])
    const r = (seen[0] as Extract<WorkerReply, { result: unknown }>).result
    expect(r.parts.map(p => p.name)).toEqual(['p'])
  })

  test('reports a wasm boot failure, resets, and retries on the next request', async () => {
    const k = await kernels()
    let boots = 0
    const seen: (WorkerReply | BodiesReply)[] = []
    const worker = makeKernelWorker(async () => { if (++boots === 1) throw new Error('wasm exploded'); return k }, m => { seen.push(m) })
    const files = { 'main.scad': 'cube(1);' }
    worker.onMessage({ type: 'eval', seq: 1, files, entry: 'main.scad' })
    await waitFor(() => seen.length > 0)
    const bad = (seen[0] as Extract<WorkerReply, { result: { ok: boolean; diags: { message: string }[] } }>).result
    expect(bad.ok).toBe(false)
    expect(bad.diags[0].message).toContain('wasm exploded')
    // the scheduler was reset and the failed load retried instead of wedging the worker
    worker.onMessage({ type: 'eval', seq: 2, files, entry: 'main.scad' })
    await waitFor(() => seen.length > 1)
    expect((seen[1] as Extract<WorkerReply, { result: { ok: boolean } }>).result.ok).toBe(true)
    expect(boots).toBe(2)
  })

  test('counts bodies on demand for the evaluation on screen', async () => {
    const k = await kernels()
    const seen: (WorkerReply | BodiesReply)[] = []
    const worker = makeKernelWorker(async () => k, m => { seen.push(m) })
    worker.onMessage({ type: 'eval', seq: 1, files: { 'main.scad': bodiesSrc(300) }, entry: 'main.scad' })
    await waitFor(() => seen.length > 0)
    const result = (seen[0] as Extract<WorkerReply, { result: { parts: { bodies?: number }[] } }>).result
    expect(result.parts[0].bodies).toBeUndefined() // evaluation did not decompose
    worker.onMessage({ type: 'bodies', seq: 1, evalSeq: 1, names: ['p'] })
    await waitFor(() => seen.length > 1)
    expect((seen[1] as BodiesReply).bodies).toEqual({ p: 300 })
    // a stale evalSeq gets nulls, not another part's count
    worker.onMessage({ type: 'bodies', seq: 2, evalSeq: 99, names: ['p'] })
    await waitFor(() => seen.length > 2)
    expect((seen[2] as BodiesReply).bodies).toEqual({ p: null })
  })
})
