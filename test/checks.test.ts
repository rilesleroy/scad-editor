import { expect, test } from 'vitest'
import { bom, bomCsv, connectivity, drc, traceCapacity, type Violation } from '../src/electronics/checks'
import type { Board, Pad, Track, Vec2, Via } from '../src/lang/kicad'

// boards built by hand: a 50 × 40 mm rectangle, 2 layers, nothing on it
const board = (o: Partial<Board> = {}): Board => ({
  size: [50, 40], thickness: 1.6, origin: [0, 0], outline: { points: [[0, 0], [50, 0], [50, 40], [0, 40]], paths: [[0, 1, 2, 3]] },
  holes: [], components: [], copperLayers: ['F.Cu', 'B.Cu'], nets: [], pads: [], tracks: [], vias: [], zones: [], graphics: [], texts: [], rules: {}, warnings: [], ...o,
})
const pad = (o: Partial<Pad>): Pad => ({ ref: 'R1', number: '1', pinName: '', at: [10, 10], rot: 0, size: [1, 1], shape: 'rect', layers: ['F.Cu', 'F.Paste', 'F.Mask'], net: '', kind: 'smd', ...o })
const tht = (o: Partial<Pad>): Pad => pad({ kind: 'thru_hole', shape: 'circle', size: [1.7, 1.7], drill: { d: 1 }, layers: ['*.Cu', '*.Mask'], ...o })
const track = (start: Vec2, end: Vec2, net: string, o: Partial<Track> = {}): Track => ({ start, end, width: 0.25, layer: 'F.Cu', net, ...o })
const via = (at: Vec2, net: string, o: Partial<Via> = {}): Via => ({ at, size: 0.6, drill: 0.3, layers: ['F.Cu', 'B.Cu'], net, ...o })
const only = (vs: Violation[], rule: Violation['rule']) => vs.filter(v => v.rule === rule)
const seg = (r: { from: Vec2; to: Vec2 }) => [r.from, r.to].map(p => p.map(v => +v.toFixed(3))).sort()

test('track width', () => {
  const vs = drc(board({ tracks: [track([5, 5], [15, 5], 'GND', { width: 0.1 }), track([5, 10], [15, 10], 'GND', { width: 0.127 })] }))
  expect(only(vs, 'track')).toHaveLength(1)
  expect(only(vs, 'track')[0]).toMatchObject({ at: [10, 5], layer: 'F.Cu', nets: ['GND'], message: '0.10 mm track on F.Cu (GND) is narrower than 0.127 mm' })
})

test('clearance and shorts between different nets, never within one', () => {
  const at = (dy: number, a = 'GND', b = '/SDA') => drc(board({ tracks: [track([5, 5], [15, 5], a), track([5, 5 + 0.25 + dy], [15, 5 + 0.25 + dy], b)] }))
  const near = only(at(0.1), 'clearance')
  expect(near).toHaveLength(1)
  expect(near[0].message).toBe('0.10 mm between GND (track) and /SDA (track) on F.Cu (min 0.127 mm)')
  expect(near[0].nets).toEqual(['GND', '/SDA'])
  expect(near[0].at[1]).toBeCloseTo(5.175, 6)
  expect(at(0.127)).toEqual([]) // exactly the minimum passes
  expect(at(0.05, 'GND', 'GND')).toEqual([])
  expect(only(at(-0.1), 'short')).toHaveLength(1)
  expect(drc(board({ tracks: [track([5, 5], [15, 5], 'GND'), track([10, 3], [10, 7], '/SDA')] }))[0]).toMatchObject({ rule: 'short', at: [10, 5] })
  // a different layer doesn't clash
  expect(drc(board({ tracks: [track([5, 5], [15, 5], 'GND'), track([5, 5.3], [15, 5.3], '/SDA', { layer: 'B.Cu' })] }))).toEqual([])
})

