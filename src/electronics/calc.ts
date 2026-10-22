// Electronics calculators (pure functions): Ohm's law, dividers, LED resistors, filters, E-series,
// IPC-2221 trace and via current, regulator dissipation. The Calculators area is their UI.
// SI units throughout (V, A, Ω, F, H, Hz, W, s, °C) except lengths, which are mm like the boards.
// Inputs outside a calculator's domain throw a RangeError whose message the UI shows.
import { parseValue } from './spice'

const PREFIX: [number, string][] = [[1e12, 'T'], [1e9, 'G'], [1e6, 'M'], [1e3, 'k'], [1, ''], [1e-3, 'm'], [1e-6, 'µ'], [1e-9, 'n'], [1e-12, 'p'], [1e-15, 'f']]

/** 4700 → "4.7 kΩ" with unit "Ω"; 0.0021 → "2.1 mA". At most `digits` significant figures, trailing zeros dropped. */
export function eng(v: number, unit = '', digits = 3): string {
  if (!Number.isFinite(v)) return `${v} ${unit}`.trim()
  if (v === 0) return `0 ${unit}`.trim()
  const a = Math.abs(v)
  if (a < 1e-15 * 0.9995) return `${v.toPrecision(digits)} ${unit}`.trim() // below femto: plain exponent, not "0.001 fA"
  const [scale, p] = PREFIX.find(([s]) => a >= s * 0.9995)!
  return `${(v / scale).toPrecision(digits).replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '')} ${p}${unit}`.trim()
}

const need = (ok: boolean, why: string) => { if (!ok) throw new RangeError(why) }

// --- input -----------------------------------------------------------------------------------

/** A typed quantity: engineering notation ("4k7", "2.2 nF", "20 mA"), its `unit` optional. Unlike
 *  SPICE, "M" is mega and "m" milli, as eng() prints them, so a result pastes back as it reads. */
export function parseQty(s: string, unit = ''): number | null {
  let t = s.trim().replace(/[µμ]/g, 'u')
  if (unit && t.endsWith(unit)) t = t.slice(0, -unit.length)
  else if (unit === 'Ω') t = t.replace(/ohms?$/i, '')
  t = t.replace(/\s+/g, '').replace(/^([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)M(?![eE][gG])/, '$1meg')
  const v = parseValue(t) ?? (t !== '' && Number.isFinite(+t) ? +t : null)
  return v !== null && Number.isFinite(v) ? v : null
}

const LENGTH: Record<string, number> = { '': 1, mm: 1, cm: 10, um: 1e-3, mil: 0.0254, mils: 0.0254, in: 25.4 }

/** A length in mm: plain numbers are mm, or say mil, µm, cm or in. Kept apart from parseQty, which
 *  would read the "m" of "0.25mm" as milli. */
export function parseLength(s: string): number | null {
  const m = /^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?)\s*([a-z]*)\s*$/i.exec(s.replace(/[µμ]/g, 'u'))
  return m && Object.hasOwn(LENGTH, m[2].toLowerCase()) ? +m[1] * LENGTH[m[2].toLowerCase()] : null
}

// --- E-series (IEC 60063) --------------------------------------------------------------------

export type Series = 'E6' | 'E12' | 'E24' | 'E48' | 'E96' | 'E192'

const list = (s: string, d: number) => s.split(' ').map(x => +x / d)
const every = (a: number[], n: number) => a.filter((_, i) => i % n === 0)
const E24 = list('10 11 12 13 15 16 18 20 22 24 27 30 33 36 39 43 47 51 56 62 68 75 82 91', 10)
// 920 is IEC's, not the 919 that 10^(i/192) rounds to
const E192 = list('100 101 102 104 105 106 107 109 110 111 113 114 115 117 118 120 121 123 124 126 127 129 130 132 133 135 137 138 140 142 143 145 '
  + '147 149 150 152 154 156 158 160 162 164 165 167 169 172 174 176 178 180 182 184 187 189 191 193 196 198 200 203 205 208 210 213 215 218 221 '
  + '223 226 229 232 234 237 240 243 246 249 252 255 258 261 264 267 271 274 277 280 284 287 291 294 298 301 305 309 312 316 320 324 328 332 336 '
  + '340 344 348 352 357 361 365 370 374 379 383 388 392 397 402 407 412 417 422 427 432 437 442 448 453 459 464 470 475 481 487 493 499 505 511 '
  + '517 523 530 536 542 549 556 562 569 576 583 590 597 604 612 619 626 634 642 649 657 665 673 681 690 698 706 715 723 732 741 750 759 768 777 '
  + '787 796 806 816 825 835 845 856 866 876 887 898 909 920 931 942 953 965 976 988', 100)

