// Shared state of the electronics areas (PCB, Schematic, Board checks, Circuit): which board and
// schematic are shown, what is selected, and the checks run on the board. Selecting a part anywhere
// selects it everywhere, including in 3D, where lib/pcb.scad draws each part as pcb_part(ref, watts).
import { computed, effect, signal } from '@preact/signals'
import type { TreeNode } from '../kernel/run'
import { normPath } from '../lang/eval'
import { parseBoard, type Board, type Vec2 } from '../lang/kicad'
import { findAreas, toggleArea } from '../ui/areas'
import { enclosurePath, enclosureSource, LIB, PCB_LIB } from '../ui/enclosure'
import { active, boards, createFile, docsRev, files, highlight, isModel, open, schematics, shown, text, writeFile } from '../ui/store'
import { boardRules, connectivity, DEFAULT_RULES, drc, type Connectivity, type Rules, type Violation } from './checks'
import { erc, netlist, parseSchematic, type ErcIssue, type Net, type Schematic } from './schematic'

function stored<T>(key: string, fallback: T): T {
  try { const v = localStorage.getItem(key); return v === null ? fallback : { ...fallback, ...JSON.parse(v) } } catch { return fallback }
}
function keep(key: string, v: unknown) {
  try { localStorage.setItem(key, JSON.stringify(v)) } catch { /* private mode */ }
}

// --- what is shown ------------------------------------------------------------------------------

const picked = stored('scad.electronics', { board: null as string | null, schematic: null as string | null })
/** The board the user picked (null: follow the open model, else the first board). */
export const boardChoice = signal<string | null>(picked.board)
export const schematicChoice = signal<string | null>(picked.schematic)
effect(() => keep('scad.electronics', { board: boardChoice.value, schematic: schematicChoice.value }))

/** The board a model is built around: the first "….kicad_pcb" string in its text, resolved like pcb_*() does. */
function boardOfModel(): string | null {
  const p = active.value
  const m = isModel(p) ? /"([^"\n]+\.kicad_pcb)"/i.exec(text.value) : null
  if (!p || !m) return null
  const dir = p.includes('/') ? p.slice(0, p.lastIndexOf('/') + 1) : ''
  return [normPath(dir + m[1]), normPath(m[1])].find(f => boards.has(f)) ?? null
}

export const boardPath = computed(() => {
  void docsRev.value
  const all = files.value.filter(f => /\.kicad_pcb$/i.test(f))
  const c = boardChoice.value
  return c && all.includes(c) ? c : boardOfModel() ?? all[0] ?? null
})
export const schematicPath = computed(() => {
  void docsRev.value
  const all = files.value.filter(f => /\.kicad_sch$/i.test(f))
  const c = schematicChoice.value
  if (c && all.includes(c)) return c
  // the schematic next to the board, with the same name, else the first
  const b = boardPath.value?.replace(/\.kicad_pcb$/i, '.kicad_sch')
  return (b && all.includes(b) ? b : all[0]) ?? null
})

export const board = computed((): { path: string; board: Board | null; error: string | null } | null => {
  void docsRev.value
  const path = boardPath.value
  const src = path ? boards.get(path) : undefined
  if (!path || src === undefined) return null
  try { return { path, board: parseBoard(src), error: null } } catch (e) { return { path, board: null, error: (e as Error).message } }
})

export const schematic = computed((): { path: string; sch: Schematic | null; nets: Net[]; erc: ErcIssue[]; error: string | null } | null => {
  void docsRev.value
  const path = schematicPath.value
  const src = path ? schematics.get(path) : undefined
  if (!path || src === undefined) return null
  try {
    const sch = parseSchematic(src)
    const nets = netlist(sch)
    return { path, sch, nets, erc: erc(sch, nets), error: null }
  } catch (e) { return { path, sch: null, nets: [], erc: [], error: (e as Error).message } }
})

// --- checks -----------------------------------------------------------------------------------

/** Design rules, remembered per board (a board file's own rules fill in what the user hasn't set). */
export const rules = signal<Rules>(DEFAULT_RULES)
// board.value, not peek: the board text loads after the file list (refreshTree) and changes on disk
// without boardPath changing, and either way its (setup) rules must reach DRC
effect(() => { const p = boardPath.value; const b = board.value?.board; rules.value = stored(`scad.rules:${p}`, { ...DEFAULT_RULES, ...(b ? boardRules(b) : {}) }) })
export function setRules(patch: Partial<Rules>) {
  rules.value = { ...rules.value, ...patch }
  keep(`scad.rules:${boardPath.value}`, rules.value)
}