test('rotated and rounded pads by their real outline', () => {
  const d = (deg: number) => [Math.cos((deg * Math.PI) / 180), Math.sin((deg * Math.PI) / 180)]
  const [cx, cy] = d(45), at: Vec2 = [20 + 1.4 * cx, 20 + 1.4 * cy] // on the pad's long axis: 1 (half length) + 0.3 (via) + 0.1
  for (const shape of ['rect', 'roundrect'] as const) {
    const b = (rot: number) => board({ pads: [pad({ at: [20, 20], size: [2, 0.5], rot, shape, roundness: 0.25, net: 'GND' })], vias: [via(at, '/SDA')] })
    const vs = only(drc(b(45)), 'clearance')
    expect(vs).toHaveLength(1) // one per item pair, though the via is on both layers
    expect(vs[0]).toMatchObject({ message: '0.10 mm between GND (R1.1) and /SDA (via) on F.Cu (min 0.127 mm)', refs: ['R1'] })
    expect(drc(b(135))).toEqual([]) // turned across: its short side faces the via
  }
  // an oval is a capsule; the via sits 0.1 off its round end
  expect(only(drc(board({ pads: [pad({ at: [20, 20], size: [0.5, 2], rot: -45, shape: 'oval', net: 'GND' })], vias: [via(at, '/SDA')] })), 'clearance')).toHaveLength(1)
})

test('arc tracks follow the arc, not the chord', () => {
  const arc = (mid?: Vec2) => board({ tracks: [track([10, 20], [20, 20], 'GND', { mid })], vias: [via([15, 25 + 0.125 + 0.3 + 0.1], '/SDA'), via([15, 20.3], '/SCL')] })
  const vs = drc(arc([15, 25]))
  expect(only(vs, 'clearance').map(v => v.nets)).toEqual([['GND', '/SDA']])
  expect(only(vs, 'clearance')[0].message).toMatch(/^0\.10 mm/)
  expect(only(vs, 'short')).toEqual([])
  expect(only(drc(arc()), 'short').map(v => v.nets)).toEqual([['GND', '/SCL']])
  expect(only(drc(arc()), 'clearance')).toEqual([])
})

test('copper with no net clashes with everything but its own pad', () => {
  const vs = drc(board({ pads: [pad({ net: 'GND' }), pad({ ref: 'H1', at: [20, 10], number: '1' }), pad({ ref: 'H1', at: [20.5, 10], number: '1' }), pad({ ref: 'H1', at: [21.6, 10], number: '2' })], tracks: [track([9, 10], [11, 10], '')] }))
  expect(only(vs, 'short').map(v => v.message)).toEqual(['Short between GND (R1.1) and no net (track) on F.Cu'])
  expect(only(vs, 'clearance').map(v => v.refs)).toEqual([['H1']]) // H1.1 to H1.2, 0.1 apart: two pads, two "nets"
})

test('annular rings: vias and plated holes, slots by their narrow side', () => {
  const vs = drc(board({
    vias: [via([5, 5], 'GND', { size: 0.6, drill: 0.4 }), via([10, 5], 'GND', { size: 0.6, drill: 0.3 })],
    pads: [
      tht({ at: [20, 20] }),
      tht({ ref: 'J1', at: [30, 20], shape: 'oval', size: [1.2, 2], drill: { d: 0.8, slot: [0.8, 1.6] } }),
      tht({ ref: 'J2', at: [40, 20], shape: 'oval', size: [1, 2], drill: { d: 0.8, slot: [0.8, 1.2] } }),
    ],
  }))
  expect(only(vs, 'annular').map(v => v.message)).toEqual(['Annular ring 0.10 mm on a via (GND) (min 0.13 mm)', 'Annular ring 0.10 mm on pad J2.1 (min 0.13 mm)'])
})

