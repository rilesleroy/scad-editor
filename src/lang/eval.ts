// OpenSCAD interpreter: AST → instance tree (the CSG tree after modules, loops and
// conditionals expand). Geometry happens later, in the kernel.
import { FINISH_IDS, MATERIALS } from '../analysis/materials'
import type { Arg, Diag, Expr, Param, Span, Stmt } from './ast'
import { parseCached } from './parser'
import { norm } from './defs'
import { board, outlineArea, type Board } from './kicad'
import * as M from './matrix'
import {
  FUNCTIONS, RANGE_LIMIT, Range, type Value, add, cmp, div, eq, fmt, isFn, isNumVec, iterValues, mul, neg, sub, truthy,
} from './values'

export type Node = {
  id: number
  op: string
  label: string
  site: Span | null
  args: Record<string, any>
  children: Node[]
  mod: string // OpenSCAD modifiers on this node: # % !
  // filled in by the kernel
  key?: string
  geom?: unknown
  world?: M.M4
  /** world transform with every part(at=) transform dropped: the print pose */
  print?: M.M4
  matrix?: M.M4
  bbox?: [number[], number[]] | null
}

export type PendingCheck = { label: string; cond: Expr; scope: Scope; site: Span }

type CallStmt = Extract<Stmt, { type: 'call' }>
type ModDef = { def: Extract<Stmt, { type: 'module_def' }>; scope: Scope }
type FnDef = { def: Extract<Stmt, { type: 'function_def' }>; scope: Scope }

export class EvalError extends Error {
  constructor(message: string, public span: Span | null) { super(message) }
}
class Abort extends Error {}

const STEP_LIMIT = 20_000_000
const DEPTH_LIMIT = 1000
export const QUERY_FUNCTIONS = ['bbox', 'size', 'volume', 'bodies', 'gap', 'overlap', 'interference', 'mass', 'cog', 'magnets_attract']
/** KiCad board data for models (lib/pcb.scad builds modules on these). */
export const PCB_FUNCTIONS = ['pcb_info', 'pcb_outline', 'pcb_holes', 'pcb_components']
const SHIM = 'scad-editor.scad'

export class Scope {
  vars = new Map<string, Value>()
  funcs = new Map<string, FnDef>()
  mods = new Map<string, ModDef>()
  kids: { child: Stmt | null; scope: Scope } | null = null
  // `parent` is lexical; `dyn` is the caller chain that $-variables follow
  constructor(readonly parent: Scope | null, readonly dyn: Scope | null) {}
  child() { return new Scope(this, this) }
  get(name: string): [boolean, Value] {
    const step = name.startsWith('$') ? (s: Scope) => s.dyn : (s: Scope) => s.parent
    for (let s: Scope | null = this; s; s = step(s)) if (s.vars.has(name)) return [true, s.vars.get(name)]
    return [false, undefined]
  }
  module(name: string) { for (let s: Scope | null = this; s; s = s.parent) { const m = s.mods.get(name); if (m) return m } }
  func(name: string) { for (let s: Scope | null = this; s; s = s.parent) { const f = s.funcs.get(name); if (f) return f } }
  findKids() { for (let s: Scope | null = this; s; s = s.parent) if (s.kids) return s.kids }
}

// a `*` statement is dropped at parse time in OpenSCAD, so it is not a child either
const isInst = (s: Stmt) => ((s.type === 'call' || s.type === 'if') && !s.modifier.includes('*')) || s.type === 'block'
// a module's child statements, with nested `{ }` flattened into the same list (as OpenSCAD's grammar does)
const kidStmts = (c: Stmt | null): Stmt[] => (!c ? [] : c.type === 'block' ? c.body.flatMap(kidStmts) : [c])

function fragments(r: number, fn: number, fs: number, fa: number) {
  if (r < 0.00000095367431640625) return 3
  if (fn > 0) return fn >= 3 ? Math.floor(fn) : 3
  fs = Math.max(fs, 0.01); fa = Math.max(fa, 0.01) // OpenSCAD's F_MINIMUM; 0 would mean infinite fragments
  return Math.ceil(Math.max(Math.min(360 / fa, (r * 2 * Math.PI) / fs), 5))
}

const cut = (s: string) => (s.length > 48 ? s.slice(0, 45) + '…' : s)
// source text on one line: comments dropped (strings kept, so "a//b" survives), whitespace runs collapsed
const oneLine = (s: string) => s.replace(/("(?:[^"\\]|\\.)*")|\/\/[^\n]*|\/\*[\s\S]*?(?:\*\/|$)/g, (m, str) => str ?? ' ').replace(/\s+/g, ' ').trim()
// bounded: stops once past the cut, so labelling a big list argument costs O(1), not O(len)
const short = (v: Value): string => {
  if (typeof v === 'string') return cut(fmt(v.slice(0, 48)))
  if (!Array.isArray(v)) return cut(fmt(v))
  let s = '['
  for (let i = 0; i < v.length && s.length <= 48; i++) s += (i ? ', ' : '') + short(v[i])
  return cut(s.length <= 48 ? s + ']' : s)
}
const num = (v: Value, d: number) => (typeof v === 'number' && isFinite(v) ? v : d)

type Bound = { v: Record<string, Value>; specials: Map<string, Value>; label: string }

export class Evaluator {
  diags: Diag[] = []
  echo: string[] = []
  checks: PendingCheck[] = []
  queries: Record<string, (args: Value[], span: Span) => Value> | null = null
  private seen = new Set<string>()
  private steps = 0
  private depth = 0
  private modStack: string[] = [] // user modules being instantiated, for $parent_modules / parent_module()
  private nextId = 1
  private used = new Map<string, Scope>()
  private lineStarts = new Map<string, number[]>()
  readonly root = new Scope(null, null)