/** Mantissas in [1, 10). E12/E6 are every 2nd/4th E24 value and E96/E48 every 2nd/4th E192 value. */
export const E_SERIES: Record<Series, number[]> = { E6: every(E24, 4), E12: every(E24, 2), E24, E48: every(E192, 4), E96: every(E192, 2), E192 }
/** Usual tolerance of each series, ± %. */
export const TOLERANCE: Record<Series, number> = { E6: 20, E12: 10, E24: 5, E48: 2, E96: 1, E192: 0.5 }

/** Series values in v's decade and both neighbours, ascending; toPrecision drops 4.7 * 1000's float noise. */
const around = (v: number, s: Series) => {
  const d = Math.floor(Math.log10(v))
  return [d - 1, d, d + 1].flatMap(e => E_SERIES[s].map(m => +(m * 10 ** e).toPrecision(6)))
}

/** The nearest series value (by ratio, the way tolerances spread), and the next ones up (≥ v) and down (≤ v). */
export function eSeries(v: number, s: Series = 'E24') {
  need(v > 0 && Number.isFinite(v), 'the value must be positive')
  // 3 / 0.02 is 150.00000000000003: that is still 150
  const c = around(v, s), up = c.find(x => x >= v * (1 - 1e-9))!, down = c.findLast(x => x <= v * (1 + 1e-9))!
  const nearest = up / v <= v / down ? up : down
  return { nearest, up, down, error: (nearest / v - 1) * 100, tolerance: TOLERANCE[s] }
}

// --- Ohm's law, dividers ---------------------------------------------------------------------

export type Ohm = { V: number; I: number; R: number; P: number }

/** Any two of voltage, current, resistance and power → all four (a resistive load: all positive). */
export function ohm(g: Partial<Ohm>): Ohm {
  const given = (['V', 'I', 'R', 'P'] as const).filter(k => g[k] !== undefined)
  need(given.length === 2, 'give exactly two of V, I, R and P')
  need(given.every(k => g[k]! > 0 && Number.isFinite(g[k])), 'values must be positive')
  const { V, I, R, P } = g as Ohm
  if (g.V && g.I) return { V, I, R: V / I, P: V * I }
  if (g.V && g.R) return { V, I: V / R, R, P: (V * V) / R }
  if (g.V && g.P) return { V, I: P / V, R: (V * V) / P, P }
  if (g.I && g.R) return { V: I * R, I, R, P: I * I * R }
  if (g.I && g.P) return { V: P / I, I, R: P / (I * I), P }
  return { V: Math.sqrt(P * R), I: Math.sqrt(P / R), R, P }
}

/** Unloaded divider, R1 from Vin to the output and R2 from there to ground. rth is the output's
 *  Thevenin resistance (R1 ∥ R2): a load much larger than it barely moves Vout. */
export function divider(vin: number, r1: number, r2: number) {
  need(r1 > 0 && r2 > 0, 'resistors must be positive')
  return { vout: (vin * r2) / (r1 + r2), current: vin / (r1 + r2), rth: (r1 * r2) / (r1 + r2) }
}

/** The R1/R2 pair from a series that best makes `vout` from `vin`. Each ratio repeats every decade,
 *  so the search keeps R1 + R2 within one decade around `total` (default 10 kΩ), never below
 *  Vin / maxCurrent; equal errors go to the total nearest the target. */
export function designDivider(vin: number, vout: number, s: Series = 'E24', o: { maxCurrent?: number; total?: number } = {}) {
  need(vout > 0 && vout < vin, 'needs 0 < Vout < Vin')
  need(o.maxCurrent === undefined || o.maxCurrent > 0, 'the current limit must be positive')
  need(o.total === undefined || o.total > 0, 'the total resistance must be positive')
  const floor = o.maxCurrent ? vin / o.maxCurrent : 0
  const target = Math.max(o.total ?? (o.maxCurrent ? 0 : 10e3), floor * Math.sqrt(10))
  const lo = target / Math.sqrt(10), hi = lo * 10
  let best: { r1: number; r2: number; vout: number; error: number; current: number; total: number } | null = null
  // a decade lower too: a pair whose rounded ratio sits under the target can start below lo·Vout/Vin
  const d0 = Math.floor(Math.log10((lo * vout) / vin)) - 1, d1 = Math.ceil(Math.log10(hi))
  for (let d = d0; d <= d1; d++) for (const m of E_SERIES[s]) {
    const r2 = +(m * 10 ** d).toPrecision(6), ideal = (r2 * (vin - vout)) / vout
    const { up, down } = eSeries(ideal, s)
    for (const r1 of new Set([up, down])) {
      const total = r1 + r2
      if (total < lo || total >= hi) continue
      const v = (vin * r2) / total, error = (v / vout - 1) * 100
      const better = !best || Math.abs(error) < Math.abs(best.error) - 1e-9
        || (Math.abs(error) <= Math.abs(best.error) + 1e-9 && Math.abs(Math.log(total / target)) < Math.abs(Math.log(best.total / target)))
      if (better) best = { r1, r2, vout: v, error, current: vin / total, total }
    }
  }
  return best!
}