test('drills: vias, pads and board holes, a pad hole listed twice counts once', () => {
  const vs = drc(board({
    vias: [via([5, 5], 'GND', { drill: 0.2, size: 0.5 }), via([10, 5], 'GND')],
    pads: [tht({ at: [20, 20], drill: { d: 0.25 }, size: [0.6, 0.6] })],
    holes: [{ at: [20, 20], d: 0.25, plated: true }, { at: [30, 30], d: 0.2, plated: false }, { at: [40, 30], d: 3.2, plated: false }],
  }))
  expect(only(vs, 'drill').map(v => v.message)).toEqual(['0.25 mm drill (pad R1.1) is smaller than 0.30 mm', '0.20 mm drill (via) is smaller than 0.30 mm', '0.20 mm drill (hole) is smaller than 0.30 mm'])
})

test('hole to hole', () => {
  const two = (dx: number) => drc(board({ vias: [via([10, 10], 'GND'), via([10 + dx, 10], 'GND')] }))
  expect(only(two(0.6), 'hole').map(v => v.message)).toEqual(['0.30 mm between holes via and via (min 0.50 mm)'])
  expect(only(two(0.8), 'hole')).toEqual([])
  expect(only(two(0.2), 'hole')[0].message).toBe('Holes via and via overlap')
  // a pad's drill, repeated in board.holes, isn't a second hole next to itself
  expect(drc(board({ pads: [tht({ net: 'GND' })], holes: [{ at: [10, 10], d: 1, plated: true }] }))).toEqual([])
  // slots measure from their sides
  const slot = tht({ at: [20, 20], shape: 'oval', size: [1.6, 3], drill: { d: 1, slot: [1, 2.4] } })
  expect(only(drc(board({ pads: [slot], holes: [{ at: [20, 21.2 + 0.1 + 0.2], d: 0.4, plated: false }] })), 'hole')[0].message).toMatch(/^0\.10 mm between holes pad R1.1 and hole/)
})

test('edge clearance: copper near or past the outline and cutouts, not zone fills', () => {
  const cutout = { points: [[0, 0], [50, 0], [50, 40], [0, 40], [20, 20], [30, 20], [30, 25], [20, 25]] as Vec2[], paths: [[0, 1, 2, 3], [4, 5, 6, 7]] }
  const vs = drc(board({
    outline: cutout,
    tracks: [track([5, 0.325], [15, 0.325], 'GND'), track([5, 2], [15, 2], 'GND')],
    pads: [pad({ at: [25, 22], net: 'GND' }), pad({ ref: 'J1', at: [-3, 10], net: 'GND' }), pad({ ref: 'J2', at: [50, 30], net: 'GND' })],
    zones: [{ net: 'GND', layers: ['B.Cu'], outline: [], filled: [{ layer: 'B.Cu', points: [[0, 0], [50, 0], [50, 40], [0, 40]] }], keepout: false }],
  }))
  expect(only(vs, 'edge').map(v => v.message).sort()).toEqual([
    'Pad J1.1 (GND) is outside the board outline',
    'Pad J2.1 (GND) crosses the board edge',
    'Pad R1.1 (GND) is outside the board outline', // it sits in the cutout
    'Track (GND) is 0.20 mm from the board edge (min 0.30 mm)',
  ])
  expect(only(vs, 'edge').find(v => v.message.startsWith('Track'))!.at[1]).toBeCloseTo(0.1625, 6)
})

test('connectivity: a zone fill joins two pads; without it they are a ratsnest line', () => {
  const pads = [pad({ at: [10, 10], net: 'GND' }), pad({ ref: 'R2', at: [20, 10], net: 'GND' }), pad({ ref: 'R3', at: [30, 10] })]
  const fill = { net: 'GND', layers: ['F.Cu'], outline: [], filled: [{ layer: 'F.Cu', points: [[9, 9.8], [21, 9.8], [21, 10.2], [9, 10.2]] as Vec2[] }], keepout: false }
  expect(connectivity(board({ pads, zones: [fill] }))).toEqual({ islands: { GND: 1 }, unrouted: [] })
  expect(connectivity(board({ pads, zones: [{ ...fill, net: '/SDA' }] }))).toMatchObject({ islands: { GND: 2 } })
  expect(connectivity(board({ pads, zones: [{ ...fill, keepout: true }] })).islands.GND).toBe(2)
  const c = connectivity(board({ pads }))
  expect(c.islands).toEqual({ GND: 2 }) // the no-net pad is nobody's
  expect(c.unrouted.map(seg)).toEqual([[[10, 10], [20, 10]]])
})

