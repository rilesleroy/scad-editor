import { expect, test } from 'vitest'
import { simulate } from '../src/electronics/sim'
import { libraryNames, libraryProblems, parseNetlist, parseValue, waveAt, type Element } from '../src/electronics/spice'

const el = (n: ReturnType<typeof parseNetlist>, name: string) => n.elements.find(e => e.name === name) as Element & Record<string, unknown>

test('parseValue: SPICE suffixes, 4k7 style, units ignored', () => {
  const cases: [string, number][] = [
    ['1k', 1e3], ['4k7', 4700], ['2u2', 2.2e-6], ['1meg', 1e6], ['1MEG', 1e6], ['1M', 1e-3], ['1m', 1e-3], ['10u', 1e-5],
    ['10uF', 1e-5], ['2.2nF', 2.2e-9], ['1kOhm', 1e3], ['5V', 5], ['1e-3', 1e-3], ['-2.5e3', -2500], ['.5', 0.5], ['100p', 1e-10],
    ['3f', 3e-15], ['1T', 1e12], ['2G', 2e9], ['1mil', 25.4e-6], ['4.7µ', 4.7e-6], ['100', 100], ['+3', 3], ['1kΩ', 1e3], ['10mA', 0.01],
  ]
  for (const [s, v] of cases) expect(parseValue(s), s).toBeCloseTo(v, 15 + Math.max(0, -Math.floor(Math.log10(Math.abs(v)))))
  for (const s of ['', 'k', 'abc', '1.5k3', '1e3k7', '1-2', '1 2']) expect(parseValue(s), s).toBeNull()
})

test('parseValue: a part number is not a quantity (RKM takes one digit)', () => {
  // "1N4148" used to parse as 1.4148 nF, and isNum() accepted it: a silently different circuit
  for (const s of ['1N4148', '1N4007', '1N5819', '2N3904', '1N4148TR']) expect(parseValue(s), s).toBeNull()
  // the RKM form still parses, with its single multiplier digit
  expect(parseValue('4k7')).toBe(4700)
  expect(parseValue('2u2')).toBeCloseTo(2.2e-6, 15)
  expect(parseValue('1k2')).toBe(1200)
  expect(parseValue('1n5')).toBeCloseTo(1.5e-9, 20)
  expect(parseValue('4r7')).toBeNull() // 'r' isn't a suffix
  expect(parseValue('1k47')).toBeNull() // two digits was never RKM
})

test('lines: title, comments, continuations, case, ground aliases', () => {
  const n = parseNetlist(`My filter
* a comment
R1 in OUT 1k ; inline
r2 OUT gnd 2k $ dollar comment
C1 OUT
+ GND 1n
V1 in 0 DC 5
.OP
.end
R9 x y 1`)
  expect(n.title).toBe('My filter')
  expect(n.errors).toEqual([])
  expect(n.warnings).toEqual([])
  // node names fold to lower case, as in ngspice; element names keep their spelling
  expect(n.elements.map(e => [e.name, e.nodes])).toEqual([['R1', ['in', 'out']], ['r2', ['out', '0']], ['C1', ['out', '0']], ['V1', ['in', '0']]])
  expect(el(n, 'C1').value).toBe(1e-9)
  expect(n.nodes).toEqual(['in', 'out'])
  expect(n.analyses).toEqual([{ kind: 'op' }])
})

test('the first line is always the title, with a warning if it reads like circuit', () => {
  const n = parseNetlist('R1 in 0 1k\nV1 in 0 1\n.op')
  expect(n.title).toBe('R1 in 0 1k')
  expect(n.elements.map(e => e.name)).toEqual(['V1'])
  expect(n.warnings[0].message).toMatch(/title/)
  expect(parseNetlist('.title KiCad schematic\nR1 a 0 1').title).toBe('KiCad schematic')
  expect(parseNetlist('Inverting amplifier, gain -10 (single pole)\nV1 a 0 1\nR1 a 0 1').warnings).toEqual([])
})

test('params and expressions', () => {
  const n = parseNetlist(`params
.param r = 1k  c={2*500n} f=r*2
.param g = {-2^2 + (3 - 1) / 4}
R1 a 0 {r * 2}
R2 a 0 r
C1 a 0 {c}
V1 a 0 {sqrt(16) + max(1, 2)}
R3 a 0 f
.param late = {g}
R4 a 0 {late}`)
  expect(n.errors).toEqual([])
  expect(el(n, 'R1').value).toBe(2000)
  expect(el(n, 'R2').value).toBe(1000)
  expect(el(n, 'C1').value).toBeCloseTo(1e-6, 18)
  expect(el(n, 'V1').dc).toBe(6)
  expect(el(n, 'R3').value).toBe(2000)
  expect(el(n, 'R4').value).toBe(-3.5)
})

