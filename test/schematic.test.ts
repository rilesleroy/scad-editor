import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { erc, netlist, parseSchematic, type SchLabel, type SchWire, type Schematic } from '../src/electronics/schematic'
import type { Vec2 } from '../src/lang/kicad'

const sensor = readFileSync(join(import.meta.dirname, 'fixtures/sensor.kicad_sch'), 'utf8')
const sym = (s: ReturnType<typeof parseSchematic>, ref: string) => s.symbols.find(x => x.ref === ref)!
const pinAt = (s: ReturnType<typeof parseSchematic>, ref: string, n: string) => sym(s, ref).pins.find(p => p.number === n)!.at
/** net name → sorted "REF.PIN" list, nets with two or more pins only */
const nets = (text: string) => Object.fromEntries(netlist(parseSchematic(text)).filter(n => n.pins.length > 1).map(n => [n.name, n.pins.map(p => `${p.ref}.${p.pin}`).sort()]))
const issues = (text: string) => erc(parseSchematic(text)).map(i => `${i.severity}: ${i.message}`)

test('symbols: references, values, footprints, flags', () => {
  const s = parseSchematic(sensor)
  expect(s.title).toBe('Sensor demo')
  expect(s.paper).toEqual([297, 210])
  expect(s.warnings).toEqual([])
  const parts = s.symbols.filter(x => !x.power)
  expect(parts.map(x => x.ref).sort()).toEqual(['C1', 'C2', 'C3', 'D1', 'H1', 'H2', 'H3', 'H4', 'J1', 'J2', 'R1', 'R2', 'R3', 'U1', 'U2'])
  expect(s.symbols.filter(x => x.power)).toHaveLength(18) // 16 #PWR + 2 #FLG
  expect(sym(s, 'U1')).toMatchObject({ value: 'AMS1117-3.3', footprint: 'Package_TO_SOT_SMD:SOT-223-3_TabPin2', libId: 'Regulator_Linear:AMS1117-3.3', inBom: true })
  expect(sym(s, 'U1').fields.Power).toBe('0.6W')
  expect(sym(s, 'C3')).toMatchObject({ value: '100nF', footprint: 'Capacitor_SMD:C_0402_1005Metric', mirror: 'x' })
  expect(sym(s, 'J1').footprint).toBe('Connector_JST:JST_PH_B2B-PH-K_1x02_P2.00mm_Vertical')
  expect(sym(s, 'D1').footprint).toBe('LED_SMD:LED_0603_1608Metric')
  expect(sym(s, 'H1')).toMatchObject({ footprint: 'MountingHole:MountingHole_3.2mm_M3', inBom: false, pins: [] })
  expect(sym(s, 'U2').pins.map(p => p.name)).toEqual(['SDA', 'SCL', 'ALERT', 'GND', 'ADD0', 'NC', 'NC', 'VCC'])
  expect(s.symbols.find(x => x.libId === 'power:GND')!.pins[0]).toMatchObject({ type: 'power_in', hidden: true })
  expect(s.labels.map(l => l.text).sort()).toEqual(['LED_A', 'SCL', 'SCL', 'SCL', 'SDA', 'SDA', 'SDA'])
  expect(s.junctions).toHaveLength(5)
  expect(s.noConnects).toHaveLength(3)
})

test('placement: lib Y-up to sheet Y-down, rotation counter-clockwise, mirror after rotation', () => {
  const s = parseSchematic(sensor)
  expect(pinAt(s, 'R1', '1')).toEqual([130.81, 76.2]) // rot 90: pin 1 (top) turns to the left
  expect(pinAt(s, 'R1', '2')).toEqual([138.43, 76.2])
  expect(pinAt(s, 'R2', '1')).toEqual([149.86, 90.17]) // rot 270 + mirror x: pin 1 on the right
  expect(pinAt(s, 'C3', '1')).toEqual([111.76, 85.09]) // mirror x: pin 1 at the bottom
  expect(pinAt(s, 'J1', '1')).toEqual([55.88, 76.2]) // mirror y: pins face right
  expect(pinAt(s, 'D1', '2')).toEqual([143.51, 76.2]) // rot 180: anode on the left
  expect(pinAt(s, 'U2', '8')).toEqual([185.42, 97.79])
  // graphics are on the sheet too: R1's body turned horizontal, the pin drawn from its end to the body
  const r1 = sym(s, 'R1').graphics
  expect(r1.find(g => g.kind === 'rect')!.points).toEqual([[137.16, 77.216], [132.08, 75.184]])
  expect(r1.find(g => g.kind === 'pin')!.points).toEqual([[130.81, 76.2], [132.08, 76.2]])
  // visible fields at their own sheet positions; hidden ones (Footprint) and power refs left out
  expect(sym(s, 'U2').graphics.filter(g => g.kind === 'text').map(g => g.text)).toEqual(['U2', 'SENSOR'])
  expect(s.symbols.find(x => x.libId === 'power:+5V')!.graphics.filter(g => g.kind === 'text').map(g => g.text)).toEqual(['+5V'])
})