// --- LEDs ------------------------------------------------------------------------------------

/** Standard resistor power ratings, W. */
export const RATINGS = [1 / 16, 1 / 10, 1 / 8, 1 / 4, 1 / 2, 1]

/** Series resistor for a string of `n` LEDs: the exact value, then the next series value up so the
 *  current stays at or under `i`. `rating` keeps 2× margin over the dissipation; null above 1 W. */
export function ledResistor(vs: number, vf: number, i: number, n = 1, s: Series = 'E12') {
  need(Number.isInteger(n) && n >= 1, 'the LED count must be a whole number ≥ 1')
  need(i > 0 && vf > 0, 'Vf and If must be positive')
  const drop = vs - n * vf
  need(drop > 0, `the supply must exceed the LEDs' ${+(n * vf).toPrecision(4)} V`)
  const exact = drop / i, r = eSeries(exact, s).up, current = drop / r, power = current * current * r
  return { exact, r, current, power, rating: RATINGS.find(w => w >= 2 * power) ?? null, ledPower: n * vf * current }
}

// --- RC, RL, LC ------------------------------------------------------------------------------

/** RC low-pass: time constant, −3 dB corner and 10–90 % rise time (2.2 τ). */
export function rc(r: number, c: number) {
  need(r > 0 && c > 0, 'R and C must be positive')
  const tau = r * c
  return { tau, fc: 1 / (2 * Math.PI * tau), rise: 2.2 * tau }
}

/** RL: time constant L/R, corner R/2πL, 10–90 % rise time. */
export function rl(r: number, l: number) {
  need(r > 0 && l > 0, 'R and L must be positive')
  const tau = l / r
  return { tau, fc: r / (2 * Math.PI * l), rise: 2.2 * tau }
}

/** LC resonance and characteristic impedance √(L/C); with a series R also its Q (Z0 / R),
 *  −3 dB bandwidth f0 / Q and damping ratio 1 / 2Q. */
export function lc(l: number, c: number, r?: number): { f0: number; z0: number } | { f0: number; z0: number; q: number; bandwidth: number; zeta: number } {
  need(l > 0 && c > 0, 'L and C must be positive')
  need(r === undefined || r > 0, 'R must be positive')
  const f0 = 1 / (2 * Math.PI * Math.sqrt(l * c)), z0 = Math.sqrt(l / c)
  if (r === undefined) return { f0, z0 }
  const q = z0 / r
  return { f0, z0, q, bandwidth: f0 / q, zeta: 1 / (2 * q) }
}

// --- copper: IPC-2221 traces and vias --------------------------------------------------------

/** Foil thickness per oz/ft² of copper, mm. */
export const OZ_MM = 0.035
const MIL = 0.0254 // mm
const RHO = 1.72e-8, ALPHA = 0.00393

/** Copper resistivity at `t` °C, Ω·m. */
export const rho = (t: number) => RHO * (1 + ALPHA * (t - 20))
const k = (internal: boolean) => (internal ? 0.024 : 0.048)

/** IPC-2221: amps a cross-section (mil²) carries for a temperature rise (°C); inner layers half. */
export const ipcCurrent = (areaMil2: number, rise: number, internal = false) => k(internal) * rise ** 0.44 * areaMil2 ** 0.725
/** IPC-2221 inverted: the cross-section (mil²) that carries `amps` within a temperature rise. */
export const ipcArea = (amps: number, rise: number, internal = false) => (amps / (k(internal) * rise ** 0.44)) ** (1 / 0.725)
const riseFor = (amps: number, areaMil2: number, internal: boolean) => (amps / (k(internal) * areaMil2 ** 0.725)) ** (1 / 0.44)

export type TraceOpts = { oz?: number; rise?: number; internal?: boolean; length?: number; ambient?: number }