test('vias join the layers they span, and only those', () => {
  const layers = ['F.Cu', 'In1.Cu', 'In2.Cu', 'B.Cu']
  const b = (vl: [string, string]) => board({
    copperLayers: layers,
    pads: [pad({ at: [10, 10], net: '+3V3' }), pad({ ref: 'R2', at: [30, 10], net: '+3V3', layers: ['B.Cu'] })],
    tracks: [track([10, 10], [20, 10], '+3V3'), track([20, 10], [30, 10], '+3V3', { layer: 'B.Cu' })],
    vias: [via([20, 10], '+3V3', { layers: vl })],
  })
  expect(connectivity(b(['F.Cu', 'B.Cu'])).islands['+3V3']).toBe(1)
  expect(connectivity(b(['F.Cu', 'In1.Cu'])).islands['+3V3']).toBe(2) // blind: never reaches B.Cu
  expect(connectivity(b(['B.Cu', 'F.Cu'])).islands['+3V3']).toBe(1) // listed bottom first
  // a through-hole pad is on every layer
  expect(connectivity(board({ pads: [tht({ net: 'GND' }), pad({ ref: 'R2', at: [20, 10], layers: ['B.Cu'], net: 'GND' })], tracks: [track([10, 10], [20, 10], 'GND', { layer: 'B.Cu' })] })).islands.GND).toBe(1)
})

test('drc and connectivity read the same cached copper: one build per board, consistent answers', () => {
  const pads = [pad({ ref: 'R1', at: [10, 10], net: 'GND' }), pad({ ref: 'R2', at: [20, 10], net: 'GND' }), pad({ ref: 'R3', at: [30, 10], net: '/SDA' })]
  const b = board({ pads }), c = connectivity(b), first = drc(b)
  expect(first).toEqual(drc(b)) // the second call comes off the cache, unchanged
  expect(only(first, 'unrouted')).toHaveLength(1)
  expect(c.islands).toEqual({ GND: 2, '/SDA': 1 })
  expect(c.unrouted.map(seg)).toEqual([[[10, 10], [20, 10]]])
})

test('unrouted: the minimum spanning tree between islands, from their closest anchors', () => {
  const b = board({
    pads: [pad({ at: [5, 5], net: 'GND' }), pad({ ref: 'R2', at: [15, 5], net: 'GND' }), pad({ ref: 'R3', at: [15, 8], net: 'GND' }), pad({ ref: 'R4', at: [27, 8], net: 'GND' })],
    tracks: [track([15, 5], [15, 8], 'GND'), track([15, 8], [25, 8], 'GND'), track([40, 30], [45, 30], 'GND')], // the last one dangles alone
  })
  const c = connectivity(b)
  expect(c.islands).toEqual({ GND: 3 })
  expect(c.unrouted.map(seg).sort()).toEqual([[[25, 8], [27, 8]], [[15, 5], [5, 5]]].map(s => s.sort()).sort())
  const vs = only(drc(b), 'unrouted')
  expect(vs.map(v => v.message).sort()).toEqual(['GND: R1.1 to R2.1 is unrouted (10.00 mm)', 'GND: track to R4.1 is unrouted (2.00 mm)'].sort())
  // pads sharing a number are one pin (an SOT-223's tab is pad 2 too)
  expect(connectivity(board({ pads: [pad({ ref: 'U1', number: '2', net: '+3V3' }), pad({ ref: 'U1', number: '2', at: [10, 14], size: [3.5, 2], net: '+3V3' })] })).islands['+3V3']).toBe(1)
})

