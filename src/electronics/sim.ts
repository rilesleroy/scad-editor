// Circuit simulator: modified nodal analysis with Newton-Raphson for diodes, BJTs and MOSFETs.
// DC operating point, DC sweep, AC small-signal and transient, on netlists from spice.ts.
// Dense LU with partial pivoting (zero multipliers skipped, so ladders stay cheap), fine to a few
// hundred unknowns. Models follow SPICE3: diode with series resistance, breakdown and junction /
// transit-time charge; Gummel-Poon BJT without base/emitter/collector resistances (Rb, Re, Rc are
// ignored) or excess phase; MOSFET level 1 with constant overlap and bulk capacitances (no Meyer
// gate charge); a voltage-controlled switch with hysteresis. Everything at 27 °C.
import { eng } from './calc'
import { waveAt, type Analysis, type Element, type Model, type Netlist, type Problem, type Span, type Waveform } from './spice'

/** A real-valued vector: node voltages are "v(node)", source/inductor currents "i(V1)". */
export type Trace = { name: string; unit: 'V' | 'A'; values: Float64Array }
export type ComplexTrace = { name: string; unit: 'V' | 'A'; re: Float64Array; im: Float64Array }

export type SimResult =
  /** node voltages "v(n)", V-source and inductor currents "i(V1)" (SPICE sign: into the + terminal),
   *  and the power each independent source delivers "p(V1)" */
  | { kind: 'op'; values: { name: string; unit: 'V' | 'A' | 'W'; value: number }[] }
  | { kind: 'dc'; sweep: { name: string; unit: 'V' | 'A'; values: Float64Array }; traces: Trace[] }
  | { kind: 'ac'; freq: Float64Array; traces: ComplexTrace[] }
  | { kind: 'tran'; time: Float64Array; traces: Trace[] }

export type SimOutput = { results: SimResult[]; errors: Problem[]; warnings: Problem[]; ms: number }

export type SimOptions = {
  /** cap on stored points per analysis (transient steps are decimated beyond it) */
  maxPoints?: number
  /** polled between steps; return true to abandon the run */
  shouldStop?: () => boolean
}

const VT = 0.025864 // kT/q at 300.15 K
const GMIN = 1e-12, RELTOL = 1e-3, VNTOL = 1e-6, ABSTOL = 1e-12, TRTOL = 7
const GIC = 1e9 // holds .ic nodes during the transient's operating point
const MAX_STEPS = 1_000_000

class Fail extends Error {
  /** what the analysis computed before it failed, so a failed run still shows it */
  partial?: SimResult
  constructor(message: string, public span?: Span) { super(message) }
}
class Stopped extends Error {
  /** what the analysis computed before it was abandoned */
  partial?: SimResult
}
/** Attach the points an analysis recorded before it stopped or failed (undefined: none). */
function withPartial<E extends Fail | Stopped>(e: E, partial: SimResult | undefined) {
  if (partial) e.partial = partial
  return e
}

// --- linear algebra ---------------------------------------------------------------------------

/** In-place LU (row-major n×n) with partial pivoting; returns the first singular column, or -1. */
function factor(a: Float64Array, n: number, piv: Int32Array): number {
  for (let k = 0; k < n; k++) {
    let p = k, m = Math.abs(a[k * n + k])
    for (let i = k + 1; i < n; i++) { const v = Math.abs(a[i * n + k]); if (v > m) { m = v; p = i } }
    if (!(m > 1e-30)) return k
    piv[k] = p
    if (p !== k) for (let j = 0; j < n; j++) { const t = a[k * n + j]; a[k * n + j] = a[p * n + j]; a[p * n + j] = t }
    const rk = k * n, d = 1 / a[rk + k]
    for (let i = k + 1; i < n; i++) {
      const ri = i * n
      if (a[ri + k] === 0) continue
      const f = (a[ri + k] *= d)
      for (let j = k + 1; j < n; j++) a[ri + j] -= f * a[rk + j]
    }
  }
  return -1
}

function solve(a: Float64Array, n: number, piv: Int32Array, b: Float64Array) {
  for (let k = 0; k < n; k++) { const p = piv[k]; if (p !== k) { const t = b[k]; b[k] = b[p]; b[p] = t } }
  for (let i = 1; i < n; i++) { let s = b[i]; const ri = i * n; for (let j = 0; j < i; j++) s -= a[ri + j] * b[j]; b[i] = s }
  for (let i = n - 1; i >= 0; i--) { let s = b[i]; const ri = i * n; for (let j = i + 1; j < n; j++) s -= a[ri + j] * b[j]; b[i] = s / a[ri + i] }
}

/** complex LU: real and imaginary parts in separate arrays */
function cfactor(ar: Float64Array, ai: Float64Array, n: number, piv: Int32Array): number {
  for (let k = 0; k < n; k++) {
    let p = k, m = ar[k * n + k] ** 2 + ai[k * n + k] ** 2
    for (let i = k + 1; i < n; i++) { const v = ar[i * n + k] ** 2 + ai[i * n + k] ** 2; if (v > m) { m = v; p = i } }
    if (!(m > 1e-60)) return k
    piv[k] = p
    if (p !== k) for (let j = 0; j < n; j++) {
      let t = ar[k * n + j]; ar[k * n + j] = ar[p * n + j]; ar[p * n + j] = t
      t = ai[k * n + j]; ai[k * n + j] = ai[p * n + j]; ai[p * n + j] = t
    }
    const rk = k * n, dr = ar[rk + k] / m, di = -ai[rk + k] / m
    for (let i = k + 1; i < n; i++) {
      const ri = i * n, xr = ar[ri + k], xi = ai[ri + k]
      if (xr === 0 && xi === 0) continue
      const fr = xr * dr - xi * di, fi = xr * di + xi * dr
      ar[ri + k] = fr; ai[ri + k] = fi
      for (let j = k + 1; j < n; j++) {
        const yr = ar[rk + j], yi = ai[rk + j]
        ar[ri + j] -= fr * yr - fi * yi; ai[ri + j] -= fr * yi + fi * yr
      }
    }
  }
  return -1
}

function csolve(ar: Float64Array, ai: Float64Array, n: number, piv: Int32Array, br: Float64Array, bi: Float64Array) {
  for (let k = 0; k < n; k++) {
    const p = piv[k]
    if (p !== k) { let t = br[k]; br[k] = br[p]; br[p] = t; t = bi[k]; bi[k] = bi[p]; bi[p] = t }
  }
  for (let i = 1; i < n; i++) {
    let sr = br[i], si = bi[i]
    for (let j = 0; j < i; j++) { const lr = ar[i * n + j], li = ai[i * n + j]; sr -= lr * br[j] - li * bi[j]; si -= lr * bi[j] + li * br[j] }
    br[i] = sr; bi[i] = si
  }
  for (let i = n - 1; i >= 0; i--) {
    let sr = br[i], si = bi[i]
    for (let j = i + 1; j < n; j++) { const ur = ar[i * n + j], ui = ai[i * n + j]; sr -= ur * br[j] - ui * bi[j]; si -= ur * bi[j] + ui * br[j] }
    const dr = ar[i * n + i], di = ai[i * n + i], m = dr * dr + di * di
    br[i] = (sr * dr + si * di) / m; bi[i] = (si * dr - sr * di) / m
  }
}

