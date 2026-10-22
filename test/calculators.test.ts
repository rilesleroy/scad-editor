import { describe, expect, it, vi } from 'vitest'

// the store starts a geometry Worker on import, which node has no use for here
vi.mock('../src/ui/store', () => ({ flash: () => {} }))
vi.mock('../src/ui/usage', () => ({ track: () => {} }))
import { CALCS, copyText } from '../src/ui/calculators'

describe('calculator copy text', () => {
  const calc = CALCS.find(c => c.id === 'trace-current')!

  it('adds the unit to a bare number but leaves typed units alone', () => {
    const out = copyText(calc, { length: '50', current: '2', ambient: '30 °C' }, { oz: '1', layer: 'outer' }, [])
    expect(out).toContain('Length: 50 mm')
    expect(out).toContain('Copper: 1 oz')
    expect(out).toContain('Ambient: 30 °C\n')
    expect(out).not.toContain('°C °C')
    expect(out).toContain('Load current: 2 A')
  })
})
