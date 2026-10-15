// System prompt: frozen for the whole conversation (Claude's prompt cache and preserved
// thinking both require the prefix to stay byte-identical). Live state rides on each user turn.
import type { Stmt } from '../lang/ast'
import { parse } from '../lang/parser'
import { normPath } from '../lang/eval'
import { active, dirty, disk, fileText, files, highlight, shown } from '../ui/store'

const BASE = `You are the CAD agent inside scad-editor, a browser IDE for OpenSCAD. You change .scad files; the IDE re-evaluates them instantly and the user sees the result in a live 3D view next to this chat.

# Tools
- edit_file / str_replace_based_edit_tool: view, create, str_replace, insert. Paths are relative to the project root. Every change is saved, shown in the user's editor (they can undo it), re-evaluated, and answered with an eval report.
- render: a 2×2 image (iso, front, top, right) plus the eval report. Use it when shape or orientation is the question; images are expensive.
- inspect: the evaluated instance tree (the CSG tree after modules and loops expand) with resolved calls, source lines and world bounding boxes. Use it for exact positions and sizes.
- status: the eval report for the open file.
- export_stl: write STL files for the open file's parts, next to it. Use it when the user asks for printable files.

# Language
OpenSCAD 2021 semantics: modules, functions, children(), $fn/$fa/$fs, let/each/list comprehensions, include/use, # % ! * modifiers. Not supported yet: text(), import(), surface(), projection().
Extensions (no-ops in stock OpenSCAD via \`use <scad-editor.scad>\`):
- part("name", "Color") child; — a named, separately exportable part.
- check("label", condition); — evaluated after the geometry exists, like a test. Conditions may use bbox(part) → [[minx,miny,minz],[maxx,maxy,maxz]], size(part) → [x,y,z], volume(part) in mm³, bodies(part) → number of disconnected pieces, gap(a, b) → minimum distance, overlap(a, b) → intersection volume.
- Top-level literal assignments with Customizer comments become sliders: \`wall = 2.4; // [1.2:0.1:5] side wall\`.

# Conventions
Millimetres. Z is up; the front of a part faces −Y. Model printable parts in print orientation, resting on z = 0. Cutters overshoot the faces they cut by at least 0.01 to avoid coplanar faces. Prefer named parameters over magic numbers, and modules for repeated features.

# How to work
1. When a request has measurable requirements, write them as parameters and check()s first.
2. Make focused edits with str_replace. Read the eval report after every edit and fix errors before moving on.
3. Use inspect for numbers and render to see the shape. Don't render after every small edit.
4. Stop when the checks pass and the model does what was asked. Then summarize what you changed in a few short lines.`

/** Signatures (with their doc comments) of modules and functions the open file includes or uses. */
function libraryApi(entry: string): string {
  const seen = new Set<string>()
  const out: string[] = []
  const visit = (file: string) => {
    const src = disk.get(file)
    if (src === undefined || seen.has(file)) return
    seen.add(file)
    const stmts = parse(src, file).stmts
    for (const s of stmts) {
      if (s.type !== 'include' && s.type !== 'use') continue
      const dir = file.includes('/') ? file.slice(0, file.lastIndexOf('/') + 1) : ''
      const target = [normPath(dir + s.path), normPath(s.path)].find(p => disk.has(p))
      if (!target) continue
      const defs = signatures(parse(disk.get(target)!, target).stmts, disk.get(target)!)
      if (defs.length) out.push(`## ${target} (${s.type}d by ${file})\n${defs.join('\n')}`)
      visit(target)
    }
  }
  visit(entry)
  return out.join('\n\n')
}

function signatures(stmts: Stmt[], src: string): string[] {
  const out: string[] = []
  for (const s of stmts) {
    if (s.type !== 'module_def' && s.type !== 'function_def') continue
    const params = s.params.map(p => (p.def ? `${p.name} = ${src.slice(p.def.span.start, p.def.span.end)}` : p.name)).join(', ')
    const doc: string[] = []
    let i = src.lastIndexOf('\n', s.span.start - 1)
    while (i > 0) {
      const prev = src.lastIndexOf('\n', i - 1)
      const line = src.slice(prev + 1, i).trim()
      if (!line.startsWith('//')) break
      doc.unshift(line.replace(/^\/\/+\s?/, ''))
      i = prev
    }
    out.push(`${s.type === 'module_def' ? 'module' : 'function'} ${s.name}(${params})${doc.length ? `  // ${doc.join(' ')}` : ''}`)
  }
  return out
}

export function systemPrompt(): string {
  const scad = files.value.filter(f => f.endsWith('.scad'))
  const lib = active.value ? libraryApi(active.value) : ''
  return [
    BASE,
    `# Project\nFiles:\n${scad.map(f => `- ${f}`).join('\n')}`,
    lib && `# Library available to the open file\n${lib}`,
  ].filter(Boolean).join('\n\n')
}

/** Live IDE state, appended to each user message. */
export function ideContext(): string {
  const parts = [`open file: ${active.value ?? 'none'}${dirty.value ? ' (unsaved edits)' : ''}`]
  const tree = shown.value?.result.tree
  const sel = highlight.value
  if (tree && sel.length) {
    const find = (n: typeof tree): typeof tree | null => (n.id === sel[0] ? n : n.children.map(find).find(Boolean) ?? null)
    const n = find(tree)
    if (n?.site && n.site.file === active.value) {
      const line = (fileText(n.site.file) ?? '').slice(0, n.site.start).split('\n').length
      parts.push(`selected: ${n.label} at L${line}${sel.length > 1 ? ` (${sel.length} instances)` : ''}`)
    }
  }
  return `\n\n[IDE · ${parts.join(' · ')}]`
}