  constructor(readonly files: Record<string, string>) {
    const globals: Record<string, Value> = { $fn: 0, $fa: 12, $fs: 2, $t: 0, $preview: true, PI: Math.PI }
    for (const [k, v] of Object.entries(globals)) this.root.vars.set(k, v)
  }

  /** Evaluate a file. Returns null (with diags) on syntax or runtime errors. */
  run(entry: string): Node | null {
    this.entry = entry
    try {
      const scope = new Scope(this.root, this.root)
      const children = this.block(this.load(entry), scope)
      return { id: 0, op: 'root', label: entry, site: null, args: {}, children, mod: '' }
    } catch (e) {
      if (e instanceof Abort) return null
      if (e instanceof EvalError) { this.diags.push({ severity: 'error', message: e.message, span: e.span }); return null }
      if (e instanceof TypeError) throw e // a bug in the evaluator, not the model: keep the stack
      // V8 throws RangeError "call stack"; Firefox throws InternalError "too much recursion"
      const overflow = (e instanceof RangeError && /call stack/.test(e.message)) || (e as Error)?.name === 'InternalError' || /too much recursion/.test((e as Error)?.message)
      this.diags.push({ severity: 'error', message: overflow ? 'recursion too deep (stack overflow)' : (e as Error).message, span: null })
      return null
    }
  }

  // --- files ---------------------------------------------------------------

  /** A file's statements, from the shared parse cache (lang/parser): re-evaluating an edit re-lexes
   *  only the files whose text changed, not the whole project. */
  load(file: string): Stmt[] {
    const src = this.files[file]
    if (src === undefined) throw new EvalError(`file not found: ${file}`, null)
    const r = parseCached(src, file)
    if (r.errors.length) { this.diags.push(...r.errors); throw new Abort() }
    return r.stmts
  }

  resolve(p: string, from: string): string | null {
    const dir = from.includes('/') ? from.slice(0, from.lastIndexOf('/')) : ''
    for (const cand of [dir ? `${dir}/${p}` : p, p]) {
      const n = norm(cand)
      if (n in this.files) return n
    }
    return null
  }

