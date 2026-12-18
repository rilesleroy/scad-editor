// The agent's tools. They act on the same buffers, disk copies and evaluator as the UI,
// so every agent edit shows up in the editor and the 3D view immediately.
import type { Span } from '../lang/ast'
import type { EvalResult, TreeNode } from '../kernel/run'
import { board, type Board } from '../lang/kicad'
import { eng } from '../electronics/calc'
import { boardRules, bom, connectivity, DEFAULT_RULES, drc, traceCapacity, type Rules } from '../electronics/checks'
import { erc, netlist, parseSchematic } from '../electronics/schematic'
import { simulate, type SimOutput, type SimResult } from '../electronics/sim'
import { parseNetlist, type Problem } from '../electronics/spice'
import { active, applyFile, boards, CATALOG, dirty, disk, evaluateForVerification, evalNow, exportProjectZip, fileText, files, isModel, open, project, readFile, result, schematics, scopedFiles, shown, view } from '../ui/store'
import { entryOf, inScope } from '../ui/manifest'
import { parse } from '../lang/parser'
import { bomText, parseCatalog, partsBom } from '../analysis/bom'

import { EDIT, type ToolSpec } from './llm'
import { norm, planEdit, type PlannedEdit } from './edits'
import type { FileVerification } from './verification'

export type ToolOutput = { text: string; image?: string; isError?: boolean; verification?: FileVerification }

export const TOOLS: ToolSpec[] = [
  {
    name: EDIT,
    description:
      'View, create and edit project files (paths relative to the project root, e.g. "chair_macropad/chair_macropad.scad"). ' +
      'Commands: view (a file with line numbers, or a directory listing), create (write a whole .scad model or .cir/.sp SPICE netlist), ' +
      'str_replace (replace exactly one occurrence of old_str with new_str), insert (insert_text after line insert_line; 0 = top). ' +
      'Every change is saved and shown in the editor; a .scad change is re-evaluated and answered with an eval report (after the first, it leaves out passing checks, parts and echo lines unchanged since the previous one; status gives the full report), a netlist change is simulated and answered with a simulation summary. ' +
      'KiCad .kicad_pcb/.kicad_sch files are read-only and too big to view: use board_info / schematic_info.',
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
    name: 'export_project',
    description: 'Download the project as a .zip: every source file (models, PCBs, schematics, netlists, catalog) plus the open model\'s print-pose STLs, BOM CSV and shopping list, under exports/. STLs are only ever made for this zip; nothing is written into the project. Only works when the file evaluates without errors.',
    schema: {
      type: 'object',
      properties: {
        path: { type: 'string', description: 'model to export; switches the editor to it (default: the open file)' },
      },
    },
  },
  {
    name: 'bom',
    description:
      'Bill of materials for the open file: printed parts (path, material, qty, volume, mass at the part\'s infill) and bought vitamin() parts ' +
      '(id, qty multiplied through loops, where used, unit price, on hand, short, mass) joined by id with parts/catalog.csv, boards placed with pcb() (one fab line each with its component BOM), ' +
      'plus totals (cost, mass, parts to print, distinct parts to buy). A vitamin with no vitamin(mass =) and no catalog mass_g is unweighed: its mass is blank and it is left out of the mass total (counted as unweighed). ' +
      'A blank catalog cell or a missing id shows as no price / on hand ?.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'file to evaluate; switches the editor to it' } } },
  },
  {
    name: 'status',
    description: 'The current eval report for the open file: errors, warnings, parts (bbox, size, bodies, volume), checks, echo output.',
    schema: { type: 'object', properties: { path: { type: 'string', description: 'file to evaluate; switches the editor to it' } } },
  },
  {
    name: 'board_info',
    description:
      'Read a KiCad board (.kicad_pcb, read-only). Coordinates are mm, Y up, the outline starting at [0, 0] (the frame pcb_*() use). ' +
      'summary: size, thickness, copper layers, counts, components (ref, value, footprint, side, position, rotation, height, dissipated power), ' +
      'nets with pad counts, design-rule check and unrouted connections, current capacity of power nets\' narrowest tracks, BOM. ' +
      'Other details give one of those sections in full: components, nets (with every pad), drc, bom.',
    schema: {
      type: 'object',
      properties: {
        path: { type: 'string', description: 'project-relative .kicad_pcb path' },
        detail: { type: 'string', enum: ['summary', 'components', 'nets', 'drc', 'bom'], description: 'default: summary' },
        offset: { type: 'integer', description: 'line to start from, for a list cut at 8000 characters' },
      },
      required: ['path'],
    },
  },
  {
    name: 'schematic_info',
    description:
      'Read a KiCad schematic (.kicad_sch, read-only; one sheet, hierarchical sheets are not descended into). ' +
      'summary: title, counts and the parts, nets and ERC sections, shortened; parts: every part with value, library symbol, footprint and pins; ' +
      'nets: every net (KiCad\'s board names, e.g. "/SDA") with its ref.pin list; erc: electrical-rule issues.',
    schema: {
      type: 'object',
      properties: {
        path: { type: 'string', description: 'project-relative .kicad_sch path' },
        detail: { type: 'string', enum: ['summary', 'nets', 'erc', 'parts'], description: 'default: summary' },
        offset: { type: 'integer', description: 'line to start from, for a list cut at 8000 characters' },
      },
      required: ['path'],
    },
  },
  {
    name: 'simulate',
    description:
      'Simulate a SPICE netlist (.cir/.sp, its current text) and summarise every analysis: errors and warnings with line numbers, ' +
      '.op values; per probed trace, .dc/.tran min, max, final and average (time-weighted for .tran) plus values at `at`; ' +
      '.ac gain at the lowest frequency, peak gain and its frequency, -3 dB frequencies (relative to the peak) and the phase there. ' +
      'AC gains are dB re 1 V (or 1 A), so they are gains when the input source is AC 1.',
    schema: {
      type: 'object',
      properties: {
        path: { type: 'string', description: 'project-relative .cir or .sp path' },
        probes: { type: 'array', items: { type: 'string' }, description: 'traces, e.g. ["out", "v(X1.int)", "i(V1)"]; a bare name means v(name). Default: node voltages (at most 12)' },
        at: { type: 'array', items: { type: 'number' }, description: 'sample points: times in s (.tran), sweep values (.dc), frequencies in Hz (.ac)' },
      },
      required: ['path'],
    },
  },
  {
    name: 'grep',
    description:
      'Search project source for text or a regex; returns matches as `path:line: text`, capped at 200. ' +
      'Use it to find where a module, function or part is defined instead of viewing whole files.',
    schema: {
      type: 'object',
      properties: {
        pattern: { type: 'string', description: 'text to find, or a regex when regex is true' },
        path: { type: 'string', description: 'search this one file/folder only (default: the whole project)' },
        regex: { type: 'boolean', description: 'treat pattern as a regular expression' },
      },
      required: ['pattern'],
    },
  },
  {
    name: 'delegate',
    description:
      'Split a task among N parallel sub-agents. Use it when the task has independent parts that can be worked on ' +
      'in separate files at the same time (e.g. different models, or different sections of a project). You may pass ' +
      'assignments: one {task, scope} per worker describing exactly what that worker should do and which files it owns; ' +
      'prefer this whenever you can split the work, so each worker gets a focused task and the approval preview shows the ' +
      'per-worker tasks. Without assignments, the task and scope are split automatically among the agents (legacy behaviour). ' +
      'Returns each agent\'s summary and which files it changed.',
    schema: {
      type: 'object',
      properties: {
        task: { type: 'string', description: 'what the sub-agents should do, broken into independent parts' },
        agents: { type: 'integer', description: 'how many sub-agents to spawn (1–6; default 2)' },
        scope: { type: 'array', items: { type: 'string' }, description: 'files/folders to split among the agents (default: the active project\'s files)' },
        assignments: {
          type: 'array',
          minItems: 1,
          maxItems: 6,
          description: 'optional explicit per-worker task/ownership: one entry per sub-agent (1–6), each with its own task and the files it may edit; overrides the automatic split',
          items: {
            type: 'object',
            properties: {
              task: { type: 'string', description: 'this worker\'s part of the task' },
              scope: { type: 'array', items: { type: 'string' }, description: 'the files/folders this worker may edit' },
            },
            required: ['task', 'scope'],
          },
        },
      },
      required: ['task'],
    },
  },
]

