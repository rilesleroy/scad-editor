import { render } from 'preact'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { Diag, Expr, Span, Stmt } from '../lang/ast'
import { extractParams, formatParam, type Param } from '../lang/params'
import { parse } from '../lang/parser'
import type { TreeNode } from '../kernel/run'
import { createEditor } from './editor'
import { Chat } from './chat'
import {
  active, busy, conflict, createFile, createFolder, dirs, dirty, disk, editor, exportStl, files, flash, highlight,
  instancesAt, loadProject, meshFor, move, open, remove, result, save, scheduleEval, shown, takeDisk, text, toast, view,
} from './store'
import { Viewport, type View } from './viewport'
import './style.css'

let viewport: Viewport | null = null

const lineOf = (file: string, pos: number) => ((file === active.value ? text.value : disk.get(file)) ?? '').slice(0, pos).split('\n').length
const parsed = (src: string, file: string) => parse(src, file)

function pathTo(t: TreeNode | null | undefined, id: number): TreeNode[] {
  if (!t) return []
  if (t.id === id) return [t]
  for (const c of t.children) { const p = pathTo(c, id); if (p.length) return [t, ...p] }
  return []
}

/** Select an instance: highlight it, and show the nearest call written in the open file. */
function selectInstance(id: number | null) {
  if (id === null) { highlight.value = []; return }
  highlight.value = [id]
  const own = pathTo(shown.value?.result.tree, id).reverse().find(n => n.site?.file === active.value)
  if (own?.site) editor.select(own.site)
}

function goto(span: Span | null) {
  if (span && span.file === active.value) editor.select(span)
}

// --- layout -----------------------------------------------------------------

function App() {
  useEffect(() => { loadProject().catch(e => flash(`load failed: ${e.message}`)) }, [])
  const [chat, setChat] = useState(() => { try { return localStorage.getItem('scad.chat') !== 'closed' } catch { return true } })
  const toggle = () => { setChat(!chat); try { localStorage.setItem('scad.chat', chat ? 'closed' : 'open') } catch { /* private mode */ } }
  const [size, setSize] = useState<Sizes>(() => { try { return { ...SIZES, ...JSON.parse(localStorage.getItem('scad.sizes') ?? '{}') } } catch { return SIZES } })
  useEffect(() => { try { localStorage.setItem('scad.sizes', JSON.stringify(size)) } catch { /* private mode */ } }, [size])
  const chatW = chat ? size.chat : 0
  const middle = () => innerWidth - size.side - chatW
  const style = {
    gridTemplateColumns: `${size.side}px minmax(120px, ${size.editor}fr) minmax(120px, ${1 - size.editor}fr)${chat ? ` ${size.chat}px` : ''}`,
    gridTemplateRows: `36px minmax(80px, 1fr) ${size.panel}px`,
  }
  return (
    <div class={`app ${chat ? 'with-chat' : ''}`} style={style}>
      <Header chat={chat} toggleChat={toggle} />
      <aside class="side"><FileList /><Params /></aside>
      <section class="editor"><EditorPane /></section>
      <section class="view"><ViewPane /></section>
      <section class="panel"><Tabs /></section>
      {chat && <section class="chat"><Chat /></section>}
      <Splitter area="side" edge="right" onDrag={(x) => setSize(s => ({ ...s, side: clamp(x, 140, 480) }))} />
      <Splitter area="editor" edge="right" onDrag={(x) => setSize(s => ({ ...s, editor: clamp((x - s.side) / middle(), 0.15, 0.85) }))} />
      <Splitter area="panel" edge="top" onDrag={(_, y) => setSize(s => ({ ...s, panel: clamp(innerHeight - y, 80, innerHeight - 160) }))} />
      {chat && <Splitter area="chat" edge="left" onDrag={(x) => setSize(s => ({ ...s, chat: clamp(innerWidth - x, 260, innerWidth * 0.6) }))} />}
      {toast.value && <div class="toast">{toast.value}</div>}
    </div>
  )
}

type Sizes = { side: number; editor: number; panel: number; chat: number }
const SIZES: Sizes = { side: 230, editor: 0.48, panel: 300, chat: 380 }
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v))

