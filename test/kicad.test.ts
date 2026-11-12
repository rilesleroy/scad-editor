import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test } from 'vitest'
import { parseBoard } from '../src/lang/kicad'

const demo = readFileSync(join(import.meta.dirname, 'fixtures/demo.kicad_pcb'), 'utf8')
const area = (pts: [number, number][]) => Math.abs(pts.reduce((s, a, i) => { const b = pts[(i + 1) % pts.length]; return s + a[0] * b[1] - b[0] * a[1] }, 0) / 2)

test('outline: segments and arcs chain into the board, a closed shape inside is a cutout', () => {
  const b = parseBoard(demo)
  expect(b.size[0]).toBeCloseTo(60, 3)
  expect(b.size[1]).toBeCloseTo(40, 3)
  expect(b.thickness).toBe(1.6)
  expect(b.outline.paths).toHaveLength(2)
  const loop = (i: number) => b.outline.paths[i].map(k => b.outline.points[k])
  expect(area(loop(0))).toBeCloseTo(2400 - (4 - Math.PI) * 9, 0) // rounded corners, r = 3
  expect(area(loop(1))).toBeCloseTo(40, 3) // 10 × 4 slot
  expect(b.warnings).toEqual([])
})

test('holes: mounting holes at the corners, Y flipped up, drills of oval pads by their narrow side', () => {
  const b = parseBoard(demo)
  const m3 = b.holes.filter(h => h.d > 3).map(h => h.at.map(v => +v.toFixed(3)))
  expect(m3.sort()).toEqual([[4, 36], [4, 4], [56, 36], [56, 4]].sort())
  expect(b.holes.filter(h => Math.abs(h.d - 0.6) < 1e-9)).toHaveLength(2)
})

test('components: placement, rotation, sides and heights', () => {
  const b = parseBoard(demo)
  const by = Object.fromEntries(b.components.map(c => [c.ref, c]))
  expect(Object.keys(by).sort()).toEqual(['C1', 'C2', 'D1', 'J1', 'J2', 'U1']) // mounting holes aren't parts
  expect(by.J1.bbox[0][0]).toBeLessThan(0) // the USB connector hangs over the left edge
  expect(by.U1.bbox[1][0] - by.U1.bbox[0][0]).toBeCloseTo(6.2 * Math.SQRT2, 3) // rotated 45°
  expect(by.U1.at.map(v => +v.toFixed(3))).toEqual([25, 20])
  expect(by.C2.height).toBe(7.7) // from CP_Elec_6.3x7.7
  expect(by.J2.height).toBe(8.5)
  expect(by.D1).toMatchObject({ side: 'bottom', height: 0.8 }) // its Height property
  // the header's courtyard sits right of and below its pin 1 in KiCad (Y down): up and right here
  expect(by.J2.bbox[0][0]).toBeCloseTo(48.2, 3)
  expect(by.J2.bbox[1][1]).toBeCloseTo(40 - 25 + 1.8, 3)
})

test('errors: not a board, or no outline', () => {
  expect(() => parseBoard('(kicad_sch)')).toThrow(/not a KiCad board/)
  expect(() => parseBoard('(kicad_pcb (general (thickness 1.6)))')).toThrow(/no outline/)
})

import { evaluate } from '../src/kernel/run'
import { kernel, run } from './util'
const lib = readFileSync(join(import.meta.dirname, '../lib/pcb.scad'), 'utf8')
const files = { 'demo.kicad_pcb': demo, 'lib/pcb.scad': lib }

