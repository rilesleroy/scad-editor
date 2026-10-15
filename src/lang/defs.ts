// Go-to-definition: where a module, function or variable named `name` is defined, as seen from `from`.
import type { Span, Stmt } from './ast'
import { parse } from './parser'

const norm = (p: string) => {
  const out: string[] = []
  for (const seg of p.split('/')) seg === '..' ? out.pop() : seg && seg !== '.' && out.push(seg)
  return out.join('/')
}

/** Searches `from`, then the files it includes/uses (breadth first), then every other file. */
export function findDef(name: string, from: string, files: Record<string, string>): Span | null {
  const order = [from]
  for (let i = 0; i < order.length; i++) {
    const src = files[order[i]]
    if (src === undefined) continue
    const { stmts } = parse(src, order[i])
    const hit = search(stmts, name)
    if (hit) return hit
    const dir = order[i].includes('/') ? order[i].slice(0, order[i].lastIndexOf('/')) : ''
    for (const s of stmts) {
      if (s.type !== 'include' && s.type !== 'use') continue
      const f = [norm(dir ? `${dir}/${s.path}` : s.path), norm(s.path)].find(c => c in files)
      if (f && !order.includes(f)) order.push(f)
    }
  }
  for (const f of Object.keys(files)) {
    if (order.includes(f)) continue
    const hit = search(parse(files[f], f).stmts, name)
    if (hit) return hit
  }
  return null
}

// modules and functions win over variables of the same name
function search(stmts: Stmt[], name: string): Span | null {
  let variable: Span | null = null
  const visit = (ss: Stmt[]): Span | null => {
    for (const s of ss) {
      if ((s.type === 'module_def' || s.type === 'function_def') && s.name === name) return s.span
      if (s.type === 'assign' && s.name === name) variable ??= s.span
      const inner = s.type === 'module_def' ? [s.body] : s.type === 'block' ? s.body : []
      const hit = visit(inner)
      if (hit) return hit
    }
    return null
  }
  return visit(stmts) ?? variable
}
