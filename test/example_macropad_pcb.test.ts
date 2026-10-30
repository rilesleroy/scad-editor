// The chair macropad board (hardware/chair_macropad): its schematic and board agree, both are clean, and the board
// fits the case modelled in hardware/chair_macropad/chair_macropad.scad.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { connectivity, drc, DEFAULT_RULES } from '../src/electronics/checks'
import { erc, netlist, parseSchematic } from '../src/electronics/schematic'
import { parseBoard, type Vec2 } from '../src/lang/kicad'

const dir = join(import.meta.dirname, '../../hardware/chair_macropad')
const board = parseBoard(readFileSync(join(dir, 'chair_macropad.kicad_pcb'), 'utf8'))
const sch = parseSchematic(readFileSync(join(dir, 'chair_macropad.kicad_sch'), 'utf8'))

// chair_macropad.scad parameters
const case_w = 64, case_l = 96, wall = 2.6 // case
const pitch_x = 18, pitch_y = 17, grid_y0 = 12, grid_x0 = case_w / 2 - pitch_x // key grid (lid cutouts)
const enc_bushing_d = 15, enc_x = case_w / 2, enc_y = grid_y0 + 2 * pitch_y + 7 + enc_bushing_d / 2 // 32, 60.5
const xiao_l = 21, lipo_l = 30, bay_gap = 3, xiao_bay_x = (case_w - (lipo_l + bay_gap + xiao_l)) / 2 + lipo_l + bay_gap // 38
const clearance = 0.5 // board to cavity wall, each side
// the board sits in the case as translate([60.9, 3.1, 4.7]) rotate([0, 180, 0]): case (x, y) -> board (60.9 - x, y - 3.1)
const toBoard = (x: number, y: number): Vec2 => [case_w - wall - clearance - x, y - wall - clearance]
const near = (a: Vec2, b: Vec2, tol = 0.05) => Math.hypot(a[0] - b[0], a[1] - b[1]) <= tol
const centroid = (ps: Vec2[]): Vec2 => [ps.reduce((s, p) => s + p[0], 0) / ps.length, ps.reduce((s, p) => s + p[1], 0) / ps.length]

test('board parses and is DRC clean and fully routed', () => {
  expect(board.warnings).toEqual([])
  expect(board.thickness).toBe(1.6)
  expect(board.copperLayers).toEqual(['F.Cu', 'B.Cu'])
  expect(drc(board, DEFAULT_RULES)).toEqual([])
  const c = connectivity(board)
  expect(c.unrouted).toEqual([])
  expect(c.islands.GND).toBe(1) // the pour joins every ground pad
  expect(board.zones.some(z => z.net === 'GND' && z.layers.includes('B.Cu') && z.filled.length > 0)).toBe(true)
})

test('schematic parses and is ERC clean', () => {
  expect(sch.warnings).toEqual([])
  expect(sch.version).toBe(20231120)
  expect(erc(sch)).toEqual([])
})

test('schematic and board agree: parts and every pad net', () => {
  const parts = sch.symbols.filter(s => !s.power && !s.ref.startsWith('#'))
  const sym = parts.map(s => [s.ref, s.value, s.footprint].join('|')).sort()
  const fp = board.components.map(c => [c.ref, c.value, c.footprint].join('|')).sort()
  expect(fp).toEqual(sym)
  expect(parts).toHaveLength(9 + 9 + 1 + 1 + 1 + 1) // switches, diodes, encoder, XIAO, power switch, battery connector

  const pinNet = new Map<string, string>()
  for (const n of netlist(sch)) for (const p of n.pins) pinNet.set(`${p.ref}:${p.pin}`, n.name)
  for (const s of parts) for (const p of s.pins) expect(board.pads.some(q => q.ref === s.ref && q.number === p.number), `${s.ref}.${p.number} has a pad`).toBe(true)
  for (const p of board.pads) {
    if (!p.number || p.number === 'MP') { expect(p.net, `${p.ref} mechanical pad`).toBe(''); continue }
    expect(p.net, `${p.ref}.${p.number}`).toBe(pinNet.get(`${p.ref}:${p.number}`))
  }
  expect(board.nets.sort()).toEqual([...new Set([...pinNet.values()])].sort())
  // COL2ROW: column -> switch -> diode anode, cathode -> row
  for (let n = 1; n <= 9; n++) {
    const r = Math.floor((n - 1) / 3), c = (n - 1) % 3
    expect(pinNet.get(`SW${n}:1`)).toBe(`/COL${c}`)
    expect(pinNet.get(`D${n}:1`)).toBe(`/ROW${r}`) // pin 1 = K
    expect(pinNet.get(`D${n}:2`)).toBe(pinNet.get(`SW${n}:2`))
  }
})