  line(span: Span) {
    let starts = this.lineStarts.get(span.file)
    if (!starts) {
      starts = [0]
      const src = this.files[span.file] ?? ''
      for (let i = 0; i < src.length; i++) if (src[i] === '\n') starts.push(i + 1)
      this.lineStarts.set(span.file, starts)
    }
    let lo = 0, hi = starts.length - 1
    while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (starts[mid] <= span.start) lo = mid; else hi = mid - 1 }
    return lo + 1
  }

  source(span: Span) { return (this.files[span.file] ?? '').slice(span.start, span.end) }

  warn(message: string, span: Span | null) {
    const key = `${message}@${span?.file}:${span?.start}`
    if (this.seen.has(key)) return
    this.seen.add(key)
    this.diags.push({ severity: 'warning', message, span })
  }

  /** Splice includes in, refusing a file already being expanded: the set starts with the file itself,
   *  so a cycle back to the entry is caught instead of the entry being spliced into itself (and the
   *  warning names the file we refused to expand again). */
  private expandIncludes(stmts: Stmt[], seen: Set<string>): Stmt[] {
    if (!stmts.some(s => s.type === 'include')) return stmts
    const here = stmts[0].span.file // every statement in one list comes from one file
    const added = !seen.has(here)
    if (added) seen.add(here)
    try {
      const out: Stmt[] = []
      for (const s of stmts) {
        if (s.type !== 'include') { out.push(s); continue }
        if (s.path.endsWith(SHIM)) continue // the shim is for stock OpenSCAD; here these are builtins
        const file = this.resolve(s.path, s.span.file)
        if (!file) { this.warn(`can't find include <${s.path}>`, s.span); continue }
        if (seen.has(file)) { this.warn(`recursive include of ${file}`, s.span); continue }
        out.push(...this.expandIncludes(this.load(file), seen))
      }
      return out
    } finally {
      if (added) seen.delete(here)
    }
  }

  private use(s: Extract<Stmt, { type: 'use' }>, scope: Scope) {
    if (s.path.endsWith(SHIM)) return
    const file = this.resolve(s.path, s.span.file)
    if (!file) { this.warn(`can't find use <${s.path}>`, s.span); return }
    let lib = this.used.get(file)
    if (!lib) {
      lib = new Scope(this.root, this.root)
      this.used.set(file, lib)
      this.prepare(this.load(file), lib)
    }
    for (const [k, v] of lib.mods) if (!scope.mods.has(k)) scope.mods.set(k, v)
    for (const [k, v] of lib.funcs) if (!scope.funcs.has(k)) scope.funcs.set(k, v)
  }

  // --- statements ----------------------------------------------------------

  /** Definitions and `use` are hoisted; assignments run in order of first appearance with
   *  their last value (OpenSCAD semantics). Returns the statement list with includes expanded. */
  private prepare(raw: Stmt[], scope: Scope): Stmt[] {
    const stmts = this.expandIncludes(raw, new Set())
    for (const s of stmts) {
      if (s.type === 'module_def') scope.mods.set(s.name, { def: s, scope })
      else if (s.type === 'function_def') scope.funcs.set(s.name, { def: s, scope })
    }
    for (const s of stmts) if (s.type === 'use') this.use(s, scope)
    const order: string[] = []
    const last = new Map<string, Extract<Stmt, { type: 'assign' }>>()
    for (const s of stmts) {
      if (s.type !== 'assign') continue
      const prev = last.get(s.name)
      if (prev) this.warn(`'${s.name}' was assigned on line ${this.line(prev.span)} and reassigned here; the last value wins`, s.span)
      else order.push(s.name)
      last.set(s.name, s)
    }
    for (const name of order) scope.vars.set(name, this.expr(last.get(name)!.value, scope))
    return stmts
  }

  block(raw: Stmt[], scope: Scope): Node[] {
    const stmts = this.prepare(raw, scope)
    const out: Node[] = []
    for (const s of stmts) if (isInst(s)) out.push(...this.inst(s, scope))
    return out
  }

  private body(stmt: Stmt | null, scope: Scope): Node[] {
    if (!stmt) return []
    return this.block(stmt.type === 'block' ? stmt.body : [stmt], scope.child())
  }

  private inst(s: Stmt, scope: Scope): Node[] {
    if (s.type === 'block') return this.block(s.body, scope.child())
    if (s.type === 'if') {
      const branch = truthy(this.expr(s.cond, scope)) ? s.then : s.else
      return this.modify(s.modifier, this.body(branch, scope), s.span)
    }
    if (s.type === 'call') {
      return this.modify(s.modifier, this.call(s, scope), s.head)
    }
    return []
  }

  private modify(mod: string, nodes: Node[], site: Span): Node[] {
    if (!mod || !nodes.length) return nodes
    if (nodes.length === 1) { nodes[0].mod += mod; return nodes }
    return [{ id: this.nextId++, op: 'group', label: 'group()', site, args: {}, children: nodes, mod }]
  }

  private node(op: string, s: CallStmt, label: string, args: Record<string, any> = {}, children: Node[] = []): Node {
    return { id: this.nextId++, op, label: `${s.name}(${label})`, site: s.head, args, children, mod: '' }
  }

  private tick(span: Span) {
    if (++this.steps > STEP_LIMIT) throw new EvalError('evaluation exceeded 20M steps (infinite loop?)', span)
  }

  private call(s: CallStmt, scope: Scope): Node[] {
    this.tick(s.head)
    switch (s.name) {
      case 'for': return [this.forLoop(s, scope, false)]
      case 'intersection_for': return [this.forLoop(s, scope, true)]
      case 'let': {
        const sc = scope.child()
        for (const a of s.args) if (a.name) sc.vars.set(a.name, this.expr(a.value, sc))
        return this.body(s.child, sc)
      }
      case 'echo': this.echoArgs(s.args, scope); return this.body(s.child, scope)
      case 'assert': this.assertArgs(s.args, scope, s.head); return this.body(s.child, scope)
      case 'children': return this.childrenCall(s, scope)
      case 'check': {
        if (scope.module('check')) break // a user module named check wins, like any builtin
        const cond = s.args[1]?.value
        if (!cond) { this.warn('check(label, condition) needs a condition', s.head); return [] }
        const label = this.expr(s.args[0].value, scope)
        this.checks.push({ label: typeof label === 'string' ? label : fmt(label), cond, scope, site: s.head })
        return []
      }
    }
    const user = scope.module(s.name)
    if (user) return [this.userModule(user, s, scope)]
    const builtin = MODULES[s.name]
    if (builtin) return builtin(this, s, scope)
    if (UNSUPPORTED.has(s.name)) { this.warn(`${s.name}() is not supported yet`, s.head); return [] }
    this.warn(`unknown module '${s.name}'`, s.head)
    return []
  }

  private forLoop(s: CallStmt, scope: Scope, isect: boolean): Node {
    // from source: evaluating here would run each iterable twice, and later ones outside their loop variables
    const label = s.args.map(a => (a.name ? `${a.name} = ` : '') + cut(oneLine(this.source(a.value.span)))).join(', ')
    const node = this.node(isect ? 'intersection' : 'group', s, label)
    const loop = (k: number, sc: Scope) => {
      if (k === s.args.length) {
        const nodes = this.body(s.child, sc)
        if (isect && nodes.length > 1) node.children.push({ id: this.nextId++, op: 'group', label: 'iteration', site: s.head, args: {}, children: nodes, mod: '' })
        else node.children.push(...nodes)
        return
      }
      const a = s.args[k]
      if (!a.name) { this.warn('for() needs name = values', a.span); return }
      const it = this.iterate(this.expr(a.value, sc), a.value.span)
      for (let i = 0; i < it.n; i++) {
        const inner = sc.child()
        inner.vars.set(a.name, it.at(i))
        loop(k + 1, inner)
      }
    }
    loop(0, scope)
    return node
  }

  /** A loop's iterable, counted and indexed instead of materialised: a Range of a million elements
   *  would otherwise become an array before the first iteration. The over-limit error carries the
   *  span of the iterable, so the editor can point at the range that is too big. */
  private iterate(v: Value, span: Span): { n: number; at: (k: number) => Value } {
    if (v instanceof Range) {
      const n = v.count()
      if (n > RANGE_LIMIT) throw new EvalError(`range [${v.begin}:${v.step}:${v.end}] has more than a million elements`, span)
      return { n, at: k => v.valueAt(k) }
    }
    const list = iterValues(v)
    return { n: list.length, at: k => list[k] }
  }

  private childrenCall(s: CallStmt, scope: Scope): Node[] {
    const k = scope.findKids()
    if (!k?.child) return []
    const stmts = kidStmts(k.child)
    let picked = stmts.filter(isInst)
    if (s.args.length) {
      const v = this.expr(s.args[0].value, scope)
      const idx = typeof v === 'number' ? [v] : iterValues(v)
      const all = picked
      picked = idx.map(i => all[Math.floor(i as number)]).filter(Boolean)
    }
    return this.block([...stmts.filter(st => !isInst(st)), ...picked], new Scope(k.scope, scope))
  }

  private userModule(def: ModDef, s: CallStmt, scope: Scope): Node {
    if (++this.depth > DEPTH_LIMIT) throw new EvalError('recursion too deep', s.head)
    this.modStack.push(s.name)
    try {
      const ms = new Scope(def.scope, scope)
      const label = this.bindParams(def.def.params, s.args, ms, scope)
      ms.kids = { child: s.child, scope }
      ms.vars.set('$children', kidStmts(s.child).filter(isInst).length)
      ms.vars.set('$parent_modules', this.modStack.length)
      const node = this.node('module', s, label)
      const body = def.def.body
      node.children = this.block(body.type === 'block' ? body.body : [body], ms)
      return node
    } finally {
      this.depth--
      this.modStack.pop()
    }
  }

  /** Bind call args to params in `target`. Returns a display label of the evaluated args. */
  private bindParams(params: Param[], args: Arg[], target: Scope, caller: Scope): string {
    const pos: Value[] = []
    const named = new Map<string, Value>()
    const label: string[] = []
    for (const a of args) {
      const v = this.expr(a.value, caller)
      if (a.name) { named.set(a.name, v); label.push(`${a.name}=${short(v)}`) }
      else { pos.push(v); label.push(short(v)) }
    }
    params.forEach((p, i) => {
      if (named.has(p.name)) target.vars.set(p.name, named.get(p.name))
      else if (i < pos.length) target.vars.set(p.name, pos[i])
      else target.vars.set(p.name, p.def ? this.expr(p.def, target) : undefined)
    })
    for (const a of args) {
      if (!a.name) continue
      if (a.name.startsWith('$')) target.vars.set(a.name, named.get(a.name))
      else if (!params.some(p => p.name === a.name)) this.warn(`unknown parameter '${a.name}'`, a.span)
    }
    return label.join(', ')
  }

  private echoArgs(args: Arg[], scope: Scope) {
    this.echo.push('ECHO: ' + args.map(a => (a.name ? `${a.name} = ` : '') + fmt(this.expr(a.value, scope))).join(', '))
  }

  private assertArgs(args: Arg[], scope: Scope, span: Span) {
    if (!args.length) return
    if (truthy(this.expr(args[0].value, scope))) return
    const msg = args[1] ? `: ${fmt(this.expr(args[1].value, scope), false)}` : ''
    throw new EvalError(`assertion '${this.source(args[0].value.span)}' failed${msg}`, span)
  }

  /** Builtin-module arg binding: positional args fill `names` in order; $-args go to specials. */
  bind(s: CallStmt, scope: Scope, names: string[]): Bound {
    const v: Record<string, Value> = {}
    const specials = new Map<string, Value>()
    const label: string[] = []
    let pos = 0
    for (const a of s.args) {
      const val = this.expr(a.value, scope)
      if (a.name) {
        label.push(`${a.name}=${short(val)}`)
        if (a.name.startsWith('$')) specials.set(a.name, val)
        else v[a.name] = val
      } else {
        label.push(short(val))
        if (pos < names.length) v[names[pos]] = val
        pos++
      }
    }
    return { v, specials, label: label.join(', ') }
  }

  special(name: string, b: Bound, scope: Scope): number {
    if (b.specials.has(name)) return num(b.specials.get(name), 0)
    return num(scope.get(name)[1], 0)
  }

  frags(r: number, b: Bound, scope: Scope) {
    return fragments(r, this.special('$fn', b, scope), this.special('$fs', b, scope), this.special('$fa', b, scope))
  }

  /** Children of a builtin call; $-args on the call apply to them. */
  kids(s: CallStmt, scope: Scope, b: Bound): Node[] {
    if (!b.specials.size) return this.body(s.child, scope)
    const sc = scope.child()
    for (const [k, v] of b.specials) sc.vars.set(k, v)
    return this.body(s.child, sc)
  }

  mk(op: string, s: CallStmt, b: Bound, args: Record<string, any> = {}, children: Node[] = []) {
    return this.node(op, s, b.label, args, children)
  }

  // --- expressions ---------------------------------------------------------

  expr(e: Expr, sc: Scope): Value {
    this.tick(e.span)
    switch (e.type) {
      case 'num': case 'str': case 'bool': return e.value
      case 'undef': return undefined
      case 'id': {
        const [found, v] = sc.get(e.name)
        if (!found) this.warn(`unknown variable '${e.name}'`, e.span)
        return v
      }
      case 'range': {
        const b = this.expr(e.begin, sc), en = this.expr(e.end, sc)
        const st = e.step ? this.expr(e.step, sc) : 1
        if (typeof b !== 'number' || typeof en !== 'number' || typeof st !== 'number') return undefined
        if (!e.step && b > en) { this.warn('[begin:end] with begin > end is deprecated; swapping', e.span); return new Range(en, 1, b) }
        return new Range(b, st, en)
      }
      case 'vec': return this.elements(e.items, sc)
      case 'unary': {
        const v = this.expr(e.arg, sc)
        return e.op === '!' ? !truthy(v) : e.op === '-' ? neg(v) : v
      }
      case 'binary': {
        if (e.op === '&&') return truthy(this.expr(e.left, sc)) && truthy(this.expr(e.right, sc))
        if (e.op === '||') return truthy(this.expr(e.left, sc)) || truthy(this.expr(e.right, sc))
        const a = this.expr(e.left, sc), b = this.expr(e.right, sc)
        switch (e.op) {
          case '+': return add(a, b)
          case '-': return sub(a, b)
          case '*': return mul(a, b)
          case '/': return div(a, b)
          case '%': return typeof a === 'number' && typeof b === 'number' ? a % b : undefined
          case '^': return typeof a === 'number' && typeof b === 'number' ? Math.pow(a, b) : undefined
          case '==': return eq(a, b)
          case '!=': return !eq(a, b)
          default: return cmp(e.op, a, b)
        }
      }
      case 'ternary': return truthy(this.expr(e.cond, sc)) ? this.expr(e.then, sc) : this.expr(e.else, sc)
      case 'call': return this.callExpr(e, sc)
      case 'index': {
        const o = this.expr(e.obj, sc), i = this.expr(e.index, sc)
        if (typeof i !== 'number') return undefined
        if (Array.isArray(o) || typeof o === 'string') return o[Math.floor(i)]
        if (o instanceof Range) return [o.begin, o.step, o.end][Math.floor(i)]
        return undefined
      }
      case 'member': {
        const o = this.expr(e.obj, sc)
        const i = { x: 0, y: 1, z: 2 }[e.name]
        return Array.isArray(o) && i !== undefined ? o[i] : undefined
      }
      case 'func': return { kind: 'fn', params: e.params, body: e.body, scope: sc }
      case 'let': {
        const s2 = sc.child()
        for (const a of e.args) if (a.name) s2.vars.set(a.name, this.expr(a.value, s2))
        return this.expr(e.body, s2)
      }
      case 'echo': this.echoArgs(e.args, sc); return e.body ? this.expr(e.body, sc) : undefined
      case 'assert': this.assertArgs(e.args, sc, e.span); return e.body ? this.expr(e.body, sc) : undefined
      default: throw new EvalError('list comprehension outside [ ]', e.span)
    }
  }

  private elements(items: Expr[], sc: Scope): Value[] {
    const out: Value[] = []
    for (const it of items) this.element(it, sc, out)
    return out
  }

  private element(e: Expr, sc: Scope, out: Value[]) {
    switch (e.type) {
      case 'lc_for': this.lcFor(e.args, 0, sc, s2 => this.element(e.body, s2, out)); return
      case 'lc_cfor': {
        // as OpenSCAD: one scope for the loop; each update is evaluated in a child of it, then copied back
        const s2 = sc.child()
        for (const a of e.init) if (a.name) s2.vars.set(a.name, this.expr(a.value, s2))
        while (truthy(this.expr(e.cond, s2))) {
          this.element(e.body, s2, out)
          const up = s2.child()
          for (const a of e.update) if (a.name) up.vars.set(a.name, this.expr(a.value, up))
          for (const [k, v] of up.vars) s2.vars.set(k, v)
        }
        return
      }
      case 'lc_if':
        if (truthy(this.expr(e.cond, sc))) this.element(e.then, sc, out)
        else if (e.else) this.element(e.else, sc, out)
        return
      case 'lc_let': {
        const s2 = sc.child()
        for (const a of e.args) if (a.name) s2.vars.set(a.name, this.expr(a.value, s2))
        this.element(e.body, s2, out)
        return
      }
      case 'lc_each': {
        if (e.arg.type.startsWith('lc_')) this.element(e.arg, sc, out)
        else out.push(...iterValues(this.expr(e.arg, sc)))
        return
      }
      default: out.push(this.expr(e, sc))
    }
  }

  private lcFor(args: Arg[], k: number, sc: Scope, f: (s: Scope) => void) {
    if (k === args.length) return f(sc)
    const a = args[k]
    const it = this.iterate(this.expr(a.value, sc), a.value.span)
    for (let i = 0; i < it.n; i++) {
      const s2 = sc.child()
      if (a.name) s2.vars.set(a.name, it.at(i))
      this.lcFor(args, k + 1, s2, f)
    }
  }

  private callExpr(e: Extract<Expr, { type: 'call' }>, sc: Scope): Value {
    if (e.callee.type === 'id') {
      const name = e.callee.name
      const fd = sc.func(name)
      if (fd) return this.apply(fd.def.params, fd.def.body, fd.scope, e.args, sc, e.span)
      const [found, v] = sc.get(name)
      if (found && isFn(v)) return this.apply(v.params, v.body, v.scope as Scope, e.args, sc, e.span)
      if (QUERY_FUNCTIONS.includes(name)) {
        if (!this.queries) throw new EvalError(`${name}() only works inside check()`, e.span)
        return this.queries[name](e.args.map(a => this.expr(a.value, sc)), e.span)
      }
      const a0 = e.args[0]?.value
      // is_undef(name) is how you ask whether name is defined, so it mustn't warn (as OpenSCAD)
      if (name === 'is_undef' && e.args.length === 1 && a0.type === 'id') return sc.get(a0.name)[1] === undefined
      if (name === 'parent_module') {
        const n = a0 ? this.expr(a0, sc) : 1
        return typeof n === 'number' && n >= 0 ? this.modStack[this.modStack.length - 1 - Math.trunc(n)] : undefined
      }
      if (PCB_FUNCTIONS.includes(name)) return this.pcb(name, e.args.map(a => this.expr(a.value, sc)), e.span)
      const builtin = FUNCTIONS[name]
      if (builtin) return builtin(e.args.map(a => this.expr(a.value, sc)))
      this.warn(`unknown function '${name}'`, e.callee.span)
      return undefined
    }
    const f = this.expr(e.callee, sc)
    if (isFn(f)) return this.apply(f.params, f.body, f.scope as Scope, e.args, sc, e.span)
    this.warn('called value is not a function', e.span)
    return undefined
  }

  private pcbWarned = new Set<string>()
  private entry = ''

  /** pcb_info(file) → [[w, h], thickness, origin]; pcb_outline(file) → [points, paths] for polygon();
   *  pcb_holes(file, min_d = 0) → [[x, y, d], …]; pcb_components(file, heights = [[ref, h], …]) →
   *  [[ref, footprint, side, [x, y], rot, [cx, cy], [w, d], height, [[x0, y0], [x1, y1]], value, watts], …]. */
  private pcb(name: string, args: Value[], span: Span): Value {
    const path = args[0]
    if (typeof path !== 'string') throw new EvalError(`${name}() needs the board's .kicad_pcb path`, span)
    const { b } = this.board(path, span)
    switch (name) {
      case 'pcb_info': return [b.size, b.thickness, b.origin]
      case 'pcb_outline': return [b.outline.points, b.outline.paths]
      case 'pcb_holes': {
        const min = typeof args[1] === 'number' ? args[1] : 0
        return b.holes.filter(h => h.d >= min).map(h => [h.at[0], h.at[1], h.d])
      }
      default: {
        // [[ref, height], …] overrides the board's (or guessed) heights
        const own = new Map((Array.isArray(args[1]) ? args[1] : []).filter((x): x is Value[] => Array.isArray(x) && typeof x[0] === 'string' && typeof x[1] === 'number').map(x => [x[0] as string, x[1] as number]))
        return b.components.map(c => [c.ref, c.footprint, c.side, c.at, c.rot, c.centre, c.size, own.get(c.ref) ?? c.height, c.bbox, c.value, c.power ?? 0])
      }
    }
  }

  /** A .kicad_pcb, relative to the calling file or to the design (a path handed through a library like lib/pcb.scad). */
  board(path: string, span: Span): { file: string; b: Board } {
    const file = this.resolve(path, span.file) ?? this.resolve(path, this.entry)
    if (!file) throw new EvalError(`can't find the board ${path} (paths are relative to the design)`, span)
    let b: Board
    try { b = board(this.files[file]) } catch (err) { throw new EvalError(`${path}: ${(err as Error).message}`, span) }
    if (!this.pcbWarned.has(file)) { this.pcbWarned.add(file); for (const w of b.warnings) this.warn(`${path}: ${w}`, span) }
    return { file, b }
  }

  private apply(params: Param[], body: Expr, defScope: Scope, args: Arg[], caller: Scope, span: Span): Value {
    if (++this.depth > DEPTH_LIMIT) throw new EvalError('recursion too deep', span)
    try {
      let sc = new Scope(defScope, caller), e = body
      this.bindParams(params, args, sc, caller)
      let carry: Scope | null = null, loops = 0
      // A self call in tail position (through ?:, let, echo, assert) loops instead of recursing, as in
      // OpenSCAD, so accumulator-style recursion isn't limited by DEPTH_LIMIT or the JS stack.
      for (;;) {
        if (e.type === 'ternary') { this.tick(e.span); e = truthy(this.expr(e.cond, sc)) ? e.then : e.else }
        else if (e.type === 'let') {
          this.tick(e.span)
          sc = sc.child()
          for (const a of e.args) if (a.name) sc.vars.set(a.name, this.expr(a.value, sc))
          e = e.body
        } else if ((e.type === 'echo' || e.type === 'assert') && e.body) {
          this.tick(e.span)
          if (e.type === 'echo') this.echoArgs(e.args, sc)
          else this.assertArgs(e.args, sc, e.span)
          e = e.body
        } else if (e.type === 'call' && e.callee.type === 'id' && this.isSelf(e.callee.name, sc, body, defScope)) {
          this.tick(e.span)
          // OpenSCAD's own cap: a wrong base case fails fast instead of running out STEP_LIMIT
          if (++loops > 1_000_000) throw new EvalError(`Recursion detected calling function '${e.callee.name}'`, e.span)
          // $-vars follow the caller chain, but chaining each dropped frame would keep them all alive:
          // carry their $-bindings (innermost, latest wins) in one scope over the original caller instead
          const own: Scope[] = []
          for (let s = sc; s !== defScope; s = s.parent!) own.unshift(s)
          for (const s of own) for (const [k, v] of s.vars) if (k[0] === '$') (carry ??= new Scope(null, caller)).vars.set(k, v)
          const next = new Scope(defScope, carry ?? caller)
          this.bindParams(params, e.args, next, sc)
          sc = next
          e = body
        } else return this.expr(e, sc)
      }
    } finally {
      this.depth--
    }
  }

  /** Does calling `name` from `sc` reach the function with this body and scope? (callExpr's lookup order) */
  private isSelf(name: string, sc: Scope, body: Expr, defScope: Scope) {
    const fd = sc.func(name)
    if (fd) return fd.def.body === body && fd.scope === defScope
    const v = sc.get(name)[1]
    return isFn(v) && v.body === body && v.scope === defScope
  }
}