/** Drag handle on one edge of a grid area; reports the pointer position while dragging. */
function Splitter({ area, edge, onDrag }: { area: string; edge: 'left' | 'right' | 'top'; onDrag: (x: number, y: number) => void }) {
  const down = (e: PointerEvent) => {
    const el = e.currentTarget as HTMLElement
    el.setPointerCapture(e.pointerId)
    document.body.classList.add('dragging')
    const move = (m: PointerEvent) => onDrag(m.clientX, m.clientY)
    const up = () => {
      el.removeEventListener('pointermove', move)
      el.removeEventListener('pointerup', up)
      document.body.classList.remove('dragging')
    }
    el.addEventListener('pointermove', move)
    el.addEventListener('pointerup', up)
  }
  return <div class={`split ${edge}`} style={{ gridArea: area }} onPointerDown={down} />
}

function Header({ chat, toggleChat }: { chat: boolean; toggleChat: () => void }) {
  const r = result.value
  const errors = r?.diags.filter(d => d.severity === 'error').length ?? 0
  const failed = r?.checks.filter(c => !c.pass).length ?? 0
  const s = r?.stats
  return (
    <header>
      <b>scad-editor</b>
      <span class="file">{active.value ?? 'no file'}{dirty.value && <span class="dot" title="unsaved">●</span>}</span>
      <button disabled={!dirty.value} onClick={() => save().catch(e => flash(e.message))}>Save ⌘S</button>
      <button disabled={!result.value?.ok} title="write an STL for every part next to the .scad file"
        onClick={act(async () => { const w = await exportStl(); flash(`wrote ${w.join(', ')}`) })}>Export STL</button>
      <span class="status">
        {busy.value ? 'evaluating…'
          : errors ? <span class="bad">{errors} error{errors > 1 ? 's' : ''} · showing last good model</span>
          : s ? `${(s.evalMs + s.geomMs).toFixed(0)} ms · ${s.misses}/${s.nodes} nodes rebuilt · ${s.tris.toLocaleString()} triangles` : ''}
        {failed > 0 && <span class="bad"> · {failed} check{failed > 1 ? 's' : ''} failing</span>}
      </span>
      <button class={chat ? 'on' : ''} onClick={toggleChat}>Chat</button>
    </header>
  )
}

/** Run a file operation, reporting failures as a toast. */
const act = (f: () => Promise<unknown>, done?: string) => () => { f().then(() => { if (done) flash(done) }).catch(e => flash((e as Error).message)) }
const parentOf = (p: string) => (p.includes('/') ? p.slice(0, p.lastIndexOf('/')) : '')
const join = (dir: string, name: string) => (dir ? `${dir}/${name}` : name)

function newFile(dir: string) {
  let name = prompt(`New .scad file in ${dir || 'the project root'}:`, 'untitled.scad')?.trim()
  if (!name) return
  if (!name.endsWith('.scad')) name += '.scad'
  act(() => createFile(join(dir, name!)))()
}
function newFolder(dir: string) {
  const name = prompt(`New folder in ${dir || 'the project root'}:`, 'parts')?.trim()
  if (name) act(() => createFolder(join(dir, name)))()
}
function rename(p: string) {
  const to = prompt(`Rename or move ${p} to (path from the project root):`, p)?.trim()
  if (to && to !== p) act(() => move(p, to), `moved to ${to}`)()
}
function del(p: string, isDir: boolean) {
  const what = isDir ? `the empty folder ${p}` : p
  if (confirm(`Delete ${what}? This can't be undone from here (but committed files are in git).`)) act(() => remove(p), `deleted ${p}`)()
}

