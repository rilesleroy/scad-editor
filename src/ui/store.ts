// App state (signals), the kernel worker bridge, and the project file API.
import { signal } from '@preact/signals'
import type { Span } from '../lang/ast'
import type { EvalResult, TreeNode } from '../kernel/run'
import type { EvalRequest, MeshRequest, WorkerReply } from '../kernel/worker'
import { catalogMasses, parseCatalog, type Catalog } from '../analysis/bom'
import { bomCsv, partsBom, shoppingList } from '../analysis/bom'
import { extractParams, formatParam, type ParamValue } from '../lang/params'
import { parse } from '../lang/parser'
import { binaryStl, parseStl } from './stl'
import { strToU8, zipSync } from 'fflate'

export const files = signal<string[]>([])
export const dirs = signal<string[]>([])
export const active = signal<string | null>(null)
export const text = signal('') // editor buffer of the active file
export const dirty = signal(false)
export const conflict = signal(false) // file changed on disk while the buffer had edits
export const result = signal<EvalResult | null>(null) // latest evaluation, possibly failed
export const shown = signal<{ result: EvalResult; seq: number } | null>(null) // latest good one, on screen
export const highlight = signal<number[]>([]) // selected instance ids
export const busy = signal(false)
export const toast = signal<string | null>(null)
/** An .stl shown in the viewport instead of the model (read-only). */
export const preview = signal<{ path: string; positions: Float32Array; size: number[] } | null>(null)
export const autosave = signal(stored('scad.autosave', 'on') !== 'off')

/** Disk contents of every text file the editor opens (.scad models, .cir/.sp SPICE netlists);
 *  the active file's buffer may differ. */
export const disk = new Map<string, string>()
/** Files the editor opens as text. Only .scad files are models (evaluated to geometry). */
export const TEXT_FILE = /\.(scad|cir|sp)$/i
export const isModel = (p: string | null | undefined): p is string => !!p && /\.scad$/i.test(p) // TEXT_FILE and the servers ignore case
/** KiCad boards (.kicad_pcb) in the project: models read them through pcb_*(). */
export const boards = new Map<string, string>()
/** KiCad schematics (.kicad_sch) in the project, for the Schematic area and the agent. */
export const schematics = new Map<string, string>()
/** Bumped whenever a board or schematic is added, changed or removed (the maps aren't signals). */
export const docsRev = signal(0)
const KICAD = /\.kicad_(pcb|sch)$/i
const kicadMap = (p: string) => (/\.kicad_pcb$/i.test(p) ? boards : schematics)

/** Edits while no Code area is open (maximized 3D view, a workspace without code): the buffer
 *  still changes, is evaluated and autosaved, exactly as the editor's onChange would do. */
const detached = {
  focus: () => {},
  select: (_span: Span) => {},
  setDoc(t: string, external = false) {
    text.value = t
    dirty.value = !external && t !== disk.get(active.value ?? '')
    scheduleEval()
    if (dirty.value) scheduleSave()
  },
  replace(span: Span, r: string) { editor.setDoc(text.value.slice(0, span.start) + r + text.value.slice(span.end)) },
}

/** Set by the Editor component while one is mounted. */
export const editor = { ...detached }
export const detachEditor = () => { Object.assign(editor, detached) }

/** Set by the viewport: base64 PNG of the model from the given views. */
export const view = {
  snapshot: (_views: string[]): string | null => null,
}

function stored(key: string, fallback: string) {
  try { return localStorage.getItem(key) ?? fallback } catch { return fallback }
}

// --- kernel worker -----------------------------------------------------------

const worker = new Worker(new URL('../kernel/worker.ts', import.meta.url), { type: 'module' })
let seq = 0
let meshSeq = 0
const meshWaiters = new Map<number, (p: Float32Array | null) => void>()
const evalWaiters: { seq: number; resolve: (r: EvalResult) => void }[] = []
/** The last evaluations, newest last, for the Performance area. */
export type EvalRecord = { at: number; file: string; ok: boolean; evalMs: number; geomMs: number; tris: number; nodes: number; misses: number; hits: number }
export const evalLog = signal<EvalRecord[]>([])

