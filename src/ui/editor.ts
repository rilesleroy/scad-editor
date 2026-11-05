// CodeMirror 6 editor for OpenSCAD (and, through hooks.language, other text files such as SPICE netlists).
import { HighlightStyle, StreamLanguage, syntaxHighlighting } from '@codemirror/language'
import { tags as t } from '@lezer/highlight'
import { clike } from '@codemirror/legacy-modes/mode/clike'
import { lintGutter, setDiagnostics, type Diagnostic } from '@codemirror/lint'
import { Annotation, Compartment, EditorState, Prec, type Extension } from '@codemirror/state'
import { EditorView, keymap } from '@codemirror/view'
import { basicSetup } from 'codemirror'
import type { Diag, Span } from '../lang/ast'

const words = (s: string) => Object.fromEntries(s.split(' ').map(w => [w, true]))

const openscad = StreamLanguage.define(clike({
  name: 'openscad',
  keywords: words('module function if else for let each include use intersection_for'),
  atoms: words('true false undef PI'),
  builtin: words('cube sphere cylinder polyhedron square circle polygon text translate rotate scale mirror multmatrix resize color union difference intersection hull minkowski linear_extrude rotate_extrude offset projection render children echo assert part vitamin cut_into material check bbox size volume bodies gap overlap interference mass cog magnets_attract'),
  blockKeywords: words('module function if else for'),
  indentStatements: false,
  hooks: {
    $: (stream: { eatWhile: (r: RegExp) => boolean }) => { stream.eatWhile(/[\w$]/); return 'atom' },
  },
}))

// Colours come from the theme's CSS variables, so switching themes needs no editor rebuild.
const themed = EditorView.theme({
  '&': { color: 'var(--text)', backgroundColor: 'var(--cm-bg)' },
  '.cm-content': { caretColor: 'var(--cm-cursor)' },
  '.cm-cursor, .cm-dropCursor': { borderLeftColor: 'var(--cm-cursor)' },
  '&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection': { backgroundColor: 'var(--cm-selection)' },
  '.cm-gutters': { backgroundColor: 'var(--cm-gutter)', color: 'var(--dim)', border: 'none' },
  '.cm-activeLine': { backgroundColor: 'var(--cm-active)' },
  '.cm-activeLineGutter': { backgroundColor: 'var(--cm-active)', color: 'var(--text)' },
  '.cm-matchingBracket, .cm-nonmatchingBracket': { backgroundColor: 'var(--cm-selection)', outline: '1px solid var(--dim)' },
  '.cm-searchMatch': { backgroundColor: 'var(--select)' },
  '.cm-tooltip': { backgroundColor: 'var(--panel)', color: 'var(--text)', border: '1px solid var(--line)' },
  '.cm-panels': { backgroundColor: 'var(--head)', color: 'var(--text)' },
  '.cm-foldPlaceholder': { backgroundColor: 'var(--button)', color: 'var(--dim)', border: 'none' },
})

const highlight = HighlightStyle.define([
  { tag: [t.keyword, t.controlKeyword, t.definitionKeyword, t.moduleKeyword], color: 'var(--syn-keyword)' },
  { tag: [t.standard(t.variableName), t.standard(t.name)], color: 'var(--syn-builtin)' },
  { tag: [t.number], color: 'var(--syn-number)' },
  { tag: [t.string], color: 'var(--syn-string)' },
  { tag: [t.comment, t.lineComment, t.blockComment], color: 'var(--syn-comment)', fontStyle: 'italic' },
  { tag: [t.atom, t.bool, t.special(t.variableName)], color: 'var(--syn-atom)' },
  { tag: [t.definition(t.variableName), t.function(t.variableName)], color: 'var(--syn-def)' },
  { tag: [t.operator, t.punctuation, t.bracket], color: 'var(--syn-operator)' },
])

/** Marks programmatic changes (file load, disk reload) so they don't count as user edits. */
export const External = Annotation.define<boolean>()

