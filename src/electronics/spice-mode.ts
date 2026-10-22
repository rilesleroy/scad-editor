// CodeMirror highlighting for SPICE netlists (.cir, .sp): statements are lines, '+' continues the
// previous one, so the state tracks the token's position within its statement.
import { StreamLanguage, type StringStream } from '@codemirror/language'

/** Line comments start with '*' (in the first column, as ngspice wants). */
export const spiceCommentTokens = { line: '*' }

type State = { first: boolean; n: number; dot: string | null }

const ELEMENT = /^[rclvieghfdqmsxkbjtwzu]/i
// value suffixes: meg/mil before m, digits after one as in "4k7", trailing letters are units SPICE
// ignores ("10uF", "1kohm")
const NUMBER = /^[+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?((meg|mil|[tgkmunpfa])\d*)?[a-zµΩ]*(?![\w.])/i
const SOURCE = /^(pulse|sin|exp|pwl|sffm|am|ac|dc|dec|oct|lin|uic|off)$/i
const MODEL = /^(d|npn|pnp|nmos|pmos|njf|pjf|sw|csw|r|c|l)$/i

function token(stream: StringStream, s: State): string | null {
  if (stream.sol()) {
    if (s.first) { s.first = false; stream.skipToEnd(); return 'comment' } // line 1 is the title
    if (stream.match(/^\s*\*/)) { stream.skipToEnd(); return 'comment' }
    if (stream.match(/^\s*\+/)) return 'operator' // continuation: keeps the statement's state
    s.n = 0; s.dot = null
  }
  if (stream.eatSpace()) return null
  if (stream.match(/^;/) || stream.match(/^\$(\s|$)/)) { stream.skipToEnd(); return 'comment' }
  if (stream.match(/^"[^"]*"?/)) { s.n++; return 'string' }
  if (stream.match(/^[(){}]/)) return 'bracket'
  if (stream.eat('=')) return 'operator'
  if (stream.eat(',')) return 'punctuation'
  const n = s.n
  if (n === 0) {
    const w = stream.match(/^[^\s=(),;{}]+/) as RegExpMatchArray | null
    if (!w) { stream.next(); return null }
    s.n++
    if (w[0][0] === '.') { s.dot = w[0].toLowerCase(); return 'keyword' }
    return ELEMENT.test(w[0]) ? 'def' : null
  }
  s.n++
  const name = (s.dot === '.subckt' || s.dot === '.model') && n === 1 // "1N4148" isn't a number
  if (!name && stream.match(NUMBER)) return 'number'
  const w = stream.match(/^[^\s=(),;{}]+/) as RegExpMatchArray | null
  if (!w) { stream.next(); return null }
  const word = w[0]
  if (name) return 'def'
  if (s.dot === '.model' && n === 2 && MODEL.test(word)) return 'builtin'
  if (SOURCE.test(word)) return 'atom'
  // a name before '=' is a parameter (W=1u, IS=1e-14), else a node or a model name
  return stream.match(/^\s*=/, false) ? 'propertyName' : 'variableName'
}

/** SPICE netlist syntax for CodeMirror. */
export const spiceLanguage = StreamLanguage.define<State>({
  name: 'spice',
  startState: () => ({ first: true, n: 0, dot: null }),
  copyState: s => ({ ...s }),
  token,
  // a blank first line is still the title line
  blankLine: s => { s.first = false },
  languageData: { commentTokens: spiceCommentTokens },
})