// --- device equations -------------------------------------------------------------------------

// exp, continued linearly above e^80 so a wild Newton step can't overflow
const EXL = 80, EMAX = Math.exp(EXL)
const exl = (x: number): [number, number] => {
  if (x < EXL) { const e = Math.exp(x); return [e, e] }
  return [EMAX * (1 + x - EXL), EMAX]
}

/** SPICE's junction voltage limiting: steps above vcrit follow the exponential's log. */
function pnjlim(vnew: number, vold: number, vt: number, vcrit: number): number {
  if (vnew > vcrit && Math.abs(vnew - vold) > 2 * vt) {
    if (vold > 0) { const arg = 1 + (vnew - vold) / vt; return arg > 0 ? vold + vt * Math.log(arg) : vcrit }
    return vt * Math.log(vnew / vt)
  }
  if (vnew < 0) { const lo = vold > 0 ? -vold - 1 : 2 * vold - 1; if (vnew < lo) return lo }
  return vnew
}

/** SPICE3 DEVfetlim: keeps a MOSFET's vgs step from jumping across the threshold. */
function fetlim(vnew: number, vold: number, vto: number): number {
  const vtsthi = Math.abs(2 * (vold - vto)) + 2, vtstlo = vtsthi / 2 + 2, vtox = vto + 3.5, delv = vnew - vold
  if (vold >= vto) {
    if (vold >= vtox) {
      if (delv <= 0) return vnew >= vtox ? (-delv > vtstlo ? vold - vtstlo : vnew) : Math.max(vnew, vto + 2)
      return delv >= vtsthi ? vold + vtsthi : vnew
    }
    return delv <= 0 ? Math.max(vnew, vto - 0.5) : Math.min(vnew, vto + 4)
  }
  if (delv <= 0) return -delv > vtsthi ? vold - vtsthi : vnew
  return vnew <= vto + 0.5 ? (delv > vtstlo ? vold + vtstlo : vnew) : vto + 0.5
}

function limvds(vnew: number, vold: number): number {
  if (vold >= 3.5) return vnew > vold ? Math.min(vnew, 3 * vold + 2) : vnew < 3.5 ? Math.max(vnew, 2) : vnew
  return vnew > vold ? Math.min(vnew, 4) : Math.max(vnew, -0.5)
}

/** depletion charge and capacitance of a junction (SPICE's linear extension above fc·vj) */
function junction(v: number, cj0: number, vj: number, m: number, fc: number): [number, number] {
  if (!cj0) return [0, 0]
  m = Math.min(m, 0.9)
  const fv = fc * vj
  if (v < fv) { const arg = 1 - v / vj, s = arg ** -m; return [cj0 * vj * (1 - arg * s) / (1 - m), cj0 * s] }
  const f1 = vj * (1 - (1 - fc) ** (1 - m)) / (1 - m), f2 = (1 - fc) ** (1 + m), f3 = 1 - fc * (1 + m)
  return [cj0 * (f1 + (f3 * (v - fv) + m / (2 * vj) * (v * v - fv * fv)) / f2), cj0 / f2 * (f3 + m * v / vj)]
}

// --- circuit ----------------------------------------------------------------------------------

type Mode = 'dc' | 'tran' | 'ac'
type Ctx = {
  A: Float64Array; b: Float64Array; x: Float64Array
  /** capacitance matrix, collected in 'ac' mode */
  Cm: Float64Array | null
  mode: Mode
  /** transient: time, integration coefficient (1/h backward Euler, 2/h trapezoidal) */
  t: number; ag0: number; trap: boolean
  /** record charges as the previous time point's (transient start) instead of stamping */
  seed: boolean
  /** waveforms drive the sources (else their DC values) */
  wave: boolean; tstep: number; tstop: number
  /** source stepping factor, gmin stepping shunt, swept source values */
  scale: number; gshunt: number; over: Map<string, number>
  /** hold .ic nodes (transient operating point) */
  icForce: boolean
  /** junction initialisation on the first iteration of a cold start */
  init: boolean
  /** set by devices whose voltages were limited (or switches that flipped): not converged */
  limited: boolean
}
type Dev = { load(c: Ctx): void; accept?(): void; reset?(): void }
type Src = Extract<Element, { kind: 'V' | 'I' }>

