// Analysis worker: voxel thermal solves and wall-thickness maps, off the UI thread.
// Use one seq counter for both job types: a newer seq (or a cancel) supersedes the running job of
// its type only (the thermal solve yields between progress reports, so the newer message gets in).
import { exposedArea, solveThermal, surfaceTemps, wallThickness, type Thickness, type ThermalResult, type ThermalSettings } from './thermal'
import { exterior, voxelize, type Grid } from './voxel'

/** positions: world mm triangle soup; material: an id from MATERIALS (guessMaterial(name) is a fair default). */
export type AnalysisPart = { name: string; positions: Float32Array; material: string }
export type ThermalJobSettings = Omit<ThermalSettings, 'materials' | 'exposedArea' | 'outside' | 'progress' | 'shouldStop'>
  & { cell?: number; maxCells?: number } // voxel size in mm (auto when omitted) and budget

export type ThermalRequest = { type: 'thermal'; seq: number; parts: AnalysisPart[]; settings: ThermalJobSettings }
export type ThicknessRequest = { type: 'thickness'; seq: number; parts: { name: string; positions: Float32Array }[]; cell?: number; maxCells?: number }
export type CancelRequest = { type: 'cancel'; seq: number; of: 'thermal' | 'thickness' }
export type AnalysisRequest = ThermalRequest | ThicknessRequest | CancelRequest

/** ThermalResult plus the grid it lives on and °C per vertex of each part (same order as the request). */
export type ThermalJobResult = ThermalResult & { grid: Grid; surface: Float32Array[] }
export type ThicknessJobResult = { cell: number; parts: Thickness[] }

export type AnalysisReply =
  | { type: 'progress'; seq: number; stage: 'voxelize' | 'solve' | 'surface'; fraction: number }
  | { type: 'thermal'; seq: number; result: ThermalJobResult }
  | { type: 'thickness'; seq: number; result: ThicknessJobResult }
  | { type: 'error'; seq: number; message: string }

type Progress = (stage: 'voxelize' | 'solve' | 'surface', fraction: number) => void | Promise<void>

export async function thermalJob(req: ThermalRequest, progress: Progress = () => {}, shouldStop = () => false): Promise<ThermalJobResult> {
  const { cell, maxCells, ...settings } = req.settings
  await progress('voxelize', 0)
  const grid = voxelize(req.parts, { cell, maxCells })
  const tol = settings.tol ?? 1e-8, ext = exterior(grid)
  const result = await solveThermal(grid, {
    ...settings,
    materials: req.parts.map(p => p.material),
    outside: ext,
    exposedArea: req.parts.map(p => exposedArea(p.positions, grid, ext)),
    // residual falls roughly geometrically, so log scale reads as linear progress
    progress: (_, res) => progress('solve', Math.min(1, Math.max(0, Math.log(res) / Math.log(tol)))),
    shouldStop,
  })
  await progress('surface', 0)
  const surface = req.parts.map((p, i) => surfaceTemps(p.positions, grid, result.T, i))
  return { ...result, grid, surface }
}

export async function thicknessJob(req: ThicknessRequest, progress: Progress = () => {}, shouldStop = () => false): Promise<ThicknessJobResult> {
  await progress('voxelize', 0)
  const grid = voxelize(req.parts, { cell: req.cell, maxCells: req.maxCells })
  const parts: Thickness[] = []
  for (const [i, p] of req.parts.entries()) {
    await progress('surface', i / req.parts.length)
    if (shouldStop()) throw Object.assign(new Error('thickness cancelled'), { name: 'AbortError' })
    parts.push(wallThickness(p.positions, grid, i))
  }
  return { cell: grid.cell, parts }
}

const latest = { thermal: -1, thickness: -1 }
const reply = (msg: AnalysisReply, transfer: Transferable[] = []) => (self as unknown as Worker).postMessage(msg, transfer)
const tick = () => new Promise(r => setTimeout(r))

async function handle(msg: AnalysisRequest) {
  if (msg.type === 'cancel') { latest[msg.of] = msg.seq; return }
  latest[msg.type] = msg.seq
  const stale = () => latest[msg.type] !== msg.seq
  const progress: Progress = async (stage, fraction) => {
    reply({ type: 'progress', seq: msg.seq, stage, fraction })
    await tick() // let a newer request in
  }
  try {
    if (msg.type === 'thermal') {
      const result = await thermalJob(msg, progress, stale)
      if (!stale()) reply({ type: 'thermal', seq: msg.seq, result },
        [result.T.buffer, result.grid.label.buffer, ...result.surface.map(s => s.buffer)])
    } else {
      const result = await thicknessJob(msg, progress, stale)
      if (!stale()) reply({ type: 'thickness', seq: msg.seq, result }, result.parts.map(p => p.thickness.buffer))
    }
  } catch (err) {
    if (!stale() && (err as Error).name !== 'AbortError') reply({ type: 'error', seq: msg.seq, message: (err as Error).message ?? String(err) })
  }
}

// only wire up inside a worker, so tests can import the jobs
if (typeof WorkerGlobalScope !== 'undefined') self.onmessage = (e: MessageEvent<AnalysisRequest>) => void handle(e.data)
