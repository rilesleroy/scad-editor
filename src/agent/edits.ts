// Planning agent edits: pure functions that turn an edit_file tool call into a concrete
// (path, before, after) diff — without touching the store, the disk or the editor.
// Both the edit tool and the risk-gated preview share these, so what the user approves
// is exactly what gets written.
import type { Span } from '../lang/ast'

export type PlannedEdit = {
  path: string
  /** Text before the edit; null when the file is being created. */
  before: string | null
  after: string
  /** The edited span (str_replace only), so the editor can apply it as one undoable change. */
  span?: { span: Span; text: string }
}

/** Canonical project-relative path, resolved the way the server resolves it. A leading ".." is
 *  kept so the server still refuses paths outside the project. */
export const norm = (p: unknown): string => {
  const out: string[] = []
  for (const seg of String(p ?? '').trim().split('/')) {
    if (seg === '..') out.length && out[out.length - 1] !== '..' ? out.pop() : out.push(seg)
    else if (seg && seg !== '.') out.push(seg)
  }
  return out.join('/')
}

const MODEL = /\.scad$/i
const NETLIST = /\.(cir|sp)$/i

/** Reject paths that could escape the project: absolute (POSIX or Windows drive), backslash
 *  separators, or a leading ".." segment. Internal "a/../b" is allowed and normalizes. */
const unsafePath = (s: string) => `unsafe path: ${s}`

function assertSafePath(raw: unknown): void {
  const s = String(raw ?? '').trim()
  if (!s) return
  if (s.startsWith('/') || /^[a-zA-Z]:/.test(s) || s.includes('\\')) throw new Error(unsafePath(s))
  if (s.split('/')[0] === '..') throw new Error(unsafePath(s))
}

/** Plan one edit from the tool's arguments against the file's current text (undefined = no such
 *  file). Pure: throws an Error on anything invalid and never reads or writes the store or disk. */
export function planEdit(input: Record<string, any>, current: string | undefined): PlannedEdit {
  assertSafePath(input.path)
  const path = norm(input.path)
  // a crafted "a/../../x" collapses to a leading "..": still an escape, never silently normalized
  if (path === '..' || path.startsWith('../')) throw new Error(unsafePath(String(input.path ?? '')))
  const cmd = input.command
  if (!MODEL.test(path) && !NETLIST.test(path)) throw new Error('only .scad models and .cir/.sp netlists can be written')
  let next: string
  let span: { span: Span; text: string } | undefined
  if (cmd === 'create') {
    if (typeof input.file_text !== 'string') throw new Error('create needs file_text')
    next = input.file_text
  } else if (current === undefined) {
    throw new Error(`no such file: ${path}`)
  } else if (cmd === 'str_replace') {
    const old = input.old_str
    if (typeof old !== 'string' || !old) throw new Error('str_replace needs old_str')
    const at: number[] = []
    for (let i = current.indexOf(old); i >= 0; i = current.indexOf(old, i + 1)) at.push(i)
    if (!at.length) throw new Error(`old_str was not found in ${path}; view the file and copy the text exactly (including whitespace)`)
    if (at.length > 1) throw new Error(`old_str occurs ${at.length} times (lines ${at.map(i => current.slice(0, i).split('\n').length).join(', ')}); include more context so it is unique`)
    const neu = String(input.new_str ?? '')
    next = current.slice(0, at[0]) + neu + current.slice(at[0] + old.length)
    span = { span: { file: path, start: at[0], end: at[0] + old.length }, text: neu }
  } else if (cmd === 'insert') {
    const lines = current.split('\n')
    const n = Number(input.insert_line)
    const ins = String(input.insert_text ?? input.new_str ?? '').replace(/\n$/, '')
    if (!Number.isInteger(n) || n < 0 || n > lines.length) throw new Error(`insert_line must be between 0 and ${lines.length}`)
    lines.splice(n, 0, ...ins.split('\n'))
    next = lines.join('\n')
  } else {
    throw new Error(`unknown command ${cmd}`)
  }
  return { path, before: current === undefined ? null : current, after: next, ...(span ? { span } : {}) }
}