function build(net: Netlist) {
  const names: string[] = [], isNode: boolean[] = []
  const unknown = (name: string, node: boolean) => { names.push(name); isNode.push(node); return names.length - 1 }
  const index = new Map<string, number>()
  for (const s of net.nodes) index.set(s, unknown(s, true))
  const node = (s: string) => (s === '0' ? -1 : index.get(s)!)
  const branch = new Map<string, number>()
  const statics: ((A: Float64Array) => void)[] = [], devs: Dev[] = []
  const caps: { k: number; q: number; a: number; b: number; ic: number }[] = [], inductors: { br: number; ic: number }[] = []
  const sources: { e: Src; br: number }[] = []
  let nq = 0, n = 0, linear = true

  // stamps: conductance g between a and b; an entry; current i leaving node a and entering b
  const g2 = (M: Float64Array, a: number, b: number, g: number) => {
    if (a >= 0) { M[a * n + a] += g; if (b >= 0) M[a * n + b] -= g }
    if (b >= 0) { M[b * n + b] += g; if (a >= 0) M[b * n + a] -= g }
  }
  const at = (M: Float64Array, i: number, j: number, v: number) => { if (i >= 0 && j >= 0) M[i * n + j] += v }
  const inj = (b: Float64Array, a: number, c: number, i: number) => { if (a >= 0) b[a] -= i; if (c >= 0) b[c] += i }
  const V = (c: Ctx, i: number) => (i < 0 ? 0 : c.x[i])
  /** a branch current unknown with the incidence of a voltage source from a to b */
  const vbranch = (name: string, a: number, b: number) => {
    const br = unknown(name, false)
    branch.set(name.toLowerCase(), br)
    statics.push(A => { at(A, a, br, 1); at(A, b, br, -1); at(A, br, a, 1); at(A, br, b, -1) })
    return br
  }

  let Q0 = new Float64Array(0), Q1 = Q0, I0 = Q0, I1 = Q0
  /** a charge q(v) with capacitance dq/dv between a and b: companion model in a transient */
  const charge = (c: Ctx, k: number, a: number, b: number, v: number, q: number, cap: number) => {
    if (c.mode === 'ac') { g2(c.Cm!, a, b, cap); return }
    if (c.mode !== 'tran') return
    if (c.seed) { Q1[k] = q; I1[k] = 0; return }
    const i = c.ag0 * (q - Q1[k]) - (c.trap ? I1[k] : 0)
    Q0[k] = q; I0[k] = i
    const g = c.ag0 * cap
    g2(c.A, a, b, g)
    inj(c.b, a, b, i - g * v)
  }
  const capacitor = (a: number, b: number, C: number) => {
    if (!C) return -1
    const k = nq++
    devs.push({ load: c => { if (c.mode !== 'dc') { const v = V(c, a) - V(c, b); charge(c, k, a, b, v, C * v, C) } } })
    return k
  }
  /** a nonlinear device: currents into its terminals F (times sgn) as functions of the controlling
   *  voltages xs = sgn·(V[p] − V[q]) for each [p, q] in ctl, with Jacobian D, linearised at xs */
  const nl = (c: Ctx, nodes: number[], ctl: [number, number][], xs: number[], F: number[], D: number[][], sgn: number) => {
    for (let k = 0; k < nodes.length; k++) {
      const r = nodes[k]
      if (r < 0) continue
      let I = F[k]
      for (let j = 0; j < ctl.length; j++) {
        const d = D[k][j]
        if (!d) continue
        I -= d * xs[j]
        at(c.A, r, ctl[j][0], d)
        at(c.A, r, ctl[j][1], -d)
      }
      c.b[r] -= sgn * I
    }
  }

  const srcVal = (e: Src, c: Ctx) => (c.over.get(e.name) ?? (c.wave && e.wave ? waveAt(e.wave, c.t, c.tstep, c.tstop) : e.dc)) * c.scale

  for (const e of net.elements) {
    const m: Model | undefined = 'model' in e ? net.models[e.model.toLowerCase()] : undefined
    const p = (k: string, d: number) => m?.params[k] ?? d
    switch (e.kind) {
      case 'R': { const [a, b] = e.nodes.map(node); statics.push(A => g2(A, a, b, 1 / e.value)); break }
      case 'C': {
        const [a, b] = e.nodes.map(node), k = capacitor(a, b, e.value)
        if (k >= 0 && e.ic !== undefined) caps.push({ k, q: e.value * e.ic, a, b, ic: e.ic })
        break
      }
      case 'L': {
        const [a, b] = e.nodes.map(node), br = vbranch(e.name, a, b), L = e.value, k = nq++
        if (e.ic !== undefined) inductors.push({ br, ic: e.ic })
        devs.push({
          load(c) {
            if (c.mode === 'ac') { c.Cm![br * n + br] -= L; return }
            if (c.mode !== 'tran') return
            if (c.seed) { Q1[k] = L * c.x[br]; I1[k] = 0; return }
            // flux companion: v = ag0·(L·i − φ1) − (trap: v1)
            const hist = c.ag0 * Q1[k] + (c.trap ? I1[k] : 0)
            c.A[br * n + br] -= c.ag0 * L
            c.b[br] -= hist
            Q0[k] = L * c.x[br]; I0[k] = c.ag0 * Q0[k] - hist
          },
        })
        break
      }
      case 'V': {
        const [a, b] = e.nodes.map(node), br = vbranch(e.name, a, b)
        sources.push({ e, br })
        devs.push({ load: c => { c.b[br] += srcVal(e, c) } })
        break
      }
      case 'I': {
        const [a, b] = e.nodes.map(node)
        sources.push({ e, br: -1 })
        devs.push({ load: c => inj(c.b, a, b, srcVal(e, c)) })
        break
      }
      case 'E': {
        const [a, b] = e.nodes.map(node), [cp, cn] = e.ctrl.map(node), br = vbranch(e.name, a, b)
        statics.push(A => { at(A, br, cp, -e.gain); at(A, br, cn, e.gain) })
        break
      }
      case 'G': {
        const [a, b] = e.nodes.map(node), [cp, cn] = e.ctrl.map(node), g = e.gain
        statics.push(A => { at(A, a, cp, g); at(A, a, cn, -g); at(A, b, cp, -g); at(A, b, cn, g) })
        break
      }
      case 'F': {
        const [a, b] = e.nodes.map(node)
        statics.push(A => { const bx = branch.get(e.vsrc.toLowerCase())!; at(A, a, bx, e.gain); at(A, b, bx, -e.gain) })
        break
      }
      case 'H': {
        const [a, b] = e.nodes.map(node), br = vbranch(e.name, a, b)
        statics.push(A => at(A, br, branch.get(e.vsrc.toLowerCase())!, -e.gain))
        break
      }
      case 'D': devs.push(diode(e, p)); break
      case 'Q': devs.push(bjt(e, p, m!.type === 'PNP' ? -1 : 1)); break
      case 'M': devs.push(mosfet(e, p, m!.type === 'PMOS' ? -1 : 1)); break
      case 'S': devs.push(swtch(e, p)); break
    }
    if (e.kind === 'D' || e.kind === 'Q' || e.kind === 'M' || e.kind === 'S') linear = false
  }

  function diode(e: Extract<Element, { kind: 'D' }>, p: (k: string, d: number) => number): Dev {
    const area = e.area, is = p('is', 1e-14) * area, vte = p('n', 1) * VT, rs = p('rs', 0) / area
    const cjo = p('cjo', p('cj0', 0)) * area, vj = p('vj', 1), mj = p('m', 0.5), fc = p('fc', 0.5), tt = p('tt', 0)
    const bv = p('bv', 0), ibv = p('ibv', 1e-3) * area
    const vcrit = vte * Math.log(vte / (Math.SQRT2 * is))
    // breakdown voltage adjusted so the current at -BV is IBV
    const xbv = !bv ? 0 : ibv < is * bv / VT ? bv : bv - vte * Math.log(1 + ibv / is)
    let [a, k] = e.nodes.map(node)
    if (rs > 0) { const outer = a, inner = unknown(`${e.name}#anode`, true); statics.push(A => g2(A, outer, inner, 1 / rs)); a = inner }
    const slot = cjo || tt ? nq++ : -1
    let vold = 0
    const iv = (v: number): [number, number] => {
      if (v >= -3 * vte) { const [x, dx] = exl(v / vte); return [is * (x - 1) + GMIN * v, is * dx / vte + GMIN] }
      if (!bv || v >= -xbv) { const r = 3 * vte / (v * Math.E), r3 = r * r * r; return [-is * (1 + r3) + GMIN * v, 3 * is * r3 / v + GMIN] }
      const [x, dx] = exl(-(xbv + v) / vte)
      return [-is * x + GMIN * v, is * dx / vte + GMIN]
    }
    return {
      load(c) {
        let v = V(c, a) - V(c, k)
        if (c.init) { v = vcrit; c.limited = true }
        else {
          const raw = v
          if (bv && v < Math.min(0, -xbv + 10 * vte)) v = -(pnjlim(-(v + xbv), -(vold + xbv), vte, vcrit) + xbv)
          else v = pnjlim(v, vold, vte, vcrit)
          if (v !== raw) c.limited = true
        }
        vold = v
        const [id, gd] = iv(v)
        g2(c.A, a, k, gd)
        inj(c.b, a, k, id - gd * v)
        if (slot >= 0 && c.mode !== 'dc') { const [q, cj] = junction(v, cjo, vj, mj, fc); charge(c, slot, a, k, v, tt * id + q, tt * gd + cj) }
      },
    }
  }

  function bjt(e: Extract<Element, { kind: 'Q' }>, p: (k: string, d: number) => number, sgn: number): Dev {
    const area = e.area, is = p('is', 1e-16) * area, bf = p('bf', 100), br = p('br', 1), vtf = p('nf', 1) * VT, vtr = p('nr', 1) * VT
    const ise = p('ise', 0) * area, vte = p('ne', 1.5) * VT, isc = p('isc', 0) * area, vtc = p('nc', 2) * VT
    const inv = (x: number) => (x ? 1 / x : 0)
    const ivaf = inv(p('vaf', 0)), ivar = inv(p('var', 0)), oik = inv(p('ikf', 0) * area), oikr = inv(p('ikr', 0) * area)
    const cje = p('cje', 0) * area, vje = p('vje', 0.75), mje = p('mje', 0.33), cjc = p('cjc', 0) * area, vjc = p('vjc', 0.75), mjc = p('mjc', 0.33)
    const tf = p('tf', 0), tr = p('tr', 0), fc = p('fc', 0.5)
    const vcrit = VT * Math.log(VT / (Math.SQRT2 * is))
    const [C, B, E] = e.nodes.map(node)
    const kbe = cje || tf ? nq++ : -1, kbc = cjc || tr ? nq++ : -1
    let vbeo = 0, vbco = 0
    return {
      load(c) {
        let vbe: number, vbc: number
        if (c.init) { vbe = vcrit; vbc = 0; c.limited = true }
        else {
          const rbe = sgn * (V(c, B) - V(c, E)), rbc = sgn * (V(c, B) - V(c, C))
          vbe = pnjlim(rbe, vbeo, VT, vcrit); vbc = pnjlim(rbc, vbco, VT, vcrit)
          if (vbe !== rbe || vbc !== rbc) c.limited = true
        }
        vbeo = vbe; vbco = vbc
        const [ef, def] = exl(vbe / vtf), [er, der] = exl(vbc / vtr)
        const cbe = is * (ef - 1), gbe = is * def / vtf, cbc = is * (er - 1), gbc = is * der / vtr
        let cben = GMIN * vbe, gben = GMIN, cbcn = GMIN * vbc, gbcn = GMIN
        if (ise) { const [x, dx] = exl(vbe / vte); cben += ise * (x - 1); gben += ise * dx / vte }
        if (isc) { const [x, dx] = exl(vbc / vtc); cbcn += isc * (x - 1); gbcn += isc * dx / vtc }
        // base charge: Early effect and high injection (Gummel-Poon)
        const q1 = 1 / Math.max(1e-3, 1 - ivaf * vbc - ivar * vbe)
        let qb = q1, dqbdve = q1 * q1 * ivar, dqbdvc = q1 * q1 * ivaf
        if (oik || oikr) {
          const sq = Math.sqrt(Math.max(1e-12, 1 + 4 * (oik * cbe + oikr * cbc)))
          qb = q1 * (1 + sq) / 2
          dqbdve = q1 * (qb * ivar + oik * gbe / sq); dqbdvc = q1 * (qb * ivaf + oikr * gbc / sq)
        }
        const ict = (cbe - cbc) / qb
        const Ic = ict - cbc / br - cbcn, Ib = cbe / bf + cben + cbc / br + cbcn
        const icbe = gbe / qb - ict * dqbdve / qb, icbc = -gbc / qb - ict * dqbdvc / qb - gbc / br - gbcn
        const ibbe = gbe / bf + gben, ibbc = gbc / br + gbcn
        nl(c, [C, B, E], [[B, E], [B, C]], [vbe, vbc], [Ic, Ib, -Ic - Ib], [[icbe, icbc], [ibbe, ibbc], [-icbe - ibbe, -icbc - ibbc]], sgn)
        if (c.mode === 'dc') return
        if (kbe >= 0) { const [q, cj] = junction(vbe, cje, vje, mje, fc); charge(c, kbe, B, E, sgn * vbe, sgn * (tf * cbe + q), tf * gbe + cj) }
        if (kbc >= 0) { const [q, cj] = junction(vbc, cjc, vjc, mjc, fc); charge(c, kbc, B, C, sgn * vbc, sgn * (tr * cbc + q), tr * gbc + cj) }
      },
    }
  }

  function mosfet(e: Extract<Element, { kind: 'M' }>, p: (k: string, d: number) => number, sgn: number): Dev {
    // process cards give tox/uo/nsub instead of kp/phi/gamma; derive those as SPICE3 MOS1 does
    const tox = p('tox', 0), cox = tox > 0 ? 3.9 * 8.854e-12 / tox : 0 // F/m²
    const kp = p('kp', cox ? p('uo', 600) * 1e-4 * cox : 2e-5), nsub = cox ? p('nsub', 0) * 1e6 : 0 // cm⁻³ → m⁻³
    const vto = sgn * p('vto', 0), beta = kp * e.w / e.l, lambda = p('lambda', 0)
    const phi = p('phi', nsub ? Math.max(0.1, 2 * VT * Math.log(nsub / 1.45e16)) : 0.6)
    const gamma = p('gamma', nsub ? Math.sqrt(2 * 11.7 * 8.854e-12 * 1.602e-19 * nsub) / cox : 0)
    const sphi = Math.sqrt(phi), is = p('is', 1e-14), vcrit = VT * Math.log(VT / (Math.SQRT2 * is))
    const [D, G, S, Bk] = e.nodes.map(node)
    capacitor(G, S, p('cgso', 0) * e.w); capacitor(G, D, p('cgdo', 0) * e.w); capacitor(G, Bk, p('cgbo', 0) * e.l)
    capacitor(Bk, D, p('cbd', 0)); capacitor(Bk, S, p('cbs', 0))
    let vgso = 0, vdso = 0, vbso = 0, vono = vto
    // Shichman-Hodges in the forward frame (vds ≥ 0): [id, gm, gds, gmbs, vth]
    const level1 = (vgs: number, vds: number, vbs: number) => {
      const sarg = vbs <= 0 ? Math.sqrt(phi - vbs) : Math.max(0, sphi - vbs / (2 * sphi))
      const von = vto + gamma * (sarg - sphi), vgst = vgs - von
      if (vgst <= 0) return [0, 0, 0, 0, von]
      const bp = beta * (1 + lambda * vds), body = gamma && sarg > 0 ? gamma / (2 * sarg) : 0
      if (vgst <= vds) { const gm = bp * vgst; return [bp * vgst * vgst / 2, gm, lambda * beta * vgst * vgst / 2, gm * body, von] }
      const gm = bp * vds
      return [bp * vds * (vgst - vds / 2), gm, bp * (vgst - vds) + lambda * beta * vds * (vgst - vds / 2), gm * body, von]
    }
    const bulk = (v: number): [number, number] => {
      if (v <= 0) return [(is / VT + GMIN) * v, is / VT + GMIN]
      const [x, dx] = exl(v / VT)
      return [is * (x - 1) + GMIN * v, is * dx / VT + GMIN]
    }
    return {
      load(c) {
        let vgs: number, vds: number, vbs: number
        if (c.init) { vgs = vto; vds = 0; vbs = -1; c.limited = true }
        else {
          const rgs = sgn * (V(c, G) - V(c, S)), rds = sgn * (V(c, D) - V(c, S)), rbs = sgn * (V(c, Bk) - V(c, S))
          if (vdso >= 0) { vgs = fetlim(rgs, vgso, vono); vds = limvds(vgs - (rgs - rds), vdso) }
          else { vgs = rgs; vds = -limvds(-(rgs - fetlim(rgs - rds, vgso - vdso, vono)), -vdso) }
          vbs = vds >= 0 ? pnjlim(rbs, vbso, VT, vcrit) : pnjlim(rbs - rds, vbso - vdso, VT, vcrit) + vds
          // (vgs − vgd and the like round off, so "limited" means moved by more than that)
          if (Math.abs(vgs - rgs) + Math.abs(vds - rds) + Math.abs(vbs - rbs) > 1e-12 * (1 + Math.abs(rgs) + Math.abs(rds) + Math.abs(rbs))) c.limited = true
        }
        vgso = vgs; vdso = vds; vbso = vbs
        const vbd = vbs - vds, [ibs, gbs] = bulk(vbs), [ibd, gbd] = bulk(vbd)
        const fwd = vds >= 0
        const [cd, gm, gds, gmbs, von] = fwd ? level1(vgs, vds, vbs) : level1(vgs - vds, -vds, vbd)
        vono = von
        // in reverse the source and drain swap roles: id(vgs, vds, vbs) = −f(vgd, vsd, vbd)
        const [Id, dg, dd, db] = fwd ? [cd, gm, gds, gmbs] : [-cd, -gm, gm + gds + gmbs, -gmbs]
        nl(c, [D, G, S, Bk], [[G, S], [D, S], [Bk, S]], [vgs, vds, vbs], [Id - ibd, 0, -Id - ibs, ibd + ibs],
          [[dg, dd + gbd, db - gbd], [0, 0, 0], [-dg, -dd, -db - gbs], [0, -gbd, gbd + gbs]], sgn)
      },
    }
  }

  function swtch(e: Extract<Element, { kind: 'S' }>, p: (k: string, d: number) => number): Dev {
    const gon = 1 / p('ron', 1), goff = 1 / p('roff', 1 / GMIN), vt = p('vt', 0), vh = Math.abs(p('vh', 0))
    const [a, b] = e.nodes.map(node), [cp, cn] = e.ctrl.map(node)
    // ON/OFF on the element line is the state to start from inside the hysteresis band
    let accepted: boolean | null = null, on = e.init ?? false
    return {
      load(c) {
        // the state only changes past a threshold; in between it keeps the current one (not the last
        // accepted: a switch that pulls its control back into the band would flip forever)
        const v = V(c, cp) - V(c, cn), next = v > vt + vh ? true : v < vt - vh ? false : accepted === null ? e.init ?? v > vt : on
        if (next !== on) c.limited = true
        on = next
        g2(c.A, a, b, on ? gon : goff)
      },
      accept() { accepted = on },
      reset() { accepted = null; on = e.init ?? false },
    }
  }

  n = names.length
  const A0 = new Float64Array(n * n)
  for (let i = 0; i < n; i++) if (isNode[i]) A0[i * n + i] += GMIN
  for (const s of statics) s(A0)
  Q0 = new Float64Array(nq); Q1 = new Float64Array(nq); I0 = new Float64Array(nq); I1 = new Float64Array(nq)
  return {
    n, names, isNode, index, branch, A0, devs, linear, sources, caps, inductors,
    /** an accepted time point: its charges become the history of the next step */
    commit() { Q1.set(Q0); I1.set(I0) },
    /** an accepted solution: switches remember their state */
    accept() { for (const d of devs) d.accept?.() },
    /** a fresh analysis: switches forget the last one's state */
    reset() { for (const d of devs) d.reset?.() },
    /** uic: capacitors start from their ic= */
    seedCaps() { for (const { k, q } of caps) Q1[k] = q },
  }
}

