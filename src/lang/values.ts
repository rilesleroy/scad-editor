// OpenSCAD values, operators, formatting, and builtin functions.
import type { Expr, Param } from './ast'

/** How many elements a loop may walk over a range (OpenSCAD's own cap): [0:1e9] is a typo, not a model. */
export const RANGE_LIMIT = 1_000_000

export class Range {
  constructor(readonly begin: number, readonly step: number, readonly end: number) {}
  /** Number of elements, in O(1): loops count first, then index with valueAt(k), so a million-element
   *  range is never turned into an array. 0 for a zero (or NaN) step and for a begin/end that iterates backwards. */
  count(): number {
    const { begin, step, end } = this
    if (!(step !== 0) || !isFinite(begin) || !isFinite(end)) return 0
    const n = Math.floor((end - begin) / step + 1e-9) + 1
    return Number.isFinite(n) ? Math.max(0, n) : 0
  }
  /** The k-th element, computed in O(1) (no array in between). */
  valueAt(k: number): number { return this.begin + k * this.step }
  /** Every element, materialised. Loops should use count() + valueAt() instead: this is the slow path
   *  (and the guard here has no span to report, so the caller can't say where the range is). */
  values(): number[] {
    const n = this.count()
    if (n > RANGE_LIMIT) throw new Error(`range [${this.begin}:${this.step}:${this.end}] has more than a million elements`)
    return Array.from({ length: n }, (_, k) => this.valueAt(k))
  }
}

export type FnVal = { kind: 'fn'; params: Param[]; body: Expr; scope: unknown }
export type Value = number | boolean | string | undefined | Value[] | Range | FnVal

export const isFn = (v: Value): v is FnVal => typeof v === 'object' && v !== null && !Array.isArray(v) && !(v instanceof Range)
export const isNumVec = (v: Value): v is number[] => Array.isArray(v) && v.every(x => typeof x === 'number')

export function truthy(v: Value): boolean {
  if (v === undefined) return false
  if (typeof v === 'boolean') return v
  if (typeof v === 'number') return v !== 0
  if (typeof v === 'string' || Array.isArray(v)) return v.length > 0
  return true
}

export function eq(a: Value, b: Value): boolean {
  if (Array.isArray(a) && Array.isArray(b)) return a.length === b.length && a.every((x, i) => eq(x, b[i]))
  if (a instanceof Range && b instanceof Range) return a.begin === b.begin && a.step === b.step && a.end === b.end
  return a === b
}

const zip = (a: Value[], b: Value[], f: (x: Value, y: Value) => Value) =>
  Array.from({ length: Math.min(a.length, b.length) }, (_, i) => f(a[i], b[i]))

export function add(a: Value, b: Value): Value {
  if (typeof a === 'number' && typeof b === 'number') return a + b
  if (Array.isArray(a) && Array.isArray(b)) return zip(a, b, add)
  return undefined
}
export function sub(a: Value, b: Value): Value {
  if (typeof a === 'number' && typeof b === 'number') return a - b
  if (Array.isArray(a) && Array.isArray(b)) return zip(a, b, sub)
  return undefined
}
export function neg(a: Value): Value {
  if (typeof a === 'number') return -a
  if (Array.isArray(a)) return a.map(neg)
  return undefined
}
const isMatrix = (v: Value): v is Value[][] => Array.isArray(v) && v.length > 0 && v.every(Array.isArray)
// mismatched or ragged matrices multiply to undef, as in OpenSCAD
const isNumMat = (b: Value[][]): b is number[][] => b.every(r => isNumVec(r) && r.length === b[0].length)
export function mul(a: Value, b: Value): Value {
  if (typeof a === 'number' && typeof b === 'number') return a * b
  if (typeof a === 'number' && Array.isArray(b)) return b.map(x => mul(a, x))
  if (Array.isArray(a) && typeof b === 'number') return a.map(x => mul(x, b))
  if (!Array.isArray(a) || !Array.isArray(b)) return undefined
  if (isNumVec(a) && isNumVec(b)) return a.length === b.length ? a.reduce((s, x, i) => s + x * b[i], 0) : undefined
  if (isMatrix(a) && isNumVec(b)) return a.map(row => mul(row, b))
  if (isNumVec(a) && isMatrix(b)) return a.length === b.length && isNumMat(b) ? b[0].map((_, j) => a.reduce((s, x, i) => s + x * b[i][j], 0)) : undefined
  if (isMatrix(a) && isMatrix(b)) {
    if (!isNumMat(b) || !a.every(r => isNumVec(r) && r.length === b.length)) return undefined
    return (a as number[][]).map(row => b[0].map((_, j) => row.reduce((s, x, i) => s + x * b[i][j], 0)))
  }
  return undefined
}
export function div(a: Value, b: Value): Value {
  if (typeof a === 'number' && typeof b === 'number') return a / b
  if (Array.isArray(a) && typeof b === 'number') return a.map(x => div(x, b))
  if (typeof a === 'number' && Array.isArray(b)) return b.map(x => div(a, x))
  return undefined
}
export function cmp(op: string, a: Value, b: Value): Value {
  const ok = (typeof a === 'number' && typeof b === 'number') || (typeof a === 'string' && typeof b === 'string')
  if (!ok) return undefined
  const x = a as number, y = b as number
  return op === '<' ? x < y : op === '<=' ? x <= y : op === '>' ? x > y : x >= y
}

