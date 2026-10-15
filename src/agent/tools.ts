// The agent's tools. They act on the same buffers, disk copies and evaluator as the UI,
// so every agent edit shows up in the editor and the 3D view immediately.
import type { Span } from '../lang/ast'
import type { EvalResult, TreeNode } from '../kernel/run'
import { active, applyFile, dirty, disk, evalNow, exportStl, fileText, files, open, result, shown, view } from '../ui/store'

import { EDIT, type ToolSpec } from './llm'

export type ToolOutput = { text: string; image?: string; isError?: boolean }

export const TOOLS: ToolSpec[] = [
  {
    name: EDIT,
    description:
      'View, create and edit project files (paths relative to the project root, e.g. "chair_macropad/chair_macropad.scad"). ' +
      'Commands: view (a file with line numbers, or a directory listing), create (write a whole .scad file), ' +
      'str_replace (replace exactly one occurrence of old_str with new_str), insert (insert_text after line insert_line; 0 = top). ' +
      'Every change is saved, shown in the editor, re-evaluated, and answered with an eval report.',
    schema: {
      type: 'object',
      properties: {
        command: { type: 'string', enum: ['view', 'create', 'str_replace', 'insert'] },
        path: { type: 'string', description: 'project-relative path; "" or a folder lists files' },
        view_range: { type: 'array', items: { type: 'integer' }, description: 'view: [first, last] line, 1-based; last = -1 means end of file' },
        file_text: { type: 'string', description: 'create: the full file contents' },
        old_str: { type: 'string', description: 'str_replace: exact text to replace; must occur exactly once' },
        new_str: { type: 'string', description: 'str_replace: replacement text' },
        insert_line: { type: 'integer', description: 'insert: line after which to insert (0 = top of file)' },
        insert_text: { type: 'string', description: 'insert: text to insert' },
      },
      required: ['command', 'path'],
    },
  },
  {
    name: 'render',
    description:
      'Render the model as a 2×2 image (iso, front = looking toward +Y, top = looking down -Z, right = looking toward -X; ' +
      'X red, Y green, Z blue) plus the eval report. Use it when shape or orientation matters; images are expensive, so prefer inspect for numbers.',
    schema: {
      type: 'object',
      properties: {
        views: { type: 'array', items: { type: 'string', enum: ['iso', 'front', 'top', 'right'] }, description: 'default: all four' },
        path: { type: 'string', description: 'file to show; switches the editor to it (default: the open file)' },
      },
    },
  },
  {
    name: 'inspect',
    description:
      'The evaluated instance tree: the CSG tree after modules, loops and conditionals expand, one line per instance with its ' +
      'resolved call, source line and world bounding box [min]..[max]. Identical siblings are folded (×N). ' +
      'Give `line` to see only what the call on that line produced.',
    schema: {
      type: 'object',
      properties: {
        line: { type: 'integer', description: 'only instances created by the call on this line of the open file' },
        depth: { type: 'integer', description: 'levels to show (default 4)' },
        path: { type: 'string', description: 'file to inspect; switches the editor to it (default: the open file)' },
      },
    },
  },
  {
    name: 'export_stl',
    description: 'Write binary STL files for the parts of the open file, next to it (<file>_<part>.stl, or <file>.stl for a single unnamed part). Only works when the file evaluates without errors.',
    schema: {
      type: 'object',
      properties: {
        part: { type: 'string', description: 'export only this part (default: every part)' },
        path: { type: 'string', description: 'file to export; switches the editor to it (default: the open file)' },
      },
    },
  },
  {
    name: 'status',
    description: 'The current eval report for the open file: errors, warnings, parts (bbox, size, bodies, volume), checks, echo output.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'file to evaluate; switches the editor to it' } } },
  },
]

// --- helpers -------------------------------------------------------------------

/** Canonical project-relative path, resolved the way the server resolves it. A leading ".." is
 *  kept so the server still refuses paths outside the project. */
const norm = (p: unknown) => {
  const out: string[] = []
  for (const seg of String(p ?? '').trim().split('/')) {
    if (seg === '..') out.length && out[out.length - 1] !== '..' ? out.pop() : out.push(seg)
    else if (seg && seg !== '.') out.push(seg)
  }
  return out.join('/')
}
const r3 = (x: number) => +x.toFixed(3)
const box = (b: [number[], number[]] | null) => (b ? `[${b[0].map(r3).join(', ')}]..[${b[1].map(r3).join(', ')}]` : 'empty')