test('board fits the case cavity', () => {
  // cavity (case_w - 2 wall) x (case_l - 2 wall) = 58.8 x 90.8, less the clearance all round
  expect(board.size[0]).toBeLessThanOrEqual(case_w - 2 * wall - 2 * clearance + 1e-6)
  expect(board.size[1]).toBeLessThanOrEqual(case_l - 2 * wall - 2 * clearance + 1e-6)
  // the front edge is notched around the clip insert bosses (clip_bolt_x1/x2 = 16/48, r = insert_hole_d/2 + 2.5 = 4.6)
  const front = board.outline.points.filter(p => p[1] > 0.1 && p[1] < 3)
  for (const x of [16, 48]) {
    const bx = toBoard(x, 0)[0]
    expect(front.some(p => p[0] < bx - 4.47 - 0.4) && front.some(p => p[0] > bx + 4.47 + 0.4)).toBe(true)
  }
})

test('9 switches on the lid cutout grid, encoder and XIAO where the case puts them', () => {
  const sw = board.components.filter(c => /^SW[1-9]$/.test(c.ref))
  expect(sw).toHaveLength(9)
  for (const s of sw) expect(s.side).toBe('top')
  // centres of the lid's Choc cutouts (key_grid): (grid_x0 + c*pitch_x, grid_y0 + r*pitch_y)
  const cutouts = [0, 1, 2].flatMap(r => [0, 1, 2].map(c => toBoard(grid_x0 + c * pitch_x, grid_y0 + r * pitch_y)))
  for (const cut of cutouts) expect(sw.filter(s => near(s.at, cut)), `switch at ${cut}`).toHaveLength(1)
  const xs = [...new Set(sw.map(s => s.at[0].toFixed(3)))].map(Number).sort((a, b) => a - b)
  const ys = [...new Set(sw.map(s => s.at[1].toFixed(3)))].map(Number).sort((a, b) => a - b)
  expect(xs[1] - xs[0]).toBeCloseTo(pitch_x, 3); expect(xs[2] - xs[1]).toBeCloseTo(pitch_x, 3)
  expect(ys[1] - ys[0]).toBeCloseTo(pitch_y, 3); expect(ys[2] - ys[1]).toBeCloseTo(pitch_y, 3)

  // encoder shaft (midway between its mounting lugs) under the lid's encoder hole
  const lugs = board.pads.filter(p => p.ref === 'SW10' && p.number === 'MP').map(p => p.at)
  expect(lugs).toHaveLength(2)
  expect(near(centroid(lugs), toBoard(enc_x, enc_y))).toBe(true)

  // XIAO: on the back, centred on the USB slot (xiao_bay_x + xiao_l/2), its 21 mm length ending at the rear edge
  const u1 = board.components.find(c => c.ref === 'U1')!
  expect(u1.side).toBe('bottom')
  const pins = board.pads.filter(p => p.ref === 'U1' && +p.number <= 14).map(p => p.at)
  expect(pins).toHaveLength(14)
  expect(near(centroid(pins), [toBoard(xiao_bay_x + xiao_l / 2, 0)[0], board.size[1] - xiao_l / 2])).toBe(true)
  expect(u1.power).toBeCloseTo(0.15, 6)
})