// sin/cos in degrees, exact at the angles OpenSCAD makes exact (so rotate([90,0,0]) has no 6e-17 noise)
export function sind(x: number): number {
  if (!isFinite(x)) return NaN
  x = ((x % 360) + 360) % 360
  const oppose = x >= 180
  if (oppose) x -= 180
  if (x > 90) x = 180 - x
  let r: number
  if (x === 0) r = 0
  else if (x === 30) r = 0.5
  else if (x === 45) r = Math.SQRT1_2
  else if (x === 60) r = Math.sqrt(3) / 2
  else if (x === 90) r = 1
  else r = Math.sin((x * Math.PI) / 180)
  return oppose ? -r : r
}
export const cosd = (x: number) => sind(x + 90)

// %g-style number formatting, as OpenSCAD's echo/str do
export function fmtNum(v: number): string {
  if (Number.isNaN(v)) return 'nan'
  if (!isFinite(v)) return v > 0 ? 'inf' : '-inf'
  if (v === 0) return '0'
  const p = v.toPrecision(6)
  if (p.includes('e')) {
    const [m, e] = p.split('e')
    const mant = m.includes('.') ? m.replace(/\.?0+$/, '') : m
    const exp = parseInt(e, 10)
    return `${mant}e${exp < 0 ? '-' : '+'}${String(Math.abs(exp)).padStart(2, '0')}`
  }
  return p.includes('.') ? p.replace(/\.?0+$/, '') : p
}

export function fmt(v: Value, quote = true): string {
  if (v === undefined) return 'undef'
  if (typeof v === 'number') return fmtNum(v)
  if (typeof v === 'boolean') return String(v)
  if (typeof v === 'string') return quote ? JSON.stringify(v) : v
  if (Array.isArray(v)) return `[${v.map(x => fmt(x)).join(', ')}]`
  if (v instanceof Range) return `[${fmtNum(v.begin)} : ${fmtNum(v.step)} : ${fmtNum(v.end)}]`
  return `function(${v.params.map(p => p.name).join(', ')})`
}

export function iterValues(v: Value): Value[] {
  if (Array.isArray(v)) return v
  if (v instanceof Range) return v.values()
  if (typeof v === 'string') return [...v]
  if (v === undefined) return []
  return [v]
}

