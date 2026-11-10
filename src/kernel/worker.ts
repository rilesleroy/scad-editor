// Kernel worker: owns the Manifold WASM heap and the geometry cache.
import Module from 'manifold-3d'
import wasmUrl from 'manifold-3d/manifold.wasm?url'
import type { Node } from '../lang/eval'
import { Kernel, triangles } from './geometry'
import { evaluate, type EvalResult } from './run'

/** masses: the catalog's mass_g by id, for mass() and cog() in checks. side: a one-off evaluation (a part.json
 *  module exported on its own) that never replaces the model on screen, coalesces with it, or touches its cache */
export type EvalRequest = { type: 'eval'; seq: number; files: Record<string, string>; entry: string; masses?: Record<string, number>; side?: boolean }
export type MeshRequest = { type: 'mesh'; seq: number; evalSeq: number; ids: number[] }
export type WorkerReply =
  | { type: 'result' | 'side'; seq: number; result: EvalResult }
  | { type: 'mesh'; seq: number; positions: Float32Array | null }

// side evaluations get their own kernel: its cache sweep would otherwise free geometry the shown model's nodes still use
const ready = Module({ locateFile: () => wasmUrl }).then(w => { w.setup(); return { main: new Kernel(w), side: new Kernel(w) } })
let pending: EvalRequest | null = null
const sides: EvalRequest[] = []
let scheduled = false
let last: { seq: number; nodes: Map<number, Node> } | null = null

const reply = (msg: WorkerReply, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(msg, transfer)

self.onmessage = (e: MessageEvent<EvalRequest | MeshRequest>) => {
  const msg = e.data
  if (msg.type === 'eval') {
    // edits that arrive while we're busy coalesce: only the newest gets evaluated; side ones all run, after it
    if (msg.side) sides.push(msg)
    else pending = msg
    if (!scheduled) { scheduled = true; setTimeout(flush) }
  } else void mesh(msg)
}

async function flush() {
  const kernels = await ready
  scheduled = false
  const msg = pending ?? sides.shift()
  pending = null
  if (!msg) return
  if (sides.length) { scheduled = true; setTimeout(flush) }
  let result: EvalResult
  try {
    const { nodes, ...r } = evaluate(msg.side ? kernels.side : kernels.main, msg.files, msg.entry, msg.masses)
    if (r.ok && !msg.side) last = { seq: msg.seq, nodes }
    result = r
  } catch (err) {
    result = {
      ok: false, diags: [{ severity: 'error', message: `internal error: ${(err as Error).stack ?? err}`, span: null }],
      echo: [], tree: null, parts: [], ghosts: [], checks: [],
      stats: { evalMs: 0, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 },
    }
  }
  const transfer = [...result.parts.flatMap(p => [p.positions.buffer, p.tri.buffer, ...(p.print ? [p.print.positions.buffer, p.print.tri.buffer] : [])]), ...result.ghosts.map(g => g.positions.buffer)]
  reply({ type: msg.side ? 'side' : 'result', seq: msg.seq, result }, transfer)
}

async function mesh(msg: MeshRequest) {
  const kernel = (await ready).main
  if (!last || last.seq !== msg.evalSeq) return reply({ type: 'mesh', seq: msg.seq, positions: null })
  const chunks: Float32Array[] = []
  for (const id of msg.ids) {
    const node = last.nodes.get(id)
    const solid = node && kernel.worldSolid(node)
    if (!solid) continue
    chunks.push(triangles(solid, []).positions)
    solid.delete()
  }
  const positions = new Float32Array(chunks.reduce((n, c) => n + c.length, 0))
  let o = 0
  for (const c of chunks) { positions.set(c, o); o += c.length }
  reply({ type: 'mesh', seq: msg.seq, positions }, [positions.buffer])
}