/** Replies below this seq belong to a file that is no longer open. */
let openSeq = 0

worker.onmessage = (e: MessageEvent<WorkerReply>) => {
  const m = e.data
  if (m.type === 'mesh') return meshWaiters.get(m.seq)?.(m.positions)
  busy.value = m.seq !== seq
  if (m.seq >= openSeq) {
    const st = m.result.stats
    evalLog.value = [...evalLog.value.slice(-199), { at: Date.now(), file: active.value ?? '', ok: m.result.ok, evalMs: st.evalMs, geomMs: st.geomMs, tris: st.tris, nodes: st.nodes, misses: st.misses, hits: st.hits }]
    result.value = m.result
    if (m.result.ok) {
      highlight.value = remapSelection(shown.value?.result.tree, m.result.tree, highlight.value)
      shown.value = { result: m.result, seq: m.seq }
    }
  }
  // the worker coalesces edits, so a reply answers every request up to its seq
  for (let i = evalWaiters.length - 1; i >= 0; i--) {
    if (evalWaiters[i].seq <= m.seq) { evalWaiters[i].resolve(m.result); evalWaiters.splice(i, 1) }
  }
}

/** Instance ids are per evaluation: carry a selection over to the new tree by call site and label
 *  (the k-th instance from the same call), dropping instances that no longer exist. */
function remapSelection(before: TreeNode | null | undefined, after: TreeNode | null, ids: number[]): number[] {
  if (!ids.length) return ids
  if (!before || !after) return []
  const keys = (t: TreeNode) => {
    const seen = new Map<string, number>(), byId = new Map<number, string>(), byKey = new Map<string, number>()
    const visit = (n: TreeNode) => {
      const site = `${n.site?.file}:${n.site?.start}:${n.label}`
      const k = seen.get(site) ?? 0
      seen.set(site, k + 1)
      byId.set(n.id, `${site}#${k}`)
      byKey.set(`${site}#${k}`, n.id)
      n.children.forEach(visit)
    }
    visit(t)
    return { byId, byKey }
  }
  const old = keys(before).byId, neu = keys(after).byKey
  return ids.flatMap(id => { const k = old.get(id); const n = k === undefined ? undefined : neu.get(k); return n === undefined ? [] : [n] })
}

export function evaluate(): number {
  const entry = active.value
  if (!isModel(entry)) return seq // a netlist: the Circuit area runs it
  busy.value = true
  const req: EvalRequest = { type: 'eval', seq: ++seq, files: { ...Object.fromEntries(boards), ...Object.fromEntries(disk), [entry]: text.value }, entry, masses: catalogMasses(catalog.value ?? new Map()) }
  worker.postMessage(req)
  return seq
}

/** Evaluate now and wait for the result. */
export function evalNow(): Promise<EvalResult | null> {
  if (!isModel(active.value)) return Promise.resolve(null)
  const s = evaluate()
  return new Promise(resolve => evalWaiters.push({ seq: s, resolve }))
}

let timer: ReturnType<typeof setTimeout> | undefined
export function scheduleEval(ms = 100) {
  clearTimeout(timer)
  timer = setTimeout(evaluate, ms)
}

/** World-space triangles for some instances of the geometry on screen. */
export function meshFor(ids: number[]): Promise<Float32Array | null> {
  const s = ++meshSeq
  const req: MeshRequest = { type: 'mesh', seq: s, evalSeq: shown.value?.seq ?? -1, ids }
  return new Promise(res => {
    meshWaiters.set(s, p => { meshWaiters.delete(s); res(p) })
    worker.postMessage(req)
  })
}

// --- files -------------------------------------------------------------------