// --- builtin modules -------------------------------------------------------

type Builtin = (ev: Evaluator, s: CallStmt, sc: Scope) => Node[]

const UNSUPPORTED = new Set(['text', 'import', 'surface', 'projection'])

const vec = (v: Value, n: number, fill: number): number[] | null => {
  if (typeof v === 'number') return Array(n).fill(v)
  if (!isNumVec(v)) return null
  return Array.from({ length: n }, (_, i) => v[i] ?? fill)
}

const NAMES: Record<string, string[]> = {
  translate: ['v'], rotate: ['a', 'v'], scale: ['v'], multmatrix: ['m'],
}
function transform(f: (b: Bound) => M.M4 | null): Builtin {
  return (ev, s, sc) => {
    const b = ev.bind(s, sc, NAMES[s.name])
    const m = f(b)
    const kids = ev.kids(s, sc, b)
    if (!m) { ev.warn(`invalid arguments to ${s.name}()`, s.head); return kids }
    return [ev.mk('transform', s, b, { m }, kids)]
  }
}

/** A render finish id; anything else warns (once per call site) and gives none. */
function finish(ev: Evaluator, v: Value, s: CallStmt): string | undefined {
  if (typeof v === 'string' && FINISH_IDS.includes(v)) return v
  ev.warn(`unknown material ${fmt(v)} (known: ${FINISH_IDS.join(', ')})`, s.head)
}

