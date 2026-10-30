import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join, relative } from 'node:path'
import Module from 'manifold-3d'
import { Kernel } from '../src/kernel/geometry'
import { evaluate } from '../src/kernel/run'

export const CAD = join(import.meta.dirname, '../../hardware')

export async function kernel() {
  const w = await Module()
  w.setup()
  return new Kernel(w)
}

export function corpus(dir = CAD): Record<string, string> {
  const out: Record<string, string> = {}
  const visit = (d: string) => {
    for (const f of readdirSync(d)) {
      const p = join(d, f)
      if (statSync(p).isDirectory()) visit(p)
      // boards too: enclosure models read them through pcb_*()
      else if (/\.(scad|kicad_pcb)$/i.test(f)) out[relative(dir, p)] = readFileSync(p, 'utf8')
    }
  }
  visit(dir)
  return out
}

export async function run(src: string, files: Record<string, string> = {}) {
  return evaluate(await kernel(), { ...files, 'main.scad': src }, 'main.scad')
}

/** bbox + volume of a binary STL. */
export function stl(path: string) {
  const b = readFileSync(path)
  const n = b.readUInt32LE(80)
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity]
  let vol = 0
  for (let i = 0; i < n; i++) {
    const p = [0, 1, 2].map(k => [0, 1, 2].map(j => b.readFloatLE(84 + 50 * i + 12 + 12 * k + 4 * j)))
    for (const q of p) for (let k = 0; k < 3; k++) { lo[k] = Math.min(lo[k], q[k]); hi[k] = Math.max(hi[k], q[k]) }
    const [a, c, d] = p
    vol += (a[0] * (c[1] * d[2] - c[2] * d[1]) - a[1] * (c[0] * d[2] - c[2] * d[0]) + a[2] * (c[0] * d[1] - c[1] * d[0])) / 6
  }
  return { bbox: [lo, hi], volume: vol }
}