test('models read boards through pcb_* and lib/pcb.scad', async () => {
  const r = await run(`use <lib/pcb.scad>
    part("board") pcb_board("demo.kicad_pcb");
    part("parts") pcb_components("demo.kicad_pcb", heights = [["J2", 11]]);
    echo(pcb_size("demo.kicad_pcb"), len(pcb_mount_holes("demo.kicad_pcb")), pcb_tallest("demo.kicad_pcb", heights = [["J2", 11]]));`, files)
  expect(r.diags.filter(d => d.severity === 'error')).toEqual([])
  expect(r.echo[0]).toMatch(/\[60, 40\], 4, 11/)
  const board = r.parts.find(p => p.name === 'board')!
  // 60 × 40 × 1.6 with rounded corners, minus the slot and the drilled holes
  expect(board.volume).toBeLessThan(2400 * 1.6)
  expect(board.volume).toBeGreaterThan((2392 - 40 - 4 * Math.PI * 1.6 ** 2) * 1.6 - 5)
  expect(board.bbox![1][2]).toBeCloseTo(1.6, 5)
  const parts = r.parts.find(p => p.name === 'parts')!
  expect(parts.bbox![0][2]).toBeCloseTo(-0.8, 3) // the LED under the board
  expect(parts.bbox![1][2]).toBeCloseTo(1.6 + 11, 3) // the header, with its height overridden
})

