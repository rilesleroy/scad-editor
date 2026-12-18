// App state (signals), the kernel worker bridge, and the project file API.
import { computed, signal } from '@preact/signals'
import type { Span } from '../lang/ast'
import type { EvalResult, PartOut, TreeNode } from '../kernel/run'
import type { EvalRequest, MeshRequest, WorkerReply } from '../kernel/worker'
import { catalogMasses, parseCatalog, type Catalog } from '../analysis/bom'
import { bomCsv, partsBom, shoppingList } from '../analysis/bom'
import { extractParams, formatParam, type ParamValue } from '../lang/params'
import { parse } from '../lang/parser'
import { loadPrefs } from '../agent/prefs'
import { binaryStl, parseStl } from './stl'
import { strToU8, zipSync } from 'fflate'
import { download, loadLS, saveLS } from './util'
import {
  declaredStlPath, definesModule, dirInScope, entryOf, inScope, isManifest, libGroups, modelGroups, moduleSource,
  projectOf, readManifests,
  type ManifestError, type ModelGroup, type PartDecl, type Project,
} from './manifest'

export const files = signal<string[]>([])
export const dirs = signal<string[]>([])
/** The server's readOnly flag: undefined when the server doesn't send it (an old server), true on read-only demos. */
export const filesReadOnly = signal<boolean | undefined>(undefined)
/** Whether the project lifecycle API (/api/project) is available: only when the server says readOnly === false. */
export const projectActionsAvailable = computed(() => filesReadOnly.value === false)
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
export const autosave = signal(loadLS<string>('scad.autosave', 'on') !== 'off')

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

// --- projects and parts (manifest.ts): all empty without project.json / part.json files ---------------

/** Text of every project.json and part.json. */
const manifests = new Map<string, string>()
export const projects = signal<Project[]>([])
/** model entry (.scad) → the parts its part.json declares */
export const partsByModel = signal<Map<string, PartDecl[]>>(new Map())
export const manifestErrors = signal<ManifestError[]>([])
/** The chosen project's folder; null = the whole tree. Kept while its project.json is missing or broken. */
export const activeProject = signal<string | null>((() => { const v = loadLS<unknown>('scad.project', null); return typeof v === 'string' && v ? v : null })())
export const project = computed(() => projects.value.find(p => p.dir === activeProject.value) ?? null)
/** What the file list, quick open and the agent see: the active project's folders, else everything.
 *  Evaluation still reads every file, so includes from outside the project resolve. */
export const scopedFiles = computed(() => { const p = project.value; return p ? files.value.filter(f => inScope(f, p)) : files.value })
export const scopedDirs = computed(() => { const p = project.value; return p ? dirs.value.filter(d => dirInScope(d, p)) : dirs.value })
/** The sidebar tree: one entry per project model folder with its non-empty file groups; empty without a project. */
export const projectTree = computed<ModelGroup[]>(() => { const p = project.value; return p ? modelGroups(p, scopedFiles.value) : [] })
/** The sidebar's Libraries section: the project's library folders and their files; empty without a project. */
export const projectLibs = computed<{ dir: string; label: string; files: string[] }[]>(() => {
  const p = project.value
  return p ? libGroups(p, scopedFiles.value) : []
})

function reindex() {
  const m = readManifests(manifests, files.value, dirs.value)
  const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
  if (!same(m.projects, projects.value)) projects.value = m.projects
  if (!same([...m.parts], [...partsByModel.value])) partsByModel.value = m.parts
  if (!same(m.errors, manifestErrors.value)) manifestErrors.value = m.errors
}

/** Pick a project (null: everything); if the open file belongs elsewhere, open the project's first model.
 *  If that file cannot be opened (unsaved edits kept), the previous project stays selected. */
export async function setActiveProject(dir: string | null) {
  const was = activeProject.value
  activeProject.value = dir
  saveLS('scad.project', JSON.stringify(dir))
  const p = project.value
  if (!p || (active.value && projectOf(active.value, projects.value)?.dir === p.dir)) return
  const first = p.models.map(m => entryOf(m, files.value)).find(Boolean)
  if (first && !(await open(first))) {
    // the switch never happened: the open file still belongs to the previous project
    activeProject.value = was
    saveLS('scad.project', JSON.stringify(was))
    flash(`could not open ${first}; staying on ${active.value ?? 'the current file'}`)
  }
}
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

