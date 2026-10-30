// The star LED dive torch driver (hardware/star_led_mount/star_led_driver.*): board, schematic and SPICE
// agree with each other and with the torch model, and pass this project's own DRC / ERC / simulator.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { connectivity, DEFAULT_RULES, drc } from '../src/electronics/checks'
import { erc, netlist, parseSchematic } from '../src/electronics/schematic'
import { simulate } from '../src/electronics/sim'
import { parseNetlist } from '../src/electronics/spice'
import { parseBoard } from '../src/lang/kicad'

const dir = join(import.meta.dirname, '../../hardware/star_led_mount')
const read = (ext: string) => readFileSync(join(dir, `star_led_driver.${ext}`), 'utf8')
const board = parseBoard(read('kicad_pcb'))
const sch = parseSchematic(read('kicad_sch'))
const parts = sch.symbols.filter(s => !s.power && !s.ref.startsWith('#'))

// from star_led_mount.scad: driver_d = 20
const DRIVER_D = 20

test('board: parses, DRC clean, fully routed', () => {
  expect(board.warnings).toEqual([])
  expect(drc(board, DEFAULT_RULES)).toEqual([])
  expect(connectivity(board).unrouted).toEqual([])
  expect(board.copperLayers).toEqual(['F.Cu', 'B.Cu'])
  expect(board.thickness).toBe(1.6)
})

test('schematic: parses, ERC clean', () => {
  expect(sch.warnings).toEqual([])
  expect(sch.version).toBe(20231120)
  expect(erc(sch)).toEqual([])
})

test('schematic and board agree: parts, values, footprints, every pad net', () => {
  const fps = Object.fromEntries(board.components.map(c => [c.ref, c]))
  expect(Object.keys(fps).sort()).toEqual(parts.map(s => s.ref).sort())
  for (const s of parts) {
    expect(fps[s.ref].value, s.ref).toBe(s.value)
    expect(fps[s.ref].footprint, s.ref).toBe(s.footprint)
  }
  const want = new Map(netlist(sch).flatMap(n => n.pins.map(p => [`${p.ref}.${p.pin}`, n.name] as const)))
  for (const p of board.pads) expect(p.net, `${p.ref}.${p.number}`).toBe(want.get(`${p.ref}.${p.number}`))
  // and every schematic pin has a pad
  const pads = new Set(board.pads.map(p => `${p.ref}.${p.number}`))
  for (const k of want.keys()) expect(pads.has(k), k).toBe(true)
  expect([...new Set(want.values())].sort()).toEqual(['/LED_K', '/VBAT', 'GND'])
})

test('board fits the torch: a driver_d circle, + contact on the back at the centre', () => {
  const pts = board.outline.points, c: [number, number] = [0, 1].map(k => pts.reduce((s, p) => s + p[k], 0) / pts.length) as [number, number]
  // a polygon through the circle (chords within 2 µm), so its extent is a hair under the diameter
  for (const v of board.size) expect(Math.abs(v - DRIVER_D)).toBeLessThan(0.01)
  for (const p of board.outline.points) expect(Math.hypot(p[0] - c[0], p[1] - c[1])).toBeCloseTo(DRIVER_D / 2, 3)
  const plus = board.pads.find(p => p.ref === 'J1')!
  expect(plus.layers).toContain('B.Cu')
  expect(plus.layers).not.toContain('F.Cu')
  expect(plus.net).toBe('/VBAT')
  expect(Math.hypot(plus.at[0] - c[0], plus.at[1] - c[1])).toBeLessThan(1e-3)
  expect(plus.size[0]).toBe(6)
  // the BAT- wire pad sits on the back rim at the return-wire groove (b_wg_a = 180, -X)
  const neg = board.pads.find(p => p.ref === 'J2')!
  expect(neg.layers).toContain('B.Cu')
  expect(neg.at[0] - c[0]).toBeLessThan(-8)
  // stack behind the bulkhead (driver_h = 5): 2.6 mm free in front, 1.6 board, 0.8 + contact behind
  const tallest = (side: string) => Math.max(...board.components.filter(x => x.side === side).map(x => x.height))
  expect(tallest('top')).toBeLessThanOrEqual(2.6 - 0.5) // room for the LED wires' bend
  expect(tallest('bottom')).toBe(0.8)
  expect(board.thickness + 2.6 + 0.8).toBe(5)
  // LED wire pads on the front, under the two feedthroughs (180 +/- 2 fin pitches of 28)
  for (const r of ['J3', 'J4']) {
    const p = board.pads.find(x => x.ref === r)!
    expect(p.layers).toContain('F.Cu')
    const a = (Math.atan2(p.at[1] - c[1], p.at[0] - c[0]) * 180) / Math.PI
    expect(Math.abs(Math.abs(a) - (180 - (2 * 360) / 28))).toBeLessThan(0.01)
  }
})

// the SPICE sweep, shared by the regulation and power checks
const net = parseNetlist(read('cir'))
const out = simulate(net)
const dc = out.results.find(r => r.kind === 'dc')!
if (dc.kind !== 'dc') throw new Error('no dc sweep')
const tr = (n: string) => dc.traces.find(t => t.name === n)!.values
const vcell = dc.sweep.values, iled = tr('i(Vled)')
const at = (v: number) => vcell.findIndex(x => Math.abs(x - v) < 1e-6)

test('SPICE: simulates, LED regulated at 3 x 350 mA above 3.45 V, drops out below', () => {
  expect(net.errors).toEqual([])
  expect(out.errors).toEqual([])
  expect(vcell.length).toBe(141)
  for (let i = 0; i < vcell.length; i++) if (vcell[i] >= 3.45) expect(Math.abs(iled[i] - 1.05) / 1.05, `at ${vcell[i]} V`).toBeLessThan(0.1)
  expect(iled[at(3.0)]).toBeLessThan(0.6)
  for (let i = 1; i < vcell.length; i++) expect(iled[i]).toBeGreaterThanOrEqual(iled[i - 1] - 1e-6)
})

test('board: U1-U3 carry the Power the SPICE gives at a full cell', () => {
  const i = at(4.2), w = ((tr('v(led_k)')[i] - tr('v(vneg)')[i]) * iled[i]) / 3
  for (const r of ['U1', 'U2', 'U3']) {
    const c = board.components.find(x => x.ref === r)!
    expect(c.power).toBeCloseTo(w, 2)
    expect(parts.find(s => s.ref === r)!.fields.Power).toBe(c.fields.Power)
  }
})