const url = (p: string) => `/api/file?path=${encodeURIComponent(p)}`
/** Buying data the BOM joins vitamins against (hardware/parts/catalog.csv: the project root is hardware/). */
export const CATALOG = 'parts/catalog.csv'

/** null until read; empty when the project has no readable catalog. Its mass_g column reaches mass() in checks. */
export const catalog = signal<Catalog | null>(null)
export async function loadCatalog() {
  catalog.value = await readFile(CATALOG).then(parseCatalog, () => new Map())
  scheduleEval(30)
}

export async function readFile(p: string) {
  const r = await fetch(url(p))
  if (!r.ok) throw new Error(await r.text())
  // CodeMirror counts every line break as one character; keep offsets identical everywhere
  return (await r.text()).replace(/\r\n?/g, '\n')
}

/** Text being written by this page, so the watcher's echo of our own write isn't taken for an outside edit. */
const writing = new Map<string, string>()

/** `create`: refuse to overwrite an existing file. */
export async function writeFile(p: string, body: string | Blob, create = false) {
  if (typeof body === 'string') writing.set(p, body)
  try {
    const r = await fetch(url(p) + (create ? '&create=1' : ''), { method: 'PUT', body })
    if (!r.ok) throw new Error(await r.text())
  } finally {
    if (writing.get(p) === body) writing.delete(p)
  }
}

/** Re-read the file tree; load new text files, forget deleted ones. */
export async function refreshTree() {
  const r: { files: string[]; dirs: string[] } = await fetch('/api/files').then(x => x.json())
  files.value = r.files
  dirs.value = r.dirs
  const scad = new Set(r.files.filter(f => TEXT_FILE.test(f)))
  for (const f of [...disk.keys()]) if (!scad.has(f)) disk.delete(f)
  if (preview.value && !r.files.includes(preview.value.path)) preview.value = null
  await Promise.all([...scad].filter(f => !disk.has(f)).map(async f => disk.set(f, await readFile(f))))
  const docs = new Set(r.files.filter(f => KICAD.test(f)))
  let changed = false
  for (const m of [boards, schematics]) for (const f of [...m.keys()]) if (!docs.has(f)) { m.delete(f); changed = true }
  const added = [...docs].filter(f => !kicadMap(f).has(f))
  await Promise.all(added.map(async f => kicadMap(f).set(f, await readFile(f))))
  if (added.length || changed) docsRev.value++
  if (added.some(f => /\.kicad_pcb$/i.test(f))) scheduleEval(30) // a model may have been waiting for this board
}

export async function loadProject() {
  await refreshTree()
  void loadCatalog()
  const want = decodeURIComponent(location.hash.slice(1))
  open(disk.has(want) ? want : files.value.find(isModel) ?? null)
}

async function api(path: string, method: string) {
  const r = await fetch(path, { method })
  if (!r.ok) throw new Error(await r.text())
}

export async function createFile(p: string, body?: string) {
  if (disk.has(p)) throw new Error(`${p} already exists`)
  const name = p.split('/').pop()!.replace(/\.scad$/i, '')
  await writeFile(p, body ?? (isModel(p) ? `// ${name}\n$fn = 48;\n\npart("${name}") cube([20, 20, 10]);\n` : ''), true)
  await refreshTree()
  open(p)
}

/** Copy a .scad file (with any unsaved edits) and open the copy. */
export async function duplicate(from: string, to: string) {
  const src = fileText(from)
  if (src === undefined) throw new Error(`no such file: ${from}`)
  await writeFile(to, src, true)
  await refreshTree()
  open(to)
}

export async function createFolder(p: string) {
  await api(`/api/mkdir?path=${encodeURIComponent(p)}`, 'POST')
  await refreshTree()
}

