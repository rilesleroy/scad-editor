import { expect, test, vi } from 'vitest'
import {
  batteryLife, designDivider, divider, E_SERIES, eSeries, ipcCurrent, lc, ledResistor, linearReg, ohm, parseLength, parseQty, rc, rl, trace, traceWidth, via,
} from '../src/electronics/calc'
import { parseValue } from '../src/electronics/spice'

test('E-series tables are IEC 60063', () => {
  expect(Object.fromEntries(Object.entries(E_SERIES).map(([k, v]) => [k, v.length]))).toEqual({ E6: 6, E12: 12, E24: 24, E48: 48, E96: 96, E192: 192 })
  expect(E_SERIES.E12).toEqual([1, 1.2, 1.5, 1.8, 2.2, 2.7, 3.3, 3.9, 4.7, 5.6, 6.8, 8.2])
  expect(E_SERIES.E6).toEqual([1, 1.5, 2.2, 3.3, 4.7, 6.8])
  expect(E_SERIES.E24).toContain(9.1)
  expect(E_SERIES.E96).toContain(4.99)
  expect(E_SERIES.E96).not.toContain(4.7) // E24's 4.7 is 4.75 there
  expect(E_SERIES.E48).toEqual(E_SERIES.E96.filter((_, i) => i % 2 === 0))
  expect(E_SERIES.E192).toContain(9.2) // IEC's exception to 10^(i/192)
  for (const v of Object.values(E_SERIES)) expect(v.every((x, i) => i === 0 || x > v[i - 1])).toBe(true)
})

test('E-series nearest, up and down', () => {
  expect(eSeries(4990, 'E96').nearest).toBe(4990)
  expect(eSeries(4800, 'E24')).toMatchObject({ nearest: 4700, up: 5100, down: 4700, tolerance: 5 })
  expect(eSeries(4800, 'E24').error).toBeCloseTo(-2.0833, 3)
  expect(eSeries(3 / 0.02, 'E12')).toMatchObject({ nearest: 150, up: 150, down: 150 }) // 150.00000000000003
  expect(eSeries(9.6, 'E6')).toMatchObject({ nearest: 10, up: 10, down: 6.8 }) // across the decade
  expect(eSeries(0.00047, 'E12').nearest).toBe(0.00047)
  expect(() => eSeries(0)).toThrow(RangeError)
})

test("Ohm's law from any two", () => {
  expect(ohm({ V: 5, R: 1000 })).toEqual({ V: 5, I: 0.005, R: 1000, P: 0.025 })
  const p = ohm({ R: 100, P: 0.25 })
  expect(p.V).toBeCloseTo(5, 12)
  expect(p.I).toBeCloseTo(0.05, 12)
  expect(ohm({ I: 0.1, P: 2 }).R).toBeCloseTo(200, 9)
  expect(ohm({ V: 12, P: 6 })).toMatchObject({ I: 0.5, R: 24 })
  expect(() => ohm({ V: 5, I: 1, R: 5 })).toThrow(/exactly two/)
  expect(() => ohm({ V: 5, R: 0 })).toThrow(/positive/)
})

test('voltage divider and its inverse', () => {
  const d = divider(5, 10e3, 20e3)
  expect(d.vout).toBeCloseTo(10 / 3, 12)
  expect(d.current).toBeCloseTo(5 / 30e3, 15)
  expect(d.rth).toBeCloseTo(20e3 / 3, 9)
  // 3.3 V from 5 V: 4.7k / 9.1k is E24's best ratio (6.2k / 12k is −0.1 %, 2k / 3.9k +0.16 %)
  const e24 = designDivider(5, 3.3, 'E24')
  expect(e24).toMatchObject({ r1: 4700, r2: 9100, total: 13800 })
  expect(e24.error).toBeCloseTo(-0.0878, 3)
  expect(designDivider(5, 3.3, 'E192')).toMatchObject({ r1: 10200, r2: 19800, error: 0 })
  // 100 µA at most: totals start at 50 kΩ
  expect(designDivider(5, 3.3, 'E24', { maxCurrent: 100e-6 })).toMatchObject({ r1: 47e3, r2: 91e3 })
  expect(designDivider(12, 5, 'E12', { total: 100e3 })).toMatchObject({ r1: 47e3, r2: 33e3, vout: 4.95 })
  expect(() => designDivider(3.3, 5)).toThrow(RangeError)
})