// --- helpers -------------------------------------------------------------------

const VIEW_MAX = 100_000
const r3 = (x: number) => +x.toFixed(3)
const box = (b: [number[], number[]] | null) => (b ? `[${b[0].map(r3).join(', ')}]..[${b[1].map(r3).join(', ')}]` : 'empty')

function lineOf(span: Span) {
  const src = fileText(span.file) ?? ''
  return src.slice(0, span.start).split('\n').length
}
const where = (s: Span | null) => (!s ? '' : s.file === active.value ? `L${lineOf(s)}` : `${s.file}:${lineOf(s)}`)

/** Per owner ('' = the main agent, else a sub-agent id) and per file, every line of the last report it got. */
const lastSent = new Map<string, Set<string>>()
/** Whose reports are deduped right now: null = the chat agent itself; harness.ts sets each sub-agent's id. */
let reportOwner: string | null = null
/** Point the dedupe state at an owner (a sub-agent), or back at the main agent with null. */
export const setReportOwner = (id: string | null) => { reportOwner = id }
/** A new or reloaded conversation hasn't seen any report. */
export const resetReports = () => lastSent.clear()

/** The eval report. `changesOnly`: leave out passing checks, parts and echo lines identical to the
 *  previous changesOnly report for this file (errors, warnings and failing checks always stay). */
export function report(r: EvalResult | null, changesOnly = false): string {
  // evalNow() also returns null while a netlist is open, which is not "nothing open"
  if (!r) return active.value ? `${active.value} is not a .scad model; pass a .scad path (or use simulate for a netlist)` : 'no file is open'
  const errs = r.diags.filter(d => d.severity === 'error')
  const warns = r.diags.filter(d => d.severity === 'warning')
  const head = [r.ok
    ? `${active.value}: ok · ${(r.stats.evalMs + r.stats.geomMs).toFixed(0)} ms · ${r.stats.nodes} instances`
    : `${active.value}: FAILED with ${errs.length} error(s); the 3D view still shows the last good model`]
  for (const d of [...errs, ...warns].slice(0, 20)) head.push(`${d.severity} ${where(d.span)}: ${d.message}`)
  if (errs.length + warns.length > 20) head.push(`… ${errs.length + warns.length - 20} more diagnostics`)
  const parts = r.parts.map(p => {
    const size = p.bbox ? p.bbox[1].map((x, i) => r3(x - p.bbox![0][i])).join(' × ') : '0'
    return `${p.kind === 'printed' ? 'part' : p.kind} "${p.name}"${p.count > 1 ? ` ×${p.count}` : ''}${p.print ? ' (placed by at=; bbox in print pose)' : ''}: bbox ${box(p.bbox)} · size ${size} mm · ${p.bodies} bod${p.bodies === 1 ? 'y' : 'ies'} · ${(p.volume / 1000).toFixed(2)} cm³`
  })
  const failing = r.checks.filter(c => !c.pass).map(c => `check ✗ ${c.label}${c.detail ? ` (${c.detail})` : ''}`)
  const passing = r.checks.filter(c => c.pass).map(c => `check ✓ ${c.label}${c.detail ? ` (${c.detail})` : ''}`)
  const echo = r.echo.slice(0, 20).map(e => (e.length > 500 ? `${e.slice(0, 500)}…` : e))
  const all = [...head, ...parts, ...failing, ...passing, ...echo]
  // one owner's report never hides lines from another's: the main agent and each sub-agent dedupe separately
  const key = `${active.value}|${reportOwner ?? ''}`
  const seen = changesOnly && active.value ? lastSent.get(key) : undefined
  if (changesOnly && active.value) lastSent.set(key, new Set(all))
  if (!seen) return all.join('\n')
  const fresh = (lines: string[]) => lines.filter(l => !seen.has(l))
  const [p, c, e] = [fresh(parts), fresh(passing), fresh(echo)]
  const same = [
    passing.length - c.length && `${passing.length - c.length} passing checks`,
    parts.length - p.length && `${parts.length - p.length} parts`,
    echo.length - e.length && `${echo.length - e.length} echo lines`,
  ].filter(Boolean)
  return [...head, ...p, ...failing, ...c, ...e, ...(same.length ? [`unchanged since the last report: ${same.join(', ')} (status lists everything)`] : [])].join('\n')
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
  if (!isModel(p)) throw new Error(`${p} is not a model${NETLIST.test(p) ? '; use simulate' : ''}`)
  if (dirty.value) throw new Error(`${active.value} has unsaved edits by the user; ask them to save before switching files`)
  open(p)
}