/** Rename or move a file or folder; the open file follows if it moved. */
export async function move(from: string, to: string) {
  const inside = !!active.value && (active.value === from || active.value.startsWith(from + '/'))
  // saving now would overwrite the outside change the conflict banner is asking about
  if (inside && conflict.value) throw new Error(`${active.value} changed on disk; choose "Load disk version" or "Keep mine" first`)
  if (inside && dirty.value) await save()
  await api(`/api/move?from=${encodeURIComponent(from)}&to=${encodeURIComponent(to)}`, 'POST')
  const was = active.value
  await refreshTree()
  if (was && (was === from || was.startsWith(from + '/'))) {
    active.value = null // force a reload under the new name
    dirty.value = false
    open(to + was.slice(from.length))
  }
}

export async function remove(p: string) {
  // a pending autosave would write the file straight back
  if (active.value === p || active.value?.startsWith(p + '/')) clearTimeout(saveTimer)
  await api(`/api/file?path=${encodeURIComponent(p)}`, 'DELETE')
  const wasOpen = active.value === p
  await refreshTree()
  if (wasOpen) {
    dirty.value = false
    active.value = null
    open(files.value.find(isModel) ?? null)
  }
}

/** Write STL files for the open file's printed parts next to it, in print pose: <name>.stl for a single
 *  unnamed part, else <name>_<part path>.stl. Vitamins are bought, never exported. Uses only a successful,
 *  current evaluation. */
export async function exportStl(only?: string): Promise<string[]> {
  const file = active.value
  if (file && !isModel(file)) throw new Error(`${file} is a netlist, not a model: nothing to export`)
  const r = await evalNow() // the geometry of the text as it is now, not an earlier evaluation
  if (!file || !r || active.value !== file) throw new Error('no file is open')
  if (!r.ok) throw new Error(`${file} has errors; fix them before exporting`)
  const printed = r.parts.filter(p => p.kind === 'printed')
  const parts = printed.filter(p => !only || p.name === only)
  if (!parts.length) throw new Error(only ? `no printed part named "${only}" (printed parts: ${printed.map(p => p.name).join(', ') || 'none'})` : 'nothing to export')
  const base = file.replace(/\.scad$/i, '')
  const written: string[] = []
  for (const p of parts) {
    const out = printed.length === 1 && p.name === 'main' ? `${base}.stl` : `${base}_${p.name.replace(/[^\w.-]+/g, '_')}.stl`
    await writeFile(out, new Blob([binaryStl((p.print ?? p).positions)])) // always the print pose
    written.push(out)
  }
  await refreshTree()
  if (preview.value && written.includes(preview.value.path)) await previewStl(preview.value.path) // show the new mesh
  return written
}

/** Build and download a .zip of the project: every source file (models, PCBs, schematics, netlists,
 *  catalog) plus the open model's exported artifacts — print-pose STLs, BOM CSV, and shopping list. */
export async function exportProjectZip(only?: string): Promise<string> {
  const file = active.value
  if (!file) throw new Error('no file is open')
  const tree = await fetch('/api/files').then(r => r.json())
  const entries: Record<string, Uint8Array> = {}
  // every text/source file, preserving relative paths
  for (const p of tree.files as string[]) {
    try {
      const buf = await (await fetch(url(p))).arrayBuffer()
      entries[p] = new Uint8Array(buf)
    } catch { /* skip unreadable */ }
  }
  // model artifacts (only when the open file is a model with geometry)
  if (isModel(file)) {
    const r = await evalNow()
    if (r?.ok) {
      const base = file.replace(/\.scad$/i, '')
      const printed = r.parts.filter(p => p.kind === 'printed')
      const parts = printed.filter(p => !only || p.name === only)
      for (const p of parts) {
        const name = printed.length === 1 && p.name === 'main' ? `${base}.stl` : `${base}_${p.name.replace(/[^\w.-]+/g, '_')}.stl`
        entries[`exports/stl/${name.split('/').pop()}`] = new Uint8Array(binaryStl((p.print ?? p).positions))
      }
      const bom = partsBom(r.parts, catalog.value ?? undefined)
      const csvBase = base.split('/').pop()!
      entries[`exports/bom/${csvBase}_bom.csv`] = strToU8(bomCsv(bom))
      entries[`exports/bom/${csvBase}_shopping.txt`] = strToU8(shoppingList(bom))
    }
  }
  const zip = zipSync(entries)
  const out = `${(file.split('/').pop() ?? 'project').replace(/\.scad$/i, '')}_project.zip`
  const a = document.createElement('a')
  a.href = URL.createObjectURL(new Blob([zip], { type: 'application/zip' }))
  a.download = out
  a.click()
  URL.revokeObjectURL(a.href)
  return out
}