test('pcb_* errors name the board', async () => {
  const r = await run('echo(pcb_info("missing.kicad_pcb"));', files)
  expect(r.diags[0].message).toMatch(/can't find the board missing.kicad_pcb/)
})

test('the enclosure template builds around the board and its checks pass', async () => {
  const { enclosureSource } = await import('../src/ui/enclosure')
  const r = await evaluate(await kernel(), { 'boards/demo.kicad_pcb': demo, 'lib/pcb.scad': lib, 'boards/demo_enclosure.scad': enclosureSource('boards/demo.kicad_pcb') }, 'boards/demo_enclosure.scad')
  expect(r.diags.filter(d => d.severity === 'error')).toEqual([])
  expect(r.parts.map(p => p.name).sort()).toEqual(['case', 'lid'])
  const box = r.parts.find(p => p.name === 'case')!
  expect(box.bbox![1][0]).toBeCloseTo(60 + 2 * 1 + 2 * 2, 3)
  expect(box.bodies).toBe(1)
  expect(r.checks.every(c => c.pass)).toBe(true)
})

test('board parts are pcb_part(ref, watts) instances, so the editor can find them', async () => {
  const r = await run(`use <lib/pcb.scad>\n%pcb("demo.kicad_pcb");`, files)
  const labels: string[] = []
  const visit = (n: { label: string; children: any[] }) => { labels.push(n.label); n.children.forEach(visit) }
  visit(r.tree!)
  expect(labels.filter(l => l.startsWith('pcb_part(')).sort()).toContain('pcb_part("U1", 0)')
})

// --- full board contents: the sensor board (KiCad 8) of the shared demo circuit ---

import { parseWatts } from '../src/lang/kicad'
const sensor = parseBoard(readFileSync(join(import.meta.dirname, 'fixtures/sensor.kicad_pcb'), 'utf8'))
const r3 = (v: number[]) => v.map(x => +x.toFixed(3))
const pad = (ref: string, n: string, i = 0) => sensor.pads.filter(p => p.ref === ref && p.number === n)[i]

test('board: layers, nets and outline', () => {
  expect(sensor.copperLayers).toEqual(['F.Cu', 'B.Cu'])
  expect(sensor.nets).toEqual(['GND', '+5V', '+3V3', '/SDA', '/SCL', '/LED_A'])
  expect(sensor.size.map(v => +v.toFixed(6))).toEqual([50, 30])
  expect(sensor.rules).toEqual({}) // KiCad 8 keeps its rules in the .kicad_pro
  expect(sensor.warnings).toEqual([])
})

test('pads: absolute positions through footprint rotation and the bottom side', () => {
  expect(sensor.pads).toHaveLength(36)
  // U1 at 90°: its pins along the bottom, the tab (also pad 2) above
  expect(pad('U1', '1')).toMatchObject({ rot: 90, size: [2, 1.5], shape: 'roundrect', net: 'GND', pinName: 'GND', kind: 'smd', layers: ['F.Cu', 'F.Paste', 'F.Mask'] })
  expect(r3(pad('U1', '1').at)).toEqual([15.7, 13.85])
  expect(r3(pad('U1', '3').at)).toEqual([20.3, 13.85])
  expect(r3(pad('U1', '2', 1).at)).toEqual([18, 20.15])
  expect(pad('U1', '2', 1)).toMatchObject({ size: [2, 3.8], net: '+3V3', pinName: 'VO', roundness: 0.065789 })
  // U2 at 180°: pin 1 ends up top right
  expect(r3(pad('U2', '1').at)).toEqual([35.475, 13.095])
  expect(r3(pad('U2', '8').at)).toEqual([30.525, 13.095])
  expect(pad('U2', '1')).toMatchObject({ rot: 180, net: '/SDA', pinName: 'SDA' })
  expect(pad('U2', '3')).toMatchObject({ net: '', pinName: 'ALERT' })
  // D1 is stored mirrored on B.Cu
  expect(pad('D1', '2').at.map(v => +v.toFixed(4))).toEqual([37.7125, 9.5])
  expect(pad('D1', '2')).toMatchObject({ net: '/LED_A', pinName: 'A', layers: ['B.Cu', 'B.Paste', 'B.Mask'] })
  expect(pad('D1', '1').at.map(v => +v.toFixed(4))).toEqual([39.2875, 9.5])
  // through-hole pads: wildcards expanded, drills
  expect(pad('J1', '1')).toMatchObject({ kind: 'thru_hole', shape: 'roundrect', roundness: 0.208333, size: [1.2, 1.75], drill: { d: 0.75 }, net: '+5V', layers: ['F.Cu', 'B.Cu', 'F.Mask', 'B.Mask'] })
  expect(r3(pad('J2', '4').at)).toEqual([44, 18])
  expect(pad('J2', '4')).toMatchObject({ shape: 'oval', drill: { d: 1 }, net: '/SCL' })
  const hole = sensor.pads.find(p => p.ref === 'H3')!
  expect(hole).toMatchObject({ number: '', kind: 'np_thru_hole', shape: 'circle', net: '', drill: { d: 3.2 } })
  expect(r3(hole.at)).toEqual([4, 26])
})

test('tracks, arcs and vias', () => {
  expect(sensor.tracks).toHaveLength(38)
  const arcs = sensor.tracks.filter(t => t.mid)
  expect(arcs).toHaveLength(1)
  expect(arcs[0]).toMatchObject({ net: '+5V', width: 0.5, layer: 'F.Cu' })
  expect([r3(arcs[0].start), r3(arcs[0].mid!), r3(arcs[0].end)]).toEqual([[6, 10], [6.293, 9.293], [7, 9]])
  const bottom = sensor.tracks.filter(t => t.layer === 'B.Cu') // to the LED under the board
  expect(bottom).toHaveLength(1)
  expect(bottom[0]).toMatchObject({ width: 0.25, net: '/LED_A' })
  expect([...bottom[0].start, ...bottom[0].end].map(v => +v.toFixed(4))).toEqual([36.5, 9.5, 37.7125, 9.5])
  expect(sensor.vias).toHaveLength(7)
  expect(sensor.vias.every(v => v.size === 0.6 && v.drill === 0.3 && v.layers.join() === 'F.Cu,B.Cu')).toBe(true)
  expect(sensor.vias.filter(v => v.net === 'GND')).toHaveLength(6)
})

test('zones: the GND pour on B.Cu and its fill', () => {
  expect(sensor.zones).toHaveLength(1)
  const z = sensor.zones[0]
  expect(z).toMatchObject({ net: 'GND', layers: ['B.Cu'], keepout: false })
  expect(z.outline.map(r3)).toEqual([[1, 1], [49, 1], [49, 29], [1, 29]])
  expect(z.filled).toHaveLength(1)
  expect(z.filled[0].layer).toBe('B.Cu')
  expect(z.filled[0].points).toHaveLength(28)
})

test('graphics and texts', () => {
  const edge = sensor.graphics.filter(g => g.layer === 'Edge.Cuts')
  expect(edge).toHaveLength(8)
  expect(edge.every(g => g.width === 0.05 && !g.closed && g.ref === undefined)).toBe(true)
  const crt = sensor.graphics.find(g => g.ref === 'U1' && g.layer === 'F.CrtYd')!
  expect(crt.closed).toBe(true)
  // the SOT-223 courtyard, turned 90°: 7.2 wide, 8.8 tall
  const xs = crt.points.map(p => p[0]), ys = crt.points.map(p => p[1])
  expect(r3([Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)])).toEqual([14.4, 21.6, 12.6, 21.4])
  expect(sensor.graphics.find(g => g.ref === 'U2' && g.layer === 'F.SilkS' && g.closed)).toMatchObject({ fill: true, width: 0.12 })
  expect(sensor.graphics.filter(g => g.ref === 'D1').every(g => g.layer.startsWith('B.'))).toBe(true)

  const t = (text: string, ref?: string) => sensor.texts.filter(x => x.text === text && x.ref === ref)
  expect(t('SENSOR v1')).toHaveLength(1)
  expect(t('SENSOR v1')[0]).toMatchObject({ layer: 'F.SilkS', size: 1.2, rot: 0, mirrored: false })
  expect(r3(t('SENSOR v1')[0].at)).toEqual([28, 27])
  // a bottom part's reference: mirrored, on B.SilkS, its position flipped like its pads
  const d1 = t('D1', 'D1').find(x => x.layer === 'B.SilkS')!
  expect(d1).toMatchObject({ mirrored: true, rot: 180, size: 1 })
  expect(r3(d1.at)).toEqual([38.5, 10.93])
  expect(t('U2', 'U2').map(x => x.layer).sort()).toEqual(['F.Fab', 'F.SilkS']) // ${REFERENCE} on the fab layer
  expect(sensor.texts.some(x => x.text.includes('Package_SO') || x.text === '0.6W')).toBe(false) // hidden fields
})