test('trace capacity: IPC-2221 for the limiting track of each net', () => {
  const b = board({ copperLayers: ['F.Cu', 'In1.Cu', 'B.Cu'], tracks: [
    track([0, 0], [1, 0], 'GND', { width: 0.5 }), track([0, 1], [1, 1], 'GND', { width: 0.25 }),
    track([0, 2], [1, 2], '+3V3', { width: 0.25, layer: 'In1.Cu' }), track([0, 3], [1, 3], '', { width: 0.1 }),
  ] })
  // 0.25 mm = 9.8425 mil; × 1.378 mil (1 oz) = 13.563 mil²; ^0.725 = 6.6217; 10 °C^0.44 = 2.7542; × 0.048 = 0.8754 A
  const [inner, outer] = traceCapacity(b)
  expect(outer).toMatchObject({ net: 'GND', layer: 'F.Cu', width: 0.25 })
  expect(outer.amps).toBeCloseTo(0.8754, 3)
  expect(inner).toMatchObject({ net: '+3V3', layer: 'In1.Cu' })
  expect(inner.amps).toBeCloseTo(0.8754 / 2, 3)
  expect(traceCapacity(b)).toHaveLength(2)
  expect(traceCapacity(b, { copperOz: 2 })[1].amps).toBeCloseTo(0.8754 * 2 ** 0.725, 3)
  expect(traceCapacity(b, { rise: 20 })[1].amps).toBeCloseTo(0.8754 * 2 ** 0.44, 3)
})

test('bom: grouping, exclusions, natural order and CSV', () => {
  const lines = bom([
    { ref: 'R10', value: '4k7', footprint: 'R_0603', fields: { MPN: 'RC0603-472', Datasheet: '~' } },
    { ref: 'R2', value: '4k7', footprint: 'R_0603', fields: { MPN: 'RC0603-472', Tolerance: '1%' } },
    { ref: 'R3', value: '4k7', footprint: 'R_0603', fields: { MPN: 'ERJ-3EKF4701V' } },
    { ref: 'R1', value: '1k', footprint: 'R_0603', fields: { Tolerance: '1%' } },
    { ref: 'C1', value: '10uF', footprint: 'C_0805', fields: { Manufacturer: 'Samsung', Note: 'X5R' } },
    { ref: 'C2', value: '10uF', footprint: 'C_0805', fields: { Manufacturer: 'Murata' } },
    { ref: 'U1', value: 'AMS1117-3.3', footprint: 'SOT-223', fields: { Reference: 'U1', Value: 'AMS1117-3.3', Note: 'say "hi", twice' } },
    { ref: 'D1', value: 'LED', footprint: 'LED_0603', dnp: true },
    { ref: 'H1', value: 'M3', footprint: 'MountingHole', inBom: false },
    { ref: '#PWR01', value: 'GND', footprint: '' },
  ])
  expect(lines.map(l => [l.refs.join(' '), l.qty])).toEqual([['C1 C2', 2], ['R1', 1], ['R2 R10', 2], ['R3', 1], ['U1', 1]])
  expect(lines[0].fields).toEqual({ Note: 'X5R' }) // the manufacturers differ, so neither is the line's
  expect(lines[2].fields).toEqual({ MPN: 'RC0603-472', Tolerance: '1%' })
  expect(lines[4].fields).toEqual({ Note: 'say "hi", twice' })
  expect(bomCsv(lines)).toBe([
    'Qty,References,Value,Footprint,MPN,Note,Tolerance',
    '2,"C1, C2",10uF,C_0805,,X5R,',
    '1,R1,1k,R_0603,,,1%',
    '2,"R2, R10",4k7,R_0603,RC0603-472,,1%',
    '1,R3,4k7,R_0603,ERJ-3EKF4701V,,',
    '1,U1,AMS1117-3.3,SOT-223,,"say ""hi"", twice",',
    '',
  ].join('\r\n'))
})

