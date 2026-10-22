import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { signal } from '@preact/signals'
import { expect, test, vi } from 'vitest'
import { bom } from '../src/electronics/checks'
import { parseBoard } from '../src/lang/kicad'

// bomParts is pure; stub the stores (they start workers and an EventSource on import)
vi.mock('../src/ui/store', () => ({ flash: () => {} }))
vi.mock('../src/electronics/state', () => ({ selectedRef: signal(null) }))
vi.mock('../src/ui/areas', () => ({ findAreas: () => [] }))
vi.mock('../src/ui/boardchecks.css', () => ({}))
const { bomParts } = await import('../src/ui/boardchecks')

test('board-only BOM leaves out DNP and exclude_from_bom footprints', () => {
  const pcb = readFileSync(join(import.meta.dirname, 'fixtures/sensor.kicad_pcb'), 'utf8').trimEnd().replace(/\)$/, `
  (footprint "NetTie:NetTie-2_SMD_Pad0.5mm" (layer "F.Cu") (at 5 5) (attr exclude_from_pos_files exclude_from_bom)
    (property "Reference" "NT1") (property "Value" "NetTie") (pad "1" smd rect (at 0 0) (size 0.5 0.5) (layers "F.Cu")))
  (footprint "Resistor_SMD:R_0603_1608Metric" (layer "F.Cu") (at 6 6) (attr smd dnp)
    (property "Reference" "R9") (property "Value" "10k") (pad "1" smd rect (at 0 0) (size 0.8 0.9) (layers "F.Cu"))))`)
  const parts = bomParts(null, parseBoard(pcb))
  expect(parts.find(p => p.ref === 'NT1')).toMatchObject({ inBom: false })
  expect(parts.find(p => p.ref === 'R9')).toMatchObject({ dnp: true })
  const refs = bom(parts).flatMap(l => l.refs)
  expect(refs).not.toContain('NT1')
  expect(refs).not.toContain('R9')
  expect(refs.length).toBeGreaterThan(0)
})
