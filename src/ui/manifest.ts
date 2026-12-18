// Optional organisation manifests. <project>/project.json (a top-level folder) groups model folders,
// libraries and electronics files into a project; <model>/part.json declares a model's exportable parts.
// Both are opt-in: with neither, every folder is a plain model folder and nothing here changes behaviour.
import { norm } from '../lang/defs'
import { parse } from '../lang/parser'

export type Project = {
  /** the top-level folder holding project.json */
  dir: string
  name: string
  description: string
  /** model folders, root-relative (may sit outside `dir`, e.g. "../chair_macropad" → "chair_macropad") */
  models: string[]
  /** library folders, root-relative */
  lib: string[]
  /** explicit electronics files, root-relative; overrides the same-folder association */
  electronics?: string[]
  /** archived (metadata-hide) state; default false when the manifest omits it */
  archived?: boolean
}
/** A sidebar group of one folder's files: `key` is stable, `label` is what the user reads. */
export type FileGroup = { key: 'model' | 'electronics' | 'docs' | 'media' | 'other'; label: string; files: string[] }
/** One model folder in the project tree: its entry model and its non-empty file groups. */
export type ModelGroup = { dir: string; label: string; entry: string | null; groups: FileGroup[] }
/** One part.json entry. module: the module that builds it, when no part() of that name exists. */
export type PartDecl = { name: string; module?: string; export: 'stl' | 'none' }
export type ManifestError = { file: string; message: string }
export type Manifests = {
  projects: Project[]
  /** model entry (.scad path) → its declared parts */
  parts: Map<string, PartDecl[]>
  errors: ManifestError[]
}

export const isManifest = (p: string) => /(?:^|\/)(?:project|part)\.json$/.test(p)
/** Electronics design files: KiCad board, schematic and project files, SPICE netlists. */
export const isElectronics = (p: string) => /\.(kicad_pcb|kicad_sch|kicad_pro|cir|sp)$/i.test(p)
/** Text documents. */
export const isDoc = (p: string) => /\.(md|txt)$/i.test(p)
const IDENT = /^\$?[A-Za-z_]\w*$/
const dirOf = (p: string) => (p.includes('/') ? p.slice(0, p.lastIndexOf('/')) : '')
const baseOf = (p: string) => p.slice(p.lastIndexOf('/') + 1)

/** `rel` from `dir`, root-relative; null if it climbs out of the root. */
function resolve(dir: string, rel: string): string | null {
  const out: string[] = []
  for (const seg of `${dir}/${rel}`.split('/')) {
    if (seg === '..') { if (!out.length) return null; out.pop() }
    else if (seg && seg !== '.') out.push(seg)
  }
  return out.join('/')
}

/** The model a folder holds: <dir>/<dir name>.scad, else its only .scad file. */
export function entryOf(dir: string, files: string[]): string | null {
  const own = files.filter(f => dirOf(f) === dir && /\.scad$/i.test(f))
  return own.find(f => baseOf(f).replace(/\.scad$/i, '') === baseOf(dir)) ?? (own.length === 1 ? own[0] : null)
}

function json(text: string): Record<string, unknown> {
  let j: unknown
  try { j = JSON.parse(text) } catch (e) { throw new Error(`not valid JSON: ${(e as Error).message}`) }
  if (!j || typeof j !== 'object' || Array.isArray(j)) throw new Error('must be a JSON object')
  return j as Record<string, unknown>
}