test('performance: 3000 tracks check well under a second', () => {
  const tracks: Track[] = []
  for (let i = 0; i < 3000; i++) {
    const col = i % 30, row = Math.floor(i / 30)
    tracks.push(track([1 + col * 1.6, 1 + row * 0.38], [2.2 + col * 1.6, 1 + row * 0.38], row % 2 ? 'GND' : '/SDA', { width: 0.2 }))
  }
  const b = board({ tracks, pads: [pad({ at: [1, 1], size: [0.2, 0.2], net: '/SDA' }), pad({ ref: 'R2', at: [49, 39], size: [0.2, 0.2], net: '/SDA' })] })
  const t0 = performance.now()
  const vs = drc(b)
  expect(performance.now() - t0).toBeLessThan(500)
  expect(only(vs, 'clearance')).toEqual([]) // 0.18 mm between rows
  expect(only(vs, 'unrouted')).toHaveLength(1)
})

test('holes with no copper of their own keep all copper away (hole clearance)', () => {
  const npth = pad({ ref: 'H1', number: '', kind: 'np_thru_hole', shape: 'circle', at: [25, 20], size: [3.2, 3.2], drill: { d: 3.2 }, layers: ['F.Cu', 'B.Cu'] })
  const at = (o: Partial<Board>) => only(drc(board({ pads: [npth], holes: [{ at: [25, 20], d: 3.2, plated: false }], ...o })), 'hole')
  expect(at({ tracks: [track([15, 20], [35, 20], 'GND')] }).map(v => v.message)).toEqual(['GND (track) runs into pad H1 on F.Cu'])
  expect(at({ tracks: [track([15, 21.825], [35, 21.825], 'GND')] }).map(v => v.message)).toEqual(['0.10 mm between pad H1 and GND (track) on F.Cu (min 0.25 mm)'])
  expect(at({ tracks: [track([15, 21.975], [35, 21.975], 'GND')] })).toEqual([])
  // a via drilled into the mounting hole is a second hole, not merged away
  expect(at({ vias: [via([25, 20], 'GND')] }).map(v => v.message).sort()).toEqual(['GND (via) runs into pad H1 on F.Cu', 'Holes pad H1 and via overlap'].sort())
  // a board hole no pad drilled, and zone fills (KiCad pulls those back) aren't checked
  const fill = { net: 'GND', layers: ['F.Cu'], outline: [], filled: [{ layer: 'F.Cu', points: [[0, 0], [50, 0], [50, 40], [0, 40]] as Vec2[] }], keepout: false }
  expect(only(drc(board({ holes: [{ at: [10, 10], d: 3.2, plated: false }], tracks: [track([5, 10], [15, 10], 'GND')], zones: [fill] })), 'hole').map(v => v.message)).toEqual(['GND (track) runs into hole on F.Cu'])
})

test('non-plated pads have copper when bigger than the hole along either axis', () => {
  const h = (drill: Pad['drill']) => drc(board({ pads: [pad({ ref: 'H1', number: '', kind: 'np_thru_hole', shape: 'oval', at: [25, 20], size: [3, 5], drill, layers: ['F.Cu', 'B.Cu'] })], tracks: [track([26.25, 15], [26.25, 25], 'GND')] }))
  expect(only(h({ d: 2, slot: [2, 4] }), 'short').map(v => v.message)).toEqual(['Short between no net (H1) and GND (track) on F.Cu'])
  expect(only(h({ d: 3, slot: [3, 5] }), 'short')).toEqual([]) // pad no bigger than its slot: a bare hole
})

test('annular ring with a drill offset', () => {
  const vs = only(drc(board({ pads: [tht({ at: [10.4, 10], size: [1.6, 1.6], drill: { d: 1, at: [10, 10] } })] })), 'annular')
  expect(vs.map(v => [v.message, v.at])).toEqual([['Annular ring -0.10 mm on pad R1.1 (min 0.13 mm)', [10, 10]]])
})