test('LED series resistor', () => {
  const r = ledResistor(5, 2, 0.02)
  expect(r.exact).toBeCloseTo(150, 9)
  expect(r).toMatchObject({ r: 150, rating: 1 / 8 }) // 60 mW, ×2 = 120 mW
  expect(r.current).toBeCloseTo(0.02, 12)
  expect(r.power).toBeCloseTo(0.06, 12)
  expect(r.ledPower).toBeCloseTo(0.04, 12)
  const s = ledResistor(12, 3.1, 0.02, 3) // 135 Ω exact → 150 Ω, 18 mA, 48.6 mW
  expect(s).toMatchObject({ r: 150, rating: 1 / 10 })
  expect(s.current).toBeCloseTo(0.018, 12)
  expect(ledResistor(24, 2, 1).rating).toBeNull() // 22 W
  expect(() => ledResistor(5, 2, 0.02, 3)).toThrow(/exceed/)
})

test('RC, RL and LC', () => {
  const a = rc(10e3, 100e-9)
  expect(a.tau).toBeCloseTo(1e-3, 15)
  expect(a.fc).toBeCloseTo(159.155, 3)
  expect(a.rise).toBeCloseTo(2.2e-3, 15)
  const b = rl(10, 100e-6)
  expect(b.tau).toBeCloseTo(10e-6, 15)
  expect(b.fc).toBeCloseTo(15915.5, 1)
  const c = lc(10e-6, 100e-9, 1)
  expect(c.f0).toBeCloseTo(159154.9, 1)
  expect(c.z0).toBeCloseTo(10, 12)
  expect(c).toMatchObject({ q: expect.closeTo(10, 12), bandwidth: expect.closeTo(15915.5, 1), zeta: expect.closeTo(0.05, 12) })
  expect(lc(10e-6, 100e-9)).not.toHaveProperty('q')
  expect(() => rc(-1, 1e-9)).toThrow(RangeError)
})

test('IPC-2221 traces', () => {
  // 10 mil × 1 oz (35 µm = 1.378 mil) = 13.78 mil²: 0.048 · 10^0.44 · 13.78^0.725 = 0.8855 A (charts: ~0.88 A)
  const t = trace(0.254, { oz: 1, rise: 10 })
  expect(t.maxCurrent).toBeCloseTo(0.8855, 4)
  expect(ipcCurrent(13.78, 10, true)).toBeCloseTo(ipcCurrent(13.78, 10) / 2, 12)
  // 10 mm of it at 35 °C: 1.72e-8 · (1 + 0.00393 · 15) · 0.01 / (0.254e-3 · 35e-6) = 20.49 mΩ
  expect(t.resistance).toBeCloseTo(0.020488, 6)
  expect(t.drop).toBeCloseTo(t.maxCurrent * t.resistance, 12)
  // 1 A within 10 °C on 1 oz outer copper: 0.30 mm (12 mil), and back again
  const w = traceWidth(1)
  expect(w.width).toBeCloseTo(0.3004, 4)
  expect(trace(w.width).maxCurrent).toBeCloseTo(1, 9)
  expect(traceWidth(1, { oz: 2 }).width).toBeCloseTo(w.width / 2, 9)
  // half the rated current heats it by (1/2)^(1/0.44) of the rise, so it runs cooler and conducts better
  const half = trace(0.254, { current: t.maxCurrent / 2 })
  expect(half.rise).toBeCloseTo(10 * 0.5 ** (1 / 0.44), 9)
  expect(half.resistance).toBeLessThan(t.resistance)
  expect(() => trace(0)).toThrow(RangeError)
})

test('via current and resistance', () => {
  // 0.3 mm finished hole, 25 µm barrel: π · 0.025 · 0.325 = 0.02553 mm² = 39.57 mil²
  const v = via(0.3)
  expect(v.area).toBeCloseTo(0.0255254, 6)
  expect(v.maxCurrent).toBeCloseTo(1.902, 3)
  expect(v.resistance).toBeCloseTo(1.1417e-3, 6) // 1.6 mm at 35 °C
  expect(via(0.3, { current: 2 }).count).toBe(2)
  expect(via(0.3, { current: 2 * v.maxCurrent }).count).toBe(2)
  expect(via(0.3, { plating: 0.05 }).maxCurrent).toBeGreaterThan(v.maxCurrent)
})

