import { readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { simulate, type SimOutput, type SimResult } from '../src/electronics/sim'
import { parseNetlist } from '../src/electronics/spice'

const dir = join(import.meta.dirname, 'fixtures/circuits')
const fixture = (f: string) => readFileSync(join(dir, f), 'utf8')

function run(src: string, opts = {}): SimOutput {
  const n = parseNetlist(src)
  expect(n.errors).toEqual([])
  return simulate(n, opts)
}
function ok(src: string, opts = {}) {
  const r = run(src, opts)
  expect(r.errors).toEqual([])
  return r
}
const result = <K extends SimResult['kind']>(r: SimOutput, kind: K) => r.results.find(x => x.kind === kind) as Extract<SimResult, { kind: K }>
const op = (r: SimOutput) => Object.fromEntries(result(r, 'op').values.map(v => [v.name, v.value]))
function trace(r: { traces: { name: string; values?: Float64Array }[] }, name: string) {
  const t = r.traces.find(x => x.name === name)
  if (!t || !('values' in t) || !t.values) throw new Error(`no trace ${name}`)
  return t.values
}
/** linear interpolation of ys(xs) at x */
function at(xs: Float64Array, ys: Float64Array, x: number) {
  let i = 1
  while (i < xs.length - 1 && xs[i] < x) i++
  return ys[i - 1] + (ys[i] - ys[i - 1]) * (x - xs[i - 1]) / (xs[i] - xs[i - 1])
}
function ac(r: SimOutput, name: string, k = 0) {
  const t = result(r, 'ac').traces.find(x => x.name === name)!
  return { mag: Math.hypot(t.re[k], t.im[k]), deg: Math.atan2(t.im[k], t.re[k]) * 180 / Math.PI }
}

test('voltage divider and current source: exact operating points, currents, power', () => {
  const v = op(ok('divider\nV1 in 0 10\nR1 in mid 1k\nR2 mid 0 3k\n.op'))
  expect(v['v(mid)']).toBeCloseTo(7.5, 7)
  expect(v['i(V1)']).toBeCloseTo(-2.5e-3, 10) // into the + terminal: the source delivers
  expect(v['p(V1)']).toBeCloseTo(25e-3, 9)
  const i = op(ok('isrc\nI1 0 out 1m\nR1 out 0 2k\n.op'))
  expect(i['v(out)']).toBeCloseTo(2, 7)
  expect(i['p(I1)']).toBeCloseTo(2e-3, 9)
})

test('controlled sources: VCVS, VCCS, CCCS, CCVS', () => {
  const v = op(ok(`controlled
V1 in 0 1
Vs in a 0
R1 a 0 1k
E1 o1 0 in 0 5
G1 0 o2 in 0 1m
R2 o2 0 1k
F1 0 o3 Vs 2
R3 o3 0 1k
H1 o4 0 Vs 500
.op`))
  expect(v['i(Vs)']).toBeCloseTo(1e-3, 10)
  expect(v['v(o1)']).toBeCloseTo(5, 8)
  expect(v['v(o2)']).toBeCloseTo(1, 7)
  expect(v['v(o3)']).toBeCloseTo(2, 7)
  expect(v['v(o4)']).toBeCloseTo(0.5, 8)
})

test('RC charging follows 1 - exp(-t/RC) within 0.5 %', () => {
  const r = ok(fixture('rc_lowpass.cir'))
  const tr = result(r, 'tran'), v = trace(tr, 'v(out)')
  for (const k of [0.5, 1, 2, 3, 5]) {
    const exact = 1 - Math.exp(-k)
    expect(Math.abs(at(tr.time, v, k * 1e-4) - exact) / exact, `t = ${k} tau`).toBeLessThan(0.005)
  }
  expect(tr.time[0]).toBe(0)
  expect(tr.time[tr.time.length - 1]).toBeCloseTo(1e-3, 12)
})

test('RC low-pass: -3 dB and -45° at 1/(2πRC)', () => {
  const fc = 1 / (2 * Math.PI * 1e3 * 100e-9)
  const r = ok(`rc ac\nV1 in 0 AC 1\nR1 in out 1k\nC1 out 0 100n\n.ac lin 1 ${fc} ${fc}`)
  const { mag, deg } = ac(r, 'v(out)')
  expect(mag).toBeCloseTo(Math.SQRT1_2, 6)
  expect(deg).toBeCloseTo(-45, 4)
  const sweep = result(ok(fixture('rc_lowpass.cir')), 'ac')
  expect(sweep.freq.length).toBe(101)
  expect(sweep.freq[0]).toBe(10)
  expect(sweep.freq[100]).toBeCloseTo(1e6, 3)
})

test('series RLC: current peaks at 1/(2π√LC) where it is V/R and in phase', () => {
  const f0 = 1 / (2 * Math.PI * Math.sqrt(1e-3 * 1e-6))
  const src = (a: string) => `rlc\nV1 in 0 AC 1\nR1 in a 10\nL1 a b 1m\nC1 b 0 1u\n${a}`
  const at0 = ac(ok(src(`.ac lin 1 ${f0} ${f0}`)), 'i(V1)')
  expect(at0.mag).toBeCloseTo(0.1, 6)
  expect(Math.abs(Math.abs(at0.deg) - 180)).toBeLessThan(1e-3) // into + terminal: opposite to the loop current
  const r = ok(src('.ac dec 200 1k 30k')), res = result(r, 'ac'), t = res.traces.find(x => x.name === 'i(L1)')!
  let best = 0
  for (let k = 0; k < res.freq.length; k++) if (Math.hypot(t.re[k], t.im[k]) > Math.hypot(t.re[best], t.im[best])) best = k
  expect(Math.abs(res.freq[best] / f0 - 1)).toBeLessThan(0.01)
})

test('diodes: 1N4148 near 1 mA, LED drivers at (Vcc - Vf)/R', () => {
  const d = op(ok('d\nV1 vcc 0 5\nR1 vcc a 4.4k\nD1 a 0 1N4148\n.op'))
  expect(d['v(a)']).toBeGreaterThan(0.55)
  expect(d['v(a)']).toBeLessThan(0.7)
  expect(-d['i(V1)']).toBeCloseTo((5 - d['v(a)']) / 4400, 10)
  const r = ok(fixture('led_driver.cir')), led = op(r)
  expect(led['v(a)']).toBeGreaterThan(1.9)
  expect(led['v(a)']).toBeLessThan(2.05)
  expect(-led['i(Vcc)']).toBeCloseTo((5 - led['v(a)']) / 150, 9)
  const blue = op(ok('blue\nV1 vcc 0 5\nR1 vcc a 200\nD1 a 0 LED_BLUE\n.op'))
  expect(-blue['i(V1)']).toBeGreaterThan(9e-3)
  expect(blue['v(a)']).toBeGreaterThan(2.9)
  expect(blue['v(a)']).toBeLessThan(3.1)
  // the sweep: no current below the knee, then (Vcc - Vf)/R
  const dc = result(r, 'dc'), i = trace(dc, 'i(Vcc)')
  expect(dc.sweep.values.length).toBe(101)
  expect(Math.abs(at(dc.sweep.values, i, 1))).toBeLessThan(1e-6)
  expect(-i[100]).toBeCloseTo((5 - led['v(a)']) / 150, 6)
  const zener = op(ok('z\nV1 vcc 0 12\nR1 vcc k 1k\nD1 0 k 1N4733\n.op'))
  expect(zener['v(k)']).toBeGreaterThan(4.9)
  expect(zener['v(k)']).toBeLessThan(5.2)
})

test('half-wave rectifier peaks at Vpeak - Vd', () => {
  const r = ok('hw\nV1 in 0 SIN(0 10 50)\nD1 in out 1N4007\nR1 out 0 1k\n.tran 0.1m 40m')
  const v = trace(result(r, 'tran'), 'v(out)')
  const peak = Math.max(...v)
  expect(peak).toBeGreaterThan(9.2)
  expect(peak).toBeLessThan(9.45)
  expect(Math.min(...v)).toBeGreaterThan(-1e-3) // blocks the negative half
  const cap = trace(result(ok(fixture('half_wave_rectifier.cir')), 'tran'), 'v(out)')
  expect(Math.max(...cap)).toBeGreaterThan(8.8)
  expect(cap[cap.length - 1]).toBeGreaterThan(6) // the reservoir holds up between peaks
})

test('BJT: 2N3904 switch saturates, common-emitter bias point is plausible', () => {
  const tr = result(ok(fixture('bjt_switch.cir')), 'tran'), vc = trace(tr, 'v(c)')
  expect(at(tr.time, vc, 5e-6)).toBeCloseTo(5, 2) // off
  const on = at(tr.time, vc, 40e-6)
  expect(on).toBeLessThan(0.3)
  expect(on).toBeGreaterThan(0)
  expect(at(tr.time, vc, 90e-6)).toBeGreaterThan(4.9) // off again
  const v = op(ok('ce\nVcc vcc 0 12\nR1 vcc b 68k\nR2 b 0 10k\nQ1 c b e 2N3904\nRc vcc c 4.7k\nRe e 0 1k\n.op'))
  expect(v['v(e)']).toBeGreaterThan(0.7)
  expect(v['v(e)']).toBeLessThan(1)
  expect(v['v(b)'] - v['v(e)']).toBeGreaterThan(0.55)
  expect(v['v(b)'] - v['v(e)']).toBeLessThan(0.75)
  expect(v['v(c)']).toBeGreaterThan(7)
  expect(v['v(c)']).toBeLessThan(9)
  const pnp = op(ok('pnp\nVcc vcc 0 5\nRb b 0 43k\nQ1 c b vcc 2N3906\nRc c 0 1k\n.op'))
  expect(pnp['v(c)']).toBeGreaterThan(4) // pulled up by the base current through 43k
})

test('MOSFETs: 2N7000 inverter falls monotonically, BSS84 high-side switch', () => {
  const dc = result(ok('inv\nVdd vdd 0 5\nVin in 0 0\nRd vdd out 1k\nM1 out in 0 0 2N7000\n.dc Vin 0 5 0.05'), 'dc')
  const v = trace(dc, 'v(out)')
  expect(v[0]).toBeCloseTo(5, 3)
  expect(v[v.length - 1]).toBeLessThan(0.5)
  for (let i = 1; i < v.length; i++) expect(v[i]).toBeLessThanOrEqual(v[i - 1] + 1e-9)
  const p = op(ok('hs\nVcc vcc 0 5\nVg g 0 0\nM1 out g vcc vcc BSS84\nRl out 0 100\n.op'))
  expect(p['v(out)']).toBeGreaterThan(4)
  expect(op(ok('hs\nVcc vcc 0 5\nVg g 0 5\nM1 out g vcc vcc BSS84\nRl out 0 100\n.op'))['v(out)']).toBeLessThan(1e-3)
})

test('OPAMP: inverting gain -10 at 1 kHz, -3 dB near GBW/11', () => {
  const r = ok(fixture('opamp_inverting.cir')), res = result(r, 'ac'), t = res.traces.find(x => x.name === 'v(out)')!
  const g = (k: number) => Math.hypot(t.re[k], t.im[k])
  const k1k = res.freq.findIndex(f => Math.abs(f - 1e3) < 1e-6)
  expect(Math.abs(g(k1k) / 10 - 1)).toBeLessThan(0.01)
  expect(Math.abs(Math.atan2(t.im[k1k], t.re[k1k]) * 180 / Math.PI)).toBeGreaterThan(178) // inverted
  const k3 = res.freq.findIndex((_, k) => g(k) < 10 / Math.SQRT2)
  const f3 = res.freq[k3 - 1] * (res.freq[k3] / res.freq[k3 - 1]) ** ((g(k3 - 1) - 10 / Math.SQRT2) / (g(k3 - 1) - g(k3)))
  expect(Math.abs(f3 / (1e6 / 11) - 1)).toBeLessThan(0.05)
})

test('OPAMP5 clips at its rails', () => {
  const dc = result(ok(`clip
Vp vcc 0 5
Vn vee 0 -5
Vin in 0 0
Rin in inn 10k
Rf inn out 100k
X1 0 inn out vcc vee OPAMP5
.dc Vin -1 1 0.05`), 'dc')
  const v = trace(dc, 'v(out)'), x = dc.sweep.values
  expect(v[0]).toBeGreaterThan(4.9)
  expect(v[0]).toBeLessThan(5.05)
  expect(v[v.length - 1]).toBeLessThan(-4.9)
  expect(v[v.length - 1]).toBeGreaterThan(-5.05)
  expect(at(x, v, 0.2)).toBeCloseTo(-2, 2)
})

test('switch with hysteresis follows a triangle', () => {
  const tr = result(ok(`sw
Vc c 0 PWL(0 0 1m 5 2m 0)
Vs vs 0 5
S1 vs out c 0 SMOD
Rl out 0 1k
.model SMOD SW(Ron=1 Roff=1meg Vt=2.5 Vh=1)
.tran 10u 2m`), 'tran')
  const v = trace(tr, 'v(out)')
  expect(at(tr.time, v, 0.6e-3)).toBeLessThan(0.1) // ctrl 3 V rising: still off (needs 3.5)
  expect(at(tr.time, v, 0.8e-3)).toBeGreaterThan(4.9) // 4 V: on
  expect(at(tr.time, v, 1.6e-3)).toBeGreaterThan(4.9) // 2 V falling: still on (until 1.5)
  expect(at(tr.time, v, 1.8e-3)).toBeLessThan(0.1)
})

test('floating nodes and source loops are named', () => {
  const r = run('float\nV1 a 0 1\nR1 a 0 1k\nC1 a b 1u\nC2 b c 1u\n.op')
  expect(r.errors.map(e => e.message)).toEqual(["nodes 'b', 'c' have no DC path to ground (only capacitors, current sources or controlling inputs reach them)"])
  expect(r.errors[0].span).toBeDefined()
  expect(run('one\nV1 a 0 1\nC1 a b 1u\n.op').errors[0].message).toMatch(/^node 'b' has no DC path to ground/)
  expect(run('loop\nV1 a 0 1\nV2 a 0 2\nR1 a 0 1\n.op').errors[0].message).toMatch(/V2 closes a loop of voltage sources/)
  expect(run('selfref\nE1 a 0 b 0 1\nE2 b 0 a 0 1\nR1 a 0 1\nR2 b 0 1\n.op').errors[0].message).toMatch(/^the current through E\d is undetermined|^node '[ab]'/)
  expect(run('noground\nV1 a b 1\nR1 a b 1\n.op').errors[0].message).toMatch(/nothing is connected to ground/)
  const bad = simulate(parseNetlist('x\nR1 a 0 {'))
  expect(bad.errors.map(e => e.message)).toEqual(["R1: missing '}'"]) // parse errors come back, nothing runs
  expect(bad.results).toEqual([])
})

test('.ic with uic: an RC discharge from 5 V; ic= on the capacitor too', () => {
  for (const src of ['ic\nC1 out 0 1u\nR1 out 0 1k\n.ic v(out)=5\n.tran 10u 3m uic', 'ic\nC1 out 0 1u ic=5\nR1 out 0 1k\n.tran 10u 3m uic']) {
    const tr = result(ok(src), 'tran'), v = trace(tr, 'v(out)')
    expect(v[0]).toBe(5)
    for (const k of [1, 2]) expect(Math.abs(at(tr.time, v, k * 1e-3) / (5 * Math.exp(-k)) - 1)).toBeLessThan(0.005)
  }
  // without uic, .ic holds the node during the operating point, then lets go
  const tr = result(ok('ic\nV1 in 0 0\nR1 in out 1k\nC1 out 0 1u\n.ic v(out)=2\n.tran 10u 2m'), 'tran')
  expect(trace(tr, 'v(out)')[0]).toBeCloseTo(2, 4)
  expect(at(tr.time, trace(tr, 'v(out)'), 1e-3)).toBeCloseTo(2 * Math.exp(-1), 2)
})

test('inductor current builds up as (V/R)(1 - exp(-tR/L))', () => {
  const tr = result(ok('rl\nV1 in 0 PULSE(0 1 0 1n)\nR1 in a 10\nL1 a 0 1m\n.tran 1u 500u'), 'tran')
  const i = trace(tr, 'i(L1)')
  for (const k of [1, 3]) expect(Math.abs(at(tr.time, i, k * 1e-4) / (0.1 * (1 - Math.exp(-k))) - 1)).toBeLessThan(0.005)
})

test('LDO model regulates 3.3 V and recovers from the load step', () => {
  const tr = result(ok(fixture('ldo_load.cir')), 'tran'), v = trace(tr, 'v(out)')
  expect(at(tr.time, v, 0.9e-3)).toBeCloseTo(3.3, 2)
  expect(at(tr.time, v, 2.5e-3)).toBeCloseTo(3.3, 2)
  const dip = Math.min(...v.filter((_, k) => tr.time[k] > 1e-3 && tr.time[k] < 1.2e-3))
  expect(dip).toBeLessThan(3.29)
  expect(dip).toBeGreaterThan(3)
})

test('every example circuit simulates cleanly', () => {
  const files = readdirSync(dir).filter(f => f.endsWith('.cir'))
  expect(files.length).toBe(6)
  for (const f of files) {
    const n = parseNetlist(fixture(f))
    expect(n.errors, f).toEqual([])
    expect(n.warnings, f).toEqual([])
    const r = simulate(n)
    expect(r.errors, f).toEqual([])
    expect(r.results.length, f).toBe(n.analyses.length)
  }
})

test('decimation keeps the ends; shouldStop abandons the run', () => {
  const tr = result(ok('dec\nV1 in 0 SIN(0 1 1k)\nR1 in out 1k\nC1 out 0 1u\n.tran 1u 10m', { maxPoints: 100 }), 'tran')
  expect(tr.time.length).toBeLessThanOrEqual(100)
  expect(tr.time[0]).toBe(0)
  expect(tr.time[tr.time.length - 1]).toBeCloseTo(10e-3, 12)
  const r = run('stop\nV1 in 0 SIN(0 1 1k)\nR1 in out 1k\nC1 out 0 1u\n.tran 1u 10m', { shouldStop: () => true })
  expect(r.errors).toEqual([{ message: 'the simulation was stopped' }])
})

test('a stopped run keeps the points it computed', () => {
  // uic from a 0 V capacitor: v(out) = 1 − e^(−t/RC) with R = 1k, C = 1µ (τ = 1 ms)
  const src = 'stop\nV1 in 0 1\nR1 in out 1k\nC1 out 0 1u ic=0\n.tran 1u 10m uic'
  let n = 0
  const r = run(src, { shouldStop: () => ++n > 40 })
  expect(r.errors).toEqual([{ message: 'the simulation was stopped' }])
  const tr = result(r, 'tran')
  expect(tr.time.length).toBeGreaterThan(1)
  expect(tr.time[0]).toBe(0)
  const last = tr.time.length - 1
  expect(tr.time[last]).toBeLessThan(10e-3) // stopped early, not run to the end
  // ...and the values are the ones it really computed, not zeros or the last solution copied
  const v = trace(tr, 'v(out)')
  expect(v[0]).toBe(0)
  expect(v[last]).toBeCloseTo(1 - Math.exp(-tr.time[last] / 1e-3), 2)
  for (let i = 0; i <= last; i += 5) expect(v[i]).toBeCloseTo(1 - Math.exp(-tr.time[i] / 1e-3), 2)
})

test('a stopped dc and ac sweep keep their points too', () => {
  // a divider: the sweep's own values show it computed 0, 1, 2 V before the stop
  let n = 0
  const dc = run('dc\nV1 in 0 0\nR1 in out 1k\nR2 out 0 1k\n.dc V1 0 10 1', { shouldStop: () => ++n > 3 })
  expect(dc.errors).toEqual([{ message: 'the simulation was stopped' }])
  const sw = result(dc, 'dc')
  expect(Array.from(sw.sweep.values)).toEqual([0, 1, 2])
  expect(Array.from(trace(sw, 'v(out)'))).toEqual([0, 0.5, 1].map(x => expect.closeTo(x, 8)))

  // dec 10 over 7 decades is 61 frequencies; 20 solved before the stop, the first at 1 Hz where C is open
  let m = 0
  const ac = run('ac\nV1 in 0 AC 1\nR1 in out 1k\nC1 out 0 1u\n.ac dec 10 1 1meg', { shouldStop: () => ++m > 20 })
  expect(ac.errors).toEqual([{ message: 'the simulation was stopped' }])
  const a = result(ac, 'ac')
  expect(a.freq.length).toBe(20)
  expect(a.freq[0]).toBe(1)
  const vo = a.traces.find(t => t.name === 'v(out)')!
  expect(Math.hypot(vo.re[0], vo.im[0])).toBeCloseTo(1, 4)
  expect(Math.hypot(vo.re[19], vo.im[19])).toBeLessThan(1) // by 79 Hz the corner has bitten
})

test('a failed sweep keeps the points it computed before the failure', () => {
  // a volt so large the junction equations cannot converge: the sweep dies at its second point,
  // and the 0 V solution it already had comes back with the error
  const r = run('fail\nV1 in 0 0\nR1 in out 1k\nD1 out 0 D\n.model D D(IS=1e-14 N=1)\n.dc V1 0 1e30 1e30')
  expect(r.errors).toHaveLength(1)
  expect(r.errors[0].message).toMatch(/^\.dc: no convergence at V1 = /)
  const sw = result(r, 'dc')
  expect(Array.from(sw.sweep.values)).toEqual([0])
  expect(Array.from(trace(sw, 'v(out)'))).toEqual([expect.closeTo(0, 12)]) // the 0 V solution
  // failing on the very first point computed nothing, so there is no partial result to show
  const none = run('fail2\nV1 in 0 0\nR1 in out 1k\nD1 out 0 D\n.model D D(IS=1e-14 N=1)\n.dc V1 1e30 1e30 1e30')
  expect(none.errors).toHaveLength(1)
  expect(none.results).toEqual([])
})

test('a 100-stage RC ladder transient runs in well under a second', () => {
  const lines = ['ladder', 'V1 n0 0 PULSE(0 1 0 1u)']
  for (let i = 1; i <= 100; i++) lines.push(`R${i} n${i - 1} n${i} 100`, `C${i} n${i} 0 1n`)
  lines.push('.tran 1u 1m')
  const t0 = performance.now(), r = ok(lines.join('\n'))
  expect(performance.now() - t0).toBeLessThan(1000)
  const tr = result(r, 'tran')
  // a distributed RC line (R, C in total) settles as 1 − (4/π)·exp(−π²t/4RC) at its open end
  expect(trace(tr, 'v(n100)')[tr.time.length - 1]).toBeCloseTo(1 - 4 / Math.PI * Math.exp(-(Math.PI ** 2) * 1e-3 / (4 * 1e4 * 1e-7)), 2)
})

test('an .ac between analyses leaves a linear circuit\'s cached LU intact', () => {
  const ckt = 'rc\nV1 in 0 DC 10 AC 1\nC0 in 0 1u\nR1 in mid 1k\nR2 mid 0 3k\nC1 mid 0 1n\n'
  const r = ok(ckt + '.op\n.ac lin 1 1meg 1meg\n.op\n.dc V1 0 10 5')
  const ops = r.results.filter(x => x.kind === 'op').map(x => Object.fromEntries(x.values.map(v => [v.name, v.value])))
  expect(ops[1]['v(mid)']).toBeCloseTo(7.5, 6)
  expect(Array.from(trace(result(r, 'dc'), 'v(mid)'))).toEqual([0, 3.75, 7.5].map(x => expect.closeTo(x, 6)))
})

test('a hysteretic switch that discharges its own control oscillates', () => {
  const tr = result(ok('osc\nV1 vcc 0 5\nR1 vcc c 10k\nC1 c 0 1u ic=0\nS1 c 0 c 0 SM\n.model SM SW(Vt=2 Vh=1 Ron=10 Roff=1e9)\n.tran 10u 50m uic'), 'tran')
  const v = trace(tr, 'v(c)')
  let falls = 0
  for (let i = 1; i < v.length; i++) if (v[i - 1] > 2 && v[i] <= 2) falls++
  expect(falls).toBeGreaterThanOrEqual(5)
  expect(Math.max(...v)).toBeLessThan(3.1)
})

test('.ac honours maxPoints', () => {
  const ckt = 'rc\nV1 in 0 AC 1\nR1 in out 1k\nC1 out 0 1u\n'
  const f = result(ok(ckt + '.ac dec 1000 1 1g', { maxPoints: 500 }), 'ac').freq
  expect(f.length).toBeLessThanOrEqual(500)
  expect(f[0]).toBe(1)
  expect(f[f.length - 1]).toBeCloseTo(1e9, -3)
  expect(result(ok(ckt + '.ac lin 9000 1 1k', { maxPoints: 100 }), 'ac').freq.length).toBe(100)
  expect(result(ok(ckt + '.ac dec 10 1 1k'), 'ac').freq.length).toBe(31)
})

test('a switch\'s hysteresis state does not carry over between analyses', () => {
  const ckt = 'hyst\nV1 c 0 0.8\nV2 a 0 1\nR1 a b 1k\nS1 b 0 c 0 SM\n.model SM SW(Vt=1 Vh=0.5 Ron=1 Roff=1meg)\n'
  expect(op(ok(ckt + '.op'))['v(b)']).toBeCloseTo(0.999, 3)
  expect(op(ok(ckt + '.dc V1 0 2 0.1\n.op'))['v(b)']).toBeCloseTo(0.999, 3)
})

test('MOSFET level 1 derives kp from tox and uo', () => {
  const v = op(ok('mos\nVG g 0 1.7\nVD d 0 5\nM1 d g 0 0 NM W=10u L=1u\n.model NM NMOS(level=1 vto=0.7 tox=10n uo=400)\n.op'))
  expect(v['i(VD)']).toBeCloseTo(-0.5 * 400e-4 * 3.9 * 8.854e-12 / 10e-9 * 10, 7)
})

test('a switch starts in its ON/OFF state while the control sits inside the hysteresis band', () => {
  const op = (init: string) => {
    const out = simulate(parseNetlist(`switch init\nV1 vcc 0 1\nR1 vcc b 1k\nS1 b 0 c 0 SM ${init}\nVc c 0 0.4\n.model SM SW(Vt=0.5 Vh=0.2 Ron=1 Roff=1Meg)\n.op\n.end`))
    expect(out.errors).toEqual([])
    const r = out.results[0] as Extract<SimResult, { kind: 'op' }>
    return r.values.find(v => v.name === 'v(b)')!.value
  }
  expect(op('ON')).toBeLessThan(0.01)
  expect(op('OFF')).toBeCloseTo(0.999, 3)
})