export type EditorHooks = {
  onChange: (doc: string, external: boolean) => void
  onCursor: (pos: number) => void
  onSave: () => void
  /** Go to the definition of the identifier `name` used at `pos` (Cmd/Ctrl-click or F12). */
  onGoto: (name: string, pos: number) => void
  /** Language for the file being opened (asked whenever a new document is loaded); OpenSCAD if absent. */
  language?: () => Extension | null
}

/** OpenSCAD: $fn is one word; ⌘/ toggles // comments. */
const scad = [openscad, openscad.data.of({ wordChars: '$', commentTokens: { line: '//', block: { open: '/*', close: '*/' } } })]

/** On a Mac, Ctrl-click is the context-menu gesture and Ctrl-P moves the cursor: use Cmd there. */
export const MAC = /Mac|iP(hone|ad)/.test(navigator.platform)

function goto(view: EditorView, pos: number, hooks: EditorHooks) {
  const w = view.state.wordAt(pos)
  if (w) hooks.onGoto(view.state.sliceDoc(w.from, w.to), pos)
  return !!w
}

export function createEditor(parent: HTMLElement, hooks: EditorHooks) {
  let silent = false
  // dark or light decides CodeMirror's own defaults (search panel, tooltips) under our colours
  const scheme = new Compartment()
  let dark = true
  const extensions = () => [
    scheme.of(EditorView.darkTheme.of(dark)),
    basicSetup,
    hooks.language?.() ?? scad,
    themed,
    syntaxHighlighting(highlight),
    lintGutter(),
    Prec.highest(keymap.of([
      { key: 'Mod-s', preventDefault: true, run: () => { hooks.onSave(); return true } },
      { key: 'F12', run: v => goto(v, v.state.selection.main.head, hooks) },
    ])),
    // Cmd/Ctrl-click jumps to a definition instead of adding a cursor
    Prec.highest(EditorView.domEventHandlers({
      mousedown(e, view) {
        if (!(MAC ? e.metaKey : e.ctrlKey) || e.button !== 0) return false
        const pos = view.posAtCoords({ x: e.clientX, y: e.clientY })
        return pos !== null && goto(view, pos, hooks) // true: CodeMirror then cancels the event
      },
    })),
    EditorView.updateListener.of(u => {
      if (u.docChanged) hooks.onChange(u.state.doc.toString(), u.transactions.some(t => t.annotation(External)))
      if (u.selectionSet && !silent) hooks.onCursor(u.state.selection.main.head)
    }),
    EditorView.theme({ '&': { height: '100%' }, '.cm-scroller': { fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace', fontSize: '13px' } }),
  ]
  const view = new EditorView({ parent, state: EditorState.create({ doc: '', extensions: extensions() }) })

  return {
    view,
    focus: () => view.focus(),
    setDark(d: boolean) {
      dark = d
      view.dispatch({ effects: scheme.reconfigure(EditorView.darkTheme.of(d)) })
    },
    setDoc(doc: string, external = false) {
      if (!external) {
        view.setState(EditorState.create({ doc, extensions: extensions() }))
        view.scrollDOM.scrollTo(0, 0)
        return
      }
      const head = Math.min(view.state.selection.main.head, doc.length)
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: doc }, selection: { anchor: head }, annotations: External.of(true) })
    },
    /** Select a span without echoing it back as a cursor move. */
    select(span: Span) {
      const len = view.state.doc.length
      silent = true
      const anchor = Math.min(span.start, len)
      view.dispatch({ selection: { anchor, head: Math.min(span.end, len) }, effects: EditorView.scrollIntoView(anchor, { y: 'center', x: 'start' }) })
      silent = false
    },
    replace(span: Span, text: string) {
      view.dispatch({ changes: { from: span.start, to: span.end, insert: text } })
    },
    diagnostics(diags: Diag[], file: string) {
      const len = view.state.doc.length
      const list: Diagnostic[] = diags
        .filter(d => d.span?.file === file)
        .map(d => ({ from: Math.min(d.span!.start, len), to: Math.min(Math.max(d.span!.end, d.span!.start + 1), len), severity: d.severity, message: d.message }))
      view.dispatch(setDiagnostics(view.state, list))
    },
  }
}

export type Editor = ReturnType<typeof createEditor>