/** Make `p` the open file. Resolves false if it stayed on the current one (the user kept unsaved
 *  edits, or autosaving them failed). Switches synchronously when nothing needs saving. */
export function open(p: string | null): Promise<boolean> {
  if (p === active.value) return Promise.resolve(true)
  if (dirty.value) {
    const from = active.value
    const stay = () => { history.replaceState(null, '', `#${from ?? ''}`); return false }
    // with autosave, switch only once the edits are safely on disk
    if (autosave.value && !conflict.value) {
      return save().then(() => open(p), e => { flash(`autosave failed, staying on ${from}: ${(e as Error).message}`); return stay() })
    }
    if (!confirm(`Discard unsaved changes to ${from}?`)) return Promise.resolve(stay())
  }
  active.value = p
  text.value = p ? disk.get(p) ?? '' : ''
  dirty.value = conflict.value = false
  highlight.value = []
  openSeq = seq + 1 // replies still on their way are for the previous file
  shown.value = result.value = null
  history.replaceState(null, '', p ? `#${p}` : '#')
  editor.setDoc(text.value)
  evaluate()
  return Promise.resolve(true)
}

addEventListener('hashchange', () => {
  const p = decodeURIComponent(location.hash.slice(1))
  if (disk.has(p)) open(p)
})

export async function save() {
  const p = active.value
  if (!p) return
  const t = text.value
  await writeFile(p, t)
  disk.set(p, t)
  // the user may have typed, or opened another file, while the write was in flight
  if (active.value === p && text.value === t) dirty.value = conflict.value = false
  else if (active.value !== p) scheduleEval(30) // the open file may include this one
}

let saveTimer: ReturnType<typeof setTimeout> | undefined
/** Save shortly after the last edit, if autosave is on (never over a disk conflict). */
export function scheduleSave(ms = 800) {
  clearTimeout(saveTimer)
  if (!autosave.value) return
  saveTimer = setTimeout(() => {
    if (dirty.value && !conflict.value) save().catch(e => flash(`autosave failed: ${e.message}`))
  }, ms)
}

export function setAutosave(on: boolean) {
  autosave.value = on
  try { localStorage.setItem('scad.autosave', on ? 'on' : 'off') } catch { /* private mode */ }
  scheduleSave(0)
}

addEventListener('beforeunload', e => { if (dirty.value) e.preventDefault() })

let previewSeq = 0 // the newest choice wins, however long an earlier STL takes to load

export function clearPreview() {
  previewSeq++
  preview.value = null
}

export async function previewStl(p: string) {
  const seq = ++previewSeq
  const r = await fetch(url(p))
  if (!r.ok) throw new Error(await r.text())
  const positions = parseStl(await r.arrayBuffer())
  if (seq !== previewSeq) return
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity]
  for (let i = 0; i < positions.length; i++) { lo[i % 3] = Math.min(lo[i % 3], positions[i]); hi[i % 3] = Math.max(hi[i % 3], positions[i]) }
  preview.value = { path: p, positions, size: positions.length ? hi.map((h, i) => h - lo[i]) : [0, 0, 0] }
}

