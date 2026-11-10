import { describe, expect, test } from 'vitest'
import { evaluate } from '../src/kernel/run'
import { corpus, kernel } from './util'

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
})
