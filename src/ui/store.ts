// App state (signals), the kernel worker bridge, and the project file API.
import { signal } from '@preact/signals'
import type { Span } from '../lang/ast'
import type { EvalResult, TreeNode } from '../kernel/run'
import type { EvalRequest, MeshRequest, WorkerReply } from '../kernel/worker'

export const files = signal<string[]>([])
export const active = signal<string | null>(null)
export const text = signal('') // editor buffer of the active file
export const dirty = signal(false)
export const conflict = signal(false) // file changed on disk while the buffer had edits
export const result = signal<EvalResult | null>(null) // latest evaluation, possibly failed
export const shown = signal<{ result: EvalResult; seq: number } | null>(null) // latest good one, on screen
export const highlight = signal<number[]>([]) // selected instance ids
export const busy = signal(false)
export const toast = signal<string | null>(null)

/** Disk contents of every .scad in the project (the active file's buffer may differ). */
export const disk = new Map<string, string>()

/** Set by the Editor component. */
export const editor = {
  setDoc: (_text: string, _external?: boolean) => {},
  select: (_span: Span) => {},
  replace: (_span: Span, _text: string) => {},
}

/** Set by the viewport: base64 PNG of the model from the given views. */
export const view = {
  snapshot: (_views: string[]): string | null => null,
}

// --- kernel worker -----------------------------------------------------------

const worker = new Worker(new URL('../kernel/worker.ts', import.meta.url), { type: 'module' })
let seq = 0
let meshSeq = 0
const meshWaiters = new Map<number, (p: Float32Array | null) => void>()
const evalWaiters: { seq: number; resolve: (r: EvalResult) => void }[] = []

worker.onmessage = (e: MessageEvent<WorkerReply>) => {
  const m = e.data
  if (m.type === 'mesh') return meshWaiters.get(m.seq)?.(m.positions)
  busy.value = m.seq !== seq
  result.value = m.result
  if (m.result.ok) shown.value = { result: m.result, seq: m.seq }
  // the worker coalesces edits, so a reply answers every request up to its seq
  for (let i = evalWaiters.length - 1; i >= 0; i--) {
    if (evalWaiters[i].seq <= m.seq) { evalWaiters[i].resolve(m.result); evalWaiters.splice(i, 1) }
  }
}

export function evaluate(): number {
  const entry = active.value
  if (!entry) return seq
  busy.value = true
  const req: EvalRequest = { type: 'eval', seq: ++seq, files: { ...Object.fromEntries(disk), [entry]: text.value }, entry }
  worker.postMessage(req)
  return seq
}

/** Evaluate now and wait for the result. */
export function evalNow(): Promise<EvalResult | null> {
  if (!active.value) return Promise.resolve(null)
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

export async function readFile(p: string) {
  const r = await fetch(url(p))
  if (!r.ok) throw new Error(await r.text())
  // CodeMirror counts every line break as one character; keep offsets identical everywhere
  return (await r.text()).replace(/\r\n?/g, '\n')
}

export async function writeFile(p: string, body: string | Blob) {
  const r = await fetch(url(p), { method: 'PUT', body })
  if (!r.ok) throw new Error(await r.text())
}

export async function loadProject() {
  const r: { files: string[] } = await fetch('/api/files').then(x => x.json())
  files.value = r.files
  await Promise.all(r.files.filter(f => f.endsWith('.scad')).map(async f => disk.set(f, await readFile(f))))
  const want = decodeURIComponent(location.hash.slice(1))
  open(disk.has(want) ? want : r.files.find(f => f.endsWith('.scad')) ?? null)
}

export function open(p: string | null) {
  if (p === active.value) return
  if (dirty.value && !confirm(`Discard unsaved changes to ${active.value}?`)) {
    history.replaceState(null, '', `#${active.value ?? ''}`)
    return
  }
  active.value = p
  text.value = p ? disk.get(p) ?? '' : ''
  dirty.value = conflict.value = false
  highlight.value = []
  shown.value = result.value = null
  history.replaceState(null, '', p ? `#${p}` : '#')
  editor.setDoc(text.value)
  evaluate()
}

addEventListener('hashchange', () => {
  const p = decodeURIComponent(location.hash.slice(1))
  if (disk.has(p)) open(p)
})

export async function save() {
  const p = active.value
  if (!p) return
  await writeFile(p, text.value)
  disk.set(p, text.value)
  dirty.value = conflict.value = false
}

/** Current text of a project file: the editor buffer for the open file, else the saved copy. */
export function fileText(p: string): string | undefined {
  return p === active.value ? text.value : disk.get(p)
}

/** Write a .scad file on behalf of the agent: saved immediately, shown in the editor if open
 *  (as one undoable change), and re-evaluated. `edit` narrows the change to one span. */
export async function applyFile(p: string, next: string, edit?: { span: Span; text: string }) {
  if (p === active.value) {
    if (conflict.value) throw new Error(`${p} changed on disk while the editor had unsaved edits; ask the user to choose "Load disk version" or "Keep mine" first`)
    // update the editor before awaiting anything, while the offsets still match its document
    if (edit) editor.replace(edit.span, edit.text)
    else editor.setDoc(next, true)
    text.value = next
  }
  await writeFile(p, next)
  disk.set(p, next)
  if (!files.value.includes(p)) files.value = [...files.value, p].sort()
  if (p === active.value) dirty.value = text.value !== next // stays set if the user typed during the save
}

export function flash(msg: string) {
  toast.value = msg
  setTimeout(() => { if (toast.value === msg) toast.value = null }, 3000)
}

// hot reload: any editor (Claude Code, VS Code, vim) saving a .scad re-runs the model
import.meta.hot?.on('scad:file', async ({ path, kind }: { path: string; kind: string }) => {
  if (kind === 'unlink') {
    disk.delete(path)
    files.value = files.value.filter(f => f !== path)
    return
  }
  const t = await readFile(path)
  if (!files.value.includes(path)) files.value = [...files.value, path].sort()
  if (disk.get(path) === t) return
  disk.set(path, t)
  if (path === active.value) {
    if (!dirty.value) { if (t !== text.value) editor.setDoc(t, true) }
    else if (t !== text.value) conflict.value = true
  }
  scheduleEval(30)
})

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