test('netlist: the demo circuit', () => {
  expect(nets(sensor)).toEqual({
    'GND': ['C1.2', 'C2.2', 'C3.1', 'D1.1', 'J1.2', 'J2.2', 'U1.1', 'U2.4', 'U2.5'],
    '+5V': ['C1.1', 'J1.1', 'U1.3'],
    '+3V3': ['C2.1', 'C3.2', 'J2.1', 'R1.1', 'R2.1', 'R3.1', 'U1.2', 'U2.8'],
    '/SDA': ['J2.3', 'R2.2', 'U2.1'],
    '/SCL': ['J2.4', 'R3.2', 'U2.2'],
    '/LED_A': ['D1.2', 'R1.2'],
  })
  const all = netlist(parseSchematic(sensor))
  // KiCad 7+ names lone pins by pin name, keeping the number when unconnected
  expect(all.filter(n => n.pins.length === 1).map(n => n.name)).toEqual(['unconnected-(U2-ALERT-Pad3)', 'unconnected-(U2-NC-Pad6)', 'unconnected-(U2-NC-Pad7)'])
  const v6 = netlist(parseSchematic(sensor.replace('(version 20231120)', '(version 20211123)')))
  expect(v6.filter(n => n.pins.length === 1).map(n => n.name)).toEqual(['unconnected-(U2-Pad3)', 'unconnected-(U2-Pad6)', 'unconnected-(U2-Pad7)'])
  expect(all.find(n => n.name === '+3V3')!.pins.find(p => p.ref === 'U1')).toEqual({ ref: 'U1', pin: '2', name: 'VO', type: 'power_out' })
  expect(all.find(n => n.name === '/LED_A')!.wires).toHaveLength(1)
})

test('the wire-segment grid finds points on a wire\'s middle, sheet-long wires included', () => {
  // 300 one-millimetre wires make the grid's cell 1 mm, so the wire across the sheet is a "large"
  // segment: it is tested against every point instead of filling the 58 000 cells it spans
  const wires: Schematic['wires'] = Array.from({ length: 300 }, (_, i): SchWire => ({ points: [[5, 5 + i * 0.1], [6, 5 + i * 0.1]], bus: false }))
  wires.push({ points: [[0, 0], [290, 200]], bus: false }) // index 300
  const label = (text: string, at: Vec2): SchLabel => ({ text, at, rot: 0, kind: 'local', size: 1.27 })
  const s: Schematic = {
    version: 20231120, title: '', paper: [297, 210], symbols: [], wires, busEntries: [], junctions: [], noConnects: [],
    // C is halfway along a normal wire (its cell), A halfway along the long one (the large list)
    labels: [label('A', [145, 100]), label('B', [290, 200]), label('C', [5.5, 5]), label('D', [6, 5])],
    texts: [], sheets: [], warnings: [],
  }
  const all = netlist(s)
  expect(all).toHaveLength(2)
  const byWire = (i: number) => all.find(n => n.wires.includes(i))!
  expect(byWire(0).points).toEqual(expect.arrayContaining([[5.5, 5], [6, 5]]))
  expect(byWire(300).points).toEqual(expect.arrayContaining([[145, 100], [290, 200]]))
  expect(byWire(300).wires).toEqual([300])
})