type Circuit = ReturnType<typeof build>
type Tran = Extract<Analysis, { kind: 'tran' }>
type Ac = Extract<Analysis, { kind: 'ac' }>
type Dc = Extract<Analysis, { kind: 'dc' }>

/** the next waveform corner after `after` (Infinity if none): steps land on these */
function waveBreak(w: Waveform, after: number, tstep: number): number {
  switch (w.kind) {
    case 'pulse': {
      if (after < w.td) return w.td
      const tr = w.tr > 0 ? w.tr : tstep, tf = w.tf > 0 ? w.tf : tstep, per = w.per > 0 ? w.per : Infinity
      const k = Number.isFinite(per) ? Math.floor((after - w.td) / per) : 0
      for (const base of Number.isFinite(per) ? [w.td + k * per, w.td + (k + 1) * per] : [w.td])
        for (const o of [0, tr, tr + w.pw, tr + w.pw + tf]) if (base + o > after) return base + o
      return Infinity
    }
    case 'pwl': return w.points.find(p => p[0] > after)?.[0] ?? Infinity
    case 'sin': return after < w.td ? w.td : Infinity
    case 'exp': return [w.td1, w.td2 > 0 ? w.td2 : w.td1 + tstep].find(x => x > after) ?? Infinity
  }
}