test('component power from its field, with units', () => {
  const by = Object.fromEntries(sensor.components.map(c => [c.ref, c]))
  expect(by.U1.power).toBe(0.6)
  expect(by.U1.fields.Power).toBe('0.6W')
  expect(by.R1.power).toBeUndefined()
  expect(by.D1.side).toBe('bottom')
  for (const [s, w] of [['0.6', 0.6], ['0.6W', 0.6], ['600mW', 0.6], ['600 mW', 0.6], ['1.2 W', 1.2], ['1/4W', 0.25], ['0,25 W', 0.25], ['250uW', 0.00025], ['2 W max', 2]] as const) expect(parseWatts(s)).toBeCloseTo(w, 9)
  for (const s of ['', 'abc', '600m', '-1 W', '2 A', '1MW']) expect(parseWatts(s)).toBeUndefined()
})

test('KiCad 9+: nets by name, renumbered inner layers, wildcards, drill offsets and slots, arcs in pts, rule areas', () => {
  const b = parseBoard(`(kicad_pcb (version 20250114) (generator "pcbnew")
    (layers (0 "F.Cu" signal) (2 "B.Cu" signal) (4 "In1.Cu" signal) (6 "In2.Cu" signal) (25 "Edge.Cuts" user))
    (gr_rect (start 0 0) (end 20 10) (stroke (width 0.05) (type default)) (fill no) (layer "Edge.Cuts"))
    (footprint "X:Y" (layer "F.Cu") (at 10 5 90)
      (property "Reference" "J9" (at 0 0 90) (layer "F.SilkS") (hide yes))
      (property "Power" "250 mW" (at 0 0 0) (layer "F.Fab") (hide yes))
      (pad "1" thru_hole oval (at 1 0 90) (size 1.2 2.4) (drill oval 0.6 1.8 (offset 0.3 0)) (layers "*.Cu" "*.Mask") (net "GND")))
    (segment (start 2 2) (end 8 2) (width 0.2) (layer "In1.Cu") (net "GND"))
    (via (at 8 2) (size 0.6) (drill 0.3) (layers "F.Cu" "B.Cu") (net "GND"))
    (zone (net "GND") (layers "F.Cu" "In2.Cu")
      (polygon (pts (xy 1 1) (arc (start 5 1) (mid 7 3) (end 9 1)) (xy 9 9) (xy 1 9)))
      (filled_polygon (layer "In2.Cu") (pts (xy 1 1) (xy 9 1) (xy 9 9))))
    (zone (net 0) (net_name "") (layers "F&B.Cu") (keepout (tracks not_allowed) (vias not_allowed)) (polygon (pts (xy 12 1) (xy 18 1) (xy 18 9)))))`)
  expect(b.copperLayers).toEqual(['F.Cu', 'In1.Cu', 'In2.Cu', 'B.Cu'])
  expect(b.nets).toEqual(['GND'])
  const p = b.pads[0]
  expect(p).toMatchObject({ ref: 'J9', net: 'GND', rot: 90, layers: ['F.Cu', 'In1.Cu', 'In2.Cu', 'B.Cu', 'F.Mask', 'B.Mask'] })
  // the hole sits at the pad's (at); the copper is offset 0.3 along the pad's turned x axis
  expect(r3(p.drill!.at!)).toEqual([10, 6])
  expect(r3(p.at)).toEqual([10, 6.3])
  expect(p.drill).toMatchObject({ d: 0.6, slot: [0.6, 1.8] })
  expect(b.tracks[0]).toMatchObject({ layer: 'In1.Cu', net: 'GND' })
  expect(b.vias[0]).toMatchObject({ net: 'GND', layers: ['F.Cu', 'B.Cu'] })
  const [pour, area] = b.zones
  expect(pour).toMatchObject({ net: 'GND', layers: ['F.Cu', 'In2.Cu'], keepout: false })
  expect(pour.filled[0].layer).toBe('In2.Cu')
  // the arc is flattened onto its circle: centre (7, 1) in KiCad, (7, 9) here, r = 2
  const onArc = pour.outline.filter(q => q[0] > 5.01 && q[0] < 8.99)
  expect(onArc.length).toBeGreaterThan(3)
  for (const q of onArc) expect(Math.hypot(q[0] - 7, q[1] - 9)).toBeCloseTo(2, 6)
  expect(area).toMatchObject({ net: '', layers: ['F.Cu', 'B.Cu'], keepout: true })
  expect(b.components[0].power).toBe(0.25)
  expect(b.texts).toEqual([])
})

