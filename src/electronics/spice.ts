// SPICE netlists (a practical ngspice-compatible subset) parsed for the simulator in sim.ts.
// Subcircuits are flattened here, so the simulator only sees primitive elements. A built-in library
// (common diodes, transistors, MOSFETs and two op-amp macromodels) works without any .model line.

/** Character offsets into the netlist text, for editor diagnostics. */
export type Span = { start: number; end: number }

export type Waveform =
  | { kind: 'pulse'; v1: number; v2: number; td: number; tr: number; tf: number; pw: number; per: number }
  /** phase in degrees */
  | { kind: 'sin'; vo: number; va: number; freq: number; td: number; theta: number; phase?: number }
  | { kind: 'exp'; v1: number; v2: number; td1: number; tau1: number; td2: number; tau2: number }
  | { kind: 'pwl'; points: [number, number][] }

export type Element =
  | { kind: 'R' | 'C' | 'L'; name: string; nodes: [string, string]; value: number; ic?: number; span: Span }
  | { kind: 'V' | 'I'; name: string; nodes: [string, string]; dc: number; ac?: { mag: number; phase: number }; wave?: Waveform; span: Span }
  /** E: VCVS, G: VCCS (controlled by the voltage across ctrl) */
  | { kind: 'E' | 'G'; name: string; nodes: [string, string]; ctrl: [string, string]; gain: number; span: Span }
  /** F: CCCS, H: CCVS (controlled by the current through voltage source vsrc) */
  | { kind: 'F' | 'H'; name: string; nodes: [string, string]; vsrc: string; gain: number; span: Span }
  | { kind: 'D'; name: string; nodes: [string, string]; model: string; area: number; span: Span }
  /** nodes: collector, base, emitter */
  | { kind: 'Q'; name: string; nodes: [string, string, string]; model: string; area: number; span: Span }
  /** nodes: drain, gate, source, bulk */
  | { kind: 'M'; name: string; nodes: [string, string, string, string]; model: string; w: number; l: number; span: Span }
  /** a voltage-controlled switch: S name n+ n- c+ c- model */
  /** init: the ON/OFF keyword, the starting state while the control voltage is inside the hysteresis band */
  | { kind: 'S'; name: string; nodes: [string, string]; ctrl: [string, string]; model: string; init?: boolean; span: Span }

/** params are keyed in lower case ("is", "bf", "vto") */
export type Model = { name: string; type: 'D' | 'NPN' | 'PNP' | 'NMOS' | 'PMOS' | 'SW'; params: Record<string, number>; span?: Span }

export type Analysis =
  | { kind: 'op' }
  | { kind: 'dc'; source: string; start: number; stop: number; step: number }
  | { kind: 'ac'; sweep: 'dec' | 'oct' | 'lin'; points: number; fstart: number; fstop: number }
  | { kind: 'tran'; step: number; stop: number; start: number; maxStep?: number; uic: boolean }

export type Problem = { message: string; span?: Span }

export type Netlist = {
  title: string
  /** subcircuits flattened: X1's R1 is "X1.R1", its internal node n1 "X1.n1"; ground is "0" (gnd/GND alias it) */
  elements: Element[]
  /** keyed by lower-case name; built-in models the circuit uses are included */
  models: Record<string, Model>
  analyses: Analysis[]
  /** .ic node voltages */
  ic: Record<string, number>
  /** every node name except ground */
  nodes: string[]
  errors: Problem[]
  warnings: Problem[]
}

// powers of ten; dividing by 10^n for the small ones keeps 5u exactly 5e-6
const SUFFIX: Record<string, number> = { t: 12, g: 9, meg: 6, k: 3, m: -3, u: -6, 'µ': -6, 'μ': -6, n: -9, p: -12, f: -15 }
// the RKM group is one digit: "4k7" is 4.7k, but a part number like 1N4148 is not 1.4148 n
const NUM = /^([+-]?(?:\d+\.?\d*|\.\d+))(e[+-]?\d+)?(meg|mil|[tgkmunpfµμ])?(\d?)[\p{L}°]*$/iu

/** "4k7" → 4700, "1meg" → 1e6, "10u" → 1e-5, "2.2nF" → 2.2e-9; null if it isn't a number (a part
 *  number such as "1N4148" included: RKM notation takes a single digit). */
export function parseValue(s: string): number | null {
  const m = NUM.exec(s.trim())
  if (!m) return null
  const [, mant, exp, suf, rkm] = m
  if (rkm && (!suf || exp || mant.includes('.'))) return null // "4k7" style takes a plain integer only
  const v = rkm ? +`${mant}.${rkm}` : +(mant + (exp ?? ''))
  const e = SUFFIX[suf?.toLowerCase() ?? '']
  return suf?.toLowerCase() === 'mil' ? v * 25.4e-6 : e === undefined ? v : e < 0 ? v / 10 ** -e : v * 10 ** e
}

/** A source waveform's value at time t. Defaults SPICE ties to the analysis (rise and fall times of
 *  0 mean tstep, a sine's frequency of 0 means 1/tstop) use tstep/tstop. */