test('trapezoid pads by their rect_delta corners', () => {
  // (size 2 2) (rect_delta 0 1.6): the Y-down +y side (board −y) spans ±1.8, the other ±0.2
  const p = { ...pad({ at: [25, 20], size: [2, 2], shape: 'trapezoid', net: 'GND' }), delta: [0, 1.6] } as Pad
  const wide = only(drc(board({ pads: [p], tracks: [track([27.025, 18], [27.025, 19], 'SIG')] })), 'clearance')
  expect(wide.map(v => v.message)).toEqual(['0.10 mm between GND (R1.1) and SIG (track) on F.Cu (min 0.127 mm)'])
  expect(drc(board({ pads: [p], tracks: [track([26.225, 21], [26.225, 22], 'SIG')] }))).toEqual([]) // the box's corner, cut away
})

test('copper graphics conduct and clash; a footprint\'s own net-less copper is part of it', () => {
  const pads = [pad({ at: [10, 10], net: 'GND' }), pad({ ref: 'R2', at: [20, 10], net: 'GND' })]
  const poly = { layer: 'F.Cu', points: [[9, 9.8], [21, 9.8], [21, 10.2], [9, 10.2]] as Vec2[], closed: true, fill: true, width: 0, net: 'GND' }
  expect(connectivity(board({ pads, graphics: [poly] })).islands.GND).toBe(1)
  const vs = drc(board({ pads, graphics: [poly], tracks: [track([15, 5], [15, 15], 'VCC')] }))
  expect(only(vs, 'unrouted')).toEqual([])
  expect(only(vs, 'short').map(v => v.message)).toEqual(['Short between VCC (track) and GND (copper shape) on F.Cu'])
  // an unfilled outline is copper only along its stroke
  const ring = drc(board({ graphics: [{ ...poly, fill: false, width: 0.2 }], tracks: [track([15, 9.98], [15, 10.02], 'VCC', { width: 0.05 })] }))
  expect(ring.map(v => v.rule).filter(r => r !== 'track')).toEqual(['clearance']) // 0.055 mm to the stroke, not a short with the inside
  expect(drc(board({ pads: [pad({ net: 'GND' })], graphics: [{ ...poly, net: undefined, ref: 'R1' }] }))).toEqual([])
})

test('castellated pads may cross the board edge', () => {
  const j = tht({ ref: 'J3', at: [25, 40], net: 'GND' })
  expect(only(drc(board({ pads: [j] })), 'edge').map(v => v.message)).toEqual(['Pad J3.1 (GND) crosses the board edge'])
  expect(only(drc(board({ pads: [{ ...j, castellated: true } as Pad] })), 'edge')).toEqual([])
})

test('remove_unused_layers: an unconnected inner layer has only the hole', () => {
  const unused = { removeUnused: true, keepEnds: true }
  const b = (o: object, extra: Track[] = []) => board({
    copperLayers: ['F.Cu', 'In1.Cu', 'In2.Cu', 'B.Cu'],
    pads: [{ ...tht({ ref: 'J1', size: [2, 2], net: 'GND' }), ...o } as Pad],
    vias: [{ ...via([20, 10], 'GND', { size: 2, drill: 1 }), ...o } as Via],
    // 0.075 from the pad and via outlines, 0.575 from their drill walls
    tracks: [track([5, 11.175], [15, 11.175], 'SIG', { width: 0.2, layer: 'In1.Cu' }), track([15, 11.175], [25, 11.175], 'SIG2', { width: 0.2, layer: 'In2.Cu' }), ...extra],
  })
  const near = (bd: Board) => only(drc(bd), 'clearance').map(v => v.layer)
  expect(near(b({}))).toEqual(['In1.Cu', 'In2.Cu'])
  expect(near(b(unused))).toEqual([])
  // flashed again where its net connects
  expect(near(b(unused, [track([10, 10], [10, 5], 'GND', { layer: 'In1.Cu' })]))).toEqual(['In1.Cu'])
  // keep_end_layers keeps the outer copper
  expect(near(b(unused, [track([5, 11.175], [15, 11.175], 'SIG3', { width: 0.2, layer: 'B.Cu' })]))).toEqual(['B.Cu'])
  expect(near(b({ removeUnused: true }, [track([5, 11.175], [15, 11.175], 'SIG3', { width: 0.2, layer: 'B.Cu' })]))).toEqual([])
})