/** Current text of a project file: the editor buffer for the open file, else the saved copy. */
export function fileText(p: string): string | undefined {
  return p === active.value ? text.value : disk.get(p)
}

/** Write a .scad file on behalf of the agent: saved immediately, shown in the editor if open
 *  (as one undoable change), and re-evaluated. `edit` narrows the change to one span. */
// --- agent edits ---------------------------------------------------------------

let journal: Map<string, string | null> | null = null
/** Start recording the agent's writes: path → its text before the first write (null = new file). */
export function beginJournal() { journal = new Map() }
export function endJournal() { const j = journal ?? new Map<string, string | null>(); journal = null; return j }

/** Put files back the way a journal recorded them. */
export async function revert(j: Map<string, string | null>) {
  for (const [p, before] of j) {
    if (before !== null) await applyFile(p, before)
    else if (disk.has(p)) await remove(p)
  }
  await evalNow()
}

export async function applyFile(p: string, next: string, edit?: { span: Span; text: string }) {
  if (p === active.value && conflict.value) throw new Error(`${p} changed on disk while the editor had unsaved edits; ask the user to choose "Load disk version" or "Keep mine" first`)
  const before = fileText(p)
  if (p === active.value) {
    // update the editor before awaiting anything, while the offsets still match its document
    if (edit) editor.replace(edit.span, edit.text)
    else editor.setDoc(next, true)
    text.value = next
  }
  // a file we hold no copy of is only ever created, never overwritten: its old text couldn't be undone
  // (e.g. "Foo.scad" naming an existing foo.scad on a case-insensitive disk)
  await writeFile(p, next, before === undefined)
  if (journal && !journal.has(p)) journal.set(p, before ?? null) // only writes that happened can be undone
  disk.set(p, next)
  if (!files.value.includes(p)) files.value = [...files.value, p].sort()
  if (p === active.value) dirty.value = text.value !== next // stays set if the user typed during the save
}

// Parameters panel edits to an included file (dims.scad from zyn_node.scad): written there at once and the model
// re-run. One write at a time, in order, and only the latest value of each (a dragged slider fires dozens); each
// finds the assignment afresh, since the write before may have changed the text's length.
let paramWrites = Promise.resolve()
const paramNext = new Map<string, ParamValue>()
export function setIncludedParam(file: string, name: string, v: ParamValue): Promise<void> {
  const key = `${file}\0${name}`, queued = paramNext.has(key)
  paramNext.set(key, v)
  if (queued) return paramWrites
  return (paramWrites = paramWrites.then(async () => {
    const value = paramNext.get(key)!
    paramNext.delete(key)
    const t = fileText(file)
    const p = t === undefined ? undefined : extractParams(parse(t, file).stmts, t).find(x => x.name === name)
    if (!p) throw new Error(`${name} is no longer a parameter in ${file}`)
    await applyFile(file, t!.slice(0, p.span.start) + formatParam(value) + t!.slice(p.span.end))
    scheduleEval()
  }).catch(e => flash((e as Error).message)))
}

export function flash(msg: string) {
  toast.value = msg
  setTimeout(() => { if (toast.value === msg) toast.value = null }, 3000)
}

// hot reload: any editor (Claude Code, VS Code, vim) saving a .scad re-runs the model
async function onFileEvent({ path, kind }: { path: string; kind: string }) {
  // a board changed: models built around it re-evaluate
  if (KICAD.test(path)) {
    const m = kicadMap(path)
    if (kind === 'unlink') m.delete(path)
    else {
      let t: string
      try { t = await readFile(path) } catch { return }
      if (m.get(path) === t) return // unchanged: a resync replays every document we hold
      m.set(path, t)
    }
    docsRev.value++
    if (m === boards) scheduleEval(30)
    return
  }
  if (kind === 'unlink') {
    disk.delete(path)
    files.value = files.value.filter(f => f !== path)
    return
  }
  let t: string
  try { t = await readFile(path) } catch { return } // gone again already; a tree event follows
  if (!files.value.includes(path)) files.value = [...files.value, path].sort()
  if (disk.get(path) === t || writing.get(path) === t) return // nothing new, or our own write landing
  disk.set(path, t)
  if (path === active.value) {
    if (!dirty.value) { if (t !== text.value) editor.setDoc(t, true) }
    else if (t !== text.value) conflict.value = true
  }
  scheduleEval(30)
}