/** the sweep's frequencies, thinned to at most `max` (like the dc and tran recorders) */
function freqs(a: Ac, max: number): number[] {
  if (a.sweep === 'lin') {
    const m = Math.min(a.points, max)
    return m === 1 ? [a.fstart] : Array.from({ length: m }, (_, k) => a.fstart + k * (a.fstop - a.fstart) / (m - 1))
  }
  const base = a.sweep === 'dec' ? 10 : 2, span = Math.log(a.fstop / a.fstart) / Math.log(base)
  const ppd = span > 0 ? Math.min(a.points, (max - 1) / span) : a.points, n = Math.floor(span * ppd + 1e-9)
  return Array.from({ length: n + 1 }, (_, k) => a.fstart * base ** (k / ppd))
}

/** Points of a sweep or transient, thinned by halving as they come so memory stays bounded,
 *  then evenly to `max`, keeping both ends. */
function recorder(max: number) {
  let t: number[] = [], rows: Float64Array[] = [], stride = 1, count = 0, last = NaN
  return {
    push(time: number, row: () => Float64Array, force = false) {
      if (!force && count++ % stride) return
      if (!force && t.length >= 2 * max) { t = t.filter((_, i) => i % 2 === 0); rows = rows.filter((_, i) => i % 2 === 0); stride *= 2 }
      t.push(time); rows.push(row()); last = time
    },
    last: () => last,
    count: () => t.length,
    done() {
      const idx = t.length > max ? Array.from({ length: max }, (_, i) => Math.round(i * (t.length - 1) / (max - 1))) : t.map((_, i) => i)
      const w = rows[0]?.length ?? 0
      return { t: Float64Array.from(idx, i => t[i]), cols: Array.from({ length: w }, (_, j) => Float64Array.from(idx, i => rows[i][j])) }
    },
  }
}