/** Set by the viewport: base64 PNG of the model from the given views. */
export const view = {
  snapshot: (_views: string[]): string | null => null,
}

// --- kernel worker -----------------------------------------------------------

// Created on first use: a page or a test that only imports the store needs no kernel worker.
let worker: Worker | null = null
function kernel(): Worker {
  if (!worker) {
    worker = new Worker(new URL('../kernel/worker.ts', import.meta.url), { type: 'module' })
    worker.onmessage = onReply
  }
  return worker
}
let seq = 0
let meshSeq = 0
const meshWaiters = new Map<number, (p: Float32Array | null) => void>()
const evalWaiters: { seq: number; resolve: (r: EvalResult) => void }[] = []
/** The last evaluations, newest last, for the Performance area. */
export type EvalRecord = { at: number; file: string; ok: boolean; evalMs: number; geomMs: number; tris: number; nodes: number; misses: number; hits: number }
export const evalLog = signal<EvalRecord[]>([])

/** Replies below this seq belong to a file that is no longer open. */
let openSeq = 0

/** Disconnected-body counts for the parts on screen: the kernel counts them on demand, since
 *  decomposing every part on every evaluation is what made a many-body model slow to rebuild. */
export const bodies = signal<Record<string, number | null>>({})
const bodyReqs = new Map<number, number>() // request seq → the evaluation it counts
let bodiesReq = 0

/** Ask the worker to count this result's parts; the panel shows '—' until each answer lands. */
function requestBodies(evalSeq: number, r: EvalResult) {
  const names = r.parts.map(p => p.name)
  bodies.value = Object.fromEntries(names.map(n => [n, null]))
  if (!names.length) return
  const seq = ++bodiesReq
  bodyReqs.set(seq, evalSeq)
  kernel().postMessage({ type: 'bodies', seq, evalSeq, names })
}