/** `warn` gets problems that drop one entry but keep the project. */
export function parseProject(file: string, text: string, files: string[], dirs: string[], warn: (m: string) => void = () => {}): Project {
  const j = json(text)
  const dir = dirOf(file)
  const str = (k: string, d: string) => {
    if (j[k] === undefined) return d
    if (typeof j[k] !== 'string') throw new Error(`"${k}" must be a string`)
    return j[k] as string
  }
  const folders = (k: string): string[] | undefined => {
    const v = j[k]
    if (v === undefined) return undefined
    if (!Array.isArray(v) || v.some(x => typeof x !== 'string')) throw new Error(`"${k}" must be a list of folder names`)
    const out: string[] = []
    for (const x of v as string[]) {
      const p = resolve(dir, x)
      if (p === null || p === '') warn(`${k}: "${x}" is outside the project root`)
      else if (!dirs.includes(p)) warn(`${k}: "${x}" is not a folder`)
      else if (!out.includes(p)) out.push(p)
    }
    return out
  }
  const fileList = (k: string): string[] | undefined => {
    const v = j[k]
    if (v === undefined) return undefined
    if (!Array.isArray(v) || v.some(x => typeof x !== 'string')) throw new Error(`"${k}" must be a list of file paths`)
    const out: string[] = []
    for (const x of v as string[]) {
      const p = resolve(dir, x)
      if (p === null || p === '') warn(`${k}: "${x}" is outside the project root`)
      else if (!files.includes(p)) warn(`${k}: "${x}" is not a file`)
      else if (!out.includes(p)) out.push(p)
    }
    return out
  }
  const lib = folders('lib') ?? []
  const archived = j.archived === undefined ? false : (() => {
    if (typeof j.archived !== 'boolean') throw new Error('"archived" must be a boolean')
    return j.archived as boolean
  })()
  // no list: the folder itself is the model when it holds an entry, else every subfolder holding one
  const listed = folders('models') ?? (entryOf(dir, files) ? [dir] : dirs.filter(d => dirOf(d) === dir && !lib.includes(d) && entryOf(d, files)))
  const models = listed
    .filter(m => { const ok = !!entryOf(m, files); if (!ok) warn(`models: ${m} has no ${baseOf(m)}.scad`); return ok })
  // every listed model was dropped, but the project folder itself holds one: show that instead of nothing,
  // so its files stay reachable (the warnings above still say what was wrong with the list)
  if (!models.length && entryOf(dir, files)) models.push(dir)
  const electronics = fileList('electronics')
  const project: Project = { dir, name: str('name', dir), description: str('description', ''), models, lib, archived }
  if (electronics) project.electronics = electronics
  return project
}

const GROUPING: { key: FileGroup['key']; label: string; match: (f: string) => boolean }[] = [
  { key: 'model', label: 'Model', match: f => /\.scad$/i.test(f) },
  { key: 'electronics', label: 'Electronics', match: isElectronics },
  { key: 'docs', label: 'Docs', match: isDoc },
  { key: 'media', label: 'Media', match: f => /\.(png|jpe?g|gif|webp|svg)$/i.test(f) },
]

/** A folder's direct files, grouped in display order; empty groups dropped. `forced` files are
 *  electronics whatever their extension (a project.json override wins over the folder convention). */
function fileGroups(files: string[], forced: string[] = []): FileGroup[] {
  const isForced = (f: string) => forced.includes(f)
  const rest = files.filter(f => !isForced(f))
  const groups: FileGroup[] = GROUPING.map(g => ({
    key: g.key,
    label: g.label,
    files: g.key === 'electronics' ? files.filter(f => isForced(f) || g.match(f)) : rest.filter(g.match),
  }))
  groups.push({ key: 'other', label: 'Other', files: rest.filter(f => !GROUPING.some(g => g.match(f))) })
  return groups.filter(g => g.files.length > 0)
}

/** One entry per project model folder that holds any files. */
export function modelGroups(p: Project, files: string[]): ModelGroup[] {
  const forced = p.electronics ?? []
  const first = p.models[0]
  return p.models.map(dir => {
    const own = files.filter(f => dirOf(f) === dir)
    // an override may point outside every model folder: it still belongs to the project's electronics
    const extra = dir === first ? forced.filter(f => !own.includes(f)) : []
    return { dir, label: baseOf(dir), entry: entryOf(dir, files), groups: fileGroups([...own, ...extra].sort(), forced) }
  }).filter(g => g.groups.length > 0)
}

/** One entry per project library folder that holds any files. */
export function libGroups(p: Project, files: string[]): { dir: string; label: string; files: string[] }[] {
  return p.lib
    .map(dir => ({ dir, label: baseOf(dir), files: files.filter(f => dirOf(f) === dir).sort() }))
    .filter(g => g.files.length > 0)
}