test('sources: dc, ac, waveforms', () => {
  const n = parseNetlist(`sources
V1 a 0 DC 1 AC 2 45
V2 b 0 PULSE(0 5 1u 10n 10n 5u 10u)
V3 c 0 sin(1 2 1k)
I1 0 d pwl(0 0 1m 1m 2m 0)
V4 e 0 exp 0 1 0 1u
V5 f 0 AC
R1 a b 1
R2 c d 1
R3 e f 1
R4 f 0 1`)
  expect(n.errors).toEqual([])
  expect(el(n, 'V1')).toMatchObject({ dc: 1, ac: { mag: 2, phase: 45 } })
  expect(el(n, 'V2').wave).toEqual({ kind: 'pulse', v1: 0, v2: 5, td: 1e-6, tr: 1e-8, tf: 1e-8, pw: 5e-6, per: 1e-5 })
  expect(el(n, 'V2').dc).toBe(0)
  expect(el(n, 'V3')).toMatchObject({ dc: 1, wave: { kind: 'sin', vo: 1, va: 2, freq: 1000 } })
  expect(el(n, 'I1').wave).toEqual({ kind: 'pwl', points: [[0, 0], [1e-3, 1e-3], [2e-3, 0]] })
  expect(el(n, 'V4').wave).toMatchObject({ kind: 'exp', v1: 0, v2: 1, tau1: 1e-6 })
  expect(el(n, 'V5')).toMatchObject({ dc: 0, ac: { mag: 1, phase: 0 } })
  const p = el(n, 'V2').wave as Parameters<typeof waveAt>[0]
  expect([0, 1e-6, 1.005e-6, 3e-6, 6.015e-6, 7e-6, 13e-6].map(t => +waveAt(p, t).toFixed(9))).toEqual([0, 0, 2.5, 5, 2.5, 0, 5])
  expect(waveAt(el(n, 'I1').wave as Parameters<typeof waveAt>[0], 1.5e-3)).toBeCloseTo(0.5e-3, 12)
})

test('devices, models and analyses', () => {
  const n = parseNetlist(`devices
.model mydiode d (is=1e-14 n=1.5 rs=2)
.MODEL Sw1 SW RON=1 ROFF=1MEG VT=2.5 VH=0.1
D1 a k MyDiode 2
Q1 c b e 2N3904
Q2 c b e sub NPN 3
M1 d g s s 2N7000 W=2u L=1u
S1 a 0 c 0 sw1
E1 o1 0 a 0 10
G1 o2 0 a 0 1m
Vs a k 0
F1 o3 0 Vs 2
H1 o4 0 vs 50
L1 a b 1u ic=1m
.dc V9 0 5 0.1
V9 c 0 5
.ac dec 10 1 1meg
.tran 1u 1m 0 10n uic
.ic v(a)=1 V(b)=2`)
  expect(n.errors).toEqual([])
  expect(n.models.mydiode).toMatchObject({ name: 'mydiode', type: 'D', params: { is: 1e-14, n: 1.5, rs: 2 } })
  expect(n.models.sw1.params).toEqual({ ron: 1, roff: 1e6, vt: 2.5, vh: 0.1 })
  expect(n.models['2n3904'].type).toBe('NPN') // built-ins the circuit uses are listed
  expect(n.models['1n4148']).toBeUndefined()
  expect(el(n, 'D1')).toMatchObject({ model: 'MyDiode', area: 2 })
  expect(el(n, 'Q2')).toMatchObject({ nodes: ['c', 'b', 'e'], model: 'NPN', area: 3 })
  expect(el(n, 'M1')).toMatchObject({ w: 2e-6, l: 1e-6 })
  expect(el(n, 'H1').vsrc).toBe('Vs')
  expect(el(n, 'L1').ic).toBe(1e-3)
  expect(n.analyses).toEqual([
    { kind: 'dc', source: 'V9', start: 0, stop: 5, step: 0.1 },
    { kind: 'ac', sweep: 'dec', points: 10, fstart: 1, fstop: 1e6 },
    { kind: 'tran', step: 1e-6, stop: 1e-3, start: 0, maxStep: 1e-8, uic: true },
  ])
  expect(n.ic).toEqual({ a: 1, b: 2 })
})