async function ensure(path: unknown): Promise<EvalResult | null> {
  switchTo(norm(path))
  return evalNow()
}

const NETLIST = /\.(cir|sp)$/i
const KICAD = /\.kicad_(pcb|sch)$/i

/** Design files under `prefix`; with no prefix, the active project's (scopedFiles). */
function listing(prefix: string) {
  const all = (prefix ? files.value : scopedFiles.value).filter(f => (isModel(f) || NETLIST.test(f) || KICAD.test(f)) && (!prefix || f.startsWith(prefix + '/')))
  return all.length ? all.map(f => (KICAD.test(f) ? `${f} (KiCad, read-only)` : f)).join('\n') : `no design files under "${prefix}"`
}

// --- verification ----------------------------------------------------------------

/** Bounds for a single file's evaluation during verification. Exported as a mutable object so
 *  tests can shrink the timeout; the browser path never touches it. */
export const verificationLimits = { evalMs: 30_000 }

/** Is `path` inside a library folder of the active project? Library files are not standalone
 *  models: they are verified through the models that include them, or left unverified. */
function isLibrary(path: string): boolean {
  const p = project.value
  return !!p && p.lib.some(dir => path === dir || path.startsWith(dir + '/'))
}

/** A snapshot of the project identity: changes to the active project (or its model/library set)
 *  during verification invalidate verdicts, so they are compared before trusting a result. */
const projectKey = () => { const p = project.value; return p ? `${p.dir}|${p.models.join(',')}|${p.lib.join(',')}` : '' }

/** Does `root` reach `libPath` through its include/use graph (transitively)? The whole reachable
 *  graph is traversed either way, so every unresolved include still marks coverage false even when
 *  the target was found early. Includes resolve the way the kernel does: relative to the including
 *  file's folder, with a root-relative fallback. Any model that cannot be read/parsed, or any
 *  include that cannot be resolved, sets coverage false — we cannot claim complete coverage. */
function reachesLib(root: string, libPath: string, coverage: { ok: boolean }): boolean {
  const seen = new Set<string>()
  const stack = [root]
  let reached = false
  while (stack.length) {
    const f = stack.pop()!
    if (seen.has(f)) continue
    seen.add(f)
    const src = fileText(f)
    if (src === undefined) { coverage.ok = false; continue }
    let stmts: ReturnType<typeof parse>['stmts']
    try {
      const parsed = parse(src, f)
      // parse returns errors rather than throwing: an unparseable model sets coverage false
      // (we cannot claim complete coverage), but its recovered statements are still traversed.
      if (parsed.errors.length) coverage.ok = false
      stmts = parsed.stmts
    } catch { coverage.ok = false; continue }
    for (const s of stmts) {
      if (s.type !== 'include' && s.type !== 'use') continue
      const dir = f.includes('/') ? f.slice(0, f.lastIndexOf('/')) : ''
      const resolved = [norm(dir ? `${dir}/${s.path}` : s.path), norm(s.path)].find(c => disk.has(c))
      if (!resolved) { coverage.ok = false; continue }
      if (resolved === libPath) reached = true
      stack.push(resolved)
    }
  }
  return reached
}

/** The active project's model entries that reach `libPath` through the include/use graph, plus
 *  whether the whole graph resolved (false = some model or include was unreadable, so coverage of
 *  every affected model cannot be guaranteed). */
function dependentModels(libPath: string): { models: string[]; coverage: boolean } {
  const p = project.value
  if (!p) return { models: [], coverage: true }
  const coverage = { ok: true }
  const impacted: string[] = []
  for (const m of p.models) {
    const entry = entryOf(m, files.value)
    if (!entry) { coverage.ok = false; continue }
    if (reachesLib(entry, libPath, coverage)) impacted.push(entry)
  }
  return { models: impacted, coverage: coverage.ok }
}

/** Race a side evaluation against the abort signal and a bound. Verification never switches the
 *  editor (side requests resolve only their own promise), never hangs, and never leaks an
 *  unhandled rejection or a dangling side waiter. */
async function verifyEval(path: string, signal?: AbortSignal): Promise<EvalResult | null | 'timeout' | 'aborted' | 'blocked'> {
  if (signal?.aborted) return 'aborted'
  const ctrl = new AbortController()
  const onParentAbort = () => ctrl.abort()
  signal?.addEventListener('abort', onParentAbort)
  let timedOut = false
  const evalP = evaluateForVerification(path, ctrl.signal)
  return new Promise(resolve => {
    let settled = false
    let timer: ReturnType<typeof setTimeout> | undefined
    const finish = (v: EvalResult | null | 'timeout' | 'aborted' | 'blocked') => {
      if (settled) return
      settled = true
      if (timer) clearTimeout(timer)
      signal?.removeEventListener('abort', onParentAbort)
      ctrl.signal.removeEventListener('abort', onAbort)
      resolve(v)
    }
    const onAbort = () => finish(timedOut ? 'timeout' : 'aborted')
    timer = setTimeout(() => { timedOut = true; ctrl.abort() }, verificationLimits.evalMs)
    ctrl.signal.addEventListener('abort', onAbort)
    evalP.then(r => finish(r), () => finish('blocked'))
  })
}

/** Verification verdict for one evaluated .scad model. Errors and failing checks fail it;
 *  warnings alone pass with details; null (not evaluated) is unverified. */
function scadVerification(path: string, r: EvalResult | null): FileVerification {
  if (!r) return { path, status: 'unverified', details: ['not evaluated'] }
  const errs = r.diags.filter(d => d.severity === 'error')
  const warns = r.diags.filter(d => d.severity === 'warning')
  const failing = r.checks.filter(c => !c.pass)
  if (!r.ok || errs.length) {
    return {
      path, status: 'failed',
      details: [
        ...errs.slice(0, 20).map(d => `error ${where(d.span)}: ${d.message}`),
        ...(errs.length > 20 ? [`… ${errs.length - 20} more errors`] : []),
      ],
    }
  }
  const details = [
    ...warns.slice(0, 10).map(d => `warning ${where(d.span)}: ${d.message}`),
    ...(warns.length > 10 ? [`… ${warns.length - 10} more warnings`] : []),
    ...failing.slice(0, 10).map(c => `check ✗ ${c.label}${c.detail ? ` (${c.detail})` : ''}`),
  ]
  return { path, status: failing.length ? 'failed' : 'passed', details }
}

