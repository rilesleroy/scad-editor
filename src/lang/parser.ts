// Hand-written lexer + recursive-descent parser for OpenSCAD.
// Errors recover at statement level so a typo doesn't hide the rest of the file.
import type { Arg, Diag, Expr, Param, Span, Stmt } from './ast'

type Tok = { t: 'num' | 'str' | 'id' | 'path' | 'op' | 'eof'; v: string; s: number; e: number }

export class ParseError extends Error {
  constructor(message: string, public span: Span) { super(message) }
}

const OPS2 = new Set(['==', '!=', '<=', '>=', '&&', '||'])
const OPS1 = '+-*/%^!<>?:=,;()[]{}.#'
const NUM = /(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?/y
const ESC: Record<string, string> = { n: '\n', t: '\t', r: '\r', '"': '"', '\\': '\\' }

function lex(src: string, file: string): Tok[] {
  const toks: Tok[] = []
  const n = src.length
  let i = 0
  const err = (msg: string, s: number, e = s + 1): never => { throw new ParseError(msg, { file, start: s, end: e }) }
  while (i < n) {
    const c = src[i]
    if (c === ' ' || c === '\t' || c === '\n' || c === '\r') { i++; continue }
    if (c === '/' && src[i + 1] === '/') { while (i < n && src[i] !== '\n') i++; continue }
    if (c === '/' && src[i + 1] === '*') {
      const j = src.indexOf('*/', i + 2)
      if (j < 0) err('unterminated comment', i, i + 2)
      i = j + 2
      continue
    }
    const s = i
    if ((c >= '0' && c <= '9') || (c === '.' && src[i + 1] >= '0' && src[i + 1] <= '9')) {
      NUM.lastIndex = i
      const m = NUM.exec(src)!
      i += m[0].length
      toks.push({ t: 'num', v: m[0], s, e: i })
      continue
    }
    if (/[A-Za-z_$]/.test(c)) {
      let j = i + 1
      while (j < n && /[A-Za-z0-9_$]/.test(src[j])) j++
      const word = src.slice(i, j)
      i = j
      toks.push({ t: 'id', v: word, s, e: i })
      if (word === 'include' || word === 'use') {
        let k = i
        while (k < n && (src[k] === ' ' || src[k] === '\t')) k++
        if (src[k] === '<') {
          const close = src.indexOf('>', k)
          if (close < 0) err(`unterminated ${word} path`, k)
          toks.push({ t: 'path', v: src.slice(k + 1, close).trim(), s: k, e: close + 1 })
          i = close + 1
        }
      }
      continue
    }
    if (c === '"') {
      let out = ''
      i++
      while (i < n && src[i] !== '"') {
        if (src[i] === '\\') {
          const x = src[i + 1]
          if (x === 'x' || x === 'u') {
            // bad hex (e.g. `"\u` mid-typing) must be a ParseError, not a RangeError out of parse()
            const hex = (x === 'x' ? /^[0-9a-fA-F]{2}/ : /^[0-9a-fA-F]{4}/).exec(src.slice(i + 2, i + 6))?.[0] ?? err('invalid escape', i, i + 2)
            out += String.fromCodePoint(parseInt(hex, 16))
            i += 2 + hex.length
            continue
          }
          out += ESC[x] ?? x
          i += 2
        } else out += src[i++]
      }
      if (i >= n) err('unterminated string', s)
      i++
      toks.push({ t: 'str', v: out, s, e: i })
      continue
    }
    const two = src.slice(i, i + 2)
    if (OPS2.has(two)) { toks.push({ t: 'op', v: two, s, e: i + 2 }); i += 2; continue }
    if (OPS1.includes(c)) { toks.push({ t: 'op', v: c, s, e: i + 1 }); i++; continue }
    err(`unexpected character '${c}'`, i)
  }
  toks.push({ t: 'eof', v: '', s: n, e: n })
  return toks
}

const STOP = new Set([';', ',', ')', ']', '}', ':'])
const MODIFIERS = '*!#%'
// what a misplaced modifier hit, for the error message
const MODIFIED: Record<string, string> = {
  block: 'a block', empty: 'an empty statement', assign: 'an assignment', module_def: 'a module definition',
  function_def: 'a function definition', include: 'an include', use: 'a use',
}

class Parser {
  i = 0
  errors: Diag[] = []
  constructor(private toks: Tok[], private file: string) {}

  peek(k = 0) { return this.toks[Math.min(this.i + k, this.toks.length - 1)] }
  is(v: string, k = 0) { const t = this.peek(k); return (t.t === 'op' || t.t === 'id') && t.v === v }
  next() { return this.toks[Math.min(this.i++, this.toks.length - 1)] }
  span(start: number): Span { return { file: this.file, start, end: this.toks[Math.max(0, this.i - 1)].e } }
  fail(msg: string, tok = this.peek()): never {
    const found = tok.t === 'eof' ? 'end of file' : `'${tok.v}'`
    throw new ParseError(`${msg}, found ${found}`, { file: this.file, start: tok.s, end: tok.e })
  }
  expect(v: string) { if (!this.is(v)) this.fail(`expected '${v}'`); return this.next() }
  ident() { const t = this.peek(); if (t.t !== 'id') this.fail('expected a name'); return this.next().v }

  // statements ---------------------------------------------------------------

  list(closing: string | null): Stmt[] {
    const out: Stmt[] = []
    while (this.peek().t !== 'eof' && !(closing && this.is(closing))) {
      const before = this.i
      try {
        if (!closing && this.is('}')) this.fail('unexpected')
        out.push(this.statement())
      } catch (e) {
        if (!(e instanceof ParseError)) throw e
        this.errors.push({ severity: 'error', message: e.message, span: e.span })
        this.sync()
        if (this.i === before) this.i++
      }
    }
    return out
  }

  // skip to the end of the broken statement: past a `;` or a balanced `{…}`, but not past an enclosing `}`
  sync() {
    let depth = 0
    for (;;) {
      const t = this.peek()
      if (t.t === 'eof') return
      if (t.t === 'op' && t.v === '{') depth++
      else if (t.t === 'op' && t.v === '}') {
        if (depth === 0) return
        if (--depth === 0) { this.i++; return }
      } else if (t.t === 'op' && t.v === ';' && depth === 0) { this.i++; return }
      this.i++
    }
  }

  statement(): Stmt {
    const t = this.peek()
    const s = t.s
    if (this.is(';')) { this.next(); return { type: 'empty', span: this.span(s) } }
    if (this.is('{')) return this.block()
    if (t.t === 'op' && MODIFIERS.includes(t.v)) {
      // OpenSCAD's grammar has a modifier only on a module instantiation (a call or an if), so it
      // never reaches a `{ }` block or a `;`. Silently dropping it here would draw what the model
      // hides: `*{ cube(10); }` looks commented out but still rendered.
      const bad = this.peek(1)
      if (bad.t === 'eof' || (bad.t === 'op' && (bad.v === '{' || bad.v === ';'))) {
        const what = bad.t === 'eof' ? 'the end of the file' : `'${bad.v}'`
        throw new ParseError(`a '${t.v}' modifier must come before a module call or if(), not ${what}`, { file: this.file, start: bad.s, end: bad.e })
      }
      this.next()
      const st = this.statement()
      if (st.type === 'call' || st.type === 'if') { st.modifier = t.v + st.modifier; return st }
      throw new ParseError(`a '${t.v}' modifier must come before a module call or if(), not ${MODIFIED[st.type]}`, st.span)
    }
    if (t.t !== 'id') this.fail('expected a statement')
    if (t.v === 'module') return this.moduleDef()
    if (t.v === 'function' && this.peek(1).t === 'id') return this.functionDef()
    if ((t.v === 'include' || t.v === 'use') && this.peek(1).t === 'path') {
      this.next()
      const path = this.next().v
      if (this.is(';')) this.next()
      return { type: t.v, path, span: this.span(s) }
    }
    if (t.v === 'if') {
      this.next()
      this.expect('(')
      const cond = this.expr()
      this.expect(')')
      const then = this.statement()
      const els = this.is('else') ? (this.next(), this.statement()) : null
      return { type: 'if', cond, then, else: els, modifier: '', span: this.span(s) }
    }
    if (this.is('=', 1)) {
      const name = this.next().v
      this.next()
      const value = this.expr()
      this.expect(';')
      return { type: 'assign', name, value, span: this.span(s) }
    }
    const name = this.next().v
    this.expect('(')
    const args = this.args(')')
    const head = this.span(s)
    let child: Stmt | null = null
    if (this.is(';')) this.next()
    else child = this.statement()
    return { type: 'call', name, args, child, modifier: '', head, span: this.span(s) }
  }

  block(): Stmt {
    const s = this.expect('{').s
    const body = this.list('}')
    this.expect('}')
    return { type: 'block', body, span: this.span(s) }
  }

  moduleDef(): Stmt {
    const s = this.next().s
    const name = this.ident()
    this.expect('(')
    const params = this.params()
    const body = this.statement()
    return { type: 'module_def', name, params, body, span: this.span(s) }
  }

  functionDef(): Stmt {
    const s = this.next().s
    const name = this.ident()
    this.expect('(')
    const params = this.params()
    this.expect('=')
    const body = this.expr()
    this.expect(';')
    return { type: 'function_def', name, params, body, span: this.span(s) }
  }

  params(): Param[] {
    const out: Param[] = []
    while (!this.is(')')) {
      const s = this.peek().s
      const name = this.ident()
      const def = this.is('=') ? (this.next(), this.expr()) : null
      out.push({ name, def, span: this.span(s) })
      if (!this.is(',')) break
      this.next()
    }
    this.expect(')')
    return out
  }

  /** Comma-separated args up to `close`, which is consumed; stops before `alt` instead if that comes first. */
  args(close: string, alt?: string): Arg[] {
    const out: Arg[] = []
    while (!this.is(close) && !(alt && this.is(alt))) {
      const s = this.peek().s
      let name: string | null = null
      if (this.peek().t === 'id' && this.is('=', 1)) { name = this.next().v; this.next() }
      out.push({ name, value: this.expr(), span: this.span(s) })
      if (!this.is(',')) break
      this.next()
    }
    if (alt && this.is(alt)) return out
    this.expect(close)
    return out
  }

  // expressions --------------------------------------------------------------

  expr(): Expr {
    const s = this.peek().s
    if (this.is('function') && this.is('(', 1)) {
      this.next(); this.next()
      const params = this.params()
      return { type: 'func', params, body: this.expr(), span: this.span(s) }
    }
    if (this.is('let') && this.is('(', 1)) {
      this.next(); this.next()
      const args = this.args(')')
      return { type: 'let', args, body: this.expr(), span: this.span(s) }
    }
    if ((this.is('echo') || this.is('assert')) && this.is('(', 1)) {
      const type = this.next().v as 'echo' | 'assert'
      this.next()
      const args = this.args(')')
      const t = this.peek()
      const body = t.t === 'eof' || (t.t === 'op' && STOP.has(t.v)) ? null : this.expr()
      return { type, args, body, span: this.span(s) }
    }
    const cond = this.binary(0)
    if (!this.is('?')) return cond
    this.next()
    const then = this.expr()
    this.expect(':')
    return { type: 'ternary', cond, then, else: this.expr(), span: this.span(s) }
  }

  // precedence climbing; levels from loosest to tightest
  static LEVELS = [['||'], ['&&'], ['==', '!='], ['<', '<=', '>', '>='], ['+', '-'], ['*', '/', '%']]

  binary(level: number): Expr {
    if (level === Parser.LEVELS.length) return this.unary()
    const s = this.peek().s
    let left = this.binary(level + 1)
    while (this.peek().t === 'op' && Parser.LEVELS[level].includes(this.peek().v)) {
      const op = this.next().v
      left = { type: 'binary', op, left, right: this.binary(level + 1), span: this.span(s) }
    }
    return left
  }

  unary(): Expr {
    const t = this.peek()
    if (t.t === 'op' && (t.v === '!' || t.v === '-' || t.v === '+')) {
      this.next()
      return { type: 'unary', op: t.v, arg: this.unary(), span: this.span(t.s) }
    }
    return this.power()
  }

  // `^` binds tighter than unary minus and is right-associative: -2^2 == -4
  power(): Expr {
    const s = this.peek().s
    const base = this.postfix()
    if (!this.is('^')) return base
    this.next()
    return { type: 'binary', op: '^', left: base, right: this.unary(), span: this.span(s) }
  }

  postfix(): Expr {
    const s = this.peek().s
    let e = this.primary()
    for (;;) {
      if (this.is('(')) { this.next(); e = { type: 'call', callee: e, args: this.args(')'), span: this.span(s) } }
      else if (this.is('[')) { this.next(); const index = this.expr(); this.expect(']'); e = { type: 'index', obj: e, index, span: this.span(s) } }
      else if (this.is('.')) { this.next(); e = { type: 'member', obj: e, name: this.ident(), span: this.span(s) } }
      else return e
    }
  }

  primary(): Expr {
    const t = this.peek()
    const s = t.s
    if (t.t === 'num') { this.next(); return { type: 'num', value: parseFloat(t.v), span: this.span(s) } }
    if (t.t === 'str') { this.next(); return { type: 'str', value: t.v, span: this.span(s) } }
    if (t.t === 'id') {
      if (t.v === 'true' || t.v === 'false') { this.next(); return { type: 'bool', value: t.v === 'true', span: this.span(s) } }
      if (t.v === 'undef') { this.next(); return { type: 'undef', span: this.span(s) } }
      if (['let', 'function', 'echo', 'assert'].includes(t.v) && this.is('(', 1)) return this.expr()
      this.next()
      return { type: 'id', name: t.v, span: this.span(s) }
    }
    if (this.is('(')) { this.next(); const e = this.expr(); this.expect(')'); return e }
    if (this.is('[')) return this.vector()
    this.fail('expected an expression')
  }

  vector(): Expr {
    const s = this.next().s
    if (this.is(']')) { this.next(); return { type: 'vec', items: [], span: this.span(s) } }
    const first = this.element()
    if (this.is(':')) {
      this.next()
      const second = this.expr()
      let range: Expr
      if (this.is(':')) { this.next(); range = { type: 'range', begin: first, step: second, end: this.expr(), span: this.span(s) } }
      else range = { type: 'range', begin: first, step: null, end: second, span: this.span(s) }
      this.expect(']')
      range.span = this.span(s)
      return range
    }
    const items = [first]
    while (this.is(',')) {
      this.next()
      if (this.is(']')) break
      items.push(this.element())
    }
    this.expect(']')
    return { type: 'vec', items, span: this.span(s) }
  }

  element(): Expr {
    const s = this.peek().s
    if (this.is('for') && this.is('(', 1)) {
      this.next(); this.next()
      const args = this.args(')', ';')
      if (this.is(';')) { // C-style: for (init; cond; update)
        this.next()
        const cond = this.expr()
        this.expect(';')
        const update = this.args(')')
        return { type: 'lc_cfor', init: args, cond, update, body: this.element(), span: this.span(s) }
      }
      return { type: 'lc_for', args, body: this.element(), span: this.span(s) }
    }
    if (this.is('if') && this.is('(', 1)) {
      this.next(); this.next()
      const cond = this.expr()
      this.expect(')')
      const then = this.element()
      const els = this.is('else') ? (this.next(), this.element()) : null
      return { type: 'lc_if', cond, then, else: els, span: this.span(s) }
    }
    if (this.is('let') && this.is('(', 1)) {
      this.next(); this.next()
      const args = this.args(')')
      return { type: 'lc_let', args, body: this.element(), span: this.span(s) }
    }
    if (this.is('each')) { this.next(); return { type: 'lc_each', arg: this.element(), span: this.span(s) } }
    if (this.is('(') && (this.is('for', 1) || this.is('if', 1) || this.is('let', 1) || this.is('each', 1))) {
      this.next()
      const e = this.element()
      this.expect(')')
      return e
    }
    return this.expr()
  }
}

export type ParseResult = { stmts: Stmt[]; errors: Diag[] }

export function parse(src: string, file: string): ParseResult {
  let toks: Tok[]
  try {
    toks = lex(src, file)
  } catch (e) {
    if (!(e instanceof ParseError)) throw e
    return { stmts: [], errors: [{ severity: 'error', message: e.message, span: e.span }] }
  }
  const p = new Parser(toks, file)
  const stmts = p.list(null)
  return { stmts, errors: p.errors }
}

// One entry per file name, validated against the text it was made from: the editor re-evaluates the
// whole project on every keystroke, and re-lexing a 2.4 MB model costs ~150 ms. A file's text is its
// identity here, so an edit replaces the entry (and an unchanged include is never re-parsed).
const cache = new Map<string, { src: string; out: ParseResult }>()
const CACHE_FILES = 64

/** parse(), memoised by file name and validated against `src`. Statements are immutable, so the
 *  result can be shared by every evaluator and by go-to-definition (lang/defs.ts). */
export function parseCached(src: string, file: string): ParseResult {
  const hit = cache.get(file)
  if (hit) {
    if (hit.src === src) return hit.out
    cache.delete(file)
  }
  const out = parse(src, file)
  if (cache.size >= CACHE_FILES) cache.delete(cache.keys().next().value!)
  cache.set(file, { src, out })
  return out
}