/** DC connectivity: nodes with no DC path to ground, and loops of voltage sources / inductors. */
function topology(net: Netlist): Problem[] {
  const find = (m: Map<string, string>, a: string) => { while (m.has(a)) a = m.get(a)!; return a }
  const union = (m: Map<string, string>, a: string, b: string) => { a = find(m, a); b = find(m, b); if (a !== b) m.set(a, b); return a !== b }
  const dc = new Map<string, string>(), vl = new Map<string, string>(), out: Problem[] = []
  if (!net.elements.some(e => e.nodes.includes('0'))) return [{ message: 'nothing is connected to ground (node 0 or gnd)' }]
  for (const e of net.elements) {
    const [a, b, c, d] = e.nodes as string[]
    if ('RLVEHDS'.includes(e.kind)) union(dc, a, b)
    else if (e.kind === 'Q') { union(dc, a, b); union(dc, b, c) }
    else if (e.kind === 'M') { union(dc, a, c); union(dc, c, d) }
    if ('VLEH'.includes(e.kind) && !union(vl, a, b)) out.push({ message: `${e.name} closes a loop of voltage sources and inductors, which has no DC solution`, span: e.span })
  }
  const ground = find(dc, '0'), ns = net.nodes.filter(s => find(dc, s) !== ground)
  if (ns.length) {
    const list = ns.slice(0, 4).map(s => `'${s}'`).join(', ') + (ns.length > 4 ? ` and ${ns.length - 4} more` : '')
    out.push({
      message: `${ns.length === 1 ? 'node' : 'nodes'} ${list} ${ns.length === 1 ? 'has' : 'have'} no DC path to ground (only capacitors, current sources or controlling inputs reach ${ns.length === 1 ? 'it' : 'them'})`,
      span: net.elements.find(e => e.nodes.includes(ns[0]))?.span,
    })
  }
  return out
}

