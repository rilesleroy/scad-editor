import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, test, vi } from 'vitest'
import { parseBoard } from '../src/lang/kicad'

// pcb.tsx's app state starts a kernel worker on import; the drawing helpers don't need it
vi.mock('../src/ui/store', async () => { const { signal } = await import('@preact/signals'); return { files: signal({}), flash: () => {} } })
vi.mock('../src/electronics/state', async () => {
  const { signal } = await import('@preact/signals'), s = () => signal(null)
  return { board: s(), boardChoice: s(), boardPath: s(), checks: s(), pcbFocus: s(), selectedNet: s(), selectedRef: s(), focusPcb: () => {}, openEnclosure: () => {} }
})
vi.mock('../src/ui/themes', async () => { const { signal } = await import('@preact/signals'); return { theme: signal({ id: '' }) } })
const { geoOf, textDeg } = await import('../src/ui/pcb')

const sensor = readFileSync(join(import.meta.dirname, 'fixtures/sensor.kicad_pcb'), 'utf8')

test('footprint text is kept upright, board text keeps its angle', () => {
  const b = parseBoard(sensor), deg = (s: string) => textDeg(b.texts.find(t => t.text === s)!)
  expect(deg('U2')).toBe(0) // (at … 180)
  expect(deg('C2')).toBe(90) // (at … 270)
  expect(deg('D1')).toBe(0) // back side, mirrored, 180
  const t = { layer: 'F.SilkS', at: [0, 0] as [number, number], size: 1, text: 'x', mirrored: false }
  expect(textDeg({ ...t, rot: 180 })).toBe(180) // gr_text: no ref
  expect(textDeg({ ...t, rot: 180, ref: 'U1', upright: false })).toBe(180) // unlocked
  expect(textDeg({ ...t, rot: -90, ref: 'U1' })).toBe(90)
  expect(textDeg({ ...t, rot: 90, ref: 'U1' })).toBe(90)
})

test('an offset drill is drawn at the hole only', () => {
  const circles: number[][] = []
  vi.stubGlobal('Path2D', class { moveTo() {} lineTo() {} closePath() {} arc(x: number, y: number) { circles.push([x, y]) } })
  const b = parseBoard(`(kicad_pcb (gr_rect (start 0 0) (end 10 10) (layer "Edge.Cuts"))
    (footprint "X" (layer "F.Cu") (at 5 5) (property "Reference" "J1")
      (pad "1" thru_hole circle (at 0 0) (size 2 2) (drill 1 (offset 0.5 0)) (layers "*.Cu"))))`)
  geoOf(b)
  vi.unstubAllGlobals()
  const hole = b.holes[0].at
  expect(b.pads[0].at).not.toEqual(hole)
  expect(circles.every(([x, y]) => x === hole[0] && y === hole[1])).toBe(true)
})