function onReply(e: MessageEvent<WorkerReply>) {
  const m = e.data
  if (m.type === 'bodies') {
    const evalSeq = bodyReqs.get(m.seq)
    bodyReqs.delete(m.seq)
    // a reply for a superseded evaluation would put stale part names in the panel
    if (evalSeq !== undefined && evalSeq === shown.value?.seq) bodies.value = { ...bodies.value, ...m.bodies }
    return
  }
  if (m.type === 'mesh') return meshWaiters.get(m.seq)?.(m.positions)
  if (m.type === 'side') return sideWaiters.get(m.seq)?.(m.result)
  busy.value = m.seq !== seq
  if (m.seq >= openSeq) {
    const st = m.result.stats
    evalLog.value = [...evalLog.value.slice(-199), { at: Date.now(), file: active.value ?? '', ok: m.result.ok, evalMs: st.evalMs, geomMs: st.geomMs, tris: st.tris, nodes: st.nodes, misses: st.misses, hits: st.hits }]
    result.value = m.result
    if (m.result.ok) {
      highlight.value = remapSelection(shown.value?.result.tree, m.result.tree, highlight.value)
      shown.value = { result: m.result, seq: m.seq }
      requestBodies(m.seq, m.result)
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
  kernel().postMessage(req)
  return seq
}

let sideSeq = 0
const sideWaiters = new Map<number, (r: EvalResult) => void>()
/** Evaluate `src` as `entry` without touching what's on screen (a part.json module exported alone). */
function evalSide(entry: string, src: string): Promise<EvalResult> {
  const s = ++sideSeq
  const req: EvalRequest = { type: 'eval', side: true, seq: s, files: { ...Object.fromEntries(boards), ...Object.fromEntries(disk), [entry]: src }, entry, masses: catalogMasses(catalog.value ?? new Map()) }
  return new Promise(res => {
    sideWaiters.set(s, r => { sideWaiters.delete(s); res(r) })
    kernel().postMessage(req)
  })
}

/** Evaluate one file as a side request: the result resolves only this promise, and nothing about
 *  the editor or viewport changes — no open(), no hash/history, no autosave or confirm, no
 *  busy/result/shown update. `entry` is evaluated from its active buffer when it is the open file,
 *  else from disk; every other dependency comes from disk. Passing an AbortSignal drops the waiter
 *  immediately, so a cancelled or timed-out verification never leaks a callback. */
export function evaluateForVerification(entry: string, signal?: AbortSignal): Promise<EvalResult | null> {
  if (!isModel(entry)) return Promise.resolve(null)
  const src = fileText(entry)
  if (src === undefined) return Promise.resolve(null)
  const s = ++sideSeq
  const req: EvalRequest = { type: 'eval', side: true, seq: s, files: { ...Object.fromEntries(boards), ...Object.fromEntries(disk), [entry]: src }, entry, masses: catalogMasses(catalog.value ?? new Map()) }
  return new Promise(res => {
    const cleanup = () => { sideWaiters.delete(s); signal?.removeEventListener('abort', onAbort) }
    const onAbort = () => { cleanup(); res(null) }
    if (signal?.aborted) { res(null); return }
    signal?.addEventListener('abort', onAbort)
    sideWaiters.set(s, r => { cleanup(); res(r) })
    kernel().postMessage(req)
  })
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
    kernel().postMessage(req)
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

/** App-owned JSON (project/part manifests, user prefs) is text the app writes too, though not a TEXT_FILE. */
const WRITABLE_TEXT = (p: string) => TEXT_FILE.test(p) || /(?:^|\/)(?:project|part|prefs)\.json$/i.test(p)
const notText = (p: string) => `${p} is not a text file (.scad, .cir, .sp); refusing to write it`

/** `create`: refuse to overwrite an existing file. A string body is text: never write it over a binary. */
export async function writeFile(p: string, body: string | Blob, create = false) {
  if (typeof body === 'string' && !WRITABLE_TEXT(p)) throw new Error(notText(p))
  if (typeof body === 'string') writing.set(p, body)
  try {
    const r = await fetch(url(p) + (create ? '&create=1' : ''), { method: 'PUT', body })
    if (!r.ok) throw new Error(await r.text())
  } finally {
    if (writing.get(p) === body) writing.delete(p)
  }
}

/** The newest refreshTree call; responses that come back after a later call are dropped. */
let treeSeq = 0

/** Re-read the file tree; load new text files, forget deleted ones. With `reloadManifests`, force
 *  a re-read of every manifest even ones already cached (after a project lifecycle change, so stale
 *  names and archive flags never survive). */
export async function refreshTree(opts?: { reloadManifests?: boolean }) {
  const s = ++treeSeq // a slow answer must not overwrite a newer tree
  const r: { files: string[]; dirs: string[]; readOnly?: boolean } = await fetch('/api/files').then(x => x.json())
  if (s !== treeSeq) return // a newer refresh is in flight or landed first: this answer is stale
  files.value = r.files
  dirs.value = r.dirs
  filesReadOnly.value = r.readOnly ?? undefined
  const found = r.files.filter(isManifest)
  if (found.length || manifests.size) {
    for (const f of [...manifests.keys()]) if (!found.includes(f)) manifests.delete(f)
    const load = opts?.reloadManifests ? found : found.filter(f => !manifests.has(f))
    await Promise.all(load.map(async f => { try { manifests.set(f, await readFile(f)) } catch { manifests.delete(f) } }))
    reindex()
  }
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
  // the restored project's first model beats whatever model sorts first in the tree
  const p = project.value
  const first = p?.models.map(m => entryOf(m, files.value)).find(Boolean)
  open(disk.has(want) ? want : first ?? files.value.find(isModel) ?? null)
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

/** STL files for the open file's printed parts, in print pose, named after it: <name>.stl for a
 *  single unnamed part, else <name>_<part path>.stl. Vitamins are bought, never exported. Uses only a
 *  successful, current evaluation. Paths are download names: nothing is written to the project.
 *  `r`: an evaluation the caller already made of the open file, so artifacts share one run. */
export async function stlFiles(only?: string, r?: EvalResult | null): Promise<{ base: string; files: { path: string; data: ArrayBuffer }[] }> {
  const file = active.value
  if (file && !isModel(file)) throw new Error(`${file} is a netlist, not a model: nothing to export`)
  r ??= await evalNow() // the geometry of the text as it is now, not an earlier evaluation
  if (!file || !r || active.value !== file) throw new Error('no file is open')
  if (!r.ok) throw new Error(`${file} has errors; fix them before exporting`)
  const base = file.replace(/\.scad$/i, '')
  const declared = declaredParts(file, r)
  if (declared) {
    // part.json: only its parts, as <model>-<part>.stl; every mesh is made before any file is written
    const want = declared.filter(d => d.export === 'stl' && (!only || d.name === only))
    if (!want.length) {
      throw new Error(!only ? `${file}'s part.json declares no part to export`
        : declared.some(d => d.name === only) ? `"${only}" is declared with export "none" in part.json`
        : `part.json declares no part named "${only}" (declared: ${declared.map(d => d.name).join(', ') || 'none'})`)
    }
    const missing = want.find(d => d.status === 'missing')
    if (missing) throw new Error(missingPart(file, missing)) // before any module is evaluated
    const files: { path: string; data: ArrayBuffer }[] = []
    for (const d of want) files.push({ path: declaredStlPath(file, d.name), data: binaryStl(await declaredMesh(file, d)) })
    return { base, files }
  }
  const printed = r.parts.filter(p => p.kind === 'printed')
  const parts = printed.filter(p => !only || p.name === only)
  if (!parts.length) throw new Error(only ? `no printed part named "${only}" (printed parts: ${printed.map(p => p.name).join(', ') || 'none'})` : 'nothing to export')
  return {
    base,
    files: parts.map(p => ({
      path: printed.length === 1 && p.name === 'main' ? `${base}.stl` : `${base}_${p.name.replace(/[^\w.-]+/g, '_')}.stl`,
      data: binaryStl((p.print ?? p).positions), // always the print pose
    })),
  }
}

/** Build and download a .zip of the project: every source file (models, PCBs, schematics, netlists,
 *  catalog) plus the open model's exported artifacts — print-pose STLs, BOM CSV, and shopping list.
 *  With a project selected, only its files are zipped and the archive is named after its folder. */
export async function exportProjectZip(only?: string): Promise<string> {
  const file = active.value
  if (!file) throw new Error('no file is open')
  const p = project.value
  const tree: { files: string[] } = await fetch('/api/files').then(r => r.json())
  const entries: Record<string, Uint8Array> = {}
  // every text/source file of the active project, else of the tree, preserving relative paths
  const scope = p ? scopedFiles.value : tree.files
  const reads = await Promise.allSettled(scope.map(async path => ({ path, data: new Uint8Array(await (await fetch(url(path))).arrayBuffer()) })))
  for (const read of reads) if (read.status === 'fulfilled') entries[read.value.path] = read.value.data
  // model artifacts (only when the open file is a model with geometry)
  let note = ''
  if (isModel(file)) {
    const r = await evalNow()
    if (r?.ok) {
      const base = file.replace(/\.scad$/i, '')
      // STLs are made here and nowhere else: the zip is the only way printable files leave the editor
      try {
        // the same evaluation feeds both the BOM and the STLs: one run, one consistent snapshot
        for (const f of (await stlFiles(only, r)).files) entries[`exports/stl/${f.path.split('/').pop()}`] = new Uint8Array(f.data)
      } catch (e) { note = ` (no STLs: ${(e as Error).message})` }
      const bom = partsBom(r.parts, catalog.value ?? undefined)
      const csvBase = base.split('/').pop()!
      entries[`exports/bom/${csvBase}_bom.csv`] = strToU8(bomCsv(bom))
      entries[`exports/bom/${csvBase}_shopping.txt`] = strToU8(shoppingList(bom))
    }
  }
  const zip = zipSync(entries)
  const name = p ? p.dir.split('/').pop() ?? p.dir : (file.split('/').pop() ?? 'project').replace(/\.scad$/i, '')
  const out = `${name}_project.zip`
  download(out, new Blob([zip], { type: 'application/zip' }))
  return `${out}${note}`
}

/** A part.json part resolved against an evaluation: a printed part() of that name (or unique last name),
 *  else its module (exported by evaluating it alone), else missing. */
export type DeclaredPart = PartDecl & { status: 'part' | 'module' | 'missing'; part?: PartOut }

/** The parts `file`'s part.json declares, resolved against `r`; null when it has no part.json. */
export function declaredParts(file: string | null | undefined, r: EvalResult | null | undefined): DeclaredPart[] | null {
  const decls = file ? partsByModel.value.get(file) : undefined
  if (!file || !decls) return null
  const printed = r?.parts.filter(p => p.kind === 'printed') ?? []
  let src: Map<string, string> | undefined
  return decls.map(d => {
    const tail = printed.filter(p => p.name.split('/').pop() === d.name)
    const part = printed.find(p => p.name === d.name) ?? (tail.length === 1 ? tail[0] : undefined)
    if (part) return { ...d, status: 'part', part }
    src ??= new Map([...disk, [file, fileText(file) ?? '']])
    return { ...d, status: d.module && definesModule(src, file, d.module) ? 'module' : 'missing' }
  })
}

const missingPart = (file: string, d: PartDecl) => `part.json declares "${d.name}", but ${file} has no part("${d.name}")${d.module ? ` and no module ${d.module}()` : ''}`

/** Print-pose triangles of a declared part. */
async function declaredMesh(file: string, d: DeclaredPart): Promise<Float32Array> {
  if (d.part) return (d.part.print ?? d.part).positions
  if (d.status !== 'module') throw new Error(missingPart(file, d))
  const r = await evalSide(file, moduleSource(fileText(file) ?? '', file, d.module!, d.name))
  const err = r.diags.find(x => x.severity === 'error')
  if (!r.ok) throw new Error(`"${d.name}": ${d.module}() failed${err ? `: ${err.message}` : ''}`)
  const mine = r.parts.filter(p => p.kind === 'printed' && (p.name === d.name || p.name.startsWith(d.name + '/')))
  const chunks = mine.map(p => (p.print ?? p).positions)
  const out = new Float32Array(chunks.reduce((n, c) => n + c.length, 0))
  chunks.reduce((o, c) => (out.set(c, o), o + c.length), 0)
  if (!out.length) throw new Error(`"${d.name}": ${d.module}() makes no geometry`)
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
  // a file of another project (a link, go-to-definition) brings its project along; shared files don't
  const owner = p && activeProject.value ? projectOf(p, projects.value) : null
  if (owner && owner.dir !== activeProject.value) { activeProject.value = owner.dir; saveLS('scad.project', JSON.stringify(owner.dir)) }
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

// Browser wiring only: importing the store in a Node test must not touch window globals.
const inBrowser = typeof window !== 'undefined' || typeof addEventListener === 'function'
if (inBrowser) addEventListener('hashchange', () => {
  const p = decodeURIComponent(location.hash.slice(1))
  if (disk.has(p)) open(p)
})

export async function save() {
  const p = active.value
  if (!p) return
  if (!TEXT_FILE.test(p)) throw new Error(notText(p))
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
  saveLS('scad.autosave', on ? 'on' : 'off')
  scheduleSave(0)
}

if (inBrowser) addEventListener('beforeunload', e => { if (dirty.value) e.preventDefault() })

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
  if (!TEXT_FILE.test(p)) throw new Error(notText(p))
  if (p === active.value && conflict.value) throw new Error(`${p} changed on disk while the editor had unsaved edits; ask the user to choose "Load disk version" or "Keep mine" first`)
  const before = fileText(p)
  if (p === active.value) {
    // update the editor before awaiting anything, while the offsets still match its document
    if (edit) editor.replace(edit.span, edit.text)
    else editor.setDoc(next, true)
    text.value = next
  }
  // journal the pre-image before awaiting the write: a write that lands after the journal closes is still undoable.
  // a file we hold no copy of is only ever created, never overwritten: its old text couldn't be undone
  // (e.g. "Foo.scad" naming an existing foo.scad on a case-insensitive disk)
  const j = journal
  const fresh = !!j && !j.has(p)
  if (j && fresh) j.set(p, before ?? null)
  try {
    await writeFile(p, next, before === undefined)
  } catch (e) {
    if (j && fresh) j.delete(p) // nothing was written, so there is nothing to undo
    throw e
  }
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
  // prefs.json lives at the project root (the servers only emit it there): the settings panel
  // and the prompt read it, so a change on disk reloads them instead of marking a model stale
  if (path === 'prefs.json') return loadPrefs()
  if (isManifest(path)) {
    if (kind === 'unlink') { manifests.delete(path); files.value = files.value.filter(f => f !== path) }
    else {
      let t: string
      try { t = await readFile(path) } catch { return }
      if (manifests.get(path) === t) return
      manifests.set(path, t)
      if (!files.value.includes(path)) files.value = [...files.value, path].sort()
    }
    return reindex()
  }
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
} else if (inBrowser) {
  // after a reconnect (server restart) or when the server dropped events, re-read everything we hold
  const resync = async () => {
    await refreshTree()
    // boards and schematics too: refreshTree only loads ones it hasn't seen
    for (const f of [...disk.keys(), ...boards.keys(), ...schematics.keys(), ...manifests.keys()]) void onFileEvent({ path: f, kind: 'change' })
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