export function waveAt(w: Waveform, t: number, tstep = 0, tstop = 0): number {
  switch (w.kind) {
    case 'pulse': {
      if (t <= w.td) return w.v1 // SPICE: V1 up to and at TD, so the DC value of PULSE(v1 v2 0 0 …) is v1
      const tr = w.tr > 0 ? w.tr : tstep, tf = w.tf > 0 ? w.tf : tstep
      let x = t - w.td
      if (w.per > 0 && Number.isFinite(w.per)) x %= w.per
      if (x < tr) return w.v1 + (w.v2 - w.v1) * x / tr
      if (x < tr + w.pw) return w.v2
      if (x < tr + w.pw + tf) return w.v2 + (w.v1 - w.v2) * (x - tr - w.pw) / tf
      return w.v1
    }
    case 'sin': {
      const ph = (w.phase ?? 0) * Math.PI / 180, f = w.freq > 0 ? w.freq : tstop > 0 ? 1 / tstop : 0
      if (t < w.td) return w.vo + w.va * Math.sin(ph)
      return w.vo + w.va * Math.exp(-(t - w.td) * w.theta) * Math.sin(2 * Math.PI * f * (t - w.td) + ph)
    }
    case 'exp': {
      const rise = (x: number, tau: number) => (x <= 0 ? 0 : tau > 0 ? 1 - Math.exp(-x / tau) : 1)
      const tau1 = w.tau1 > 0 ? w.tau1 : tstep, tau2 = w.tau2 > 0 ? w.tau2 : tstep
      const td2 = w.td2 > 0 ? w.td2 : w.td1 + tstep
      return w.v1 + (w.v2 - w.v1) * rise(t - w.td1, tau1) + (w.v1 - w.v2) * rise(t - td2, tau2)
    }
    case 'pwl': {
      const p = w.points
      if (t <= p[0][0]) return p[0][1]
      for (let i = 1; i < p.length; i++) {
        const [t1, v1] = p[i]
        if (t <= t1) { const [t0, v0] = p[i - 1]; return t1 > t0 ? v0 + (v1 - v0) * (t - t0) / (t1 - t0) : v1 }
      }
      return p[p.length - 1][1]
    }
  }
}

// --- lexing ---------------------------------------------------------------------------------

type Tok = { t: string; start: number; end: number }
type Line = { toks: Tok[]; span: Span }
type Scope = Map<string, number>

