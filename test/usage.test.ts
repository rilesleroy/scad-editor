import { afterEach, expect, test, vi } from 'vitest'

process.env.TZ = 'America/New_York' // DST ends 2026-11-01

const store = new Map<string, string>()
vi.stubGlobal('localStorage', { getItem: (k: string) => store.get(k) ?? null, setItem: (k: string, v: string) => store.set(k, v), removeItem: (k: string) => store.delete(k) })
const { ago, clearUsage, flush, totals, track, usage } = await import('../src/ui/usage')
const KEY = 'scad.usage.v1'
const disk = () => JSON.parse(store.get(KEY) ?? '{}')

afterEach(() => vi.useRealTimers())

test('flush adds this tab’s counts to what other tabs stored', () => {
  track('a')
  flush()
  const today = ago(0)
  expect(disk()[today].actions).toEqual({ a: 1 })
  // another tab flushes meanwhile
  store.set(KEY, JSON.stringify({ [today]: { time: { active: 300 }, actions: { a: 4, b: 2 } } }))
  track('a')
  flush()
  expect(disk()[today]).toEqual({ time: { active: 300 }, actions: { a: 5, b: 2 } })
  expect(usage.value[today].actions).toEqual({ a: 5, b: 2 })
  // a Reset in this tab stays reset: only counts made after it are written
  clearUsage()
  track('c')
  flush()
  expect(disk()[today].actions).toEqual({ c: 1 })
  // and another tab's Reset (storage cleared) isn't undone by this tab's next flush
  store.delete(KEY)
  track('e')
  flush()
  expect(disk()[today].actions).toEqual({ e: 1 })
})

test('day windows step calendar days across DST', () => {
  vi.useFakeTimers({ now: new Date('2026-11-04T04:30:00Z'), toFake: ['Date'] }) // 23:30 on Nov 3, local
  expect(ago(0)).toBe('2026-11-03')
  expect(ago(6)).toBe('2026-10-28')
  expect(new Set(Array.from({ length: 30 }, (_, i) => ago(i))).size).toBe(30)
  vi.setSystemTime(new Date('2027-03-15T04:30:00Z')) // 00:30 on Mar 15, after spring forward
  expect(ago(6)).toBe('2027-03-09')
  // a 7-day window includes the 9th and not the 8th, across the clock change
  usage.value = { '2027-03-08': { time: { active: 1 }, actions: {} }, '2027-03-09': { time: { active: 2 }, actions: {} } }
  expect(totals(7).days).toEqual(['2027-03-09'])
})