/** Evaluate one .scad file through the side seam (never opening it or touching the editor) and
 *  classify the result. A dirty other file keeps it conservative-unverified; the file text and
 *  project identity are re-checked after evaluation so a verdict never lands on different text. */
async function verifyScadModel(path: string, signal?: AbortSignal): Promise<FileVerification> {
  const before = { src: fileText(path), project: projectKey() }
  if (before.src === undefined) return { path, status: 'unverified', details: ['no file text'] }
  if (active.value !== path && dirty.value) {
    return { path, status: 'unverified', details: [`blocked: ${active.value} has unsaved edits; cannot switch to ${path}`] }
  }
  let r: EvalResult | null | 'timeout' | 'aborted' | 'blocked'
  try {
    r = await verifyEval(path, signal)
  } catch (e) {
    return { path, status: 'unverified', details: [`evaluation failed: ${(e as Error).message}`] }
  }
  if (fileText(path) !== before.src || projectKey() !== before.project) {
    return { path, status: 'unverified', details: ['the file or project changed while verifying; re-run'] }
  }
  if (r === 'aborted') return { path, status: 'unverified', details: ['stopped: verification aborted'] }
  if (r === 'timeout') return { path, status: 'unverified', details: ['evaluation timed out'] }
  if (r === 'blocked' || r === null) return { path, status: 'unverified', details: ['not evaluated'] }
  return scadVerification(path, r)
}

/** Verify a changed library file through the models that reach it — transitively, through its own
 *  includes — so a broken consumer two hops away is still caught. Nothing references it, or the
 *  project graph cannot be fully resolved, is unverified rather than a false pass. */
async function verifyLibraryFile(path: string, signal?: AbortSignal): Promise<FileVerification> {
  const src = fileText(path)
  if (src === undefined) return { path, status: 'unverified', details: ['no file text'] }
  const parsed = parse(src, path)
  if (parsed.errors.length) return { path, status: 'failed', details: parsed.errors.slice(0, 10).map(d => `parse error: ${d.message}`) }
  const { models, coverage } = dependentModels(path)
  if (!models.length) return { path, status: 'unverified', details: ['library file: no model in the project reaches it; not evaluated standalone'] }
  let unverified: string | null = null
  for (const dep of models) {
    if (signal?.aborted) return { path, status: 'unverified', details: ['stopped: verification aborted'] }
    const v = await verifyScadModel(dep, signal)
    if (v.status === 'failed') return { path, status: 'failed', details: [`via ${dep}: ${v.details[0] ?? 'failed'}`] }
    if (v.status === 'unverified') { unverified ??= dep }
  }
  if (unverified) return { path, status: 'unverified', details: [`could not fully verify through ${unverified}`] }
  if (!coverage) return { path, status: 'unverified', details: ['could not resolve every include in the project; cannot guarantee coverage'] }
  return { path, status: 'passed', details: [`evaluated through ${models.join(', ')}`] }
}

/** Validate each changed file against the active buffer and current project. .scad models are
 *  evaluated through the side seam (never switching the editor), netlists via the simulator.
 *  Blocked, timed-out, aborted, missing or unsupported files are unverified; evaluation errors and
 *  failing checks are failed. Nothing is written. */
export async function verifyFiles(paths: string[], signal?: AbortSignal): Promise<FileVerification[]> {
  const out: FileVerification[] = []
  const p = project.value
  for (const raw of paths) {
    if (signal?.aborted) {
      out.push({ path: norm(raw), status: 'unverified', details: ['stopped: verification aborted'] })
      continue
    }
    const path = norm(raw)
    const src = path ? fileText(path) : undefined
    if (KICAD.test(path)) { out.push({ path, status: 'unverified', details: ['KiCad file: read-only, not verified'] }); continue }
    if (src === undefined) { out.push({ path, status: 'unverified', details: ['no such file or no file text'] }); continue }
    if (p && !inScope(path, p)) { out.push({ path, status: 'unverified', details: ['outside the active project'] }); continue }
    if (NETLIST.test(path)) { out.push(netlistVerificationFromRun(path, src, runNetlist(src, signal))); continue }
    if (!isModel(path)) { out.push({ path, status: 'unverified', details: ['unsupported file type'] }); continue }
    out.push(isLibrary(path) ? await verifyLibraryFile(path, signal) : await verifyScadModel(path, signal))
  }
  return out
}

// --- the tools -----------------------------------------------------------------

/** Paths written successfully by the edit_file tool since the last verification run began.
 *  Includes sub-agent writes (they go through runTool); never views. Cleared by
 *  beginVerificationRun(). The store journal still owns Undo — this is only for final
 *  verification, so a partial tool error never hides a path that did land. */
const changedPaths = new Set<string>()
export function changedPathsSinceRun(): string[] {
  return [...changedPaths].sort()
}
export function beginVerificationRun(): void {
  changedPaths.clear()
}