function engine(ck: Circuit, net: Netlist, maxPoints: number, stop: () => boolean) {
  const { n } = ck
  const c: Ctx = {
    A: new Float64Array(n * n), b: new Float64Array(n), x: new Float64Array(n), Cm: null, mode: 'dc', t: 0, ag0: 0, trap: false, seed: false,
    wave: false, tstep: 0, tstop: 0, scale: 1, gshunt: 0, over: new Map(), icForce: false, init: false, limited: false,
  }
  const lu = new Float64Array(n * n), piv = new Int32Array(n), xn = new Float64Array(n)
  let luKey = '' // a linear circuit's matrix only changes with the mode and step, so its LU is reused
  const ics = Object.entries(net.ic).map(([k, v]) => [ck.index.get(k)!, v] as const)
  const idx = (s: string) => (s === '0' ? -1 : ck.index.get(s)!)
  const traces = [
    ...net.nodes.map(s => ({ name: `v(${s})`, unit: 'V' as const, i: ck.index.get(s)! })),
    ...net.elements.filter(e => e.kind === 'V' || e.kind === 'L').map(e => ({ name: `i(${e.name})`, unit: 'A' as const, i: ck.branch.get(e.name.toLowerCase())! })),
  ]
  const row = () => Float64Array.from(traces, d => c.x[d.i])
  const singular = (k: number) => new Fail(ck.isNode[k]
    ? `node '${ck.names[k]}' has no DC path to ground, or its voltage is fixed twice (the circuit matrix is singular there)`
    : `the current through ${ck.names[k]} is undetermined (a loop of voltage sources or inductors?)`)

  function load() {
    c.A.set(ck.A0); c.b.fill(0)
    if (c.Cm) c.Cm.fill(0)
    if (c.gshunt) for (let i = 0; i < n; i++) if (ck.isNode[i]) c.A[i * n + i] += c.gshunt
    if (c.icForce) for (const [k, v] of ics) { c.A[k * n + k] += GIC; c.b[k] += GIC * v }
    for (const d of ck.devs) d.load(c)
  }

  /** Newton-Raphson from c.x: the iterations it took, or -1 if it didn't converge in `max` */
  function newton(max: number): number {
    for (let it = 0; it < max; it++) {
      c.limited = false
      load()
      c.init = false
      const key = `${c.mode} ${c.ag0} ${c.gshunt} ${c.icForce}`
      if (!ck.linear || key !== luKey) {
        lu.set(c.A); luKey = ''
        const s = factor(lu, n, piv)
        if (s >= 0) throw singular(s)
        if (ck.linear) luKey = key
      }
      xn.set(c.b)
      solve(lu, n, piv, xn)
      let ok = !c.limited
      for (let i = 0; i < n; i++) {
        if (!Number.isFinite(xn[i])) return -1
        if (ok && Math.abs(xn[i] - c.x[i]) > RELTOL * Math.max(Math.abs(xn[i]), Math.abs(c.x[i])) + (ck.isNode[i] ? VNTOL : ABSTOL)) ok = false
      }
      c.x.set(xn)
      if (ck.linear || (ok && it > 0)) return it + 1
    }
    return -1
  }

  /** DC operating point into c.x: Newton, then gmin stepping, then source stepping */
  function op(): boolean {
    const tryN = (max: number) => newton(max) >= 0
    c.gshunt = 0; c.scale = 1; c.x.fill(0); c.init = true
    if (tryN(100)) return true
    // a shunt from every node to ground makes the circuit easy, then it is relaxed step by step
    let g = 1e-2, f = 10, good: Float64Array | null = null, gGood = 0
    c.x.fill(0); c.init = true
    for (let k = 0; k < 200; k++) {
      c.gshunt = g
      if (tryN(50)) {
        good = c.x.slice(); gGood = g
        if (g <= GMIN) break
        g = Math.max(g / f, GMIN)
      } else if (!good) {
        if ((g *= 10) > 10) break
        c.x.fill(0); c.init = true
      } else {
        if ((f = Math.sqrt(f)) < 1.0001) break
        c.x.set(good); g = Math.max(gGood / f, GMIN)
      }
    }
    c.gshunt = 0
    if (good && gGood <= GMIN) { c.x.set(good); if (tryN(100)) return true }
    // ramp every source up from zero
    c.x.fill(0); c.init = true; c.scale = 0
    let s = 0
    if (tryN(100)) {
      good = c.x.slice()
      for (let k = 0, step = 0.05; k < 2000 && s < 1 && step > 1e-6; k++) {
        c.scale = Math.min(1, s + step)
        if (tryN(50)) { s = c.scale; good = c.x.slice(); step = Math.min(step * 1.5, 0.25) }
        else { step /= 4; c.x.set(good) }
      }
    }
    c.scale = 1
    return s >= 1
  }

  function opResult(): SimResult {
    const values: { name: string; unit: 'V' | 'A' | 'W'; value: number }[] = traces.map(d => ({ name: d.name, unit: d.unit, value: c.x[d.i] }))
    for (const { e, br } of ck.sources) {
      const vab = (idx(e.nodes[0]) < 0 ? 0 : c.x[idx(e.nodes[0])]) - (idx(e.nodes[1]) < 0 ? 0 : c.x[idx(e.nodes[1])])
      values.push({ name: `p(${e.name})`, unit: 'W', value: -vab * (e.kind === 'V' ? c.x[br] : e.dc) })
    }
    return { kind: 'op', values }
  }

  function dcSweep(a: Dc): SimResult {
    const src = net.elements.find(e => e.name === a.source)!, unit = src.kind === 'V' ? 'V' as const : 'A' as const
    const last = Math.floor((a.stop - a.start) / a.step + 1e-9), rec = recorder(maxPoints)
    c.mode = 'dc'; c.wave = false
    const result = (): SimResult => {
      const { t, cols } = rec.done()
      return { kind: 'dc', sweep: { name: src.name, unit, values: t }, traces: traces.map((d, j) => ({ name: d.name, unit: d.unit, values: cols[j] })) }
    }
    try {
      for (let k = 0; k <= last; k++) {
        if (stop()) throw new Stopped()
        const v = a.start + k * a.step
        c.over.set(src.name, v)
        // continuation from the previous point, else a fresh operating point
        if (!((k > 0 && newton(50) >= 0) || op())) throw new Fail(`.dc: no convergence at ${src.name} = ${eng(v, unit)}`)
        ck.accept()
        rec.push(v, row, k === last)
      }
    } catch (e) {
      // a stopped or failed sweep still shows the points it computed
      if (e instanceof Stopped || e instanceof Fail) throw withPartial(e, rec.count() ? result() : undefined)
      throw e
    } finally { c.over.delete(src.name) }
    return result()
  }

  function ac(a: Ac): SimResult {
    c.mode = 'dc'; c.wave = false
    if (!op()) throw new Fail('.ac: the operating point did not converge')
    ck.accept()
    // linearise: conductances (Jacobian) and capacitances at the operating point
    c.mode = 'ac'; c.Cm = new Float64Array(n * n)
    load()
    const G = c.A.slice(), Cm = c.Cm
    c.Cm = null; c.mode = 'dc'
    const fs = freqs(a, maxPoints), re = traces.map(() => new Float64Array(fs.length)), im = traces.map(() => new Float64Array(fs.length))
    // its own pivots: the real LU cached for a linear circuit must keep its own
    const cpiv = new Int32Array(n), ar = new Float64Array(n * n), ai = new Float64Array(n * n), xr = new Float64Array(n), xi = new Float64Array(n)
    const result = (upto = fs.length): SimResult => ({
      kind: 'ac', freq: Float64Array.from(fs.slice(0, upto)),
      traces: traces.map((d, j) => ({ name: d.name, unit: d.unit, re: re[j].slice(0, upto), im: im[j].slice(0, upto) })),
    })
    let done = 0
    try {
      for (let k = 0; k < fs.length; k++) {
        const f = fs[k]
        if (stop()) throw new Stopped()
        const w = 2 * Math.PI * f
        ar.set(G)
        for (let i = 0; i < n * n; i++) ai[i] = w * Cm[i]
        xr.fill(0); xi.fill(0)
        for (const { e, br } of ck.sources) {
          if (!e.ac) continue
          const ph = e.ac.phase * Math.PI / 180, mr = e.ac.mag * Math.cos(ph), mi = e.ac.mag * Math.sin(ph)
          if (e.kind === 'V') { xr[br] += mr; xi[br] += mi; continue }
          const [p, q] = e.nodes.map(idx)
          if (p >= 0) { xr[p] -= mr; xi[p] -= mi }
          if (q >= 0) { xr[q] += mr; xi[q] += mi }
        }
        const s = cfactor(ar, ai, n, cpiv)
        if (s >= 0) throw singular(s)
        csolve(ar, ai, n, cpiv, xr, xi)
        traces.forEach((d, j) => { re[j][k] = xr[d.i]; im[j][k] = xi[d.i] })
        done = k + 1
      }
    } catch (e) {
      // a stopped or failed sweep still shows the frequencies it solved
      if (e instanceof Stopped || e instanceof Fail) throw withPartial(e, done ? result(done) : undefined)
      throw e
    }
    return result()
  }

  /** local truncation error of the trapezoidal step to tn, against a quadratic through the last
   *  three points, as a ratio to the tolerance (> 1: reject) */
  function lte(hist: { t: number; x: Float64Array }[], tn: number): number {
    const [p0, p1, p2] = hist, t0 = p0.t, t1 = p1.t, t2 = p2.t
    const l0 = (tn - t1) * (tn - t2) / ((t0 - t1) * (t0 - t2)), l1 = (tn - t0) * (tn - t2) / ((t1 - t0) * (t1 - t2)), l2 = (tn - t0) * (tn - t1) / ((t2 - t0) * (t2 - t1))
    // predictor error is x'''·Π(tn − ti)/6, the trapezoidal rule's x'''·h³/12: split the difference
    const h3 = (tn - t2) ** 3 / 12, coef = h3 / (h3 + (tn - t0) * (tn - t1) * (tn - t2) / 6)
    let r = 0
    for (let i = 0; i < n; i++) {
      if (!ck.isNode[i]) continue
      const x = c.x[i], err = coef * Math.abs(x - (l0 * p0.x[i] + l1 * p1.x[i] + l2 * p2.x[i]))
      r = Math.max(r, err / (TRTOL * (RELTOL * Math.max(Math.abs(x), Math.abs(p2.x[i])) + VNTOL)))
    }
    return r
  }

  function tran(a: Tran): SimResult {
    const { step: tstep, stop: tstop, start: tstart, uic } = a
    const hmax = a.maxStep ?? Math.min(tstep, (tstop - tstart) / 50), hmin = hmax * 1e-9
    Object.assign(c, { tstep, tstop, wave: true, t: 0, ag0: 0, trap: false })
    if (uic) {
      c.x.fill(0)
      for (const [k, v] of ics) c.x[k] = v
      for (const { br, ic } of ck.inductors) c.x[br] = ic
      // a grounded capacitor's ic= is its node's starting voltage too (shown at t = 0, and a better first guess)
      for (const { a, b, ic } of ck.caps) { if (b < 0 && a >= 0) c.x[a] = ic; else if (a < 0 && b >= 0) c.x[b] = -ic }
    } else {
      c.mode = 'dc'; c.icForce = ics.length > 0
      const ok = op()
      c.icForce = false
      if (!ok) throw new Fail('.tran: the initial operating point did not converge')
      ck.accept()
    }
    c.mode = 'tran'; c.seed = true
    load()
    c.seed = false
    if (uic) ck.seedCaps()
    const waves = ck.sources.flatMap(s => (s.e.wave ? [s.e.wave] : []))
    const nextBreak = (after: number) => waves.reduce((m, w) => Math.min(m, waveBreak(w, after, tstep)), tstop)
    const rec = recorder(maxPoints), saved = new Float64Array(n)
    if (tstart <= 0) rec.push(0, row, true)
    let t = 0, h = Math.min(hmax, tstop / 100) / 10, first = true, hist = [{ t: 0, x: c.x.slice() }]
    const result = (): SimResult => {
      const { t: time, cols } = rec.done()
      return { kind: 'tran', time, traces: traces.map((d, j) => ({ name: d.name, unit: d.unit, values: cols[j] })) }
    }
    try {
      for (let steps = 0; t < tstop - hmin; steps++) {
        if (stop()) throw new Stopped()
        if (steps > MAX_STEPS) throw new Fail(`.tran: more than ${MAX_STEPS} time steps (at t = ${eng(t, 's')}); is something oscillating?`)
        const bp = nextBreak(t + hmin)
        let hh = Math.min(h, hmax), land = false
        if (t + 1.1 * hh >= bp) { hh = bp - t; land = true }
        const tn = land ? bp : t + hh
        // backward Euler on the first step and after corners (no trapezoidal ringing), else trapezoidal
        c.t = tn; c.ag0 = (first ? 1 : 2) / hh; c.trap = !first
        saved.set(c.x)
        const it = newton(30)
        if (it < 0) {
          c.x.set(saved)
          h = hh / 8; first = true
          if (h < hmin) throw new Fail(`.tran: no convergence at t = ${eng(t, 's')} (the time step fell below ${eng(hmin, 's')})`)
          continue
        }
        let grow = 2
        if (!first && hist.length >= 3) {
          const r = lte(hist, tn)
          grow = r > 0 ? Math.min(2, 0.9 / Math.cbrt(r)) : 2
          if (r > 1 && hh > 4 * hmin) { c.x.set(saved); h = Math.max(hh / 8, hh * grow); continue }
        }
        t = tn
        load() // charges at the accepted solution
        ck.commit(); ck.accept()
        hist.push({ t, x: c.x.slice() })
        if (hist.length > 3) hist.shift()
        if (t >= tstart) rec.push(t, row)
        h = Math.min(hh * grow, hmax)
        if (it > 15) h = Math.min(h, hh / 2)
        first = false
        if (land) { first = true; hist = [{ t, x: c.x.slice() }]; h = Math.min(h, 0.1 * (nextBreak(t + hmin) - t)) }
      }
    } catch (e) {
      // a stopped or failed transient still shows the time points it computed
      if (e instanceof Stopped || e instanceof Fail) throw withPartial(e, rec.count() ? result() : undefined)
      throw e
    }
    if (rec.last() !== t) rec.push(t, row, true)
    return result()
  }

  return {
    run(a: Analysis): SimResult {
      ck.reset() // each analysis stands alone, whatever ran before it
      if (a.kind === 'op') {
        c.mode = 'dc'; c.wave = false
        if (!op()) throw new Fail('.op: the DC operating point did not converge (Newton, gmin stepping and source stepping all failed)')
        ck.accept()
        return opResult()
      }
      return a.kind === 'dc' ? dcSweep(a) : a.kind === 'ac' ? ac(a) : tran(a)
    },
  }
}

