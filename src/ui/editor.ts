// CodeMirror 6 editor for OpenSCAD.
import { StreamLanguage } from '@codemirror/language'
import { clike } from '@codemirror/legacy-modes/mode/clike'
import { lintGutter, setDiagnostics, type Diagnostic } from '@codemirror/lint'
import { Annotation, EditorState, Prec } from '@codemirror/state'
import { oneDark } from '@codemirror/theme-one-dark'
import { EditorView, keymap } from '@codemirror/view'
import { basicSetup } from 'codemirror'
import type { Diag, Span } from '../lang/ast'

const words = (s: string) => Object.fromEntries(s.split(' ').map(w => [w, true]))

const openscad = StreamLanguage.define(clike({
  name: 'openscad',
  keywords: words('module function if else for let each include use intersection_for'),
  atoms: words('true false undef PI'),
  builtin: words('cube sphere cylinder polyhedron square circle polygon text translate rotate scale mirror multmatrix resize color union difference intersection hull minkowski linear_extrude rotate_extrude offset projection render children echo assert part check bbox size volume bodies gap overlap'),
  blockKeywords: words('module function if else for'),
  indentStatements: false,
  hooks: {
    $: (stream: { eatWhile: (r: RegExp) => boolean }) => { stream.eatWhile(/[\w$]/); return 'atom' },
  },
}))

/** Marks programmatic changes (file load, disk reload) so they don't count as user edits. */
export const External = Annotation.define<boolean>()

export type EditorHooks = {
  onChange: (doc: string, external: boolean) => void
  onCursor: (pos: number) => void
  onSave: () => void
  /** Go to the definition of the identifier `name` used at `pos` (Cmd/Ctrl-click or F12). */
  onGoto: (name: string, pos: number) => void
}

/** On a Mac, Ctrl-click is the context-menu gesture and Ctrl-P moves the cursor: use Cmd there. */
export const MAC = /Mac|iP(hone|ad)/.test(navigator.platform)

function goto(view: EditorView, pos: number, hooks: EditorHooks) {
  const w = view.state.wordAt(pos)
  if (w) hooks.onGoto(view.state.sliceDoc(w.from, w.to), pos)
  return !!w
}

export function createEditor(parent: HTMLElement, hooks: EditorHooks) {
  let silent = false
  const extensions = [
    basicSetup,
    openscad,
    openscad.data.of({ wordChars: '$' }), // so $fn, $fa … are whole words
    oneDark,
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
  const view = new EditorView({ parent, state: EditorState.create({ doc: '', extensions }) })

  return {
    view,
    focus: () => view.focus(),
    setDoc(doc: string, external = false) {
      if (!external) {
        view.setState(EditorState.create({ doc, extensions }))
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