test('KiCad 5: numbered nets on tracks, rules from setup and net classes, hidden fp_text', () => {
  const b = parseBoard(`(kicad_pcb (version 20171130) (host pcbnew 5.1.9)
    (general (thickness 1.6))
    (layers (0 F.Cu signal) (31 B.Cu signal) (44 Edge.Cuts user))
    (setup (last_trace_width 0.25) (trace_clearance 0.2) (zone_clearance 0.508) (trace_min 0.15) (via_size 0.8) (via_drill 0.4) (via_min_size 0.45) (via_min_drill 0.25))
    (net 0 "") (net 1 GND)
    (net_class Default "This is the default net class." (clearance 0.18) (trace_width 0.25) (add_net GND))
    (gr_line (start 0 0) (end 10 0) (layer Edge.Cuts) (width 0.05))
    (gr_line (start 10 0) (end 10 10) (layer Edge.Cuts) (width 0.05))
    (gr_line (start 10 10) (end 0 10) (layer Edge.Cuts) (width 0.05))
    (gr_line (start 0 10) (end 0 0) (layer Edge.Cuts) (width 0.05))
    (module R_0603 (layer F.Cu) (at 5 5)
      (fp_text reference R1 (at 0 -1.4) (layer F.SilkS) (effects (font (size 1 1) (thickness 0.15))))
      (fp_text value 1k (at 0 1.4) (layer F.Fab) hide (effects (font (size 1 1) (thickness 0.15))))
      (pad 1 smd roundrect (at -0.8 0) (size 0.8 0.95) (layers F.Cu F.Paste F.Mask) (roundrect_rratio 0.25) (net 1 GND)))
    (segment (start 1 1) (end 4 1) (width 0.25) (layer F.Cu) (net 1)))`)
  expect(b.rules).toEqual({ minTrack: 0.15, minClearance: 0.18, minVia: 0.45, minDrill: 0.25 })
  expect(b.tracks[0]).toMatchObject({ net: 'GND', width: 0.25, start: [1, 9], end: [4, 9] })
  expect(b.pads[0]).toMatchObject({ ref: 'R1', number: '1', net: 'GND', at: [4.2, 5], roundness: 0.25 })
  expect(b.texts.map(t => t.text)).toEqual(['R1'])
  expect(b.graphics.every(g => g.width === 0.05)).toBe(true)
})