function lineOf(span: Span) {
  const src = fileText(span.file) ?? ''
  return src.slice(0, span.start).split('\n').length
}
const where = (s: Span | null) => (!s ? '' : s.file === active.value ? `L${lineOf(s)}` : `${s.file}:${lineOf(s)}`)

export function report(r: EvalResult | null): string {
  if (!r) return 'no file is open'
  const errs = r.diags.filter(d => d.severity === 'error')
  const warns = r.diags.filter(d => d.severity === 'warning')
  const out = [r.ok
    ? `${active.value}: ok · ${(r.stats.evalMs + r.stats.geomMs).toFixed(0)} ms · ${r.stats.nodes} instances`
    : `${active.value}: FAILED with ${errs.length} error(s); the 3D view still shows the last good model`]
  for (const d of [...errs, ...warns].slice(0, 20)) out.push(`${d.severity} ${where(d.span)}: ${d.message}`)
  if (errs.length + warns.length > 20) out.push(`… ${errs.length + warns.length - 20} more diagnostics`)
  for (const p of r.parts) {
    const size = p.bbox ? p.bbox[1].map((x, i) => r3(x - p.bbox![0][i])).join(' × ') : '0'
    out.push(`part "${p.name}": bbox ${box(p.bbox)} · size ${size} mm · ${p.bodies} bod${p.bodies === 1 ? 'y' : 'ies'} · ${(p.volume / 1000).toFixed(2)} cm³`)
  }
  for (const c of r.checks) out.push(`check ${c.pass ? '✓' : '✗'} ${c.label}${c.detail ? ` (${c.detail})` : ''}`)
  for (const e of r.echo.slice(0, 20)) out.push(e)
  return out.join('\n')
}

function outline(nodes: TreeNode[], depth: number, maxDepth: number, out: string[]) {
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i]
    let k = 1 // fold runs of identical siblings (loops)
    while (i + k < nodes.length && nodes[i + k].label === n.label && nodes[i + k].site?.start === n.site?.start && box(nodes[i + k].bbox) === box(n.bbox)) k++
    out.push(`${'  '.repeat(depth)}${n.mod}${n.label}${k > 1 ? ` ×${k}` : ''}  ${where(n.site)}  ${box(n.bbox)}`)
    if (depth + 1 < maxDepth) outline(n.children, depth + 1, maxDepth, out)
    else if (n.children.length) out.push(`${'  '.repeat(depth + 1)}… ${n.children.length} children`)
    i += k - 1
  }
}

/** Make `path` the open file (never discarding the user's unsaved edits), then evaluate it. */
function switchTo(p: string) {
  if (!p || p === active.value) return
  if (!disk.has(p)) throw new Error(`no such file: ${p}`)
  if (dirty.value) throw new Error(`${active.value} has unsaved edits by the user; ask them to save before switching files`)
  open(p)
}

async function ensure(path: unknown): Promise<EvalResult | null> {
  switchTo(norm(path))
  return evalNow()
}

function listing(prefix: string) {
  const all = files.value.filter(f => f.endsWith('.scad') && (!prefix || f.startsWith(prefix + '/')))
  return all.length ? all.join('\n') : `no .scad files under "${prefix}"`
}

// --- the tools -----------------------------------------------------------------

