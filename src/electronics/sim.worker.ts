// Circuit simulator worker: parses and simulates a netlist off the UI thread. simulate() never
// yields, so a newer run can't reach a busy worker: the page terminates it and starts a fresh one.
import { simulate, type SimOutput } from './sim'
import { parseNetlist } from './spice'

export type SimRequest = { seq: number; text: string; maxPoints: number }
export type SimReply = { seq: number; output: SimOutput }

/** Every vector's buffer, once each (a transfer list with a repeat throws). */
function buffers(o: SimOutput): ArrayBuffer[] {
  const out = new Set<ArrayBuffer>()
  const add = (a: Float64Array) => { if (a.buffer instanceof ArrayBuffer) out.add(a.buffer) }
  for (const r of o.results) {
    if (r.kind === 'dc') { add(r.sweep.values); r.traces.forEach(t => add(t.values)) }
    else if (r.kind === 'tran') { add(r.time); r.traces.forEach(t => add(t.values)) }
    else if (r.kind === 'ac') { add(r.freq); r.traces.forEach(t => { add(t.re); add(t.im) }) }
  }
  return [...out]
}

export function run(text: string, maxPoints: number): SimOutput {
  const t0 = performance.now()
  try {
    const n = parseNetlist(text)
    if (n.errors.length) return { results: [], errors: n.errors, warnings: n.warnings, ms: performance.now() - t0 }
    return simulate(n, { maxPoints })
  } catch (e) {
    return { results: [], errors: [{ message: `simulator failed: ${(e as Error).message ?? String(e)}` }], warnings: [], ms: performance.now() - t0 }
  }
}

if (typeof WorkerGlobalScope !== 'undefined') {
  self.onmessage = (e: MessageEvent<SimRequest>) => {
    const output = run(e.data.text, e.data.maxPoints)
    ;(self as unknown as Worker).postMessage({ seq: e.data.seq, output } satisfies SimReply, buffers(output))
  }
}
