// Customizer-style parameters: top-level literal assignments, with ranges from the
// trailing `// [min:step:max]` comment, a description from the comment line above,
// and groups from `/* [Group] */` markers. Same conventions as OpenSCAD's Customizer.
import type { Expr, Span, Stmt } from './ast'
import { norm } from './defs'
import { parse } from './parser'

export type ParamValue = number | boolean | string | number[]
export type Param = {
  name: string
  value: ParamValue
  span: Span // the value expression, which gets rewritten on change
  description: string
  group: string
  min?: number
  max?: number
  step?: number
  options?: { value: number | string; label: string }[]
}

function literal(e: Expr): ParamValue | undefined {
  if (e.type === 'num' || e.type === 'bool' || e.type === 'str') return e.value
  if (e.type === 'unary' && e.op === '-' && e.arg.type === 'num') return -e.arg.value
  if (e.type === 'vec') {
    const xs = e.items.map(literal)
    if (xs.length && xs.every(x => typeof x === 'number')) return xs as number[]
  }
  return undefined
}

function spec(raw: string, p: Param) {
  const parts = raw.split(':').map(s => s.trim())
  const nums = parts.map(Number)
  if (!raw.includes(',') && nums.every(n => !isNaN(n))) {
    if (nums.length === 1) { p.min = 0; p.max = nums[0] }
    else if (nums.length === 2) { p.min = nums[0]; p.max = nums[1] }
    else { p.min = nums[0]; p.step = nums[1]; p.max = nums[2] }
    return
  }
  p.options = raw.split(',').map(o => {
    const [v, label] = o.split(':').map(s => s.trim())
    const value = isNaN(Number(v)) ? v.replace(/^"|"$/g, '') : Number(v)
    return { value, label: label ?? String(value) }
  })
}

export function extractParams(stmts: Stmt[], src: string): Param[] {
  const groups = [...src.matchAll(/\/\*\s*\[([^\]]+)\]\s*\*\//g)].map(m => ({ at: m.index!, name: m[1].trim() }))
  const out: Param[] = []
  for (const s of stmts) {
    if (s.type !== 'assign' || s.name.startsWith('$')) continue
    const value = literal(s.value)
    if (value === undefined) continue
    const group = groups.filter(g => g.at < s.span.start).pop()?.name ?? 'Parameters'
    if (group.toLowerCase() === 'hidden') continue
    const lineEnd = src.indexOf('\n', s.span.end)
    const trailing = src.slice(s.span.end, lineEnd < 0 ? undefined : lineEnd)
    const lineStart = src.lastIndexOf('\n', s.span.start - 1) + 1
    const prevStart = src.lastIndexOf('\n', lineStart - 2) + 1
    const prev = src.slice(prevStart, Math.max(prevStart, lineStart - 1)).trim()
    const p: Param = { name: s.name, value, span: s.value.span, group, description: '' }
    const range = /\/\/\s*\[([^\]]*)\]/.exec(trailing)
    if (range) spec(range[1], p)
    const tail = /\/\/\s*(?:\[[^\]]*\])?\s*(.*)$/.exec(trailing)?.[1] ?? ''
    // the trailing comment describes this line; fall back to a plain (non-banner) comment line above
    const above = prev.startsWith('//') && !/^\/\/\s*(\[|[-=*#]{3})/.test(prev) ? prev.replace(/^\/\/+\s*/, '') : ''
    p.description = tail.trim() || above
    out.push(p)
  }
  return out
}

/** The parameters of the files `file` include<>s directly (resolved as go-to-definition does), one entry per file;
 *  names `file` assigns itself are left out, since its own assignment wins. A param's span.file is its file.
 *  read: a project file's current text, undefined if there is none. */
export function includedParams(stmts: Stmt[], file: string, read: (p: string) => string | undefined): { file: string; params: Param[] }[] {
  const own = new Set(stmts.flatMap(s => (s.type === 'assign' ? [s.name] : [])))
  const dir = file.includes('/') ? file.slice(0, file.lastIndexOf('/') + 1) : ''
  const out: { file: string; params: Param[] }[] = []
  for (const s of stmts) {
    if (s.type !== 'include') continue
    const f = [norm(dir + s.path), norm(s.path)].find(c => read(c) !== undefined)
    if (!f || f === file || out.some(o => o.file === f)) continue
    const src = read(f)!
    const params = extractParams(parse(src, f).stmts, src).filter(p => !own.has(p.name))
    if (params.length) out.push({ file: f, params })
  }
  return out
}

export function formatParam(v: ParamValue): string {
  if (Array.isArray(v)) return `[${v.join(', ')}]`
  if (typeof v === 'string') return JSON.stringify(v)
  return String(v)
}