export const checks = computed((): { violations: Violation[]; conn: Connectivity; ms: number } | null => {
  const b = board.value?.board
  if (!b) return null
  const t0 = performance.now()
  // ponytail: runs on the main thread on every board change; move to a worker if big boards stall typing
  const conn = connectivity(b)
  return { violations: drc(b, rules.value), conn, ms: performance.now() - t0 }
})

// --- selection and cross-probing ------------------------------------------------------------------

/** Selected part reference ("U1"), shared by every electronics area and the 3D views. */
export const selectedRef = signal<string | null>(null)
/** Highlighted net name (KiCad's, e.g. "/SDA"), shared by the PCB and Schematic areas. */
export const selectedNet = signal<string | null>(null)
/** Ask the PCB area to centre on a board point (board coordinates, Y-up). `zoom` is a multiple of the
 *  fit-the-board scale (4 = four times closer than fit). `seq` makes repeats count. */
export const pcbFocus = signal<{ at: Vec2; zoom?: number; seq: number } | null>(null)
/** Ask the Schematic area to centre on a sheet point (sheet coordinates, Y-down). */
export const schFocus = signal<{ at: Vec2; seq: number } | null>(null)
let focusSeq = 0
export const focusPcb = (at: Vec2, zoom?: number) => { pcbFocus.value = { at, zoom, seq: ++focusSeq } }
export const focusSch = (at: Vec2) => { schFocus.value = { at, seq: ++focusSeq } }

const PART = /^pcb_part\("((?:[^"\\]|\\.)*)"/
/** pcb_part instances in the shown model, by reference. */
export const modelParts = computed(() => {
  const out = new Map<string, TreeNode[]>()
  const visit = (n: TreeNode) => {
    const m = PART.exec(n.label)
    if (m) { const l = out.get(m[1]) ?? []; l.push(n); out.set(m[1], l) }
    n.children.forEach(visit)
  }
  const t = shown.value?.result.tree
  if (t) visit(t)
  return out
})

// part selected in an electronics area → the same part selected in 3D. Reads modelParts so a pick made
// before the model evaluates lands once it does. A newly picked ref the model lacks clears 3D's stale
// highlight; a re-evaluation that lacks it leaves 3D's own pick alone.
let lastRef: string | null = null
effect(() => {
  const ref = selectedRef.value, nodes = ref ? modelParts.value.get(ref) : undefined
  const changed = ref !== lastRef
  lastRef = ref
  if (!ref || (!nodes && !changed)) return
  const ids = (nodes ?? []).map(n => n.id)
  if (ids.join() !== highlight.peek().join()) highlight.value = ids
})
// something picked in 3D inside a pcb_part → that part selected in the electronics areas; a 3D pick
// leaving a modelled selected part → deselected, so clicking it again in the PCB/schematic is a change.
// Deferred: an eval reply writes the remapped highlight before the tree it belongs to (store.ts), and
// checking new ids against the old tree would drop the selection on every edit.
let queued = false
effect(() => {
  void highlight.value, modelParts.value
  if (queued) return
  queued = true
  queueMicrotask(() => {
    queued = false
    const ids = new Set(highlight.peek()), parts = modelParts.peek()
    const inside = (n: TreeNode): boolean => ids.has(n.id) || n.children.some(inside)
    for (const [ref, nodes] of parts) if (ids.size && nodes.some(inside)) { if (selectedRef.peek() !== ref) selectedRef.value = ref; return }
    // a ref only on the PCB/schematic survives evals, cursor moves and open()
    const cur = selectedRef.peek()
    if (cur && parts.has(cur)) selectedRef.value = null
  })
})

// --- opening things ---------------------------------------------------------------------------------

/** Show a board in the PCB area (opening one beside the layout if none is open). */
export function showBoard(path: string) {
  boardChoice.value = path
  if (!findAreas('pcb').length) toggleArea('pcb', 0.5)
}
export function showSchematic(path: string) {
  schematicChoice.value = path
  if (!findAreas('schematic').length) toggleArea('schematic', 0.5)
}

/** A board's enclosure model: opened, or made first (with the shared library, if the project lacks it). */
export async function openEnclosure(board: string) {
  const path = enclosurePath(board)
  if (files.value.includes(path)) return void open(path)
  if (!confirm(`Make an enclosure model for ${board}? It will be saved as ${path}.`)) return
  if (!files.value.includes(LIB)) await writeFile(LIB, PCB_LIB, true)
  await createFile(path, enclosureSource(board))
}
