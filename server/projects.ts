// Worker A: Node-side project lifecycle for the shared contract (server/plugin.ts wires the
// POST /api/project route to handleProject). Read by the Rust worker via server/project-templates.json.
import fs from 'node:fs'
import path from 'node:path'

const MAX_NAME = 120
const MAX_DESC = 2000
export const DEFAULT_MAX_BYTES = 512 << 20
export const DEFAULT_MAX_FILES = 10000
const STAGING = '.scad-staging-'

/** Shared template texts; __NAME__ is replaced with the sanitized slug, never the raw display name. */
export const PROJECT_TEMPLATES = JSON.parse(
  fs.readFileSync(new URL('./project-templates.json', import.meta.url), 'utf8'),
) as Record<'blank' | 'starter', { scad: string }>

const inside = (p: string, base: string) => p === base || p.startsWith(base + path.sep)

/** The folder slug: lowercase ASCII snake, letters/digits only; empty or non-ASCII slugs are rejected. */
export function slugify(raw: string): string {
  const slug = raw.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '')
  if (!/^[a-z0-9][a-z0-9_]*$/.test(slug)) throw new Error('name has no ASCII letter or digit to name the project folder')
  return slug
}

function cleanName(v: unknown): string {
  if (typeof v !== 'string') throw new Error('"name" must be a string')
  const name = v.trim()
  if (!name) throw new Error('"name" must not be empty')
  if (name.length > MAX_NAME) throw new Error(`"name" must be ${MAX_NAME} characters or fewer`)
  return name
}
function cleanDesc(v: unknown): string {
  if (v === undefined) return ''
  if (typeof v !== 'string') throw new Error('"description" must be a string')
  if (v.length > MAX_DESC) throw new Error(`"description" must be ${MAX_DESC} characters or fewer`)
  return v
}
function cleanTemplate(v: unknown): 'blank' | 'starter' {
  if (v === undefined) return 'blank'
  if (v !== 'blank' && v !== 'starter') throw new Error('"template" must be "blank" or "starter"')
  return v
}
function cleanBool(v: unknown, key: string): boolean {
  if (typeof v !== 'boolean') throw new Error(`"${key}" must be a boolean`)
  return v
}

/** Validate an exact top-level folder with a real project.json object; returns the folder name. */
function projectDir(root: string, v: unknown): { dir: string; abs: string } {
  if (typeof v !== 'string') throw new Error('"dir" must be a string')
  if (!v) throw new Error('"dir" must not be empty')
  if (v === '.' || v === '..') throw new Error('"dir" must name a top-level folder')
  if (!/^[^/\\]+$/.test(v)) throw new Error('"dir" must be a single top-level folder name')
  const abs = path.resolve(root, v)
  if (!inside(abs, root) || abs === root) throw new Error('"dir" is outside the project root')
  const st = fs.lstatSync(abs, { throwIfNoEntry: false })
  if (!st) throw new Error(`project folder ${v} does not exist`)
  if (st.isSymbolicLink()) throw new Error(`project folder ${v} must not be a symlink`)
  if (!st.isDirectory()) throw new Error(`${v} is not a folder`)
  manifestOk(abs) // must be a project, not an arbitrary dir
  return { dir: v, abs }
}

/** Read and validate the folder's project.json; refuses symlinked manifests. */
function manifestOk(abs: string): Record<string, unknown> {
  const file = path.join(abs, 'project.json')
  const st = fs.lstatSync(file, { throwIfNoEntry: false })
  if (!st) throw new Error('no project.json in this folder')
  if (st.isSymbolicLink()) throw new Error('project.json must not be a symlink')
  let j: unknown
  try { j = JSON.parse(fs.readFileSync(file, 'utf8')) } catch { throw new Error('project.json is not valid JSON') }
  if (!j || typeof j !== 'object' || Array.isArray(j)) throw new Error('project.json must be a JSON object')
  return j as Record<string, unknown>
}

function writeAtomically(file: string, obj: Record<string, unknown>) {
  const tmp = `${file}.${process.pid}.${Math.random().toString(36).slice(2)}.tmp`
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 2))
  try { fs.renameSync(tmp, file) } catch (e) { try { fs.unlinkSync(tmp) } catch { /* gone */ } throw e }
}

function assertNoCollision(root: string, slug: string) {
  const hit = fs.readdirSync(root).find(n => n.toLowerCase() === slug.toLowerCase())
  if (hit) throw new Error(`${slug} already exists`)
}

/** Publish a fully-built hidden staging dir as a new top-level folder, never clobbering.
 *  Reserve the name with an exclusive mkdir, then rename the staging dir over our own empty
 *  reservation (atomic on POSIX). On failure only the empty reservation is removed — a
 *  destination that gained user files is never deleted. */