// seeded PRNG for rands()
function mulberry32(a: number) {
  return () => {
    a |= 0; a = (a + 0x6d2b79f5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

const num = (v: Value) => (typeof v === 'number' ? v : undefined)
const num1 = (f: (x: number) => number) => (args: Value[]) => {
  const x = num(args[0])
  return x === undefined ? undefined : f(x)
}
const DEG = 180 / Math.PI
const minmax = (pick: (a: number, b: number) => number) => (args: Value[]) => {
  const xs = args.length === 1 && Array.isArray(args[0]) ? args[0] : args
  if (!xs.length || !xs.every(x => typeof x === 'number')) return undefined
  return (xs as number[]).reduce((a, b) => pick(a, b)) // not reduce(pick): Math.max would also get the index and array
}

export const FUNCTIONS: Record<string, (args: Value[]) => Value> = {
  abs: num1(Math.abs),
  sign: num1(Math.sign),
  sin: num1(sind),
  cos: num1(cosd),
  tan: num1(x => sind(x) / cosd(x)),
  asin: num1(x => Math.asin(x) * DEG),
  acos: num1(x => Math.acos(x) * DEG),
  atan: num1(x => Math.atan(x) * DEG),
  atan2: ([y, x]) => (typeof y === 'number' && typeof x === 'number' ? Math.atan2(y, x) * DEG : undefined),
  floor: num1(Math.floor),
  ceil: num1(Math.ceil),
  round: num1(x => Math.sign(x) * Math.round(Math.abs(x))),
  sqrt: num1(Math.sqrt),
  exp: num1(Math.exp),
  ln: num1(Math.log),
  log: ([a, b]) => (b === undefined ? num1(Math.log10)([a]) : typeof a === 'number' && typeof b === 'number' ? Math.log(b) / Math.log(a) : undefined),
  pow: ([a, b]) => (typeof a === 'number' && typeof b === 'number' ? Math.pow(a, b) : undefined),
  min: minmax(Math.min),
  max: minmax(Math.max),
  norm: ([v]) => (isNumVec(v) ? Math.sqrt(v.reduce((s, x) => s + x * x, 0)) : undefined),
  cross: ([a, b]) => {
    if (!isNumVec(a) || !isNumVec(b)) return undefined
    if (a.length === 2 && b.length === 2) return a[0] * b[1] - a[1] * b[0]
    if (a.length !== 3 || b.length !== 3) return undefined
    return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
  },
  len: ([v]) => (Array.isArray(v) || typeof v === 'string' ? v.length : undefined),
  concat: args => args.flatMap(a => (Array.isArray(a) ? a : [a])),
  lookup: ([k, table]) => {
    if (typeof k !== 'number' || !Array.isArray(table)) return undefined
    const rows = table.filter(isNumVec) as number[][]
    if (!rows.length) return undefined
    // nearest key at or below k and at or above it, from every row: the table needn't be sorted (OpenSCAD's algorithm)
    let lo = rows[0], hi = rows[0]
    for (const r of rows) {
      if (r[0] <= k && (r[0] > lo[0] || lo[0] > k)) lo = r
      if (r[0] >= k && (r[0] < hi[0] || hi[0] < k)) hi = r
    }
    if (k <= lo[0]) return hi[1]
    if (k >= hi[0]) return lo[1]
    const f = (k - lo[0]) / (hi[0] - lo[0])
    return hi[1] * f + lo[1] * (1 - f)
  },
  str: args => args.map(a => fmt(a, false)).join(''),
  chr: args => args.flatMap(a => iterValues(a)).map(c => (typeof c === 'number' && c >= 1 && c <= 0x10ffff ? String.fromCodePoint(Math.trunc(c)) : '')).join(''),
  ord: ([s]) => (typeof s === 'string' && [...s].length === 1 ? s.codePointAt(0) : undefined),
  rands: ([lo, hi, n, seed]) => {
    if (typeof lo !== 'number' || typeof hi !== 'number' || typeof n !== 'number') return undefined
    const r = mulberry32(typeof seed === 'number' ? seed : (Math.random() * 2 ** 32) | 0)
    return Array.from({ length: Math.max(0, Math.floor(n)) }, () => lo + r() * (hi - lo))
  },
  is_undef: ([v]) => v === undefined,
  is_num: ([v]) => typeof v === 'number' && !Number.isNaN(v),
  is_bool: ([v]) => typeof v === 'boolean',
  is_string: ([v]) => typeof v === 'string',
  is_list: ([v]) => Array.isArray(v),
  is_function: ([v]) => isFn(v),
  version: () => [2021, 1, 0],
  version_num: () => 20210100,
}