// --- regressions ---

import { read } from '../src/lang/kicad'
import { connectivity, drc } from '../src/electronics/checks'
const pcb = (body: string) => parseBoard(`(kicad_pcb (version 20240108) (layers (0 "F.Cu" signal) (31 "B.Cu" signal) (44 "Edge.Cuts" user)) ${body})`)
const edge = (s: string) => `(${s} (stroke (width 0.05) (type default)) (layer "Edge.Cuts"))`

test('an Edge.Cuts bézier closes the outline and is drawn', () => {
  const b = pcb([
    'gr_line (start 0 40) (end 0 0)', 'gr_line (start 0 0) (end 40 0)', 'gr_line (start 40 0) (end 40 30)',
    'gr_curve (pts (xy 40 30) (xy 40 40) (xy 30 40) (xy 0 40))',
  ].map(edge).join(' '))
  expect(b.size.map(v => +v.toFixed(6))).toEqual([40, 40])
  expect(b.warnings).toEqual([])
  expect(b.graphics).toHaveLength(4)
})

test('a custom pad is the box of its anchor and primitives', () => {
  const b = pcb(`${edge('gr_rect (start 0 0) (end 30 30)')}
    (footprint "X:NetTie" (layer "F.Cu") (at 10 10)
      (property "Reference" "U1" (at 0 0 0) (layer "F.SilkS"))
      (pad "1" smd custom (at 0 0) (size 0.5 0.5) (layers "F.Cu") (net "A") (options (clearance outline) (anchor circle))
        (primitives (gr_poly (pts (xy -1.5 -1.5) (xy 1.5 -1.5) (xy 1.5 1.5) (xy -1.5 1.5)) (width 0) (fill yes))))
      (pad "2" smd custom (at 0 0) (size 0.5 0.5) (layers "F.Cu") (net "B") (options (anchor rect))
        (primitives (gr_rect (start 4 0) (end 6 1) (width 0.2)))))
    (segment (start 11.2 10) (end 15 10) (width 0.25) (layer "F.Cu") (net "A"))`)
  const [p1, p2] = b.pads
  expect(p1).toMatchObject({ shape: 'custom', size: [3, 3] })
  expect(r3(p1.at)).toEqual([10, 20])
  // anchor ±0.25 plus a rect 4..6 × 0..1 grown by its half width: x −0.25..6.1, y −0.25..1.1 (Y-down)
  expect(r3(p2.size)).toEqual([6.35, 1.35])
  expect(r3(p2.at)).toEqual([12.925, 19.575])
  expect(connectivity(b).islands.A).toBe(1)
})

test('a zone keeps its later polygons as cutouts', () => {
  const b = pcb(`${edge('gr_rect (start 0 0) (end 50 50)')}
    (zone (net "GND") (layers "F.Cu") (polygon (pts (xy 1 1) (xy 49 1) (xy 49 49) (xy 1 49))) (polygon (pts (xy 20 20) (xy 30 20) (xy 30 30) (xy 20 30))))`)
  expect(b.zones[0].outline).toHaveLength(4)
  expect(b.zones[0].holes!.map(h => h.map(r3))).toEqual([[[20, 30], [30, 30], [30, 20], [20, 20]]])
})

test('quoted strings decode KiCad escapes', () => {
  expect(read('(t "a\\nb" "c\\td" "q\\"x" "b\\\\s" "k\\eep")')[0].slice(1)).toEqual(['a\nb', 'c\td', 'q"x', 'b\\s', 'k\\eep'])
})

test('a round board edge is flattened finely enough for edge clearance', () => {
  // via copper 0.5 mm inside a R = 50 circle, midway between where 32 chords would put vertices
  const t = Math.PI / 32, r = 50 - 0.5 - 0.3
  const b = pcb(`${edge('gr_circle (center 50 50) (end 100 50)')}
    (via (at ${50 + r * Math.cos(t)} ${50 + r * Math.sin(t)}) (size 0.6) (drill 0.3) (layers "F.Cu" "B.Cu") (net "GND"))`)
  expect(drc(b).filter(v => v.rule === 'edge')).toEqual([])
  expect(b.outline.points.length).toBeLessThanOrEqual(512)
})