test('errors carry spans and never throw', () => {
  const src = 'bad\nR1 a 0 x1\nD1 a 0 nosuch\nK1 L1 L2 0.9\n.include models.lib\n.tran 0 1m\nF1 a 0 Vnone 2\nR2 a\nX1 a b nosub\n.model q1 bjt(is=1)'
  const n = parseNetlist(src)
  const msg = n.errors.map(e => e.message)
  expect(msg.sort()).toEqual([
    "R1: 'x1' is not a number",
    'K1: coupled inductors (K) are not supported',
    '.include: other files cannot be included here; paste the models into the netlist',
    '.tran: tstep must be above 0',
    'R2: expected "R2 n+ n- value"',
    "X1: unknown subcircuit 'nosub'",
    ".model q1: type 'bjt' is not supported (D, NPN, PNP, NMOS, PMOS, SW)",
    "D1: unknown model 'nosuch'",
    "F1: 'Vnone' is not a voltage source",
  ].sort())
  const at = (m: string) => { const e = n.errors.find(x => x.message.startsWith(m))!; return src.slice(e.span!.start, e.span!.end) }
  expect(at('R1')).toBe('x1')
  expect(at('D1')).toBe('D1 a 0 nosuch')
  expect(at('.tran')).toBe('0')
  expect(at('.model')).toBe('bjt')
  for (const s of ['', '\n', 'x\n.subckt', 'x\n+ 1', 'x\nR1 a b {1+', 'x\n.param a', 'x\nV1 a 0 pulse(', 'x\n.ic v(a', 'x\nX1', 'x\n.ends\n.control']) {
    const r = parseNetlist(s)
    expect(Array.isArray(r.errors)).toBe(true)
  }
  expect(parseNetlist('x\nR1 a 0 {2*}').errors[0].message).toBe('R1: unexpected end of expression')
  expect(parseNetlist('x\nR1 a 0 {foo}').errors[0].message).toBe("R1: unknown parameter 'foo'")
})

test('ignored commands warn', () => {
  const n = parseNetlist('x\nR1 a 0 1\nV1 a 0 1\n.options reltol=1e-4\n.temp 50\n.save all\n.control\nrun\nplot v(a)\n.endc\n.op')
  expect(n.errors).toEqual([])
  expect(n.warnings.map(w => w.message)).toEqual(['.control blocks are ignored', '.options is ignored', '.temp is ignored', '.save is ignored'])
})

test('subcircuits flatten with prefixes, pins, parameters, nesting and a recursion guard', () => {
  const n = parseNetlist(`subckt
.subckt div in out params: ra=1k rb={ra}
R1 in out {ra}
R2 out 0 {rb}
.ends div
.subckt two a b
X1 a mid div ra=2k
X2 mid b div
Cpar mid gnd 1p
.ends
V1 top 0 1
XA top o two
XB top p div params: rb=3k`)
  expect(n.errors).toEqual([])
  expect(n.elements.map(e => `${e.name} ${e.nodes.join(' ')} ${'value' in e ? e.value : 'dc' in e ? e.dc : ''}`)).toEqual([
    'V1 top 0 1', 'XA.X1.R1 top XA.mid 2000', 'XA.X1.R2 XA.mid 0 2000', 'XA.X2.R1 XA.mid o 1000', 'XA.X2.R2 o 0 1000',
    'XA.Cpar XA.mid 0 1e-12', 'XB.R1 top p 1000', 'XB.R2 p 0 3000',
  ])
  expect(n.nodes).toEqual(['top', 'XA.mid', 'o', 'p'])
  const r = parseNetlist('x\n.subckt loop a\nX1 a loop\n.ends\nX1 n loop\nR1 n 0 1')
  expect(r.errors.map(e => e.message)).toEqual(['X1.X1: loop instantiates itself'])
  expect(parseNetlist('x\n.subckt s a b\nR1 a b 1\n.ends\nX1 n s').errors[0].message).toBe('X1: s has 2 pins (a b) but 1 nodes are given')
})

test('built-in library: models and op-amp macromodels', () => {
  expect(libraryProblems()).toEqual([])
  const { models, subckts } = libraryNames()
  for (const m of ['1N4148', '1N4007', '1N5819', '1N4733', 'LED', 'LED_BLUE', '2N3904', '2N2222', '2N3906', '2N7000', 'BSS138', 'BSS84', 'D', 'NPN', 'PNP', 'NMOS', 'PMOS']) expect(models).toContain(m)
  expect(subckts).toEqual(['OPAMP', 'OPAMP5'])
  const src = 'amp\nX1 0 inn out OPAMP\nR1 inn out 1k\nV1 inn 0 1\nX2 0 inn o2 vcc vee opamp5'
  const n = parseNetlist(src)
  expect(n.errors).toEqual([])
  expect(n.elements.filter(e => e.name.startsWith('X1.')).map(e => e.name)).toEqual(['X1.G1', 'X1.R1', 'X1.C1', 'X1.E1', 'X1.Rout'])
  // library elements point at the X line
  expect(src.slice(el(n, 'X2.Dhi').span.start, el(n, 'X2.Dhi').span.end)).toBe('X2 0 inn o2 vcc vee opamp5')
  expect(n.models.opamp_clamp.type).toBe('D')
})