function publishStaging(root: string, staging: string, slug: string) {
  const dst = path.join(root, slug)
  try {
    fs.mkdirSync(dst) // exclusive claim: a racing creation fails the rename below instead of merging
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'EEXIST') throw new Error(`${slug} already exists`)
    throw e
  }
  try {
    fs.renameSync(staging, dst) // atomic: replaces only our empty reservation
  } catch (e) {
    try { fs.rmdirSync(dst) } catch { /* not our empty reservation anymore: leave it */ }
    throw e
  }
}

function create(root: string, b: Record<string, unknown>): string {
  const name = cleanName(b.name)
  const description = cleanDesc(b.description)
  const template = cleanTemplate(b.template)
  const slug = slugify(name)
  assertNoCollision(root, slug)
  const staging = path.join(root, STAGING + Math.random().toString(36).slice(2))
  fs.mkdirSync(staging)
  try {
    const manifest = { name, description, archived: false, models: ['.'] as string[], lib: [] as string[] }
    fs.writeFileSync(path.join(staging, 'project.json'), JSON.stringify(manifest, null, 2))
    fs.writeFileSync(path.join(staging, `${slug}.scad`), PROJECT_TEMPLATES[template].scad.replaceAll('__NAME__', slug))
    publishStaging(root, staging, slug)
    return slug
  } catch (e) {
    fs.rmSync(staging, { recursive: true, force: true })
    throw e
  }
}

function rename(root: string, b: Record<string, unknown>): string {
  const { dir, abs } = projectDir(root, b.dir)
  const name = cleanName(b.name)
  const manifest = manifestOk(abs)
  manifest.name = name
  writeAtomically(path.join(abs, 'project.json'), manifest)
  return dir
}

function archive(root: string, b: Record<string, unknown>): string {
  const { dir, abs } = projectDir(root, b.dir)
  const archived = cleanBool(b.archived, 'archived')
  const manifest = manifestOk(abs)
  manifest.archived = archived
  writeAtomically(path.join(abs, 'project.json'), manifest)
  return dir
}

/** Copy the source's own regular non-hidden subtree; symlinks/special entries abort the whole copy. */
function copyTree(src: string, dst: string, limit: { maxBytes: number; maxFiles: number }) {
  let bytes = 0
  let files = 0
  const todo: { from: string; to: string }[] = [{ from: src, to: dst }]
  while (todo.length) {
    const { from, to } = todo.pop()!
    fs.mkdirSync(to, { recursive: true })
    for (const e of fs.readdirSync(from, { withFileTypes: true })) {
      const name = e.name
      if (name === 'node_modules' || name.startsWith('.')) continue // dot files, .git, node_modules
      const f = path.join(from, name)
      const t = path.join(to, name)
      if (e.isSymbolicLink() || (!e.isFile() && !e.isDirectory())) {
        throw new Error(`cannot duplicate ${name}: symlinks and special entries are not copied`)
      }
      if (e.isDirectory()) { todo.push({ from: f, to: t }); continue }
      if (++files > limit.maxFiles) throw new Error(`too many files (over ${limit.maxFiles})`)
      bytes += fs.lstatSync(f).size
      if (bytes > limit.maxBytes) throw new Error('project too large to duplicate (over 512 MiB)')
      fs.copyFileSync(f, t)
    }
  }
}

/** New manifest: new name, un-archived, and model/lib/electronics entries that resolve inside the
 *  source rebased to the copy; shared/outside paths stay exactly as written. Unknown fields survive. */
function rebaseManifest(src: string, dst: string, name: string) {
  const file = path.join(dst, 'project.json')
  const manifest = JSON.parse(fs.readFileSync(file, 'utf8')) as Record<string, unknown>
  manifest.name = name
  manifest.archived = false
  for (const key of ['models', 'lib', 'electronics']) {
    const arr = manifest[key]
    if (!Array.isArray(arr)) continue
    manifest[key] = arr.map(e => {
      const entry = String(e)
      const abs = path.resolve(src, entry)
      if (!inside(abs, src)) return entry // shared / outside: keep valid as-is
      const rel = path.relative(src, abs).split(path.sep).join('/')
      return rel === '' ? '.' : rel
    })
  }
  fs.writeFileSync(file, JSON.stringify(manifest, null, 2))
}

/** The root model entry the UI resolves for models:["."]: basename match, else the only root .scad. */
function canonicalEntry(src: string): string | null {
  const scads = fs.readdirSync(src, { withFileTypes: true })
    .filter(e => e.isFile() && /\.scad$/i.test(e.name))
    .map(e => e.name)
  const base = path.basename(src).replace(/\.scad$/i, '')
  const hit = scads.find(n => n.replace(/\.scad$/i, '') === base)
  return hit ? path.join(src, hit) : scads.length === 1 ? path.join(src, scads[0]) : null
}