async function edit(input: Record<string, any>): Promise<ToolOutput> {
  const path = norm(input.path)
  const cmd = input.command
  if (KICAD.test(path)) {
    const tool = /pcb$/i.test(path) ? 'board_info' : 'schematic_info'
    return { text: `${path} is a KiCad file: read-only here (edit it in KiCad) and a huge s-expression; use ${tool} to read it`, isError: true }
  }
  const current = path ? fileText(path) : undefined
  if (cmd === 'view') {
    if (current === undefined) return { text: listing(path) }
    const lines = current.split('\n')
    const [a, b] = Array.isArray(input.view_range) ? input.view_range : [1, -1]
    const first = Math.max(1, Number(a) || 1)
    const last = b === -1 || b === undefined ? lines.length : Math.min(Number(b), lines.length)
    if (first > last) return { text: `view_range [${a}, ${b}] is outside ${path} (${lines.length} lines)`, isError: true }
    const text = lines.slice(first - 1, last).map((l, i) => `${String(i + first).padStart(5)}\t${l}`).join('\n')
    // the result is resent with every later request, so one huge file must not overflow the chat
    if (text.length <= VIEW_MAX) return { text }
    const at = first + text.slice(0, VIEW_MAX).split('\n').length - 1
    return { text: `${text.slice(0, VIEW_MAX)}\n… cut at ${VIEW_MAX} characters, in line ${at} of ${lines.length}; use view_range to see more` }
  }
  // Writes stay inside the active project (its folder, model folders and libraries); reads may reach anywhere.
  const p = project.value
  if (p && !inScope(path, p)) return { text: `refused: ${path || '(no path)'} is outside the active project`, isError: true }
  let planned: PlannedEdit
  try {
    planned = planEdit(input, current)
  } catch (e) {
    // the plan's "no such file" is enriched with the listing, as before
    if (e instanceof Error && e.message.startsWith('no such file:') && current === undefined && cmd !== 'create') {
      return { text: `no such file: ${path}. Files:\n${listing('')}`, isError: true }
    }
    return { text: (e as Error).message, isError: true }
  }
  await applyFile(path, planned.after, planned.span)
  changedPaths.add(path)
  const done = `${cmd === 'create' ? 'created' : 'edited'} ${path}\n\n`
  // show the file that was just written (switching only if that's safe), and evaluate it so its errors come back
  if (path !== active.value && !dirty.value) open(path)
  if (NETLIST.test(path)) {
    const sim = runNetlist(planned.after)
    return { text: done + simReportText(path, planned.after, sim), verification: netlistVerificationFromRun(path, planned.after, sim) }
  }
  // the user's unsaved edits kept another file open: evaluating now would report that file, not this one
  if (path !== active.value) return { text: `${done}saved, not evaluated: ${active.value} is open with unsaved edits; ask the user to save it, then call status with path "${path}"` }
  const r = await evalNow()
  return { text: done + report(r, true), verification: scadVerification(path, r) }
}

// --- electronics -------------------------------------------------------------------

const OUT_MAX = 8000
/** Join lines from `offset` up to OUT_MAX characters; `narrow` says how to see the rest, or, when
 *  empty, the offset to page on with (a single detail is already as narrow as it gets). */
function bounded(lines: string[], narrow: string, offset = 0) {
  if (offset && offset >= lines.length) return `offset ${offset} is past the end (${lines.length} lines)`
  const text = lines.slice(offset).join('\n')
  if (text.length <= OUT_MAX) return text
  const cut = text.lastIndexOf('\n', OUT_MAX)
  const kept = text.slice(0, cut > 0 ? cut : OUT_MAX)
  return `${kept}\n… cut at ${OUT_MAX} characters; ${narrow || `pass offset ${offset + kept.split('\n').length} for the rest`}`
}
const offsetOf = (input: Record<string, any>) => Math.max(0, Math.floor(Number(input.offset)) || 0)
const list = <T,>(items: T[], max: number, line: (x: T) => string, more: string) =>
  [...items.slice(0, max).map(line), ...(items.length > max ? [`  … ${items.length - max} more; ${more}`] : [])]
const mm = (x: number) => String(+x.toFixed(2))
const count = (k: number, what: string) => `${k} ${what}${k === 1 ? '' : 's'}`
const pt = (p: number[]) => `[${p.map(mm).join(', ')}]`
// the rails a board's power flows on: "+5V", "GND", "VBUS", "/VIN" …
const POWER_NET = /^[+-]|^\/?(v(cc|dd|ee|ss|in|bat|bus|sys|out|\d)|gnd|pwr|power)/i

function doc(map: Map<string, string>, path: string, ext: string) {
  const src = map.get(path)
  if (src !== undefined) return src
  const all = [...map.keys()]
  throw new Error(`no ${ext} file ${path}. ${all.length ? `Files:\n${all.join('\n')}` : `The project has no ${ext} files.`}`)
}

/** DRC limits: the fab defaults, tightened or loosened by what the board file itself states. */
const rulesOf = (b: Board): Rules => ({ ...DEFAULT_RULES, ...boardRules(b) })