const group = (op: string): Builtin => (ev, s, sc) => {
  const b = ev.bind(s, sc, [])
  return [ev.mk(op, s, b, {}, ev.kids(s, sc, b))]
}

export const MODULES: Record<string, Builtin> = {
  cube(ev, s, sc) {
    const b = ev.bind(s, sc, ['size', 'center'])
    const size = vec(b.v.size ?? 1, 3, 1)
    if (!size) { ev.warn('cube(size) needs a number or [x, y, z]', s.head); return [] }
    return [ev.mk('cube', s, b, { size, center: truthy(b.v.center) })]
  },
  sphere(ev, s, sc) {
    const b = ev.bind(s, sc, ['r'])
    const r = typeof b.v.d === 'number' ? b.v.d / 2 : num(b.v.r, 1)
    return [ev.mk('sphere', s, b, { r, n: ev.frags(r, b, sc) })]
  },
  cylinder(ev, s, sc) {
    const b = ev.bind(s, sc, ['h', 'r1', 'r2', 'center'])
    const { v } = b
    let r1 = 1, r2 = 1
    if (typeof v.r === 'number') r1 = r2 = v.r
    if (typeof v.d === 'number') r1 = r2 = v.d / 2
    if (typeof v.r1 === 'number') r1 = v.r1
    if (typeof v.d1 === 'number') r1 = v.d1 / 2
    if (typeof v.r2 === 'number') r2 = v.r2
    if (typeof v.d2 === 'number') r2 = v.d2 / 2
    return [ev.mk('cylinder', s, b, { h: num(v.h, 1), r1, r2, center: truthy(v.center), n: ev.frags(Math.max(r1, r2), b, sc) })]
  },
  polyhedron(ev, s, sc) {
    const b = ev.bind(s, sc, ['points', 'faces', 'convexity'])
    const faces = b.v.faces ?? b.v.triangles
    if (!Array.isArray(b.v.points) || !Array.isArray(faces)) { ev.warn('polyhedron(points, faces) needs both lists', s.head); return [] }
    return [ev.mk('polyhedron', s, b, { points: b.v.points, faces })]
  },
  square(ev, s, sc) {
    const b = ev.bind(s, sc, ['size', 'center'])
    const size = vec(b.v.size ?? 1, 2, 1)
    if (!size) { ev.warn('square(size) needs a number or [x, y]', s.head); return [] }
    return [ev.mk('square', s, b, { size, center: truthy(b.v.center) })]
  },
  circle(ev, s, sc) {
    const b = ev.bind(s, sc, ['r'])
    const r = typeof b.v.d === 'number' ? b.v.d / 2 : num(b.v.r, 1)
    return [ev.mk('circle', s, b, { r, n: ev.frags(r, b, sc) })]
  },
  polygon(ev, s, sc) {
    const b = ev.bind(s, sc, ['points', 'paths', 'convexity'])
    const pts = b.v.points
    if (!Array.isArray(pts) || !pts.every(p => isNumVec(p))) { ev.warn('polygon(points) needs a list of [x, y]', s.head); return [] }
    const paths = Array.isArray(b.v.paths) ? b.v.paths : [pts.map((_, i) => i)]
    return [ev.mk('polygon', s, b, { points: pts, paths })]
  },
  // translate takes only vectors (OpenSCAD warns on a number); scale alone broadcasts one
  translate: transform(({ v }) => { const t = v.v ?? [0, 0, 0]; return isNumVec(t) ? M.translate(vec(t, 3, 0)!) : null }),
  rotate: transform(({ v }) => {
    const a = v.a ?? 0
    if (typeof a === 'number') {
      const axis = isNumVec(v.v) ? vec(v.v, 3, 0)! : [0, 0, 1]
      return M.rotateAxis(a, axis)
    }
    const e = vec(a, 3, 0)
    return e && M.rotateEuler(e)
  }),
  scale: transform(({ v }) => { const k = vec(v.v ?? 1, 3, 1); return k && M.scale(k) }),
  // OpenSCAD warns on a non-vector but still mirrors across x
  mirror(ev, s, sc) {
    const b = ev.bind(s, sc, ['v'])
    const n = b.v.v ?? [1, 0, 0]
    const kids = ev.kids(s, sc, b)
    const ok = isNumVec(n) && (n.length === 2 || n.length === 3) // OpenSCAD's getVec3 takes only these
    if (!ok) ev.warn('invalid arguments to mirror()', s.head)
    return [ev.mk('transform', s, b, { m: M.mirror(ok ? vec(n, 3, 0)! : [1, 0, 0]) }, kids)]
  },
  multmatrix: transform(({ v }) => (Array.isArray(v.m) && v.m.every(r => isNumVec(r)) ? M.fromRows(v.m as number[][]) : null)),
  resize(ev, s, sc) {
    const b = ev.bind(s, sc, ['newsize', 'auto'])
    const size = vec(b.v.newsize ?? [0, 0, 0], 3, 0)
    const auto = Array.isArray(b.v.auto) ? [0, 1, 2].map(i => truthy((b.v.auto as Value[])[i])) : Array(3).fill(truthy(b.v.auto))
    return [ev.mk('resize', s, b, { size, auto }, ev.kids(s, sc, b))]
  },
  color(ev, s, sc) {
    const b = ev.bind(s, sc, ['c', 'alpha'])
    return [ev.mk('color', s, b, { color: b.v.c ?? b.v.color, alpha: num(b.v.alpha, 1) }, ev.kids(s, sc, b))]
  },
  part(ev, s, sc) {
    const b = ev.bind(s, sc, ['name', 'color', 'material', 'at', 'infill'])
    const name = typeof b.v.name === 'string' ? b.v.name : `part${s.head.start}`
    // material: a finish (the look, and its analysis material), or an analysis material alone ("petg")
    const stock = typeof b.v.material === 'string' && !FINISH_IDS.includes(b.v.material) && MATERIALS[b.v.material] ? b.v.material : undefined
    const material = b.v.material === undefined || stock ? undefined : finish(ev, b.v.material, s)
    const { infill } = b.v, fill = typeof infill === 'number' && infill > 0 && infill <= 1 ? infill : undefined
    if (infill !== undefined && fill === undefined) ev.warn('part(infill=) is a fraction, 0 < infill <= 1 (0.3 for 30 %)', s.head)
    const node = ev.mk('part', s, b, { name, color: b.v.color, material, analysis: stock, infill: fill }, ev.kids(s, sc, b))
    // at = [translate, rotate] places the part (modeled in print pose) in the assembly: a transform
    // above it, marked so the kernel can drop it again for the print pose
    const at = b.v.at
    if (at === undefined) return [node]
    const t = Array.isArray(at) && isNumVec(at[0]) ? vec(at[0], 3, 0) : null
    const r = Array.isArray(at) && (at[1] === undefined || isNumVec(at[1])) ? vec(at[1] ?? [0, 0, 0], 3, 0) : null
    if (!t || !r) { ev.warn('part(at=) needs [[x, y, z], [rx, ry, rz]]', s.head); return [node] }
    const wrap = ev.mk('transform', s, b, { m: M.mul(M.translate(t), M.rotateEuler(r)), at: true }, [node])
    wrap.label = `at=${short(at)}`
    return [wrap]
  },
  // a bought part: drawn and placed like a part(), never exported, counted in the BOM; no children = listed only.
  // mass = g each, over the catalog's mass_g (a vitamin with neither is unweighed)
  // board = "x.kicad_pcb" makes it a board (lib/pcb.scad's pcb() does this): id defaults to the file's name
  vitamin(ev, s, sc) {
    const b = ev.bind(s, sc, ['id', 'source', 'board', 'mass'])
    const kids = ev.kids(s, sc, b)
    const source = typeof b.v.source === 'string' ? b.v.source : undefined
    const mass = typeof b.v.mass === 'number' && b.v.mass >= 0 ? b.v.mass : undefined
    if (b.v.mass !== undefined && mass === undefined) ev.warn('vitamin(mass =) needs grams, a number >= 0', s.head)
    if (typeof b.v.board === 'string') {
      const { file, b: bd } = ev.board(b.v.board, s.head)
      const id = typeof b.v.id === 'string' && b.v.id ? b.v.id : file.split('/').pop()!.replace(/\.kicad_pcb$/i, '')
      const parts = bd.components.map(c => ({ ref: c.ref, value: c.value, footprint: c.footprint, dnp: c.dnp, inBom: c.inBom, fields: c.fields }))
      return [ev.mk('vitamin', s, b, { name: id, source, mass, board: { file, area: outlineArea(bd.outline), thickness: bd.thickness, parts } }, kids)]
    }
    if (typeof b.v.id !== 'string' || !b.v.id) { ev.warn('vitamin(id) needs an id string, e.g. vitamin("M3x10 SHCS")', s.head); return [ev.mk('group', s, b, {}, kids)] }
    return [ev.mk('vitamin', s, b, { name: b.v.id, source, mass }, kids)]
  },
  // cut_into("case") cutter(): the children are cut from the part named "case" (wherever it is
  // defined), not drawn here. parts/fasteners.scad's fasten() uses it to drill the holes for its screws.
  cut_into(ev, s, sc) {
    const b = ev.bind(s, sc, ['into'])
    if (typeof b.v.into !== 'string' || !b.v.into) { ev.warn('cut_into(name) needs the name of the part to cut', s.head); return [] }
    return [ev.mk('cut', s, b, { into: b.v.into }, ev.kids(s, sc, b))]
  },
  // a render finish for the PBR look (and Analysis' default material); a bad name keeps the children unfinished
  material(ev, s, sc) {
    const b = ev.bind(s, sc, ['name'])
    const kids = ev.kids(s, sc, b)
    const material = finish(ev, b.v.name ?? b.v.material, s)
    // still one node: spliced children would each become an operand of an enclosing difference()
    return [material ? ev.mk('material', s, b, { material }, kids) : ev.mk('group', s, b, {}, kids)]
  },
  union: group('union'),
  difference: group('difference'),
  intersection: group('intersection'),
  hull: group('hull'),
  minkowski: group('minkowski'),
  render: group('union'),
  group: group('union'),
  linear_extrude(ev, s, sc) {
    const b = ev.bind(s, sc, ['height', 'center', 'convexity', 'twist', 'slices', 'scale'])
    const { v } = b
    const sc2 = vec(v.scale ?? 1, 2, 1) ?? [1, 1]
    return [ev.mk('linear_extrude', s, b, {
      height: num(v.height ?? v.h, 100), center: truthy(v.center), twist: num(v.twist, 0),
      slices: typeof v.slices === 'number' ? v.slices : null, scale: sc2,
      fn: ev.special('$fn', b, sc), fa: ev.special('$fa', b, sc), fs: ev.special('$fs', b, sc),
    }, ev.kids(s, sc, b))]
  },
  rotate_extrude(ev, s, sc) {
    const b = ev.bind(s, sc, ['angle', 'convexity'])
    return [ev.mk('rotate_extrude', s, b, {
      angle: num(b.v.angle, 360),
      fn: ev.special('$fn', b, sc), fa: ev.special('$fa', b, sc), fs: ev.special('$fs', b, sc),
    }, ev.kids(s, sc, b))]
  },
  offset(ev, s, sc) {
    const b = ev.bind(s, sc, ['r', 'delta', 'chamfer'])
    const r = typeof b.v.r === 'number' ? b.v.r : null
    const delta = typeof b.v.delta === 'number' ? b.v.delta : r === null ? 1 : null
    return [ev.mk('offset', s, b, { r, delta, chamfer: truthy(b.v.chamfer), n: r === null ? 0 : ev.frags(Math.abs(r), b, sc) }, ev.kids(s, sc, b))]
  },
}

export const fragmentsFor = fragments