/** If the new slug's canonical entry wouldn't exist in the copy, add a tiny include-wrapper pointing at
 *  the copied original entry. Refuse a filename collision rather than overwrite a copied file. */
function addWrapper(src: string, dst: string, slug: string) {
  const entry = canonicalEntry(src)
  if (!entry) return // the source itself had no single discoverable root entry; parity
  if (path.basename(entry).toLowerCase() === `${slug}.scad`) return // canonical already carries the slug
  const dstEntry = path.join(dst, `${slug}.scad`)
  if (fs.existsSync(dstEntry)) throw new Error(`cannot add ${slug}.scad wrapper: a file with that name already exists in the copy`)
  fs.writeFileSync(dstEntry, `// ${slug}: project entry wrapper exposing the copied model under the new name.\ninclude <${path.basename(entry)}>\n`)
}

const INCLUDE_USE = /\b(include|use)\s*<([^>]*)>/g

type Directive = { start: number; end: number; kw: string; path: string; pstart: number; pend: number }

/** Lex the file once, masking comments and string literals, then find real include/use
 *  directives (<...> form) outside them — comments containing "include <…>" are never touched. */
function scanDirectives(text: string): Directive[] {
  const mask = new Uint8Array(text.length)
  let i = 0
  while (i < text.length) {
    const c = text[i]
    if (c === '/' && text[i + 1] === '/') {
      let j = i
      while (j < text.length && text[j] !== '\n') mask[j++] = 1
      i = j
    } else if (c === '/' && text[i + 1] === '*') {
      let j = i + 2
      mask[i] = mask[i + 1] = 1
      while (j + 1 < text.length && !(text[j] === '*' && text[j + 1] === '/')) mask[j++] = 1
      mask[j] = mask[j + 1] = 1
      i = j + 2
    } else if (c === '"') {
      let j = i + 1
      mask[i] = 1
      while (j < text.length) {
        mask[j] = 1
        if (text[j] === '\\' && j + 1 < text.length) { mask[j + 1] = 1; j += 2; continue }
        if (text[j] === '"') { j++; break }
        j++
      }
      i = j
    } else i++
  }
  const out: Directive[] = []
  let m: RegExpExecArray | null
  while ((m = INCLUDE_USE.exec(text)) !== null) {
    const start = m.index
    const end = start + m[0].length
    let clean = true
    for (let k = start; k < end; k++) if (mask[k]) { clean = false; break }
    if (!clean) continue
    out.push({
      start,
      end,
      kw: m[1],
      path: m[2].trim().replace(/^["']|["']$/g, ''),
      pstart: start + m[0].indexOf('<') + 1,
      pend: end - 1,
    })
  }
  return out
}

/** Re-point include/use self-references that would silently resolve back into the source, using the
 *  editor's resolution order: source-dir relative first (existence wins), then CAD_ROOT fallback.
 *  Shared/outside dependencies and ordinary file-relative references are never rewritten. */
function rewriteReferences(root: string, src: string, staging: string, dst: string) {
  const finalOf = (p: string) => path.join(dst, path.relative(staging, p))
  const walk = (dir: string, out: string[]) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name.startsWith('.')) continue
      const p = path.join(dir, e.name)
      if (e.isDirectory()) walk(p, out)
      else if (e.isFile() && /\.scad$/i.test(e.name)) out.push(p)
    }
    return out
  }
  for (const df of walk(staging, [])) {
    const ff = finalOf(df)
    const sf = path.join(src, path.relative(staging, df))
    const text = fs.readFileSync(df, 'utf8')
    const dirs = scanDirectives(text)
    if (!dirs.length) continue
    let out = ''
    let pos = 0
    for (const d of dirs) {
      const next = decide(sf, ff, src, dst, root, d.path, fp => fs.existsSync(path.join(staging, path.relative(dst, fp))))
      out += text.slice(pos, d.pstart)
      if (next) { out += next; pos = d.pend }
      else {
        out += d.path
        pos = d.pend
      }
    }
    out += text.slice(pos)
    if (out !== text) fs.writeFileSync(df, out)
  }
}

/** Resolution order mirrors the editor: file-relative first when it exists, then CAD_ROOT fallback.
 *  Returns the replacement path text for a directive, or null to leave the reference untouched. */