function FileList() {
  const all = files.value
  const folders = ['', ...dirs.value]
  const depth = (p: string) => (p ? p.split('/').length : 0)
  return (
    <div class="files">
      <h3>
        Files
        <span class="tree-actions">
          <button title="new .scad file" onClick={() => newFile('')}>+ file</button>
          <button title="new folder" onClick={() => newFolder('')}>+ folder</button>
        </span>
      </h3>
      {folders.map(dir => {
        const inside = all.filter(f => parentOf(f) === dir)
        return (
          <div key={dir || '.'}>
            {dir && (
              <div class="dir tree-row" style={{ paddingLeft: 10 + (depth(dir) - 1) * 12 }}>
                <span class="grow">{dir.split('/').pop()}/</span>
                <span class="row-actions">
                  <button title="new file here" onClick={() => newFile(dir)}>+</button>
                  <button title="rename / move" onClick={() => rename(dir)}>✎</button>
                  <button title="delete (empty folders only)" onClick={() => del(dir, true)}>✕</button>
                </span>
              </div>
            )}
            {inside.map(f => {
              const stl = f.toLowerCase().endsWith('.stl')
              return (
                <div key={f} class={`file-row tree-row ${f === active.value ? 'on' : ''} ${stl ? 'stl' : ''}`}
                  style={{ paddingLeft: 18 + Math.max(0, depth(dir)) * 12 }}
                  onClick={() => { if (!stl) open(f) }} title={stl ? 'exported mesh' : f}>
                  <span class="grow">{f.split('/').pop()}</span>
                  <span class="row-actions" onClick={e => e.stopPropagation()}>
                    <button title="rename / move" onClick={() => rename(f)}>✎</button>
                    <button title="delete" onClick={() => del(f, false)}>✕</button>
                  </span>
                </div>
              )
            })}
          </div>
        )
      })}
    </div>
  )
}

// --- editor -----------------------------------------------------------------

function EditorPane() {
  const host = useRef<HTMLDivElement>(null)
  const ed = useRef<ReturnType<typeof createEditor> | null>(null)
  useEffect(() => {
    const e = createEditor(host.current!, {
      onChange: (doc, external) => {
        text.value = doc
        dirty.value = !external && doc !== disk.get(active.value ?? '')
        scheduleEval()
      },
      onCursor: pos => { highlight.value = instancesAt(shown.value?.result.tree, active.value ?? '', pos) },
      onSave: () => { save().catch(err => flash(err.message)) },
    })
    ed.current = e
    editor.setDoc = e.setDoc
    editor.select = e.select
    editor.replace = e.replace
    e.setDoc(text.value)
  }, [])
  const r = result.value
  useEffect(() => {
    if (!r || !ed.current || !active.value) return
    const checks: Diag[] = r.checks.filter(c => !c.pass).map(c => ({ severity: 'warning', message: `check failed: ${c.label}${c.detail ? ` (${c.detail})` : ''}`, span: c.site }))
    ed.current.diagnostics([...r.diags, ...checks], active.value)
  }, [r])
  return (
    <>
      {conflict.value && (
        <div class="banner">
          This file changed on disk.
          <button onClick={takeDisk}>Load disk version</button>
          <button onClick={() => { conflict.value = false }}>Keep mine</button>
        </div>
      )}
      <div class="cm" ref={host} />
    </>
  )
}

// --- viewport ---------------------------------------------------------------

function ViewPane() {
  const host = useRef<HTMLDivElement>(null)
  useEffect(() => {
    viewport = new Viewport(host.current!, selectInstance)
    // apply the current result first: the effect below may not have run yet (hidden tab, timers)
    view.snapshot = views => {
      if (!viewport) return null
      viewport.setResult(shown.value?.result ?? null)
      return viewport.snapshot(views)
    }
  }, [])
  const file = active.value
  useEffect(() => { viewport?.refit() }, [file])
  const s = shown.value
  useEffect(() => { viewport?.setResult(s?.result ?? null) }, [s])
  const ids = highlight.value
  useEffect(() => {
    if (!ids.length) { viewport?.setHighlight(null); return }
    let live = true
    meshFor(ids).then(p => { if (live) viewport?.setHighlight(p) })
    return () => { live = false }
  }, [ids, s])
  return (
    <div class="viewport" ref={host}>
      <div class="view-tools">
        {(['iso', 'front', 'top', 'right'] as View[]).map(v => <button key={v} onClick={() => viewport?.view(v)}>{v}</button>)}
      </div>
    </div>
  )
}

// --- bottom panel -----------------------------------------------------------