const opOf = (src: string) => {
  const n = parseNetlist(src)
  expect(n.errors).toEqual([])
  const r = simulate(n)
  expect(r.errors).toEqual([])
  const op = r.results.find(x => x.kind === 'op') as Extract<(typeof r.results)[number], { kind: 'op' }>
  return Object.fromEntries(op.values.map(v => [v.name, v.value]))
}

test('node names are case-insensitive: top level, subcircuit pins, .ic', () => {
  expect(opOf('t\nV1 IN 0 5\nR1 in 0 1k\n.op')['i(V1)']).toBeCloseTo(-5e-3, 10)
  expect(opOf('t\n.subckt S IN OUT\nR1 in out 1k\n.ends\nV1 a 0 1\nX1 a 0 S\n.op')['i(V1)']).toBeCloseTo(-1e-3, 10)
  const n = parseNetlist('t\n.subckt S p\nC1 P mid 1n\nR1 mid 0 1k\n.ends\nR4 a 0 1k\nX1 a S\n.ic v(A)=1 v(x1.MID)=2')
  expect(n.warnings).toEqual([])
  expect(n.ic).toEqual({ a: 1, 'X1.mid': 2 })
})

test('PULSE with td = tr = 0: the DC value is v1, as at the start of a transient', () => {
  const n = parseNetlist('t\nV1 in 0 PULSE(0 5 0 0 0 1m 2m)\nR1 in 0 1k\n.op')
  expect(el(n, 'V1').dc).toBe(0)
  expect(waveAt(el(n, 'V1').wave as never, 0, 1e-6)).toBe(0)
})

test('.model inside a .subckt is local to it', () => {
  const sub = (s: string, is: string) => `.subckt ${s} a b\n.model DX D(Is=${is})\nD1 a b DX\n.ends\n`
  const src = 't\n' + sub('s1', '1e-14') + sub('s2', '1e-6') + 'V1 in 0 0.6\nX1 in 0 s1\n.op'
  const n = parseNetlist(src)
  expect(n.warnings).toEqual([])
  expect(el(n, 'X1.D1').model).toBe('s1/dx')
  expect(opOf(src)['i(V1)']).toBeCloseTo(-1.188e-4, 6)
  // and invisible at the top level
  expect(parseNetlist('t\n' + sub('s1', '1e-14') + 'D2 in 0 DX').errors.map(e => e.message)).toEqual(["D2: unknown model 'DX'"])
})

test('exponential subcircuit fan-out stops at an element budget', () => {
  let src = 't\n.subckt s0 a b\nR1 a b 1\n.ends\n'
  for (let i = 1; i <= 25; i++) src += `.subckt s${i} a b\nX1 a m s${i - 1}\nX2 m b s${i - 1}\n.ends\n`
  const t0 = performance.now(), n = parseNetlist(src + 'X1 in 0 s25')
  expect(performance.now() - t0).toBeLessThan(2000)
  expect(n.errors.map(e => e.message)).toEqual([expect.stringMatching(/more than 50000 elements/)])
})

test('switch ON/OFF sets the initial state without a warning', () => {
  const sw = (kw: string) => parseNetlist(`t\nS1 b 0 c 0 SM ${kw}\n.model SM SW(Vt=0.5 Vh=0.2)`)
  expect(sw('ON').warnings).toEqual([])
  expect(el(sw('ON'), 'S1').init).toBe(true)
  expect(el(sw('off'), 'S1').init).toBe(false)
  expect(el(sw(''), 'S1').init).toBeUndefined()
})

test('unbraced .param functions keep their commas; element lines still treat commas as spaces', () => {
  const n = parseNetlist('t\n.param a=max(1,2), b=min(a,\n+ 7) c=3\nV1 1 0 {a+b+c}\nR1 1 0 1k\nV2 2 0 PWL(0,0 1m,5)\n.op\n.end')
  expect(n.errors).toEqual([])
  expect(el(n, 'V1').dc).toBe(7)
  expect(el(n, 'V2').wave).toEqual({ kind: 'pwl', points: [[0, 0], [1e-3, 5]] })
})