function boardInfo(input: Record<string, any>): ToolOutput {
  const path = norm(input.path)
  const b = board(doc(boards, path, '.kicad_pcb'))
  const detail = String(input.detail || 'summary'), all = detail === 'summary'
  if (!['summary', 'components', 'nets', 'drc', 'bom'].includes(detail)) return { text: `unknown detail ${detail}`, isError: true }
  const cap = (n: number) => (all ? n : Infinity), more = (d: string) => `board_info detail "${d}" lists all`
  const out: string[] = []
  const top = b.components.filter(c => c.side === 'top').length
  out.push(
    `${path}: ${mm(b.size[0])} × ${mm(b.size[1])} mm, ${mm(b.thickness)} mm thick, ${b.copperLayers.length} copper layers (${b.copperLayers.join(', ')})`,
    `${count(b.components.length, 'component')} (${top} top, ${b.components.length - top} bottom), ${count(b.pads.length, 'pad')}, ${count(b.tracks.length, 'track')}, ${count(b.vias.length, 'via')}, ` +
      `${count(b.zones.filter(z => !z.keepout).length, 'zone')}, ${count(b.holes.length, 'hole')}, ${count(b.nets.length, 'net')}`,
    ...b.warnings.slice(0, 10).map(w => `warning: ${w}`),
  )
  if (all || detail === 'components') {
    const watts = b.components.reduce((s, c) => s + (c.power ?? 0), 0)
    out.push('', `# Components (ref value footprint side at rot height power)${watts ? ` · ${eng(watts, 'W')} dissipated in total` : ''}`)
    out.push(...list(b.components, cap(60), c =>
      `${c.ref} ${c.value} ${c.footprint} ${c.side}${c.tht ? ' THT' : ''} at ${pt(c.at)} ${mm(c.rot)}° h ${mm(c.height)} mm${c.power !== undefined ? ` ${eng(c.power, 'W')}` : ''}`,
    more('components')))
  }
  if (all || detail === 'nets') {
    const pads = new Map<string, string[]>()
    for (const p of b.pads) if (p.net) (pads.get(p.net) ?? pads.set(p.net, []).get(p.net)!).push(`${p.ref}.${p.number}`)
    out.push('', '# Nets')
    out.push(...list(b.nets, cap(40), n => {
      const l = [...new Set(pads.get(n) ?? [])]
      return `${n}: ${count(l.length, 'pad')}${all ? '' : ` (${l.join(' ')})`}`
    }, more('nets')))
  }
  if (all || detail === 'drc') {
    const rules = rulesOf(b), v = drc(b, rules), conn = connectivity(b)
    const errs = v.filter(x => x.severity === 'error').length
    out.push('', `# DRC: ${count(errs, 'error')}, ${count(v.length - errs, 'warning')}`,
      `rules (mm): track ${rules.minTrack}, clearance ${rules.minClearance}, annular ring ${rules.minAnnular}, drill ${rules.minDrill}, copper to edge ${rules.edgeClearance}, hole to hole ${rules.holeToHole}`,
      conn.unrouted.length ? `${conn.unrouted.length} unrouted connection(s) on ${[...new Set(conn.unrouted.map(u => u.net))].join(', ')}` : 'connectivity: every net is fully routed')
    const sorted = [...v].sort((a, c) => (a.severity === c.severity ? 0 : a.severity === 'error' ? -1 : 1))
    out.push(...list(sorted, cap(25), x => `${x.severity} ${x.rule}${x.layer ? ` ${x.layer}` : ''} at ${pt(x.at)}: ${x.message}`, more('drc')))
    const caps = traceCapacity(b).filter(t => POWER_NET.test(t.net))
    if (caps.length) {
      out.push('', '# Power-net track capacity (narrowest track, IPC-2221, 10 °C rise, 1 oz; zones carry more)')
      out.push(...caps.map(t => `${t.net}: ${mm(t.width)} mm on ${t.layer} carries ${eng(t.amps, 'A')}`))
    }
  }
  if (all || detail === 'bom') {
    // "${REFERENCE}" and the like are KiCad text variables on silkscreen texts, not part data
    const fields = (f: Record<string, string>) => Object.fromEntries(Object.entries(f).filter(([, v]) => !v.includes('${')))
    const lines = bom(b.components.map(c => ({ ref: c.ref, value: c.value, footprint: c.footprint, dnp: c.dnp, inBom: c.inBom, fields: fields(c.fields) })))
    out.push('', `# BOM: ${lines.length} lines, ${lines.reduce((s, l) => s + l.qty, 0)} parts`)
    out.push(...list(lines, cap(30), l => {
      const f = Object.entries(l.fields).map(([k, v]) => `${k}=${v}`).join(' ')
      return `${l.qty}× ${l.refs.join(', ')}  ${l.value}  ${l.footprint}${f ? `  ${f}` : ''}`
    }, more('bom')))
  }
  return { text: bounded(out, all ? 'ask for one detail ("components", "nets", "drc", "bom")' : '', offsetOf(input)) }
}

function schematicInfo(input: Record<string, any>): ToolOutput {
  const path = norm(input.path)
  const s = parseSchematic(doc(schematics, path, '.kicad_sch'))
  const detail = String(input.detail || 'summary'), all = detail === 'summary'
  if (!['summary', 'nets', 'erc', 'parts'].includes(detail)) return { text: `unknown detail ${detail}`, isError: true }
  const nets = netlist(s), issues = erc(s, nets)
  const cap = (n: number) => (all ? n : Infinity), more = (d: string) => `schematic_info detail "${d}" lists all`
  // a multi-unit part is one symbol per unit; list it once with every unit's pins
  const parts = new Map<string, typeof s.symbols>()
  for (const sym of s.symbols) if (!sym.power) (parts.get(sym.ref) ?? parts.set(sym.ref, []).get(sym.ref)!).push(sym)
  const errs = issues.filter(i => i.severity === 'error').length
  const out = [
    `${path}${s.title ? ` "${s.title}"` : ''}: ${count(parts.size, 'part')}, ${count(nets.length, 'net')}, ERC ${count(errs, 'error')}, ${count(issues.length - errs, 'warning')}` +
      (s.sheets.length ? `; ${s.sheets.length} hierarchical sheet(s) not read: ${s.sheets.map(x => x.file).join(', ')}` : ''),
    ...s.warnings.slice(0, 10).map(w => `warning: ${w}`),
  ]
  if (all || detail === 'parts') {
    out.push('', '# Parts (ref value symbol footprint: pins)')
    out.push(...list([...parts.values()], cap(60), syms => {
      const p = syms[0], pins = syms.flatMap(x => x.pins).map(q => (q.name && q.name !== '~' && q.name !== q.number ? `${q.number} ${q.name}` : q.number))
      const flags = [!p.inBom && 'not in BOM', !p.onBoard && 'not on board', p.dnp && 'DNP'].filter(Boolean)
      return `${p.ref} ${p.value} ${p.libId} ${p.footprint || '(no footprint)'}${flags.length ? ` [${flags.join(', ')}]` : ''}${all ? '' : `: ${pins.join(', ')}`}`
    }, more('parts')))
  }
  if (all || detail === 'nets') {
    out.push('', '# Nets')
    out.push(...list(nets, cap(50), n => `${n.name}: ${n.pins.map(p => `${p.ref}.${p.pin}`).join(' ') || '(no pins)'}`, more('nets')))
  }
  if (all || detail === 'erc') {
    out.push('', `# ERC`)
    out.push(...(issues.length ? list(issues, cap(25), i => `${i.severity}${i.at ? ` at ${pt(i.at)}` : ''}: ${i.message}`, more('erc')) : ['no issues']))
  }
  return { text: bounded(out, all ? 'ask for one detail ("parts", "nets", "erc")' : '', offsetOf(input)) }
}

const SIM_MAX_MS = 10_000

/** Parse and simulate a netlist once, with the shared time bound. Both the simulate tool's
 *  summary and verification use this, so an edit is never simulated twice. */
type NetlistRun = {
  n: ReturnType<typeof parseNetlist>
  r: SimOutput | null
  errors: Problem[]
  warnings: Problem[]
  timedOut: boolean
  aborted: boolean
}
function runNetlist(src: string, signal?: AbortSignal): NetlistRun {
  const n = parseNetlist(src)
  const t0 = performance.now()
  // simulate() never yields, so a slow circuit would hang the page: give up after a while (and
  // stop on an abort — synchronous code cannot observe browser events mid-run, but a signal that
  // is already aborted is still visible).
  const r = n.errors.length ? null : simulate(n, { maxPoints: 2000, shouldStop: () => performance.now() - t0 > SIM_MAX_MS || !!signal?.aborted })
  return { n, r, errors: r ? r.errors : n.errors, warnings: [...n.warnings, ...(r?.warnings ?? [])], timedOut: performance.now() - t0 > SIM_MAX_MS, aborted: !!signal?.aborted }
}