function decide(sf: string, ff: string, src: string, dst: string, root: string, p: string, existsAt: (fp: string) => boolean): string | null {
  const fromSrcDir = path.dirname(sf)
  const fromDstDir = path.dirname(ff)
  const fileRel = path.resolve(fromSrcDir, p)
  if (fs.existsSync(fileRel)) {
    if (inside(fileRel, src)) return fileDecide(fromDstDir, src, dst, p, existsAt)
    return null // an existing shared/outside file: leave, it stays valid from the copy
  }
  // file-relative target missing: the CAD_ROOT fallback decides what the reference means
  const rootRel = path.resolve(root, p)
  if (inside(rootRel, src)) return rootDecide(fromDstDir, src, dst, rootRel, p, existsAt)
  if (inside(fileRel, src)) return null // dangling reference into the own tree: parity with source
  return null // external
}

/** An owned reference that resolves inside the source file-relative: copy preserves it unless the
 *  same text from the copy would escape back into the source (then re-point it into the copy). */
function fileDecide(fromDstDir: string, src: string, dst: string, p: string, existsAt: (fp: string) => boolean): string | null {
  const fileRelDst = path.resolve(fromDstDir, p)
  if (inside(fileRelDst, dst)) return null
  const next = repoint(fromDstDir, src, dst, p)
  if (!existsAt(path.resolve(fromDstDir, next))) {
    throw new Error(`unsupported root-relative self-reference "${p}": target was not copied`)
  }
  return next
}

/** A root-fallback reference into the source tree: after the copy it would still resolve to the
 *  original, so re-point it at the mirror target inside the copy; otherwise reject the duplicate. */
function rootDecide(fromDstDir: string, src: string, dst: string, rootRel: string, p: string, existsAt: (fp: string) => boolean): string {
  const relFromSrc = path.relative(src, rootRel)
  const targetInDst = path.join(dst, relFromSrc)
  if (!inside(targetInDst, dst) || !existsAt(targetInDst)) {
    throw new Error(`unsupported root-relative self-reference "${p}": target was not copied`)
  }
  const next = path.relative(fromDstDir, targetInDst).split(path.sep).join('/')
  if (!next || !inside(path.resolve(fromDstDir, next), dst)) throw new Error(`cannot safely map include/use path "${p}"`)
  return next
}

/** Re-point a file-relative reference that would escape the copy: swap the prefix that navigates
 *  into the source for the equivalent prefix that navigates into the copy. */
function repoint(fromDir: string, src: string, dst: string, p: string): string {
  if (p.startsWith('/')) throw new Error(`unsupported absolute include/use path "${p}"`)
  const segs = p.split('/')
  let cur = fromDir
  let k = -1
  for (let i = 0; i < segs.length; i++) {
    cur = path.resolve(cur, segs[i])
    if (inside(cur, src)) { k = i; break }
  }
  if (k < 0) throw new Error(`cannot safely map include/use path "${p}"`)
  const prefix = path.relative(fromDir, dst).split(path.sep).join('/')
  const rest = segs.slice(k + 1)
  const next = prefix ? (rest.length ? `${prefix}/${rest.join('/')}` : prefix) : rest.join('/')
  if (!next || !inside(path.resolve(fromDir, next), dst)) throw new Error(`cannot safely map include/use path "${p}"`)
  return next
}

function duplicate(root: string, b: Record<string, unknown>, opts: { maxBytes?: number; maxFiles?: number }): string {
  const { abs: src } = projectDir(root, b.dir)
  const name = cleanName(b.name)
  const slug = slugify(name)
  if (slug === path.basename(src)) throw new Error(`${slug} already exists`)
  assertNoCollision(root, slug)
  const staging = path.join(root, STAGING + Math.random().toString(36).slice(2))
  fs.mkdirSync(staging)
  try {
    copyTree(src, staging, { maxBytes: opts.maxBytes ?? DEFAULT_MAX_BYTES, maxFiles: opts.maxFiles ?? DEFAULT_MAX_FILES })
    rebaseManifest(src, staging, name)
    addWrapper(src, staging, slug)
    rewriteReferences(root, src, staging, path.join(root, slug))
    publishStaging(root, staging, slug)
    return slug
  } catch (e) {
    fs.rmSync(staging, { recursive: true, force: true })
    throw e
  }
}

export function duplicateProject(root: string, input: unknown, opts: { maxBytes?: number; maxFiles?: number } = {}): string {
  return duplicate(root, input as Record<string, unknown>, opts)
}

/** The shared POST /api/project handler: 200 {"dir"} on success, throws text errors for the 400 path. */
export function handleProject(root: string, input: unknown): { dir: string } {
  if (!input || typeof input !== 'object' || Array.isArray(input)) throw new Error('project request must be a JSON object')
  const b = input as Record<string, unknown>
  const action = b.action
  if (action === 'create') return { dir: create(root, b) }
  if (action === 'rename') return { dir: rename(root, b) }
  if (action === 'duplicate') return { dir: duplicate(root, b, {}) }
  if (action === 'archive') return { dir: archive(root, b) }
  throw new Error('invalid action: expected create, rename, duplicate or archive')
}