function Tabs() {
  const [tab, setTab] = useState<'instances' | 'ast' | 'parts' | 'console'>('instances')
  const r = result.value
  const issues = r ? r.diags.length : 0
  const failing = r ? r.checks.filter(c => !c.pass).length : 0
  return (
    <>
      <nav class="tabs">
        <button class={tab === 'instances' ? 'on' : ''} onClick={() => setTab('instances')}>Instances</button>
        <button class={tab === 'ast' ? 'on' : ''} onClick={() => setTab('ast')}>AST</button>
        <button class={tab === 'parts' ? 'on' : ''} onClick={() => setTab('parts')}>Parts & checks{failing ? ` (${failing}✗)` : ''}</button>
        <button class={tab === 'console' ? 'on' : ''} onClick={() => setTab('console')}>Console{issues ? ` (${issues})` : ''}</button>
      </nav>
      <div class="tab-body">
        {tab === 'instances' && <Instances />}
        {tab === 'ast' && <AstPanel />}
        {tab === 'parts' && <PartsPanel />}
        {tab === 'console' && <ConsolePanel />}
      </div>
    </>
  )
}

const fmtBox = (b: [number[], number[]] | null) => (b ? b[1].map((x, i) => +(x - b[0][i]).toFixed(2)).join(' × ') : '')

function Instances() {
  const tree = shown.value?.result.tree
  const sel = new Set(highlight.value)
  const open = useMemo(() => {
    const s = new Set<number>()
    for (const id of sel) pathTo(tree, id).forEach(n => s.add(n.id))
    return s
  }, [tree, highlight.value])
  if (!tree) return <div class="empty">No geometry yet.</div>
  return <div class="tree">{tree.children.map(c => <InstanceRow key={c.id} n={c} depth={0} sel={sel} open={open} />)}</div>
}

function InstanceRow({ n, depth, sel, open }: { n: TreeNode; depth: number; sel: Set<number>; open: Set<number> }) {
  const [expanded, setExpanded] = useState<boolean | null>(null)
  const isOpen = expanded ?? (depth < 1 || open.has(n.id))
  const site = n.site && n.site.file === active.value ? `L${lineOf(n.site.file, n.site.start)}` : n.site ? `${n.site.file.split('/').pop()}:${lineOf(n.site.file, n.site.start)}` : ''
  return (
    <div>
      <div class={`row ${sel.has(n.id) ? 'sel' : ''} ${n.mod ? 'mod' : ''}`} style={{ paddingLeft: depth * 14 + 4 }} onClick={() => selectInstance(n.id)}>
        <span class="caret" onClick={e => { e.stopPropagation(); setExpanded(!isOpen) }}>{n.children.length ? (isOpen ? '▾' : '▸') : ' '}</span>
        <span class="mono">{n.mod}{n.label}</span>
        <span class="dim">{site}</span>
        <span class="dim right">{fmtBox(n.bbox)}</span>
      </div>
      {isOpen && n.children.map(c => <InstanceRow key={c.id} n={c} depth={depth + 1} sel={sel} open={open} />)}
    </div>
  )
}

type AstItem = { label: string; span: Span; kids: AstItem[] }

function stmtItem(s: Stmt, src: string, expr: boolean): AstItem {
  const cut = (sp: Span, n = 60) => { const t = src.slice(sp.start, sp.end).replace(/\s+/g, ' '); return t.length > n ? t.slice(0, n - 1) + '…' : t }
  const body = (b: Stmt | null): Stmt[] => (!b ? [] : b.type === 'block' ? b.body : [b])
  const kids = (xs: Stmt[]) => xs.filter(x => x.type !== 'empty').map(x => stmtItem(x, src, expr))
  const ex = (e: Expr) => (expr ? [exprItem(e, src)] : [])
  switch (s.type) {
    case 'assign': return { label: `assign ${s.name}`, span: s.span, kids: ex(s.value) }
    case 'module_def': return { label: `module ${s.name}(${s.params.map(p => p.name).join(', ')})`, span: s.span, kids: kids(body(s.body)) }
    case 'function_def': return { label: `function ${s.name}(${s.params.map(p => p.name).join(', ')})`, span: s.span, kids: ex(s.body) }
    case 'call': return { label: `${s.modifier}call ${cut(s.head)}`, span: s.head, kids: [...(expr ? s.args.map(a => exprItem(a.value, src, a.name)) : []), ...kids(body(s.child))] }
    case 'if': return { label: `${s.modifier}if (${cut(s.cond.span, 40)})`, span: s.span, kids: [...ex(s.cond), ...kids(body(s.then)), ...(s.else ? [{ label: 'else', span: s.else.span, kids: kids(body(s.else)) }] : [])] }
    case 'block': return { label: '{ }', span: s.span, kids: kids(s.body) }
    case 'include': case 'use': return { label: `${s.type} <${s.path}>`, span: s.span, kids: [] }
    default: return { label: s.type, span: s.span, kids: [] }
  }
}