// file events: Vite's HMR channel under the Node dev server, Server-Sent Events from the Rust server
if (import.meta.hot) {
  import.meta.hot.on('scad:file', onFileEvent)
  import.meta.hot.on('scad:tree', () => { void refreshTree() })
} else {
  // after a reconnect (server restart) or when the server dropped events, re-read everything we hold
  const resync = async () => {
    await refreshTree()
    // boards and schematics too: refreshTree only loads ones it hasn't seen
    for (const f of [...disk.keys(), ...boards.keys(), ...schematics.keys()]) void onFileEvent({ path: f, kind: 'change' })
  }
  let events: EventSource | null = null
  const connect = () => {
    if (events) return
    events = new EventSource('/api/events')
    events.addEventListener('scad:file', e => { void onFileEvent(JSON.parse((e as MessageEvent).data)) })
    events.addEventListener('scad:tree', () => { void refreshTree() })
    events.addEventListener('scad:resync', () => { void resync() })
    events.addEventListener('open', () => { if (files.value.length) void resync() })
  }
  // An open stream holds one of the browser's 6 connections to this server, so background tabs
  // let theirs go after a minute (and resync when they come back), unless agent work is running.
  let idle: ReturnType<typeof setTimeout> | undefined
  addEventListener('visibilitychange', () => {
    clearTimeout(idle)
    if (!document.hidden) return connect()
    idle = setTimeout(() => {
      if (!document.hidden || holdEvents > 0) return
      events?.close()
      events = null
    }, 60_000)
  })
  connect()
}

/** While > 0 (an agent run), the file-event stream stays open even in a background tab. */
let holdEvents = 0
export const holdFileEvents = () => { holdEvents++; return () => { holdEvents-- } }

export function takeDisk() {
  const p = active.value
  if (!p) return
  dirty.value = conflict.value = false
  editor.setDoc(disk.get(p) ?? '', true)
}

// --- tree helpers --------------------------------------------------------------

/** Instances created by the innermost call in the active file that contains `pos`. */
export function instancesAt(t: TreeNode | null | undefined, file: string, pos: number): number[] {
  let best: { len: number; start: number; ids: number[] } | null = null
  const visit = (n: TreeNode) => {
    const s = n.site
    if (s && s.file === file && s.start <= pos && pos <= s.end && n.op !== 'root') {
      const len = s.end - s.start
      if (!best || len < best.len) best = { len, start: s.start, ids: [n.id] }
      else if (len === best.len && s.start === best.start) best.ids.push(n.id)
    }
    n.children.forEach(visit)
  }
  if (t) visit(t)
  return best ? (best as { ids: number[] }).ids : []
}

const hasPart = (n: TreeNode): boolean => !!n.part || n.children.some(hasPart)
/** The instances of a part path (part() or vitamin() nodes), for highlight. `main` has no node: it is the
 *  geometry outside every part(), split off the way run.ts does (not under a %, not a cut_into()). */
export function partInstances(t: TreeNode | null | undefined, path: string): number[] {
  const out: number[] = []
  const visit = (n: TreeNode) => { if (n.part === path) out.push(n.id); n.children.forEach(visit) }
  const loose = (n: TreeNode) => { for (const c of n.children) if (!c.part && !c.mod.includes('%') && c.op !== 'cut') hasPart(c) ? loose(c) : out.push(c.id) }
  if (t) visit(t)
  if (t && path === 'main' && !out.length) loose(t)
  return out
}