export function simulate(n: Netlist, opts: SimOptions = {}): SimOutput {
  const t0 = performance.now(), results: SimResult[] = [], errors: Problem[] = [], warnings: Problem[] = []
  const done = () => ({ results, errors, warnings, ms: performance.now() - t0 })
  if (n.errors.length) return { ...done(), errors: [...n.errors] }
  let analyses = n.analyses
  if (!analyses.length) {
    warnings.push({ message: 'no analysis requested (.op, .dc, .ac or .tran), so this is the operating point' })
    analyses = [{ kind: 'op' }]
  }
  if (!analyses.some(a => a.kind === 'tran' && a.uic))
    for (const e of n.elements) if ((e.kind === 'C' || e.kind === 'L') && e.ic !== undefined) warnings.push({ message: `${e.name}: ic= only applies to a .tran with uic`, span: e.span })
  try {
    const topo = topology(n)
    const sim = engine(build(n), n, Math.max(2, Math.floor(opts.maxPoints ?? 5000)), opts.shouldStop ?? (() => false))
    let reported = false
    for (const a of analyses) {
      // everything but a uic transient starts from a DC solution, which these circuits don't have
      if (topo.length && !(a.kind === 'tran' && a.uic)) { if (!reported) errors.push(...topo); reported = true; continue }
      try { results.push(sim.run(a)) } catch (e) {
        // a stopped or failed analysis still contributes the points it computed
        if (e instanceof Stopped) {
          if (e.partial) results.push(e.partial)
          errors.push({ message: 'the simulation was stopped' }); break
        }
        if (!(e instanceof Fail)) throw e
        if (e.partial) results.push(e.partial)
        errors.push(e.span ? { message: e.message, span: e.span } : { message: e.message })
      }
    }
  } catch (e) {
    errors.push({ message: `internal simulator error: ${(e as Error).message}` })
  }
  return done()
}