test('footprint dnp and exclude_from_bom attributes', () => {
  const b = pcb(`${edge('gr_rect (start 0 0) (end 30 30)')}
    (footprint "R:R_0603" (layer "F.Cu") (at 10 10) (attr smd dnp exclude_from_bom)
      (property "Reference" "R1" (at 0 0 0) (layer "F.SilkS")) (pad "1" smd rect (at 0 0) (size 1 1) (layers "F.Cu")))
    (footprint "R:R_0603" (layer "F.Cu") (at 20 10) (attr smd)
      (property "Reference" "R2" (at 0 0 0) (layer "F.SilkS")) (pad "1" smd rect (at 0 0) (size 1 1) (layers "F.Cu")))`)
  expect(b.components.map(c => [c.ref, c.dnp, c.inBom])).toEqual([['R1', true, false], ['R2', false, true]])
})

test('pad and via flags the checks use: castellated, rect_delta, remove_unused_layers', () => {
  const b = parseBoard(`(kicad_pcb (general (thickness 1.6))
    (layers (0 "F.Cu" signal) (31 "B.Cu" signal))
    (gr_rect (start 0 0) (end 20 10) (layer "Edge.Cuts"))
    (footprint "M" (layer "F.Cu") (at 10 5) (property "Reference" "U1")
      (pad "1" thru_hole circle (at 0 0) (size 1.6 1.6) (drill 0.8) (layers "*.Cu") (remove_unused_layers) (keep_end_layers) (property pad_prop_castellated))
      (pad "2" smd trapezoid (at 3 0) (size 1 2) (rect_delta 0 0.4) (layers "F.Cu"))
      (pad "3" thru_hole circle (at 6 0) (size 1.6 1.6) (drill 0.8) (layers "*.Cu") (remove_unused_layers no)))
    (via (at 2 2) (size 0.6) (drill 0.3) (layers "F.Cu" "B.Cu") (remove_unused_layers yes) (net 0)))`)
  const [p1, p2, p3] = b.pads
  expect(p1).toMatchObject({ castellated: true, removeUnused: true, keepEnds: true })
  expect(p2.delta).toEqual([0, 0.4])
  expect(p3.removeUnused).toBeUndefined()
  expect(b.vias[0].removeUnused).toBe(true)
})

test('a board-scale point list (130k points) does not hit the call-argument limit', () => {
  // Math.min(...pts) / push(...pts) throw a RangeError from ~125k arguments on
  const ring = (r: number, n: number, cx = 0, cy = 0) => Array.from({ length: n }, (_, i) => {
    const a = (2 * Math.PI * i) / n
    return `(xy ${(cx + r * Math.cos(a)).toFixed(4)} ${(cy + r * Math.sin(a)).toFixed(4)})`
  }).join(' ')
  const n = 130_000
  const b = parseBoard(`(kicad_pcb (version 20211014) (generator pcbnew)
    (general (thickness 1.6))
    (layers (0 "F.Cu" signal) (31 "B.Cu" signal))
    (net 0 "")
    (gr_poly (pts ${ring(50, n)}) (stroke (width 0) (type solid)) (layer "Edge.Cuts"))
    (footprint "Big:Yard" (layer "F.Cu") (at 0 0) (property "Reference" "U9")
      (fp_poly (pts ${ring(5, n, 20, 20)}) (stroke (width 0) (type solid)) (layer "F.CrtYd")))`)
  expect(b.outline.points).toHaveLength(n) // the outline, spliced one point at a time
  expect(b.size[0]).toBeCloseTo(100, 2)
  expect(b.size[1]).toBeCloseTo(100, 2)
  const u9 = b.components.find(c => c.ref === 'U9')!
  expect(u9.size[0]).toBeCloseTo(10, 2) // the courtyard's own box
  expect(u9.size[1]).toBeCloseTo(10, 2)
})