const netlistLine = (src: string, p: Problem) => (p.span ? `L${src.slice(0, p.span.start).split('\n').length}: ` : '')

/** Format one netlist run as a summary. Shared by the simulate tool and the edit report, so a
 *  circuit is never parsed or simulated twice for one call. */
function simReportText(path: string, src: string, run: NetlistRun, probes?: unknown, at?: unknown): string {
  const { n, r, errors, warnings } = run
  const out = [`${path}${n.title ? ` "${n.title}"` : ''}${r ? `: simulated in ${r.ms.toFixed(0)} ms` : ': not simulated'}`]
  out.push(...list(errors, 20, p => `error ${netlistLine(src, p)}${p.message}`, 'fix these first'))
  out.push(...list(warnings, 10, p => `warning ${netlistLine(src, p)}${p.message}`, 'see the editor'))
  const xs = Array.isArray(at) ? at.map(Number).filter(Number.isFinite) : []
  for (const res of r?.results ?? []) out.push('', ...analysis(res, Array.isArray(probes) ? probes.map(String) : [], xs))
  return bounded(out, 'pass fewer probes or at points')
}

/** Simulate a netlist and summarise it in a few lines per analysis. */
export function simSummary(path: string, src: string, probes?: unknown, at?: unknown): string {
  return simReportText(path, src, runNetlist(src), probes, at)
}

/** Verification status of a netlist run: simulation errors fail it; a run over the time bound or
 *  stopped by an abort is unverified, not a pass. */
function netlistVerificationFromRun(path: string, src: string, run: NetlistRun): FileVerification {
  if (run.aborted) return { path, status: 'unverified', details: ['stopped: verification aborted'] }
  if (run.timedOut) return { path, status: 'unverified', details: ['simulation exceeded the time bound'] }
  const details = [
    ...run.errors.slice(0, 20).map(p => `error ${netlistLine(src, p)}${p.message}`),
    ...(run.errors.length > 20 ? [`… ${run.errors.length - 20} more errors`] : []),
    ...run.warnings.slice(0, 10).map(p => `warning ${netlistLine(src, p)}${p.message}`),
  ]
  return { path, status: run.errors.length ? 'failed' : 'passed', details }
}

/** "out" → "v(out)"; matched case-insensitively against the traces. */
function pick<T extends { name: string; unit: string }>(traces: T[], probes: string[]): { use: T[]; notes: string[] } {
  if (!probes.length) {
    // the circuit's own nodes; subcircuit internals ("X1.int") only when asked for
    const v = traces.filter(t => t.unit === 'V'), top = v.filter(t => !t.name.includes('.'))
    const skipped = v.length - Math.min(top.length, 12)
    return { use: top.slice(0, 12), notes: skipped ? [`(${skipped} more node voltages, e.g. ${v.find(t => !top.slice(0, 12).includes(t))!.name}; pass probes)`] : [] }
  }
  const use: T[] = [], missing: string[] = []
  for (const p of probes) {
    const want = (/^[a-z]\(.*\)$/i.test(p) ? p : `v(${p})`).toLowerCase()
    const t = traces.find(x => x.name.toLowerCase() === want)
    if (t) use.push(t)
    else missing.push(p)
  }
  return { use, notes: missing.length ? [`no trace ${missing.join(', ')}; traces: ${traces.map(t => t.name).join(' ')}`] : [] }
}

/** Linear interpolation at x on a monotonic (either direction) axis; null outside it. */
function interp(xs: Float64Array, ys: ArrayLike<number>, x: number): number | null {
  for (let i = 0; i + 1 < xs.length; i++) {
    const a = xs[i], b = xs[i + 1]
    if ((x - a) * (x - b) > 0) continue
    return a === b ? ys[i] : ys[i] + (ys[i + 1] - ys[i]) * (x - a) / (b - a)
  }
  return xs.length === 1 && xs[0] === x ? ys[0] : null
}

