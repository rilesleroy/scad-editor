import { beforeEach, expect, test, vi } from 'vitest'

// mock the file store so prefs.ts reads/writes in memory
const store = vi.hoisted(() => ({
  readFile: vi.fn<(p: string) => Promise<string>>(),
  writeFile: vi.fn<(p: string, body: string | Blob, create?: boolean) => Promise<void>>(),
}))
vi.mock('../src/ui/store', () => ({ readFile: store.readFile, writeFile: store.writeFile }))

import { DEFAULT_PREFS, loadPrefs, prefs, prefsBlock, savePrefs } from '../src/agent/prefs'
import type { Prefs } from '../src/agent/prefs'

beforeEach(() => {
  store.readFile.mockReset()
  store.writeFile.mockReset()
  prefs.value = null
})

test('prefsBlock(null) is empty', () => {
  expect(prefsBlock(null)).toBe('')
})

test('DEFAULT_PREFS renders; empty strings are dropped', () => {
  const b = prefsBlock(DEFAULT_PREFS)
  expect(b).toContain('# User preferences (edit via settings)')
  expect(b).toContain('### Naming')
  expect(b).toContain('- variableCase: snake_case')
  expect(b).toContain('- defaultMaterial: PLA')
  expect(b).toContain('- infillPct: 20')
  expect(b).toContain('- toleranceMm: 0.2')
  expect(b).toContain('- defaultFormat: stl')
  expect(b).not.toContain('partPrefix')
  expect(b).not.toContain('modelSuffix')
})

test('empty groups are omitted; notes survive', () => {
  const p: Prefs = { naming: { notes: 'use standard marine hardware' }, materials: {}, export: {} }
  const b = prefsBlock(p)
  expect(b).toContain('### Naming')
  expect(b).toContain('- notes: use standard marine hardware')
  expect(b).not.toContain('### Materials')
  expect(b).not.toContain('### Export')
})

test('loadPrefs tolerates a missing file without throwing', async () => {
  store.readFile.mockRejectedValueOnce(new Error('no such file'))
  await expect(loadPrefs()).resolves.toBeUndefined()
  expect(prefs.value).toBeNull()
})

test('save/load round-trip through the in-memory store', async () => {
  const p: Prefs = { naming: { partPrefix: 'br_' }, materials: { defaultMaterial: 'PETG', infillPct: 30 }, export: { defaultFormat: '3mf' } }
  await savePrefs(p)
  expect(store.writeFile).toHaveBeenCalledWith('prefs.json', JSON.stringify(p, null, 2))

  store.readFile.mockResolvedValue(JSON.stringify(p, null, 2))
  await loadPrefs()
  expect(prefs.value).toEqual(p)
})