/** keepComma: emit ',' as a token (.param expressions like max(1,2)); elsewhere it is whitespace, as in PWL(0,0 1m,5) */
function tokens(raw: string, base: number, keepComma = false): Tok[] {
  let end = raw.length
  const semi = raw.indexOf(';'), dollar = /(^|\s)\$(\s|$)/.exec(raw)
  if (semi >= 0) end = semi
  if (dollar && dollar.index < end) end = dollar.index
  const out: Tok[] = []
  for (let i = 0; i < end;) {
    const c = raw[i], j = i
    if (/\s/.test(c) || (c === ',' && !keepComma)) { i++; continue }
    if (c === '(' || c === ')' || c === '=' || c === ',') i++
    else if (c === '{') {
      for (let depth = 0; i < end; i++) {
        if (raw[i] === '{') depth++
        else if (raw[i] === '}' && --depth === 0) { i++; break }
      }
    } else while (i < end && !/[\s,()={]/.test(raw[i])) i++
    out.push({ t: raw.slice(j, i), start: base + j, end: base + i })
  }
  return out
}

/** Logical lines: comments dropped, '+' continuations joined. With `title`, the first line is the title. */
function lex(text: string, title: boolean, warnings: Problem[]) {
  const lines: Line[] = []
  let head = ''
  for (let s = 0, n = 0; s <= text.length; n++) {
    let e = text.indexOf('\n', s)
    if (e < 0) e = text.length
    const raw = text.slice(s, e).replace(/\r$/, '')
    if (n === 0 && title) head = raw.trim().replace(/^(\*|\.title\b)\s*/i, '') // KiCad writes ".title …"
    else if (!/^\s*\*/.test(raw)) {
      const cont = /^\s*\+/.test(raw), prev = lines[lines.length - 1]
      const toks = tokens(raw, s, cont ? prev?.toks[0].t.toLowerCase() === '.param' : /^\s*\.param\b/i.test(raw))
      if (toks.length && toks[0].t.startsWith('+')) {
        const [p, ...more] = toks
        const rest = p.t === '+' ? more : [{ t: p.t.slice(1), start: p.start + 1, end: p.end }, ...more]
        const last = lines[lines.length - 1]
        if (last) { last.toks.push(...rest); last.span.end = s + raw.length }
        else warnings.push({ message: 'continuation line (+) with no line to continue', span: { start: s, end: s + raw.length } })
      } else if (toks.length) lines.push({ toks, span: { start: s + raw.length - raw.trimStart().length, end: s + raw.trimEnd().length } })
    }
    s = e + 1
  }
  return { head, lines }
}

// --- expressions ------------------------------------------------------------------------------

const FN: Record<string, (...a: number[]) => number> = {
  sqrt: Math.sqrt, abs: Math.abs, exp: Math.exp, ln: Math.log, log: Math.log, log10: Math.log10,
  sin: Math.sin, cos: Math.cos, tan: Math.tan, atan: Math.atan, min: Math.min, max: Math.max, pow: Math.pow,
}

/** A {…} / .param expression: + - * / ^, parentheses, unary minus, parameters, a few functions.
 *  A string result is the error. */
function evaluate(src: string, scope: Scope): number | string {
  let i = 0
  const fail = (m: string): never => { throw new Error(m) }
  const ws = () => { while (/\s/.test(src[i] ?? '')) i++ }
  const peek = () => (ws(), src[i])
  const expr = (): number => {
    let v = term()
    for (let c = peek(); c === '+' || c === '-'; c = peek()) { i++; const r = term(); v = c === '+' ? v + r : v - r }
    return v
  }
  const term = (): number => {
    let v = unary()
    for (let c = peek(); c === '*' || c === '/'; c = peek()) { i++; const r = unary(); v = c === '*' ? v * r : v / r }
    return v
  }
  const unary = (): number => {
    const c = peek()
    if (c === '-') { i++; return -unary() }
    if (c === '+') { i++; return unary() }
    const b = atom()
    if (peek() === '^') { i++; return b ** unary() }
    return b
  }
  const atom = (): number => {
    const c = peek(), rest = src.slice(i)
    if (c === '(') { i++; const v = expr(); if (peek() !== ')') fail("missing ')'"); i++; return v }
    const num = /^(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?[a-zµμ\d]*/i.exec(rest)
    if (num) { i += num[0].length; return parseValue(num[0]) ?? fail(`'${num[0]}' is not a number`) }
    const id = /^[a-z_]\w*/i.exec(rest)
    if (!id) return fail(c === undefined ? 'unexpected end of expression' : `unexpected '${c}'`)
    i += id[0].length
    const name = id[0].toLowerCase()
    if (peek() === '(') {
      const f = FN[name] ?? fail(`unknown function '${id[0]}'`)
      i++
      const args: number[] = []
      if (peek() !== ')') for (;;) { args.push(expr()); if (peek() !== ',') break; i++ }
      if (peek() !== ')') fail("missing ')'")
      i++
      return f(...args)
    }
    return scope.get(name) ?? (name === 'pi' ? Math.PI : fail(`unknown parameter '${id[0]}'`))
  }
  try {
    const v = expr()
    if (peek() !== undefined) fail(`unexpected '${src[i]}'`)
    return Number.isFinite(v) ? v : 'the expression is not a finite number'
  } catch (e) { return (e as Error).message }
}

// --- built-in library -------------------------------------------------------------------------

// Diodes and BJTs: the manufacturers' published SPICE models (Vishay / Diodes Inc for 1N4148,
// 1N4007, 1N5819; onsemi for 2N3904, 2N2222, 2N3906), zener and LEDs fitted to datasheet curves
// (1N4733: 5.1 V at Izt 49 mA; red LED 1.9-2.0 V and blue 3.0 V at 10 mA). MOSFETs are level-1
// fits to datasheet Vgs(th), Rds(on) and Ciss/Crss/Coss at the default W = L (so Kp is W/L-free);
// their overlap caps are per metre of the default W = 100 µm. Generic D/NPN/PNP/NMOS/PMOS/SW names
// give friendly defaults.
const LIB_TEXT = `
.model D D(Is=1e-14)
.model 1N4148 D(Is=2.52n Rs=0.568 N=1.752 Cjo=4p M=0.4 Tt=20n BV=100 IBV=100u)
.model 1N4007 D(Is=7.03n Rs=0.034 N=1.81 Cjo=10p Vj=0.7 M=0.5 Tt=100n BV=1000 IBV=5u)
.model 1N5819 D(Is=31.7u Rs=0.051 N=1.373 Cjo=110p Vj=0.35 M=0.35 BV=40 IBV=1m)
.model 1N4733 D(Is=1n Rs=1 N=1.2 Cjo=380p Vj=0.75 M=0.33 BV=5.05 IBV=49m)
.model LED D(Is=1e-18 N=2 Rs=2 Cjo=15p BV=5 IBV=10u)
.model LED_BLUE D(Is=5e-19 N=3 Rs=10 Cjo=15p BV=5 IBV=10u)
.model NPN NPN(Is=1e-14 Bf=100 Vaf=100)
.model PNP PNP(Is=1e-14 Bf=100 Vaf=100)
.model 2N3904 NPN(Is=6.734f Bf=416.4 Ne=1.259 Ise=6.734f Ikf=66.78m Br=0.7371 Nc=2 Vaf=74.03
+ Cjc=3.638p Mjc=0.3085 Vjc=0.75 Cje=4.493p Mje=0.2593 Vje=0.75 Tr=239.5n Tf=301.2p Rb=10 Rc=1)
.model 2N2222 NPN(Is=14.34f Bf=255.9 Ne=1.307 Ise=14.34f Ikf=0.2847 Br=6.092 Nc=2 Vaf=74.03
+ Cjc=7.306p Mjc=0.3416 Vjc=0.75 Cje=22.01p Mje=0.377 Vje=0.75 Tr=46.91n Tf=411.1p Rb=10 Rc=1)
.model 2N3906 PNP(Is=1.41f Bf=180.7 Ne=1.5 Ikf=80m Br=4.977 Nc=2 Vaf=18.7
+ Cjc=9.728p Mjc=0.5776 Vjc=0.75 Cje=8.063p Mje=0.3677 Vje=0.75 Tr=33.42n Tf=179.3p Rb=10 Rc=2.5)
.model NMOS NMOS(Vto=1 Kp=20m Lambda=0.01)
.model PMOS PMOS(Vto=-1 Kp=20m Lambda=0.01)
.model 2N7000 NMOS(Vto=2.1 Kp=0.1 Lambda=0.005 Is=1e-15 Cgso=1.5e-7 Cgdo=5e-8 Cbd=6p)
.model BSS138 NMOS(Vto=1.3 Kp=0.25 Lambda=0.01 Is=1e-15 Cgso=2.1e-7 Cgdo=6e-8 Cbd=7p)
.model BSS84 PMOS(Vto=-1.7 Kp=0.06 Lambda=0.02 Is=1e-15 Cgso=2e-7 Cgdo=5e-8 Cbd=10p)
.model SW SW(Ron=1 Roff=1e12 Vt=0 Vh=0)
.model OPAMP_CLAMP D(Is=1e-15 N=0.02)

* single pole: A0 = 1e5 with its pole at 10 Hz, so GBW = 1 MHz; 10 ohm output
.subckt OPAMP inp inn out
G1 0 int inp inn 1m
R1 int 0 100Meg
C1 int 0 159.155p
E1 buf 0 int 0 1
Rout buf out 10
.ends

* OPAMP with the gain node clamped to the rails, through buffered copies so the rails carry no load
.subckt OPAMP5 inp inn out vcc vee
G1 0 int inp inn 1m
R1 int 0 100Meg
C1 int 0 159.155p
Ehi hi 0 vcc 0 1
Elo lo 0 vee 0 1
Dhi int hi OPAMP_CLAMP
Dlo lo int OPAMP_CLAMP
E1 buf 0 int 0 1
Rout buf out 10
.ends
`

// --- parsing ----------------------------------------------------------------------------------

/** models: its own .model lines, registered as "subckt/model" so same-named models of two subcircuits stay apart */
type Def = { name: string; pins: Tok[]; params: [string, Tok][]; body: Line[]; models: Line[]; lib: boolean }
type Cx = {
  errors: Problem[]; warnings: Problem[]
  models: Map<string, Model>; defs: Map<string, Def>; params: Scope
  elements: Element[]; names: Set<string>; analyses: Analysis[]; ic: Record<string, number>
  /** the element budget ran out (reported once) */
  overflow: boolean
}
/** where an element line is being expanded: X instance prefix, pin → outer node, parameters */
type Env = { prefix: string; pins: Map<string, string>; scope: Scope; span?: Span; stack: string[] }

const MODEL_TYPES = ['D', 'NPN', 'PNP', 'NMOS', 'PMOS', 'SW'] as const
const IGNORED = /^\.(options?|temp|save|print|probe|plot|width|four|meas(ure)?|nodeset|global|func|csparam|title|noise|tf|sens|pz|disto)$/
const isGround = (t: string) => t === '0' || t.toLowerCase() === 'gnd'
/** node names are case-insensitive (as in ngspice), so they are folded to lower case; the X1. prefix keeps its spelling */
const nodeOf = (env: Env, t: Tok) => { const k = t.t.toLowerCase(); return isGround(k) ? '0' : env.pins.get(k) ?? env.prefix + k }
const spanOf = (t: Tok): Span => ({ start: t.start, end: t.end })

function newCx(): Cx {
  return { errors: [], warnings: [], models: new Map(), defs: new Map(), params: new Map(), elements: [], names: new Set(), analyses: [], ic: {}, overflow: false }
}

function value(cx: Cx, tok: Tok | undefined, scope: Scope, who: string, at?: Span): number | null {
  if (!tok) return null
  const t = tok.t
  const r = t[0] === '{' ? (t.endsWith('}') ? evaluate(t.slice(1, -1), scope) : "missing '}'")
    : parseValue(t) ?? scope.get(t.toLowerCase()) ?? `'${t}' is not a number`
  if (typeof r === 'number') return r
  cx.errors.push({ message: `${who}: ${r}`, span: at ?? spanOf(tok) })
  return null
}
const isNum = (tok: Tok | undefined, scope: Scope) => !!tok && (tok.t[0] === '{' || parseValue(tok.t) !== null || scope.has(tok.t.toLowerCase()))

function pairs(toks: Tok[]) {
  const kv = new Map<string, Tok>(), flags: Tok[] = []
  for (let i = 0; i < toks.length; i++) {
    if (toks[i + 1]?.t === '=' && toks[i + 2]) { kv.set(toks[i].t.toLowerCase(), toks[i + 2]); i += 2 }
    else if (toks[i].t !== '(' && toks[i].t !== ')') flags.push(toks[i])
  }
  return { kv, flags }
}

function parseModel(cx: Cx, line: Line, scope = '') {
  const [, name, type, ...rest] = line.toks
  if (!type) return cx.errors.push({ message: '.model: expected ".model name type(params…)"', span: line.span })
  const T = MODEL_TYPES.find(m => m === type.t.toUpperCase())
  if (!T) return cx.errors.push({ message: `.model ${name.t}: type '${type.t}' is not supported (D, NPN, PNP, NMOS, PMOS, SW)`, span: spanOf(type) })
  const params: Record<string, number> = {}
  const { kv, flags } = pairs(rest)
  for (const [k, tok] of kv) {
    if (isNum(tok, cx.params)) { const v = value(cx, tok, cx.params, `.model ${name.t} ${k}`); if (v !== null) params[k] = v }
    else cx.warnings.push({ message: `.model ${name.t}: '${k}=${tok.t}' ignored`, span: spanOf(tok) })
  }
  if (flags.length) cx.warnings.push({ message: `.model ${name.t}: '${flags.map(f => f.t).join(' ')}' ignored`, span: spanOf(flags[0]) })
  if ((T === 'NMOS' || T === 'PMOS') && params.level !== undefined && params.level !== 1)
    cx.warnings.push({ message: `.model ${name.t}: level ${params.level} is simulated with the level-1 (Shichman-Hodges) equations`, span: line.span })
  const key = scope + name.t.toLowerCase()
  if (cx.models.has(key)) cx.warnings.push({ message: `.model ${name.t} is defined twice; the last one is used`, span: line.span })
  cx.models.set(key, { name: name.t, type: T, params, span: line.span })
}

/** .subckt bodies and .model lines are pulled out; returns the top-level lines up to .end. */
function collect(cx: Cx, lines: Line[], lib: boolean): Line[] {
  const top: Line[] = [], open: Def[] = [], models: Line[] = []
  let control: Line | null = null
  for (const line of lines) {
    const w = line.toks[0].t.toLowerCase()
    if (control) { if (w === '.endc') control = null; continue }
    if (w === '.control') { control = line; cx.warnings.push({ message: '.control blocks are ignored', span: line.span }); continue }
    if (w === '.end') break
    if (w === '.subckt') {
      const [, name, ...rest] = line.toks
      if (!name) { cx.errors.push({ message: '.subckt: expected ".subckt name pins…"', span: line.span }); continue }
      let k = rest.findIndex((t, i) => t.t.toLowerCase() === 'params:' || rest[i + 1]?.t === '=')
      if (k < 0) k = rest.length
      const def: Def = { name: name.t, pins: rest.slice(0, k), params: [...pairs(rest.slice(k)).kv], body: [], models: [], lib }
      if (cx.defs.has(name.t.toLowerCase())) cx.warnings.push({ message: `.subckt ${name.t} is defined twice; the last one is used`, span: line.span })
      cx.defs.set(name.t.toLowerCase(), def) // nested definitions are visible everywhere
      open.push(def)
    } else if (w === '.ends') {
      if (!open.pop()) cx.errors.push({ message: '.ends without a .subckt', span: line.span })
    } else if (w === '.model') (open.length ? open[open.length - 1].models : models).push(line)
    else (open.length ? open[open.length - 1].body : top).push(line)
  }
  for (const d of open) cx.errors.push({ message: `.subckt ${d.name} has no .ends`, span: lines.find(l => l.toks[1]?.t === d.name)?.span })
  if (control) cx.errors.push({ message: '.control without .endc', span: control.span })
  // parameters first, so models and elements can use them wherever they are defined
  if (!lib) for (const l of top) if (l.toks[0].t.toLowerCase() === '.param') params(cx, l, cx.params, cx.params)
  for (const l of models) parseModel(cx, l)
  for (const d of cx.defs.values()) for (const l of d.models) parseModel(cx, l, d.name.toLowerCase() + '/')
  return top
}

/** .param a=1k b={a*2} … into `into`, expressions evaluated in `scope` */
function params(cx: Cx, line: Line, scope: Scope, into: Scope, at?: Span) {
  const t = line.toks
  for (let i = 1; i < t.length;) {
    if (t[i + 1]?.t !== '=' || !t[i + 2]) { cx.errors.push({ message: '.param: expected "name = value"', span: at ?? spanOf(t[i]) }); return }
    const name = t[i].t, start = i + 2
    let j = start + 1
    while (j < t.length && t[j + 1]?.t !== '=') j++
    let e = j
    while (e > start + 1 && t[e - 1].t === ',') e-- // "a=1, b=2"
    const src = t.slice(start, e).map(x => x.t).join(' ')
    const v = evaluate(/^\{.*\}$/s.test(src) ? src.slice(1, -1) : src, scope)
    if (typeof v === 'string') cx.errors.push({ message: `.param ${name}: ${v}`, span: at ?? { start: t[start].start, end: t[e - 1].end } })
    else into.set(name.toLowerCase(), v)
    i = j
  }
}

function expand(cx: Cx, lines: Line[], env: Env) {
  for (const line of lines) {
    const w = line.toks[0].t.toLowerCase()
    if (w[0] !== '.') element(cx, line, env)
    else if (w === '.param') { if (env.stack.length) params(cx, line, env.scope, env.scope, env.span) }
    else if (env.stack.length) cx.warnings.push({ message: `${line.toks[0].t} inside a subcircuit is ignored`, span: env.span ?? line.span })
    else command(cx, line)
  }
}

function command(cx: Cx, line: Line) {
  const [c, ...a] = line.toks, w = c.t.toLowerCase(), sc = cx.params
  const val = (t: Tok | undefined) => value(cx, t, sc, c.t)
  const err = (m: string, span = line.span) => { cx.errors.push({ message: `${c.t}: ${m}`, span }) }
  if (w === '.op') cx.analyses.push({ kind: 'op' })
  else if (w === '.dc') {
    if (a.length < 4) return err('expected ".dc source start stop step"')
    const [start, stop, step] = [val(a[1]), val(a[2]), val(a[3])]
    if (start === null || stop === null || step === null) return
    if (step === 0 || (stop - start) / step < 0) return err('the step must be non-zero and go from start towards stop', spanOf(a[3]))
    if ((stop - start) / step > 1e6) return err('more than a million sweep points')
    if (a.length > 4) cx.warnings.push({ message: '.dc: only the first sweep is simulated', span: spanOf(a[4]) })
    cx.analyses.push({ kind: 'dc', source: a[0].t, start, stop, step })
  } else if (w === '.ac') {
    const sweep = a[0]?.t.toLowerCase()
    if (a.length < 4 || (sweep !== 'dec' && sweep !== 'oct' && sweep !== 'lin')) return err('expected ".ac dec|oct|lin points fstart fstop"')
    const [points, fstart, fstop] = [val(a[1]), val(a[2]), val(a[3])]
    if (points === null || fstart === null || fstop === null) return
    if (!(points >= 1) || points > 1e5) return err('the number of points must be 1 or more', spanOf(a[1]))
    if (fstart <= 0 && sweep !== 'lin') return err('fstart must be above 0 Hz', spanOf(a[2]))
    if (fstart < 0 || fstop < fstart) return err('expected 0 ≤ fstart ≤ fstop')
    cx.analyses.push({ kind: 'ac', sweep, points: Math.round(points), fstart, fstop })
  } else if (w === '.tran') {
    const uic = a.some(t => t.t.toLowerCase() === 'uic'), v = a.filter(t => t.t.toLowerCase() !== 'uic')
    if (v.length < 2) return err('expected ".tran tstep tstop [tstart [tmax]] [uic]"')
    const nums = v.slice(0, 4).map(val)
    if (nums.includes(null)) return
    const [step, stop, start = 0, maxStep] = nums as number[]
    if (!(step > 0)) return err('tstep must be above 0', spanOf(v[0]))
    if (!(stop > start) || start < 0) return err('expected 0 ≤ tstart < tstop')
    if (maxStep !== undefined && !(maxStep > 0)) return err('tmax must be above 0', spanOf(v[3]))
    cx.analyses.push({ kind: 'tran', step, stop, start, ...(maxStep !== undefined ? { maxStep } : {}), uic })
  } else if (w === '.ic') {
    for (let i = 0; i < a.length; i += 6) {
      const [v, open, node, close, eq, x] = a.slice(i, i + 6)
      if (v?.t.toLowerCase() !== 'v' || open?.t !== '(' || !node || close?.t !== ')' || eq?.t !== '=' || !x) return err('expected ".ic v(node)=value …"', a[i] ? spanOf(a[i]) : line.span)
      const n = val(x)
      if (n === null) continue
      if (isGround(node.t)) cx.warnings.push({ message: '.ic on ground is ignored', span: spanOf(node) })
      else cx.ic[node.t.toLowerCase()] = n
    }
  } else if (/^\.(include|inc|lib)$/.test(w)) err('other files cannot be included here; paste the models into the netlist')
  else if (w === '.param' || w === '.endc') { /* .param was evaluated up front */ }
  else if (IGNORED.test(w)) cx.warnings.push({ message: `${c.t} is ignored`, span: line.span })
  else cx.warnings.push({ message: `unknown command ${c.t} ignored`, span: line.span })
}

const UNSUPPORTED: Record<string, string> = { B: 'behavioural sources', K: 'coupled inductors', T: 'transmission lines', W: 'current-controlled switches', J: 'JFETs', Z: 'MESFETs', U: 'uniform RC lines', O: 'lossy lines', A: 'XSPICE code models' }

function element(cx: Cx, line: Line, env: Env) {
  const [nt, ...r] = line.toks
  const name = env.prefix + nt.t, span = env.span ?? line.span, L = nt.t[0].toUpperCase()
  const at = (t: Tok | undefined) => env.span ?? (t ? spanOf(t) : line.span)
  const err = (m: string, s = span) => { cx.errors.push({ message: `${name}: ${m}`, span: s }) }
  const val = (t: Tok | undefined) => (t ? value(cx, t, env.scope, name, env.span) : (err('a value is missing'), null))
  const node = (t: Tok) => nodeOf(env, t)
  const need = (k: number, usage: string) => (r.length >= k ? true : (err(`expected "${usage}"`), false))
  const ignored = (toks: Tok[], what = 'ignored') => { if (toks.length) cx.warnings.push({ message: `${name}: '${toks.map(t => t.t).join(' ')}' ${what}`, span: at(toks[0]) }) }
  const add = (e: Element) => {
    const key = e.name.toLowerCase()
    if (cx.names.has(key)) return err('another element has the same name')
    cx.names.add(key)
    cx.elements.push(e)
  }
  const two = (): [string, string] => [node(r[0]), node(r[1])]

  if (UNSUPPORTED[L]) return err(`${UNSUPPORTED[L]} (${L}) are not supported`)
  switch (L) {
    case 'R': case 'C': case 'L': {
      if (!need(3, `${nt.t} n+ n- value`)) return
      let v = val(r[2])
      if (v === null) return
      const { kv, flags } = pairs(r.slice(3))
      let ic: number | undefined
      for (const [k, t] of kv) {
        if (k === 'ic' && L !== 'R') { const x = val(t); if (x !== null) ic = x }
        else ignored([t], `(${k}) ignored`)
      }
      ignored(flags)
      if (L === 'R' && v === 0) { cx.warnings.push({ message: `${name}: 0 Ω is simulated as 1 mΩ`, span }); v = 1e-3 }
      return add({ kind: L, name, nodes: two(), value: v, ...(ic !== undefined ? { ic } : {}), span })
    }
    case 'V': case 'I': {
      if (!need(2, `${nt.t} n+ n- [dc v] [ac mag [phase]] [pulse(…)|sin(…)|exp(…)|pwl(…)]`)) return
      let dc: number | null | undefined, ac: { mag: number; phase: number } | undefined, wave: Waveform | undefined
      const s = r.slice(2)
      for (let i = 0; i < s.length; i++) {
        const w = s[i].t.toLowerCase()
        if (w === 'dc') { dc = val(s[++i]); if (dc === null) return }
        else if (w === 'ac') {
          const mag = isNum(s[i + 1], env.scope) ? val(s[++i]) : 1
          const phase = isNum(s[i + 1], env.scope) ? val(s[++i]) : 0
          if (mag === null || phase === null) return
          ac = { mag, phase }
        } else if (/^(pulse|sin|exp|pwl)$/.test(w)) {
          const args: Tok[] = []
          if (s[i + 1]?.t === '(') { for (i += 2; i < s.length && s[i].t !== ')'; i++) args.push(s[i]) }
          else while (isNum(s[i + 1], env.scope)) args.push(s[++i])
          const v = args.map(val)
          if (v.includes(null)) return
          wave = waveform(w, v as number[], m => err(m, at(s[i])))
          if (!wave) return
        } else if (/^(sffm|am|trnoise|trrandom|distof[12])$/.test(w)) return err(`${s[i].t} sources are not supported`, at(s[i]))
        else if (dc === undefined && isNum(s[i], env.scope)) { dc = val(s[i]); if (dc === null) return }
        else return err(`unexpected '${s[i].t}'`, at(s[i]))
      }
      return add({ kind: L, name, nodes: two(), dc: dc ?? (wave ? waveAt(wave, 0) : 0), ...(ac ? { ac } : {}), ...(wave ? { wave } : {}), span })
    }
    case 'E': case 'G': {
      if (r[2] && /^(poly|value|vol|cur|table|laplace)$/i.test(r[2].t)) return err(`${r[2].t} (behavioural) controlled sources are not supported`)
      if (!need(5, `${nt.t} n+ n- nc+ nc- gain`)) return
      const gain = val(r[4])
      if (gain === null) return
      ignored(r.slice(5))
      return add({ kind: L, name, nodes: two(), ctrl: [node(r[2]), node(r[3])], gain, span })
    }
    case 'F': case 'H': {
      if (r[2] && /^poly$/i.test(r[2].t)) return err('POLY controlled sources are not supported')
      if (!need(4, `${nt.t} n+ n- vsource gain`)) return
      const gain = val(r[3])
      if (gain === null) return
      ignored(r.slice(4))
      return add({ kind: L, name, nodes: two(), vsrc: env.prefix + r[2].t, gain, span })
    }
    case 'D': {
      if (!need(3, `${nt.t} anode cathode model [area]`)) return
      const hasArea = isNum(r[3], env.scope), area = hasArea ? val(r[3]) : 1
      if (area === null) return
      ignored(r.slice(hasArea ? 4 : 3))
      return add({ kind: 'D', name, nodes: two(), model: resolve(cx, env, r[2].t), area, span })
    }
    case 'Q': {
      if (!need(4, `${nt.t} c b e [substrate] model [area]`)) return
      // a 4th node (substrate) is told apart from the model by being no model's name
      const m = r.length > 4 && !known(cx, env, r[3].t) ? 4 : 3
      const area = isNum(r[m + 1], env.scope) ? val(r[m + 1]) : 1
      if (area === null) return
      ignored(r.slice(isNum(r[m + 1], env.scope) ? m + 2 : m + 1))
      return add({ kind: 'Q', name, nodes: [node(r[0]), node(r[1]), node(r[2])], model: resolve(cx, env, r[m].t), area, span })
    }
    case 'M': {
      if (!need(5, `${nt.t} d g s b model [W=…] [L=…]`)) return
      const { kv, flags } = pairs(r.slice(5))
      let w = 100e-6, l = 100e-6
      for (const [k, t] of kv) {
        if (k === 'w' || k === 'l') { const x = val(t); if (x === null) return; if (!(x > 0)) return err(`${k.toUpperCase()} must be above 0`, at(t)); if (k === 'w') w = x; else l = x }
        else ignored([t], `(${k}) ignored`)
      }
      ignored(flags)
      return add({ kind: 'M', name, nodes: [node(r[0]), node(r[1]), node(r[2]), node(r[3])], model: resolve(cx, env, r[4].t), w, l, span })
    }
    case 'S': {
      if (!need(5, `${nt.t} n+ n- nc+ nc- model`)) return
      const rest = r.slice(5), st = rest.find(t => /^(on|off)$/i.test(t.t))
      ignored(rest.filter(t => t !== st))
      return add({ kind: 'S', name, nodes: two(), ctrl: [node(r[2]), node(r[3])], model: resolve(cx, env, r[4].t), ...(st ? { init: /^on$/i.test(st.t) } : {}), span })
    }
    case 'X': return instance(cx, line, env, name, span)
    default: return err(`unknown element type '${L}'`)
  }
}

/** a model name as seen from inside env: the innermost enclosing subcircuit's own model, else the global name */
function resolve(cx: Cx, env: Env, m: string) {
  for (let i = env.stack.length - 1; i >= 0; i--) {
    const s = env.stack[i], key = `${s}/${m.toLowerCase()}`, d = cx.defs.get(s) ?? LIB.defs.get(s)
    if ((d?.lib ? LIB : cx).models.has(key)) return key
  }
  return m
}
const known = (cx: Cx, env: Env, m: string) => { const k = resolve(cx, env, m).toLowerCase(); return cx.models.has(k) || LIB.models.has(k) }

function waveform(kind: string, v: number[], err: (m: string) => void): Waveform | undefined {
  const d = (i: number, x: number) => v[i] ?? x
  if (kind === 'pwl') {
    if (v.length < 2 || v.length % 2) return void err('PWL needs time-value pairs')
    const points: [number, number][] = []
    for (let i = 0; i < v.length; i += 2) points.push([v[i], v[i + 1]])
    if (points.some((p, i) => i > 0 && p[0] < points[i - 1][0])) return void err('PWL times must not decrease')
    return { kind: 'pwl', points }
  }
  if (v.length < 2) return void err(`${kind.toUpperCase()} needs at least two values`)
  if (kind === 'pulse') return { kind, v1: v[0], v2: v[1], td: d(2, 0), tr: d(3, 0), tf: d(4, 0), pw: d(5, Infinity), per: d(6, Infinity) }
  if (kind === 'sin') return { kind, vo: v[0], va: v[1], freq: d(2, 0), td: d(3, 0), theta: d(4, 0), phase: d(5, 0) }
  return { kind: 'exp', v1: v[0], v2: v[1], td1: d(2, 0), tau1: d(3, 0), td2: d(4, 0), tau2: d(5, 0) }
}

// nested subcircuits fan out exponentially (each level instantiating the last twice) and parsing runs on the UI thread
const MAX_ELEMENTS = 50_000

function instance(cx: Cx, line: Line, env: Env, name: string, span: Span) {
  const r = line.toks.slice(1)
  const err = (m: string) => { cx.errors.push({ message: `${name}: ${m}`, span }) }
  let k = r.findIndex((t, i) => t.t.toLowerCase() === 'params:' || r[i + 1]?.t === '=')
  if (k < 0) k = r.length
  if (k < 1) return err('expected "Xname nodes… subcircuit [params…]"')
  const sub = r[k - 1].t, nodes = r.slice(0, k - 1)
  const def = cx.defs.get(sub.toLowerCase()) ?? LIB.defs.get(sub.toLowerCase())
  if (!def) return err(`unknown subcircuit '${sub}'`)
  if (env.stack.includes(def.name.toLowerCase()) || env.stack.length > 30) return err(`${def.name} instantiates itself`)
  if (nodes.length !== def.pins.length) return err(`${def.name} has ${def.pins.length} pins (${def.pins.map(p => p.t).join(' ')}) but ${nodes.length} nodes are given`)
  // checked before expanding, so once the budget is spent every further instance is O(1)
  if (cx.elements.length >= MAX_ELEMENTS) {
    if (!cx.overflow) { cx.overflow = true; err(`the circuit flattens to more than ${MAX_ELEMENTS} elements`) }
    return
  }
  const scope: Scope = new Map(cx.params), given = new Set<string>()
  for (const [p, tok] of pairs(r.slice(r[k]?.t.toLowerCase() === 'params:' ? k + 1 : k)).kv) {
    if (!def.params.some(([q]) => q === p)) cx.warnings.push({ message: `${name}: ${def.name} has no parameter '${p}'`, span })
    const v = value(cx, tok, env.scope, name, env.span)
    if (v !== null) { scope.set(p, v); given.add(p) }
  }
  const inner = def.lib ? span : env.span
  for (const [p, tok] of def.params) if (!given.has(p)) { const v = value(cx, tok, scope, `${name} (${def.name})`, inner); if (v !== null) scope.set(p, v) }
  const pins = new Map(def.pins.map((p, i) => [p.t.toLowerCase(), nodeOf(env, nodes[i])]))
  expand(cx, def.body, { prefix: name + '.', pins, scope, span: inner, stack: [...env.stack, def.name.toLowerCase()] })
}

const LIB = (() => {
  const cx = newCx()
  collect(cx, lex(LIB_TEXT, false, cx.warnings).lines, true)
  return cx
})()
/** problems in the built-in library itself (for tests) */
export const libraryProblems = () => [...LIB.errors, ...LIB.warnings]
/** names of the built-in models and subcircuits */
export const libraryNames = () => ({ models: [...LIB.models.values()].map(m => m.name), subckts: [...LIB.defs.values()].map(d => d.name) })

const MODEL_FOR = { D: ['D'], Q: ['NPN', 'PNP'], M: ['NMOS', 'PMOS'], S: ['SW'] } as const

export function parseNetlist(text: string): Netlist {
  const cx = newCx()
  let title = ''
  try {
    const lx = lex(text, true, cx.warnings)
    title = lx.head
    // a title can be any text, so only flag what reads like a command or a typical "R1 in 0 1k" line
    const tt = tokens(title, 0)
    if (/^\.(op|dc|ac|tran|model|subckt|param|end|ic|include|lib|options?)\b/i.test(title)
      || (/^[rclvieghfdqmsx]\w*\d\w*$/i.test(tt[0]?.t ?? '') && tt.length >= 3 && tt.slice(1, 4).some(t => t.t === '0' || parseValue(t.t) !== null)))
      cx.warnings.push({ message: `the first line is the title, so "${title}" is not read as part of the circuit`, span: { start: 0, end: text.indexOf('\n') < 0 ? text.length : text.indexOf('\n') } })
    const top = collect(cx, lx.lines, false)
    expand(cx, top, { prefix: '', pins: new Map(), scope: cx.params, stack: [] })

    const vs = new Map(cx.elements.filter(e => e.kind === 'V').map(e => [e.name.toLowerCase(), e.name]))
    const models: Record<string, Model> = {}
    for (const e of cx.elements) {
      if (e.kind === 'F' || e.kind === 'H') {
        const v = vs.get(e.vsrc.toLowerCase())
        if (v) e.vsrc = v
        else cx.errors.push({ message: `${e.name}: '${e.vsrc}' is not a voltage source`, span: e.span })
      } else if (e.kind === 'D' || e.kind === 'Q' || e.kind === 'M' || e.kind === 'S') {
        const key = e.model.toLowerCase(), m = cx.models.get(key) ?? LIB.models.get(key)
        if (!m) cx.errors.push({ message: `${e.name}: unknown model '${e.model}'`, span: e.span })
        else if (!(MODEL_FOR[e.kind] as readonly string[]).includes(m.type)) cx.errors.push({ message: `${e.name}: model '${e.model}' is a ${m.type} model, not ${MODEL_FOR[e.kind].join('/')}`, span: e.span })
        else models[key] = m
      }
    }
    for (const [k, m] of cx.models) models[k] ??= m
    for (const a of cx.analyses) if (a.kind === 'dc') {
      const src = cx.elements.find(e => (e.kind === 'V' || e.kind === 'I') && e.name.toLowerCase() === a.source.toLowerCase())
      if (src) a.source = src.name
      else cx.errors.push({ message: `.dc: '${a.source}' is not an independent voltage or current source` })
    }
    const nodes: string[] = [], seen = new Set(['0'])
    for (const e of cx.elements) for (const n of [...e.nodes, ...('ctrl' in e ? e.ctrl : [])]) if (!seen.has(n)) { seen.add(n); nodes.push(n) }
    // .ic keys are lower case; internal nodes keep their X1. prefix's spelling
    const byLower = new Map(nodes.map(n => [n.toLowerCase(), n])), ic: Record<string, number> = {}
    for (const [k, v] of Object.entries(cx.ic)) { const n = byLower.get(k); if (n) ic[n] = v; else cx.warnings.push({ message: `.ic: there is no node '${k}'` }) }
    cx.ic = ic
    if (!cx.elements.length && !cx.errors.length) cx.errors.push({ message: 'the netlist has no circuit elements' })
    return { title, elements: cx.elements, models, analyses: cx.analyses, ic: cx.ic, nodes, errors: cx.errors, warnings: cx.warnings }
  } catch (e) {
    return { title, elements: [], models: {}, analyses: [], ic: {}, nodes: [], errors: [...cx.errors, { message: `internal parser error: ${(e as Error).message}` }], warnings: cx.warnings }
  }
}