export function parseParts(text: string): PartDecl[] {
  const j = json(text)
  if (!Array.isArray(j.parts)) throw new Error('"parts" must be a list')
  const seen = new Set<string>()
  return j.parts.map((p: unknown, i: number): PartDecl => {
    const at = `parts[${i}]`
    if (!p || typeof p !== 'object' || Array.isArray(p)) throw new Error(`${at} must be an object`)
    const { name, module, export: exp = 'stl' } = p as Record<string, unknown>
    if (typeof name !== 'string' || !name.trim()) throw new Error(`${at}: "name" must be a non-empty string`)
    if (seen.has(name)) throw new Error(`${at}: part "${name}" is declared twice`)
    seen.add(name)
    if (module !== undefined && (typeof module !== 'string' || !IDENT.test(module))) throw new Error(`${at}: "module" must be a module name`)
    if (exp !== 'stl' && exp !== 'none') throw new Error(`${at}: "export" must be "stl" or "none"`)
    // a part is a named module: { "name": "lid" } also finds module lid()
    return { name, module: module ?? (IDENT.test(name) ? name : undefined), export: exp }
  })
}

/** Every manifest's text → projects, declared parts, and what was wrong with them. */
export function readManifests(texts: Map<string, string>, files: string[], dirs: string[]): Manifests {
  const out: Manifests = { projects: [], parts: new Map(), errors: [] }
  for (const file of [...texts.keys()].sort()) {
    const warn = (message: string) => out.errors.push({ file, message })
    try {
      if (baseOf(file) === 'part.json') {
        const entry = entryOf(dirOf(file), files)
        if (!entry) throw new Error(`no model beside it: a part.json goes next to ${baseOf(dirOf(file)) || '<folder>'}.scad`)
        out.parts.set(entry, parseParts(texts.get(file)!))
      } else if (/^[^/]+\/project\.json$/.test(file)) {
        out.projects.push(parseProject(file, texts.get(file)!, files, dirs, warn))
      } else throw new Error('ignored: project.json goes directly in a top-level folder (<project>/project.json)')
    } catch (e) { warn((e as Error).message) }
  }
  return out
}

const roots = (p: Project) => [p.dir, ...p.models, ...p.lib]
const under = (path: string, dir: string) => path === dir || path.startsWith(dir + '/')

/** In the project's folder, one of its model folders, or one of its libraries. */
export const inScope = (path: string, p: Project) => roots(p).some(r => under(path, r))
/** A folder to show for the project: in scope, or on the way to something that is. */
export const dirInScope = (dir: string, p: Project) => inScope(dir, p) || roots(p).some(r => r.startsWith(dir + '/'))
/** The project a file belongs to (its folder or a model folder; shared libraries belong to none). */
export const projectOf = (path: string, projects: Project[]) => projects.find(p => [p.dir, ...p.models].some(r => under(path, r))) ?? null

/** Whether `name` is a module defined in `entry` or a file it includes or uses. */
export function definesModule(files: Map<string, string>, entry: string, name: string): boolean {
  const seen = new Set<string>()
  const todo = [entry]
  while (todo.length) {
    const f = todo.pop()!
    const src = files.get(f)
    if (src === undefined || seen.has(f)) continue
    seen.add(f)
    for (const s of parse(src, f).stmts) {
      if (s.type === 'module_def' && s.name === name) return true
      if (s.type !== 'include' && s.type !== 'use') continue
      const dir = dirOf(f)
      const t = [norm(dir ? `${dir}/${s.path}` : s.path), norm(s.path)].find(c => files.has(c))
      if (t) todo.push(t)
    }
  }
  return false
}

/** The model's source with its top-level geometry blanked out (same length and line breaks, so spans
 *  still point into the real file) and `part("name") module();` appended: evaluates one module as a part. */
export function moduleSource(src: string, file: string, module: string, name: string): string {
  const out = src.split('')
  const blank = (a: number, b: number) => { for (let i = a; i < b; i++) if (out[i] !== '\n') out[i] = ' ' }
  for (const s of parse(src, file).stmts) {
    if (s.type !== 'call' && s.type !== 'if' && s.type !== 'block') continue
    let a = s.span.start
    // a modifier (! # % *) sits before the statement's span
    for (const m of [...(s.type === 'block' ? '' : s.modifier)].reverse()) {
      let i = a - 1
      while (i >= 0 && /\s/.test(src[i])) i--
      if (src[i] === m) a = i
    }
    blank(a, s.span.end)
  }
  return `${out.join('')}\npart(${JSON.stringify(name)}) ${module}();\n`
}

/** Where a declared part's STL goes: <model>-<part>.stl beside the model. */
export const declaredStlPath = (entry: string, part: string) => `${entry.replace(/\.scad$/i, '')}-${part.replace(/[^\w.-]+/g, '_')}.stl`
