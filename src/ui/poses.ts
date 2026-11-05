// Where each part goes in the 3D view's Print layout and Exploded poses: an offset per part.
export type Box = [number[], number[]] | null

/** Print layout: parts in rows on the XY bed, `gap` apart, z untouched. Rows wrap near a square bed. */
export function bedLayout(boxes: Box[], gap = 5): number[][] {
  const size = boxes.map(b => (b ? [b[1][0] - b[0][0], b[1][1] - b[0][1]] : [0, 0]))
  const area = size.reduce((s, [w, d]) => s + (w + gap) * (d + gap), 0)
  const width = Math.max(Math.sqrt(area), ...size.map(s => s[0]))
  let x = 0, y = 0, row = 0
  return boxes.map((b, i) => {
    if (!b) return [0, 0, 0]
    const [w, d] = size[i]
    if (x > 0 && x + w > width) { x = 0; y += row + gap; row = 0 }
    const off = [x - b[0][0], y - b[0][1], 0]
    x += w + gap
    row = Math.max(row, d)
    return off
  })
}

/** Exploded: each part pushed out along (assembly centre → its centre) by k times that distance. */
export function explode(boxes: Box[], k: number): number[][] {
  const live = boxes.filter((b): b is NonNullable<Box> => !!b)
  if (!live.length) return boxes.map(() => [0, 0, 0])
  const mid = (b: NonNullable<Box>) => [0, 1, 2].map(i => (b[0][i] + b[1][i]) / 2)
  const c = mid([[0, 1, 2].map(i => Math.min(...live.map(b => b[0][i]))), [0, 1, 2].map(i => Math.max(...live.map(b => b[1][i])))])
  return boxes.map(b => (b ? mid(b).map((x, i) => (x - c[i]) * k) : [0, 0, 0]))
}