test('netlist: unnamed nets take KiCad\'s driver name; crossing wires join only at a junction', () => {
  const unnamed = sensor.replace(/\(label "LED_A"[^\n]*\n/, '')
  expect(nets(unnamed)['Net-(D1-A)']).toEqual(['D1.2', 'R1.2']) // a named pin beats R1's "-Pad2"
  expect(nets(unnamed.replace('(version 20231120)', '(version 20211123)'))['Net-(D1-Pad2)']).toEqual(['D1.2', 'R1.2']) // KiCad 6
  const cross = '(wire (pts (xy 76.2 73.66) (xy 76.2 78.74)) (stroke (width 0) (type default)) (uuid "00000000-0000-0000-0000-000000000001"))\n'
  const plus5 = (t: string) => netlist(parseSchematic(t)).find(n => n.name === '+5V')!.wires.length
  const crossed = sensor.replace('(text ', cross + '(text ')
  expect(plus5(crossed)).toBe(plus5(sensor))
  expect(plus5(crossed.replace('(text ', '(junction (at 76.2 76.2) (diameter 0) (color 0 0 0 0))\n(text '))).toBe(plus5(sensor) + 1)
  expect(issues(crossed).filter(i => i === 'warning: wire end is not connected')).toHaveLength(2)
})

test('erc: the fixture is clean', () => {
  expect(erc(parseSchematic(sensor))).toEqual([])
})

test('erc: broken variants', () => {
  // ALERT left floating without its no-connect flag
  expect(issues(sensor.replace(/\(no_connect \(at 165\.1 102\.87\)[^\n]*\n/, ''))).toEqual(['error: U2 pin 3 (ALERT) is not connected'])
  // no PWR_FLAG on GND: the regulator and the sensor's ground inputs have no source (and its wire now dangles)
  const noFlag = sensor.replace(/\(symbol \(lib_id "power:PWR_FLAG"\) \(at 60\.96 78\.74 180\)[\s\S]*?\(unit 1\)\)\)\)\)/, '')
  expect(issues(noFlag)).toEqual(['error: power input not driven on GND: add a power output or a PWR_FLAG', 'warning: wire end is not connected'])
  // the KiCad 7+ instance reference wins over the stale property
  expect(issues(sensor.replace('(reference "R3")', '(reference "R2")'))).toEqual(['error: duplicate reference R2'])
  // a no-connect flag on a wired pin, a lone label, a second output on +3V3
  expect(issues(sensor.replace('(text ', '(no_connect (at 165.1 97.79))\n(text '))).toEqual(['warning: no-connect flag on U2 pin 1 (SDA), which is connected'])
  expect(issues(sensor.replace('(text ', '(label "LONELY" (at 220 50 0))\n(text '))).toEqual(['warning: label LONELY connects to nothing else'])
  const twoOut = sensor.replace('(pin bidirectional line', '(pin output line').replace('(pin output line (at -10.16 -1.27 0)', '(pin output line (at -10.16 3.81 0)')
  const err = erc(parseSchematic(twoOut))
  expect(err.find(i => i.message.includes('outputs driving'))).toMatchObject({ severity: 'error', net: '/SDA', at: [165.1, 97.79] })
})

// a sheet with the fixture's library and the given items
const lib = sensor.slice(sensor.indexOf('  (lib_symbols'), sensor.indexOf('  (junction'))
const sheet = (body: string, version = 20231120) => `(kicad_sch (version ${version})\n${lib}${body})`
const part = (id: string, ref: string, x: number, y: number, extra = '') =>
  `(symbol (lib_id "${id}") (at ${x} ${y} 0) (unit 1) ${extra} (uuid "u-${ref}") (property "Reference" "${ref}" (at ${x} ${y} 0)) (property "Value" "v" (at ${x} ${y} 0)))\n`
const wire = (a: [number, number], b: [number, number]) => `(wire (pts (xy ${a[0]} ${a[1]}) (xy ${b[0]} ${b[1]})))\n`
const named = (body: string) => netlist(parseSchematic(sheet(body))).filter(n => n.pins.length > 1).map(n => n.name)

test('netlist: equal drivers pick KiCad\'s name: plain string order, names without -Pad first', () => {
  // R pin 2 sits 3.81 below the part; C pin 1 3.81 above; LED pin 1 (K) 3.81 left
  expect(named(part('Device:R', 'R9', 100, 100) + part('Device:R', 'R10', 110, 100) + wire([100, 103.81], [110, 103.81]))).toEqual(['Net-(R10-Pad2)'])
  const labels = '(label "adc_in" (at 102 103.81 0))\n(label "Vout" (at 105 103.81 0))\n'
  expect(named(part('Device:R', 'R9', 100, 100) + part('Device:R', 'R10', 110, 100) + wire([100, 103.81], [110, 103.81]) + labels)).toEqual(['/Vout'])
  expect(named(part('Device:C', 'C1', 120, 103.81) + part('Device:LED', 'D1', 130, 100) + wire([120, 100], [126.19, 100]))).toEqual(['Net-(D1-K)'])
  // unannotated parts go by uuid, so two of them can't share a name
  const unannotated = part('Device:R', 'R?', 100, 100) + part('Device:R', 'R?', 110, 100)
  expect(netlist(parseSchematic(sheet(unannotated.replace('u-R?', 'u-a')))).map(n => n.name).sort()).toEqual(['unconnected-(u-R?-Pad1)', 'unconnected-(u-R?-Pad2)', 'unconnected-(u-a-Pad1)', 'unconnected-(u-a-Pad2)'])
})

