// Go-to-definition: where the module, function or variable `name` used at `pos` in `from` is defined.
import type { Span, Stmt } from './ast'
import { parseCached } from './parser'

export const norm = (p: string) => {
  const out: string[] = []
  for (const seg of p.split('/')) seg === '..' ? out.pop() : seg && seg !== '.' && out.push(seg)
  return out.join('/')
}

const SCOPING_CALLS = new Set(['for', 'let', 'intersection_for', 'each'])
const body = (s: Stmt | null): Stmt[] => (!s ? [] : s.type === 'block' ? s.body : [s])

/** Innermost scope first (parameters, loop and let variables, locals of the enclosing module or
 *  body), then the file's top level, then included files (everything) and used files (modules
 *  and functions only, as OpenSCAD's `use` imports), then modules and functions anywhere. */
export function findDef(name: string, from: string, pos: number, files: Record<string, string>): Span | null {
  if (files[from] === undefined) return null
  const own = parseCached(files[from], from).stmts
  const local = scoped(own, name, pos)
  if (local) return local
  const order: { file: string; vars: boolean }[] = [{ file: from, vars: true }]
  for (let i = 0; i < order.length; i++) {
    const { file, vars } = order[i]
    const stmts = i === 0 ? own : parseCached(files[file], file).stmts
    const hit = top(stmts, name, vars)
    if (hit) return hit
    const dir = file.includes('/') ? file.slice(0, file.lastIndexOf('/')) : ''
    for (const s of stmts) {
      if (s.type !== 'include' && s.type !== 'use') continue
      const f = [norm(dir ? `${dir}/${s.path}` : s.path), norm(s.path)].find(c => c in files)
      if (f && !order.some(o => o.file === f)) order.push({ file: f, vars: vars && s.type === 'include' })
    }
  }
  for (const f of Object.keys(files)) {
    if (order.some(o => o.file === f)) continue
    const hit = top(parseCached(files[f], f).stmts, name, false)
    if (hit) return hit
  }
  return null
}

/** Definitions made directly in this statement list; the last assignment wins, as in OpenSCAD. */
function top(stmts: Stmt[], name: string, vars: boolean): Span | null {
  let variable: Span | null = null
  for (const s of stmts) {
    if ((s.type === 'module_def' || s.type === 'function_def') && s.name === name) return s.span
    if (vars && s.type === 'assign' && s.name === name) variable = s.span
  }
  return variable
}

/** Walk down the statements that contain `pos`, answering from the innermost scope outward. */
function scoped(stmts: Stmt[], name: string, pos: number): Span | null {
  const s = stmts.find(x => x.span.start <= pos && pos <= x.span.end)
  if (!s) return null
  let own: Span | null = null
  let inner: Stmt[] = []
  if (s.type === 'module_def') {
    own = s.params.find(p => p.name === name)?.span ?? null
    inner = body(s.body)
  } else if (s.type === 'function_def') {
    own = s.params.find(p => p.name === name)?.span ?? null
  } else if (s.type === 'call') {
    if (SCOPING_CALLS.has(s.name)) own = s.args.find(a => a.name === name)?.span ?? null
    inner = body(s.child)
  } else if (s.type === 'block') {
    inner = s.body
  } else if (s.type === 'if') {
    inner = [...body(s.then), ...body(s.else)]
  }
  return scoped(inner, name, pos) ?? own ?? (inner.length ? top(inner, name, true) : null)
}
