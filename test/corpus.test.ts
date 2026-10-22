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

  for (const part of ['case', 'clip', 'lid']) {
    test(`chair_macropad ${part} matches the exported STL`, async () => {
      const r = evaluate(await kernel(), files, `chair_macropad/chair_macropad_${part}_export.scad`)
      const want = stl(join(CAD, `chair_macropad/chair_macropad_${part}.stl`))
      const got = r.parts[0]
      expect(got.volume / want.volume).toBeCloseTo(1, 3)
      for (let i = 0; i < 2; i++) for (let k = 0; k < 3; k++) expect(got.bbox![i][k]).toBeCloseTo(want.bbox[i][k], 3)
    })
  }
})