test('netlist: a local and a hierarchical label of the same text are one net', () => {
  const hier = sensor.replace('(label "SDA" (at 160.02 97.79 180)', '(hierarchical_label "SDA" (at 160.02 97.79 180)')
  expect(parseSchematic(hier).labels.filter(l => l.kind === 'hierarchical')).toHaveLength(1)
  expect(nets(hier)['/SDA']).toEqual(['J2.3', 'R2.2', 'U2.1'])
  expect(issues(hier)).toEqual([])
})

test('netlist: KiCad 6/7 power symbols name their net by pin name, KiCad 8 by value', () => {
  const agnd = sensor.replace(/(\(property "Reference" "#PWR009"[\s\S]*?\(property "Value" )"GND"/, '$1"AGND"')
  expect(agnd).not.toBe(sensor)
  const v7 = agnd.replace('(version 20231120)', '(version 20230121)')
  expect(netlist(parseSchematic(v7)).some(n => n.name.startsWith('AGND'))).toBe(false)
  expect(nets(v7)).toEqual(nets(sensor))
  expect(netlist(parseSchematic(agnd)).some(n => n.name === 'AGND')).toBe(true)
})

test('erc: wires into a bus entry and bus labels are not dangling', () => {
  const bus = '(bus (pts (xy 230 100) (xy 230 130)))\n(bus_entry (at 227.46 110) (size 2.54 2.54))\n' + wire([130.81, 76.2], [227.46, 110]) + '(label "D[0..7]" (at 230 105 0))\n'
  const s = parseSchematic(sensor.replace('(text ', bus + '(text '))
  expect(s.busEntries).toEqual([[[227.46, 110], [230, 112.54]]])
  expect(erc(s)).toEqual([])
})

test('symbols: the placed body style (De Morgan) picks its graphics and pins', () => {
  const inv = '(symbol "x:INV" (symbol "INV_0_0" (polyline (pts (xy 0 0) (xy 1 0)))) (symbol "INV_1_1" (rectangle (start -1 -1) (end 1 1)) (pin input line (at -3 0 0) (length 1) (name "A") (number "1")))'
    + ' (symbol "INV_1_2" (circle (center 0 0) (radius 1)) (pin input line (at -5 2 0) (length 1) (name "A") (number "1"))))'
  for (const style of ['', '(convert 2)', '(body_style 2)']) {
    const s = parseSchematic(`(kicad_sch (version 20231120) (lib_symbols ${inv}) (symbol (lib_id "x:INV") (at 10 10 0) (unit 1) ${style} (property "Reference" "U1" (at 0 0 0))))`)
    const kinds = s.symbols[0].graphics.map(g => g.kind)
    expect(kinds.includes('circle')).toBe(!!style)
    expect(kinds.includes('rect')).toBe(!style)
    expect(kinds).toContain('polyline') // style 0: every body
    expect(s.symbols[0].pins.map(p => p.at)).toEqual([style ? [5, 8] : [7, 10]])
  }
})

test('fields: KiCad\'s justify composed with the symbol\'s rotation and mirror; pin label flags; label size', () => {
  const s = parseSchematic(sensor)
  const field = (ref: string, text: string) => { const g = sym(s, ref).graphics.find(g => g.kind === 'text' && g.text === text)!; return [g.anchor, g.vAnchor, g.vertical] }
  expect(field('U1', 'AMS1117-3.3')).toEqual(['start', 'middle', false]) // (justify left), rot 0
  expect(field('R1', 'R1')).toEqual(['start', 'middle', true]) // rot 90 turns an angle-0 field upright
  expect(field('J1', 'J1')).toEqual(['end', 'middle', false]) // mirror y runs a left-justified field leftwards
  expect(field('D1', 'D1')[1]).toBe('middle')
  const turned = parseSchematic(sensor.replace('(property "Reference" "R1" (at 137.16 74.93 0) (effects (font (size 1.27 1.27)) (justify left)))',
    '(property "Reference" "R1" (at 137.16 74.93 90) (effects (font (size 1.27 1.27)) (justify left bottom)))'))
  expect(sym(turned, 'R1').graphics.find(g => g.text === 'R1')).toMatchObject({ anchor: 'end', vAnchor: 'top', vertical: false }) // 90 + 90: both justifications flip
  expect([sym(s, 'D1').pinNumbers, sym(s, 'D1').pinNames]).toEqual([false, false])
  expect([sym(s, 'J1').pinNumbers, sym(s, 'J1').pinNames]).toEqual([true, false])
  expect([sym(s, 'U2').pinNumbers, sym(s, 'U2').pinNames]).toEqual([true, true])
  expect(s.labels[0].size).toBe(1.27)
})
