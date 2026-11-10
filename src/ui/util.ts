// Shared UI helpers: browser plumbing (localStorage, clipboard, download, keyboard activation),
// compact number formatting, and the geometry/string helpers duplicated across areas. One home so
// each behavior lives once.

import { flash } from './store'

/** Read localStorage: JSON when the stored value parses, else the raw string; `fallback` on any failure. */
export function loadLS<T>(k: string, fallback: T): T {
  try {
    const v = localStorage.getItem(k)
    if (v === null) return fallback
    try { return JSON.parse(v) as T } catch { return v as unknown as T }
  } catch { return fallback }
}

/** Write localStorage: strings verbatim, everything else JSON; silently ignored where storage is unavailable. */
export function saveLS(k: string, v: unknown) {
  try { localStorage.setItem(k, typeof v === 'string' ? v : JSON.stringify(v)) } catch { /* private mode */ }
}

/** Trigger a browser download from a Blob (anchor + object URL + click + revoke). */
export function download(name: string, blob: Blob) {
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = name
  a.click()
  URL.revokeObjectURL(a.href)
}

/** Copy text to the clipboard: run `ok` on success, toast the standard blocked message on failure. */
export function copyToClipboard(text: string, ok: () => void) {
  // the clipboard API is missing outside secure contexts: that throws before any promise exists
  Promise.resolve().then(() => navigator.clipboard.writeText(text)).then(ok, () => flash('Copying was blocked by the browser'))
}

/** Keyboard activation for clickable rows: Enter or Space on the element acts like a click. */
export function activateOnKey(f: () => void) {
  return (e: KeyboardEvent) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); f() } }
}

/** Format a count compactly: 999 → "999", 1234 → "1.2k", 2.5e6 → "2.50M". */
export function shortK(n: number) {
  return n < 1000 ? String(n) : n < 1e6 ? `${(n / 1000).toFixed(1)}k` : `${(n / 1e6).toFixed(2)}M`
}

/** Distance from point p to segment ab (2D). */
export function segDist(p: [number, number], a: [number, number], b: [number, number]) {
  const dx = b[0] - a[0], dy = b[1] - a[1], l = dx * dx + dy * dy
  const t = l ? Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l)) : 0
  return Math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)
}

/** Ray-cast point-in-polygon test for a simple (non-self-intersecting) polygon. */
export function pointInPoly(p: [number, number], poly: [number, number][]) {
  let inn = false
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const a = poly[i], b = poly[j]
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < ((b[0] - a[0]) * (p[1] - a[1])) / (b[1] - a[1]) + a[0]) inn = !inn
  }
  return inn
}

/** Natural (locale-aware, numeric) string comparison for sorting. */
export function naturalCompare(a: string, b: string) {
  return a.localeCompare(b, undefined, { numeric: true })
}