test('hole to hole skips blind and buried vias with no layer in common', () => {
  const b = (l1: [string, string], l2: [string, string]) => only(drc(board({ copperLayers: ['F.Cu', 'In1.Cu', 'In2.Cu', 'B.Cu'], vias: [via([10, 10], 'GND', { layers: l1 }), via([10.5, 10], 'GND', { layers: l2 })] })), 'hole')
  expect(b(['F.Cu', 'In1.Cu'], ['In2.Cu', 'B.Cu'])).toEqual([])
  expect(b(['F.Cu', 'In2.Cu'], ['In2.Cu', 'B.Cu'])).toHaveLength(1)
  expect(b(['F.Cu', 'B.Cu'], ['F.Cu', 'B.Cu'])).toHaveLength(1)
})

test('bom: MPN and Manufacturer columns in one spelling', () => {
  const lines = bom([{ ref: 'R1', value: '10k', footprint: 'R', fields: { mpn: 'X1', manufacturer: 'Y' } }, { ref: 'R2', value: '10k', footprint: 'R', fields: { MPN: 'X1', Aa: 'z' } }])
  expect(lines).toHaveLength(1)
  expect(bomCsv(lines).split('\r\n')[0]).toBe('Qty,References,Value,Footprint,MPN,Manufacturer,Aa')
})

test('performance: pads in a big zone fill\'s clearance hole', () => {
  // a fractured annulus (r 18 outside, 10 inside, 8k vertices each), joined by a slit as KiCad fills are
  const ring = (r: number, n: number, dir: number) => Array.from({ length: n }, (_, i): Vec2 => [25 + r * Math.cos((dir * 2 * Math.PI * i) / n), 20 + r * Math.sin((dir * 2 * Math.PI * i) / n)])
  const outer = ring(18, 8000, 1), inner = ring(10, 8000, -1)
  const fill = { net: 'GND', layers: ['F.Cu'], outline: [], filled: [{ layer: 'F.Cu', points: [...outer, outer[0], ...inner, inner[0]] }], keepout: false }
  const pads: Pad[] = []
  for (let i = 0; i < 30; i++) for (let j = 0; j < 30; j++) pads.push(pad({ ref: `R${i}_${j}`, at: [25 - 6.4 + i * 0.44, 20 - 6.4 + j * 0.44], size: [0.25, 0.25], shape: 'roundrect', net: 'GND' }))
  const t0 = performance.now()
  expect(connectivity(board({ pads, zones: [fill] })).islands.GND).toBe(900)
  expect(performance.now() - t0).toBeLessThan(500)
  // the same pads on their own nets, plus one 0.1 mm from the inner edge
  const other = [...pads.map((p, k) => ({ ...p, net: `N${k}` })), pad({ ref: 'X1', at: [25 + 10 - 0.125 - 0.1, 20], size: [0.25, 0.25], shape: 'circle', net: 'X' })]
  const t1 = performance.now()
  const vs = drc(board({ pads: other, zones: [fill] }))
  expect(performance.now() - t1).toBeLessThan(500)
  expect(only(vs, 'clearance').map(v => v.refs)).toEqual([['X1']])
  expect(only(vs, 'clearance')[0].message).toMatch(/^0\.10 mm between GND \(zone\) and X \(X1\.1\)|^0\.10 mm between X \(X1\.1\) and GND \(zone\)/)
})