async function edit(input: Record<string, any>): Promise<ToolOutput> {
  const path = norm(input.path)
  const cmd = input.command
  const current = path ? fileText(path) : undefined
  if (cmd === 'view') {
    if (current === undefined) return { text: listing(path) }
    const lines = current.split('\n')
    const [a, b] = Array.isArray(input.view_range) ? input.view_range : [1, -1]
    const first = Math.max(1, Number(a) || 1)
    const last = b === -1 || b === undefined ? lines.length : Math.min(Number(b), lines.length)
    if (first > last) return { text: `view_range [${a}, ${b}] is outside ${path} (${lines.length} lines)`, isError: true }
    return { text: lines.slice(first - 1, last).map((l, i) => `${String(i + first).padStart(5)}\t${l}`).join('\n') }
  }
  if (!path.endsWith('.scad')) return { text: 'only .scad files can be written', isError: true }
  let next: string
  let span: { span: Span; text: string } | undefined
  if (cmd === 'create') {
    if (typeof input.file_text !== 'string') return { text: 'create needs file_text', isError: true }
    next = input.file_text
  } else if (current === undefined) {
    return { text: `no such file: ${path}. Files:\n${listing('')}`, isError: true }
  } else if (cmd === 'str_replace') {
    const old = input.old_str
    if (typeof old !== 'string' || !old) return { text: 'str_replace needs old_str', isError: true }
    const at: number[] = []
    for (let i = current.indexOf(old); i >= 0; i = current.indexOf(old, i + 1)) at.push(i)
    if (!at.length) return { text: `old_str was not found in ${path}; view the file and copy the text exactly (including whitespace)`, isError: true }
    if (at.length > 1) return { text: `old_str occurs ${at.length} times (lines ${at.map(i => current.slice(0, i).split('\n').length).join(', ')}); include more context so it is unique`, isError: true }
    const neu = String(input.new_str ?? '')
    next = current.slice(0, at[0]) + neu + current.slice(at[0] + old.length)
    span = { span: { file: path, start: at[0], end: at[0] + old.length }, text: neu }
  } else if (cmd === 'insert') {
    const lines = current.split('\n')
    const n = Number(input.insert_line)
    const ins = String(input.insert_text ?? input.new_str ?? '').replace(/\n$/, '')
    if (!Number.isInteger(n) || n < 0 || n > lines.length) return { text: `insert_line must be between 0 and ${lines.length}`, isError: true }
    lines.splice(n, 0, ...ins.split('\n'))
    next = lines.join('\n')
  } else {
    return { text: `unknown command ${cmd}`, isError: true }
  }
  await applyFile(path, next, span)
  // evaluate the file that was just written, so its errors come back (switching only if that's safe)
  if (path !== active.value && !dirty.value) open(path)
  const r = await evalNow()
  return { text: `${cmd === 'create' ? 'created' : 'edited'} ${path}\n\n${report(r)}` }
}

export async function runTool(name: string, input: Record<string, any>): Promise<ToolOutput> {
  try {
    if (name === EDIT) return await edit(input)
    if (name === 'status') return { text: report(await ensure(input.path)) }
    if (name === 'export_stl') {
      await ensure(input.path)
      const written = await exportStl(typeof input.part === 'string' && input.part ? input.part : undefined)
      return { text: `wrote ${written.join(', ')}` }
    }
    if (name === 'inspect') {
      const r = await ensure(input.path)
      // never outline a stale tree: its source offsets belong to older text
      const tree = r?.ok ? r.tree : null
      if (!tree) return { text: report(r) }
      let roots = tree.children
      if (input.line) {
        roots = []
        const visit = (n: TreeNode) => {
          if (n.site?.file === active.value && lineOf(n.site) === input.line) roots.push(n)
          else n.children.forEach(visit)
        }
        visit(tree)
        if (!roots.length) return { text: `no instances come from line ${input.line} of ${active.value}` }
      }
      const out: string[] = []
      outline(roots, 0, Math.max(1, Number(input.depth) || 4), out)
      const cut = out.length > 250 ? [...out.slice(0, 250), `… ${out.length - 250} more lines; narrow with line or depth`] : out
      return { text: cut.length ? cut.join('\n') : `${active.value} creates no geometry at the top level (only definitions?)\n\n${report(r)}` }
    }
    if (name === 'render') {
      const r = await ensure(input.path)
      const views = Array.isArray(input.views) && input.views.length ? input.views : ['iso', 'front', 'top', 'right']
      // snapshot applies the current good result itself; with none, there's nothing true to show
      const image = shown.value ? view.snapshot(views) : null
      if (!image) return { text: `nothing to render\n\n${report(r ?? result.value)}`, isError: true }
      return { text: `views: ${views.join(', ')}\n\n${report(r ?? result.value)}`, image }
    }
    return { text: `unknown tool ${name}`, isError: true }
  } catch (e) {
    return { text: (e as Error).message, isError: true }
  }
}