function exprItem(e: Expr, src: string, name?: string | null): AstItem {
  const pre = name ? `${name} = ` : ''
  const sub: Expr[] = []
  let label: string = e.type
  switch (e.type) {
    case 'num': case 'bool': label = `${e.type} ${e.value}`; break
    case 'str': label = `str ${JSON.stringify(e.value)}`; break
    case 'id': label = `id ${e.name}`; break
    case 'binary': label = `binary ${e.op}`; sub.push(e.left, e.right); break
    case 'unary': label = `unary ${e.op}`; sub.push(e.arg); break
    case 'ternary': label = 'ternary ?:'; sub.push(e.cond, e.then, e.else); break
    case 'vec': label = `vec [${e.items.length}]`; sub.push(...e.items); break
    case 'range': sub.push(e.begin, ...(e.step ? [e.step] : []), e.end); break
    case 'call': label = 'call'; sub.push(e.callee, ...e.args.map(a => a.value)); break
    case 'index': sub.push(e.obj, e.index); break
    case 'member': label = `member .${e.name}`; sub.push(e.obj); break
    case 'func': case 'let': case 'lc_for': case 'lc_let': sub.push(e.body); break
    case 'lc_if': sub.push(e.cond, e.then, ...(e.else ? [e.else] : [])); break
    case 'lc_each': sub.push(e.arg); break
  }
  return { label: pre + label, span: e.span, kids: sub.map(x => exprItem(x, src)) }
}

function AstPanel() {
  const [showExpr, setShowExpr] = useState(false)
  const src = text.value
  const file = active.value ?? ''
  const r = useMemo(() => parsed(src, file), [src, file])
  const items = useMemo(() => r.stmts.filter(s => s.type !== 'empty').map(s => stmtItem(s, src, showExpr)), [r, showExpr])
  return (
    <div class="tree">
      <label class="toggle"><input type="checkbox" checked={showExpr} onChange={e => setShowExpr((e.target as HTMLInputElement).checked)} /> show expressions</label>
      {r.errors.length > 0 && <div class="bad">{r.errors.length} syntax error(s): partial tree</div>}
      {items.map((it, i) => <AstRow key={i} it={it} depth={0} />)}
    </div>
  )
}

function AstRow({ it, depth }: { it: AstItem; depth: number }) {
  const [isOpen, setOpen] = useState(depth < 1)
  return (
    <div>
      <div class="row" style={{ paddingLeft: depth * 14 + 4 }} onClick={() => editor.select(it.span)}>
        <span class="caret" onClick={e => { e.stopPropagation(); setOpen(!isOpen) }}>{it.kids.length ? (isOpen ? '▾' : '▸') : ' '}</span>
        <span class="mono">{it.label}</span>
        <span class="dim">L{lineOf(active.value ?? '', it.span.start) || ''}</span>
      </div>
      {isOpen && it.kids.map((k, i) => <AstRow key={i} it={k} depth={depth + 1} />)}
    </div>
  )
}

function Params() {
  const src = text.value
  const file = active.value ?? ''
  const params = useMemo(() => extractParams(parsed(src, file).stmts, src), [src, file])
  if (!params.length) return null
  const groups = [...new Set(params.map(p => p.group))]
  return (
    <div class="params">
      <h3>Parameters</h3>
      {groups.map(g => (
        <div key={g}>
          {groups.length > 1 && <div class="dir">{g}</div>}
          {params.filter(p => p.group === g).map(p => <ParamRow key={p.name} p={p} />)}
        </div>
      ))}
    </div>
  )
}

