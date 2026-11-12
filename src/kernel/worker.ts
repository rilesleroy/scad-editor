// Kernel worker: owns the Manifold WASM heap and the geometry cache.
import Module from 'manifold-3d'
import wasmUrl from 'manifold-3d/manifold.wasm?url'
import type { Node } from '../lang/eval'
import { isAborted, Kernel, triangles } from './geometry'
import { evaluateAsync, type EvalResult } from './run'

/** masses: the catalog's mass_g by id, for mass() and cog() in checks. side: a one-off evaluation (a part.json
 *  module exported on its own) that never replaces the model on screen, coalesces with it, or touches its cache */
export type EvalRequest = { type: 'eval'; seq: number; files: Record<string, string>; entry: string; masses?: Record<string, number>; side?: boolean }
export type MeshRequest = { type: 'mesh'; seq: number; evalSeq: number; ids: number[] }
/** bodies on demand: count the parts the parts panel shows, without making every evaluation decompose them */
export type BodiesRequest = { type: 'bodies'; seq: number; evalSeq: number; names: string[] }
export type BodiesReply = { type: 'bodies'; seq: number; bodies: Record<string, number | null> }
export type WorkerReply =
  | { type: 'result' | 'side'; seq: number; result: EvalResult }
  | { type: 'mesh'; seq: number; positions: Float32Array | null }
  | { type: 'bodies'; seq: number; bodies: Record<string, number | null> }

export type Kernels = { main: Kernel; side: Kernel }
export type KernelMessage = EvalRequest | MeshRequest | BodiesRequest
type Last = { seq: number; nodes: Map<number, Node>; bodyCount?: (name: string) => number | undefined; dispose?: () => void }
type Post = (msg: WorkerReply | BodiesReply, transfer?: Transferable[]) => void

const failure = (err: unknown): EvalResult => ({
  ok: false,
  diags: [{ severity: 'error', message: `internal error: ${(err as Error)?.stack ?? String(err)}`, span: null }],
  echo: [], tree: null, parts: [], ghosts: [], checks: [],
  stats: { evalMs: 0, geomMs: 0, nodes: 0, hits: 0, misses: 0, tris: 0 },
})

/** The worker's state machine, with the wasm boot and the reply channel injected so it can be tested in Node. */
export function makeKernelWorker(boot: () => Promise<Kernels>, post: Post) {
  let ready: Promise<Kernels> | null = null
  /** A failed wasm load must not wedge the worker: clear it so the next request retries, and let the caller report. */
  const kernels = (): Promise<Kernels> => (ready ??= boot()).catch(e => { ready = null; throw e })

  let pending: EvalRequest | null = null
  const sides: EvalRequest[] = []
  let scheduled = false
  /** newest main seq: anything older is superseded and stops at its next isCancelled() check */
  let latest = -1
  let last: Last | null = null

  function onMessage(msg: KernelMessage) {
    if (msg.type === 'eval') {
      // edits that arrive while we're busy coalesce: only the newest gets evaluated; side ones all run, after it
      if (msg.side) sides.push(msg)
      else { latest = msg.seq; pending = msg }
      if (!scheduled) { scheduled = true; setTimeout(flush) }
    } else if (msg.type === 'bodies') void countBodies(msg)
    else void mesh(msg).catch(() => post({ type: 'mesh', seq: msg.seq, positions: null }))
  }

  /** One flush, with a finally that never leaves the scheduler stuck (a wasm rejection used to wedge it forever). */
  async function flush() {
    try {
      await flushOnce()
    } catch (err) {
      scheduled = false
      const msg = pending ?? sides.shift()
      pending = null
      if (msg) post({ type: msg.side ? 'side' : 'result', seq: msg.seq, result: failure(err) })
    } finally {
      if (!scheduled && (pending || sides.length)) { scheduled = true; setTimeout(flush) }
    }
  }

  async function flushOnce() {
    let k: Kernels
    try {
      k = await kernels()
    } catch (err) {
      scheduled = false
      const msg = pending ?? sides.shift()
      pending = null
      if (msg) post({ type: msg.side ? 'side' : 'result', seq: msg.seq, result: failure(err) })
      return
    }
    scheduled = false
    await new Promise(r => setTimeout(r)) // let edits queued behind the previous evaluation coalesce first
    const msg = pending ?? sides.shift()
    pending = null
    if (!msg) return
    if (sides.length) { scheduled = true; setTimeout(flush) }
    const stale = () => !msg.side && msg.seq !== latest
    if (stale()) return
    let result: EvalResult
    try {
      const { nodes, bodyCount, dispose, ...r } = await evaluateAsync(msg.side ? k.side : k.main, msg.files, msg.entry, msg.masses, {
        bodies: false, // the parts panel asks for just the parts it shows (bodies message)
        isCancelled: msg.side ? undefined : () => msg.seq !== latest,
      })
      if (stale()) { dispose?.(); return } // finished after being superseded: nobody will see it
      if (msg.side || !r.ok) dispose?.() // side results aren't kept, so nothing will ask them for bodies
      else { last?.dispose?.(); last = { seq: msg.seq, nodes, bodyCount, dispose } }
      result = r
    } catch (err) {
      // a superseded evaluation is expected to abort: drop its reply silently
      if (isAborted(err) || stale()) return
      result = failure(err)
    }
    if (stale()) return
    const transfer = [...result.parts.flatMap(p => [p.positions.buffer, p.tri.buffer, ...(p.print ? [p.print.positions.buffer, p.print.tri.buffer] : [])]), ...result.ghosts.map(g => g.positions.buffer)]
    post({ type: msg.side ? 'side' : 'result', seq: msg.seq, result }, transfer)
  }

  /** Count bodies for the parts on screen, one part at a time so a keystroke can still supersede the batch. */
  let bodiesSeq = -1
  async function countBodies(msg: BodiesRequest) {
    bodiesSeq = Math.max(bodiesSeq, msg.seq)
    const bodies: Record<string, number | null> = {}
    for (const name of msg.names) {
      if (bodiesSeq !== msg.seq) return // a newer bodies request superseded this one
      if (!last || last.seq !== msg.evalSeq) { bodies[name] = null; continue }
      try { bodies[name] = last.bodyCount?.(name) ?? null } catch { bodies[name] = null }
      await new Promise(r => setTimeout(r)) // yield between parts
    }
    if (bodiesSeq === msg.seq) post({ type: 'bodies', seq: msg.seq, bodies })
  }

  async function mesh(msg: MeshRequest) {
    const kernel = (await kernels()).main
    if (!last || last.seq !== msg.evalSeq) return post({ type: 'mesh', seq: msg.seq, positions: null })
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
    post({ type: 'mesh', seq: msg.seq, positions }, [positions.buffer])
  }

  return { onMessage }
}

/** side evaluations get their own kernel: its cache sweep would otherwise free geometry the shown model's nodes still use */
const boot = (): Promise<Kernels> => Module({ locateFile: () => wasmUrl }).then(w => { w.setup(); return { main: new Kernel(w), side: new Kernel(w) } })

// only wire up inside a worker, so Node tests can import the factory above
if (typeof WorkerGlobalScope !== 'undefined') {
  const worker = makeKernelWorker(boot, (msg, transfer) => (self as unknown as { postMessage(m: unknown, t?: Transferable[]): void }).postMessage(msg, transfer))
  self.onmessage = (e: MessageEvent<KernelMessage>) => worker.onMessage(e.data)
}