function copper({ oz = 1, rise = 10, internal = false, length = 10, ambient = 25 }: TraceOpts) {
  need(oz > 0 && rise > 0, 'copper weight and temperature rise must be positive')
  need(length >= 0, 'the length cannot be negative')
  return { oz, rise, internal, length, ambient }
}

/** A track `width` mm wide: the current that heats it by `rise` °C, and its resistance, drop and loss
 *  over `length` mm carrying `current` (default that maximum), at the temperature the current heats
 *  it to (IPC-2221 inverted, so a lighter load runs cooler). */
export function trace(width: number, o: TraceOpts & { current?: number } = {}) {
  const c = copper(o)
  need(width > 0, 'the width must be positive')
  need(o.current === undefined || o.current >= 0, 'the current cannot be negative')
  const area = width * c.oz * OZ_MM, mil2 = area / MIL ** 2 // mm², mil²
  const maxCurrent = ipcCurrent(mil2, c.rise, c.internal), i = o.current ?? maxCurrent
  const rise = o.current === undefined ? c.rise : riseFor(i, mil2, c.internal)
  const resistance = (rho(c.ambient + rise) * c.length * 1e-3) / (area * 1e-6)
  return { maxCurrent, area, current: i, rise, temp: c.ambient + rise, resistance, drop: i * resistance, power: i * i * resistance }
}

/** The narrowest track that carries `current` within the temperature rise, with its resistance,
 *  drop and loss over the length at that temperature. */
export function traceWidth(current: number, o: TraceOpts = {}) {
  const c = copper(o)
  need(current > 0, 'the current must be positive')
  const width = (ipcArea(current, c.rise, c.internal) * MIL ** 2) / (c.oz * OZ_MM)
  return { width, ...trace(width, o) }
}

/** A plated via: a copper barrel `plating` mm thick around a `drill` mm hole (the finished size, as
 *  KiCad and fab drill files mean it), `length` mm long (the board). Rated with IPC-2221's external
 *  formula, the usual practice and conservative: vias are short and heat-sunk by their pads. */
export function via(drill: number, o: { plating?: number; length?: number; rise?: number; ambient?: number; current?: number } = {}) {
  const { plating = 0.025, length = 1.6, rise = 10, ambient = 25 } = o
  need(drill > 0 && plating > 0 && length > 0 && rise > 0, 'drill, plating, board thickness and rise must be positive')
  need(o.current === undefined || o.current > 0, 'the current must be positive')
  const area = Math.PI * plating * (drill + plating) // π/4 · ((d + 2t)² − d²), mm²
  const maxCurrent = ipcCurrent(area / MIL ** 2, rise)
  const resistance = (rho(ambient + rise) * length * 1e-3) / (area * 1e-6)
  // - 1e-9: exactly twice the rating is two vias, not three
  return { area, maxCurrent, resistance, count: o.current === undefined ? undefined : Math.max(1, Math.ceil(o.current / maxCurrent - 1e-9)) }
}

// --- power -----------------------------------------------------------------------------------

/** Linear regulator: dissipation (Vin − Vout)·Iout + Vin·Iq, junction temperature through θJA,
 *  efficiency, and the most output current that keeps the junction at or under `tjMax`. `headroom`
 *  is Vin − Vout − dropout (negative: out of regulation) when a dropout voltage is given. */
export function linearReg(vin: number, vout: number, iout: number, o: { iq?: number; thetaJA?: number; ambient?: number; tjMax?: number; dropout?: number } = {}) {
  const { iq = 0, thetaJA = 90, ambient = 25, tjMax = 125 } = o
  need(vout > 0 && vin > vout, 'needs Vin > Vout > 0')
  need(iout >= 0 && iq >= 0 && thetaJA > 0, 'currents cannot be negative and θJA must be positive')
  const power = (vin - vout) * iout + vin * iq
  const budget = (tjMax - ambient) / thetaJA // W the package can shed
  return {
    power, tj: ambient + power * thetaJA,
    efficiency: iout + iq > 0 ? (vout * iout) / (vin * (iout + iq)) : 0,
    maxCurrent: Math.max(0, (budget - vin * iq) / (vin - vout)),
    headroom: o.dropout === undefined ? undefined : vin - vout - o.dropout,
  }
}

/** Battery life on an average current. `derating` (%) takes off for ageing, cold and the cut-off
 *  voltage leaving charge unused. */
export function batteryLife(capacityAh: number, current: number, derating = 0) {
  need(capacityAh > 0 && current > 0, 'capacity and current must be positive')
  need(derating >= 0 && derating < 100, 'derating must be 0–100 %')
  const usable = capacityAh * (1 - derating / 100), hours = usable / current
  return { usable, hours, days: hours / 24 }
}