function analysis(res: SimResult, probes: string[], at: number[]): string[] {
  if (res.kind === 'op') {
    const { use, notes } = probes.length ? pick(res.values, probes) : { use: res.values, notes: [] }
    return ['# .op', ...list(use, 60, v => `${v.name} = ${eng(v.value, v.unit)}`, 'pass probes'), ...notes]
  }
  if (res.kind === 'ac') {
    const f = res.freq, { use, notes } = pick(res.traces, probes)
    const out = [`# .ac ${eng(f[0], 'Hz')} to ${eng(f[f.length - 1], 'Hz')}, ${f.length} points`]
    for (const t of use) {
      const db = Float64Array.from(t.re, (re, i) => 20 * Math.log10(Math.hypot(re, t.im[i]) || 1e-300))
      // unwrapped, so interpolating between two samples never crosses ±180°
      const ph = new Float64Array(f.length)
      for (let i = 0; i < f.length; i++) {
        const raw = Math.atan2(t.im[i], t.re[i]) * 180 / Math.PI
        ph[i] = i ? raw + 360 * Math.round((ph[i - 1] - raw) / 360) : raw
      }
      // a lin sweep may start at 0 Hz, which has no log: it shares the next point's position
      const f1 = f.find(x => x > 0) ?? 1, lf = Float64Array.from(f, x => Math.log10(Math.max(x, f1)))
      let k = 0
      for (let i = 1; i < f.length; i++) if (db[i] > db[k]) k = i
      const ref = db[k] - 3
      // log-frequency interpolation of where the gain crosses peak − 3 dB
      const cross = (i: number, j: number) => {
        const x = lf[i] + (lf[j] - lf[i]) * (ref - db[i]) / (db[j] - db[i])
        return { f: 10 ** x, ph: interp(lf, ph, x)! }
      }
      let hi: ReturnType<typeof cross> | null = null, lo: ReturnType<typeof cross> | null = null
      for (let i = k; i + 1 < f.length && !hi; i++) if (db[i + 1] < ref) hi = cross(i, i + 1)
      for (let i = k; i > 0 && !lo; i--) if (db[i - 1] < ref) lo = cross(i, i - 1)
      const deg = (x: number) => `${+x.toFixed(1)}°`
      const parts = [`${t.name}: ${+db[0].toFixed(2)} dB at ${eng(f[0], 'Hz')}`, `peak ${+db[k].toFixed(2)} dB at ${eng(f[k], 'Hz')}`]
      if (lo) parts.push(`-3 dB (low) at ${eng(lo.f, 'Hz')}, phase ${deg(lo.ph)}`)
      if (hi) parts.push(`-3 dB (high) at ${eng(hi.f, 'Hz')}, phase ${deg(hi.ph)}`)
      if (!lo && !hi) parts.push('no -3 dB point in the sweep')
      for (const x of at) {
        const g = x > 0 ? interp(lf, db, Math.log10(x)) : null
        parts.push(g === null ? `${eng(x, 'Hz')} outside the sweep` : `@${eng(x, 'Hz')} ${+g.toFixed(2)} dB ${deg(interp(lf, ph, Math.log10(x))!)}`)
      }
      out.push(parts.join(' · '))
    }
    return [...out, ...notes]
  }
  const xs = res.kind === 'dc' ? res.sweep.values : res.time
  const xu = res.kind === 'dc' ? res.sweep.unit : 's'
  const { use, notes } = pick(res.traces, probes)
  // ponytail: a transient is decimated to 2000 stored points, so a spike narrower than a step can hide from min/max
  const out = [res.kind === 'dc'
    ? `# .dc ${res.sweep.name} ${eng(xs[0], xu)} to ${eng(xs[xs.length - 1], xu)}, ${xs.length} points`
    : `# .tran 0 to ${eng(xs[xs.length - 1], 's')}, ${xs.length} points`]
  for (const t of use) {
    const y = t.values
    let min = Infinity, max = -Infinity, area = 0
    for (let i = 0; i < y.length; i++) {
      min = Math.min(min, y[i]); max = Math.max(max, y[i])
      if (i) area += (y[i] + y[i - 1]) / 2 * (xs[i] - xs[i - 1])
    }
    const span = xs[xs.length - 1] - xs[0]
    const avg = span ? area / span : y[0]
    const parts = [`${t.name}: min ${eng(min, t.unit)}`, `max ${eng(max, t.unit)}`, `final ${eng(y[y.length - 1], t.unit)}`, `avg ${eng(avg, t.unit)}`]
    for (const x of at) {
      const v = interp(xs, y, x)
      parts.push(v === null ? `${eng(x, xu)} outside the ${res.kind === 'dc' ? 'sweep' : 'run'}` : `@${eng(x, xu)} ${eng(v, t.unit)}`)
    }
    out.push(parts.join(' · '))
  }
  return [...out, ...notes]
}

export async function runTool(name: string, input: Record<string, any>): Promise<ToolOutput> {
  try {
    if (name === EDIT) return await edit(input)
    if (name === 'board_info') return boardInfo(input)
    if (name === 'schematic_info') return schematicInfo(input)
    if (name === 'simulate') {
      const path = norm(input.path), src = path ? fileText(path) : undefined
      if (!NETLIST.test(path)) return { text: `${path || '(no path)'} is not a .cir/.sp netlist`, isError: true }
      if (src === undefined) return { text: `no such file: ${path}`, isError: true }
      return { text: simSummary(path, src, input.probes, input.at) }
    }
    if (name === 'status') return { text: report(await ensure(input.path)) }
    if (name === 'bom') {
      const r = await ensure(input.path)
      if (!r?.ok) return { text: report(r), isError: true }
      const catalog = await readFile(CATALOG).then(parseCatalog, () => new Map())
      return { text: `${bomText(partsBom(r.parts, catalog))}${catalog.size ? '' : `\n(no ${CATALOG}: prices and stock unknown)`}` }
    }
    if (name === 'export_project') {
      await ensure(input.path)
      return { text: `downloaded ${await exportProjectZip()}` }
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
      return { text: `views: ${views.join(', ')}\n\n${report(r ?? result.value, true)}`, image }
    }
    if (name === 'delegate') {
      const { delegate } = await import('./harness')
      // explicit per-worker assignments (optional; the harness validates them). Forwarded
      // verbatim — including an explicit empty array or malformed entries — so the harness
      // rejects them instead of us silently defaulting. Keep old 3-arg callers working.
      const assignments = Array.isArray(input.assignments) ? input.assignments as { task: string; scope: string[] }[] : undefined
      return { text: await delegate(String(input.task ?? ''), Number(input.agents) || 2, Array.isArray(input.scope) ? input.scope.map(String) : undefined, assignments) }
    }
    if (name === 'grep') {
      const rx = input.regex === true
      let re: RegExp | null = null
      if (rx) {
        try { re = new RegExp(String(input.pattern)) } catch { return { text: 'invalid regex', isError: true } }
      }
      const needle = String(input.pattern)
      const only = typeof input.path === 'string' && input.path ? norm(input.path) : ''
      const hit = (text: string) => rx ? re!.test(text) : text.includes(needle)
      const max = 200
      const hits: string[] = []
      // no path: the active project (scopedFiles); a path reaches anywhere, e.g. shared parts/
      for (const f of only ? files.value : scopedFiles.value) {
        if (hits.length >= max) break
        if (only && f !== only && !f.startsWith(only + '/')) continue
        const src = fileText(f)
        if (src === undefined) continue
        let line = 1, idx = 0
        while (idx <= src.length && hits.length < max) {
          const nl = src.indexOf('\n', idx)
          const end = nl === -1 ? src.length : nl
          if (hit(src.slice(idx, end))) hits.push(`${f}:${line}: ${src.slice(idx, end).trimEnd()}`)
          if (nl === -1) break
          idx = nl + 1; line++
        }
      }
      if (!hits.length) return { text: `no matches for ${rx ? 'regex ' : ''}${JSON.stringify(needle)}` }
      return { text: hits.join('\n') + (hits.length >= max ? `\n… more (capped at ${max})` : '') }
    }
    return { text: `unknown tool ${name}`, isError: true }
  } catch (e) {
    return { text: (e as Error).message, isError: true }
  }
}
