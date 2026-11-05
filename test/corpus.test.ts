import { join } from 'node:path'
import { describe, expect, test } from 'vitest'
import { evaluate } from '../src/kernel/run'
import { CAD, corpus, kernel, stl } from './util'

const files = corpus()

describe('corpus', () => {
  for (const file of Object.keys(files).filter(f => f.endsWith('.scad'))) {
    test(`${file} evaluates without errors`, async () => {
      const r = evaluate(await kernel(), files, file)
      const errors = r.diags.filter(d => d.severity === 'error')
      expect(errors, JSON.stringify(errors)).toEqual([])
      expect(r.ok).toBe(true)
    })
  }

  // the exported STLs are in print orientation: each part's print pose (at= places it in the assembly)
  const PART: Record<string, string> = { case: 'case', clip: 'jaw', lid: 'base' }
  for (const part of ['case', 'clip', 'lid']) {
    test(`chair_macropad ${part} matches the exported STL`, async () => {
      const r = evaluate(await kernel(), files, 'chair_macropad/chair_macropad.scad')
      const want = stl(join(CAD, `chair_macropad/chair_macropad_${part}.stl`))
      const got = r.parts.find(p => p.name === PART[part])! // bbox is the print pose
      expect(got.volume / want.volume).toBeCloseTo(1, 3)
      for (let i = 0; i < 2; i++) for (let k = 0; k < 3; k++) expect(got.bbox![i][k]).toBeCloseTo(want.bbox[i][k], 3)
    })
  }
})
