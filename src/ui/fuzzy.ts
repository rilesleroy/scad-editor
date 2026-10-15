/** Fuzzy file match: the query's letters in order. Lower scores rank first; null = no match. */
export function fuzzy(query: string, path: string): number | null {
  const q = query.toLowerCase().replace(/\s+/g, '')
  const s = path.toLowerCase()
  let at = -1, gaps = 0
  for (const ch of q) {
    const next = s.indexOf(ch, at + 1)
    if (next < 0) return null
    gaps += next - at - 1
    at = next
  }
  // a plain substring of the file name beats a scattered match anywhere in the path
  return s.indexOf(q, s.lastIndexOf('/') + 1) >= 0 ? gaps - 1000 : gaps
}

export function rank(query: string, paths: string[]): string[] {
  return paths
    .map(p => ({ p, score: fuzzy(query, p) }))
    .filter((x): x is { p: string; score: number } => x.score !== null)
    .sort((a, b) => a.score - b.score || a.p.length - b.p.length || a.p.localeCompare(b.p))
    .map(x => x.p)
}