function ParamRow({ p }: { p: Param }) {
  const set = (v: Param['value']) => editor.replace(p.span, formatParam(v))
  const val = p.value
  let control
  if (p.options) {
    control = (
      <select value={String(val)} onChange={e => { const raw = (e.target as HTMLSelectElement).value; set(typeof p.options![0].value === 'number' ? Number(raw) : raw) }}>
        {p.options.map(o => <option key={String(o.value)} value={String(o.value)}>{o.label}</option>)}
      </select>
    )
  } else if (typeof val === 'boolean') {
    control = <input type="checkbox" checked={val} onChange={e => set((e.target as HTMLInputElement).checked)} />
  } else if (typeof val === 'number') {
    const step = p.step ?? (String(val).includes('.') ? 0.1 : 1)
    const num = (e: Event) => { const v = Number((e.target as HTMLInputElement).value); if (!isNaN(v)) set(v) }
    control = (
      <>
        {p.min !== undefined && p.max !== undefined && <input type="range" min={p.min} max={p.max} step={step} value={val} onInput={num} />}
        <input type="number" step={step} value={val} onChange={num} />
      </>
    )
  } else {
    control = (
      <input type="text" value={Array.isArray(val) ? formatParam(val) : String(val)} onChange={e => {
        const raw = (e.target as HTMLInputElement).value
        if (!Array.isArray(val)) return set(raw)
        try { const v = JSON.parse(raw); if (Array.isArray(v) && v.every(x => typeof x === 'number')) set(v) } catch { flash('expected a list like [1, 2, 3]') }
      }} />
    )
  }
  return (
    <div class="param" title={p.description}>
      <div class="pname">{p.name}{p.description && <span class="dim"> {p.description}</span>}</div>
      <div class="pctl">{control}</div>
    </div>
  )
}

function PartsPanel() {
  const r = shown.value?.result
  const latest = result.value?.ok ? result.value : r // during an error, keep the last good checks
  const [hidden, setHidden] = useState<Set<string>>(new Set())
  if (!r) return <div class="empty">No geometry yet.</div>
  const exportPart = (name: string) => act(async () => flash(`wrote ${(await exportStl(name)).join(', ')}`))()
  return (
    <div class="parts">
      <table>
        <thead><tr><th /><th>part</th><th>size (mm)</th><th>volume</th><th>bodies</th><th /></tr></thead>
        <tbody>
          {r.parts.map(p => (
            <tr key={p.name}>
              <td><input type="checkbox" checked={!hidden.has(p.name)} onChange={e => {
                const show = (e.target as HTMLInputElement).checked
                const next = new Set(hidden)
                show ? next.delete(p.name) : next.add(p.name)
                setHidden(next)
                viewport?.setHidden(p.name, !show)
              }} /></td>
              <td class="mono">{p.name}</td>
              <td>{fmtBox(p.bbox)}</td>
              <td>{(p.volume / 1000).toFixed(2)} cm³</td>
              <td class={p.bodies > 1 ? 'bad' : ''}>{p.bodies}</td>
              <td><button onClick={() => exportPart(p.name)}>Export STL</button></td>
            </tr>
          ))}
        </tbody>
      </table>
      <h4>Checks</h4>
      {!latest?.checks.length && <div class="dim">No checks. Add <code>check("label", condition);</code> to the file.</div>}
      {latest?.checks.map((c, i) => (
        <div key={i} class={`check ${c.pass ? 'ok' : 'bad'}`} onClick={() => goto(c.site)}>
          {c.pass ? '✓' : '✗'} {c.label} <span class="dim">{c.detail}</span>
        </div>
      ))}
    </div>
  )
}

function ConsolePanel() {
  const r = result.value
  if (!r) return <div class="empty">Nothing yet.</div>
  const where = (d: Diag) => (d.span ? `${d.span.file}:${lineOf(d.span.file, d.span.start)}` : '')
  const s = r.stats
  return (
    <div class="console mono">
      {r.diags.map((d, i) => (
        <div key={i} class={d.severity === 'error' ? 'bad' : 'warn'} onClick={() => goto(d.span)}>
          {d.severity.toUpperCase()}: {d.message} <span class="dim">{where(d)}</span>
        </div>
      ))}
      {r.echo.map((e, i) => <div key={`e${i}`}>{e}</div>)}
      <div class="dim">eval {s.evalMs.toFixed(1)} ms · geometry {s.geomMs.toFixed(1)} ms · {s.hits} cached / {s.misses} rebuilt nodes</div>
    </div>
  )
}

render(<App />, document.getElementById('app')!)