test('linear regulator', () => {
  const r = linearReg(5, 3.3, 0.5)
  expect(r.power).toBeCloseTo(0.85, 12)
  expect(r.tj).toBeCloseTo(25 + 0.85 * 90, 9)
  expect(r.efficiency).toBeCloseTo(0.66, 12)
  expect(r.maxCurrent).toBeCloseTo(100 / 90 / 1.7, 12) // (125 − 25) / θJA watts over 1.7 V
  const q = linearReg(5, 3.3, 0.5, { iq: 5e-3, thetaJA: 60, ambient: 40, dropout: 1.3 })
  expect(q.power).toBeCloseTo(0.875, 12)
  expect(q.tj).toBeCloseTo(40 + 0.875 * 60, 9)
  expect(q.headroom).toBeCloseTo(0.4, 12)
  expect(linearReg(5, 3.3, 0, { iq: 0.1, thetaJA: 1000 }).maxCurrent).toBe(0) // the idle current alone overheats it
  expect(() => linearReg(3.3, 5, 0.1)).toThrow(RangeError)
})

test('battery life', () => {
  const b = batteryLife(2, 10e-3, 20) // 2000 mAh at 10 mA, 20 % derated
  expect(b.hours).toBeCloseTo(160, 9)
  expect(b.days).toBeCloseTo(160 / 24, 9)
  expect(() => batteryLife(2, 0)).toThrow(RangeError)
})

test('length input', () => {
  expect(parseLength('10 mil')).toBeCloseTo(0.254, 12)
  expect(parseLength('25µm')).toBeCloseTo(0.025, 12)
  expect(parseLength('0.25mm')).toBe(0.25) // not 0.25 milli-anything
  expect(parseLength('1.6')).toBe(1.6)
  expect(parseLength('1 in')).toBe(25.4)
  for (const s of ['', 'abc', '5 furlongs', '5constructor']) expect(parseLength(s)).toBeNull()
})

test('quantity input', () => {
  expect(parseQty('5')).toBe(5)
  expect(parseQty('5 V', 'V')).toBe(5)
  expect(parseQty(' 1e3 ')).toBe(1000)
  expect(parseQty('-40 °C', '°C')).toBe(-40)
  expect(parseQty('')).toBeNull()
  expect(parseQty('abc')).toBeNull()
})

// engineering notation comes from the SPICE parser
test.skipIf(parseValue('1k') === null)('quantity input in engineering notation', () => {
  expect(parseQty('4k7')).toBe(4700)
  expect(parseQty('20 mA', 'A')).toBeCloseTo(0.02, 15)
  expect(parseQty('1 MΩ', 'Ω')).toBe(1e6) // mega, as eng() prints it
  expect(parseQty('10 mΩ', 'Ω')).toBeCloseTo(0.01, 15)
  expect(parseQty('2.2 nF', 'F')).toBeCloseTo(2.2e-9, 20)
  expect(parseQty('100 µH', 'H')).toBeCloseTo(1e-4, 15)
  expect(parseQty('2000 mAh', 'Ah')).toBeCloseTo(2, 12)
  expect(parseQty('1 MHz', 'Hz')).toBe(1e6)
})

vi.mock('../src/ui/store', () => ({ flash: () => {} })) // the area's only use of the store

test('every calculator in the area works on its example values', async () => {
  const { CALCS } = await import('../src/ui/calculators')
  for (const calc of CALCS) {
    const n: Record<string, number> = {}, c: Record<string, string> = {}
    for (const f of calc.fields) {
      if (f.choices) { expect(f.choices, calc.id).toContain(f.def); c[f.key] = f.def; continue }
      if (!f.def) { expect(f.opt, `${calc.id}.${f.key}`).toBe(true); continue }
      const v = f.unit === 'mm' ? parseLength(f.def) : parseQty(f.def, f.unit)
      if (v === null) continue // prefixed examples need the SPICE value parser
      n[f.key] = v
    }
    if (Object.keys(n).length + Object.keys(c).length < calc.fields.filter(f => f.def).length) continue
    const rows = calc.run(n, c)
    expect(rows.length, calc.id).toBeGreaterThan(0)
    for (const [, v] of rows) expect(v, calc.id).not.toMatch(/NaN|Infinity|undefined/)
  }
})
